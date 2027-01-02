"""Regression tests for Observatory SQL judge pack and check_observatory.py."""

import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

import check_observatory as check

V15_SCHEMA_SQL = """
PRAGMA foreign_keys = ON;

CREATE TABLE metadata (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
) WITHOUT ROWID;

CREATE TABLE threads (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    role TEXT NOT NULL,
    started_ns INTEGER NOT NULL,
    exited_ns INTEGER,
    os_tid INTEGER NOT NULL,
    first_ns INTEGER NOT NULL
);

CREATE TABLE ticks (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    window_id INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('deliver', 'paint', 'poll', 'other', 'scroll', 'show')),
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    turn_ns INTEGER NOT NULL,
    apply_ns INTEGER NOT NULL,
    sync_ns INTEGER NOT NULL,
    layout_ns INTEGER NOT NULL,
    paint_ns INTEGER NOT NULL,
    effects_started INTEGER NOT NULL,
    effects_completed INTEGER NOT NULL,
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    free_calls INTEGER NOT NULL,
    live_bytes INTEGER NOT NULL,
    peak_live_bytes INTEGER NOT NULL,
    arrange_ns INTEGER NOT NULL DEFAULT 0,
    turns INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    rasters_queued INTEGER NOT NULL DEFAULT 0,
    forced_display_ns INTEGER NOT NULL DEFAULT 0,
    run_loop_id INTEGER NOT NULL DEFAULT 0,
    suspended_ns INTEGER NOT NULL DEFAULT 0,
    cpu_ns INTEGER NOT NULL DEFAULT 0,
    suspended_cpu_ns INTEGER NOT NULL DEFAULT 0,
    dispatched INTEGER NOT NULL DEFAULT 0 CHECK (dispatched IN (0, 1))
);

CREATE TABLE surface_frames (
    id INTEGER PRIMARY KEY,
    tick_id INTEGER NOT NULL REFERENCES ticks (id),
    surface_id INTEGER NOT NULL,
    surface TEXT NOT NULL,
    renderer TEXT NOT NULL CHECK (renderer IN ('metal', 'core-graphics')),
    refresh_ns INTEGER NOT NULL,
    target_ns INTEGER NOT NULL,
    drawn_for_ns INTEGER NOT NULL,
    draw_ns INTEGER NOT NULL,
    presented_ns INTEGER,
    gpu_ns INTEGER,
    skipped INTEGER NOT NULL CHECK (skipped IN (0, 1))
);
CREATE INDEX frames_by_tick ON surface_frames (tick_id);

CREATE TABLE audio_clicks (
    id INTEGER PRIMARY KEY,
    heard_ns INTEGER NOT NULL,
    latency_ns INTEGER NOT NULL
);

CREATE TABLE turns (
    id INTEGER PRIMARY KEY,
    tick_id INTEGER NOT NULL,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    kind TEXT NOT NULL CHECK (kind IN ('mount', 'event', 'handles', 'effect-answer', 'opportunity', 'private')),
    node INTEGER NOT NULL,
    handler INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    engine_ns INTEGER NOT NULL,
    apply_ns INTEGER NOT NULL,
    payload_bytes INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    coalesced INTEGER NOT NULL CHECK (coalesced IN (0, 1)),
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    answers INTEGER NOT NULL,
    effect_id INTEGER NOT NULL,
    cpu_ns INTEGER NOT NULL,
    engine_cpu_ns INTEGER NOT NULL,
    effects_started INTEGER NOT NULL,
    effects_start_ns INTEGER NOT NULL,
    readers_tested INTEGER NOT NULL
);

CREATE TABLE logs (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    turn_id INTEGER NOT NULL,
    at_ns INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('dbg', 'expect_failed', 'crashed', 'notice')),
    message TEXT NOT NULL,
    ts_ns INTEGER NOT NULL,
    level TEXT NOT NULL,
    text TEXT NOT NULL
);

CREATE TABLE gaps (
    seq_start INTEGER PRIMARY KEY,
    seq_end INTEGER NOT NULL,
    family TEXT NOT NULL,
    dropped INTEGER NOT NULL,
    id INTEGER NOT NULL,
    thread_id INTEGER NOT NULL,
    lost INTEGER NOT NULL,
    first_ns INTEGER,
    last_ns INTEGER
) WITHOUT ROWID;

CREATE TABLE measurement_status (
    family TEXT PRIMARY KEY,
    status TEXT NOT NULL CHECK (status IN ('unfinalized', 'complete', 'partial', 'not_recorded', 'unavailable')),
    dropped INTEGER NOT NULL,
    reason TEXT NOT NULL,
    required_detail TEXT NOT NULL,
    rows_recorded INTEGER NOT NULL,
    omitted_events INTEGER NOT NULL
) WITHOUT ROWID;

CREATE TABLE recorder_health (
    key TEXT PRIMARY KEY,
    value INTEGER NOT NULL,
    id INTEGER NOT NULL UNIQUE CHECK (id = 1),
    transactions INTEGER,
    chunks INTEGER,
    chunk_high_water INTEGER,
    summary_high_water_bytes INTEGER,
    output_bytes INTEGER,
    rows_written INTEGER,
    omitted_events INTEGER,
    output_limited INTEGER,
    writer_failed INTEGER,
    writer_error TEXT,
    writer_active_ns INTEGER,
    writer_idle_ns INTEGER,
    writer_cpu_ns INTEGER,
    waits INTEGER NOT NULL,
    wait_ns INTEGER NOT NULL
) WITHOUT ROWID;

CREATE VIEW recorder_counters AS
    SELECT key, value FROM recorder_health
    UNION ALL SELECT 'transactions', transactions FROM recorder_health
    UNION ALL SELECT 'peak_buffer_bytes', chunk_high_water FROM recorder_health
    UNION ALL SELECT 'output_bytes', output_bytes FROM recorder_health
    UNION ALL SELECT 'omitted_events', omitted_events FROM recorder_health
    UNION ALL SELECT 'output_limited', output_limited FROM recorder_health
    UNION ALL SELECT 'writer_failed', writer_failed FROM recorder_health
    UNION ALL SELECT 'waits', waits FROM recorder_health
    UNION ALL SELECT 'wait_ns', wait_ns FROM recorder_health;

CREATE TABLE transitions (
    seq INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    at_ns INTEGER NOT NULL,
    turn_id INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('step', 'snapshot')),
    model TEXT NOT NULL,
    instance TEXT NOT NULL,
    action TEXT NOT NULL,
    args TEXT NOT NULL
);

CREATE INDEX ticks_by_start ON ticks (start_ns);
CREATE INDEX turns_by_tick ON turns (tick_id);
CREATE INDEX turns_by_handler ON turns (node, handler);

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
    changed_paths TEXT NOT NULL,
    window_id INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX syncs_by_tick ON syncs (tick_id);

CREATE TABLE sync_work (
    sync_id INTEGER NOT NULL REFERENCES syncs (id),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (sync_id, op)
) WITHOUT ROWID;

CREATE TABLE idle_work (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    window_id INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    op TEXT NOT NULL,
    count INTEGER NOT NULL
);

CREATE TABLE size_requests (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    window_id INTEGER NOT NULL,
    sync_id INTEGER REFERENCES syncs (id),
    end_ns INTEGER NOT NULL,
    path TEXT NOT NULL,
    view TEXT NOT NULL,
    count INTEGER NOT NULL
);
CREATE INDEX size_requests_by_sync ON size_requests (sync_id);

CREATE TABLE findings (
    id INTEGER PRIMARY KEY,
    sync_id INTEGER NOT NULL REFERENCES syncs (id),
    kind TEXT NOT NULL CHECK (kind IN ('per-node', 'whole-redraw', 'paint-in-sync')),
    op TEXT NOT NULL,
    value INTEGER NOT NULL,
    per_node INTEGER NOT NULL
);
CREATE INDEX findings_by_sync ON findings (sync_id);

CREATE TABLE effects (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    effect_id INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    event TEXT NOT NULL CHECK (event IN ('waiting', 'requested', 'queued', 'started', 'progress', 'completed', 'delivered', 'cancelled', 'timed-out')),
    ts_ns INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    outcome TEXT,
    turn_id INTEGER NOT NULL,
    request INTEGER NOT NULL
);
CREATE TABLE request_work (
    request INTEGER NOT NULL,
    part TEXT NOT NULL CHECK (part IN ('request', 'prepare', 'after-end')),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (request, part, op)
) WITHOUT ROWID;
CREATE INDEX effects_by_effect ON effects (effect_id, ts_ns);
CREATE INDEX effects_by_request ON effects (request, ts_ns);
CREATE INDEX effects_by_ts ON effects (ts_ns);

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

CREATE TABLE input (
    id INTEGER PRIMARY KEY,
    window_id INTEGER NOT NULL,
    msg INTEGER NOT NULL,
    os_time_ms INTEGER,
    received_ns INTEGER NOT NULL,
    turn_id INTEGER,
    turn_end_ns INTEGER,
    sync_id INTEGER,
    sync_end_ns INTEGER,
    painted_ns INTEGER
);
CREATE INDEX input_by_received ON input (received_ns);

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
    recorder_backlog_bytes INTEGER NOT NULL,
    threads_os INTEGER NOT NULL,
    wakeups INTEGER NOT NULL,
    fds_open INTEGER NOT NULL
);
CREATE INDEX samples_by_ts ON samples (ts_ns);

CREATE TABLE handle_samples (
    sample_id INTEGER NOT NULL REFERENCES samples (id),
    kind TEXT NOT NULL,
    open INTEGER NOT NULL,
    PRIMARY KEY (sample_id, kind)
) WITHOUT ROWID;

CREATE TABLE thread_samples (
    sample_id INTEGER NOT NULL REFERENCES samples (id),
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    user_ns INTEGER NOT NULL,
    kernel_ns INTEGER NOT NULL,
    PRIMARY KEY (sample_id, thread_id)
) WITHOUT ROWID;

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

CREATE TABLE native_calls (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    sync_id INTEGER NOT NULL,
    ts_ns INTEGER NOT NULL,
    op TEXT NOT NULL,
    hwnd INTEGER NOT NULL
);
CREATE INDEX native_calls_by_sync ON native_calls (sync_id);

CREATE TABLE commands (
    turn_id INTEGER NOT NULL REFERENCES turns (id),
    opcode INTEGER NOT NULL,
    count INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    PRIMARY KEY (turn_id, opcode)
) WITHOUT ROWID;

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
    class_large INTEGER NOT NULL,
    UNIQUE (thread_id, turn_id)
);
CREATE INDEX alloc_totals_by_turn ON alloc_totals (turn_id);

CREATE TABLE allocations (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    at_ns INTEGER NOT NULL,
    ts_ns INTEGER GENERATED ALWAYS AS (at_ns) VIRTUAL,
    kind TEXT NOT NULL CHECK (kind IN ('alloc', 'realloc', 'free')),
    address INTEGER NOT NULL,
    prior_address INTEGER,
    bytes INTEGER NOT NULL,
    prior_bytes INTEGER,
    turn_id INTEGER NOT NULL,
    weight INTEGER NOT NULL,
    prior_weight INTEGER NOT NULL
);
CREATE INDEX allocations_by_turn ON allocations (turn_id);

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
    cpu_ns INTEGER NOT NULL,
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
    released_by TEXT NOT NULL CHECK (released_by IN ('owner', 'claimant')),
    alloc_calls INTEGER NOT NULL,
    alloc_bytes INTEGER NOT NULL,
    prepare_alloc_calls INTEGER NOT NULL,
    prepare_alloc_bytes INTEGER NOT NULL,
    waits INTEGER NOT NULL,
    stop_tries INTEGER NOT NULL,
    gave_way INTEGER NOT NULL,
    refusals INTEGER NOT NULL,
    ready_ns INTEGER NOT NULL
);
CREATE INDEX worker_jobs_by_task ON worker_jobs (task);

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

CREATE TABLE arena_released (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    ts_ns INTEGER NOT NULL,
    job_id INTEGER NOT NULL,
    usable_bytes INTEGER NOT NULL,
    blocks INTEGER NOT NULL
);
CREATE INDEX arena_released_by_job ON arena_released (job_id);

CREATE TABLE main_thread (
    id INTEGER PRIMARY KEY,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    wait_ns INTEGER NOT NULL,
    tick_id INTEGER NOT NULL,
    turn_id INTEGER NOT NULL,
    turn_kind TEXT NOT NULL,
    working_ns INTEGER NOT NULL,
    own_threads_ns INTEGER NOT NULL,
    engine_own_threads_ns INTEGER NOT NULL,
    waiting_ns INTEGER NOT NULL,
    engine_waiting_ns INTEGER NOT NULL,
    recorder_ns INTEGER NOT NULL,
    suspended_ns INTEGER NOT NULL,
    unseen_ns INTEGER NOT NULL
);
CREATE INDEX main_thread_by_start ON main_thread (start_ns);

CREATE TABLE input_waits (
    id INTEGER PRIMARY KEY,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    cpu_ns INTEGER NOT NULL
);
CREATE INDEX input_waits_by_start ON input_waits (start_ns);

CREATE TABLE spec_rules (
    id INTEGER PRIMARY KEY,
    rule TEXT NOT NULL CHECK (rule IN ('limit', 'most-for-each', 'jobs', 'digest')),
    place TEXT NOT NULL,
    measure TEXT NOT NULL,
    most REAL NOT NULL CHECK (most > 0),
    fix TEXT NOT NULL,
    UNIQUE (rule, place, measure)
);

CREATE TABLE spec_steps (
    id INTEGER PRIMARY KEY,
    spec_file TEXT NOT NULL,
    test_name TEXT NOT NULL,
    step_text TEXT NOT NULL,
    line INTEGER NOT NULL,
    col INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    peak_rss_bytes INTEGER NOT NULL,
    expectation TEXT NOT NULL,
    passed INTEGER
);

CREATE TABLE spec_step_work (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (step_id, op)
) WITHOUT ROWID;

CREATE TABLE spec_step_spans (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    phase TEXT NOT NULL CHECK (phase IN ('engine', 'apply', 'layout')),
    duration_ns INTEGER NOT NULL,
    PRIMARY KEY (step_id, phase)
) WITHOUT ROWID;
"""

