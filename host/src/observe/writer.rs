//! The `roc-observe` thread: drains the chunk pool into SQLite.
//!
//! It runs below normal priority, so it takes spare CPU from the app
//! rather than competing with the UI thread. When a burst leaves more
//! than `PRESSURE` chunks waiting, it runs at normal priority until it
//! has caught up: a busy app's worker threads would otherwise keep it
//! off the CPU while the pool fills and records are lost. Each wake (a ready chunk,
//! a stop request, or 50 ms) writes one transaction of prepared inserts:
//! the summary lane's records first, then at most `BATCH_CHUNKS` detail
//! chunks, so WAL commits stay few, a backlog of detail never delays a
//! summary record by more than one batch, and a hard kill loses at most
//! the batch in flight. The samples the `roc-observe-sampler` thread
//! queued go first in each transaction.
//!
//! The writer owns the capture's honesty: it turns producer losses into
//! `gaps` rows, enforces the size cap, records its own cost, and at stop
//! finalizes `measurement_status`, `recorder_health` and the metadata
//! that says whether the capture is complete. When SQLite fails it stops
//! the session but keeps draining, so producers' chunks are freed.

use super::buffer::{Chunk, FAMILIES, Sample, Shared, Stop, Summaries, ThreadEntry};
use super::config::Config;
use super::packet::{self, Family, Record, TickKind};
use super::sampler::{self, Sampler};
use super::sqlite::{self, Db, Stmt};
use super::{Detail, Ending};
use std::collections::HashSet;
use std::sync::Arc;
use std::sync::mpsc::{self, Receiver};
use std::thread::{JoinHandle, ThreadId};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const SCHEMA: &str = include_str!("schema.sql");
/// Built at finalize; see schema.sql.
const DEFERRED_INDEXES: &str =
    "CREATE INDEX IF NOT EXISTS allocations_by_address ON allocations (address, ts_ns)";
const SCHEMA_VERSION: u32 = 15;
const WAIT: Duration = Duration::from_millis(50);
/// The most detail chunks (4 MiB) one transaction writes, so the summary
/// lane, samples and gaps are committed often even under a backlog.
const BATCH_CHUNKS: usize = 64;
/// Chunks waiting (4 MiB) at which the writer stops yielding to the app.
const PRESSURE: usize = 64;
/// Chunks waiting at which it yields again.
const CAUGHT_UP: usize = 4;

/// A started writer, for `stop` to signal and join.
pub(crate) struct Running {
    pub(crate) thread: JoinHandle<()>,
    /// Signalled when the capture is finalized, with its summary when the
    /// capture could be read back.
    pub(crate) done: Receiver<Option<String>>,
    pub(crate) id: ThreadId,
}

/// Create the capture and start the writer. Returns once the file, the
/// schema and the start metadata are written, so a failure is reported
/// before the app mounts.
pub(crate) fn spawn(config: Config, shared: Arc<Shared>) -> Result<Running, String> {
    let (ready_tx, ready_rx) = mpsc::channel();
    let (done_tx, done) = mpsc::channel();
    let thread = std::thread::Builder::new()
        .name("roc-observe".into())
        .spawn(move || {
            let writer = match Writer::open(config, shared) {
                Ok(mut writer) => match Sampler::spawn(writer.shared.clone()) {
                    Ok(sampler) => {
                        writer.sampler = Some(sampler);
                        writer
                    }
                    Err(error) => {
                        let _ = ready_tx.send(Err(error));
                        return;
                    }
                },
                Err(error) => {
                    let _ = ready_tx.send(Err(error));
                    return;
                }
            };
            let _ = ready_tx.send(Ok(()));
            let summary = writer.run();
            let _ = done_tx.send(summary);
        })
        .map_err(|error| format!("start the writer thread: {error}"))?;
    let id = thread.thread().id();
    match ready_rx.recv() {
        Ok(Ok(())) => Ok(Running { thread, done, id }),
        Ok(Err(error)) => {
            let _ = thread.join();
            Err(error)
        }
        Err(_) => {
            let _ = thread.join();
            Err("the writer thread exited while starting".into())
        }
    }
}

/// Raw performance-counter ticks to capture nanoseconds.
#[derive(Clone, Copy)]
struct Clock {
    origin: u64,
    frequency: u64,
}

impl Clock {
    /// A timestamp, relative to the session origin.
    fn at(self, ticks: u64) -> i64 {
        ((i128::from(ticks) - i128::from(self.origin)) * 1_000_000_000 / i128::from(self.frequency))
            as i64
    }

    /// A duration.
    fn dur(self, ticks: u64) -> i64 {
        (i128::from(ticks) * 1_000_000_000 / i128::from(self.frequency)) as i64
    }

    fn now(self) -> i64 {
        self.at(crate::work::ticks())
    }
}

/// One bound parameter.
enum V<'a> {
    I(i64),
    R(f64),
    T(&'a str),
    Null,
}

use V::{I, Null, R, T};

fn u(value: u64) -> V<'static> {
    I(value as i64)
}

fn opt(value: Option<i64>) -> V<'static> {
    value.map_or(Null, I)
}

/// Bind `values` to parameters 1.. and run the statement.
fn put(stmt: &mut Stmt, values: &[V<'_>]) -> Result<(), String> {
    for (i, value) in values.iter().enumerate() {
        match *value {
            I(value) => stmt.bind_i64(i + 1, value)?,
            R(value) => stmt.bind_f64(i + 1, value)?,
            T(value) => stmt.bind_text(i + 1, value)?,
            Null => stmt.bind_null(i + 1)?,
        }
    }
    stmt.run()
}

fn thread_role_from_name(name: &str) -> &'static str {
    if name == "ui" || name == "main" || name == "crashing-ui" {
        "main"
    } else if name == "engine" || name == "roc-engine" {
        "engine"
    } else if name.starts_with("worker") || name.starts_with("roc-worker") {
        "worker"
    } else {
        "other"
    }
}

fn log_kind(level: super::LogLevel) -> &'static str {
    match level {
        super::LogLevel::Dbg => "dbg",
        super::LogLevel::Expect => "expect_failed",
        super::LogLevel::Crash => "crashed",
        super::LogLevel::Notice => "notice",
    }
}

fn spec_step_span_phase(span: crate::work::Span) -> &'static str {
    match span {
        crate::work::Span::Turn => "engine",
        crate::work::Span::Apply => "apply",
        crate::work::Span::Layout => "layout",
        other => other.name(),
    }
}

fn insert_sql(table: &str, columns: &[&str]) -> String {
    let params: Vec<String> = (1..=columns.len()).map(|i| format!("?{i}")).collect();
    format!(
        "INSERT INTO {table} ({}) VALUES ({})",
        columns.join(", "),
        params.join(", ")
    )
}

struct Statements {
    thread: Stmt,
    tick: Stmt,
    turn: Stmt,
    sync: Stmt,
    sync_work: Stmt,
    finding: Stmt,
    log: Stmt,
    spec_step: Stmt,
    spec_step_work: Stmt,
    spec_step_span: Stmt,
    effect: Stmt,
    span: Stmt,
    input: Stmt,
    message: Stmt,
    native_call: Stmt,
    command: Stmt,
    allocation: Stmt,
    alloc_total: Stmt,
    worker_job: Stmt,
    worker_slice: Stmt,
    preempt_ticker: Stmt,
    worker_budget: Stmt,
    arena_released: Stmt,
    spec_rule: Stmt,
    transition: Stmt,
    gap: Stmt,
    sample: Stmt,
    thread_sample: Stmt,
    metadata: Stmt,
    status: Stmt,
}

