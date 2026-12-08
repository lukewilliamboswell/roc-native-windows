//! Waiting effects: effects that wait on the outside world park the job's
//! fiber instead of blocking its worker thread
//! (`docs/internal/w0-workers-that-wait.md`). `System.sleep!` is the
//! proving effect: it registers a deadline with the reactor and parks.
//! An open at a handle kind's cap waits here too, for the reaper to free
//! a slot (H7, [`wait_for_slot`]).

use super::preempt::{self, GateHook, StopCause, WaitRegister};
use super::reactor;
use super::workers::job_effect;
use crate::abi::RocList;
use host_handles::reap::CapWake;
use host_handles::token::Kind;
use host_policy::context::{Effect, WrongContext};
use host_reactor::latch::{Fire, Latch};
use host_reactor::wait::{AttemptKey, FireCause, LatchState, WaitToken, WakeCause};
use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, PoisonError};
use std::time::{Duration, Instant};

/// Park the active worker job until `deadline`. On a thread that runs no
/// worker job, refuses with `NotInJob`; in a preparation, with
/// `InPreparation` (`WrongContext`). Call inside a host call. A stop while
/// parked tears the job down and never returns.
pub(crate) fn sleep_until(deadline: Instant) -> Result<(), WaitRegister> {
    let registration = preempt::wait_register()?;
    let seq = registration.seq;
    let token = WaitToken {
        attempt: AttemptKey(registration.attempt_key),
        seq,
    };
    reactor::reactor().add_deadline(
        token,
        reactor::deadline_at(deadline),
        registration.job_id,
        registration.latch,
        registration.sink,
    );
    // Every owned value has moved into the reactor: nothing lives across
    // the switch (Rule R2).
    let _ = preempt::wait_park(seq);
    Ok(())
}

/// A job parked at a handle kind's cap: what the reaper needs to wake it.
struct CapWaiter {
    seq: u32,
    job_id: u64,
    latch: Arc<Latch>,
    sink: Arc<dyn GateHook>,
}

/// The jobs waiting at each kind's cap, by kind number. A waiter stays
/// listed until the next free of its kind, which wakes every waiter of
/// that kind (`models/host_handles.qnt`, `reaperDestroy`); one that was
/// stopped meanwhile finds its latch already fired, and its entry goes.
/// A job only waits while a retired slot of the kind is on its way to the
/// reaper, so that free comes and the list stays short.
static CAP_WAITERS: LazyLock<Mutex<HashMap<u8, Vec<CapWaiter>>>> = LazyLock::new(Mutex::default);

fn cap_waiters() -> std::sync::MutexGuard<'static, HashMap<u8, Vec<CapWaiter>>> {
    CAP_WAITERS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The reaper's hook (`host_handles::reap::CapWake`): slots of a kind were
/// freed, so wake every job waiting at its cap. Each one opens again, and
/// waits again if it is still at the cap. Runs on the handle reaper
/// thread; never blocks, and calls no scheduler code under its lock.
pub(crate) struct CapWaiters;

impl CapWake for CapWaiters {
    fn freed(&self, kind: Kind) {
        let woken = cap_waiters().remove(&kind.0).unwrap_or_default();
        for waiter in woken {
            let fired = waiter
                .latch
                .fire(waiter.seq, FireCause::Wake(WakeCause::Ready));
            if let Fire::Delivered { was_parked: true } = fired {
                waiter.sink.woken(waiter.job_id);
            }
        }
    }
}

/// Park the active worker job until the reaper frees a slot of `kind`
/// (H7): its open was refused at a cap with retired slots on their way to
/// the reaper. `still_capped` repeats the cap check after the job is
/// listed, so a free between the refused open and the listing is not
/// lost: if the room is already there, the job wakes itself and resumes at
/// once. Marks the run (D7), as every wait does. Refused off a worker
/// fiber and in a preparation, which cannot wait. Call inside a host call
/// with no owned value on the frame; a stop while parked never returns.
pub(crate) fn wait_for_slot(
    kind: Kind,
    still_capped: impl FnOnce() -> bool,
) -> Result<WakeCause, WaitRegister> {
    let registration = preempt::wait_register()?;
    let seq = registration.seq;
    let latch = Arc::clone(&registration.latch);
    cap_waiters().entry(kind.0).or_default().push(CapWaiter {
        seq,
        job_id: registration.job_id,
        latch: registration.latch,
        sink: registration.sink,
    });
    if !still_capped() {
        let _ = latch.fire(seq, FireCause::Wake(WakeCause::Ready));
    }
    drop(latch);
    // Nothing owned lives across the switch (Rule R2).
    Ok(preempt::wait_park(seq))
}

/// Jobs listed as waiting at `kind`'s cap, stale entries included.
#[cfg(test)]
pub(crate) fn cap_waiting(kind: Kind) -> usize {
    cap_waiters().get(&kind.0).map_or(0, Vec::len)
}

/// A job parked on a spec's simulation (T2): a simulated process or
/// connection that answered `Pending`.
struct SimWaiter {
    /// The virtual millisecond that wakes it, or `None` for a wait only a
    /// stop ends (the child waits for input the job will not write).
    deadline: Option<u64>,
    seq: u32,
    job_id: u64,
    latch: Arc<Latch>,
    sink: Arc<dyn GateHook>,
}

