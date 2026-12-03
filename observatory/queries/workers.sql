-- workers.sql: which threads used the CPU, what did worker threads spend
-- their time on, and did work queue up?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/workers.sql
--
-- CPU time comes from the writer's 100 ms samples (GetThreadTimes), so it
-- is there at every detail level. Job spans (Roc worker jobs, effect
-- jobs, image decodes, shader renders, storage writes, saves) need
-- --host-observe-detail=standard or full.

-- 1. CPU time per thread, from its last sample.
WITH
wanted (family) AS (SELECT 'threads' UNION ALL SELECT 'samples'),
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
session AS (
    SELECT MAX(ts_ns) AS ns FROM samples
),
cpu AS (
    SELECT
        thread_id,
        MAX(user_ns) AS user_ns,
        MAX(kernel_ns) AS kernel_ns,
        COUNT(*) AS samples
    FROM thread_samples
    GROUP BY thread_id
),
report AS (
    SELECT
        t.id AS thread_id,
        t.name AS thread,
        t.os_tid,
        ROUND(t.first_ns / 1000000.0, 2) AS first_seen_ms,
        c.samples,
        ROUND(c.user_ns / 1000000.0, 2) AS user_ms,
        ROUND(c.kernel_ns / 1000000.0, 2) AS kernel_ms,
        ROUND(100.0 * (c.user_ns + c.kernel_ns) / NULLIF(session.ns - t.first_ns, 0), 2) AS cpu_pct_since_start
    FROM threads AS t
    LEFT JOIN cpu AS c ON c.thread_id = t.id
    CROSS JOIN session
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.user_ms + r.kernel_ms DESC;

-- 2. Spans off the UI thread, by thread and span: jobs and their cost.
--    p95 is nearest rank.
WITH
wanted (family) AS (SELECT 'spans'),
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
ranked AS (
    SELECT
        t.name AS thread,
        s.span,
        s.end_ns - s.start_ns AS v,
        ROW_NUMBER() OVER (PARTITION BY t.name, s.span ORDER BY s.end_ns - s.start_ns) AS rn,
        COUNT(*) OVER (PARTITION BY t.name, s.span) AS n
    FROM spans AS s
    JOIN threads AS t ON t.id = s.thread_id
    WHERE t.name <> 'ui' AND s.depth = 0
),
report AS (
    SELECT
        thread,
        span,
        MAX(n) AS jobs,
        ROUND(SUM(v) / 1000000.0, 2) AS total_ms,
        ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) / 1000000.0, 2) AS p50_ms,
        ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) / 1000000.0, 2) AS p95_ms,
        ROUND(MAX(v) / 1000000.0, 2) AS max_ms
    FROM ranked
    GROUP BY thread, span
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC;

-- 3. Queues over time, one row per second: the deepest effect queue,
--    running workers, image backlog and storage queue seen in its samples.
WITH
wanted (family) AS (SELECT 'samples'),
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
report AS (
    SELECT
        ts_ns / 1000000000 AS second,
        COUNT(*) AS samples,
        MAX(effects_queued) AS max_effects_queued,
        MAX(workers_running) AS max_workers_running,
        MAX(raster_backlog) AS max_raster_backlog,
        MAX(storage_queued) AS max_storage_queued
    FROM samples
    GROUP BY ts_ns / 1000000000
    HAVING MAX(effects_queued) + MAX(workers_running) + MAX(raster_backlog) + MAX(storage_queued) > 0
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.second;
