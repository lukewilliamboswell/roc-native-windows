//! The observatory: an opt-in recorder that streams what the host does to
//! a SQLite capture. See docs/observatory.adoc.
//!
//! Producers on any thread build a `packet::Record` and call `emit`. When
//! recording is off, `on()` is one relaxed atomic load and `emit` returns
//! at once; producers check `on()` (or `admits`) before computing anything
//! costly for a record. When on, `emit` places the record in its lane:
//! summary records in a shared summary lane that nothing else can fill,
//! detail records in the calling thread's own chunk, without locking.
//! The `roc-observe` writer thread batches both into SQLite transactions,
//! summaries first. When a lane is full, the record is counted as lost
//! and later written as a `gaps` row. See `buffer`.
//!
//! The `trace` family is the capture's ordered record of every crossing
//! between the app and the host: each record takes the next number of one
//! sequence as it enters the summary lane, a lost record leaves a hole in
//! the numbers, and `run.end` is the last. Producers build those records
//! with `trace`; `json` writes their payloads under the session's payload
//! setting.
//!
//! Recording is turned on by `--host-observe[=PATH]` on the app's command
//! line or `ROC_HOST_OBSERVE=1|PATH`, in every build. See `config`.

// Until the hooks land, much of this is unused on Windows too (lib.rs
// already allows it elsewhere).
#![cfg_attr(windows, allow(dead_code))]

pub(crate) mod buffer;
pub(crate) mod config;
pub(crate) mod json;
pub(crate) mod packet;
#[cfg(windows)]
mod sampler;
#[cfg(windows)]
pub(crate) mod sqlite;
#[cfg(windows)]
mod summary;
pub(crate) mod trace;
#[cfg(windows)]
mod writer;

// Producers name these as `observe::Tick` etc.; the hooks that use them
// land after the recorder core.
#[allow(unused_imports)]
pub(crate) use packet::{
    AllocKind, AllocTotal, ArenaReleased, EffectEvent, Family, FindingKind, Input, LogLevel,
    PreemptTicker, Record, ReleasedBy, SliceEndReason, SpanRecord, SpecStep, Sync, Tick, TickKind,
    TraceLevel, Turn, TurnKind, WaitReason, WorkerBudget, WorkerJob, WorkerOutcome, WorkerSlice,
};

pub(crate) use config::Config;

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// How much to record. Each `Family` names the least level it needs.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum Detail {
    Summary = 0,
    Standard = 1,
    Full = 2,
}

impl Detail {
    const ALL: [Detail; 3] = [Detail::Summary, Detail::Standard, Detail::Full];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Detail::Summary => "summary",
            Detail::Standard => "standard",
            Detail::Full => "full",
        }
    }

    pub(crate) fn parse(text: &str) -> Option<Detail> {
        match text {
            "summary" => Some(Detail::Summary),
            "standard" => Some(Detail::Standard),
            "full" => Some(Detail::Full),
            _ => None,
        }
    }
}

static ACTIVE: AtomicBool = AtomicBool::new(false);
static DETAIL: AtomicU8 = AtomicU8::new(Detail::Summary as u8);
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

/// Whether a session is recording. One relaxed load.
#[inline(always)]
pub(crate) fn on() -> bool {
    ACTIVE.load(Ordering::Relaxed)
}

/// Whether a session is recording at `detail` or more.
#[inline(always)]
pub(crate) fn admits(detail: Detail) -> bool {
    on() && DETAIL.load(Ordering::Relaxed) >= detail as u8
}

/// A fresh id for a tick, turn, sync, input or other record that other
/// records refer to. Ids are unique across the process and never 0.
#[inline]
pub(crate) fn next_id() -> u64 {
    NEXT_ID.fetch_add(1, Ordering::Relaxed)
}

/// Record one event, if a session is recording at its family's detail.
#[inline]
pub(crate) fn emit(record: Record) {
    if admits(record.family().detail()) {
        emit_slow(record);
    }
}

#[cold]
fn emit_slow(record: Record) {
    let record = match record {
        Record::Sync(mut sync) if take_sync_mount(sync.id) => {
            sync.full = true;
            Record::SyncMount(sync)
        }
        other => other,
    };
    buffer::emit(&record);
}

/// Hand this thread's partly filled chunk to the writer. The UI thread
/// calls it at the end of each pump tick and worker threads at the end of
/// each job, so records reach the capture within about one tick.
#[inline]
pub(crate) fn flush_thread() {
    if on() {
        flush_alloc_totals();
        buffer::flush_current();
    }
}

/// This thread's Roc allocator accounting.
struct AllocTally {
    /// Since the thread started, for `AllocTotals`.
    bytes: u64,
    calls: u64,
    frees: u64,
    /// Net live-byte delta buffered on this thread before flushing to `LIVE_BYTES`.
    pending_live: i64,
    /// The calls since the last `alloc_totals` record.
    open: packet::AllocTotal,
}

/// Net per-thread live-byte delta threshold before flushing to the process-wide
/// `LIVE_BYTES` atomic. Eliminates cross-core `LOCK XADD` contention on small
/// transient alloc/free churn while flushing immediately on >= 64 KiB swings.
const LIVE_BATCH_BYTES: u64 = 64 * 1024;

thread_local! {
    static CURRENT_TURN: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    static MOUNT_SYNC_ID: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    static ALLOC: std::cell::RefCell<AllocTally> = const {
        std::cell::RefCell::new(AllocTally {
            bytes: 0,
            calls: 0,
            frees: 0,
            pending_live: 0,
            open: packet::AllocTotal::ZERO,
        })
    };
}

/// The live Roc heap: bytes allocated less bytes released, wrapping, read
/// as signed so a free racing its alloc's count never reads as huge.
static LIVE_BYTES: AtomicU64 = AtomicU64::new(0);
static PEAK_LIVE_BYTES: AtomicU64 = AtomicU64::new(0);

/// Allocator calls each `allocations` row stands for at `full` detail:
/// 1 records every call. See `sampled_weight`.
static ALLOC_RATE: AtomicU32 = AtomicU32::new(1);

/// Blocks this large are always recorded, with weight 1: they are few,
/// and one of them sampled or missed would swing an estimate.
pub(crate) const ALLOC_ALWAYS_BYTES: u64 = 64 * 1024;

/// The turn (or worker job) running on this thread, for records such as
/// allocations that cannot name it themselves. 0 outside one.
#[inline]
pub(crate) fn current_turn() -> u64 {
    // A record made while its thread exits finds the cell gone.
    CURRENT_TURN.try_with(std::cell::Cell::get).unwrap_or(0)
}

/// Set the turn running on this thread, returning the previous one so a
/// nested turn can restore it. The allocations of the turn ending are
/// recorded as one `alloc_totals` row.
#[inline]
pub(crate) fn set_current_turn(id: u64) -> u64 {
    if on() {
        flush_alloc_totals();
    }
    CURRENT_TURN.with(|turn| turn.replace(id))
}

/// Mark the currently running native sync on this thread as an initial
/// surface mount. Consumed when that sync's `Record::Sync` is emitted so
/// the `syncs` row records both `is_mount = 1` and `full_sync = 1`.
#[inline]
pub(crate) fn mark_current_sync_mount() {
    if !on() {
        return;
    }
    let id = crate::work::current_sync();
    if id != 0 {
        MOUNT_SYNC_ID.with(|cell| cell.set(id));
    }
}

fn take_sync_mount(sync_id: u64) -> bool {
    MOUNT_SYNC_ID.with(|cell| {
        if sync_id != 0 && cell.get() == sync_id {
            cell.set(0);
            true
        } else {
            false
        }
    })
}

#[inline]
fn flush_live_delta(delta: i64) {
    if delta == 0 {
        return;
    }
    let live = LIVE_BYTES
        .fetch_add(delta as u64, Ordering::Relaxed)
        .wrapping_add(delta as u64);
    if delta > 0 && (live as i64) > PEAK_LIVE_BYTES.load(Ordering::Relaxed) as i64 {
        PEAK_LIVE_BYTES.fetch_max(live, Ordering::Relaxed);
    }
}

fn flush_thread_live_bytes() {
    let pending = ALLOC
        .try_with(|tally| {
            tally
                .try_borrow_mut()
                .map_or(0, |mut t| std::mem::replace(&mut t.pending_live, 0))
        })
        .unwrap_or(0);
    flush_live_delta(pending);
}

