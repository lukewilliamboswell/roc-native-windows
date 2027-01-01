# Generated from observatory/queries/ and host/src/observe/schema.sql.

Queries := [].{

	## The only version of a capture these queries read.
	capture_schema : Str
	capture_schema = "15"

	## The observatory SQLite capture schema (host/src/observe/schema.sql).
	schema_sql : Str
	schema_sql = schema_sql_text

	Entry : { name : Str, filename : Str, sql : Str }

	all : List(Entry)
	all = [
		{ name: "allocations", filename: "allocations.sql", sql: sql_allocations },
		{ name: "checks", filename: "checks.sql", sql: sql_checks },
		{ name: "compare", filename: "compare.sql", sql: sql_compare },
		{ name: "effects", filename: "effects.sql", sql: sql_effects },
		{ name: "findings", filename: "findings.sql", sql: sql_findings },
		{ name: "frames", filename: "frames.sql", sql: sql_frames },
		{ name: "growth", filename: "growth.sql", sql: sql_growth },
		{ name: "health", filename: "health.sql", sql: sql_health },
		{ name: "idle_work", filename: "idle_work.sql", sql: sql_idle_work },
		{ name: "input_latency", filename: "input_latency.sql", sql: sql_input_latency },
		{ name: "launch", filename: "launch.sql", sql: sql_launch },
		{ name: "logs", filename: "logs.sql", sql: sql_logs },
		{ name: "mounts", filename: "mounts.sql", sql: sql_mounts },
		{ name: "native", filename: "native.sql", sql: sql_native },
		{ name: "resources", filename: "resources.sql", sql: sql_resources },
		{ name: "rises", filename: "rises.sql", sql: sql_rises },
		{ name: "slow_ticks", filename: "slow_ticks.sql", sql: sql_slow_ticks },
		{ name: "spec_steps", filename: "spec_steps.sql", sql: sql_spec_steps },
		{ name: "summary", filename: "summary.sql", sql: sql_summary },
		{ name: "syncs", filename: "syncs.sql", sql: sql_syncs },
		{ name: "targets", filename: "targets.sql", sql: sql_targets },
		{ name: "transition_at", filename: "transition_at.sql", sql: sql_transition_at },
		{ name: "transitions", filename: "transitions.sql", sql: sql_transitions },
		{ name: "turns", filename: "turns.sql", sql: sql_turns },
		{ name: "workers", filename: "workers.sql", sql: sql_workers },
	]

	find : Str -> Try(Entry, [NotFound])
	find = |name| Queries.all.find_first(|entry| entry.name == name).map_err(|_| NotFound)
}

