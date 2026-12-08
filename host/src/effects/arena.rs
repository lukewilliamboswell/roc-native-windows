//! Per-job worker arena allocator backed by a single reserved virtual-address
//! region. See `wip/worker-design.md` sections 4.5 and 4.6.
//!
//! All worker arenas share one contiguous `MEM_RESERVE` region aligned to 4 MiB
//! segments, so `Region::contains` is a single unsigned range check and
//! `dealloc` / `realloc` locate a block's segment header in constant time via
//! `ptr & !(SEGMENT_SIZE - 1)`.
//!
//! Three block kinds:
//! - Small (`<= 32 KiB`, `align <= 4 KiB`): headerless size classes (4 per
//!   doubling, multiples of 8) packed into page-committed spans (`64 KiB` or
//!   `ceil(8 * class / 4 KiB)` pages). Empty spans return to the segment's
//!   page map and can be reused for any class or decommitted.
//! - Medium (`> 32 KiB` and `< 1 MiB`, or `align > 4 KiB` with `size < 1 MiB`):
//!   whole 4 KiB page runs inside a segment, first-fit over the page map and
//!   coalesced on free.
//! - Large (`>= 1 MiB`): contiguous 4 MiB segments with a 4 KiB header page
//!   and a trimmable growth hold so `realloc` extends in place.

// Phase 2 wires the arena into `abi.rs` and the worker runtime; until then the
// module is tested standalone without triggering unused warnings on non-test
// targets.
#![allow(dead_code)]

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::ffi::c_void;
use std::mem::size_of;
use std::ptr::{copy_nonoverlapping, null_mut};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use windows_sys::Win32::System::Memory::{
    MEM_COMMIT, MEM_DECOMMIT, MEM_RELEASE, MEM_RESERVE, PAGE_NOACCESS, PAGE_READWRITE,
    VirtualAlloc, VirtualFree,
};
use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows_sys::Win32::System::Threading::GetCurrentThreadId;

const _: () = assert!(size_of::<usize>() == 8);

/// OS commit/decommit page granularity (4 KiB).
pub(crate) const PAGE_SIZE: usize = 4096;
/// Virtual segment granularity (4 MiB), matching segment header alignment.
pub(crate) const SEGMENT_SIZE: usize = 4 << 20;
const SEGMENT_MASK: usize = SEGMENT_SIZE - 1;
/// Total 4 KiB pages in one 4 MiB segment.
pub(crate) const PAGES_PER_SEGMENT: usize = SEGMENT_SIZE / PAGE_SIZE;
/// Usable data pages in a normal segment (page 0 holds the segment header).
const USABLE_PAGES_PER_SEGMENT: usize = PAGES_PER_SEGMENT - 1;

/// Baseline small-span address range (64 KiB = 16 pages).
const SPAN_BASE_BYTES: usize = 64 << 10;
/// Largest request served by a small size class (32 KiB).
pub(crate) const SMALL_MAX: usize = 32 << 10;
/// Smallest request served as a large segment-run block (1 MiB).
pub(crate) const LARGE_MIN: usize = 1 << 20;
/// Maximum supported alignment (2 MiB), keeping payload strictly inside
/// segment 0 so `ptr & !SEGMENT_MASK` always locates the segment header.
pub(crate) const MAX_ALIGN: usize = SEGMENT_SIZE / 2;

/// Default region reservation lower and upper bounds.
/// The floor is 64 GiB: one 4 MiB segment per live job, so 16,384 jobs, room
/// for the 10,000 waiters the scheduler allows beside the active set.
const DEFAULT_REGION_MIN: usize = 64usize << 30;
const DEFAULT_REGION_MAX: usize = 1usize << 40;
/// Floor when stepping down a default reservation in constrained environments.
const REGION_STEPDOWN_MIN: usize = 64usize << 20;
/// Maximum address space held in the debug/spec quarantine ring (8 GiB).
const QUARANTINE_MAX_BYTES: usize = 8usize << 30;
/// Maximum committed-header segments retained in the pool-wide segment cache.
const DEFAULT_SEGMENT_CACHE_MAX: usize = 8;

/// Minimum free committed bytes before an arena is eligible for purge (1 MiB).
pub(crate) const PURGE_MIN_FREE_BYTES: usize = 1 << 20;
/// Default credit grant quantum (1 MiB).
pub(crate) const CREDIT_QUANTUM: usize = 1 << 20;
/// Maximum size of a host builder backed by a large arena block (64 MiB).
pub(crate) const BUILDER_MAX_BYTES: usize = 64 << 20;

/// Small size classes: 4 per doubling, all multiples of 8, every power of two
/// from 16 to 32,768 present.
pub(crate) const SMALL_CLASSES: [usize; 43] = [
    16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640, 768,
    896, 1024, 1280, 1536, 1792, 2048, 2560, 3072, 3584, 4096, 5120, 6144, 7168, 8192, 10240,
    12288, 14336, 16384, 20480, 24576, 28672, 32768,
];

const SMALL_CLASS_COUNT: usize = SMALL_CLASSES.len();
const MAX_SPANS_PER_SEGMENT: usize = 64;
const NONE_SPAN: u32 = u32::MAX;

/// Page-map entry tags stored in the top 2 bits of each `u16` entry.
const TAG_SHIFT: u16 = 14;
const PAYLOAD_MASK: u16 = (1 << TAG_SHIFT) - 1;
const TAG_FREE: u16 = 0;
const TAG_SMALL_SPAN: u16 = 1;
const TAG_MEDIUM_START: u16 = 2;
const TAG_MEDIUM_CONT: u16 = 3;

const PAGE_FREE: u16 = TAG_FREE << TAG_SHIFT;

#[inline]
const fn page_tag(entry: u16) -> u16 {
    entry >> TAG_SHIFT
}

#[inline]
const fn page_payload(entry: u16) -> usize {
    (entry & PAYLOAD_MASK) as usize
}

#[inline]
const fn make_small_entry(class_idx: u8, local_slot: u8) -> u16 {
    debug_assert!((class_idx as usize) < SMALL_CLASS_COUNT);
    debug_assert!((local_slot as usize) < MAX_SPANS_PER_SEGMENT);
    (TAG_SMALL_SPAN << TAG_SHIFT) | ((class_idx as u16) << 6) | (local_slot as u16)
}

#[inline]
const fn small_entry_class(entry: u16) -> usize {
    ((entry & PAYLOAD_MASK) >> 6) as usize
}

#[inline]
const fn small_entry_slot(entry: u16) -> usize {
    (entry & 0x3F) as usize
}

#[inline]
const fn make_medium_start(page_count: usize) -> u16 {
    debug_assert!(page_count > 0 && page_count <= USABLE_PAGES_PER_SEGMENT);
    (TAG_MEDIUM_START << TAG_SHIFT) | (page_count as u16)
}

#[inline]
const fn make_medium_cont(start_page: usize) -> u16 {
    debug_assert!(start_page > 0 && start_page < PAGES_PER_SEGMENT);
    (TAG_MEDIUM_CONT << TAG_SHIFT) | (start_page as u16)
}

#[inline]
const fn align_up(value: usize, align: usize) -> Option<usize> {
    debug_assert!(align.is_power_of_two());
    let mask = align - 1;
    match value.checked_add(mask) {
        Some(v) => Some(v & !mask),
        None => None,
    }
}

#[inline]
const fn align_up_unchecked(value: usize, align: usize) -> usize {
    debug_assert!(align.is_power_of_two());
    (value + (align - 1)) & !(align - 1)
}

/// Smallest size-class index whose class size is `>= size.max(1)` for `size <= SMALL_MAX`.
#[inline]
pub(crate) const fn small_class_index_for_size(size: usize) -> usize {
    debug_assert!(size <= SMALL_MAX);
    if size <= 16 {
        return 0;
    }
    if size <= 64 {
        return (size - 1) / 8 - 1;
    }
    let n = size - 1;
    let k = (usize::BITS - 1 - n.leading_zeros()) as usize;
    let shift = k - 2;
    7 + (k - 6) * 4 + ((n >> shift) & 3)
}

/// Alignment-aware small class selection (D16): smallest class `>= size.max(1)`
/// that is also a multiple of `align` (`align <= PAGE_SIZE`, power of two).
#[inline]
pub(crate) const fn small_class_index(size: usize, align: usize) -> usize {
    debug_assert!(size <= SMALL_MAX);
    debug_assert!(align.is_power_of_two() && align <= PAGE_SIZE);
    let mut idx = small_class_index_for_size(size);
    let mask = align - 1;
    while (SMALL_CLASSES[idx] & mask) != 0 {
        idx += 1;
    }
    idx
}

/// Number of 4 KiB pages in a span serving `class_size`.
#[inline]
const fn span_pages_for_class(class_size: usize) -> usize {
    let min_bytes = 8 * class_size;
    let bytes = if min_bytes > SPAN_BASE_BYTES {
        min_bytes
    } else {
        SPAN_BASE_BYTES
    };
    bytes.div_ceil(PAGE_SIZE)
}

/// Required start-page alignment (in 4 KiB pages) so every block in a span is
/// aligned to the largest power of two dividing `class_size`.
#[inline]
const fn span_align_pages_for_class(class_size: usize) -> usize {
    let class_align = class_size.isolate_lowest_one();
    if class_align > PAGE_SIZE {
        class_align / PAGE_SIZE
    } else {
        1
    }
}

/// Failure from arena allocation, growth, or region setup.
///
/// Size overflow, invalid alignment, exhausted credit, exhausted region address
/// space, and OS commit refusal all map to `OutOfMemory` without panicking or
/// aborting.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ArenaError {
    OutOfMemory,
}

/// Supplies commit credit to an [`Arena`] when its local credit runs low.
pub(crate) trait CreditProvider {
    /// Request at least `min_bytes` of commit credit.
    ///
    /// Returns granted bytes (`>= min_bytes`) or `Err(ArenaError::OutOfMemory)`.
    fn request_credit(&mut self, min_bytes: usize) -> Result<usize, ArenaError>;
}

/// Credit provider that always grants in [`CREDIT_QUANTUM`] chunks.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct UnlimitedCredit;

impl CreditProvider for UnlimitedCredit {
    fn request_credit(&mut self, min_bytes: usize) -> Result<usize, ArenaError> {
        Ok(min_bytes.max(CREDIT_QUANTUM))
    }
}

/// Credit provider bounded by a fixed byte budget, granting in configurable quanta.
#[derive(Clone, Copy, Debug)]
pub(crate) struct BudgetCredit {
    remaining: usize,
    quantum: usize,
    granted_total: usize,
}

impl BudgetCredit {
    pub(crate) fn new(budget: usize) -> Self {
        Self::with_quantum(budget, CREDIT_QUANTUM)
    }

    pub(crate) fn with_quantum(budget: usize, quantum: usize) -> Self {
        Self {
            remaining: budget,
            quantum: quantum.max(PAGE_SIZE),
            granted_total: 0,
        }
    }

    pub(crate) fn remaining(&self) -> usize {
        self.remaining
    }

    pub(crate) fn granted_total(&self) -> usize {
        self.granted_total
    }
}

impl CreditProvider for BudgetCredit {
    fn request_credit(&mut self, min_bytes: usize) -> Result<usize, ArenaError> {
        if min_bytes > self.remaining {
            return Err(ArenaError::OutOfMemory);
        }
        let grant = min_bytes.max(self.quantum).min(self.remaining);
        self.remaining -= grant;
        self.granted_total += grant;
        Ok(grant)
    }
}

/// Summary returned when an arena is released wholesale.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct ArenaReleaseStats {
    /// Live usable bytes still held at release time (for `LIVE_BYTES` subtraction).
    pub(crate) usable_live: usize,
    /// Live block count still held at release time.
    pub(crate) block_count: usize,
    /// Committed bytes released back to the OS / segment cache.
    pub(crate) committed_released: usize,
    /// Peak usable live bytes observed over the arena's lifetime.
    pub(crate) peak_usable: usize,
    /// Peak committed bytes observed over the arena's lifetime.
    pub(crate) peak_committed: usize,
}

/// Configuration for creating a [`Region`].
#[derive(Clone, Copy, Debug)]
pub(crate) struct RegionConfig {
    /// Desired virtual address space size in bytes (rounded down to 4 MiB segments).
    pub(crate) size_bytes: usize,
    /// Whether released segments enter the inaccessible quarantine ring.
    pub(crate) quarantine: bool,
    /// Maximum segments kept with committed headers in the pool-wide cache.
    pub(crate) segment_cache_max: usize,
}

impl RegionConfig {
    pub(crate) fn default_for_host() -> Self {
        Self {
            size_bytes: default_region_size_bytes(),
            quarantine: cfg!(any(debug_assertions, test)),
            segment_cache_max: DEFAULT_SEGMENT_CACHE_MAX,
        }
    }
}

fn default_region_size_bytes() -> usize {
    let mut status: MEMORYSTATUSEX =
        // SAFETY: `MEMORYSTATUSEX` is a plain Win32 POD struct; zeroing and
        // setting `dwLength` initializes it as required by `GlobalMemoryStatusEx`.
        unsafe { std::mem::zeroed() };
    status.dwLength = size_of::<MEMORYSTATUSEX>() as u32;
    // SAFETY: `status` is valid and `dwLength` is initialized.
    let ok = unsafe { GlobalMemoryStatusEx(&mut status) };
    let commit_limit = if ok != 0 {
        usize::try_from(status.ullTotalPageFile).unwrap_or(DEFAULT_REGION_MAX)
    } else {
        DEFAULT_REGION_MIN
    };
    let clamped = commit_limit
        .saturating_mul(2)
        .clamp(DEFAULT_REGION_MIN, DEFAULT_REGION_MAX);
    clamped & !SEGMENT_MASK
}

#[derive(Clone, Copy, Debug)]
struct LargeHold {
    /// Segments currently committed (or in active use) by the large block.
    committed_segments: usize,
    /// Total contiguous segments currently owned in the region (`>= committed_segments`).
    reserved_segments: usize,
}

struct RegionInner {
    /// Disjoint free segment runs: `start_segment -> run_len`.
    free_runs: BTreeMap<usize, usize>,
    /// Active large-block runs keyed by `start_segment`, so address-space
    /// pressure can trim growth holds largest-first without touching headers.
    large_holds: HashMap<usize, LargeHold>,
    /// Bounded cache of normal segments whose page 0 header stays committed.
    segment_cache: Vec<usize>,
    segment_cache_max: usize,
    /// Bounded FIFO ring of decommitted (`PAGE_NOACCESS`) segments held after
    /// arena release so dangling pointers fault immediately.
    quarantine: VecDeque<usize>,
    quarantine_cap: usize,
    /// Statistics for diagnostics and testing.
    quarantine_evictions: u64,
    growth_hold_trims: u64,
}

impl RegionInner {
    fn free_segments_count(&self) -> usize {
        self.free_runs.values().copied().sum()
    }

    /// Insert a free segment range `[start, start + len)`, coalescing with
    /// adjacent free runs on either side.
    fn insert_free_run(&mut self, mut start: usize, mut len: usize) {
        if len == 0 {
            return;
        }
        if let Some((&prev_start, &prev_len)) = self.free_runs.range(..start).next_back()
            && prev_start + prev_len == start
        {
            self.free_runs.remove(&prev_start);
            start = prev_start;
            len += prev_len;
        }
        let end = start + len;
        if let Some(next_len) = self.free_runs.remove(&end) {
            len += next_len;
        }
        self.free_runs.insert(start, len);
    }

    /// Take `count` segments from the start of the free run at `run_start`.
    fn take_from_run(&mut self, run_start: usize, count: usize) {
        let run_len = self
            .free_runs
            .remove(&run_start)
            .expect("free run must exist");
        debug_assert!(run_len >= count);
        if run_len > count {
            self.free_runs.insert(run_start + count, run_len - count);
        }
    }

    /// Find the best free run for a contiguous request of `min_segs..=desired_segs`.
    /// Prefers the first run `>= desired_segs`; otherwise returns the largest
    /// available run `>= min_segs`.
    fn find_run(&self, min_segs: usize, desired_segs: usize) -> Option<(usize, usize)> {
        let mut best: Option<(usize, usize)> = None;
        for (&start, &len) in &self.free_runs {
            if len >= desired_segs {
                return Some((start, desired_segs));
            }
            if len >= min_segs && best.is_none_or(|(_, best_len)| len > best_len) {
                best = Some((start, len));
            }
        }
        best
    }

    /// Push decommitted segments `[start, start + count)` into the quarantine
    /// ring (if enabled), evicting oldest segments back to `free_runs` when full.
    fn return_decommitted(&mut self, start: usize, count: usize, use_quarantine: bool) {
        if use_quarantine && self.quarantine_cap > 0 {
            for seg in start..start + count {
                self.quarantine.push_back(seg);
                while self.quarantine.len() > self.quarantine_cap {
                    if let Some(evicted) = self.quarantine.pop_front() {
                        self.quarantine_evictions += 1;
                        self.insert_free_run(evicted, 1);
                    }
                }
            }
        } else {
            self.insert_free_run(start, count);
        }
    }

    /// Trim the single largest large-block growth hold, returning `true` if any
    /// hold segments were reclaimed.
    fn trim_largest_growth_hold(&mut self) -> bool {
        let victim = self
            .large_holds
            .iter()
            .filter_map(|(&start, hold)| {
                let excess = hold
                    .reserved_segments
                    .saturating_sub(hold.committed_segments);
                (excess > 0).then_some((start, excess))
            })
            .max_by_key(|&(_, excess)| excess);
        let Some((start, excess)) = victim else {
            return false;
        };
        let hold = self.large_holds.get_mut(&start).unwrap();
        let trim_start = start + hold.committed_segments;
        hold.reserved_segments = hold.committed_segments;
        self.growth_hold_trims += 1;
        self.insert_free_run(trim_start, excess);
        true
    }