impl Statements {
    fn prepare(db: &Db) -> Result<Statements, String> {
        let insert = |table: &str, columns: &[&str]| db.prepare(&insert_sql(table, columns));
        Ok(Statements {
            thread: db.prepare(
                "INSERT INTO threads (id, os_tid, name, role, first_ns, started_ns, exited_ns) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7) ON CONFLICT (id) DO UPDATE SET \
                 name = excluded.name, role = excluded.role, exited_ns = excluded.exited_ns",
            )?,
            tick: insert(
                "ticks",
                &[
                    "id",
                    "thread_id",
                    "kind",
                    "start_ns",
                    "end_ns",
                    "turn_ns",
                    "apply_ns",
                    "sync_ns",
                    "layout_ns",
                    "arrange_ns",
                    "paint_ns",
                    "turns",
                    "command_bytes",
                    "effects_started",
                    "effects_completed",
                    "rasters_queued",
                    "alloc_bytes",
                    "alloc_calls",
                    "free_calls",
                    "live_bytes",
                    "peak_live_bytes",
                ],
            )?,
            turn: insert(
                "turns",
                &[
                    "id",
                    "thread_id",
                    "tick_id",
                    "kind",
                    "start_ns",
                    "end_ns",
                    "engine_ns",
                    "apply_ns",
                    "node",
                    "handler",
                    "effect_id",
                    "payload_bytes",
                    "command_bytes",
                    "alloc_bytes",
                    "alloc_calls",
                    "coalesced",
                    "answers",
                    "effects_started",
                    "effects_start_ns",
                    "readers_tested",
                ],
            )?,
            sync: insert(
                "syncs",
                &[
                    "id",
                    "thread_id",
                    "tick_id",
                    "start_ns",
                    "end_ns",
                    "turns",
                    "command_bytes",
                    "changed",
                    "structure",
                    "removed",
                    "full_sync",
                    "is_mount",
                    "layout_ns",
                    "arrange_ns",
                    "paint_ns",
                    "changed_paths",
                ],
            )?,
            // A producer may report one op twice for a sync; sum them
            // rather than fail the capture.
            sync_work: db.prepare(
                "INSERT INTO sync_work (sync_id, op, count) VALUES (?1, ?2, ?3) \
                 ON CONFLICT (sync_id, op) DO UPDATE SET count = count + excluded.count",
            )?,
            finding: insert("findings", &["sync_id", "kind", "op", "value", "per_node"])?,
            log: insert(
                "logs",
                &[
                    "thread_id",
                    "turn_id",
                    "at_ns",
                    "kind",
                    "message",
                    "ts_ns",
                    "level",
                    "text",
                ],
            )?,
            spec_step: insert(
                "spec_steps",
                &[
                    "spec",
                    "spec_file",
                    "test",
                    "test_name",
                    "step",
                    "step_text",
                    "args",
                    "line",
                    "column",
                    "col",
                    "start_ns",
                    "end_ns",
                    "gdi_before",
                    "gdi_after",
                    "user_before",
                    "user_after",
                    "peak_working_set",
                    "peak_rss_bytes",
                    "expectation",
                    "passed",
                ],
            )?,
            spec_step_work: db.prepare(
                "INSERT INTO spec_step_work (step_id, op, count) VALUES (?1, ?2, ?3) \
                 ON CONFLICT (step_id, op) DO UPDATE SET count = count + excluded.count",
            )?,
            spec_step_span: db.prepare(
                "INSERT INTO spec_step_spans (step_id, span, total_ns, calls, phase) \
                 VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (step_id, span) DO UPDATE SET \
                 total_ns = total_ns + excluded.total_ns, calls = calls + excluded.calls",
            )?,
            effect: insert(
                "effects",
                &[
                    "thread_id",
                    "effect_id",
                    "request",
                    "kind",
                    "event",
                    "ts_ns",
                    "bytes",
                    "outcome",
                    "turn_id",
                ],
            )?,
            span: insert(
                "spans",
                &["thread_id", "span", "start_ns", "end_ns", "depth", "arg"],
            )?,
            input: insert(
                "input",
                &[
                    "id",
                    "thread_id",
                    "msg",
                    "os_time_ms",
                    "received_ns",
                    "turn_id",
                    "turn_end_ns",
                    "sync_id",
                    "sync_end_ns",
                    "painted_ns",
                ],
            )?,
            message: insert(
                "messages",
                &["thread_id", "tick_id", "msg", "hwnd", "start_ns", "end_ns"],
            )?,
            native_call: insert(
                "native_calls",
                &["thread_id", "sync_id", "ts_ns", "op", "hwnd"],
            )?,
            command: db.prepare(
                "INSERT INTO commands (turn_id, opcode, count, bytes) VALUES (?1, ?2, ?3, ?4) \
                 ON CONFLICT (turn_id, opcode) DO UPDATE SET \
                 count = count + excluded.count, bytes = bytes + excluded.bytes",
            )?,
            allocation: insert(
                "allocations",
                &[
                    "thread_id",
                    "ts_ns",
                    "kind",
                    "address",
                    "prior_address",
                    "bytes",
                    "prior_bytes",
                    "turn_id",
                    "weight",
                    "prior_weight",
                ],
            )?,
            alloc_total: insert(
                "alloc_totals",
                &[
                    "thread_id",
                    "turn_id",
                    "start_ns",
                    "end_ns",
                    "allocs",
                    "reallocs",
                    "frees",
                    "allocated_bytes",
                    "released_bytes",
                    "class_64",
                    "class_1k",
                    "class_64k",
                    "class_1m",
                    "class_large",
                ],
            )?,
            worker_job: insert(
                "worker_jobs",
                &[
                    "thread_id",
                    "effect_id",
                    "task",
                    "queued_ns",
                    "started_ns",
                    "ended_ns",
                    "wait",
                    "declared_bytes",
                    "reserved_bytes",
                    "peak_bytes",
                    "retained_bytes",
                    "outcome",
                    "run_ns",
                    "host_ns",
                    "paused_cpu_ns",
                    "paused_memory_ns",
                    "slices",
                    "restarts",
                    "clock_deliveries",
                    "tail_deliveries",
                    "host_stops",
                    "max_host_call_ns",
                    "max_host_gap_ns",
                    "cancel_requested_ns",
                    "cancel_done_ns",
                    "arena_peak_usable",
                    "arena_peak_committed",
                    "host_peak_bytes",
                    "stack_peak_bytes",
                    "released_bytes",
                    "released_by",
                ],
            )?,
            worker_slice: insert(
                "worker_slices",
                &[
                    "thread_id",
                    "job_id",
                    "effect_id",
                    "start_ns",
                    "end_ns",
                    "end_reason",
                    "ip",
                ],
            )?,
            preempt_ticker: insert(
                "preempt_ticker",
                &[
                    "thread_id",
                    "ts_ns",
                    "attempts",
                    "deliveries",
                    "refused_depth",
                    "refused_fiber",
                    "refused_outside",
                    "refused_want",
                    "retries",
                    "upkeep",
                    "apc_failures",
                ],
            )?,
            worker_budget: insert(
                "worker_budget",
                &[
                    "thread_id",
                    "ts_ns",
                    "budget",
                    "reserved",
                    "committed",
                    "running",
                    "waiting_cpu",
                    "waiting_memory",
                    "low_memory",
                ],
            )?,
            arena_released: insert(
                "arena_released",
                &["thread_id", "ts_ns", "job_id", "usable_bytes", "blocks"],
            )?,
            spec_rule: db.prepare(
                "INSERT INTO spec_rules (rule, place, measure, most, fix) \
                 VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (rule, place, measure) DO UPDATE SET \
                 most = excluded.most, fix = excluded.fix",
            )?,
            transition: insert(
                "transitions",
                &[
                    "seq",
                    "thread_id",
                    "at_ns",
                    "turn_id",
                    "kind",
                    "model",
                    "instance",
                    "action",
                    "args",
                ],
            )?,
            gap: insert(
                "gaps",
                &[
                    "seq_start",
                    "seq_end",
                    "thread_id",
                    "family",
                    "lost",
                    "dropped",
                    "first_ns",
                    "last_ns",
                ],
            )?,
            sample: insert(
                "samples",
                &[
                    "ts_ns",
                    "gdi_handles",
                    "user_handles",
                    "working_set",
                    "private_bytes",
                    "effects_queued",
                    "workers_running",
                    "raster_backlog",
                    "storage_queued",
                    "roc_live_bytes",
                    "roc_peak_bytes",
                    "threads_live",
                    "recorder_bytes",
                    "recorder_backlog_bytes",
                ],
            )?,
            thread_sample: insert(
                "thread_samples",
                &["sample_id", "thread_id", "user_ns", "kernel_ns"],
            )?,
            metadata: db.prepare(
                "INSERT INTO metadata (key, value) VALUES (?1, ?2) \
                 ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            )?,
            status: db.prepare(
                "UPDATE measurement_status SET status = ?2, reason = ?3, \
                 rows_recorded = ?4, omitted_events = ?5, dropped = ?5 WHERE family = ?1",
            )?,
        })
    }
}

/// Rows a batch wrote, merged into the totals only once it commits.
#[derive(Default)]
struct Tally {
    records: [u64; FAMILIES],
    rows: u64,
    samples: u64,
    spec_step_work_rows: u64,
    spec_step_span_rows: u64,
    threads: Vec<u32>,
}

struct Writer {
    // Statements drop before the connection.
    stmts: Statements,
    db: Db,
    config: Config,
    shared: Arc<Shared>,
    clock: Clock,
    own: Arc<ThreadEntry>,
    /// The summary lane's spare buffer, swapped with the lane's each batch.
    summaries: Summaries,
    /// Stopped before the final sample.
    sampler: Option<Sampler>,
    /// Records written, by family.
    records: [u64; FAMILIES],
    /// Records that reached the writer but were not written.
    discarded: [u64; FAMILIES],
    /// Records stranded in thread chunks at stop.
    unflushed: [u64; FAMILIES],
    threads_written: HashSet<u32>,
    samples: u64,
    spec_step_work_rows: u64,
    spec_step_span_rows: u64,
    next_gap_seq: u64,
    max_transition_seq: u64,
    base_nodes_removed: u64,
    rows_written: u64,
    transactions: u64,
    corrupt_chunks: u64,
    page_size: i64,
    output_bytes: i64,
    /// When the soft size cap stopped detail families.
    limited_at: Option<i64>,
    /// The hard cap stopped recording.
    halted: bool,
    /// Times a backlog raised the writer to normal priority.
    pressured: u64,
    failed: Option<String>,
    active: Duration,
    idle: Duration,
}

impl Writer {
    fn open(config: Config, shared: Arc<Shared>) -> Result<Writer, String> {
        set_priority(false);
        sqlite::available()?;
        // The file is created here, so an existing capture is never
        // opened, let alone overwritten.
        std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&config.path)
            .map_err(|error| format!("create {}: {error}", config.path.display()))?;
        let path = config.path.clone();
        Writer::create(config, shared).inspect_err(|_| {
            for suffix in ["", "-wal", "-shm"] {
                let mut name = path.clone().into_os_string();
                name.push(suffix);
                let _ = std::fs::remove_file(name);
            }
        })
    }

