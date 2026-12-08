//! Worker job scheduling for the Windows host.
//!
//! This crate holds admission, memory, eviction and slices, and the jobs
//! that wait on the outside world: the active set, the detached waiting
//! set with its memory pool, the ready set and its re-admission
//! ([`scheduler`]). `wait_model.rs` drives it with the model's action names
//! and checks its invariants. It is a pure core: it has no Win32, starts no
//! thread, reads no clock and owns no global. Its shell (the low-memory
//! notification and the observatory adapter) is in the host crate's
//! `effects/scheduler.rs`.
//!
//! [`stream`] is a streaming task's delivery queue: the bounded buffer of
//! updates a job emitted and the page has not read, and the producer's wait
//! when it is full. Its model is `models/stream_delivery.qnt`.
//!
//! The scheduler model is `models/worker_scheduler.qnt`; its action names
//! match the public transitions of [`scheduler`].

pub mod scheduler;
pub mod stream;
#[cfg(test)]
mod stream_model;
#[cfg(test)]
mod wait_model;
