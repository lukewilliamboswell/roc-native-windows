//! The reserved address range, behind a small trait so the core can be
//! tested over plain memory.
//!
//! One reservation holds a range per kind of 16-byte slots (a refcount word
//! and a token). `roc_dealloc` recognises a slot with one subtract and one
//! compare against the reservation, before the job-arena check and with no
//! lock, and derives the kind and index from the offset. Slots cost address
//! space only until a kind's range is committed, which happens in steps as
//! the kind's slots are first used.

use crate::token::Kind;

/// The bytes of one slot: Roc's refcount word, then the token Roc reads as
/// the payload of its `Box(U64)`.
pub const SLOT_BYTES: usize = 16;

/// Slots in one kind's range of the reservation. Every kind has a range of
/// the same size, so the kind is the offset shifted right. The token can
/// address more (`crate::token::SLOTS_PER_KIND`); a kind's global cap is at
/// most this.
pub const RANGE_SLOTS_PER_KIND: u32 = 1 << 20;

/// Bytes of address space one kind's range takes: 16 MiB.
pub const RANGE_BYTES_PER_KIND: usize = RANGE_SLOTS_PER_KIND as usize * SLOT_BYTES;

/// The whole reservation, a range for each of the 256 kind numbers: 4 GiB
/// of address space, none of it committed until used.
pub const RESERVATION_BYTES: usize = RANGE_BYTES_PER_KIND * 256;

/// Committing a kind's range failed (the commit limit was reached). The
/// open that needed the slot answers the cap error.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CommitFailed;

/// The reserved range. Implemented by the host crate over `VirtualAlloc`,
/// and by tests over an ordinary allocation.
pub trait SlotMemory: Send + Sync {
    /// The address of the first byte of the reservation.
    fn base(&self) -> usize;

    /// The reservation's length in bytes.
    fn len(&self) -> usize;

    /// Whether the reservation is empty. Never true once the host reserved
    /// its range.
    fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Make the first `slots` slots of `kind`'s range readable and
    /// writable. Idempotent; never shrinks.
    fn commit(&self, kind: Kind, slots: u32) -> Result<(), CommitFailed>;
}
