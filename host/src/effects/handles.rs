//! The shell of the typed heap of host-owned handles (`host-handles`): the
//! reserved address range, the one heap, the reaper thread, and the
//! `roc_dealloc` hook's half that recognises a slot.
//!
//! Every handle box, on the page and in a job, is a 16-byte slot of one
//! reservation: Roc's refcount word, then the token. `roc_dealloc`
//! recognises a slot with one load and a compare, before the job-arena
//! check and with no lock, and marks it dropped ([`drop_box`]). The slot's
//! owner publishes the drop; the reaper runs the destructor and frees the
//! slot.
//!
//! The reaper is workstream W's (`preempt.rs`): one thread that tears down
//! stopped attempts and drains the retire stack, woken through the shared
//! seam (`host_handles::reap::ReaperSignal`).

use crate::abi::RocBox;
use host_handles::guard::{DeallocGuard, Dropped};
use host_handles::heap::Heap;
use host_handles::memory::{
    CommitFailed, RESERVATION_BYTES, SLOT_BYTES, SlotMemory, locate, slot_offset,
};
use host_handles::reap::{CapWake, ReaperSignal};
use host_handles::table::Counts;
use host_handles::token::{Kind, Token};
use std::ffi::c_void;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, LazyLock};
use std::time::{Duration, Instant};
use windows_sys::Win32::System::Memory::{
    MEM_COMMIT, MEM_RESERVE, PAGE_NOACCESS, PAGE_READWRITE, VirtualAlloc,
};

/// The reservation's base, written once when the heap is made, before any
/// slot exists. Zero until then, so no pointer is taken for a slot.
static BASE: AtomicUsize = AtomicUsize::new(0);

/// The reserved range, committed a step at a time as each kind grows.
struct Reservation {
    base: usize,
}

impl Reservation {
    fn reserve() -> Self {
        // SAFETY: Reserving private address space with `PAGE_NOACCESS`
        // commits no memory and cannot alias an existing mapping.
        let base = unsafe {
            VirtualAlloc(
                std::ptr::null(),
                RESERVATION_BYTES,
                MEM_RESERVE,
                PAGE_NOACCESS,
            )
        };
        assert!(
            !base.is_null(),
            "could not reserve address space for host handles"
        );
        Self {
            base: base as usize,
        }
    }
}

impl SlotMemory for Reservation {
    fn base(&self) -> usize {
        self.base
    }

    fn len(&self) -> usize {
        RESERVATION_BYTES
    }

    fn commit(&self, kind: Kind, slots: u32) -> Result<(), CommitFailed> {
        let start = self.base + slot_offset(kind, 0);
        // SAFETY: Committing a range inside our own reservation; committing
        // pages that are already committed is allowed and changes nothing.
        let committed = unsafe {
            VirtualAlloc(
                start as *const c_void,
                slots as usize * SLOT_BYTES,
                MEM_COMMIT,
                PAGE_READWRITE,
            )
        };
        if committed.is_null() {
            Err(CommitFailed)
        } else {
            Ok(())
        }
    }
}

/// Wakes the reaper thread. `unpark` never blocks and takes no lock.
struct Wake;

impl ReaperSignal for Wake {
    fn notify(&self) {
        super::preempt::wake_reaper();
    }
}

struct HandleTransitions;

impl host_handles::TransitionObserver for HandleTransitions {
    fn snapshot(&self, model: &str, instance: &str, args: String) {
        crate::observe::emit_transition_snapshot(model, instance, args);
    }

    fn step(&self, model: &str, instance: &str, action: &str, args: String) {
        crate::observe::emit_transition_step(model, instance, action, args);
    }
}

static HANDLE_TRANSITIONS: HandleTransitions = HandleTransitions;

struct Shell {
    heap: Arc<Heap>,
    memory: Arc<Reservation>,
}

static SHELL: LazyLock<Shell> = LazyLock::new(|| {
    host_handles::set_transition_observer(&HANDLE_TRANSITIONS);
    let memory = Arc::new(Reservation::reserve());
    let heap = Arc::new(Heap::new(Arc::new(Wake)));
    BASE.store(memory.base, Ordering::Release);
    Shell { heap, memory }
});

/// The reaper's handle step: drain the retire stack, running destructors,
/// and wake the jobs waiting at the caps of the kinds that freed slots
/// (H7, `waits::CapWaiters`). Called on the reaper thread
/// (`preempt::reaper`) each time it wakes.
pub(crate) fn reap_retired() {
    drain(heap(), &super::waits::CapWaiters);
}

fn drain(heap: &Heap, waiters: &dyn CapWake) {
    while heap.has_retirements() {
        for kind in heap.reap() {
            waiters.freed(kind);
        }
    }
}

