//! Worker job scheduling for the Windows host.
//!
//! This crate holds admission, memory, eviction and slices, and the jobs
//! that wait on the outside world: the active set, the detached waiting
//! set with its memory pool, the ready set and its re-admission
//! ([`scheduler`]). `wait_model.rs` drives it with the model's action names
//! and checks its invariants. It is a pure core: it has no Win32, starts no thread, reads no clock and
//! owns no global. Its shell (the low-memory notification and the
//! observatory adapter) is in the host crate's `effects/scheduler.rs`.
//!
//! Stage 0b fixed the seams this crate shares with the rest of the host
//! (`docs/internal/w0-workers-that-wait.md`, "The four interfaces"):
//!
//! - [`directive`]: what the scheduler asks `preempt.rs` to do, and what
//!   `preempt.rs` reports back.
//! - [`reap`]: the reaper, which tears a stopped job down off the UI thread
//!   and off the job's worker thread.
//!
//! [`stream`] is a streaming task's delivery queue: the bounded buffer of
//! updates a job emitted and the page has not read, and the producer's wait
//! when it is full. Its model is `models/stream_delivery.qnt`.
//!
//! The types here are the contract only. The model is
//! `models/worker_scheduler.qnt`; its action names are the names of this
//! crate's public transitions.

pub mod directive;
pub mod reap;
pub mod scheduler;
pub mod stream;
#[cfg(test)]
mod stream_model;
#[cfg(test)]
mod wait_model;

/// A worker request, by the engine's effect id. A request outlives its
/// attempts: an unmarked job that is evicted runs again under the same id.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct JobId(pub u32);

/// One run of a request. A later attempt of the same request has a larger
/// number, so a report from an earlier attempt is recognised as stale.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Attempt {
    /// The request this attempt runs.
    pub job: JobId,
    /// Counts from 0 for the first attempt.
    pub generation: u64,
}

/// A dedicated worker thread, by its index in `0..worker_threads`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ThreadIndex(pub usize);

/// Why an admitted job is being stopped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StopCause {
    /// The page cancelled it (`on_cancel: Stop`), or a cancelled `Finish`
    /// job did not fit.
    Cancel,
    /// Its deadline passed.
    Timeout,
    /// Evicted for memory. An unmarked attempt is requeued and runs again;
    /// a marked one (D7) is abandoned with the `Interrupted` fault.
    Evict,
    /// The host is shutting the pool down.
    Shutdown,
}
