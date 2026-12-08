//! Tokens: `generation | kind | index`, checked on every use.
//!
//! Roc passes tokens by value, in batches and to hosted calls, so a token
//! can outlive its slot. A stale token fails the generation check; a token
//! of another kind fails the kind check.
//!
//! The layout keeps the kind in bits 16 to 23, where it is today
//! (`files.rs`, `next_token`), so `FileInternal.handle_kind` and the
//! engine's view of a token do not change:
//!
//! | Bits  | Field                       |
//! |-------|-----------------------------|
//! | 0–15  | slot index, low 16 bits     |
//! | 16–23 | kind                        |
//! | 24–31 | slot index, high 8 bits     |
//! | 32–63 | generation                  |
//!
//! The index is 24 bits wide (16,777,216 slots per kind). Kind 0 is never
//! a kind, so no valid token is 0. Generations start at 1 and wrap after
//! 2^32 reuses of one slot.

/// A kind of host-owned resource: a byte, from the allocation table's
/// handle kind numbers (`docs/internal/allocations.adoc`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Kind(pub u8);

/// A handle token as Roc holds it inside its `Box(U64)`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Token(pub u64);

/// Bits of the slot index below the kind field.
pub const INDEX_LOW_BITS: u32 = 16;
/// Where the kind field starts.
pub const KIND_SHIFT: u32 = 16;
/// Bits of the slot index above the kind field.
pub const INDEX_HIGH_BITS: u32 = 8;
/// Where the high bits of the slot index start.
pub const INDEX_HIGH_SHIFT: u32 = 24;
/// Where the generation starts.
pub const GENERATION_SHIFT: u32 = 32;
/// The number of slots a kind can address.
pub const SLOTS_PER_KIND: u32 = 1 << (INDEX_LOW_BITS + INDEX_HIGH_BITS);

/// One slot, as the per-attempt list and the retire path name it: enough
/// to tell whether the slot still holds the same resource.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SlotRef {
    /// The slot's kind.
    pub kind: Kind,
    /// The slot's index within its kind, below [`SLOTS_PER_KIND`].
    pub index: u32,
    /// The generation the slot had when this reference was taken.
    pub generation: u32,
}
