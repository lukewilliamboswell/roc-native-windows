//! Waiting effects: effects that wait on the outside world park the job's
//! fiber instead of blocking its worker thread
//! (`docs/internal/w0-workers-that-wait.md`). `System.sleep!` is the
//! proving effect: it registers a deadline with the reactor and parks.

use super::preempt::{self, StopCause, WaitRegister};
use super::reactor;
use super::workers::job_effect;
use crate::abi::RocList;
use host_policy::context::{Effect, WrongContext};
use host_reactor::wait::{AttemptKey, WaitToken};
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
        Err(code) => RocList::try_owned_bytes(&[code]).unwrap_or_else(|| {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            RocList::EMPTY
        }),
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
