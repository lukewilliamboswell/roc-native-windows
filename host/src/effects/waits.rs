//! Waiting effects: effects that wait on the outside world park the job's
//! fiber instead of blocking its worker thread
//! (`docs/internal/w0-workers-that-wait.md`). `System.sleep!` is the
//! proving effect: it registers a deadline with the reactor and parks.

use super::preempt::{self, WaitRegister};
use super::reactor;
use host_reactor::wait::{AttemptKey, WaitToken};
use std::time::Instant;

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
