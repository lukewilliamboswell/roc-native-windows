-- Observatory capture schema. See docs/observatory.adoc.
--
-- Every *_ns column is nanoseconds on the host's monotonic clock
-- (QueryPerformanceCounter), relative to the session origin recorded in
-- metadata. Durations are end_ns - start_ns. Ids (tick, turn, sync, ...)
-- come from one process-wide counter, so they are unique across tables.
-- An id column that names a row of another table is 0 when there is none.
-- Absent rows mean "nothing happened" only when that family's
-- measurement_status is 'complete'.

PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;

CREATE TABLE metadata (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

-- One row per family. status is finalized at stop.
CREATE TABLE measurement_status (
    family TEXT PRIMARY KEY,
    required_detail TEXT NOT NULL CHECK (required_detail IN ('summary', 'standard', 'full')),
    status TEXT NOT NULL CHECK (status IN ('unfinalized', 'complete', 'partial', 'not_recorded', 'unavailable')),
    reason TEXT NOT NULL,
    rows_recorded INTEGER NOT NULL DEFAULT 0,
    omitted_events INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE recorder_health (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    transactions INTEGER NOT NULL,
    chunks INTEGER NOT NULL,
    chunk_high_water INTEGER NOT NULL,
    summary_high_water_bytes INTEGER NOT NULL,
    output_bytes INTEGER NOT NULL,
    rows_written INTEGER NOT NULL,
    omitted_events INTEGER NOT NULL,
    output_limited INTEGER NOT NULL,
    writer_failed INTEGER NOT NULL,
    writer_error TEXT,
    writer_active_ns INTEGER NOT NULL,
    writer_idle_ns INTEGER NOT NULL,
    writer_cpu_ns INTEGER
);

CREATE TABLE threads (
    id INTEGER PRIMARY KEY,
    os_tid INTEGER NOT NULL,
    name TEXT NOT NULL,
    first_ns INTEGER NOT NULL,
    -- When a sample first found the thread exited; NULL while it ran.
    exited_ns INTEGER
);

-- One UI-thread unit of work: a pump tick, or a delivery or paint that ran
-- outside one. Phase columns are inclusive span time within the tick.
CREATE TABLE ticks (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    kind TEXT NOT NULL CHECK (kind IN ('poll', 'deliver', 'paint', 'other')),
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    turn_ns INTEGER NOT NULL,
    apply_ns INTEGER NOT NULL,
    sync_ns INTEGER NOT NULL,
    layout_ns INTEGER NOT NULL,
    arrange_ns INTEGER NOT NULL,
    paint_ns INTEGER NOT NULL,
    turns INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    effects_started INTEGER NOT NULL,
    effects_completed INTEGER NOT NULL,
    rasters_queued INTEGER NOT NULL,
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    free_calls INTEGER NOT NULL,
    live_bytes INTEGER NOT NULL,
    peak_live_bytes INTEGER NOT NULL
);
CREATE INDEX ticks_by_start ON ticks (start_ns);

-- One Roc turn. effect_id is set for effect answers.
CREATE TABLE turns (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    tick_id INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('mount', 'event', 'files', 'effect-answer', 'opportunity', 'private')),
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    node INTEGER NOT NULL,
    handler INTEGER NOT NULL,
    effect_id INTEGER NOT NULL,
    payload_bytes INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    coalesced INTEGER NOT NULL
);
CREATE INDEX turns_by_tick ON turns (tick_id);
CREATE INDEX turns_by_handler ON turns (node, handler);

-- One native sync (App::flush).
CREATE TABLE syncs (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    tick_id INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    turns INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    changed INTEGER NOT NULL,
    structure INTEGER NOT NULL,
    removed INTEGER NOT NULL,
    full_sync INTEGER NOT NULL,
    is_mount INTEGER NOT NULL DEFAULT 0,
    layout_ns INTEGER NOT NULL,
    arrange_ns INTEGER NOT NULL,
    paint_ns INTEGER NOT NULL,
    changed_paths TEXT NOT NULL
);
CREATE INDEX syncs_by_tick ON syncs (tick_id);

-- Non-zero work counters of one sync, by work::Op name.
CREATE TABLE sync_work (
    sync_id INTEGER NOT NULL,
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (sync_id, op)
) WITHOUT ROWID;

-- Budget sentry findings (work::sentry::judge) for one sync.
CREATE TABLE findings (
    id INTEGER PRIMARY KEY,
    sync_id INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('per-node', 'whole-redraw', 'paint-in-sync', 'slow')),
    op TEXT,
    value INTEGER NOT NULL,
    per_node INTEGER NOT NULL
);
CREATE INDEX findings_by_sync ON findings (sync_id);

