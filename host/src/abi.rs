//! The host boundary for platform/main.roc. The checked Roc layouts are
//! covered by size and field-offset assertions below.

#[cfg(test)]
use crate::effects::heap;
use crate::effects::{handles, preempt};
use crate::observe::{self, AllocKind, LogLevel};
use crate::roc_platform_abi::{
    self as glue, AskForHost as Ask, InitForHost as Step, RocListWith, WorkerRuntimeKept,
    roc_engine_collect, roc_engine_drop, roc_engine_event, roc_engine_handles, roc_engine_init,
    roc_engine_keys, roc_engine_settle, roc_engine_version,
};
use crate::{Event, Result};
use std::alloc::{Layout, alloc, dealloc, handle_alloc_error, realloc};
use std::cell::Cell;
use std::ffi::c_void;
use std::mem::{align_of, offset_of, size_of};
use std::ptr::{copy_nonoverlapping, null_mut};
use std::slice;
use std::sync::OnceLock;

const WORD: usize = size_of::<usize>();

pub(crate) type RocBox = *mut c_void;

pub(crate) type RocList = RocListWith<u8, false>;

impl RocListWith<u8, false> {
    pub(crate) const EMPTY: Self = Self {
        elements: null_mut(),
        length: 0,
        capacity_or_alloc_ptr: 0,
    };

    pub(crate) fn owned_bytes(bytes: &[u8]) -> Self {
        if bytes.is_empty() {
            return Self::EMPTY;
        }
        // SAFETY: Allocated space covers the refcount plus the entire list.
        unsafe {
            let base = roc_alloc(WORD + bytes.len(), WORD);
            base.cast::<usize>().write(1);
            let elements = base.cast::<u8>().add(WORD);
            copy_nonoverlapping(bytes.as_ptr(), elements, bytes.len());
            Self {
                elements,
                length: bytes.len(),
                capacity_or_alloc_ptr: bytes.len() << 1,
            }
        }
    }

    /// Rule R4 fallible byte list allocation (`try_take` on a worker arena:
    /// never parks and never aborts).
    pub(crate) fn try_owned_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.is_empty() {
            return Some(Self::EMPTY);
        }
        let alloc_size = WORD.checked_add(bytes.len())?;
        let base = try_roc_alloc(alloc_size, WORD)?;
        // SAFETY: Allocated space covers the refcount plus the entire list.
        unsafe {
            base.cast::<usize>().write(1);
            let elements = base.cast::<u8>().add(WORD);
            copy_nonoverlapping(bytes.as_ptr(), elements, bytes.len());
            Some(Self {
                elements,
                length: bytes.len(),
                capacity_or_alloc_ptr: bytes.len() << 1,
            })
        }
    }

    /// Rule R4 fallible in-place filled byte list (`try_take` on a worker arena).
    /// Returns `None` if allocation fails (OOM), `Some(Self::EMPTY)` if `len == 0`
    /// or `fill` returns `false`, or `Some(list)` on success.
    pub(crate) fn try_owned_filled(
        len: usize,
        fill: impl FnOnce(&mut [u8]) -> bool,
    ) -> Option<Self> {
        if len == 0 {
            return Some(Self::EMPTY);
        }
        let alloc_size = WORD.checked_add(len)?;
        let base = try_roc_alloc(alloc_size, WORD)?;
        // SAFETY: Allocated space covers the refcount plus the entire list.
        // Bytes are zeroed before `fill` sees them; a failed fill frees the
        // buffer cleanly before returning `Some(Self::EMPTY)`.
        unsafe {
            let elements = base.cast::<u8>().add(WORD);
            elements.write_bytes(0, len);
            if !fill(slice::from_raw_parts_mut(elements, len)) {
                roc_dealloc(base, WORD);
                return Some(Self::EMPTY);
            }
            base.cast::<usize>().write(1);
            Some(Self {
                elements,
                length: len,
                capacity_or_alloc_ptr: len << 1,
            })
        }
    }

    /// Rule R4 fallible worker payload list: writes `len(name):u32 || name || input`
    /// straight into one Roc list allocation, eliminating the intermediate `Vec` copy (§4.4).
    pub(crate) fn try_owned_worker_payload(name: &str, input: &[u8]) -> Option<Self> {
        let name_len = u32::try_from(name.len()).ok()?;
        let total_len = 4usize.checked_add(name.len())?.checked_add(input.len())?;
        let alloc_size = WORD.checked_add(total_len)?;
        let base = try_roc_alloc(alloc_size, WORD)?;
        // SAFETY: Allocated space covers the refcount plus `4 + name.len() + input.len()`.
        unsafe {
            base.cast::<usize>().write(1);
            let elements = base.cast::<u8>().add(WORD);
            let len_bytes = name_len.to_le_bytes();
            copy_nonoverlapping(len_bytes.as_ptr(), elements, 4);
            if !name.is_empty() {
                copy_nonoverlapping(name.as_ptr(), elements.add(4), name.len());
            }
            if !input.is_empty() {
                copy_nonoverlapping(input.as_ptr(), elements.add(4 + name.len()), input.len());
            }
            Some(Self {
                elements,
                length: total_len,
                capacity_or_alloc_ptr: total_len << 1,
            })
        }
    }

    /// Rule R4 fallible worker-side list of a job's handle boxes: each box
    /// is the handle's slot, so only the list is taken from the arena.
    pub(crate) fn try_owned_worker_handles(tokens: &[u64]) -> Option<Self> {
        if tokens.is_empty() {
            return Some(Self::EMPTY);
        }
        let alloc_size = tokens.len().checked_add(2)?.checked_mul(WORD)?;
        let base = try_roc_alloc(alloc_size, WORD)?.cast::<usize>();
        // SAFETY: Box(U64) lists store the element count and initial refcount
        // before the aligned array of owned box pointers.
        unsafe {
            base.write(tokens.len());
            base.add(1).write(1);
            let elements = base.add(2).cast::<RocBox>();
            for (index, token) in tokens.iter().copied().enumerate() {
                elements
                    .add(index)
                    .write(handles::slot_box(host_handles::token::Token(token)));
            }
            Some(Self {
                elements: elements.cast(),
                length: tokens.len(),
                capacity_or_alloc_ptr: tokens.len() << 1,
            })
        }
    }

    /// A page-side list of handle boxes: each box is its handle's slot in
    /// the handle heap, so freeing it releases the handle.
    pub(crate) fn owned_handles(handles: &[u64]) -> Self {
        if handles.is_empty() {
            return Self::EMPTY;
        }
        // SAFETY: Box(U64) lists store the element count and an initial
        // refcount before the aligned array of owned box pointers.
        unsafe {
            let base = roc_alloc((2 + handles.len()) * WORD, WORD).cast::<usize>();
            base.write(handles.len());
            base.add(1).write(1);
            let elements = base.add(2).cast::<RocBox>();
            for (index, token) in handles.iter().copied().enumerate() {
                elements.add(index).write(box_handle(token));
            }
            Self {
                elements: elements.cast(),
                length: handles.len(),
                capacity_or_alloc_ptr: handles.len() << 1,
            }
        }
    }

    pub(crate) fn bytes(&self) -> &[u8] {
        if self.length == 0 {
            return &[];
        }
        // SAFETY: This is either a host-allocated list or an owned Roc
        // result. Its logical (possibly sliced) data is live until dropped.
        unsafe { slice::from_raw_parts(self.elements, self.length) }
    }

    /// The caller owns one reference to a live Roc List(U8).
    pub(crate) unsafe fn release_bytes(self) {
        unsafe { self.release_plain() };
    }
}

