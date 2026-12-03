//! The host boundary for platform/main.roc. The checked Roc layouts are
//! covered by size and field-offset assertions below.

use crate::effects::{self, heap};
use crate::observe::{self, AllocKind, LogLevel};
use crate::roc_platform_abi::{
    self as glue, AskForHost as Ask, InitForHost as Step, RocListWith, WorkerRuntimeKept,
    roc_engine_drop, roc_engine_event, roc_engine_files, roc_engine_init, roc_engine_keys,
    roc_engine_version,
};
use crate::{Event, Result};
use std::alloc::{Layout, alloc, dealloc, handle_alloc_error, realloc};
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

    /// A list of `len` bytes written in place by `fill`, or empty when
    /// `fill` fails. Saves the copy `owned_bytes` makes of a host buffer.
    pub(crate) fn owned_filled(len: usize, fill: impl FnOnce(&mut [u8]) -> bool) -> Self {
        if len == 0 {
            return Self::EMPTY;
        }
        // SAFETY: Allocated space covers the refcount plus the entire list.
        // The bytes are zeroed before `fill` sees them, and a failed fill
        // frees the allocation it was given before anything else holds it.
        unsafe {
            let base = roc_alloc(WORD + len, WORD);
            let elements = base.cast::<u8>().add(WORD);
            elements.write_bytes(0, len);
            if !fill(slice::from_raw_parts_mut(elements, len)) {
                roc_dealloc(base, WORD);
                return Self::EMPTY;
            }
            base.cast::<usize>().write(1);
            Self {
                elements,
                length: len,
                capacity_or_alloc_ptr: len << 1,
            }
        }
    }

    /// A UI-side list of handle boxes, each tracked in the global handle
    /// table so freeing it releases its file.
    pub(crate) fn owned_handles(handles: &[u64]) -> Self {
        Self::boxed_handles(handles, box_handle)
    }

    /// A worker-side list of handle boxes. See `box_worker_handle`.
    pub(crate) fn owned_worker_handles(handles: &[u64]) -> Self {
        Self::boxed_handles(handles, box_worker_handle)
    }

    fn boxed_handles(handles: &[u64], boxed: fn(u64) -> RocBox) -> Self {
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
                elements.add(index).write(boxed(token));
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
        let elements = if self.capacity_or_alloc_ptr & 1 == 0 {
            self.elements
        } else {
            std::ptr::with_exposed_provenance_mut(self.capacity_or_alloc_ptr & !1)
        };
        if elements.is_null() {
            return;
        }
        // SAFETY: For a byte list the allocation starts at the refcount.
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

/// Allocate a Box(U64) holding `token`, returning its base (the refcount)
/// and the payload pointer Roc holds.
fn new_handle_box(token: u64) -> (*mut c_void, RocBox) {
    // SAFETY: Box(U64) has a one-word refcount followed by its aligned
    // U64 payload.
    unsafe {
        let base = roc_alloc(WORD + size_of::<u64>(), align_of::<u64>());
        base.cast::<usize>().write(1);
        let payload = base.cast::<u8>().add(WORD).cast::<u64>();
        payload.write(token);
        (base, payload.cast())
    }
}

pub(crate) fn box_handle(token: u64) -> RocBox {
    let (base, payload) = new_handle_box(token);
    // SAFETY: `base` is a live Roc allocation preceded by its header. Mark
    // it and register the address before giving it to Roc so `roc_dealloc`
    // only locks the handle table when freeing an actual handle box.
    unsafe {
        let header = base.cast::<Allocation>().sub(1);
        let mut meta = header.read();
        meta.flags |= HANDLE_BOX_FLAG;
        header.write(meta);
    }
    effects::register_handle_box(base, token);
    payload
}

/// A handle box for a worker's own thread-local handle table. The worker
/// table owns the handle until its job ends, so freeing the box has nothing
/// to release, and neither minting nor freeing it may take the global handle
/// table's lock that the UI thread and every other worker contend on.
pub(crate) fn box_worker_handle(token: u64) -> RocBox {
    new_handle_box(token).1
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

/// Owns the page's opaque Roc state and the two recyclable list allocations.
/// Roc takes these allocations by value and returns their replacements.
#[derive(Default)]
pub(crate) struct Engine(Option<Step>);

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

    pub(crate) fn mount(&mut self, boot: &[u8]) -> Vec<u8> {
        assert!(self.0.is_none());
        // SAFETY: The boot payload is an owned Roc allocation, transferred
        // to Roc. The UI thread calls the engine once per turn.
        let step = unsafe { roc_engine_init(RocList::owned_bytes(boot)) };
        self.store(step)
    }

    pub(crate) fn event(&mut self, event: Event) -> Result<Vec<u8>> {
        let Step { state, cmds, work } = self.0.take().ok_or("Roc event before mount")?;
        // SAFETY: The page's last turn transferred all three allocations to
        // us. They move into Roc here and are never used afterwards.
        let step = unsafe {
            match event {
                Event::Turn {
                    node,
                    handler,
                    payload,
                } => roc_engine_event(
                    state,
                    cmds,
                    work,
                    node,
                    handler,
                    RocList::owned_bytes(&payload),
                ),
                Event::Files {
                    node,
                    handler,
                    record,
                    handles: tokens,
                } => {
                    let tokens = tokens.take();
                    roc_engine_files(
                        state,
                        cmds,
                        work,
                        node,
                        handler,
                        RocList::owned_bytes(&record),
                        handles(RocList::owned_handles(&tokens)),
                    )
                }
            }
        };
        Ok(self.store(step))
    }

    fn store(&mut self, step: Step) -> Vec<u8> {
        let batch = step.cmds.bytes().to_vec();
        self.0 = Some(step);
        batch
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        if let Some(Step { state, cmds, work }) = self.0.take() {
            // SAFETY: Teardown consumes our still-owned state and buffers.
            unsafe { roc_engine_drop(state, cmds, work) };
        }
    }
}

const HANDLE_BOX_FLAG: u16 = 1;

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
    flags: u16,
}

