//! The guard around `roc_dealloc` on a worker fiber: interface 4 of the four
//! fixed in Stage 0b.
//!
//! Retiring a slot is two steps: mark it retired, then push it on the
//! retire stack (and wake the reaper if the stack was empty). A preemption
//! or an abandon between them would leave a slot retired but on no stack,
//! never destroyed. On a worker fiber the retire therefore runs inside the
//! same host-call guard that already protects arena frees (`preempt.rs`,
//! `try_worker_roc_dealloc`): with the depth raised, no clock preemption
//! lands, and a stop is deferred to the outermost tail, after the retire
//! has finished. Stage 0b chose this over making the retire one atomic step
//! that a stop reconciles (`docs/internal/h0-host-owned-handles.md`, point
//! 3).
//!
//! On the page's engine thread there are no fibers, so the guard is the
//! identity.
//!
//! What runs inside the guard must not allocate from the job's arena, take a
//! lock, block, or switch fibers.

/// Running a retire so that no fiber switch, preemption or abandon can land
/// in the middle of it. Implemented by the host crate over `preempt.rs`'s
/// depth guard; called by the `roc_dealloc` hook in `abi.rs`.
pub trait DeallocGuard {
    /// Run `f` with the depth guard raised. The outermost tail may then
    /// yield or abandon, but only after `f` has returned.
    fn without_switch<R>(&self, f: impl FnOnce() -> R) -> R;
}

/// What a drop did to a slot.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Dropped {
    /// The slot was live: it is retired and on the retire stack. If
    /// `wake_reaper`, the stack was empty and the caller wakes the reaper.
    Retired {
        /// The stack was empty before this push.
        wake_reaper: bool,
    },
    /// Marked dropped, in one compare-and-swap; its owner publishes the
    /// drop to the retire stack once nothing can still name the slot: the
    /// page once the engine's batch has been applied (the batch rule), a
    /// job attempt at its next hosted effect or once its answer has been
    /// read (the answer rule), and a stop at once
    /// (`crate::heap`).
    Deferred,
    /// The slot was moved: only the slot is released. The resource lives on
    /// in the slot it moved to.
    SlotOnly,
    /// A request's slot, freed by one attempt: nothing changes. A re-run is
    /// handed the same box; the slot is retired when the request ends.
    Kept,
}
