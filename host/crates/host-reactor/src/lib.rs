//! The I/O reactor's core for the Windows host.
//!
//! This crate will hold the deadline heap, the register-against-wake latch,
//! and the ownership and cancel state of operations in flight. It is a pure
//! core: it has no Win32, starts no thread, reads no clock and owns no
//! global. Its shell (the completion port loop, posting and `CancelIoEx`) is
//! in the host crate. It is empty until workstream W fills it.
