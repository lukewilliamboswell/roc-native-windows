//! The wait primitive: interface 2 of the four fixed in Stage 0b.
//!
//! "Park this job until its token is woken, a deadline passes, or it must
//! stop", plus a wake call. Nothing in it is specific to sockets, and it is
//! not "wait on a set of handles". Every effect that waits (`sleep!`, a
//! connect, a read, a name lookup, a process exit, an open at a handle cap)
//! is built from [`WaitPrimitive::register`], starting its operation, and
//! [`WaitPrimitive::park`].
//!
//! # The protocol
//!
//! Registration and park are two calls so the operation can be started in
//! between, with the token as its completion key. A wake can then arrive
//! before the job has yielded. The latch makes that safe, following the
//! memory gate's early-grant latch (`preempt.rs`, `pending_park_grant`):
//!
//! 1. The job, inside a host call with no owned values on the host frame,
//!    calls `register`. The latch is [`LatchState::Armed`]. The first
//!    registration of a run marks the run (D7): from then on it is never
//!    re-run.
//! 2. The job starts its operation and calls `park`, which yields to the
//!    worker thread's scheduler fiber with the wait reason.
//! 3. The scheduler fiber, after the switch, moves the latch from `Armed` to
//!    [`LatchState::Parked`] in one compare-and-swap. If that fails, the
//!    latch has fired: the job resumes at once and keeps its slot. If it
//!    succeeds, the job is waiting and its slot is released.
//! 4. A waker moves the latch from `Armed` or `Parked` to
//!    [`LatchState::Fired`] in one compare-and-swap. Only the first fire
//!    wins: exactly one wake per registration. A waker that fires a
//!    `Parked` latch hands the job to the scheduler as ready.
//! 5. A stop fires the latch with [`FireCause::Stop`]. A stopped job is
//!    claimed and handed to the reaper; its fiber is never resumed, so
//!    `park` never returns to a stopped job.
//!
//! The token carries a sequence number, so a wake meant for an earlier
//! registration of the same attempt is [`WakeOutcome::Stale`] and changes
//! nothing.

use crate::time::Deadline;

/// The job attempt a wait belongs to. Opaque to the reactor: the host
/// crate maps it to its own job record. It is never reused within a
/// process, so a token outlives its attempt harmlessly.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct AttemptKey(pub u64);

/// One registration of one attempt. A token is unique for the life of the
/// process: a later registration of the same attempt has a later `seq`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct WaitToken {
    /// The attempt that registered.
    pub attempt: AttemptKey,
    /// This attempt's registration count, from 1.
    pub seq: u32,
}

/// Why a parked job resumed. A stop is not among them: a stopped job does
/// not resume.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WakeCause {
    /// Its token was woken: the operation completed, or failed, or the
    /// thing it waited for became available.
    Ready,
    /// The registration's deadline passed first.
    Deadline,
}

/// What fired a latch.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FireCause {
    /// The job resumes with this cause.
    Wake(WakeCause),
    /// The job is being stopped (cancel, timeout or shutdown). It is claimed
    /// and handed to the reaper.
    Stop,
}

/// The states of one registration's latch. Exactly one transition into
/// [`LatchState::Fired`] happens per registration.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LatchState {
    /// Registered; the job has not yet yielded.
    Armed,
    /// The job has yielded and holds no slot while it waits.
    Parked,
    /// Fired. If it fired while `Armed`, the job resumes without leaving its
    /// slot.
    Fired(FireCause),
}

/// The result of a wake call.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WakeOutcome {
    /// This call fired the latch.
    Delivered,
    /// Another wake, the deadline or a stop fired it first. Nothing changed.
    AlreadyFired,
    /// The token names an earlier registration, or an attempt that has
    /// ended. Nothing changed.
    Stale,
}

/// Why a registration was refused. Each maps to a typed answer to Roc
/// (job effect answer codes 32 to 47, `docs/internal/allocations.adoc`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WaitRefused {
    /// Not called from a worker job (D8). Answers 254 `WrongContext`.
    NotInJob,
    /// Called from a preparation, whose answer must depend on its input
    /// alone (G6). Answers 254 `WrongContext`.
    InPreparation,
    /// The attempt already has a registration that has not fired. A job
    /// waits on one thing at a time (`wait_any` is a later addition).
    AlreadyRegistered,
}

/// Parking the calling job. Implemented by the host crate over
/// `preempt.rs`; called only by host effect code on a worker fiber.
///
/// Both methods must be called inside a host call (the depth guard is
/// raised) with no owned value on the host frame (`preempt.rs` Rule R2),
/// because `park` switches fibers and a stop may claim the job while it is
/// switched out.
pub trait WaitPrimitive {
    /// Register the calling job's next wait, with an optional deadline.
    ///
    /// Marks the run on its first call (D7). Does not yield.
    fn register(&self, deadline: Option<Deadline>) -> Result<WaitToken, WaitRefused>;

    /// Park the calling job until `token` is woken or its deadline passes.
    ///
    /// Returns at once if the latch fired before the yield. Never returns
    /// if the job is stopped while parked. `token` must be the calling
    /// job's current registration.
    fn park(&self, token: WaitToken) -> WakeCause;
}

/// Waking a parked job. Implemented by the host crate; called from any
/// thread: the reactor thread on a completion, the reaper when it frees a
/// slot a job waits for (handle caps, H7), or a test.
///
/// A wake never blocks and never runs job code. It fires the latch and, if
/// the job had parked, tells the scheduler the job is ready.
pub trait Waker: Send + Sync {
    /// Fire `token`'s latch with [`WakeCause::Ready`].
    fn wake(&self, token: WaitToken) -> WakeOutcome;
}
