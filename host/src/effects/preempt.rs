//! Preemptive worker runtime: static per-thread control blocks, depth protocol,
//! Tier 1 (special user APC with context) and Tier 3 (suspend, inspect, redirect
//! with XState) delivery, retry ticker, dedicated Windows fiber worker pool,
//! claim + maintenance upkeep protocol, and fiber stack recycling.

#[cfg(test)]
use super::arena::{self, PAGE_SIZE};
use super::arena::{Arena, ArenaError, ArenaReleaseStats, CreditProvider, Region};
use crate::abi::{ThreadRole, register_thread_role};
use crate::observe;
use crate::work;
use host_policy::context::Context;
use host_reactor::latch::{Latch, ParkCas};
use host_reactor::wait::{AttemptKey as WaitAttempt, FireCause, WaitToken, WakeCause};
use std::any::Any;
use std::cell::Cell;
use std::collections::{HashMap, VecDeque};
use std::ffi::c_void;
#[cfg(target_arch = "x86_64")]
use std::mem::{offset_of, size_of};
use std::ptr::{null, null_mut};
use std::sync::atomic::{
    AtomicBool, AtomicPtr, AtomicU8, AtomicU32, AtomicU64, AtomicUsize, Ordering,
};
use std::sync::{Arc, Condvar, Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::{
    CloseHandle, DUPLICATE_SAME_ACCESS, DuplicateHandle, HANDLE, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
use windows_sys::Win32::System::LibraryLoader::GetProcAddress;
use windows_sys::Win32::System::LibraryLoader::{
    GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
    GetModuleHandleExW, GetModuleHandleW,
};
use windows_sys::Win32::System::Threading::{
    CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, CancelWaitableTimer, ConvertFiberToThread,
    ConvertThreadToFiberEx, CreateEventW, CreateFiberEx, CreateWaitableTimerExW, DeleteFiber,
    GetCurrentProcess, GetCurrentThread, INFINITE, SetEvent, SetThreadPriority, SetWaitableTimer,
    SwitchToFiber, THREAD_GET_CONTEXT, THREAD_PRIORITY_ABOVE_NORMAL, THREAD_PRIORITY_BELOW_NORMAL,
    THREAD_QUERY_INFORMATION, THREAD_SET_CONTEXT, THREAD_SUSPEND_RESUME, WaitForMultipleObjects,
    WaitForSingleObject,
};
#[cfg(target_arch = "x86_64")]
use windows_sys::Win32::System::Threading::{ResumeThread, SuspendThread};

/// Maximum number of dedicated worker threads per pool (§4.3).
pub(crate) const MAX_WORKER_THREADS: usize = 32;
/// Static control-block table capacity across all concurrent pools (e.g. during
/// pool recreation or parallel host tests) so threads never exhaust slots.
const CONTROL_SLOT_CAPACITY: usize = 128;
/// Initial stack commit for each worker job fiber (16 KiB). The stack grows
/// on demand past it to the reservation; a waiting job holds only what it
/// used.
pub(crate) const FIBER_COMMIT_BYTES: usize = 16 << 10;
/// Virtual stack reservation for each worker job fiber (8 MiB, §4.2).
pub(crate) const FIBER_RESERVE_BYTES: usize = 8 << 20;
/// Committed stack ceiling for recycling a fiber on normal completion (256 KiB, §4.2).
pub(crate) const FIBER_RECYCLE_LIMIT_BYTES: usize = 256 << 10;
/// Default CPU time slice when another job is waiting on the same thread (10 ms, §4.9).
pub(crate) const DEFAULT_SLICE_MS: u64 = 10;
/// Woken jobs a thread runs in a row, each ahead of its paused CPU jobs,
/// before a CPU job gets a slice (W4): a herd cannot starve CPU work, and
/// CPU work cannot starve the herd.
pub(crate) const IO_BURST: u32 = 8;
/// Ticker retry period while any worker thread has `want` set (1 ms, §4.9).
pub(crate) const TICKER_RETRY_MS: u64 = 1;

const FIBER_FLAG_FLOAT_SWITCH: u32 = 1;
const TIMER_ALL_ACCESS: u32 = 0x001F_0003;
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
const QUEUE_USER_APC_FLAGS_SPECIAL_USER_APC: u32 = 0x0000_0001;
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
const QUEUE_USER_APC_CALLBACK_DATA_CONTEXT: u32 = 0x0001_0000;

/// Turns clock preemption (Tier 1) on or off on ARM64: `1` on, `0` off,
/// unset leaves [`ARM64_CLOCK_PREEMPTION_DEFAULT`]. Read once, by the
/// startup self-test.
#[cfg(any(target_arch = "aarch64", test))]
pub(crate) const ARM64_PREEMPT_ENV: &str = "ROC_WINDOWS_ARM64_PREEMPT";
/// ARM64 stays on the cooperative tier until the host's preemption tests
/// have passed on real ARM64 hardware (D27). Flip this in its own commit
/// once the hosted `windows-11-arm` CI job has run them with the opt-in.
#[cfg(any(target_arch = "aarch64", test))]
const ARM64_CLOCK_PREEMPTION_DEFAULT: bool = false;

const STATE_FREE: u8 = 0;
const STATE_LIVE: u8 = 1;
const STATE_EXITING: u8 = 2;

const NO_SLOT: usize = usize::MAX;

// ---------------------------------------------------------------------------
// Public enums, hooks, and finish statistics
// ---------------------------------------------------------------------------

/// Why a job is being stopped (abandoned or evicted).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum StopCause {
    Cancelled,
    TimedOut,
    Evicted,
    AppCrash,
    OutOfMemory,
}

/// Terminal outcome recorded for a job attempt (§4.8).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum JobOutcome {
    Ok,
    Failed,
    Cancelled,
    Timeout,
    Evicted,
    LostCrash,
    LostMemory,
}

impl From<StopCause> for JobOutcome {
    fn from(cause: StopCause) -> Self {
        match cause {
            StopCause::Cancelled => Self::Cancelled,
            StopCause::TimedOut => Self::Timeout,
            StopCause::Evicted => Self::Evicted,
            StopCause::AppCrash => Self::LostCrash,
            StopCause::OutOfMemory => Self::LostMemory,
        }
    }
}

/// Lifecycle phase of a job managed by [`WorkerPool`] (§5.1).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum JobPhase {
    Queued,
    Running,
    Paused,
    Parked,
    /// Parked on the wait primitive: its latch is `Parked` and a waker or
    /// a stop will fire it.
    Waiting,
    Finished,
    Abandoned,
    Evicted,
}

/// Preemption delivery tier selected at startup (§4.3).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PreemptTier {
    /// Tier 1: `QueueUserAPC2` with `QUEUE_USER_APC_FLAGS_SPECIAL_USER_APC` and
    /// `QUEUE_USER_APC_CALLBACK_DATA_CONTEXT`.
    Tier1ApcContext,
    /// Tier 3: `SuspendThread` + `GetThreadContext(CONTEXT_XSTATE)` + redirect +
    /// `RtlRestoreContext`.
    Tier3SuspendRedirect,
    /// Deterministic spec mode / fallback without asynchronous clock delivery.
    SpecCooperative,
}

/// Response from a scheduler memory gate (§4.4, §5.3).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum GateDecision {
    /// Granted `bytes` (`>= requested`).
    Granted(usize),
    /// The job must park until resumed by the scheduler (via `wake_parked_job`)
    /// or stopped/evicted by a claimant.
    Park,
    /// Limit exceeded, overflow, or OS refusal: abandon with `OutOfMemory`.
    OutOfMemory,
    /// Stopped while consulting the gate.
    Stop(StopCause),
}

/// Plug-in hook connecting `gate_reserve` and decommit notifications to the
/// worker scheduler (`scheduler.rs`) or a standalone test budget.
pub(crate) trait GateHook: Send + Sync {
    /// Request at least `bytes` of additional memory reservation for `job_id`.
    /// Called with `depth >= 1` and zero owned host values on the job fiber.
    fn request(&self, job_id: u64, bytes: usize) -> GateDecision;

    /// Report `bytes` decommitted by `purge_free_pages` or a large-block shrink.
    fn note_decommit(&self, _job_id: u64, _bytes: usize) {}

    /// The job called the wait primitive for the first time in this attempt
    /// (`FiberEvent::MarkRun`, D7). Called on the job fiber at depth >= 1.
    fn mark_run(&self, _job_id: u64) {}

    /// The job yielded to wait (`FiberEvent::EnterWait`). Called on the
    /// worker's scheduler fiber. `try_park` CASes the job's latch from
    /// `Armed` to `Parked`; the implementation calls it under the lock that
    /// also serialises wakes into the scheduler, so a waker that sees
    /// `was_parked` always finds the job waiting. Returns what `try_park`
    /// returned.
    fn enter_wait(&self, _job_id: u64, try_park: &mut dyn FnMut() -> ParkCas) -> ParkCas {
        try_park()
    }

    /// The job's registration fired while it was parked (`FiberEvent::Woken`).
    /// Called by a waker (the reactor thread), never under the pool lock.
    fn woken(&self, _job_id: u64) {}
}

/// Standalone gate enforcing an optional per-job byte limit and granting in
/// [`arena::CREDIT_QUANTUM`] chunks.
#[cfg(test)]
pub(crate) struct BudgetGate {
    limit: Option<usize>,
    charged: AtomicUsize,
    quantum: usize,
    park_after: Option<usize>,
}

#[cfg(test)]
impl BudgetGate {
    pub(crate) fn new(limit: Option<usize>) -> Self {
        Self {
            limit,
            charged: AtomicUsize::new(0),
            quantum: arena::CREDIT_QUANTUM,
            park_after: None,
        }
    }

    pub(crate) fn with_quantum(limit: Option<usize>, quantum: usize) -> Self {
        Self {
            limit,
            charged: AtomicUsize::new(0),
            quantum: quantum.max(PAGE_SIZE),
            park_after: None,
        }
    }

    /// Test helper: park once charged bytes would exceed `threshold`.
    pub(crate) fn park_above(limit: Option<usize>, threshold: usize) -> Self {
        Self {
            limit,
            charged: AtomicUsize::new(0),
            quantum: PAGE_SIZE,
            park_after: Some(threshold),
        }
    }

    pub(crate) fn charged(&self) -> usize {
        self.charged.load(Ordering::Acquire)
    }
}

#[cfg(test)]
impl GateHook for BudgetGate {
    fn request(&self, _job_id: u64, bytes: usize) -> GateDecision {
        let mut cur = self.charged.load(Ordering::Acquire);
        loop {
            let Some(min_next) = cur.checked_add(bytes) else {
                return GateDecision::OutOfMemory;
            };
            if let Some(limit) = self.limit
                && min_next > limit
            {
                return GateDecision::OutOfMemory;
            }
            if let Some(threshold) = self.park_after
                && min_next > threshold
            {
                return GateDecision::Park;
            }
            let mut grant = bytes.max(self.quantum);
            if let Some(limit) = self.limit {
                grant = grant.min(limit.saturating_sub(cur));
            }
            if let Some(threshold) = self.park_after {
                grant = grant.min(threshold.saturating_sub(cur));
            }
            let Some(next) = cur.checked_add(grant) else {
                return GateDecision::OutOfMemory;
            };
            match self
                .charged
                .compare_exchange_weak(cur, next, Ordering::AcqRel, Ordering::Acquire)
            {
                Ok(_) => return GateDecision::Granted(grant),
                Err(actual) => cur = actual,
            }
        }
    }

    fn note_decommit(&self, _job_id: u64, bytes: usize) {
        let mut cur = self.charged.load(Ordering::Acquire);
        loop {
            let next = cur.saturating_sub(bytes);
            match self
                .charged
                .compare_exchange_weak(cur, next, Ordering::AcqRel, Ordering::Acquire)
            {
                Ok(_) => break,
                Err(actual) => cur = actual,
            }
        }
    }
}

/// Statistics returned when a job run finishes, is abandoned, or is evicted (§4.8).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct JobFinishStats {
    pub(crate) outcome: Option<JobOutcome>,
    pub(crate) run_ns: u64,
    pub(crate) host_ns: u64,
    pub(crate) max_host_call_ns: u64,
    pub(crate) max_host_gap_ns: u64,
    pub(crate) host_stops: u64,
    pub(crate) slices: u64,
    pub(crate) arena_peak_usable: usize,
    pub(crate) arena_peak_committed: usize,
    pub(crate) host_peak: usize,
    pub(crate) stack_peak: usize,
    pub(crate) released_usable: usize,
    pub(crate) released_blocks: usize,
    pub(crate) released_by_claimant: bool,
    pub(crate) clock_deliveries: u64,
    pub(crate) tail_deliveries: u64,
    pub(crate) upkeep_interruptions: u64,
    pub(crate) crash_message: Option<String>,
}

/// Counters maintained by the preemption ticker and delivery paths (§4.8, §4.9).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct TickerSnapshot {
    pub(crate) attempts: u64,
    pub(crate) deliveries: u64,
    pub(crate) tail_deliveries: u64,
    pub(crate) refused_depth: u64,
    pub(crate) refused_fiber: u64,
    pub(crate) refused_outside_image: u64,
    pub(crate) refused_want_clear: u64,
    pub(crate) retries: u64,
    pub(crate) upkeep_interruptions: u64,
    pub(crate) apc_failures: u64,
}

struct TickerCounters {
    attempts: AtomicU64,
    deliveries: AtomicU64,
    tail_deliveries: AtomicU64,
    refused_depth: AtomicU64,
    refused_fiber: AtomicU64,
    refused_outside_image: AtomicU64,
    refused_want_clear: AtomicU64,
    retries: AtomicU64,
    upkeep_interruptions: AtomicU64,
    apc_failures: AtomicU64,
}

impl TickerCounters {
    const fn new() -> Self {
        Self {
            attempts: AtomicU64::new(0),
            deliveries: AtomicU64::new(0),
            tail_deliveries: AtomicU64::new(0),
            refused_depth: AtomicU64::new(0),
            refused_fiber: AtomicU64::new(0),
            refused_outside_image: AtomicU64::new(0),
            refused_want_clear: AtomicU64::new(0),
            retries: AtomicU64::new(0),
            upkeep_interruptions: AtomicU64::new(0),
            apc_failures: AtomicU64::new(0),
        }
    }

    fn snapshot(&self) -> TickerSnapshot {
        TickerSnapshot {
            attempts: self.attempts.load(Ordering::Relaxed),
            deliveries: self.deliveries.load(Ordering::Relaxed),
            tail_deliveries: self.tail_deliveries.load(Ordering::Relaxed),
            refused_depth: self.refused_depth.load(Ordering::Relaxed),
            refused_fiber: self.refused_fiber.load(Ordering::Relaxed),
            refused_outside_image: self.refused_outside_image.load(Ordering::Relaxed),
            refused_want_clear: self.refused_want_clear.load(Ordering::Relaxed),
            retries: self.retries.load(Ordering::Relaxed),
            upkeep_interruptions: self.upkeep_interruptions.load(Ordering::Relaxed),
            apc_failures: self.apc_failures.load(Ordering::Relaxed),
        }
    }
}

static TICKER_COUNTERS: TickerCounters = TickerCounters::new();

pub(crate) fn ticker_snapshot() -> TickerSnapshot {
    TICKER_COUNTERS.snapshot()
}

/// Emit a `preempt_ticker` observatory snapshot when recording is active and
/// any counter has changed since the previous emitted snapshot (§4.8).
pub(crate) fn emit_ticker_snapshot() {
    if !observe::on() {
        return;
    }
    static LAST_EMITTED: Mutex<TickerSnapshot> = Mutex::new(TickerSnapshot {
        attempts: 0,
        deliveries: 0,
        tail_deliveries: 0,
        refused_depth: 0,
        refused_fiber: 0,
        refused_outside_image: 0,
        refused_want_clear: 0,
        retries: 0,
        upkeep_interruptions: 0,
        apc_failures: 0,
    });
    let snap = ticker_snapshot();
    let changed = {
        let mut last = LAST_EMITTED.lock().unwrap_or_else(PoisonError::into_inner);
        if *last == snap {
            false
        } else {
            *last = snap;
            true
        }
    };
    if changed {
        observe::emit(observe::Record::PreemptTicker(observe::PreemptTicker {
            at: work::ticks(),
            attempts: snap.attempts,
            deliveries: snap.deliveries,
            refused_depth: snap.refused_depth,
            refused_fiber: snap.refused_fiber,
            refused_outside: snap.refused_outside_image,
            refused_want: snap.refused_want_clear,
            retries: snap.retries,
            upkeep: snap.upkeep_interruptions,
            apc_failures: snap.apc_failures,
        }));
    }
}

#[inline]
fn ticks_to_ns(ticks: u64) -> u64 {
    let freq = work::frequency().max(1);
    (u128::from(ticks) * 1_000_000_000 / u128::from(freq)) as u64
}

#[inline]
fn slice_reason_for_stop(cause: StopCause) -> observe::SliceEndReason {
    match cause {
        StopCause::Cancelled => observe::SliceEndReason::Cancelled,
        StopCause::TimedOut => observe::SliceEndReason::Timeout,
        StopCause::Evicted => observe::SliceEndReason::Evicted,
        StopCause::AppCrash => observe::SliceEndReason::Crashed,
        StopCause::OutOfMemory => observe::SliceEndReason::OutOfMemory,
    }
}

// ---------------------------------------------------------------------------
// Image executable sections & `.rocdata` ranges (lock-free, async-signal-safe)
// ---------------------------------------------------------------------------

const MAX_CODE_RANGES: usize = 16;

struct ImageSections {
    code: [(usize, usize); MAX_CODE_RANGES],
    code_count: usize,
    rocdata: Option<(usize, usize)>,
}

static IMAGE_SECTIONS: OnceLock<ImageSections> = OnceLock::new();
// Lock-free mirror of code ranges so APC / Tier 3 never touch `OnceLock`.
static CODE_RANGE_STARTS: [AtomicUsize; MAX_CODE_RANGES] =
    [const { AtomicUsize::new(0) }; MAX_CODE_RANGES];
static CODE_RANGE_ENDS: [AtomicUsize; MAX_CODE_RANGES] =
    [const { AtomicUsize::new(0) }; MAX_CODE_RANGES];
static CODE_RANGE_COUNT: AtomicUsize = AtomicUsize::new(0);

fn init_image_sections() -> &'static ImageSections {
    IMAGE_SECTIONS.get_or_init(|| {
        let mut sections = ImageSections {
            code: [(0, 0); MAX_CODE_RANGES],
            code_count: 0,
            rocdata: None,
        };
        let mut hmod: *mut c_void = null_mut();
        // SAFETY: Querying the module handle containing our own function pointer
        // with `UNCHANGED_REFCOUNT` does not increment module refcount.
        let ok = unsafe {
            GetModuleHandleExW(
                GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS
                    | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                (init_image_sections as *const ()).cast(),
                &mut hmod,
            )
        };
        if ok == 0 || hmod.is_null() {
            // SAFETY: Fallback to the main executable image.
            hmod = unsafe { GetModuleHandleW(null()) };
        }
        if !hmod.is_null() {
            // SAFETY: `hmod` is the base of a loaded PE image in this process.
            unsafe { parse_pe_sections(hmod as usize, &mut sections) };
        }
        for i in 0..sections.code_count {
            CODE_RANGE_STARTS[i].store(sections.code[i].0, Ordering::Relaxed);
            CODE_RANGE_ENDS[i].store(sections.code[i].1, Ordering::Relaxed);
        }
        CODE_RANGE_COUNT.store(sections.code_count, Ordering::Release);
        sections
    })
}

/// # Safety
/// `base` must point to the start of a mapped PE image in the current process.
unsafe fn parse_pe_sections(base: usize, out: &mut ImageSections) {
    // SAFETY: Caller guarantees `base` is a mapped PE header.
    unsafe {
        if *(base as *const u16) != 0x5A4D {
            return;
        }
        let e_lfanew = *((base + 0x3C) as *const u32) as usize;
        let nt = base + e_lfanew;
        if *(nt as *const u32) != 0x0000_4550 {
            return;
        }
        let num_sections = *((nt + 6) as *const u16) as usize;
        let opt_size = *((nt + 20) as *const u16) as usize;
        let first_section = nt + 24 + opt_size;
        const IMAGE_SCN_MEM_EXECUTE: u32 = 0x2000_0000;
        for i in 0..num_sections {
            let hdr = first_section + i * 40;
            let name = std::slice::from_raw_parts(hdr as *const u8, 8);
            let virtual_size = *((hdr + 8) as *const u32) as usize;
            let virtual_addr = *((hdr + 12) as *const u32) as usize;
            let raw_size = *((hdr + 16) as *const u32) as usize;
            let characteristics = *((hdr + 36) as *const u32);
            let size = if virtual_size != 0 {
                virtual_size
            } else {
                raw_size
            };
            if size == 0 {
                continue;
            }
            let start = base + virtual_addr;
            let end = start.saturating_add(size);
            if characteristics & IMAGE_SCN_MEM_EXECUTE != 0 && out.code_count < MAX_CODE_RANGES {
                out.code[out.code_count] = (start, end);
                out.code_count += 1;
            }
            if name == b".rocdata" {
                out.rocdata = Some((start, end));
            }
        }
    }
}

/// Lock-free, async-signal-safe check whether `ip` lies in an executable
/// section of this image (`.text`, `.roctext`, etc.; §4.3).
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64", test))]
#[inline]
pub(crate) fn ip_in_image(ip: usize) -> bool {
    let count = CODE_RANGE_COUNT.load(Ordering::Acquire);
    for i in 0..count {
        let start = CODE_RANGE_STARTS[i].load(Ordering::Relaxed);
        let end = CODE_RANGE_ENDS[i].load(Ordering::Relaxed);
        if ip >= start && ip < end {
            return true;
        }
    }
    false
}

