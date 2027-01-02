-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- compare.sql: how does one capture differ from another?
--
--   sqlite3 -readonly -header -column -cmd "ATTACH 'after.db' AS other" before.db < observatory/queries/compare.sql
--
-- PowerShell has no `<`, so read the file instead:
--
--   sqlite3 -readonly -header -column -cmd "ATTACH 'after.db' AS other" before.db ".read observatory/queries/compare.sql"
--
-- The capture opened on the command line is `a` (the baseline) and the
-- one attached as `other` is `b`; -readonly applies to both. The path in
-- the ATTACH is a SQL string, so double any single quote in it.
-- change_pct is 100 * (b - a) / a, computed before rounding. Compare captures of the same
-- app doing the same thing at the same detail level, such as two spec
-- runs: the times depend on the machine and what else it was doing.
-- Percentiles are nearest rank. sync_work, appkit_work and request_work add up
-- only the counters that both captures have, and evidence_reason names the
-- others.

-- 1. Distributions side by side.
WITH
wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('paint')),
side_evidence (side, family, status, omitted, reason) AS (
    SELECT 'a', w.family,
        COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN (SELECT status FROM main.measurement_status WHERE family = 'ticks') END),
        COALESCE(m.omitted_events, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN (SELECT omitted_events FROM main.measurement_status WHERE family = 'ticks') END),
        COALESCE(m.reason, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN 'paint_ns from ticks' END)
    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
    UNION ALL
    SELECT 'b', w.family,
        COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN (SELECT status FROM other.measurement_status WHERE family = 'ticks') END),
        COALESCE(m.omitted_events, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN (SELECT omitted_events FROM other.measurement_status WHERE family = 'ticks') END),
        COALESCE(m.reason, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') <> 'macos'
            THEN 'paint_ns from ticks' END)
    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
),
evidence AS (
    SELECT
        family,
        MAX(side = 'a' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS a_missing,
        MAX(side = 'b' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS b_missing,
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, CASE WHEN family = 'paint' THEN 'paint timings were not recorded' ELSE 'no status row' END), '; ')
            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
                THEN '; b: lossless recording, timings include producer waits' ELSE '' END AS evidence_reason
    FROM side_evidence
    GROUP BY family
),
metrics (ord, metric, family) AS (
    SELECT 1, 'tick', 'ticks'
    UNION ALL SELECT 2, 'turn', 'turns'
    UNION ALL SELECT 3, 'sync', 'syncs'
    UNION ALL SELECT 4, 'paint', 'paint'
),
durations (side, metric, v) AS (
    SELECT 'a', 'tick', end_ns - start_ns FROM main.ticks
    UNION ALL SELECT 'a', 'turn', end_ns - start_ns FROM main.turns
    UNION ALL SELECT 'a', 'sync', end_ns - start_ns FROM main.syncs
    UNION ALL SELECT 'a', 'paint', paint_ns FROM main.ticks WHERE paint_ns > 0
    UNION ALL SELECT 'b', 'tick', end_ns - start_ns FROM other.ticks
    UNION ALL SELECT 'b', 'turn', end_ns - start_ns FROM other.turns
    UNION ALL SELECT 'b', 'sync', end_ns - start_ns FROM other.syncs
    UNION ALL SELECT 'b', 'paint', paint_ns FROM other.ticks WHERE paint_ns > 0
),
ranked AS (
    SELECT
        side, metric, v,
        ROW_NUMBER() OVER (PARTITION BY side, metric ORDER BY v) AS rn,
        COUNT(*) OVER (PARTITION BY side, metric) AS n
    FROM durations
),
stats AS (
    SELECT
        side,
        metric,
        MAX(n) AS n,
        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) AS p50,
        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
        MAX(v) AS max
    FROM ranked
    GROUP BY side, metric
),
stat_rows (metric, ord, stat, scale, a, b) AS (
    SELECT m.metric, m.ord * 10 + 1, 'count', NULL, COALESCE(a.n, 0), COALESCE(b.n, 0)
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 2, 'p50_ms', 1000000.0, a.p50, b.p50
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 3, 'p95_ms', 1000000.0, a.p95, b.p95
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 4, 'max_ms', 1000000.0, a.max, b.max
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
),
report AS (
    SELECT r.metric, r.ord, r.stat, r.scale, e.evidence_status, e.evidence_reason,
           CASE WHEN NOT e.a_missing THEN r.a END AS a,
           CASE WHEN NOT e.b_missing THEN r.b END AS b
    FROM stat_rows AS r
    JOIN metrics AS m ON m.metric = r.metric
    JOIN evidence AS e ON e.family = m.family
)
SELECT
    metric,
    stat,
    evidence_status,
    evidence_reason,
    CASE WHEN scale IS NULL THEN a ELSE ROUND(a / scale, 2) END AS a,
    CASE WHEN scale IS NULL THEN b ELSE ROUND(b / scale, 2) END AS b,
    ROUND((b - a) / COALESCE(scale, 1), 2) AS change,
    ROUND(100.0 * (b - a) / NULLIF(a, 0), 2) AS change_pct
