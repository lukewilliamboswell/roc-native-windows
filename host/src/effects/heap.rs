//! The live Roc heap of each worker job. A Roc call cannot be interrupted,
//! so the host can only bound memory by deciding when jobs start; to do
//! that it must know what each running job holds now, not what the whole
//! process holds. Every Roc allocation records the ledger of the job whose
//! thread made it in its header (`abi::Allocation`), so a free on any
//! thread, such as the page releasing an answer, credits the job that made
//! it. Allocations off a job (the page's own turns) name ledger 0 and cost
//! nothing beyond one thread-local read.
//!
//! Cost on a job's thread is one atomic add per allocation or free, and a
//! plain load and store for the peak: only the job's own thread charges
//! its ledger, so the peak needs no second locked instruction.

use std::cell::Cell;
#[cfg(test)]
use std::sync::atomic::{AtomicBool, AtomicUsize};
use std::sync::atomic::{AtomicU64, Ordering};

/// The ledger of allocations made outside any job. Never counted.
pub(crate) const UNATTRIBUTED: u16 = 0;

/// Ledgers, ledger 0 included. A ledger stays taken after its job returns
/// while allocations it made are alive, so this bounds jobs that are live
/// or whose answers are still held, not jobs over a session. Past it a job
/// runs unattributed: it is admitted by its declaration alone.
const LEDGERS: usize = 256;

/// One cache line each, so jobs on different cores do not share one.
#[repr(align(64))]
struct Ledger {
    /// Bytes held by live allocations this job made, headers included, so
    /// a ledger with a live allocation is never at zero.
    live: AtomicU64,
    /// The most `live` has been while the job ran.
    peak: AtomicU64,
    /// Held by an `Account`: its job has not returned.
    #[cfg(test)]
    open: AtomicBool,
}

impl Ledger {
    const fn new() -> Self {
        Self {
            live: AtomicU64::new(0),
            peak: AtomicU64::new(0),
            #[cfg(test)]
            open: AtomicBool::new(false),
        }
    }
}

static TABLE: [Ledger; LEDGERS] = [const { Ledger::new() }; LEDGERS];
/// Where the next search for a free ledger begins, so a ledger just
/// closed is the last to be reused and its counts stay readable longest.
#[cfg(test)]
static CURSOR: AtomicUsize = AtomicUsize::new(1);

thread_local! {
    static CURRENT: Cell<u16> = const { Cell::new(UNATTRIBUTED) };
}

/// The ledger this thread's allocations are charged to.
#[inline]
pub(crate) fn current() -> u16 {
    CURRENT.with(Cell::get)
}

/// Charge `bytes` to `ledger`. Called only on the thread whose current
/// ledger it is.
#[inline]
pub(crate) fn charge(ledger: u16, bytes: usize) {
    if ledger == UNATTRIBUTED {
        return;
    }
    let entry = &TABLE[usize::from(ledger)];
    let live = entry.live.fetch_add(bytes as u64, Ordering::Relaxed) + bytes as u64;
    if live > entry.peak.load(Ordering::Relaxed) {
        entry.peak.store(live, Ordering::Relaxed);
    }
}

/// Give back `bytes` charged to `ledger`, on any thread.
#[inline]
pub(crate) fn credit(ledger: u16, bytes: usize) {
    if ledger == UNATTRIBUTED {
        return;
    }
    TABLE[usize::from(ledger)]
        .live
        .fetch_sub(bytes as u64, Ordering::Relaxed);
}

/// Bytes `ledger` holds now.
#[cfg(test)]
pub(crate) fn live(ledger: u16) -> u64 {
    if ledger == UNATTRIBUTED {
        return 0;
    }
    TABLE[usize::from(ledger)].live.load(Ordering::Relaxed)
}

/// Closed, with nothing live. No allocation names such a ledger, so
/// nothing can charge or credit it until its next job does.
#[cfg(test)]
fn reusable(entry: &Ledger) -> bool {
    !entry.open.load(Ordering::Acquire) && entry.live.load(Ordering::Acquire) == 0
}

/// A job's ledger, from admission until the job returns. Dropping it
/// closes the ledger; the ledger is reused once the allocations it still
/// counts are freed.
#[cfg(test)]
pub(crate) struct Account(u16);

#[cfg(test)]
impl Account {
    /// Take a free ledger: closed, with nothing live. `None` when every
    /// ledger is held by a running job or by a finished job's live
    /// allocations.
    pub(crate) fn open() -> Option<Account> {
        let start = CURSOR.load(Ordering::Relaxed);
        for step in 0..LEDGERS - 1 {
            let at = 1 + (start - 1 + step) % (LEDGERS - 1);
            let entry = &TABLE[at];
            if reusable(entry)
                && entry
                    .open
                    .compare_exchange(false, true, Ordering::AcqRel, Ordering::Relaxed)
                    .is_ok()
            {
                entry.peak.store(0, Ordering::Relaxed);
                CURSOR.store(1 + at % (LEDGERS - 1), Ordering::Relaxed);
                return Some(Account(at as u16));
            }
        }
        None
    }

    #[cfg(test)]
    pub(crate) fn ledger(&self) -> u16 {
        self.0
    }

    /// Bytes the job holds now.
    pub(crate) fn live(&self) -> u64 {
        live(self.0)
    }

    /// The most the job has held at once.
    pub(crate) fn peak(&self) -> u64 {
        TABLE[usize::from(self.0)].peak.load(Ordering::Relaxed)
    }

    /// Charge this thread's allocations to the job until the guard drops.
    pub(crate) fn enter(&self) -> Charging {
        Charging(CURRENT.with(|current| current.replace(self.0)))
    }
}

#[cfg(test)]
impl Drop for Account {
    fn drop(&mut self) {
        TABLE[usize::from(self.0)]
            .open
            .store(false, Ordering::Release);
    }
}

/// Restores the thread's previous ledger.
#[cfg(test)]
pub(crate) struct Charging(u16);

#[cfg(test)]
impl Drop for Charging {
    fn drop(&mut self) {
        CURRENT.with(|current| current.set(self.0));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_ledger_counts_its_jobs_allocations_freed_on_any_thread() {
        let account = Account::open().expect("a free ledger");
        let ledger = account.ledger();
        assert_ne!(ledger, UNATTRIBUTED);
        {
            let _charging = account.enter();
            assert_eq!(current(), ledger);
            charge(current(), 100);
            charge(current(), 50);
            credit(ledger, 100);
            charge(current(), 20);
        }
        assert_eq!(current(), UNATTRIBUTED);
        assert_eq!(account.live(), 70);
        assert_eq!(account.peak(), 150);
        // The rest is freed on another thread after the job returned.
        drop(account);
        std::thread::spawn(move || credit(ledger, 70))
            .join()
            .unwrap();
        assert_eq!(live(ledger), 0);
    }

    #[test]
    fn a_closed_ledger_holding_live_bytes_is_not_reused() {
        let held = Account::open().expect("a free ledger");
        let ledger = held.ledger();
        {
            let _charging = held.enter();
            charge(current(), 8);
        }
        assert!(!reusable(&TABLE[usize::from(ledger)]));
        drop(held);
        assert!(!reusable(&TABLE[usize::from(ledger)]));
        credit(ledger, 8);
        assert!(reusable(&TABLE[usize::from(ledger)]));
    }

    #[test]
    fn unattributed_allocations_are_not_counted() {
        charge(UNATTRIBUTED, 1 << 20);
        credit(UNATTRIBUTED, 1 << 20);
        assert_eq!(live(UNATTRIBUTED), 0);
    }
}