ALL_24_QUERIES = (
    "allocations.sql",
    "checks.sql",
    "compare.sql",
    "effects.sql",
    "findings.sql",
    "frames.sql",
    "growth.sql",
    "health.sql",
    "idle_work.sql",
    "input_latency.sql",
    "launch.sql",
    "logs.sql",
    "mounts.sql",
    "resources.sql",
    "rises.sql",
    "slow_ticks.sql",
    "spec_steps.sql",
    "summary.sql",
    "syncs.sql",
    "targets.sql",
    "transition_at.sql",
    "transitions.sql",
    "turns.sql",
    "workers.sql",
)


def insert_row(db, table, **fields):
    columns = db.execute(f"PRAGMA table_info({table})").fetchall()
    defaults = {
        "id": 1,
        "thread_id": 1,
        "tick_id": 1,
        "sync_id": 1,
        "turn_id": 1,
        "window_id": 1,
        "sample_id": 1,
        "step_id": 1,
        "kind": "other",
        "op": "set-text",
        "event": "requested",
        "outcome": "ok",
        "wait": "none",
        "released_by": "owner",
        "end_reason": "finished",
        "renderer": "core-graphics",
        "rule": "digest",
        "part": "request",
        "phase": "engine",
        "role": "main",
        "name": "ui",
        "key": "health",
        "family": "ticks",
        "status": "complete",
        "required_detail": "summary",
        "reason": "",
        "level": "notice",
        "text": "",
        "message": "",
        "changed_paths": "window",
        "args": "",
        "action": "step",
        "model": "handle_table",
        "instance": "page-1",
        "task": "work",
        "surface": "main",
        "path": "window",
        "view": "label",
        "spec_file": "tests/specs/a.scm",
        "test_name": "a",
        "step_text": "(click)",
        "expectation": "(expect-work)",
        "place": "mount 1",
        "measure": "whole-turn",
        "fix": "",
        "most": 1.0,
        "passed": 1,
    }
    values = {**defaults, **fields}
    args = [
        values.get(col[1], 0 if col[2] in ("INTEGER", "REAL") else "")
        for col in columns
        if col[5] >= 0 and col[1] != "ts_ns" or (table != "allocations" and col[1] == "ts_ns")
    ]
    cols = [
        col[1]
        for col in columns
        if col[1] != "ts_ns" or table != "allocations"
    ]
    db.execute(
        f"INSERT INTO {table} ({','.join(cols)}) VALUES ({','.join('?' * len(args))})",
        args,
    )


