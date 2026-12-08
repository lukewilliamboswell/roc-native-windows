//! Host-owned handles for the Windows host.
//!
//! This crate will hold slot states (free, live, moved, retired), tokens,
//! per-attempt ownership, retirement deferred past a batch, and caps. It is a
//! pure core: it has no Win32, starts no thread, reads no clock and owns no
//! global. Its shell (the reserved address range and the `roc_dealloc` hook)
//! is in the host crate.
//!
//! Stage 0b fixed the seams this crate shares with the rest of the host
//! (`docs/internal/h0-host-owned-handles.md`, "The four interfaces"):
//!
//! - [`ledger`]: the per-attempt list of a job's handles.
//! - [`guard`]: the guard around `roc_dealloc` on a worker fiber.
//! - [`reap`]: the reaper's door for retired handles.
//! - [`token`], [`slot`] and [`memory`]: the vocabulary the three share.
//!
//! The types here are the contract only. Workstream H fills in the heap
//! behind them, and models it in `models/host_handles.qnt`.

pub mod guard;
pub mod ledger;
pub mod memory;
pub mod reap;
pub mod slot;
pub mod token;
