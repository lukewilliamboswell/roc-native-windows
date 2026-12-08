//! Running other programs from the Windows host.
//!
//! This crate will hold command-line quoting, the batch-file rule, the two
//! bounded pipe buffers and the `stderr` setting. It is a pure core: it has
//! no Win32, starts no thread, reads no clock and owns no global. Its shell
//! (`CreateProcessW`, pipes and job objects) is in the host crate. It is
//! empty until workstream P fills it.