/// Post-job PS-4 static-data guard (§4.5): in debug builds, scan `.rocdata` (if
/// present) for any pointer-aligned word pointing into the worker arena region.
pub(crate) fn scan_roc_static_data_for_arena_ptrs() {
    #[cfg(debug_assertions)]
    {
        let Some(region) = worker_region_if_init() else {
            return;
        };
        let sections = init_image_sections();
        if let Some((start, end)) = sections.rocdata {
            let len = end.saturating_sub(start);
            // SAFETY: `.rocdata` is a readable mapped section of our own image.
            if let Some((ptr, offset)) =
                unsafe { region.scan_range_for_pointers(start as *const u8, len) }
            {
                panic!(
                    "PS-4 violation: .rocdata+{offset:#x} contains worker arena pointer {ptr:p}"
                );
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Dynamic Win32 APIs + x64 CONTEXT / XState support
// ---------------------------------------------------------------------------

#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
type QueueUserApc2Fn = unsafe extern "system" fn(
    pfn_apc: unsafe extern "system" fn(usize),
    h_thread: HANDLE,
    dw_data: usize,
    flags: u32,
) -> i32;

#[cfg(target_arch = "x86_64")]
type InitializeContext2Fn = unsafe extern "system" fn(
    buffer: *mut c_void,
    context_flags: u32,
    context: *mut *mut c_void,
    context_length: *mut u32,
    xstate_compaction_mask: u64,
) -> i32;

#[cfg(target_arch = "x86_64")]
type InitializeContextFn = unsafe extern "system" fn(
    buffer: *mut c_void,
    context_flags: u32,
    context: *mut *mut c_void,
    context_length: *mut u32,
) -> i32;

#[cfg(target_arch = "x86_64")]
type CopyContextFn = unsafe extern "system" fn(
    destination: *mut c_void,
    context_flags: u32,
    source: *mut c_void,
) -> i32;

#[cfg(target_arch = "x86_64")]
type GetEnabledXStateFeaturesFn = unsafe extern "system" fn() -> u64;

#[cfg(target_arch = "x86_64")]
type SetXStateFeaturesMaskFn =
    unsafe extern "system" fn(context: *mut c_void, feature_mask: u64) -> i32;

#[cfg(target_arch = "x86_64")]
type GetThreadContextFn =
    unsafe extern "system" fn(h_thread: HANDLE, lp_context: *mut c_void) -> i32;
#[cfg(target_arch = "x86_64")]
type SetThreadContextFn =
    unsafe extern "system" fn(h_thread: HANDLE, lp_context: *const c_void) -> i32;
#[cfg(target_arch = "x86_64")]
type RtlRestoreContextFn =
    unsafe extern "system" fn(context_record: *const c_void, exception_record: *mut c_void) -> !;

#[cfg(target_arch = "x86_64")]
struct Win32PreemptApis {
    queue_user_apc2: Option<QueueUserApc2Fn>,
    initialize_context2: Option<InitializeContext2Fn>,
    initialize_context: Option<InitializeContextFn>,
    copy_context: Option<CopyContextFn>,
    get_enabled_xstate_features: Option<GetEnabledXStateFeaturesFn>,
    set_xstate_features_mask: Option<SetXStateFeaturesMaskFn>,
    get_thread_context: Option<GetThreadContextFn>,
    set_thread_context: Option<SetThreadContextFn>,
    rtl_restore_context: Option<RtlRestoreContextFn>,
}

#[cfg(target_arch = "x86_64")]
static WIN32_APIS: OnceLock<Win32PreemptApis> = OnceLock::new();

#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
fn load_proc(module: *mut c_void, name: &[u8]) -> Option<*const c_void> {
    if module.is_null() {
        return None;
    }
    debug_assert_eq!(name.last(), Some(&0));
    // SAFETY: `module` is a loaded system DLL and `name` is NUL-terminated ASCII.
    let f = unsafe { GetProcAddress(module, name.as_ptr()) }?;
    Some(f as *const c_void)
}

#[cfg(target_arch = "x86_64")]
fn win32_apis() -> &'static Win32PreemptApis {
    WIN32_APIS.get_or_init(|| {
        const KERNEL32: [u16; 13] = [
            b'k' as u16,
            b'e' as u16,
            b'r' as u16,
            b'n' as u16,
            b'e' as u16,
            b'l' as u16,
            b'3' as u16,
            b'2' as u16,
            b'.' as u16,
            b'd' as u16,
            b'l' as u16,
            b'l' as u16,
            0,
        ];
        const NTDLL: [u16; 10] = [
            b'n' as u16,
            b't' as u16,
            b'd' as u16,
            b'l' as u16,
            b'l' as u16,
            b'.' as u16,
            b'd' as u16,
            b'l' as u16,
            b'l' as u16,
            0,
        ];
        // SAFETY: `kernel32.dll` and `ntdll.dll` are always loaded in every Win32 process.
        let k32 = unsafe { GetModuleHandleW(KERNEL32.as_ptr()) };
        let ntdll = unsafe { GetModuleHandleW(NTDLL.as_ptr()) };
        // SAFETY: Function pointer transmutes match the documented Windows SDK signatures.
        unsafe {
            Win32PreemptApis {
                queue_user_apc2: load_proc(k32, b"QueueUserAPC2\0")
                    .map(|p| std::mem::transmute::<*const c_void, QueueUserApc2Fn>(p)),
                initialize_context2: load_proc(k32, b"InitializeContext2\0")
                    .map(|p| std::mem::transmute::<*const c_void, InitializeContext2Fn>(p)),
                initialize_context: load_proc(k32, b"InitializeContext\0")
                    .map(|p| std::mem::transmute::<*const c_void, InitializeContextFn>(p)),
                copy_context: load_proc(k32, b"CopyContext\0")
                    .map(|p| std::mem::transmute::<*const c_void, CopyContextFn>(p)),
                get_enabled_xstate_features: load_proc(k32, b"GetEnabledXStateFeatures\0")
                    .map(|p| std::mem::transmute::<*const c_void, GetEnabledXStateFeaturesFn>(p)),
                set_xstate_features_mask: load_proc(k32, b"SetXStateFeaturesMask\0")
                    .map(|p| std::mem::transmute::<*const c_void, SetXStateFeaturesMaskFn>(p)),
                get_thread_context: load_proc(k32, b"GetThreadContext\0")
                    .map(|p| std::mem::transmute::<*const c_void, GetThreadContextFn>(p)),
                set_thread_context: load_proc(k32, b"SetThreadContext\0")
                    .map(|p| std::mem::transmute::<*const c_void, SetThreadContextFn>(p)),
                rtl_restore_context: load_proc(ntdll, b"RtlRestoreContext\0")
                    .or_else(|| load_proc(k32, b"RtlRestoreContext\0"))
                    .map(|p| std::mem::transmute::<*const c_void, RtlRestoreContextFn>(p)),
            }
        }
    })
}

/// `APC_CALLBACK_DATA` passed to `QueueUserAPC2` callbacks when
/// `QUEUE_USER_APC_CALLBACK_DATA_CONTEXT` is set. The SDK declares it once for
/// every architecture (`processthreadsapi.h`); `windows-sys` does not have it.
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
#[repr(C)]
struct ApcCallbackData {
    parameter: usize,
    context_record: *mut c_void,
    reserved0: usize,
    reserved1: usize,
}

/// `QueueUserAPC2`, resolved at runtime because Windows 10 lacks it.
#[cfg(target_arch = "x86_64")]
fn queue_user_apc2() -> Option<QueueUserApc2Fn> {
    win32_apis().queue_user_apc2
}

/// `QueueUserAPC2`, resolved at runtime because Windows 10 lacks it. ARM64
/// needs nothing else from [`Win32PreemptApis`]: Tier 3 stays x64-only (W7).
#[cfg(target_arch = "aarch64")]
fn queue_user_apc2() -> Option<QueueUserApc2Fn> {
    static QUEUE_USER_APC2: OnceLock<Option<QueueUserApc2Fn>> = OnceLock::new();
    *QUEUE_USER_APC2.get_or_init(|| {
        // SAFETY: `kernel32.dll` is loaded in every Win32 process.
        let k32 = unsafe { GetModuleHandleW(windows_sys::core::w!("kernel32.dll")) };
        // SAFETY: The transmute matches the documented `QueueUserAPC2` signature.
        load_proc(k32, b"QueueUserAPC2\0")
            .map(|p| unsafe { std::mem::transmute::<*const c_void, QueueUserApc2Fn>(p) })
    })
}

/// The interrupted program counter in the `CONTEXT` a context-carrying
/// special user APC receives.
///
/// # Safety
/// `context` points to a valid `CONTEXT` for this architecture.
#[cfg(target_arch = "x86_64")]
#[inline]
unsafe fn context_pc(context: *const c_void) -> usize {
    // SAFETY: Caller guarantees a valid x64 `CONTEXT`.
    unsafe { (*context.cast::<X64Context>()).rip as usize }
}

/// The interrupted program counter in the `CONTEXT` a context-carrying
/// special user APC receives. The layout is `windows-sys`'s, checked below
/// against `winnt.h`.
///
/// # Safety
/// `context` points to a valid ARM64 `CONTEXT`.
#[cfg(target_arch = "aarch64")]
#[inline]
unsafe fn context_pc(context: *const c_void) -> usize {
    use windows_sys::Win32::System::Diagnostics::Debug::CONTEXT;
    // SAFETY: Caller guarantees a valid ARM64 `CONTEXT`.
    unsafe { (*context.cast::<CONTEXT>()).Pc as usize }
}

// `winnt.h` (SDK 10.0.26100.0): the ARM64 `CONTEXT` is 0x390 bytes, `Pc` at
// 0x108 after `ContextFlags`, `Cpsr`, `X0`-`X28`, `Fp`, `Lr` and `Sp`.
#[cfg(target_arch = "aarch64")]
const _: () = {
    use std::mem::{offset_of, size_of};
    use windows_sys::Win32::System::Diagnostics::Debug::CONTEXT;
    assert!(size_of::<CONTEXT>() == 0x390);
    assert!(offset_of!(CONTEXT, Pc) == 0x108);
};

#[cfg(target_arch = "x86_64")]
const CONTEXT_AMD64: u32 = 0x0010_0000;
#[cfg(target_arch = "x86_64")]
const CONTEXT_CONTROL: u32 = CONTEXT_AMD64 | 0x0000_0001;
#[cfg(target_arch = "x86_64")]
const CONTEXT_INTEGER: u32 = CONTEXT_AMD64 | 0x0000_0002;
#[cfg(target_arch = "x86_64")]
const CONTEXT_FLOATING_POINT: u32 = CONTEXT_AMD64 | 0x0000_0008;
#[cfg(target_arch = "x86_64")]
const CONTEXT_FULL: u32 = CONTEXT_CONTROL | CONTEXT_INTEGER | CONTEXT_FLOATING_POINT;
#[cfg(target_arch = "x86_64")]
const CONTEXT_XSTATE: u32 = CONTEXT_AMD64 | 0x0000_0040;
#[cfg(target_arch = "x86_64")]
const CONTEXT_FULL_XSTATE: u32 = CONTEXT_FULL | CONTEXT_XSTATE;
/// X87 (0x1) | SSE (0x2) | AVX (0x4) | AVX-512 (0xE0).
#[cfg(target_arch = "x86_64")]
const XSTATE_MASK_VECTORS: u64 = 0x0000_0000_0000_00E7;

/// Windows x64 `CONTEXT` structure (exact WinNT.h layout, 1232 bytes, 16-byte aligned).
#[cfg(target_arch = "x86_64")]
#[repr(C, align(16))]
#[derive(Clone, Copy)]
struct X64Context {
    p1_home: u64,
    p2_home: u64,
    p3_home: u64,
    p4_home: u64,
    p5_home: u64,
    p6_home: u64,
    context_flags: u32,
    mx_csr: u32,
    seg_cs: u16,
    seg_ds: u16,
    seg_es: u16,
    seg_fs: u16,
    seg_gs: u16,
    seg_ss: u16,
    e_flags: u32,
    dr0: u64,
    dr1: u64,
    dr2: u64,
    dr3: u64,
    dr6: u64,
    dr7: u64,
    rax: u64,
    rcx: u64,
    rdx: u64,
    rbx: u64,
    rsp: u64,
    rbp: u64,
    rsi: u64,
    rdi: u64,
    r8: u64,
    r9: u64,
    r10: u64,
    r11: u64,
    r12: u64,
    r13: u64,
    r14: u64,
    r15: u64,
    rip: u64,
    flt_save: [u8; 512],
    vector_register: [[u64; 2]; 26],
    vector_control: u64,
    debug_control: u64,
    last_branch_to_rip: u64,
    last_branch_from_rip: u64,
    last_exception_to_rip: u64,
    last_exception_from_rip: u64,
}

#[cfg(target_arch = "x86_64")]
const _: () = {
    assert!(size_of::<X64Context>() == 0x4D0);
    assert!(offset_of!(X64Context, context_flags) == 0x30);
    assert!(offset_of!(X64Context, rsp) == 0x98);
    assert!(offset_of!(X64Context, rip) == 0xF8);
};

#[cfg(target_arch = "x86_64")]
#[repr(C, align(64))]
#[derive(Clone, Copy)]
struct Aligned64([u8; 64]);

/// 64-byte-aligned extended-state save area for Tier 3 suspend-redirect (§4.3).
/// Lives in each job's `Run` part (or ticker scratch buffer).
pub(crate) struct XStateSave {
    #[cfg(target_arch = "x86_64")]
    buf: Vec<Aligned64>,
    #[cfg(target_arch = "x86_64")]
    ctx_ptr: *mut c_void,
    #[cfg(target_arch = "x86_64")]
    flags: u32,
    #[cfg(target_arch = "x86_64")]
    xstate_mask: u64,
}

// SAFETY: `XStateSave` owns its backing `buf`; `ctx_ptr` points inside `buf`,
// which is never reallocated after initialization.
unsafe impl Send for XStateSave {}

impl XStateSave {
    #[cfg(target_arch = "x86_64")]
    pub(crate) fn new() -> Self {
        let apis = win32_apis();
        let xstate_mask = apis.get_enabled_xstate_features.map_or(0, |f| {
            // SAFETY: `GetEnabledXStateFeatures` has no preconditions.
            unsafe { f() }
        }) & XSTATE_MASK_VECTORS;
        let flags = if xstate_mask != 0
            && (apis.initialize_context2.is_some() || apis.initialize_context.is_some())
        {
            CONTEXT_FULL_XSTATE
        } else {
            CONTEXT_FULL
        };
        let mut len: u32 = 0;
        let mut dummy: *mut c_void = null_mut();
        if flags == CONTEXT_FULL_XSTATE {
            if let Some(init2) = apis.initialize_context2 {
                // SAFETY: Querying required buffer length with null buffer.
                unsafe { init2(null_mut(), flags, &mut dummy, &mut len, xstate_mask) };
            } else if let Some(init) = apis.initialize_context {
                // SAFETY: Querying required buffer length with null buffer.
                unsafe { init(null_mut(), flags, &mut dummy, &mut len) };
            }
        }
        let byte_len = (len as usize).max(size_of::<X64Context>() + 64);
        let chunks = byte_len.div_ceil(64);
        let buf = vec![Aligned64([0u8; 64]); chunks];
        let mut save = Self {
            buf,
            ctx_ptr: null_mut(),
            flags,
            xstate_mask,
        };
        save.reinit();
        save
    }

    #[cfg(not(target_arch = "x86_64"))]
    pub(crate) fn new() -> Self {
        Self {}
    }

    #[cfg(target_arch = "x86_64")]
    fn reinit(&mut self) {
        let apis = win32_apis();
        let mut len = (self.buf.len() * 64) as u32;
        let mut ctx_ptr: *mut c_void = null_mut();
        let ok = if self.flags == CONTEXT_FULL_XSTATE {
            if let Some(init2) = apis.initialize_context2 {
                // SAFETY: `self.buf` is 64-byte aligned and sized for `len` bytes.
                unsafe {
                    init2(
                        self.buf.as_mut_ptr().cast(),
                        self.flags,
                        &mut ctx_ptr,
                        &mut len,
                        self.xstate_mask,
                    ) != 0
                }
            } else if let Some(init) = apis.initialize_context {
                // SAFETY: `self.buf` is 64-byte aligned and sized for `len` bytes.
                unsafe {
                    init(
                        self.buf.as_mut_ptr().cast(),
                        self.flags,
                        &mut ctx_ptr,
                        &mut len,
                    ) != 0
                }
            } else {
                false
            }
        } else {
            false
        };
        if ok && !ctx_ptr.is_null() {
            if let Some(set_mask) = apis.set_xstate_features_mask {
                // SAFETY: `ctx_ptr` was just initialized by `InitializeContext(2)`.
                unsafe {
                    let _ = set_mask(ctx_ptr, self.xstate_mask);
                }
            }
            self.ctx_ptr = ctx_ptr;
        } else {
            // Fallback to plain CONTEXT_FULL in the aligned buffer.
            let ptr = self.buf.as_mut_ptr().cast::<X64Context>();
            // SAFETY: `buf` is at least `size_of::<X64Context>()` bytes and 64-byte aligned.
            unsafe {
                ptr.write_bytes(0, 1);
                (*ptr).context_flags = CONTEXT_FULL;
            }
            self.flags = CONTEXT_FULL;
            self.ctx_ptr = ptr.cast();
        }
    }

    #[cfg(target_arch = "x86_64")]
    fn copy_from(&mut self, src: &Self) -> bool {
        self.reinit();
        let apis = win32_apis();
        if self.flags == CONTEXT_FULL_XSTATE
            && src.flags == CONTEXT_FULL_XSTATE
            && let Some(copy_ctx) = apis.copy_context
        {
            // SAFETY: Both `self.ctx_ptr` and `src.ctx_ptr` were initialized with
            // `InitializeContext(2)` for `CONTEXT_FULL_XSTATE`.
            return unsafe { copy_ctx(self.ctx_ptr, CONTEXT_FULL_XSTATE, src.ctx_ptr) != 0 };
        }
        // Fallback plain context copy.
        // SAFETY: Both pointers address valid `X64Context` structs.
        unsafe {
            std::ptr::copy_nonoverlapping(
                src.ctx_ptr.cast::<X64Context>(),
                self.ctx_ptr.cast::<X64Context>(),
                1,
            );
        }
        true
    }
}

// ---------------------------------------------------------------------------
// Architecture-specific TEB / Fiber / Stack helpers
// ---------------------------------------------------------------------------

/// Current thread's linear TEB address (`gs:[0x30]` on x64).
#[inline]
#[cfg(target_arch = "x86_64")]
fn current_teb() -> *mut c_void {
    let teb: *mut c_void;
    // SAFETY: `gs:[0x30]` is `NtCurrentTeb()` (`TEB.Self`) on Windows x64.
    unsafe {
        core::arch::asm!("mov {}, gs:[0x30]", out(reg) teb, options(nostack, pure, readonly));
    }
    teb
}

/// Current thread's TEB address (`x18` on ARM64: `NtCurrentTeb()` is
/// `__getReg(18)` in `winnt.h`). Rust reserves `x18` on Windows, so it is
/// only ever read here.
#[inline]
#[cfg(target_arch = "aarch64")]
fn current_teb() -> *mut c_void {
    let teb: *mut c_void;
    // SAFETY: `x18` holds the current thread's TEB on Windows ARM64.
    unsafe {
        core::arch::asm!("mov {}, x18", out(reg) teb, options(nomem, nostack, pure));
    }
    teb
}

#[inline]
#[cfg(not(any(target_arch = "x86_64", target_arch = "aarch64")))]
fn current_teb() -> *mut c_void {
    null_mut()
}

// The TEB starts with `NT_TIB` on x64 and ARM64 alike (`winnt.h`, SDK
// 10.0.26100.0): pointer-sized fields, so `StackBase` 0x08, `StackLimit`
// 0x10 and `FiberData` 0x20, the offsets the x64 helpers above and below
// read through `gs`. `GetCurrentFiber()` on ARM64 reads
// `FIELD_OFFSET(NT_TIB, FiberData)` from `x18`. Checked against
// `windows-sys`'s `NT_TIB`, which the ARM64 helpers read directly.
#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
const _: () = {
    use std::mem::offset_of;
    use windows_sys::Win32::System::Kernel::NT_TIB;
    assert!(offset_of!(NT_TIB, StackBase) == 0x08);
    assert!(offset_of!(NT_TIB, StackLimit) == 0x10);
    assert!(offset_of!(NT_TIB, Anonymous) == 0x20);
};

/// The current thread's `NT_TIB`, at the start of its TEB.
#[inline]
#[cfg(target_arch = "aarch64")]
fn current_tib() -> *const windows_sys::Win32::System::Kernel::NT_TIB {
    current_teb().cast()
}

/// Current fiber pointer (`GetCurrentFiber()`, `NT_TIB.FiberData` on ARM64).
#[inline]
#[cfg(target_arch = "aarch64")]
fn current_fiber() -> *mut c_void {
    // SAFETY: The TEB is live for the current thread; `FiberData` is
    // pointer-sized and written only by this thread's fiber switches.
    unsafe { std::ptr::addr_of!((*current_tib()).Anonymous.FiberData).read_volatile() }
}

/// Current fiber's committed stack size (`StackBase - StackLimit`) on ARM64.
#[inline]
#[cfg(target_arch = "aarch64")]
pub(crate) fn current_committed_stack_bytes() -> usize {
    let tib = current_tib();
    // SAFETY: The TEB is live for the current thread.
    let (base, limit) = unsafe {
        (
            std::ptr::addr_of!((*tib).StackBase).read_volatile() as usize,
            std::ptr::addr_of!((*tib).StackLimit).read_volatile() as usize,
        )
    };
    base.saturating_sub(limit)
}

/// Current fiber pointer (`GetCurrentFiber()`, `gs:[0x20]` on x64).
#[inline]
#[cfg(target_arch = "x86_64")]
fn current_fiber() -> *mut c_void {
    let fiber: *mut c_void;
    // SAFETY: `gs:[0x20]` is `NT_TIB.FiberData` (`GetCurrentFiber()`) on Windows x64.
    unsafe {
        core::arch::asm!("mov {}, gs:[0x20]", out(reg) fiber, options(nostack, pure, readonly));
    }
    fiber
}

/// Read another (suspended) thread's current fiber from its TEB (`teb + 0x20` on x64).
#[inline]
#[cfg(target_arch = "x86_64")]
unsafe fn teb_fiber_data(teb: *mut c_void) -> *mut c_void {
    if teb.is_null() {
        return null_mut();
    }
    // SAFETY: Caller guarantees `teb` is a live suspended thread's TEB on Windows x64.
    unsafe { *(teb.byte_add(0x20).cast::<*mut c_void>()) }
}

/// Current fiber's committed stack size (`StackBase - StackLimit`, `gs:[0x08] - gs:[0x10]` on x64).
#[inline]
#[cfg(target_arch = "x86_64")]
pub(crate) fn current_committed_stack_bytes() -> usize {
    let base: usize;
    let limit: usize;
    // SAFETY: `gs:[0x08]` is `NT_TIB.StackBase` and `gs:[0x10]` is `NT_TIB.StackLimit`.
    unsafe {
        core::arch::asm!("mov {}, gs:[0x08]", out(reg) base, options(nostack, pure, readonly));
        core::arch::asm!("mov {}, gs:[0x10]", out(reg) limit, options(nostack, pure, readonly));
    }
    base.saturating_sub(limit)
}

#[inline]
#[cfg(not(any(target_arch = "x86_64", target_arch = "aarch64")))]
pub(crate) fn current_committed_stack_bytes() -> usize {
    0
}

// ---------------------------------------------------------------------------
// Per-thread static control block table (§4.3) — never freed, all atomic
// ---------------------------------------------------------------------------

#[repr(align(64))]
struct ThreadControl {
    /// 0 ONLY while this thread's current fiber is a job fiber executing Roc code;
    /// >= 1 in host calls, scheduler fiber, or when parked/idle.
    depth: AtomicU32,
    /// Active job's Win32 fiber; null while scheduler fiber runs.
    job_fiber: AtomicPtr<c_void>,
    /// This thread's scheduler fiber (for lock-free APC/trampoline switch).
    scheduler_fiber: AtomicPtr<c_void>,
    /// Someone left a reason for this thread's scheduler fiber to run.
    want: AtomicBool,
    /// A preemption delivery attempt (APC queued or Tier 3 redirect) is in flight.
    in_flight: AtomicBool,
    /// Points to the current job's `XStateSave` for Tier 3 capture.
    save: AtomicPtr<XStateSave>,
    /// `STATE_FREE`, `STATE_LIVE`, or `STATE_EXITING`.
    state: AtomicU8,
    /// True while the ticker is using this slot's thread handle.
    ticker_busy: AtomicBool,
    /// Win32 auto-reset Event handle for waking an idle scheduler fiber.
    wake: AtomicPtr<c_void>,
    /// Duplicated real thread handle with suspend/context/query rights.
    thread_handle: AtomicPtr<c_void>,
    /// Thread's TEB address (`NtCurrentTeb()`).
    teb: AtomicPtr<c_void>,
    /// Interrupted IP stashed by APC / Tier 3.
    sampled_ip: AtomicUsize,
    /// Timestamp (`work::ticks()`) stashed by APC / Tier 3.
    sampled_time: AtomicU64,
    /// Set by APC / Tier 3 when the current switch came from the clock path.
    last_switch_from_clock: AtomicBool,
    /// Forced tier override for this slot (`0` = use global `active_tier()`, `1` = Tier 1, `3` = Tier 3, `255` = Spec).
    tier_override: AtomicU8,
    /// Whether this slot belongs to a spec-mode pool (no async ticker delivery).
    spec_mode: AtomicBool,
    /// Whether this slot is currently parked on `wake` (sleeping idle).
    sleeping: AtomicBool,
}

impl ThreadControl {
    const fn new() -> Self {
        Self {
            depth: AtomicU32::new(1),
            job_fiber: AtomicPtr::new(null_mut()),
            scheduler_fiber: AtomicPtr::new(null_mut()),
            want: AtomicBool::new(false),
            in_flight: AtomicBool::new(false),
            save: AtomicPtr::new(null_mut()),
            state: AtomicU8::new(STATE_FREE),
            ticker_busy: AtomicBool::new(false),
            wake: AtomicPtr::new(null_mut()),
            thread_handle: AtomicPtr::new(null_mut()),
            teb: AtomicPtr::new(null_mut()),
            sampled_ip: AtomicUsize::new(0),
            sampled_time: AtomicU64::new(0),
            last_switch_from_clock: AtomicBool::new(false),
            tier_override: AtomicU8::new(0),
            spec_mode: AtomicBool::new(false),
            sleeping: AtomicBool::new(false),
        }
    }
}

static CONTROL_BLOCKS: [ThreadControl; CONTROL_SLOT_CAPACITY] =
    [const { ThreadControl::new() }; CONTROL_SLOT_CAPACITY];

fn duplicate_current_thread_handle() -> HANDLE {
    let mut out: HANDLE = null_mut();
    let access =
        THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_SET_CONTEXT | THREAD_QUERY_INFORMATION;
    // SAFETY: Duplicating `GetCurrentThread()` within `GetCurrentProcess()` produces
    // a real thread handle valid from any thread until `CloseHandle`.
    let ok = unsafe {
        DuplicateHandle(
            GetCurrentProcess(),
            GetCurrentThread(),
            GetCurrentProcess(),
            &mut out,
            access,
            0,
            0,
        )
    };
    if ok != 0 {
        out
    } else {
        // Fallback with DUPLICATE_SAME_ACCESS if narrow access mask failed.
        // SAFETY: Same as above.
        let ok2 = unsafe {
            DuplicateHandle(
                GetCurrentProcess(),
                GetCurrentThread(),
                GetCurrentProcess(),
                &mut out,
                0,
                0,
                DUPLICATE_SAME_ACCESS,
            )
        };
        if ok2 != 0 { out } else { null_mut() }
    }
}

fn acquire_control_slot(
    scheduler_fiber: *mut c_void,
    spec_mode: bool,
    forced_tier: Option<PreemptTier>,
) -> Option<usize> {
    init_image_sections();
    for attempt in 0..200 {
        for (idx, ctrl) in CONTROL_BLOCKS.iter().enumerate() {
            if ctrl
                .state
                .compare_exchange(
                    STATE_FREE,
                    STATE_EXITING,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                )
                .is_ok()
            {
                // SAFETY: Auto-reset unnamed event for waking idle scheduler fiber.
                let wake = unsafe { CreateEventW(null(), 0, 0, null()) };
                let thread_handle = duplicate_current_thread_handle();
                if wake.is_null() || thread_handle.is_null() {
                    if !wake.is_null() {
                        // SAFETY: Newly created handle not yet published.
                        unsafe { CloseHandle(wake) };
                    }
                    if !thread_handle.is_null() {
                        // SAFETY: Newly duplicated handle not yet published.
                        unsafe { CloseHandle(thread_handle) };
                    }
                    ctrl.state.store(STATE_FREE, Ordering::Release);
                    return None;
                }
                let tier_code = match forced_tier {
                    None => 0,
                    Some(PreemptTier::Tier1ApcContext) => 1,
                    Some(PreemptTier::Tier3SuspendRedirect) => 3,
                    Some(PreemptTier::SpecCooperative) => 255,
                };
                ctrl.depth.store(1, Ordering::Relaxed);
                ctrl.job_fiber.store(null_mut(), Ordering::Relaxed);
                ctrl.scheduler_fiber
                    .store(scheduler_fiber, Ordering::Relaxed);
                ctrl.want.store(false, Ordering::Relaxed);
                ctrl.in_flight.store(false, Ordering::Relaxed);
                ctrl.save.store(null_mut(), Ordering::Relaxed);
                ctrl.wake.store(wake, Ordering::Relaxed);
                ctrl.thread_handle.store(thread_handle, Ordering::Relaxed);
                ctrl.teb.store(current_teb(), Ordering::Relaxed);
                ctrl.sampled_ip.store(0, Ordering::Relaxed);
                ctrl.sampled_time.store(0, Ordering::Relaxed);
                ctrl.last_switch_from_clock.store(false, Ordering::Relaxed);
                ctrl.tier_override.store(tier_code, Ordering::Relaxed);
                ctrl.spec_mode.store(spec_mode, Ordering::Relaxed);
                ctrl.sleeping.store(false, Ordering::Relaxed);
                // Publish slot as LIVE last.
                ctrl.state.store(STATE_LIVE, Ordering::Release);
                return Some(idx);
            }
        }
        if attempt < 10 {
            std::thread::yield_now();
        } else {
            std::thread::sleep(Duration::from_millis(5));
        }
    }
    None
}

fn release_control_slot(slot: usize) {
    let ctrl = &CONTROL_BLOCKS[slot];
    // Handshake with ticker (§4.3): set EXITING first, then wait until ticker_busy clears.
    ctrl.want.store(false, Ordering::SeqCst);
    ctrl.job_fiber.store(null_mut(), Ordering::SeqCst);
    ctrl.state.store(STATE_EXITING, Ordering::SeqCst);
    while ctrl.ticker_busy.load(Ordering::Acquire) {
        std::thread::yield_now();
    }
    let handle = ctrl.thread_handle.swap(null_mut(), Ordering::AcqRel);
    let wake = ctrl.wake.swap(null_mut(), Ordering::AcqRel);
    ctrl.scheduler_fiber.store(null_mut(), Ordering::Release);
    ctrl.save.store(null_mut(), Ordering::Release);
    ctrl.teb.store(null_mut(), Ordering::Release);
    ctrl.in_flight.store(false, Ordering::Release);
    if !handle.is_null() {
        // SAFETY: Ticker is done with `handle` after the `state`/`ticker_busy` handshake.
        unsafe { CloseHandle(handle) };
    }
    if !wake.is_null() {
        // SAFETY: Slot is EXITING and no longer visible to any waiter.
        unsafe { CloseHandle(wake) };
    }
    ctrl.state.store(STATE_FREE, Ordering::Release);
}

fn wake_slot(slot: usize) {
    let ctrl = &CONTROL_BLOCKS[slot];
    let wake = ctrl.wake.load(Ordering::Acquire);
    if !wake.is_null() && ctrl.state.load(Ordering::Acquire) == STATE_LIVE {
        // SAFETY: `wake` is a valid event handle while slot is LIVE.
        unsafe { SetEvent(wake) };
    }
}

// ---------------------------------------------------------------------------
// Shared worker arena region
// ---------------------------------------------------------------------------

static DEFAULT_REGION: OnceLock<Arc<Region>> = OnceLock::new();

/// Obtain (initializing lazily on first use) the shared worker arena [`Region`].
pub(crate) fn worker_region() -> Result<&'static Arc<Region>, ArenaError> {
    if let Some(region) = DEFAULT_REGION.get() {
        return Ok(region);
    }
    let created = Region::new_default()?;
    let _ = DEFAULT_REGION.set(created);
    Ok(DEFAULT_REGION.get().expect("region initialized"))
}

/// Fast-path lookup of the worker arena region if it has been initialized.
#[cfg(debug_assertions)]
#[inline]
pub(crate) fn worker_region_if_init() -> Option<&'static Arc<Region>> {
    DEFAULT_REGION.get()
}

/// O(1) check whether `ptr` belongs to the worker arena region (or the active
/// job's custom test region).
#[cfg(test)]
#[inline]
pub(crate) fn region_contains(ptr: *const u8) -> bool {
    if let Some(region) = DEFAULT_REGION.get()
        && region.contains(ptr)
    {
        return true;
    }
    ACTIVE_JOB.with(|cell| {
        let p = cell.get();
        if p.is_null() {
            false
        } else {
            // SAFETY: `p` points to the active job's `ActiveJobContext` on this thread.
            unsafe { (*p).arena.region().contains(ptr) }
        }
    })
}

// ---------------------------------------------------------------------------
// Tier 1 APC routine & Tier 3 trampoline + startup self-test (§4.3)
// ---------------------------------------------------------------------------

#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
unsafe extern "system" fn tier1_apc_routine(data_ptr: usize) {
    if data_ptr == 0 {
        return;
    }
    // SAFETY: Windows passes a valid `APC_CALLBACK_DATA` pointer when
    // `QUEUE_USER_APC_CALLBACK_DATA_CONTEXT` is set.
    let data = unsafe { &*(data_ptr as *const ApcCallbackData) };
    let slot = data.parameter;
    if slot >= CONTROL_SLOT_CAPACITY {
        return;
    }
    let ctrl = &CONTROL_BLOCKS[slot];
    if !ctrl.want.load(Ordering::SeqCst) {
        TICKER_COUNTERS
            .refused_want_clear
            .fetch_add(1, Ordering::Relaxed);
        ctrl.in_flight.store(false, Ordering::Release);
        return;
    }
    if ctrl.depth.load(Ordering::SeqCst) != 0 {
        TICKER_COUNTERS
            .refused_depth
            .fetch_add(1, Ordering::Relaxed);
        ctrl.in_flight.store(false, Ordering::Release);
        return;
    }
    let job_fiber = ctrl.job_fiber.load(Ordering::Acquire);
    if job_fiber.is_null() || current_fiber() != job_fiber {
        TICKER_COUNTERS
            .refused_fiber
            .fetch_add(1, Ordering::Relaxed);
        ctrl.in_flight.store(false, Ordering::Release);
        return;
    }
    if data.context_record.is_null() {
        TICKER_COUNTERS
            .refused_outside_image
            .fetch_add(1, Ordering::Relaxed);
        ctrl.in_flight.store(false, Ordering::Release);
        return;
    }
    // SAFETY: `data.context_record` points to a valid `CONTEXT` for this target.
    let rip = unsafe { context_pc(data.context_record) };
    if !ip_in_image(rip) {
        TICKER_COUNTERS
            .refused_outside_image
            .fetch_add(1, Ordering::Relaxed);
        ctrl.in_flight.store(false, Ordering::Release);
        return;
    }

    // All four safe-point conditions hold!
    ctrl.depth.store(1, Ordering::SeqCst);
    ctrl.sampled_ip.store(rip, Ordering::Relaxed);
    ctrl.sampled_time.store(work::ticks(), Ordering::Relaxed);
    ctrl.last_switch_from_clock.store(true, Ordering::Release);
    TICKER_COUNTERS.deliveries.fetch_add(1, Ordering::Relaxed);

    let sched = ctrl.scheduler_fiber.load(Ordering::Acquire);
    // SAFETY: `sched` is this thread's live scheduler fiber. The scheduler clears
    // `in_flight` and `want` once it regains control.
    unsafe { SwitchToFiber(sched) };

    // Resumed by scheduler: lower depth with the `want` re-check before returning
    // to the kernel, which restores the full interrupted context (including YMM
    // on x64 and the NEON registers on ARM64).
    enter_roc_for_slot(slot, ACTIVE_JOB.get());
}

/// Tier 3 trampoline entered when the ticker redirected `Rip`/`Rsp` on a suspended
/// worker thread (§4.3).
///
/// Copies `*T.save` into a stack-local buffer (no heap allocation, no `Drop`)
/// BEFORE yielding and lowering depth, so a subsequent Tier 3 preemption in the
/// tiny window between `enter_roc()` and `RtlRestoreContext` cannot overwrite
/// the context we are about to restore.
#[cfg(target_arch = "x86_64")]
#[unsafe(no_mangle)]
extern "C" fn roc_preempt_tier3_trampoline() -> ! {
    let slot = current_slot();
    debug_assert!(slot < CONTROL_SLOT_CAPACITY);
    let ctrl = &CONTROL_BLOCKS[slot];
    ctrl.depth.store(1, Ordering::SeqCst);

    // Copy the captured XState context onto the fiber stack before yielding
    // (stack-local `[Aligned64; 64]` = 4 KiB, plain Copy bytes, zero Drop!).
    let mut local_buf = [Aligned64([0u8; 64]); 64];
    let mut local_ctx: *mut c_void = null_mut();
    let apis = win32_apis();
    let save_ptr = ctrl.save.load(Ordering::Acquire);
    if !save_ptr.is_null() {
        // SAFETY: `save_ptr` points to this job's `XStateSave`, populated by the
        // ticker before redirecting us here.
        let save = unsafe { &*save_ptr };
        let mut len = (local_buf.len() * 64) as u32;
        let initialized = if save.flags == CONTEXT_FULL_XSTATE {
            let ok = if let Some(init2) = apis.initialize_context2 {
                // SAFETY: `local_buf` is 64-byte aligned, 4096 bytes.
                unsafe {
                    init2(
                        local_buf.as_mut_ptr().cast(),
                        save.flags,
                        &mut local_ctx,
                        &mut len,
                        save.xstate_mask,
                    ) != 0
                }
            } else if let Some(init) = apis.initialize_context {
                // SAFETY: `local_buf` is 64-byte aligned, 4096 bytes.
                unsafe {
                    init(
                        local_buf.as_mut_ptr().cast(),
                        save.flags,
                        &mut local_ctx,
                        &mut len,
                    ) != 0
                }
            } else {
                false
            };
            if ok && !local_ctx.is_null() {
                if let Some(set_mask) = apis.set_xstate_features_mask {
                    // SAFETY: `local_ctx` was initialized above.
                    unsafe {
                        let _ = set_mask(local_ctx, save.xstate_mask);
                    }
                }
                if let Some(copy_ctx) = apis.copy_context {
                    // SAFETY: Both contexts are initialized for `CONTEXT_FULL_XSTATE`.
                    unsafe { copy_ctx(local_ctx, CONTEXT_FULL_XSTATE, save.ctx_ptr) != 0 }
                } else {
                    false
                }
            } else {
                false
            }
        } else {
            false
        };
        if !initialized {
            let dst = local_buf.as_mut_ptr().cast::<X64Context>();
            // SAFETY: Fallback plain `X64Context` copy into 64-byte aligned buffer.
            unsafe {
                std::ptr::copy_nonoverlapping(save.ctx_ptr.cast::<X64Context>(), dst, 1);
            }
            local_ctx = dst.cast();
        }
    }

    let sched = ctrl.scheduler_fiber.load(Ordering::Acquire);
    // SAFETY: Switch to scheduler fiber (clears `in_flight` and `want`; if
    // abandoned, never returns and nothing on this stack needs Drop).
    unsafe { SwitchToFiber(sched) };

    // Resumed: lower depth with the `want` re-check.
    enter_roc_for_slot(slot, ACTIVE_JOB.get());

    let restore = apis
        .rtl_restore_context
        .expect("RtlRestoreContext must be available for Tier 3");
    // SAFETY: `local_ctx` holds the full interrupted context (with XState YMM).
    unsafe { restore(local_ctx, null_mut()) }
}

/// Startup self-test selecting the highest working preemption tier (§4.3).
static ACTIVE_TIER: OnceLock<PreemptTier> = OnceLock::new();

pub(crate) fn active_tier() -> PreemptTier {
    *ACTIVE_TIER.get_or_init(run_startup_self_test)
}

#[cfg(target_arch = "x86_64")]
fn run_startup_self_test() -> PreemptTier {
    init_image_sections();
    let apis = win32_apis();
    if let Some(queue_apc2) = apis.queue_user_apc2
        && probe_tier1_apc(queue_apc2)
    {
        return PreemptTier::Tier1ApcContext;
    }
    if apis.get_thread_context.is_some()
        && apis.set_thread_context.is_some()
        && apis.rtl_restore_context.is_some()
    {
        return PreemptTier::Tier3SuspendRedirect;
    }
    PreemptTier::SpecCooperative
}

/// ARM64 has Tier 1 only (W7); Tier 3 is not ported. Tier 1 is probed only
/// when [`ARM64_PREEMPT_ENV`] opts in, until it has run on real ARM64.
#[cfg(target_arch = "aarch64")]
fn run_startup_self_test() -> PreemptTier {
    init_image_sections();
    if arm64_clock_preemption(std::env::var_os(ARM64_PREEMPT_ENV).as_deref())
        && let Some(queue_apc2) = queue_user_apc2()
        && probe_tier1_apc(queue_apc2)
    {
        return PreemptTier::Tier1ApcContext;
    }
    PreemptTier::SpecCooperative
}

#[cfg(not(any(target_arch = "x86_64", target_arch = "aarch64")))]
fn run_startup_self_test() -> PreemptTier {
    init_image_sections();
    PreemptTier::SpecCooperative
}

/// Whether ARM64 tries clock preemption, given [`ARM64_PREEMPT_ENV`]'s value:
/// `1` turns it on and `0` off; anything else, or unset, keeps the default.
#[cfg(any(target_arch = "aarch64", test))]
fn arm64_clock_preemption(setting: Option<&std::ffi::OsStr>) -> bool {
    match setting.and_then(std::ffi::OsStr::to_str) {
        Some("1") => true,
        Some("0") => false,
        _ => ARM64_CLOCK_PREEMPTION_DEFAULT,
    }
}

#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
fn probe_tier1_apc(queue_apc2: QueueUserApc2Fn) -> bool {
    static PROBE_OK: AtomicBool = AtomicBool::new(false);
    static PROBE_DONE: AtomicBool = AtomicBool::new(false);

    unsafe extern "system" fn probe_apc(data_ptr: usize) {
        if data_ptr != 0 {
            // SAFETY: Windows passes `APC_CALLBACK_DATA` when context flag is set.
            let data = unsafe { &*(data_ptr as *const ApcCallbackData) };
            if data.parameter == 0x5052_4F42 && !data.context_record.is_null() {
                // SAFETY: `context_record` points to a valid `CONTEXT` for this target.
                let rip = unsafe { context_pc(data.context_record) };
                if ip_in_image(rip) {
                    PROBE_OK.store(true, Ordering::Release);
                    PROBE_DONE.store(true, Ordering::Release);
                }
                // If the APC caught the probe thread while it was still
                // returning from ntdll/kernelbase (e.g. condvar notify), leave
                // `PROBE_DONE` false so the next iteration samples it inside
                // the spin loop instead of poisoning the probe.
                return;
            }
        }
        PROBE_DONE.store(true, Ordering::Release);
    }

    PROBE_OK.store(false, Ordering::Relaxed);
    PROBE_DONE.store(false, Ordering::Relaxed);

    let ready = Arc::new((Mutex::new(None::<usize>), Condvar::new()));
    let ready_t = Arc::clone(&ready);
    let in_spin = Arc::new(AtomicBool::new(false));
    let in_spin_t = Arc::clone(&in_spin);
    let stop_probe = Arc::new(AtomicBool::new(false));
    let stop_t = Arc::clone(&stop_probe);

    let handle = std::thread::Builder::new()
        .name("roc-preempt-probe".into())
        .spawn(move || {
            let h = duplicate_current_thread_handle();
            {
                let mut g = ready_t.0.lock().unwrap();
                *g = Some(h as usize);
                ready_t.1.notify_one();
            }
            // Spin in image code (no syscalls) until the special APC fires or timeout.
            in_spin_t.store(true, Ordering::Release);
            let mut acc = 0u64;
            while !stop_t.load(Ordering::Relaxed) && !PROBE_DONE.load(Ordering::Acquire) {
                acc = std::hint::black_box(acc.wrapping_add(1));
            }
            std::hint::black_box(acc);
        });

    let Ok(join) = handle else {
        return false;
    };
    let thread_handle = {
        let mut g = ready.0.lock().unwrap();
        while g.is_none() {
            g = ready.1.wait(g).unwrap();
        }
        g.unwrap() as HANDLE
    };

    if thread_handle.is_null() {
        stop_probe.store(true, Ordering::Release);
        let _ = join.join();
        return false;
    }

    let deadline = Instant::now() + Duration::from_millis(500);
    while !in_spin.load(Ordering::Acquire) && Instant::now() < deadline {
        std::thread::yield_now();
    }
    while !PROBE_DONE.load(Ordering::Acquire) && Instant::now() < deadline {
        // SAFETY: `thread_handle` is a valid duplicated thread handle for the probe thread.
        let ok = unsafe {
            queue_apc2(
                probe_apc,
                thread_handle,
                0x5052_4F42,
                QUEUE_USER_APC_FLAGS_SPECIAL_USER_APC | QUEUE_USER_APC_CALLBACK_DATA_CONTEXT,
            )
        };
        if ok == 0 {
            break;
        }
        std::thread::sleep(Duration::from_millis(1));
    }

    stop_probe.store(true, Ordering::Release);
    let _ = join.join();
    // SAFETY: Probe thread has exited; close our duplicated handle.
    unsafe { CloseHandle(thread_handle) };

    PROBE_OK.load(Ordering::Acquire)
}

// ---------------------------------------------------------------------------
// Ticker thread (§4.9)
// ---------------------------------------------------------------------------

struct Ticker {
    wake_event: usize,
}

static TICKER: OnceLock<Ticker> = OnceLock::new();

fn ensure_ticker() -> &'static Ticker {
    TICKER.get_or_init(|| {
        // Ensure startup tier self-test and PE sections are initialized first.
        let _ = active_tier();
        // SAFETY: Auto-reset event for waking the ticker immediately on any request.
        let wake_event = unsafe { CreateEventW(null(), 0, 0, null()) };
        assert!(
            !wake_event.is_null(),
            "CreateEventW failed for preempt ticker"
        );
        let wake_raw = wake_event as usize;
        std::thread::Builder::new()
            .name("roc-preempt-ticker".into())
            .spawn(move || ticker_loop(wake_raw as HANDLE))
            .expect("spawn preempt ticker thread");
        Ticker {
            wake_event: wake_raw,
        }
    })
}