/// The one heap.
pub(crate) fn heap() -> &'static Arc<Heap> {
    &SHELL.heap
}

/// The reservation kinds commit from.
pub(crate) fn memory() -> Arc<dyn SlotMemory> {
    SHELL.memory.clone()
}

/// The box for `token`: its slot, with Roc's refcount set to one and the
/// token as the payload. Answers the payload pointer Roc holds. Used to
/// hand a freshly minted slot to Roc, and to hand a request's slot to a
/// re-run attempt (whose earlier attempt may have freed the box).
pub(crate) fn slot_box(token: Token) -> RocBox {
    let base = SHELL.memory.base;
    let slot = base + slot_offset(token.kind(), token.index());
    // SAFETY: A minted slot lies in a committed step of the reservation
    // (`KindTable::mint` commits before it hands out an index).
    unsafe {
        let slot = slot as *mut u64;
        slot.write(1);
        slot.add(1).write(token.0);
        slot.add(1).cast()
    }
}

/// Whether `ptr` (an allocation base, as `roc_dealloc` receives it) is a
/// handle slot: one load and a compare, no lock.
#[inline]
pub(crate) fn is_slot(ptr: *mut c_void) -> bool {
    let base = BASE.load(Ordering::Relaxed);
    base != 0 && (ptr as usize).wrapping_sub(base) < RESERVATION_BYTES
}

/// `roc_dealloc` of a slot: mark it dropped. On a worker fiber this runs
/// inside the host-call depth guard (`guard`), so no preemption or abandon
/// lands in it. A double free is a bug in Roc's reference counting, or a
/// forged pointer, and panics.
pub(crate) fn drop_box(ptr: *mut c_void, guard: &impl DeallocGuard) -> Dropped {
    let offset = (ptr as usize).wrapping_sub(BASE.load(Ordering::Relaxed));
    let (kind, index) =
        locate(offset).unwrap_or_else(|| panic!("roc_dealloc of a misaligned handle slot {ptr:p}"));
    guard
        .without_switch(|| heap().drop_box(kind, index))
        .unwrap_or_else(|error| {
            panic!(
                "roc_dealloc of handle slot {index} of kind {} that is {:?}: a double free",
                kind.0, error.state
            )
        })
}

/// `roc_realloc` of a slot: a handle box never grows, so reaching here is
/// a bug.
pub(crate) fn refuse_realloc(ptr: *mut c_void) {
    assert!(!is_slot(ptr), "roc_realloc of a handle slot {ptr:p}");
}

/// The engine's batch has been applied: publish the page's drops.
pub(crate) fn publish_page() {
    if BASE.load(Ordering::Relaxed) != 0 {
        heap().publish_page();
    }
}

/// The live-resource report: every kind whose resources (live plus
/// retired) are not zero.
pub(crate) fn live_resources() -> Vec<(Kind, Counts)> {
    if BASE.load(Ordering::Relaxed) == 0 {
        return Vec::new();
    }
    heap()
        .report()
        .into_iter()
        .filter(|(_, counts)| counts.resources != 0)
        .collect()
}

/// At exit, once the page and every job are gone: publish the page's last
/// drops, let the reaper finish, and answer what is still live. Waits up
/// to `patience` for the reaper.
pub(crate) fn exit_report(patience: Duration) -> Vec<(Kind, Counts)> {
    let deadline = Instant::now() + patience;
    loop {
        publish_page();
        let live = live_resources();
        if live.is_empty() || Instant::now() >= deadline {
            return live;
        }
        std::thread::sleep(Duration::from_millis(5));
    }
}

/// The text of a non-empty live-resource report.
pub(crate) fn describe(live: &[(Kind, Counts)]) -> String {
    live.iter()
        .map(|(kind, counts)| {
            format!(
                "kind {}: {} live, {} retired",
                kind.0,
                counts.resources - counts.retired,
                counts.retired
            )
        })
        .collect::<Vec<_>>()
        .join("; ")
}

/// A guard for tests off a worker fiber, where there is nothing to guard
/// against.
#[cfg(test)]
pub(crate) struct NoFiber;

#[cfg(test)]
impl DeallocGuard for NoFiber {
    fn without_switch<R>(&self, f: impl FnOnce() -> R) -> R {
        f()
    }
}

#[cfg(test)]
pub(crate) mod probe {
    //! The probe kind (H's range, kind 2): a resource whose destructor
    //! counts, for tests of the heap's shell before any real connection
    //! exists.