    fn create(config: Config, shared: Arc<Shared>) -> Result<Writer, String> {
        let db = Db::open(
            &config.path,
            sqlite::OPEN_READWRITE | sqlite::OPEN_FULLMUTEX,
        )?;
        db.busy_timeout(5_000);
        db.exec(SCHEMA)?;
        // Allocation rows land in random order in the address index; a
        // page cache that holds the hot index pages keeps the writer from
        // re-reading them for every insert. Grows only as pages are used.
        db.exec("PRAGMA cache_size = -65536")?;
        let stmts = Statements::prepare(&db)?;
        let page_size = db.query_i64("PRAGMA page_size")?.unwrap_or(4096);
        let clock = Clock {
            origin: crate::work::ticks(),
            frequency: crate::work::frequency(),
        };
        let utc_origin = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let own = shared.register("roc-observe".into());
        let mut writer = Writer {
            stmts,
            db,
            config,
            shared,
            clock,
            own,
            summaries: Summaries::new(),
            sampler: None,
            records: [0; FAMILIES],
            discarded: [0; FAMILIES],
            unflushed: [0; FAMILIES],
            threads_written: HashSet::new(),
            samples: 0,
            spec_step_work_rows: 0,
            spec_step_span_rows: 0,
            next_gap_seq: 1,
            max_transition_seq: 0,
            base_nodes_removed: crate::wire::nodes_removed_total(),
            rows_written: 0,
            transactions: 0,
            corrupt_chunks: 0,
            page_size,
            output_bytes: 0,
            limited_at: None,
            halted: false,
            pressured: 0,
            failed: None,
            active: Duration::ZERO,
            idle: Duration::ZERO,
        };
        let tally = writer.transaction(|w| {
            w.start_metadata(utc_origin)?;
            w.seed_status()?;
            let mut tally = Tally::default();
            w.sync_threads(&mut tally)?;
            Ok(tally)
        })?;
        writer.rows_written += tally.rows;
        writer.threads_written.extend(tally.threads);
        Ok(writer)
    }