const _: () = assert!(size_of::<Allocation>() == 16);

impl Allocation {
    fn new(size: usize, alignment: usize, ledger: u16) -> Self {
        Self {
            size,
            alignment: u32::try_from(alignment).expect("invalid Roc alignment"),
            ledger,
            flags: 0,
        }
    }

    fn alignment(self) -> usize {
        self.alignment as usize
    }

    fn is_handle_box(self) -> bool {
        self.flags & HANDLE_BOX_FLAG != 0
    }
}

fn allocation_layout(size: usize, alignment: usize) -> (Layout, usize) {
    let alignment = alignment.max(16);
    let header = (size_of::<Allocation>() + alignment - 1) & !(alignment - 1);
    let size = size
        .max(1)
        .checked_add(header)
        .expect("Roc allocation too large");
    (
        Layout::from_size_align(size, alignment).expect("invalid Roc alignment or size"),
        header,
    )
}

#[unsafe(no_mangle)]
extern "C" fn roc_alloc(size: usize, alignment: usize) -> *mut c_void {
    let result = allocate(size, alignment);
    if observe::on() {
        observe::note_alloc(AllocKind::Alloc, result as u64, 0, size as u64, 0);
    }
    result
}

/// Allocate, charging the whole footprint, header and padding included,
/// to the job running on this thread.
fn allocate(size: usize, alignment: usize) -> *mut c_void {
    let (layout, header) = allocation_layout(size, alignment);
    let ledger = heap::current();
    // SAFETY: The extra header bytes keep the returned address aligned,
    // while giving us the size needed to free it through Rust's allocator.
    unsafe {
        let base = alloc(layout);
        if base.is_null() {
            handle_alloc_error(layout);
        }
        heap::charge(ledger, layout.size());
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
    // SAFETY: Roc passes a previously allocated address at refcount zero.
    unsafe { release(ptr, true) }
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
        if meta.is_handle_box() {
            effects::released_box(ptr);
        }
        let (layout, header) = allocation_layout(meta.size, meta.alignment());
        heap::credit(meta.ledger, layout.size());
        dealloc(ptr.cast::<u8>().sub(header), layout);
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn roc_realloc(ptr: *mut c_void, size: usize, alignment: usize) -> *mut c_void {
    if ptr.is_null() {
        return roc_alloc(size, alignment);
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
        if !previous.is_handle_box() && old_layout.align() == new_layout.align() {
            debug_assert_eq!(old_header, new_header);
            let old_base = ptr.cast::<u8>().sub(old_header);
            let new_base = realloc(old_base, old_layout, new_layout.size());
            if new_base.is_null() {
                handle_alloc_error(new_layout);
            }
            let ledger = heap::current();
            let (old, new) = (old_layout.size(), new_layout.size());
            if ledger != previous.ledger {
                heap::credit(previous.ledger, old);
                heap::charge(ledger, new);
            } else if new >= old {
                heap::charge(ledger, new - old);
            } else {
                heap::credit(ledger, old - new);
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
            level,
            text: text.to_owned(),
        });
    }
}

#[unsafe(no_mangle)]
extern "C" fn roc_dbg(ptr: *const u8, length: usize) {
    let text = message(ptr, length);
    log(LogLevel::Dbg, &text);
    eprintln!("[dbg] {text}");
}

#[unsafe(no_mangle)]
extern "C" fn roc_expect_failed(ptr: *const u8, length: usize) {
    let text = message(ptr, length);
    log(LogLevel::Expect, &text);
    eprintln!("[expect failed] {text}");
}

static MAIN_THREAD: OnceLock<std::thread::ThreadId> = OnceLock::new();

pub(crate) fn register_main_thread() {
    let _ = MAIN_THREAD.set(std::thread::current().id());
}

/// Whether the caller runs on the thread that called `main`.
pub(crate) fn on_main_thread() -> bool {
    MAIN_THREAD.get() == Some(&std::thread::current().id())
}

#[unsafe(no_mangle)]
extern "C" fn roc_crashed(ptr: *const u8, length: usize) -> ! {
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
    fn handle_box_flag_marks_only_box_handle_allocations() {
        let plain = roc_alloc(WORD + size_of::<u64>(), align_of::<u64>());
        // SAFETY: `plain` is a live Roc allocation with an `Allocation` header.
        unsafe {
            assert!(!plain.cast::<Allocation>().sub(1).read().is_handle_box());
            roc_dealloc(plain, align_of::<u64>());
        }

        let payload = box_handle(0x101_9999);
        // SAFETY: `box_handle` returns a pointer one word past the allocation base.
        unsafe {
            let base = payload.cast::<u8>().sub(WORD).cast::<c_void>();
            assert!(base.cast::<Allocation>().sub(1).read().is_handle_box());
            roc_dealloc(base, align_of::<u64>());
        }

        let payload = box_worker_handle(0x101_9998);
        // SAFETY: As above.
        unsafe {
            let base = payload.cast::<u8>().sub(WORD).cast::<c_void>();
            assert_eq!(payload.cast::<u64>().read(), 0x101_9998);
            assert!(!base.cast::<Allocation>().sub(1).read().is_handle_box());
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
}