    use super::{heap, memory};
    use host_handles::slot::{Destroy, KindSpec, Sharing};
    use host_handles::table::KindTable;
    use host_handles::token::Kind;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, LazyLock};

    pub(crate) const KIND: Kind = Kind(2);

    /// A probe: its destructor adds one to `destroyed`, and may sleep to
    /// stand for a destructor that blocks, or hold the reaper until a test
    /// lets it go.
    pub(crate) struct Probe {
        pub(crate) destroyed: Arc<AtomicUsize>,
        pub(crate) linger: std::time::Duration,
        pub(crate) hold: Option<Arc<Hold>>,
    }

    /// Holds the reaper inside a probe's destructor: the destructor sets
    /// `started`, then waits for the test to release `gate`.
    #[derive(Default)]
    pub(crate) struct Hold {
        pub(crate) started: std::sync::atomic::AtomicBool,
        pub(crate) gate: std::sync::Mutex<()>,
    }

    impl Destroy for Probe {
        fn destroy(self: Box<Self>) {
            if let Some(hold) = &self.hold {
                hold.started.store(true, Ordering::Release);
                drop(hold.gate.lock());
            }
            std::thread::sleep(self.linger);
            self.destroyed.fetch_add(1, Ordering::AcqRel);
        }
    }

    pub(crate) static TABLE: LazyLock<Arc<KindTable<Probe>>> = LazyLock::new(|| {
        let table = Arc::new(KindTable::new(
            KindSpec {
                kind: KIND,
                global_cap: 64,
                per_owner_cap: 16,
                sharing: Sharing::Exclusive,
                resource_byte_cap: 0,
            },
            memory(),
        ));
        heap().register(table.clone());
        table
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use host_handles::slot::Owner;
    use std::sync::atomic::AtomicUsize;

    fn wait_for(count: &AtomicUsize, value: usize) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while count.load(Ordering::Acquire) != value {
            assert!(Instant::now() < deadline, "the reaper did not finish");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    fn mint_probe(destroyed: &Arc<AtomicUsize>, linger: Duration) -> Token {
        probe::TABLE
            .mint(
                Owner::Page,
                probe::Probe {
                    destroyed: destroyed.clone(),
                    linger,
                    hold: None,
                },
            )
            .ok()
            .expect("room for a probe")
    }

    #[test]
    fn a_direct_roc_dealloc_destroys_exactly_once() {
        let destroyed = Arc::new(AtomicUsize::new(0));
        let token = mint_probe(&destroyed, Duration::ZERO);
        let payload = slot_box(token);
        // SAFETY: A box's allocation starts one word before its payload.
        let base = unsafe { payload.cast::<usize>().sub(1).cast::<c_void>() };
        assert!(is_slot(base));
        // SAFETY: Roc frees a box at refcount zero through `roc_dealloc`.
        unsafe { crate::roc_platform_abi::roc_dealloc(base, 8) };
        publish_page();
        wait_for(&destroyed, 1);
        std::thread::sleep(Duration::from_millis(20));
        assert_eq!(destroyed.load(Ordering::Acquire), 1);
        assert!(probe::TABLE.usable(token, &|_| true).is_err());
    }

    #[test]
    fn a_destructor_that_blocks_never_delays_roc_dealloc() {
        let destroyed = Arc::new(AtomicUsize::new(0));
        let token = mint_probe(&destroyed, Duration::from_millis(300));
        let base = slot_box(token)
            .cast::<u8>()
            .wrapping_sub(8)
            .cast::<c_void>();
        let started = Instant::now();
        // SAFETY: As above.
        unsafe { crate::roc_platform_abi::roc_dealloc(base, 8) };
        publish_page();
        let took = started.elapsed();
        assert!(
            took < Duration::from_millis(50),
            "roc_dealloc took {took:?}"
        );
        wait_for(&destroyed, 1);
    }

    #[test]
    #[should_panic(expected = "a double free")]
    fn a_double_free_panics() {
        let destroyed = Arc::new(AtomicUsize::new(0));
        let token = mint_probe(&destroyed, Duration::ZERO);
        let base = slot_box(token)
            .cast::<u8>()
            .wrapping_sub(8)
            .cast::<c_void>();
        drop_box(base, &NoFiber);
        drop_box(base, &NoFiber);
    }

    #[test]
    #[should_panic(expected = "roc_realloc of a handle slot")]
    fn a_realloc_of_a_slot_panics() {
        let destroyed = Arc::new(AtomicUsize::new(0));
        let token = mint_probe(&destroyed, Duration::ZERO);
        let base = slot_box(token)
            .cast::<u8>()
            .wrapping_sub(8)
            .cast::<c_void>();
        refuse_realloc(base);
    }

    #[test]
    fn ordinary_allocations_are_not_slots() {
        let plain = Box::new(0u64);
        assert!(!is_slot((&*plain as *const u64).cast_mut().cast()));
        assert!(!is_slot(std::ptr::null_mut()));
    }
}