impl<T> RocListWith<T, false> {
    /// The caller owns one reference to a list of non-refcounted elements
    /// whose alignment is at most one machine word (bytes or PCM samples).
    pub(crate) unsafe fn release_plain(self) {
        const { assert!(align_of::<T>() <= WORD) };
        let elements = if self.capacity_or_alloc_ptr & 1 == 0 {
            self.elements
        } else {
            std::ptr::with_exposed_provenance_mut(self.capacity_or_alloc_ptr & !1)
        };
        if elements.is_null() {
            return;
        }
        // SAFETY: For this plain list the allocation starts at the refcount.
        // Only its Roc instance owns references on this thread.
        unsafe {
            let count = elements.cast::<isize>().sub(1);
            match count.read() {
                n if n <= 0 => {} // Static data or Roc frame storage.
                1 => roc_dealloc(count.cast(), WORD),
                n => count.write(n - 1),
            }
        }
    }
}

/// A page handle's box: its slot in the handle heap.
pub(crate) fn box_handle(token: u64) -> RocBox {
    handles::slot_box(host_handles::token::Token(token))
}

/// A handle box for a worker's own thread-local handle table. Used by tests.
#[cfg(test)]
pub(crate) fn box_worker_handle(token: u64) -> RocBox {
    // SAFETY: Box(U64) has a one-word refcount followed by its aligned
    // U64 payload.
    unsafe {
        let base = roc_alloc(WORD + size_of::<u64>(), align_of::<u64>());
        base.cast::<usize>().write(1);
        let payload = base.cast::<u8>().add(WORD).cast::<u64>();
        payload.write(token);
        payload.cast()
    }
}

/// Rule R4 fallible worker handle box (`try_take` on a worker arena).
pub(crate) fn try_box_worker_handle(token: u64) -> Option<RocBox> {
    let base = try_roc_alloc(WORD + size_of::<u64>(), align_of::<u64>())?;
    // SAFETY: Box(U64) has a one-word refcount followed by its aligned U64 payload.
    unsafe {
        base.cast::<usize>().write(1);
        let payload = base.cast::<u8>().add(WORD).cast::<u64>();
        payload.write(token);
        Some(payload.cast())
    }
}

