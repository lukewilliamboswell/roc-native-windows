//! TCP and TLS connection state for the Windows host.
//!
//! This crate holds read and write chunking, connect and I/O timeout
//! budgets, the StartTLS guard on buffered plaintext, and a connection's
//! close states. It is a pure core: it has no Win32, starts no thread, reads
//! no clock and owns no global. It does no I/O: it is given bytes and
//! returns bytes and decisions. Its shell (Winsock overlapped calls,
//! SChannel, certificate chain building) is in the host crate.

pub mod budget;
pub mod conn;
pub mod io;
pub mod pem;