FROM report
ORDER BY ord;

-- 2. Totals and rates side by side.
WITH
ticks_by_side AS (
    SELECT 'a' AS side, id, thread_id, run_loop_id, start_ns, end_ns, suspended_ns
    FROM main.ticks WHERE kind <> 'poll'
    UNION ALL
    SELECT 'b', id, thread_id, run_loop_id, start_ns, end_ns, suspended_ns
    FROM other.ticks WHERE kind <> 'poll'
),
host_ticks AS (
    SELECT *, MAX(end_ns) OVER (
        PARTITION BY side, thread_id, run_loop_id ORDER BY start_ns, end_ns DESC, id
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
    ) AS preceding_end
    FROM ticks_by_side
),
busy AS (
    SELECT side, SUM(MAX(end_ns - start_ns - suspended_ns, 0)) AS ns
    FROM host_ticks
    WHERE preceding_end IS NULL OR end_ns > preceding_end
    GROUP BY side
),
-- The counters that both recordings have. A recording names its counters in
-- metadata, so one it names and has no row for is zero.
gaps (op, gap) AS (
    SELECT o.op, 'not recorded ' || l.side
    FROM (SELECT op FROM main.sync_work UNION SELECT op FROM other.sync_work
          UNION SELECT op FROM main.request_work UNION SELECT op FROM other.request_work) AS o
    CROSS JOIN (
        SELECT 'before' AS side, (SELECT value FROM main.metadata WHERE key = 'work_counters') AS names
        UNION ALL SELECT 'after', (SELECT value FROM other.metadata WHERE key = 'work_counters')
    ) AS l
    WHERE COALESCE(instr(',' || l.names || ',', ',' || o.op || ','), 0) = 0
),
a AS (
    SELECT
        (SELECT MAX(end_ns) - MIN(start_ns) FROM main.ticks) AS span_ns,
        CASE WHEN EXISTS (SELECT 1 FROM main.ticks)
             THEN COALESCE((SELECT ns FROM busy WHERE side = 'a'), 0) END AS busy_ns,
        (SELECT COUNT(*) FROM main.turns) AS turns,
        (SELECT SUM(end_ns - start_ns) FROM main.turns) AS turn_ns,
        (SELECT SUM(command_bytes) FROM main.turns) AS command_bytes,
        (SELECT SUM(alloc_bytes) FROM main.turns) AS alloc_bytes,
        (SELECT COUNT(*) FROM main.syncs) AS syncs,
        (SELECT SUM(count) FROM main.sync_work WHERE op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS sync_work,
        (SELECT SUM(count) FROM main.sync_work WHERE op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS appkit_work,
        (SELECT COUNT(DISTINCT request) FROM main.effects) AS requests,
        (SELECT SUM(count) FROM main.request_work WHERE op NOT LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_work,
        (SELECT SUM(count) FROM main.request_work WHERE op LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_bytes
),
b AS (
    SELECT
        (SELECT MAX(end_ns) - MIN(start_ns) FROM other.ticks) AS span_ns,
        CASE WHEN EXISTS (SELECT 1 FROM other.ticks)
             THEN COALESCE((SELECT ns FROM busy WHERE side = 'b'), 0) END AS busy_ns,
        (SELECT COUNT(*) FROM other.turns) AS turns,
        (SELECT SUM(end_ns - start_ns) FROM other.turns) AS turn_ns,
        (SELECT SUM(command_bytes) FROM other.turns) AS command_bytes,
        (SELECT SUM(alloc_bytes) FROM other.turns) AS alloc_bytes,
        (SELECT COUNT(*) FROM other.syncs) AS syncs,
        (SELECT SUM(count) FROM other.sync_work WHERE op NOT IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS sync_work,
        (SELECT SUM(count) FROM other.sync_work WHERE op IN ('constraint-pass', 'size-request', 'view-measure', 'text-layout') AND op NOT IN (SELECT op FROM gaps)) AS appkit_work,
        (SELECT COUNT(DISTINCT request) FROM other.effects) AS requests,
        (SELECT SUM(count) FROM other.request_work WHERE op NOT LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_work,
        (SELECT SUM(count) FROM other.request_work WHERE op LIKE '%-bytes' AND op NOT IN (SELECT op FROM gaps)) AS request_bytes
),
stat_rows (ord, stat, family, also, scale, a, b) AS (
    SELECT 1, 'span_ms', 'ticks', NULL, 1000000.0, a.span_ns, b.span_ns FROM a, b
    UNION ALL SELECT 2, 'busy_ms', 'ticks', NULL, 1000000.0, a.busy_ns, b.busy_ns FROM a, b
    UNION ALL SELECT 3, 'turns', 'turns', NULL, NULL, a.turns, b.turns FROM a, b
    UNION ALL SELECT 4, 'turn_ms', 'turns', NULL, 1000000.0, a.turn_ns, b.turn_ns FROM a, b
    UNION ALL SELECT 5, 'turns_per_s', 'turns', 'ticks', 1.0,
        a.turns * 1e9 / NULLIF(a.span_ns, 0), b.turns * 1e9 / NULLIF(b.span_ns, 0) FROM a, b
    UNION ALL SELECT 6, 'command_bytes', 'turns', NULL, NULL, a.command_bytes, b.command_bytes FROM a, b
    UNION ALL SELECT 7, 'command_bytes_per_turn', 'turns', NULL, 1.0,
        1.0 * a.command_bytes / NULLIF(a.turns, 0), 1.0 * b.command_bytes / NULLIF(b.turns, 0) FROM a, b
    UNION ALL SELECT 8, 'alloc_bytes_per_turn', 'turns', 'alloc_totals', 1.0,
        1.0 * a.alloc_bytes / NULLIF(a.turns, 0), 1.0 * b.alloc_bytes / NULLIF(b.turns, 0) FROM a, b
    UNION ALL SELECT 9, 'syncs', 'syncs', NULL, NULL, a.syncs, b.syncs FROM a, b
    UNION ALL SELECT 10, 'sync_work', 'sync_work', NULL, NULL, a.sync_work, b.sync_work FROM a, b
    UNION ALL SELECT 11, 'sync_work_per_sync', 'sync_work', 'syncs', 1.0,
        1.0 * a.sync_work / NULLIF(a.syncs, 0), 1.0 * b.sync_work / NULLIF(b.syncs, 0) FROM a, b
    UNION ALL SELECT 12, 'appkit_work', 'sync_work', NULL, NULL, a.appkit_work, b.appkit_work FROM a, b
    UNION ALL SELECT 13, 'requests', 'effects', NULL, NULL, a.requests, b.requests FROM a, b
    UNION ALL SELECT 14, 'request_work', 'request_work', NULL, NULL, a.request_work, b.request_work FROM a, b
    UNION ALL SELECT 15, 'request_bytes', 'request_work', NULL, NULL, a.request_bytes, b.request_bytes FROM a, b
),
wanted (stat, family) AS (
    SELECT stat, family FROM stat_rows
    UNION ALL SELECT stat, also FROM stat_rows WHERE also IS NOT NULL
),
side_evidence (stat, side, family, status, omitted, reason, platform) AS (
    SELECT w.stat, 'a', w.family, m.status, m.omitted_events, m.reason,
           (SELECT value FROM main.metadata WHERE key = 'platform')
    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
    UNION ALL
    SELECT w.stat, 'b', w.family, m.status, m.omitted_events, m.reason,
           (SELECT value FROM other.metadata WHERE key = 'platform')
    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
),
evidence AS (
    SELECT
        stat,
        MAX(side = 'a' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS a_missing,
        MAX(side = 'b' AND COALESCE(status, '') NOT IN ('complete', 'partial')) AS b_missing,
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            -- macOS reports a single dropped frame in both families.
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(
                CASE WHEN stat = 'sync_work_per_sync' AND family = 'sync_work' AND platform = 'macos'
                     THEN 0 ELSE omitted END
            ) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || ' ' || family || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
                THEN '; b: lossless recording, timings include producer waits' ELSE '' END
        || CASE WHEN MAX(family IN ('sync_work', 'request_work')) THEN COALESCE((SELECT '; left out: ' || group_concat(op || ' (' || gap || ')', ', ') FROM gaps), '') ELSE '' END AS evidence_reason
    FROM side_evidence
    GROUP BY stat
),
report AS (
    SELECT r.ord, r.stat, r.scale, e.evidence_status, e.evidence_reason,
           CASE WHEN NOT e.a_missing THEN r.a END AS a,
           CASE WHEN NOT e.b_missing THEN r.b END AS b
    FROM stat_rows AS r
    JOIN evidence AS e ON e.stat = r.stat
)
SELECT
    stat,
    evidence_status,
    evidence_reason,
    CASE WHEN scale IS NULL THEN a ELSE ROUND(a / scale, 2) END AS a,
    CASE WHEN scale IS NULL THEN b ELSE ROUND(b / scale, 2) END AS b,
    ROUND((b - a) / COALESCE(scale, 1), 2) AS change,
    ROUND(100.0 * (b - a) / NULLIF(a, 0), 2) AS change_pct
FROM report
ORDER BY ord;

-- 3. Handlers whose total turn time changed most.
WITH
wanted (family) AS (SELECT 'turns'),
side_evidence (side, status, omitted, reason) AS (
    SELECT 'a', m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
    UNION ALL
    SELECT 'b', m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || ' turns=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM main.metadata WHERE key = 'pressure') = 'wait'
                THEN '; a: lossless recording, timings include producer waits' ELSE '' END
        || CASE WHEN (SELECT value FROM other.metadata WHERE key = 'pressure') = 'wait'
                THEN '; b: lossless recording, timings include producer waits' ELSE '' END AS evidence_reason
    FROM side_evidence
),
both_sides (side, kind, node, handler, turns, ns) AS (
    SELECT 'a', kind, node, handler, COUNT(*), SUM(end_ns - start_ns) FROM main.turns GROUP BY kind, node, handler
    UNION ALL
    SELECT 'b', kind, node, handler, COUNT(*), SUM(end_ns - start_ns) FROM other.turns GROUP BY kind, node, handler
),
report AS (
    SELECT
        kind,
        node,
        handler,
        SUM(CASE WHEN side = 'a' THEN turns ELSE 0 END) AS a_turns,
        SUM(CASE WHEN side = 'b' THEN turns ELSE 0 END) AS b_turns,
        ROUND(SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END) / 1000000.0, 2) AS a_total_ms,
        ROUND(SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) / 1000000.0, 2) AS b_total_ms,
        ROUND((SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) - SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END)) / 1000000.0, 2) AS change_ms
    FROM both_sides
    GROUP BY kind, node, handler
    ORDER BY ABS(SUM(CASE WHEN side = 'b' THEN ns ELSE 0 END) - SUM(CASE WHEN side = 'a' THEN ns ELSE 0 END)) DESC
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY ABS(r.change_ms) DESC;

-- 4. Which views asked for a new size more often, or less often. sync_id is
-- empty between updates, so in_updates tells the two apart.
WITH
side_evidence (side, status, omitted, reason) AS (
    SELECT 'a', m.status, m.omitted_events, m.reason
    FROM (SELECT 1) LEFT JOIN main.measurement_status AS m ON m.family = 'size_requests'
    UNION ALL
    SELECT 'b', m.status, m.omitted_events, m.reason
    FROM (SELECT 1) LEFT JOIN other.measurement_status AS m ON m.family = 'size_requests'
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || ' size_requests=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM side_evidence
),
both_sides (side, path, view, in_updates, count) AS (
    SELECT 'a', path, view, sync_id IS NOT NULL, count FROM main.size_requests
    UNION ALL
    SELECT 'b', path, view, sync_id IS NOT NULL, count FROM other.size_requests
),
report AS (
    SELECT path, view, in_updates,
        SUM(CASE WHEN side = 'a' THEN count ELSE 0 END) AS a_requests,
        SUM(CASE WHEN side = 'b' THEN count ELSE 0 END) AS b_requests
    FROM both_sides
    GROUP BY path, view, in_updates
    HAVING a_requests <> b_requests
    ORDER BY ABS(b_requests - a_requests) DESC, path, view, in_updates
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY ABS(r.b_requests - r.a_requests) DESC, r.path, r.view, r.in_updates;