def seed_clean_windows_db(db, *, with_spec=False):
    db.executescript(V15_SCHEMA_SQL)
    db.executemany(
        "INSERT INTO metadata (key, value) VALUES (?, ?)",
        [
            ("schema_version", "15"),
            ("platform", "windows"),
            ("clean_shutdown", "1"),
            ("final_state", "complete"),
            ("nodes_removed", "0"),
            ("nodes_kept", "0"),
            ("work_counters", "set-text,view-create,view-remove"),
            ("pressure", "drop"),
        ],
    )
    for fam in check.REQUIRED:
        insert_row(db, "measurement_status", family=fam, status="complete", dropped=0)
    for fam in check.MACOS_ONLY:
        insert_row(
            db,
            "measurement_status",
            family=fam,
            status="not_recorded",
            dropped=0,
            reason="not recorded on Windows",
        )
    if with_spec:
        for fam in ("spec_rules", "spec_steps", "spec_step_work", "spec_step_spans", "effects", "worker_jobs"):
            insert_row(db, "measurement_status", family=fam, status="complete", dropped=0)
    else:
        insert_row(
            db,
            "measurement_status",
            family="spec_rules",
            status="not_recorded",
            dropped=0,
            reason="not a spec run",
        )
    insert_row(db, "threads", id=1, name="ui", role="main", os_tid=1, first_ns=0, started_ns=0, exited_ns=None)
    insert_row(db, "recorder_health", id=1, key="health", value=0, writer_failed=0, output_limited=0, omitted_events=0)
    insert_row(db, "ticks", id=1, thread_id=1, kind="deliver", start_ns=1_000_000, end_ns=20_000_000, turns=1)
    insert_row(
        db,
        "turns",
        id=1,
        tick_id=1,
        thread_id=1,
        kind="mount",
        start_ns=1_000_000,
        end_ns=15_000_000,
        engine_ns=5_000_000,
        apply_ns=4_000_000,
    )
    insert_row(
        db,
        "syncs",
        id=1,
        thread_id=1,
        tick_id=1,
        start_ns=10_000_000,
        end_ns=14_000_000,
        is_mount=1,
        full_sync=1,
        changed=1,
    )