/// Wake the ticker immediately so the first preemption attempt has zero delay (§4.9).
pub(crate) fn signal_ticker() {
    let ticker = ensure_ticker();
    // SAFETY: `ticker.wake_event` is a live Win32 event handle for the process lifetime.
    unsafe { SetEvent(ticker.wake_event as HANDLE) };
}

fn ticker_loop(wake_event: HANDLE) {
    // SAFETY: Raise ticker thread priority above normal (§4.9).
    unsafe {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);
    }
    // High-resolution waitable timer, falling back to standard timer if unsupported.
    // SAFETY: Valid Win32 timer creation.
    let timer = unsafe {
        let hi = CreateWaitableTimerExW(
            null(),
            null(),
            CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
            TIMER_ALL_ACCESS,
        );
        if !hi.is_null() {
            hi
        } else {
            CreateWaitableTimerExW(null(), null(), 0, TIMER_ALL_ACCESS)
        }
    };
    let mut tier3_scratch = XStateSave::new();
    let default_tier = active_tier();
    let mut timer_armed = false;

    loop {
        let mut any_want = false;
        for (slot, ctrl) in CONTROL_BLOCKS.iter().enumerate() {
            if ctrl.state.load(Ordering::Acquire) != STATE_LIVE {
                continue;
            }
            if ctrl.spec_mode.load(Ordering::Relaxed) {
                continue;
            }
            if !ctrl.want.load(Ordering::SeqCst) {
                continue;
            }
            any_want = true;

            // If sleeping on `wake`, signal `wake` directly (never queue APC to idle thread!).
            if ctrl.sleeping.load(Ordering::Acquire) {
                wake_slot(slot);
                continue;
            }

            if ctrl.job_fiber.load(Ordering::Acquire).is_null()
                || ctrl.in_flight.load(Ordering::Acquire)
            {
                continue;
            }

            let tier = match ctrl.tier_override.load(Ordering::Relaxed) {
                1 => PreemptTier::Tier1ApcContext,
                3 => PreemptTier::Tier3SuspendRedirect,
                255 => PreemptTier::SpecCooperative,
                _ => default_tier,
            };

            match tier {
                PreemptTier::Tier1ApcContext => deliver_tier1_slot(slot),
                PreemptTier::Tier3SuspendRedirect => deliver_tier3_slot(slot, &mut tier3_scratch),
                PreemptTier::SpecCooperative => {}
            }
        }

        if any_want {
            if !timer.is_null() {
                // Relative 1 ms in 100 ns units (negative = relative).
                let due: i64 = -((TICKER_RETRY_MS as i64) * 10_000);
                // SAFETY: `timer` is a valid waitable timer handle.
                unsafe {
                    SetWaitableTimer(timer, &due, 0, None, null(), 0);
                }
                timer_armed = true;
                let handles = [wake_event, timer];
                // SAFETY: Both handles are valid for the lifetime of the ticker.
                let wait = unsafe { WaitForMultipleObjects(2, handles.as_ptr(), 0, INFINITE) };
                if wait == WAIT_OBJECT_0 + 1 {
                    TICKER_COUNTERS.retries.fetch_add(1, Ordering::Relaxed);
                }
            } else {
                // SAFETY: Fallback bounded wait on wake event.
                let wait = unsafe { WaitForSingleObject(wake_event, TICKER_RETRY_MS as u32) };
                if wait == WAIT_TIMEOUT {
                    TICKER_COUNTERS.retries.fetch_add(1, Ordering::Relaxed);
                }
            }
        } else {
            if timer_armed && !timer.is_null() {
                // SAFETY: Disarm timer while completely idle (§4.9).
                unsafe {
                    CancelWaitableTimer(timer);
                }
                timer_armed = false;
            }
            // SAFETY: Sleep indefinitely until `signal_ticker()`.
            unsafe {
                WaitForSingleObject(wake_event, INFINITE);
            }
        }
    }
}

#[cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]
fn deliver_tier1_slot(slot: usize) {
    let Some(queue_apc2) = queue_user_apc2() else {
        return;
    };
    let ctrl = &CONTROL_BLOCKS[slot];
    // Handshake: set `ticker_busy` BEFORE checking `state` (§4.3).
    ctrl.ticker_busy.store(true, Ordering::SeqCst);
    if ctrl.state.load(Ordering::SeqCst) != STATE_LIVE
        || !ctrl.want.load(Ordering::SeqCst)
        || ctrl.job_fiber.load(Ordering::Acquire).is_null()
    {
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }
    if ctrl
        .in_flight
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }
    let handle = ctrl.thread_handle.load(Ordering::Acquire);
    if handle.is_null() {
        ctrl.in_flight.store(false, Ordering::Release);
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }
    TICKER_COUNTERS.attempts.fetch_add(1, Ordering::Relaxed);
    // SAFETY: `handle` is kept alive by `ticker_busy == true` and `tier1_apc_routine`
    // is a valid special user APC callback.
    let ok = unsafe {
        queue_apc2(
            tier1_apc_routine,
            handle,
            slot,
            QUEUE_USER_APC_FLAGS_SPECIAL_USER_APC | QUEUE_USER_APC_CALLBACK_DATA_CONTEXT,
        )
    };
    if ok == 0 {
        ctrl.in_flight.store(false, Ordering::Release);
        TICKER_COUNTERS.apc_failures.fetch_add(1, Ordering::Relaxed);
    }
    ctrl.ticker_busy.store(false, Ordering::Release);
}

#[cfg(not(any(target_arch = "x86_64", target_arch = "aarch64")))]
fn deliver_tier1_slot(_slot: usize) {}

#[cfg(target_arch = "x86_64")]
fn deliver_tier3_slot(slot: usize, scratch: &mut XStateSave) {
    let apis = win32_apis();
    let (Some(get_ctx), Some(set_ctx)) = (apis.get_thread_context, apis.set_thread_context) else {
        return;
    };
    let ctrl = &CONTROL_BLOCKS[slot];
    // Handshake: no lock held across suspend; set `ticker_busy` before reading `state` (§4.3).
    ctrl.ticker_busy.store(true, Ordering::SeqCst);
    if ctrl.state.load(Ordering::SeqCst) != STATE_LIVE
        || !ctrl.want.load(Ordering::SeqCst)
        || ctrl.job_fiber.load(Ordering::Acquire).is_null()
        || ctrl.in_flight.load(Ordering::Acquire)
    {
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }
    let handle = ctrl.thread_handle.load(Ordering::Acquire);
    if handle.is_null() {
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }

    TICKER_COUNTERS.attempts.fetch_add(1, Ordering::Relaxed);
    // Re-initialize scratch BEFORE suspending (avoid any work while target is suspended).
    scratch.reinit();

    // SAFETY: `handle` is protected by `ticker_busy`; NO lock is held across suspend!
    let prev_suspend = unsafe { SuspendThread(handle) };
    if prev_suspend == u32::MAX {
        ctrl.ticker_busy.store(false, Ordering::Release);
        return;
    }

    // SAFETY: Target thread is suspended; `scratch.ctx_ptr` is initialized for `CONTEXT_FULL_XSTATE`.
    let got = unsafe { get_ctx(handle, scratch.ctx_ptr) } != 0;
    if got {
        // SAFETY: `scratch.ctx_ptr` starts with `X64Context`.
        let base_ctx = unsafe { &*(scratch.ctx_ptr as *const X64Context) };
        let rip = base_ctx.rip as usize;
        let rsp = base_ctx.rsp as usize;

        let want = ctrl.want.load(Ordering::SeqCst);
        let depth = ctrl.depth.load(Ordering::SeqCst);
        let job_fiber = ctrl.job_fiber.load(Ordering::Acquire);
        let teb = ctrl.teb.load(Ordering::Acquire);
        // SAFETY: Target is suspended and `teb` is its live TEB.
        let cur_fiber = unsafe { teb_fiber_data(teb) };
        let save_ptr = ctrl.save.load(Ordering::Acquire);

        if !want {
            TICKER_COUNTERS
                .refused_want_clear
                .fetch_add(1, Ordering::Relaxed);
        } else if depth != 0 {
            TICKER_COUNTERS
                .refused_depth
                .fetch_add(1, Ordering::Relaxed);
        } else if job_fiber.is_null() || cur_fiber != job_fiber {
            TICKER_COUNTERS
                .refused_fiber
                .fetch_add(1, Ordering::Relaxed);
        } else if !ip_in_image(rip) {
            TICKER_COUNTERS
                .refused_outside_image
                .fetch_add(1, Ordering::Relaxed);
        } else if !save_ptr.is_null() {
            // Copy captured XState context into `*T.save` (zero heap allocation).
            // SAFETY: `job_fiber` is current, so its `RunPart` (containing `XStateSave`) is live.
            let copied = unsafe { (*save_ptr).copy_from(scratch) };
            if copied {
                let mut redirect_ctx = *base_ctx;
                redirect_ctx.context_flags = CONTEXT_CONTROL;
                redirect_ctx.rip = (roc_preempt_tier3_trampoline as *const () as usize) as u64;
                // 128 bytes below RSP (never steps over guard page), 16-byte ABI aligned
                // for function entry (`rsp % 16 == 8`). Nothing written to target stack!
                let aligned_rsp = ((rsp.saturating_sub(128)) & !15usize).saturating_sub(8);
                redirect_ctx.rsp = aligned_rsp as u64;

                ctrl.sampled_ip.store(rip, Ordering::Relaxed);
                ctrl.sampled_time.store(work::ticks(), Ordering::Relaxed);
                ctrl.last_switch_from_clock.store(true, Ordering::Release);
                ctrl.in_flight.store(true, Ordering::SeqCst);

                // SAFETY: Target is suspended; updating control registers only.
                let set_ok =
                    unsafe { set_ctx(handle, (&redirect_ctx as *const X64Context).cast()) } != 0;
                if set_ok {
                    TICKER_COUNTERS.deliveries.fetch_add(1, Ordering::Relaxed);
                } else {
                    ctrl.in_flight.store(false, Ordering::Release);
                    ctrl.last_switch_from_clock.store(false, Ordering::Release);
                }
            }
        }
    }

    // SAFETY: Balance `SuspendThread` unconditionally.
    unsafe {
        ResumeThread(handle);
    }
    ctrl.ticker_busy.store(false, Ordering::Release);
}

#[cfg(not(target_arch = "x86_64"))]
fn deliver_tier3_slot(_slot: usize, _scratch: &mut XStateSave) {}

// ---------------------------------------------------------------------------
// Active Job Context, Depth Protocol, and Debug Owned-Values Counter (§4.3, §4.4)
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum YieldReason {
    /// Preempted by clock path or `enter_roc` tail.
    Preempt,
    /// Parked at `gate_reserve` waiting for `requested` bytes.
    Park { requested: usize },
    /// Abandoning immediately (crash, OOM, or stop).
    Abandon(StopCause),
    /// Waiting on the latch armed for registration `seq`.
    Wait { seq: u32 },
    /// Job body completed normally.
    Completed,
}