    fn start_metadata(&mut self, utc_origin: Duration) -> Result<(), String> {
        let config = &self.config;
        let build = match crate::win32::resources::execution_mode() {
            Ok(crate::win32::resources::ExecutionMode::Shipping) => "shipping",
            Ok(crate::win32::resources::ExecutionMode::Development) => "development",
            Ok(crate::win32::resources::ExecutionMode::Scenario) => "scenario",
            Err(_) => "unknown",
        };
        let exe = std::env::current_exe()
            .map(|path| path.display().to_string())
            .unwrap_or_default();
        let chunk_bytes = super::buffer::CHUNK_BYTES;
        let entries: Vec<(&str, String)> = vec![
            ("schema_version", SCHEMA_VERSION.to_string()),
            ("platform", "windows".into()),
            ("pressure", config.pressure.as_str().into()),
            ("work_counters", crate::work::Op::names()),
            ("host_version", env!("CARGO_PKG_VERSION").into()),
            ("wire_version", crate::wire::VERSION.to_string()),
            ("app_name", super::config::app_name()),
            ("exe_path", exe),
            ("build_kind", build.into()),
            ("arch", std::env::consts::ARCH.into()),
            ("os_version", os_version()),
            ("detail_requested", config.detail.name().into()),
            ("detail_effective", config.detail.name().into()),
            (
                "buffer_bytes",
                (self.shared.chunks * chunk_bytes).to_string(),
            ),
            ("chunk_bytes", chunk_bytes.to_string()),
            ("chunk_count", self.shared.chunks.to_string()),
            (
                "summary_buffer_bytes",
                super::buffer::SUMMARY_BYTES.to_string(),
            ),
            ("max_bytes", config.max_bytes.to_string()),
            ("alloc_sample_rate", config.alloc_sample.max(1).to_string()),
            (
                "alloc_sample_always_bytes",
                super::ALLOC_ALWAYS_BYTES.to_string(),
            ),
            ("qpc_frequency", self.clock.frequency.to_string()),
            ("clock_source", "QueryPerformanceCounter".into()),
            ("utc_origin_unix_ns", utc_origin.as_nanos().to_string()),
            (
                "started_utc",
                super::config::utc_stamp(utc_origin.as_secs()),
            ),
            (
                "cpu_count",
                std::thread::available_parallelism()
                    .map_or(0, usize::from)
                    .to_string(),
            ),
            ("pid", std::process::id().to_string()),
            ("path", config.path.display().to_string()),
            ("clean_shutdown", "0".into()),
            ("final_state", "recording".into()),
            ("stopped_seq", "0".into()),
        ];
        for (key, value) in &entries {
            put(&mut self.stmts.metadata, &[T(key), T(value)])?;
        }
        Ok(())
    }

    fn seed_status(&mut self) -> Result<(), String> {
        let mut seed = self.db.prepare(
            "INSERT INTO measurement_status (family, required_detail, status, reason) \
             VALUES (?1, ?2, ?3, ?4)",
        )?;
        for &family in Family::ALL {
            put(
                &mut seed,
                &[
                    T(family.name()),
                    T(family.detail().name()),
                    T("unfinalized"),
                    T("the session has not finished"),
                ],
            )?;
        }
        for (family, detail, status, reason) in [
            (
                "samples",
                "summary",
                "unfinalized",
                "the session has not finished",
            ),
            (
                "spec_step_work",
                "summary",
                "unfinalized",
                "the session has not finished",
            ),
            (
                "spec_step_spans",
                "summary",
                "unfinalized",
                "the session has not finished",
            ),
            (
                "main_thread",
                "summary",
                "not_recorded",
                "This family is not recorded on Windows.",
            ),
            (
                "input_waits",
                "summary",
                "not_recorded",
                "This family is not recorded on Windows.",
            ),
            (
                "request_work",
                "summary",
                "not_recorded",
                "This family is not recorded on Windows.",
            ),
            (
                "idle_work",
                "standard",
                "not_recorded",
                "This family is not recorded on Windows.",
            ),
            (
                "surface_frames",
                "standard",
                "not_recorded",
                "This family is not recorded on Windows.",
            ),
            (
                "gpu_timing",
                "full",
                "unavailable",
                "the host does not time GPU work",
            ),
        ] {
            put(&mut seed, &[T(family), T(detail), T(status), T(reason)])?;
        }
        Ok(())
    }

    /// Run `body` in one `BEGIN IMMEDIATE` ... `COMMIT`.
    fn transaction<R>(
        &mut self,
        body: impl FnOnce(&mut Writer) -> Result<R, String>,
    ) -> Result<R, String> {
        self.db.exec("BEGIN IMMEDIATE")?;
        let result = body(self).and_then(|value| self.db.exec("COMMIT").map(|()| value));
        match result {
            Ok(value) => {
                self.transactions += 1;
                Ok(value)
            }
            Err(error) => {
                let _ = self.db.exec("ROLLBACK");
                Err(error)
            }
        }
    }

    fn writing(&self) -> bool {
        self.failed.is_none() && !self.halted
    }

    fn fail(&mut self, error: String) {
        if self.failed.is_none() {
            self.failed = Some(error);
        }
        super::halt();
    }

    fn run(mut self) -> Option<String> {
        let mut pressed = false;
        loop {
            let waited = Instant::now();
            let wake = self.shared.wait(WAIT, BATCH_CHUNKS);
            let woke = Instant::now();
            self.idle += woke - waited;
            if let Some(stop) = wake.stop {
                // The app is waiting on the drain now.
                set_priority(true);
                return self.finish(wake.chunks, stop);
            }
            let waiting = wake.chunks.len() + wake.backlog;
            if pressed != (waiting > if pressed { CAUGHT_UP } else { PRESSURE }) {
                pressed = !pressed;
                self.pressured += u64::from(pressed);
                set_priority(pressed);
            }
            // Every wake drains the samples and the summary lane, ready
            // chunks or not.
            self.batch(wake.chunks, None);
            self.active += woke.elapsed();
        }
    }

    /// Write the queued samples and the summary lane's records, then
    /// `chunks`, the gaps found since the last batch and, at stop, the
    /// records stranded in threads' chunks.
    fn batch(&mut self, chunks: Vec<Chunk>, stranded_at: Option<u64>) {
        let stranded = stranded_at.map(|at| self.stranded(at)).unwrap_or_default();
        let gaps = self.losses();
        let samples = self.shared.take_samples();
        self.shared.take_summaries(&mut self.summaries);
        let summaries = std::mem::take(&mut self.summaries);
        let dirty = self.shared.threads().iter().any(|entry| entry.is_dirty());
        if summaries.is_empty()
            && chunks.is_empty()
            && gaps.is_empty()
            && samples.is_empty()
            && !dirty
        {
            self.summaries = summaries;
            return self.shared.recycle(chunks);
        }
        if self.writing() {
            let result = self.transaction(|w| {
                let mut tally = Tally::default();
                w.sync_threads(&mut tally)?;
                for sample in &samples {
                    w.insert_sample(sample, &mut tally)?;
                }
                // Summaries next: they are what the capture must not lose.
                for (thread, bytes) in summaries.records() {
                    w.insert_encoded(thread, bytes, &mut tally)?;
                }
                for chunk in &chunks {
                    w.insert_chunk(chunk, &mut tally)?;
                }
                for &(thread, family, lost, first, last) in gaps.iter().chain(&stranded) {
                    w.insert_gap(thread, family, lost, first, last)?;
                    tally.rows += 1;
                }
                Ok(tally)
            });
            match result {
                Ok(tally) => {
                    for (total, n) in self.records.iter_mut().zip(tally.records) {
                        *total += n;
                    }
                    self.rows_written += tally.rows;
                    self.samples += tally.samples;
                    self.spec_step_work_rows += tally.spec_step_work_rows;
                    self.spec_step_span_rows += tally.spec_step_span_rows;
                    self.threads_written.extend(tally.threads);
                }
                Err(error) => {
                    self.fail(error);
                    self.discard(&summaries, &chunks);
                }
            }
            self.check_size();
        } else {
            self.discard(&summaries, &chunks);
        }
        self.summaries = summaries;
        self.summaries.clear();
        self.shared.recycle(chunks);
    }