const _: () = {
    assert!(size_of::<RocList>() == 24);
    assert!(offset_of!(RocList, length) == 8);
    assert!(offset_of!(RocList, capacity_or_alloc_ptr) == 16);
    assert!(size_of::<Step>() == 56);
    assert!(offset_of!(Step, state) == 24);
    assert!(offset_of!(Step, work) == 32);
    assert!(size_of::<Ask>() == 32);
    assert!(offset_of!(Ask, out) == 8);
};

fn handles(list: RocList) -> glue::RocList<*mut u64> {
    glue::RocList {
        elements: list.elements.cast(),
        length: list.length,
        capacity_or_alloc_ptr: list.capacity_or_alloc_ptr,
    }
}

pub(crate) unsafe fn roc_engine_work(task: RocList, files: RocList) -> RocList {
    // SAFETY: The worker owns these Roc lists and gives them to this turn.
    unsafe { glue::roc_engine_work(task, handles(files)) }
}

pub(crate) unsafe fn roc_engine_prepare(task: RocList, files: RocList) -> *mut WorkerRuntimeKept {
    // SAFETY: The worker owns these Roc lists and gives them to this turn.
    unsafe { glue::roc_engine_prepare(task, handles(files)) }
}

pub(crate) unsafe fn roc_engine_ask(
    held: *mut WorkerRuntimeKept,
    task: RocList,
    files: RocList,
) -> Ask {
    // SAFETY: All input values belong to the worker instance on this thread.
    unsafe { glue::roc_engine_ask(held, task, handles(files)) }
}

pub(crate) use glue::roc_engine_forget;

#[derive(Default)]
enum EngineState {
    #[default]
    Unmounted,
    Ready(Step),
    Collecting(Step),
}

/// Owns the page's opaque Roc state and the two recyclable list allocations.
/// Roc takes these allocations by value and returns their replacements.
#[derive(Default)]
pub(crate) struct Engine(EngineState);

impl Engine {
    pub(crate) fn declarations() -> Result<Vec<u8>> {
        // SAFETY: Both provided functions need no state. This is called by
        // the main thread before mount, and we release the returned list.
        unsafe {
            let version = roc_engine_version();
            if version != crate::wire::VERSION {
                return Err(format!(
                    "Roc wire version {version}, expected {}",
                    crate::wire::VERSION
                ));
            }
            let list = roc_engine_keys();
            let bytes = list.bytes().to_vec();
            list.release_bytes();
            Ok(bytes)
        }
    }

    /// The startup pass: run the app's `native` registrations, in list
    /// order, and answer the byte each returned.
    pub(crate) fn register() -> Vec<u8> {
        // SAFETY: The provided function takes no arguments. The window
        // thread calls it once, before mount, and we release the list.
        unsafe {
            let list = glue::roc_engine_register();
            let codes = list.bytes().to_vec();
            list.release_bytes();
            codes
        }
    }

    pub(crate) fn mount(&mut self, boot: &[u8], launch_handles: &[u64]) -> Vec<u8> {
        assert!(matches!(self.0, EngineState::Unmounted));
        // SAFETY: The boot payload and staged launch handle list are owned Roc
        // allocations transferred to Roc. The UI thread calls the engine once per turn.
        let step = unsafe {
            roc_engine_init(
                RocList::owned_bytes(boot),
                handles(RocList::owned_handles(launch_handles)),
            )
        };
        self.store(step)
    }

    pub(crate) fn event(&mut self, event: Event) -> Result<Vec<u8>> {
        match event {
            Event::Answer {
                id,
                record,
                handles: tokens,
            } => {
                let tokens = tokens.take();
                self.collect(id, &record, &tokens)?;
                self.settle()
            }
            Event::Turn {
                node,
                handler,
                payload,
            } => {
                let Step { state, cmds, work } = self.take_ready("Roc event")?;
                // SAFETY: The page's last turn transferred all three allocations to
                // us. They move into Roc here and are never used afterwards.
                let step = unsafe {
                    roc_engine_event(
                        state,
                        cmds,
                        work,
                        node,
                        handler,
                        RocList::owned_bytes(&payload),
                    )
                };
                Ok(self.store(step))
            }
            Event::Files {
                node,
                handler,
                record,
                handles: tokens,
            } => {
                let Step { state, cmds, work } = self.take_ready("Roc handles event")?;
                let tokens = tokens.take();
                // SAFETY: Same ownership transfer as `roc_engine_event`.
                let step = unsafe {
                    roc_engine_handles(
                        state,
                        cmds,
                        work,
                        node,
                        handler,
                        RocList::owned_bytes(&record),
                        handles(RocList::owned_handles(&tokens)),
                    )
                };
                Ok(self.store(step))
            }
        }
    }

