//! The per-attempt list of a job's handles: interface 3 of the four fixed
//! in Stage 0b.
//!
//! Abandoned Roc code never runs its decrefs, so a stopped job cannot drop
//! what it holds. Each owner keeps a list of the slots minted for it, as
//! [`SlotRef`]s (slot and generation). On a stop the reaper walks the list
//! and retires each slot that is still live and still the owner's own. The
//! generation matters: a slot the job dropped earlier may by now belong to
//! another job.
//!
//! There are two lists per request, because an evicted, unmarked attempt
//! runs again with the same request:
//!
//! - the request's list ([`crate::slot::Owner::Request`]): the handles the
//!   request carried, transferred at submission. Retired when the request
//!   ends, not when an attempt does.
//! - the attempt's list ([`crate::slot::Owner::Attempt`]): the handles the
//!   attempt minted. Retired when the attempt ends, unless returned in the
//!   answer, which transfers them to the page.
//!
//! Who touches a list: only the job's own fiber while it runs (inside a
//! host call), and only the reaper after the attempt is claimed. The two
//! never overlap, so a list needs no lock.

use crate::slot::Owner;
use crate::token::SlotRef;

/// One owner's list of minted slots. Implemented in this crate by H; the
/// host crate keeps one in each job's run part (host heap, never the arena).
pub trait OwnerLedger {
    /// The owner this list belongs to.
    fn owner(&self) -> Owner;

    /// Record a slot minted for this owner. May compact entries whose slot
    /// has since been freed, so the list stays within twice the kind's
    /// per-owner cap however many handles a long job opens and drops. Must
    /// not allocate from the job's arena.
    fn minted(&mut self, slot: SlotRef);

    /// Forget a slot that left this owner by transfer (sent in an answer).
    fn transferred(&mut self, slot: SlotRef);

    /// Every slot recorded, for the reaper to retire those that are still
    /// live and still this owner's. Empties the list.
    fn drain(&mut self) -> Vec<SlotRef>;
}

/// The result of retiring one recorded slot on a stop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StopRetire {
    /// The slot was live and this owner's: it is now retired.
    Retired,
    /// The generation no longer matches: the slot was freed and perhaps
    /// reused. Nothing changed.
    Stale,
    /// Already retired, or moved: nothing to do.
    NotLive,
}
