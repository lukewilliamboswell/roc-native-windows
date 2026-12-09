-- summary.sql: how long do ticks, Roc turns, syncs and paints take, and
-- how much work does the app send?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/summary.sql
--
-- Percentiles are nearest rank: the value at rank ceil(p * n / 100) of
-- the n values sorted ascending. Times are milliseconds.

-- 1. Duration distributions. `paint` is the paint time of each tick that
--    painted, from the summary-level ticks table, so it is there at every
--    detail level.
WITH
wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns' UNION ALL SELECT 'syncs'),
evidence AS (
    SELECT
        w.family,
        CASE
            WHEN m.status = 'complete' THEN 'complete'
            WHEN m.status = 'partial' THEN 'partial: ' || m.omitted_events || ' omitted'
            ELSE 'not known'
        END AS evidence_status,
        w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row') AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
metrics (ord, metric, family) AS (
    SELECT 1, 'tick', 'ticks'
    UNION ALL SELECT 2, 'turn', 'turns'
    UNION ALL SELECT 3, 'sync', 'syncs'
    UNION ALL SELECT 4, 'paint', 'ticks'
),
durations (metric, v) AS (
    SELECT 'tick', end_ns - start_ns FROM ticks
    UNION ALL SELECT 'turn', end_ns - start_ns FROM turns
    UNION ALL SELECT 'sync', end_ns - start_ns FROM syncs
    UNION ALL SELECT 'paint', paint_ns FROM ticks WHERE paint_ns > 0
),
ranked AS (
    SELECT
        metric,
        v,
        ROW_NUMBER() OVER (PARTITION BY metric ORDER BY v) AS rn,
        COUNT(*) OVER (PARTITION BY metric) AS n
    FROM durations
),
stats AS (
    SELECT
        metric,
        MAX(n) AS n,
        SUM(v) AS total,
        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) AS p50,
        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
        MAX(CASE WHEN rn = (n * 99 + 99) / 100 THEN v END) AS p99,
        MAX(v) AS max
    FROM ranked
    GROUP BY metric
)
SELECT
    m.metric,
    e.evidence_status,
    e.evidence_reason,
    COALESCE(s.n, 0) AS count,
    ROUND(s.total / 1000000.0, 2) AS total_ms,
    ROUND(s.p50 / 1000000.0, 2) AS p50_ms,
    ROUND(s.p95 / 1000000.0, 2) AS p95_ms,
    ROUND(s.p99 / 1000000.0, 2) AS p99_ms,
    ROUND(s.max / 1000000.0, 2) AS max_ms
FROM metrics AS m
JOIN evidence AS e ON e.family = m.family
LEFT JOIN stats AS s ON s.metric = m.metric
ORDER BY m.ord;

-- 2. Rates over the span from the first tick's start to the last tick's
--    end. Busy is the share of that span spent inside ticks.
WITH
wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns'),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
span AS (
    SELECT
        MAX(end_ns) - MIN(start_ns) AS ns,
        COUNT(*) AS ticks,
        SUM(end_ns - start_ns) AS busy_ns,
        SUM(command_bytes) AS command_bytes,
        SUM(alloc_bytes) AS alloc_bytes,
        SUM(effects_started) AS effects_started,
        SUM(rasters_queued) AS rasters_queued
    FROM ticks
),
turned AS (
    SELECT COUNT(*) AS turns, SUM(coalesced) AS coalesced FROM turns
)
SELECT
    e.evidence_status,
    e.evidence_reason,
    ROUND(span.ns / 1000000.0, 2) AS span_ms,
    span.ticks,
    turned.turns,
    turned.coalesced AS coalesced_turns,
    ROUND(turned.turns * 1e9 / NULLIF(span.ns, 0), 2) AS turns_per_s,
    ROUND(span.command_bytes * 1e9 / NULLIF(span.ns, 0), 2) AS command_bytes_per_s,
    ROUND(span.alloc_bytes * 1e9 / NULLIF(span.ns, 0), 2) AS alloc_bytes_per_s,
    span.effects_started,
    span.rasters_queued,
    ROUND(100.0 * span.busy_ns / NULLIF(span.ns, 0), 2) AS busy_pct
FROM evidence AS e, span, turned;