    /// Evict one oldest quarantined segment back to `free_runs` under severe
    /// address-space pressure.
    fn evict_one_quarantined(&mut self) -> bool {
        if let Some(seg) = self.quarantine.pop_front() {
            self.quarantine_evictions += 1;
            self.insert_free_run(seg, 1);
            true
        } else {
            false
        }
    }
}

/// Snapshot of [`Region`] address-space and quarantine state.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct RegionStats {
    pub(crate) base: usize,
    pub(crate) size: usize,
    pub(crate) total_segments: usize,
    pub(crate) free_segments: usize,
    pub(crate) cached_segments: usize,
    pub(crate) quarantined_segments: usize,
    pub(crate) quarantine_cap: usize,
    pub(crate) quarantine_evictions: u64,
    pub(crate) growth_hold_trims: u64,
}

/// Single contiguous `MEM_RESERVE` virtual-address region shared by all worker
/// arenas.
pub(crate) struct Region {
    /// Original pointer returned by `VirtualAlloc(MEM_RESERVE)` for `MEM_RELEASE`.
    raw_base: *mut c_void,
    /// 4 MiB-aligned start of the usable segment space inside the reservation.
    base: usize,
    /// Usable size in bytes (`total_segments * SEGMENT_SIZE`).
    size: usize,
    total_segments: usize,
    inner: Mutex<RegionInner>,
}

// SAFETY: `raw_base` / `base` / `size` are immutable for the lifetime of the
// reservation, and all mutable segment state is protected by `inner`.
unsafe impl Send for Region {}
// SAFETY: As above.
unsafe impl Sync for Region {}

impl Drop for Region {
    fn drop(&mut self) {
        // SAFETY: `self.raw_base` was returned by `VirtualAlloc(MEM_RESERVE)`
        // and no arena outlives `Arc<Region>`.
        unsafe {
            let _ = VirtualFree(self.raw_base, 0, MEM_RELEASE);
        }
    }
}

impl Region {
    /// Reserve the default host region, stepping down gracefully if the OS
    /// refuses a huge reservation.
    pub(crate) fn new_default() -> Result<Arc<Self>, ArenaError> {
        let mut cfg = RegionConfig::default_for_host();
        loop {
            if let Ok(region) = Self::with_config(cfg) {
                return Ok(region);
            }
            if cfg.size_bytes <= REGION_STEPDOWN_MIN {
                return Err(ArenaError::OutOfMemory);
            }
            cfg.size_bytes = (cfg.size_bytes / 2).max(REGION_STEPDOWN_MIN) & !SEGMENT_MASK;
        }
    }

    /// Reserve an isolated region of `size_bytes` (rounded down to 4 MiB
    /// segments, at least 1 segment).
    pub(crate) fn with_size(size_bytes: usize, quarantine: bool) -> Result<Arc<Self>, ArenaError> {
        Self::with_config(RegionConfig {
            size_bytes,
            quarantine,
            segment_cache_max: DEFAULT_SEGMENT_CACHE_MAX,
        })
    }

    /// Reserve a region with explicit configuration.
    pub(crate) fn with_config(config: RegionConfig) -> Result<Arc<Self>, ArenaError> {
        let total_segments = config.size_bytes / SEGMENT_SIZE;
        if total_segments == 0 {
            return Err(ArenaError::OutOfMemory);
        }
        let usable_size = total_segments
            .checked_mul(SEGMENT_SIZE)
            .ok_or(ArenaError::OutOfMemory)?;
        // Reserve one extra segment so we can align `base` up to 4 MiB.
        let reserve_size = usable_size
            .checked_add(SEGMENT_SIZE)
            .ok_or(ArenaError::OutOfMemory)?;
        // SAFETY: Reserving private virtual address space with `PAGE_NOACCESS`
        // commits no physical memory and cannot alias existing mappings.
        let raw_base =
            unsafe { VirtualAlloc(null_mut(), reserve_size, MEM_RESERVE, PAGE_NOACCESS) };
        if raw_base.is_null() {
            return Err(ArenaError::OutOfMemory);
        }
        let aligned_base = align_up_unchecked(raw_base as usize, SEGMENT_SIZE);
        debug_assert!(aligned_base >= raw_base as usize);
        debug_assert!(aligned_base + usable_size <= raw_base as usize + reserve_size);

        let quarantine_cap = if config.quarantine {
            (total_segments / 4).min(QUARANTINE_MAX_BYTES / SEGMENT_SIZE)
        } else {
            0
        };
        let mut free_runs = BTreeMap::new();
        free_runs.insert(0, total_segments);

        Ok(Arc::new(Self {
            raw_base,
            base: aligned_base,
            size: usable_size,
            total_segments,
            inner: Mutex::new(RegionInner {
                free_runs,
                large_holds: HashMap::new(),
                segment_cache: Vec::new(),
                segment_cache_max: config.segment_cache_max,
                quarantine: VecDeque::new(),
                quarantine_cap,
                quarantine_evictions: 0,
                growth_hold_trims: 0,
            }),
        }))
    }

    /// Constant-time check whether `ptr` falls inside this arena region.
    #[inline]
    pub(crate) fn contains(&self, ptr: *const u8) -> bool {
        (ptr as usize).wrapping_sub(self.base) < self.size
    }

    #[inline]
    pub(crate) fn base(&self) -> usize {
        self.base
    }

    #[inline]
    pub(crate) fn size(&self) -> usize {
        self.size
    }

    #[inline]
    fn segment_addr(&self, seg_idx: usize) -> *mut u8 {
        debug_assert!(seg_idx < self.total_segments);
        (self.base + seg_idx * SEGMENT_SIZE) as *mut u8
    }

    #[inline]
    fn segment_index(&self, addr: usize) -> usize {
        debug_assert!(addr >= self.base && addr < self.base + self.size);
        debug_assert_eq!(addr & SEGMENT_MASK, 0);
        (addr - self.base) / SEGMENT_SIZE
    }

