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
-- change_pct is (b - a) / a. Compare captures of the same
-- app doing the same thing at the same detail level, such as two spec
-- runs: the times depend on the machine and what else it was doing.
-- Percentiles are nearest rank.

-- 1. Distributions side by side.
WITH
wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns' UNION ALL SELECT 'syncs'),
side_evidence (side, family, status, omitted, reason) AS (
    SELECT 'a', w.family, m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
    UNION ALL
    SELECT 'b', w.family, m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
),
evidence AS (
    SELECT
        family,
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM side_evidence
    GROUP BY family
),
metrics (ord, metric, family) AS (
    SELECT 1, 'tick', 'ticks'
    UNION ALL SELECT 2, 'turn', 'turns'
    UNION ALL SELECT 3, 'sync', 'syncs'
    UNION ALL SELECT 4, 'paint', 'ticks'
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
stat_rows (metric, ord, stat, a, b) AS (
    SELECT m.metric, m.ord * 10 + 1, 'count', COALESCE(a.n, 0), COALESCE(b.n, 0)
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 2, 'p50_ms', ROUND(a.p50 / 1000000.0, 2), ROUND(b.p50 / 1000000.0, 2)
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 3, 'p95_ms', ROUND(a.p95 / 1000000.0, 2), ROUND(b.p95 / 1000000.0, 2)
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
    UNION ALL
    SELECT m.metric, m.ord * 10 + 4, 'max_ms', ROUND(a.max / 1000000.0, 2), ROUND(b.max / 1000000.0, 2)
    FROM metrics AS m LEFT JOIN stats AS a ON a.side = 'a' AND a.metric = m.metric LEFT JOIN stats AS b ON b.side = 'b' AND b.metric = m.metric
)
SELECT
    r.metric,
    r.stat,
    e.evidence_status,
    e.evidence_reason,
    r.a,
    r.b,
    ROUND(r.b - r.a, 2) AS change,
    ROUND(100.0 * (r.b - r.a) / NULLIF(r.a, 0), 2) AS change_pct
FROM stat_rows AS r
JOIN metrics AS m ON m.metric = r.metric
JOIN evidence AS e ON e.family = m.family
ORDER BY r.ord;

-- 2. Totals and rates side by side.
WITH
wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns' UNION ALL SELECT 'syncs' UNION ALL SELECT 'sync_work'),
side_evidence (side, family, status, omitted, reason) AS (
    SELECT 'a', w.family, m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN main.measurement_status AS m ON m.family = w.family
    UNION ALL
    SELECT 'b', w.family, m.status, m.omitted_events, m.reason
    FROM wanted AS w LEFT JOIN other.measurement_status AS m ON m.family = w.family
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(side || ' ' || family || '=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM side_evidence
),
a AS (
    SELECT
        (SELECT MAX(end_ns) - MIN(start_ns) FROM main.ticks) AS span_ns,
        (SELECT SUM(end_ns - start_ns) FROM main.ticks) AS busy_ns,
        (SELECT COUNT(*) FROM main.turns) AS turns,
        (SELECT SUM(end_ns - start_ns) FROM main.turns) AS turn_ns,
        (SELECT SUM(command_bytes) FROM main.turns) AS command_bytes,
        (SELECT SUM(alloc_bytes) FROM main.turns) AS alloc_bytes,
        (SELECT COUNT(*) FROM main.syncs) AS syncs,
        (SELECT SUM(count) FROM main.sync_work) AS sync_work
),
b AS (
    SELECT
        (SELECT MAX(end_ns) - MIN(start_ns) FROM other.ticks) AS span_ns,
        (SELECT SUM(end_ns - start_ns) FROM other.ticks) AS busy_ns,
        (SELECT COUNT(*) FROM other.turns) AS turns,
        (SELECT SUM(end_ns - start_ns) FROM other.turns) AS turn_ns,
        (SELECT SUM(command_bytes) FROM other.turns) AS command_bytes,
        (SELECT SUM(alloc_bytes) FROM other.turns) AS alloc_bytes,
        (SELECT COUNT(*) FROM other.syncs) AS syncs,
        (SELECT SUM(count) FROM other.sync_work) AS sync_work
),
stat_rows (ord, stat, a, b) AS (
    SELECT 1, 'span_ms', ROUND(a.span_ns / 1000000.0, 2), ROUND(b.span_ns / 1000000.0, 2) FROM a, b
    UNION ALL SELECT 2, 'busy_ms', ROUND(a.busy_ns / 1000000.0, 2), ROUND(b.busy_ns / 1000000.0, 2) FROM a, b
    UNION ALL SELECT 3, 'turns', a.turns, b.turns FROM a, b
    UNION ALL SELECT 4, 'turn_ms', ROUND(a.turn_ns / 1000000.0, 2), ROUND(b.turn_ns / 1000000.0, 2) FROM a, b
    UNION ALL SELECT 5, 'turns_per_s', ROUND(a.turns * 1e9 / NULLIF(a.span_ns, 0), 2), ROUND(b.turns * 1e9 / NULLIF(b.span_ns, 0), 2) FROM a, b
    UNION ALL SELECT 6, 'command_bytes', a.command_bytes, b.command_bytes FROM a, b
    UNION ALL SELECT 7, 'command_bytes_per_turn', ROUND(1.0 * a.command_bytes / NULLIF(a.turns, 0), 2), ROUND(1.0 * b.command_bytes / NULLIF(b.turns, 0), 2) FROM a, b
    UNION ALL SELECT 8, 'alloc_bytes_per_turn', ROUND(1.0 * a.alloc_bytes / NULLIF(a.turns, 0), 2), ROUND(1.0 * b.alloc_bytes / NULLIF(b.turns, 0), 2) FROM a, b
    UNION ALL SELECT 9, 'syncs', a.syncs, b.syncs FROM a, b
    UNION ALL SELECT 10, 'sync_work', a.sync_work, b.sync_work FROM a, b
    UNION ALL SELECT 11, 'sync_work_per_sync', ROUND(1.0 * a.sync_work / NULLIF(a.syncs, 0), 2), ROUND(1.0 * b.sync_work / NULLIF(b.syncs, 0), 2) FROM a, b
)
SELECT
    r.stat,
    e.evidence_status,
    e.evidence_reason,
    r.a,
    r.b,
    ROUND(r.b - r.a, 2) AS change,
    ROUND(100.0 * (r.b - r.a) / NULLIF(r.a, 0), 2) AS change_pct
FROM stat_rows AS r, evidence AS e
ORDER BY r.ord;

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
        group_concat(side || ' turns=' || COALESCE(status || CASE WHEN reason <> '' THEN ' (' || reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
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
