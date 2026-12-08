//! Host-owned handles for the Windows host: a typed heap of resources
//! released through Roc's reference counting
//! (`docs/internal/h0-host-owned-handles.md`).
//!
//! The crate is a pure core: it has no Win32, starts no thread, reads no
//! clock and owns no global. Its shell (the reserved address range, the
//! `roc_dealloc` hook and the reaper thread) is in the host crate.
//!
//! - [`token`]: `generation | kind | index`, checked on every use.
//! - [`table`]: one kind's slots, owners and resources, and its caps.
//! - [`heap`]: the registered kinds, the lock-free drop, publication past
//!   the engine's batch and a job's answer, and the retire stack.
//! - [`ledger`]: the per-owner lists retired when an owner ends.
//! - [`guard`], [`reap`], [`memory`], [`slot`]: the seams shared with the
//!   rest of the host, fixed in Stage 0b.
//!
//! Modelled by `models/host_handles.qnt`; `tests/model.rs` drives the core
//! with the model's actions and invariants, and `tests/loom.rs` checks the
//! lock-free protocols under `--cfg loom`.

mod cell;
pub mod guard;
pub mod heap;
pub mod ledger;
pub mod memory;
pub mod reap;
pub mod slot;
mod sync;
pub mod table;
pub mod token;
