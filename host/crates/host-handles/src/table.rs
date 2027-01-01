//! One kind's slots: the typed half of the metadata (owner and resource)
//! behind the kind's lock, beside the lock-free cells.
//!
//! The lock guards minting, use, transfer and freeing. It is never taken by
//! a drop: `roc_dealloc` changes only a cell's word ([`crate::heap::Heap`]).

use crate::cell::{self, CARRIED, Cell, Cells, FREE, LIVE, MOVED, PAGE, RELEASED, RETIRED, pack};
use crate::memory::{SlotMemory, commit_slots_for};
use crate::slot::{Destroy, KindSpec, Owner, Sharing};
use crate::sync::{AtomicU64, Mutex, MutexGuard, Ordering};
use crate::token::{Kind, SlotRef, Token};
use std::collections::HashMap;
use std::sync::Arc;

/// Why an open, a send or an answer got no slot. Answers job effect code
/// 49 (`AtCap`) or worker job failure 24 (`HandleUnavailable`).
#[derive(Debug, PartialEq, Eq)]
pub enum Refused<T> {
    /// The kind's global cap or the owner's cap is reached (live plus
    /// retired). `pending` says retirements are on their way to the
    /// reaper that free room under every cap the owner is at, so an
    /// opening job may wait for the reaper (H7). The resource is handed
    /// back.
    AtCap {
        /// Whether retired slots, on the retire stack or being destroyed,
        /// will free room for the owner: any for the global cap, the
        /// owner's own for its per-owner cap. A dropped box its owner has
        /// yet to publish does not count: nothing promises it will be.
        pending: bool,
        /// The cap that refused: the kind's global cap when that is
        /// reached, otherwise the owner's.
        limit: u32,
        /// The resource that found no slot.
        resource: T,
    },
}

/// Why a token did not name a usable resource.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unusable {
    /// The token's kind is not this kind.
    WrongKind,
    /// The slot was freed, reused, or never minted: the generation does not
    /// match.
    Stale,
    /// The resource moved to another slot when it was sent (D5), or was
    /// retired. Answers job effect code 48 (`Closed`).
    Closed,
    /// The resource belongs to another owner than the caller.
    NotYours,
}

struct Held<T> {
    resource: Option<T>,
    owner: Owner,
}

struct Meta<T> {
    held: Vec<Held<T>>,
    free: Vec<u32>,
    /// Live plus retired resources.
    count: u32,
    owners: HashMap<Owner, u32>,
    committed: u32,
}

/// The counts of a kind, for the live-resource report.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Counts {
    /// Live plus retired resources: what the caps count.
    pub resources: u32,
    /// Retired resources, on their way to the reaper.
    pub retired: u32,
    /// Slots in use: live, retired, moved and released.
    pub slots: u32,
}

/// The typed table of one kind.
pub struct KindTable<T> {
    spec: KindSpec,
    cells: Cells,
    meta: Mutex<Meta<T>>,
    memory: Arc<dyn SlotMemory>,
    resource_bytes: AtomicU64,
}