    pub(crate) fn collect(&mut self, id: u64, record: &[u8], tokens: &[u64]) -> Result<()> {
        let Step { state, cmds, work } = match std::mem::take(&mut self.0) {
            EngineState::Ready(step) | EngineState::Collecting(step) => step,
            EngineState::Unmounted => return Err("Roc answer collect before mount".into()),
        };
        // SAFETY: `state`, `record`, and `tokens` move into Roc; `cmds` and `work` stay
        // owned by the host until `roc_engine_settle` or `roc_engine_drop`.
        let next_state = unsafe {
            roc_engine_collect(
                state,
                id,
                RocList::owned_bytes(record),
                handles(RocList::owned_handles(tokens)),
            )
        };
        self.0 = EngineState::Collecting(Step {
            state: next_state,
            cmds,
            work,
        });
        Ok(())
    }

    pub(crate) fn settle(&mut self) -> Result<Vec<u8>> {
        let Step { state, cmds, work } = match std::mem::take(&mut self.0) {
            EngineState::Collecting(step) => step,
            other => {
                self.0 = other;
                return Err("Roc settle without collected answers".into());
            }
        };
        // SAFETY: `state`, `cmds`, and `work` move back into Roc to produce the settled `Step`.
        let step = unsafe { roc_engine_settle(state, cmds, work) };
        Ok(self.store(step))
    }

    fn take_ready(&mut self, op: &str) -> Result<Step> {
        match std::mem::take(&mut self.0) {
            EngineState::Ready(step) => Ok(step),
            other @ EngineState::Collecting(_) => {
                self.0 = other;
                Err(format!("{op} while answer batch is still collecting"))
            }
            EngineState::Unmounted => Err(format!("{op} before mount")),
        }
    }

    fn store(&mut self, step: Step) -> Vec<u8> {
        let batch = step.cmds.bytes().to_vec();
        self.0 = EngineState::Ready(step);
        batch
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        if let EngineState::Ready(Step { state, cmds, work })
        | EngineState::Collecting(Step { state, cmds, work }) = std::mem::take(&mut self.0)
        {
            // SAFETY: Teardown consumes our still-owned state and buffers.
            unsafe { roc_engine_drop(state, cmds, work) };
        }
    }
}

/// The header before every Roc allocation. 16 bytes, so any alignment up
/// to 16 keeps the allocation at one header's offset from its base.
#[derive(Clone, Copy)]
#[repr(C)]
struct Allocation {
    size: usize,
    alignment: u32,
    /// The job the allocation is charged to (`effects::heap`), so a free
    /// on any thread credits the job that allocated it.
    ledger: u16,
    _reserved: u16,
}

const _: () = assert!(size_of::<Allocation>() == 16);

impl Allocation {
    fn new(size: usize, alignment: usize, ledger: u16) -> Self {
        Self {
            size,
            alignment: u32::try_from(alignment).expect("invalid Roc alignment"),
            ledger,
            _reserved: 0,
        }
    }

    fn alignment(self) -> usize {
        self.alignment as usize
    }
}

fn try_allocation_layout(size: usize, alignment: usize) -> Option<(Layout, usize)> {
    if !alignment.is_power_of_two() {
        return None;
    }
    let alignment = alignment.max(16);
    let header = size_of::<Allocation>().checked_add(alignment - 1)? & !(alignment - 1);
    let total = size.max(1).checked_add(header)?;
    let layout = Layout::from_size_align(total, alignment).ok()?;
    Some((layout, header))
}

fn allocation_layout(size: usize, alignment: usize) -> (Layout, usize) {
    try_allocation_layout(size, alignment).expect("invalid Roc alignment or size")
}

#[cfg(test)]
#[inline]
fn current_ledger() -> u16 {
    heap::current()
}
#[cfg(not(test))]
#[inline]
fn current_ledger() -> u16 {
    0
}

#[cfg(test)]
#[inline]
fn charge_ledger(ledger: u16, bytes: usize) {
    heap::charge(ledger, bytes);
}
#[cfg(not(test))]
#[inline]
fn charge_ledger(_ledger: u16, _bytes: usize) {}

#[cfg(test)]
#[inline]
fn credit_ledger(ledger: u16, bytes: usize) {
    heap::credit(ledger, bytes);
}
#[cfg(not(test))]
#[inline]
fn credit_ledger(_ledger: u16, _bytes: usize) {}

