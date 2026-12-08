//! The reaper: interface 1 of the four fixed in Stage 0b.
//!
//! One reaper thread in the host crate does all teardown, so that neither
//! the UI thread nor a worker thread ever does: a stop claims the job in
//! constant time and hands the claim here. The same thread runs the
//! destructors of retired handles (`host_handles::reap`), so this module and
//! that one are two doors into one thread.
//!
//! For each claimed attempt the reaper works in a fixed order, and no step
//! blocks:
//!
//! 1. Ask the reactor to cancel the attempt's operations in flight
//!    (`host_reactor::ops::OpCancel`). It does not wait for them: each
//!    operation keeps its own reference on what it points at.
//! 2. Retire every handle on the attempt's list that is still live and
//!    still the attempt's own (`host_handles::ledger`). If the request is
//!    over (not requeued), retire the request's handles too.
//! 3. Release the arena wholesale, purging its pages.
//! 4. Delete the fiber. It is not running anywhere and is never resumed, so
//!    deleting it from the reaper's thread is safe; a stopped job's fiber is
//!    never recycled.
//! 5. Report [`crate::directive::FiberEvent::Reaped`] to the scheduler and
//!    the outcome to the page.

use crate::{Attempt, StopCause};

/// A claimed attempt, handed over for teardown.
///
/// `C` is the host crate's claim: the attempt's run part (arena, state,
/// body) and its fiber. The scheduler crate never sees inside it.
#[derive(Debug)]
pub struct ReapOrder<C> {
    /// The attempt being torn down.
    pub attempt: Attempt,
    /// Why it stopped. With [`StopCause::Evict`], an unmarked attempt's
    /// request is requeued and keeps its handles; any other cause ends the
    /// request.
    pub cause: StopCause,
    /// Whether the request ends with this attempt, so its handles are
    /// retired as well as the attempt's.
    pub request_ends: bool,
    /// The host crate's claim.
    pub claim: C,
}

/// Handing a claim to the reaper. Implemented by the host crate.
///
/// `hand_over` is constant work: it pushes the order and wakes the reaper
/// thread. It may be called from any thread, the UI thread included, and
/// never blocks.
pub trait Reaper<C>: Send + Sync {
    /// Queue `order` for teardown.
    fn hand_over(&self, order: ReapOrder<C>);
}