    /// Count the records that will not be written.
    fn discard(&mut self, summaries: &Summaries, chunks: &[Chunk]) {
        let encoded = summaries
            .records()
            .map(|(_, bytes)| bytes)
            .chain(chunks.iter().map(Chunk::bytes));
        for mut bytes in encoded {
            while let Some((record, len)) = packet::decode(bytes) {
                self.discarded[record.family() as usize] += 1;
                bytes = &bytes[len..];
            }
        }
    }

    /// Producer losses since the last call, as gap rows.
    fn losses(&self) -> Vec<(u32, Family, u64, u64, u64)> {
        let mut gaps = Vec::new();
        for entry in self.shared.threads() {
            for (loss, &family) in entry.take_losses().iter().zip(Family::ALL) {
                if loss.lost > 0 {
                    gaps.push((entry.id, family, loss.lost, loss.first, loss.last));
                }
            }
        }
        gaps
    }

    /// Records still in threads' own chunks at stop, which the stopping
    /// thread could not reach. They are lost; say so.
    fn stranded(&mut self, at: u64) -> Vec<(u32, Family, u64, u64, u64)> {
        let mut gaps = Vec::new();
        for entry in self.shared.threads() {
            let (counts, since) = entry.take_pending();
            for (&count, &family) in counts.iter().zip(Family::ALL) {
                if count > 0 {
                    self.unflushed[family as usize] += u64::from(count);
                    gaps.push((entry.id, family, u64::from(count), since, at));
                }
            }
        }
        gaps
    }

    /// Write `threads` rows for new or renamed threads, before any row
    /// that refers to them.
    fn sync_threads(&mut self, tally: &mut Tally) -> Result<(), String> {
        for entry in self.shared.threads() {
            if !entry.take_dirty() {
                continue;
            }
            let name = entry.name();
            let role = thread_role_from_name(&name);
            let first = self.clock.at(entry.first);
            let exited = entry.exited_at().map(|at| self.clock.at(at));
            let written = put(
                &mut self.stmts.thread,
                &[
                    I(entry.id.into()),
                    I(entry.os_tid.into()),
                    T(&name),
                    T(role),
                    I(first),
                    I(first),
                    opt(exited),
                ],
            );
            if let Err(error) = written {
                // Retry with the next batch.
                entry.mark_dirty();
                return Err(error);
            }
            tally.rows += 1;
            tally.threads.push(entry.id);
        }
        Ok(())
    }

    fn insert_chunk(&mut self, chunk: &Chunk, tally: &mut Tally) -> Result<(), String> {
        let mut bytes = chunk.bytes();
        while !bytes.is_empty() {
            let Some((record, len)) = packet::decode(bytes) else {
                self.corrupt_chunks += 1;
                break;
            };
            bytes = &bytes[len..];
            let family = record.family();
            let rows = self.insert(chunk.thread, record, Some(tally))?;
            tally.rows += rows;
            tally.records[family as usize] += 1;
        }
        Ok(())
    }

    /// Insert one record from the summary lane.
    fn insert_encoded(
        &mut self,
        thread: u32,
        bytes: &[u8],
        tally: &mut Tally,
    ) -> Result<(), String> {
        let Some((record, _)) = packet::decode(bytes) else {
            self.corrupt_chunks += 1;
            return Ok(());
        };
        let family = record.family();
        let rows = self.insert(thread, record, Some(tally))?;
        tally.rows += rows;
        tally.records[family as usize] += 1;
        Ok(())
    }