impl SimWaiter {
    /// Still waiting on this registration: armed or parked, not fired.
    fn live(&self) -> bool {
        matches!(
            self.latch.state(),
            (seq, Some(LatchState::Armed | LatchState::Parked)) if seq == self.seq
        )
    }

    fn wake(self) {
        let fired = self
            .latch
            .fire(self.seq, FireCause::Wake(WakeCause::Deadline));
        if let Fire::Delivered { was_parked: true } = fired {
            self.sink.woken(self.job_id);
        }
    }
}

/// The jobs parked on a spec's simulation. Empty outside a spec.
static SIM_WAITERS: Mutex<Vec<SimWaiter>> = Mutex::new(Vec::new());

fn sim_waiters() -> std::sync::MutexGuard<'static, Vec<SimWaiter>> {
    SIM_WAITERS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Park the active worker job on the spec's virtual clock until it reaches
/// `deadline` (`advance-time`), or, with `None`, until a stop. A wait on a
/// simulation never reads Windows' clock, so a spec is deterministic. Call
/// inside a host call with no owned value on the frame; a stop while parked
/// never returns.
pub(crate) fn park_on_simulation(deadline: Option<u64>) -> Result<(), WaitRegister> {
    let registration = preempt::wait_register()?;
    let seq = registration.seq;
    let waiter = SimWaiter {
        deadline,
        seq,
        job_id: registration.job_id,
        latch: registration.latch,
        sink: registration.sink,
    };
    let due = {
        let mut waiters = sim_waiters();
        // The clock may have moved since the simulation answered. Read the
        // clock the simulation is asked at, under the list's lock: a step
        // moves the clock before it takes the lock to wake the list, so a
        // waiter either sees the new time here or is in the list it wakes.
        let now = crate::spec::io::simulation_now();
        if deadline.is_some_and(|at| at <= now) {
            Some(waiter)
        } else {
            waiters.push(waiter);
            None
        }
    };
    if let Some(waiter) = due {
        waiter.wake();
    }
    // Nothing owned lives across the switch (Rule R2).
    let _ = preempt::wait_park(seq);
    Ok(())
}

/// The spec's virtual monotonic clock moved to `now`: wake every job
/// parked on the simulation until then. Wakes outside the list's lock, so
/// the scheduler's lock is never taken under it.
pub(crate) fn simulation_time(now: u64) {
    let due: Vec<SimWaiter> = {
        let list = &mut *sim_waiters();
        list.retain(SimWaiter::live);
        let (due, keep) = std::mem::take(list)
            .into_iter()
            .partition(|w| w.deadline.is_some_and(|at| at <= now));
        *list = keep;
        due
    };
    for waiter in due {
        waiter.wake();
    }
}

/// How many jobs are parked on the spec's simulation now: work that only a
/// spec step (`advance-time`, a stop) can move on.
pub(crate) fn parked_on_simulation() -> usize {
    let mut waiters = sim_waiters();
    waiters.retain(SimWaiter::live);
    waiters
        .iter()
        .filter(|w| matches!(w.latch.state().1, Some(LatchState::Parked)))
        .count()
}

/// The longest sleep `System.sleep!` asks for, in milliseconds (about 49.7
/// days): a longer one sleeps this long, so its deadline cannot overflow.
pub(crate) const MAX_SLEEP_MS: u64 = u32::MAX as u64;

/// `System.sleep!(ms)`: refuse outside a task, or park the job until the
/// deadline. Registering marks the run (D7), so the job is never re-run.
fn sleep(ms: u64) -> Result<(), u8> {
    crate::context::check(Effect::Wait).map_err(|_| WrongContext::CODE)?;
    let deadline = Instant::now() + Duration::from_millis(ms.min(MAX_SLEEP_MS));
    // `NotInJob` cannot follow an admitted task, nor `InPreparation`; both
    // would be the wrong context.
    sleep_until(deadline).map_err(|_| WrongContext::CODE)
}

/// Hosted as `roc_wait_sleep` (`platform/WaitHost.roc`): an empty answer
/// once the deadline passed, or the one byte 254 `WrongContext`.
#[unsafe(no_mangle)]
extern "C" fn roc_wait_sleep(ms: u64) -> RocList {
    job_effect(|| match sleep(ms) {
        Ok(()) => RocList::EMPTY,
        Err(code) => {
            preempt::gate_reserve(super::workers::reserve_bytes_for_list(1));
            RocList::try_owned_bytes(&[code]).unwrap_or_else(|| {
                preempt::set_pending_fate(StopCause::OutOfMemory);
                RocList::EMPTY
            })
        }
    })
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use host_policy::context::Context;

    /// What `sleep!` answers from a context that may not wait: 254 and no
    /// wait. Shared with the worker tests that run it in a real job.
    pub(in crate::effects) fn refused_in(context: Context) {
        assert!(!Effect::Wait.permits(context));
        let answer = roc_wait_sleep(60_000);
        assert_eq!(answer.bytes(), [WrongContext::CODE], "{context:?}");
        // SAFETY: A fresh list only this test holds.
        unsafe { answer.release_bytes() };
    }

    #[test]
    fn only_a_worker_task_may_sleep() {
        for context in Context::ALL {
            if context == Context::Task {
                continue;
            }
            std::thread::spawn(move || {
                let _guard = crate::context::stand_in(context);
                refused_in(context);
            })
            .join()
            .unwrap();
        }
    }
}
