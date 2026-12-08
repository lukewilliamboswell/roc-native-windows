//! The I/O reactor's core for the Windows host.
//!
//! This crate will hold the deadline heap, the register-against-wake latch,
//! and the ownership and cancel state of operations in flight. It is a pure
//! core: it has no Win32, starts no thread, reads no clock and owns no
//! global. Its shell (the completion port loop, posting, `CancelIoEx`, and
//! the name-resolution and process-exit bridges) is in the host crate.
//!
//! Stage 0b fixed the seams this crate shares with the rest of the host
//! (`docs/internal/w0-workers-that-wait.md`, "The four interfaces"):
//!
//! - [`wait`]: the wait primitive, "park this job until its token is woken,
//!   a deadline passes, or it must stop", plus the wake call. It is the only
//!   way host code waits on a job's behalf.
//! - [`ops`]: what an operation in flight owns, and how the shell is asked
//!   to cancel one.
//! - [`time`]: time as a number.
//!
//! The types here are the contract only. Workstream W fills in the latch,
//! the deadline heap and the operation ledger behind them, and models them
//! in `models/host_reactor.qnt`.

pub mod ops;
pub mod time;
pub mod wait;