-- Effect lifecycle events. Queue wait, run time and delivery latency are
-- differences between events of one effect_id.
CREATE TABLE effects (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    effect_id INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    event TEXT NOT NULL CHECK (event IN ('requested', 'queued', 'started', 'progress', 'completed', 'delivered', 'cancelled', 'timed-out')),
    ts_ns INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    outcome TEXT,
    turn_id INTEGER NOT NULL
);
CREATE INDEX effects_by_effect ON effects (effect_id, ts_ns);
CREATE INDEX effects_by_ts ON effects (ts_ns);

-- Timed phases on any thread (work::Span). arg is the message id for
-- 'message' spans and the effect id for job spans.
CREATE TABLE spans (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    span TEXT NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    depth INTEGER NOT NULL,
    arg INTEGER NOT NULL
);
CREATE INDEX spans_by_start ON spans (start_ns);
CREATE INDEX spans_by_thread ON spans (thread_id, start_ns);

-- Input latency: from the OS input message to the paint that showed it.
CREATE TABLE input (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    msg INTEGER NOT NULL,
    os_time_ms INTEGER NOT NULL,
    received_ns INTEGER NOT NULL,
    turn_id INTEGER NOT NULL,
    turn_end_ns INTEGER,
    sync_id INTEGER NOT NULL,
    sync_end_ns INTEGER,
    painted_ns INTEGER
);
CREATE INDEX input_by_received ON input (received_ns);

-- Process samples every 100 ms, taken by the roc-observe-sampler thread
-- whether or not the writer keeps up. private_bytes splits into the live
-- Roc heap (roc_live_bytes), the recorder's own buffers (recorder_bytes,
-- of which recorder_backlog_bytes is waiting to be written) and the rest.
-- threads_live counts threads that recorded and have not exited.
CREATE TABLE samples (
    id INTEGER PRIMARY KEY,
    ts_ns INTEGER NOT NULL,
    gdi_handles INTEGER NOT NULL,
    user_handles INTEGER NOT NULL,
    working_set INTEGER NOT NULL,
    private_bytes INTEGER NOT NULL,
    effects_queued INTEGER NOT NULL,
    workers_running INTEGER NOT NULL,
    raster_backlog INTEGER NOT NULL,
    storage_queued INTEGER NOT NULL,
    roc_live_bytes INTEGER NOT NULL,
    roc_peak_bytes INTEGER NOT NULL,
    threads_live INTEGER NOT NULL,
    recorder_bytes INTEGER NOT NULL,
    recorder_backlog_bytes INTEGER NOT NULL
);
CREATE INDEX samples_by_ts ON samples (ts_ns);

-- Per-thread CPU time at each sample.
CREATE TABLE thread_samples (
    sample_id INTEGER NOT NULL REFERENCES samples (id),
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    user_ns INTEGER NOT NULL,
    kernel_ns INTEGER NOT NULL,
    PRIMARY KEY (sample_id, thread_id)
) WITHOUT ROWID;

CREATE TABLE logs (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    level TEXT NOT NULL CHECK (level IN ('dbg', 'expect', 'crash', 'notice')),
    text TEXT NOT NULL
);

-- Full detail: every dispatched window message.
CREATE TABLE messages (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    tick_id INTEGER NOT NULL,
    msg INTEGER NOT NULL,
    hwnd INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL
);
CREATE INDEX messages_by_start ON messages (start_ns);

