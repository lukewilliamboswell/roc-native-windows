//! Running other programs from the Windows host.
//!
//! This crate holds command-line quoting, the batch-file rule, the two
//! bounded pipe buffers and the `stderr` setting. It is a pure core: it has
//! no Win32, starts no thread, reads no clock and owns no global. Its shell
//! (`CreateProcessW`, the handle list, pipes and job objects) is in the host
//! crate. Nothing here starts a process.

pub mod quote;

pub use quote::{QuoteError, command_line};