    /// Insert one record's rows; returns how many.
    fn insert(
        &mut self,
        thread: u32,
        record: Record,
        tally: Option<&mut Tally>,
    ) -> Result<u64, String> {
        let c = self.clock;
        let t = I(thread.into());
        let s = &mut self.stmts;
        match record {
            Record::Thread {
                id,
                os_tid,
                name,
                first,
            } => {
                let first_ns = c.at(first);
                let role = thread_role_from_name(&name);
                put(
                    &mut s.thread,
                    &[
                        I(id.into()),
                        I(os_tid.into()),
                        T(&name),
                        T(role),
                        I(first_ns),
                        I(first_ns),
                        Null,
                    ],
                )?;
            }
            Record::Tick(k) => put(
                &mut s.tick,
                &[
                    u(k.id),
                    t,
                    T(k.kind.unwrap_or(TickKind::Other).name()),
                    I(c.at(k.start)),
                    I(c.at(k.end)),
                    I(c.dur(k.turn)),
                    I(c.dur(k.apply)),
                    I(c.dur(k.sync)),
                    I(c.dur(k.layout)),
                    I(c.dur(k.arrange)),
                    I(c.dur(k.paint)),
                    I(k.turns.into()),
                    u(k.command_bytes),
                    I(k.effects_started.into()),
                    I(k.effects_completed.into()),
                    I(k.rasters_queued.into()),
                    u(k.alloc_bytes),
                    u(k.alloc_calls),
                    u(k.free_calls),
                    u(k.live_bytes),
                    u(k.peak_live_bytes),
                ],
            )?,
            Record::Turn(k) => put(
                &mut s.turn,
                &[
                    u(k.id),
                    t,
                    u(k.tick),
                    T(k.kind.name()),
                    I(c.at(k.start)),
                    I(c.at(k.end)),
                    I(c.dur(k.engine_ticks)),
                    I(c.dur(k.apply_ticks)),
                    I(k.node.into()),
                    I(k.handler.into()),
                    u(k.effect_id),
                    I(k.payload_bytes.into()),
                    I(k.command_bytes.into()),
                    u(k.alloc_bytes),
                    u(k.alloc_calls),
                    I(k.coalesced.into()),
                    I(k.answers.into()),
                    I(k.effects_started.into()),
                    I(if k.effects_start > 0 {
                        c.at(k.effects_start)
                    } else {
                        0
                    }),
                    I(k.readers_tested.into()),
                ],
            )?,
            Record::Sync(k) => put(
                &mut s.sync,
                &[
                    u(k.id),
                    t,
                    u(k.tick),
                    I(c.at(k.start)),
                    I(c.at(k.end)),
                    I(k.turns.into()),
                    u(k.command_bytes),
                    I(k.changed.into()),
                    I(k.structure.into()),
                    I(k.removed.into()),
                    I(k.full.into()),
                    I(0),
                    I(c.dur(k.layout)),
                    I(c.dur(k.arrange)),
                    I(c.dur(k.paint)),
                    T(&k.changed_paths),
                ],
            )?,
            Record::SyncMount(k) => put(
                &mut s.sync,
                &[
                    u(k.id),
                    t,
                    u(k.tick),
                    I(c.at(k.start)),
                    I(c.at(k.end)),
                    I(k.turns.into()),
                    u(k.command_bytes),
                    I(k.changed.into()),
                    I(k.structure.into()),
                    I(k.removed.into()),
                    I(1),
                    I(1),
                    I(c.dur(k.layout)),
                    I(c.dur(k.arrange)),
                    I(c.dur(k.paint)),
                    T(&k.changed_paths),
                ],
            )?,
            Record::SyncWork { sync, op, count } => {
                put(&mut s.sync_work, &[u(sync), T(op.name()), u(count)])?
            }
            Record::Finding {
                sync,
                kind,
                op,
                value,
                per_node,
            } => put(
                &mut s.finding,
                &[
                    u(sync),
                    T(kind.name()),
                    op.map_or(Null, |op| T(op.name())),
                    u(value),
                    u(per_node),
                ],
            )?,
            Record::Log {
                at,
                turn_id,
                level,
                text,
            } => {
                let at_ns = c.at(at);
                let kind = log_kind(level);
                put(
                    &mut s.log,
                    &[
                        t,
                        u(turn_id),
                        I(at_ns),
                        T(kind),
                        T(&text),
                        I(at_ns),
                        T(level.name()),
                        T(&text),
                    ],
                )?;
            }
            Record::SpecStep(step) => {
                put(
                    &mut s.spec_step,
                    &[
                        T(&step.spec),
                        T(&step.spec),
                        T(&step.test),
                        T(&step.test),
                        T(&step.step),
                        T(&step.step),
                        T(&json_strings(&step.args)),
                        I(step.line.into()),
                        I(step.column.into()),
                        I(step.column.into()),
                        I(c.at(step.start)),
                        I(c.at(step.end)),
                        I(step.gdi_before.into()),
                        I(step.gdi_after.into()),
                        I(step.user_before.into()),
                        I(step.user_after.into()),
                        u(step.peak_working_set),
                        u(step.peak_working_set),
                        T(&step.expectation),
                        I(step.passed.into()),
                    ],
                )?;
                let id = self.db.last_insert_rowid();
                for &(op, count) in &step.work {
                    put(&mut s.spec_step_work, &[I(id), T(op.name()), u(count)])?;
                }
                for &(span, total, calls) in &step.spans {
                    put(
                        &mut s.spec_step_span,
                        &[
                            I(id),
                            T(span.name()),
                            I(c.dur(total)),
                            u(calls),
                            T(spec_step_span_phase(span)),
                        ],
                    )?;
                }
                if let Some(tally) = tally {
                    tally.spec_step_work_rows += step.work.len() as u64;
                    tally.spec_step_span_rows += step.spans.len() as u64;
                }
                return Ok(1 + (step.work.len() + step.spans.len()) as u64);
            }
            Record::Effect(e) => put(
                &mut s.effect,
                &[
                    t,
                    u(e.effect_id),
                    u(e.effect_id),
                    I(e.kind.into()),
                    T(e.event.name()),
                    I(c.at(e.at)),
                    u(e.bytes),
                    if e.outcome.is_empty() {
                        Null
                    } else {
                        T(e.outcome)
                    },
                    u(e.turn),
                ],
            )?,
            Record::Span(k) => put(
                &mut s.span,
                &[
                    t,
                    T(k.span.name()),
                    I(c.at(k.start)),
                    I(c.at(k.end)),
                    I(k.depth.into()),
                    u(k.arg),
                ],
            )?,
            Record::Input(k) => put(
                &mut s.input,
                &[
                    u(k.id),
                    t,
                    I(k.msg.into()),
                    I(k.os_time_ms.into()),
                    I(c.at(k.received)),
                    u(k.turn),
                    opt(k.turn_end.map(|at| c.at(at))),
                    u(k.sync),
                    opt(k.sync_end.map(|at| c.at(at))),
                    opt(k.painted.map(|at| c.at(at))),
                ],
            )?,
            Record::Message {
                tick,
                msg,
                hwnd,
                start,
                end,
            } => put(
                &mut s.message,
                &[
                    t,
                    u(tick),
                    I(msg.into()),
                    u(hwnd),
                    I(c.at(start)),
                    I(c.at(end)),
                ],
            )?,
            Record::NativeCall { sync, at, op, hwnd } => put(
                &mut s.native_call,
                &[t, u(sync), I(c.at(at)), T(op.name()), u(hwnd)],
            )?,
            Record::Command {
                turn,
                opcode,
                count,
                bytes,
            } => put(
                &mut s.command,
                &[u(turn), I(opcode.into()), I(count.into()), u(bytes)],
            )?,
            Record::Allocation {
                at,
                kind,
                address,
                prior_address,
                bytes,
                prior_bytes,
                turn,
                weight,
                prior_weight,
            } => put(
                &mut s.allocation,
                &[
                    t,
                    I(c.at(at)),
                    T(kind.name()),
                    u(address),
                    u(prior_address),
                    u(bytes),
                    u(prior_bytes),
                    u(turn),
                    I(weight.into()),
                    I(prior_weight.into()),
                ],
            )?,
            Record::AllocTotal(a) => put(
                &mut s.alloc_total,
                &[
                    t,
                    u(a.turn),
                    I(c.at(a.start)),
                    I(c.at(a.end)),
                    u(a.allocs),
                    u(a.reallocs),
                    u(a.frees),
                    u(a.allocated_bytes),
                    u(a.released_bytes),
                    u(a.classes[0]),
                    u(a.classes[1]),
                    u(a.classes[2]),
                    u(a.classes[3]),
                    u(a.classes[4]),
                ],
            )?,
            Record::WorkerJob(job) => put(
                &mut s.worker_job,
                &[
                    t,
                    u(job.effect_id),
                    T(&job.task),
                    I(c.at(job.queued)),
                    I(c.at(job.started)),
                    I(c.at(job.ended)),
                    T(job.wait.name()),
                    u(job.declared),
                    u(job.reserved),
                    u(job.peak),
                    u(job.retained),
                    T(job.outcome.name()),
                    u(job.run_ns),
                    u(job.host_ns),
                    u(job.paused_cpu_ns),
                    u(job.paused_memory_ns),
                    u(job.slices),
                    I(job.restarts.into()),
                    u(job.clock_deliveries),
                    u(job.tail_deliveries),
                    u(job.host_stops),
                    u(job.max_host_call_ns),
                    u(job.max_host_gap_ns),
                    opt(job.cancel_requested.map(|at| c.at(at))),
                    opt(job.cancel_done.map(|at| c.at(at))),
                    u(job.arena_peak_usable),
                    u(job.arena_peak_committed),
                    u(job.host_peak_bytes),
                    u(job.stack_peak_bytes),
                    u(job.released_bytes),
                    T(job.released_by.name()),
                ],
            )?,
            Record::WorkerSlice(slice) => put(
                &mut s.worker_slice,
                &[
                    t,
                    u(slice.job_id),
                    u(slice.effect_id),
                    I(c.at(slice.start)),
                    I(c.at(slice.end)),
                    T(slice.end_reason.name()),
                    u(slice.ip),
                ],
            )?,
            Record::PreemptTicker(ticker) => put(
                &mut s.preempt_ticker,
                &[
                    t,
                    I(c.at(ticker.at)),
                    u(ticker.attempts),
                    u(ticker.deliveries),
                    u(ticker.refused_depth),
                    u(ticker.refused_fiber),
                    u(ticker.refused_outside),
                    u(ticker.refused_want),
                    u(ticker.retries),
                    u(ticker.upkeep),
                    u(ticker.apc_failures),
                ],
            )?,
            Record::WorkerBudget(budget) => put(
                &mut s.worker_budget,
                &[
                    t,
                    I(c.at(budget.at)),
                    u(budget.budget),
                    u(budget.reserved),
                    u(budget.committed),
                    I(budget.running.into()),
                    I(budget.waiting_cpu.into()),
                    I(budget.waiting_memory.into()),
                    I(budget.low_memory.into()),
                ],
            )?,
            Record::ArenaReleased(released) => put(
                &mut s.arena_released,
                &[
                    t,
                    I(c.at(released.at)),
                    u(released.job_id),
                    u(released.usable_bytes),
                    u(released.blocks),
                ],
            )?,
            Record::SpecRule(rule) => put(
                &mut s.spec_rule,
                &[
                    T(&rule.rule),
                    T(&rule.place),
                    T(&rule.measure),
                    R(f64::from_bits(rule.most_bits)),
                    T(&rule.fix),
                ],
            )?,
            Record::Transition(tr) => {
                self.max_transition_seq = self.max_transition_seq.max(tr.seq);
                put(
                    &mut s.transition,
                    &[
                        u(tr.seq),
                        t,
                        I(c.at(tr.at)),
                        u(tr.turn_id),
                        T(tr.kind.name()),
                        T(&tr.model),
                        T(&tr.instance),
                        T(&tr.action),
                        T(&tr.args),
                    ],
                )?;
            }
        }
        Ok(1)
    }