sql_allocations : Str
sql_allocations =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- allocations.sql: where does the app allocate, and does its live heap
	\\-- grow?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/allocations.sql
	\\--
	\\-- The first section uses each turn's totals. Sections 2 to 4 need heap
	\\-- samples or alloc_totals; sections 5 and 6 need sampled allocator
	\\-- calls and scale them by their weight. Check each section's evidence
	\\-- to see which families the host recorded.
	\\
	\\-- 1. Allocation per handler, from the turns' totals.
	\\WITH
	\\wanted (family) AS (VALUES ('turns'), ('alloc_totals')),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        kind,
	\\        node,
	\\        handler,
	\\        COUNT(*) AS turns,
	\\        SUM(alloc_bytes) AS alloc_bytes,
	\\        SUM(alloc_calls) AS alloc_calls,
	\\        ROUND(1.0 * SUM(alloc_bytes) / COUNT(*), 2) AS bytes_per_turn,
	\\        ROUND(1.0 * SUM(alloc_calls) / COUNT(*), 2) AS calls_per_turn,
	\\        MAX(alloc_bytes) AS max_bytes_in_one_turn
	\\    FROM turns
	\\    GROUP BY kind, node, handler
	\\    HAVING SUM(alloc_calls) > 0
	\\    ORDER BY alloc_bytes DESC
	\\    LIMIT 30
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.alloc_bytes DESC;
	\\
	\\-- 2. Live Roc heap over time, one row per second: the live size at the
	\\--    second's last sample and the peak so far, from the samples, with
	\\--    the calls and bytes allocated and released in that second.
	\\WITH
	\\wanted (family) AS (SELECT 'samples' UNION ALL SELECT 'alloc_totals'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\heap AS (
	\\    SELECT second, roc_live_bytes, roc_peak_bytes FROM (
	\\        SELECT
	\\            ts_ns / 1000000000 AS second,
	\\            roc_live_bytes,
	\\            roc_peak_bytes,
	\\            ROW_NUMBER() OVER (PARTITION BY ts_ns / 1000000000 ORDER BY ts_ns DESC, id DESC) AS rn
	\\        FROM samples
	\\    ) WHERE rn = 1
	\\),
	\\calls AS (
	\\    SELECT
	\\        end_ns / 1000000000 AS second,
	\\        SUM(allocs) AS allocs,
	\\        SUM(reallocs) AS reallocs,
	\\        SUM(frees) AS frees,
	\\        SUM(allocated_bytes) AS allocated_bytes,
	\\        SUM(released_bytes) AS released_bytes
	\\    FROM alloc_totals
	\\    GROUP BY 1
	\\),
	\\report AS (
	\\    SELECT
	\\        h.second,
	\\        ROUND(h.roc_live_bytes / 1048576.0, 2) AS live_mib,
	\\        ROUND(h.roc_peak_bytes / 1048576.0, 2) AS peak_mib,
	\\        c.allocs,
	\\        c.reallocs,
	\\        c.frees,
	\\        ROUND(c.allocated_bytes / 1048576.0, 2) AS allocated_mib,
	\\        ROUND(c.released_bytes / 1048576.0, 2) AS released_mib
	\\    FROM heap AS h
	\\    LEFT JOIN calls AS c ON c.second = h.second
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.second;
	\\
	\\-- 3. Allocation by UI handler or worker task. The two kinds of work
	\\--    have separate tables. A zero id covers calls outside turns and jobs.
	\\WITH
	\\wanted (family) AS (SELECT 'alloc_totals' UNION ALL SELECT 'turns' UNION ALL SELECT 'worker_jobs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\owned AS (
	\\    SELECT
	\\        CASE
	\\            WHEN a.turn_id = 0 THEN 'outside'
	\\            WHEN t.id IS NOT NULL THEN 'turn ' || t.kind || ' ' || t.node || '/' || t.handler
	\\            WHEN j.id IS NOT NULL THEN 'job ' || j.task
	\\            ELSE 'turn or job ' || a.turn_id
	\\        END AS owner,
	\\        a.*
	\\    FROM alloc_totals AS a
	\\    LEFT JOIN turns AS t ON t.id = a.turn_id AND t.thread_id = a.thread_id
	\\    LEFT JOIN worker_jobs AS j ON j.id = a.turn_id AND j.thread_id = a.thread_id
	\\),
	\\report AS (
	\\    SELECT
	\\        owner,
	\\        COUNT(DISTINCT turn_id) AS turns_or_jobs,
	\\        COUNT(DISTINCT thread_id) AS threads,
	\\        SUM(allocs) AS allocs,
	\\        SUM(reallocs) AS reallocs,
	\\        SUM(frees) AS frees,
	\\        ROUND(SUM(allocated_bytes) / 1048576.0, 2) AS allocated_mib,
	\\        ROUND(SUM(released_bytes) / 1048576.0, 2) AS released_mib,
	\\        ROUND(SUM(allocated_bytes - released_bytes) / 1048576.0, 2) AS net_mib
	\\    FROM owned
	\\    GROUP BY owner
	\\    ORDER BY SUM(allocated_bytes) DESC
	\\    LIMIT 30
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.allocated_mib DESC;
	\\
	\\-- 4. Allocation sizes: how many allocs and reallocs of each size class,
	\\--    from every call.
	\\WITH
	\\wanted (family) AS (SELECT 'alloc_totals'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\totals AS (
	\\    SELECT SUM(class_64) AS c1, SUM(class_1k) AS c2, SUM(class_64k) AS c3,
	\\           SUM(class_1m) AS c4, SUM(class_large) AS c5
	\\    FROM alloc_totals
	\\),
	\\report (class, size, calls) AS (
	\\    SELECT 1, '<= 64 B', c1 FROM totals
	\\    UNION ALL SELECT 2, '<= 1 KiB', c2 FROM totals
	\\    UNION ALL SELECT 3, '<= 64 KiB', c3 FROM totals
	\\    UNION ALL SELECT 4, '<= 1 MiB', c4 FROM totals
	\\    UNION ALL SELECT 5, '> 1 MiB', c5 FROM totals
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.size, r.calls
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.class;
	\\
	\\-- 5. Allocator calls per handler (full detail, estimated from the
	\\--    sample): reallocs that moved the block copy up to the smaller of
	\\--    the two sizes.
	\\WITH
	\\wanted (family) AS (SELECT 'allocations' UNION ALL SELECT 'turns' UNION ALL SELECT 'worker_jobs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\owned AS (
	\\    SELECT
	\\        CASE
	\\            WHEN a.turn_id = 0 THEN 'outside a turn'
	\\            WHEN j.id IS NOT NULL THEN 'job ' || j.task
	\\            WHEN t.id IS NULL THEN 'turn or job ' || a.turn_id
	\\            ELSE t.kind || ' ' || t.node || '/' || t.handler
	\\        END AS turn,
	\\        COALESCE(th.name, '#' || a.thread_id) AS thread,
	\\        SUM(CASE WHEN a.kind = 'alloc' THEN a.weight ELSE 0 END) AS allocs,
	\\        SUM(CASE WHEN a.kind = 'alloc' THEN a.weight * a.bytes ELSE 0 END) AS alloc_bytes,
	\\        SUM(CASE WHEN a.kind = 'realloc' THEN a.weight ELSE 0 END) AS reallocs,
	\\        SUM(CASE WHEN a.kind = 'realloc' AND a.address <> a.prior_address THEN a.weight ELSE 0 END) AS moved_reallocs,
	\\        SUM(CASE WHEN a.kind = 'realloc' AND a.address <> a.prior_address THEN a.weight * MIN(a.bytes, a.prior_bytes) ELSE 0 END) AS bytes_copied,
	\\        SUM(CASE WHEN a.kind = 'free' THEN a.prior_weight ELSE 0 END) AS frees
	\\    FROM allocations AS a
	\\    LEFT JOIN turns AS t ON t.id = a.turn_id AND t.thread_id = a.thread_id
	\\    LEFT JOIN worker_jobs AS j ON j.id = a.turn_id AND j.thread_id = a.thread_id
	\\    LEFT JOIN threads AS th ON th.id = a.thread_id
	\\    GROUP BY 1, 2
	\\),
	\\report AS (
	\\    SELECT * FROM owned ORDER BY alloc_bytes + bytes_copied DESC LIMIT 30
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.alloc_bytes + r.bytes_copied DESC;
	\\
	\\-- 6. Surviving blocks by owner (full detail, estimated from the sample):
	\\--    blocks allocated during the capture and never freed, by the turn or
	\\--    worker job that allocated them. Each qualifying block has a sampled
	\\--    birth and end, absent losses. A block with no later end survived;
	\\--    live_mib scales each by its weight. 'orphan' blocks were created
	\\--    again at an address without an end in between, which means lost
	\\--    allocation rows: check gaps. When the host marks the end of the
	\\--    workload, exclude events at or after that time on every thread.
	\\WITH
	\\wanted (family) AS (SELECT 'allocations' UNION ALL SELECT 'turns' UNION ALL SELECT 'worker_jobs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\workload AS (
	\\    SELECT CAST((SELECT value FROM metadata WHERE key = 'alloc_workload_cutoff_ns') AS INTEGER) AS cutoff_ns
	\\),
	\\touches AS (
	\\    -- Births: an alloc, or a realloc's new block.
	\\    SELECT thread_id, address AS addr, ts_ns, id, 1 AS role, bytes, weight, turn_id
	\\    FROM allocations WHERE kind IN ('alloc', 'realloc') AND weight > 0
	\\    UNION ALL
	\\    -- Ends: a free, or a realloc's old block.
	\\    SELECT thread_id, address, ts_ns, id, 0, 0, 0, turn_id
	\\    FROM allocations WHERE kind = 'free' AND prior_weight > 0
	\\    UNION ALL
	\\    SELECT thread_id, prior_address, ts_ns, id, 0, 0, 0, turn_id
	\\    FROM allocations WHERE kind = 'realloc' AND prior_weight > 0
	\\),
	\\ordered AS (
	\\    -- Roc heaps are thread-local. A different thread can reuse an address
	\\    -- before the first thread finishes reporting a moving realloc.
	\\    SELECT touches.*, LEAD(role) OVER (PARTITION BY thread_id, addr ORDER BY ts_ns, id, role) AS next_role
	\\    FROM touches CROSS JOIN workload
	\\    WHERE cutoff_ns IS NULL OR ts_ns < cutoff_ns
	\\),
	\\survivors AS (
	\\    SELECT thread_id, turn_id, bytes, weight,
	\\           CASE WHEN next_role IS NULL THEN 'live' ELSE 'orphan' END AS state
	\\    FROM ordered
	\\    WHERE role = 1 AND (next_role IS NULL OR next_role = 1)
	\\),
	\\report AS (
	\\    SELECT
	\\        CASE
	\\            WHEN s.turn_id = 0 THEN 'outside'
	\\            WHEN t.id IS NOT NULL THEN 'turn ' || t.kind || ' ' || t.node || '/' || t.handler
	\\            WHEN j.id IS NOT NULL THEN 'job ' || j.task
	\\            ELSE 'turn or job ' || s.turn_id
	\\        END AS owner,
	\\        s.state,
	\\        SUM(s.weight) AS blocks,
	\\        ROUND(SUM(s.weight * s.bytes) / 1048576.0, 2) AS live_mib
	\\    FROM survivors AS s
	\\    LEFT JOIN turns AS t ON t.id = s.turn_id AND t.thread_id = s.thread_id
	\\    LEFT JOIN worker_jobs AS j ON j.id = s.turn_id AND j.thread_id = s.thread_id
	\\    GROUP BY 1, 2
	\\    ORDER BY SUM(s.weight * s.bytes) DESC
	\\    LIMIT 30
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.live_mib DESC;
	\\

sql_checks : Str
sql_checks =
	\\-- Is a spec's recording whole, and did its app end as the spec expects?
	\\--
	\\-- Read this with `observe --judge`, which `test --observe` and the check gate
	\\-- use. A row is a rule that failed, and a sentence that says how. A good
	\\-- recording returns no rows. findings.sql judges times and native work.
	\\WITH
	\\is_macos(flag) AS (
	\\    SELECT COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') = 'macos'
	\\),
	\\has_spec_steps(flag) AS (
	\\    SELECT EXISTS (SELECT 1 FROM spec_steps)
	\\        OR EXISTS (SELECT 1 FROM measurement_status WHERE family = 'spec_steps' AND status IN ('complete', 'partial'))
	\\),
	\\required(family) AS (
	\\    VALUES ('ticks'), ('turns'), ('syncs'), ('findings'), ('logs'), ('sync_work'), ('alloc_totals')
	\\    UNION ALL
	\\    SELECT 'spec_rules' WHERE (SELECT flag FROM is_macos) OR (SELECT flag FROM has_spec_steps)
	\\    UNION ALL
	\\    SELECT column1 FROM (VALUES ('main_thread'), ('input_waits'), ('request_work'))
	\\    WHERE (SELECT flag FROM is_macos)
	\\),
	\\-- A worker fault produces both a log and a terminal job row. Judge it
	\\-- once through the job, which the spec must expect in expect-jobs.
	\\-- An unrelated page crash, a second crash or a failed expect always fails.
	\\logged_fault AS (
	\\    SELECT min(l.id) AS id
	\\    FROM logs AS l
	\\    JOIN threads AS t ON t.id = l.thread_id AND t.role = 'worker'
	\\    JOIN worker_jobs AS j ON j.id = l.turn_id AND j.thread_id = l.thread_id
	\\    WHERE l.kind = 'crashed' AND j.outcome IN ('lost-crash', 'lost-memory', 'failed')
	\\    GROUP BY j.id
	\\)
	\\SELECT 'quick_check' AS rule, 'Its recording fails the integrity check of SQLite.' AS detail
	\\WHERE (SELECT count(*) = 1 AND min(quick_check) = 'ok' FROM pragma_quick_check) IS NOT 1
	\\UNION ALL
	\\SELECT 'foreign_key_check', 'Its recording has a row that refers to a missing one.'
	\\WHERE EXISTS (SELECT 1 FROM pragma_foreign_key_check)
	\\UNION ALL
	\\SELECT 'final_state', 'Its recording did not end, and its final state is ' || coalesce((SELECT value FROM metadata WHERE key = 'final_state'), 'missing') || '.'
	\\WHERE (SELECT value FROM metadata WHERE key = 'final_state') IS NOT 'complete'
	\\UNION ALL
	\\SELECT 'clean_shutdown', 'Its app did not shut down cleanly.'
	\\WHERE (SELECT value FROM metadata WHERE key = 'clean_shutdown') IS NOT '1'
	\\UNION ALL
	\\-- They are counted at a clean end. A kept node is one that the engine removed.
	\\SELECT 'nodes_kept', CASE
	\\    WHEN n.kept IS NULL THEN 'Its recording does not say whether the nodes that the engine removed were freed.'
	\\    ELSE n.kept || ' of ' || COALESCE(n.removed, '0') || ' nodes that the engine removed are still in memory, which is a fault of the platform.' END
	\\FROM (SELECT (SELECT value FROM metadata WHERE key = 'nodes_kept') AS kept, (SELECT value FROM metadata WHERE key = 'nodes_removed') AS removed) AS n
	\\WHERE n.kept IS NOT '0' AND (SELECT value FROM metadata WHERE key = 'final_state') = 'complete'
	\\UNION ALL
	\\SELECT 'pressure', 'Its recording was made without `lossless`, so it could lose events.'
	\\WHERE (SELECT flag FROM is_macos) AND (SELECT value FROM metadata WHERE key = 'pressure') IS NOT 'wait'
	\\UNION ALL
	\\SELECT 'recorder_health', 'Its recorder ' || CASE
	\\    WHEN h.id IS NULL THEN 'left no record of its health'
	\\    WHEN COALESCE(h.writer_failed, 0) <> 0 THEN 'could not write the file'
	\\    WHEN COALESCE(h.output_limited, 0) <> 0 THEN 'reached the size that `max` allows'
	\\    ELSE 'left out ' || COALESCE(h.omitted_events, 0) || ' events' END || '.'
	\\FROM (SELECT 1 AS one) LEFT JOIN recorder_health AS h ON h.id = 1
	\\WHERE h.id IS NULL OR COALESCE(h.writer_failed, 0) <> 0 OR COALESCE(h.output_limited, 0) <> 0 OR COALESCE(h.omitted_events, 0) <> 0
	\\UNION ALL
	\\SELECT 'gaps', 'Its recording lost events.' WHERE EXISTS (SELECT 1 FROM gaps)
	\\UNION ALL
	\\SELECT 'family', 'Its recording cannot be judged, because ' || r.family || ' is ' || coalesce(replace(m.status, '_', ' '), 'missing') || '.'
	\\FROM required AS r LEFT JOIN measurement_status AS m USING (family)
	\\WHERE m.status IS NOT 'complete'
	\\UNION ALL
	\\SELECT 'partial', CASE status
	\\    WHEN 'partial' THEN 'Its recording holds only a part of ' || family || '.'
	\\    ELSE 'Its recording never finalized ' || family || '.' END
	\\FROM measurement_status
	\\WHERE status IN ('partial', 'unfinalized') AND family NOT IN (SELECT family FROM required)
	\\UNION ALL
	\\SELECT 'mount_turn', 'No turn started its app.' WHERE NOT EXISTS (SELECT 1 FROM turns WHERE kind = 'mount')
	\\UNION ALL
	\\SELECT 'mount_sync', 'Its app never filled a window.' WHERE NOT EXISTS (SELECT 1 FROM syncs WHERE is_mount = 1)
	\\UNION ALL
	\\SELECT 'logs', CASE kind WHEN 'crashed' THEN 'Its app crashed' ELSE 'An `expect` in its app failed' END
	\\    || CASE WHEN message = '' THEN '.' ELSE ' with the message: ' || replace(replace(replace(message, char(13), ' '), char(10), ' '), char(9), ' ') END
	\\FROM logs
	\\WHERE kind IN ('crashed', 'expect_failed') AND id NOT IN (SELECT id FROM logged_fault)
	\\UNION ALL
	\\SELECT 'spec_steps', 'A work assertion in step ' || id || ' (' || step_text || ') failed.'
	\\FROM spec_steps
	\\WHERE passed <> 1
	\\UNION ALL
	\\-- expect-jobs names every outcome but ok, with its number of jobs.
	\\SELECT 'worker', 'The number of worker jobs that ended as ' || outcome || ' is ' || SUM(jobs) || ', and the spec expects ' || SUM(expected) || '.'
	\\FROM (
	\\    SELECT outcome, 1 AS jobs, 0 AS expected FROM worker_jobs WHERE outcome <> 'ok'
	\\    UNION ALL SELECT measure, 0, CAST(most AS INTEGER) FROM spec_rules WHERE rule = 'jobs'
	\\) GROUP BY outcome HAVING SUM(jobs) <> SUM(expected);
	\\

sql_compare : Str
sql_compare =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- compare.sql: how does one capture differ from another?
	\\--
	\\--   sqlite3 -readonly -header -column -cmd "ATTACH 'after.db' AS other" before.db < observatory/queries/compare.sql
	\\--
	\\-- PowerShell has no `<`, so read the file instead:
	\\--
	\\--   sqlite3 -readonly -header -column -cmd "ATTACH 'after.db' AS other" before.db ".read observatory/queries/compare.sql"
	\\--
	\\-- The capture opened on the command line is `a` (the baseline) and the
	\\-- one attached as `other` is `b`; -readonly applies to both. The path in
	\\-- the ATTACH is a SQL string, so double any single quote in it.
	\\-- change_pct is 100 * (b - a) / a, computed before rounding. Compare captures of the same
	\\-- app doing the same thing at the same detail level, such as two spec
	\\-- runs: the times depend on the machine and what else it was doing.
	\\-- Percentiles are nearest rank. sync_work, appkit_work and request_work add up
	\\-- only the counters that both captures have, and evidence_reason names the
	\\-- others.
	\\
	\\-- 1. Distributions side by side.
	\\WITH
	\\wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('paint')),
	\\side_evidence (side, family, status, omitted, reason) AS (
	\\    SELECT 'a', w.family,
	\\        COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN (SELECT status FROM main.measurement_status WHERE family = 'ticks') END),
	\\        COALESCE(m.omitted_events, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN (SELECT omitted_events FROM main.measurement_status WHERE family = 'ticks') END),
	\\        COALESCE(m.reason, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN 'paint_ns from ticks' END)
	\\    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
	\\    UNION ALL
	\\    SELECT 'b', w.family,
	\\        COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN (SELECT status FROM other.measurement_status WHERE family = 'ticks') END),
	\\        COALESCE(m.omitted_events, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN (SELECT omitted_events FROM other.measurement_status WHERE family = 'ticks') END),
	\\        COALESCE(m.reason, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
	\\            THEN 'paint_ns from ticks' END)
	\\    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
	\\),
	\\evidence AS (
	\\    SELECT
	\\        family,
	\\        MAX(side = 'a' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS a_missing,
	\\        MAX(side = 'b' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS b_missing,
	\\        CASE
	\\            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(side || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, CASE WHEN family = 'paint' THEN 'paint timings were not recorded' ELSE 'no status row' END), '; ')
	\\            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
	\\        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; b: lossless recording, timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM side_evidence
	\\    GROUP BY family
	\\),
	\\metrics (ord, metric, family) AS (
	\\    SELECT 1, 'tick', 'ticks'
	\\    UNION ALL SELECT 2, 'turn', 'turns'
	\\    UNION ALL SELECT 3, 'sync', 'syncs'
	\\    UNION ALL SELECT 4, 'paint', 'paint'
	\\),
	\\durations (side, metric, v) AS (
	\\    SELECT 'a', 'tick', end_ns - start_ns FROM main.ticks
	\\    UNION ALL SELECT 'a', 'turn', end_ns - start_ns FROM main.turns
	\\    UNION ALL SELECT 'a', 'sync', end_ns - start_ns FROM main.syncs
	\\    UNION ALL SELECT 'a', 'paint', paint_ns FROM main.ticks WHERE paint_ns > 0
	\\    UNION ALL SELECT 'b', 'tick', end_ns - start_ns FROM other.ticks
	\\    UNION ALL SELECT 'b', 'turn', end_ns - start_ns FROM other.turns
	\\    UNION ALL SELECT 'b', 'sync', end_ns - start_ns FROM other.syncs
	\\    UNION ALL SELECT 'b', 'paint', paint_ns FROM other.ticks WHERE paint_ns > 0
	\\),
	\\ranked AS (
	\\    SELECT
	\\        side, metric, v,
	\\        ROW_NUMBER() OVER (PARTITION BY side, metric ORDER BY v) AS rn,
	\\        COUNT(*) OVER (PARTITION BY side, metric) AS n
	\\    FROM durations
	\\),
	\\stats AS (
	\\    SELECT
	\\        side,
	\\        metric,
	\\        MAX(n) AS n,
	\\        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) AS p50,
	\\        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
	\\        MAX(v) AS max
	\\    FROM ranked
	\\    GROUP BY side, metric
	\\),
	\\stat_rows (metric, ord, stat, scale, a, b) AS (
	\\    SELECT m.metric, m.ord * 10 + 1, 'count', NULL, COALESCE(a.n, 0), COALESCE(b.n, 0)
	\\    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
	\\    UNION ALL
	\\    SELECT m.metric, m.ord * 10 + 2, 'p50_ms', 1000000.0, a.p50, b.p50
	\\    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
	\\    UNION ALL
	\\    SELECT m.metric, m.ord * 10 + 3, 'p95_ms', 1000000.0, a.p95, b.p95
	\\    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
	\\    UNION ALL
	\\    SELECT m.metric, m.ord * 10 + 4, 'max_ms', 1000000.0, a.max, b.max
	\\    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
	\\),
	\\report AS (
	\\    SELECT r.metric, r.ord, r.stat, r.scale, e.evidence_status, e.evidence_reason,
	\\           CASE WHEN NOT e.a_missing THEN r.a END AS a,
	\\           CASE WHEN NOT e.b_missing THEN r.b END AS b
	\\    FROM stat_rows AS r
	\\    JOIN metrics AS m ON m.metric = r.metric
	\\    JOIN evidence AS e ON e.family = m.family
	\\)
	\\SELECT
	\\    metric,
	\\    stat,
	\\    evidence_status,
	\\    evidence_reason,
	\\    CASE WHEN scale IS NULL THEN a ELSE ROUND(a / scale, 2) END AS a,
	\\    CASE WHEN scale IS NULL THEN b ELSE ROUND(b / scale, 2) END AS b,
	\\    ROUND((b - a) / COALESCE(scale, 1), 2) AS change,
	\\    ROUND(100.0 * (b - a) / NULLIF(a, 0), 2) AS change_pct
	\\FROM report
	\\ORDER BY ord;
	\\
	\\-- 2. Totals and rates side by side.
	\\WITH
	\\ticks_by_side AS (
	\\    SELECT 'a' AS side, id, thread_id, run_loop_id, start_ns, end_ns, suspended_ns
	\\    FROM main.ticks WHERE kind <> 'poll'
	\\    UNION ALL
	\\    SELECT 'b', id, thread_id, run_loop_id, start_ns, end_ns, suspended_ns
	\\    FROM other.ticks WHERE kind <> 'poll'
	\\),
	\\host_ticks AS (
	\\    SELECT *, MAX(end_ns) OVER (
	\\        PARTITION BY side, thread_id, run_loop_id ORDER BY start_ns, end_ns DESC, id
	\\        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
	\\    ) AS preceding_end
	\\    FROM ticks_by_side
	\\),
	\\busy AS (
	\\    SELECT side, SUM(MAX(end_ns - start_ns - suspended_ns, 0)) AS ns
	\\    FROM host_ticks
	\\    WHERE preceding_end IS NULL OR end_ns > preceding_end
	\\    GROUP BY side
	\\),
	\\-- The counters that both recordings have. A recording names its counters in
	\\-- metadata, so one it names and has no row for is zero.
	\\gaps (op, gap) AS (
	\\    SELECT o.op, 'not recorded ' || l.side
	\\    FROM (SELECT op FROM main.sync_work UNION SELECT op FROM other.sync_work
	\\          UNION SELECT op FROM main.request_work UNION SELECT op FROM other.request_work) AS o
	\\    CROSS JOIN (
	\\        SELECT 'before' AS side, (SELECT value FROM main.metadata WHERE key = 'work_counters') AS names
	\\        UNION ALL SELECT 'after', (SELECT value FROM other.metadata WHERE key = 'work_counters')
	\\    ) AS l
	\\    WHERE COALESCE(instr(',' || l.names || ',', ',' || o.op || ','), 0) = 0
	\\),
	\\a AS (
	\\    SELECT
	\\        (SELECT MAX(end_ns) - MIN(start_ns) FROM main.ticks) AS span_ns,
	\\        CASE WHEN EXISTS (SELECT 1 FROM main.ticks)
	\\             THEN COALESCE((SELECT ns FROM busy WHERE side = 'a'), 0) END AS busy_ns,
	\\        (SELECT COUNT(*) FROM main.turns) AS turns,
	\\        (SELECT SUM(end_ns - start_ns) FROM main.turns) AS turn_ns,
	\\        (SELECT SUM(command_bytes) FROM main.turns) AS command_bytes,
	\\        (SELECT SUM(alloc_bytes) FROM main.turns) AS alloc_bytes,
	\\        (SELECT COUNT(*) FROM main.syncs) AS syncs,
	\\        (SELECT SUM(count) FROM main.sync_work WHERE op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS sync_work,
	\\        (SELECT SUM(count) FROM main.sync_work WHERE op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS appkit_work,
	\\        (SELECT COUNT(DISTINCT request) FROM main.effects) AS requests,
	\\        (SELECT SUM(count) FROM main.request_work WHERE op NOT LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_work,
	\\        (SELECT SUM(count) FROM main.request_work WHERE op LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_bytes
	\\),
	\\b AS (
	\\    SELECT
	\\        (SELECT MAX(end_ns) - MIN(start_ns) FROM other.ticks) AS span_ns,
	\\        CASE WHEN EXISTS (SELECT 1 FROM other.ticks)
	\\             THEN COALESCE((SELECT ns FROM busy WHERE side = 'b'), 0) END AS busy_ns,
	\\        (SELECT COUNT(*) FROM other.turns) AS turns,
	\\        (SELECT SUM(end_ns - start_ns) FROM other.turns) AS turn_ns,
	\\        (SELECT SUM(command_bytes) FROM other.turns) AS command_bytes,
	\\        (SELECT SUM(alloc_bytes) FROM other.turns) AS alloc_bytes,
	\\        (SELECT COUNT(*) FROM other.syncs) AS syncs,
	\\        (SELECT SUM(count) FROM other.sync_work WHERE op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS sync_work,
	\\        (SELECT SUM(count) FROM other.sync_work WHERE op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS appkit_work,
	\\        (SELECT COUNT(DISTINCT request) FROM other.effects) AS requests,
	\\        (SELECT SUM(count) FROM other.request_work WHERE op NOT LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_work,
	\\        (SELECT SUM(count) FROM other.request_work WHERE op LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_bytes
	\\),
	\\stat_rows (ord, stat, family, also, scale, a, b) AS (
	\\    SELECT 1, 'span_ms', 'ticks', NULL, 1000000.0, a.span_ns, b.span_ns FROM a, b
	\\    UNION ALL SELECT 2, 'busy_ms', 'ticks', NULL, 1000000.0, a.busy_ns, b.busy_ns FROM a, b
	\\    UNION ALL SELECT 3, 'turns', 'turns', NULL, NULL, a.turns, b.turns FROM a, b
	\\    UNION ALL SELECT 4, 'turn_ms', 'turns', NULL, 1000000.0, a.turn_ns, b.turn_ns FROM a, b
	\\    UNION ALL SELECT 5, 'turns_per_s', 'turns', 'ticks', 1.0,
	\\        a.turns * 1e9 / NULLIF(a.span_ns, 0), b.turns * 1e9 / NULLIF(b.span_ns, 0) FROM a, b
	\\    UNION ALL SELECT 6, 'command_bytes', 'turns', NULL, NULL, a.command_bytes, b.command_bytes FROM a, b
	\\    UNION ALL SELECT 7, 'command_bytes_per_turn', 'turns', NULL, 1.0,
	\\        1.0 * a.command_bytes / NULLIF(a.turns, 0), 1.0 * b.command_bytes / NULLIF(b.turns, 0) FROM a, b
	\\    UNION ALL SELECT 8, 'alloc_bytes_per_turn', 'turns', 'alloc_totals', 1.0,
	\\        1.0 * a.alloc_bytes / NULLIF(a.turns, 0), 1.0 * b.alloc_bytes / NULLIF(b.turns, 0) FROM a, b
	\\    UNION ALL SELECT 9, 'syncs', 'syncs', NULL, NULL, a.syncs, b.syncs FROM a, b
	\\    UNION ALL SELECT 10, 'sync_work', 'sync_work', NULL, NULL, a.sync_work, b.sync_work FROM a, b
	\\    UNION ALL SELECT 11, 'sync_work_per_sync', 'sync_work', 'syncs', 1.0,
	\\        1.0 * a.sync_work / NULLIF(a.syncs, 0), 1.0 * b.sync_work / NULLIF(b.syncs, 0) FROM a, b
	\\    UNION ALL SELECT 12, 'appkit_work', 'sync_work', NULL, NULL, a.appkit_work, b.appkit_work FROM a, b
	\\    UNION ALL SELECT 13, 'requests', 'effects', NULL, NULL, a.requests, b.requests FROM a, b
	\\    UNION ALL SELECT 14, 'request_work', 'request_work', NULL, NULL, a.request_work, b.request_work FROM a, b
	\\    UNION ALL SELECT 15, 'request_bytes', 'request_work', NULL, NULL, a.request_bytes, b.request_bytes FROM a, b
	\\),
	\\wanted (stat, family) AS (
	\\    SELECT stat, family FROM stat_rows
	\\    UNION ALL SELECT stat, also FROM stat_rows WHERE also IS NOT NULL
	\\),
	\\side_evidence (stat, side, family, status, omitted, reason, platform) AS (
	\\    SELECT w.stat, 'a', w.family, m.status, m.omitted_events, m.reason,
	\\           (SELECT value FROM main.metadata WHERE key = 'platform')
	\\    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
	\\    UNION ALL
	\\    SELECT w.stat, 'b', w.family, m.status, m.omitted_events, m.reason,
	\\           (SELECT value FROM other.metadata WHERE key = 'platform')
	\\    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
	\\),
	\\evidence AS (
	\\    SELECT
	\\        stat,
	\\        MAX(side = 'a' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS a_missing,
	\\        MAX(side = 'b' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS b_missing,
	\\        CASE
	\\            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            -- macOS reports a single dropped frame in both families.
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(
	\\                CASE WHEN stat = 'sync_work_per_sync' AND family = 'sync_work' AND platform = 'macos'
	\\                     THEN 0 ELSE omitted END
	\\            ) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(side || ' ' || family || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
	\\        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; b: lossless recording, timings include producer waits' ELSE '' END
	\\        || CASE WHEN MAX(family IN ('sync_work', 'request_work')) THEN COALESCE((SELECT '; left out: ' || group_concat(op || ' (' || gap || ')', ', ') FROM gaps), '') ELSE '' END AS evidence_reason
	\\    FROM side_evidence
	\\    GROUP BY stat
	\\),
	\\report AS (
	\\    SELECT r.ord, r.stat, r.scale, e.evidence_status, e.evidence_reason,
	\\           CASE WHEN NOT e.a_missing THEN r.a END AS a,
	\\           CASE WHEN NOT e.b_missing THEN r.b END AS b
	\\    FROM stat_rows AS r
	\\    JOIN evidence AS e ON e.stat = r.stat
	\\)
	\\SELECT
	\\    stat,
	\\    evidence_status,
	\\    evidence_reason,
	\\    CASE WHEN scale IS NULL THEN a ELSE ROUND(a / scale, 2) END AS a,
	\\    CASE WHEN scale IS NULL THEN b ELSE ROUND(b / scale, 2) END AS b,
	\\    ROUND((b - a) / COALESCE(scale, 1), 2) AS change,
	\\    ROUND(100.0 * (b - a) / NULLIF(a, 0), 2) AS change_pct
	\\FROM report
	\\ORDER BY ord;
	\\
	\\-- 3. Handlers whose total turn time changed most.
	\\WITH
	\\wanted (family) AS (SELECT 'turns'),
	\\side_evidence (side, status, omitted, reason) AS (
	\\    SELECT 'a', m.status, m.omitted_events, m.reason
	\\    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
	\\    UNION ALL
	\\    SELECT 'b', m.status, m.omitted_events, m.reason
	\\    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(side || ' turns=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
	\\        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; b: lossless recording, timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM side_evidence
	\\),
	\\both_sides (side, kind, node, handler, turns, ns) AS (
	\\    SELECT 'a', kind, node, handler, COUNT(*), SUM(end_ns - start_ns) FROM main.turns GROUP BY kind, node, handler
	\\    UNION ALL
	\\    SELECT 'b', kind, node, handler, COUNT(*), SUM(end_ns - start_ns) FROM other.turns GROUP BY kind, node, handler
	\\),
	\\report AS (
	\\    SELECT
	\\        kind,
	\\        node,
	\\        handler,
	\\        SUM(CASE WHEN side = 'a' THEN turns ELSE 0 END) AS a_turns,
	\\        SUM(CASE WHEN side = 'b' THEN turns ELSE 0 END) AS b_turns,
	\\        ROUND(SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END) / 1000000.0, 2) AS a_total_ms,
	\\        ROUND(SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) / 1000000.0, 2) AS b_total_ms,
	\\        ROUND((SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) - SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END)) / 1000000.0, 2) AS change_ms
	\\    FROM both_sides
	\\    GROUP BY kind, node, handler
	\\    ORDER BY ABS(SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) - SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END)) DESC
	\\    LIMIT 20
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY ABS(r.change_ms) DESC;
	\\
	\\-- 4. Which views asked for a new size more often, or less often. sync_id is
	\\-- empty between updates, so in_updates tells the two apart.
	\\WITH
	\\side_evidence (side, status, omitted, reason) AS (
	\\    SELECT 'a', m.status, m.omitted_events, m.reason
	\\    FROM (SELECT 1) LEFT JOIN main.measurement_status AS m ON m.family = 'size_requests'
	\\    UNION ALL
	\\    SELECT 'b', m.status, m.omitted_events, m.reason
	\\    FROM (SELECT 1) LEFT JOIN other.measurement_status AS m ON m.family = 'size_requests'
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(side || ' size_requests=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
	\\    FROM side_evidence
	\\),
	\\both_sides (side, path, view, in_updates, count) AS (
	\\    SELECT 'a', path, view, sync_id IS NOT NULL, count FROM main.size_requests
	\\    UNION ALL
	\\    SELECT 'b', path, view, sync_id IS NOT NULL, count FROM other.size_requests
	\\),
	\\report AS (
	\\    SELECT path, view, in_updates,
	\\        SUM(CASE WHEN side = 'a' THEN count ELSE 0 END) AS a_requests,
	\\        SUM(CASE WHEN side = 'b' THEN count ELSE 0 END) AS b_requests
	\\    FROM both_sides
	\\    GROUP BY path, view, in_updates
	\\    HAVING a_requests <> b_requests
	\\    ORDER BY ABS(b_requests - a_requests) DESC, path, view, in_updates
	\\    LIMIT 20
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY ABS(r.b_requests - r.a_requests) DESC, r.path, r.view, r.in_updates;
	\\

sql_effects : Str
sql_effects =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- effects.sql: how long do effects wait, run and take to reach the app?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/effects.sql
	\\--
	\\-- Each effect is a run of lifecycle events with one request.
	\\-- Check evidence_reason to see whether the host recorded this family.
	\\-- Per effect kind:
	\\--
	\\--   slot wait   waiting -> requested  a post, while as many requests are in
	\\--                                   flight as the app may have
	\\--   queue wait  queued -> started     waiting for a worker
	\\--   run         started -> completed  the work itself
	\\--   delivery    completed -> delivered  waiting for the UI thread's turn
	\\--   total       requested -> delivered, or from waiting on
	\\--
	\\-- Kinds are the platform's service numbers. A page that reloads counts its
	\\-- effect_ids from 1 again, and request tells them apart. A command has a negative
	\\-- capture-local effect_id and no delivery.
	\\--
	\\-- A post that waits has the number of its ticket as its effect_id, from 2^52 on,
	\\-- and gets its own when it is sent.
	\\--
	\\-- Timers and other effects that never visit a worker have no queue wait
	\\-- or run. Percentiles are nearest rank.
	\\
	\\-- 1. Latencies by kind.
	\\WITH
	\\wanted (family) AS (SELECT 'effects'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\lifecycle AS (
	\\    SELECT
	\\        MAX(kind) AS kind,
	\\        MIN(CASE WHEN event = 'waiting' THEN ts_ns END) AS waiting,
	\\        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
	\\        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
	\\        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
	\\        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN ts_ns END) AS completed,
	\\        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered
	\\    FROM effects
	\\    GROUP BY request
	\\),
	\\latencies (kind, ord, metric, v) AS (
	\\    SELECT kind, 0, 'slot wait', requested - waiting FROM lifecycle WHERE requested IS NOT NULL AND waiting IS NOT NULL
	\\    UNION ALL SELECT kind, 1, 'queue wait', started - queued FROM lifecycle WHERE started IS NOT NULL AND queued IS NOT NULL
	\\    UNION ALL SELECT kind, 2, 'run', completed - started FROM lifecycle WHERE completed IS NOT NULL AND started IS NOT NULL
	\\    UNION ALL SELECT kind, 3, 'delivery', delivered - completed FROM lifecycle WHERE delivered IS NOT NULL AND completed IS NOT NULL
	\\    UNION ALL SELECT kind, 4, 'total', delivered - COALESCE(waiting, requested) FROM lifecycle WHERE delivered IS NOT NULL AND requested IS NOT NULL
	\\),
	\\ranked AS (
	\\    SELECT
	\\        kind, ord, metric, v,
	\\        ROW_NUMBER() OVER (PARTITION BY kind, metric ORDER BY v) AS rn,
	\\        COUNT(*) OVER (PARTITION BY kind, metric) AS n
	\\    FROM latencies
	\\),
	\\report AS (
	\\    SELECT
	\\        kind,
	\\        CASE kind
	\\            WHEN 1 THEN 'http'
	\\            WHEN 2 THEN 'local storage get'
	\\            WHEN 3 THEN 'timer'
	\\            WHEN 4 THEN 'interval'
	\\            WHEN 8 THEN 'roc worker'
	\\            WHEN 11 THEN 'file read'
	\\            WHEN 12 THEN 'upload'
	\\            WHEN 13 THEN 'file digest'
	\\            WHEN 14 THEN 'file url'
	\\            WHEN 16 THEN 'media changes'
	\\            WHEN 17 THEN 'session storage get'
	\\            WHEN 22 THEN 'environment'
	\\            WHEN 61 THEN 'store file'
	\\            WHEN 62 THEN 'open stored file'
	\\            WHEN 63 THEN 'remove stored file'
	\\            WHEN 65 THEN 'save file'
	\\            WHEN 102 THEN 'local storage set'
	\\            WHEN 103 THEN 'local storage remove'
	\\            WHEN 104 THEN 'session storage set'
	\\            WHEN 105 THEN 'session storage remove'
	\\            WHEN 106 THEN 'window title'
	\\            WHEN 184 THEN 'worker stream'
	\\            WHEN 185 THEN 'keep a worker''s input'
	\\            WHEN 340 THEN 'audio control'
	\\            WHEN 341 THEN 'audio events'
	\\            WHEN 342 THEN 'audio status'
	\\            WHEN 343 THEN 'audio analysis'
	\\            ELSE 'kind ' || kind
	\\        END AS kind_name,
	\\        ord,
	\\        metric,
	\\        MAX(n) AS effects,
	\\        ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) / 1000000.0, 2) AS p50_ms,
	\\        ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) / 1000000.0, 2) AS p95_ms,
	\\        ROUND(MAX(v) / 1000000.0, 2) AS max_ms,
	\\        ROUND(SUM(v) / 1000000.0, 2) AS total_ms
	\\    FROM ranked
	\\    GROUP BY kind, ord, metric
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.kind, r.kind_name, r.metric, r.effects, r.p50_ms, r.p95_ms, r.max_ms, r.total_ms
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.kind, r.ord;
	\\
	\\-- 2. Outcomes by kind: how many waited for a slot, were requested, finished, cancelled or
	\\--    timed out, and how many are still open at the end of the capture.
	\\WITH
	\\wanted (family) AS (SELECT 'effects'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\per_effect AS (
	\\    SELECT
	\\        MAX(kind) AS kind,
	\\        MAX(event = 'waiting') AS waited,
	\\        MAX(event = 'requested') AS requested,
	\\        MAX(event = 'completed') AS completed,
	\\        MAX(event = 'completed' AND outcome = 'ok') AS ok,
	\\        MAX(event = 'completed' AND outcome IS NOT NULL AND outcome NOT IN ('ok', '')) AS failed,
	\\        MAX(event = 'delivered') AS delivered,
	\\        MAX(event = 'cancelled') AS cancelled,
	\\        MAX(event = 'timed-out') AS timed_out,
	\\        SUM(event = 'progress') AS progress,
	\\        SUM(bytes) AS bytes
	\\    FROM effects
	\\    GROUP BY request
	\\),
	\\report AS (
	\\    SELECT
	\\        kind,
	\\        COUNT(*) AS effects,
	\\        SUM(waited) AS waited,
	\\        SUM(requested) AS requested,
	\\        SUM(completed) AS completed,
	\\        SUM(ok) AS ok,
	\\        SUM(failed) AS failed,
	\\        SUM(delivered) AS delivered,
	\\        SUM(cancelled) AS cancelled,
	\\        SUM(timed_out) AS timed_out,
	\\        SUM(completed = 0 AND cancelled = 0 AND timed_out = 0) AS still_open,
	\\        SUM(progress) AS progress_events,
	\\        SUM(bytes) AS bytes
	\\    FROM per_effect
	\\    GROUP BY kind
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.kind;
	\\
	\\-- 3. The 20 effects that took longest from the request or the start of its wait to delivery.
	\\WITH
	\\wanted (family) AS (SELECT 'effects'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\lifecycle AS (
	\\    SELECT
	\\        MIN(effect_id) AS effect_id,
	\\        MAX(kind) AS kind,
	\\        MIN(CASE WHEN event = 'waiting' THEN ts_ns END) AS waiting,
	\\        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
	\\        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
	\\        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
	\\        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN ts_ns END) AS completed,
	\\        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered,
	\\        MAX(CASE WHEN event = 'requested' THEN turn_id END) AS requested_in_turn,
	\\        MAX(CASE WHEN event = 'delivered' THEN turn_id END) AS turn_id,
	\\        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN outcome END) AS outcome
	\\    FROM effects
	\\    GROUP BY request
	\\),
	\\report AS (
	\\    SELECT
	\\        effect_id,
	\\        kind,
	\\        ROUND(requested / 1000000.0, 2) AS requested_ms,
	\\        ROUND((requested - waiting) / 1000000.0, 2) AS slot_wait_ms,
	\\        ROUND((started - queued) / 1000000.0, 2) AS queue_wait_ms,
	\\        ROUND((completed - started) / 1000000.0, 2) AS run_ms,
	\\        ROUND((delivered - completed) / 1000000.0, 2) AS delivery_ms,
	\\        ROUND((delivered - COALESCE(waiting, requested)) / 1000000.0, 2) AS total_ms,
	\\        outcome,
	\\        requested_in_turn,
	\\        turn_id AS delivered_in_turn
	\\    FROM lifecycle
	\\    WHERE delivered IS NOT NULL AND requested IS NOT NULL
	\\    ORDER BY delivered - COALESCE(waiting, requested) DESC
	\\    LIMIT 20
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.total_ms DESC;
	\\
	\\-- 4. What one request of each kind did: the median and the largest count. A
	\\--    request that did none of a kind's work counts as zero. most_in_request is
	\\--    the request of the largest, for `request` in request_work and effects.
	\\--    part 'prepare' is what a job read to prepare a state, and 'after-end' is
	\\--    what was still done for a request that had ended. 'request-bytes' is what
	\\--    the page encoded for the request on the main thread, and `advice` says
	\\--    what to do when a worker's requests carry too much of the app's data. When the app quit while
	\\--    such work went on, its 'after-end' part can be missing or incomplete.
	\\WITH
	\\wanted (family) AS (VALUES ('effects'), ('request_work')),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\ended AS (
	\\    SELECT request, MAX(kind) AS kind
	\\    FROM effects
	\\    GROUP BY request
	\\    HAVING MAX(event IN ('completed', 'timed-out', 'cancelled'))
	\\),
	\\ops AS (
	\\    SELECT DISTINCT e.kind, w.part, w.op
	\\    FROM request_work AS w
	\\    JOIN ended AS e ON e.request = w.request
	\\),
	\\counts AS (
	\\    SELECT e.kind, o.part, o.op, e.request, COALESCE(w.count, 0) AS count
	\\    FROM ended AS e
	\\    JOIN ops AS o ON o.kind = e.kind
	\\    LEFT JOIN request_work AS w ON w.request = e.request AND w.part = o.part AND w.op = o.op
	\\),
	\\ranked AS (
	\\    SELECT
	\\        kind, part, op, request, count,
	\\        ROW_NUMBER() OVER (PARTITION BY kind, part, op ORDER BY count, request DESC) AS rn,
	\\        COUNT(*) OVER (PARTITION BY kind, part, op) AS n
	\\    FROM counts
	\\),
	\\report AS (
	\\    SELECT
	\\        kind,
	\\        CASE kind
	\\            WHEN 1 THEN 'http'
	\\            WHEN 2 THEN 'local storage get'
	\\            WHEN 3 THEN 'timer'
	\\            WHEN 4 THEN 'interval'
	\\            WHEN 8 THEN 'roc worker'
	\\            WHEN 11 THEN 'file read'
	\\            WHEN 12 THEN 'upload'
	\\            WHEN 13 THEN 'file digest'
	\\            WHEN 14 THEN 'file url'
	\\            WHEN 16 THEN 'media changes'
	\\            WHEN 17 THEN 'session storage get'
	\\            WHEN 22 THEN 'environment'
	\\            WHEN 61 THEN 'store file'
	\\            WHEN 62 THEN 'open stored file'
	\\            WHEN 63 THEN 'remove stored file'
	\\            WHEN 65 THEN 'save file'
	\\            WHEN 102 THEN 'local storage set'
	\\            WHEN 103 THEN 'local storage remove'
	\\            WHEN 104 THEN 'session storage set'
	\\            WHEN 105 THEN 'session storage remove'
	\\            WHEN 106 THEN 'window title'
	\\            WHEN 184 THEN 'worker stream'
	\\            WHEN 185 THEN 'keep a worker''s input'
	\\            WHEN 340 THEN 'audio control'
	\\            WHEN 341 THEN 'audio events'
	\\            WHEN 342 THEN 'audio status'
	\\            WHEN 343 THEN 'audio analysis'
	\\            ELSE 'kind ' || kind
	\\        END AS kind_name,
	\\        part,
	\\        op,
	\\        MAX(n) AS requests,
	\\        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN count END) AS p50,
	\\        MAX(count) AS max,
	\\        SUM(count) AS total,
	\\        MAX(CASE WHEN rn = n THEN request END) AS most_in_request,
	\\        CASE WHEN op = 'request-bytes' AND kind IN (8, 184) AND MAX(count) > 65536
	\\             THEN 'The main thread encodes this data. Name it, load it in the worker''s prepare! and ask over Preparation.keep.' END AS advice
	\\    FROM ranked
	\\    GROUP BY kind, part, op
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.kind, r.part DESC, r.op;
	\\

sql_findings : Str
sql_findings =
	\\-- findings.sql: what would a person notice as slow, and which updates did
	\\-- more work than their change needed?
	\\--
	\\--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" cap.db < observatory/queries/findings.sql
	\\--
	\\-- verdict   fails     a freeze, or native work out of proportion to its
	\\--                     change. Find the cause and fix it.
	\\--           over      a freeze over the limit that its spec gives it. A CI
	\\--                     runner is slower, so there it only warns.
	\\--           unsure    too little was seen of a long wait to tell whether the
	\\--                     app or another program caused it. Record it again.
	\\--           accepted  a freeze within a limit of its spec
	\\--           look      worth a look, but nothing fails
	\\--           unneeded  a limit whose freeze is gone, so remove it
	\\-- finding   stopped   the app ended or was ended while this turn ran
	\\--           freeze    over its freeze time in targets.sql: the app looks stuck
	\\--           miss      over its target: a person may notice the delay
	\\--           work      native operations out of proportion to the change
	\\--           held      the app took too long to decide what a click or a key on
	\\--                     a list means, and the window heard nothing meanwhile
	\\--           limit     a limit that nothing needs, or whose turn never ran
	\\-- place     The turn, in the order the app ran them: 'event 3' is its third
	\\--           event and 'mount 2' its first reload. Look turn_id up in turns.
	\\--           An input wait names what filled it, such as '400 event turns'.
	\\-- measured  What took the time. targets.sql gives the target of each.
	\\-- value     The time that the main thread worked or waited there, or was
	\\--           ready while the app's own threads had the processors. Time in
	\\--           which another program had them is not counted. When main_thread
	\\--           is not recorded (such as on Windows), wall duration is used.
	\\-- mostly    The part that took longest, and part_ms its time. When more than
	\\--           half of value was a wait, or the app's own threads, it names that
	\\--           and detail names the part.
	\\--
	\\-- An empty report with complete evidence is a good result. A lost or partial
	\\-- family can hide a finding. Work is judged only in a recording made with the
	\\-- sentry.
	\\--
	\\-- The recording of a spec holds the limits that the spec accepts, in
	\\-- spec_rules. A limit covers one measure of one turn, and none covers an
	\\-- input wait.
	\\-- most is the multiple of the target it accepts, before the room in targets.sql.
	\\
	\\-- Each part that is used more than once is a table. SQLite plans a CTE again
	\\-- at every use, and those of the parts inside it each time. The savepoint
	\\-- drops the tables at the end, and one state of the capture answers for all.
	\\SAVEPOINT report;
	\\
	\\CREATE TEMP TABLE host_caps (has_main_thread, has_input_waits, is_macos, has_spec_steps);
	\\INSERT INTO host_caps
	\\SELECT
	\\    EXISTS (SELECT 1 FROM measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial')),
	\\    EXISTS (SELECT 1 FROM measurement_status WHERE family = 'input_waits' AND status IN ('complete', 'partial')),
	\\    COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') = 'macos',
	\\    EXISTS (SELECT 1 FROM spec_steps) OR EXISTS (SELECT 1 FROM measurement_status WHERE family = 'spec_steps' AND status IN ('complete', 'partial'));
	\\
	\\CREATE TEMP TABLE limits (place, measure, most);
	\\INSERT INTO limits
	\\SELECT place, measure, most FROM spec_rules WHERE rule = 'limit' AND place NOT LIKE 'growth %';
	\\
	\\-- What the sampler saw of the main thread, for each turn, each tick and each
	\\-- input wait as a whole. The thread also waited while it was ready and the
	\\-- app's own threads had the processors, and own is that part. engine_waited
	\\-- and engine_own are the parts in which the engine and Roc ran.
	\\CREATE TEMP TABLE seen (wait_ns, tick_id, turn_id, waited, engine_waited, own, engine_own, suspended, known);
	\\INSERT INTO seen
	\\SELECT wait_ns, tick_id, turn_id, SUM(waiting_ns + own_threads_ns), SUM(engine_waiting_ns + engine_own_threads_ns), SUM(own_threads_ns), SUM(engine_own_threads_ns),
	\\    SUM(suspended_ns), SUM(working_ns + waiting_ns + recorder_ns)
	\\FROM main_thread GROUP BY wait_ns, tick_id, turn_id;
	\\
	\\CREATE TEMP TABLE seen_turns AS
	\\SELECT turn_id, SUM(waited) AS waited, SUM(engine_waited) AS engine_waited, SUM(own) AS own, SUM(engine_own) AS engine_own, SUM(suspended) AS suspended, SUM(known) AS known
	\\FROM seen WHERE turn_id <> 0 GROUP BY turn_id;
	\\
	\\CREATE TEMP TABLE seen_waits AS
	\\SELECT wait_ns, waited, own, known FROM seen WHERE wait_ns <> 0;
	\\
	\\-- cost is what the thread worked and was seen to wait. most_cost adds what
	\\-- nobody saw, so a wait between the two leaves the verdict open.
	\\-- When main_thread is not recorded, fall back to wall-clock duration.
	\\CREATE TEMP TABLE named AS
	\\WITH
	\\-- A nested run loop suspends the tick that started it, and the turn in it.
	\\-- A tick with one turn has the exact time.
	\\timed_turns AS MATERIALIZED (
	\\    SELECT t.id, t.tick_id, t.engine_cpu_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) AS cpu, t.kind, t.start_ns, t.end_ns, t.engine_ns, t.apply_ns, t.alloc_calls, t.command_bytes,
	\\        t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id) AS place,
	\\        MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE COALESCE(s.suspended, 0) END, 0) AS total,
	\\        COALESCE(s.waited, 0) AS waited, COALESCE(s.engine_waited, 0) AS engine_waited, COALESCE(s.own, 0) AS own, COALESCE(s.engine_own, 0) AS engine_own, COALESCE(s.known, 0) AS known,
	\\        ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id) AS nth_in_tick,
	\\        ROW_NUMBER() OVER (ORDER BY t.start_ns, t.id) AS nth,
	\\        (SELECT has_main_thread FROM host_caps) AS has_main
	\\    FROM turns AS t LEFT JOIN ticks AS k ON k.id = t.tick_id LEFT JOIN seen_turns AS s ON s.turn_id = t.id
	\\)
	\\SELECT *,
	\\    CASE WHEN has_main THEN MIN(total, cpu + waited) ELSE total END AS cost,
	\\    CASE WHEN has_main THEN MIN(total, cpu + waited + MAX(total - known, 0)) ELSE total END AS most_cost,
	\\    CASE WHEN has_main THEN MIN(engine_ns, engine_cpu_ns + engine_waited) ELSE engine_ns END AS engine_cost,
	\\    CASE WHEN has_main THEN MIN(engine_ns, engine_cpu_ns + engine_waited + MAX(total - known, 0)) ELSE engine_ns END AS most_engine_cost
	\\FROM timed_turns;
	\\
	\\CREATE TEMP TABLE updates AS
	\\WITH
	\\-- An update belongs to the last turn of its tick that started before it.
	\\-- One pass in time order finds that turn even in a tick of many thousands.
	\\timeline (tick_id, start_ns, is_sync, id, nth) AS (
	\\    SELECT tick_id, start_ns, 0, id, nth FROM named
	\\    UNION ALL SELECT tick_id, start_ns, 1, id, NULL FROM syncs
	\\),
	\\owners AS MATERIALIZED (
	\\    SELECT id AS sync_id, is_sync,
	\\        MAX(nth) OVER (PARTITION BY tick_id ORDER BY start_ns, is_sync, id ROWS UNBOUNDED PRECEDING) AS nth
	\\    FROM timeline
	\\)
	\\SELECT o.nth, s.id, s.layout_ns, s.arrange_ns, s.end_ns,
	\\    MIN(s.id) OVER (PARTITION BY s.window_id) = s.id AS opens,
	\\    ROW_NUMBER() OVER (PARTITION BY o.nth ORDER BY s.end_ns - s.start_ns DESC, s.id) AS longest
	\\FROM owners AS o JOIN syncs AS s ON s.id = o.sync_id WHERE o.is_sync = 1;
	\\
	\\CREATE TEMP TABLE compared_turns AS
	\\WITH
	\\updated AS MATERIALIZED (
	\\    SELECT n.nth, SUM(u.layout_ns) AS layout, SUM(u.arrange_ns) AS arrange, MAX(u.opens) AS opens,
	\\        MIN(CASE u.longest WHEN 1 THEN u.id END) AS sync_id
	\\    FROM updates AS u JOIN named AS n ON n.nth = u.nth WHERE u.end_ns <= n.end_ns GROUP BY n.nth
	\\),
	\\-- AppKit asks the window server about a window that it closes, and waits.
	\\closing AS MATERIALIZED (
	\\    SELECT DISTINCT n.id FROM idle_work AS w JOIN named AS n ON w.end_ns >= n.start_ns AND w.end_ns <= n.end_ns WHERE w.op = 'window-close'
	\\),
	\\long_turns AS (
	\\    SELECT n.*, COALESCE(u.layout, 0) AS layout, COALESCE(u.arrange, 0) AS arrange, u.sync_id,
	\\        n.kind = 'mount' OR COALESCE(u.opens, 0) AS opens, n.id IN (SELECT id FROM closing) AS closes,
	\\        CASE WHEN n.has_main THEN MIN(n.total, n.cpu) ELSE n.total END AS worked
	\\    FROM named AS n LEFT JOIN updated AS u ON u.nth = n.nth WHERE n.total > (SELECT MIN(target_ns) FROM targets)
	\\)
	\\SELECT t.*, most_engine_cost > e.freeze_ns AS engine_may, CASE WHEN engine_cost > e.freeze_ns THEN engine_cost ELSE 0 END AS frozen,
	\\    engine_cost * w.target_ns > cost * e.target_ns AS engine_first, w.freeze_ns AS whole_freeze
	\\FROM long_turns AS t JOIN targets AS w ON w.measure = 'whole turn' JOIN targets AS e ON e.measure = 'engine and Roc';
	\\
	\\CREATE TEMP TABLE judged_turns AS
	\\WITH
	\\-- Each measure of a turn that may be a freeze has a row, because a limit on
	\\-- one accepts nothing of the other. The engine answers for its own freeze, so
	\\-- the whole turn then has a row only when the rest of it may be one too. A
	\\-- turn that is no freeze has one row, for what is furthest over its target.
	\\measured_turns AS (
	\\    SELECT *, 'mount or window' AS measured, cost AS took, most_cost AS at_most, 0 AS besides, waited AS held, own AS held_own FROM compared_turns WHERE opens OR closes
	\\    UNION ALL
	\\    SELECT *, 'engine and Roc', engine_cost, most_engine_cost, 0, engine_waited, engine_own FROM compared_turns
	\\    WHERE NOT opens AND (engine_may OR engine_first AND NOT closes AND most_cost <= whole_freeze)
	\\    UNION ALL
	\\    -- Only the wait to close a window has the longer time. What the thread
	\\    -- itself works is held to the freeze of any other turn.
	\\    SELECT *, 'whole turn', CASE WHEN closes THEN worked ELSE cost END - frozen, CASE WHEN closes THEN worked ELSE most_cost END - frozen, frozen,
	\\        CASE WHEN closes THEN 0 ELSE waited - CASE WHEN frozen > 0 THEN engine_waited ELSE 0 END END,
	\\        CASE WHEN closes THEN 0 ELSE own - CASE WHEN frozen > 0 THEN engine_own ELSE 0 END END FROM compared_turns
	\\    WHERE NOT opens AND (CASE WHEN closes THEN worked ELSE most_cost END - frozen > whole_freeze OR NOT closes AND NOT engine_may AND NOT engine_first)
	\\)
	\\SELECT m.*, g.target_ns AS target, g.freeze_ns AS freeze FROM measured_turns AS m JOIN targets AS g ON g.measure = m.measured;
	\\
	\\-- What the first turn of a process makes for the first time, which AppKit
	\\-- prepares then. Only that turn has these spans.
	\\CREATE TEMP TABLE firsts AS
	\\SELECT t.id, SUM(CASE WHEN s.span IN ('first-window', 'first-content', 'first-declaration') THEN s.end_ns - s.start_ns ELSE 0 END) AS window,
	\\    SUM(CASE WHEN s.span IN ('first-window', 'first-content', 'first-declaration') THEN 0 ELSE s.end_ns - s.start_ns END) AS views
	\\FROM judged_turns AS t JOIN spans AS s ON s.span GLOB 'first-*' AND s.start_ns >= t.start_ns AND s.end_ns <= t.end_ns
	\\WHERE t.kind = 'mount' GROUP BY t.id;
	\\
	\\-- Work that is listed already leaves the rest of its tick to judge. A miss
	\\-- fails nothing, so only a freeze is taken off before the rest is held to the
	\\-- time of a freeze. Otherwise ten slow turns in a row would pass.
	\\CREATE TEMP TABLE listed AS
	\\SELECT id, tick_id, total, cpu, MAX(took > freeze OR at_most > freeze) AS froze FROM judged_turns WHERE took > target OR at_most > freeze GROUP BY id;
	\\
	\\CREATE TEMP TABLE listed_turns AS
	\\SELECT j.tick_id, froze, SUM(total) AS total, SUM(cpu) AS cpu, SUM(s.waited) AS waited, SUM(s.own) AS own, SUM(s.known) AS known
	\\FROM listed AS j LEFT JOIN seen_turns AS s ON s.turn_id = j.id GROUP BY tick_id, froze;
	\\
	\\CREATE TEMP TABLE whole_ticks AS
	\\WITH
	\\seen_ticks AS MATERIALIZED (SELECT tick_id, waited, own, known FROM seen WHERE tick_id <> 0 AND turn_id = 0)
	\\SELECT k.id, k.kind, k.start_ns, k.end_ns, k.thread_id, k.turns, k.turn_ns, k.apply_ns, k.sync_ns, k.paint_ns, k.alloc_calls, k.command_bytes,
	\\    MAX(k.end_ns - k.start_ns - k.suspended_ns, 0) AS total, MAX(k.cpu_ns - k.suspended_cpu_ns, 0) AS cpu,
	\\    COALESCE(s.waited, 0) AS waited, COALESCE(s.own, 0) AS own, COALESCE(s.known, 0) AS known,
	\\    (SELECT has_main_thread FROM host_caps) AS has_main
	\\FROM ticks AS k LEFT JOIN seen_ticks AS s ON s.tick_id = k.id WHERE k.kind <> 'poll';
	\\
	\\CREATE TEMP TABLE costed_ticks AS
	\\WITH
	\\rest_ticks AS MATERIALIZED (
	\\    SELECT k.*, n.place AS first_place, n.id AS first_turn,
	\\        k.total - COALESCE(f.total, 0) AS thawed_total, k.cpu - COALESCE(f.cpu, 0) AS thawed_cpu,
	\\        k.waited - COALESCE(f.waited, 0) AS thawed_waited, k.own - COALESCE(f.own, 0) AS thawed_own, k.known - COALESCE(f.known, 0) AS thawed_known,
	\\        k.total - COALESCE(f.total, 0) - COALESCE(m.total, 0) AS rest_total, k.cpu - COALESCE(f.cpu, 0) - COALESCE(m.cpu, 0) AS rest_cpu,
	\\        k.waited - COALESCE(f.waited, 0) - COALESCE(m.waited, 0) AS rest_waited,
	\\        ROW_NUMBER() OVER (PARTITION BY k.kind ORDER BY k.start_ns, k.id) AS nth
	\\    FROM whole_ticks AS k
	\\    LEFT JOIN listed_turns AS f ON f.tick_id = k.id AND f.froze
	\\    LEFT JOIN listed_turns AS m ON m.tick_id = k.id AND NOT m.froze
	\\    LEFT JOIN named AS n ON n.tick_id = k.id AND n.nth_in_tick = 1
	\\)
	\\SELECT *,
	\\    CASE WHEN has_main THEN MAX(0, MIN(thawed_total, MAX(thawed_cpu, 0) + MAX(thawed_waited, 0))) ELSE MAX(0, thawed_total) END AS thawed,
	\\    CASE WHEN has_main THEN MAX(0, MIN(thawed_total, MAX(thawed_cpu, 0) + MAX(thawed_waited, 0) + MAX(thawed_total - MAX(thawed_known, 0), 0))) ELSE MAX(0, thawed_total) END AS at_most,
	\\    CASE WHEN has_main THEN MAX(0, MIN(rest_total, MAX(rest_cpu, 0) + MAX(rest_waited, 0))) ELSE MAX(0, rest_total) END AS rest
	\\FROM rest_ticks;
	\\
	\\CREATE TEMP TABLE long_ticks AS
	\\SELECT c.*, CASE WHEN at_most > freeze_ns THEN thawed ELSE rest END AS took, target_ns AS target, freeze_ns AS freeze
	\\FROM costed_ticks AS c JOIN targets AS g ON g.measure = 'main thread' WHERE rest > target_ns OR at_most > freeze_ns;
	\\
	\\-- Input waits for all that runs between two looks at it, however short each
	\\-- part is. A tick that a panel keeps open can span many waits. Waits never
	\\-- overlap, so the last that starts before a tick or a turn is the first it is in.
	\\CREATE TEMP TABLE long_waits AS
	\\SELECT w.id, w.start_ns, w.end_ns, w.end_ns - w.start_ns AS total, w.cpu_ns AS cpu, COALESCE(s.waited, 0) AS waited, COALESCE(s.own, 0) AS own, COALESCE(s.known, 0) AS known
	\\FROM input_waits AS w LEFT JOIN seen_waits AS s ON s.wait_ns = MAX(1, w.start_ns)
	\\WHERE w.end_ns - w.start_ns > (SELECT target_ns FROM targets WHERE measure = 'input wait');
	\\
	\\CREATE TEMP TABLE costed_waits AS
	\\WITH
	\\wait_ticks AS MATERIALIZED (
	\\    SELECT w.id AS wait_id, t.id AS tick_id, MIN(t.end_ns, w.end_ns) - MAX(t.start_ns, w.start_ns) AS shared
	\\    FROM whole_ticks AS t CROSS JOIN input_waits AS w ON w.start_ns < t.end_ns AND w.end_ns > t.start_ns
	\\        AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= t.start_ns), t.start_ns)
	\\    WHERE +w.id IN (SELECT id FROM long_waits)
	\\),
	\\-- froze is what a turn or a tick already answers for as a freeze, and listed
	\\-- what one answers for at all.
	\\wait_work AS MATERIALIZED (
	\\    SELECT i.wait_id, COUNT(*) AS ticks, SUM(k.turns) AS turns,
	\\        SUM(MIN(shared, k.total - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_total END)) AS froze_total,
	\\        SUM(MIN(shared, k.cpu - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_cpu END)) AS froze_cpu,
	\\        SUM(MIN(shared, k.waited - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_waited END)) AS froze_waited,
	\\        SUM(MIN(shared, k.own - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_own END)) AS froze_own,
	\\        SUM(MIN(shared, k.known - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_known END)) AS froze_known,
	\\        SUM(CASE WHEN l.id IS NULL THEN MIN(shared, k.rest) ELSE 0 END) AS rest
	\\    FROM wait_ticks AS i JOIN costed_ticks AS k ON k.id = i.tick_id LEFT JOIN long_ticks AS l ON l.id = k.id GROUP BY i.wait_id
	\\)
	\\SELECT w.*, COALESCE(k.ticks, 0) AS ticks, COALESCE(k.turns, 0) AS turns, COALESCE(k.rest, 0) AS rest,
	\\    w.total - COALESCE(froze_total, 0) AS thawed_total, MAX(0, w.cpu - COALESCE(froze_cpu, 0)) + MAX(0, w.waited - COALESCE(froze_waited, 0)) AS thawed,
	\\    MAX(0, w.waited - COALESCE(froze_waited, 0)) AS held, MAX(0, w.own - COALESCE(froze_own, 0)) AS held_own,
	\\    MAX(0, w.total - COALESCE(froze_total, 0) - MAX(0, w.known - COALESCE(froze_known, 0))) AS unseen
	\\FROM long_waits AS w LEFT JOIN wait_work AS k ON k.wait_id = w.id;
	\\
	\\CREATE TEMP TABLE judged_waits AS
	\\SELECT w.id, w.start_ns, w.end_ns, w.ticks, w.turns, CASE WHEN MIN(thawed_total, thawed + unseen) > freeze_ns THEN MIN(thawed_total, thawed) ELSE rest END AS took,
	\\    MIN(thawed_total, thawed + unseen) AS at_most, thawed_total AS total, held, held_own, target_ns AS target, freeze_ns AS freeze
	\\FROM costed_waits AS w JOIN targets AS g ON g.measure = 'input wait'
	\\WHERE rest > target_ns OR MIN(thawed_total, thawed + unseen) > freeze_ns;
	\\
	\\CREATE TEMP TABLE passes AS
	\\WITH
	\\-- The longest tick bounds how far back one that overlaps a pass can start.
	\\longest (ns) AS (SELECT MAX(end_ns - start_ns) FROM whole_ticks)
	\\SELECT p.id, p.start_ns, p.end_ns, p.end_ns - p.start_ns AS total, p.dispatched OR COUNT(t.id) > 0 AS asked,
	\\    MAX(p.cpu_ns - COALESCE(SUM(t.cpu_ns - t.suspended_cpu_ns), 0), 0) AS cpu
	\\FROM ticks AS p LEFT JOIN ticks AS t ON t.start_ns < p.end_ns AND t.start_ns >= p.start_ns - (SELECT ns FROM longest) AND t.end_ns > p.start_ns
	\\    AND t.kind <> 'poll' AND +t.thread_id = p.thread_id AND +t.run_loop_id = p.run_loop_id
	\\WHERE p.kind = 'poll' AND (SELECT has_main_thread FROM host_caps) GROUP BY p.id;
	\\
	\\CREATE TEMP TABLE rest_passes AS
	\\WITH
	\\-- The passes in one wait are a run loop that takes no input. What a wait that
	\\-- is reported as a freeze shares with a pass is listed there. Of each other
	\\-- wait, a pass has its part of what no freeze in it answers for. A sampler
	\\-- that is on time does not see the first 20 ms of a wait and the last 5, so
	\\-- only what is more than that counts as unseen.
	\\pass_waits AS MATERIALIZED (
	\\    SELECT id, SUM(CASE WHEN listed THEN shared ELSE 0 END) AS listed,
	\\        CAST(SUM(CASE WHEN listed THEN 0 ELSE held * part END) AS INTEGER) AS held,
	\\        CAST(SUM(CASE WHEN listed THEN 0 ELSE held_own * part END) AS INTEGER) AS held_own,
	\\        CAST(SUM(CASE WHEN listed THEN 0 ELSE unseen * part END) AS INTEGER) AS unseen
	\\    FROM (
	\\        SELECT *, MIN(1.0, 1.0 * shared / MAX(total, 1)) AS part FROM (
	\\            SELECT p.id, MIN(p.end_ns, w.end_ns) - MAX(p.start_ns, w.start_ns) AS shared, COALESCE(j.at_most > j.freeze, 0) AS listed,
	\\                COALESCE(c.thawed_total, w.end_ns - w.start_ns) AS total, COALESCE(c.held, s.waited, 0) AS held, COALESCE(c.held_own, s.own, 0) AS held_own,
	\\                MAX(COALESCE(c.unseen, w.end_ns - w.start_ns - COALESCE(s.known, 0)) - 25000000, 0) AS unseen
	\\            FROM passes AS p CROSS JOIN input_waits AS w ON w.start_ns < p.end_ns AND w.end_ns > p.start_ns
	\\                AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= p.start_ns), p.start_ns)
	\\            LEFT JOIN seen_waits AS s ON s.wait_ns = MAX(1, w.start_ns) LEFT JOIN costed_waits AS c ON c.id = w.id LEFT JOIN judged_waits AS j ON j.id = w.id
	\\        )
	\\    ) GROUP BY id
	\\)
	\\SELECT p.*, MAX(p.total - COALESCE(w.listed, 0), 0) AS rest, CAST(p.cpu * MAX(1 - 1.0 * COALESCE(w.listed, 0) / MAX(p.total, 1), 0) AS INTEGER) AS rest_cpu,
	\\    COALESCE(w.held, 0) AS held, COALESCE(w.held_own, 0) AS held_own, COALESCE(w.unseen, 0) AS unseen,
	\\    SUM(p.total) OVER (ORDER BY p.start_ns, p.id ROWS UNBOUNDED PRECEDING) - p.total AS busy_before,
	\\    SUM(p.asked) OVER (ORDER BY p.start_ns, p.id ROWS UNBOUNDED PRECEDING) AS asked_before
	\\FROM passes AS p LEFT JOIN pass_waits AS w ON w.id = p.id;
	\\
	\\CREATE TEMP TABLE filled_waits AS
	\\WITH
	\\-- What filled the wait: the kind of turn that took longest, or AppKit and
	\\-- the system when that took longer.
	\\wait_kinds AS MATERIALIZED (
	\\    SELECT w.id AS wait_id, n.kind, COUNT(*) AS n, SUM(MIN(n.total, MIN(n.end_ns, w.end_ns) - MAX(n.start_ns, w.start_ns))) AS ns, MIN(n.nth) AS nth
	\\    FROM named AS n CROSS JOIN input_waits AS w ON w.start_ns < n.end_ns AND w.end_ns > n.start_ns
	\\        AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= n.start_ns), n.start_ns)
	\\    LEFT JOIN listed AS j ON j.id = n.id LEFT JOIN long_ticks AS l ON l.id = n.tick_id
	\\    WHERE +w.id IN (SELECT id FROM judged_waits) AND COALESCE(j.froze, 0) = 0 AND COALESCE(l.at_most > l.freeze, 0) = 0 GROUP BY w.id, n.kind
	\\),
	\\wait_fills AS MATERIALIZED (
	\\    SELECT w.*, k.kind, k.n, k.ns, k.nth, w.total - COALESCE(SUM(k.ns) OVER (PARTITION BY w.id), 0) AS other,
	\\        ROW_NUMBER() OVER (PARTITION BY w.id ORDER BY k.ns DESC, k.kind) AS rn
	\\    FROM judged_waits AS w LEFT JOIN wait_kinds AS k ON k.wait_id = w.id
	\\)
	\\SELECT id, start_ns, end_ns, ticks, turns, took, at_most, held, held_own, target, freeze, CASE WHEN ns >= other THEN kind END AS kind, n, nth, MAX(COALESCE(ns, 0), other) AS ns
	\\FROM wait_fills WHERE rn = 1;
	\\
	\\CREATE TEMP TABLE judged_passes AS
	\\WITH
	\\-- AppKit can go on laying out a window that nothing changes, or wait again and
	\\-- again. Such a pass has no input and no tick. Each one is short, so they are
	\\-- added up until the main thread rests for more than half of the time and
	\\-- something asks for a pass. A timer alone does not start the sum again.
	\\unasked_passes AS MATERIALIZED (
	\\    SELECT *, MIN(rest, rest_cpu + held) AS cost, MIN(rest, rest_cpu + held + unseen) AS most_cost FROM rest_passes WHERE NOT asked
	\\),
	\\stretches AS MATERIALIZED (
	\\    SELECT *, SUM(starts) OVER (ORDER BY start_ns, id ROWS UNBOUNDED PRECEDING) AS stretch FROM (
	\\        SELECT *, asked_before > LAG(asked_before, 1, asked_before) OVER (ORDER BY start_ns, id)
	\\                AND start_ns - LAG(start_ns, 1, start_ns) OVER (ORDER BY start_ns, id) > 2 * (busy_before - LAG(busy_before, 1, busy_before) OVER (ORDER BY start_ns, id)) AS starts
	\\        FROM unasked_passes WHERE most_cost > (SELECT target_ns FROM targets WHERE measure = 'whole turn')
	\\    )
	\\),
	\\unasked AS MATERIALIZED (
	\\    SELECT MIN(id) AS id, MAX(end_ns) AS end_ns, SUM(CASE WHEN cost > (SELECT target_ns FROM targets WHERE measure = 'whole turn') THEN cost ELSE 0 END) AS took,
	\\        SUM(most_cost) AS at_most, COUNT(*) AS n, SUM(held) AS held, SUM(held_own) AS held_own FROM stretches GROUP BY stretch
	\\)
	\\SELECT g.measure, u.*, g.target_ns AS target, g.freeze_ns AS freeze FROM unasked AS u JOIN targets AS g ON g.measure = 'unasked passes' WHERE took > target_ns OR at_most > freeze_ns
	\\UNION ALL
	\\-- AppKit lays out and draws after the ticks of a pass, and no turn has
	\\-- that time.
	\\SELECT g.measure, p.id, p.end_ns, p.rest_cpu, p.rest_cpu, 1, 0, 0, g.target_ns, g.freeze_ns FROM rest_passes AS p JOIN targets AS g ON g.measure = 'run loop pass'
	\\WHERE p.asked AND p.rest_cpu > g.target_ns;
	\\
	\\-- The last turn before each of these passes and waits.
	\\CREATE TEMP TABLE before (measure, id, at_ns, nth);
	\\INSERT INTO before
	\\SELECT measure, id, at_ns, MAX(nth) OVER (ORDER BY at_ns, id IS NULL ROWS UNBOUNDED PRECEDING) FROM (
	\\    SELECT NULL AS measure, NULL AS id, nth, start_ns AS at_ns FROM named
	\\    UNION ALL SELECT measure, id, NULL, end_ns FROM judged_passes
	\\    UNION ALL SELECT 'input wait', id, NULL, start_ns FROM filled_waits
	\\);
	\\
	\\CREATE TEMP TABLE judged AS
	\\WITH
	\\parts (id, measured, part, ns) AS (
	\\    SELECT id, measured, 'engine and Roc', engine_ns FROM judged_turns WHERE besides = 0
	\\    UNION ALL SELECT id, measured, 'applying commands', apply_ns - COALESCE(f.window + f.views, 0) FROM judged_turns LEFT JOIN firsts AS f USING (id)
	\\    UNION ALL SELECT id, measured, 'the first window', f.window FROM judged_turns JOIN firsts AS f USING (id)
	\\    UNION ALL SELECT id, measured, 'the first view of each kind', f.views FROM judged_turns JOIN firsts AS f USING (id)
	\\    UNION ALL SELECT id, measured, 'layout', layout FROM judged_turns
	\\    UNION ALL SELECT id, measured, 'arranging views', arrange FROM judged_turns
	\\    UNION ALL SELECT id, measured, 'the rest of the turn', total - engine_ns - apply_ns - layout - arrange FROM judged_turns
	\\),
	\\largest AS MATERIALIZED (
	\\    SELECT id, measured, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id, measured ORDER BY ns DESC, part) AS rn FROM parts) WHERE rn = 1
	\\),
	\\tick_parts (id, part, ns) AS (
	\\    SELECT id, 'engine and Roc', turn_ns FROM long_ticks
	\\    UNION ALL SELECT id, 'applying commands', apply_ns FROM long_ticks
	\\    UNION ALL SELECT id, 'updating windows', sync_ns FROM long_ticks
	\\    UNION ALL SELECT id, 'drawing', paint_ns FROM long_ticks
	\\),
	\\largest_tick AS MATERIALIZED (
	\\    SELECT id, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC, part) AS rn FROM tick_parts) WHERE rn = 1
	\\),
	\\timed (at_place, place, turn_id, sync_id, measured, took, at_most, target, freeze, held, held_own, mostly, part_ns, detail) AS MATERIALIZED (
	\\    SELECT j.place, j.place, j.id, j.sync_id, j.measured, j.took, j.at_most, j.target, j.freeze, j.held, j.held_own, l.part, l.ns,
	\\        CASE WHEN j.besides > 0 THEN 'besides the ' || ROUND(j.besides / 1000000.0, 1) || ' ms of its engine, ' ELSE '' END || j.alloc_calls || ' allocations, ' || j.command_bytes || ' command bytes'
	\\            || COALESCE((SELECT ', ' || s.changed || ' changed nodes, first '
	\\                || CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END
	\\                FROM syncs AS s WHERE s.id = j.sync_id), '')
	\\    FROM judged_turns AS j JOIN largest AS l USING (id, measured) WHERE j.took > j.target OR j.at_most > j.freeze
	\\    UNION ALL
	\\    SELECT first_place, kind || COALESCE(' tick at ' || first_place, ' tick ' || nth), first_turn, NULL, 'main thread', took, at_most, target, freeze, thawed_waited, thawed_own, l.part, l.ns,
	\\        turns || ' turns, ' || alloc_calls || ' allocations, ' || command_bytes || ' command bytes'
	\\    FROM long_ticks JOIN largest_tick AS l USING (id)
	\\    UNION ALL
	\\    -- No place, because no limit accepts these passes or an input wait.
	\\    SELECT NULL, 'run loop after ' || COALESCE(n.place, 'the start'), n.id, NULL, p.measure, p.took, p.at_most, p.target, p.freeze, p.held, p.held_own, 'AppKit and system', p.took,
	\\        CASE p.measure WHEN 'run loop pass' THEN 'layout, drawing and other work besides the ticks of pass '
	\\            ELSE p.n || ' passes that no input, turn or answer asked for, from pass ' END || p.id
	\\    FROM judged_passes AS p JOIN before AS b ON b.id = p.id AND b.measure = p.measure LEFT JOIN named AS n ON n.nth = b.nth
	\\    UNION ALL
	\\    SELECT NULL, CASE WHEN w.kind IS NOT NULL THEN w.n || ' ' || w.kind || CASE w.n WHEN 1 THEN ' turn from ' ELSE ' turns from ' END || n.place ELSE 'run loop after ' || COALESCE(n.place, 'the start') END,
	\\        n.id, NULL, 'input wait', w.took, w.at_most, w.target, w.freeze, w.held, w.held_own, CASE WHEN w.kind IS NOT NULL THEN w.kind || ' turns' ELSE 'AppKit and system' END, w.ns,
	\\        w.ticks || ' ticks with ' || w.turns || ' turns ran before the app looked at input again, in input wait ' || w.id
	\\    FROM filled_waits AS w JOIN before AS b ON b.id = w.id AND b.measure = 'input wait' LEFT JOIN named AS n ON n.nth = COALESCE(w.nth, b.nth)
	\\)
	\\SELECT t.*, l.most, l.most * t.target * r.limit_room AS ceiling, r.ci_room, t.took > t.freeze AS froze, t.took <= t.freeze AND t.at_most > t.freeze AS unsure,
	\\    CASE WHEN 2 * MIN(t.held_own, t.took) > t.took THEN 'the app''s own threads' WHEN 2 * MIN(t.held - t.held_own, t.took) > t.took THEN 'waiting' END AS cause
	\\FROM timed AS t JOIN rooms AS r LEFT JOIN limits AS l ON l.place = t.at_place AND l.measure = replace(lower(t.measured), ' ', '-');
	\\
	\\WITH
	\\wanted (family, required) AS (
	\\    SELECT 'ticks', 1
	\\    UNION ALL SELECT 'turns', 1
	\\    UNION ALL SELECT 'syncs', 1
	\\    UNION ALL SELECT 'findings', 0
	\\    UNION ALL SELECT 'spec_rules', (SELECT is_macos OR has_spec_steps FROM host_caps)
	\\    UNION ALL SELECT 'main_thread', (SELECT is_macos FROM host_caps)
	\\    UNION ALL SELECT 'input_waits', (SELECT is_macos FROM host_caps)
	\\),
	\\evidence AS (
	\\    SELECT
	\\        -- Without the sentry there are no work rows, and times are still known.
	\\        -- On Windows, main_thread and input_waits are not_recorded, and
	\\        -- spec_rules is optional when no spec_steps exist.
	\\        CASE
	\\            WHEN SUM(
	\\                CASE WHEN w.required THEN (m.status IS NULL OR m.status NOT IN ('complete', 'partial'))
	\\                     ELSE m.status IN ('unfinalized') END
	\\            ) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\-- A turn or a tick is written when it ends, so one that the sampler saw and
	\\-- that has no row was still running when the app stopped.
	\\stopped (place, turn_id, ns) AS (
	\\    SELECT COALESCE(NULLIF(m.turn_kind, '') || ' ' || (1 + (SELECT COUNT(*) FROM turns AS t WHERE t.kind = m.turn_kind AND t.start_ns < m.end_ns)),
	\\            'the main thread''s work after ' || COALESCE((SELECT place FROM named ORDER BY nth DESC LIMIT 1), 'the start')), NULLIF(m.turn_id, 0),
	\\        (SELECT SUM(end_ns - start_ns) FROM main_thread AS a WHERE a.turn_id = m.turn_id AND a.tick_id = m.tick_id AND a.wait_ns = m.wait_ns)
	\\    FROM main_thread AS m
	\\    WHERE m.id = (SELECT id FROM main_thread ORDER BY end_ns DESC, turn_id DESC, tick_id DESC LIMIT 1)
	\\      AND (SELECT value FROM metadata WHERE key = 'final_state') <> 'complete'
	\\      AND CASE WHEN m.turn_id <> 0 THEN NOT EXISTS (SELECT 1 FROM turns AS t WHERE t.id = m.turn_id)
	\\          WHEN m.tick_id <> 0 THEN NOT EXISTS (SELECT 1 FROM ticks AS t WHERE t.id = m.tick_id)
	\\          ELSE NOT EXISTS (SELECT 1 FROM input_waits AS w WHERE MAX(1, w.start_ns) = m.wait_ns) END
	\\),
	\\report (verdict, finding, place, turn_id, sync_id, measured, value, target, times_target, mostly, part_ms, detail, rank) AS (
	\\    SELECT 'fails', 'stopped', place, turn_id, NULL, 'whole turn', ROUND(ns / 1000000.0, 1) || ' ms', NULL, NULL, NULL, NULL, 'the app stopped here, and this work never ended', 0
	\\    FROM stopped
	\\    UNION ALL
	\\    SELECT CASE WHEN unsure THEN 'unsure' WHEN NOT froze THEN 'look' WHEN took <= ceiling THEN 'accepted' WHEN took <= COALESCE(ceiling, CASE WHEN measured IN ('whole turn', 'engine and Roc') THEN freeze END) * ci_room THEN 'over' ELSE 'fails' END,
	\\        CASE WHEN froze OR unsure THEN 'freeze' ELSE 'miss' END, place, turn_id, sync_id, measured,
	\\        ROUND(CASE WHEN unsure THEN at_most ELSE took END / 1000000.0, 1) || ' ms', target / 1000000 || ' ms', ROUND(1.0 * took / target, 1), COALESCE(cause, mostly),
	\\        ROUND(CASE cause WHEN 'waiting' THEN held - held_own WHEN 'the app''s own threads' THEN held_own ELSE part_ns END / 1000000.0, 1),
	\\        CASE WHEN unsure THEN 'only ' || ROUND(took / 1000000.0, 1) || ' ms of it was seen, ' WHEN froze AND took > ceiling THEN 'over its limit of ' || most || ' times the target, ' ELSE '' END
	\\            || CASE WHEN cause IS NOT NULL THEN 'in ' || mostly || ', ' ELSE '' END || replace(detail, char(9), ' '),
	\\        CASE WHEN unsure THEN 1 WHEN NOT froze THEN 3 WHEN took <= ceiling THEN 2 ELSE 0 END
	\\    FROM judged
	\\    UNION ALL
	\\    SELECT 'fails', 'work', COALESCE(n.place, 'sync ' || s.id), n.id, s.id,
	\\        f.op, f.value, f.per_node, ROUND(1.0 * f.value / NULLIF(f.per_node, 0), 1), f.kind, NULL,
	\\        s.changed || ' changed nodes, first '
	\\            || replace(CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END, char(9), ' ')
	\\            || CASE WHEN f.op = 'size-request' THEN COALESCE((SELECT ', most asked by ' || q.view || ' in ' || COALESCE(NULLIF(q.path, ''), 'no element') || ' (' || q.count || ')'
	\\                FROM size_requests AS q WHERE q.sync_id = s.id ORDER BY q.count DESC, q.id LIMIT 1), '') ELSE '' END, 1
	\\    FROM findings AS f JOIN syncs AS s ON s.id = f.sync_id
	\\    LEFT JOIN updates AS u ON u.id = s.id LEFT JOIN named AS n ON n.nth = u.nth
	\\    WHERE f.kind IN ('per-node', 'whole-redraw', 'paint-in-sync')
	\\    UNION ALL
	\\    SELECT 'look', 'held', COALESCE('after ' || (SELECT place FROM named WHERE start_ns < w.end_ns ORDER BY nth DESC LIMIT 1), 'the start'), NULL, NULL,
	\\        'gesture on a list', w.count, NULL, NULL, 'waiting', NULL, 'the app had not decided it after 5 s, so the input behind it went on', 3
	\\    FROM (SELECT end_ns, count FROM idle_work WHERE op = 'gesture-overdue'
	\\        UNION ALL SELECT s.end_ns, k.count FROM sync_work AS k JOIN syncs AS s ON s.id = k.sync_id WHERE k.op = 'gesture-overdue') AS w
	\\    UNION ALL
	\\    SELECT 'fails', 'limit', l.place, NULL, NULL, replace(l.measure, '-', ' '), NULL, NULL, NULL, NULL, NULL, 'its limit names a turn that never ran', 0
	\\    FROM limits AS l WHERE l.place NOT IN (SELECT place FROM named)
	\\    UNION ALL
	\\    -- Half a freeze leaves room for a faster machine or a quiet moment.
	\\    SELECT 'unneeded', 'limit', l.place, NULL, NULL, replace(l.measure, '-', ' '), NULL, NULL, NULL, NULL, NULL, 'no longer near a freeze, so remove its limit', 4
	\\    FROM limits AS l WHERE l.place IN (SELECT place FROM named) AND NOT EXISTS (
	\\        SELECT 1 FROM judged AS j WHERE j.at_place = l.place AND replace(lower(j.measured), ' ', '-') = l.measure AND 2 * j.at_most > j.freeze)
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.verdict, r.finding, r.place, r.turn_id, r.sync_id, r.measured, r.value, r.target,
	\\    r.times_target, r.mostly, r.part_ms, r.detail
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.rank, r.times_target DESC, r.turn_id;
	\\
	\\ROLLBACK TO report;
	\\RELEASE report;
	\\

sql_frames : Str
sql_frames =
	\\-- Frame pacing by surface and renderer. Durations are milliseconds.
	\\-- Read clocks in draw order. Metal callbacks can finish out of order.
	\\-- A manual step has no display deadline and supplies its own refresh time.
	\\WITH
	\\evidence AS (
	\\    SELECT CASE WHEN m.status = 'complete' THEN 'complete'
	\\                WHEN m.status = 'partial' THEN 'partial: ' || m.omitted_events || ' omitted'
	\\                ELSE 'not known' END AS evidence_status,
	\\           'surface_frames=' || COALESCE(m.status, 'no status row')
	\\           || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END
	\\           || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                   THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM (SELECT 1) LEFT JOIN measurement_status AS m ON m.family = 'surface_frames'
	\\),
	\\frames AS (
	\\    SELECT surface_id, renderer, skipped, draw_ns, gpu_ns, presented_ns,
	\\           FIRST_VALUE(surface) OVER (PARTITION BY surface_id, renderer ORDER BY tick_id DESC, id DESC) AS label,
	\\           CASE WHEN (target_ns > refresh_ns) = LAG(target_ns > refresh_ns) OVER sequence
	\\                THEN refresh_ns - LAG(refresh_ns) OVER sequence END AS interval_ns,
	\\           CASE WHEN target_ns > refresh_ns THEN presented_ns - target_ns END AS offset_ns
	\\    FROM surface_frames
	\\    WINDOW sequence AS (PARTITION BY surface_id, renderer ORDER BY tick_id, id)
	\\),
	\\totals AS (
	\\    SELECT surface_id, MAX(label) AS surface, renderer, COUNT(*) AS frames, SUM(skipped) AS skipped,
	\\           COUNT(gpu_ns) AS gpu_samples, COUNT(presented_ns) AS presented,
	\\           COUNT(offset_ns) AS deadlines, SUM(offset_ns > 0) AS late
	\\    FROM frames GROUP BY surface_id, renderer
	\\),
	\\samples (surface_id, renderer, metric, ns) AS (
	\\    SELECT surface_id, renderer, 'interval', interval_ns FROM frames WHERE interval_ns > 0
	\\    UNION ALL SELECT surface_id, renderer, 'draw', draw_ns FROM frames
	\\    UNION ALL SELECT surface_id, renderer, 'gpu', gpu_ns FROM frames WHERE gpu_ns IS NOT NULL
	\\    UNION ALL SELECT surface_id, renderer, 'offset', offset_ns FROM frames WHERE offset_ns IS NOT NULL
	\\),
	\\ranked AS (
	\\    SELECT *, ROW_NUMBER() OVER (PARTITION BY surface_id, renderer, metric ORDER BY ns) AS rn,
	\\           COUNT(*) OVER (PARTITION BY surface_id, renderer, metric) AS n
	\\    FROM samples
	\\),
	\\stats AS (
	\\    SELECT surface_id, renderer, metric, COUNT(*) AS samples,
	\\           ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p50_ms,
	\\           ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p95_ms,
	\\           ROUND(MAX(CASE WHEN rn = (n * 99 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p99_ms,
	\\           ROUND(MAX(ns) / 1000000.0, 3) AS max_ms
	\\    FROM ranked GROUP BY surface_id, renderer, metric
	\\)
	\\SELECT e.*, t.*, s.metric, s.samples, s.p50_ms, s.p95_ms, s.p99_ms, s.max_ms
	\\FROM evidence AS e
	\\LEFT JOIN totals AS t ON e.evidence_status <> 'not known'
	\\LEFT JOIN stats AS s ON s.surface_id = t.surface_id AND s.renderer = t.renderer
	\\ORDER BY t.surface, t.surface_id, t.renderer, s.metric;
	\\
	\\-- The 20 most recent presentations with a display deadline. Signed offsets
	\\-- include early presentations. Prefer the turn with the longest overlap
	\\-- between refresh and presentation. A frame need not overlap any turn.
	\\WITH
	\\wanted (family) AS (VALUES ('surface_frames'), ('turns')),
	\\evidence AS (
	\\    SELECT CASE WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\                WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\                ELSE 'complete' END AS evidence_status,
	\\           group_concat(w.family || '=' || COALESCE(m.status, 'no status row'), '; ')
	\\           || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                   THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\latest AS (
	\\    SELECT *, presented_ns - target_ns AS offset_ns
	\\    FROM surface_frames WHERE presented_ns IS NOT NULL AND target_ns > refresh_ns
	\\    ORDER BY presented_ns DESC, id DESC LIMIT 20
	\\),
	\\overlaps AS (
	\\    SELECT f.id AS frame_id, t.id AS turn_id, t.node, t.handler, t.kind,
	\\           MIN(t.end_ns, f.presented_ns) - MAX(t.start_ns, f.refresh_ns) AS overlap_ns
	\\    FROM latest AS f
	\\    JOIN turns AS t ON t.start_ns < f.presented_ns AND t.end_ns > f.refresh_ns
	\\    WHERE t.end_ns > t.start_ns AND f.presented_ns > f.refresh_ns
	\\),
	\\ranked AS (
	\\    SELECT *, ROW_NUMBER() OVER (PARTITION BY frame_id ORDER BY overlap_ns DESC, turn_id) AS rn
	\\    FROM overlaps
	\\)
	\\SELECT e.*, f.id AS frame_id, f.tick_id, f.surface_id, f.surface, f.renderer,
	\\       ROUND(f.target_ns / 1000000.0, 3) AS target_ms,
	\\       ROUND(f.presented_ns / 1000000.0, 3) AS presented_ms,
	\\       ROUND(f.offset_ns / 1000000.0, 3) AS offset_ms,
	\\       ROUND(f.draw_ns / 1000000.0, 3) AS draw_ms,
	\\       ROUND(f.gpu_ns / 1000000.0, 3) AS gpu_ms,
	\\       r.turn_id, r.kind, r.node, r.handler,
	\\       ROUND(r.overlap_ns / 1000000.0, 3) AS overlap_ms
	\\FROM evidence AS e
	\\LEFT JOIN latest AS f ON e.evidence_status <> 'not known'
	\\LEFT JOIN ranked AS r ON r.frame_id = f.id AND r.rn = 1
	\\ORDER BY f.presented_ns DESC, f.id DESC;
	\\

sql_growth : Str
sql_growth =
	\\-- growth.sql: does a step's cost grow faster than the size it runs at?
	\\--
	\\--   sqlite3 -readonly -header -column \\
	\\--     -cmd "ATTACH 'medium.db' AS medium" -cmd "ATTACH 'large.db' AS large" \\
	\\--     small.db < observatory/queries/growth.sql
	\\--
	\\-- The three captures are one spec's runs at the sizes its setup gives with
	\\-- (sizes "key" SMALL MEDIUM LARGE). A run's size is at the end of its spec
	\\-- name, as in tests/specs/list@1000.scm.
	\\--
	\\-- Each (expect-growth constant) or (expect-growth linear) step declares
	\\-- what the action before it may cost. The report has a row for each count of
	\\-- each such step that changed between the sizes, and a row for each step
	\\-- in which none did:
	\\--
	\\--   growth is the power of the size that the cost follows: 0 for a cost
	\\--   that stays the same, 1 for one in proportion, 2 for a quadratic one.
	\\--   It compares what each added item costs in the two steps from one size
	\\--   to the next, so a fixed cost cannot hide growth. A `constant` step is
	\\--   also judged by the least-squares slope of ln(count) on ln(size) and by
	\\--   the slope of each rise of its floor or more from one size to the next, and
	\\--   growth is the greatest of them.
	\\--
	\\--   A count can also level off after the middle size, as when the smallest
	\\--   size does not fill a window. In a `constant` step it then stays the same
	\\--   to the largest size, by the same bounds. In a `linear` step the added
	\\--   items follow a power of 0.5 or less. Then growth is the slope of the rise
	\\--   to the middle size. A `constant` step may rise there in proportion, up to
	\\--   1.15. In a `linear` step no third size can take a fixed part out of that
	\\--   slope, so it may be up to 1.5.
	\\--
	\\-- Each count has a floor in its unit, in the table floors. A count or a first
	\\-- rise below it is taken as the floor, because the slope between counts such
	\\-- as 0, 1 and 2 means nothing. The verdicts are:
	\\--
	\\--   grows           a constant step with a slope above 0.15, or whose added
	\\--                   items each cost something, or above 1.15 where it levels
	\\--                   off
	\\--   superlinear     a linear step above 1.15, or above 1.5 where it levels off
	\\--
	\\-- Three sizes cannot tell everything apart. 1000n + n^2 passes as linear while
	\\-- the first part is the larger, and n ln(n) is above 1.15 at sizes such as 16,
	\\-- 64 and 256. A constant step whose count follows the size up to the middle one
	\\-- and then stays passes, so the smallest size should fill the window.
	\\--
	\\-- The other verdicts are:
	\\--
	\\--   accepted        one of those two, within the ceiling of a limit
	\\--   loose           the same, but the ceiling is more than 0.2 above the
	\\--                   growth, so that the count could grow faster unnoticed.
	\\--                   lower_to is the ceiling to write. It leaves 0.05 or
	\\--                   more, because three recordings cannot tell whether
	\\--                   the next ones count the same
	\\--   over            a count above the limit that its step gives it, at any of the
	\\--                   three sizes. ceiling is that limit
	\\--   unneeded        a limit for a count that no longer grows, or a step's own limit
	\\--                   for a count that never moved
	\\--   no work         a step that did nothing at some size, so its cost says
	\\--                   nothing
	\\--   not comparable  a capture lost rows, or they are not three sizes of the
	\\--                   same steps
	\\--   ok              anything else
	\\--
	\\-- The spec's limits on growth are in the largest run's spec_rules, with a
	\\-- place such as 'growth 2', the count as measure and its ceiling as most.
	\\--
	\\-- A count that depends on how the threads happen to run, or on when the host draws,
	\\-- says nothing by how it grows. A step can give it a limit instead: the most at every
	\\-- size, as in (expect-growth constant (constraint-pass <= 260)), or the most for each
	\\-- of the size, as in (expect-growth linear (main-wake <= 2 :times size)). It is a rule
	\\-- 'most-for-each' in spec_rules, with the same place, and the only thing that
	\\-- judges the count there.
	\\--
	\\-- Only counts are judged, never times. Allocations are those of the turns
	\\-- in the step, so compare captures of one build profile. payload-bytes is
	\\-- what those turns were given: typed text, a reply or a selection.
	\\-- job-allocations and job-allocated-bytes are those of the worker jobs whose
	\\-- answer the page took in the step, with the preparations that ran for them. A
	\\-- job runs on while the page waits, so the step in which it ended is chance. A
	\\-- job without an answer counts where it ended.
	\\WITH
	\\-- The least that says how a count grows, 8 where nothing else is given. A
	\\-- buffer that passes a power of two takes its new size at once, so allocated
	\\-- bytes also step where nothing grows. 192 is above the step to 128 bytes, and
	\\-- shows one more word for each of 24 items. The bytes sent, received and read
	\\-- are exact.
	\\floors (name, floor) AS (
	\\    VALUES ('allocated-bytes', 192), ('job-allocated-bytes', 192)
	\\),
	\\limits (step, name, most) AS (
	\\    SELECT CAST(substr(place, 8) AS INTEGER), measure, most
	\\    FROM large.spec_rules WHERE rule = 'limit' AND place LIKE 'growth %'
	\\),
	\\most_for_each (step, name, most) AS (
	\\    SELECT CAST(substr(place, 8) AS INTEGER), measure, CAST(most AS INTEGER)
	\\    FROM large.spec_rules WHERE rule = 'most-for-each'
	\\),
	\\steps (part, id, file, step, action, line, declared, start_ns, end_ns) AS MATERIALIZED (
	\\    SELECT 1, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
	\\    FROM main.spec_steps WHERE expectation LIKE '(expect-growth %'
	\\    UNION ALL
	\\    SELECT 2, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
	\\    FROM medium.spec_steps WHERE expectation LIKE '(expect-growth %'
	\\    UNION ALL
	\\    SELECT 3, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
	\\    FROM large.spec_steps WHERE expectation LIKE '(expect-growth %'
	\\),
	\\stems (part, stem) AS (
	\\    SELECT part, substr(min(file), 1, length(min(file)) - 4) FROM steps GROUP BY part
	\\),
	\\runs (part, name, size) AS (
	\\    SELECT part, rtrim(stem, '0123456789'), CAST(substr(stem, length(rtrim(stem, '0123456789')) + 1) AS INTEGER)
	\\    FROM stems
	\\),
	\\sizes (small, medium, large) AS (
	\\    SELECT max(CASE part WHEN 1 THEN size END), max(CASE part WHEN 2 THEN size END), max(CASE part WHEN 3 THEN size END)
	\\    FROM runs
	\\    HAVING count(*) = 3 AND count(DISTINCT name) = 1
	\\),
	\\-- A family that lost rows cannot give its true count.
	\\statuses (run, family, status, omitted) AS (
	\\    SELECT r.column1, f.column1, m.status, m.omitted_events
	\\    FROM (VALUES ('small'), ('medium'), ('large')) AS r
	\\    CROSS JOIN (VALUES ('turns'), ('worker_jobs'), ('effects'), ('spec_steps'), ('spec_step_work'), ('spec_rules')) AS f
	\\    LEFT JOIN (
	\\        SELECT 'small' AS run, family, status, omitted_events FROM main.measurement_status
	\\        UNION ALL SELECT 'medium', family, status, omitted_events FROM medium.measurement_status
	\\        UNION ALL SELECT 'large', family, status, omitted_events FROM large.measurement_status
	\\    ) AS m ON m.run = r.column1 AND m.family = f.column1
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        COALESCE(group_concat(CASE WHEN status IS NOT 'complete' THEN run || ' ' || family || '=' || COALESCE(status, 'no status row') END, '; '), 'every family is complete') AS evidence_reason
	\\    FROM statuses
	\\),
	\\-- One row a step, with what does not match between the runs.
	\\plan (step, action, line, declared, matched) AS MATERIALIZED (
	\\    SELECT s.step, min(s.action), min(s.line), min(s.declared),
	\\           count(*) = 3 AND count(DISTINCT s.action) = 1 AND count(DISTINCT s.declared) = 1
	\\           AND (SELECT evidence_status = 'complete' FROM evidence)
	\\           AND COALESCE((SELECT z.small > 0 AND z.small < z.medium AND z.medium < z.large FROM sizes AS z), 0)
	\\    FROM steps AS s GROUP BY s.step
	\\),
	\\-- Each turn, and each job as its answer came, with when the last action before it
	\\-- began, in one pass over all.
	\\-- Two steps may follow one action, the second after (await-work). The cast lets
	\\-- SQLite look the action up by that time.
	\\owned (part, began, is_turn, at_ns, allocs, bytes, payload, job_allocs, job_bytes) AS (
	\\    SELECT part, CAST(max(CASE WHEN is_turn THEN NULL ELSE at_ns END) OVER (PARTITION BY part ORDER BY at_ns, is_turn ROWS UNBOUNDED PRECEDING) AS INTEGER), is_turn, at_ns, allocs, bytes, payload, job_allocs, job_bytes
	\\    FROM (
	\\        SELECT part, 0 AS is_turn, start_ns AS at_ns, 0 AS allocs, 0 AS bytes, 0 AS payload, 0 AS job_allocs, 0 AS job_bytes FROM steps
	\\        UNION ALL SELECT 1, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM main.turns
	\\        UNION ALL SELECT 2, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM medium.turns
	\\        UNION ALL SELECT 3, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM large.turns
	\\        UNION ALL SELECT 1, 1, COALESCE((SELECT min(e.ts_ns) FROM main.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM main.worker_jobs AS j
	\\        UNION ALL SELECT 2, 1, COALESCE((SELECT min(e.ts_ns) FROM medium.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM medium.worker_jobs AS j
	\\        UNION ALL SELECT 3, 1, COALESCE((SELECT min(e.ts_ns) FROM large.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM large.worker_jobs AS j
	\\    )
	\\),
	\\counts (part, step, name, count) AS MATERIALIZED (
	\\    SELECT s.part, s.step, w.op, w.count
	\\    FROM steps AS s JOIN main.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 1
	\\    UNION ALL
	\\    SELECT s.part, s.step, w.op, w.count
	\\    FROM steps AS s JOIN medium.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 2
	\\    UNION ALL
	\\    SELECT s.part, s.step, w.op, w.count
	\\    FROM steps AS s JOIN large.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 3
	\\    UNION ALL
	\\    SELECT s.part, s.step, c.name, sum(CASE c.name WHEN 'allocations' THEN o.allocs WHEN 'payload-bytes' THEN o.payload WHEN 'job-allocations' THEN o.job_allocs WHEN 'job-allocated-bytes' THEN o.job_bytes ELSE o.bytes END)
	\\    FROM owned AS o JOIN steps AS s ON s.part = o.part AND s.start_ns = o.began AND o.at_ns <= s.end_ns
	\\    CROSS JOIN (SELECT 'allocations' AS name UNION ALL SELECT 'allocated-bytes' UNION ALL SELECT 'payload-bytes' UNION ALL SELECT 'job-allocations' UNION ALL SELECT 'job-allocated-bytes') AS c
	\\    WHERE o.is_turn
	\\    GROUP BY s.part, s.step, c.name
	\\),
	\\sides (step, name, small, medium, large, floor) AS MATERIALIZED (
	\\    SELECT step, name,
	\\           sum(CASE part WHEN 1 THEN count ELSE 0 END),
	\\           sum(CASE part WHEN 2 THEN count ELSE 0 END),
	\\           sum(CASE part WHEN 3 THEN count ELSE 0 END),
	\\           COALESCE((SELECT f.floor FROM floors AS f WHERE f.name = c.name), 8)
	\\    FROM counts AS c GROUP BY step, name
	\\),
	\\-- Steps that recorded nothing at one of the sizes.
	\\idle (step) AS (
	\\    SELECT step FROM plan
	\\    WHERE step NOT IN (SELECT step FROM counts WHERE count > 0 GROUP BY step HAVING count(DISTINCT part) = 3)
	\\),
	\\-- Compute natural logs in pure SQL without requiring SQLITE_ENABLE_MATH_FUNCTIONS.
	\\ln_in (id, v) AS MATERIALIZED (
	\\    SELECT k.p || ':' || s.step || ':' || s.name,
	\\           CASE k.p
	\\               WHEN 'a' THEN max(s.small, s.floor) * 1.0
	\\               WHEN 'b' THEN max(s.medium, s.floor) * 1.0
	\\               WHEN 'c' THEN max(s.large, s.floor) * 1.0
	\\               ELSE (max(s.large - s.medium, 0) * 1.0 / (z.large - z.medium))
	\\                    / (max(s.medium - s.small, s.floor) * 1.0 / (z.medium - z.small))
	\\           END
	\\    FROM sides AS s CROSS JOIN sizes AS z
	\\    CROSS JOIN (SELECT 'a' AS p UNION ALL SELECT 'b' UNION ALL SELECT 'c' UNION ALL SELECT 'r') AS k
	\\    WHERE (s.small <> s.medium OR s.medium <> s.large) AND (k.p <> 'r' OR s.large > s.medium)
	\\    UNION ALL
	\\    SELECT 'z:' || k.p,
	\\           CASE k.p WHEN 'small' THEN z.small * 1.0 WHEN 'medium' THEN z.medium * 1.0 ELSE z.large * 1.0 END
	\\    FROM sizes AS z
	\\    CROSS JOIN (SELECT 'small' AS p UNION ALL SELECT 'medium' AS p UNION ALL SELECT 'large' AS p) AS k
	\\),
	\\ln_norm (id, m, k) AS (
	\\    SELECT id, v, 0 FROM ln_in WHERE v > 0
	\\    UNION ALL
	\\    SELECT id,
	\\           CASE WHEN m >= 1.4142135623730951 THEN m / 2.0 ELSE m * 2.0 END,
	\\           CASE WHEN m >= 1.4142135623730951 THEN k + 1 ELSE k - 1 END
	\\    FROM ln_norm WHERE m >= 1.4142135623730951 OR m < 0.7071067811865476
	\\),
	\\ln_u (id, k, u, u2) AS (
	\\    SELECT id, k, (m - 1.0) / (m + 1.0), ((m - 1.0) / (m + 1.0)) * ((m - 1.0) / (m + 1.0))
	\\    FROM ln_norm WHERE m >= 0.7071067811865476 AND m < 1.4142135623730951
	\\),
	\\ln_val (id, val) AS MATERIALIZED (
	\\    SELECT id,
	\\           k * 0.6931471805599453 + 2.0 * u * (
	\\               1.0 + u2 * (1.0 / 3.0 + u2 * (1.0 / 5.0 + u2 * (1.0 / 7.0 + u2 / 9.0)))
	\\           )
	\\    FROM ln_u
	\\),
	\\logs (step, name, a, b, c, x, y, z, first, second, up, further, floor) AS (
	\\    SELECT s.step, s.name,
	\\           la.val, lb.val, lc.val,
	\\           lx.val, ly.val, lz.val,
	\\           -- What the added items cost, each rise against the items added.
	\\           max(s.medium - s.small, s.floor) * 1.0 / (z.medium - z.small),
	\\           max(s.large - s.medium, 0) * 1.0 / (z.large - z.medium),
	\\           s.medium - s.small, s.large - s.medium, s.floor
	\\    FROM sides AS s CROSS JOIN sizes AS z
	\\    JOIN ln_val AS la ON la.id = 'a:' || s.step || ':' || s.name
	\\    JOIN ln_val AS lb ON lb.id = 'b:' || s.step || ':' || s.name
	\\    JOIN ln_val AS lc ON lc.id = 'c:' || s.step || ':' || s.name
	\\    JOIN ln_val AS lx ON lx.id = 'z:small'
	\\    JOIN ln_val AS ly ON ly.id = 'z:medium'
	\\    JOIN ln_val AS lz ON lz.id = 'z:large'
	\\    WHERE s.small <> s.medium OR s.medium <> s.large
	\\),
	\\-- to_medium and to_large are the slopes of the two rises, 0 for one below
	\\-- the floor.
	\\rates (step, name, constant, slope, added, to_medium, to_large, last, rose) AS (
	\\    SELECT l.step, l.name, p.declared LIKE '(expect-growth constant%',
	\\           (3 * (l.a * l.x + l.b * l.y + l.c * l.z) - (l.a + l.b + l.c) * (l.x + l.y + l.z))
	\\           / (3 * (l.x * l.x + l.y * l.y + l.z * l.z) - (l.x + l.y + l.z) * (l.x + l.y + l.z)),
	\\           CASE WHEN l.second <= 0 THEN 0 ELSE max(0, 1 + lr.val * 2 / (l.z - l.x)) END,
	\\           CASE WHEN l.up >= l.floor THEN round((l.b - l.a) / (l.y - l.x), 2) ELSE 0 END,
	\\           CASE WHEN l.further >= l.floor THEN (l.c - l.b) / (l.z - l.y) ELSE 0 END,
	\\           (l.c - l.b) / (l.z - l.y), l.further >= l.floor
	\\    FROM logs AS l JOIN plan AS p ON p.step = l.step
	\\    LEFT JOIN ln_val AS lr ON lr.id = 'r:' || l.step || ':' || l.name
	\\),
	\\-- Whether the count levels off after the middle size, so that only its first
	\\-- rise is left to judge. A constant count does when it stays level over the
	\\-- last step, and a linear one when its added items cost much less than before.
	\\levels (step, name, constant, slope, added, to_medium, to_large, rose, levelled) AS (
	\\    SELECT step, name, constant, slope, added, to_medium, to_large, rose,
	\\           CASE WHEN constant THEN abs(last) <= 0.15 AND NOT (rose AND added > 0.5) ELSE added <= 0.5 END
	\\    FROM rates
	\\),
	\\-- A constant step's added items count only when the last rise is real. A cost
	\\-- that follows the logarithm of the size stays near 0 there.
	\\grown (step, name, growth, over) AS MATERIALIZED (
	\\    SELECT step, name,
	\\           CASE WHEN levelled THEN to_medium
	\\                WHEN constant THEN max(slope, to_medium, to_large, CASE WHEN rose THEN added ELSE 0 END)
	\\                ELSE added END,
	\\           CASE WHEN levelled THEN to_medium > CASE WHEN constant THEN 1.15 ELSE 1.5 END
	\\                WHEN constant THEN max(slope, to_medium, to_large) > 0.15 OR (rose AND added > 0.5)
	\\                ELSE added > 1.15 END
	\\    FROM levels
	\\),
	\\-- What each step declares, in one word.
	\\declarations (step, word) AS (
	\\    SELECT step, CASE WHEN declared LIKE '(expect-growth constant%' THEN 'constant' ELSE 'linear' END FROM plan
	\\),
	\\report (step, line, action, declared, name, small, medium, large, growth, ceiling, verdict) AS (
	\\    SELECT p.step, p.line, p.action, d.word,
	\\           s.name, s.small, s.medium, s.large, round(g.growth, 2), m.most,
	\\           CASE
	\\               WHEN NOT p.matched THEN 'not comparable'
	\\               WHEN p.step IN (SELECT step FROM idle) THEN 'no work'
	\\               WHEN g.over AND round(m.most - round(g.growth, 2), 2) > 0.2 THEN 'loose'
	\\               WHEN g.over AND round(g.growth, 2) <= m.most THEN 'accepted'
	\\               WHEN g.over AND p.declared LIKE '(expect-growth constant%' THEN 'grows'
	\\               WHEN g.over THEN 'superlinear'
	\\               ELSE 'ok'
	\\           END
	\\    FROM plan AS p
	\\    JOIN declarations AS d ON d.step = p.step
	\\    LEFT JOIN grown AS g ON g.step = p.step AND p.matched AND p.step NOT IN (SELECT step FROM idle)
	\\         AND NOT EXISTS (SELECT 1 FROM most_for_each AS e WHERE e.step = g.step AND e.name = g.name)
	\\    LEFT JOIN sides AS s ON s.step = g.step AND s.name = g.name
	\\    LEFT JOIN limits AS m ON m.step = g.step AND m.name = g.name
	\\    UNION ALL
	\\    SELECT p.step, p.line, p.action, d.word, e.name, s.small, s.medium, s.large, round(g.growth, 2), e.most,
	\\           CASE WHEN s.name IS NULL THEN 'unneeded' WHEN d.word = 'constant' THEN CASE WHEN max(s.small, s.medium, s.large) > e.most THEN 'over' ELSE 'ok' END WHEN s.small > e.most * z.small OR s.medium > e.most * z.medium OR s.large > e.most * z.large THEN 'over' ELSE 'ok' END
	\\    FROM most_for_each AS e
	\\    JOIN plan AS p ON p.step = e.step AND p.matched AND p.step NOT IN (SELECT step FROM idle)
	\\    JOIN declarations AS d ON d.step = p.step
	\\    LEFT JOIN sides AS s ON s.step = e.step AND s.name = e.name
	\\    CROSS JOIN sizes AS z
	\\    LEFT JOIN grown AS g ON g.step = e.step AND g.name = e.name
	\\    UNION ALL
	\\    SELECT m.step, COALESCE(p.line, 0), COALESCE(p.action, 'no such growth step'), COALESCE(d.word, ''),
	\\           m.name, NULL, NULL, NULL, NULL, m.most, 'unneeded'
	\\    FROM limits AS m LEFT JOIN plan AS p ON p.step = m.step LEFT JOIN declarations AS d ON d.step = m.step
	\\    WHERE COALESCE(p.matched, 1) AND m.step NOT IN (SELECT step FROM idle)
	\\      AND NOT EXISTS (SELECT 1 FROM grown AS g WHERE g.step = m.step AND g.name = m.name AND g.over)
	\\    UNION ALL
	\\    SELECT 0, 0, 'no expect-growth step was recorded', '', NULL, NULL, NULL, NULL, NULL, NULL, 'not comparable'
	\\    WHERE NOT EXISTS (SELECT 1 FROM steps)
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.verdict, r.step, r.line,
	\\       replace(replace(r.action, char(10), ' '), char(9), ' ') AS action,
	\\       r.declared, r.name AS count, r.small, r.medium, r.large, r.growth,
	\\       r.ceiling, CASE r.verdict WHEN 'loose' THEN ((CAST(round(r.growth * 100) AS INTEGER) + 4) / 10 + 1) / 10.0 END AS lower_to
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.verdict IN ('ok', 'accepted', 'loose'), r.verdict = 'ok', r.step, r.growth DESC;
	\\

sql_health : Str
sql_health =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- health.sql: is this capture complete, and what did recording cost?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/health.sql
	\\--
	\\-- Read this first. The other queries only report what the capture can
	\\-- support, but this one says why a family is partial or missing: how the
	\\-- session ended, which families lost records (gaps), and how much time
	\\-- the roc-observe writer thread spent.
	\\
	\\-- 1. Verdict. evidence_status is 'complete' only when the session ended
	\\--    normally, every recorded family is complete and nothing was lost.
	\\WITH
	\\meta AS (
	\\    SELECT
	\\        (SELECT value FROM metadata WHERE key = 'final_state') AS final_state,
	\\        (SELECT value FROM metadata WHERE key = 'clean_shutdown') AS clean_shutdown,
	\\        (SELECT value FROM metadata WHERE key = 'pressure') AS pressure
	\\),
	\\lost AS (
	\\    SELECT COALESCE(SUM(lost), 0) AS lost, COUNT(DISTINCT family) AS families FROM gaps
	\\),
	\\status AS (
	\\    SELECT
	\\        SUM(status = 'complete') AS complete,
	\\        SUM(status = 'partial') AS partial,
	\\        SUM(status IN ('not_recorded', 'unavailable')) AS absent,
	\\        SUM(status NOT IN ('complete', 'partial', 'not_recorded', 'unavailable')) AS unfinalized
	\\    FROM measurement_status
	\\)
	\\SELECT
	\\    CASE
	\\        WHEN meta.final_state IS NULL OR status.complete IS NULL OR status.unfinalized > 0 THEN 'not known'
	\\        WHEN meta.final_state = 'complete' AND meta.clean_shutdown = '1'
	\\            AND lost.lost = 0 AND COALESCE(status.partial, 0) = 0 THEN 'complete'
	\\        WHEN lost.lost > 0 THEN 'partial: ' || lost.lost || ' omitted'
	\\        ELSE 'partial: 0 omitted'
	\\    END AS evidence_status,
	\\    CASE
	\\        WHEN meta.final_state IS NULL THEN 'no final_state: the recorder did not finish (hard kill?); committed batches are still readable'
	\\        WHEN status.complete IS NULL THEN 'no measurement status rows'
	\\        WHEN status.unfinalized > 0 THEN status.unfinalized || ' families were never finalized'
	\\        ELSE 'final_state=' || meta.final_state || ', clean_shutdown=' || COALESCE(meta.clean_shutdown, '?')
	\\    END
	\\        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
	\\    meta.final_state,
	\\    meta.clean_shutdown,
	\\    meta.pressure,
	\\    COALESCE(status.complete, 0) AS families_complete,
	\\    COALESCE(status.partial, 0) AS families_partial,
	\\    COALESCE(status.absent, 0) AS families_absent,
	\\    lost.lost AS records_lost,
	\\    lost.families AS families_with_gaps
	\\FROM meta, lost, status;
	\\
	\\-- 2. Every family: what it needs, what it got, and why.
	\\SELECT
	\\    family,
	\\    required_detail,
	\\    CASE
	\\        WHEN status = 'complete' THEN 'complete'
	\\        WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
	\\        ELSE 'not known'
	\\    END AS evidence_status,
	\\    status || CASE WHEN reason <> '' THEN ': ' || reason ELSE '' END
	\\        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
	\\    rows_recorded,
	\\    omitted_events
	\\FROM measurement_status
	\\ORDER BY
	\\    CASE status WHEN 'partial' THEN 0 WHEN 'unfinalized' THEN 1 WHEN 'complete' THEN 3 ELSE 2 END,
	\\    family;
	\\
	\\-- 3. Losses, by family and thread. Empty when nothing was lost.
	\\SELECT
	\\    'partial: ' || SUM(g.lost) || ' omitted' AS evidence_status,
	\\    'records were dropped'
	\\        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
	\\    g.family,
	\\    COALESCE(t.name, '#' || g.thread_id) AS thread,
	\\    SUM(g.lost) AS lost,
	\\    ROUND(MIN(g.first_ns) / 1000000.0, 2) AS first_ms,
	\\    ROUND(MAX(g.last_ns) / 1000000.0, 2) AS last_ms
	\\FROM gaps AS g
	\\LEFT JOIN threads AS t ON t.id = g.thread_id
	\\GROUP BY g.family, g.thread_id
	\\ORDER BY lost DESC;
	\\
	\\-- 4. The recorder's own cost. writer_cpu_ms is the roc-observe thread's
	\\--    CPU time; its share is against the session's length.
	\\WITH
	\\session AS (
	\\    SELECT MAX(end_ns) AS end_ns FROM (
	\\        SELECT MAX(end_ns) AS end_ns FROM ticks
	\\        UNION ALL SELECT MAX(ts_ns) FROM samples
	\\        UNION ALL SELECT MAX(end_ns) FROM spans
	\\    )
	\\)
	\\SELECT
	\\    CASE WHEN h.id IS NULL OR h.writer_failed <> 0 THEN 'not known' ELSE 'complete' END AS evidence_status,
	\\    CASE
	\\        WHEN h.id IS NULL THEN 'no recorder_health row: the session did not stop'
	\\        WHEN h.writer_failed <> 0 THEN 'writer failed: ' || COALESCE(h.writer_error, '?')
	\\        WHEN h.output_limited <> 0 THEN 'output limit reached: detail was shed'
	\\        ELSE 'recorder_health'
	\\    END
	\\        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
	\\    h.transactions,
	\\    h.chunks,
	\\    h.chunk_high_water,
	\\    ROUND(h.output_bytes / 1048576.0, 2) AS output_mib,
	\\    h.rows_written,
	\\    h.omitted_events,
	\\    h.output_limited,
	\\    h.writer_failed,
	\\    ROUND(h.writer_active_ns / 1000000.0, 2) AS writer_active_ms,
	\\    ROUND(h.writer_idle_ns / 1000000.0, 2) AS writer_idle_ms,
	\\    ROUND(h.writer_cpu_ns / 1000000.0, 2) AS writer_cpu_ms,
	\\    ROUND(100.0 * h.writer_cpu_ns / NULLIF(session.end_ns, 0), 2) AS writer_cpu_pct_of_session,
	\\    ROUND(session.end_ns / 1000000.0, 2) AS session_ms
	\\FROM session LEFT JOIN recorder_health AS h ON 1;
	\\
	\\-- 5. Everything the session recorded about itself.
	\\SELECT key, value, 'complete' AS evidence_status,
	\\    'recorded metadata'
	\\        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\FROM metadata ORDER BY key;
	\\

sql_idle_work : Str
sql_idle_work =
	\\-- idle_work.sql: what work happened between updates, which no turn, update or request asked for?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/idle_work.sql
	\\--
	\\-- A row covers a window from the end of one turn or update to the start
	\\-- of the next. A live resize works on every frame, so large counts there
	\\-- are normal. In a window at rest they show a control that never settles.
	\\-- analysis-wake counts how often the worker that measures audio woke. It is
	\\-- zero while playback is paused. text-draw counts the characters given to
	\\-- AppKit to draw long labels, whenever it drew them. It follows what a window
	\\-- shows, and never the length of a text. file-open counts the files opened
	\\-- for a choice or a drop, and pasteboard-read those that a paste or a drop
	\\-- asked the pasteboard for. wake-without-turn counts the times a timer or a
	\\-- callback of the host ran and changed nothing. window-close has a row for
	\\-- each window that closed, at the time of the close. picture-decode counts the
	\\-- pictures of assets that began to be decoded, and
	\\-- mark-draw the marks of drawing surfaces that were drawn on the main thread.
	\\-- Only macOS captures record this table.
	\\
	\\-- The 20 largest counts, with the turn that ended each one.
	\\WITH evidence AS (
	\\    SELECT CASE WHEN status = 'complete' THEN 'complete'
	\\                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
	\\                ELSE 'not known' END AS evidence_status,
	\\           CASE WHEN status = 'partial' THEN reason
	\\                WHEN status = 'complete' THEN 'every count is recorded'
	\\                ELSE COALESCE(reason, 'No idle work status in this capture.') END AS evidence_reason
	\\    FROM (SELECT 1) AS session
	\\    LEFT JOIN measurement_status ON family = 'idle_work'
	\\),
	\\report AS (
	\\    SELECT
	\\        i.id,
	\\        i.window_id,
	\\        ROUND(i.end_ns / 1000000.0, 2) AS end_ms,
	\\        i.op,
	\\        i.count,
	\\        (SELECT t.id FROM turns AS t WHERE t.start_ns >= i.end_ns ORDER BY t.start_ns, t.id LIMIT 1) AS next_turn_id
	\\    FROM idle_work AS i
	\\    ORDER BY i.count DESC, i.id
	\\    LIMIT 20
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.count DESC, r.id;
	\\

sql_input_latency : Str
sql_input_latency =
	\\-- Input delivered to the host, with time to each recorded milestone.
	\\-- The queue uses the event's uptime timestamp at millisecond precision.
	\\-- Turn, sync and pass times start at the host's receipt of the event.
	\\
	\\WITH
	\\event_type (msg, name) AS (
	\\    VALUES (1, 'leftMouseDown'), (2, 'leftMouseUp'), (3, 'rightMouseDown'), (4, 'rightMouseUp'),
	\\           (5, 'mouseMoved'), (6, 'leftMouseDragged'), (7, 'rightMouseDragged'),
	\\           (8, 'mouseEntered'), (9, 'mouseExited'), (10, 'keyDown'), (11, 'keyUp'),
	\\           (12, 'flagsChanged'), (22, 'scrollWheel'), (25, 'otherMouseDown'),
	\\           (26, 'otherMouseUp'), (27, 'otherMouseDragged'),
	\\           (256, 'WM_KEYDOWN'), (257, 'WM_KEYUP'), (258, 'WM_CHAR'),
	\\           (260, 'WM_SYSKEYDOWN'), (261, 'WM_SYSKEYUP'),
	\\           (512, 'WM_MOUSEMOVE'), (513, 'WM_LBUTTONDOWN'), (514, 'WM_LBUTTONUP'),
	\\           (515, 'WM_LBUTTONDBLCLK'), (516, 'WM_RBUTTONDOWN'), (517, 'WM_RBUTTONUP'),
	\\           (522, 'WM_MOUSEWHEEL'), (526, 'WM_MOUSEHWHEEL')
	\\),
	\\evidence AS (
	\\    SELECT
	\\        COALESCE(m.status, 'not known') AS evidence_status,
	\\        COALESCE(NULLIF(m.reason, ''), 'No input measurement status.')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                THEN ' Lossless recording includes producer waits.' ELSE '' END AS evidence_reason
	\\    FROM (SELECT 1)
	\\    LEFT JOIN measurement_status AS m ON m.family = 'input'
	\\)
	\\SELECT e.evidence_status, e.evidence_reason,
	\\       i.id, i.window_id, COALESCE(t.name, CAST(i.msg AS TEXT)) AS event_type,
	\\       ROUND(i.received_ns / 1000000.0, 2) AS received_ms,
	\\       ROUND(((SELECT CAST(value AS INTEGER) FROM metadata WHERE key = 'clock_origin_ns')
	\\              + i.received_ns - i.os_time_ms * 1000000) / 1000000.0, 2) AS queue_ms,
	\\       i.turn_id, ROUND((i.turn_end_ns - i.received_ns) / 1000000.0, 2) AS turn_ms,
	\\       i.sync_id, ROUND((i.sync_end_ns - i.received_ns) / 1000000.0, 2) AS sync_ms,
	\\       ROUND((i.painted_ns - i.received_ns) / 1000000.0, 2) AS painted_ms
	\\FROM evidence AS e
	\\LEFT JOIN input AS i ON 1
	\\LEFT JOIN event_type AS t ON t.msg = i.msg
	\\ORDER BY i.received_ns, i.id;
	\\

sql_launch : Str
sql_launch =
	\\-- launch.sql: what did the app's start spend its time on, until its first
	\\-- window was drawn?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/launch.sql
	\\--
	\\-- part      a phase of the start, a part of the first turn or the first view
	\\--           of a kind. The phases follow each other without a gap.
	\\-- within    the part that this one belongs to. A first view is made while
	\\--           commands are applied, and its row has its attributes too.
	\\-- start_ms  Zero is when the recording began, so what came before is negative.
	\\--
	\\-- A first view costs more than the next of its kind, because the host then
	\\-- prepares what they all share. The rest of 'applying commands' is what no
	\\-- row below it names.
	\\
	\\WITH
	\\wanted (family) AS (VALUES ('spans'), ('turns'), ('syncs')),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\mount AS (
	\\    SELECT * FROM turns WHERE kind = 'mount' ORDER BY start_ns, id LIMIT 1
	\\),
	\\laid_out AS (
	\\    SELECT MIN(s.start_ns) AS start_ns, SUM(s.layout_ns) AS layout, SUM(s.arrange_ns) AS arrange
	\\    FROM syncs AS s JOIN mount AS t ON s.tick_id = t.tick_id AND s.start_ns >= t.start_ns AND s.end_ns <= t.end_ns
	\\),
	\\parts (part, within, start_ns, ns, level) AS (
	\\    SELECT substr(span, 8), NULL, start_ns, end_ns - start_ns, 0 FROM spans WHERE span GLOB 'launch-*'
	\\    UNION ALL SELECT 'engine and Roc', 'mount', start_ns, engine_ns, 1 FROM mount
	\\    UNION ALL SELECT 'applying commands', 'mount', start_ns + engine_ns, apply_ns, 1 FROM mount
	\\    UNION ALL SELECT 'layout', 'mount', start_ns, layout, 1 FROM laid_out WHERE start_ns IS NOT NULL
	\\    UNION ALL SELECT 'arranging views', 'mount', start_ns, arrange, 2 FROM laid_out WHERE start_ns IS NOT NULL
	\\    UNION ALL SELECT 'first ' || substr(span, 7), 'applying commands', start_ns, end_ns - start_ns, 2 FROM spans WHERE span GLOB 'first-*'
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, p.part, p.within,
	\\    ROUND(p.start_ns / 1000000.0, 2) AS start_ms, ROUND(p.ns / 1000000.0, 2) AS ms
	\\FROM evidence AS e
	\\LEFT JOIN parts AS p ON EXISTS (SELECT 1 FROM spans WHERE span GLOB 'launch-*')
	\\ORDER BY p.start_ns, p.level, p.part;
	\\

sql_logs : Str
sql_logs =
	\\-- logs.sql: what did the app and the host say, and in what order?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/logs.sql
	\\--
	\\-- dbg, expect_failed and crashed are the app's. A notice is the host's: input that
	\\-- it ignored, a reload, what a drag of a window's edge asked for and got, and each
	\\-- side pane that came or went, with the cause.
	\\WITH evidence AS (
	\\    SELECT CASE WHEN status = 'complete' THEN 'complete'
	\\                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
	\\                ELSE 'not known' END AS evidence_status,
	\\           CASE WHEN status = 'complete' THEN 'every message is recorded'
	\\                ELSE COALESCE(reason, 'No logs status in this capture.') END AS evidence_reason
	\\    FROM (SELECT 1) AS session
	\\    LEFT JOIN measurement_status ON family = 'logs'
	\\),
	\\report AS (
	\\    SELECT id, at_ns, ROUND(at_ns / 1000000.0, 2) AS at_ms, NULLIF(turn_id, 0) AS turn_id, kind, message
	\\    FROM logs
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.id, r.at_ms, r.turn_id, r.kind, r.message
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.at_ns, r.id;
	\\

sql_mounts : Str
sql_mounts =
	\\-- mounts.sql: what does it cost Roc to make each view?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/mounts.sql
	\\--
	\\-- Each row is a turn whose window updates made views: the first mount of a
	\\-- page, or a later turn that showed more of it. An update belongs to the
	\\-- last turn of its tick that began before it, if it ended within that turn.
	\\-- The rates divide the turn's allocations by the views it made and the views
	\\-- it removed, because Roc works for both, and by its bytes of commands.
	\\--
	\\-- An update that belongs to no turn is still a row, one for each tick, with
	\\-- no allocations. Its owner says why:
	\\--
	\\--   turn          the turn's own updates
	\\--   no turn       views were made in a tick that ran no turn
	\\--   not divided   the tick ran turns, and an update came outside them, so
	\\--                 nothing says which of them it served
	\\--
	\\-- A rate includes what the turn costs with no views at all, so it is high for
	\\-- a turn with few of them. One capture cannot separate the two. Record the
	\\-- page at two sizes: the extra bytes divided by the extra views are what one
	\\-- more view costs, and the rest is fixed.
	\\
	\\WITH
	\\wanted (family) AS (VALUES ('turns'), ('syncs'), ('sync_work')),
	\\allocation AS (
	\\    SELECT EXISTS (
	\\        SELECT 1 FROM measurement_status
	\\        WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\    ) AS measured
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(
	\\                CASE WHEN w.family = 'sync_work' AND (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\                     THEN 0 ELSE m.omitted_events END
	\\            ) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN NOT (SELECT measured FROM allocation)
	\\                THEN '; allocation totals were not recorded' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\updates (id, tick_id, start_ns, end_ns, is_mount, made, removed) AS (
	\\    SELECT
	\\        s.id, s.tick_id, s.start_ns, s.end_ns, s.is_mount,
	\\        COALESCE(SUM(CASE w.op WHEN 'view-create' THEN w.count END), 0),
	\\        COALESCE(SUM(CASE w.op WHEN 'view-remove' THEN w.count END), 0)
	\\    FROM syncs AS s
	\\    JOIN sync_work AS w ON w.sync_id = s.id AND w.op IN ('view-create', 'view-remove')
	\\    GROUP BY s.id
	\\),
	\\-- One pass in time order finds the turn before each update, even in a tick of
	\\-- many thousands. An update sorts after a turn that begins with it.
	\\timeline AS (
	\\    SELECT tick_id, start_ns, 0 AS is_update, id, id AS turn_id, end_ns FROM turns
	\\    WHERE tick_id IN (SELECT tick_id FROM updates)
	\\    UNION ALL
	\\    SELECT tick_id, start_ns, 1, id, NULL, end_ns FROM updates
	\\),
	\\grouped AS (
	\\    SELECT *, SUM(is_update = 0) OVER (PARTITION BY tick_id ORDER BY start_ns, is_update, id) AS place FROM timeline
	\\),
	\\before AS (
	\\    SELECT is_update, id,
	\\        MAX(turn_id) OVER (PARTITION BY tick_id, place) AS turn_id,
	\\        MAX(CASE is_update WHEN 0 THEN end_ns END) OVER (PARTITION BY tick_id, place) AS until
	\\    FROM grouped
	\\),
	\\made AS (
	\\    SELECT
	\\        u.tick_id,
	\\        CASE WHEN u.end_ns <= b.until THEN b.turn_id END AS turn_id,
	\\        MAX(u.is_mount) AS is_mount,
	\\        SUM(u.made) AS views_made,
	\\        SUM(u.removed) AS views_removed
	\\    FROM updates AS u
	\\    JOIN before AS b ON b.is_update = 1 AND b.id = u.id
	\\    GROUP BY u.tick_id, CASE WHEN u.end_ns <= b.until THEN b.turn_id END
	\\    HAVING views_made > 0
	\\),
	\\report AS (
	\\    SELECT
	\\        m.tick_id,
	\\        m.turn_id,
	\\        CASE
	\\            WHEN m.turn_id IS NOT NULL THEN 'turn'
	\\            WHEN EXISTS (SELECT 1 FROM turns AS o WHERE o.tick_id = m.tick_id) THEN 'not divided'
	\\            ELSE 'no turn'
	\\        END AS owner,
	\\        t.kind,
	\\        m.is_mount,
	\\        m.views_made,
	\\        m.views_removed,
	\\        t.command_bytes,
	\\        CASE WHEN a.measured THEN t.alloc_calls END AS alloc_calls,
	\\        CASE WHEN a.measured THEN t.alloc_bytes END AS alloc_bytes,
	\\        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_calls / (m.views_made + m.views_removed), 1) END AS allocs_per_view,
	\\        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_bytes / (m.views_made + m.views_removed), 0) END AS bytes_per_view,
	\\        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_bytes / NULLIF(t.command_bytes, 0), 1) END AS bytes_per_command_byte
	\\    FROM made AS m
	\\    LEFT JOIN turns AS t ON t.id = m.turn_id
	\\    CROSS JOIN allocation AS a
	\\    ORDER BY m.views_made DESC, m.tick_id, m.turn_id
	\\    LIMIT 40
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.views_made DESC, r.tick_id, r.turn_id;
	\\

sql_native : Str
sql_native =
	\\-- native.sql: which Win32 calls did each sync make, on which windows, and
	\\-- which window messages took the UI thread's time?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/native.sql
	\\--
	\\-- Needs --host-observe-detail=full. native_calls holds every counted
	\\-- native call (work::touch), named by its work::Op, with the window it
	\\-- touched and the sync it ran in (0 outside a sync). messages holds every
	\\-- dispatched window message.
	\\
	\\-- 1. Calls by counter.
	\\WITH
	\\wanted (family) AS (SELECT 'native_calls'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        op,
	\\        COUNT(*) AS calls,
	\\        COUNT(DISTINCT hwnd) AS windows,
	\\        COUNT(DISTINCT sync_id) AS syncs,
	\\        SUM(sync_id = 0) AS outside_syncs
	\\    FROM native_calls
	\\    GROUP BY op
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.calls DESC;
	\\
	\\-- 2. The 20 syncs with the most native calls, their busiest counter and
	\\--    how many windows they touched.
	\\WITH
	\\wanted (family) AS (SELECT 'native_calls' UNION ALL SELECT 'syncs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\per_op AS (
	\\    SELECT sync_id, op, COUNT(*) AS calls FROM native_calls WHERE sync_id <> 0 GROUP BY sync_id, op
	\\),
	\\top_op AS (
	\\    SELECT sync_id, op, calls FROM (
	\\        SELECT sync_id, op, calls, ROW_NUMBER() OVER (PARTITION BY sync_id ORDER BY calls DESC, op) AS rn FROM per_op
	\\    ) WHERE rn = 1
	\\),
	\\per_sync AS (
	\\    SELECT sync_id, COUNT(*) AS calls, COUNT(DISTINCT hwnd) AS windows
	\\    FROM native_calls
	\\    WHERE sync_id <> 0
	\\    GROUP BY sync_id
	\\    ORDER BY calls DESC
	\\    LIMIT 20
	\\),
	\\report AS (
	\\    SELECT
	\\        p.sync_id,
	\\        p.calls,
	\\        p.windows,
	\\        s.changed,
	\\        ROUND(1.0 * p.calls / NULLIF(s.changed, 0), 2) AS calls_per_changed_node,
	\\        t.op || '=' || t.calls AS top_counter,
	\\        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS sync_ms,
	\\        s.changed_paths
	\\    FROM per_sync AS p
	\\    LEFT JOIN syncs AS s ON s.id = p.sync_id
	\\    LEFT JOIN top_op AS t ON t.sync_id = p.sync_id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.calls DESC;
	\\
	\\-- 3. The 20 most-touched windows. hwnd is the window handle, the same
	\\--    value Spy++ shows; the capture has no class names.
	\\WITH
	\\wanted (family) AS (SELECT 'native_calls'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\per_op AS (
	\\    SELECT hwnd, op, COUNT(*) AS calls FROM native_calls GROUP BY hwnd, op
	\\),
	\\report AS (
	\\    SELECT
	\\        printf('0x%X', hwnd) AS hwnd,
	\\        SUM(calls) AS calls,
	\\        COUNT(*) AS counters,
	\\        group_concat(op || '=' || calls, ' ') AS by_counter
	\\    FROM (SELECT * FROM per_op ORDER BY hwnd, calls DESC)
	\\    GROUP BY hwnd
	\\    ORDER BY SUM(calls) DESC
	\\    LIMIT 20
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.calls DESC;
	\\
	\\-- 4. Window messages by id: how often and how long they took.
	\\WITH
	\\wanted (family) AS (SELECT 'messages'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        printf('0x%04X', msg) AS msg,
	\\        COUNT(*) AS messages,
	\\        COUNT(DISTINCT hwnd) AS windows,
	\\        ROUND(SUM(end_ns - start_ns) / 1000000.0, 2) AS total_ms,
	\\        ROUND(MAX(end_ns - start_ns) / 1000000.0, 2) AS max_ms
	\\    FROM messages
	\\    GROUP BY msg
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.total_ms DESC
	\\LIMIT 30;
	\\

sql_resources : Str
sql_resources =
	\\-- Memory and queue depth over the session, in sample order.
	\\-- sqlite3 -readonly -header -column capture.db < observatory/queries/resources.sql
	\\
	\\WITH evidence AS (
	\\    SELECT CASE WHEN status = 'complete' THEN 'complete'
	\\                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
	\\                ELSE 'not known' END AS evidence_status,
	\\           CASE WHEN status = 'partial' THEN reason
	\\                WHEN status = 'complete' THEN 'every sample is recorded'
	\\                ELSE COALESCE(reason, 'No sample status in this capture.') END AS evidence_reason
	\\    FROM (SELECT 1) AS session
	\\    LEFT JOIN measurement_status ON family = 'samples'
	\\),
	\\trend AS (
	\\    SELECT id,
	\\           ROUND(ts_ns / 1000000.0, 2) AS at_ms,
	\\           gdi_handles,
	\\           user_handles,
	\\           working_set AS resident_bytes,
	\\           private_bytes AS footprint_bytes,
	\\           roc_live_bytes, roc_peak_bytes, recorder_bytes,
	\\           MAX(0, private_bytes - roc_live_bytes - recorder_bytes) AS other_bytes_estimate,
	\\           recorder_backlog_bytes, effects_queued, workers_running, threads_live, threads_os,
	\\           wakeups - LAG(wakeups, 1, wakeups) OVER (ORDER BY id) AS wakeups,
	\\           fds_open,
	\\           (SELECT GROUP_CONCAT(kind || ' ' || open, ', ') FROM handle_samples WHERE sample_id = samples.id) AS handles_open
	\\    FROM samples
	\\)
	\\SELECT evidence_status, evidence_reason, trend.*
	\\FROM evidence
	\\LEFT JOIN trend ON 1
	\\ORDER BY trend.at_ms, trend.id;
	\\

sql_rises : Str
sql_rises =
	\\-- rises.sql: which turns do more work, or take longer, than they did before?
	\\--
	\\--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" -cmd "ATTACH 'after.db' AS other" before.db < observatory/queries/rises.sql
	\\--
	\\-- Compares two recordings of the same steps, turn by turn: the third event
	\\-- of one with the third event of the other. Answers arrive in any order, so
	\\-- an answer is compared with the one to the same request: the same effect,
	\\-- asked for by the same turn.
	\\-- `compare` runs it after compare.sql. Record both with the same build
	\\-- profile.
	\\--
	\\-- verdict   fails           find the cause, or accept a rise you intended
	\\--           known           a turn that was as slow before. It still needs
	\\--                           a fix. findings.sql judges a freeze.
	\\--           look            worth a look, but nothing fails
	\\--           not comparable  the recordings do not have the same turns, so
	\\--                           no other row is given. what names the reason.
	\\-- change    more work     a count rose by over a tenth, and by enough to
	\\--                         matter: 10 allocations, 1,024 allocated bytes, 64
	\\--                         command bytes or one native operation. Repeated
	\\--                         runs of the same code agree on counts, so look at
	\\--                         the change you made.
	\\--           new miss      time was within its target (see findings.sql) and
	\\--                         is now at least twice it.
	\\--           slower        time was over its target and has more than doubled.
	\\--           still slow    at least twice its target before and after, not
	\\--                         a freeze, and at most a quarter longer now.
	\\--           other order   answers arrived in another order. The work of one
	\\--                         can depend on which came before it, so an answer
	\\--                         fails only when it more than doubles, and the
	\\--                         answers put in order of size do so at its size too.
	\\--                         Work that every answer gained raises the one in the
	\\--                         middle, which fails for a tenth. What an answer
	\\--                         copies depends on those before it, so allocated
	\\--                         bytes fail only when every answer rose, or when
	\\--                         their sum more than doubled.
	\\--           other counters
	\\--                         an update has a counter that the other recording
	\\--                         does not have, so it is not compared.
	\\--           other jobs    a worker task ran another number of jobs, or
	\\--                         prepared its state another number of times, so
	\\--                         that work is not compared.
	\\-- place     a turn as in findings.sql, or the jobs of one worker task. An
	\\--           answer that came at another place before says so. A job's
	\\--           preparation is counted apart from its call, and only jobs that
	\\--           ended well are counted.
	\\-- before and after are counts, or milliseconds for a time.
	\\--
	\\-- Two recordings of one build with different amounts of data show how its
	\\-- work grows: a count that rises with the data is listed here.
	\\
	\\-- Each part that is used more than once is a table. SQLite plans a CTE again
	\\-- at every use, and those of the parts inside it each time. The savepoint
	\\-- drops the tables at the end, and one state of the capture answers for all.
	\\SAVEPOINT report;
	\\
	\\CREATE TEMP TABLE side_caps (side, is_macos, has_main_thread);
	\\INSERT INTO side_caps
	\\SELECT 'a',
	\\    COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') = 'macos',
	\\    EXISTS (SELECT 1 FROM main.measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial'))
	\\UNION ALL
	\\SELECT 'b',
	\\    COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') = 'macos',
	\\    EXISTS (SELECT 1 FROM other.measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial'));
	\\
	\\CREATE TEMP TABLE wanted (family, always_required);
	\\INSERT INTO wanted
	\\VALUES ('ticks', 1), ('turns', 1), ('syncs', 1), ('sync_work', 1), ('alloc_totals', 1), ('effects', 1), ('worker_jobs', 1), ('main_thread', 0);
	\\
	\\CREATE TEMP TABLE turned (side, id, kind, place, total, engine, rest, allocs, alloc_bytes, bytes, tick_id, start_ns, end_ns, effect_id, worked);
	\\INSERT INTO turned
	\\SELECT 'a', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
	\\         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) + COALESCE(s.waited, 0))
	\\         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END,
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
	\\         THEN MIN(t.engine_ns, t.engine_cpu_ns + COALESCE(s.engine_waited, 0))
	\\         ELSE t.engine_ns END,
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a') AND k.id IS NOT NULL
	\\         THEN CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
	\\             WHEN 1 THEN MAX(k.cpu_ns - k.suspended_cpu_ns - MAX(t.cpu_ns) OVER (PARTITION BY t.tick_id), 0) END
	\\         ELSE NULL END,
	\\    t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
	\\    CAST(CASE t.kind WHEN 'effect-answer' THEN t.effect_id END AS INTEGER),
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
	\\         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0))
	\\         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END
	\\FROM main.turns AS t LEFT JOIN main.ticks AS k ON k.id = t.tick_id
	\\LEFT JOIN (SELECT turn_id, SUM(waiting_ns + own_threads_ns) AS waited, SUM(engine_waiting_ns + engine_own_threads_ns) AS engine_waited FROM main.main_thread GROUP BY turn_id) AS s ON s.turn_id = t.id
	\\UNION ALL
	\\SELECT 'b', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
	\\         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) + COALESCE(s.waited, 0))
	\\         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END,
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
	\\         THEN MIN(t.engine_ns, t.engine_cpu_ns + COALESCE(s.engine_waited, 0))
	\\         ELSE t.engine_ns END,
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b') AND k.id IS NOT NULL
	\\         THEN CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
	\\             WHEN 1 THEN MAX(k.cpu_ns - k.suspended_cpu_ns - MAX(t.cpu_ns) OVER (PARTITION BY t.tick_id), 0) END
	\\         ELSE NULL END,
	\\    t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
	\\    CAST(CASE t.kind WHEN 'effect-answer' THEN t.effect_id END AS INTEGER),
	\\    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
	\\         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0))
	\\         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END
	\\FROM other.turns AS t LEFT JOIN other.ticks AS k ON k.id = t.tick_id
	\\LEFT JOIN (SELECT turn_id, SUM(waiting_ns + own_threads_ns) AS waited, SUM(engine_waiting_ns + engine_own_threads_ns) AS engine_waited FROM other.main_thread GROUP BY turn_id) AS s ON s.turn_id = t.id;
	\\
	\\CREATE TEMP TABLE updates (side, place, sync_id, changed, opens);
	\\INSERT INTO updates
	\\WITH
	\\-- An update belongs to the last turn of its tick that started before it.
	\\-- One pass in time order finds that turn even in a tick of many thousands.
	\\timeline (side, tick_id, start_ns, end_ns, is_sync, id, place, turn_end, opens, changed) AS (
	\\    SELECT side, tick_id, start_ns, end_ns, 0, id, place, end_ns, 0, 0 FROM turned
	\\    UNION ALL
	\\    SELECT 'a', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM main.syncs WHERE tick_id IS NOT NULL
	\\    UNION ALL
	\\    SELECT 'b', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM other.syncs WHERE tick_id IS NOT NULL
	\\),
	\\grouped AS (
	\\    SELECT *, SUM(is_sync = 0) OVER (PARTITION BY side, tick_id ORDER BY start_ns, is_sync, id) AS turn FROM timeline
	\\),
	\\owned AS (
	\\    SELECT *, MAX(place) OVER (PARTITION BY side, tick_id, turn) AS turn_place,
	\\        MAX(turn_end) OVER (PARTITION BY side, tick_id, turn) AS until
	\\    FROM grouped
	\\)
	\\SELECT side, turn_place, id, changed, opens FROM owned WHERE is_sync = 1 AND turn_place IS NOT NULL AND end_ns <= until;
	\\
	\\CREATE TEMP TABLE unlike (reason);
	\\INSERT INTO unlike
	\\WITH
	\\kinds AS (
	\\    SELECT kind, SUM(side = 'a') AS a, SUM(side = 'b') AS b FROM turned GROUP BY kind
	\\)
	\\SELECT kind || ' turns: ' || a || ' before, ' || b || ' after' FROM kinds WHERE a <> b;
	\\
	\\CREATE TEMP TABLE answers (side, asked, link, id);
	\\INSERT INTO answers
	\\WITH
	\\-- A turn asks for its effects in the same order in both recordings, so an
	\\-- answer is known by the turn that asked, the kind of effect, its number
	\\-- among them and, for a stream, the number of the answer.
	\\requests (side, turn_id, link, effect_id, from_ns, until_ns) AS MATERIALIZED (
	\\    SELECT 'a', turn_id, kind || '.' || ROW_NUMBER() OVER (PARTITION BY turn_id, kind ORDER BY ts_ns, id), effect_id, ts_ns,
	\\        LEAD(ts_ns, 1, 9223372036854775807) OVER (PARTITION BY effect_id ORDER BY ts_ns, id)
	\\    FROM main.effects WHERE event = 'requested'
	\\    UNION ALL
	\\    SELECT 'b', turn_id, kind || '.' || ROW_NUMBER() OVER (PARTITION BY turn_id, kind ORDER BY ts_ns, id), effect_id, ts_ns,
	\\        LEAD(ts_ns, 1, 9223372036854775807) OVER (PARTITION BY effect_id ORDER BY ts_ns, id)
	\\    FROM other.effects WHERE event = 'requested'
	\\)
	\\SELECT t.side, r.turn_id, r.link || '.' || ROW_NUMBER() OVER (PARTITION BY t.side, r.effect_id, r.from_ns ORDER BY t.start_ns, t.id), t.id
	\\FROM turned AS t JOIN requests AS r
	\\    ON r.side = t.side AND r.effect_id = t.effect_id AND t.start_ns >= r.from_ns AND t.start_ns < r.until_ns;
	\\
	\\CREATE TEMP TABLE matched (a_id, b_id);
	\\INSERT INTO matched
	\\WITH RECURSIVE found (a_id, b_id) AS (
	\\    SELECT a.id, b.id FROM turned AS a JOIN turned AS b ON b.place = a.place
	\\    WHERE a.side = 'a' AND b.side = 'b' AND a.effect_id IS NULL
	\\    UNION ALL
	\\    SELECT a.id, b.id FROM found AS m
	\\    JOIN answers AS a ON a.side = 'a' AND a.asked = m.a_id
	\\    JOIN answers AS b ON b.side = 'b' AND b.asked = m.b_id AND b.link = a.link
	\\)
	\\SELECT * FROM found;
	\\
	\\-- An answer without a partner is compared by its place, and counts as one
	\\-- that arrived in another order.
	\\CREATE TEMP TABLE partners (a_id, b_id, answer);
	\\INSERT INTO partners
	\\SELECT m.a_id, m.b_id, a.effect_id IS NOT NULL FROM matched AS m JOIN turned AS a ON a.side = 'a' AND a.id = m.a_id
	\\UNION ALL
	\\SELECT a.id, b.id, 1 FROM (
	\\    SELECT id, ROW_NUMBER() OVER (ORDER BY start_ns, id) AS nth FROM turned WHERE side = 'a' AND effect_id IS NOT NULL AND id NOT IN (SELECT a_id FROM matched)
	\\) AS a JOIN (
	\\    SELECT id, ROW_NUMBER() OVER (ORDER BY start_ns, id) AS nth FROM turned WHERE side = 'b' AND effect_id IS NOT NULL AND id NOT IN (SELECT b_id FROM matched)
	\\) AS b USING (nth);
	\\
	\\CREATE TEMP TABLE arrivals (differ);
	\\INSERT INTO arrivals
	\\SELECT EXISTS (SELECT 1 FROM (
	\\    SELECT ROW_NUMBER() OVER (ORDER BY a_id) AS a, ROW_NUMBER() OVER (ORDER BY b_id) AS b FROM partners WHERE answer
	\\) WHERE a <> b) OR EXISTS (SELECT 1 FROM turned WHERE side = 'a' AND effect_id IS NOT NULL AND id NOT IN (SELECT a_id FROM matched));
	\\
	\\-- The measured turns: b_place names one, and says where it was before.
	\\CREATE TEMP TABLE named AS
	\\SELECT p.a_id, p.b_id, p.answer, a.place AS a_place, b.place AS b_place, a.kind,
	\\    CASE WHEN a.place = b.place THEN b.place ELSE b.place || ' (before, ' || a.place || ')' END AS shown,
	\\    a.total AS a_total, b.total AS b_total, a.engine AS a_engine, b.engine AS b_engine, a.rest AS a_rest, b.rest AS b_rest,
	\\    a.worked AS a_worked, b.worked AS b_worked
	\\FROM partners AS p JOIN turned AS a ON a.side = 'a' AND a.id = p.a_id JOIN turned AS b ON b.side = 'b' AND b.id = p.b_id;
	\\
	\\-- The counters that both recordings have. A recording names its counters in
	\\-- metadata, so one it names and has no row for is zero.
	\\CREATE TEMP TABLE gaps (op, gap);
	\\INSERT INTO gaps
	\\SELECT o.op, 'not recorded ' || l.side
	\\FROM (SELECT op FROM main.sync_work UNION SELECT op FROM other.sync_work) AS o
	\\CROSS JOIN (
	\\    SELECT 'before' AS side, (SELECT value FROM main.metadata WHERE key = 'work_counters') AS names
	\\    UNION ALL SELECT 'after', (SELECT value FROM other.metadata WHERE key = 'work_counters')
	\\) AS l
	\\WHERE COALESCE(instr(',' || l.names || ',', ',' || o.op || ','), 0) = 0;
	\\
	\\CREATE TEMP TABLE operations (side, place, what, value, floor);
	\\INSERT INTO operations
	\\SELECT side, place, 'allocations', allocs, 10 FROM turned
	\\UNION ALL SELECT side, place, 'allocated-bytes', alloc_bytes, 1024 FROM turned
	\\UNION ALL SELECT side, place, 'command-bytes', bytes, 64 FROM turned
	\\UNION ALL SELECT side, place, 'changed nodes', changed, 1 FROM updates
	\\UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN main.sync_work AS w ON w.sync_id = u.sync_id
	\\    WHERE u.side = 'a' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps)
	\\UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN other.sync_work AS w ON w.sync_id = u.sync_id
	\\    WHERE u.side = 'b' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps);
	\\
	\\CREATE TEMP TABLE operated AS
	\\SELECT side, place, what, floor, SUM(value) AS value FROM operations GROUP BY side, place, what, floor;
	\\
	\\CREATE TEMP TABLE counts (b_id, answer, shown, what, floor, a, b);
	\\INSERT INTO counts
	\\WITH
	\\whats AS MATERIALIZED (SELECT DISTINCT what, floor FROM operations)
	\\SELECT n.b_id, n.answer, n.shown, w.what, w.floor, COALESCE(a.value, 0), COALESCE(b.value, 0)
	\\FROM named AS n JOIN whats AS w
	\\LEFT JOIN operated AS a ON a.side = 'a' AND a.place = n.a_place AND a.what = w.what
	\\LEFT JOIN operated AS b ON b.side = 'b' AND b.place = n.b_place AND b.what = w.what
	\\WHERE a.value IS NOT NULL OR b.value IS NOT NULL OR n.answer;
	\\
	\\-- Each answer's count beside the one of the same rank before.
	\\CREATE TEMP TABLE ranked (b_id, what, was);
	\\INSERT INTO ranked
	\\SELECT b.b_id, b.what, a.a
	\\FROM (SELECT b_id, what, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, b_id) AS nth FROM counts WHERE answer) AS b
	\\JOIN (SELECT what, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, b_id) AS nth FROM counts WHERE answer) AS a USING (what, nth);
	\\
	\\-- Jobs run beside each other, so those of one task are counted together.
	\\CREATE TEMP TABLE jobs (task, what, floor, a_jobs, b_jobs, a, b);
	\\INSERT INTO jobs
	\\SELECT task, what, CASE WHEN what LIKE '%bytes' THEN 1024 ELSE 10 END, SUM(side = 'a' AND ran), SUM(side = 'b' AND ran), SUM(CASE side WHEN 'a' THEN calls ELSE 0 END), SUM(CASE side WHEN 'b' THEN calls ELSE 0 END)
	\\FROM (
	\\    SELECT 'a' AS side, task, 'allocations' AS what, 1 AS ran, alloc_calls AS calls FROM main.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'b', task, 'allocations', 1, alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'a', task, 'allocated-bytes', 1, alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'b', task, 'allocated-bytes', 1, alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'a', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM main.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'b', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'a', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
	\\    UNION ALL SELECT 'b', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
	\\) GROUP BY task, what;
	\\
	\\CREATE TEMP TABLE openings AS
	\\SELECT DISTINCT place FROM updates WHERE side = 'b' AND opens;
	\\
	\\-- Only the wait of a turn that closes a window has the longer time, as in
	\\-- findings.sql.
	\\CREATE TEMP TABLE closings AS
	\\SELECT DISTINCT t.place FROM other.idle_work AS w JOIN turned AS t ON t.side = 'b' AND w.end_ns >= t.start_ns AND w.end_ns <= t.end_ns
	\\WHERE w.op = 'window-close' AND t.place NOT IN openings;
	\\
	\\-- The rest of a tick is what its longest turn leaves.
	\\CREATE TEMP TABLE timed (place, turn_id, answer, what, a, b);
	\\INSERT INTO timed
	\\SELECT shown, b_id, answer, CASE WHEN opens THEN 'mount or window' ELSE 'whole turn' END, a_total, b_total
	\\FROM (SELECT *, kind = 'mount' OR b_place IN openings OR b_place IN closings AS opens FROM named)
	\\UNION ALL
	\\SELECT shown, b_id, answer, 'whole turn', a_worked, b_worked FROM named WHERE kind <> 'mount' AND b_place IN closings
	\\UNION ALL
	\\SELECT shown, b_id, answer, 'engine and Roc', a_engine, b_engine FROM named WHERE kind <> 'mount' AND b_place NOT IN openings
	\\UNION ALL
	\\SELECT shown, b_id, answer, 'main thread', a_rest, b_rest FROM named WHERE a_rest IS NOT NULL AND b_rest IS NOT NULL;
	\\
	\\CREATE TEMP TABLE times (place, turn_id, what, a, b, target, freeze, was);
	\\INSERT INTO times
	\\SELECT t.place, t.turn_id, t.what, t.a, t.b, g.target_ns, g.freeze_ns,
	\\    CASE WHEN t.answer AND (SELECT differ FROM arrivals) THEN MAX(t.a, COALESCE(r.a, t.a)) ELSE t.a END
	\\FROM timed AS t JOIN targets AS g ON g.measure = t.what LEFT JOIN (
	\\    SELECT b.turn_id, b.what, a.a
	\\    FROM (SELECT turn_id, what, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, turn_id) AS nth FROM timed WHERE answer) AS b
	\\    JOIN (SELECT what, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, turn_id) AS nth FROM timed WHERE answer) AS a USING (what, nth)
	\\) AS r ON r.turn_id = t.turn_id AND r.what = t.what;
	\\
	\\WITH
	\\statuses AS (
	\\    SELECT w.family, w.always_required OR (SELECT is_macos FROM side_caps WHERE side = 'a') AS required, m.status, m.omitted_events, 'before' AS side
	\\    FROM wanted AS w LEFT JOIN main.measurement_status AS m USING (family)
	\\    UNION ALL
	\\    SELECT w.family, w.always_required OR (SELECT is_macos FROM side_caps WHERE side = 'b') AS required, m.status, m.omitted_events, 'after'
	\\    FROM wanted AS w LEFT JOIN other.measurement_status AS m USING (family)
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(CASE WHEN required THEN (status IS NULL OR status NOT IN ('complete', 'partial')) ELSE status IN ('unfinalized') END) > 0 THEN 'not known'
	\\            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        COALESCE(group_concat(CASE WHEN status IS NOT 'complete' AND (required OR status IN ('partial', 'unfinalized')) THEN side || ' ' || family || '=' || COALESCE(status, 'no status row') END, '; '), 'every required family is complete') AS evidence_reason
	\\    FROM statuses
	\\),
	\\more (b_id, shown, what, floor, a, b) AS (
	\\    SELECT c.b_id, c.shown, c.what, c.floor, c.a, c.b FROM counts AS c LEFT JOIN ranked AS r ON r.b_id = c.b_id AND r.what = c.what
	\\    WHERE CASE WHEN c.answer AND (SELECT differ FROM arrivals)
	\\        THEN c.what <> 'allocated-bytes' AND c.b > 2 * MAX(c.a, r.was, c.floor, 10) ELSE c.b * 10 > c.a * 11 AND c.b - c.a >= c.floor END
	\\),
	\\-- An even number of answers has two in the middle, and both must rise.
	\\middles (what, floor, a, b, a_high, b_high) AS (
	\\    SELECT a.what, a.floor, MIN(a.a), MIN(b.b), MAX(a.a), MAX(b.b)
	\\    FROM (SELECT what, floor, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, b_id) AS nth, COUNT(*) OVER (PARTITION BY what) AS n FROM counts WHERE answer) AS a
	\\    JOIN (SELECT what, b, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, b_id) AS nth FROM counts WHERE answer) AS b USING (what, nth)
	\\    WHERE nth * 2 BETWEEN n AND n + 2 AND a.what <> 'allocated-bytes' AND (SELECT differ FROM arrivals) GROUP BY a.what, a.floor
	\\),
	\\-- What an answer copies depends on those before it, so another order changes
	\\-- both an answer's bytes and their sum. A rise of every answer is work, each
	\\-- beside the one of the same rank, and so is a sum that more than doubles.
	\\copied (a, b, floor) AS (
	\\    SELECT SUM(r.was), SUM(c.b), c.floor FROM counts AS c JOIN ranked AS r ON r.b_id = c.b_id AND r.what = c.what
	\\    WHERE c.what = 'allocated-bytes' AND (SELECT differ FROM arrivals) GROUP BY c.floor
	\\    HAVING (MIN(c.b - r.was) >= c.floor AND SUM(c.b) * 10 > SUM(r.was) * 11) OR SUM(c.b) > 2 * MAX(SUM(r.was), c.floor)
	\\),
	\\report (verdict, change, place, turn_id, what, before, after, rank, ratio) AS (
	\\    SELECT 'not comparable', NULL, NULL, NULL, reason, NULL, NULL, 0, NULL FROM unlike
	\\    UNION ALL
	\\    SELECT 'fails', 'more work', shown, b_id, what, a, b, 1, 1.0 * b / MAX(a, floor)
	\\    FROM more WHERE NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'fails', 'more work', 'the middle effect-answer', NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
	\\    FROM middles WHERE b * 10 > a * 11 AND b - a >= floor AND b_high * 10 > a_high * 11 AND b_high - a_high >= floor AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'fails', 'more work', 'all effect-answers', NULL, 'allocated-bytes', a, b, 1, 1.0 * b / MAX(a, floor)
	\\    FROM copied WHERE NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'fails', 'more work', 'jobs of ' || task, NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
	\\    FROM jobs WHERE a_jobs = b_jobs AND b * 10 > a * 11 AND b - a >= floor AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'look', 'other jobs', 'jobs of ' || task, NULL, what || ', by number of jobs', a_jobs, b_jobs, 4, NULL
	\\    FROM jobs WHERE a_jobs <> b_jobs AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'fails', CASE WHEN was <= target THEN 'new miss' ELSE 'slower' END, place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 2, 1.0 * b / MAX(a, 1)
	\\    FROM times WHERE b >= 2 * target AND (was <= target OR b > 2 * was) AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'known', 'still slow', place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 3, 1.0 * b / a
	\\    FROM times WHERE was >= 2 * target AND b >= 2 * target AND b <= freeze AND b * 4 <= was * 5 AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'look', 'other order', 'effect answers', NULL, 'each with the answer to the same request', NULL, NULL, 4, NULL
	\\    FROM arrivals WHERE differ AND NOT EXISTS (SELECT 1 FROM unlike)
	\\    UNION ALL
	\\    SELECT 'look', 'other counters', 'every update', NULL, what, NULL, NULL, 4, NULL
	\\    FROM (SELECT group_concat(what, ', ') AS what FROM (SELECT op || ' (' || gap || ')' AS what FROM gaps WHERE op NOT IN ('command-bytes', 'roc-turn') ORDER BY op))
	\\    WHERE what IS NOT NULL AND NOT EXISTS (SELECT 1 FROM unlike)
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.verdict, r.change, r.place, r.turn_id, r.what, r.before, r.after
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.rank, r.ratio DESC, r.turn_id, r.what;
	\\
	\\ROLLBACK TO report;
	\\RELEASE report;
	\\

sql_slow_ticks : Str
sql_slow_ticks =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- slow_ticks.sql: which UI-thread ticks were slowest, where did their time
	\\-- go, and which Roc turn ran longest in each?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/slow_ticks.sql
	\\--
	\\-- On macOS, apply_ns already excludes sync_ns, and layout is inside sync.
	\\-- Layout and arrangement are included in sync. Paint spans the whole
	\\-- display tick, which may contain turns. The slowest turn names the
	\\-- node and handler IDs the app assigned to the event. A poll's AppKit
	\\-- and system time excludes the union of host tick intervals belonging
	\\-- to that pass's loop. An outer tick is suspended during an inner pass.
	\\
	\\WITH
	\\wanted (family) AS (VALUES ('ticks'), ('turns')),
	\\paint_recorded (ok) AS (
	\\    SELECT COALESCE(
	\\        (SELECT status IN ('complete', 'partial') FROM measurement_status WHERE family = 'paint'),
	\\        COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
	\\            AND EXISTS (SELECT 1 FROM measurement_status WHERE family = 'ticks' AND status IN ('complete', 'partial'))
	\\    )
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN NOT (SELECT ok FROM paint_recorded) THEN '; paint timings were not recorded' ELSE '' END
	\\            || CASE WHEN NOT EXISTS (
	\\                SELECT 1 FROM measurement_status
	\\                WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\            ) THEN '; allocation totals were not recorded' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\slow AS (
	\\    SELECT *, MAX(end_ns - start_ns - suspended_ns, 0) AS active_ns
	\\    FROM ticks ORDER BY active_ns DESC, id LIMIT 20
	\\),
	\\host_intervals AS (
	\\    SELECT p.id, t.id AS tick_id, MAX(t.start_ns, p.start_ns) AS start_ns, MIN(t.end_ns, p.end_ns) AS end_ns
	\\    FROM slow AS p
	\\    JOIN ticks AS t ON t.thread_id = p.thread_id AND t.kind <> 'poll'
	\\                   AND t.run_loop_id = p.run_loop_id
	\\                   AND t.start_ns < p.end_ns AND t.end_ns > p.start_ns
	\\    WHERE p.kind = 'poll'
	\\),
	\\host_coverage AS (
	\\    SELECT id, SUM(MAX(end_ns - MAX(start_ns, COALESCE(previous_end, start_ns)), 0)) AS host_ns
	\\    FROM (
	\\        SELECT *, MAX(end_ns) OVER (
	\\            PARTITION BY id ORDER BY start_ns, tick_id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
	\\        ) AS previous_end
	\\        FROM host_intervals
	\\    )
	\\    GROUP BY id
	\\),
	\\split AS (
	\\    SELECT
	\\        id,
	\\        active_ns AS dur,
	\\        suspended_ns,
	\\        turn_ns AS turn,
	\\        apply_ns AS apply,
	\\        MAX(sync_ns - layout_ns, 0) AS sync,
	\\        layout_ns AS layout,
	\\        CASE WHEN kind <> 'poll' AND suspended_ns = 0 THEN MAX(active_ns - turn_ns - apply_ns - sync_ns, 0) END AS host_other,
	\\        CASE WHEN kind = 'poll' THEN COALESCE(host_ns, 0) END AS host_ticks,
	\\        CASE WHEN kind = 'poll' THEN end_ns - start_ns - COALESCE(host_ns, 0) END AS appkit_system
	\\    FROM slow LEFT JOIN host_coverage USING (id)
	\\),
	\\phases (id, phase, ns) AS (
	\\    SELECT id, 'turn', turn FROM split WHERE suspended_ns = 0
	\\    UNION ALL SELECT id, 'apply', apply FROM split WHERE suspended_ns = 0
	\\    UNION ALL SELECT id, 'sync', sync FROM split WHERE suspended_ns = 0
	\\    UNION ALL SELECT id, 'layout', layout FROM split WHERE suspended_ns = 0
	\\    UNION ALL SELECT id, 'host active', dur FROM split WHERE suspended_ns > 0
	\\    UNION ALL SELECT id, 'host other', host_other FROM split WHERE host_other IS NOT NULL
	\\    UNION ALL SELECT id, 'host ticks', host_ticks FROM split WHERE host_ticks IS NOT NULL
	\\    UNION ALL SELECT id, 'AppKit and system', appkit_system FROM split WHERE appkit_system IS NOT NULL
	\\),
	\\dominant AS (
	\\    SELECT id, phase, ns FROM (
	\\        SELECT id, phase, ns, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC) AS rn FROM phases
	\\    ) WHERE rn = 1
	\\),
	\\slowest_turn AS (
	\\    SELECT tick_id, kind, node, handler, dur FROM (
	\\        SELECT
	\\            tick_id, kind, node, handler, end_ns - start_ns AS dur,
	\\            ROW_NUMBER() OVER (PARTITION BY tick_id ORDER BY end_ns - start_ns DESC, id) AS rn
	\\        FROM turns
	\\        WHERE tick_id IN (SELECT id FROM slow)
	\\    ) WHERE rn = 1
	\\),
	\\report AS (
	\\    SELECT
	\\        t.id AS tick_id,
	\\        t.kind,
	\\        ROUND(t.start_ns / 1000000.0, 2) AS start_ms,
	\\        ROUND(s.dur / 1000000.0, 2) AS duration_ms,
	\\        ROUND(s.suspended_ns / 1000000.0, 2) AS suspended_ms,
	\\        d.phase AS dominant_phase,
	\\        ROUND(d.ns / 1000000.0, 2) AS dominant_ms,
	\\        ROUND(s.turn / 1000000.0, 2) AS turn_ms,
	\\        ROUND(s.apply / 1000000.0, 2) AS apply_ms,
	\\        ROUND(s.sync / 1000000.0, 2) AS sync_ms,
	\\        ROUND(s.layout / 1000000.0, 2) AS layout_ms,
	\\        CASE WHEN EXISTS (
	\\            SELECT 1 FROM measurement_status WHERE family = 'syncs' AND status IN ('complete', 'partial')
	\\        ) THEN ROUND(t.arrange_ns / 1000000.0, 2) END AS arrange_ms,
	\\        CASE WHEN t.paint_ns > 0 AND (SELECT ok FROM paint_recorded) THEN ROUND(t.paint_ns / 1000000.0, 2) END AS paint_ms,
	\\        ROUND(s.host_other / 1000000.0, 2) AS host_other_ms,
	\\        ROUND(s.host_ticks / 1000000.0, 2) AS host_ticks_ms,
	\\        ROUND(s.appkit_system / 1000000.0, 2) AS appkit_system_ms,
	\\        t.turns,
	\\        t.command_bytes,
	\\        CASE WHEN EXISTS (
	\\            SELECT 1 FROM measurement_status
	\\            WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\        ) THEN t.alloc_bytes END AS alloc_bytes,
	\\        CASE WHEN st.tick_id IS NULL THEN NULL ELSE st.kind || ' ' || st.node || '/' || st.handler END AS slowest_turn,
	\\        ROUND(st.dur / 1000000.0, 2) AS slowest_turn_ms
	\\    FROM slow AS t
	\\    JOIN split AS s ON s.id = t.id
	\\    JOIN dominant AS d ON d.id = t.id
	\\    LEFT JOIN slowest_turn AS st ON st.tick_id = t.id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.duration_ms DESC, r.tick_id;
	\\

sql_spec_steps : Str
sql_spec_steps =
	\\-- One row per native-work expectation, with process peak RSS and phase times.
	\\WITH
	\\wanted (family) AS (
	\\    SELECT 'spec_steps'
	\\    UNION ALL SELECT 'spec_step_work'
	\\    UNION ALL SELECT 'spec_step_spans'
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' ||
	\\                SUM(CASE WHEN w.family = 'spec_steps' THEN m.omitted_events ELSE 0 END) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status ||
	\\            CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\phase_times AS (
	\\    SELECT step_id,
	\\           MAX(CASE WHEN phase = 'engine' THEN duration_ns ELSE 0 END) AS engine_ns,
	\\           MAX(CASE WHEN phase = 'apply' THEN duration_ns ELSE 0 END) AS apply_ns,
	\\           MAX(CASE WHEN phase = 'layout' THEN duration_ns ELSE 0 END) AS layout_ns
	\\    FROM spec_step_spans
	\\    GROUP BY step_id
	\\),
	\\report AS (
	\\    SELECT s.id AS step_id, s.spec_file, s.test_name, s.line, s.col, s.step_text,
	\\           s.start_ns, s.end_ns, s.end_ns - s.start_ns AS elapsed_ns,
	\\           s.peak_rss_bytes, p.engine_ns, p.apply_ns, p.layout_ns,
	\\           0 AS gdi_before, 0 AS gdi_after, 0 AS user_before, 0 AS user_after,
	\\           COALESCE((SELECT group_concat(moved.entry, ', ')
	\\                     FROM (SELECT w.op || ' ' || w.count AS entry
	\\                           FROM spec_step_work w WHERE w.step_id = s.id
	\\                           ORDER BY w.op) AS moved), '') AS work,
	\\           s.expectation, s.passed
	\\    FROM spec_steps s
	\\    LEFT JOIN phase_times p ON p.step_id = s.id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence e
	\\LEFT JOIN report r ON 1
	\\ORDER BY r.step_id;
	\\

sql_summary : Str
sql_summary =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- summary.sql: how long do ticks, Roc turns, syncs and paints take, and
	\\-- how much work does the app send?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/summary.sql
	\\--
	\\-- Percentiles are nearest rank: the value at rank ceil(p * n / 100) of
	\\-- the n values sorted ascending. Times are milliseconds.
	\\
	\\-- 1. Duration distributions. Older hosts left paint_ns at zero and
	\\--    had no status for paint timings. Keep that distinct from no paints.
	\\WITH
	\\wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('paint')),
	\\evidence AS (
	\\    SELECT
	\\        w.family,
	\\        CASE
	\\            WHEN COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
	\\                THEN (SELECT status FROM measurement_status WHERE family = 'ticks') END) = 'complete' THEN 'complete'
	\\            WHEN COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
	\\                THEN (SELECT status FROM measurement_status WHERE family = 'ticks') END) = 'partial'
	\\                THEN 'partial: ' || COALESCE(m.omitted_events, (SELECT omitted_events FROM measurement_status WHERE family = 'ticks')) || ' omitted'
	\\            ELSE 'not known'
	\\        END AS evidence_status,
	\\        w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END,
	\\            CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
	\\                 THEN COALESCE((SELECT status || ' (paint_ns from ticks)' FROM measurement_status WHERE family = 'ticks'), 'no status row')
	\\                 WHEN w.family = 'paint' THEN 'paint timings were not recorded' ELSE 'no status row' END)
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\metrics (ord, metric, family) AS (
	\\    SELECT 1, 'tick', 'ticks'
	\\    UNION ALL SELECT 2, 'turn', 'turns'
	\\    UNION ALL SELECT 3, 'sync', 'syncs'
	\\    UNION ALL SELECT 4, 'paint', 'paint'
	\\),
	\\durations (metric, v) AS (
	\\    SELECT 'tick', end_ns - start_ns FROM ticks
	\\    UNION ALL SELECT 'turn', end_ns - start_ns FROM turns
	\\    UNION ALL SELECT 'sync', end_ns - start_ns FROM syncs
	\\    UNION ALL SELECT 'paint', paint_ns FROM ticks WHERE paint_ns > 0
	\\),
	\\ranked AS (
	\\    SELECT
	\\        metric,
	\\        v,
	\\        ROW_NUMBER() OVER (PARTITION BY metric ORDER BY v) AS rn,
	\\        COUNT(*) OVER (PARTITION BY metric) AS n
	\\    FROM durations
	\\),
	\\stats AS (
	\\    SELECT
	\\        metric,
	\\        MAX(n) AS n,
	\\        SUM(v) AS total,
	\\        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) AS p50,
	\\        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
	\\        MAX(CASE WHEN rn = (n * 99 + 99) / 100 THEN v END) AS p99,
	\\        MAX(v) AS max
	\\    FROM ranked
	\\    GROUP BY metric
	\\)
	\\SELECT
	\\    m.metric,
	\\    e.evidence_status,
	\\    e.evidence_reason,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN COALESCE(s.n, 0) END AS count,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.total / 1000000.0, 2) END AS total_ms,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p50 / 1000000.0, 2) END AS p50_ms,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p95 / 1000000.0, 2) END AS p95_ms,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p99 / 1000000.0, 2) END AS p99_ms,
	\\    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.max / 1000000.0, 2) END AS max_ms
	\\FROM metrics AS m
	\\JOIN evidence AS e ON e.family = m.family
	\\LEFT JOIN stats AS s ON s.metric = m.metric
	\\ORDER BY m.ord;
	\\
	\\-- 2. Rates over the span from the first tick's start to the last tick's
	\\--    end. Busy is the share of that span spent inside ticks.
	\\WITH
	\\wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN NOT EXISTS (
	\\                SELECT 1 FROM measurement_status
	\\                WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\            ) THEN '; allocation totals were not recorded' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\                THEN '; raster queue counts were not recorded' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\-- Synchronous ticks in one loop either nest or run end to end. An
	\\-- enclosing tick accounts for its same-loop children once.
	\\host_ticks AS (
	\\    SELECT *, MAX(end_ns) OVER (
	\\        PARTITION BY thread_id, run_loop_id ORDER BY start_ns, end_ns DESC, id
	\\        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
	\\    ) AS preceding_end
	\\    FROM ticks WHERE kind <> 'poll'
	\\),
	\\span AS (
	\\    SELECT
	\\        MAX(end_ns) - MIN(start_ns) AS ns,
	\\        COUNT(*) AS ticks,
	\\        COALESCE((SELECT SUM(MAX(end_ns - start_ns - suspended_ns, 0))
	\\                  FROM host_ticks WHERE preceding_end IS NULL OR end_ns > preceding_end), 0) AS busy_ns,
	\\        SUM(command_bytes) AS command_bytes,
	\\        SUM(alloc_bytes) AS alloc_bytes,
	\\        SUM(effects_started) AS effects_started,
	\\        SUM(rasters_queued) AS rasters_queued
	\\    FROM ticks
	\\),
	\\turned AS (
	\\    SELECT COUNT(*) AS turns, SUM(coalesced) AS coalesced FROM turns
	\\)
	\\SELECT
	\\    e.evidence_status,
	\\    e.evidence_reason,
	\\    ROUND(span.ns / 1000000.0, 2) AS span_ms,
	\\    span.ticks,
	\\    turned.turns,
	\\    turned.coalesced AS coalesced_turns,
	\\    ROUND(turned.turns * 1e9 / NULLIF(span.ns, 0), 2) AS turns_per_s,
	\\    ROUND(span.command_bytes * 1e9 / NULLIF(span.ns, 0), 2) AS command_bytes_per_s,
	\\    CASE WHEN EXISTS (
	\\            SELECT 1 FROM measurement_status
	\\            WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\        ) THEN ROUND(span.alloc_bytes * 1e9 / NULLIF(span.ns, 0), 2) END AS alloc_bytes_per_s,
	\\    span.effects_started,
	\\    CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE span.rasters_queued END AS rasters_queued,
	\\    ROUND(100.0 * span.busy_ns / NULLIF(span.ns, 0), 2) AS busy_pct
	\\FROM evidence AS e, span, turned;
	\\

sql_syncs : Str
sql_syncs =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- syncs.sql: what native work did each sync do for the change it made?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/syncs.sql
	\\--
	\\-- WindowHost.sync updates one window after a batch. A no-op has
	\\-- full_sync = 0. Only the separate counter and budget reports need
	\\-- sync_work or findings, which older captures may not include.
	\\-- constraint-pass, size-request, view-measure and text-layout count AppKit's own work, so
	\\-- they are kept apart from the host's totals.
	\\
	\\-- 1. Overview. p50 and p95 are nearest rank.
	\\WITH
	\\wanted (family) AS (SELECT 'syncs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\             THEN '; paint timings were not recorded' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\ranked AS (
	\\    SELECT
	\\        end_ns - start_ns AS v,
	\\        ROW_NUMBER() OVER (ORDER BY end_ns - start_ns) AS rn,
	\\        COUNT(*) OVER () AS n
	\\    FROM syncs
	\\),
	\\overview AS (
	\\    SELECT
	\\        (SELECT COUNT(*) FROM syncs) AS syncs,
	\\        (SELECT SUM(full_sync) FROM syncs) AS full_syncs,
	\\        (SELECT SUM(changed) FROM syncs) AS changed,
	\\        (SELECT SUM(structure) FROM syncs) AS structure,
	\\        (SELECT SUM(removed) FROM syncs) AS removed,
	\\        (SELECT SUM(count) FROM sync_work WHERE op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout')) AS work,
	\\        (SELECT SUM(count) FROM sync_work WHERE op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout')) AS appkit_work,
	\\        (SELECT MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) FROM ranked) AS p50,
	\\        (SELECT MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) FROM ranked) AS p95,
	\\        (SELECT MAX(v) FROM ranked) AS max,
	\\        (SELECT SUM(layout_ns) FROM syncs) AS layout,
	\\        (SELECT SUM(arrange_ns) FROM syncs) AS arrange,
	\\        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL
	\\             ELSE (SELECT SUM(paint_ns) FROM syncs) END AS paint
	\\)
	\\SELECT
	\\    e.evidence_status,
	\\    e.evidence_reason,
	\\    o.syncs,
	\\    o.full_syncs,
	\\    o.changed,
	\\    o.structure,
	\\    o.removed,
	\\    o.work,
	\\    ROUND(1.0 * o.work / NULLIF(o.changed, 0), 2) AS work_per_changed_node,
	\\    o.appkit_work,
	\\    ROUND(o.p50 / 1000000.0, 2) AS p50_ms,
	\\    ROUND(o.p95 / 1000000.0, 2) AS p95_ms,
	\\    ROUND(o.max / 1000000.0, 2) AS max_ms,
	\\    ROUND(o.layout / 1000000.0, 2) AS layout_ms,
	\\    ROUND(o.arrange / 1000000.0, 2) AS arrange_ms,
	\\    ROUND(o.paint / 1000000.0, 2) AS paint_ms
	\\FROM evidence AS e, overview AS o;
	\\
	\\-- 2. Top counters: total, in how many syncs, and per changed node over
	\\--    the syncs that did any of it.
	\\--    A dropped macOS sync frame is reported by both measurement families.
	\\WITH
	\\wanted (family) AS (SELECT 'syncs' UNION ALL SELECT 'sync_work'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(
	\\                CASE WHEN w.family = 'sync_work' AND (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\                     THEN 0 ELSE m.omitted_events END
	\\            ) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        w.op,
	\\        SUM(w.count) AS total,
	\\        COUNT(*) AS syncs,
	\\        MAX(w.count) AS max_in_one_sync,
	\\        ROUND(1.0 * SUM(w.count) / NULLIF(SUM(s.changed), 0), 2) AS per_changed_node
	\\    FROM sync_work AS w
	\\    LEFT JOIN syncs AS s ON s.id = w.sync_id
	\\    GROUP BY w.op
	\\    ORDER BY total DESC
	\\    LIMIT 25
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.total DESC;
	\\
	\\-- 3. The 20 slowest syncs, with their biggest counter and what changed.
	\\WITH
	\\wanted (family) AS (SELECT 'syncs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\             THEN '; paint timings were not recorded' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\slow AS (
	\\    SELECT * FROM syncs ORDER BY end_ns - start_ns DESC, id LIMIT 20
	\\),
	\\top_op AS (
	\\    SELECT sync_id, op, count FROM (
	\\        SELECT sync_id, op, count, ROW_NUMBER() OVER (PARTITION BY sync_id ORDER BY count DESC, op) AS rn
	\\        FROM sync_work
	\\        WHERE sync_id IN (SELECT id FROM slow) AND op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout')
	\\    ) WHERE rn = 1
	\\),
	\\top_appkit AS (
	\\    SELECT sync_id, op, count FROM (
	\\        SELECT sync_id, op, count, ROW_NUMBER() OVER (PARTITION BY sync_id ORDER BY count DESC, op) AS rn
	\\        FROM sync_work
	\\        WHERE sync_id IN (SELECT id FROM slow) AND op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout')
	\\    ) WHERE rn = 1
	\\),
	\\report AS (
	\\    SELECT
	\\        s.id AS sync_id,
	\\        s.tick_id,
	\\        ROUND(s.start_ns / 1000000.0, 2) AS start_ms,
	\\        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS duration_ms,
	\\        ROUND(s.layout_ns / 1000000.0, 2) AS layout_ms,
	\\        ROUND(s.arrange_ns / 1000000.0, 2) AS arrange_ms,
	\\        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL
	\\             ELSE ROUND(s.paint_ns / 1000000.0, 2) END AS paint_ms,
	\\        s.is_mount,
	\\        s.turns,
	\\        s.command_bytes,
	\\        s.changed,
	\\        s.structure,
	\\        s.removed,
	\\        s.full_sync,
	\\        t.op || '=' || t.count AS top_counter,
	\\        k.op || '=' || k.count AS top_appkit_counter,
	\\        s.changed_paths
	\\    FROM slow AS s
	\\    LEFT JOIN top_op AS t ON t.sync_id = s.id
	\\    LEFT JOIN top_appkit AS k ON k.sync_id = s.id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.duration_ms DESC, r.sync_id;
	\\
	\\-- 4. Each budget sentry finding and the pass that incurred it.
	\\--    One pass may exceed more than one budget. On macOS, a dropped
	\\--    pass also drops all its findings and both statuses report that loss.
	\\WITH
	\\wanted (family) AS (VALUES ('findings'), ('syncs')),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(
	\\                CASE WHEN w.family = 'findings' AND (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\                     THEN 0 ELSE m.omitted_events END
	\\            ) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        f.id AS finding_id,
	\\        f.sync_id,
	\\        s.tick_id,
	\\        f.kind,
	\\        f.op,
	\\        f.value,
	\\        f.per_node AS allowance,
	\\        s.changed,
	\\        s.changed_paths,
	\\        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS duration_ms
	\\    FROM findings AS f
	\\    JOIN syncs AS s ON s.id = f.sync_id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.sync_id, r.finding_id;
	\\

sql_targets : Str
sql_targets =
	\\-- targets.sql: how long may each part of the main thread's work take?
	\\--
	\\-- findings.sql and rises.sql judge with these, so load this file first:
	\\--
	\\--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" cap.db < observatory/queries/findings.sql
	\\--
	\\-- A person may notice work over target_ns. Over freeze_ns the app looks
	\\-- stuck. Both are compared with a cost, which is the time that the main
	\\-- thread worked, and the time that it waited for something else. The time
	\\-- that it was ready and the app's own threads had the processors counts too,
	\\-- in proportion to how many they had. The time that another program had them
	\\-- is left out. A wait for the system, such as for memory, counts whatever
	\\-- caused it.
	\\
	\\CREATE TEMP TABLE targets (measure TEXT PRIMARY KEY, target_ns INTEGER NOT NULL, freeze_ns INTEGER NOT NULL);
	\\INSERT INTO targets VALUES
	\\    ('engine and Roc',    10000000,  100000000), -- one turn, before the window changes
	\\    ('whole turn',        16000000,  160000000), -- a frame at 60 Hz, with its update
	\\    ('mount or window',  100000000, 1000000000), -- a mount, or a turn that opens a window
	\\    ('main thread',      100000000, 1000000000), -- a tick, less a slow turn listed on its own
	\\    ('input wait',       100000000, 1000000000), -- from one look at input to the next, less what is listed
	\\    ('run loop pass',    100000000, 1000000000), -- what AppKit and the system do in one pass, besides its ticks
	\\    ('unasked passes',   100000000, 1000000000); -- passes that nothing asked for, with little rest between them
	\\
	\\-- The same work costs more time on an efficiency core or at a lower clock
	\\-- speed. A limit in a spec leaves this room above what it names, and a CI
	\\-- runner fails only over ci_room times that ceiling.
	\\CREATE TEMP TABLE rooms (limit_room REAL NOT NULL, ci_room REAL NOT NULL);
	\\INSERT INTO rooms VALUES (2.0, 2.0);
	\\

sql_transition_at : Str
sql_transition_at =
	\\-- The ten transitions immediately before @seq, across all threads.
	\\-- In the sqlite3 CLI, set @seq with `.parameter set @seq SEQUENCE`.
	\\WITH
	\\wanted (family) AS (VALUES ('transitions'), ('turns'), ('ticks')),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                    THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\preceding AS (
	\\    SELECT * FROM transitions WHERE seq < @seq ORDER BY seq DESC LIMIT 10
	\\),
	\\report AS (
	\\    SELECT p.seq, COALESCE(th.name, '#' || p.thread_id) AS thread, p.at_ns,
	\\           p.model, p.instance, p.kind, p.action, p.args,
	\\           NULLIF(p.turn_id, 0) AS turn_id, r.tick_id, k.kind AS tick_kind, r.kind AS turn_kind, r.node, r.handler
	\\    FROM preceding AS p
	\\    LEFT JOIN threads AS th ON th.id = p.thread_id
	\\    LEFT JOIN turns AS r ON r.id = p.turn_id AND r.thread_id = p.thread_id
	\\    LEFT JOIN ticks AS k ON k.id = r.tick_id AND k.thread_id = r.thread_id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.seq;
	\\

sql_transitions : Str
sql_transitions =
	\\-- Which actions ran in each model instance, and how often?
	\\WITH
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN m.status = 'complete' THEN 'complete'
	\\            WHEN m.status = 'partial' THEN 'partial: ' || m.omitted_events || ' omitted'
	\\            ELSE 'not known'
	\\        END AS evidence_status,
	\\        'transitions=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\                    THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM (SELECT 'transitions' AS family) AS wanted
	\\    LEFT JOIN measurement_status AS m ON m.family = wanted.family
	\\),
	\\instances AS (
	\\    SELECT model, instance, COUNT(CASE WHEN kind = 'snapshot' THEN 1 END) AS snapshots
	\\    FROM transitions
	\\    GROUP BY model, instance
	\\),
	\\actions AS (
	\\    SELECT model, instance, action, COUNT(*) AS runs, MIN(seq) AS first_seq, MAX(seq) AS last_seq
	\\    FROM transitions
	\\    WHERE kind = 'step'
	\\    GROUP BY model, instance, action
	\\),
	\\report AS (
	\\    SELECT i.model, i.instance, a.action, COALESCE(a.runs, 0) AS runs, a.first_seq, a.last_seq, i.snapshots
	\\    FROM instances AS i
	\\    LEFT JOIN actions AS a ON a.model = i.model AND a.instance = i.instance
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.model, r.instance, r.runs DESC, r.action;
	\\

sql_turns : Str
sql_turns =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- turns.sql: which of the app's handlers cost the most?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/turns.sql
	\\--
	\\-- Groups Roc turns by (kind, node, handler): the node and handler ids the
	\\-- app's view gave the event, 0 for turns that have none (mount, effect
	\\-- answers). Sorted by total time, so the top row is where the app's own
	\\-- time went. answers counts the service answers that shared those turns.
	\\-- p95 is nearest rank. Allocation columns are populated
	\\-- when the recorder measures Roc allocation totals.
	\\
	\\WITH
	\\wanted (family) AS (SELECT 'turns'),
	\\allocation AS (
	\\    SELECT EXISTS (
	\\        SELECT 1 FROM measurement_status
	\\        WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
	\\    ) AS measured
	\\),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN NOT (SELECT measured FROM allocation)
	\\                THEN '; allocation totals were not recorded' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\ranked AS (
	\\    SELECT
	\\        kind, node, handler,
	\\        end_ns - start_ns AS v,
	\\        command_bytes, payload_bytes, alloc_bytes, alloc_calls, readers_tested, coalesced, answers,
	\\        ROW_NUMBER() OVER (PARTITION BY kind, node, handler ORDER BY end_ns - start_ns) AS rn,
	\\        COUNT(*) OVER (PARTITION BY kind, node, handler) AS n
	\\    FROM turns
	\\),
	\\grouped AS (
	\\    SELECT
	\\        kind, node, handler,
	\\        COUNT(*) AS turns,
	\\        SUM(coalesced) AS coalesced,
	\\        SUM(answers) AS answers,
	\\        SUM(v) AS total,
	\\        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
	\\        MAX(v) AS max,
	\\        SUM(command_bytes) AS command_bytes,
	\\        SUM(payload_bytes) AS payload_bytes,
	\\        SUM(alloc_bytes) AS alloc_bytes,
	\\        SUM(alloc_calls) AS alloc_calls,
	\\        SUM(readers_tested) AS readers_tested
	\\    FROM ranked
	\\    GROUP BY kind, node, handler
	\\),
	\\everything AS (
	\\    SELECT SUM(total) AS total FROM grouped
	\\),
	\\report AS (
	\\    SELECT
	\\        g.kind,
	\\        g.node,
	\\        g.handler,
	\\        g.turns,
	\\        g.coalesced,
	\\        g.answers,
	\\        ROUND(g.total / 1000000.0, 2) AS total_ms,
	\\        ROUND(100.0 * g.total / NULLIF(everything.total, 0), 2) AS pct_of_turn_time,
	\\        ROUND(g.total / 1000000.0 / g.turns, 2) AS mean_ms,
	\\        ROUND(g.p95 / 1000000.0, 2) AS p95_ms,
	\\        ROUND(g.max / 1000000.0, 2) AS max_ms,
	\\        g.command_bytes,
	\\        g.payload_bytes,
	\\        CASE WHEN allocation.measured THEN g.alloc_bytes END AS alloc_bytes,
	\\        CASE WHEN allocation.measured THEN g.alloc_calls END AS alloc_calls,
	\\        g.readers_tested
	\\    FROM grouped AS g, everything, allocation
	\\    ORDER BY g.total DESC
	\\    LIMIT 40
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.total_ms DESC;
	\\

sql_workers : Str
sql_workers =
	\\-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).
	\\
	\\-- workers.sql: which threads used the CPU, what did worker threads spend
	\\-- their time on, and did work queue up?
	\\--
	\\--   sqlite3 -readonly -header -column cap.db < observatory/queries/workers.sql
	\\--
	\\-- CPU time comes from per-thread samples. The other sections use job
	\\-- spans and queue samples. Check evidence_reason for the families this
	\\-- capture provides.
	\\
	\\-- 1. CPU time per thread, from its last sample.
	\\WITH
	\\wanted (family) AS (SELECT 'threads' UNION ALL SELECT 'samples' UNION ALL SELECT 'thread_samples'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\session AS (
	\\    SELECT MAX(ts_ns) AS ns FROM samples
	\\),
	\\cpu AS (
	\\    SELECT
	\\        thread_id,
	\\        MAX(user_ns) AS user_ns,
	\\        MAX(kernel_ns) AS kernel_ns,
	\\        COUNT(*) AS samples
	\\    FROM thread_samples
	\\    GROUP BY thread_id
	\\),
	\\report AS (
	\\    SELECT
	\\        t.id AS thread_id,
	\\        t.name AS thread,
	\\        t.os_tid,
	\\        ROUND(t.first_ns / 1000000.0, 2) AS first_seen_ms,
	\\        c.samples,
	\\        ROUND(c.user_ns / 1000000.0, 2) AS user_ms,
	\\        ROUND(c.kernel_ns / 1000000.0, 2) AS kernel_ms,
	\\        ROUND(100.0 * (c.user_ns + c.kernel_ns) / NULLIF(session.ns - t.first_ns, 0), 2) AS cpu_pct_since_start
	\\    FROM threads AS t
	\\    LEFT JOIN cpu AS c ON c.thread_id = t.id
	\\    CROSS JOIN session
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.user_ms + r.kernel_ms DESC;
	\\
	\\-- 2. Spans off the UI thread, by thread and span type. One job can make several calls.
	\\--    `database-busy` is how long jobs waited for a database, and `database-close`
	\\--    how long each close took. The threads of the system's pool have no names.
	\\--    p95 is nearest rank.
	\\WITH
	\\wanted (family) AS (SELECT 'spans'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\ranked AS (
	\\    SELECT
	\\        COALESCE(t.name, 'system pool') AS thread,
	\\        s.span,
	\\        s.end_ns - s.start_ns AS v,
	\\        ROW_NUMBER() OVER (PARTITION BY t.name, s.span ORDER BY s.end_ns - s.start_ns) AS rn,
	\\        COUNT(*) OVER (PARTITION BY t.name, s.span) AS n
	\\    FROM spans AS s
	\\    LEFT JOIN threads AS t ON t.id = s.thread_id
	\\    WHERE t.name IS NOT 'ui' AND s.depth = 0
	\\),
	\\report AS (
	\\    SELECT
	\\        thread,
	\\        span,
	\\        MAX(n) AS spans,
	\\        ROUND(SUM(v) / 1000000.0, 2) AS total_ms,
	\\        ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) / 1000000.0, 2) AS p50_ms,
	\\        ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) / 1000000.0, 2) AS p95_ms,
	\\        ROUND(MAX(v) / 1000000.0, 2) AS max_ms
	\\    FROM ranked
	\\    GROUP BY thread, span
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.total_ms DESC;
	\\
	\\-- 3. Queues over time, one row per second: the deepest effect queue,
	\\--    and the most running workers seen in its samples.
	\\WITH
	\\wanted (family) AS (SELECT 'samples'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
	\\             THEN '; raster and storage queues were not measured on macOS' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT
	\\        ts_ns / 1000000000 AS second,
	\\        COUNT(*) AS samples,
	\\        MAX(effects_queued) AS max_effects_queued,
	\\        MAX(workers_running) AS max_workers_running,
	\\        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE MAX(raster_backlog) END AS max_raster_backlog,
	\\        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE MAX(storage_queued) END AS max_storage_queued
	\\    FROM samples
	\\    GROUP BY ts_ns / 1000000000
	\\    HAVING MAX(effects_queued) + MAX(workers_running)
	\\         + CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN 0 ELSE MAX(raster_backlog) + MAX(storage_queued) END > 0
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e
	\\LEFT JOIN report AS r ON 1
	\\ORDER BY r.second;
	\\
	\\-- 4. Ended jobs, with time waiting for a free worker, time in Roc and waits in hosted functions.
	\\--    `ready_ms` is how long a started job could have run and had no thread. `gave_way` counts
	\\--    how often it let others go first after a slice of 10 ms.
	\\--    A job whose cpu_ms is far below its run_ms waited for a processor, a lock or the system.
	\\-- `task_peak_mib` is the largest peak of any job of the task. Compare it with `limit_mib`.
	\\-- The peak of a `lost-memory` job has the size that it asked for as it passed its limit.
	\\WITH
	\\wanted (family) AS (SELECT 'worker_jobs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT j.id AS job_id, j.effect_id, t.name AS thread, j.task, j.outcome, j.wait,
	\\           ROUND(j.queued_ns / 1000000.0, 2) AS queued_ms,
	\\           ROUND((j.started_ns - j.queued_ns) / 1000000.0, 2) AS wait_ms,
	\\           ROUND(j.run_ns / 1000000.0, 2) AS run_ms, ROUND(j.cpu_ns / 1000000.0, 2) AS cpu_ms, j.waits,
	\\           ROUND(j.ready_ns / 1000000.0, 2) AS ready_ms, j.gave_way, j.refusals,
	\\           ROUND((j.cancel_done_ns - j.cancel_requested_ns) / 1000000.0, 2) AS stop_ms, j.stop_tries,
	\\           ROUND((j.ended_ns - j.queued_ns) / 1000000.0, 2) AS total_ms,
	\\           j.alloc_calls, j.alloc_bytes, j.prepare_alloc_calls, j.prepare_alloc_bytes,
	\\           ROUND(j.peak_bytes / 1048576.0, 2) AS peak_mib,
	\\           ROUND(MAX(j.peak_bytes) OVER (PARTITION BY j.task) / 1048576.0, 2) AS task_peak_mib,
	\\           NULLIF(j.declared_bytes, 0) / 1048576 AS limit_mib,
	\\           ROUND(j.retained_bytes / 1048576.0, 2) AS kept_mib
	\\    FROM worker_jobs AS j JOIN threads AS t ON t.id = j.thread_id
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e LEFT JOIN report AS r ON 1
	\\ORDER BY r.total_ms DESC, r.job_id;
	\\
	\\-- 5. Each task's jobs, and how many of them prepared a state. `alloc_bytes` is
	\\--    what the jobs' own calls allocated, and `prepare_alloc_bytes` what the
	\\--    preparations did. A task that prepares for nearly every job gets no use of
	\\--    what its workers keep: its input changes each time, or its jobs are stopped.
	\\--    `gave_way` counts how often its jobs let others go first after a slice, and
	\\--    `refusals` how often one was asked once more because it was in a call of the
	\\--    host. `ready_ms` is how long its started jobs had no thread though they could run.
	\\WITH
	\\wanted (family) AS (SELECT 'worker_jobs'),
	\\evidence AS (
	\\    SELECT
	\\        CASE
	\\            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
	\\            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
	\\            ELSE 'complete'
	\\        END AS evidence_status,
	\\        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
	\\            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
	\\             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
	\\    FROM wanted AS w
	\\    LEFT JOIN measurement_status AS m ON m.family = w.family
	\\),
	\\report AS (
	\\    SELECT task, COUNT(*) AS jobs,
	\\           SUM(prepare_alloc_calls > 0) AS prepared,
	\\           SUM(alloc_calls) AS alloc_calls, SUM(alloc_bytes) AS alloc_bytes,
	\\           SUM(prepare_alloc_calls) AS prepare_alloc_calls, SUM(prepare_alloc_bytes) AS prepare_alloc_bytes,
	\\           ROUND(MAX(retained_bytes) / 1048576.0, 2) AS most_kept_mib,
	\\           SUM(waits) AS waits, SUM(gave_way) AS gave_way, SUM(refusals) AS refusals,
	\\           ROUND(SUM(ready_ns) / 1000000.0, 2) AS ready_ms, ROUND(MAX(ready_ns) / 1000000.0, 2) AS longest_ready_ms
	\\    FROM worker_jobs GROUP BY task
	\\)
	\\SELECT e.evidence_status, e.evidence_reason, r.*
	\\FROM evidence AS e LEFT JOIN report AS r ON 1
	\\ORDER BY r.prepared DESC, r.jobs DESC, r.task;
	\\

schema_sql_text : Str
schema_sql_text =
	\\-- Observatory capture schema. See docs/observatory.adoc.
	\\--
	\\-- Every *_ns column is nanoseconds on the host's monotonic clock
	\\-- (QueryPerformanceCounter), relative to the session origin recorded in
	\\-- metadata. Durations are end_ns - start_ns. Ids (tick, turn, sync, ...)
	\\-- come from one process-wide counter, so they are unique across tables.
	\\-- An id column that names a row of another table is 0 when there is none.
	\\-- Absent rows mean "nothing happened" only when that family's
	\\-- measurement_status is 'complete'.
	\\
	\\PRAGMA foreign_keys = ON;
	\\PRAGMA journal_mode = WAL;
	\\PRAGMA synchronous = NORMAL;
	\\
	\\CREATE TABLE metadata (
	\\    key TEXT PRIMARY KEY,
	\\    value TEXT NOT NULL
	\\);
	\\
	\\-- One row per family. status is finalized at stop.
	\\CREATE TABLE measurement_status (
	\\    family TEXT PRIMARY KEY,
	\\    required_detail TEXT NOT NULL CHECK (required_detail IN ('summary', 'standard', 'full')),
	\\    status TEXT NOT NULL CHECK (status IN ('unfinalized', 'complete', 'partial', 'not_recorded', 'unavailable')),
	\\    reason TEXT NOT NULL,
	\\    rows_recorded INTEGER NOT NULL DEFAULT 0,
	\\    omitted_events INTEGER NOT NULL DEFAULT 0,
	\\    dropped INTEGER NOT NULL DEFAULT 0
	\\);
	\\
	\\CREATE TABLE recorder_health (
	\\    id INTEGER PRIMARY KEY CHECK (id = 1),
	\\    key TEXT NOT NULL DEFAULT 'health',
	\\    value INTEGER NOT NULL DEFAULT 0,
	\\    transactions INTEGER NOT NULL,
	\\    chunks INTEGER NOT NULL,
	\\    chunk_high_water INTEGER NOT NULL,
	\\    summary_high_water_bytes INTEGER NOT NULL,
	\\    output_bytes INTEGER NOT NULL,
	\\    rows_written INTEGER NOT NULL,
	\\    omitted_events INTEGER NOT NULL,
	\\    output_limited INTEGER NOT NULL,
	\\    writer_failed INTEGER NOT NULL,
	\\    writer_error TEXT,
	\\    writer_active_ns INTEGER NOT NULL,
	\\    writer_idle_ns INTEGER NOT NULL,
	\\    writer_cpu_ns INTEGER,
	\\    waits INTEGER NOT NULL DEFAULT 0,
	\\    wait_ns INTEGER NOT NULL DEFAULT 0
	\\);
	\\
	\\CREATE VIEW recorder_counters AS
	\\    SELECT key, value FROM recorder_health
	\\    UNION ALL SELECT 'transactions', transactions FROM recorder_health
	\\    UNION ALL SELECT 'peak_buffer_bytes', chunk_high_water FROM recorder_health
	\\    UNION ALL SELECT 'output_bytes', output_bytes FROM recorder_health
	\\    UNION ALL SELECT 'omitted_events', omitted_events FROM recorder_health
	\\    UNION ALL SELECT 'output_limited', output_limited FROM recorder_health
	\\    UNION ALL SELECT 'writer_failed', writer_failed FROM recorder_health
	\\    UNION ALL SELECT 'waits', waits FROM recorder_health
	\\    UNION ALL SELECT 'wait_ns', wait_ns FROM recorder_health;
	\\
	\\CREATE TABLE threads (
	\\    id INTEGER PRIMARY KEY,
	\\    os_tid INTEGER NOT NULL,
	\\    name TEXT NOT NULL,
	\\    role TEXT NOT NULL DEFAULT 'other',
	\\    first_ns INTEGER NOT NULL,
	\\    started_ns INTEGER NOT NULL DEFAULT 0,
	\\    -- When a sample first found the thread exited; NULL while it ran.
	\\    exited_ns INTEGER
	\\);
	\\
	\\-- One UI-thread unit of work: a pump tick, or a delivery or paint that ran
	\\-- outside one. Phase columns are inclusive span time within the tick.
	\\CREATE TABLE ticks (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    window_id INTEGER NOT NULL DEFAULT 0,
	\\    run_loop_id INTEGER NOT NULL DEFAULT 0,
	\\    kind TEXT NOT NULL CHECK (kind IN ('poll', 'deliver', 'paint', 'other', 'scroll', 'show')),
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    turn_ns INTEGER NOT NULL,
	\\    apply_ns INTEGER NOT NULL,
	\\    sync_ns INTEGER NOT NULL,
	\\    layout_ns INTEGER NOT NULL,
	\\    arrange_ns INTEGER NOT NULL,
	\\    paint_ns INTEGER NOT NULL,
	\\    turns INTEGER NOT NULL,
	\\    command_bytes INTEGER NOT NULL,
	\\    effects_started INTEGER NOT NULL,
	\\    effects_completed INTEGER NOT NULL,
	\\    rasters_queued INTEGER NOT NULL,
	\\    alloc_bytes INTEGER NOT NULL,
	\\    alloc_calls INTEGER NOT NULL,
	\\    free_calls INTEGER NOT NULL,
	\\    live_bytes INTEGER NOT NULL,
	\\    peak_live_bytes INTEGER NOT NULL,
	\\    forced_display_ns INTEGER NOT NULL DEFAULT 0,
	\\    suspended_ns INTEGER NOT NULL DEFAULT 0,
	\\    cpu_ns INTEGER NOT NULL DEFAULT 0,
	\\    suspended_cpu_ns INTEGER NOT NULL DEFAULT 0,
	\\    dispatched INTEGER NOT NULL DEFAULT 0 CHECK (dispatched IN (0, 1))
	\\);
	\\CREATE INDEX ticks_by_start ON ticks (start_ns);
	\\
	\\-- One Roc turn. effect_id is set for effect answers.
	\\CREATE TABLE turns (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    tick_id INTEGER NOT NULL,
	\\    kind TEXT NOT NULL CHECK (kind IN ('mount', 'event', 'handles', 'effect-answer', 'opportunity', 'private')),
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    engine_ns INTEGER NOT NULL DEFAULT 0,
	\\    apply_ns INTEGER NOT NULL DEFAULT 0,
	\\    node INTEGER NOT NULL,
	\\    handler INTEGER NOT NULL,
	\\    effect_id INTEGER NOT NULL,
	\\    payload_bytes INTEGER NOT NULL,
	\\    command_bytes INTEGER NOT NULL,
	\\    alloc_bytes INTEGER NOT NULL,
	\\    alloc_calls INTEGER NOT NULL,
	\\    coalesced INTEGER NOT NULL,
	\\    answers INTEGER NOT NULL DEFAULT 0,
	\\    cpu_ns INTEGER NOT NULL DEFAULT 0,
	\\    engine_cpu_ns INTEGER NOT NULL DEFAULT 0,
	\\    effects_started INTEGER NOT NULL DEFAULT 0,
	\\    effects_start_ns INTEGER NOT NULL DEFAULT 0,
	\\    readers_tested INTEGER NOT NULL DEFAULT 0
	\\);
	\\CREATE INDEX turns_by_tick ON turns (tick_id);
	\\CREATE INDEX turns_by_handler ON turns (node, handler);
	\\
	\\-- One native sync (App::flush).
	\\CREATE TABLE syncs (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    tick_id INTEGER NOT NULL,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    turns INTEGER NOT NULL,
	\\    command_bytes INTEGER NOT NULL,
	\\    changed INTEGER NOT NULL,
	\\    structure INTEGER NOT NULL,
	\\    removed INTEGER NOT NULL,
	\\    full_sync INTEGER NOT NULL,
	\\    is_mount INTEGER NOT NULL DEFAULT 0,
	\\    layout_ns INTEGER NOT NULL,
	\\    arrange_ns INTEGER NOT NULL,
	\\    paint_ns INTEGER NOT NULL,
	\\    changed_paths TEXT NOT NULL,
	\\    window_id INTEGER NOT NULL DEFAULT 0
	\\);
	\\CREATE INDEX syncs_by_tick ON syncs (tick_id);
	\\
	\\-- Non-zero work counters of one sync, by work::Op name.
	\\CREATE TABLE sync_work (
	\\    sync_id INTEGER NOT NULL,
	\\    op TEXT NOT NULL,
	\\    count INTEGER NOT NULL,
	\\    PRIMARY KEY (sync_id, op)
	\\) WITHOUT ROWID;
	\\
	\\-- Budget sentry findings (work::sentry::judge) for one sync.
	\\CREATE TABLE findings (
	\\    id INTEGER PRIMARY KEY,
	\\    sync_id INTEGER NOT NULL,
	\\    kind TEXT NOT NULL CHECK (kind IN ('per-node', 'whole-redraw', 'paint-in-sync', 'slow')),
	\\    op TEXT,
	\\    value INTEGER NOT NULL,
	\\    per_node INTEGER NOT NULL
	\\);
	\\CREATE INDEX findings_by_sync ON findings (sync_id);
	\\
	\\-- Effect lifecycle events. Queue wait, run time and delivery latency are
	\\-- differences between events of one effect_id.
	\\CREATE TABLE effects (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    effect_id INTEGER NOT NULL,
	\\    kind INTEGER NOT NULL,
	\\    event TEXT NOT NULL CHECK (event IN ('waiting', 'requested', 'queued', 'started', 'progress', 'completed', 'delivered', 'cancelled', 'timed-out')),
	\\    ts_ns INTEGER NOT NULL,
	\\    bytes INTEGER NOT NULL,
	\\    outcome TEXT,
	\\    turn_id INTEGER NOT NULL,
	\\    request INTEGER NOT NULL DEFAULT 0
	\\);
	\\CREATE INDEX effects_by_effect ON effects (effect_id, ts_ns);
	\\CREATE INDEX effects_by_request ON effects (request, ts_ns);
	\\CREATE INDEX effects_by_ts ON effects (ts_ns);
	\\
	\\CREATE TABLE request_work (
	\\    request INTEGER NOT NULL,
	\\    part TEXT NOT NULL CHECK (part IN ('request', 'prepare', 'after-end')),
	\\    op TEXT NOT NULL,
	\\    count INTEGER NOT NULL,
	\\    PRIMARY KEY (request, part, op)
	\\) WITHOUT ROWID;
	\\
	\\-- Timed phases on any thread (work::Span). arg is the message id for
	\\-- 'message' spans and the effect id for job spans.
	\\CREATE TABLE spans (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    span TEXT NOT NULL,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    depth INTEGER NOT NULL,
	\\    arg INTEGER NOT NULL
	\\);
	\\CREATE INDEX spans_by_start ON spans (start_ns);
	\\CREATE INDEX spans_by_thread ON spans (thread_id, start_ns);
	\\
	\\-- Input latency: from the OS input message to the paint that showed it.
	\\CREATE TABLE input (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    window_id INTEGER NOT NULL DEFAULT 0,
	\\    msg INTEGER NOT NULL,
	\\    os_time_ms INTEGER NOT NULL,
	\\    received_ns INTEGER NOT NULL,
	\\    turn_id INTEGER NOT NULL,
	\\    turn_end_ns INTEGER,
	\\    sync_id INTEGER NOT NULL,
	\\    sync_end_ns INTEGER,
	\\    painted_ns INTEGER
	\\);
	\\CREATE INDEX input_by_received ON input (received_ns);
	\\
	\\-- Process samples every 100 ms, taken by the roc-observe-sampler thread
	\\-- whether or not the writer keeps up. private_bytes splits into the live
	\\-- Roc heap (roc_live_bytes), the recorder's own buffers (recorder_bytes,
	\\-- of which recorder_backlog_bytes is waiting to be written) and the rest.
	\\-- threads_live counts threads that recorded and have not exited.
	\\CREATE TABLE samples (
	\\    id INTEGER PRIMARY KEY,
	\\    ts_ns INTEGER NOT NULL,
	\\    gdi_handles INTEGER NOT NULL,
	\\    user_handles INTEGER NOT NULL,
	\\    working_set INTEGER NOT NULL,
	\\    private_bytes INTEGER NOT NULL,
	\\    effects_queued INTEGER NOT NULL,
	\\    workers_running INTEGER NOT NULL,
	\\    raster_backlog INTEGER NOT NULL,
	\\    storage_queued INTEGER NOT NULL,
	\\    roc_live_bytes INTEGER NOT NULL,
	\\    roc_peak_bytes INTEGER NOT NULL,
	\\    threads_live INTEGER NOT NULL,
	\\    recorder_bytes INTEGER NOT NULL,
	\\    recorder_backlog_bytes INTEGER NOT NULL,
	\\    threads_os INTEGER NOT NULL DEFAULT 0,
	\\    wakeups INTEGER NOT NULL DEFAULT 0,
	\\    fds_open INTEGER NOT NULL DEFAULT 0
	\\);
	\\CREATE INDEX samples_by_ts ON samples (ts_ns);
	\\
	\\CREATE TABLE handle_samples (
	\\    sample_id INTEGER NOT NULL REFERENCES samples (id),
	\\    kind TEXT NOT NULL,
	\\    open INTEGER NOT NULL,
	\\    PRIMARY KEY (sample_id, kind)
	\\) WITHOUT ROWID;
	\\
	\\-- Per-thread CPU time at each sample.
	\\CREATE TABLE thread_samples (
	\\    sample_id INTEGER NOT NULL REFERENCES samples (id),
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    user_ns INTEGER NOT NULL,
	\\    kernel_ns INTEGER NOT NULL,
	\\    PRIMARY KEY (sample_id, thread_id)
	\\) WITHOUT ROWID;
	\\
	\\CREATE TABLE logs (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    turn_id INTEGER NOT NULL DEFAULT 0,
	\\    at_ns INTEGER NOT NULL DEFAULT 0,
	\\    kind TEXT NOT NULL DEFAULT 'notice' CHECK (kind IN ('dbg', 'expect_failed', 'crashed', 'notice')),
	\\    message TEXT NOT NULL DEFAULT '',
	\\    ts_ns INTEGER NOT NULL,
	\\    level TEXT NOT NULL CHECK (level IN ('dbg', 'expect', 'crash', 'notice')),
	\\    text TEXT NOT NULL
	\\);
	\\
	\\-- Full detail: every dispatched window message.
	\\CREATE TABLE messages (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    tick_id INTEGER NOT NULL,
	\\    msg INTEGER NOT NULL,
	\\    hwnd INTEGER NOT NULL,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL
	\\);
	\\CREATE INDEX messages_by_start ON messages (start_ns);
	\\
	\\-- Full detail: every counted native call (work::touch).
	\\CREATE TABLE native_calls (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    sync_id INTEGER NOT NULL,
	\\    ts_ns INTEGER NOT NULL,
	\\    op TEXT NOT NULL,
	\\    hwnd INTEGER NOT NULL
	\\);
	\\CREATE INDEX native_calls_by_sync ON native_calls (sync_id);
	\\
	\\-- Full detail: the view command opcodes of one turn.
	\\CREATE TABLE commands (
	\\    turn_id INTEGER NOT NULL,
	\\    opcode INTEGER NOT NULL,
	\\    count INTEGER NOT NULL,
	\\    bytes INTEGER NOT NULL,
	\\    PRIMARY KEY (turn_id, opcode)
	\\) WITHOUT ROWID;
	\\
	\\-- Every Roc allocator call, totalled per thread and turn or worker job
	\\-- (turn_id is the job id for a job, 0 outside both), at every detail
	\\-- level. class_* count allocs and reallocs by the new block's size:
	\\-- up to 64 B, 1 KiB, 64 KiB, 1 MiB, and larger.
	\\CREATE TABLE alloc_totals (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    turn_id INTEGER NOT NULL,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    allocs INTEGER NOT NULL,
	\\    reallocs INTEGER NOT NULL,
	\\    frees INTEGER NOT NULL,
	\\    allocated_bytes INTEGER NOT NULL,
	\\    released_bytes INTEGER NOT NULL,
	\\    class_64 INTEGER NOT NULL,
	\\    class_1k INTEGER NOT NULL,
	\\    class_64k INTEGER NOT NULL,
	\\    class_1m INTEGER NOT NULL,
	\\    class_large INTEGER NOT NULL
	\\);
	\\CREATE INDEX alloc_totals_by_turn ON alloc_totals (turn_id);
	\\
	\\-- Full detail: a sample of Roc allocator calls. address matches an alloc
	\\-- to its free. Blocks are sampled by a hash of their address, so a
	\\-- block's alloc, reallocs and free are all present or all absent, and
	\\-- blocks of metadata alloc_sample_always_bytes or more are always
	\\-- present. weight is how many blocks the new block (address, bytes)
	\\-- stands for and prior_weight the same for the block the call ends (a
	\\-- free's address, a realloc's prior_address); 0 means that side was not
	\\-- sampled. Estimate a total as SUM(weight * bytes), and the live heap as
	\\-- SUM(weight * bytes - prior_weight * prior_bytes).
	\\CREATE TABLE allocations (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    ts_ns INTEGER NOT NULL,
	\\    at_ns INTEGER GENERATED ALWAYS AS (ts_ns) VIRTUAL,
	\\    kind TEXT NOT NULL CHECK (kind IN ('alloc', 'realloc', 'free')),
	\\    address INTEGER NOT NULL,
	\\    prior_address INTEGER NOT NULL,
	\\    bytes INTEGER NOT NULL,
	\\    prior_bytes INTEGER NOT NULL,
	\\    turn_id INTEGER NOT NULL,
	\\    weight INTEGER NOT NULL,
	\\    prior_weight INTEGER NOT NULL
	\\);
	\\CREATE INDEX allocations_by_turn ON allocations (turn_id);
	\\
	\\-- One row per Roc worker job run, written when a run finishes, is evicted,
	\\-- or is abandoned. Bytes count usable arena bytes plus host bytes held for
	\\-- the job. declared_bytes is 0 when the request left the reservation to the
	\\-- host (`Auto`).
	\\CREATE TABLE worker_jobs (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    effect_id INTEGER NOT NULL,
	\\    task TEXT NOT NULL,
	\\    queued_ns INTEGER NOT NULL,
	\\    started_ns INTEGER NOT NULL,
	\\    ended_ns INTEGER NOT NULL,
	\\    wait TEXT NOT NULL CHECK (wait IN ('none', 'cpu', 'memory')),
	\\    declared_bytes INTEGER NOT NULL,
	\\    reserved_bytes INTEGER NOT NULL,
	\\    peak_bytes INTEGER NOT NULL,
	\\    retained_bytes INTEGER NOT NULL,
	\\    outcome TEXT NOT NULL CHECK (outcome IN ('ok', 'failed', 'cancelled', 'timeout', 'evicted', 'lost-crash', 'lost-memory')),
	\\    run_ns INTEGER NOT NULL,
	\\    host_ns INTEGER NOT NULL,
	\\    paused_cpu_ns INTEGER NOT NULL,
	\\    paused_memory_ns INTEGER NOT NULL,
	\\    slices INTEGER NOT NULL,
	\\    restarts INTEGER NOT NULL,
	\\    clock_deliveries INTEGER NOT NULL,
	\\    tail_deliveries INTEGER NOT NULL,
	\\    host_stops INTEGER NOT NULL,
	\\    max_host_call_ns INTEGER NOT NULL,
	\\    max_host_gap_ns INTEGER NOT NULL,
	\\    cancel_requested_ns INTEGER,
	\\    cancel_done_ns INTEGER,
	\\    arena_peak_usable INTEGER NOT NULL,
	\\    arena_peak_committed INTEGER NOT NULL,
	\\    host_peak_bytes INTEGER NOT NULL,
	\\    stack_peak_bytes INTEGER NOT NULL,
	\\    released_bytes INTEGER NOT NULL,
	\\    released_by TEXT NOT NULL CHECK (released_by IN ('owner', 'claimant')),
	\\    cpu_ns INTEGER NOT NULL DEFAULT 0,
	\\    alloc_calls INTEGER NOT NULL DEFAULT 0,
	\\    alloc_bytes INTEGER NOT NULL DEFAULT 0,
	\\    prepare_alloc_calls INTEGER NOT NULL DEFAULT 0,
	\\    prepare_alloc_bytes INTEGER NOT NULL DEFAULT 0,
	\\    waits INTEGER NOT NULL DEFAULT 0,
	\\    stop_tries INTEGER NOT NULL DEFAULT 0,
	\\    gave_way INTEGER NOT NULL DEFAULT 0,
	\\    refusals INTEGER NOT NULL DEFAULT 0,
	\\    ready_ns INTEGER NOT NULL DEFAULT 0
	\\);
	\\CREATE INDEX worker_jobs_by_task ON worker_jobs (task);
	\\
	\\-- Full detail: one row per worker execution slice, with its end reason and
	\\-- interrupted instruction pointer (0 when ended synchronously).
	\\CREATE TABLE worker_slices (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    job_id INTEGER NOT NULL,
	\\    effect_id INTEGER NOT NULL,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    end_reason TEXT NOT NULL CHECK (end_reason IN ('finished', 'slice', 'parked', 'cancelled', 'timeout', 'evicted', 'upkeep', 'crashed', 'out-of-memory')),
	\\    ip INTEGER NOT NULL
	\\);
	\\CREATE INDEX worker_slices_by_job ON worker_slices (job_id, start_ns);
	\\
	\\-- Preemption ticker counters snapshot (Summary detail).
	\\CREATE TABLE preempt_ticker (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    ts_ns INTEGER NOT NULL,
	\\    attempts INTEGER NOT NULL,
	\\    deliveries INTEGER NOT NULL,
	\\    refused_depth INTEGER NOT NULL,
	\\    refused_fiber INTEGER NOT NULL,
	\\    refused_outside INTEGER NOT NULL,
	\\    refused_want INTEGER NOT NULL,
	\\    retries INTEGER NOT NULL,
	\\    upkeep INTEGER NOT NULL,
	\\    apc_failures INTEGER NOT NULL
	\\);
	\\CREATE INDEX preempt_ticker_by_ts ON preempt_ticker (ts_ns);
	\\
	\\-- Worker pool memory budget and job state transitions (Standard detail).
	\\CREATE TABLE worker_budget (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    ts_ns INTEGER NOT NULL,
	\\    budget INTEGER NOT NULL,
	\\    reserved INTEGER NOT NULL,
	\\    committed INTEGER NOT NULL,
	\\    running INTEGER NOT NULL,
	\\    waiting_cpu INTEGER NOT NULL,
	\\    waiting_memory INTEGER NOT NULL,
	\\    low_memory INTEGER NOT NULL
	\\);
	\\CREATE INDEX worker_budget_by_ts ON worker_budget (ts_ns);
	\\
	\\-- Wholesale worker arena releases (Standard detail), matching the live-byte
	\\-- subtraction from `LIVE_BYTES` when an arena is torn down.
	\\CREATE TABLE arena_released (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    ts_ns INTEGER NOT NULL,
	\\    job_id INTEGER NOT NULL,
	\\    usable_bytes INTEGER NOT NULL,
	\\    blocks INTEGER NOT NULL
	\\);
	\\CREATE INDEX arena_released_by_job ON arena_released (job_id);
	\\-- allocations_by_address (address, ts_ns), which matches an alloc to its
	\\-- free, is built when the capture is finalized: rows arrive in random
	\\-- address order, and maintaining it per insert cut the writer's rate in
	\\-- half. A capture that ended in a crash may lack it; metadata
	\\-- deferred_indexes says whether it was built.
	\\
	\\-- Scenario runs: one row per measured spec step (replaces work.txt).
	\\CREATE TABLE spec_rules (
	\\    id INTEGER PRIMARY KEY,
	\\    rule TEXT NOT NULL CHECK (rule IN ('limit', 'most-for-each', 'jobs', 'digest')),
	\\    place TEXT NOT NULL,
	\\    measure TEXT NOT NULL,
	\\    most REAL NOT NULL CHECK (most > 0),
	\\    fix TEXT NOT NULL,
	\\    UNIQUE (rule, place, measure)
	\\);
	\\
	\\CREATE TABLE spec_steps (
	\\    id INTEGER PRIMARY KEY,
	\\    spec TEXT NOT NULL,
	\\    spec_file TEXT NOT NULL DEFAULT '',
	\\    test TEXT NOT NULL,
	\\    test_name TEXT NOT NULL DEFAULT '',
	\\    step TEXT NOT NULL,
	\\    step_text TEXT NOT NULL DEFAULT '',
	\\    args TEXT NOT NULL, -- JSON array of strings
	\\    line INTEGER NOT NULL,
	\\    column INTEGER NOT NULL,
	\\    col INTEGER NOT NULL DEFAULT 0,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    gdi_before INTEGER NOT NULL,
	\\    gdi_after INTEGER NOT NULL,
	\\    user_before INTEGER NOT NULL,
	\\    user_after INTEGER NOT NULL,
	\\    peak_working_set INTEGER NOT NULL,
	\\    peak_rss_bytes INTEGER NOT NULL DEFAULT 0,
	\\    expectation TEXT NOT NULL,
	\\    passed INTEGER
	\\);
	\\
	\\CREATE TABLE spec_step_work (
	\\    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
	\\    op TEXT NOT NULL,
	\\    count INTEGER NOT NULL,
	\\    PRIMARY KEY (step_id, op)
	\\) WITHOUT ROWID;
	\\
	\\CREATE TABLE spec_step_spans (
	\\    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
	\\    span TEXT NOT NULL,
	\\    total_ns INTEGER NOT NULL,
	\\    calls INTEGER NOT NULL,
	\\    phase TEXT NOT NULL DEFAULT '',
	\\    duration_ns INTEGER GENERATED ALWAYS AS (total_ns) VIRTUAL,
	\\    PRIMARY KEY (step_id, span)
	\\) WITHOUT ROWID;
	\\
	\\CREATE TABLE transitions (
	\\    seq INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    at_ns INTEGER NOT NULL,
	\\    turn_id INTEGER NOT NULL,
	\\    kind TEXT NOT NULL CHECK (kind IN ('step', 'snapshot')),
	\\    model TEXT NOT NULL,
	\\    instance TEXT NOT NULL,
	\\    action TEXT NOT NULL,
	\\    args TEXT NOT NULL
	\\);
	\\
	\\CREATE TABLE main_thread (
	\\    id INTEGER PRIMARY KEY,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    wait_ns INTEGER NOT NULL,
	\\    tick_id INTEGER NOT NULL,
	\\    turn_id INTEGER NOT NULL,
	\\    turn_kind TEXT NOT NULL,
	\\    working_ns INTEGER NOT NULL,
	\\    own_threads_ns INTEGER NOT NULL,
	\\    engine_own_threads_ns INTEGER NOT NULL,
	\\    waiting_ns INTEGER NOT NULL,
	\\    engine_waiting_ns INTEGER NOT NULL,
	\\    recorder_ns INTEGER NOT NULL,
	\\    suspended_ns INTEGER NOT NULL,
	\\    unseen_ns INTEGER NOT NULL
	\\);
	\\CREATE INDEX main_thread_by_start ON main_thread (start_ns);
	\\
	\\CREATE TABLE input_waits (
	\\    id INTEGER PRIMARY KEY,
	\\    start_ns INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    cpu_ns INTEGER NOT NULL
	\\);
	\\CREATE INDEX input_waits_by_start ON input_waits (start_ns);
	\\
	\\CREATE TABLE idle_work (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    window_id INTEGER NOT NULL,
	\\    end_ns INTEGER NOT NULL,
	\\    op TEXT NOT NULL,
	\\    count INTEGER NOT NULL
	\\);
	\\
	\\CREATE TABLE size_requests (
	\\    id INTEGER PRIMARY KEY,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    window_id INTEGER NOT NULL,
	\\    sync_id INTEGER,
	\\    end_ns INTEGER NOT NULL,
	\\    path TEXT NOT NULL,
	\\    view TEXT NOT NULL,
	\\    count INTEGER NOT NULL
	\\);
	\\CREATE INDEX size_requests_by_sync ON size_requests (sync_id);
	\\
	\\CREATE TABLE surface_frames (
	\\    id INTEGER PRIMARY KEY,
	\\    tick_id INTEGER NOT NULL,
	\\    surface_id INTEGER NOT NULL,
	\\    surface TEXT NOT NULL,
	\\    renderer TEXT NOT NULL CHECK (renderer IN ('metal', 'core-graphics')),
	\\    refresh_ns INTEGER NOT NULL,
	\\    target_ns INTEGER NOT NULL,
	\\    drawn_for_ns INTEGER NOT NULL,
	\\    draw_ns INTEGER NOT NULL,
	\\    presented_ns INTEGER,
	\\    gpu_ns INTEGER,
	\\    skipped INTEGER NOT NULL CHECK (skipped IN (0, 1))
	\\);
	\\CREATE INDEX frames_by_tick ON surface_frames (tick_id);
	\\
	\\CREATE TABLE audio_clicks (
	\\    id INTEGER PRIMARY KEY,
	\\    heard_ns INTEGER NOT NULL,
	\\    latency_ns INTEGER NOT NULL
	\\);
	\\
	\\-- Records the buffer refused. Every loss is counted here.
	\\CREATE TABLE gaps (
	\\    id INTEGER PRIMARY KEY,
	\\    seq_start INTEGER NOT NULL DEFAULT 0,
	\\    seq_end INTEGER NOT NULL DEFAULT 0,
	\\    thread_id INTEGER NOT NULL REFERENCES threads (id),
	\\    family TEXT NOT NULL,
	\\    lost INTEGER NOT NULL,
	\\    dropped INTEGER NOT NULL DEFAULT 0,
	\\    first_ns INTEGER NOT NULL,
	\\    last_ns INTEGER NOT NULL
	\\);
	\\

expect Queries.capture_schema == "15"
expect Queries.all.len() == 25
expect Queries.all.all(|entry| !entry.name.is_empty() and entry.filename == "${entry.name}.sql" and !entry.sql.is_empty())
expect Queries.find("checks").is_ok() and Queries.find("native").is_ok() and Queries.find("growth").is_ok()
expect Queries.schema_sql.contains("CREATE TABLE metadata") and Queries.schema_sql.contains("CREATE TABLE transitions") and Queries.schema_sql.contains("CREATE TABLE spec_rules")