/// Record the calls since this thread's last `alloc_totals` row, if any.
fn flush_alloc_totals() {
    let flushed = ALLOC.try_with(|tally| {
        let Ok(mut tally) = tally.try_borrow_mut() else {
            return (0i64, None);
        };
        let pending = std::mem::replace(&mut tally.pending_live, 0);
        let open = (tally.open.calls() > 0).then(|| std::mem::take(&mut tally.open));
        (pending, open)
    });
    if let Ok((pending, open)) = flushed {
        flush_live_delta(pending);
        if let Some(mut total) = open {
            total.end = crate::work::ticks();
            emit(Record::AllocTotal(total));
        }
    }
}

/// Allocation totals: this thread's bytes and calls since it started, and
/// the process's live and peak Roc heap bytes. Only counted while
/// recording, so differences are meaningful within a session.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct AllocTotals {
    pub(crate) bytes: u64,
    pub(crate) calls: u64,
    pub(crate) frees: u64,
    pub(crate) live: u64,
    pub(crate) peak: u64,
}

impl AllocTotals {
    pub(crate) fn now() -> Self {
        let (bytes, calls, frees) = ALLOC
            .try_with(|tally| {
                tally
                    .try_borrow()
                    .map_or((0, 0, 0), |t| (t.bytes, t.calls, t.frees))
            })
            .unwrap_or_default();
        let (live, peak) = roc_heap();
        AllocTotals {
            bytes,
            calls,
            frees,
            live,
            peak,
        }
    }

    /// This thread's bytes and calls since `start`; live and peak as now.
    pub(crate) fn since(start: AllocTotals) -> Self {
        let now = Self::now();
        AllocTotals {
            bytes: now.bytes.wrapping_sub(start.bytes),
            calls: now.calls.wrapping_sub(start.calls),
            frees: now.frees.wrapping_sub(start.frees),
            live: now.live,
            peak: now.peak,
        }
    }
}

/// The live Roc heap and its peak, in bytes, while recording.
pub(crate) fn roc_heap() -> (u64, u64) {
    flush_thread_live_bytes();
    let live = (LIVE_BYTES.load(Ordering::Relaxed) as i64).max(0) as u64;
    (live, PEAK_LIVE_BYTES.load(Ordering::Relaxed))
}

/// Set how many allocator calls each `allocations` row stands for.
pub(crate) fn set_alloc_sample(rate: u32) {
    ALLOC_RATE.store(rate.max(1), Ordering::Relaxed);
}

/// How many calls a block of `bytes` at `address` stands for in the
/// `allocations` rows: 1 when every call is recorded or the block is
/// large, the sampling rate when its address is in the sample, else 0.
///
/// The sample is chosen by a hash of the address, so a block's alloc,
/// its reallocs and its free are all in it or all out of it. Summing
/// `weight * bytes` over sampled blocks therefore estimates the whole
/// heap without bias, and an unmatched alloc is a survivor, not a
/// sampling artefact.
#[inline]
pub(crate) fn sampled_weight(address: u64, bytes: u64) -> u32 {
    let rate = ALLOC_RATE.load(Ordering::Relaxed);
    if rate <= 1 || bytes >= ALLOC_ALWAYS_BYTES {
        return 1;
    }
    // Blocks are 16-byte aligned; Fibonacci hashing spreads the rest.
    let hash = (address >> 4).wrapping_mul(0x9e37_79b9_7f4a_7c15) >> 32;
    if hash < (1u64 << 32) / u64::from(rate) {
        rate
    } else {
        0
    }
}

const _: () = {
    assert!(packet::ALLOC_CLASSES[0] == 64);
    assert!(packet::ALLOC_CLASSES[1] == 1024);
    assert!(packet::ALLOC_CLASSES[2] == 64 * 1024);
    assert!(packet::ALLOC_CLASSES[3] == 1024 * 1024);
    assert!(packet::ALLOC_CLASSES[4] == u64::MAX);
};

#[inline(always)]
fn alloc_class_index(bytes: u64) -> usize {
    if bytes <= 64 {
        0
    } else if bytes <= 1024 {
        1
    } else if bytes <= 64 * 1024 {
        2
    } else if bytes <= 1024 * 1024 {
        3
    } else {
        4
    }
}

#[cold]
fn note_alloc_sampled(
    kind: AllocKind,
    address: u64,
    prior_address: u64,
    bytes: u64,
    prior_bytes: u64,
) {
    let (weight, prior_weight) = match kind {
        AllocKind::Alloc => (sampled_weight(address, bytes), 0),
        AllocKind::Free => (0, sampled_weight(address, prior_bytes)),
        AllocKind::Realloc => (
            sampled_weight(address, bytes),
            sampled_weight(prior_address, prior_bytes),
        ),
    };
    if weight != 0 || prior_weight != 0 {
        emit_slow(Record::Allocation {
            at: crate::work::ticks(),
            kind,
            address,
            prior_address,
            bytes,
            prior_bytes,
            turn: current_turn(),
            weight,
            prior_weight,
        });
    }
}

/// Note one Roc allocator call. The allocator calls this only when `on()`.
/// `bytes` is the new size (0 for a free) and `prior_bytes` the old size
/// (0 for an alloc). Every call counts toward the thread's `alloc_totals`
/// and the live heap; at full detail a sampled call also records an
/// `allocations` row.
#[inline]
pub(crate) fn note_alloc(
    kind: AllocKind,
    address: u64,
    prior_address: u64,
    bytes: u64,
    prior_bytes: u64,
) {
    let delta = (bytes as i64).wrapping_sub(prior_bytes as i64);
    let mut flush_delta = delta;
    let _ = ALLOC.try_with(|tally| {
        let Ok(mut tally) = tally.try_borrow_mut() else {
            return;
        };
        let tally = &mut *tally;
        let open = &mut tally.open;
        if open.calls() == 0 {
            open.turn = current_turn();
            open.start = crate::work::ticks();
        }
        match kind {
            AllocKind::Free => {
                tally.frees = tally.frees.wrapping_add(1);
                open.frees += 1;
            }
            AllocKind::Alloc | AllocKind::Realloc => {
                tally.calls = tally.calls.wrapping_add(1);
                tally.bytes = tally.bytes.wrapping_add(bytes);
                if kind == AllocKind::Alloc {
                    open.allocs += 1;
                } else {
                    open.reallocs += 1;
                }
                open.classes[alloc_class_index(bytes)] += 1;
            }
        }
        open.allocated_bytes += bytes;
        open.released_bytes += prior_bytes;
        let next_pending = tally.pending_live.wrapping_add(delta);
        if next_pending.unsigned_abs() >= LIVE_BATCH_BYTES {
            tally.pending_live = 0;
            flush_delta = next_pending;
        } else {
            tally.pending_live = next_pending;
            flush_delta = 0;
        }
    });
    if flush_delta != 0 {
        flush_live_delta(flush_delta);
    }
    if admits(Detail::Full) {
        note_alloc_sampled(kind, address, prior_address, bytes, prior_bytes);
    }
}

/// Note a wholesale worker arena release: atomically subtract `usable_bytes`
/// from `LIVE_BYTES` (wrapping) so the global live heap counter stays exact
/// without synthesising per-block free rows, and emit one `arena_released`
/// record.
pub(crate) fn note_arena_released(job_id: u64, usable_bytes: u64, blocks: u64) {
    if !on() {
        return;
    }
    flush_thread_live_bytes();
    if usable_bytes != 0 {
        LIVE_BYTES.fetch_sub(usable_bytes, Ordering::Relaxed);
    }
    emit(Record::ArenaReleased(ArenaReleased {
        at: crate::work::ticks(),
        job_id,
        usable_bytes,
        blocks,
    }));
}

/// Live queue depths, read by the writer for each `samples` row. Producers
/// keep them up to date whether or not a session is recording (a relaxed
/// store each).
pub(crate) struct Gauges {
    pub(crate) effects_queued: AtomicU64,
    pub(crate) workers_running: AtomicU64,
    pub(crate) raster_backlog: AtomicU64,
    pub(crate) storage_queued: AtomicU64,
}

pub(crate) static GAUGES: Gauges = Gauges {
    effects_queued: AtomicU64::new(0),
    workers_running: AtomicU64::new(0),
    raster_backlog: AtomicU64::new(0),
    storage_queued: AtomicU64::new(0),
};

/// How the app is ending, for `metadata.final_state`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Ending {
    /// The message loop returned.
    Normal,
    /// The app is restarting for a development reload.
    Reload,
    /// `roc_crashed`, or a host panic.
    Crashed,
}