/// Rule R4 fallible allocation for host functions: draws from pre-reserved credit
/// (`try_take`) when on a worker arena, never parks and never aborts.
fn try_roc_alloc(size: usize, alignment: usize) -> Option<*mut c_void> {
    if preempt::has_active_arena() {
        let (ptr, usable) = preempt::arena_try_alloc(size, alignment)?;
        if observe::on() {
            observe::note_alloc(AllocKind::Alloc, ptr as u64, 0, usable as u64, 0);
        }
        return Some(ptr.cast());
    }
    let (layout, header) = try_allocation_layout(size, alignment)?;
    let ledger = current_ledger();
    let _align_u32 = u32::try_from(alignment).ok()?;
    // SAFETY: Layout is valid and non-zero.
    unsafe {
        let base = alloc(layout);
        if base.is_null() {
            return None;
        }
        charge_ledger(ledger, layout.size());
        let result = base.add(header);
        result
            .cast::<Allocation>()
            .sub(1)
            .write(Allocation::new(size, alignment, ledger));
        if observe::on() {
            observe::note_alloc(AllocKind::Alloc, result as u64, 0, size as u64, 0);
        }
        Some(result.cast())
    }
}

#[unsafe(no_mangle)]
extern "C" fn roc_alloc(size: usize, alignment: usize) -> *mut c_void {
    if let Some(ptr) = preempt::try_worker_roc_alloc(size, alignment) {
        return ptr;
    }
    let result = allocate(size, alignment);
    if observe::on() {
        observe::note_alloc(AllocKind::Alloc, result as u64, 0, size as u64, 0);
    }
    result
}

