//! Host-owned handles for the Windows host: a typed heap of resources
//! released through Roc's reference counting.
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

pub mod sync_exports {
    /// Optional observer invoked on `host-handles` table transitions (`handle_table`).
    pub trait TransitionObserver: Send + Sync {
        fn snapshot(&self, model: &str, instance: &str, args: String);
        fn step(&self, model: &str, instance: &str, action: &str, args: String);
    }
}

pub use sync_exports::TransitionObserver;

#[cfg(not(loom))]
static TRANSITION_OBSERVER: std::sync::OnceLock<&'static dyn TransitionObserver> =
    std::sync::OnceLock::new();

/// Register a process-wide observer for `host-handles` transitions.
/// Safe to call multiple times; the first registration wins.
#[cfg(not(loom))]
pub fn set_transition_observer(observer: &'static dyn TransitionObserver) {
    let _ = TRANSITION_OBSERVER.set(observer);
}

#[cfg(loom)]
pub fn set_transition_observer(_observer: &'static dyn TransitionObserver) {}

#[cfg(not(loom))]
pub(crate) fn trace_snapshot(model: &str, instance: &str, args: impl FnOnce() -> String) {
    if let Some(obs) = TRANSITION_OBSERVER.get() {
        obs.snapshot(model, instance, args());
    }
}

#[cfg(loom)]
pub(crate) fn trace_snapshot(_model: &str, _instance: &str, _args: impl FnOnce() -> String) {}

#[cfg(not(loom))]
pub(crate) fn trace_step(model: &str, instance: &str, action: &str, args: impl FnOnce() -> String) {
    if let Some(obs) = TRANSITION_OBSERVER.get() {
        obs.step(model, instance, action, args());
    }
}

#[cfg(loom)]
pub(crate) fn trace_step(
    _model: &str,
    _instance: &str,
    _action: &str,
    _args: impl FnOnce() -> String,
) {
}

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