impl<T: Destroy + Send + 'static> KindTable<T> {
    /// An empty table for `spec`, over `memory`.
    pub fn new(spec: KindSpec, memory: Arc<dyn SlotMemory>) -> Self {
        Self {
            spec,
            cells: Cells::new(),
            meta: Mutex::new(Meta {
                held: Vec::new(),
                free: Vec::new(),
                count: 0,
                owners: HashMap::new(),
                committed: 0,
            }),
            memory,
            resource_bytes: AtomicU64::new(0),
        }
    }

    /// The kind's declaration.
    pub fn spec(&self) -> KindSpec {
        self.spec
    }

    fn lock(&self) -> MutexGuard<'_, Meta<T>> {
        self.meta
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    fn capped(&self, meta: &Meta<T>, owner: Owner, adding: u32) -> bool {
        meta.count.saturating_add(adding) > self.spec.global_cap
            || (owner != Owner::Page
                && meta
                    .owners
                    .get(&owner)
                    .copied()
                    .unwrap_or(0)
                    .saturating_add(adding)
                    > self.spec.per_owner_cap)
    }

    /// Whether retirements on their way to the reaper free room for
    /// `owner` to take `adding` more under every cap it is at
    /// (`models/host_handles.qnt`, `pendingFor`). Holds the lock, so the
    /// owners of retired slots are stable.
    fn pending_for(&self, meta: &Meta<T>, owner: Owner, adding: u32) -> bool {
        let global = meta.count.saturating_add(adding) > self.spec.global_cap;
        let own = owner != Owner::Page
            && meta
                .owners
                .get(&owner)
                .copied()
                .unwrap_or(0)
                .saturating_add(adding)
                > self.spec.per_owner_cap;
        let (mut any, mut mine) = (false, false);
        for index in 0..self.cells.used() {
            let retired = self
                .cells
                .get(index)
                .is_some_and(|c| cell::state(c.word.load(Ordering::Acquire)) == RETIRED);
            if retired {
                any = true;
                mine |= meta.held[index as usize].owner == owner;
                if mine {
                    break;
                }
            }
        }
        (!global || any) && (!own || mine)
    }

    /// Whether `owner` may take `adding` more slots of this kind now.
    pub fn has_room(&self, owner: Owner, adding: u32) -> bool {
        !self.capped(&self.lock(), owner, adding)
    }

    fn flags_for(owner: Owner) -> u8 {
        match owner {
            Owner::Page => PAGE,
            Owner::Request(_) => CARRIED,
            Owner::Attempt(_) => 0,
        }
    }

    /// Take a free slot, or bring a new one into use. Holds the lock.
    fn take_slot(&self, meta: &mut Meta<T>) -> Option<u32> {
        if let Some(index) = meta.free.pop() {
            return Some(index);
        }
        let next = self.cells.used();
        if next >= meta.committed {
            let slots = commit_slots_for(next);
            self.memory.commit(self.spec.kind, slots).ok()?;
            meta.committed = slots;
        }
        let index = self.cells.grow()?;
        meta.held.push(Held {
            resource: None,
            owner: Owner::Page,
        });
        Some(index)
    }

    fn place(&self, meta: &mut Meta<T>, index: u32, owner: Owner, resource: T) -> Token {
        let cell = self.cell(index);
        let generation = cell::generation(cell.word.load(Ordering::Acquire));
        meta.held[index as usize] = Held {
            resource: Some(resource),
            owner,
        };
        meta.count += 1;
        *meta.owners.entry(owner).or_default() += 1;
        cell.word.store(
            pack(generation, Self::flags_for(owner), LIVE),
            Ordering::Release,
        );
        Token::new(self.spec.kind, index, generation)
    }

    fn cell(&self, index: u32) -> &Cell {
        self.cells.get(index).expect("a slot in use has a cell")
    }

    /// Open: put `resource` in a fresh slot owned by `owner`. Refused at a
    /// cap, or when the reservation cannot be committed.
    pub fn mint(&self, owner: Owner, resource: T) -> Result<Token, Refused<T>> {
        let mut meta = self.lock();
        if self.capped(&meta, owner, 1) {
            let limit = if meta.count.saturating_add(1) > self.spec.global_cap {
                self.spec.global_cap
            } else {
                self.spec.per_owner_cap
            };
            let pending = self.pending_for(&meta, owner, 1);
            drop(meta);
            let kind = self.spec.kind.0;
            crate::trace_step(
                "handle_table",
                &format!("kind-{kind}"),
                "mintRefused",
                || format!("{limit}"),
            );
            return Err(Refused::AtCap {
                pending,
                limit,
                resource,
            });
        }
        let Some(index) = self.take_slot(&mut meta) else {
            drop(meta);
            let limit = self.spec.global_cap;
            let kind = self.spec.kind.0;
            crate::trace_step(
                "handle_table",
                &format!("kind-{kind}"),
                "mintRefused",
                || format!("{limit}"),
            );
            return Err(Refused::AtCap {
                pending: false,
                limit,
                resource,
            });
        };
        let token = self.place(&mut meta, index, owner, resource);
        drop(meta);
        let kind = self.spec.kind.0;
        let owner_code = match owner {
            Owner::Page => 0,
            Owner::Request(_) => 1,
            Owner::Attempt(_) => 2,
        };
        crate::trace_step("handle_table", &format!("kind-{kind}"), "mint", || {
            format!("{} {kind} {owner_code}", token.index())
        });
        Ok(token)
    }

    /// Check that `token` names a live resource of this kind whose owner
    /// `allowed` accepts. A slot whose box Roc dropped is still live until
    /// its owner publishes the drop (the batch and answer rules).
    fn check(
        &self,
        meta: &Meta<T>,
        token: Token,
        allowed: &dyn Fn(Owner) -> bool,
    ) -> Result<(), Unusable> {
        if token.kind() != self.spec.kind {
            return Err(Unusable::WrongKind);
        }
        let Some(cell) = self.cells.get(token.index()) else {
            return Err(Unusable::Stale);
        };
        let word = cell.word.load(Ordering::Acquire);
        if cell::generation(word) != token.generation() {
            return Err(Unusable::Stale);
        }
        match cell::state(word) {
            LIVE => {}
            FREE => return Err(Unusable::Stale),
            _ => return Err(Unusable::Closed),
        }
        if !allowed(meta.held[token.index() as usize].owner) {
            return Err(Unusable::NotYours);
        }
        Ok(())
    }

    /// Whether `token` is usable by an owner `allowed` accepts.
    pub fn usable(&self, token: Token, allowed: &dyn Fn(Owner) -> bool) -> Result<(), Unusable> {
        self.check(&self.lock(), token, allowed)
    }

    /// Use the resource behind `token`, under the kind's lock.
    pub fn with<R>(
        &self,
        token: Token,
        allowed: &dyn Fn(Owner) -> bool,
        f: impl FnOnce(&mut T) -> R,
    ) -> Result<R, Unusable> {
        let mut meta = self.lock();
        self.check(&meta, token, allowed)?;
        let resource = meta.held[token.index() as usize]
            .resource
            .as_mut()
            .expect("a live slot holds its resource");
        Ok(f(resource))
    }

    /// Who owns the slot of `token`, if it is in use at that generation.
    pub fn owner(&self, slot: SlotRef) -> Option<Owner> {
        let meta = self.lock();
        let cell = self.cells.get(slot.index)?;
        let word = cell.word.load(Ordering::Acquire);
        (cell::generation(word) == slot.generation && cell::state(word) != FREE)
            .then(|| meta.held[slot.index as usize].owner)
    }

    /// Send: give `to` its own slot on the resource behind `token`. A
    /// shared kind copies access (`share` clones it) and leaves the
    /// sender's slot alone; an exclusive kind moves the resource and kills
    /// the sender's slot for good. Refused, with nothing changed, when the
    /// token is not usable or `to` is at its cap.
    pub fn send(
        &self,
        token: Token,
        allowed: &dyn Fn(Owner) -> bool,
        to: Owner,
        share: impl FnOnce(&T) -> T,
    ) -> Result<Token, SendRefused> {
        let mut meta = self.lock();
        self.check(&meta, token, allowed)
            .map_err(SendRefused::Unusable)?;
        let index = token.index();
        let resource = match self.spec.sharing {
            Sharing::Shared => {
                if self.capped(&meta, to, 1) {
                    return Err(SendRefused::AtCap);
                }
                share(meta.held[index as usize].resource.as_ref().expect("live"))
            }
            Sharing::Exclusive => {
                // The resource leaves the sender, so the global count does
                // not change; only the receiver's cap applies.
                let from = meta.held[index as usize].owner;
                let receiver = meta.owners.get(&to).copied().unwrap_or(0);
                if to != Owner::Page && receiver >= self.spec.per_owner_cap {
                    return Err(SendRefused::AtCap);
                }
                let Some(fresh) = self.take_slot(&mut meta) else {
                    return Err(SendRefused::AtCap);
                };
                let cell = self.cell(index);
                let mut word = cell.word.load(Ordering::Acquire);
                loop {
                    // A publish of a dropped box may have retired it since
                    // the check: then it is no longer the sender's to give.
                    if cell::state(word) != LIVE {
                        meta.free.push(fresh);
                        return Err(SendRefused::Unusable(Unusable::Closed));
                    }
                    let next = pack(cell::generation(word), cell::flags(word) & !CARRIED, MOVED);
                    match cell.word.compare_exchange_weak(
                        word,
                        next,
                        Ordering::AcqRel,
                        Ordering::Acquire,
                    ) {
                        Ok(_) => break,
                        Err(now) => word = now,
                    }
                }
                let resource = meta.held[index as usize].resource.take().expect("live");
                meta.count -= 1;
                if let Some(n) = meta.owners.get_mut(&from) {
                    *n -= 1;
                    if *n == 0 {
                        meta.owners.remove(&from);
                    }
                }
                let sent = self.place(&mut meta, fresh, to, resource);
                drop(meta);
                let kind = self.spec.kind.0;
                let owner_code = match to {
                    Owner::Page => 0,
                    Owner::Request(_) => 1,
                    Owner::Attempt(_) => 2,
                };
                crate::trace_step("handle_table", &format!("kind-{kind}"), "send", || {
                    format!("{} {kind} {owner_code}", sent.index())
                });
                return Ok(sent);
            }
        };
        let Some(fresh) = self.take_slot(&mut meta) else {
            drop(meta);
            let kind = self.spec.kind.0;
            let owner_code = match to {
                Owner::Page => 0,
                Owner::Request(_) => 1,
                Owner::Attempt(_) => 2,
            };
            crate::trace_step(
                "handle_table",
                &format!("kind-{kind}"),
                "sendRefused",
                || format!("{} {kind} {owner_code}", token.index()),
            );
            return Err(SendRefused::AtCap);
        };
        let sent = self.place(&mut meta, fresh, to, resource);
        drop(meta);
        let kind = self.spec.kind.0;
        let owner_code = match to {
            Owner::Page => 0,
            Owner::Request(_) => 1,
            Owner::Attempt(_) => 2,
        };
        crate::trace_step("handle_table", &format!("kind-{kind}"), "send", || {
            format!("{} {kind} {owner_code}", sent.index())
        });
        Ok(sent)
    }

    /// Charge `bytes` of the resources' own buffers against the kind's
    /// byte cap. False, with nothing charged, past the cap.
    pub fn charge_bytes(&self, bytes: u64) -> bool {
        self.resource_bytes
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |held| {
                held.checked_add(bytes)
                    .filter(|&n| n <= self.spec.resource_byte_cap)
            })
            .is_ok()
    }

    /// Credit `bytes` charged by [`KindTable::charge_bytes`].
    pub fn credit_bytes(&self, bytes: u64) {
        self.resource_bytes.fetch_sub(bytes, Ordering::AcqRel);
    }
}