def seed_sized_capture(path, size, step_rows, *, spec_stem="list"):
    """Create a v15 sized capture DB at path.

    step_rows: list of (step_id, step_text, line, expectation, work_dict, turn_allocs, turn_bytes)
    """
    Path(path).unlink(missing_ok=True)
    with closing(sqlite3.connect(path)) as db:
        seed_clean_windows_db(db, with_spec=True)
        insert_row(db, "spec_rules", id=1, rule="digest", place="digest", measure="abc", most=1.0)
        tick_id = 2
        turn_id = 2
        t_ns = 100_000_000
        for step_id, step_text, line, expectation, work_dict, turn_allocs, turn_bytes in step_rows:
            step_start = t_ns
            insert_row(db, "ticks", id=tick_id, kind="deliver", start_ns=t_ns + 1_000_000, end_ns=t_ns + 4_000_000, turns=1)
            insert_row(
                db,
                "turns",
                id=turn_id,
                tick_id=tick_id,
                kind="event",
                start_ns=t_ns + 1_000_000,
                end_ns=t_ns + 3_000_000,
                engine_ns=1_000_000,
                apply_ns=1_000_000,
                alloc_calls=turn_allocs,
                alloc_bytes=turn_bytes,
            )
            step_end = t_ns + 5_000_000
            insert_row(
                db,
                "spec_steps",
                id=step_id,
                spec_file=f"tests/specs/{spec_stem}@{size}.scm",
                test_name=spec_stem,
                step_text=step_text,
                line=line,
                col=3,
                start_ns=step_start,
                end_ns=step_end,
                expectation=expectation,
                passed=1,
            )
            for op, count in work_dict.items():
                insert_row(db, "spec_step_work", step_id=step_id, op=op, count=count)
            insert_row(db, "spec_step_spans", step_id=step_id, phase="engine", duration_ns=1_000_000)
            tick_id += 1
            turn_id += 1
            t_ns += 20_000_000
        db.commit()


class ObservatoryJudgeTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        seed_clean_windows_db(self.db)

    def test_clean_windows_capture_passes_with_not_recorded_families(self):
        errors, findings, _ms = check.inspect(self.db, shared=False)
        self.assertEqual(errors, [])
        self.assertEqual(findings, {})

    def test_nodes_kept_nonzero_fails_leak_check(self):
        self.db.execute("SAVEPOINT clean")
        self.db.execute("UPDATE metadata SET value='5' WHERE key='nodes_removed'")
        self.db.execute("UPDATE metadata SET value='2' WHERE key='nodes_kept'")
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("nodes_kept:" in e and "2 of 5" in e for e in errors), errors)
        self.db.execute("ROLLBACK TO clean")

        self.db.execute("DELETE FROM metadata WHERE key='nodes_kept'")
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("nodes_kept:" in e for e in errors), errors)
        self.db.execute("ROLLBACK TO clean")

    def test_catches_missing_partial_and_unfinalized_families(self):
        for fam in check.REQUIRED:
            with self.subTest(missing=fam):
                self.db.execute("SAVEPOINT s")
                self.db.execute("DELETE FROM measurement_status WHERE family=?", (fam,))
                errors, _, _ = check.inspect(self.db, shared=False)
                self.assertTrue(any(f"family: " in e and fam in e for e in errors), errors)
                self.db.execute("ROLLBACK TO s")

            with self.subTest(partial=fam):
                self.db.execute("SAVEPOINT s")
                self.db.execute("UPDATE measurement_status SET status='partial', omitted_events=2 WHERE family=?", (fam,))
                errors, _, _ = check.inspect(self.db, shared=False)
                self.assertTrue(errors, f"expected error for partial {fam}")
                self.db.execute("ROLLBACK TO s")

        for mac_fam in check.MACOS_ONLY:
            for bad_state in ("partial", "unfinalized"):
                with self.subTest(macos_family=mac_fam, state=bad_state):
                    self.db.execute("SAVEPOINT s")
                    self.db.execute("UPDATE measurement_status SET status=? WHERE family=?", (bad_state, mac_fam))
                    errors, _, _ = check.inspect(self.db, shared=False)
                    self.assertTrue(any(mac_fam in e for e in errors), errors)
                    self.db.execute("ROLLBACK TO s")

    def test_spec_steps_require_spec_rules_and_pass_checks(self):
        insert_row(self.db, "spec_steps", id=1, passed=1)
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("spec_rules" in e for e in errors), errors)

        self.db.execute("UPDATE measurement_status SET status='complete' WHERE family='spec_rules'")
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertEqual(errors, [])

        self.db.execute("UPDATE spec_steps SET passed=0 WHERE id=1")
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("spec_steps:" in e for e in errors), errors)

    def test_rises_handles_windows_not_recorded_main_thread(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            before = tmp / "before.db"
            after = tmp / "after.db"
            for path, turn_end_ns, allocs in ((before, 6_000_000, 10), (after, 50_000_000, 50)):
                with closing(sqlite3.connect(path)) as db:
                    seed_clean_windows_db(db, with_spec=True)
                    insert_row(db, "ticks", id=2, kind="deliver", start_ns=30_000_000, end_ns=90_000_000, turns=1)
                    insert_row(
                        db,
                        "turns",
                        id=2,
                        tick_id=2,
                        kind="event",
                        start_ns=30_000_000,
                        end_ns=30_000_000 + turn_end_ns,
                        engine_ns=2_000_000,
                        apply_ns=2_000_000,
                        alloc_calls=allocs,
                        alloc_bytes=allocs * 64,
                    )
                    db.commit()

            with closing(sqlite3.connect(before.as_uri() + "?mode=ro", uri=True)) as db:
                db.execute("ATTACH DATABASE ? AS other", (after.as_uri() + "?mode=ro",))
                check.run_sql_script(db, check.load_query("targets"))
                rows = check.run_sql_script(db, check.load_query("rises"))[-1]

            self.assertTrue(rows)
            self.assertEqual(rows[0][0], "complete", rows[0])
            changes = {(row[2], row[3], row[6]) for row in rows}
            self.assertIn(("fails", "more work", "allocations"), changes)
            self.assertIn(("fails", "new miss", "whole turn"), changes)

    def test_catches_shutdown_health_gaps_logs_and_workers(self):
        for mutation in (
            "DELETE FROM metadata WHERE key='clean_shutdown'",
            "UPDATE metadata SET value='app_crashed' WHERE key='final_state'",
            "UPDATE recorder_health SET omitted_events=1",
            "DELETE FROM recorder_health",
            "DELETE FROM turns",
            "DELETE FROM syncs",
            "INSERT INTO gaps VALUES (1,1,'ticks',1,1,1,1,0,1)",
        ):
            with self.subTest(mutation=mutation):
                self.db.execute("SAVEPOINT s")
                self.db.execute(mutation)
                errors, _, _ = check.inspect(self.db, shared=False)
                self.assertTrue(errors, f"expected failure for {mutation}")
                self.db.execute("ROLLBACK TO s")

        self.db.execute("SAVEPOINT logs_worker")
        insert_row(self.db, "logs", id=1, kind="crashed", message="boom")
        insert_row(self.db, "worker_jobs", id=1, outcome="lost-memory")
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("logs:" in e for e in errors), errors)
        self.assertTrue(any("worker:" in e for e in errors), errors)

        # Expecting the lost-memory job via spec_rules clears the worker error.
        insert_row(self.db, "spec_rules", id=1, rule="jobs", place="jobs", measure="lost-memory", most=1.0)
        errors, _, _ = check.inspect(self.db, shared=False)
        self.assertFalse(any("worker:" in e for e in errors), errors)
        self.db.execute("ROLLBACK TO logs_worker")

    def test_findings_exceeding_targets_sql(self):
        # Diagnostic miss (40 ms > 16 ms target, <= 160 ms freeze): passes with 'miss' finding.
        self.db.execute("SAVEPOINT t")
        insert_row(self.db, "ticks", id=2, kind="deliver", start_ns=50_000_000, end_ns=95_000_000, turns=1)
        insert_row(self.db, "turns", id=2, tick_id=2, kind="event", start_ns=50_000_000, end_ns=90_000_000, engine_ns=20_000_000, apply_ns=5_000_000)
        errors, findings, _ = check.inspect(self.db, shared=False)
        self.assertEqual(errors, [])
        self.assertEqual(findings["miss"], 1)
        self.db.execute("ROLLBACK TO t")

        # Over freeze_ns (200 ms > 160 ms, <= 320 ms ci_room*freeze): fails locally, warns on CI.
        self.db.execute("SAVEPOINT t")
        insert_row(self.db, "ticks", id=2, kind="deliver", start_ns=50_000_000, end_ns=255_000_000, turns=1)
        insert_row(self.db, "turns", id=2, tick_id=2, kind="event", start_ns=50_000_000, end_ns=250_000_000, engine_ns=5_000_000, apply_ns=5_000_000)
        errors_local, findings_local, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("freeze" in e for e in errors_local), errors_local)
        self.assertEqual(findings_local["freeze"], 1)
        errors_ci, _, _ = check.inspect(self.db, shared=True)
        self.assertEqual(errors_ci, [])
        self.db.execute("ROLLBACK TO t")

        # Way over freeze (400 ms > 320 ms): fails even when shared=True.
        self.db.execute("SAVEPOINT t")
        insert_row(self.db, "ticks", id=2, kind="deliver", start_ns=50_000_000, end_ns=455_000_000, turns=1)
        insert_row(self.db, "turns", id=2, tick_id=2, kind="event", start_ns=50_000_000, end_ns=450_000_000, engine_ns=5_000_000, apply_ns=5_000_000)
        errors_ci, _, _ = check.inspect(self.db, shared=True)
        self.assertTrue(any("freeze" in e for e in errors_ci), errors_ci)
        self.db.execute("ROLLBACK TO t")

        # Sentry work findings fail.
        for kind in ("paint-in-sync", "per-node", "whole-redraw"):
            with self.subTest(finding_kind=kind):
                self.db.execute("SAVEPOINT f")
                insert_row(self.db, "findings", id=1, sync_id=1, kind=kind, op="paint", value=300, per_node=16)
                errors, findings, _ = check.inspect(self.db, shared=False)
                self.assertTrue(any(kind in e for e in errors), errors)
                self.assertEqual(findings[kind], 1)
                self.db.execute("ROLLBACK TO f")

    def test_findings_catches_tickless_engine_thread_turns(self):
        # Windows TurnExecutor::EngineThread emits event / effect-answer / handles turns with tick_id = 0.
        # 1. Windows mode (main_thread = not_recorded): >200 ms engine_ns triggers fails/freeze even when shared=True.
        for turn_kind in ("event", "effect-answer", "handles"):
            with self.subTest(mode="windows_not_recorded", turn_kind=turn_kind):
                self.db.execute("SAVEPOINT tickless")
                insert_row(
                    self.db,
                    "turns",
                    id=2,
                    tick_id=0,
                    kind=turn_kind,
                    start_ns=50_000_000,
                    end_ns=300_000_000,
                    engine_ns=250_000_000,
                    apply_ns=5_000_000,
                    effect_id=7 if turn_kind == "effect-answer" else 0,
                )
                errors, findings, _ = check.inspect(self.db, shared=True)
                self.assertTrue(any("freeze" in e and "engine and Roc" in e for e in errors), errors)
                self.assertEqual(findings["freeze"], 1)
                self.db.execute("ROLLBACK TO tickless")

        # 2. Sampled mode (main_thread = complete): tick_id = 0 turn with >200 ms engine_ns also fails.
        self.db.execute("SAVEPOINT tickless_sampled")
        self.db.execute("UPDATE measurement_status SET status='complete' WHERE family IN ('main_thread', 'input_waits')")
        insert_row(
            self.db,
            "turns",
            id=2,
            tick_id=0,
            kind="event",
            start_ns=50_000_000,
            end_ns=300_000_000,
            engine_ns=250_000_000,
            apply_ns=5_000_000,
            cpu_ns=250_000_000,
            engine_cpu_ns=250_000_000,
        )
        insert_row(
            self.db,
            "main_thread",
            id=1,
            start_ns=50_000_000,
            end_ns=300_000_000,
            wait_ns=0,
            tick_id=0,
            turn_id=2,
            turn_kind="event",
            working_ns=250_000_000,
        )
        errors, findings, _ = check.inspect(self.db, shared=False)
        self.assertTrue(any("freeze" in e and "engine and Roc" in e for e in errors), errors)
        self.assertEqual(findings["freeze"], 1)
        self.db.execute("ROLLBACK TO tickless_sampled")

    def test_rises_preserves_tickless_engine_thread_turns(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            before = tmp / "before.db"
            after = tmp / "after.db"
            for path, dur_ns, allocs in ((before, 6_000_000, 10), (after, 50_000_000, 50)):
                with closing(sqlite3.connect(path)) as db:
                    seed_clean_windows_db(db, with_spec=True)
                    insert_row(
                        db,
                        "turns",
                        id=2,
                        tick_id=0,
                        kind="event",
                        start_ns=30_000_000,
                        end_ns=30_000_000 + dur_ns,
                        engine_ns=dur_ns - 1_000_000,
                        apply_ns=1_000_000,
                        alloc_calls=allocs,
                        alloc_bytes=allocs * 64,
                    )
                    insert_row(
                        db,
                        "effects",
                        id=1,
                        effect_id=1,
                        kind=8,
                        event="requested",
                        ts_ns=35_000_000,
                        turn_id=2,
                        request=1,
                    )
                    insert_row(
                        db,
                        "turns",
                        id=3,
                        tick_id=0,
                        kind="effect-answer",
                        start_ns=90_000_000,
                        end_ns=90_000_000 + dur_ns,
                        engine_ns=dur_ns - 1_000_000,
                        apply_ns=1_000_000,
                        effect_id=1,
                        answers=1,
                        alloc_calls=allocs,
                        alloc_bytes=allocs * 64,
                    )
                    db.commit()

            with closing(sqlite3.connect(before.as_uri() + "?mode=ro", uri=True)) as db:
                db.execute("ATTACH DATABASE ? AS other", (after.as_uri() + "?mode=ro",))
                check.run_sql_script(db, check.load_query("targets"))
                rows = check.run_sql_script(db, check.load_query("rises"))[-1]

            self.assertTrue(rows)
            self.assertEqual(rows[0][0], "complete", rows[0])
            found = {(row[2], row[3], row[4], row[6]) for row in rows}
            self.assertIn(("fails", "more work", "event 1", "allocations"), found)
            self.assertIn(("fails", "new miss", "event 1", "whole turn"), found)
            self.assertIn(("fails", "more work", "effect-answer 1", "allocations"), found)
            self.assertIn(("fails", "new miss", "effect-answer 1", "whole turn"), found)

    def test_growth_passing_and_failing_three_size_regressions(self):
        sizes = (8, 64, 512)
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            paths = [tmp / f"list@{s}.db" for s in sizes]

            # Passing: constant step stays flat (20, 20, 20), linear step scales linearly (100, 800, 6400).
            for path, s in zip(paths, sizes):
                seed_sized_capture(
                    path,
                    s,
                    [
                        (1, "(click \"const\")", 10, "(expect-growth constant)", {"set-text": 20}, 20, 2048),
                        (2, "(click \"lin\")", 12, "(expect-growth linear)", {"set-text": s * 10}, s * 10, s * 128),
                    ],
                )
            errors, findings = check.verify_growth(*paths)
            self.assertEqual(errors, [])
            self.assertGreater(findings["growth:ok"], 0)

            # Failing: constant step grows linearly (grows), linear step grows quadratically (superlinear).
            for path, s in zip(paths, sizes):
                seed_sized_capture(
                    path,
                    s,
                    [
                        (1, "(click \"const\")", 10, "(expect-growth constant)", {"set-text": s * 10}, s * 10, s * 256),
                        (2, "(click \"lin\")", 12, "(expect-growth linear)", {"set-text": s * s}, s * s, s * s * 64),
                    ],
                )
            errors, findings = check.verify_growth(*paths)
            self.assertTrue(any("should be constant" in e for e in errors), errors)
            self.assertTrue(any("should be linear" in e for e in errors), errors)
            self.assertGreater(findings["growth:grows"], 0)
            self.assertGreater(findings["growth:superlinear"], 0)

            # Failing: most-for-each bound exceeded ('over').
            for path, s in zip(paths, sizes):
                seed_sized_capture(
                    path,
                    s,
                    [
                        (1, "(click \"bound\")", 15, "(expect-growth constant (set-text <= 50))", {"set-text": 10 if s < 512 else 90}, 20, 2048),
                    ],
                )
                with closing(sqlite3.connect(path)) as db:
                    insert_row(db, "spec_rules", id=2, rule="most-for-each", place="growth 1", measure="set-text", most=50.0)
                    db.commit()
            errors, findings = check.verify_growth(*paths)
            self.assertTrue(any("most-for-each" in e for e in errors), errors)
            self.assertGreater(findings["growth:over"], 0)

    def test_verify_transcript_runs_sized_growth_and_checks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            app = root / "examples" / "counter"
            (app / "src").mkdir(parents=True)
            (app / "src" / "main.roc").write_text("app [main] {}", encoding="utf-8")
            (app / "tests" / "specs").mkdir(parents=True)
            (app / "tests" / "specs" / "list.scm").write_text("(test \"list\" (setup (sizes \"n\" 8 64 512)) (steps))", encoding="utf-8")

            lines = []
            for s in (8, 64, 512):
                folder = app / "build" / "specs" / f"list@{s}-123"
                folder.mkdir(parents=True)
                seed_sized_capture(
                    folder / "observatory.db",
                    s,
                    [(1, "(click)", 5, "(expect-growth linear)", {"set-text": s * 5}, s * 5, s * 64)],
                )
                lines.extend([f"PASS tests/specs\\list@{s}.scm", f"  Artifacts in {folder}"])

            self.assertEqual(check.verify(root, lines), 0)

    def test_bench_tea_discovery_and_three_size_growth_verification(self):
        real_cases = check.expected_cases(check.ROOT)
        for spec_name in ("keyed", "lazy", "depth", "island"):
            self.assertIn(("bench/tea", f"tests/specs/{spec_name}.scm"), real_cases)

        tea_specs = {
            "keyed": (24, 96, 320),
            "lazy": (48, 192, 640),
            "depth": (8, 32, 128),
            "island": (100, 400, 1600),
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            tea = root / "bench" / "tea"
            (tea / "src").mkdir(parents=True)
            (tea / "src" / "main.roc").write_text("app [main] {}", encoding="utf-8")
            (tea / "tests" / "specs").mkdir(parents=True)

            lines = []
            for spec_name, sizes in tea_specs.items():
                (tea / "tests" / "specs" / f"{spec_name}.scm").write_text(
                    f'(test "{spec_name}" (setup (sizes "tea-bench-size" {sizes[0]} {sizes[1]} {sizes[2]})) (steps))',
                    encoding="utf-8",
                )
                for s in sizes:
                    folder = tea / "build" / "specs" / f"{spec_name}@{s}-abc"
                    folder.mkdir(parents=True)
                    steps = [
                        (1, "(expect-growth linear)", 10, "(expect-growth linear)", {"set-text": s * 10}, s * 10, s * 64),
                        (2, '(click (button "Step"))', 14, "(expect-growth constant)", {"set-text": 20}, 20, 1024),
                    ]
                    seed_sized_capture(folder / "observatory.db", s, steps, spec_stem=spec_name)
                    lines.extend([f"PASS tests/specs\\{spec_name}@{s}.scm", f"  Artifacts in {folder}"])

            cases = check.expected_cases(root)
            self.assertEqual(cases, {("bench/tea", f"tests/specs/{n}.scm") for n in tea_specs})
            found = check.recordings(root, lines)
            self.assertEqual(len(found), 12)
            self.assertEqual(check.verify(root, lines), 0)

            # Inject a constant->linear growth regression into lazy and verify check.verify fails.
            for s in tea_specs["lazy"]:
                db_path = tea / "build" / "specs" / f"lazy@{s}-abc" / "observatory.db"
                seed_sized_capture(
                    db_path,
                    s,
                    [(1, '(click (button "Increment"))', 14, "(expect-growth constant)", {"set-text": s * 10}, s * 10, s * 64)],
                    spec_stem="lazy",
                )
            self.assertEqual(check.verify(root, lines), 1)

            # Missing one of the 3 sizes for a bench/tea spec also fails verification.
            partial_lines = [line for line in lines if "island@1600" not in line]
            self.assertEqual(check.verify(root, partial_lines), 1)

    def test_all_24_queries_and_native_compile_and_execute_on_v15(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            p_main = tmp / "main.db"
            p_other = tmp / "other.db"
            p_med = tmp / "med.db"
            p_large = tmp / "large.db"

            for path, size in ((p_main, 8), (p_other, 8), (p_med, 64), (p_large, 512)):
                seed_sized_capture(
                    path,
                    size,
                    [(1, "(click)", 5, "(expect-growth linear)", {"set-text": size * 5, "view-create": size}, size * 5, size * 64)],
                )
                with closing(sqlite3.connect(path)) as db:
                    for fam in ("samples", "thread_samples", "spans", "input", "native_calls", "messages", "commands", "allocations", "transitions", "idle_work", "surface_frames", "size_requests", "request_work"):
                        db.execute(
                            "INSERT OR REPLACE INTO measurement_status (family,status,dropped,reason,required_detail,rows_recorded,omitted_events) VALUES (?,'complete',0,'','full',1,0)",
                            (fam,),
                        )
                    insert_row(db, "samples", id=1, ts_ns=1_000_000, working_set=1024, private_bytes=2048, roc_live_bytes=512)
                    insert_row(db, "thread_samples", sample_id=1, thread_id=1, user_ns=100, kernel_ns=50)
                    insert_row(db, "handle_samples", sample_id=1, kind="gdi", open=5)
                    insert_row(db, "spans", id=1, thread_id=1, span="launch-host", start_ns=100, end_ns=500)
                    insert_row(db, "input", id=1, window_id=1, msg=256, os_time_ms=1, received_ns=1_000_000, turn_id=1, turn_end_ns=2_000_000, sync_id=1, sync_end_ns=3_000_000, painted_ns=4_000_000)
                    insert_row(db, "native_calls", id=1, sync_id=1, op="set-text", hwnd=10)
                    insert_row(db, "messages", id=1, tick_id=1, msg=256, hwnd=10, start_ns=100, end_ns=200)
                    insert_row(db, "commands", turn_id=1, opcode=1, count=1, bytes=16)
                    insert_row(db, "allocations", id=1, at_ns=100, kind="alloc", address=4096, bytes=64, turn_id=1, weight=1, prior_weight=0)
                    insert_row(db, "transitions", seq=1, at_ns=100, turn_id=1, kind="step", model="handle_table", instance="page-1", action="route", args="1 1 1")
                    insert_row(db, "effects", id=1, effect_id=1, kind=8, event="requested", ts_ns=100, turn_id=1, request=1)
                    insert_row(db, "effects", id=2, effect_id=1, kind=8, event="delivered", ts_ns=500, turn_id=1, request=1)
                    insert_row(db, "request_work", request=1, part="request", op="request-bytes", count=64)
                    insert_row(db, "worker_jobs", id=1, effect_id=1, task="work", queued_ns=100, started_ns=200, ended_ns=400, outcome="ok")
                    insert_row(db, "sync_work", sync_id=1, op="view-create", count=size)
                    insert_row(db, "logs", id=1, turn_id=1, at_ns=100, kind="notice", message="ok")
                    insert_row(db, "surface_frames", id=1, tick_id=1, surface_id=1, surface="main", renderer="core-graphics", refresh_ns=100, target_ns=200, drawn_for_ns=150, draw_ns=50, presented_ns=180, skipped=0)
                    insert_row(db, "idle_work", id=1, window_id=1, end_ns=100, op="text-draw", count=1)
                    insert_row(db, "size_requests", id=1, window_id=1, sync_id=1, end_ns=100, path="window", view="label", count=1)
                    db.commit()

            query_files = sorted(check.QUERIES.glob("*.sql"))
            found_names = {f.name for f in query_files}
            for name in ALL_24_QUERIES:
                self.assertIn(name, found_names)

            with closing(sqlite3.connect(p_main.as_uri() + "?mode=ro", uri=True)) as db:
                for qfile in query_files:
                    with self.subTest(query=qfile.name):
                        sql = qfile.read_text(encoding="utf-8")
                        db.execute("SAVEPOINT test_q;")
                        try:
                            if qfile.name in ("findings.sql", "rises.sql"):
                                check.run_sql_script(db, check.load_query("targets"))
                            if qfile.name in ("compare.sql", "rises.sql"):
                                db.execute("ATTACH DATABASE ? AS other", (p_other.as_uri() + "?mode=ro",))
                            if qfile.name == "growth.sql":
                                db.execute("ATTACH DATABASE ? AS medium", (p_med.as_uri() + "?mode=ro",))
                                db.execute("ATTACH DATABASE ? AS large", (p_large.as_uri() + "?mode=ro",))
                            params = {"seq": 10} if qfile.name == "transition_at.sql" else None
                            results = check.run_sql_script(db, sql, params=params)
                            if qfile.name != "targets.sql":
                                self.assertTrue(results, f"{qfile.name} returned no result sets")
                        finally:
                            db.execute("ROLLBACK TO test_q;")
                            db.execute("RELEASE test_q;")
                            if qfile.name in ("compare.sql", "rises.sql"):
                                db.execute("DETACH DATABASE other")
                            if qfile.name == "growth.sql":
                                db.execute("DETACH DATABASE medium")
                                db.execute("DETACH DATABASE large")

    def test_only_current_log_can_supply_a_recording(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            app = root / "examples/counter"
            folder = app / "build/specs/add-123"
            folder.mkdir(parents=True)
            (folder / "observatory.db").touch()
            self.assertFalse(check.recordings(root, []))
            log = ["PASS tests/specs\\add.scm", f"  Artifacts in {folder}"]
            self.assertIn(("counter", "tests/specs/add.scm"), check.recordings(root, log))
            with self.assertRaises(ValueError):
                check.recordings(root, log + log)


if __name__ == "__main__":
    unittest.main()