/// Trait implemented by any job body so its state lives in `RunPart` on the
/// heap and is borrowed (never moved onto the fiber stack; Rule R1).
pub(crate) trait JobBody: Send {
    fn execute(&mut self);
}

impl JobBody for Box<dyn JobBody> {
    fn execute(&mut self) {
        (**self).execute();
    }
}

/// A synchronous native call can register a nonblocking interrupt while
/// outside Roc. The owner clears it before closing the native handle.
#[derive(Default)]
struct JobStop {
    requested: AtomicBool,
    interrupt: Mutex<Option<Box<dyn Fn() + Send>>>,
}

/// Install an interrupt for one non-parking host operation. It must not
/// enter the scheduler, block on the operation, or call back into Roc.
pub(super) fn interruptible<R>(
    interrupt: impl Fn() + Send + 'static,
    operation: impl FnOnce() -> R,
) -> R {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return operation();
    }
    // SAFETY: Only this fiber accesses the active run. The stop signal is shared.
    let flag = unsafe { Arc::clone(&(*ptr).stop_flag) };
    struct Guard(Arc<JobStop>);
    impl Drop for Guard {
        fn drop(&mut self) {
            *self.0.interrupt.lock().unwrap() = None;
        }
    }
    *flag.interrupt.lock().unwrap() = Some(Box::new(interrupt));
    let _guard = Guard(flag);
    operation()
}

/// Per-attempt possessions owned by the scheduler (discarded wholesale on
/// abandon or evict, potentially by a non-owner claimant thread outside the lock!).
struct RunPart {
    job_id: u64,
    arena: Arena,
    xstate_save: Box<XStateSave>,
    gate: Arc<dyn GateHook>,
    state: Box<dyn Any + Send>,
    body: Option<Box<dyn JobBody>>,
    stop_flag: Arc<JobStop>,
    pre_reserved_credit: usize,
    host_bytes: usize,
    host_peak: usize,
    host_ticks: u64,
    max_host_call_ticks: u64,
    max_host_gap_ticks: u64,
    last_host_exit_ticks: u64,
    host_stops: u64,
    tail_deliveries: u64,
    worker_slot: usize,
    crash_message: Option<String>,
    pending_fate: Option<StopCause>,
    /// Set by scheduler when resuming a parked job with newly granted credit.
    park_grant: usize,
    /// Set by job fiber before switching back to scheduler.
    yield_reason: YieldReason,
    /// Sampled committed stack bytes read from TEB at switch-out.
    last_stack_bytes: usize,
    /// Spec mode: yield deterministically at every `enter_roc` tail.
    spec_yield_every_tail: bool,
    /// The caller context of the app code this job runs: a task until the
    /// job says it is running a preparation (D8).
    context: Context,
    /// The wait latch of this attempt (`host_reactor::latch`).
    latch: Arc<Latch>,
    /// This attempt's key in wait tokens: unique in the process, across
    /// pools, so the reactor never confuses two attempts.
    attempt_key: u64,
    /// The last registration's sequence number.
    wait_seq: u32,
    /// The attempt called a waiting effect (D7).
    marked: bool,
    /// Debug-build owned-values counter (Rule R2).
    #[cfg(debug_assertions)]
    owned_values: Cell<u32>,
}

// SAFETY: `RunPart` is accessed exclusively by the job's fiber while `Running`,
// or exclusively by one claimant / scheduler while `Parked`/`Paused`/`Completed`.
unsafe impl Send for RunPart {}

impl RunPart {
    fn release_memory(mut self) -> (ArenaReleaseStats, usize, Option<String>) {
        // A stopped attempt's last wait may still sit in the reactor's
        // deadline heap: drop it now, not when it falls due.
        if self.marked {
            super::reactor::cancel(WaitToken {
                attempt: WaitAttempt(self.attempt_key),
                seq: self.wait_seq,
            });
        }
        // 1. Drop body and job state (closes files, builders, temp files) FIRST,
        //    while arena is still live if anything inspects it.
        drop(self.body.take());
        drop(self.state);
        let host_peak = self.host_peak;
        let crash_message = self.crash_message.take();
        // 2. Release arena wholesale and subtract remaining live usable bytes
        //    from observatory `LIVE_BYTES` on normal finish as well as abandon (§4.5, §4.8).
        let arena_stats = self.arena.release_all();
        if arena_stats.usable_live > 0 || arena_stats.block_count > 0 {
            observe::note_arena_released(
                self.job_id,
                arena_stats.usable_live as u64,
                arena_stats.block_count as u64,
            );
        }
        (arena_stats, host_peak, crash_message)
    }
}

thread_local! {
    static CURRENT_SLOT: Cell<usize> = const { Cell::new(NO_SLOT) };
    static ACTIVE_JOB: Cell<*mut RunPart> = const { Cell::new(null_mut()) };
}

#[inline]
fn current_slot() -> usize {
    CURRENT_SLOT.get()
}

/// Debug-build guard tracking an owned host value on a worker job fiber stack (Rule R2).
/// Zero-sized no-op in release builds.
pub(crate) struct OwnedGuard {
    #[cfg(debug_assertions)]
    active: bool,
}

impl OwnedGuard {
    #[inline]
    pub(crate) fn new() -> Self {
        #[cfg(debug_assertions)]
        {
            let active = ACTIVE_JOB.with(|cell| {
                let ptr = cell.get();
                if ptr.is_null() {
                    false
                } else {
                    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
                    let count = unsafe { &(*ptr).owned_values };
                    count.set(count.get() + 1);
                    true
                }
            });
            Self { active }
        }
        #[cfg(not(debug_assertions))]
        {
            Self {}
        }
    }
}

impl Drop for OwnedGuard {
    #[inline]
    fn drop(&mut self) {
        #[cfg(debug_assertions)]
        if self.active {
            ACTIVE_JOB.with(|cell| {
                let ptr = cell.get();
                if !ptr.is_null() {
                    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
                    let count = unsafe { &(*ptr).owned_values };
                    debug_assert!(count.get() > 0, "OwnedGuard underflow");
                    count.set(count.get().saturating_sub(1));
                }
            });
        }
    }
}

/// Assert zero owned host values are live on the current job fiber stack (Rule R2).
#[inline]
pub(crate) fn assert_no_owned_values() {
    #[cfg(debug_assertions)]
    ACTIVE_JOB.with(|cell| {
        let ptr = cell.get();
        if !ptr.is_null() {
            // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
            let count = unsafe { (*ptr).owned_values.get() };
            assert_eq!(
                count, 0,
                "Rule R2 violation: {count} owned host value(s) live at fiber switch point"
            );
        }
    });
}

/// Whether the current fiber is executing an active worker job.
#[inline]
pub(crate) fn has_active_job() -> bool {
    !ACTIVE_JOB.get().is_null()
}

/// The caller context of the job running on this fiber, if any.
pub(crate) fn active_job_context() -> Option<Context> {
    let ptr = ACTIVE_JOB.get();
    // SAFETY: A non-null `ACTIVE_JOB` is this fiber's own `RunPart`.
    (!ptr.is_null()).then(|| unsafe { (*ptr).context })
}

/// Say what app code the job running on this fiber runs next: a
/// preparation or a task. Outside a job it does nothing.
pub(crate) fn set_active_job_context(context: Context) {
    let ptr = ACTIVE_JOB.get();
    if !ptr.is_null() {
        // SAFETY: A non-null `ACTIVE_JOB` is this fiber's own `RunPart`.
        unsafe { (*ptr).context = context };
    }
}

/// Whether the current fiber has an active worker arena.
#[inline]
pub(crate) fn has_active_arena() -> bool {
    !ACTIVE_JOB.get().is_null()
}

/// Whether the current job has been asked to stop (Rule R5 chunked I/O check).
#[inline]
pub(crate) fn should_stop() -> bool {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return false;
    }
    // SAFETY: `ptr` is the active job's `RunPart` on this thread.
    let run = unsafe { &*ptr };
    run.stop_flag.requested.load(Ordering::Acquire) || run.pending_fate.is_some()
}

/// Record a pending stop/OOM fate so the outermost `host_call` tail abandons
/// the job cleanly after all Rust locals have been dropped (Rule R4).
#[inline]
pub(crate) fn set_pending_fate(cause: StopCause) {
    let ptr = ACTIVE_JOB.get();
    if !ptr.is_null() {
        // SAFETY: `ptr` is exclusively accessed by this fiber while running.
        let run = unsafe { &mut *ptr };
        if run.pending_fate.is_none() {
            run.pending_fate = Some(cause);
        }
    }
}

/// Store a crash message into the active job's `Run` part before abandoning (§4.8).
pub(crate) fn record_active_job_crash(message: String) {
    let ptr = ACTIVE_JOB.get();
    if !ptr.is_null() {
        // SAFETY: `ptr` is exclusively accessed by this fiber while running.
        unsafe {
            (*ptr).crash_message = Some(message);
        }
    }
}

/// Track host-side bytes held in the active job's `Run` part (e.g. builder names,
/// decoded outputs) so `host_peak` reflects them (§4.6).
#[inline]
pub(crate) fn note_host_bytes(delta: isize) {
    let ptr = ACTIVE_JOB.get();
    if !ptr.is_null() {
        // SAFETY: `ptr` is exclusively accessed by this fiber while running.
        let run = unsafe { &mut *ptr };
        if delta >= 0 {
            run.host_bytes = run.host_bytes.saturating_add(delta as usize);
            if run.host_bytes > run.host_peak {
                run.host_peak = run.host_bytes;
            }
        } else {
            run.host_bytes = run.host_bytes.saturating_sub(delta.unsigned_abs());
        }
    }
}

/// Borrow the active job's typed state `T` (e.g. `workers::JobRun`) and its [`Arena`].
/// Returns `None` when not executing inside a worker job fiber.
#[inline]
pub(crate) fn with_active_job_state<T: 'static, R>(
    f: impl FnOnce(&mut T, &mut Arena) -> R,
) -> Option<R> {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return None;
    }
    // SAFETY: `ptr` is exclusively accessed by this job fiber while running.
    let run = unsafe { &mut *ptr };
    let state = run.state.downcast_mut::<T>()?;
    Some(f(state, &mut run.arena))
}

/// Borrow the active job's typed state `T`, its [`Arena`], and a Rule R4
/// [`TryCredit`] provider (draws only from already-reserved credit, never parks).
#[inline]
pub(crate) fn with_active_job_state_try_credit<T: 'static, R>(
    f: impl FnOnce(&mut T, &mut Arena, &mut TryCredit) -> R,
) -> Option<R> {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return None;
    }
    // SAFETY: `ptr` is exclusively accessed by this job fiber while running.
    let run = unsafe { &mut *ptr };
    let state = run.state.downcast_mut::<T>()?;
    let mut credit = TryCredit {
        pre_reserved: &mut run.pre_reserved_credit,
    };
    Some(f(state, &mut run.arena, &mut credit))
}

/// Rule R4 credit provider: draws ONLY from `pre_reserved_credit` (never parks,
/// never abandons).
pub(crate) struct TryCredit<'a> {
    pre_reserved: &'a mut usize,
}

impl CreditProvider for TryCredit<'_> {
    fn request_credit(&mut self, min_bytes: usize) -> Result<usize, ArenaError> {
        if *self.pre_reserved < min_bytes {
            return Err(ArenaError::OutOfMemory);
        }
        let grant = *self.pre_reserved;
        *self.pre_reserved = 0;
        Ok(grant)
    }
}

struct ActiveGateCredit {
    run_ptr: *mut RunPart,
}

impl CreditProvider for ActiveGateCredit {
    fn request_credit(&mut self, min_bytes: usize) -> Result<usize, ArenaError> {
        // SAFETY: `self.run_ptr` is the active job's `RunPart` on this fiber.
        let run = unsafe { &mut *self.run_ptr };
        if run.pre_reserved_credit >= min_bytes {
            let grant = run.pre_reserved_credit;
            run.pre_reserved_credit = 0;
            return Ok(grant);
        }
        let carried = std::mem::take(&mut run.pre_reserved_credit);
        let needed = min_bytes - carried;
        let granted = request_gate_bytes(self.run_ptr, needed);
        carried.checked_add(granted).ok_or(ArenaError::OutOfMemory)
    }
}

/// Reserve at least `bytes` against the active job's memory gate (§4.4, Rule R3).
///
/// Either returns with at least `bytes` reserved (between `arena.credit_remaining()`
/// and `pre_reserved_credit`) or switches to the scheduler fiber to abandon the job
/// (never returning). Must only be called with zero owned host values on the stack!
pub(crate) fn gate_reserve(bytes: usize) {
    if bytes == 0 {
        return;
    }
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return;
    }
    assert_no_owned_values();
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    let run = unsafe { &mut *ptr };
    let have = run
        .arena
        .credit_remaining()
        .saturating_add(run.pre_reserved_credit);
    if have >= bytes {
        return;
    }
    let deficit = bytes - have;
    let granted = request_gate_bytes(ptr, deficit);
    // SAFETY: Re-borrow `run` after potential park/resume.
    let run = unsafe { &mut *ptr };
    run.pre_reserved_credit = run.pre_reserved_credit.saturating_add(granted);
}

fn request_gate_bytes(run_ptr: *mut RunPart, needed: usize) -> usize {
    assert_no_owned_values();
    // SAFETY: `run_ptr` is the active job's `RunPart`.
    let (job_id, gate) = unsafe {
        let run = &mut *run_ptr;
        // Flush any pending inline decommits first.
        let pending = run.arena.take_pending_decommitted();
        if pending > 0 {
            run.gate.note_decommit(run.job_id, pending);
        }
        // If arena has excess free committed pages, purge before asking the gate (§4.5).
        if run.arena.should_purge() {
            let freed = run.arena.purge_free_pages();
            if freed > 0 {
                run.gate.note_decommit(run.job_id, freed);
            }
        }
        (run.job_id, Arc::clone(&run.gate))
    };

    let decision = gate.request(job_id, needed);
    // Drop `Arc<dyn GateHook>` BEFORE any fiber switch (Rule R2!).
    drop(gate);

    match decision {
        GateDecision::Granted(granted) => granted,
        GateDecision::Park => {
            // SAFETY: `run_ptr` is valid; zero owned locals live here.
            unsafe {
                (*run_ptr).park_grant = 0;
            }
            yield_to_scheduler(YieldReason::Park { requested: needed });
            // Resumed by scheduler with granted bytes!
            // SAFETY: `run_ptr` is valid after resume.
            unsafe { std::mem::take(&mut (*run_ptr).park_grant) }
        }
        GateDecision::OutOfMemory => abandon_active_job(StopCause::OutOfMemory),
        GateDecision::Stop(cause) => abandon_active_job(cause),
    }
}

/// Allocate from the active job's arena, consulting the gate if local credit runs out.
#[cfg(test)]
pub(crate) fn arena_alloc(size: usize, align: usize) -> Result<(*mut u8, usize), ArenaError> {
    let ptr = ACTIVE_JOB.get();
    debug_assert!(!ptr.is_null());
    let mut credit = ActiveGateCredit { run_ptr: ptr };
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    unsafe { (*ptr).arena.alloc(size, align, &mut credit) }
}

/// Rule R4 `try_take` allocation from the active job's arena (never parks, never abandons).
pub(crate) fn arena_try_alloc(size: usize, align: usize) -> Option<(*mut u8, usize)> {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return None;
    }
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    let run = unsafe { &mut *ptr };
    let mut credit = TryCredit {
        pre_reserved: &mut run.pre_reserved_credit,
    };
    run.arena.alloc(size, align, &mut credit).ok()
}

/// Free a block in the active job's arena, returning its usable byte size.
///
/// # Safety
/// `block` must be null or a live allocation in the active job's arena.
#[cfg(test)]
pub(crate) unsafe fn arena_dealloc(block: *mut u8) -> usize {
    let ptr = ACTIVE_JOB.get();
    debug_assert!(
        !ptr.is_null(),
        "arena_dealloc called without active job arena"
    );
    // SAFETY: Caller guarantees `block` belongs to this arena.
    unsafe { (*ptr).arena.dealloc(block) }
}