impl Ending {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Ending::Normal => "normal",
            Ending::Reload => "reload",
            Ending::Crashed => "crashed",
        }
    }

    /// What the trace's `run.end` record says when the caller knows no
    /// more than this.
    fn run_end(self) -> RunEnd {
        match self {
            Ending::Normal => RunEnd::exit(None, "closed"),
            Ending::Reload => RunEnd::exit(None, "reload"),
            Ending::Crashed => RunEnd::crash(None, "crash"),
        }
    }
}

/// What the trace's `run.end` record says of how the run ended: `ending`
/// is `exit` for a run that stopped in the ordinary way, `interrupted` for
/// one its driver stopped, `error` for one the host gave up on and `crash`
/// for a crash the host caught. `exit_code` is the process's exit status
/// where the host knows it, and `reason` names what brought the end about.
/// docs/observatory.adoc lists each one the host writes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct RunEnd {
    ending: &'static str,
    exit_code: Option<i32>,
    reason: &'static str,
}

impl RunEnd {
    pub(crate) fn exit(exit_code: Option<i32>, reason: &'static str) -> RunEnd {
        RunEnd {
            ending: "exit",
            exit_code,
            reason,
        }
    }

    pub(crate) fn interrupted(exit_code: Option<i32>, reason: &'static str) -> RunEnd {
        RunEnd {
            ending: "interrupted",
            exit_code,
            reason,
        }
    }

    pub(crate) fn error(exit_code: Option<i32>, reason: &'static str) -> RunEnd {
        RunEnd {
            ending: "error",
            exit_code,
            reason,
        }
    }

    pub(crate) fn crash(exit_code: Option<i32>, reason: &'static str) -> RunEnd {
        RunEnd {
            ending: "crash",
            exit_code,
            reason,
        }
    }

    /// The record's payload. Never user data: written at every payload
    /// setting. `exit_code` is left out when the host does not know it.
    fn payload(self) -> json::Object {
        let object = json::Object::with(json::Payloads::None).text("ending", self.ending);
        let object = match self.exit_code {
            Some(code) => object.int("exit_code", code.into()),
            None => object,
        };
        object.text("reason", self.reason)
    }
}

/// Name the calling thread's `threads` row. The host calls it with "ui"
/// on the thread that runs the message loop; other threads are named
/// after their std thread name.
pub(crate) fn name_thread(name: &'static str) {
    buffer::name_current(name);
}

/// The running session's capture file, if one is recording.
pub(crate) fn capture_path() -> Option<PathBuf> {
    session().as_ref().map(|session| session.path.clone())
}

/// The writer stops every producer: on a SQLite failure, or when the
/// capture reaches its size cap.
fn halt() {
    ACTIVE.store(false, Ordering::Release);
}

/// The writer sheds detail families once the capture nears its size cap.
fn limit_detail() {
    DETAIL.store(Detail::Summary as u8, Ordering::Relaxed);
}

