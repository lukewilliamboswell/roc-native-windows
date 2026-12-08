//! TCP and TLS connection state for the Windows host.
//!
//! This crate will hold read and write chunking, timeout budgets, the
//! StartTLS guard on buffered plaintext, and close states. It is a pure core:
//! it is given bytes and returns bytes and decisions, with no Win32, no
//! thread, no clock and no global. Its shell (Winsock and SChannel) is in the
//! host crate. It is empty until workstream N fills it.
