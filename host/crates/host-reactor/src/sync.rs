//! The shared types the lock-free protocols use, switched to `loom`'s under
//! `--cfg loom` so `loom` can explore their interleavings
//! (`docs/contributing.adoc`, "Host crates"). Nothing else in the crate
//! names `std::sync::Arc` or `std::sync::atomic` directly.

#[cfg(loom)]
pub(crate) use loom::sync::Arc;
#[cfg(loom)]
pub(crate) use loom::sync::atomic::{AtomicU64, Ordering};

#[cfg(not(loom))]
pub(crate) use std::sync::Arc;
#[cfg(not(loom))]
pub(crate) use std::sync::atomic::{AtomicU64, Ordering};