/// Why a send moved nothing.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SendRefused {
    /// The token did not name a usable resource.
    Unusable(Unusable),
    /// The receiver is at its cap.
    AtCap,
}

/// What the heap and its reaper need of a kind, without its type.
pub trait KindOps: Send + Sync {
    /// The kind's declaration.
    fn spec(&self) -> KindSpec;
    #[doc(hidden)]
    fn cells(&self) -> &Cells;
    /// Who owns slot `index`. Takes the kind's lock.
    fn owner_of(&self, index: u32) -> Owner;
    /// Destroy the resource of a retired slot, or nothing for a released
    /// one, then free the slot with its generation bumped. The reaper's
    /// alone. Answers whether a resource was destroyed.
    fn reap(&self, index: u32) -> bool;
    /// The kind's counts.
    fn counts(&self) -> Counts;
    /// Whether `token` is usable by an owner `allowed` accepts.
    fn check_usable(&self, token: Token, allowed: &dyn Fn(Owner) -> bool) -> Result<(), Unusable>;
    /// Whether `owner` may take `adding` more slots of this kind now.
    fn room_for(&self, owner: Owner, adding: u32) -> bool;
    /// Move the resource behind `token` to a fresh slot owned by `to`, as
    /// [`KindTable::send`] does for an exclusive kind. A shared kind's
    /// resource cannot be copied without its type: refused as
    /// [`Unusable::WrongKind`].
    fn move_to(
        &self,
        token: Token,
        allowed: &dyn Fn(Owner) -> bool,
        to: Owner,
    ) -> Result<Token, SendRefused>;
}