-- Full detail: every counted native call (work::touch).
CREATE TABLE native_calls (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    sync_id INTEGER NOT NULL,
    ts_ns INTEGER NOT NULL,
    op TEXT NOT NULL,
    hwnd INTEGER NOT NULL
);
CREATE INDEX native_calls_by_sync ON native_calls (sync_id);

-- Full detail: the view command opcodes of one turn.
CREATE TABLE commands (
    turn_id INTEGER NOT NULL,
    opcode INTEGER NOT NULL,
    count INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    PRIMARY KEY (turn_id, opcode)
) WITHOUT ROWID;

-- Every Roc allocator call, totalled per thread and turn or worker job
-- (turn_id is the job id for a job, 0 outside both), at every detail
-- level. class_* count allocs and reallocs by the new block's size:
-- up to 64 B, 1 KiB, 64 KiB, 1 MiB, and larger.
CREATE TABLE alloc_totals (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    turn_id INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    allocs INTEGER NOT NULL,
    reallocs INTEGER NOT NULL,
    frees INTEGER NOT NULL,
    allocated_bytes INTEGER NOT NULL,
    released_bytes INTEGER NOT NULL,
    class_64 INTEGER NOT NULL,
    class_1k INTEGER NOT NULL,
    class_64k INTEGER NOT NULL,
    class_1m INTEGER NOT NULL,
    class_large INTEGER NOT NULL
);
CREATE INDEX alloc_totals_by_turn ON alloc_totals (turn_id);

-- Full detail: a sample of Roc allocator calls. address matches an alloc
-- to its free. Blocks are sampled by a hash of their address, so a
-- block's alloc, reallocs and free are all present or all absent, and
-- blocks of metadata alloc_sample_always_bytes or more are always
-- present. weight is how many blocks the new block (address, bytes)
-- stands for and prior_weight the same for the block the call ends (a
-- free's address, a realloc's prior_address); 0 means that side was not
-- sampled. Estimate a total as SUM(weight * bytes), and the live heap as
-- SUM(weight * bytes - prior_weight * prior_bytes).
CREATE TABLE allocations (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('alloc', 'realloc', 'free')),
    address INTEGER NOT NULL,
    prior_address INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    prior_bytes INTEGER NOT NULL,
    turn_id INTEGER NOT NULL,
    weight INTEGER NOT NULL,
    prior_weight INTEGER NOT NULL
);
CREATE INDEX allocations_by_turn ON allocations (turn_id);

-- One row per Roc worker job run, written when a run finishes, is evicted,
-- or is abandoned. Bytes count usable arena bytes plus host bytes held for
-- the job. declared_bytes is 0 when the request left the reservation to the
-- host (`Auto`).
CREATE TABLE worker_jobs (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    effect_id INTEGER NOT NULL,
    task TEXT NOT NULL,
    queued_ns INTEGER NOT NULL,
    started_ns INTEGER NOT NULL,
    ended_ns INTEGER NOT NULL,
    wait TEXT NOT NULL CHECK (wait IN ('none', 'cpu', 'memory')),
    declared_bytes INTEGER NOT NULL,
    reserved_bytes INTEGER NOT NULL,
    peak_bytes INTEGER NOT NULL,
    retained_bytes INTEGER NOT NULL,
    outcome TEXT NOT NULL CHECK (outcome IN ('ok', 'failed', 'cancelled', 'timeout', 'evicted', 'lost-crash', 'lost-memory')),
    run_ns INTEGER NOT NULL,
    host_ns INTEGER NOT NULL,
    paused_cpu_ns INTEGER NOT NULL,
    paused_memory_ns INTEGER NOT NULL,
    slices INTEGER NOT NULL,
    restarts INTEGER NOT NULL,
    clock_deliveries INTEGER NOT NULL,
    tail_deliveries INTEGER NOT NULL,
    host_stops INTEGER NOT NULL,
    max_host_call_ns INTEGER NOT NULL,
    max_host_gap_ns INTEGER NOT NULL,
    cancel_requested_ns INTEGER,
    cancel_done_ns INTEGER,
    arena_peak_usable INTEGER NOT NULL,
    arena_peak_committed INTEGER NOT NULL,
    host_peak_bytes INTEGER NOT NULL,
    stack_peak_bytes INTEGER NOT NULL,
    released_bytes INTEGER NOT NULL,
    released_by TEXT NOT NULL CHECK (released_by IN ('owner', 'claimant'))
);
CREATE INDEX worker_jobs_by_task ON worker_jobs (task);

