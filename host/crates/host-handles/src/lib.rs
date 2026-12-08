//! Host-owned handles for the Windows host.
//!
//! This crate will hold slot states (free, live, moved, retired), tokens,
//! per-attempt ownership, retirement deferred past a batch, and caps. It is a
//! pure core: it has no Win32, starts no thread, reads no clock and owns no
//! global. Its shell (the reserved address range and the `roc_dealloc` hook)
//! is in the host crate. It is empty until workstream H fills it.
