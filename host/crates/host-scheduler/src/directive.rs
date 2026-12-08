//! What the scheduler asks `preempt.rs` to do, and what it hears back.
//!
//! The scheduler decides; `preempt.rs` carries the decisions out on fibers
//! and threads. The scheduler's transitions return [`Directive`]s, which the
//! host crate applies outside the scheduler's lock through [`PoolControl`].
//! `preempt.rs` reports what happened on a fiber through [`FiberEvent`],
//! which the host crate feeds back into the scheduler's transition of the
//! same name. This replaces today's `ReleaseActions`, `EvictVictim`,
//! `CancelAction` and `DeadlineAction` with one vocabulary.

use crate::{Attempt, JobId, StopCause, ThreadIndex};

/// How a job that called the wait primitive waits.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WaitMode {
    /// The job leaves its slot, returns unspent credit, and is counted in
    /// the waiting set at what it has charged. The normal case.
    Detached,
    /// The waiting set is at its count cap or its memory cap, so the job
    /// waits where it is: it keeps its slot but still returns unspent
    /// credit. It is woken the same way. Nothing fails.
    InSlot,
}

/// One instruction from the scheduler to `preempt.rs`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Directive {
    /// Start a newly admitted attempt on `thread`'s run queue.
    Start {
        attempt: Attempt,
        thread: ThreadIndex,
    },
    /// A job parked at the memory gate was granted `bytes`: put it back on
    /// its thread's run queue with that credit.
    GrantParked { job: JobId, bytes: u64 },
    /// The scheduler placed a job that called the wait primitive: detach it
    /// from its slot, or let it wait in its slot.
    Wait { job: JobId, mode: WaitMode },
    /// A ready job was re-admitted: resume its fiber on `thread`.
    Resume { job: JobId, thread: ThreadIndex },
    /// Ask `thread`'s running job to yield at its next safe point (a time
    /// slice, a foreground arrival, upkeep).
    Preempt { thread: ThreadIndex },
    /// Stop a running job at its next safe point: set its stop flag and
    /// `want`. It abandons itself at the outermost host-call tail.
    StopRunning { job: JobId, cause: StopCause },
    /// Claim a job that is not running (paused, parked for memory, waiting,
    /// or ready) and hand the claim to the reaper. Constant work on the
    /// calling thread, which may be the UI thread.
    Claim { job: JobId, cause: StopCause },
}

/// Applying directives. Implemented by the host crate over `preempt.rs`'s
/// worker pool. Called outside the scheduler's lock; never blocks, never
/// tears anything down itself.
pub trait PoolControl {
    /// Carry out one directive.
    fn apply(&self, directive: Directive);
}

/// What `preempt.rs` reports about a fiber, under the scheduler's lock.
/// Each variant is a scheduler transition of the same name in
/// `models/worker_scheduler.qnt`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FiberEvent {
    /// The job called the wait primitive for the first time in this
    /// attempt: the run is marked and will never be requeued (D7).
    MarkRun { attempt: Attempt },
    /// The job yielded to wait and its latch was still armed. `charged` is
    /// what it holds after its arena returned its free pages. The
    /// scheduler answers with [`Directive::Wait`].
    EnterWait { attempt: Attempt, charged: u64 },
    /// A waiting job's latch fired with a wake or its deadline. A detached
    /// job joins the ready set; an in-slot job is runnable at once.
    Woken { job: JobId },
    /// The reaper finished tearing an attempt down (`crate::reap`).
    Reaped { attempt: Attempt, cause: StopCause },
}