    fn insert_gap(
        &mut self,
        thread: u32,
        family: Family,
        lost: u64,
        first: u64,
        last: u64,
    ) -> Result<(), String> {
        let c = self.clock;
        let seq_start = self.next_gap_seq;
        let seq_end = seq_start + lost.saturating_sub(1);
        self.next_gap_seq = seq_end + 1;
        put(
            &mut self.stmts.gap,
            &[
                u(seq_start),
                u(seq_end),
                I(thread.into()),
                T(family.name()),
                u(lost),
                u(lost),
                I(c.at(first)),
                I(c.at(last)),
            ],
        )
    }

    /// One `samples` row and its `thread_samples` rows.
    fn insert_sample(&mut self, sample: &Sample, tally: &mut Tally) -> Result<(), String> {
        put(
            &mut self.stmts.sample,
            &[
                I(self.clock.at(sample.at)),
                I(sample.gdi_handles.into()),
                I(sample.user_handles.into()),
                u(sample.working_set),
                u(sample.private_bytes),
                u(sample.effects_queued),
                u(sample.workers_running),
                u(sample.raster_backlog),
                u(sample.storage_queued),
                u(sample.roc_live_bytes),
                u(sample.roc_peak_bytes),
                u(sample.threads_live),
                u(sample.recorder_bytes),
                u(sample.backlog_bytes),
            ],
        )?;
        let id = self.db.last_insert_rowid();
        tally.rows += 1;
        tally.samples += 1;
        for &(thread, user, kernel) in &sample.threads {
            if self.threads_written.contains(&thread) || tally.threads.contains(&thread) {
                put(
                    &mut self.stmts.thread_sample,
                    &[I(id), I(thread.into()), u(user), u(kernel)],
                )?;
                tally.rows += 1;
            }
        }
        Ok(())
    }

    /// Enforce the size cap. Past seven eighths of it, detail families
    /// stop; at the cap, recording stops.
    fn check_size(&mut self) {
        let pages = match self.db.query_i64("PRAGMA page_count") {
            Ok(pages) => pages.unwrap_or(0),
            Err(error) => return self.fail(error),
        };
        self.output_bytes = pages * self.page_size;
        let max = self.config.max_bytes as i64;
        if self.limited_at.is_none() && self.output_bytes >= max / 8 * 7 {
            self.limited_at = Some(self.clock.now());
            super::limit_detail();
        }
        if !self.halted && self.output_bytes >= max {
            self.halted = true;
            super::halt();
        }
    }

    /// Drain the last chunks and finalize the capture.
    fn finish(mut self, chunks: Vec<Chunk>, stop: Stop) -> Option<String> {
        let started = Instant::now();
        let mut chunks = chunks;
        chunks.extend(self.shared.close());
        // The last sample shows the process as recording ended.
        drop(self.sampler.take());
        self.shared.queue_sample(sampler::take(&self.shared));
        self.batch(chunks, Some(crate::work::ticks()));
        if let Err(error) = self.finalize(stop) {
            self.fail(error);
        }
        self.active += started.elapsed();
        super::summary::summarize(&self.db).ok()
    }

