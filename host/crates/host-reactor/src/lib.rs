//! The I/O reactor's core for the Windows host.
//!
//! This crate holds the deadline heap, the register-against-wake latch, and
//! the shared wait vocabulary. It is a pure core: it has no Win32, starts no
//! thread, reads no clock and owns no global. Its shell (the completion port
//! loop, posting, `CancelIoEx`, overlapped operations in flight, and the
//! name-resolution and process-exit bridges) is in the host crate
//! (`host/src/effects/reactor.rs` and `host/src/effects/waits.rs`).
//!
//! - [`wait`]: the wait token, latch states, and wake causes shared by every
//!   effect that waits.
//! - [`latch`]: the register-against-wake latch, one atomic word per
//!   attempt.
//! - [`deadline`]: the deadline heap the reactor thread takes its timeout
//!   from.
//! - [`time`]: time as a number.
//!
//! The model is `models/host_reactor.qnt`. The property test in
//! `tests/latch_model.rs` drives the latch with the model's action names
//! and invariants; `loom` checks the latch races under `--cfg loom`.

pub mod deadline;
pub mod latch;
mod sync;
pub mod time;
pub mod wait;