/// Fast path for `roc_alloc` on an active worker fiber.
///
/// Returns `None` when not executing inside a worker job fiber so the caller
/// falls back to the global allocator. Reads TLS (`ACTIVE_JOB`) once and skips
/// `take_pending_decommitted`/`should_purge` because pure allocations never
/// free or decommit arena pages.
#[inline]
pub(crate) fn try_worker_roc_alloc(size: usize, alignment: usize) -> Option<*mut c_void> {
    let run_ptr = ACTIVE_JOB.get();
    if run_ptr.is_null() {
        return None;
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber.
    let slot = unsafe { (*run_ptr).worker_slot };
    debug_assert_eq!(slot, current_slot());
    let ptr = host_call_on_slot::<false, _>(slot, run_ptr, || {
        let mut credit = ActiveGateCredit { run_ptr };
        // SAFETY: `run_ptr` is the active job's `RunPart` on this fiber.
        match unsafe { (*run_ptr).arena.alloc(size, alignment, &mut credit) } {
            Ok((ptr, usable)) => {
                if observe::on() {
                    observe::note_alloc(observe::AllocKind::Alloc, ptr as u64, 0, usable as u64, 0);
                }
                ptr.cast()
            }
            Err(_) => abandon_active_job(StopCause::OutOfMemory),
        }
    });
    Some(ptr)
}

/// Fast path for `roc_dealloc` when `ptr` lies inside the active worker job's arena.
///
/// Returns `false` when not on a worker fiber or when `ptr` is outside the
/// active arena region so the caller falls back to the global allocator.
///
/// # Safety
/// If `ptr` lies inside the active job's arena region, it must be a live
/// allocation belonging to that arena.
#[inline]
pub(crate) unsafe fn try_worker_roc_dealloc(ptr: *mut c_void) -> bool {
    let run_ptr = ACTIVE_JOB.get();
    if run_ptr.is_null() {
        return false;
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber,
    // and its `Region` bounds are immutable for the lifetime of the region.
    if !unsafe { (*run_ptr).arena.region().contains(ptr.cast()) } {
        return false;
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber.
    let slot = unsafe { (*run_ptr).worker_slot };
    debug_assert_eq!(slot, current_slot());
    host_call_on_slot::<true, _>(slot, run_ptr, || {
        // SAFETY: Caller guarantees `ptr` is a live block inside this arena.
        let usable = unsafe { (*run_ptr).arena.dealloc(ptr.cast()) };
        if observe::on() {
            observe::note_alloc(observe::AllocKind::Free, ptr as u64, 0, 0, usable as u64);
        }
    });
    true
}

/// Run `f`, a free that is not an arena free, so that no clock preemption,
/// fiber switch or abandon lands inside it (owner decision N-W2): on a
/// worker job's fiber `f` runs inside the host-call depth guard, as arena
/// frees do, and a pending stop or yield runs at the outermost tail after
/// `f` has returned. Anywhere else (the engine thread, a worker thread's
/// scheduler fiber) it is the identity.
///
/// This is the body of `host_handles::guard::DeallocGuard::without_switch`
/// for the host crate. What runs inside must not allocate from the job's
/// arena, take a lock, block, or switch fibers.
#[inline]
pub(crate) fn without_switch<R>(f: impl FnOnce() -> R) -> R {
    let run_ptr = ACTIVE_JOB.get();
    if run_ptr.is_null() {
        return f();
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber.
    let slot = unsafe { (*run_ptr).worker_slot };
    debug_assert_eq!(slot, current_slot());
    host_call_on_slot::<false, _>(slot, run_ptr, f)
}

/// The guard around a handle slot's free (`host_handles::guard`): on a
/// worker fiber it runs inside the host-call depth guard, as arena frees
/// do, without the purge check (a handle free decommits nothing), so no
/// preemption, switch or abandon lands inside it. Elsewhere it is the
/// identity.
pub(crate) struct FiberDeallocGuard;

impl host_handles::guard::DeallocGuard for FiberDeallocGuard {
    fn without_switch<R>(&self, f: impl FnOnce() -> R) -> R {
        without_switch(f)
    }
}

/// Fast path for `roc_realloc` when `ptr` lies inside the active worker job's arena.
///
/// Returns `None` when not on a worker fiber or when `ptr` is outside the
/// active arena region so the caller falls back to the global allocator.
///
/// # Safety
/// If `ptr` lies inside the active job's arena region, it must be a live
/// allocation belonging to that arena.
#[inline]
pub(crate) unsafe fn try_worker_roc_realloc(
    ptr: *mut c_void,
    size: usize,
    alignment: usize,
) -> Option<*mut c_void> {
    let run_ptr = ACTIVE_JOB.get();
    if run_ptr.is_null() {
        return None;
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber,
    // and its `Region` bounds are immutable for the lifetime of the region.
    if !unsafe { (*run_ptr).arena.region().contains(ptr.cast()) } {
        return None;
    }
    // SAFETY: `run_ptr` is the active job's `RunPart` on this worker fiber.
    let slot = unsafe { (*run_ptr).worker_slot };
    debug_assert_eq!(slot, current_slot());
    let new_ptr = host_call_on_slot::<true, _>(slot, run_ptr, || {
        let mut credit = ActiveGateCredit { run_ptr };
        // SAFETY: Caller guarantees `ptr` is a live block inside this arena.
        match unsafe {
            (*run_ptr)
                .arena
                .realloc(ptr.cast(), size, alignment, &mut credit)
        } {
            Ok((new_ptr, old_usable, new_usable)) => {
                if observe::on() {
                    observe::note_alloc(
                        observe::AllocKind::Realloc,
                        new_ptr as u64,
                        ptr as u64,
                        new_usable as u64,
                        old_usable as u64,
                    );
                }
                new_ptr.cast()
            }
            Err(_) => abandon_active_job(StopCause::OutOfMemory),
        }
    });
    Some(new_ptr)
}

/// Why the wait primitive refused a registration.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WaitRegister {
    /// Not on a worker job fiber: the caller waits some other way.
    NotInJob,
    /// The job is running a preparation (D8): it may not wait.
    InPreparation,
}

/// `WaitPrimitive::register` on the active job: arm a new registration of
/// its latch and mark the run (D7). Returns the token's sequence number and
/// a waker's reference on the latch. Called inside a host call.
pub(crate) fn wait_register() -> Result<WaitRegistration, WaitRegister> {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return Err(WaitRegister::NotInJob);
    }
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    let run = unsafe { &mut *ptr };
    if run.context == Context::Preparation {
        return Err(WaitRegister::InPreparation);
    }
    let seq = run.wait_seq.wrapping_add(1).max(1);
    // The previous registration was consumed when its park returned, so the
    // latch is idle unless a stop fired it, which ends the job below.
    if run.latch.arm(seq).is_err() {
        abandon_for_stop(ptr);
    }
    run.wait_seq = seq;
    if !run.marked {
        run.marked = true;
        let gate = Arc::clone(&run.gate);
        gate.mark_run(run.job_id);
    }
    Ok(WaitRegistration {
        attempt_key: run.attempt_key,
        job_id: run.job_id,
        seq,
        latch: Arc::clone(&run.latch),
        sink: Arc::clone(&run.gate),
    })
}

/// Mark the active job's run (D7) without registering a wait: it has
/// touched the outside world or acted where the page can see it, so it is
/// never re-run from the start, as if it had called the wait primitive.
/// `Cmd.spawn!` marks before it starts a process, a streaming job marks
/// at its first update, and `Tcp` marks at a read that found its bytes
/// already buffered and at a close. Called inside a host call; a thread
/// that runs no job does nothing.
pub(crate) fn mark_active_run() {
    let ptr = ACTIVE_JOB.get();
    if ptr.is_null() {
        return;
    }
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    let run = unsafe { &mut *ptr };
    if !run.marked {
        run.marked = true;
        let gate = Arc::clone(&run.gate);
        gate.mark_run(run.job_id);
    }
}

static NEXT_ATTEMPT_KEY: AtomicU64 = AtomicU64::new(1);

/// A registration's waker side: give it to whatever will fire the latch.
pub(crate) struct WaitRegistration {
    /// The attempt's process-unique key, for the wait token.
    pub(crate) attempt_key: u64,
    /// The pool's job id, for the waker.
    pub(crate) job_id: u64,
    pub(crate) seq: u32,
    pub(crate) latch: Arc<Latch>,
    /// Told when the latch fires while the job is parked.
    pub(crate) sink: Arc<dyn GateHook>,
}

/// `WaitPrimitive::park`: give back free pages and unspent credit, then
/// yield until the registration `seq` fires. Returns the wake cause; a stop
/// never returns (the job is torn down). Called at host-call depth with no
/// owned host values (Rule R2).
pub(crate) fn wait_park(seq: u32) -> WakeCause {
    let ptr = ACTIVE_JOB.get();
    assert!(!ptr.is_null(), "wait_park outside a worker job");
    assert_no_owned_values();
    // SAFETY: `ptr` is the active job's `RunPart` on this fiber.
    unsafe {
        let run = &mut *ptr;
        let pending = run.arena.take_pending_decommitted();
        let freed = run.arena.purge_free_pages();
        // Unspent credit was charged but never used: give it back too.
        let unspent = run.arena.take_credit() + std::mem::take(&mut run.pre_reserved_credit);
        let gate = Arc::clone(&run.gate);
        if pending + freed + unspent > 0 {
            gate.note_decommit(run.job_id, pending + freed + unspent);
        }
        drop(gate);
    }
    yield_to_scheduler(YieldReason::Wait { seq });
    // SAFETY: resumed on the job fiber with `ptr` still ours.
    let cause = unsafe { (*ptr).latch.consume(seq) };
    match cause {
        Some(FireCause::Wake(wake)) => wake,
        Some(FireCause::Stop) | None => abandon_for_stop(ptr),
    }
}

/// A stop fired the latch: yield, and the scheduler fiber finds the job's
/// stop cause and tears it down. The fiber is never resumed.
fn abandon_for_stop(ptr: *mut RunPart) -> ! {
    let _ = ptr;
    yield_to_scheduler(YieldReason::Preempt);
    unreachable!("a stopped job fiber must never be resumed");
}

/// Abandon the active job immediately (Rule R2: caller MUST own zero host values).
pub(crate) fn abandon_active_job(cause: StopCause) -> ! {
    assert_no_owned_values();
    let slot = current_slot();
    debug_assert!(
        slot < CONTROL_SLOT_CAPACITY,
        "abandon_active_job outside worker fiber"
    );
    let ctrl = &CONTROL_BLOCKS[slot];
    ctrl.depth.store(1, Ordering::SeqCst);
    yield_to_scheduler(YieldReason::Abandon(cause));
    unreachable!("abandoned job fiber must never be resumed");
}

/// Switch from the current job fiber back to this thread's scheduler fiber.
fn yield_to_scheduler(reason: YieldReason) {
    assert_no_owned_values();
    let slot = current_slot();
    debug_assert!(slot < CONTROL_SLOT_CAPACITY);
    let ctrl = &CONTROL_BLOCKS[slot];
    debug_assert!(
        ctrl.depth.load(Ordering::Acquire) >= 1,
        "fiber switch attempted at depth 0"
    );
    let ptr = ACTIVE_JOB.get();
    if !ptr.is_null() {
        // SAFETY: `ptr` is the active job's `RunPart`.
        unsafe {
            (*ptr).yield_reason = reason;
            (*ptr).last_stack_bytes = current_committed_stack_bytes();
        }
    }
    let sched = ctrl.scheduler_fiber.load(Ordering::Acquire);
    // SAFETY: `sched` is this thread's scheduler fiber.
    unsafe { SwitchToFiber(sched) };
}

/// Raise `depth` back to 1 immediately after a direct call into Roc returns (§4.3).
#[inline]
pub(crate) fn leave_roc() {
    let slot = current_slot();
    if slot != NO_SLOT {
        CONTROL_BLOCKS[slot].depth.store(1, Ordering::SeqCst);
    }
}

/// The ONLY way `depth` transitions from 1 to 0 (§4.3).
/// Stores `depth = 0` first and then checks `want`, eliminating the lost-request window.
#[inline]
pub(crate) fn enter_roc() {
    let slot = current_slot();
    if slot == NO_SLOT {
        return;
    }
    enter_roc_with_slot(slot, ACTIVE_JOB.get());
}

#[inline]
fn enter_roc_with_slot(slot: usize, ptr: *mut RunPart) {
    assert_no_owned_values();
    // Spec mode deterministic tail yield (§4.9).
    if !ptr.is_null() {
        // SAFETY: `ptr` is the active job's `RunPart`.
        let yield_now = unsafe { (*ptr).spec_yield_every_tail };
        if yield_now {
            // SAFETY: `ptr` is exclusively accessed by this fiber while running.
            unsafe {
                (*ptr).tail_deliveries = (*ptr).tail_deliveries.saturating_add(1);
            }
            TICKER_COUNTERS
                .tail_deliveries
                .fetch_add(1, Ordering::Relaxed);
            yield_to_scheduler(YieldReason::Preempt);
        }
    }
    enter_roc_for_slot(slot, ptr);
}

#[inline]
fn enter_roc_for_slot(slot: usize, ptr: *mut RunPart) {
    let ctrl = &CONTROL_BLOCKS[slot];
    loop {
        ctrl.depth.store(0, Ordering::SeqCst);
        if !ctrl.want.load(Ordering::SeqCst) {
            return;
        }
        ctrl.depth.store(1, Ordering::SeqCst);
        if !ptr.is_null() {
            // SAFETY: `ptr` is exclusively accessed by this fiber while running.
            unsafe {
                (*ptr).tail_deliveries = (*ptr).tail_deliveries.saturating_add(1);
            }
        }
        TICKER_COUNTERS
            .tail_deliveries
            .fetch_add(1, Ordering::Relaxed);
        yield_to_scheduler(YieldReason::Preempt);
    }
}

/// Guard every host entry point callable from Roc (§4.3, §4.4).
///
/// Raises `depth`, executes `f` so all of `f`'s owned Rust locals drop BEFORE
/// leaving the closure, flushes pending arena purges/fates at the outermost tail,
/// and lowers `depth` via `enter_roc()`. Nested calls never yield.
#[inline]
pub(crate) fn host_call<R>(f: impl FnOnce() -> R) -> R {
    let slot = current_slot();
    if slot == NO_SLOT {
        return f();
    }
    host_call_on_slot::<true, R>(slot, ACTIVE_JOB.get(), f)
}

#[inline]
fn host_call_on_slot<const CHECK_PURGE: bool, R>(
    slot: usize,
    run_ptr: *mut RunPart,
    f: impl FnOnce() -> R,
) -> R {
    if slot == NO_SLOT {
        return f();
    }
    let ctrl = &CONTROL_BLOCKS[slot];
    let prev = ctrl.depth.fetch_add(1, Ordering::SeqCst);
    let timed = prev == 0 && observe::on();
    let t0 = if timed {
        let now = work::ticks();
        if !run_ptr.is_null() {
            // SAFETY: `run_ptr` is the active job's `RunPart`.
            let run = unsafe { &mut *run_ptr };
            if run.last_host_exit_ticks != 0 {
                let gap = now.saturating_sub(run.last_host_exit_ticks);
                if gap > run.max_host_gap_ticks {
                    run.max_host_gap_ticks = gap;
                }
            }
        }
        now
    } else {
        0
    };
    let result = f();
    // Every owned local of `f` has now been dropped!
    if prev == 0 {
        if !run_ptr.is_null() {
            // SAFETY: `run_ptr` is the active job's `RunPart`.
            let run = unsafe { &mut *run_ptr };
            if timed {
                let t1 = work::ticks();
                let elapsed = t1.saturating_sub(t0);
                run.host_ticks = run.host_ticks.saturating_add(elapsed);
                if elapsed > run.max_host_call_ticks {
                    run.max_host_call_ticks = elapsed;
                }
                run.last_host_exit_ticks = t1;
            }
            if CHECK_PURGE {
                // Flush inline decommits or excess free pages at the outermost tail (§4.5).
                let mut decommitted = run.arena.take_pending_decommitted();
                if run.arena.should_purge() {
                    decommitted = decommitted.saturating_add(run.arena.purge_free_pages());
                }
                if decommitted > 0 {
                    run.gate.note_decommit(run.job_id, decommitted);
                }
            }
            if let Some(cause) = run.pending_fate.take() {
                abandon_active_job(cause);
            }
            if run.stop_flag.requested.load(Ordering::Acquire) {
                run.host_stops = run.host_stops.saturating_add(1);
                ctrl.want.store(true, Ordering::SeqCst);
            }
        }
        enter_roc_with_slot(slot, run_ptr);
    } else {
        ctrl.depth.fetch_sub(1, Ordering::SeqCst);
    }
    result
}

// ---------------------------------------------------------------------------
// Dedicated Windows Fiber Worker Pool + Claim & Maintenance Upkeep (§4.2, §4.7)
// ---------------------------------------------------------------------------

/// Configuration for [`WorkerPool`].
#[derive(Clone)]
pub(crate) struct WorkerPoolConfig {
    pub(crate) worker_count: usize,
    pub(crate) region: Option<Arc<Region>>,
    pub(crate) spec_mode: bool,
    pub(crate) spec_yield_every_tail: bool,
    pub(crate) forced_tier: Option<PreemptTier>,
    pub(crate) slice_ms: u64,
}

impl Default for WorkerPoolConfig {
    fn default() -> Self {
        let cores = std::thread::available_parallelism()
            .map(std::num::NonZeroUsize::get)
            .unwrap_or(4);
        Self {
            worker_count: cores.saturating_sub(1).clamp(1, MAX_WORKER_THREADS),
            region: None,
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: None,
            slice_ms: DEFAULT_SLICE_MS,
        }
    }
}

/// Handle returned by [`WorkerPool::submit_with_callback`] to track or stop a job.
pub(crate) struct JobHandle {
    job_id: u64,
    #[cfg(test)]
    pool: Arc<PoolShared>,
    #[cfg(test)]
    done: Arc<(Mutex<Option<JobFinishStats>>, Condvar)>,
}

impl JobHandle {
    pub(crate) fn id(&self) -> u64 {
        self.job_id
    }

    #[cfg(test)]
    pub(crate) fn stop(&self, cause: StopCause) -> bool {
        stop_job_shared(&self.pool, self.job_id, cause)
    }

    #[cfg(test)]
    pub(crate) fn cancel(&self) -> bool {
        self.stop(StopCause::Cancelled)
    }

    #[cfg(test)]
    pub(crate) fn wait(&self) -> JobFinishStats {
        let mut g = self.done.0.lock().unwrap_or_else(PoisonError::into_inner);
        while g.is_none() {
            g = self.done.1.wait(g).unwrap_or_else(PoisonError::into_inner);
        }
        g.clone().unwrap()
    }

    #[cfg(test)]
    pub(crate) fn wait_timeout(&self, timeout: Duration) -> Option<JobFinishStats> {
        let deadline = Instant::now() + timeout;
        let mut g = self.done.0.lock().unwrap_or_else(PoisonError::into_inner);
        while g.is_none() {
            let rem = deadline.checked_duration_since(Instant::now())?;
            let (next, _) = self
                .done
                .1
                .wait_timeout(g, rem)
                .unwrap_or_else(PoisonError::into_inner);
            g = next;
        }
        g.clone()
    }
}

type CompleteCallback = Box<dyn FnOnce(JobFinishStats) + Send>;

struct JobSlot {
    effect_id: u32,
    phase: JobPhase,
    owner_slot: Option<usize>,
    fiber: usize,
    fiber_dead: bool,
    claimed: bool,
    stop_cause: Option<StopCause>,
    pending_park_grant: Option<usize>,
    /// A wake arrived while the job was still switching into `Waiting`
    /// (`pending_resume`, mirroring `pending_park_grant`).
    wake_pending: bool,
    /// The attempt's wait latch, so a stop can fire it without the run part.
    latch: Arc<Latch>,
    run: Option<Box<RunPart>>,
    stop_flag: Arc<JobStop>,
    stats: JobFinishStats,
    done: Arc<(Mutex<Option<JobFinishStats>>, Condvar)>,
    on_complete: Option<CompleteCallback>,
    remove_on_complete: bool,
}

struct WorkerSlotState {
    /// Jobs pinned to this worker thread ready to run/resume (`Paused`).
    runnable: VecDeque<u64>,
    /// Woken waiting jobs (`Paused`), run ahead of `runnable` under
    /// `IO_BURST`. A woken job that uses a whole slice is demoted to
    /// `runnable` like any CPU job.
    io_ready: VecDeque<u64>,
    /// Woken jobs picked in a row while CPU jobs were runnable.
    io_streak: u32,
    /// Dead fibers belonging to this worker thread awaiting `DeleteFiber` upkeep (§4.7).
    upkeep_delete_fibers: Vec<usize>,
    /// Currently switched-in job id, if any.
    running_job: Option<u64>,
    /// Total live fibers owned by this worker thread (active + parked + paused + recycled).
    live_fibers: usize,
    /// Recycled idle fibers currently held by this worker thread.
    recycled_fibers: usize,
    /// Number of fibers deleted due to exceeding `FIBER_RECYCLE_LIMIT_BYTES`.
    stack_recycled_deletes: u64,
}

impl WorkerSlotState {
    fn new() -> Self {
        Self {
            runnable: VecDeque::new(),
            io_ready: VecDeque::new(),
            io_streak: 0,
            upkeep_delete_fibers: Vec::new(),
            running_job: None,
            live_fibers: 0,
            recycled_fibers: 0,
            stack_recycled_deletes: 0,
        }
    }
}

struct PoolInner {
    next_job_id: u64,
    queued: VecDeque<u64>,
    jobs: HashMap<u64, JobSlot>,
    workers: HashMap<usize, WorkerSlotState>,
    /// Control-block slot indexed by scheduler worker thread index (`0..worker_count`).
    worker_slots: Vec<usize>,
    closed: bool,
}

struct PoolShared {
    config: WorkerPoolConfig,
    region: Arc<Region>,
    inner: Mutex<PoolInner>,
}

impl PoolShared {
    fn lock(&self) -> std::sync::MutexGuard<'_, PoolInner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Dedicated Windows fiber worker pool (separate from `effects/pool.rs`, §4.2).
pub(crate) struct WorkerPool {
    shared: Arc<PoolShared>,
    threads: Mutex<Vec<std::thread::JoinHandle<()>>>,
}

impl WorkerPool {
    pub(crate) fn new(config: WorkerPoolConfig) -> Self {
        let _ = active_tier();
        if !config.spec_mode {
            let _ = ensure_ticker();
        }
        let region = match &config.region {
            Some(r) => Arc::clone(r),
            None => Arc::clone(worker_region().expect("reserve default worker arena region")),
        };
        let worker_count = config.worker_count.clamp(1, MAX_WORKER_THREADS);
        let shared = Arc::new(PoolShared {
            config,
            region,
            inner: Mutex::new(PoolInner {
                next_job_id: 1,
                queued: VecDeque::new(),
                jobs: HashMap::new(),
                workers: HashMap::new(),
                worker_slots: vec![NO_SLOT; worker_count],
                closed: false,
            }),
        });

        let ready = Arc::new((Mutex::new((0usize, 0usize)), Condvar::new()));
        let mut threads = Vec::with_capacity(worker_count);
        for idx in 0..worker_count {
            let shared_t = Arc::clone(&shared);
            let ready_t = Arc::clone(&ready);
            let handle = std::thread::Builder::new()
                .name(format!("roc-worker-{idx}"))
                .spawn(move || worker_thread_main(idx, shared_t, ready_t))
                .expect("spawn dedicated worker fiber thread");
            threads.push(handle);
        }

        // Wait until all worker threads have registered their control block slots
        // (or reported startup failure, so `WorkerPool::new` never deadlocks).
        let mut counts = ready.0.lock().unwrap_or_else(PoisonError::into_inner);
        while counts.0 + counts.1 < worker_count {
            counts = ready.1.wait(counts).unwrap_or_else(PoisonError::into_inner);
        }
        let failed = counts.1;
        drop(counts);
        assert_eq!(failed, 0, "worker fiber thread failed during startup");

        Self {
            shared,
            threads: Mutex::new(threads),
        }
    }

    /// Submit a job whose state `S` and body `B` live in `RunPart` (Rule R1).
    #[cfg(test)]
    pub(crate) fn submit<S, B>(
        &self,
        state: S,
        body: B,
        memory_limit: Option<usize>,
        gate: Arc<dyn GateHook>,
    ) -> JobHandle
    where
        S: Send + 'static,
        B: JobBody + 'static,
    {
        self.submit_internal(0, None, state, body, memory_limit, gate, None, false)
    }

    /// Submit a scheduled worker job with its `effect_id`, optional target worker
    /// thread index (`0..worker_count`), and a completion callback invoked outside
    /// all pool locks once the run part has released its memory.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn submit_with_callback<S, B, F>(
        &self,
        effect_id: u32,
        target_worker: Option<usize>,
        state: S,
        body: B,
        memory_limit: Option<usize>,
        gate: Arc<dyn GateHook>,
        on_complete: F,
    ) -> JobHandle
    where
        S: Send + 'static,
        B: JobBody + 'static,
        F: FnOnce(JobFinishStats) + Send + 'static,
    {
        self.submit_internal(
            effect_id,
            target_worker,
            state,
            body,
            memory_limit,
            gate,
            Some(Box::new(on_complete)),
            true,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn submit_internal<S, B>(
        &self,
        effect_id: u32,
        target_worker: Option<usize>,
        state: S,
        body: B,
        memory_limit: Option<usize>,
        gate: Arc<dyn GateHook>,
        on_complete: Option<CompleteCallback>,
        remove_on_complete: bool,
    ) -> JobHandle
    where
        S: Send + 'static,
        B: JobBody + 'static,
    {
        let stop_flag = Arc::new(JobStop::default());
        let done = Arc::new((Mutex::new(None), Condvar::new()));
        let mut inner = self.shared.lock();
        let job_id = inner.next_job_id;
        inner.next_job_id += 1;

        let arena = Arena::new(Arc::clone(&self.shared.region), memory_limit);
        let latch = Arc::new(Latch::new());
        let run = Box::new(RunPart {
            job_id,
            arena,
            xstate_save: Box::new(XStateSave::new()),
            gate,
            state: Box::new(state),
            body: Some(Box::new(body)),
            stop_flag: Arc::clone(&stop_flag),
            pre_reserved_credit: 0,
            host_bytes: 0,
            host_peak: 0,
            host_ticks: 0,
            max_host_call_ticks: 0,
            max_host_gap_ticks: 0,
            last_host_exit_ticks: 0,
            host_stops: 0,
            tail_deliveries: 0,
            worker_slot: NO_SLOT,
            crash_message: None,
            pending_fate: None,
            park_grant: 0,
            yield_reason: YieldReason::Completed,
            last_stack_bytes: 0,
            spec_yield_every_tail: self.shared.config.spec_yield_every_tail,
            context: Context::Task,
            latch: Arc::clone(&latch),
            attempt_key: NEXT_ATTEMPT_KEY.fetch_add(1, Ordering::Relaxed),
            wait_seq: 0,
            marked: false,
            #[cfg(debug_assertions)]
            owned_values: Cell::new(0),
        });

        let pinned_slot = target_worker
            .and_then(|idx| inner.worker_slots.get(idx).copied())
            .filter(|&slot| slot != NO_SLOT && inner.workers.contains_key(&slot));

        inner.jobs.insert(
            job_id,
            JobSlot {
                effect_id,
                phase: JobPhase::Queued,
                owner_slot: pinned_slot,
                fiber: 0,
                fiber_dead: false,
                claimed: false,
                stop_cause: None,
                pending_park_grant: None,
                wake_pending: false,
                latch,
                run: Some(run),
                stop_flag,
                stats: JobFinishStats::default(),
                done: Arc::clone(&done),
                on_complete,
                remove_on_complete,
            },
        );

        let woke_slot = if let Some(slot) = pinned_slot {
            if let Some(ws) = inner.workers.get_mut(&slot) {
                ws.runnable.push_back(job_id);
            }
            Some(slot)
        } else {
            inner.queued.push_back(job_id);
            inner
                .workers
                .iter()
                .find(|(_, ws)| ws.running_job.is_none())
                .map(|(&slot, _)| slot)
        };
        let all_slots: Vec<usize> = inner.workers.keys().copied().collect();
        drop(inner);

        if let Some(slot) = woke_slot {
            wake_slot(slot);
        } else {
            // Wake every sleeping slot just in case one became idle right after unlock.
            for slot in all_slots {
                if CONTROL_BLOCKS[slot].sleeping.load(Ordering::Acquire) {
                    wake_slot(slot);
                }
            }
        }

        JobHandle {
            job_id,
            #[cfg(test)]
            pool: Arc::clone(&self.shared),
            #[cfg(test)]
            done,
        }
    }

    /// Request preemption on scheduler worker thread `worker_idx` (`0..worker_count`)
    /// so it yields to its scheduler fiber at the next safe point (§4.3, §5.5).
    pub(crate) fn preempt_thread(&self, worker_idx: usize) {
        let slot = {
            let inner = self.shared.lock();
            inner
                .worker_slots
                .get(worker_idx)
                .copied()
                .filter(|&slot| slot != NO_SLOT)
        };
        if let Some(slot) = slot {
            let ctrl = &CONTROL_BLOCKS[slot];
            ctrl.want.store(true, Ordering::SeqCst);
            if ctrl.sleeping.load(Ordering::Acquire) {
                wake_slot(slot);
            } else if !self.shared.config.spec_mode {
                signal_ticker();
            }
        }
    }

    /// Stop all live jobs and join all worker threads cleanly (idempotent).
    pub(crate) fn shutdown(&self) {
        let handles: Vec<std::thread::JoinHandle<()>> = {
            let mut guard = self.threads.lock().unwrap_or_else(PoisonError::into_inner);
            if guard.is_empty() {
                return;
            }
            std::mem::take(&mut *guard)
        };
        let slots: Vec<usize> = {
            let mut inner = self.shared.lock();
            inner.closed = true;
            let live_ids: Vec<u64> = inner
                .jobs
                .iter()
                .filter(|(_, j)| {
                    matches!(
                        j.phase,
                        JobPhase::Queued
                            | JobPhase::Running
                            | JobPhase::Paused
                            | JobPhase::Parked
                            | JobPhase::Waiting
                    )
                })
                .map(|(&id, _)| id)
                .collect();
            let slots: Vec<usize> = inner.workers.keys().copied().collect();
            drop(inner);
            for id in live_ids {
                let _ = stop_job_shared(&self.shared, id, StopCause::Cancelled);
            }
            slots
        };
        for slot in slots {
            CONTROL_BLOCKS[slot].want.store(true, Ordering::SeqCst);
            wake_slot(slot);
        }
        if !self.shared.config.spec_mode {
            signal_ticker();
        }
        for handle in handles {
            let _ = handle.join();
        }
    }

    /// Stop a job (Cancel, Timeout, or Evict) whether `Queued`, `Running`, `Parked`,
    /// or `Paused` (§4.7).
    pub(crate) fn stop_job(&self, job_id: u64, cause: StopCause) -> bool {
        stop_job_shared(&self.shared, job_id, cause)
    }

    /// Claim a `Parked` or `Paused` job, purge its arena's free pages OUTSIDE
    /// the lock, and return the bytes decommitted (§4.5, §4.7).
    #[cfg(test)]
    pub(crate) fn purge_job(&self, job_id: u64) -> Option<usize> {
        let mut run = {
            let mut inner = self.shared.lock();
            let job = inner.jobs.get_mut(&job_id)?;
            if !matches!(job.phase, JobPhase::Parked | JobPhase::Paused) || job.claimed {
                return None;
            }
            job.claimed = true;
            job.run.take()?
        };
        // OUTSIDE THE LOCK: decommit free pages.
        let freed = run.arena.purge_free_pages();
        if freed > 0 {
            run.gate.note_decommit(job_id, freed);
        }
        let wake_owner = {
            let mut inner = self.shared.lock();
            let mut wake_owner = None;
            let mut owner_slot_to_requeue = None;
            if let Some(job) = inner.jobs.get_mut(&job_id) {
                job.run = Some(run);
                job.claimed = false;
                if job.phase == JobPhase::Paused {
                    owner_slot_to_requeue = job.owner_slot;
                }
            }
            if let Some(owner) = owner_slot_to_requeue {
                if let Some(ws) = inner.workers.get_mut(&owner)
                    && !ws.runnable.contains(&job_id)
                {
                    ws.runnable.push_back(job_id);
                }
                wake_owner = Some(owner);
            }
            wake_owner
        };
        if let Some(owner) = wake_owner {
            wake_slot(owner);
        }
        Some(freed)
    }

    /// Resume a `Parked` job with `granted_bytes` of credit, requesting upkeep
    /// on its owner thread so it switches back in promptly (§4.7, §5.3).
    /// Also safely handles early grants that arrive while the job is still
    /// transitioning from `GateHook::request` to `YieldReason::Park`.
    pub(crate) fn wake_parked_job(&self, job_id: u64, granted_bytes: usize) -> bool {
        let (owner_slot, need_ticker) = {
            let mut inner = self.shared.lock();
            let Some(job) = inner.jobs.get_mut(&job_id) else {
                return false;
            };
            if job.claimed || job.fiber_dead {
                return false;
            }
            if job.phase == JobPhase::Running {
                // Grant arrived before the job finished switching into `Parked`
                // (e.g., synchronous claim of a non-running victim inside `GateHook`
                // or fast async eviction on another thread). Stash it so `YieldReason::Park`
                // consumes it immediately without sleeping!
                job.pending_park_grant = Some(
                    job.pending_park_grant
                        .unwrap_or(0)
                        .saturating_add(granted_bytes),
                );
                return true;
            }
            if job.phase != JobPhase::Parked {
                return false;
            }
            if let Some(run) = job.run.as_mut() {
                run.park_grant = granted_bytes;
            }
            job.phase = JobPhase::Paused;
            let Some(owner) = job.owner_slot else {
                return false;
            };
            let need_ticker = if let Some(ws) = inner.workers.get_mut(&owner) {
                ws.runnable.push_back(job_id);
                ws.running_job.is_some()
            } else {
                false
            };
            CONTROL_BLOCKS[owner].want.store(true, Ordering::SeqCst);
            (owner, need_ticker)
        };
        if CONTROL_BLOCKS[owner_slot].sleeping.load(Ordering::Acquire) || !need_ticker {
            wake_slot(owner_slot);
        }
        if need_ticker && !self.shared.config.spec_mode {
            signal_ticker();
        }
        true
    }

    /// Make a `Waiting` job runnable again on its own thread: its latch
    /// fired and the scheduler gave it a slot (`Directive::Resume`). A wake
    /// that arrives while the job is still switching into `Waiting` is kept
    /// in `wake_pending` and consumed there.
    pub(crate) fn resume_waiting(&self, job_id: u64) -> bool {
        let (owner_slot, need_ticker) = {
            let mut inner = self.shared.lock();
            let Some(job) = inner.jobs.get_mut(&job_id) else {
                return false;
            };
            if job.claimed || job.fiber_dead || job.stop_cause.is_some() {
                return false;
            }
            if job.phase == JobPhase::Running {
                job.wake_pending = true;
                return true;
            }
            if job.phase != JobPhase::Waiting {
                return false;
            }
            job.phase = JobPhase::Paused;
            let Some(owner) = job.owner_slot else {
                return false;
            };
            let need_ticker = if let Some(ws) = inner.workers.get_mut(&owner) {
                ws.io_ready.push_back(job_id);
                ws.running_job.is_some()
            } else {
                false
            };
            CONTROL_BLOCKS[owner].want.store(true, Ordering::SeqCst);
            (owner, need_ticker)
        };
        if CONTROL_BLOCKS[owner_slot].sleeping.load(Ordering::Acquire) || !need_ticker {
            wake_slot(owner_slot);
        }
        if need_ticker && !self.shared.config.spec_mode {
            signal_ticker();
        }
        true
    }

    /// Inspect a job's current phase.
    #[cfg(test)]
    pub(crate) fn job_phase(&self, job_id: u64) -> Option<JobPhase> {
        self.shared.lock().jobs.get(&job_id).map(|j| j.phase)
    }

    /// Total live fibers currently owned across all worker threads.
    #[cfg(test)]
    pub(crate) fn live_fiber_count(&self) -> usize {
        self.shared
            .lock()
            .workers
            .values()
            .map(|w| w.live_fibers)
            .sum()
    }

    /// Total idle recycled fibers held across all worker threads.
    #[cfg(test)]
    pub(crate) fn recycled_fiber_count(&self) -> usize {
        self.shared
            .lock()
            .workers
            .values()
            .map(|w| w.recycled_fibers)
            .sum()
    }

    /// Total fibers deleted because committed stack exceeded `FIBER_RECYCLE_LIMIT_BYTES`.
    #[cfg(test)]
    pub(crate) fn stack_recycled_deletes(&self) -> u64 {
        self.shared
            .lock()
            .workers
            .values()
            .map(|w| w.stack_recycled_deletes)
            .sum()
    }

    /// Trigger maintenance upkeep on all worker threads that currently have dead
    /// fibers queued, and wait until all queued dead fibers have been deleted.
    #[cfg(test)]
    pub(crate) fn wait_upkeep_drained(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            let pending: Vec<usize> = {
                let inner = self.shared.lock();
                inner
                    .workers
                    .iter()
                    .filter(|(_, w)| !w.upkeep_delete_fibers.is_empty())
                    .map(|(&slot, _)| slot)
                    .collect()
            };
            if pending.is_empty() {
                return true;
            }
            for slot in pending {
                CONTROL_BLOCKS[slot].want.store(true, Ordering::SeqCst);
                if CONTROL_BLOCKS[slot].sleeping.load(Ordering::Acquire) {
                    wake_slot(slot);
                } else if !self.shared.config.spec_mode {
                    signal_ticker();
                }
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        self.shared
            .lock()
            .workers
            .values()
            .all(|w| w.upkeep_delete_fibers.is_empty())
    }
}

impl Drop for WorkerPool {
    fn drop(&mut self) {
        self.shutdown();
    }
}

/// Core stop / claim / upkeep protocol (§4.7).
fn stop_job_shared(shared: &Arc<PoolShared>, job_id: u64, cause: StopCause) -> bool {
    enum Action {
        None,
        NotifyRunning { owner_slot: usize },
        ClaimedRelease(ReapJob),
    }

    let action = {
        let inner = &mut *shared.lock();
        let Some(job) = inner.jobs.get_mut(&job_id) else {
            return false;
        };
        match job.phase {
            JobPhase::Finished | JobPhase::Abandoned | JobPhase::Evicted => return false,
            JobPhase::Queued => {
                job.stop_flag.requested.store(true, Ordering::Release);
                job.stop_cause = Some(cause);
                job.phase = if cause == StopCause::Evicted {
                    JobPhase::Evicted
                } else {
                    JobPhase::Abandoned
                };
                let owner_slot = job.owner_slot;
                let run = job.run.take();
                let done = Arc::clone(&job.done);
                inner.queued.retain(|&id| id != job_id);
                if let Some(slot) = owner_slot
                    && let Some(ws) = inner.workers.get_mut(&slot)
                {
                    ws.runnable.retain(|&id| id != job_id);
                    ws.io_ready.retain(|&id| id != job_id);
                }
                if let Some(run) = run {
                    Action::ClaimedRelease(ReapJob {
                        shared: Arc::clone(shared),
                        job_id,
                        cause,
                        owner_slot: None,
                        fiber: 0,
                        run,
                        done,
                    })
                } else {
                    Action::None
                }
            }
            JobPhase::Running => {
                job.stop_flag.requested.store(true, Ordering::Release);
                if let Some(interrupt) = job.stop_flag.interrupt.lock().unwrap().as_ref() {
                    interrupt();
                }
                if job.stop_cause.is_none() {
                    job.stop_cause = Some(cause);
                }
                // A job between registering and parking must not park.
                let _ = job.latch.fire_stop();
                if let Some(owner_slot) = job.owner_slot {
                    CONTROL_BLOCKS[owner_slot]
                        .want
                        .store(true, Ordering::SeqCst);
                    Action::NotifyRunning { owner_slot }
                } else {
                    Action::None
                }
            }
            JobPhase::Parked | JobPhase::Paused | JobPhase::Waiting => {
                // A later wake of this registration is stale.
                let _ = job.latch.fire_stop();
                if job.claimed {
                    // Already claimed by another thread; record stop cause so it finishes stopped.
                    job.stop_flag.requested.store(true, Ordering::Release);
                    if job.stop_cause.is_none() {
                        job.stop_cause = Some(cause);
                    }
                    return true;
                }
                // CLAIM IT IMMEDIATELY (§4.7): take RunPart under lock, release outside lock!
                job.claimed = true;
                job.stop_flag.requested.store(true, Ordering::Release);
                job.stop_cause = Some(cause);
                job.fiber_dead = true;
                let owner_slot = job.owner_slot;
                let fiber = job.fiber;
                job.fiber = 0;
                let run = job.run.take();
                let done = Arc::clone(&job.done);
                if run.is_none() {
                    job.claimed = false;
                }

                if let Some(slot) = owner_slot
                    && let Some(ws) = inner.workers.get_mut(&slot)
                {
                    ws.runnable.retain(|&id| id != job_id);
                    ws.io_ready.retain(|&id| id != job_id);
                }
                if let Some(run) = run {
                    // The reaper deletes the fiber: the owner thread does no
                    // teardown for a stopped job (W3).
                    Action::ClaimedRelease(ReapJob {
                        shared: Arc::clone(shared),
                        job_id,
                        cause,
                        owner_slot,
                        fiber,
                        run,
                        done,
                    })
                } else {
                    if let Some(slot) = owner_slot
                        && fiber != 0
                        && let Some(ws) = inner.workers.get_mut(&slot)
                    {
                        ws.upkeep_delete_fibers.push(fiber);
                        CONTROL_BLOCKS[slot].want.store(true, Ordering::SeqCst);
                    }
                    Action::None
                }
            }
        }
    };

    match action {
        Action::None => false,
        Action::NotifyRunning { owner_slot } => {
            if CONTROL_BLOCKS[owner_slot].sleeping.load(Ordering::Acquire) {
                wake_slot(owner_slot);
            }
            if !shared.config.spec_mode {
                signal_ticker();
            }
            true
        }
        Action::ClaimedRelease(job) => {
            reaper().send(job);
            true
        }
    }
}

/// A stopped attempt the reaper tears down: its run part, its fiber, and
/// its completion (W3). The caller of a stop, which may be the UI thread,
/// does a constant amount of work; nothing is released on it.
struct ReapJob {
    shared: Arc<PoolShared>,
    job_id: u64,
    cause: StopCause,
    owner_slot: Option<usize>,
    /// The job's fiber, switched out and never to run again; 0 for none.
    fiber: usize,
    run: Box<RunPart>,
    done: Arc<(Mutex<Option<JobFinishStats>>, Condvar)>,
}

// SAFETY: a claimed job's fiber is not running and is never switched to
// again; `RunPart` is `Send`.
unsafe impl Send for ReapJob {}

struct Reaper {
    tx: std::sync::mpsc::Sender<ReapJob>,
    /// The reaper's handle half: its own thread, so a slow destructor
    /// never delays an attempt's teardown, nor the reverse.
    handles: std::thread::Thread,
}

impl Reaper {
    fn send(&self, job: ReapJob) {
        self.tx
            .send(job)
            .expect("the reaper thread runs for the process");
    }
}

static REAPER: OnceLock<Reaper> = OnceLock::new();
static REAPER_THREAD: OnceLock<std::thread::ThreadId> = OnceLock::new();

/// The process's reaper, started on first use: one thread tears down
/// stopped attempts (their run parts, fibers and completions, which drops
/// their handle ledgers and so retires their handles), and a second runs
/// the destructors of retired host-owned handles (`host_handles::reap`).
/// Each sleeps until its kind of work arrives.
fn reaper() -> &'static Reaper {
    REAPER.get_or_init(|| {
        let (tx, rx) = std::sync::mpsc::channel::<ReapJob>();
        std::thread::Builder::new()
            .name("roc-reaper".into())
            .spawn(move || {
                let _ = REAPER_THREAD.set(std::thread::current().id());
                crate::observe::name_thread("reaper");
                for job in rx {
                    reap(job);
                }
            })
            .expect("spawn the reaper thread");
        let handles = std::thread::Builder::new()
            .name("roc-handle-reaper".into())
            .spawn(|| {
                crate::observe::name_thread("handle-reaper");
                loop {
                    super::handles::reap_retired();
                    // A wake between the drain and the park is kept by the
                    // park token.
                    std::thread::park();
                }
            })
            .expect("spawn the handle reaper thread");
        Reaper {
            tx,
            handles: handles.thread().clone(),
        }
    })
}

/// Wake the reaper: a retire stack went from empty to non-empty
/// (`host_handles::reap::ReaperSignal::notify`). Never blocks, takes no
/// lock once the reaper has started.
pub(crate) fn wake_reaper() {
    reaper().handles.unpark();
}

/// The reaper thread's id, once it has started.
#[cfg(test)]
pub(crate) fn reaper_thread_id() -> Option<std::thread::ThreadId> {
    REAPER_THREAD.get().copied()
}

fn reap(job: ReapJob) {
    let ReapJob {
        shared,
        job_id,
        cause,
        owner_slot,
        fiber,
        run,
        done,
    } = job;
    // OUTSIDE THE LOCK: drop host resources + Arena::release_all() (§4.7 steps 1-5)!
    let (arena_stats, host_peak, crash_message) = run.release_memory();
    if fiber != 0 {
        // SAFETY: the fiber was claimed while switched out and is never
        // resumed; deleting it from another thread frees its stack.
        unsafe { DeleteFiber(fiber as *mut c_void) };
        let mut inner = shared.lock();
        if let Some(slot) = owner_slot
            && let Some(ws) = inner.workers.get_mut(&slot)
        {
            ws.live_fibers = ws.live_fibers.saturating_sub(1);
        }
    }

    let (final_stats, on_complete) = {
        let mut inner = shared.lock();
        let (stats, cb, remove) = if let Some(job) = inner.jobs.get_mut(&job_id) {
            job.phase = if cause == StopCause::Evicted {
                JobPhase::Evicted
            } else {
                JobPhase::Abandoned
            };
            job.claimed = false;
            job.stats.outcome = Some(JobOutcome::from(cause));
            job.stats.arena_peak_usable = arena_stats.peak_usable;
            job.stats.arena_peak_committed = arena_stats.peak_committed;
            job.stats.host_peak = host_peak;
            job.stats.released_usable = arena_stats.usable_live;
            job.stats.released_blocks = arena_stats.block_count;
            job.stats.released_by_claimant = owner_slot.is_some();
            job.stats.crash_message = crash_message;
            (
                job.stats.clone(),
                job.on_complete.take(),
                job.remove_on_complete,
            )
        } else {
            (
                JobFinishStats {
                    outcome: Some(JobOutcome::from(cause)),
                    arena_peak_usable: arena_stats.peak_usable,
                    arena_peak_committed: arena_stats.peak_committed,
                    host_peak,
                    released_usable: arena_stats.usable_live,
                    released_blocks: arena_stats.block_count,
                    released_by_claimant: owner_slot.is_some(),
                    crash_message,
                    ..Default::default()
                },
                None,
                false,
            )
        };
        if remove {
            inner.jobs.remove(&job_id);
        }
        (stats, cb)
    };

    // Notify completion waiter immediately (without waiting for owner thread!).
    {
        let mut g = done.0.lock().unwrap_or_else(PoisonError::into_inner);
        if g.is_none() {
            *g = Some(final_stats.clone());
            done.1.notify_all();
        }
    }

    if let Some(cb) = on_complete {
        cb(final_stats);
    }
}

// ---------------------------------------------------------------------------
// Worker thread scheduler fiber loop & job fiber entry (§4.2, §4.3, §4.7)
// ---------------------------------------------------------------------------

/// Job fiber entry point (reusable across normal completions, deleted on abandon).
/// Holds ZERO owned Rust heap values across execution (Rule R1/R2).
unsafe extern "system" fn job_fiber_entry(_param: *mut c_void) {
    loop {
        let run_ptr = ACTIVE_JOB.get();
        debug_assert!(
            !run_ptr.is_null(),
            "job fiber resumed with no active RunPart"
        );
        // SAFETY: `run_ptr` is exclusively owned by this fiber while running.
        unsafe {
            if let Some(body) = (*run_ptr).body.as_mut() {
                body.execute();
            }
        }
        // Job completed normally: raise depth to 1, sample stack, return to scheduler!
        let slot = current_slot();
        if slot != NO_SLOT {
            CONTROL_BLOCKS[slot].depth.store(1, Ordering::SeqCst);
        }
        yield_to_scheduler(YieldReason::Completed);
        // If recycled for another job, execution resumes at the top of this loop!
    }
}

fn worker_thread_main(
    worker_idx: usize,
    shared: Arc<PoolShared>,
    ready: Arc<(Mutex<(usize, usize)>, Condvar)>,
) {
    struct StartupGuard {
        ready: Arc<(Mutex<(usize, usize)>, Condvar)>,
        started: bool,
    }
    impl Drop for StartupGuard {
        fn drop(&mut self) {
            if !self.started {
                let mut counts = self.ready.0.lock().unwrap_or_else(PoisonError::into_inner);
                counts.1 += 1;
                self.ready.1.notify_all();
            }
        }
    }
    let mut startup_guard = StartupGuard {
        ready: Arc::clone(&ready),
        started: false,
    };

    register_thread_role(ThreadRole::Worker);
    // SAFETY: Lower worker thread priority below UI thread.
    unsafe {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    }
    // Convert thread to scheduler fiber with floating-point / AVX state saving (§4.2).
    // SAFETY: Valid Win32 fiber conversion for this dedicated worker thread.
    let scheduler_fiber = unsafe { ConvertThreadToFiberEx(null_mut(), FIBER_FLAG_FLOAT_SWITCH) };
    assert!(
        !scheduler_fiber.is_null(),
        "ConvertThreadToFiberEx failed on worker thread"
    );

    let slot = acquire_control_slot(
        scheduler_fiber,
        shared.config.spec_mode,
        shared.config.forced_tier,
    )
    .expect("exhausted CONTROL_SLOT_CAPACITY control slots");

    CURRENT_SLOT.set(slot);
    {
        let mut inner = shared.lock();
        inner.workers.insert(slot, WorkerSlotState::new());
        if let Some(entry) = inner.worker_slots.get_mut(worker_idx) {
            *entry = slot;
        }
    }
    {
        let mut counts = ready.0.lock().unwrap_or_else(PoisonError::into_inner);
        counts.0 += 1;
        startup_guard.started = true;
        ready.1.notify_all();
    }
    drop(startup_guard);

    let mut recycled_fibers: Vec<*mut c_void> = Vec::new();
    let ctrl = &CONTROL_BLOCKS[slot];

    loop {
        // 1. Perform maintenance upkeep: delete any dead fibers owned by this thread!
        let dead_fibers: Vec<usize> = {
            let mut inner = shared.lock();
            inner
                .workers
                .get_mut(&slot)
                .map(|ws| std::mem::take(&mut ws.upkeep_delete_fibers))
                .unwrap_or_default()
        };
        if !dead_fibers.is_empty() {
            let deleted = dead_fibers.len();
            for fiber in dead_fibers {
                // SAFETY: Never deleting current fiber (we are on `scheduler_fiber`),
                // and `fiber` belongs to this thread and will never be resumed.
                unsafe { DeleteFiber(fiber as *mut c_void) };
            }
            let mut inner = shared.lock();
            if let Some(ws) = inner.workers.get_mut(&slot) {
                ws.live_fibers = ws.live_fibers.saturating_sub(deleted);
            }
        }

        // 2. Pick next runnable job (prefer pinned paused jobs, then global queue).
        let picked = {
            let mut guard = shared.lock();
            let inner = &mut *guard;
            let mut next_id = None;
            if let Some(ws) = inner.workers.get_mut(&slot) {
                let cpu_waits = !ws.runnable.is_empty();
                if ws.io_streak < IO_BURST || !cpu_waits {
                    while let Some(id) = ws.io_ready.pop_front() {
                        if let Some(job) = inner.jobs.get(&id)
                            && !job.claimed
                            && !job.fiber_dead
                            && job.phase == JobPhase::Paused
                        {
                            next_id = Some((id, false));
                            if cpu_waits {
                                ws.io_streak += 1;
                            }
                            break;
                        }
                    }
                }
                if next_id.is_none() {
                    ws.io_streak = 0;
                }
                while next_id.is_none()
                    && let Some(id) = ws.runnable.pop_front()
                {
                    if let Some(job) = inner.jobs.get(&id)
                        && !job.claimed
                        && !job.fiber_dead
                    {
                        if job.phase == JobPhase::Paused {
                            next_id = Some((id, false));
                        } else if job.phase == JobPhase::Queued {
                            next_id = Some((id, true));
                        }
                    }
                }
                // A capped burst still runs the herd when no CPU job is left.
                while next_id.is_none()
                    && let Some(id) = ws.io_ready.pop_front()
                {
                    if let Some(job) = inner.jobs.get(&id)
                        && !job.claimed
                        && !job.fiber_dead
                        && job.phase == JobPhase::Paused
                    {
                        next_id = Some((id, false));
                    }
                }
            }
            if next_id.is_none() {
                while let Some(id) = inner.queued.pop_front() {
                    if let Some(job) = inner.jobs.get(&id)
                        && job.phase == JobPhase::Queued
                        && !job.claimed
                    {
                        next_id = Some((id, true));
                        break;
                    }
                }
            }
            if let Some((id, is_fresh)) = next_id {
                let (effect_id, fiber, run_ptr, stop_requested) = {
                    let job = inner.jobs.get_mut(&id).unwrap();
                    job.phase = JobPhase::Running;
                    job.owner_slot = Some(slot);
                    let fiber = if is_fresh { 0 } else { job.fiber };
                    let run_ptr = job
                        .run
                        .as_mut()
                        .map(|r| (&mut **r) as *mut RunPart)
                        .unwrap_or(null_mut());
                    (job.effect_id, fiber, run_ptr, job.stop_cause)
                };
                if let Some(ws) = inner.workers.get_mut(&slot) {
                    ws.running_job = Some(id);
                }
                Some((id, effect_id, is_fresh, fiber, run_ptr, stop_requested))
            } else {
                // Check exit condition (§4.2): only exit when closed AND owning no live job fibers.
                // Scanned only once the pool is closed: with thousands of
                // waiting jobs, an idle check must not walk them all.
                let owns_active_jobs = inner.closed
                    && inner.jobs.values().any(|j| {
                        j.owner_slot == Some(slot)
                            && matches!(
                                j.phase,
                                JobPhase::Running
                                    | JobPhase::Paused
                                    | JobPhase::Parked
                                    | JobPhase::Waiting
                            )
                    });
                let has_upkeep = inner
                    .workers
                    .get(&slot)
                    .is_some_and(|ws| !ws.upkeep_delete_fibers.is_empty());
                if inner.closed && !owns_active_jobs && !has_upkeep {
                    break;
                }
                None
            }
        };

        let Some((job_id, effect_id, is_fresh, mut fiber_raw, run_ptr, pre_stop)) = picked else {
            // Park idle scheduler fiber on `wake` event (§4.3).
            ctrl.want.store(false, Ordering::SeqCst);
            ctrl.sleeping.store(true, Ordering::SeqCst);
            // Re-check queue/upkeep/closed after marking sleeping to avoid missed wakeup!
            let should_wait = {
                let inner = shared.lock();
                let has_work = !inner.queued.is_empty()
                    || inner.workers.get(&slot).is_some_and(|ws| {
                        !ws.runnable.is_empty()
                            || !ws.io_ready.is_empty()
                            || !ws.upkeep_delete_fibers.is_empty()
                    })
                    || inner.closed;
                !has_work && !ctrl.want.load(Ordering::SeqCst)
            };
            if should_wait {
                let wake = ctrl.wake.load(Ordering::Acquire);
                // SAFETY: `wake` is our live auto-reset event handle.
                unsafe { WaitForSingleObject(wake, INFINITE) };
            }
            ctrl.sleeping.store(false, Ordering::SeqCst);
            continue;
        };

        // Ensure fiber exists for a fresh job (reuse recycled or create new).
        if is_fresh {
            if let Some(recycled) = recycled_fibers.pop() {
                fiber_raw = recycled as usize;
                let mut inner = shared.lock();
                if let Some(ws) = inner.workers.get_mut(&slot) {
                    ws.recycled_fibers = recycled_fibers.len();
                }
            } else {
                // SAFETY: Create job fiber with 16 KiB commit, 8 MiB reserve, FLOAT_SWITCH (§4.2).
                let created = unsafe {
                    CreateFiberEx(
                        FIBER_COMMIT_BYTES,
                        FIBER_RESERVE_BYTES,
                        FIBER_FLAG_FLOAT_SWITCH,
                        Some(job_fiber_entry),
                        null_mut(),
                    )
                };
                assert!(!created.is_null(), "CreateFiberEx failed");
                fiber_raw = created as usize;
                let mut inner = shared.lock();
                if let Some(ws) = inner.workers.get_mut(&slot) {
                    ws.live_fibers += 1;
                }
            }
            let mut inner = shared.lock();
            if let Some(job) = inner.jobs.get_mut(&job_id) {
                job.fiber = fiber_raw;
            }
            // Bind arena's debug thread-owner check to this worker thread!
            if !run_ptr.is_null() {
                // SAFETY: `run_ptr` is exclusively owned by this running job.
                unsafe { (*run_ptr).arena.bind_to_current_thread() };
            }
        }

        // If stopped before we even switched in, abandon cleanly right now.
        if let Some(cause) = pre_stop {
            finalize_owner_stop(
                &shared,
                slot,
                job_id,
                fiber_raw,
                cause,
                &mut recycled_fibers,
                false,
            );
            continue;
        }

        // Switch into the job fiber and run slices until it completes, parks,
        // is stopped, or yields for another runnable job!
        let mut slice_budget_start = Instant::now();
        let slice_dur = Duration::from_millis(shared.config.slice_ms.max(1));

        loop {
            // Prepare thread-local observatory turn & active job context (§4.8).
            let obs_turn = if observe::on() { observe::next_id() } else { 0 };
            let outer_turn = observe::set_current_turn(obs_turn);
            let span_guard = work::span_with(work::Span::RocWork, job_id);

            // Publish job fiber and Tier 3 save area to control block before switching in.
            ACTIVE_JOB.set(run_ptr);
            // Reset yield_reason to Preempt BEFORE switching in so an async clock switch
            // (Tier 1 APC or Tier 3 trampoline) is ALWAYS recognized as `Preempt` rather
            // than inheriting a stale `Completed` value!
            // SAFETY: `run_ptr` is live and exclusively owned while Running.
            let save_ptr = unsafe {
                (*run_ptr).worker_slot = slot;
                (*run_ptr).yield_reason = YieldReason::Preempt;
                (&mut *(*run_ptr).xstate_save) as *mut XStateSave
            };
            ctrl.save.store(save_ptr, Ordering::Release);
            ctrl.depth.store(1, Ordering::SeqCst);
            ctrl.last_switch_from_clock.store(false, Ordering::Release);
            ctrl.want.store(false, Ordering::SeqCst);
            ctrl.job_fiber
                .store(fiber_raw as *mut c_void, Ordering::Release);

            // If a stop or upkeep arrived right before we cleared `want`, re-set `want`!
            let recheck_want = {
                let inner = shared.lock();
                let job_stop = inner
                    .jobs
                    .get(&job_id)
                    .is_some_and(|j| j.stop_cause.is_some());
                let upkeep_pending = inner
                    .workers
                    .get(&slot)
                    .is_some_and(|ws| !ws.upkeep_delete_fibers.is_empty());
                job_stop || upkeep_pending
            };
            if recheck_want {
                ctrl.want.store(true, Ordering::SeqCst);
            }

            let slice_t0 = work::ticks();
            // SAFETY: Switching to this worker thread's job fiber.
            unsafe { SwitchToFiber(fiber_raw as *mut c_void) };
            let slice_t1 = work::ticks();
            let slice_elapsed_ns = ticks_to_ns(slice_t1.saturating_sub(slice_t0));

            // Scheduler fiber has regained control!
            // Clear `job_fiber`, `in_flight`, and `want` (§4.3).
            ctrl.job_fiber.store(null_mut(), Ordering::SeqCst);
            ctrl.save.store(null_mut(), Ordering::Release);
            ctrl.in_flight.store(false, Ordering::SeqCst);
            ctrl.want.store(false, Ordering::SeqCst);
            let from_clock = ctrl.last_switch_from_clock.swap(false, Ordering::AcqRel);
            let sampled_ip = if from_clock {
                ctrl.sampled_ip.swap(0, Ordering::Relaxed) as u64
            } else {
                0
            };
            ACTIVE_JOB.set(null_mut());

            // Close slice span & restore observatory turn (§4.8).
            drop(span_guard);
            observe::set_current_turn(outer_turn);

            // Read yield reason & metrics from `RunPart`.
            // SAFETY: `run_ptr` is exclusively ours again while on scheduler fiber.
            let (
                yield_reason,
                stack_sample,
                host_ns,
                max_host_call_ns,
                max_host_gap_ns,
                host_stops,
                tail_deliveries,
            ) = unsafe {
                let r = &*run_ptr;
                (
                    r.yield_reason,
                    r.last_stack_bytes,
                    ticks_to_ns(r.host_ticks),
                    ticks_to_ns(r.max_host_call_ticks),
                    ticks_to_ns(r.max_host_gap_ticks),
                    r.host_stops,
                    r.tail_deliveries,
                )
            };

            // Update slice stats under lock and inspect stop / upkeep reasons.
            let (stop_cause, dead_for_upkeep, has_other_runnable, io_first) = {
                let mut inner = shared.lock();
                let dead = inner
                    .workers
                    .get_mut(&slot)
                    .map(|ws| std::mem::take(&mut ws.upkeep_delete_fibers))
                    .unwrap_or_default();
                let other = inner
                    .workers
                    .get(&slot)
                    .is_some_and(|ws| !ws.runnable.is_empty() || !ws.io_ready.is_empty())
                    || !inner.queued.is_empty();
                // A woken job waits for this one's slice only past its burst.
                let io_first = inner
                    .workers
                    .get(&slot)
                    .is_some_and(|ws| !ws.io_ready.is_empty() && ws.io_streak < IO_BURST);
                let stop = if let Some(job) = inner.jobs.get_mut(&job_id) {
                    job.stats.run_ns = job.stats.run_ns.saturating_add(slice_elapsed_ns);
                    job.stats.host_ns = host_ns;
                    job.stats.max_host_call_ns = max_host_call_ns;
                    job.stats.max_host_gap_ns = max_host_gap_ns;
                    job.stats.host_stops = host_stops;
                    job.stats.tail_deliveries = tail_deliveries;
                    job.stats.stack_peak = job.stats.stack_peak.max(stack_sample);
                    if from_clock {
                        job.stats.clock_deliveries += 1;
                    }
                    job.stop_cause
                } else {
                    None
                };
                (stop, dead, other, io_first)
            };

            // Perform any maintenance upkeep (deleting dead fibers of other claimed jobs)
            // immediately (§4.7)!
            let did_upkeep = !dead_for_upkeep.is_empty();
            if did_upkeep {
                let deleted = dead_for_upkeep.len();
                for dead_f in dead_for_upkeep {
                    // SAFETY: We are on `scheduler_fiber`; `dead_f` is a dead fiber of this thread.
                    unsafe { DeleteFiber(dead_f as *mut c_void) };
                }
                TICKER_COUNTERS
                    .upkeep_interruptions
                    .fetch_add(1, Ordering::Relaxed);
                let mut inner = shared.lock();
                if let Some(ws) = inner.workers.get_mut(&slot) {
                    ws.live_fibers = ws.live_fibers.saturating_sub(deleted);
                }
                if let Some(job) = inner.jobs.get_mut(&job_id) {
                    job.stats.upkeep_interruptions += 1;
                }
            }

            if observe::admits(observe::Detail::Full) {
                let end_reason =
                    match yield_reason {
                        YieldReason::Completed => stop_cause
                            .map_or(observe::SliceEndReason::Finished, slice_reason_for_stop),
                        YieldReason::Abandon(cause) => slice_reason_for_stop(cause),
                        YieldReason::Park { .. } | YieldReason::Wait { .. } => stop_cause
                            .map_or(observe::SliceEndReason::Parked, slice_reason_for_stop),
                        YieldReason::Preempt => {
                            if let Some(cause) = stop_cause {
                                slice_reason_for_stop(cause)
                            } else if did_upkeep
                                && (!has_other_runnable || slice_budget_start.elapsed() < slice_dur)
                            {
                                observe::SliceEndReason::Upkeep
                            } else {
                                observe::SliceEndReason::Slice
                            }
                        }
                    };
                observe::emit(observe::Record::WorkerSlice(observe::WorkerSlice {
                    job_id,
                    effect_id,
                    start: slice_t0,
                    end: slice_t1,
                    end_reason,
                    ip: sampled_ip,
                }));
            }

            match yield_reason {
                YieldReason::Completed => {
                    // Post-job PS-4 static-data scan in debug builds (§4.5).
                    scan_roc_static_data_for_arena_ptrs();
                    let completed_outcome = if let Some(cause) = stop_cause {
                        JobOutcome::from(cause)
                    } else {
                        JobOutcome::Ok
                    };
                    finalize_owner_completion(
                        &shared,
                        slot,
                        job_id,
                        fiber_raw,
                        stack_sample,
                        completed_outcome,
                        &mut recycled_fibers,
                    );
                    break;
                }
                YieldReason::Abandon(cause) => {
                    finalize_owner_stop(
                        &shared,
                        slot,
                        job_id,
                        fiber_raw,
                        cause,
                        &mut recycled_fibers,
                        false,
                    );
                    break;
                }
                YieldReason::Park { .. } => {
                    if let Some(cause) = stop_cause {
                        finalize_owner_stop(
                            &shared,
                            slot,
                            job_id,
                            fiber_raw,
                            cause,
                            &mut recycled_fibers,
                            false,
                        );
                        break;
                    }
                    // If an early grant arrived while we were switching to `Parked`
                    // (e.g. synchronous claim of a victim or fast async eviction),
                    // consume it immediately and resume the job fiber!
                    let early_grant = {
                        let mut inner = shared.lock();
                        let grant = inner
                            .jobs
                            .get_mut(&job_id)
                            .and_then(|job| job.pending_park_grant.take());
                        if grant.is_none() {
                            if let Some(job) = inner.jobs.get_mut(&job_id) {
                                job.stats.slices += 1;
                                job.phase = JobPhase::Parked;
                            }
                            if let Some(ws) = inner.workers.get_mut(&slot) {
                                ws.running_job = None;
                            }
                        }
                        grant
                    };
                    if let Some(granted) = early_grant {
                        // SAFETY: `run_ptr` is exclusively ours while on scheduler fiber.
                        unsafe {
                            (*run_ptr).park_grant = granted;
                        }
                        continue;
                    }
                    break;
                }
                YieldReason::Wait { seq } => {
                    if let Some(cause) = stop_cause {
                        finalize_owner_stop(
                            &shared,
                            slot,
                            job_id,
                            fiber_raw,
                            cause,
                            &mut recycled_fibers,
                            false,
                        );
                        break;
                    }
                    // SAFETY: `run_ptr` is exclusively ours while on the scheduler fiber.
                    let (latch, gate) =
                        unsafe { (Arc::clone(&(*run_ptr).latch), Arc::clone(&(*run_ptr).gate)) };
                    let parked = gate.enter_wait(job_id, &mut || latch.try_park(seq));
                    drop(gate);
                    drop(latch);
                    match parked {
                        ParkCas::AlreadyFired(FireCause::Wake(_)) => continue,
                        ParkCas::AlreadyFired(FireCause::Stop) => {
                            let cause = {
                                let inner = shared.lock();
                                inner
                                    .jobs
                                    .get(&job_id)
                                    .and_then(|job| job.stop_cause)
                                    .unwrap_or(StopCause::Cancelled)
                            };
                            finalize_owner_stop(
                                &shared,
                                slot,
                                job_id,
                                fiber_raw,
                                cause,
                                &mut recycled_fibers,
                                false,
                            );
                            break;
                        }
                        ParkCas::Parked => {}
                    }
                    // Parked: leave the thread, unless a wake or a stop got
                    // here first.
                    let next = {
                        let mut inner = shared.lock();
                        match inner.jobs.get_mut(&job_id) {
                            Some(job) if job.stop_cause.is_some() => {
                                Err(job.stop_cause.unwrap_or(StopCause::Cancelled))
                            }
                            Some(job) if job.wake_pending => {
                                job.wake_pending = false;
                                Ok(true)
                            }
                            Some(job) => {
                                job.stats.slices += 1;
                                job.phase = JobPhase::Waiting;
                                if let Some(ws) = inner.workers.get_mut(&slot) {
                                    ws.running_job = None;
                                }
                                Ok(false)
                            }
                            None => Ok(false),
                        }
                    };
                    match next {
                        Ok(true) => continue,
                        Ok(false) => break,
                        Err(cause) => {
                            finalize_owner_stop(
                                &shared,
                                slot,
                                job_id,
                                fiber_raw,
                                cause,
                                &mut recycled_fibers,
                                false,
                            );
                            break;
                        }
                    }
                }
                YieldReason::Preempt => {
                    if let Some(cause) = stop_cause {
                        finalize_owner_stop(
                            &shared,
                            slot,
                            job_id,
                            fiber_raw,
                            cause,
                            &mut recycled_fibers,
                            false,
                        );
                        break;
                    }
                    // If this interruption was purely for maintenance upkeep (§4.7, §5.5),
                    // do NOT count it against the running job's slice — resume immediately!
                    if did_upkeep
                        && (!has_other_runnable || slice_budget_start.elapsed() < slice_dur)
                    {
                        continue;
                    }
                    if has_other_runnable
                        && (shared.config.spec_yield_every_tail
                            || io_first
                            || slice_budget_start.elapsed() >= slice_dur)
                    {
                        // End of time slice: pause job and let next runnable job run.
                        let mut inner = shared.lock();
                        if let Some(job) = inner.jobs.get_mut(&job_id) {
                            job.stats.slices += 1;
                            job.phase = JobPhase::Paused;
                        }
                        if let Some(ws) = inner.workers.get_mut(&slot) {
                            ws.running_job = None;
                            ws.runnable.push_back(job_id);
                        }
                        break;
                    }
                    // No waiter or slice remaining: resume same job immediately.
                    if slice_budget_start.elapsed() >= slice_dur {
                        slice_budget_start = Instant::now();
                    }
                }
            }
        }
    }

    // Worker thread shutdown: delete all recycled fibers, release control slot,
    // and convert back to a normal OS thread (§4.2, §4.3).
    let recycled_count = recycled_fibers.len();
    for f in recycled_fibers.drain(..) {
        // SAFETY: Deleting idle recycled fibers owned by this thread.
        unsafe { DeleteFiber(f) };
    }
    {
        let mut inner = shared.lock();
        if let Some(ws) = inner.workers.get_mut(&slot) {
            ws.recycled_fibers = 0;
            ws.live_fibers = ws.live_fibers.saturating_sub(recycled_count);
        }
        inner.workers.remove(&slot);
    }
    CURRENT_SLOT.set(NO_SLOT);
    release_control_slot(slot);
    // SAFETY: Converting this worker thread back from fiber before exit.
    unsafe {
        ConvertFiberToThread();
    }
}

fn finalize_owner_completion(
    shared: &Arc<PoolShared>,
    slot: usize,
    job_id: u64,
    fiber_raw: usize,
    stack_bytes: usize,
    outcome: JobOutcome,
    recycled_fibers: &mut Vec<*mut c_void>,
) {
    // Take RunPart under lock, release outside lock (§4.7 steps 1-5).
    let (run, done) = {
        let mut inner = shared.lock();
        if let Some(ws) = inner.workers.get_mut(&slot) {
            ws.running_job = None;
        }
        let Some(job) = inner.jobs.get_mut(&job_id) else {
            return;
        };
        job.fiber = 0;
        job.stats.slices += 1;
        (job.run.take(), Arc::clone(&job.done))
    };

    let (arena_stats, host_peak, crash_message) =
        run.map(|r| r.release_memory())
            .unwrap_or((ArenaReleaseStats::default(), 0, None));

    // Fiber stack recycling (§4.2): delete if committed stack > 256 KiB, else recycle!
    let mut deleted_for_stack = false;
    if fiber_raw != 0 {
        if stack_bytes > FIBER_RECYCLE_LIMIT_BYTES {
            // SAFETY: We are on `scheduler_fiber`; `fiber_raw` finished normally and
            // grew past the 256 KiB recycle cap.
            unsafe { DeleteFiber(fiber_raw as *mut c_void) };
            deleted_for_stack = true;
        } else {
            recycled_fibers.push(fiber_raw as *mut c_void);
        }
    }

    let (final_stats, on_complete) = {
        let mut inner = shared.lock();
        if let Some(ws) = inner.workers.get_mut(&slot) {
            if deleted_for_stack {
                ws.live_fibers = ws.live_fibers.saturating_sub(1);
                ws.stack_recycled_deletes += 1;
            }
            ws.recycled_fibers = recycled_fibers.len();
        }
        let (stats, cb, remove) = if let Some(job) = inner.jobs.get_mut(&job_id) {
            job.phase = JobPhase::Finished;
            job.stats.outcome = Some(outcome);
            job.stats.arena_peak_usable = arena_stats.peak_usable;
            job.stats.arena_peak_committed = arena_stats.peak_committed;
            job.stats.host_peak = host_peak;
            job.stats.released_usable = arena_stats.usable_live;
            job.stats.released_blocks = arena_stats.block_count;
            job.stats.released_by_claimant = false;
            job.stats.crash_message = crash_message;
            (
                job.stats.clone(),
                job.on_complete.take(),
                job.remove_on_complete,
            )
        } else {
            (JobFinishStats::default(), None, false)
        };
        if remove {
            inner.jobs.remove(&job_id);
        }
        (stats, cb)
    };

    {
        let mut g = done.0.lock().unwrap_or_else(PoisonError::into_inner);
        if g.is_none() {
            *g = Some(final_stats.clone());
            done.1.notify_all();
        }
    }

    if let Some(cb) = on_complete {
        cb(final_stats);
    }
    observe::flush_thread();
}

fn finalize_owner_stop(
    shared: &Arc<PoolShared>,
    slot: usize,
    job_id: u64,
    fiber_raw: usize,
    cause: StopCause,
    _recycled_fibers: &mut Vec<*mut c_void>,
    _unused: bool,
) {
    let (run, done) = {
        let mut inner = shared.lock();
        if let Some(ws) = inner.workers.get_mut(&slot) {
            ws.running_job = None;
        }
        let Some(job) = inner.jobs.get_mut(&job_id) else {
            return;
        };
        job.fiber = 0;
        job.fiber_dead = true;
        job.stats.slices += 1;
        (job.run.take(), Arc::clone(&job.done))
    };

    // Release RunPart outside lock (§4.7 steps 1-5).
    let (arena_stats, host_peak, crash_message) =
        run.map(|r| r.release_memory())
            .unwrap_or((ArenaReleaseStats::default(), 0, None));

    // Always delete an abandoned/evicted fiber (step 7; never recycle).
    if fiber_raw != 0 {
        // SAFETY: We are on `scheduler_fiber` (never current fiber); job is dead.
        unsafe { DeleteFiber(fiber_raw as *mut c_void) };
    }

    let (final_stats, on_complete) = {
        let mut inner = shared.lock();
        if let Some(ws) = inner.workers.get_mut(&slot)
            && fiber_raw != 0
        {
            ws.live_fibers = ws.live_fibers.saturating_sub(1);
        }
        let (stats, cb, remove) = if let Some(job) = inner.jobs.get_mut(&job_id) {
            job.phase = if cause == StopCause::Evicted {
                JobPhase::Evicted
            } else {
                JobPhase::Abandoned
            };
            job.stats.outcome = Some(JobOutcome::from(cause));
            job.stats.arena_peak_usable = arena_stats.peak_usable;
            job.stats.arena_peak_committed = arena_stats.peak_committed;
            job.stats.host_peak = host_peak;
            job.stats.released_usable = arena_stats.usable_live;
            job.stats.released_blocks = arena_stats.block_count;
            job.stats.released_by_claimant = false;
            job.stats.crash_message = crash_message;
            (
                job.stats.clone(),
                job.on_complete.take(),
                job.remove_on_complete,
            )
        } else {
            (JobFinishStats::default(), None, false)
        };
        if remove {
            inner.jobs.remove(&job_id);
        }
        (stats, cb)
    };

    {
        let mut g = done.0.lock().unwrap_or_else(PoisonError::into_inner);
        if g.is_none() {
            *g = Some(final_stats.clone());
            done.1.notify_all();
        }
    }

    if let Some(cb) = on_complete {
        cb(final_stats);
    }
    observe::flush_thread();
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicU64;

    struct FnBody<F: FnMut() + Send>(F);
    impl<F: FnMut() + Send> JobBody for FnBody<F> {
        fn execute(&mut self) {
            (self.0)();
        }
    }

    fn test_pool(workers: usize, tier: Option<PreemptTier>) -> WorkerPool {
        let region = Region::with_size(64 << 20, true).expect("test region");
        WorkerPool::new(WorkerPoolConfig {
            worker_count: workers,
            region: Some(region),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: tier,
            slice_ms: 5,
        })
    }

    /// A gate that grants every request and resumes a woken job at once,
    /// as the coordinator does for a job that waited in its slot.
    struct ResumeGate {
        pool: OnceLock<std::sync::Weak<WorkerPool>>,
    }

    impl GateHook for ResumeGate {
        fn request(&self, _job_id: u64, bytes: usize) -> GateDecision {
            GateDecision::Granted(bytes.max(arena::CREDIT_QUANTUM))
        }

        fn woken(&self, job_id: u64) {
            if let Some(pool) = self.pool.get().and_then(std::sync::Weak::upgrade) {
                let _ = pool.resume_waiting(job_id);
            }
        }
    }

    fn resume_gate(pool: &Arc<WorkerPool>) -> Arc<ResumeGate> {
        let gate = Arc::new(ResumeGate {
            pool: OnceLock::new(),
        });
        let _ = gate.pool.set(Arc::downgrade(pool));
        gate
    }

    /// Two jobs on one worker thread: while one sleeps, the other runs, and
    /// the woken sleeper takes the thread back from it.
    ///
    /// What it proves is an order, not a wall-clock bound: the sleeper never
    /// wakes early, the other job progresses while it sleeps, and the
    /// sleeper resumes while the other job is still computing (a lost wake,
    /// or a wake that waited for the thread to fall idle, would leave the
    /// runner to its cap). How late a wake lands is the crawl benchmark's
    /// to measure (local only, D26): under a full parallel test run on a
    /// loaded machine the OS can leave this thread, or the reactor's,
    /// unscheduled for over a second, which made the old 700 ms bound
    /// flaky.
    #[test]
    fn a_sleeping_job_leaves_its_thread_to_another() {
        let pool = Arc::new(test_pool(1, None));
        let gate = resume_gate(&pool);
        let sleep_for = Duration::from_millis(200);
        let slept = Arc::new(Mutex::new(None::<Duration>));
        let progress_while_asleep = Arc::new(AtomicU64::new(0));
        let asleep = Arc::new(AtomicBool::new(false));
        let woken_while_running = Arc::new(AtomicBool::new(false));

        let slept_t = Arc::clone(&slept);
        let asleep_t = Arc::clone(&asleep);
        let sleeper = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                let t0 = Instant::now();
                asleep_t.store(true, Ordering::Release);
                host_call(|| super::super::waits::sleep_until(t0 + sleep_for))
                    .expect("on a worker job");
                asleep_t.store(false, Ordering::Release);
                host_call(|| *slept_t.lock().unwrap() = Some(t0.elapsed()));
            }),
            None,
            gate.clone(),
        );
        let progress_t = Arc::clone(&progress_while_asleep);
        let asleep_r = Arc::clone(&asleep);
        let slept_r = Arc::clone(&slept);
        let woken_r = Arc::clone(&woken_while_running);
        let runner = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                // Compute until the sleeper has woken and run; the cap only
                // ends a test whose wake was lost.
                let cap = Instant::now() + Duration::from_secs(30);
                while Instant::now() < cap {
                    if asleep_r.load(Ordering::Acquire) {
                        progress_t.fetch_add(1, Ordering::Relaxed);
                    }
                    if host_call(|| slept_r.lock().unwrap().is_some()) {
                        woken_r.store(true, Ordering::Release);
                        break;
                    }
                }
            }),
            None,
            gate,
        );
        let s = sleeper
            .wait_timeout(Duration::from_secs(40))
            .expect("sleeper");
        let r = runner
            .wait_timeout(Duration::from_secs(40))
            .expect("runner");
        assert_eq!(s.outcome, Some(JobOutcome::Ok));
        assert_eq!(r.outcome, Some(JobOutcome::Ok));
        let slept = slept.lock().unwrap().expect("the sleeper woke");
        assert!(slept >= sleep_for, "woke early: {slept:?}");
        assert!(
            woken_while_running.load(Ordering::Acquire),
            "the sleeper did not take the thread back from the running job"
        );
        assert!(
            progress_while_asleep.load(Ordering::Relaxed) > 0,
            "the other job made no progress on the shared thread"
        );
    }

    /// A stop reaches a sleeping job promptly, and a later deadline is a
    /// stale fire.
    #[test]
    fn a_stop_reaches_a_sleeping_job() {
        let pool = Arc::new(test_pool(1, None));
        let gate = resume_gate(&pool);
        let parked = Arc::new(AtomicBool::new(false));
        let parked_t = Arc::clone(&parked);
        let handle = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                parked_t.store(true, Ordering::Release);
                let _ = host_call(|| {
                    super::super::waits::sleep_until(Instant::now() + Duration::from_secs(30))
                });
                unreachable!("a stopped sleeper resumed");
            }),
            None,
            gate,
        );
        let until = Instant::now() + Duration::from_secs(2);
        while (!parked.load(Ordering::Acquire)
            || pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
            && Instant::now() < until
        {
            std::thread::yield_now();
        }
        assert_eq!(pool.job_phase(handle.id()), Some(JobPhase::Waiting));
        let t0 = Instant::now();
        assert!(handle.cancel());
        let stats = handle
            .wait_timeout(Duration::from_secs(2))
            .expect("stopped");
        assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
        assert!(
            t0.elapsed() < Duration::from_millis(100),
            "stop took {:?}",
            t0.elapsed()
        );
    }

    /// A stopped sleeper's deadline leaves the reactor when the job is torn
    /// down, not an hour later when it would fall due, whether the stop
    /// found it parked or still running toward its park.
    #[test]
    fn a_stopped_sleeper_leaves_no_deadline_behind() {
        let pool = Arc::new(test_pool(1, None));
        let gate = resume_gate(&pool);
        for parked in [true, false] {
            let key = Arc::new(AtomicU64::new(0));
            let key_t = Arc::clone(&key);
            let go = Arc::new(AtomicBool::new(parked));
            let go_t = Arc::clone(&go);
            let handle = pool.submit(
                (),
                FnBody(move || {
                    enter_roc();
                    // SAFETY: the active job's own run part, on its fiber.
                    key_t.store(
                        unsafe { (*ACTIVE_JOB.get()).attempt_key },
                        Ordering::Release,
                    );
                    let _ = host_call(|| {
                        let registration = wait_register().expect("on a worker job");
                        super::super::reactor::reactor().add_deadline(
                            WaitToken {
                                attempt: WaitAttempt(registration.attempt_key),
                                seq: registration.seq,
                            },
                            super::super::reactor::deadline_at(
                                Instant::now() + Duration::from_secs(3600),
                            ),
                            registration.job_id,
                            registration.latch,
                            registration.sink,
                        );
                        // Unparked: spin with the wait armed until stopped.
                        while !go_t.load(Ordering::Acquire) {
                            std::hint::spin_loop();
                        }
                        wait_park(registration.seq)
                    });
                    unreachable!("a stopped sleeper resumed");
                }),
                None,
                gate.clone(),
            );
            let until = Instant::now() + Duration::from_secs(5);
            let reactor = super::super::reactor::reactor();
            let held = |key: &AtomicU64| {
                let key = key.load(Ordering::Acquire);
                key != 0 && reactor.holds(key)
            };
            while !held(&key) || (parked && pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
            {
                assert!(Instant::now() < until, "the sleeper never registered");
                std::thread::yield_now();
            }
            assert!(handle.cancel());
            go.store(true, Ordering::Release);
            let stats = handle
                .wait_timeout(Duration::from_secs(5))
                .expect("stopped");
            assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
            assert!(
                !held(&key),
                "the deadline outlived its job (parked: {parked})"
            );
        }
    }

    /// Stopping waiting jobs does no teardown on the caller's thread (which
    /// may be the UI thread) and none on the worker thread: the reaper
    /// releases them and deletes their fibers (W3).
    #[test]
    fn stopping_waiting_jobs_tears_them_down_on_the_reaper() {
        let pool = Arc::new(test_pool(1, None));
        let gate = resume_gate(&pool);
        let torn_down_on = Arc::new(Mutex::new(Vec::new()));
        let mut handles = Vec::new();
        for _ in 0..50 {
            let torn = Arc::clone(&torn_down_on);
            handles.push(pool.submit_with_callback(
                0,
                Some(0),
                (),
                FnBody(move || {
                    enter_roc();
                    let _ = host_call(|| {
                        super::super::waits::sleep_until(Instant::now() + Duration::from_secs(30))
                    });
                }),
                None,
                gate.clone(),
                move |_| torn.lock().unwrap().push(std::thread::current().id()),
            ));
        }
        let until = Instant::now() + Duration::from_secs(5);
        while handles
            .iter()
            .any(|h| pool.job_phase(h.id()) != Some(JobPhase::Waiting))
            && Instant::now() < until
        {
            std::thread::yield_now();
        }
        let fibers_before = pool.live_fiber_count();
        let t0 = Instant::now();
        for handle in &handles {
            assert!(handle.cancel());
        }
        let cancel_took = t0.elapsed();
        for handle in &handles {
            let stats = handle
                .wait_timeout(Duration::from_secs(5))
                .expect("stopped");
            assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
        }
        let reaper = reaper_thread_id().expect("the reaper ran");
        let me = std::thread::current().id();
        let torn = torn_down_on.lock().unwrap();
        assert_eq!(torn.len(), 50);
        assert!(torn.iter().all(|&id| id == reaper && id != me));
        assert!(fibers_before >= 50);
        assert!(
            pool.live_fiber_count() <= fibers_before - 50,
            "fibers not deleted"
        );
        assert!(
            cancel_took < Duration::from_millis(50),
            "cancel took {cancel_took:?}"
        );
    }

    #[test]
    fn startup_self_test_and_pe_sections() {
        let tier = active_tier();
        #[cfg(target_arch = "x86_64")]
        assert!(
            matches!(
                tier,
                PreemptTier::Tier1ApcContext | PreemptTier::Tier3SuspendRedirect
            ),
            "expected Tier 1 or Tier 3 on Windows 11 x64, got {tier:?}"
        );
        // ARM64 probes Tier 1 only when opted in; the hosted ARM64 CI job
        // opts in, so there the probe itself must pass (W7).
        #[cfg(target_arch = "aarch64")]
        if arm64_clock_preemption(std::env::var_os(ARM64_PREEMPT_ENV).as_deref()) {
            assert_eq!(tier, PreemptTier::Tier1ApcContext, "Tier 1 probe failed");
        } else {
            assert_eq!(tier, PreemptTier::SpecCooperative);
        }
        assert!(ip_in_image(
            startup_self_test_and_pe_sections as *const () as usize
        ));
        assert!(!ip_in_image(0));
    }

    /// ARM64 clock preemption stays off unless `ROC_WINDOWS_ARM64_PREEMPT`
    /// is exactly `1` (W7, D27).
    #[test]
    fn arm64_clock_preemption_is_an_explicit_opt_in() {
        use std::ffi::OsStr;
        assert!(!arm64_clock_preemption(None));
        assert!(arm64_clock_preemption(Some(OsStr::new("1"))));
        assert!(!arm64_clock_preemption(Some(OsStr::new("0"))));
        assert!(!arm64_clock_preemption(Some(OsStr::new(""))));
        assert!(!arm64_clock_preemption(Some(OsStr::new("true"))));
    }

    /// `windows-sys`'s ARM64 `CONTEXT` puts `Pc` where `winnt.h` does. The
    /// ARM64 build asserts the same on its own `CONTEXT` at compile time;
    /// this checks the crate's definition from an x64 test run too.
    #[cfg(target_arch = "x86_64")]
    #[test]
    fn arm64_context_layout_matches_winnt() {
        use std::mem::{offset_of, size_of};
        use windows_sys::Win32::System::Diagnostics::Debug::ARM64_NT_CONTEXT;
        assert_eq!(size_of::<ARM64_NT_CONTEXT>(), 0x390);
        assert_eq!(offset_of!(ARM64_NT_CONTEXT, Sp), 0x100);
        assert_eq!(offset_of!(ARM64_NT_CONTEXT, Pc), 0x108);
    }

    /// The TEB helpers read this thread's real stack bounds and fiber.
    #[test]
    fn teb_helpers_read_this_threads_stack_and_fiber() {
        let local = 0u8;
        let here = std::ptr::addr_of!(local) as usize;
        let teb = current_teb();
        assert!(!teb.is_null());
        // SAFETY: The TEB starts with `NT_TIB`, live for this thread.
        let (base, limit) = unsafe {
            let tib = teb.cast::<windows_sys::Win32::System::Kernel::NT_TIB>();
            ((*tib).StackBase as usize, (*tib).StackLimit as usize)
        };
        assert!(
            limit < here && here < base,
            "{limit:#x} < {here:#x} < {base:#x}"
        );
        // Calling the helper can cross a guard page and lower StackLimit.
        // Bracket the call with live reads, then check the now-warm path exactly.
        let committed = current_committed_stack_bytes();
        // SAFETY: This thread still owns the same stack and live NT_TIB.
        let limit_after = unsafe {
            let tib = teb.cast::<windows_sys::Win32::System::Kernel::NT_TIB>();
            std::ptr::addr_of!((*tib).StackLimit).read_volatile() as usize
        };
        let warm = current_committed_stack_bytes();
        assert!((base - limit..=base - limit_after).contains(&committed));
        assert_eq!(warm, base - limit_after);

        let fiber_matches = std::thread::spawn(|| {
            // SAFETY: This new thread is not yet a fiber; it converts back
            // before it exits.
            let fiber = unsafe { ConvertThreadToFiberEx(null(), FIBER_FLAG_FLOAT_SWITCH) };
            assert!(!fiber.is_null());
            let seen = current_fiber();
            // SAFETY: The thread was converted above.
            unsafe { ConvertFiberToThread() };
            seen == fiber
        })
        .join()
        .unwrap();
        assert!(fiber_matches, "current_fiber() is not GetCurrentFiber()");
    }

    #[test]
    fn pure_non_allocating_loop_stopped_promptly_by_tier1_apc() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        let entered = Arc::new(AtomicBool::new(false));
        let entered_t = Arc::clone(&entered);

        let handle = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                entered_t.store(true, Ordering::Release);
                // Pure non-allocating infinite loop with zero host calls!
                let mut acc = 0u64;
                loop {
                    acc = std::hint::black_box(acc.wrapping_add(1));
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );

        let wait_deadline = Instant::now() + Duration::from_secs(2);
        while !entered.load(Ordering::Acquire) && Instant::now() < wait_deadline {
            std::thread::yield_now();
        }
        assert!(entered.load(Ordering::Acquire), "job never entered loop");

        let t0 = Instant::now();
        assert!(handle.cancel());
        let stats = handle
            .wait_timeout(Duration::from_secs(2))
            .expect("non-allocating loop was not stopped by Tier 1 APC");
        let elapsed = t0.elapsed();

        assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
        assert!(
            stats.clock_deliveries >= 1,
            "expected clock delivery, got {stats:?}"
        );
        assert!(
            elapsed < Duration::from_millis(50),
            "Tier 1 cancel took {elapsed:?}, expected < 50 ms"
        );

        // Verify worker thread remains healthy and completes the next job cleanly!
        let next_done = Arc::new(AtomicU64::new(0));
        let next_t = Arc::clone(&next_done);
        let next = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                let mut sum = 0u64;
                for i in 1..=1000u64 {
                    sum = sum.wrapping_add(i);
                }
                next_t.store(sum, Ordering::Release);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let next_stats = next.wait_timeout(Duration::from_secs(2)).expect("next job");
        assert_eq!(next_stats.outcome, Some(JobOutcome::Ok));
        assert_eq!(next_done.load(Ordering::Acquire), 500_500);
    }

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn tier3_suspend_redirect_stops_loop_and_preserves_ymm() {
        let pool = test_pool(1, Some(PreemptTier::Tier3SuspendRedirect));
        let entered = Arc::new(AtomicBool::new(false));
        let entered_t = Arc::clone(&entered);

        // 1. Verify Tier 3 stops a pure non-allocating infinite loop promptly.
        let handle = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                entered_t.store(true, Ordering::Release);
                let mut x = 1u64;
                loop {
                    x = std::hint::black_box(x.wrapping_mul(6364136223846793005).wrapping_add(1));
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let deadline = Instant::now() + Duration::from_secs(2);
        while !entered.load(Ordering::Acquire) && Instant::now() < deadline {
            std::thread::yield_now();
        }
        let t0 = Instant::now();
        assert!(handle.cancel());
        let stats = handle
            .wait_timeout(Duration::from_secs(2))
            .expect("Tier 3 did not stop loop");
        assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
        assert!(stats.clock_deliveries >= 1);
        assert!(
            t0.elapsed() < Duration::from_millis(100),
            "Tier 3 cancel took {:?}",
            t0.elapsed()
        );

        // 2. Verify Tier 3 preserves full 256-bit YMM registers (both volatile ymm0
        //    and high ymm7/ymm15) across multiple preemptions + sibling YMM clobbering!
        if !std::is_x86_feature_detected!("avx2") {
            return;
        }
        let verified = Arc::new(AtomicBool::new(false));
        let verified_t = Arc::clone(&verified);
        let loop_started = Arc::new(AtomicBool::new(false));
        let loop_started_t = Arc::clone(&loop_started);

        let ymm_job = pool.submit(
            (),
            FnBody(move || {
                #[target_feature(enable = "avx")]
                unsafe fn run_ymm_check(started: &AtomicBool) -> bool {
                    let exp0: [u64; 4] = [
                        0x0102_0304_0506_0708,
                        0x090A_0B0C_0D0E_0F10,
                        0xAAAA_BBBB_CCCC_DDDD,
                        0xEEEE_FFFF_1234_5678,
                    ];
                    let exp7: [u64; 4] = [
                        0x1122_3344_5566_7788,
                        0x99AA_BBCC_DDEE_FF00,
                        0xCAFE_BABE_DEAD_BEEF,
                        0x0123_4567_89AB_CDEF,
                    ];
                    let exp15: [u64; 4] = [
                        0xFACE_B00C_1337_C0DE,
                        0x5555_AAAA_3333_CCCC,
                        0xF00D_F00D_BAAD_F00D,
                        0x0BAD_F00D_8765_4321,
                    ];
                    let mut out0 = [0u64; 4];
                    let mut out7 = [0u64; 4];
                    let mut out15 = [0u64; 4];
                    started.store(true, Ordering::Release);
                    // Load YMM0, YMM7, YMM15 with distinct 256-bit patterns, spin ~40M
                    // iterations while Tier 3 interrupts us repeatedly, then verify all three!
                    // SAFETY: AVX is verified above; all arrays are valid 32-byte buffers.
                    unsafe {
                        core::arch::asm!(
                            "vmovdqu ymm0, [{e0}]",
                            "vmovdqu ymm7, [{e7}]",
                            "vmovdqu ymm15, [{e15}]",
                            "mov {cnt}, 40000000",
                            "2:",
                            "dec {cnt}",
                            "jnz 2b",
                            "vmovdqu [{d0}], ymm0",
                            "vmovdqu [{d7}], ymm7",
                            "vmovdqu [{d15}], ymm15",
                            "vzeroupper",
                            e0 = in(reg) exp0.as_ptr(),
                            e7 = in(reg) exp7.as_ptr(),
                            e15 = in(reg) exp15.as_ptr(),
                            d0 = in(reg) out0.as_mut_ptr(),
                            d7 = in(reg) out7.as_mut_ptr(),
                            d15 = in(reg) out15.as_mut_ptr(),
                            cnt = out(reg) _,
                            out("ymm0") _,
                            out("ymm7") _,
                            out("ymm15") _,
                            options(nostack)
                        );
                    }
                    out0 == exp0 && out7 == exp7 && out15 == exp15
                }

                enter_roc();
                // SAFETY: Checked `is_x86_feature_detected!("avx2")` before submitting.
                let ok = unsafe { run_ymm_check(&loop_started_t) };
                verified_t.store(ok, Ordering::Release);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );

        // Wait until the YMM loop is running, then queue a sibling job on the same
        // single-worker pool that clobbers YMM registers, and fire Tier 3 preemptions!
        let start_wait = Instant::now() + Duration::from_secs(2);
        while !loop_started.load(Ordering::Acquire) && Instant::now() < start_wait {
            std::thread::yield_now();
        }
        let clobber = pool.submit(
            (),
            FnBody(|| {
                #[target_feature(enable = "avx")]
                unsafe fn clobber_ymm() {
                    let junk = [0xFFFF_FFFF_FFFF_FFFFu64; 4];
                    // SAFETY: AVX is supported and `junk` is valid.
                    unsafe {
                        core::arch::asm!(
                            "vmovdqu ymm0, [{j}]",
                            "vmovdqu ymm7, [{j}]",
                            "vmovdqu ymm15, [{j}]",
                            "vzeroupper",
                            j = in(reg) junk.as_ptr(),
                            out("ymm0") _,
                            out("ymm7") _,
                            out("ymm15") _,
                            options(nostack)
                        );
                    }
                }
                enter_roc();
                // SAFETY: AVX verified above.
                unsafe { clobber_ymm() };
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );

        // Force multiple slice preemptions on this pool's worker slot.
        let worker_slot = {
            let inner = pool.shared.lock();
            *inner.workers.keys().next().unwrap()
        };
        for _ in 0..8 {
            CONTROL_BLOCKS[worker_slot]
                .want
                .store(true, Ordering::SeqCst);
            signal_ticker();
            std::thread::sleep(Duration::from_millis(2));
        }

        let stats = ymm_job
            .wait_timeout(Duration::from_secs(5))
            .expect("ymm job");
        let _ = clobber.wait_timeout(Duration::from_secs(5));
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        assert!(
            verified.load(Ordering::Acquire),
            "YMM upper half was clobbered across Tier 3 suspend-redirect!"
        );
        assert!(
            stats.clock_deliveries >= 1,
            "expected at least 1 Tier 3 delivery during YMM loop, got {stats:?}"
        );
    }

    #[test]
    fn parked_job_reclaimed_via_claim_within_5ms_while_owner_runs_tight_loop() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        let gate = Arc::new(BudgetGate::park_above(None, 256 << 10));

        // Job 1 allocates ~128 KiB and then parks at the gate!
        let job1 = pool.submit(
            (),
            FnBody(|| {
                host_call(|| {
                    let (p, _) = arena_alloc(64 << 10, 8).expect("first 64 KiB");
                    // SAFETY: Touch pages so they are genuinely committed.
                    unsafe { p.write_bytes(0xAB, 64 << 10) };
                    // Request 512 KiB -> exceeds 256 KiB park threshold -> parks!
                    gate_reserve(512 << 10);
                });
            }),
            None,
            gate,
        );

        // Wait until Job 1 is Parked on our single worker thread.
        let wait_park = Instant::now() + Duration::from_secs(2);
        while pool.job_phase(job1.id()) != Some(JobPhase::Parked) && Instant::now() < wait_park {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(pool.job_phase(job1.id()), Some(JobPhase::Parked));

        // Job 2 takes over the SAME single worker thread and runs a tight non-allocating loop!
        let loop_entered = Arc::new(AtomicBool::new(false));
        let loop_entered_t = Arc::clone(&loop_entered);
        let job2 = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                loop_entered_t.store(true, Ordering::Release);
                let mut acc = 0u64;
                loop {
                    acc = std::hint::black_box(acc.wrapping_add(1));
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let wait_loop = Instant::now() + Duration::from_secs(2);
        while !loop_entered.load(Ordering::Acquire) && Instant::now() < wait_loop {
            std::thread::yield_now();
        }
        assert!(loop_entered.load(Ordering::Acquire));

        // Now stop Job 1 while its owner thread is stuck in Job 2's tight loop!
        // Claim protocol must release Job 1's arena & deliver stats IMMEDIATELY (< 5 ms)!
        let t0 = Instant::now();
        assert!(job1.stop(StopCause::Evicted));
        let stats1 = job1
            .wait_timeout(Duration::from_secs(2))
            .expect("parked job was not stopped via claim");
        let claim_elapsed = t0.elapsed();

        assert_eq!(stats1.outcome, Some(JobOutcome::Evicted));
        assert!(
            stats1.released_by_claimant,
            "expected claimant release while owner was busy"
        );
        assert!(
            stats1.released_usable >= (64 << 10),
            "expected >= 64 KiB released, got {}",
            stats1.released_usable
        );
        assert!(
            claim_elapsed < Duration::from_millis(5),
            "claim took {claim_elapsed:?}, expected < 5 ms"
        );

        // The reaper deleted Job 1's fiber: the owner thread has no upkeep (W3).
        assert!(
            pool.wait_upkeep_drained(Duration::from_millis(200)),
            "owner thread was left fiber deletion upkeep"
        );

        // Stop Job 2 cleanly.
        assert!(job2.cancel());
        let stats2 = job2.wait_timeout(Duration::from_secs(2)).expect("job2");
        assert_eq!(stats2.outcome, Some(JobOutcome::Cancelled));
        assert_eq!(
            stats2.upkeep_interruptions, 0,
            "a stopped job's teardown interrupted the owner thread: {stats2:?}"
        );
    }

    #[test]
    fn fiber_stack_recycling_deletes_fiber_after_deep_recursion() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));

        // 1. Shallow job: fiber should be recycled (kept in recycled_fibers).
        let shallow = pool.submit(
            (),
            FnBody(|| {
                let x = std::hint::black_box([1u8; 64]);
                std::hint::black_box(x);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let s1 = shallow.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(s1.outcome, Some(JobOutcome::Ok));
        assert!(s1.stack_peak <= FIBER_RECYCLE_LIMIT_BYTES);
        assert_eq!(pool.recycled_fiber_count(), 1);
        assert_eq!(pool.stack_recycled_deletes(), 0);

        // 2. Deep recursion job committing > 384 KiB of stack: fiber must be DELETED!
        #[inline(never)]
        fn recurse(depth: usize) -> u8 {
            let mut buf = [0u8; 8192];
            buf[0] = depth as u8;
            buf[4096] = (depth >> 1) as u8;
            let b = std::hint::black_box(&buf);
            if depth == 0 {
                b[0].wrapping_add(b[4096])
            } else {
                b[0].wrapping_add(recurse(depth - 1))
            }
        }
        let deep = pool.submit(
            (),
            FnBody(|| {
                std::hint::black_box(recurse(48)); // 48 * 8 KiB = 384 KiB > 256 KiB!
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let s2 = deep.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(s2.outcome, Some(JobOutcome::Ok));
        assert!(
            s2.stack_peak > FIBER_RECYCLE_LIMIT_BYTES,
            "expected stack_peak > 256 KiB, got {}",
            s2.stack_peak
        );
        assert_eq!(
            pool.stack_recycled_deletes(),
            1,
            "deep fiber should have been deleted rather than recycled"
        );
        assert_eq!(pool.recycled_fiber_count(), 0);
        assert_eq!(pool.live_fiber_count(), 0);
    }

    #[test]
    fn rapid_abandon_soak_returns_fibers_and_arena_to_baseline() {
        let region = Region::with_size(64 << 20, false).expect("soak region");
        let baseline_free = region.stats().free_segments;
        let pool = WorkerPool::new(WorkerPoolConfig {
            worker_count: 2,
            region: Some(Arc::clone(&region)),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: Some(PreemptTier::Tier1ApcContext),
            slice_ms: 5,
        });

        const ROUNDS: usize = 520;
        let mut abandoned = 0usize;
        let mut completed = 0usize;
        for i in 0..ROUNDS {
            let h = pool.submit(
                (),
                FnBody(move || {
                    host_call(|| {
                        if let Ok((p, _)) = arena_alloc(4096, 8) {
                            // SAFETY: Write into freshly allocated arena page.
                            unsafe { p.write_bytes(0x5A, 4096) };
                        }
                    });
                    enter_roc();
                    let mut x = i as u64;
                    // Short or infinite loop alternating so we hit both running and completing abandons.
                    if i % 3 == 0 {
                        loop {
                            x = std::hint::black_box(x.wrapping_add(1));
                        }
                    } else {
                        for _ in 0..5_000 {
                            x = std::hint::black_box(x.wrapping_add(1));
                        }
                    }
                }),
                None,
                Arc::new(BudgetGate::new(None)),
            );
            if i % 3 == 0 || i % 2 == 0 {
                let _ = h.cancel();
            }
            let stats = h
                .wait_timeout(Duration::from_secs(5))
                .expect("soak job hung");
            match stats.outcome {
                Some(JobOutcome::Cancelled) => abandoned += 1,
                Some(JobOutcome::Ok) => completed += 1,
                other => panic!("unexpected soak outcome {other:?}"),
            }
        }
        assert!(abandoned > 150, "expected many abandons, got {abandoned}");
        assert!(completed > 0);
        assert!(pool.wait_upkeep_drained(Duration::from_secs(2)));
        // Live fibers must be at most the recycled idle fibers (<= 1 per worker thread).
        assert_eq!(pool.live_fiber_count(), pool.recycled_fiber_count());
        assert!(pool.live_fiber_count() <= 2);

        drop(pool);
        // Drain segment cache and confirm every single segment returned to region!
        let _ = region.drain_segment_cache();
        assert_eq!(
            region.stats().free_segments,
            baseline_free,
            "arena segments leaked after {ROUNDS} rapid abandons"
        );
    }

    #[test]
    fn spec_mode_runs_deterministically_with_tail_yields() {
        let region = Region::with_size(16 << 20, true).expect("spec region");
        let pool = WorkerPool::new(WorkerPoolConfig {
            worker_count: 1,
            region: Some(region),
            spec_mode: true,
            spec_yield_every_tail: true,
            forced_tier: Some(PreemptTier::SpecCooperative),
            slice_ms: 10,
        });
        let order = Arc::new(Mutex::new(Vec::new()));
        let o1 = Arc::clone(&order);
        let o2 = Arc::clone(&order);

        let j1 = pool.submit(
            (),
            FnBody(move || {
                for step in 0..4 {
                    host_call(|| {
                        o1.lock().unwrap().push((1u8, step));
                    });
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let j2 = pool.submit(
            (),
            FnBody(move || {
                for step in 0..4 {
                    host_call(|| {
                        o2.lock().unwrap().push((2u8, step));
                    });
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let s1 = j1.wait_timeout(Duration::from_secs(2)).unwrap();
        let s2 = j2.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(s1.outcome, Some(JobOutcome::Ok));
        assert_eq!(s2.outcome, Some(JobOutcome::Ok));
        assert_eq!(s1.clock_deliveries, 0);
        assert_eq!(s2.clock_deliveries, 0);
        assert_eq!(order.lock().unwrap().len(), 8);
    }

    #[test]
    fn owned_guard_tracks_balanced_values_and_allows_clean_switch() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        let h = pool.submit(
            (),
            FnBody(|| {
                host_call(|| {
                    {
                        let _g1 = OwnedGuard::new();
                        let _g2 = OwnedGuard::new();
                    }
                    // Both guards dropped before gate_reserve and enter_roc!
                    gate_reserve(PAGE_SIZE);
                });
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let stats = h.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
    }

    #[test]
    fn parked_job_purge_via_claim_returns_free_pages_outside_lock() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        // Park when asking for > 4 MiB.
        let gate: Arc<dyn GateHook> = Arc::new(BudgetGate::park_above(None, 4 << 20));
        let job = pool.submit(
            (),
            FnBody(|| {
                host_call(|| {
                    // Allocate 10 * 64 KiB medium blocks, touch them, and free 8 (512 KiB free
                    // committed pages — below the 1 MiB auto-purge threshold so they remain
                    // committed when the job parks at the gate!).
                    let mut ptrs = Vec::new();
                    for _ in 0..10 {
                        let (p, _) = arena_alloc(64 << 10, 8).expect("64 KiB medium");
                        // SAFETY: Newly allocated 64 KiB medium block.
                        unsafe { p.write_bytes(0xEE, 64 << 10) };
                        ptrs.push(p);
                    }
                    // Keep two blocks alive, free the other 8 (512 KiB).
                    for p in ptrs.drain(2..) {
                        // SAFETY: Live arena block.
                        unsafe {
                            let _ = arena_dealloc(p);
                        }
                    }
                    drop(ptrs);
                    // Now park at gate (0 owned locals).
                    gate_reserve(8 << 20);
                });
            }),
            None,
            Arc::clone(&gate),
        );

        let wait_park = Instant::now() + Duration::from_secs(2);
        while pool.job_phase(job.id()) != Some(JobPhase::Parked) && Instant::now() < wait_park {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(pool.job_phase(job.id()), Some(JobPhase::Parked));

        let purged = pool
            .purge_job(job.id())
            .expect("claim and purge parked job");
        assert!(
            purged >= (512 << 10),
            "expected >= 512 KiB purged from parked job, got {purged}"
        );

        // Resume parked job with granted credit so it finishes cleanly!
        assert!(pool.wake_parked_job(job.id(), 8 << 20));
        let stats = job
            .wait_timeout(Duration::from_secs(2))
            .expect("resumed job");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
    }

    #[test]
    fn host_call_skips_timing_when_observe_off_and_records_ticks_when_observe_on() {
        let _session = crate::observe::tests::session_lock();
        assert!(!observe::on());
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));

        // 1. With observatory off, `host_call` skips per-call QPC timing.
        let unobs = pool.submit(
            (),
            FnBody(|| {
                enter_roc();
                for _ in 0..4 {
                    host_call(|| {
                        std::thread::sleep(Duration::from_millis(1));
                    });
                    std::thread::sleep(Duration::from_millis(1));
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let unobs_stats = unobs.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(unobs_stats.outcome, Some(JobOutcome::Ok));
        assert_eq!(unobs_stats.host_ns, 0);
        assert_eq!(unobs_stats.max_host_call_ns, 0);
        assert_eq!(unobs_stats.max_host_gap_ns, 0);

        // 2. With observatory on, raw ticks accumulate and convert once at slice exit.
        if crate::observe::sqlite::available().is_err() {
            return;
        }
        let dir = crate::observe::tests::Scratch::new("host-call-ticks");
        let path = dir.join("capture.db");
        observe::start(observe::Config::new(path, observe::Detail::Summary)).unwrap();

        let obs = pool.submit(
            (),
            FnBody(|| {
                enter_roc();
                for _ in 0..3 {
                    host_call(|| {
                        std::thread::sleep(Duration::from_millis(2));
                    });
                    std::thread::sleep(Duration::from_millis(2));
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let obs_stats = obs.wait_timeout(Duration::from_secs(2)).unwrap();
        observe::stop(observe::Ending::Normal);

        assert_eq!(obs_stats.outcome, Some(JobOutcome::Ok));
        assert!(
            obs_stats.host_ns >= 3_000_000,
            "expected host_ns >= 3ms, got {}",
            obs_stats.host_ns
        );
        assert!(
            obs_stats.max_host_call_ns >= 1_000_000,
            "expected max_host_call_ns >= 1ms, got {}",
            obs_stats.max_host_call_ns
        );
        assert!(
            obs_stats.max_host_gap_ns >= 1_000_000,
            "expected max_host_gap_ns >= 1ms, got {}",
            obs_stats.max_host_gap_ns
        );
    }

    #[test]
    fn worker_roc_alloc_realloc_dealloc_fast_path_preserves_purge_and_stop_invariants() {
        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        let gate = Arc::new(BudgetGate::new(None));
        let charged_after_purge = Arc::new(AtomicUsize::new(usize::MAX));
        let charged_after_purge_t = Arc::clone(&charged_after_purge);
        let gate_t = Arc::clone(&gate);

        let job = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                // Pure allocs go through `try_worker_roc_alloc` (`CHECK_PURGE = false`).
                let mut ptrs = Vec::with_capacity(24);
                for _ in 0..24 {
                    let p = try_worker_roc_alloc(64 << 10, 16).expect("worker arena alloc");
                    // SAFETY: `p` is a live 64 KiB block in the active arena.
                    unsafe { p.cast::<u8>().write_bytes(0xCD, 64 << 10) };
                    ptrs.push(p);
                }
                // Realloc grows a block cleanly and preserves its bytes.
                let grown = unsafe { try_worker_roc_realloc(ptrs[0], 128 << 10, 16) }
                    .expect("worker arena realloc");
                // SAFETY: First 64 KiB must preserve the written pattern.
                let preserved = unsafe { std::slice::from_raw_parts(grown.cast::<u8>(), 64 << 10) };
                assert!(preserved.iter().all(|&b| b == 0xCD));
                ptrs[0] = grown;

                // Freeing > 1 MiB of medium blocks triggers `CHECK_PURGE = true` tail purge
                // inside `try_worker_roc_dealloc` and credits the gate via `note_decommit`.
                let peak_charged = gate_t.charged();
                for p in ptrs.drain(..) {
                    // SAFETY: Live worker arena block.
                    assert!(unsafe { try_worker_roc_dealloc(p) });
                }
                let after = gate_t.charged();
                assert!(
                    after < peak_charged,
                    "expected dealloc tail purge to reduce gate charge ({peak_charged} -> {after})"
                );
                charged_after_purge_t.store(after, Ordering::Release);
            }),
            None,
            Arc::clone(&gate) as Arc<dyn GateHook>,
        );

        let stats = job.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        assert!(charged_after_purge.load(Ordering::Acquire) < (1 << 20));
    }

    #[test]
    fn without_switch_raises_the_depth_guard_only_on_a_job_fiber() {
        // Off a job fiber it is the identity.
        assert_eq!(without_switch(|| 7), 7);

        let pool = test_pool(1, Some(PreemptTier::Tier1ApcContext));
        let gate = Arc::new(BudgetGate::new(None));
        let depths = Arc::new(Mutex::new(Vec::new()));
        let depths_t = Arc::clone(&depths);
        let job = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                let slot = current_slot();
                let outside = CONTROL_BLOCKS[slot].depth.load(Ordering::SeqCst);
                let inside = without_switch(|| CONTROL_BLOCKS[slot].depth.load(Ordering::SeqCst));
                let after = CONTROL_BLOCKS[slot].depth.load(Ordering::SeqCst);
                depths_t.lock().unwrap().extend([outside, inside, after]);
            }),
            None,
            gate as Arc<dyn GateHook>,
        );
        let stats = job.wait_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        // Roc code runs at depth 0; the guarded free at depth 1; the tail
        // lowers it again.
        assert_eq!(*depths.lock().unwrap(), vec![0, 1, 0]);
    }

    #[test]
    fn shutdown_stops_waiting_jobs_without_hanging() {
        let pool = Arc::new(test_pool(1, None));
        let gate = resume_gate(&pool);
        let parked = Arc::new(AtomicBool::new(false));
        let parked_t = Arc::clone(&parked);
        let handle = pool.submit(
            (),
            FnBody(move || {
                enter_roc();
                parked_t.store(true, Ordering::Release);
                let _ = host_call(|| {
                    super::super::waits::sleep_until(Instant::now() + Duration::from_secs(60))
                });
                unreachable!("a job stopped by shutdown resumed");
            }),
            None,
            gate,
        );
        let until = Instant::now() + Duration::from_secs(2);
        while (!parked.load(Ordering::Acquire)
            || pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
            && Instant::now() < until
        {
            std::thread::yield_now();
        }
        assert_eq!(pool.job_phase(handle.id()), Some(JobPhase::Waiting));

        let (done_tx, done_rx) = std::sync::mpsc::channel();
        let pool_t = Arc::clone(&pool);
        let join = std::thread::spawn(move || {
            pool_t.shutdown();
            let _ = done_tx.send(());
        });
        done_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("WorkerPool::shutdown hung on a JobPhase::Waiting job");
        join.join().unwrap();

        let stats = handle
            .wait_timeout(Duration::from_secs(2))
            .expect("waiting job finished on shutdown");
        assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
    }
}