impl<T: Destroy + Send + 'static> KindOps for KindTable<T> {
    fn spec(&self) -> KindSpec {
        self.spec
    }

    fn cells(&self) -> &Cells {
        &self.cells
    }

    fn owner_of(&self, index: u32) -> Owner {
        self.lock().held[index as usize].owner
    }

    fn reap(&self, index: u32) -> bool {
        let cell = self.cell(index);
        let (resource, owner) = {
            let mut meta = self.lock();
            let word = cell.word.load(Ordering::Acquire);
            let held = &mut meta.held[index as usize];
            match cell::state(word) {
                RETIRED => (held.resource.take(), held.owner),
                RELEASED => (None, held.owner),
                other => panic!("the reaper was handed a slot in state {other}"),
            }
        };
        let destroyed = resource.is_some();
        // The destructor runs outside the lock; the slot is freed only
        // once it has finished.
        if let Some(resource) = resource {
            Box::new(resource).destroy();
        }
        let mut meta = self.lock();
        let word = cell.word.load(Ordering::Acquire);
        cell.word.store(
            pack(cell::next_generation(cell::generation(word)), 0, FREE),
            Ordering::Release,
        );
        meta.free.push(index);
        if destroyed {
            meta.count -= 1;
            if let Some(n) = meta.owners.get_mut(&owner) {
                *n -= 1;
                if *n == 0 {
                    meta.owners.remove(&owner);
                }
            }
        }
        drop(meta);
        if destroyed {
            let kind = self.spec.kind.0;
            let owner_code = match owner {
                Owner::Page => 0,
                Owner::Request(_) => 1,
                Owner::Attempt(_) => 2,
            };
            crate::trace_step(
                "handle_table",
                &format!("kind-{kind}"),
                "releaseUnsent",
                || format!("{index} {kind} {owner_code}"),
            );
        }
        destroyed
    }

    fn check_usable(&self, token: Token, allowed: &dyn Fn(Owner) -> bool) -> Result<(), Unusable> {
        self.usable(token, allowed)
    }

    fn room_for(&self, owner: Owner, adding: u32) -> bool {
        self.has_room(owner, adding)
    }

    fn move_to(
        &self,
        token: Token,
        allowed: &dyn Fn(Owner) -> bool,
        to: Owner,
    ) -> Result<Token, SendRefused> {
        match self.spec.sharing {
            Sharing::Exclusive => self.send(token, allowed, to, |_| {
                unreachable!("an exclusive kind moves its resource")
            }),
            Sharing::Shared => Err(SendRefused::Unusable(Unusable::WrongKind)),
        }
    }

    fn counts(&self) -> Counts {
        let meta = self.lock();
        let mut counts = Counts {
            resources: meta.count,
            ..Counts::default()
        };
        for index in 0..self.cells.used() {
            let word = self.cell(index).word.load(Ordering::Acquire);
            match cell::state(word) {
                FREE => {}
                RETIRED => {
                    counts.retired += 1;
                    counts.slots += 1;
                }
                _ => counts.slots += 1,
            }
        }
        counts
    }
}

