-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- summary.sql: how long do ticks, Roc turns, syncs and paints take, and
-- how much work does the app send?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/summary.sql
--
-- Percentiles are nearest rank: the value at rank ceil(p * n / 100) of
-- the n values sorted ascending. Times are milliseconds.

-- 1. Duration distributions. Older hosts left paint_ns at zero and
--    had no status for paint timings. Keep that distinct from no paints.
WITH
wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('paint')),
evidence AS (
    SELECT
        w.family,
        CASE
            WHEN COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
                THEN (SELECT status FROM measurement_status WHERE family = 'ticks') END) = 'complete' THEN 'complete'
            WHEN COALESCE(m.status, CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
                THEN (SELECT status FROM measurement_status WHERE family = 'ticks') END) = 'partial'
                THEN 'partial: ' || COALESCE(m.omitted_events, (SELECT omitted_events FROM measurement_status WHERE family = 'ticks')) || ' omitted'
            ELSE 'not known'
        END AS evidence_status,
        w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END,
            CASE WHEN w.family = 'paint' AND COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
                 THEN COALESCE((SELECT status || ' (paint_ns from ticks)' FROM measurement_status WHERE family = 'ticks'), 'no status row')
                 WHEN w.family = 'paint' THEN 'paint timings were not recorded' ELSE 'no status row' END)
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
metrics (ord, metric, family) AS (
    SELECT 1, 'tick', 'ticks'
    UNION ALL SELECT 2, 'turn', 'turns'
    UNION ALL SELECT 3, 'sync', 'syncs'
    UNION ALL SELECT 4, 'paint', 'paint'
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
    CASE WHEN e.evidence_status <> 'not known' THEN COALESCE(s.n, 0) END AS count,
    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.total / 1000000.0, 2) END AS total_ms,
    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p50 / 1000000.0, 2) END AS p50_ms,
    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p95 / 1000000.0, 2) END AS p95_ms,
    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.p99 / 1000000.0, 2) END AS p99_ms,
    CASE WHEN e.evidence_status <> 'not known' THEN ROUND(s.max / 1000000.0, 2) END AS max_ms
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
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN NOT EXISTS (
                SELECT 1 FROM measurement_status
                WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
            ) THEN '; allocation totals were not recorded' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
                THEN '; raster queue counts were not recorded' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
-- Synchronous ticks in one loop either nest or run end to end. An
-- enclosing tick accounts for its same-loop children once.
host_ticks AS (
    SELECT *, MAX(end_ns) OVER (
        PARTITION BY thread_id, run_loop_id ORDER BY start_ns, end_ns DESC, id
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
    ) AS preceding_end
    FROM ticks WHERE kind <> 'poll'
),
span AS (
    SELECT
        MAX(end_ns) - MIN(start_ns) AS ns,
        COUNT(*) AS ticks,
        COALESCE((SELECT SUM(MAX(end_ns - start_ns - suspended_ns, 0))
                  FROM host_ticks WHERE preceding_end IS NULL OR end_ns > preceding_end), 0) AS busy_ns,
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
    CASE WHEN EXISTS (
            SELECT 1 FROM measurement_status
            WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
        ) THEN ROUND(span.alloc_bytes * 1e9 / NULLIF(span.ns, 0), 2) END AS alloc_bytes_per_s,
    span.effects_started,
    CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE span.rasters_queued END AS rasters_queued,
    ROUND(100.0 * span.busy_ns / NULLIF(span.ns, 0), 2) AS busy_pct
FROM evidence AS e, span, turned;