-- Full detail: one row per worker execution slice, with its end reason and
-- interrupted instruction pointer (0 when ended synchronously).
CREATE TABLE worker_slices (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    job_id INTEGER NOT NULL,
    effect_id INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    end_reason TEXT NOT NULL CHECK (end_reason IN ('finished', 'slice', 'parked', 'cancelled', 'timeout', 'evicted', 'upkeep', 'crashed', 'out-of-memory')),
    ip INTEGER NOT NULL
);
CREATE INDEX worker_slices_by_job ON worker_slices (job_id, start_ns);

-- Preemption ticker counters snapshot (Summary detail).
CREATE TABLE preempt_ticker (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    attempts INTEGER NOT NULL,
    deliveries INTEGER NOT NULL,
    refused_depth INTEGER NOT NULL,
    refused_fiber INTEGER NOT NULL,
    refused_outside INTEGER NOT NULL,
    refused_want INTEGER NOT NULL,
    retries INTEGER NOT NULL,
    upkeep INTEGER NOT NULL,
    apc_failures INTEGER NOT NULL
);
CREATE INDEX preempt_ticker_by_ts ON preempt_ticker (ts_ns);

-- Worker pool memory budget and job state transitions (Standard detail).
CREATE TABLE worker_budget (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    budget INTEGER NOT NULL,
    reserved INTEGER NOT NULL,
    committed INTEGER NOT NULL,
    running INTEGER NOT NULL,
    waiting_cpu INTEGER NOT NULL,
    waiting_memory INTEGER NOT NULL,
    low_memory INTEGER NOT NULL
);
CREATE INDEX worker_budget_by_ts ON worker_budget (ts_ns);

-- Wholesale worker arena releases (Standard detail), matching the live-byte
-- subtraction from `LIVE_BYTES` when an arena is torn down.
CREATE TABLE arena_released (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    job_id INTEGER NOT NULL,
    usable_bytes INTEGER NOT NULL,
    blocks INTEGER NOT NULL
);
CREATE INDEX arena_released_by_job ON arena_released (job_id);
-- allocations_by_address (address, ts_ns), which matches an alloc to its
-- free, is built when the capture is finalized: rows arrive in random
-- address order, and maintaining it per insert cut the writer's rate in
-- half. A capture that ended in a crash may lack it; metadata
-- deferred_indexes says whether it was built.

-- Scenario runs: one row per measured spec step (replaces work.txt).
CREATE TABLE spec_steps (
    id INTEGER PRIMARY KEY,
    spec TEXT NOT NULL,
    test TEXT NOT NULL,
    step TEXT NOT NULL,
    args TEXT NOT NULL, -- JSON array of strings
    line INTEGER NOT NULL,
    column INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    gdi_before INTEGER NOT NULL,
    gdi_after INTEGER NOT NULL,
    user_before INTEGER NOT NULL,
    user_after INTEGER NOT NULL,
    peak_working_set INTEGER NOT NULL,
    expectation TEXT NOT NULL,
    passed INTEGER NOT NULL
);

CREATE TABLE spec_step_work (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (step_id, op)
) WITHOUT ROWID;

CREATE TABLE spec_step_spans (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    span TEXT NOT NULL,
    total_ns INTEGER NOT NULL,
    calls INTEGER NOT NULL,
    PRIMARY KEY (step_id, span)
) WITHOUT ROWID;

-- Records the buffer refused. Every loss is counted here.
CREATE TABLE gaps (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    family TEXT NOT NULL,
    lost INTEGER NOT NULL,
    first_ns INTEGER NOT NULL,
    last_ns INTEGER NOT NULL
);