/// Allocate, charging the whole footprint, header and padding included,
/// to the job running on this thread (in tests).
fn allocate(size: usize, alignment: usize) -> *mut c_void {
    let (layout, header) = allocation_layout(size, alignment);
    let ledger = current_ledger();
    // SAFETY: The extra header bytes keep the returned address aligned,
    // while giving us the size needed to free it through Rust's allocator.
    unsafe {
        let base = alloc(layout);
        if base.is_null() {
            handle_alloc_error(layout);
        }
        charge_ledger(ledger, layout.size());
        let result = base.add(header);
        result
            .cast::<Allocation>()
            .sub(1)
            .write(Allocation::new(size, alignment, ledger));
        result.cast()
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn roc_dealloc(ptr: *mut c_void, _alignment: usize) {
    if ptr.is_null() {
        return;
    }
    // A handle box is a slot of the handle heap, on the page and in a job:
    // checked first, with one load and a compare and no lock.
    if handles::is_slot(ptr) {
        handles::drop_box(ptr, &preempt::FiberDeallocGuard);
        return;
    }
    // SAFETY: Caller passes a live Roc allocation; `try_worker_roc_dealloc` only
    // frees `ptr` if it lies inside the active worker job's arena region.
    if unsafe { preempt::try_worker_roc_dealloc(ptr) } {
        return;
    }
    // On a worker fiber the fallback runs inside the depth guard too, so no
    // preemption or abandon lands in the middle of a release (N-W2).
    // SAFETY: Roc passes a previously allocated address at refcount zero.
    preempt::without_switch(|| unsafe { release(ptr, true) })
}

/// Free a Roc allocation, noting it for the observatory when `note`.
///
/// # Safety
/// `ptr` is a live, non-null Roc allocation preceded by its header.
unsafe fn release(ptr: *mut c_void, note: bool) {
    // SAFETY: The caller passes a live allocation with its header.
    unsafe {
        let meta = ptr.cast::<Allocation>().sub(1).read();
        if note && observe::on() {
            observe::note_alloc(AllocKind::Free, ptr as u64, 0, 0, meta.size as u64);
        }
        let (layout, header) = allocation_layout(meta.size, meta.alignment());
        credit_ledger(meta.ledger, layout.size());
        dealloc(ptr.cast::<u8>().sub(header), layout);
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn roc_realloc(ptr: *mut c_void, size: usize, alignment: usize) -> *mut c_void {
    if ptr.is_null() {
        return roc_alloc(size, alignment);
    }
    handles::refuse_realloc(ptr);
    // SAFETY: Caller passes a live Roc allocation; `try_worker_roc_realloc` only
    // reallocates `ptr` if it lies inside the active worker job's arena region.
    if let Some(new_ptr) = unsafe { preempt::try_worker_roc_realloc(ptr, size, alignment) } {
        return new_ptr;
    }
    // SAFETY: `ptr` is a live Roc allocation preceded by its `Allocation` header.
    let (result, prior) = unsafe { reallocate(ptr, size, alignment) };
    if observe::on() {
        observe::note_alloc(
            AllocKind::Realloc,
            result as u64,
            ptr as u64,
            size as u64,
            prior as u64,
        );
    }
    result
}

/// Resize a Roc allocation, returning the new address and the old size.
/// The resized allocation belongs to the job running on this thread.
///
/// # Safety
/// `ptr` is a live, non-null Roc allocation preceded by its header.
unsafe fn reallocate(ptr: *mut c_void, size: usize, alignment: usize) -> (*mut c_void, usize) {
    // SAFETY: The caller passes a live allocation with its header.
    unsafe {
        let previous = ptr.cast::<Allocation>().sub(1).read();
        let old_align = previous.alignment();
        let (old_layout, old_header) = allocation_layout(previous.size, old_align);
        let (new_layout, new_header) = allocation_layout(size, alignment);
        if old_layout.align() == new_layout.align() {
            debug_assert_eq!(old_header, new_header);
            let old_base = ptr.cast::<u8>().sub(old_header);
            let new_base = realloc(old_base, old_layout, new_layout.size());
            if new_base.is_null() {
                handle_alloc_error(new_layout);
            }
            let ledger = current_ledger();
            let (old, new) = (old_layout.size(), new_layout.size());
            if ledger != previous.ledger {
                credit_ledger(previous.ledger, old);
                charge_ledger(ledger, new);
            } else if new >= old {
                charge_ledger(ledger, new - old);
            } else {
                credit_ledger(ledger, old - new);
            }
            let result = new_base.add(new_header);
            result
                .cast::<Allocation>()
                .sub(1)
                .write(Allocation::new(size, alignment, ledger));
            return (result.cast(), previous.size);
        }
        let next = allocate(size, alignment);
        copy_nonoverlapping(ptr.cast::<u8>(), next.cast(), previous.size.min(size));
        release(ptr, false);
        (next, previous.size)
    }
}

fn message(ptr: *const u8, length: usize) -> String {
    let bytes = if length == 0 || ptr.is_null() {
        &[]
    } else {
        // SAFETY: The Roc runtime passes a buffer live for this call.
        unsafe { slice::from_raw_parts(ptr, length) }
    };
    String::from_utf8_lossy(bytes).into_owned()
}

/// Keep `text` in the capture's `logs`, if one is recording.
fn log(level: LogLevel, text: &str) {
    if observe::on() {
        observe::emit(observe::Record::Log {
            at: crate::work::ticks(),
            turn_id: observe::current_turn(),
            level,
            text: text.to_owned(),
        });
    }
}

#[unsafe(no_mangle)]
extern "C" fn roc_dbg(ptr: *const u8, length: usize) {
    preempt::host_call(|| {
        let text = message(ptr, length);
        log(LogLevel::Dbg, &text);
        eprintln!("[dbg] {text}");
    });
}

#[unsafe(no_mangle)]
extern "C" fn roc_expect_failed(ptr: *const u8, length: usize) {
    preempt::host_call(|| {
        let text = message(ptr, length);
        log(LogLevel::Expect, &text);
        eprintln!("[expect failed] {text}");
    });
}

/// Role assigned once per host thread (§4.8).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ThreadRole {
    Window,
    Engine,
    Worker,
}

thread_local! {
    static THREAD_ROLE: Cell<Option<ThreadRole>> = const { Cell::new(None) };
}

static MAIN_THREAD: OnceLock<std::thread::ThreadId> = OnceLock::new();

pub(crate) fn register_thread_role(role: ThreadRole) {
    THREAD_ROLE.set(Some(role));
    if role == ThreadRole::Window {
        let _ = MAIN_THREAD.set(std::thread::current().id());
    }
}

pub(crate) fn thread_role() -> Option<ThreadRole> {
    THREAD_ROLE.get()
}

pub(crate) fn register_main_thread() {
    register_thread_role(ThreadRole::Window);
}

/// Whether the caller runs on the thread that called `main`.
pub(crate) fn on_main_thread() -> bool {
    thread_role() == Some(ThreadRole::Window)
        || MAIN_THREAD.get() == Some(&std::thread::current().id())
}

#[unsafe(no_mangle)]
extern "C" fn roc_crashed(ptr: *const u8, length: usize) -> ! {
    if thread_role() == Some(ThreadRole::Worker) && preempt::has_active_job() {
        // Record the crash message in the job's `Run` part, log it (without
        // stopping observatory capture or exiting the process!), drop all
        // Rust locals, and abandon the job fiber (§4.4, §4.8).
        {
            let error = format!("Roc crashed: {}", message(ptr, length));
            log(LogLevel::Crash, &error);
            preempt::record_active_job_crash(error);
        }
        preempt::abandon_active_job(preempt::StopCause::AppCrash);
    }
    let error = format!("Roc crashed: {}", message(ptr, length));
    log(LogLevel::Crash, &error);
    // Finish the capture first: the error dialog below waits for the user.
    observe::stop(observe::Ending::Crashed);
    if on_main_thread() {
        crate::window::report_error(&error);
    } else {
        // A worker cannot unwind Roc frames through Rust.
        eprintln!("roc-native-windows: {error}");
    }
    std::process::exit(1);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allocation_layout_preserves_alignment_and_header() {
        for alignment in [1usize, 2, 4, 8, 16, 32, 64] {
            for size in [0usize, 1, 7, 16, 257] {
                let (layout, header) = allocation_layout(size, alignment);
                assert!(layout.align() >= alignment.max(16));
                assert!(header >= size_of::<Allocation>());
                assert_eq!(header % layout.align(), 0);
                assert!(layout.size() >= header + size.max(1));
            }
        }
    }

    #[test]
    fn roc_alloc_realloc_and_dealloc_preserve_data_and_alignment() {
        for alignment in [1usize, 8, 16, 32, 64] {
            let ptr = roc_alloc(24, alignment).cast::<u8>();
            assert!(!ptr.is_null());
            assert_eq!((ptr as usize) % alignment.max(16), 0);
            // SAFETY: `ptr` was just allocated for 24 bytes.
            unsafe {
                for i in 0..24 {
                    ptr.add(i).write(i as u8 + 1);
                }
                let grown = roc_realloc(ptr.cast(), 96, alignment).cast::<u8>();
                assert_eq!((grown as usize) % alignment.max(16), 0);
                assert_eq!(
                    slice::from_raw_parts(grown, 24),
                    &(1u8..=24).collect::<Vec<_>>()[..]
                );

                let shrunk = roc_realloc(grown.cast(), 10, alignment).cast::<u8>();
                assert_eq!((shrunk as usize) % alignment.max(16), 0);
                assert_eq!(
                    slice::from_raw_parts(shrunk, 10),
                    &(1u8..=10).collect::<Vec<_>>()[..]
                );

                // Changing alignment above 16 forces the fallback copy path.
                let realigned = roc_realloc(shrunk.cast(), 48, 64).cast::<u8>();
                assert_eq!((realigned as usize) % 64, 0);
                assert_eq!(
                    slice::from_raw_parts(realigned, 10),
                    &(1u8..=10).collect::<Vec<_>>()[..]
                );

                roc_dealloc(realigned.cast(), 64);
                // Null deallocation must be a safe no-op.
                roc_dealloc(null_mut(), alignment);
            }
        }
    }

    #[test]
    fn page_handle_boxes_are_slots_and_worker_boxes_are_not() {
        let payload = box_worker_handle(0x101_9998);
        // SAFETY: A box's allocation starts one word before its payload.
        unsafe {
            let base = payload.cast::<u8>().sub(WORD).cast::<c_void>();
            assert_eq!(payload.cast::<u64>().read(), 0x101_9998);
            assert!(!handles::is_slot(base));
            roc_dealloc(base, align_of::<u64>());
        }
    }

    /// The cost of charging allocations to a job's heap ledger. Local
    /// only: `cargo test --release roc_alloc_cost -- --ignored --nocapture`
    #[test]
    #[ignore = "a local benchmark"]
    fn roc_alloc_cost() {
        use std::hint::black_box;
        use std::time::Instant;
        const ROUNDS: usize = 4_000_000;
        // A ring of live allocations, so frees are not all of the last one.
        const RING: usize = 1024;
        let churn = || {
            let mut ring = [null_mut::<c_void>(); RING];
            let start = Instant::now();
            for round in 0..ROUNDS {
                let at = round % RING;
                if !ring[at].is_null() {
                    // SAFETY: Each slot holds a live allocation or null.
                    unsafe { roc_dealloc(ring[at], 8) };
                }
                ring[at] = black_box(roc_alloc(16 + round % 112, 8));
            }
            for ptr in ring {
                // SAFETY: As above.
                unsafe { roc_dealloc(ptr, 8) };
            }
            start.elapsed().as_nanos() as f64 / ROUNDS as f64
        };
        churn();
        let unattributed = churn();
        let account = heap::Account::open().expect("a free ledger");
        let charging = account.enter();
        let charged = churn();
        drop(charging);
        assert_eq!(account.live(), 0);
        eprintln!(
            "alloc+free: {unattributed:.1} ns unattributed, {charged:.1} ns charged to a job \
             ({:+.1} ns)",
            charged - unattributed
        );
    }

    #[test]
    fn owned_bytes_round_trips_and_releases_cleanly() {
        assert!(RocList::owned_bytes(&[]).bytes().is_empty());
        let list = RocList::owned_bytes(b"roc-native-windows");
        assert_eq!(list.bytes(), b"roc-native-windows");
        // SAFETY: We hold the sole reference to this host-allocated list.
        unsafe { list.release_bytes() };
    }

    #[test]
    fn try_owned_worker_payload_and_fallible_helpers_round_trip() {
        let payload = RocList::try_owned_worker_payload("demo/task", b"abc123")
            .expect("allocate worker payload");
        let mut expected = Vec::new();
        expected.extend((9u32).to_le_bytes());
        expected.extend(b"demo/task");
        expected.extend(b"abc123");
        assert_eq!(payload.bytes(), expected.as_slice());
        // SAFETY: We hold the sole reference to this host-allocated list.
        unsafe { payload.release_bytes() };

        let filled = RocList::try_owned_filled(5, |buf| {
            buf.copy_from_slice(b"hello");
            true
        })
        .expect("filled");
        assert_eq!(filled.bytes(), b"hello");
        // SAFETY: Sole reference.
        unsafe { filled.release_bytes() };

        let failed_fill = RocList::try_owned_filled(5, |_| false).expect("failed fill");
        assert!(failed_fill.bytes().is_empty());

        let probe = || {
            handles::probe::TABLE
                .mint(
                    host_handles::slot::Owner::Page,
                    handles::probe::Probe {
                        destroyed: Default::default(),
                        linger: std::time::Duration::ZERO,
                        hold: None,
                    },
                )
                .ok()
                .expect("room for a probe")
                .0
        };
        let (first, second) = (probe(), probe());
        let handles = RocList::try_owned_worker_handles(&[first, second]).expect("handles");
        assert_eq!(handles.length, 2);
        // SAFETY: List holds two owned Box(U64) pointers; free boxes and list array.
        unsafe {
            let elems = handles.elements.cast::<RocBox>();
            assert_eq!(elems.read().cast::<u64>().read(), first);
            assert_eq!(elems.add(1).read().cast::<u64>().read(), second);
            roc_dealloc(
                elems.read().cast::<u8>().sub(WORD).cast(),
                align_of::<u64>(),
            );
            roc_dealloc(
                elems.add(1).read().cast::<u8>().sub(WORD).cast(),
                align_of::<u64>(),
            );
            roc_dealloc(elems.cast::<usize>().sub(2).cast(), WORD);
        }

        // Overflow size returns None rather than panicking/aborting.
        assert!(RocList::try_owned_filled(usize::MAX, |_| true).is_none());
    }

    #[test]
    fn worker_arena_roc_alloc_realloc_dealloc_and_overflow_isolation() {
        use crate::effects::arena::Region;
        use crate::effects::preempt::{
            BudgetGate, JobBody, JobOutcome, WorkerPool, WorkerPoolConfig,
        };
        use std::sync::Arc;
        use std::time::Duration;

        struct FnBody<F: FnMut() + Send>(F);
        impl<F: FnMut() + Send> JobBody for FnBody<F> {
            fn execute(&mut self) {
                (self.0)();
            }
        }

        let region = Region::with_size(64 << 20, false).expect("abi test region");
        let pool = WorkerPool::new(WorkerPoolConfig {
            worker_count: 1,
            region: Some(Arc::clone(&region)),
            spec_mode: true,
            spec_yield_every_tail: false,
            forced_tier: None,
            slice_ms: 10,
        });

        // 1. Round-trip small -> medium -> large -> small through `roc_alloc`/`roc_realloc`/`roc_dealloc`.
        let h1 = pool.submit(
            (),
            FnBody(|| {
                assert_eq!(thread_role(), Some(ThreadRole::Worker));
                preempt::enter_roc();
                // SAFETY: Calling exported `roc_alloc` / `roc_realloc` / `roc_dealloc` on worker arena.
                unsafe {
                    let p = roc_alloc(64, 8).cast::<u8>();
                    assert!(preempt::region_contains(p));
                    for i in 0..64 {
                        p.add(i).write(i as u8);
                    }
                    // Grow small -> medium (64 KiB)
                    let m = roc_realloc(p.cast(), 64 << 10, 8).cast::<u8>();
                    assert!(preempt::region_contains(m));
                    for i in 0..64 {
                        assert_eq!(m.add(i).read(), i as u8);
                    }
                    // Grow medium -> large (2 MiB)
                    let l = roc_realloc(m.cast(), 2 << 20, 64).cast::<u8>();
                    assert!(preempt::region_contains(l));
                    assert_eq!((l as usize) % 64, 0);
                    for i in 0..64 {
                        assert_eq!(l.add(i).read(), i as u8);
                    }
                    // Shrink large -> small (32 bytes)
                    let s = roc_realloc(l.cast(), 32, 8).cast::<u8>();
                    assert!(preempt::region_contains(s));
                    for i in 0..32 {
                        assert_eq!(s.add(i).read(), i as u8);
                    }
                    roc_dealloc(s.cast(), 8);
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let s1 = h1.wait_timeout(Duration::from_secs(2)).expect("h1");
        assert_eq!(s1.outcome, Some(JobOutcome::Ok));

        // 2. Invalid alignment or huge overflow size abandons with `LostMemory`, never aborts!
        let h2 = pool.submit(
            (),
            FnBody(|| {
                preempt::enter_roc();
                let _ = roc_alloc(usize::MAX, 8);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let s2 = h2.wait_timeout(Duration::from_secs(2)).expect("h2");
        assert_eq!(s2.outcome, Some(JobOutcome::LostMemory));
    }

    #[test]
    fn engine_collect_settle_state_machine_rejects_unmounted_transitions() {
        let mut engine = Engine::default();
        assert!(engine.collect(1, &[], &[]).is_err());
        assert!(engine.settle().is_err());
        assert!(
            engine
                .event(Event::Turn {
                    node: 0,
                    handler: 0,
                    payload: Vec::new(),
                })
                .is_err()
        );
    }
}