struct Session {
    shared: Arc<buffer::Shared>,
    path: PathBuf,
    #[cfg(windows)]
    writer: writer::Running,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

fn session() -> MutexGuard<'static, Option<Session>> {
    SESSION.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Start a session with `config`, returning the capture path. The file,
/// schema and start metadata are written before this returns, so any
/// failure is reported here and nothing is left recording.
#[cfg(windows)]
pub(crate) fn start(config: Config) -> Result<PathBuf, String> {
    let mut current = session();
    if current.is_some() {
        return Err("a session is already recording".into());
    }
    let shared = Arc::new(buffer::Shared::with_wait(
        config.chunks(),
        config.wait_when_full,
    ));
    let path = config.path.clone();
    let detail = config.detail;
    let alloc_sample = config.alloc_sample;
    let (level, payloads) = (config.trace, config.payloads);
    let writer = writer::spawn(config, shared.clone())?;
    buffer::install(shared.clone());
    trace::set_level(level);
    json::set_payloads(payloads);
    DETAIL.store(detail as u8, Ordering::Relaxed);
    set_alloc_sample(alloc_sample);
    ACTIVE.store(true, Ordering::Release);
    *current = Some(Session {
        shared,
        path: path.clone(),
        writer,
    });
    Ok(path)
}

#[cfg(not(windows))]
pub(crate) fn start(config: Config) -> Result<PathBuf, String> {
    let _ = config;
    Err("the observatory records only on Windows".into())
}

/// Start recording if the command line or environment asks for it.
/// Called once on the UI thread before the app mounts. A recorder that
/// cannot start prints one line to stderr and the app runs unrecorded.
pub(crate) fn start_from_environment() {
    match config::from_environment().and_then(|config| config.map(start).transpose()) {
        Ok(None) => {}
        Ok(Some(path)) => eprintln!(
            "roc-native-windows: observatory recording to {} ({}; trace {}, payloads {})",
            path.display(),
            Detail::ALL[usize::from(DETAIL.load(Ordering::Relaxed))].name(),
            trace::level().name(),
            json::payloads().name()
        ),
        Err(error) => eprintln!("roc-native-windows: observatory not recording: {error}"),
    }
}

/// Finish the session: flush every thread's chunk that can be reached,
/// drain the writer (at most about two seconds), and write
/// `recorder_health`, `measurement_status` and the final metadata.
/// Idempotent, and safe to call from a crash path on any thread.
pub(crate) fn stop(ending: Ending) {
    stop_as(ending, ending.run_end());
}

/// As `stop`, saying in the trace's `run.end` record how the run ended.
pub(crate) fn stop_as(ending: Ending, end: RunEnd) {
    let Some(session) = session().take() else {
        return;
    };
    // The trace's last record. A recorder that halted (its size cap, or a
    // SQLite failure) writes none: that trace was cut short.
    if on() {
        trace::point("run.end").payload(end.payload()).emit_last();
    }
    ACTIVE.store(false, Ordering::Release);
    // Other threads' unflushed chunks cannot be reached from here; the
    // writer counts them as lost.
    buffer::flush_current();
    session.shared.request_stop(ending);
    #[cfg(windows)]
    {
        use std::time::Duration;
        /// How long a crashing app waits for the writer before it exits.
        /// Committed batches are readable either way (WAL).
        const CRASH_DRAIN: Duration = Duration::from_secs(2);
        /// How long an app that is closing waits for the writer to drain
        /// a burst still in the buffer, after `CRASH_DRAIN`. Recording is
        /// opt-in, and an unfinished capture cannot say what it lost.
        const CLOSE_DRAIN: Duration = Duration::from_secs(60);
        let writer = session.writer;
        let path = &session.path;
        // A stop on the writer thread itself (a panic there) cannot wait.
        let summary = if std::thread::current().id() == writer.id {
            None
        } else {
            let mut done = writer.done.recv_timeout(CRASH_DRAIN);
            if done.is_err() && ending != Ending::Crashed {
                let buffered = session.shared.in_use() * buffer::CHUNK_BYTES;
                eprintln!(
                    "roc-native-windows: observatory still writing about {} MiB of records",
                    buffered.div_ceil(1 << 20)
                );
                done = writer.done.recv_timeout(CLOSE_DRAIN);
            }
            match done {
                Ok(summary) => {
                    let _ = writer.thread.join();
                    Some(summary)
                }
                Err(_) => None,
            }
        };
        // stderr, never stdout: the spec runner reads stdout's last line.
        match summary {
            Some(Some(summary)) => eprintln!("{summary}"),
            Some(None) => eprintln!(
                "roc-native-windows: observatory saved {} (it could not be summarized)",
                path.display()
            ),
            None => eprintln!(
                "roc-native-windows: observatory stopped before its writer finished; \
                 batches written so far are in {}",
                path.display()
            ),
        }
    }
    buffer::uninstall(session.shared.generation);
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::work::{Span, micros, ticks};

    /// A folder under %TEMP% that is removed when dropped, even when the
    /// test fails. Captures opened in it must be dropped first.
    pub(crate) struct Scratch(PathBuf);

    impl Scratch {
        pub(crate) fn new(label: &str) -> Scratch {
            static NEXT: AtomicU64 = AtomicU64::new(0);
            let path = std::env::temp_dir().join(format!(
                "roc-observe-{label}-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            Scratch(path)
        }
    }

    impl std::ops::Deref for Scratch {
        type Target = std::path::Path;

        fn deref(&self) -> &std::path::Path {
            &self.0
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// Guard for `session_lock()` that stops any active observatory session on
    /// drop, so a panic in one test never leaves a session running for others.
    pub(crate) struct SessionLockGuard(#[allow(dead_code)] MutexGuard<'static, ()>);

    impl Drop for SessionLockGuard {
        fn drop(&mut self) {
            if on() {
                stop(Ending::Normal);
            }
        }
    }

    /// Sessions are process-wide: tests that start one, or install a
    /// pool, hold this lock.
    pub(crate) fn session_lock() -> SessionLockGuard {
        static LOCK: Mutex<()> = Mutex::new(());
        SessionLockGuard(LOCK.lock().unwrap_or_else(PoisonError::into_inner))
    }

    #[test]
    fn observe_off_costs_little() {
        let _session = session_lock();
        assert!(!on());
        const N: u64 = 1_000_000;
        let begin = ticks();
        for n in 0..N {
            emit(Record::Span(SpanRecord {
                span: Span::Apply,
                start: std::hint::black_box(n),
                end: n,
                depth: 0,
                arg: n,
            }));
        }
        let per_emit_ns = micros(ticks() - begin) * 1000 / N;
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("one emit with recording off costs {per_emit_ns} ns");
        }
        assert!(per_emit_ns < 100, "an idle emit cost {per_emit_ns} ns");
    }

    /// The sample is a fixed share of addresses, the same for every call
    /// on one block, and large blocks are always in it.
    #[test]
    fn allocation_sampling_keeps_blocks_whole() {
        let _session = session_lock();
        set_alloc_sample(64);
        let mut seed = 0x2545_f491_4f6c_dd1du64;
        let mut sampled = 0u64;
        const N: u64 = 1_000_000;
        for _ in 0..N {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            let address = seed & 0x7fff_ffff_fff0;
            let weight = sampled_weight(address, 48);
            assert!(weight == 0 || weight == 64);
            assert_eq!(sampled_weight(address, 32), weight, "one block, one answer");
            assert_eq!(sampled_weight(address, ALLOC_ALWAYS_BYTES), 1);
            sampled += u64::from(weight != 0);
        }
        let share = sampled as f64 / N as f64;
        assert!((share * 64.0 - 1.0).abs() < 0.05, "sampled {share}");
        set_alloc_sample(1);
        assert_eq!(sampled_weight(0x1230, 16), 1);
    }

    #[test]
    fn stopping_without_a_session_does_nothing() {
        let _session = session_lock();
        stop(Ending::Normal);
        assert!(!on());
        assert_eq!(capture_path(), None);
    }

    #[cfg(windows)]
    mod sessions {
        use super::super::*;
        use super::{Scratch, session_lock};
        use crate::observe::packet::tests::every_record;
        use crate::observe::sqlite::{self, Db};
        use std::path::Path;

        fn scratch(name: &str) -> Option<Scratch> {
            if let Err(error) = sqlite::available() {
                eprintln!("skipping: {error}");
                return None;
            }
            Some(Scratch::new(name))
        }

        fn count(db: &Db, sql: &str) -> i64 {
            db.query_i64(sql).unwrap().unwrap()
        }

        fn meta(db: &Db, key: &str) -> String {
            let rows = db
                .query_rows(
                    &format!("SELECT value FROM metadata WHERE key = '{key}'"),
                    1,
                )
                .unwrap();
            rows[0][0].clone().unwrap()
        }

        fn reopen(path: &Path) -> Db {
            Db::open(path, sqlite::OPEN_READWRITE).unwrap()
        }

        /// `every_record`'s records with fresh ids, so rounds do not
        /// collide, and without the buffer-only thread record.
        fn round() -> Vec<Record> {
            let tick = next_id();
            let sync = next_id();
            let turn = next_id();
            every_record()
                .into_iter()
                .filter_map(|record| {
                    Some(match record {
                        Record::Thread { .. } => return None,
                        Record::Tick(tick_record) => Record::Tick(Tick {
                            id: next_id(),
                            ..tick_record
                        }),
                        Record::Turn(turn_record) => Record::Turn(Turn {
                            id: turn,
                            tick,
                            ..turn_record
                        }),
                        Record::Sync(sync_record) => Record::Sync(Sync {
                            id: sync,
                            tick,
                            ..sync_record
                        }),
                        Record::SyncWork { op, count, .. } => Record::SyncWork { sync, op, count },
                        Record::Command {
                            opcode,
                            count,
                            bytes,
                            ..
                        } => Record::Command {
                            turn,
                            opcode,
                            count,
                            bytes,
                        },
                        Record::Input(input) => Record::Input(Input {
                            id: next_id(),
                            ..input
                        }),
                        other => other,
                    })
                })
                .collect()
        }

        #[test]
        fn a_session_records_every_thread_and_closes_cleanly() {
            let _session = session_lock();
            let Some(dir) = scratch("session") else {
                return;
            };
            let path = dir.join("capture.db");
            let config = Config::new(path.clone(), Detail::Full);
            assert_eq!(start(config.clone()), Ok(path.clone()));
            assert!(on() && admits(Detail::Full));
            assert_eq!(capture_path(), Some(path.clone()));
            assert!(start(config).is_err(), "a second session started");

            const THREADS: usize = 4;
            const ROUNDS: usize = 200;
            let per_round = round();
            let workers: Vec<_> = (0..THREADS)
                .map(|n| {
                    std::thread::Builder::new()
                        .name(format!("observe-test-{n}"))
                        .spawn(move || {
                            for _ in 0..ROUNDS {
                                for record in round() {
                                    emit(record);
                                }
                            }
                            // Odd threads leave their chunk for thread exit.
                            if n % 2 == 0 {
                                flush_thread();
                            }
                        })
                        .unwrap()
                })
                .collect();
            for worker in workers {
                worker.join().unwrap();
            }
            // Let the sampler see the workers exit.
            std::thread::sleep(std::time::Duration::from_millis(300));
            stop(Ending::Normal);
            assert!(!on());
            assert_eq!(capture_path(), None);
            stop(Ending::Normal);
            emit(Record::Log {
                at: 0,
                level: LogLevel::Notice,
                text: "late".into(),
            });

            let db = reopen(&path);
            let mine = "thread_id IN (SELECT id FROM threads WHERE name LIKE 'observe-test-%')";
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM threads WHERE name LIKE 'observe-test-%'"
                ),
                THREADS as i64
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM threads WHERE name = 'roc-observe'"
                ),
                1
            );
            assert_eq!(
                count(&db, "SELECT count(*) FROM threads WHERE os_tid = 0"),
                0
            );
            let expected = |family: Family| {
                (per_round
                    .iter()
                    .filter(|record| record.family() == family)
                    .count()
                    * THREADS
                    * ROUNDS) as i64
            };
            for (table, family) in [
                ("ticks", Family::Tick),
                ("turns", Family::Turn),
                ("syncs", Family::Sync),
                ("logs", Family::Log),
                ("spans", Family::Span),
                ("input", Family::Input),
                ("messages", Family::Message),
                ("native_calls", Family::NativeCall),
                ("allocations", Family::Allocation),
                ("alloc_totals", Family::AllocTotal),
                ("worker_jobs", Family::WorkerJob),
                ("worker_slices", Family::WorkerSlice),
                ("preempt_ticker", Family::PreemptTicker),
                ("worker_budget", Family::WorkerBudget),
                ("arena_released", Family::ArenaReleased),
            ] {
                assert_eq!(
                    count(&db, &format!("SELECT count(*) FROM {table} WHERE {mine}")),
                    expected(family),
                    "{table}"
                );
            }
            for (table, family) in [
                ("findings", Family::Finding),
                ("sync_work", Family::SyncWork),
                ("commands", Family::Command),
                ("spec_steps WHERE spec = 'todos'", Family::SpecStep),
            ] {
                assert!(
                    count(&db, &format!("SELECT count(*) FROM {table}")) >= expected(family),
                    "{table}"
                );
            }
            assert!(
                count(&db, "SELECT count(*) FROM spec_step_work") >= expected(Family::SpecStep) * 2
            );
            // The trace: every record numbered once, in one sequence with
            // no hole, ending with `run.end`.
            let traced = expected(Family::Trace);
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM trace WHERE thread IN \
                     (SELECT id FROM threads WHERE name LIKE 'observe-test-%')"
                ),
                traced
            );
            assert_eq!(count(&db, "SELECT min(seq) FROM trace"), 1);
            assert_eq!(
                count(&db, "SELECT max(seq) FROM trace"),
                count(&db, "SELECT count(*) FROM trace")
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM trace WHERE name = 'run.end' AND phase = 'point' \
                     AND payload = '{\"ending\":\"exit\",\"reason\":\"closed\"}' \
                     AND seq = (SELECT max(seq) FROM trace)"
                ),
                1
            );
            assert_eq!(
                meta(&db, "trace_last_seq"),
                count(&db, "SELECT max(seq) FROM trace").to_string()
            );
            // One thread's numbers rise in the order it emitted.
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM (SELECT name, lag(name) OVER \
                     (PARTITION BY thread ORDER BY seq) AS before FROM trace) \
                     WHERE name = 'list.action' AND before <> 'effect.run'"
                ),
                0
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM trace WHERE scope = 'app' AND name = 'list.action' \
                     AND json_extract(payload, '$.Add') = 'R\u{e9}sum\u{e9}'"
                ),
                traced / 3
            );
            assert_eq!(
                count(&db, "SELECT count(*) FROM trace WHERE span IS NULL"),
                1,
                "only run.end has no span here"
            );
            // The effects view reads the host's effect records back.
            assert_eq!(
                count(&db, &format!("SELECT count(*) FROM effects WHERE {mine}")),
                traced * 2 / 3
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM effects WHERE event = 'completed' \
                     AND outcome = 'partial-read'"
                ),
                traced / 3
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM effects WHERE event = 'timed-out' AND turn_id = 63"
                ),
                traced / 3
            );
            let trace_meta = db
                .query_rows("SELECT key, value FROM trace_meta ORDER BY key", 2)
                .unwrap();
            let trace_meta: Vec<(String, String)> = trace_meta
                .into_iter()
                .map(|row| (row[0].clone().unwrap(), row[1].clone().unwrap()))
                .collect();
            let value = |key: &str| {
                trace_meta
                    .iter()
                    .find(|(name, _)| name == key)
                    .map(|(_, value)| value.as_str())
                    .unwrap_or_else(|| panic!("trace_meta has no {key}"))
            };
            assert_eq!(value("trace_version"), "2");
            assert_eq!(value("detail"), "boundary");
            assert_eq!(value("payloads"), "none");
            assert_eq!(value("full_buffer"), "drop");
            assert_eq!(value("driver"), "live");
            assert_eq!(value("host_os"), "windows");
            assert_eq!(value("host_build"), env!("CARGO_PKG_VERSION"));
            // Only what the run was: whether the trace is whole is one row
            // of `trace_integrity`.
            assert_eq!(value("payload_encoding"), "json");
            assert_eq!(trace_meta.len(), 10, "{trace_meta:?}");
            assert_eq!(
                db.query_rows("SELECT records, lost, ended FROM trace_integrity", 3)
                    .unwrap(),
                [[
                    Some(meta(&db, "trace_last_seq")),
                    Some("0".to_owned()),
                    Some("1".to_owned())
                ]]
            );
            assert!(!value("app").is_empty());
            assert!(value("app_build").starts_with("fx64-"), "{trace_meta:?}");
            assert_eq!(
                count(&db, &format!("SELECT count(*) FROM gaps WHERE {mine}")),
                0
            );
            assert!(count(&db, "SELECT count(*) FROM samples") >= 2);
            // Samples say what holds the process's memory.
            assert!(
                count(
                    &db,
                    "SELECT count(*) FROM samples WHERE recorder_bytes > 0 AND threads_live > 0"
                ) > 0
            );
            // Exited workers are marked, and sampled no more after.
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM threads WHERE name LIKE 'observe-test-%' \
                     AND exited_ns IS NOT NULL"
                ),
                THREADS as i64
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM thread_samples ts JOIN samples s ON s.id = ts.sample_id \
                     JOIN threads t ON t.id = ts.thread_id WHERE s.ts_ns > t.exited_ns"
                ),
                0
            );
            assert!(
                count(
                    &db,
                    &format!("SELECT count(*) FROM thread_samples WHERE {mine}")
                ) > 0
            );
            assert!(
                db.query_rows("PRAGMA foreign_key_check", 4)
                    .unwrap()
                    .is_empty()
            );

            let summary = super::super::summary::summarize(&db).unwrap();
            assert!(
                summary.starts_with("roc-native-windows: observatory capture saved\n"),
                "{summary}"
            );
            let file = format!("  file          {}", path.display());
            for part in [
                file.as_str(),
                // Other tests' spans may show as lost; see recorder_health.
                "  status        complete",
                "  tick    ",
                "  turn    ",
                "  sync    ",
                "  slowest turn  ",
                "  slowest sync  ",
                "  logs          ",
            ] {
                assert!(summary.contains(part), "{part:?} missing from:\n{summary}");
            }
            assert_eq!(meta(&db, "schema_version"), "4");
            assert_eq!(meta(&db, "clean_shutdown"), "1");
            assert_eq!(meta(&db, "final_state"), "complete");
            assert_eq!(meta(&db, "ending"), "normal");
            assert_eq!(meta(&db, "detail_effective"), "full");
            assert_eq!(meta(&db, "path"), path.display().to_string());
            // Recording is process-wide, so other tests running in parallel
            // may emit records this session counts as lost at stop. Losses
            // on this test's own threads are checked through `gaps` above.
            assert_eq!(
                count(
                    &db,
                    "SELECT writer_failed + output_limited FROM recorder_health"
                ),
                0
            );
            assert!(count(&db, "SELECT transactions FROM recorder_health") >= 2);
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM measurement_status WHERE status NOT IN ('complete', 'partial', 'unavailable')"
                ),
                0
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT rows_recorded FROM measurement_status WHERE family = 'spans'"
                ),
                count(&db, "SELECT count(*) FROM spans")
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT rows_recorded FROM measurement_status WHERE family = 'threads'"
                ),
                count(&db, "SELECT count(*) FROM threads")
            );
            assert!(
                count(
                    &db,
                    "SELECT count(*) FROM thread_samples WHERE thread_id =                      (SELECT id FROM threads WHERE name = 'roc-observe')"
                ) >= 2
            );
            drop(db);
        }

        /// A hosted call a job makes is inside the job's run, and a run that
        /// ends with the call still open ends the call first.
        #[test]
        fn a_run_closes_the_hosted_call_its_job_never_returned_from() {
            let _session = session_lock();
            let Some(dir) = scratch("trace-calls") else {
                return;
            };
            let path = dir.join("capture.db");
            start(Config::new(path.clone(), Detail::Summary)).unwrap();
            let run = trace::run_begin(5, 8);
            // A call that returns.
            let call = trace::call_begin(Some(5), 8, "hosted.tcp_read");
            assert_eq!(call, (2, true));
            trace::point("roc.dbg").in_run(5, 8).emit();
            trace::call_end(Some(5), 8, "hosted.tcp_read", call);
            // A call the job is stopped inside: the run's end closes it,
            // and the call's own late end is not recorded twice.
            let parked = trace::call_begin(Some(5), 8, "hosted.wait_sleep");
            trace::run_end(run, 5, 8, 0, "cancelled");
            trace::call_end(Some(5), 8, "hosted.wait_sleep", parked);
            // A call outside any job.
            let alone = trace::call_begin(None, 0, "hosted.tcp_close");
            assert_eq!(alone, (8, false));
            trace::call_end(None, 0, "hosted.tcp_close", alone);
            stop(Ending::Normal);

            let db = reopen(&path);
            let rows = db
                .query_rows(
                    "SELECT seq, phase, name, ifnull(span, 0), effect_id, ifnull(outcome, '') \
                     FROM trace ORDER BY seq",
                    6,
                )
                .unwrap();
            let rows: Vec<String> = rows
                .into_iter()
                .map(|row| {
                    row.into_iter()
                        .map(Option::unwrap_or_default)
                        .collect::<Vec<_>>()
                        .join("|")
                })
                .collect();
            assert_eq!(
                rows,
                [
                    "1|begin|effect.run|0|5|",
                    "2|begin|hosted.tcp_read|1|5|",
                    "3|point|roc.dbg|1|5|",
                    "4|end|hosted.tcp_read|2|5|",
                    "5|begin|hosted.wait_sleep|1|5|",
                    "6|end|hosted.wait_sleep|5|5|abandoned",
                    "7|end|effect.run|1|5|cancelled",
                    "8|begin|hosted.tcp_close|0|0|",
                    "9|end|hosted.tcp_close|8|0|",
                    "10|point|run.end|0|0|",
                ]
            );
            drop(db);
        }

        /// The producers' API: begin and end, spans, levels and payloads.
        #[test]
        fn the_trace_brackets_work_and_keeps_what_the_session_asked_for() {
            let _session = session_lock();
            let Some(dir) = scratch("trace") else {
                return;
            };
            let path = dir.join("capture.db");
            let config = Config {
                trace: TraceLevel::Debug,
                payloads: json::Payloads::Full,
                wait_when_full: true,
                ..Config::new(path.clone(), Detail::Summary)
            };
            start(config).unwrap();
            assert!(trace::on() && trace::debug());
            let turn = trace::begin("turn")
                .turn(77)
                .span(0)
                .payload(
                    json::Object::new()
                        .text("kind", "event")
                        .data_bytes("payload", b"hi"),
                )
                .emit();
            assert_eq!(turn, 1);
            trace::enter_turn(turn, 77);
            let asked = trace::point("effect.requested").effect(5, 1).emit();
            let run = trace::run_begin(5, 1);
            let app = trace::app_point("list.action".into())
                .app_value(r#"{"Add":"x"}"#)
                .emit();
            let internal = trace::point("pump.arm").debug().emit();
            trace::end("turn", turn).turn(77).outcome("applied").emit();
            trace::enter_turn(0, 0);
            trace::run_end(run, 5, 1, 9, "ok");
            trace::run_end(run, 5, 1, 9, "ok");
            let left = trace::run_begin(6, 8);
            assert_eq!(trace::abandon_open_runs(), 1);
            assert_eq!((asked, run, app, internal, left), (2, 3, 4, 5, 8));
            stop_as(Ending::Reload, RunEnd::exit(Some(82), "reload"));
            assert_eq!(trace::point("late").emit(), 0);

            let db = reopen(&path);
            let rows = db
                .query_rows(
                    "SELECT seq, scope, phase, name, ifnull(span, 0), ifnull(payload, ''), \
                     level, turn_id, effect_id, ifnull(kind_name, ''), ifnull(outcome, '') \
                     FROM trace ORDER BY seq",
                    11,
                )
                .unwrap();
            let rows: Vec<String> = rows
                .into_iter()
                .map(|row| {
                    row.into_iter()
                        .map(Option::unwrap_or_default)
                        .collect::<Vec<_>>()
                        .join("|")
                })
                .collect();
            assert_eq!(
                rows,
                [
                    r#"1|host|begin|turn|0|{"kind":"event","payload":"6869"}|boundary|77|0||"#,
                    "2|host|point|effect.requested|1||boundary|77|5|http|",
                    "3|host|begin|effect.run|1||boundary|77|5|http|",
                    r#"4|app|point|list.action|1|{"Add":"x"}|boundary|77|0||"#,
                    "5|host|point|pump.arm|1||debug|77|0||",
                    "6|host|end|turn|1||boundary|77|0||applied",
                    "7|host|end|effect.run|3||boundary|0|5|http|ok",
                    "8|host|begin|effect.run|0||boundary|0|6|worker|",
                    "9|host|end|effect.run|8||boundary|0|6|worker|abandoned",
                    r#"10|host|point|run.end|0|{"ending":"exit","exit_code":82,"reason":"reload"}|boundary|0|0||"#,
                ]
            );
            let meta_of = |key: &str| {
                db.query_rows(
                    &format!("SELECT value FROM trace_meta WHERE key = '{key}'"),
                    1,
                )
                .unwrap()[0][0]
                    .clone()
                    .unwrap()
            };
            assert_eq!(meta_of("detail"), "debug");
            assert_eq!(meta_of("payloads"), "full");
            assert_eq!(meta_of("full_buffer"), "wait");
            assert_eq!(
                db.query_rows("SELECT records, lost, ended FROM trace_integrity", 3)
                    .unwrap(),
                [[
                    Some("10".to_owned()),
                    Some("0".to_owned()),
                    Some("1".to_owned())
                ]]
            );
            // The effects view: the run is started and completed; the
            // abandoned one only started.
            let events = db
                .query_rows(
                    "SELECT effect_id || ' ' || event FROM effects ORDER BY seq",
                    1,
                )
                .unwrap();
            let events: Vec<String> = events
                .into_iter()
                .map(|row| row[0].clone().unwrap())
                .collect();
            assert_eq!(
                events,
                ["5 requested", "5 started", "5 completed", "6 started"]
            );
            drop(db);
        }

        /// Boundary sessions drop debug records without numbering them,
        /// and payload settings decide what user data a row holds.
        #[test]
        fn debug_records_and_user_data_are_kept_only_when_asked() {
            let _session = session_lock();
            let Some(dir) = scratch("trace-levels") else {
                return;
            };
            for payloads in [json::Payloads::None, json::Payloads::Hashed] {
                let path = dir.join(format!("{}.db", payloads.name()));
                let config = Config {
                    payloads,
                    ..Config::new(path.clone(), Detail::Summary)
                };
                start(config).unwrap();
                assert!(trace::on() && !trace::debug());
                assert_eq!(trace::point("pump.arm").debug().emit(), 0);
                let seq = trace::point("turn")
                    .payload(
                        json::Object::new()
                            .num("node", 4)
                            .data_text("text", "typed by the user"),
                    )
                    .emit();
                assert_eq!(seq, 1);
                stop(Ending::Normal);
                let db = reopen(&path);
                assert_eq!(count(&db, "SELECT count(*) FROM trace"), 2);
                let payload = db
                    .query_rows("SELECT payload FROM trace WHERE seq = 1", 1)
                    .unwrap()[0][0]
                    .clone()
                    .unwrap();
                assert!(!payload.contains("typed"), "{payload}");
                if payloads == json::Payloads::None {
                    assert_eq!(payload, r#"{"node":4}"#);
                } else {
                    assert_eq!(
                        count(
                            &db,
                            "SELECT json_extract(payload, '$.text.len') FROM trace WHERE seq = 1"
                        ),
                        17
                    );
                }
                drop(db);
            }
        }

        /// A writer that cannot write (another connection holds the
        /// capture's write lock) leaves no hole in `samples`: the sampler
        /// keeps taking them and the writer inserts them when it can.
        #[test]
        fn samples_do_not_wait_for_the_writer() {
            let _session = session_lock();
            let Some(dir) = scratch("stalled") else {
                return;
            };
            let path = dir.join("capture.db");
            start(Config::new(path.clone(), Detail::Standard)).unwrap();
            std::thread::sleep(std::time::Duration::from_millis(200));
            let blocker = reopen(&path);
            blocker.busy_timeout(5_000);
            blocker.exec("BEGIN IMMEDIATE").unwrap();
            std::thread::sleep(std::time::Duration::from_millis(1_500));
            blocker.exec("COMMIT").unwrap();
            drop(blocker);
            std::thread::sleep(std::time::Duration::from_millis(200));
            stop(Ending::Normal);

            let db = reopen(&path);
            let gap = count(
                &db,
                "SELECT max(next - ts_ns) FROM (SELECT ts_ns, \
                 lead(ts_ns) OVER (ORDER BY ts_ns) AS next FROM samples)",
            );
            assert!(count(&db, "SELECT count(*) FROM samples") >= 15);
            // The writer is held for 1.5 s. A sampler that waited for it
            // would leave a gap at least that long; the margin below it
            // absorbs scheduling delays on slow CI runners.
            assert!(gap < 1_000_000_000, "samples stopped for {gap} ns");
            drop(db);
        }

        #[test]
        fn a_crash_at_summary_detail_says_what_is_missing() {
            let _session = session_lock();
            let Some(dir) = scratch("crash") else {
                return;
            };
            let path = dir.join("capture.db");
            start(Config::new(path.clone(), Detail::Summary)).unwrap();
            assert!(admits(Detail::Summary) && !admits(Detail::Standard));
            name_thread("crashing-ui");
            for record in round() {
                emit(record);
            }
            flush_thread();
            stop(Ending::Crashed);

            let db = reopen(&path);
            assert_eq!(meta(&db, "clean_shutdown"), "0");
            assert_eq!(meta(&db, "final_state"), "app_crashed");
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM threads WHERE name = 'crashing-ui'"
                ),
                1
            );
            assert_eq!(count(&db, "SELECT count(*) FROM spans"), 0);
            // The trace is kept at every detail level, and a crash ends it.
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM trace WHERE name = 'run.end' \
                     AND payload = '{\"ending\":\"crash\",\"reason\":\"crash\"}' \
                     AND seq = (SELECT max(seq) FROM trace) AND seq = 4"
                ),
                1
            );
            assert_eq!(
                count(
                    &db,
                    "SELECT count(*) FROM trace_integrity WHERE ended = 1 AND lost = 0"
                ),
                1
            );
            let status = db
                .query_rows(
                    "SELECT family, status FROM measurement_status ORDER BY family",
                    2,
                )
                .unwrap();
            for row in status {
                let (family, status) = (row[0].clone().unwrap(), row[1].clone().unwrap());
                let expected = match family.as_str() {
                    "gpu_timing" => "unavailable",
                    "spans" | "input" | "messages" | "native_calls" | "commands"
                    | "allocations" | "worker_slices" | "worker_budget" | "arena_released" => {
                        "not_recorded"
                    }
                    _ => "complete",
                };
                assert_eq!(status, expected, "{family}");
            }
            drop(db);
        }

        #[test]
        fn the_size_cap_stops_recording() {
            let _session = session_lock();
            let Some(dir) = scratch("limit") else {
                return;
            };
            let path = dir.join("capture.db");
            let config = Config {
                max_bytes: 1,
                ..Config::new(path.clone(), Detail::Standard)
            };
            start(config).unwrap();
            for record in round() {
                emit(record);
            }
            flush_thread();
            // The writer halts the session at its first size check.
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
            while on() && std::time::Instant::now() < deadline {
                std::thread::yield_now();
            }
            assert!(!on());
            stop(Ending::Normal);
            let db = reopen(&path);
            assert_eq!(meta(&db, "final_state"), "output_limit");
            assert_eq!(meta(&db, "output_limited"), "1");
            drop(db);
        }

        #[test]
        fn arena_release_subtracts_live_bytes_and_records_row() {
            let _session = session_lock();
            let Some(dir) = scratch("arena-release") else {
                return;
            };
            let path = dir.join("capture.db");
            start(Config::new(path.clone(), Detail::Standard)).unwrap();
            // Use large sizes so unrelated parallel tests' small `roc_alloc`/
            // `roc_dealloc` calls cannot drown the signal in process-wide `LIVE_BYTES`.
            const A: u64 = 16 << 20;
            const B: u64 = 32 << 20;
            const TOTAL: u64 = A + B;
            let before = LIVE_BYTES.load(Ordering::Relaxed) as i64;
            note_alloc(AllocKind::Alloc, 0x1000, 0, A, 0);
            note_alloc(AllocKind::Alloc, 0x2000, 0, B, 0);
            let after_alloc = LIVE_BYTES.load(Ordering::Relaxed) as i64;
            assert!(
                after_alloc - before >= (TOTAL - (4 << 20)) as i64,
                "expected LIVE_BYTES to grow by ~{TOTAL}, got {} -> {}",
                before,
                after_alloc
            );
            note_arena_released(77, TOTAL, 2);
            let after_release = LIVE_BYTES.load(Ordering::Relaxed) as i64;
            assert!(
                after_alloc - after_release >= (TOTAL - (4 << 20)) as i64,
                "expected note_arena_released to subtract ~{TOTAL}, got {} -> {}",
                after_alloc,
                after_release
            );
            flush_thread();
            stop(Ending::Normal);
            let db = reopen(&path);
            let rows = db
                .query_rows(
                    "SELECT job_id, usable_bytes, blocks FROM arena_released WHERE job_id = 77",
                    3,
                )
                .unwrap();
            assert_eq!(rows.len(), 1);
            assert_eq!(
                rows[0],
                vec![Some("77".into()), Some(TOTAL.to_string()), Some("2".into()),]
            );
            drop(db);
        }

        #[test]
        fn note_alloc_batches_small_live_deltas_and_flushes_accurately() {
            let _session = session_lock();
            let Some(dir) = scratch("live-batch") else {
                return;
            };
            let path = dir.join("capture.db");
            start(Config::new(path.clone(), Detail::Summary)).unwrap();

            // Flush any prior delta on this thread.
            let _ = roc_heap();
            let pending = || ALLOC.with(|tally| tally.borrow().pending_live);
            assert_eq!(pending(), 0);

            // Matched small alloc/free churn stays buffered at 0 net delta.
            for i in 0..2_000u64 {
                let addr = 0x10_0000 + i * 32;
                note_alloc(AllocKind::Alloc, addr, 0, 32, 0);
                assert_eq!(pending(), 32);
                note_alloc(AllocKind::Free, addr, 0, 0, 32);
                assert_eq!(pending(), 0);
            }

            // A small net delta (< LIVE_BATCH_BYTES) stays buffered until `roc_heap()`.
            note_alloc(AllocKind::Alloc, 0x20_0000, 0, 1024, 0);
            assert_eq!(pending(), 1024);
            let _ = roc_heap();
            assert_eq!(pending(), 0);

            // Clean up the 1024-byte test delta via `flush_thread()`.
            note_alloc(AllocKind::Free, 0x20_0000, 0, 0, 1024);
            assert_eq!(pending(), -1024);
            flush_thread();
            assert_eq!(pending(), 0);

            // A >= LIVE_BATCH_BYTES alloc flushes immediately without leaving a buffered delta.
            let before_large = LIVE_BYTES.load(Ordering::Relaxed) as i64;
            const BIG: u64 = 16 << 20;
            note_alloc(AllocKind::Alloc, 0x30_0000, 0, BIG, 0);
            assert_eq!(pending(), 0);
            let after_large = LIVE_BYTES.load(Ordering::Relaxed) as i64;
            assert!(
                after_large - before_large >= (BIG - (4 << 20)) as i64,
                "expected immediate LIVE_BYTES flush for {BIG} bytes: {before_large} -> {after_large}"
            );
            note_alloc(AllocKind::Free, 0x30_0000, 0, 0, BIG);
            assert_eq!(pending(), 0);
            flush_thread();
            stop(Ending::Normal);
        }

        #[test]
        fn an_existing_file_is_never_overwritten() {
            let _session = session_lock();
            let Some(dir) = scratch("exists") else {
                return;
            };
            let path = dir.join("capture.db");
            std::fs::write(&path, b"keep me").unwrap();
            let error = start(Config::new(path.clone(), Detail::Standard)).unwrap_err();
            assert!(error.contains("create"), "{error}");
            assert!(!on());
            assert_eq!(std::fs::read(&path).unwrap(), b"keep me");
        }

        /// Replays a full-detail allocation burst, the shape that
        /// overflowed a real capture: several threads making Roc
        /// allocator calls at a fixed total rate, each in a worker job of
        /// 10 ms, with the UI thread's summary records at 60 Hz. Each
        /// thread keeps a few thousand blocks live, frees the oldest to
        /// make room and sometimes reallocs; one block in a thousand is
        /// 100 KiB. Local only (not run in CI):
        ///
        /// `cargo test --release alloc_burst -- --ignored --nocapture`
        ///
        /// `ROC_HOST_BENCH_RATE` (calls/s, default 150000),
        /// `ROC_HOST_BENCH_SECS` (default 3), `ROC_HOST_BENCH_THREADS`
        /// (default 4), `ROC_HOST_BENCH_SAMPLE` (default: the default
        /// sampling rate) and `ROC_HOST_BENCH_BUFFER_MIB` (default: the
        /// detail level's default) shape the run.
        #[test]
        #[ignore = "a local benchmark"]
        fn alloc_burst() {
            use std::time::{Duration, Instant};
            let _session = session_lock();
            let Some(dir) = scratch("burst") else {
                return;
            };
            let setting = |name: &str, default: u64| {
                std::env::var(name)
                    .ok()
                    .and_then(|value| value.parse().ok())
                    .unwrap_or(default)
            };
            let rate = setting("ROC_HOST_BENCH_RATE", 150_000);
            let secs = setting("ROC_HOST_BENCH_SECS", 3);
            let threads = setting("ROC_HOST_BENCH_THREADS", 4);
            let path = dir.join("capture.db");
            let mut config = Config::new(path.clone(), Detail::Full);
            config.alloc_sample =
                setting("ROC_HOST_BENCH_SAMPLE", config.alloc_sample.into()) as u32;
            if let Some(mib) = std::env::var("ROC_HOST_BENCH_BUFFER_MIB")
                .ok()
                .and_then(|value| value.parse().ok())
            {
                config.buffer_mib = mib;
            }
            let buffer_mib = config.buffer_mib;
            let sample = config.alloc_sample;
            start(config).unwrap();
            let began = Instant::now();
            let workers: Vec<_> = (0..threads)
                .map(|n| {
                    std::thread::Builder::new()
                        .name(format!("observe-burst-{n}"))
                        .spawn(move || {
                            const LIVE: usize = 4096;
                            // One step per millisecond, spun rather than
                            // slept, since sleep rounds to the timer tick.
                            let per_ms = rate / threads / 1000;
                            let start = Instant::now();
                            let mut seed = 0x9e37_79b9_7f4a_7c15u64 * (n + 1);
                            let mut next = || {
                                seed ^= seed << 13;
                                seed ^= seed >> 7;
                                seed ^= seed << 17;
                                seed
                            };
                            // Scattered like a real heap, 16-byte aligned,
                            // and distinct per thread.
                            let address = |r: u64| ((n + 1) << 40) + ((r >> 8) & 0xff_ffff_fff0);
                            let mut live: Vec<(u64, u64)> = vec![(0, 0); LIVE];
                            let mut slot = 0;
                            for step in 0..secs * 1000 {
                                if step % 10 == 0 {
                                    set_current_turn(next_id());
                                }
                                let mut calls = 0;
                                while calls < per_ms {
                                    let r = next();
                                    let (old, old_bytes) = live[slot];
                                    if old != 0 && r % 8 == 0 {
                                        // Grow the block, moving it.
                                        let moved = address(next());
                                        let bytes = old_bytes * 2;
                                        note_alloc(
                                            AllocKind::Realloc,
                                            moved,
                                            old,
                                            bytes,
                                            old_bytes,
                                        );
                                        live[slot] = (moved, bytes);
                                    } else {
                                        if old != 0 {
                                            note_alloc(AllocKind::Free, old, 0, 0, old_bytes);
                                            calls += 1;
                                        }
                                        let bytes = if r % 1000 == 1 {
                                            100 * 1024
                                        } else {
                                            16 + (r >> 40) % 64 * 8
                                        };
                                        let fresh = address(next());
                                        note_alloc(AllocKind::Alloc, fresh, 0, bytes, 0);
                                        live[slot] = (fresh, bytes);
                                    }
                                    calls += 1;
                                    slot = (slot + 1) % LIVE;
                                }
                                // The UI thread's summaries, at 60 Hz, handed
                                // in at the end of each tick as the pump does.
                                if n == 0 && step % 16 == 0 {
                                    for record in round() {
                                        if record.family().detail() == Detail::Summary {
                                            emit(record);
                                        }
                                    }
                                    flush_thread();
                                }
                                let next = Duration::from_millis(step + 1);
                                while start.elapsed() < next {
                                    std::hint::spin_loop();
                                }
                            }
                            set_current_turn(0);
                            flush_thread();
                            live.iter().map(|&(_, bytes)| bytes).sum::<u64>()
                        })
                        .unwrap()
                })
                .collect();
            let live: u64 = workers.into_iter().map(|w| w.join().unwrap()).sum();
            let produced = began.elapsed();
            let stopping = Instant::now();
            stop(Ending::Normal);
            let drained = stopping.elapsed();

            let db = reopen(&path);
            let written = count(&db, "SELECT count(*) FROM allocations");
            let calls = count(
                &db,
                "SELECT sum(allocs + reallocs + frees) FROM alloc_totals \
                 WHERE thread_id IN (SELECT id FROM threads WHERE name LIKE 'observe-burst-%')",
            );
            let estimate = count(
                &db,
                "SELECT sum(weight * bytes - prior_weight * prior_bytes) FROM allocations",
            );
            let lost = |families: &str| {
                count(
                    &db,
                    &format!(
                        "SELECT coalesce(sum(lost), 0) FROM gaps WHERE family IN ({families})"
                    ),
                )
            };
            let alloc_lost = lost("'allocations'");
            let summary_lost = lost(
                "'threads', 'ticks', 'turns', 'syncs', 'sync_work', 'findings', 'logs', \
                 'spec_steps', 'alloc_totals', 'trace'",
            );
            // Missing when the writer outran the stop's drain cap.
            let health = |column: &str| {
                db.query_i64(&format!("SELECT {column} FROM recorder_health"))
                    .unwrap()
                    .unwrap_or(-1)
            };
            let rows = health("rows_written");
            let active_ns = health("writer_active_ns");
            let high_water = health("chunk_high_water");
            let chunks = health("chunks");
            let samples = count(&db, "SELECT count(*) FROM samples");
            let gap = count(
                &db,
                "SELECT max(next - ts_ns) FROM (SELECT ts_ns, \
                 lead(ts_ns) OVER (ORDER BY ts_ns) AS next FROM samples)",
            );
            eprintln!(
                "burst: {rate} calls/s x {secs} s on {threads} threads, 1 in {sample} sampled, \
                 {buffer_mib} MiB buffer"
            );
            eprintln!(
                "  calls counted {calls}; allocation rows written {written}, lost {alloc_lost} \
                 ({:.1}%); summary records lost {summary_lost}",
                alloc_lost as f64 * 100.0 / (written + alloc_lost).max(1) as f64,
            );
            eprintln!(
                "  live heap {:.2} MiB, estimated from the sample {:.2} MiB ({:+.1}%)",
                live as f64 / 1048576.0,
                estimate as f64 / 1048576.0,
                (estimate as f64 - live as f64) * 100.0 / live.max(1) as f64,
            );
            eprintln!(
                "  writer {rows} rows in {:.2} s active = {:.0} rows/s; high water {high_water}/{chunks} chunks",
                active_ns as f64 / 1e9,
                rows as f64 / (active_ns as f64 / 1e9),
            );
            eprintln!(
                "  produced in {:.2} s, stop drained in {:.2} s; {samples} samples, largest gap {:.0} ms",
                produced.as_secs_f64(),
                drained.as_secs_f64(),
                gap as f64 / 1e6,
            );
            drop(db);
        }

        #[test]
        fn sync_mount_and_host_init_spans_record_in_sqlite() {
            let _session = session_lock();
            let Some(dir) = scratch("sync_mount_spans") else {
                return;
            };
            let path = dir.join("capture.db");
            let config = Config::new(path.clone(), Detail::Standard);
            assert_eq!(start(config), Ok(path.clone()));

            let tick_id = next_id();
            let mount_sync_id = next_id();
            let steady_sync_id = next_id();
            let full_steady_sync_id = next_id();

            // Simulate a surface initial mount during `mount_sync_id`.
            let prev = crate::work::set_current_sync(mount_sync_id);
            mark_current_sync_mount();
            {
                let _d3d = crate::work::span(crate::work::Span::D3d11Init);
                let _font = crate::work::span(crate::work::Span::FontLoad);
                let _shader = crate::work::span(crate::work::Span::ShaderBake);
            }
            crate::work::set_current_sync(prev);

            emit(Record::Sync(Sync {
                id: mount_sync_id,
                tick: tick_id,
                full: false,
                changed: 12,
                changed_paths: "window [0]".into(),
                ..Sync::default()
            }));
            emit(Record::Sync(Sync {
                id: steady_sync_id,
                tick: tick_id,
                full: false,
                changed: 1,
                changed_paths: "text [0 1]".into(),
                ..Sync::default()
            }));
            emit(Record::Sync(Sync {
                id: full_steady_sync_id,
                tick: tick_id,
                full: true,
                changed: 2,
                changed_paths: "box [0]".into(),
                ..Sync::default()
            }));
            flush_thread();
            stop(Ending::Normal);

            let db = reopen(&path);
            let rows = db
                .query_rows(
                    &format!(
                        "SELECT id, full_sync, is_mount FROM syncs \
                         WHERE id IN ({mount_sync_id}, {steady_sync_id}, {full_steady_sync_id}) \
                         ORDER BY id"
                    ),
                    3,
                )
                .unwrap();
            assert_eq!(
                rows,
                vec![
                    vec![
                        Some(mount_sync_id.to_string()),
                        Some("1".into()),
                        Some("1".into()),
                    ],
                    vec![
                        Some(steady_sync_id.to_string()),
                        Some("0".into()),
                        Some("0".into()),
                    ],
                    vec![
                        Some(full_steady_sync_id.to_string()),
                        Some("1".into()),
                        Some("0".into()),
                    ],
                ]
            );
            for span_name in ["d3d11-init", "font-load", "shader-bake"] {
                assert_eq!(
                    count(
                        &db,
                        &format!("SELECT count(*) FROM spans WHERE span = '{span_name}'")
                    ),
                    1,
                    "missing span {span_name}"
                );
            }
        }
    }
}