/// The kind a table serves.
pub fn kind_of(ops: &dyn KindOps) -> Kind {
    ops.spec().kind
}

#[cfg(all(test, not(loom)))]
mod tests {
    use super::*;
    use crate::memory::NoMemory;
    use crate::slot::{AttemptKey, RequestKey};

    #[derive(Debug)]
    struct Dummy;
    impl Destroy for Dummy {
        fn destroy(self: Box<Self>) {}
    }

    #[test]
    fn exclusive_send_removes_zero_count_owner_entries() {
        let table = KindTable::new(
            KindSpec {
                kind: Kind(9),
                global_cap: 8,
                per_owner_cap: 4,
                sharing: Sharing::Exclusive,
                resource_byte_cap: 0,
            },
            Arc::new(NoMemory),
        );
        let mut token = table.mint(Owner::Page, Dummy).expect("mint on page");
        for i in 1..=100u64 {
            let req = Owner::Request(RequestKey(i));
            token = table
                .send(token, &|o| o == Owner::Page, req, |_| unreachable!())
                .expect("move page -> request");
            assert!(!table.lock().owners.contains_key(&Owner::Page));
            assert_eq!(table.lock().owners.len(), 1);

            let attempt = Owner::Attempt(AttemptKey {
                request: RequestKey(i),
                generation: i,
            });
            token = table
                .send(token, &|o| o == req, attempt, |_| unreachable!())
                .expect("move request -> attempt");
            assert!(!table.lock().owners.contains_key(&req));
            assert_eq!(table.lock().owners.len(), 1);

            token = table
                .send(token, &|o| o == attempt, Owner::Page, |_| unreachable!())
                .expect("move attempt -> page");
            assert!(!table.lock().owners.contains_key(&attempt));
            assert_eq!(table.lock().owners.len(), 1);
        }
    }
}