    fn lock_inner(&self) -> std::sync::MutexGuard<'_, RegionInner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn stats(&self) -> RegionStats {
        let inner = self.lock_inner();
        RegionStats {
            base: self.base,
            size: self.size,
            total_segments: self.total_segments,
            free_segments: inner.free_segments_count(),
            cached_segments: inner.segment_cache.len(),
            quarantined_segments: inner.quarantine.len(),
            quarantine_cap: inner.quarantine_cap,
            quarantine_evictions: inner.quarantine_evictions,
            growth_hold_trims: inner.growth_hold_trims,
        }
    }

    /// Decommit all cached segment headers and return those segments to the
    /// free map. Returns bytes decommitted.
    pub(crate) fn drain_segment_cache(&self) -> usize {
        let cached: Vec<usize> = {
            let mut inner = self.lock_inner();
            std::mem::take(&mut inner.segment_cache)
        };
        if cached.is_empty() {
            return 0;
        }
        for &seg_idx in &cached {
            let addr = self.segment_addr(seg_idx);
            // SAFETY: `seg_idx` was exclusively owned by the cache and its
            // page 0 header was committed.
            unsafe {
                let _ = VirtualFree(addr.cast(), PAGE_SIZE, MEM_DECOMMIT);
            }
        }
        let mut inner = self.lock_inner();
        for seg_idx in &cached {
            inner.insert_free_run(*seg_idx, 1);
        }
        cached.len() * PAGE_SIZE
    }

    /// Acquire one 4 MiB segment for a normal arena segment.
    /// Returns `(segment_index, header_already_committed)`.
    fn acquire_normal_segment(&self) -> Result<(usize, bool), ArenaError> {
        let mut inner = self.lock_inner();
        if let Some(seg_idx) = inner.segment_cache.pop() {
            return Ok((seg_idx, true));
        }
        loop {
            if let Some((&start, _)) = inner.free_runs.iter().next() {
                inner.take_from_run(start, 1);
                return Ok((start, false));
            }
            if inner.trim_largest_growth_hold() {
                continue;
            }
            if inner.evict_one_quarantined() {
                continue;
            }
            return Err(ArenaError::OutOfMemory);
        }
    }

    /// Release a normal segment whose data pages (`1..1024`) are already
    /// decommitted. When `use_quarantine` is true and quarantine is enabled,
    /// page 0 is also decommitted and the segment enters quarantine.
    fn release_normal_segment(&self, seg_idx: usize, use_quarantine: bool) {
        let mut inner = self.lock_inner();
        if use_quarantine && inner.quarantine_cap > 0 {
            drop(inner);
            // SAFETY: The arena has finished using this segment; decommitting
            // page 0 makes the entire 4 MiB segment `PAGE_NOACCESS`.
            unsafe {
                let _ = VirtualFree(self.segment_addr(seg_idx).cast(), PAGE_SIZE, MEM_DECOMMIT);
            }
            let mut inner = self.lock_inner();
            inner.return_decommitted(seg_idx, 1, true);
            return;
        }
        if !use_quarantine {
            drop(inner);
            // SAFETY: Returning an empty segment during `purge_free_pages`;
            // decommit page 0 so OS committed bytes match reported decommit.
            unsafe {
                let _ = VirtualFree(self.segment_addr(seg_idx).cast(), PAGE_SIZE, MEM_DECOMMIT);
            }
            let mut inner = self.lock_inner();
            inner.insert_free_run(seg_idx, 1);
            return;
        }
        if inner.segment_cache.len() < inner.segment_cache_max {
            inner.segment_cache.push(seg_idx);
            return;
        }
        drop(inner);
        // SAFETY: Cache is full; decommit page 0 before returning to free map.
        unsafe {
            let _ = VirtualFree(self.segment_addr(seg_idx).cast(), PAGE_SIZE, MEM_DECOMMIT);
        }
        let mut inner = self.lock_inner();
        inner.insert_free_run(seg_idx, 1);
    }

    /// Acquire a contiguous run of `min_segs..=desired_segs` segments for a
    /// large block, registering the excess as a trimmable growth hold.
    fn acquire_large_segments(
        &self,
        min_segs: usize,
        desired_segs: usize,
    ) -> Result<(usize, usize), ArenaError> {
        debug_assert!(min_segs >= 1 && desired_segs >= min_segs);
        let mut drained_cache = false;
        loop {
            {
                let mut inner = self.lock_inner();
                if let Some((start, taken)) = inner.find_run(min_segs, desired_segs) {
                    inner.take_from_run(start, taken);
                    inner.large_holds.insert(
                        start,
                        LargeHold {
                            committed_segments: min_segs,
                            reserved_segments: taken,
                        },
                    );
                    return Ok((start, taken));
                }
                if inner.trim_largest_growth_hold() {
                    continue;
                }
                if !drained_cache && !inner.segment_cache.is_empty() {
                    // Drain cached normal segments outside the lock below.
                } else if inner.evict_one_quarantined() {
                    continue;
                } else {
                    return Err(ArenaError::OutOfMemory);
                }
            }
            drained_cache = true;
            let _ = self.drain_segment_cache();
        }
    }

    /// Try to extend a large block's committed segment count within its
    /// existing growth hold.
    fn try_extend_large_hold(&self, start_segment: usize, new_committed_segs: usize) -> bool {
        let mut inner = self.lock_inner();
        let Some(hold) = inner.large_holds.get_mut(&start_segment) else {
            return false;
        };
        if new_committed_segs <= hold.reserved_segments {
            if new_committed_segs > hold.committed_segments {
                hold.committed_segments = new_committed_segs;
            }
            true
        } else {
            false
        }
    }

    /// Update a large block's committed segment count downward (e.g. after
    /// shrink or rollback), turning vacated segments into trimmable growth hold.
    fn set_large_committed_segments(&self, start_segment: usize, committed_segs: usize) {
        let mut inner = self.lock_inner();
        if let Some(hold) = inner.large_holds.get_mut(&start_segment) {
            debug_assert!(committed_segs <= hold.reserved_segments);
            hold.committed_segments = committed_segs;
        }
    }

    /// Release a large block whose committed segments have already been
    /// decommitted.
    fn release_large_segments(&self, start_segment: usize, use_quarantine: bool) {
        let mut inner = self.lock_inner();
        if let Some(hold) = inner.large_holds.remove(&start_segment) {
            inner.return_decommitted(start_segment, hold.reserved_segments, use_quarantine);
        }
    }

    /// Scan an arbitrary readable memory range `[start, start + len)` for any
    /// `usize`-aligned word pointing into this arena region (PS-4 post-job
    /// static-data guard).
    ///
    /// Returns `Some((pointing_address, byte_offset_from_start))` on the first
    /// hit, or `None` if the range is clean.
    ///
    /// # Safety
    /// `[start, start + len)` must be valid for reads for the duration of this
    /// call.
    pub(crate) unsafe fn scan_range_for_pointers(
        &self,
        start: *const u8,
        len: usize,
    ) -> Option<(*const u8, usize)> {
        let start_addr = start as usize;
        let end_addr = start_addr.saturating_add(len);
        let word_size = size_of::<usize>();
        let mut cursor = align_up(start_addr, word_size)?;
        while cursor
            .checked_add(word_size)
            .is_some_and(|next| next <= end_addr)
        {
            // SAFETY: `cursor` is `usize`-aligned and `[cursor, cursor + word_size)`
            // lies within `[start, start + len)`.
            let word = unsafe { (cursor as *const usize).read() };
            let ptr = word as *const u8;
            if self.contains(ptr) {
                return Some((ptr, cursor - start_addr));
            }
            cursor += word_size;
        }
        None
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SegmentKind {
    Normal = 1,
    Large = 2,
}

/// First 4 KiB page of a normal (small/medium) 4 MiB segment.
#[repr(C)]
struct NormalSegmentHeader {
    kind: SegmentKind,
    _pad: [u8; 7],
    arena_id: u64,
    owner_tid: u32,
    free_pages: u16,
    _pad2: u16,
    prev: *mut NormalSegmentHeader,
    next: *mut NormalSegmentHeader,
    /// Bit `p` is 1 iff page `p` (`0..1024`) is currently `MEM_COMMIT`.
    committed_bitmap: [u64; PAGES_PER_SEGMENT / 64],
    /// Local span slots (`0..64`) mapping to `Arena::spans` slab indices.
    span_slots: [u32; MAX_SPANS_PER_SEGMENT],
    /// Bit `i` is 1 iff `span_slots[i]` is free.
    span_slot_free_mask: u64,
    /// One 2-byte entry per 4 KiB page (`page 0` is this header).
    page_map: [u16; PAGES_PER_SEGMENT],
}

const _: () = assert!(size_of::<NormalSegmentHeader>() <= PAGE_SIZE);

impl NormalSegmentHeader {
    fn init(&mut self, arena_id: u64, owner_tid: u32) {
        self.kind = SegmentKind::Normal;
        self._pad = [0; 7];
        self.arena_id = arena_id;
        self.owner_tid = owner_tid;
        self.free_pages = USABLE_PAGES_PER_SEGMENT as u16;
        self._pad2 = 0;
        self.prev = null_mut();
        self.next = null_mut();
        self.committed_bitmap = [0; PAGES_PER_SEGMENT / 64];
        self.committed_bitmap[0] = 1; // Page 0 (this header) is committed.
        self.span_slots = [NONE_SPAN; MAX_SPANS_PER_SEGMENT];
        self.span_slot_free_mask = u64::MAX;
        self.page_map = [PAGE_FREE; PAGES_PER_SEGMENT];
    }

    #[inline]
    fn is_page_committed(&self, page: usize) -> bool {
        debug_assert!(page < PAGES_PER_SEGMENT);
        (self.committed_bitmap[page >> 6] & (1u64 << (page & 63))) != 0
    }

    #[inline]
    fn set_page_committed(&mut self, page: usize, committed: bool) {
        debug_assert!(page < PAGES_PER_SEGMENT);
        let word = &mut self.committed_bitmap[page >> 6];
        let bit = 1u64 << (page & 63);
        if committed {
            *word |= bit;
        } else {
            *word &= !bit;
        }
    }

    fn count_committed_in_range(&self, start: usize, end: usize) -> usize {
        let mut count = 0;
        for page in start..end {
            if self.is_page_committed(page) {
                count += 1;
            }
        }
        count
    }

    fn alloc_local_span_slot(&mut self, slab_idx: u32) -> usize {
        debug_assert_ne!(self.span_slot_free_mask, 0);
        let slot = self.span_slot_free_mask.trailing_zeros() as usize;
        self.span_slot_free_mask &= !(1u64 << slot);
        self.span_slots[slot] = slab_idx;
        slot
    }

    fn free_local_span_slot(&mut self, slot: usize) {
        debug_assert!(slot < MAX_SPANS_PER_SEGMENT);
        debug_assert_eq!(self.span_slot_free_mask & (1u64 << slot), 0);
        self.span_slots[slot] = NONE_SPAN;
        self.span_slot_free_mask |= 1u64 << slot;
    }

    fn find_free_run(&self, needed: usize, align_pages: usize) -> Option<usize> {
        if usize::from(self.free_pages) < needed {
            return None;
        }
        let mut p = align_up_unchecked(1, align_pages);
        while p + needed <= PAGES_PER_SEGMENT {
            if self.page_map[p] != PAGE_FREE {
                let step = match page_tag(self.page_map[p]) {
                    TAG_MEDIUM_START => page_payload(self.page_map[p]).max(1),
                    _ => 1,
                };
                p = align_up_unchecked(p + step, align_pages);
                continue;
            }
            let mut end = p + 1;
            while end < p + needed && self.page_map[end] == PAGE_FREE {
                end += 1;
            }
            if end == p + needed {
                return Some(p);
            }
            p = align_up_unchecked(end + 1, align_pages);
        }
        None
    }
}

/// First 4 KiB page of a large block (`>= 1 MiB` or builder).
#[repr(C)]
struct LargeSegmentHeader {
    kind: SegmentKind,
    _pad: [u8; 7],
    arena_id: u64,
    owner_tid: u32,
    _pad2: u32,
    start_segment: usize,
    /// Segments currently committed (at least 1 for the header page).
    committed_segments: usize,
    /// Byte offset from segment base to the payload (`PAGE_SIZE..SEGMENT_SIZE`).
    payload_offset: usize,
    /// Requested alignment of the payload.
    align: usize,
    /// Total committed bytes (header page + committed payload bytes).
    committed_bytes: usize,
    /// Usable payload bytes (multiple of `PAGE_SIZE`, may be 0 for an empty builder).
    usable_bytes: usize,
    prev: *mut LargeSegmentHeader,
    next: *mut LargeSegmentHeader,
}

const _: () = assert!(size_of::<LargeSegmentHeader>() <= PAGE_SIZE);
const _: () = assert!(std::mem::offset_of!(NormalSegmentHeader, kind) == 0);
const _: () = assert!(std::mem::offset_of!(LargeSegmentHeader, kind) == 0);

/// Metadata for one active small-block span, stored in `Arena::spans`.
struct SpanMeta {
    segment: *mut NormalSegmentHeader,
    free_head: *mut u8,
    prev: u32,
    next: u32,
    start_page: u16,
    page_count: u16,
    bump_index: u16,
    live_count: u16,
    capacity: u16,
    class_idx: u8,
    local_slot: u8,
    in_partial: bool,
    active: bool,
}

impl SpanMeta {
    #[inline]
    fn base_ptr(&self) -> *mut u8 {
        // SAFETY: `start_page` is in `1..PAGES_PER_SEGMENT` within the 4 MiB segment.
        unsafe {
            self.segment
                .cast::<u8>()
                .add(usize::from(self.start_page) * PAGE_SIZE)
        }
    }

    #[inline]
    fn has_space(&self) -> bool {
        !self.free_head.is_null() || self.bump_index < self.capacity
    }
}

static NEXT_ARENA_ID: AtomicU64 = AtomicU64::new(1);

#[inline]
fn current_tid() -> u32 {
    // SAFETY: `GetCurrentThreadId` has no preconditions.
    unsafe { GetCurrentThreadId() }
}

/// Per-job worker arena allocator.
pub(crate) struct Arena {
    id: u64,
    region: Arc<Region>,
    owner_tid: u32,
    memory_limit: Option<usize>,
    normal_head: *mut NormalSegmentHeader,
    large_head: *mut LargeSegmentHeader,
    /// Intrusive list heads (slab indices) of spans with free space per class.
    partial_spans: [u32; SMALL_CLASS_COUNT],
    spans: Vec<SpanMeta>,
    free_span_slots: Vec<u32>,
    usable_live: usize,
    committed: usize,
    peak_usable: usize,
    peak_committed: usize,
    block_count: usize,
    free_committed_bytes: usize,
    credit_remaining: usize,
    pending_decommitted: usize,
    released: bool,
}

// SAFETY: An `Arena` exclusively owns all segments and blocks linked from it.
// Moving it to a worker or claimant thread (when not concurrently running) is
// sound because `Region` is `Send + Sync`.
unsafe impl Send for Arena {}

impl Drop for Arena {
    fn drop(&mut self) {
        if !self.released {
            let _ = self.release_all();
        }
    }
}

impl Arena {
    /// Create a new arena backed by `region`.
    pub(crate) fn new(region: Arc<Region>, memory_limit: Option<usize>) -> Self {
        Self {
            id: NEXT_ARENA_ID.fetch_add(1, Ordering::Relaxed),
            region,
            owner_tid: current_tid(),
            memory_limit,
            normal_head: null_mut(),
            large_head: null_mut(),
            partial_spans: [NONE_SPAN; SMALL_CLASS_COUNT],
            spans: Vec::new(),
            free_span_slots: Vec::new(),
            usable_live: 0,
            committed: 0,
            peak_usable: 0,
            peak_committed: 0,
            block_count: 0,
            free_committed_bytes: 0,
            credit_remaining: 0,
            pending_decommitted: 0,
            released: false,
        }
    }

    pub(crate) fn id(&self) -> u64 {
        self.id
    }

    pub(crate) fn region(&self) -> &Arc<Region> {
        &self.region
    }

    /// Update the thread id recorded for debug cross-thread free checks (e.g.
    /// when an arena created on a scheduler thread is handed to a worker).
    pub(crate) fn bind_to_current_thread(&mut self) {
        let tid = current_tid();
        self.owner_tid = tid;
        let mut seg = self.normal_head;
        while !seg.is_null() {
            // SAFETY: `seg` is a live normal segment owned by this arena.
            unsafe {
                (*seg).owner_tid = tid;
                seg = (*seg).next;
            }
        }
        let mut large = self.large_head;
        while !large.is_null() {
            // SAFETY: `large` is a live large segment owned by this arena.
            unsafe {
                (*large).owner_tid = tid;
                large = (*large).next;
            }
        }
    }

    pub(crate) fn usable_live(&self) -> usize {
        self.usable_live
    }

    pub(crate) fn committed(&self) -> usize {
        self.committed
    }

    pub(crate) fn peak_usable(&self) -> usize {
        self.peak_usable
    }

    pub(crate) fn peak_committed(&self) -> usize {
        self.peak_committed
    }

    pub(crate) fn block_count(&self) -> usize {
        self.block_count
    }

    pub(crate) fn free_committed_bytes(&self) -> usize {
        self.free_committed_bytes
    }

    pub(crate) fn credit_remaining(&self) -> usize {
        self.credit_remaining
    }

    /// Give up the unspent credit, so the scheduler can lower `charged` by
    /// it: a job entering a wait holds only what it has used (W2).
    pub(crate) fn take_credit(&mut self) -> usize {
        std::mem::take(&mut self.credit_remaining)
    }

    /// Take any bytes decommitted inline (e.g. during large-block shrinks) so
    /// the scheduler can lower `charged` under lock.
    #[inline]
    pub(crate) fn take_pending_decommitted(&mut self) -> usize {
        let pending = self.pending_decommitted;
        if pending != 0 {
            self.pending_decommitted = 0;
        }
        pending
    }

    /// Whether free committed pages exceed `max(1 MiB, 12.5% of usable live)`.
    #[inline]
    pub(crate) fn should_purge(&self) -> bool {
        self.free_committed_bytes > PURGE_MIN_FREE_BYTES.max(self.usable_live / 8)
    }

    #[inline]
    fn record_peaks(&mut self) {
        if self.usable_live > self.peak_usable {
            self.peak_usable = self.usable_live;
        }
        if self.committed > self.peak_committed {
            self.peak_committed = self.committed;
        }
    }

    #[inline]
    fn ensure_credit(
        &mut self,
        need: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<(), ArenaError> {
        if self.credit_remaining >= need {
            return Ok(());
        }
        let deficit = need - self.credit_remaining;
        let granted = credit.request_credit(deficit)?;
        if granted < deficit {
            return Err(ArenaError::OutOfMemory);
        }
        self.credit_remaining = self
            .credit_remaining
            .checked_add(granted)
            .ok_or(ArenaError::OutOfMemory)?;
        Ok(())
    }

    #[inline]
    fn consume_credit_for_commit(&mut self, bytes: usize) {
        debug_assert!(self.credit_remaining >= bytes);
        self.credit_remaining -= bytes;
        self.committed += bytes;
        if self.committed > self.peak_committed {
            self.peak_committed = self.committed;
        }
    }

    /// Allocate a block of at least `size` bytes aligned to `align`.
    /// Returns `(ptr, usable_bytes)`.
    pub(crate) fn alloc(
        &mut self,
        size: usize,
        align: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<(*mut u8, usize), ArenaError> {
        if self.released || !align.is_power_of_two() || align > MAX_ALIGN {
            return Err(ArenaError::OutOfMemory);
        }
        let req = size.max(1);
        if req <= SMALL_MAX && align <= PAGE_SIZE {
            let class_idx = small_class_index(req, align);
            let ptr = self.alloc_small(class_idx, credit)?;
            let usable = SMALL_CLASSES[class_idx];
            debug_assert_eq!((ptr as usize) % align, 0);
            return Ok((ptr, usable));
        }
        if req < LARGE_MIN {
            let pages = req.div_ceil(PAGE_SIZE);
            let align_pages = align.max(PAGE_SIZE) / PAGE_SIZE;
            if pages <= USABLE_PAGES_PER_SEGMENT {
                let ptr = self.alloc_medium(pages, align_pages, credit)?;
                let usable = pages * PAGE_SIZE;
                debug_assert_eq!((ptr as usize) % align, 0);
                return Ok((ptr, usable));
            }
        }
        self.alloc_large(req, align, None, credit)
    }

    /// Return the usable byte size of a live arena block in O(1).
    ///
    /// # Safety
    /// `ptr` must be a live allocation returned by this arena.
    pub(crate) unsafe fn usable_size(&self, ptr: *const u8) -> usize {
        debug_assert!(self.region.contains(ptr));
        let seg_addr = (ptr as usize) & !SEGMENT_MASK;
        // SAFETY: Every live allocation lies in a segment whose page 0 starts
        // with `SegmentKind`.
        let kind = unsafe { *(seg_addr as *const SegmentKind) };
        match kind {
            SegmentKind::Large => {
                // SAFETY: Segment kind is `Large`.
                unsafe { (*(seg_addr as *const LargeSegmentHeader)).usable_bytes }
            }
            SegmentKind::Normal => {
                let page = ((ptr as usize) & SEGMENT_MASK) / PAGE_SIZE;
                // SAFETY: Segment kind is `Normal`.
                let entry = unsafe { (*(seg_addr as *const NormalSegmentHeader)).page_map[page] };
                match page_tag(entry) {
                    TAG_SMALL_SPAN => SMALL_CLASSES[small_entry_class(entry)],
                    TAG_MEDIUM_START => page_payload(entry) * PAGE_SIZE,
                    _ => unreachable!("pointer does not address a live arena block"),
                }
            }
        }
    }

    /// Free a block previously returned by `alloc` or `realloc`. Returns the
    /// usable bytes freed (0 for null).
    ///
    /// # Safety
    /// `ptr` must be null or a live allocation returned by this arena.
    pub(crate) unsafe fn dealloc(&mut self, ptr: *mut u8) -> usize {
        if ptr.is_null() {
            return 0;
        }
        debug_assert!(!self.released, "dealloc on released arena");
        debug_assert!(self.region.contains(ptr), "pointer outside arena region");
        let seg_addr = (ptr as usize) & !SEGMENT_MASK;
        // SAFETY: `ptr` is inside a live segment whose page 0 begins with `SegmentKind`.
        let kind = unsafe { *(seg_addr as *const SegmentKind) };
        match kind {
            SegmentKind::Large => {
                // SAFETY: Segment kind is `Large`.
                unsafe { self.dealloc_large(seg_addr as *mut LargeSegmentHeader, ptr) }
            }
            SegmentKind::Normal => {
                // SAFETY: Segment kind is `Normal`.
                unsafe { self.dealloc_normal(seg_addr as *mut NormalSegmentHeader, ptr) }
            }
        }
    }

    /// Resize a live allocation, returning `(new_ptr, old_usable, new_usable)`.
    ///
    /// Preserves `min(old_usable, new_size)` bytes. When moving across kinds,
    /// classes, or alignments, reserves and allocates the new block before
    /// freeing the old one (Rule R4).
    ///
    /// # Safety
    /// `ptr` must be null or a live allocation returned by this arena.
    pub(crate) unsafe fn realloc(
        &mut self,
        ptr: *mut u8,
        new_size: usize,
        new_align: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<(*mut u8, usize, usize), ArenaError> {
        if ptr.is_null() {
            let (new_ptr, new_usable) = self.alloc(new_size, new_align, credit)?;
            return Ok((new_ptr, 0, new_usable));
        }
        if self.released || !new_align.is_power_of_two() || new_align > MAX_ALIGN {
            return Err(ArenaError::OutOfMemory);
        }
        debug_assert!(self.region.contains(ptr), "pointer outside arena region");
        let req = new_size.max(1);
        let seg_addr = (ptr as usize) & !SEGMENT_MASK;
        // SAFETY: `ptr` lies in a live segment whose header starts with `SegmentKind`.
        let kind = unsafe { *(seg_addr as *const SegmentKind) };

        let old_usable = match kind {
            SegmentKind::Normal => {
                let seg = seg_addr as *mut NormalSegmentHeader;
                let page = ((ptr as usize) & SEGMENT_MASK) / PAGE_SIZE;
                // SAFETY: `seg` is a live normal segment owned by this arena.
                let entry = unsafe {
                    debug_assert_eq!((*seg).arena_id, self.id, "realloc of foreign arena block");
                    debug_assert_eq!(
                        (*seg).owner_tid,
                        current_tid(),
                        "cross-thread realloc of arena block"
                    );
                    (*seg).page_map[page]
                };
                match page_tag(entry) {
                    TAG_SMALL_SPAN => {
                        let old_class = small_entry_class(entry);
                        let old_usable = SMALL_CLASSES[old_class];
                        if req <= SMALL_MAX && new_align <= PAGE_SIZE {
                            let new_class = small_class_index(req, new_align);
                            if new_class == old_class && (ptr as usize).is_multiple_of(new_align) {
                                return Ok((ptr, old_usable, old_usable));
                            }
                        }
                        old_usable
                    }
                    TAG_MEDIUM_START => {
                        let old_pages = page_payload(entry);
                        let old_usable = old_pages * PAGE_SIZE;
                        let target_is_medium =
                            (req > SMALL_MAX || new_align > PAGE_SIZE) && req < LARGE_MIN;
                        if target_is_medium && (ptr as usize).is_multiple_of(new_align) {
                            let new_pages = req.div_ceil(PAGE_SIZE);
                            if new_pages == old_pages {
                                return Ok((ptr, old_usable, old_usable));
                            }
                            if new_pages < old_pages {
                                // SAFETY: Shrinking a live medium run in place.
                                unsafe {
                                    self.shrink_medium_in_place(seg, page, old_pages, new_pages)
                                };
                                return Ok((ptr, old_usable, new_pages * PAGE_SIZE));
                            }
                            // Try extending into immediately adjacent free pages.
                            // SAFETY: `seg` and `page..page+old_pages` are a live medium run.
                            if unsafe {
                                self.try_grow_medium_in_place(
                                    seg, page, old_pages, new_pages, credit,
                                )?
                            } {
                                return Ok((ptr, old_usable, new_pages * PAGE_SIZE));
                            }
                        }
                        old_usable
                    }
                    _ => unreachable!("pointer does not address a live arena block"),
                }
            }
            SegmentKind::Large => {
                let hdr = seg_addr as *mut LargeSegmentHeader;
                // SAFETY: `hdr` is a live large segment owned by this arena.
                let old_usable = unsafe {
                    debug_assert_eq!((*hdr).arena_id, self.id, "realloc of foreign arena block");
                    debug_assert_eq!(
                        (*hdr).owner_tid,
                        current_tid(),
                        "cross-thread realloc of arena block"
                    );
                    debug_assert_eq!(ptr as usize, seg_addr + (*hdr).payload_offset);
                    (*hdr).usable_bytes
                };
                if req >= LARGE_MIN && (ptr as usize).is_multiple_of(new_align) {
                    let new_usable = align_up(req, PAGE_SIZE).ok_or(ArenaError::OutOfMemory)?;
                    if new_usable == old_usable {
                        return Ok((ptr, old_usable, old_usable));
                    }
                    if new_usable < old_usable {
                        // SAFETY: Shrinking a live large block in place.
                        unsafe { self.shrink_large_in_place(hdr, new_usable) };
                        return Ok((ptr, old_usable, new_usable));
                    }
                    // Try extending in place within committed or held segments.
                    // SAFETY: `hdr` is a live large block owned by this arena.
                    if unsafe { self.try_grow_large_in_place(hdr, new_usable, credit)? } {
                        return Ok((ptr, old_usable, new_usable));
                    }
                }
                old_usable
            }
        };

        // Move path: allocate destination first so old and new coexist during copy.
        let (new_ptr, new_usable) = self.alloc(new_size, new_align, credit)?;
        let copy_len = old_usable.min(new_size);
        if copy_len > 0 {
            // SAFETY: `ptr` and `new_ptr` are distinct live allocations with at
            // least `copy_len` bytes each.
            unsafe { copy_nonoverlapping(ptr, new_ptr, copy_len) };
        }
        // SAFETY: `ptr` is still live and owned by this arena.
        let freed = unsafe { self.dealloc(ptr) };
        debug_assert_eq!(freed, old_usable);
        Ok((new_ptr, old_usable, new_usable))
    }

    /// Decommit free spans and free medium runs, returning bytes decommitted.
    ///
    /// Decommitted bytes are NEVER recycled into `credit_remaining`; the caller
    /// lowers `charged` under the scheduler lock by the returned count.
    /// Safe to invoke from a claimant thread while the job is stopped/paused.
    pub(crate) fn purge_free_pages(&mut self) -> usize {
        if self.released {
            return 0;
        }
        let mut decommitted = 0usize;
        let mut seg = self.normal_head;
        while !seg.is_null() {
            // SAFETY: `seg` is a live normal segment owned by this arena.
            let next = unsafe { (*seg).next };
            // SAFETY: As above.
            let seg_free_pages = unsafe { usize::from((*seg).free_pages) };
            if seg_free_pages == USABLE_PAGES_PER_SEGMENT {
                // Entire segment is free: decommit all committed data pages and
                // release the segment (including its 4 KiB header) back to the
                // region's free map.
                // SAFETY: `seg` has no live blocks and is exclusively owned.
                let data_committed_pages =
                    unsafe { (*seg).count_committed_in_range(1, PAGES_PER_SEGMENT) };
                if data_committed_pages > 0 {
                    // SAFETY: Decommitting uncommitted/committed data pages of
                    // an empty segment owned by this arena.
                    unsafe {
                        let _ = VirtualFree(
                            seg.cast::<u8>().add(PAGE_SIZE).cast(),
                            SEGMENT_SIZE - PAGE_SIZE,
                            MEM_DECOMMIT,
                        );
                    }
                    let data_bytes = data_committed_pages * PAGE_SIZE;
                    self.free_committed_bytes -= data_bytes;
                    self.committed -= data_bytes;
                    decommitted += data_bytes;
                }
                // SAFETY: Unlink `seg` from `self.normal_head` before releasing page 0.
                unsafe { self.unlink_normal_segment(seg) };
                let seg_idx = self.region.segment_index(seg as usize);
                self.region.release_normal_segment(seg_idx, false);
                self.committed -= PAGE_SIZE;
                decommitted += PAGE_SIZE;
            } else if seg_free_pages > 0 {
                // Decommit every contiguous run of committed `Free` pages.
                let mut p = 1;
                while p < PAGES_PER_SEGMENT {
                    // SAFETY: `seg` is valid and `p < PAGES_PER_SEGMENT`.
                    let is_free_committed =
                        unsafe { (*seg).page_map[p] == PAGE_FREE && (*seg).is_page_committed(p) };
                    if !is_free_committed {
                        p += 1;
                        continue;
                    }
                    let run_start = p;
                    p += 1;
                    while p < PAGES_PER_SEGMENT {
                        // SAFETY: As above.
                        let cont = unsafe {
                            (*seg).page_map[p] == PAGE_FREE && (*seg).is_page_committed(p)
                        };
                        if !cont {
                            break;
                        }
                        p += 1;
                    }
                    let run_pages = p - run_start;
                    let run_bytes = run_pages * PAGE_SIZE;
                    // SAFETY: All pages in `[run_start, p)` are `Free` and committed.
                    unsafe {
                        let _ = VirtualFree(
                            seg.cast::<u8>().add(run_start * PAGE_SIZE).cast(),
                            run_bytes,
                            MEM_DECOMMIT,
                        );
                        for page in run_start..p {
                            (*seg).set_page_committed(page, false);
                        }
                    }
                    self.free_committed_bytes -= run_bytes;
                    self.committed -= run_bytes;
                    decommitted += run_bytes;
                }
            }
            seg = next;
        }
        decommitted
    }

    /// Release the entire arena wholesale, returning final live and peak stats.
    ///
    /// Idempotent. Safe to invoke from a claimant thread.
    pub(crate) fn release_all(&mut self) -> ArenaReleaseStats {
        if self.released {
            return ArenaReleaseStats {
                usable_live: 0,
                block_count: 0,
                committed_released: 0,
                peak_usable: self.peak_usable,
                peak_committed: self.peak_committed,
            };
        }
        let stats = ArenaReleaseStats {
            usable_live: self.usable_live,
            block_count: self.block_count,
            committed_released: self.committed,
            peak_usable: self.peak_usable,
            peak_committed: self.peak_committed,
        };

        let mut seg = self.normal_head;
        while !seg.is_null() {
            // SAFETY: `seg` is a live normal segment owned by this arena.
            let next = unsafe { (*seg).next };
            let seg_idx = self.region.segment_index(seg as usize);
            // SAFETY: Decommit all data pages `1..1024`; `release_normal_segment`
            // either caches page 0 or decommits it for quarantine/free map.
            unsafe {
                (*seg).arena_id = 0;
                let _ = VirtualFree(
                    seg.cast::<u8>().add(PAGE_SIZE).cast(),
                    SEGMENT_SIZE - PAGE_SIZE,
                    MEM_DECOMMIT,
                );
            }
            self.region.release_normal_segment(seg_idx, true);
            seg = next;
        }
        self.normal_head = null_mut();

        let mut large = self.large_head;
        while !large.is_null() {
            // SAFETY: `large` is a live large segment owned by this arena.
            let (next, start_segment, committed_segments) = unsafe {
                (*large).arena_id = 0;
                (
                    (*large).next,
                    (*large).start_segment,
                    (*large).committed_segments,
                )
            };
            // SAFETY: Decommit the entire committed segment span (header included).
            unsafe {
                let _ = VirtualFree(
                    large.cast(),
                    committed_segments * SEGMENT_SIZE,
                    MEM_DECOMMIT,
                );
            }
            self.region.release_large_segments(start_segment, true);
            large = next;
        }
        self.large_head = null_mut();

        self.partial_spans = [NONE_SPAN; SMALL_CLASS_COUNT];
        self.spans.clear();
        self.free_span_slots.clear();
        self.usable_live = 0;
        self.committed = 0;
        self.block_count = 0;
        self.free_committed_bytes = 0;
        self.credit_remaining = 0;
        self.pending_decommitted = 0;
        self.released = true;

        stats
    }

    // ---- Small block internals ----

    fn alloc_small(
        &mut self,
        class_idx: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<*mut u8, ArenaError> {
        let class_size = SMALL_CLASSES[class_idx];
        let slab_idx = if self.partial_spans[class_idx] != NONE_SPAN {
            self.partial_spans[class_idx]
        } else {
            self.create_span(class_idx, credit)?
        };

        let span = &self.spans[slab_idx as usize];
        if !span.free_head.is_null() {
            let ptr = span.free_head;
            // SAFETY: Freed small blocks hold an aligned intrusive next pointer.
            let next_free = unsafe { ptr.cast::<*mut u8>().read() };
            let span = &mut self.spans[slab_idx as usize];
            span.free_head = next_free;
            span.live_count += 1;
            let now_full = !span.has_space();
            if now_full {
                self.unlink_partial_span(slab_idx);
            }
            self.usable_live += class_size;
            self.block_count += 1;
            self.record_peaks();
            return Ok(ptr);
        }

        // Bump-allocate next slot, committing only the pages this block touches.
        let bump_index = usize::from(span.bump_index);
        let start_page = usize::from(span.start_page);
        let seg = span.segment;
        let offset = bump_index * class_size;
        let first_page = start_page + offset / PAGE_SIZE;
        let last_page = start_page + (offset + class_size - 1) / PAGE_SIZE;

        // SAFETY: `seg` is a live normal segment owned by this arena.
        if let Err(err) =
            unsafe { self.commit_normal_pages(seg, first_page, last_page + 1, credit) }
        {
            // If this span was freshly created and never handed out a block,
            // return it immediately so no empty span lingers in `partial_spans`.
            if self.spans[slab_idx as usize].live_count == 0
                && self.spans[slab_idx as usize].bump_index == 0
            {
                self.reclaim_empty_span(slab_idx);
            }
            return Err(err);
        }

        let span = &mut self.spans[slab_idx as usize];
        // SAFETY: `offset + class_size <= span.page_count * PAGE_SIZE`, and all
        // touched pages were just committed.
        let ptr = unsafe { span.base_ptr().add(offset) };
        span.bump_index += 1;
        span.live_count += 1;
        let now_full = !span.has_space();
        if now_full {
            self.unlink_partial_span(slab_idx);
        }
        self.usable_live += class_size;
        self.block_count += 1;
        self.record_peaks();
        Ok(ptr)
    }

    fn create_span(
        &mut self,
        class_idx: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<u32, ArenaError> {
        let class_size = SMALL_CLASSES[class_idx];
        let span_pages = span_pages_for_class(class_size);
        let align_pages = span_align_pages_for_class(class_size);
        let capacity = (span_pages * PAGE_SIZE) / class_size;
        debug_assert!(capacity >= 8 && capacity <= usize::from(u16::MAX));

        // Ensure credit for at least the first block's pages before mutating
        // segment state if a fresh segment is needed.
        let first_block_pages = class_size.div_ceil(PAGE_SIZE);

        let (seg, start_page) =
            if let Some((seg, start_page)) = self.find_normal_free_run(span_pages, align_pages) {
                // SAFETY: `seg` is a live normal segment owned by this arena.
                let already = unsafe {
                    (*seg).count_committed_in_range(start_page, start_page + first_block_pages)
                };
                let need = (first_block_pages - already) * PAGE_SIZE;
                if need > 0 {
                    self.ensure_credit(need, credit)?;
                }
                (seg, start_page)
            } else {
                self.ensure_credit((1 + first_block_pages) * PAGE_SIZE, credit)?;
                let seg = self.add_normal_segment(credit)?;
                let start_page = align_up_unchecked(1, align_pages);
                debug_assert!(start_page + span_pages <= PAGES_PER_SEGMENT);
                (seg, start_page)
            };

        let slab_idx = self.alloc_span_slot();
        // SAFETY: `seg` is a live normal segment owned by this arena and
        // `start_page..start_page+span_pages` are currently `Free`.
        let local_slot = unsafe {
            let hdr = &mut *seg;
            let already_committed =
                hdr.count_committed_in_range(start_page, start_page + span_pages);
            self.free_committed_bytes -= already_committed * PAGE_SIZE;
            let local_slot = hdr.alloc_local_span_slot(slab_idx);
            let entry = make_small_entry(class_idx as u8, local_slot as u8);
            for page in start_page..start_page + span_pages {
                debug_assert_eq!(hdr.page_map[page], PAGE_FREE);
                hdr.page_map[page] = entry;
            }
            hdr.free_pages -= span_pages as u16;
            local_slot as u8
        };

        self.spans[slab_idx as usize] = SpanMeta {
            segment: seg,
            free_head: null_mut(),
            prev: NONE_SPAN,
            next: NONE_SPAN,
            start_page: start_page as u16,
            page_count: span_pages as u16,
            bump_index: 0,
            live_count: 0,
            capacity: capacity as u16,
            class_idx: class_idx as u8,
            local_slot,
            in_partial: false,
            active: true,
        };
        self.link_partial_span(slab_idx);
        Ok(slab_idx)
    }

    fn reclaim_empty_span(&mut self, slab_idx: u32) {
        let span = &self.spans[slab_idx as usize];
        debug_assert!(span.active && span.live_count == 0);
        let seg = span.segment;
        let start_page = usize::from(span.start_page);
        let page_count = usize::from(span.page_count);
        let local_slot = usize::from(span.local_slot);
        self.unlink_partial_span(slab_idx);
        self.spans[slab_idx as usize].active = false;
        self.free_span_slots.push(slab_idx);

        // SAFETY: No live blocks remain in this span.
        unsafe {
            let hdr = &mut *seg;
            let committed_pages = hdr.count_committed_in_range(start_page, start_page + page_count);
            self.free_committed_bytes += committed_pages * PAGE_SIZE;
            for p in start_page..start_page + page_count {
                hdr.page_map[p] = PAGE_FREE;
            }
            hdr.free_pages += page_count as u16;
            hdr.free_local_span_slot(local_slot);
        }
    }

    fn alloc_span_slot(&mut self) -> u32 {
        if let Some(idx) = self.free_span_slots.pop() {
            idx
        } else {
            let idx = u32::try_from(self.spans.len()).expect("span table overflow");
            self.spans.push(SpanMeta {
                segment: null_mut(),
                free_head: null_mut(),
                prev: NONE_SPAN,
                next: NONE_SPAN,
                start_page: 0,
                page_count: 0,
                bump_index: 0,
                live_count: 0,
                capacity: 0,
                class_idx: 0,
                local_slot: 0,
                in_partial: false,
                active: false,
            });
            idx
        }
    }

    fn link_partial_span(&mut self, slab_idx: u32) {
        let class_idx = usize::from(self.spans[slab_idx as usize].class_idx);
        debug_assert!(!self.spans[slab_idx as usize].in_partial);
        let head = self.partial_spans[class_idx];
        self.spans[slab_idx as usize].prev = NONE_SPAN;
        self.spans[slab_idx as usize].next = head;
        self.spans[slab_idx as usize].in_partial = true;
        if head != NONE_SPAN {
            self.spans[head as usize].prev = slab_idx;
        }
        self.partial_spans[class_idx] = slab_idx;
    }

    fn unlink_partial_span(&mut self, slab_idx: u32) {
        let span = &mut self.spans[slab_idx as usize];
        if !span.in_partial {
            return;
        }
        let class_idx = usize::from(span.class_idx);
        let prev = span.prev;
        let next = span.next;
        span.prev = NONE_SPAN;
        span.next = NONE_SPAN;
        span.in_partial = false;
        if prev != NONE_SPAN {
            self.spans[prev as usize].next = next;
        } else {
            self.partial_spans[class_idx] = next;
        }
        if next != NONE_SPAN {
            self.spans[next as usize].prev = prev;
        }
    }

    // ---- Medium block internals ----

    fn alloc_medium(
        &mut self,
        pages: usize,
        align_pages: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<*mut u8, ArenaError> {
        let (seg, start_page) = if let Some(found) = self.find_normal_free_run(pages, align_pages) {
            found
        } else {
            self.ensure_credit((1 + pages) * PAGE_SIZE, credit)?;
            let seg = self.add_normal_segment(credit)?;
            let start_page = align_up_unchecked(1, align_pages);
            if start_page + pages > PAGES_PER_SEGMENT {
                // Alignment + page count overflows a single 4 MiB segment; caller
                // should route to large. (Unreachable for `req < LARGE_MIN` and
                // `align <= MAX_ALIGN` since `512 + 255 < 1024`.)
                return Err(ArenaError::OutOfMemory);
            }
            (seg, start_page)
        };

        // SAFETY: `seg` is a live normal segment owned by this arena.
        let already_committed =
            unsafe { (*seg).count_committed_in_range(start_page, start_page + pages) };
        // SAFETY: Commit any uncommitted pages in the run.
        unsafe {
            self.commit_normal_pages(seg, start_page, start_page + pages, credit)?;
        }

        // SAFETY: All pages in `start_page..start_page+pages` are now committed
        // and were `Free` in `page_map`.
        let ptr = unsafe {
            let hdr = &mut *seg;
            self.free_committed_bytes -= already_committed * PAGE_SIZE;
            hdr.page_map[start_page] = make_medium_start(pages);
            let cont = make_medium_cont(start_page);
            for page in start_page + 1..start_page + pages {
                debug_assert_eq!(hdr.page_map[page], PAGE_FREE);
                hdr.page_map[page] = cont;
            }
            hdr.free_pages -= pages as u16;
            seg.cast::<u8>().add(start_page * PAGE_SIZE)
        };

        self.usable_live += pages * PAGE_SIZE;
        self.block_count += 1;
        self.record_peaks();
        Ok(ptr)
    }

    /// # Safety
    /// `seg` must be a live normal segment owned by this arena and `page..page+old_pages`
    /// a live medium block with `new_pages < old_pages`.
    unsafe fn shrink_medium_in_place(
        &mut self,
        seg: *mut NormalSegmentHeader,
        page: usize,
        old_pages: usize,
        new_pages: usize,
    ) {
        let freed_pages = old_pages - new_pages;
        // SAFETY: Caller guarantees the medium block is live in `seg`.
        unsafe {
            let hdr = &mut *seg;
            hdr.page_map[page] = make_medium_start(new_pages);
            for p in page + new_pages..page + old_pages {
                hdr.page_map[p] = PAGE_FREE;
            }
            hdr.free_pages += freed_pages as u16;
        }
        let freed_bytes = freed_pages * PAGE_SIZE;
        self.free_committed_bytes += freed_bytes;
        self.usable_live -= freed_bytes;
    }

    /// # Safety
    /// `seg` must be a live normal segment owned by this arena and `page..page+old_pages`
    /// a live medium block with `new_pages > old_pages`.
    unsafe fn try_grow_medium_in_place(
        &mut self,
        seg: *mut NormalSegmentHeader,
        page: usize,
        old_pages: usize,
        new_pages: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<bool, ArenaError> {
        if page + new_pages > PAGES_PER_SEGMENT {
            return Ok(false);
        }
        let ext_start = page + old_pages;
        let ext_end = page + new_pages;
        // SAFETY: `seg` is a live normal segment owned by this arena.
        let all_free = unsafe {
            let hdr = &*seg;
            (ext_start..ext_end).all(|p| hdr.page_map[p] == PAGE_FREE)
        };
        if !all_free {
            return Ok(false);
        }
        // SAFETY: As above.
        let already_committed = unsafe { (*seg).count_committed_in_range(ext_start, ext_end) };
        // SAFETY: Commit any uncommitted pages in the extension.
        unsafe {
            self.commit_normal_pages(seg, ext_start, ext_end, credit)?;
        }
        let extra_pages = new_pages - old_pages;
        // SAFETY: Extension pages are committed and free.
        unsafe {
            let hdr = &mut *seg;
            hdr.page_map[page] = make_medium_start(new_pages);
            let cont = make_medium_cont(page);
            for p in ext_start..ext_end {
                hdr.page_map[p] = cont;
            }
            hdr.free_pages -= extra_pages as u16;
        }
        self.free_committed_bytes -= already_committed * PAGE_SIZE;
        self.usable_live += extra_pages * PAGE_SIZE;
        self.record_peaks();
        Ok(true)
    }

    /// # Safety
    /// `seg` must be a live normal segment owned by this arena and `ptr` a live
    /// allocation within it.
    unsafe fn dealloc_normal(&mut self, seg: *mut NormalSegmentHeader, ptr: *mut u8) -> usize {
        let page = ((ptr as usize) & SEGMENT_MASK) / PAGE_SIZE;
        debug_assert!((1..PAGES_PER_SEGMENT).contains(&page));
        // SAFETY: `seg` is a live normal segment.
        let entry = unsafe {
            debug_assert_eq!((*seg).arena_id, self.id, "free of foreign arena block");
            debug_assert_eq!(
                (*seg).owner_tid,
                current_tid(),
                "cross-thread free of arena block"
            );
            (*seg).page_map[page]
        };

        match page_tag(entry) {
            TAG_SMALL_SPAN => {
                let class_idx = small_entry_class(entry);
                let local_slot = small_entry_slot(entry);
                let class_size = SMALL_CLASSES[class_idx];
                // SAFETY: `local_slot` is valid for this live span.
                let slab_idx = unsafe { (*seg).span_slots[local_slot] };
                let span = &mut self.spans[slab_idx as usize];
                debug_assert!(span.active && span.live_count > 0);
                debug_assert_eq!(span.segment, seg);
                debug_assert_eq!(usize::from(span.class_idx), class_idx);
                let offset = (ptr as usize).wrapping_sub(span.base_ptr() as usize);
                debug_assert!(offset.is_multiple_of(class_size));
                debug_assert!(offset / class_size < usize::from(span.bump_index));

                // SAFETY: `ptr` is a live, aligned block of size `>= 16`.
                unsafe { ptr.cast::<*mut u8>().write(span.free_head) };
                span.free_head = ptr;
                span.live_count -= 1;

                self.usable_live -= class_size;
                self.block_count -= 1;

                if span.live_count == 0 {
                    self.reclaim_empty_span(slab_idx);
                } else if !span.in_partial {
                    self.link_partial_span(slab_idx);
                }
                class_size
            }
            TAG_MEDIUM_START => {
                debug_assert_eq!((ptr as usize) & (PAGE_SIZE - 1), 0);
                let pages = page_payload(entry);
                let usable = pages * PAGE_SIZE;
                // SAFETY: `page..page+pages` is a live medium block in `seg`.
                unsafe {
                    let hdr = &mut *seg;
                    for p in page..page + pages {
                        hdr.page_map[p] = PAGE_FREE;
                    }
                    hdr.free_pages += pages as u16;
                }
                self.free_committed_bytes += usable;
                self.usable_live -= usable;
                self.block_count -= 1;
                usable
            }
            _ => unreachable!("free of non-block pointer in normal segment"),
        }
    }

    // ---- Normal segment management ----

    fn find_normal_free_run(
        &self,
        needed: usize,
        align_pages: usize,
    ) -> Option<(*mut NormalSegmentHeader, usize)> {
        let mut seg = self.normal_head;
        while !seg.is_null() {
            // SAFETY: `seg` is a live normal segment owned by this arena.
            unsafe {
                if let Some(start) = (*seg).find_free_run(needed, align_pages) {
                    return Some((seg, start));
                }
                seg = (*seg).next;
            }
        }
        None
    }

    fn add_normal_segment(
        &mut self,
        credit: &mut impl CreditProvider,
    ) -> Result<*mut NormalSegmentHeader, ArenaError> {
        self.ensure_credit(PAGE_SIZE, credit)?;
        let (seg_idx, header_committed) = self.region.acquire_normal_segment()?;
        let seg_addr = self.region.segment_addr(seg_idx);
        if !header_committed {
            // SAFETY: `seg_addr` is reserved inside `self.region` and exclusively
            // owned by this arena.
            let res =
                unsafe { VirtualAlloc(seg_addr.cast(), PAGE_SIZE, MEM_COMMIT, PAGE_READWRITE) };
            if res.is_null() {
                self.region.release_normal_segment(seg_idx, false);
                return Err(ArenaError::OutOfMemory);
            }
        }
        self.consume_credit_for_commit(PAGE_SIZE);

        let hdr = seg_addr.cast::<NormalSegmentHeader>();
        // SAFETY: Page 0 of this segment is now committed and exclusively owned.
        unsafe {
            (*hdr).init(self.id, self.owner_tid);
            (*hdr).next = self.normal_head;
            if !self.normal_head.is_null() {
                (*self.normal_head).prev = hdr;
            }
            self.normal_head = hdr;
        }
        Ok(hdr)
    }

    /// # Safety
    /// `seg` must be linked into `self.normal_head`.
    unsafe fn unlink_normal_segment(&mut self, seg: *mut NormalSegmentHeader) {
        // SAFETY: `seg` is a valid node in the doubly-linked list.
        unsafe {
            let prev = (*seg).prev;
            let next = (*seg).next;
            if !prev.is_null() {
                (*prev).next = next;
            } else {
                self.normal_head = next;
            }
            if !next.is_null() {
                (*next).prev = prev;
            }
            (*seg).prev = null_mut();
            (*seg).next = null_mut();
        }
    }

    /// Commit any uncommitted pages in `[start_page, end_page)` of `seg`,
    /// charging credit only for newly committed pages.
    ///
    /// # Safety
    /// `seg` must be a live normal segment owned by this arena and
    /// `1 <= start_page <= end_page <= PAGES_PER_SEGMENT`.
    unsafe fn commit_normal_pages(
        &mut self,
        seg: *mut NormalSegmentHeader,
        start_page: usize,
        end_page: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<(), ArenaError> {
        // SAFETY: `seg` is valid.
        let already = unsafe { (*seg).count_committed_in_range(start_page, end_page) };
        let needed_pages = (end_page - start_page) - already;
        if needed_pages == 0 {
            return Ok(());
        }
        self.ensure_credit(needed_pages * PAGE_SIZE, credit)?;

        let mut p = start_page;
        let mut newly_committed_free_pages = 0usize;
        while p < end_page {
            // SAFETY: `seg` is valid and `p < PAGES_PER_SEGMENT`.
            if unsafe { (*seg).is_page_committed(p) } {
                p += 1;
                continue;
            }
            let run_start = p;
            p += 1;
            while p < end_page && unsafe { !(*seg).is_page_committed(p) } {
                p += 1;
            }
            let run_pages = p - run_start;
            let run_bytes = run_pages * PAGE_SIZE;
            // SAFETY: Pages `[run_start, p)` lie within the reserved segment.
            let res = unsafe {
                VirtualAlloc(
                    seg.cast::<u8>().add(run_start * PAGE_SIZE).cast(),
                    run_bytes,
                    MEM_COMMIT,
                    PAGE_READWRITE,
                )
            };
            if res.is_null() {
                self.free_committed_bytes += newly_committed_free_pages * PAGE_SIZE;
                return Err(ArenaError::OutOfMemory);
            }
            // SAFETY: Commit succeeded for `[run_start, p)`.
            unsafe {
                for page in run_start..p {
                    (*seg).set_page_committed(page, true);
                    if (*seg).page_map[page] == PAGE_FREE {
                        newly_committed_free_pages += 1;
                    }
                }
            }
            self.consume_credit_for_commit(run_bytes);
        }
        Ok(())
    }

    // ---- Large block internals ----

    fn alloc_large(
        &mut self,
        req_usable: usize,
        align: usize,
        explicit_hold_bytes: Option<usize>,
        credit: &mut impl CreditProvider,
    ) -> Result<(*mut u8, usize), ArenaError> {
        let payload_offset = align.max(PAGE_SIZE);
        debug_assert!(payload_offset < SEGMENT_SIZE);
        let usable_bytes = if req_usable == 0 {
            0
        } else {
            align_up(req_usable, PAGE_SIZE).ok_or(ArenaError::OutOfMemory)?
        };
        let total_end = payload_offset
            .checked_add(usable_bytes)
            .ok_or(ArenaError::OutOfMemory)?;
        let min_segments = total_end.div_ceil(SEGMENT_SIZE).max(1);
        let committed_bytes = PAGE_SIZE
            .checked_add(usable_bytes)
            .ok_or(ArenaError::OutOfMemory)?;

        let desired_bytes = if let Some(hold_bytes) = explicit_hold_bytes {
            payload_offset
                .checked_add(hold_bytes)
                .ok_or(ArenaError::OutOfMemory)?
                .max(total_end)
        } else {
            let double = total_end.saturating_mul(2);
            let plus_64m = total_end.saturating_add(64 << 20);
            let mut desired = double.max(plus_64m);
            if let Some(limit) = self.memory_limit {
                let cap = limit.saturating_add(payload_offset).max(total_end);
                desired = desired.min(cap);
            }
            desired
        };
        let desired_segments = desired_bytes.div_ceil(SEGMENT_SIZE).max(min_segments);

        // Reserve credit before touching the region.
        self.ensure_credit(committed_bytes, credit)?;

        let (start_segment, _reserved_segments) = self
            .region
            .acquire_large_segments(min_segments, desired_segments)?;
        let seg_base = self.region.segment_addr(start_segment);

        // Commit page 0 header and payload pages.
        let commit_ok = if usable_bytes == 0 {
            // SAFETY: Page 0 is inside our reserved large segment run.
            !unsafe { VirtualAlloc(seg_base.cast(), PAGE_SIZE, MEM_COMMIT, PAGE_READWRITE) }
                .is_null()
        } else if payload_offset == PAGE_SIZE {
            // Single contiguous commit covers both header and payload.
            // SAFETY: `[seg_base, seg_base + PAGE_SIZE + usable_bytes)` lies
            // within the `min_segments` reserved run.
            !unsafe {
                VirtualAlloc(
                    seg_base.cast(),
                    PAGE_SIZE + usable_bytes,
                    MEM_COMMIT,
                    PAGE_READWRITE,
                )
            }
            .is_null()
        } else {
            // Commit header page and aligned payload separately, leaving the
            // alignment gap uncommitted.
            // SAFETY: Both ranges lie within the `min_segments` reserved run.
            unsafe {
                let h = VirtualAlloc(seg_base.cast(), PAGE_SIZE, MEM_COMMIT, PAGE_READWRITE);
                if h.is_null() {
                    false
                } else {
                    let p = VirtualAlloc(
                        seg_base.add(payload_offset).cast(),
                        usable_bytes,
                        MEM_COMMIT,
                        PAGE_READWRITE,
                    );
                    if p.is_null() {
                        let _ = VirtualFree(seg_base.cast(), PAGE_SIZE, MEM_DECOMMIT);
                        false
                    } else {
                        true
                    }
                }
            }
        };

        if !commit_ok {
            self.region.release_large_segments(start_segment, false);
            return Err(ArenaError::OutOfMemory);
        }

        self.consume_credit_for_commit(committed_bytes);

        let hdr = seg_base.cast::<LargeSegmentHeader>();
        // SAFETY: Page 0 is committed and exclusively owned by this arena.
        unsafe {
            hdr.write(LargeSegmentHeader {
                kind: SegmentKind::Large,
                _pad: [0; 7],
                arena_id: self.id,
                owner_tid: self.owner_tid,
                _pad2: 0,
                start_segment,
                committed_segments: min_segments,
                payload_offset,
                align,
                committed_bytes,
                usable_bytes,
                prev: null_mut(),
                next: self.large_head,
            });
            if !self.large_head.is_null() {
                (*self.large_head).prev = hdr;
            }
            self.large_head = hdr;
        }

        self.usable_live += usable_bytes;
        self.block_count += 1;
        self.record_peaks();

        // SAFETY: `payload_offset` is within the segment run.
        let payload = unsafe { seg_base.add(payload_offset) };
        Ok((payload, usable_bytes))
    }

    /// # Safety
    /// `hdr` must be a live large block owned by this arena with `new_usable < hdr.usable_bytes`.
    unsafe fn shrink_large_in_place(&mut self, hdr: *mut LargeSegmentHeader, new_usable: usize) {
        // SAFETY: Caller guarantees `hdr` is live and valid.
        let (start_segment, payload_offset, old_usable) = unsafe {
            (
                (*hdr).start_segment,
                (*hdr).payload_offset,
                (*hdr).usable_bytes,
            )
        };
        let shrink_bytes = old_usable - new_usable;
        let decommit_addr = (hdr as usize) + payload_offset + new_usable;
        // SAFETY: `[decommit_addr, decommit_addr + shrink_bytes)` is the
        // committed tail of this large block.
        unsafe {
            let _ = VirtualFree(decommit_addr as *mut c_void, shrink_bytes, MEM_DECOMMIT);
            let new_committed_segs = (payload_offset + new_usable).div_ceil(SEGMENT_SIZE).max(1);
            (*hdr).usable_bytes = new_usable;
            (*hdr).committed_bytes -= shrink_bytes;
            (*hdr).committed_segments = new_committed_segs;
            self.region
                .set_large_committed_segments(start_segment, new_committed_segs);
        }
        self.committed -= shrink_bytes;
        self.usable_live -= shrink_bytes;
        self.pending_decommitted += shrink_bytes;
    }

    /// # Safety
    /// `hdr` must be a live large block owned by this arena with `new_usable > hdr.usable_bytes`.
    unsafe fn try_grow_large_in_place(
        &mut self,
        hdr: *mut LargeSegmentHeader,
        new_usable: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<bool, ArenaError> {
        // SAFETY: Caller guarantees `hdr` is live and valid.
        let (start_segment, old_committed_segs, payload_offset, old_usable) = unsafe {
            (
                (*hdr).start_segment,
                (*hdr).committed_segments,
                (*hdr).payload_offset,
                (*hdr).usable_bytes,
            )
        };
        let new_end = payload_offset
            .checked_add(new_usable)
            .ok_or(ArenaError::OutOfMemory)?;
        let new_segs = new_end.div_ceil(SEGMENT_SIZE).max(1);
        let delta = new_usable - old_usable;

        let extended_hold = if new_segs > old_committed_segs {
            if !self.region.try_extend_large_hold(start_segment, new_segs) {
                return Ok(false);
            }
            true
        } else {
            false
        };

        if let Err(err) = self.ensure_credit(delta, credit) {
            if extended_hold {
                self.region
                    .set_large_committed_segments(start_segment, old_committed_segs);
            }
            return Err(err);
        }

        let commit_addr = (hdr as usize) + payload_offset + old_usable;
        // SAFETY: `[commit_addr, commit_addr + delta)` lies inside the segments
        // owned by this large block.
        let res = unsafe {
            VirtualAlloc(
                commit_addr as *mut c_void,
                delta,
                MEM_COMMIT,
                PAGE_READWRITE,
            )
        };
        if res.is_null() {
            if extended_hold {
                self.region
                    .set_large_committed_segments(start_segment, old_committed_segs);
            }
            return Err(ArenaError::OutOfMemory);
        }

        self.consume_credit_for_commit(delta);
        // SAFETY: Extension succeeded.
        unsafe {
            (*hdr).usable_bytes = new_usable;
            (*hdr).committed_bytes += delta;
            (*hdr).committed_segments = new_segs;
        }
        self.usable_live += delta;
        self.record_peaks();
        Ok(true)
    }

    /// # Safety
    /// `hdr` must be a live large segment owned by this arena.
    unsafe fn dealloc_large(&mut self, hdr: *mut LargeSegmentHeader, ptr: *mut u8) -> usize {
        // SAFETY: `hdr` is live and valid.
        let (start_segment, committed_segments, committed_bytes, usable_bytes) = unsafe {
            debug_assert_eq!((*hdr).arena_id, self.id, "free of foreign arena block");
            debug_assert_eq!(
                (*hdr).owner_tid,
                current_tid(),
                "cross-thread free of arena block"
            );
            debug_assert_eq!(ptr as usize, (hdr as usize) + (*hdr).payload_offset);
            let prev = (*hdr).prev;
            let next = (*hdr).next;
            if !prev.is_null() {
                (*prev).next = next;
            } else {
                self.large_head = next;
            }
            if !next.is_null() {
                (*next).prev = prev;
            }
            (*hdr).arena_id = 0;
            (
                (*hdr).start_segment,
                (*hdr).committed_segments,
                (*hdr).committed_bytes,
                (*hdr).usable_bytes,
            )
        };

        // SAFETY: Decommit the entire committed segment range of this large block.
        unsafe {
            let _ = VirtualFree(hdr.cast(), committed_segments * SEGMENT_SIZE, MEM_DECOMMIT);
        }
        self.region.release_large_segments(start_segment, false);
        self.committed -= committed_bytes;
        self.pending_decommitted += committed_bytes;
        self.usable_live -= usable_bytes;
        self.block_count -= 1;
        usable_bytes
    }

    /// Grow a builder's backing large block to at least `min_bytes` (rounded up
    /// to pages). Extends in place whenever its hold allows; relocates if the
    /// hold was trimmed under address-space pressure.
    unsafe fn grow_builder_block(
        &mut self,
        ptr: *mut u8,
        min_bytes: usize,
        max_bytes: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<(*mut u8, usize), ArenaError> {
        let new_usable = align_up(min_bytes, PAGE_SIZE).ok_or(ArenaError::OutOfMemory)?;
        let seg_addr = (ptr as usize) & !SEGMENT_MASK;
        let hdr = seg_addr as *mut LargeSegmentHeader;
        // SAFETY: `hdr` is a live large block owned by this arena.
        let old_usable = unsafe { (*hdr).usable_bytes };
        if new_usable <= old_usable {
            return Ok((ptr, old_usable));
        }
        // SAFETY: `hdr` is live and valid.
        if unsafe { self.try_grow_large_in_place(hdr, new_usable, credit)? } {
            return Ok((ptr, new_usable));
        }
        // Hold was trimmed under pressure: allocate a replacement large block
        // with remaining hold up to `max_bytes`, copy, and release the old one.
        let (new_ptr, granted_usable) =
            self.alloc_large(new_usable, PAGE_SIZE, Some(max_bytes), credit)?;
        if old_usable > 0 {
            // SAFETY: Both buffers are distinct and live.
            unsafe { copy_nonoverlapping(ptr, new_ptr, old_usable) };
        }
        // SAFETY: `hdr` is still live.
        let _ = unsafe { self.dealloc_large(hdr, ptr) };
        Ok((new_ptr, granted_usable))
    }

    /// Debug/test consistency check verifying all accounting and page-map
    /// invariants.
    #[cfg(test)]
    fn assert_invariants(&self) {
        if self.released {
            assert!(self.normal_head.is_null());
            assert!(self.large_head.is_null());
            assert_eq!(self.usable_live, 0);
            assert_eq!(self.committed, 0);
            assert_eq!(self.block_count, 0);
            assert_eq!(self.free_committed_bytes, 0);
            return;
        }
        let mut calc_committed = 0usize;
        let mut calc_free_committed = 0usize;
        let mut calc_usable = 0usize;
        let mut calc_blocks = 0usize;

        let mut seg = self.normal_head;
        while !seg.is_null() {
            // SAFETY: `seg` is a live normal segment owned by this arena.
            unsafe {
                let hdr = &*seg;
                assert_eq!(hdr.kind, SegmentKind::Normal);
                assert_eq!(hdr.arena_id, self.id);
                assert!(hdr.is_page_committed(0));
                calc_committed += PAGE_SIZE;

                let mut free_pages = 0usize;
                let mut p = 1;
                while p < PAGES_PER_SEGMENT {
                    if hdr.is_page_committed(p) {
                        calc_committed += PAGE_SIZE;
                    }
                    let entry = hdr.page_map[p];
                    match page_tag(entry) {
                        TAG_FREE => {
                            free_pages += 1;
                            if hdr.is_page_committed(p) {
                                calc_free_committed += PAGE_SIZE;
                            }
                            p += 1;
                        }
                        TAG_MEDIUM_START => {
                            let len = page_payload(entry);
                            assert!(len >= 1 && p + len <= PAGES_PER_SEGMENT);
                            for q in p..p + len {
                                assert!(hdr.is_page_committed(q));
                                if q > p {
                                    assert_eq!(hdr.page_map[q], make_medium_cont(p));
                                    calc_committed += PAGE_SIZE;
                                }
                            }
                            calc_usable += len * PAGE_SIZE;
                            calc_blocks += 1;
                            p += len;
                        }
                        TAG_SMALL_SPAN => {
                            let slot = small_entry_slot(entry);
                            let slab_idx = hdr.span_slots[slot];
                            let span = &self.spans[slab_idx as usize];
                            assert!(span.active);
                            assert_eq!(span.segment, seg);
                            assert_eq!(usize::from(span.class_idx), small_entry_class(entry));
                            p += 1;
                        }
                        _ => panic!("unexpected page_map tag at page {p}"),
                    }
                }
                assert_eq!(usize::from(hdr.free_pages), free_pages);
                seg = hdr.next;
            }
        }

        for span in &self.spans {
            if span.active {
                let class_size = SMALL_CLASSES[usize::from(span.class_idx)];
                calc_usable += usize::from(span.live_count) * class_size;
                calc_blocks += usize::from(span.live_count);
            }
        }

        let mut large = self.large_head;
        while !large.is_null() {
            // SAFETY: `large` is a live large segment owned by this arena.
            unsafe {
                let hdr = &*large;
                assert_eq!(hdr.kind, SegmentKind::Large);
                assert_eq!(hdr.arena_id, self.id);
                assert_eq!(hdr.committed_bytes, PAGE_SIZE + hdr.usable_bytes);
                calc_committed += hdr.committed_bytes;
                calc_usable += hdr.usable_bytes;
                calc_blocks += 1;
                large = hdr.next;
            }
        }

        assert_eq!(self.committed, calc_committed, "committed mismatch");
        assert_eq!(
            self.free_committed_bytes, calc_free_committed,
            "free_committed_bytes mismatch"
        );
        assert_eq!(self.usable_live, calc_usable, "usable_live mismatch");
        assert_eq!(self.block_count, calc_blocks, "block_count mismatch");
        assert!(self.peak_usable >= self.usable_live);
        assert!(self.peak_committed >= self.committed);
    }
}

/// Host builder backed by a large arena block (64 MiB default bound),
/// committed page-by-page as bytes are appended and released wholesale with
/// the arena (§4.6).
pub(crate) struct ArenaBuilder {
    ptr: *mut u8,
    len: usize,
    capacity: usize,
    max_bytes: usize,
}

// SAFETY: `ArenaBuilder` points into its owning `Arena`'s large block and has
// no thread-affine state.
unsafe impl Send for ArenaBuilder {}

impl ArenaBuilder {
    /// Create a new builder in `arena` with the default 64 MiB bound.
    pub(crate) fn new_in(
        arena: &mut Arena,
        credit: &mut impl CreditProvider,
    ) -> Result<Self, ArenaError> {
        Self::with_max_bytes(arena, BUILDER_MAX_BYTES, credit)
    }

    /// Create a new builder in `arena` bounded at `max_bytes` (capped at
    /// [`BUILDER_MAX_BYTES`]).
    pub(crate) fn with_max_bytes(
        arena: &mut Arena,
        max_bytes: usize,
        credit: &mut impl CreditProvider,
    ) -> Result<Self, ArenaError> {
        if arena.released {
            return Err(ArenaError::OutOfMemory);
        }
        let max_bytes = max_bytes.min(BUILDER_MAX_BYTES);
        let (ptr, capacity) = arena.alloc_large(0, PAGE_SIZE, Some(max_bytes), credit)?;
        Ok(Self {
            ptr,
            len: 0,
            capacity,
            max_bytes,
        })
    }

    #[inline]
    pub(crate) fn len(&self) -> usize {
        self.len
    }

    #[inline]
    pub(crate) fn is_empty(&self) -> bool {
        self.len == 0
    }

    #[inline]
    pub(crate) fn capacity(&self) -> usize {
        self.capacity
    }

    #[inline]
    pub(crate) fn max_bytes(&self) -> usize {
        self.max_bytes
    }

    /// View the builder's written bytes.
    #[inline]
    pub(crate) fn as_slice(&self) -> &[u8] {
        if self.len == 0 {
            return &[];
        }
        // SAFETY: `self.ptr[..self.len]` is committed and initialized while the
        // owning arena is alive.
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }

    /// Append `bytes`, committing new 4 KiB pages against `credit` as needed.
    /// Fails with `ArenaError::OutOfMemory` if growing would pass `max_bytes`
    /// or exhaust credit.
    pub(crate) fn extend_from_slice(
        &mut self,
        arena: &mut Arena,
        bytes: &[u8],
        credit: &mut impl CreditProvider,
    ) -> Result<(), ArenaError> {
        if bytes.is_empty() {
            return Ok(());
        }
        let new_len = self
            .len
            .checked_add(bytes.len())
            .ok_or(ArenaError::OutOfMemory)?;
        if new_len > self.max_bytes {
            return Err(ArenaError::OutOfMemory);
        }
        if new_len > self.capacity {
            // SAFETY: `self.ptr` is a live builder large block in `arena`.
            let (new_ptr, new_cap) =
                unsafe { arena.grow_builder_block(self.ptr, new_len, self.max_bytes, credit)? };
            self.ptr = new_ptr;
            self.capacity = new_cap;
        }
        // SAFETY: `self.len + bytes.len() <= self.capacity` and committed.
        unsafe {
            copy_nonoverlapping(bytes.as_ptr(), self.ptr.add(self.len), bytes.len());
        }
        self.len = new_len;
        Ok(())
    }

    /// Reserve `additional` zeroed bytes and let `fill` populate them.
    ///
    /// Returns `Ok(true)` if `fill` succeeded and advanced `len`, `Ok(false)`
    /// if `fill` failed (leaving `len` truncated at its prior value), or
    /// `Err(ArenaError::OutOfMemory)` if the growth exceeds `max_bytes` or
    /// credit.
    pub(crate) fn reserve_and_fill(
        &mut self,
        arena: &mut Arena,
        additional: usize,
        fill: impl FnOnce(&mut [u8]) -> bool,
        credit: &mut impl CreditProvider,
    ) -> Result<bool, ArenaError> {
        if additional == 0 {
            return Ok(fill(&mut []));
        }
        let new_len = self
            .len
            .checked_add(additional)
            .ok_or(ArenaError::OutOfMemory)?;
        if new_len > self.max_bytes {
            return Err(ArenaError::OutOfMemory);
        }
        if new_len > self.capacity {
            // SAFETY: `self.ptr` is a live builder large block in `arena`.
            let (new_ptr, new_cap) =
                unsafe { arena.grow_builder_block(self.ptr, new_len, self.max_bytes, credit)? };
            self.ptr = new_ptr;
            self.capacity = new_cap;
        }
        let prior_len = self.len;
        // SAFETY: `prior_len + additional <= self.capacity` and committed.
        let ok = unsafe {
            let dst = self.ptr.add(prior_len);
            dst.write_bytes(0, additional);
            fill(std::slice::from_raw_parts_mut(dst, additional))
        };
        if ok {
            self.len = new_len;
            Ok(true)
        } else {
            self.truncate(prior_len);
            Ok(false)
        }
    }

    /// Shorten the builder to `new_len` bytes (no-op if `new_len >= self.len`).
    #[inline]
    pub(crate) fn truncate(&mut self, new_len: usize) {
        if new_len < self.len {
            self.len = new_len;
        }
    }

    /// Explicitly release this builder's backing large block before the arena
    /// ends. (Dropping without calling `free` is safe because `Arena::release_all`
    /// releases all large blocks wholesale.)
    pub(crate) fn free(self, arena: &mut Arena) {
        // SAFETY: `self.ptr` is a live large block owned by `arena`.
        let _ = unsafe { arena.dealloc(self.ptr) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::slice;

    fn test_region(mib: usize, quarantine: bool) -> Arc<Region> {
        Region::with_size(mib << 20, quarantine).expect("reserve test region")
    }

    fn fill_pattern(ptr: *mut u8, len: usize, seed: u8) {
        // SAFETY: Caller passes a live allocation of at least `len` bytes.
        unsafe {
            let buf = slice::from_raw_parts_mut(ptr, len);
            for (i, byte) in buf.iter_mut().enumerate() {
                *byte = seed.wrapping_add((i.wrapping_mul(31) ^ (i >> 8)) as u8);
            }
        }
    }

    fn check_pattern(ptr: *const u8, len: usize, seed: u8) {
        // SAFETY: Caller passes a live allocation of at least `len` bytes.
        unsafe {
            let buf = slice::from_raw_parts(ptr, len);
            for (i, &byte) in buf.iter().enumerate() {
                let expected = seed.wrapping_add((i.wrapping_mul(31) ^ (i >> 8)) as u8);
                assert_eq!(byte, expected, "data mismatch at byte {i} (len={len})");
            }
        }
    }

    #[test]
    fn size_class_table_properties() {
        assert_eq!(SMALL_CLASSES[0], 16);
        assert_eq!(*SMALL_CLASSES.last().unwrap(), SMALL_MAX);
        for window in SMALL_CLASSES.windows(2) {
            assert!(window[0] < window[1], "classes must be strictly increasing");
        }
        for &c in &SMALL_CLASSES {
            assert_eq!(c % 8, 0, "class {c} must be a multiple of 8");
        }
        // Every power of two from 16 to 32768 must be a class.
        let mut p2 = 16usize;
        while p2 <= SMALL_MAX {
            assert!(
                SMALL_CLASSES.contains(&p2),
                "power of two {p2} missing from SMALL_CLASSES"
            );
            p2 <<= 1;
        }
        // O(1) lookup must agree with linear search for every size 0..=32768.
        for size in 0..=SMALL_MAX {
            let req = size.max(1);
            let expected_idx = SMALL_CLASSES
                .iter()
                .position(|&c| c >= req)
                .expect("class exists");
            assert_eq!(
                small_class_index_for_size(size),
                expected_idx,
                "mismatch for size {size}"
            );
        }
        // Alignment-aware lookup must match linear search for all (size, align) pairs.
        let mut align = 1usize;
        while align <= PAGE_SIZE {
            for size in [
                0, 1, 7, 8, 15, 16, 17, 24, 25, 32, 33, 48, 64, 65, 96, 128, 129, 255, 256, 513,
                1024, 4095, 4096, 4097, 8192, 16384, 32767, 32768,
            ] {
                let req = size.max(1);
                let expected_idx = SMALL_CLASSES
                    .iter()
                    .position(|&c| c >= req && c % align == 0)
                    .expect("aligned class exists");
                assert_eq!(
                    small_class_index(size, align),
                    expected_idx,
                    "mismatch for size={size} align={align}"
                );
            }
            align <<= 1;
        }
        // 4-per-doubling rounding bounds: for every size in 64..=32768, the
        // step between adjacent classes is B/4 so waste is < 20% of class
        // (< 25% of requested) and average waste across 64..=32768 is ~8.3%.
        let mut total_req = 0u64;
        let mut total_class = 0u64;
        for size in 64..=SMALL_MAX {
            let class = SMALL_CLASSES[small_class_index_for_size(size)];
            assert!(class >= size);
            let waste = class - size;
            assert!(
                waste * 5 < class,
                "4-per-doubling class waste exceeded 20% for size={size} class={class}"
            );
            total_req += size as u64;
            total_class += class as u64;
        }
        let avg_waste_pct = ((total_class - total_req) as f64 / total_class as f64) * 100.0;
        assert!(
            avg_waste_pct < 9.0,
            "average rounding waste {avg_waste_pct:.2}% unexpectedly high"
        );
    }

    #[test]
    fn alignment_across_small_medium_large() {
        // Reserve 512 MiB (128 segments) of virtual address space so all
        // simultaneous large and 1-2 MiB-aligned test allocations fit at once.
        let region = test_region(512, true);
        let mut arena = Arena::new(region.clone(), None);
        let mut credit = UnlimitedCredit;

        let aligns = [
            1usize,
            2,
            4,
            8,
            16,
            32,
            64,
            128,
            256,
            512,
            1024,
            2048,
            4096,
            8192,
            65536,
            1 << 20,
            2 << 20,
        ];
        let sizes = [
            0usize,
            1,
            17,
            64,
            255,
            4096,
            12288,
            32768,
            32769,
            65536,
            200_000,
            LARGE_MIN,
            LARGE_MIN + 7777,
        ];

        let mut live: Vec<(*mut u8, usize, usize, u8)> = Vec::new();
        for (idx, &align) in aligns.iter().enumerate() {
            for (j, &size) in sizes.iter().enumerate() {
                // Keep total test commit bounded when testing huge alignments with large blocks.
                if align >= (1 << 20) && size >= LARGE_MIN && j > 11 {
                    continue;
                }
                let (ptr, usable) = arena
                    .alloc(size, align, &mut credit)
                    .expect("aligned alloc");
                assert!(!ptr.is_null());
                assert!(region.contains(ptr));
                assert_eq!(
                    (ptr as usize) % align,
                    0,
                    "pointer {:p} not aligned to {align} for size {size}",
                    ptr
                );
                assert!(usable >= size.max(1));
                // SAFETY: `ptr` is live in `arena`.
                assert_eq!(unsafe { arena.usable_size(ptr) }, usable);

                let seed = ((idx * 17 + j * 31) & 0xFF) as u8;
                let check_len = size.clamp(1, 4096);
                fill_pattern(ptr, check_len, seed);
                live.push((ptr, check_len, usable, seed));
            }
        }
        arena.assert_invariants();

        // Verify no allocations overlapped and free in mixed order.
        for &(ptr, check_len, _, seed) in &live {
            check_pattern(ptr, check_len, seed);
        }
        for (i, &(ptr, _, usable, _)) in live.iter().enumerate().rev() {
            // SAFETY: `ptr` is live in `arena`.
            let freed = unsafe { arena.dealloc(ptr) };
            assert_eq!(freed, usable, "dealloc usable mismatch at index {i}");
        }
        assert_eq!(arena.usable_live(), 0);
        assert_eq!(arena.block_count(), 0);
        arena.assert_invariants();
    }

    #[test]
    fn realloc_round_trips_across_all_boundaries() {
        let region = test_region(1024, true);
        let mut arena = Arena::new(region.clone(), None);
        let mut credit = UnlimitedCredit;

        // 1. realloc(null, ...) acts like alloc.
        // SAFETY: Null pointer is allowed.
        let (p, old_u, new_u) = unsafe { arena.realloc(null_mut(), 20, 8, &mut credit) }.unwrap();
        assert_eq!(old_u, 0);
        assert_eq!(new_u, 24);
        fill_pattern(p, 20, 0x11);

        // 2. Small -> same class (in place).
        // SAFETY: `p` is live.
        let (p2, old_u, new_u) = unsafe { arena.realloc(p, 24, 8, &mut credit) }.unwrap();
        assert_eq!(p2, p);
        assert_eq!(old_u, 24);
        assert_eq!(new_u, 24);
        check_pattern(p2, 20, 0x11);

        // 3. Small -> larger small class.
        // SAFETY: `p2` is live.
        let (p3, old_u, new_u) = unsafe { arena.realloc(p2, 1000, 16, &mut credit) }.unwrap();
        assert_eq!(old_u, 24);
        assert_eq!(new_u, 1024);
        assert_eq!((p3 as usize) % 16, 0);
        check_pattern(p3, 20, 0x11);
        fill_pattern(p3, 1000, 0x22);

        // 4. Small -> smaller small class.
        // SAFETY: `p3` is live.
        let (p4, old_u, new_u) = unsafe { arena.realloc(p3, 60, 8, &mut credit) }.unwrap();
        assert_eq!(old_u, 1024);
        assert_eq!(new_u, 64);
        check_pattern(p4, 60, 0x22);

        // 5. Small -> medium.
        // SAFETY: `p4` is live.
        let (p5, old_u, new_u) = unsafe { arena.realloc(p4, 40_000, 64, &mut credit) }.unwrap();
        assert_eq!(old_u, 64);
        assert_eq!(new_u, 40_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!((p5 as usize) % 64, 0);
        check_pattern(p5, 60, 0x22);
        fill_pattern(p5, 40_000, 0x33);

        // 6. Medium -> medium grow in place (adjacent pages are free).
        // SAFETY: `p5` is live.
        let (p6, old_u, new_u) = unsafe { arena.realloc(p5, 80_000, 64, &mut credit) }.unwrap();
        assert_eq!(
            p6, p5,
            "medium should extend in place when adjacent pages are free"
        );
        assert_eq!(old_u, 40_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!(new_u, 80_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        check_pattern(p6, 40_000, 0x33);
        fill_pattern(p6, 80_000, 0x44);

        // 7. Medium -> medium shrink in place.
        let free_before = arena.free_committed_bytes();
        // SAFETY: `p6` is live.
        let (p7, old_u, new_u) = unsafe { arena.realloc(p6, 48_000, 64, &mut credit) }.unwrap();
        assert_eq!(p7, p6, "medium shrink should stay in place");
        assert_eq!(new_u, 48_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!(arena.free_committed_bytes(), free_before + (old_u - new_u));
        check_pattern(p7, 48_000, 0x44);

        // 8. Medium -> medium grow blocked by an adjacent blocker -> must move cleanly.
        let (blocker, _) = arena.alloc(40_000, 8, &mut credit).unwrap();
        // SAFETY: `p7` is live.
        let (p8, _, new_u) = unsafe { arena.realloc(p7, 200_000, 64, &mut credit) }.unwrap();
        assert_eq!(new_u, 200_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        check_pattern(p8, 48_000, 0x44);
        // SAFETY: `blocker` is live.
        unsafe { arena.dealloc(blocker) };
        fill_pattern(p8, 200_000, 0x55);

        // 9. Medium -> large.
        // SAFETY: `p8` is live.
        let (p9, old_u, new_u) = unsafe { arena.realloc(p8, LARGE_MIN, 8, &mut credit) }.unwrap();
        assert_eq!(old_u, 200_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!(new_u, LARGE_MIN);
        check_pattern(p9, 200_000, 0x55);
        fill_pattern(p9, LARGE_MIN, 0x66);

        // 10. Large -> large grow in place within same segment (1 MiB -> 2 MiB).
        // SAFETY: `p9` is live.
        let (p10, old_u, new_u) = unsafe { arena.realloc(p9, 2 << 20, 8, &mut credit) }.unwrap();
        assert_eq!(p10, p9, "large grow within segment must stay in place");
        assert_eq!(old_u, LARGE_MIN);
        assert_eq!(new_u, 2 << 20);
        check_pattern(p10, LARGE_MIN, 0x66);
        fill_pattern(p10, 2 << 20, 0x77);

        // 11. Large -> large grow in place across 4 MiB segment boundary via growth hold (2 MiB -> 6 MiB).
        // SAFETY: `p10` is live.
        let (p11, old_u, new_u) = unsafe { arena.realloc(p10, 6 << 20, 8, &mut credit) }.unwrap();
        assert_eq!(p11, p10, "large grow within growth hold must stay in place");
        assert_eq!(old_u, 2 << 20);
        assert_eq!(new_u, 6 << 20);
        check_pattern(p11, 2 << 20, 0x77);

        // 12. Large -> large shrink in place (6 MiB -> 1.5 MiB); committed drops, credit does NOT rise.
        let committed_before = arena.committed();
        let credit_before = arena.credit_remaining();
        // SAFETY: `p11` is live.
        let (p12, old_u, new_u) = unsafe { arena.realloc(p11, 1_572_864, 8, &mut credit) }.unwrap();
        assert_eq!(p12, p11, "large shrink must stay in place");
        assert_eq!(old_u, 6 << 20);
        assert_eq!(new_u, 1_572_864);
        assert_eq!(arena.committed(), committed_before - (old_u - new_u));
        assert_eq!(
            arena.credit_remaining(),
            credit_before,
            "decommit must never recycle into credit"
        );
        assert_eq!(arena.take_pending_decommitted(), old_u - new_u);
        check_pattern(p12, 1_572_864, 0x77);

        // 13. Large -> medium with higher alignment (8192).
        // SAFETY: `p12` is live.
        let (p13, old_u, new_u) = unsafe { arena.realloc(p12, 64_000, 8192, &mut credit) }.unwrap();
        assert_eq!(old_u, 1_572_864);
        assert_eq!(new_u, 64_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!((p13 as usize) % 8192, 0);
        check_pattern(p13, 64_000, 0x77);

        // 14. Medium -> small.
        // SAFETY: `p13` is live.
        let (p14, old_u, new_u) = unsafe { arena.realloc(p13, 128, 32, &mut credit) }.unwrap();
        assert_eq!(old_u, 64_000usize.div_ceil(PAGE_SIZE) * PAGE_SIZE);
        assert_eq!(new_u, 128);
        assert_eq!((p14 as usize) % 32, 0);
        check_pattern(p14, 128, 0x77);

        // 15. Small -> stricter alignment forces move if misaligned or class change.
        // SAFETY: `p14` is live.
        let (p15, _, new_u) = unsafe { arena.realloc(p14, 128, 8192, &mut credit) }.unwrap();
        assert_eq!((p15 as usize) % 8192, 0);
        assert_eq!(new_u, PAGE_SIZE);
        check_pattern(p15, 128, 0x77);

        // 16. Zero-size realloc must not panic.
        // SAFETY: `p15` is live.
        let (p16, _, new_u) = unsafe { arena.realloc(p15, 0, 8, &mut credit) }.unwrap();
        assert!(!p16.is_null());
        assert_eq!(new_u, 16);

        // SAFETY: `p16` is live.
        unsafe { arena.dealloc(p16) };
        assert_eq!(arena.usable_live(), 0);
        assert_eq!(arena.block_count(), 0);
        arena.assert_invariants();
    }

    #[test]
    fn page_granular_commit_for_small_blocks() {
        let region = test_region(32, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        // 1 live 24-byte block commits only header page + 1 data page = 8 KiB.
        let (p0, u0) = arena.alloc(24, 8, &mut credit).unwrap();
        assert_eq!(u0, 24);
        assert_eq!(arena.committed(), 2 * PAGE_SIZE);
        assert_eq!(arena.usable_live(), 24);

        // Allocate enough 24-byte blocks to cross the 4096-byte boundary
        // (170 * 24 = 4080; block 170 spans 4080..4104 -> touches page 2).
        let mut ptrs = vec![p0];
        for _ in 1..170 {
            let (p, _) = arena.alloc(24, 8, &mut credit).unwrap();
            ptrs.push(p);
        }
        assert_eq!(arena.committed(), 2 * PAGE_SIZE);

        let (p_cross, _) = arena.alloc(24, 8, &mut credit).unwrap();
        ptrs.push(p_cross);
        assert_eq!(arena.committed(), 3 * PAGE_SIZE);
        arena.assert_invariants();

        // Free every block -> span returns to Free pages and can be reused for
        // a completely different class (128 bytes) without extra commit.
        for p in ptrs {
            // SAFETY: `p` is live in `arena`.
            unsafe { arena.dealloc(p) };
        }
        assert_eq!(arena.usable_live(), 0);
        assert_eq!(arena.free_committed_bytes(), 2 * PAGE_SIZE);

        let (other, other_u) = arena.alloc(128, 8, &mut credit).unwrap();
        assert_eq!(other_u, 128);
        assert_eq!(
            arena.committed(),
            3 * PAGE_SIZE,
            "reusing returned span pages must not commit new pages"
        );
        // SAFETY: `other` is live.
        unsafe { arena.dealloc(other) };
        arena.assert_invariants();
    }

    #[test]
    fn purge_and_decommit_threshold_and_cross_thread_claimant() {
        let region = test_region(64, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        // Keep one small anchor live so the segment stays non-empty and we
        // test partial-segment page-run decommit.
        let (anchor, _) = arena.alloc(64, 8, &mut credit).unwrap();
        assert!(!arena.should_purge());

        // Allocate 2 MiB worth of medium blocks (32 x 64 KiB) and free them.
        let mut meds = Vec::new();
        for _ in 0..32 {
            let (p, _) = arena.alloc(64 << 10, 8, &mut credit).unwrap();
            meds.push(p);
        }
        // Free 16 blocks (= 1 MiB exact -> NOT strictly greater than 1 MiB).
        for p in meds.drain(..16) {
            // SAFETY: `p` is live.
            unsafe { arena.dealloc(p) };
        }
        assert_eq!(arena.free_committed_bytes(), 1 << 20);
        assert!(
            !arena.should_purge(),
            "threshold is strictly > max(1 MiB, live/8)"
        );

        // Free 1 more block -> crosses 1 MiB (and > live/8).
        // SAFETY: Live medium block.
        unsafe { arena.dealloc(meds.pop().unwrap()) };
        assert!(arena.should_purge());

        // Purge from a different thread (simulating a claimant purging a
        // parked/paused job's arena).
        let committed_before = arena.committed();
        let credit_before = arena.credit_remaining();
        let expected_free = arena.free_committed_bytes();

        let (mut arena, decommitted) = std::thread::spawn(move || {
            let freed = arena.purge_free_pages();
            (arena, freed)
        })
        .join()
        .unwrap();

        assert_eq!(decommitted, expected_free);
        assert_eq!(arena.free_committed_bytes(), 0);
        assert!(!arena.should_purge());
        assert_eq!(arena.committed(), committed_before - decommitted);
        assert_eq!(
            arena.credit_remaining(),
            credit_before,
            "purged bytes must never recycle into credit"
        );
        arena.assert_invariants();

        // Free remaining medium blocks and anchor -> full segment purge drops
        // committed all the way to 0!
        for p in meds {
            // SAFETY: `p` is live.
            unsafe { arena.dealloc(p) };
        }
        // SAFETY: `anchor` is live.
        unsafe { arena.dealloc(anchor) };
        let decommitted_all = arena.purge_free_pages();
        assert!(decommitted_all > 0);
        assert_eq!(arena.committed(), 0);
        assert_eq!(arena.free_committed_bytes(), 0);
        arena.assert_invariants();
    }

    #[test]
    fn wholesale_release_accounting_and_idempotence() {
        let region = test_region(64, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        let (s1, u_s1) = arena.alloc(40, 8, &mut credit).unwrap();
        let (_s2, u_s2) = arena.alloc(300, 16, &mut credit).unwrap();
        let (_m1, u_m1) = arena.alloc(50_000, 8, &mut credit).unwrap();
        let (_l1, u_l1) = arena.alloc(LARGE_MIN + 1234, 8, &mut credit).unwrap();
        let mut builder = ArenaBuilder::new_in(&mut arena, &mut credit).unwrap();
        builder
            .extend_from_slice(&mut arena, &[0xAB; 5000], &mut credit)
            .unwrap();
        let builder_usable = builder.capacity();

        // Free one small block so peak > current live.
        // SAFETY: `s1` is live.
        unsafe { arena.dealloc(s1) };

        let expected_live = u_s2 + u_m1 + u_l1 + builder_usable;
        let expected_blocks = 4; // s2, m1, l1, builder
        let expected_committed = arena.committed();
        let expected_peak_usable = u_s1 + u_s2 + u_m1 + u_l1 + builder_usable;
        let expected_peak_committed = arena.peak_committed();
        arena.assert_invariants();

        let stats = arena.release_all();
        assert_eq!(stats.usable_live, expected_live);
        assert_eq!(stats.block_count, expected_blocks);
        assert_eq!(stats.committed_released, expected_committed);
        assert_eq!(stats.peak_usable, expected_peak_usable);
        assert_eq!(stats.peak_committed, expected_peak_committed);
        assert_eq!(arena.committed(), 0);
        assert_eq!(arena.usable_live(), 0);
        assert_eq!(arena.block_count(), 0);
        arena.assert_invariants();

        // Second release_all is idempotent.
        let second = arena.release_all();
        assert_eq!(second.usable_live, 0);
        assert_eq!(second.block_count, 0);
        assert_eq!(second.committed_released, 0);
        assert_eq!(second.peak_usable, expected_peak_usable);
        assert_eq!(second.peak_committed, expected_peak_committed);
    }

    #[test]
    fn arena_builder_growth_bound_truncation_and_release() {
        // 128 MiB region has room for a full 64 MiB builder + header (17 segments).
        let region = test_region(1024, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        let mut builder = ArenaBuilder::new_in(&mut arena, &mut credit).unwrap();
        assert_eq!(builder.len(), 0);
        assert!(builder.is_empty());
        assert_eq!(builder.as_slice(), &[]);
        assert_eq!(builder.max_bytes(), BUILDER_MAX_BYTES);
        // Empty builder commits only the 4 KiB header page.
        assert_eq!(arena.committed(), PAGE_SIZE);

        builder
            .extend_from_slice(&mut arena, b"hello ", &mut credit)
            .unwrap();
        assert_eq!(builder.as_slice(), b"hello ");
        assert_eq!(arena.committed(), 2 * PAGE_SIZE);

        // reserve_and_fill succeeding.
        let ok = builder
            .reserve_and_fill(
                &mut arena,
                5,
                |buf| {
                    assert_eq!(
                        buf, &[0u8; 5],
                        "reserve_and_fill must zero newly exposed bytes"
                    );
                    buf.copy_from_slice(b"world");
                    true
                },
                &mut credit,
            )
            .unwrap();
        assert!(ok);
        assert_eq!(builder.as_slice(), b"hello world");

        // reserve_and_fill failing truncates back to prior length.
        let ok = builder
            .reserve_and_fill(
                &mut arena,
                8192,
                |buf| {
                    buf[0] = 0xFF;
                    false
                },
                &mut credit,
            )
            .unwrap();
        assert!(!ok);
        assert_eq!(builder.as_slice(), b"hello world");

        // truncate shortens without corrupting prefix.
        builder.truncate(5);
        assert_eq!(builder.as_slice(), b"hello");

        // Grow all the way to the exact 64 MiB bound.
        let chunk = vec![0x5Au8; 1 << 20];
        let remaining = BUILDER_MAX_BYTES - builder.len();
        let full_chunks = remaining / chunk.len();
        let tail = remaining % chunk.len();
        for _ in 0..full_chunks {
            builder
                .extend_from_slice(&mut arena, &chunk, &mut credit)
                .unwrap();
        }
        builder
            .extend_from_slice(&mut arena, &chunk[..tail], &mut credit)
            .unwrap();
        assert_eq!(builder.len(), BUILDER_MAX_BYTES);
        assert_eq!(&builder.as_slice()[..5], b"hello");
        assert_eq!(builder.as_slice()[BUILDER_MAX_BYTES - 1], 0x5A);
        assert_eq!(arena.committed(), PAGE_SIZE + BUILDER_MAX_BYTES);

        // Appending 1 more byte past 64 MiB must fail cleanly without altering data.
        assert_eq!(
            builder.extend_from_slice(&mut arena, &[1], &mut credit),
            Err(ArenaError::OutOfMemory)
        );
        assert_eq!(
            builder.reserve_and_fill(&mut arena, 1, |_| true, &mut credit),
            Err(ArenaError::OutOfMemory)
        );
        assert_eq!(builder.len(), BUILDER_MAX_BYTES);
        arena.assert_invariants();

        // Wholesale release drops the builder's 64 MiB + header cleanly.
        let stats = arena.release_all();
        assert_eq!(stats.committed_released, PAGE_SIZE + BUILDER_MAX_BYTES);
        assert_eq!(arena.committed(), 0);
    }

    #[test]
    fn overflow_invalid_layout_and_credit_exhaustion_oom() {
        let region = test_region(64, true);
        let mut arena = Arena::new(region, None);
        let mut unlimited = UnlimitedCredit;

        // Invalid alignments.
        for bad_align in [0usize, 3, 6, 12, 24, SEGMENT_SIZE, usize::MAX] {
            assert_eq!(
                arena.alloc(64, bad_align, &mut unlimited),
                Err(ArenaError::OutOfMemory),
                "bad align {bad_align} should fail"
            );
        }
        // Size overflow.
        for bad_size in [usize::MAX, usize::MAX - 1, usize::MAX - PAGE_SIZE] {
            assert_eq!(
                arena.alloc(bad_size, 8, &mut unlimited),
                Err(ArenaError::OutOfMemory),
                "overflow size {bad_size} should fail"
            );
        }
        assert_eq!(arena.block_count(), 0);
        assert_eq!(arena.committed(), 0);
        arena.assert_invariants();

        // Credit exhaustion across small, medium, large, and realloc move (Rule R4).
        let mut tight = BudgetCredit::with_quantum(64 << 10, 16 << 10);
        let (p_small, _) = arena.alloc(32, 8, &mut tight).unwrap();
        fill_pattern(p_small, 32, 0x99);
        let (p_med, _) = arena.alloc(40_000, 8, &mut tight).unwrap();
        fill_pattern(p_med, 40_000, 0xAA);

        // Asking for a 1 MiB large block exceeds the 64 KiB budget.
        assert_eq!(
            arena.alloc(LARGE_MIN, 8, &mut tight),
            Err(ArenaError::OutOfMemory)
        );
        // Realloc moving `p_med` to a 64 KiB block must fail OOM without
        // disturbing `p_med` or `p_small` (Rule R4: old + new both held).
        // SAFETY: `p_med` is live.
        assert_eq!(
            unsafe { arena.realloc(p_med, 64 << 10, 8192, &mut tight) },
            Err(ArenaError::OutOfMemory)
        );
        check_pattern(p_small, 32, 0x99);
        check_pattern(p_med, 40_000, 0xAA);
        arena.assert_invariants();
    }

    #[test]
    fn address_space_pressure_trims_largest_growth_hold_first() {
        // 32 MiB region = 8 segments, quarantine off so address space is tight.
        let region = test_region(32, false);
        let mut arena = Arena::new(region.clone(), None);
        let mut credit = UnlimitedCredit;

        // Large block A: 1 MiB committed (1 seg) + holds remaining 7 segments!
        let (a, _) = arena.alloc(LARGE_MIN, 8, &mut credit).unwrap();
        fill_pattern(a, LARGE_MIN, 0x12);
        assert_eq!(region.stats().free_segments, 0);

        // Large block B forces trimming of A's growth hold instead of OOM!
        let (b, _) = arena.alloc(LARGE_MIN, 8, &mut credit).unwrap();
        fill_pattern(b, LARGE_MIN, 0x34);
        assert!(region.stats().growth_hold_trims >= 1);

        // Allocate 6 more 1 MiB large blocks so all 8 segments are committed.
        let mut rest = Vec::new();
        for i in 0..6u8 {
            let (p, _) = arena.alloc(LARGE_MIN, 8, &mut credit).unwrap();
            fill_pattern(p, 4096, 0x40 + i);
            rest.push(p);
        }
        // Region is now genuinely full (8 of 8 segments committed): next large alloc fails OOM.
        assert_eq!(
            arena.alloc(LARGE_MIN, 8, &mut credit),
            Err(ArenaError::OutOfMemory)
        );

        // Free 4 blocks so A can relocate when growing past its trimmed 1-segment hold!
        for p in rest.drain(..4) {
            // SAFETY: `p` is live.
            unsafe { arena.dealloc(p) };
        }
        // Grow A from 1 MiB to 5 MiB (2 segments): A's hold was trimmed, so
        // realloc transparently moves it and preserves all 1 MiB of data.
        // SAFETY: `a` is live.
        let (a_grown, _, new_u) = unsafe { arena.realloc(a, 5 << 20, 8, &mut credit) }.unwrap();
        assert_eq!(new_u, 5 << 20);
        check_pattern(a_grown, LARGE_MIN, 0x12);
        check_pattern(b, LARGE_MIN, 0x34);
        arena.assert_invariants();
    }

    #[test]
    fn quarantine_ring_bounded_soak_and_segment_cache() {
        // 32 MiB region = 8 segments, quarantine cap = 8 / 4 = 2 segments.
        let region = test_region(32, true);
        assert_eq!(region.stats().quarantine_cap, 2);

        for round in 0..2000usize {
            let mut arena = Arena::new(region.clone(), None);
            let mut credit = UnlimitedCredit;
            let (s, _) = arena.alloc(48 + (round % 512), 8, &mut credit).unwrap();
            fill_pattern(s, 48, (round & 0xFF) as u8);
            if round % 7 == 0 {
                let (m, _) = arena.alloc(64 << 10, 8, &mut credit).unwrap();
                fill_pattern(m, 4096, 0xAB);
            }
            if round % 19 == 0 {
                let (l, _) = arena.alloc(LARGE_MIN, 8, &mut credit).unwrap();
                fill_pattern(l, 4096, 0xCD);
            }
            let stats = arena.release_all();
            assert!(stats.committed_released > 0);
            let rstats = region.stats();
            assert!(
                rstats.quarantined_segments <= rstats.quarantine_cap,
                "quarantine exceeded cap at round {round}"
            );
        }
        let rstats = region.stats();
        assert!(rstats.quarantine_evictions > 1500);
        assert_eq!(
            rstats.free_segments + rstats.quarantined_segments,
            rstats.total_segments
        );

        // Segment cache boundedness and explicit drain (quarantine off).
        let cached_region = Region::with_config(RegionConfig {
            size_bytes: 64 << 20,
            quarantine: false,
            segment_cache_max: 4,
        })
        .unwrap();
        for _ in 0..10 {
            let mut arena = Arena::new(cached_region.clone(), None);
            let mut credit = UnlimitedCredit;
            let _ = arena.alloc(64, 8, &mut credit).unwrap();
            let _ = arena.release_all();
            assert!(cached_region.stats().cached_segments <= 4);
        }
        // Hold 6 arenas simultaneously, then release all 6 so cache caps at 4.
        let mut arenas: Vec<Arena> = (0..6)
            .map(|_| {
                let mut a = Arena::new(cached_region.clone(), None);
                let mut c = UnlimitedCredit;
                let _ = a.alloc(64, 8, &mut c).unwrap();
                a
            })
            .collect();
        for a in &mut arenas {
            let _ = a.release_all();
        }
        assert_eq!(cached_region.stats().cached_segments, 4);
        let drained = cached_region.drain_segment_cache();
        assert_eq!(drained, 4 * PAGE_SIZE);
        assert_eq!(cached_region.stats().cached_segments, 0);
        assert_eq!(
            cached_region.stats().free_segments,
            cached_region.stats().total_segments
        );
    }

    #[test]
    fn scan_range_for_pointers_ps4_guard() {
        let region = test_region(32, true);
        let mut arena = Arena::new(region.clone(), None);
        let mut credit = UnlimitedCredit;

        let (ptr, _) = arena.alloc(128, 8, &mut credit).unwrap();

        let mut words = [0usize; 16];
        // Clean range returns None.
        // SAFETY: `words` is valid for reads.
        let hit = unsafe {
            region.scan_range_for_pointers(words.as_ptr().cast::<u8>(), size_of_val(&words))
        };
        assert_eq!(hit, None);

        // Tiny buffer (< 1 word) returns None safely.
        let tiny = [0u8; 3];
        // SAFETY: `tiny` is valid for reads.
        assert_eq!(
            unsafe { region.scan_range_for_pointers(tiny.as_ptr(), tiny.len()) },
            None
        );

        // Embed an arena pointer at word index 9 and verify detection.
        words[9] = ptr as usize;
        // SAFETY: `words` is valid for reads.
        let hit = unsafe {
            region.scan_range_for_pointers(words.as_ptr().cast::<u8>(), size_of_val(&words))
        };
        assert_eq!(hit, Some((ptr as *const u8, 9 * size_of::<usize>())));

        // Unaligned start offset still scans aligned words inside the range.
        // SAFETY: Starting 3 bytes into `words` leaves `words[9]` inside the range.
        let hit_unaligned = unsafe {
            region.scan_range_for_pointers(
                words.as_ptr().cast::<u8>().add(3),
                size_of_val(&words) - 3,
            )
        };
        assert_eq!(
            hit_unaligned,
            Some((ptr as *const u8, 9 * size_of::<usize>() - 3))
        );
    }

    #[test]
    fn trace_replay_realistic_workload_meets_commit_target() {
        // Deterministic xorshift64 trace simulating a realistic Roc worker job:
        // small AST/record nodes, doubling list buffers via realloc, medium
        // scratch buffers, occasional large arrays, steady churn, and periodic
        // purge checks at simulated host-call tails.
        let region = test_region(1024, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        struct LiveBlock {
            ptr: *mut u8,
            req: usize,
            seed: u8,
        }

        let mut seed = 0x9E37_79B9_7F4A_7C15u64;
        let mut next_u64 = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };

        let mut live: Vec<LiveBlock> = Vec::new();
        let mut requested_live = 0usize;
        let mut peak_requested_live = 0usize;

        // Phase 1: build up a ~12 MiB working set with realistic size distribution
        // and moderate churn.
        for step in 0..8000usize {
            let r = next_u64();
            let action = r % 100;

            if action < 62 || live.len() < 32 {
                // Allocate: weighted mix matching Roc workloads (power-of-two
                // list buffers + varied record/string sizes + medium + rare large).
                let req = match (r >> 8) % 100 {
                    0..=34 => 16 << ((r >> 16) % 7), // 16..1024 power-of-two lists
                    35..=69 => 24 + ((r >> 16) as usize % 500), // varied small records/strings
                    70..=89 => 1024 + ((r >> 16) as usize % 12_000), // larger small blocks
                    90..=98 => 40_000 + ((r >> 16) as usize % 200_000), // medium buffers
                    _ => LARGE_MIN + ((r >> 16) as usize % (1 << 20)), // large arrays (1..2 MiB)
                };
                let align = if req >= 64 { 16 } else { 8 };
                let (ptr, _usable) = arena.alloc(req, align, &mut credit).unwrap();
                let tag = (step & 0xFF) as u8;
                fill_pattern(ptr, req.min(256), tag);
                live.push(LiveBlock {
                    ptr,
                    req,
                    seed: tag,
                });
                requested_live += req;
                if requested_live > peak_requested_live {
                    peak_requested_live = requested_live;
                }
            } else if action < 74 && !live.is_empty() {
                // Realloc (typical Roc list growth, ~2x).
                let idx = (r >> 16) as usize % live.len();
                let item = &mut live[idx];
                if item.req < (2 << 20) {
                    let new_req = (item.req * 2).min(3 << 20);
                    check_pattern(item.ptr, item.req.min(256), item.seed);
                    // SAFETY: `item.ptr` is live in `arena`.
                    let (new_ptr, _, _) =
                        unsafe { arena.realloc(item.ptr, new_req, 8, &mut credit) }.unwrap();
                    check_pattern(new_ptr, item.req.min(256), item.seed);
                    fill_pattern(new_ptr, new_req.min(256), item.seed);
                    requested_live = requested_live - item.req + new_req;
                    if requested_live > peak_requested_live {
                        peak_requested_live = requested_live;
                    }
                    item.ptr = new_ptr;
                    item.req = new_req;
                }
            } else if !live.is_empty() {
                // Free an existing block (FIFO-biased to simulate phase churn).
                let idx = if (r >> 16) % 3 == 0 {
                    0
                } else {
                    (r >> 16) as usize % live.len()
                };
                let item = live.swap_remove(idx);
                check_pattern(item.ptr, item.req.min(256), item.seed);
                // SAFETY: `item.ptr` is live in `arena`.
                unsafe { arena.dealloc(item.ptr) };
                requested_live -= item.req;
            }

            // Simulated host-call tail purge check.
            if step % 64 == 0 && arena.should_purge() {
                let _ = arena.purge_free_pages();
            }
        }

        arena.assert_invariants();
        let target_limit = (peak_requested_live * 115 / 100) + (512 << 10);
        assert!(
            peak_requested_live >= 8 << 20,
            "workload should reach substantial live size, got {peak_requested_live}"
        );
        assert!(
            arena.peak_committed() <= target_limit,
            "peak_committed {} exceeded 1.15 * peak_requested_live ({}) + 512 KiB = {}",
            arena.peak_committed(),
            peak_requested_live,
            target_limit
        );

        // Verify every surviving block's contents and release wholesale.
        for item in &live {
            check_pattern(item.ptr, item.req.min(256), item.seed);
        }
        let stats = arena.release_all();
        assert_eq!(stats.block_count, live.len());
        assert_eq!(arena.committed(), 0);
    }

    #[test]
    fn small_span_full_cycle_and_medium_coalescing() {
        let region = test_region(64, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;

        // Fill an entire 16-byte span (4096 blocks = 64 KiB) plus 10 blocks in a second span.
        let mut ptrs = Vec::with_capacity(4106);
        for i in 0..4106usize {
            let (p, u) = arena.alloc(16, 8, &mut credit).unwrap();
            assert_eq!(u, 16);
            fill_pattern(p, 16, (i & 0xFF) as u8);
            ptrs.push(p);
        }
        arena.assert_invariants();

        // Free one block in the full first span -> re-links into partial_spans and is reused.
        let freed_one = ptrs.swap_remove(100);
        // SAFETY: Live block.
        unsafe { arena.dealloc(freed_one) };
        let (reused, _) = arena.alloc(16, 8, &mut credit).unwrap();
        assert_eq!(
            reused, freed_one,
            "re-linked full span should serve next alloc"
        );
        ptrs.push(reused);

        // Free every small block -> both spans return to the segment's page map.
        for p in ptrs {
            // SAFETY: Live block.
            unsafe { arena.dealloc(p) };
        }
        assert_eq!(arena.usable_live(), 0);
        assert_eq!(arena.block_count(), 0);
        arena.assert_invariants();

        // Medium coalescing: allocate A, B, C (each 60 pages = 240 KiB), free A, C, then B,
        // and verify a 180-page (720 KiB < 1 MiB) medium block fits into the coalesced hole
        // in the same segment.
        let size_60p = 60 * PAGE_SIZE;
        let (a, _) = arena.alloc(size_60p, 8, &mut credit).unwrap();
        let (b, _) = arena.alloc(size_60p, 8, &mut credit).unwrap();
        let (c, _) = arena.alloc(size_60p, 8, &mut credit).unwrap();
        let seg_a = (a as usize) & !SEGMENT_MASK;
        assert_eq!((b as usize) & !SEGMENT_MASK, seg_a);
        assert_eq!((c as usize) & !SEGMENT_MASK, seg_a);

        // SAFETY: Live medium blocks.
        unsafe {
            arena.dealloc(a);
            arena.dealloc(c);
            arena.dealloc(b);
        }
        let (merged, merged_u) = arena.alloc(180 * PAGE_SIZE, 8, &mut credit).unwrap();
        assert_eq!(merged_u, 180 * PAGE_SIZE);
        assert_eq!(
            (merged as usize) & !SEGMENT_MASK,
            seg_a,
            "coalesced medium hole must be reused in the same segment"
        );
        // SAFETY: `merged` is live.
        unsafe { arena.dealloc(merged) };
        arena.assert_invariants();
    }

    #[test]
    fn largest_growth_hold_is_trimmed_before_smaller_holds() {
        // 80 MiB = 20 segments, quarantine off.
        let region = test_region(80, false);
        let mut credit = UnlimitedCredit;

        // Arena 1 has a small memory_limit (8 MiB -> 2-segment hold: 1 active + 1 excess).
        let mut arena_small_hold = Arena::new(region.clone(), Some(8 << 20));
        let (small_hold_ptr, _) = arena_small_hold.alloc(LARGE_MIN, 8, &mut credit).unwrap();
        fill_pattern(small_hold_ptr, LARGE_MIN, 0x21);

        // Arena 2 has no limit -> grabs remaining 17 segments (1 active + 16 excess).
        let mut arena_big_hold = Arena::new(region.clone(), None);
        let (big_hold_ptr, _) = arena_big_hold.alloc(LARGE_MIN, 8, &mut credit).unwrap();
        fill_pattern(big_hold_ptr, LARGE_MIN, 0x42);

        // Arena 3 asks for a 4 MiB large block (2 segments): must trim arena_big_hold FIRST!
        let mut arena3 = Arena::new(region.clone(), Some(8 << 20));
        let (p3, _) = arena3.alloc(4 << 20, 8, &mut credit).unwrap();
        fill_pattern(p3, 4096, 0x63);
        assert_eq!(region.stats().growth_hold_trims, 1);

        // Arena 1's smaller hold must STILL be intact so growing from 1 MiB to 5 MiB stays in place!
        // SAFETY: `small_hold_ptr` is live.
        let (grown, _, new_u) =
            unsafe { arena_small_hold.realloc(small_hold_ptr, 5 << 20, 8, &mut credit) }.unwrap();
        assert_eq!(
            grown, small_hold_ptr,
            "smaller growth hold should survive when larger hold is trimmed first"
        );
        assert_eq!(new_u, 5 << 20);
        check_pattern(grown, LARGE_MIN, 0x21);
        check_pattern(big_hold_ptr, LARGE_MIN, 0x42);

        arena_small_hold.assert_invariants();
        arena_big_hold.assert_invariants();
        arena3.assert_invariants();
    }

    #[test]
    fn multithreaded_concurrent_arenas_on_shared_region() {
        let region = test_region(256, true);
        let threads: Vec<_> = (0..8usize)
            .map(|tid| {
                let region = region.clone();
                std::thread::spawn(move || {
                    for round in 0..40usize {
                        let mut arena = Arena::new(region.clone(), Some(16 << 20));
                        let mut credit = UnlimitedCredit;
                        let mut ptrs = Vec::new();
                        for i in 0..32usize {
                            let size = match (tid + round + i) % 5 {
                                0 => 24 + i * 8,
                                1 => 512 + i * 32,
                                2 => 8192,
                                3 => 48_000,
                                _ => LARGE_MIN,
                            };
                            if let Ok((p, _)) = arena.alloc(size, 16, &mut credit) {
                                let seed = ((tid * 13 + round * 7 + i) & 0xFF) as u8;
                                fill_pattern(p, size.min(512), seed);
                                ptrs.push((p, size.min(512), seed));
                            }
                        }
                        for &(p, len, seed) in &ptrs {
                            check_pattern(p, len, seed);
                        }
                        for (idx, &(p, _, _)) in ptrs.iter().enumerate() {
                            if idx % 2 == 0 {
                                // SAFETY: Live block in this thread's arena.
                                unsafe { arena.dealloc(p) };
                            }
                        }
                        if arena.should_purge() {
                            let _ = arena.purge_free_pages();
                        }
                        arena.assert_invariants();
                        let _ = arena.release_all();
                    }
                })
            })
            .collect();

        for t in threads {
            t.join().expect("worker thread panicked");
        }
        let stats = region.stats();
        assert_eq!(
            stats.free_segments + stats.quarantined_segments,
            stats.total_segments,
            "all segments must be accounted for after concurrent arenas release"
        );
    }

    #[cfg(debug_assertions)]
    #[test]
    fn cross_thread_free_panics_in_debug() {
        let region = test_region(32, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;
        let (ptr, _) = arena.alloc(64, 8, &mut credit).unwrap();
        let raw = ptr as usize;
        let result = std::thread::spawn(move || {
            // SAFETY: Intentionally testing debug cross-thread free assertion.
            unsafe { arena.dealloc(raw as *mut u8) };
        })
        .join();
        let panic_payload = result.expect_err("cross-thread free must panic in debug builds");
        let msg = panic_payload
            .downcast_ref::<String>()
            .map(String::as_str)
            .or_else(|| panic_payload.downcast_ref::<&str>().copied())
            .unwrap_or("");
        assert!(
            msg.contains("cross-thread free of arena block"),
            "unexpected panic message: {msg}"
        );
    }

    #[test]
    fn bind_to_current_thread_allows_migrated_free() {
        let region = test_region(32, true);
        let mut arena = Arena::new(region, None);
        let mut credit = UnlimitedCredit;
        let (ptr, usable) = arena.alloc(64, 8, &mut credit).unwrap();
        let raw = ptr as usize;
        let freed = std::thread::spawn(move || {
            arena.bind_to_current_thread();
            // SAFETY: Migrated arena now owned by this thread.
            let freed = unsafe { arena.dealloc(raw as *mut u8) };
            arena.assert_invariants();
            freed
        })
        .join()
        .unwrap();
        assert_eq!(freed, usable);
    }

    #[test]
    fn default_region_constructor_succeeds() {
        let region = Region::new_default().expect("default region reservation");
        assert!(region.size() >= REGION_STEPDOWN_MIN);
        assert_eq!(region.base() % SEGMENT_SIZE, 0);
        assert_eq!(region.size() % SEGMENT_SIZE, 0);
        assert!(!region.contains(null_mut()));
        assert!(region.contains(region.base() as *const u8));
        assert!(!region.contains((region.base() + region.size()) as *const u8));
    }
}