    fn finalize(&mut self, stop: Stop) -> Result<(), String> {
        // Indexes too costly to keep up per insert, built once from
        // sorted rows. A crashing app's stop waits only briefly, so it
        // leaves them for the reader.
        let deferred = if self.failed.is_some() {
            "skipped"
        } else if stop.ending == Ending::Crashed {
            "skipped: the app crashed"
        } else {
            self.db.exec(DEFERRED_INDEXES)?;
            "built"
        };
        let violations = if self.failed.is_none() {
            self.db.query_rows("PRAGMA foreign_key_check", 4)?.len()
        } else {
            0
        };
        let clean = matches!(stop.ending, Ending::Normal | Ending::Reload)
            && self.failed.is_none()
            && violations == 0;
        let final_state = if self.failed.is_some() {
            "recorder_failed"
        } else if stop.ending == Ending::Crashed {
            "app_crashed"
        } else if self.limited_at.is_some() {
            "output_limit"
        } else {
            "complete"
        };
        let writer_cpu = self
            .own
            .cpu_ns()
            .map(|(user, kernel, _)| (user + kernel) as i64);
        let omitted: Vec<u64> = Family::ALL
            .iter()
            .map(|&family| {
                let i = family as usize;
                self.shared.omitted(family) + self.discarded[i] + self.unflushed[i]
            })
            .collect();
        // A capture that failed mid-way may still accept these writes; if
        // not, recorder_failed in memory is all there is.
        self.transaction(|w| {
            w.finalize_status(&omitted)?;
            w.db.exec(&format!(
                "INSERT INTO recorder_health (id, transactions, chunks, chunk_high_water, \
                 summary_high_water_bytes, output_bytes, rows_written, omitted_events, \
                 output_limited, writer_failed, writer_error, writer_active_ns, \
                 writer_idle_ns, writer_cpu_ns) VALUES \
                 (1, {}, {}, {}, {}, {}, {}, {}, {}, {}, NULL, {}, {}, {})",
                w.transactions + 1,
                w.shared.chunks,
                w.shared.high_water(),
                w.shared.summary_high_water(),
                w.output_bytes,
                w.rows_written,
                omitted.iter().sum::<u64>(),
                u8::from(w.limited_at.is_some()),
                u8::from(w.failed.is_some()),
                w.active.as_nanos(),
                w.idle.as_nanos(),
                writer_cpu.map_or("NULL".into(), |ns| ns.to_string()),
            ))?;
            if let Some(error) = w.failed.clone() {
                let mut update =
                    w.db.prepare("UPDATE recorder_health SET writer_error = ?1 WHERE id = 1")?;
                put(&mut update, &[T(&error)])?;
            }
            let stopped_seq = w.max_transition_seq.max(super::last_transition_seq());
            let drain = stop.at.elapsed().as_nanos().to_string();
            let mut entries = vec![
                ("clean_shutdown", if clean { "1" } else { "0" }.to_string()),
                ("final_state", final_state.into()),
                ("ending", stop.ending.name().into()),
                ("stopped_seq", stopped_seq.to_string()),
                ("rows_written", w.rows_written.to_string()),
                ("drain_ns", drain),
                (
                    "output_limited",
                    u8::from(w.limited_at.is_some()).to_string(),
                ),
                ("foreign_key_violations", violations.to_string()),
                ("corrupt_chunks", w.corrupt_chunks.to_string()),
                ("writer_priority_raised", w.pressured.to_string()),
                ("deferred_indexes", deferred.into()),
            ];
            if clean {
                let removed =
                    crate::wire::nodes_removed_total().saturating_sub(w.base_nodes_removed);
                let kept = crate::wire::nodes_kept_total();
                entries.push(("nodes_removed", removed.to_string()));
                entries.push(("nodes_kept", kept.to_string()));
            }
            for (key, value) in &entries {
                put(&mut w.stmts.metadata, &[T(key), T(value)])?;
            }
            Ok(())
        })?;
        self.db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    fn finalize_status(&mut self, omitted: &[u64]) -> Result<(), String> {
        let effective = self.config.detail;
        let failed = self.failed.clone();
        let threads = self.threads_written.len() as u64;
        for (&family, &lost) in Family::ALL.iter().zip(omitted) {
            let rows = if family == Family::Thread {
                threads.max(self.records[family as usize])
            } else {
                self.records[family as usize]
            };
            let (status, reason) = if family.detail() > effective {
                (
                    "not_recorded",
                    format!(
                        "the capture's detail level ({}) excludes it",
                        effective.name()
                    ),
                )
            } else if let Some(error) = &failed {
                ("partial", format!("the recorder failed: {error}"))
            } else if lost > 0 {
                ("partial", format!("{lost} records were lost; see gaps"))
            } else if family.detail() > Detail::Summary
                && let Some(at) = self.limited_at
            {
                (
                    "partial",
                    format!("the output limit stopped this family at {at} ns"),
                )
            } else if self.halted {
                ("partial", "the output limit stopped recording".into())
            } else {
                ("complete", "every record was written".into())
            };
            put(
                &mut self.stmts.status,
                &[T(family.name()), T(status), T(&reason), u(rows), u(lost)],
            )?;
            if family == Family::SpecStep {
                put(
                    &mut self.stmts.status,
                    &[
                        T("spec_step_work"),
                        T(status),
                        T(&reason),
                        u(self.spec_step_work_rows),
                        u(lost),
                    ],
                )?;
                put(
                    &mut self.stmts.status,
                    &[
                        T("spec_step_spans"),
                        T(status),
                        T(&reason),
                        u(self.spec_step_span_rows),
                        u(lost),
                    ],
                )?;
            }
        }
        let samples_lost = self.shared.samples_lost();
        let (status, reason) = match &failed {
            Some(error) => ("partial", format!("the recorder failed: {error}")),
            None if samples_lost > 0 => (
                "partial",
                format!("{samples_lost} samples were dropped while the writer was behind"),
            ),
            None => ("complete", "sampled every 100 ms".into()),
        };
        put(
            &mut self.stmts.status,
            &[
                T("samples"),
                T(status),
                T(&reason),
                u(self.samples),
                u(samples_lost),
            ],
        )
    }
}

/// A JSON array of strings, for `spec_steps.args`.
fn json_strings(items: &[String]) -> String {
    let mut out = String::from("[");
    for (i, item) in items.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push('"');
        for c in item.chars() {
            match c {
                '"' => out.push_str("\\\""),
                '\\' => out.push_str("\\\\"),
                '\n' => out.push_str("\\n"),
                '\r' => out.push_str("\\r"),
                '\t' => out.push_str("\\t"),
                c if u32::from(c) < 0x20 => out.push_str(&format!("\\u{:04x}", u32::from(c))),
                c => out.push(c),
            }
        }
        out.push('"');
    }
    out.push(']');
    out
}

/// Run at normal priority while `pressed`, else below normal.
fn set_priority(pressed: bool) {
    use windows_sys::Win32::System::Threading::{
        GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_BELOW_NORMAL, THREAD_PRIORITY_NORMAL,
    };
    let priority = if pressed {
        THREAD_PRIORITY_NORMAL
    } else {
        THREAD_PRIORITY_BELOW_NORMAL
    };
    // SAFETY: The pseudo-handle names this thread.
    unsafe { SetThreadPriority(GetCurrentThread(), priority) };
}

/// e.g. "10.0.26100.2605 24H2", from the registry, which unlike
/// `GetVersionEx` does not depend on the executable's manifest.
fn os_version() -> String {
    use windows_sys::Win32::System::Registry::{
        HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW,
    };
    let key: Vec<u16> = "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\0"
        .encode_utf16()
        .collect();
    let text = |name: &str| -> Option<String> {
        let name: Vec<u16> = name.encode_utf16().chain([0]).collect();
        let mut buffer = [0u16; 128];
        let mut bytes = size_of_val(&buffer) as u32;
        // SAFETY: Both names are NUL-terminated and the buffer's size is
        // passed with it.
        let status = unsafe {
            RegGetValueW(
                HKEY_LOCAL_MACHINE,
                key.as_ptr(),
                name.as_ptr(),
                RRF_RT_REG_SZ,
                std::ptr::null_mut(),
                buffer.as_mut_ptr().cast(),
                &mut bytes,
            )
        };
        let len = buffer.iter().position(|&c| c == 0).unwrap_or(0);
        (status == 0).then(|| String::from_utf16_lossy(&buffer[..len]))
    };
    let mut ubr = 0u32;
    let mut bytes = size_of::<u32>() as u32;
    let name: Vec<u16> = "UBR\0".encode_utf16().collect();
    // SAFETY: As above, for a DWORD.
    let status = unsafe {
        RegGetValueW(
            HKEY_LOCAL_MACHINE,
            key.as_ptr(),
            name.as_ptr(),
            RRF_RT_REG_DWORD,
            std::ptr::null_mut(),
            (&raw mut ubr).cast(),
            &mut bytes,
        )
    };
    let build = text("CurrentBuildNumber").unwrap_or_else(|| "?".into());
    let mut version = format!("10.0.{build}");
    if status == 0 {
        version.push_str(&format!(".{ubr}"));
    }
    if let Some(display) = text("DisplayVersion") {
        version.push(' ');
        version.push_str(&display);
    }
    version
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_strings_escape() {
        assert_eq!(json_strings(&[]), "[]");
        assert_eq!(
            json_strings(&["a\"b".into(), "c\\d\n".into(), "\u{1}".into()]),
            r#"["a\"b","c\\d\n","\u0001"]"#
        );
    }

    #[test]
    fn clock_converts_ticks_to_nanoseconds() {
        let clock = Clock {
            origin: 1_000,
            frequency: 10_000_000,
        };
        assert_eq!(clock.at(1_000), 0);
        assert_eq!(clock.at(1_010), 1_000);
        assert_eq!(clock.at(990), -1_000);
        assert_eq!(clock.dur(3), 300);
    }

    #[test]
    fn os_version_names_a_build() {
        assert!(os_version().starts_with("10.0."));
    }
}
