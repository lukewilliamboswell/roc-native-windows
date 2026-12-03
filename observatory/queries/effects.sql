-- effects.sql: how long do effects wait, run and take to reach the app?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/effects.sql
--
-- Needs --host-observe-detail=standard or full. Each effect is a run of
-- lifecycle events with one effect_id. Per effect kind:
--
--   queue wait  queued -> started     waiting for a worker
--   run         started -> completed  the work itself
--   delivery    completed -> delivered  waiting for the UI thread's turn
--   total       requested -> delivered
--
-- Effect kinds are the command's effect number:
--
--    1 HTTP request              41 image decode
--    3 timer                     42 clock
--    4 interval                  43 regional settings
--    8 Roc worker                44 timestamp format
--   11, 13, 14 file effects      45, 46 folder write
--   19 clipboard                 47 folder list
--   21 random                    48 file path
--   22 environment               49 bookmark
--   40 folder list               50 open bookmark
--                                51 open folder, 52 open file
--
-- Timers and other effects that never visit a worker have no queue wait
-- or run. Percentiles are nearest rank.

-- 1. Latencies by kind.
WITH
wanted (family) AS (SELECT 'effects'),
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
lifecycle AS (
    SELECT
        effect_id,
        MAX(kind) AS kind,
        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
        MAX(CASE WHEN event = 'completed' THEN ts_ns END) AS completed,
        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered
    FROM effects
    GROUP BY effect_id
),
latencies (kind, ord, metric, v) AS (
    SELECT kind, 1, 'queue wait', started - queued FROM lifecycle WHERE started IS NOT NULL AND queued IS NOT NULL
    UNION ALL SELECT kind, 2, 'run', completed - started FROM lifecycle WHERE completed IS NOT NULL AND started IS NOT NULL
    UNION ALL SELECT kind, 3, 'delivery', delivered - completed FROM lifecycle WHERE delivered IS NOT NULL AND completed IS NOT NULL
    UNION ALL SELECT kind, 4, 'total', delivered - requested FROM lifecycle WHERE delivered IS NOT NULL AND requested IS NOT NULL
),
ranked AS (
    SELECT
        kind, ord, metric, v,
        ROW_NUMBER() OVER (PARTITION BY kind, metric ORDER BY v) AS rn,
        COUNT(*) OVER (PARTITION BY kind, metric) AS n
    FROM latencies
),
report AS (
    SELECT
        kind,
        CASE kind
            WHEN 1 THEN 'http'
            WHEN 3 THEN 'timer'
            WHEN 4 THEN 'interval'
            WHEN 8 THEN 'roc worker'
            WHEN 11 THEN 'file'
            WHEN 13 THEN 'file'
            WHEN 14 THEN 'file'
            WHEN 19 THEN 'clipboard'
            WHEN 21 THEN 'random'
            WHEN 22 THEN 'environment'
            WHEN 40 THEN 'folder list'
            WHEN 41 THEN 'image decode'
            WHEN 42 THEN 'clock'
            WHEN 43 THEN 'regional'
            WHEN 44 THEN 'timestamp format'
            WHEN 45 THEN 'folder write'
            WHEN 46 THEN 'folder write'
            WHEN 47 THEN 'folder list'
            WHEN 48 THEN 'file path'
            WHEN 49 THEN 'bookmark'
            WHEN 50 THEN 'open bookmark'
            WHEN 51 THEN 'open folder'
            WHEN 52 THEN 'open file'
            ELSE 'kind ' || kind
        END AS kind_name,
        ord,
        metric,
        MAX(n) AS effects,
        ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) / 1000000.0, 2) AS p50_ms,
        ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) / 1000000.0, 2) AS p95_ms,
        ROUND(MAX(v) / 1000000.0, 2) AS max_ms,
        ROUND(SUM(v) / 1000000.0, 2) AS total_ms
    FROM ranked
    GROUP BY kind, ord, metric
)
SELECT e.evidence_status, e.evidence_reason, r.kind, r.kind_name, r.metric, r.effects, r.p50_ms, r.p95_ms, r.max_ms, r.total_ms
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.kind, r.ord;

-- 2. Outcomes by kind: how many were requested, finished, cancelled or
--    timed out, and how many are still open at the end of the capture.
WITH
wanted (family) AS (SELECT 'effects'),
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
per_effect AS (
    SELECT
        effect_id,
        MAX(kind) AS kind,
        MAX(event = 'requested') AS requested,
        MAX(event = 'completed') AS completed,
        MAX(event = 'completed' AND outcome = 'ok') AS ok,
        MAX(event = 'completed' AND outcome IS NOT NULL AND outcome NOT IN ('ok', '')) AS failed,
        MAX(event = 'delivered') AS delivered,
        MAX(event = 'cancelled') AS cancelled,
        MAX(event = 'timed-out') AS timed_out,
        SUM(event = 'progress') AS progress,
        SUM(bytes) AS bytes
    FROM effects
    GROUP BY effect_id
),
report AS (
    SELECT
        kind,
        COUNT(*) AS effects,
        SUM(requested) AS requested,
        SUM(completed) AS completed,
        SUM(ok) AS ok,
        SUM(failed) AS failed,
        SUM(delivered) AS delivered,
        SUM(cancelled) AS cancelled,
        SUM(timed_out) AS timed_out,
        SUM(completed = 0 AND cancelled = 0 AND timed_out = 0) AS still_open,
        SUM(progress) AS progress_events,
        SUM(bytes) AS bytes
    FROM per_effect
    GROUP BY kind
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.kind;

-- 3. The 20 effects that took longest from request to delivery.
WITH
wanted (family) AS (SELECT 'effects'),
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
lifecycle AS (
    SELECT
        effect_id,
        MAX(kind) AS kind,
        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
        MAX(CASE WHEN event = 'completed' THEN ts_ns END) AS completed,
        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered,
        MAX(CASE WHEN event = 'delivered' THEN turn_id END) AS turn_id,
        MAX(CASE WHEN event = 'completed' THEN outcome END) AS outcome
    FROM effects
    GROUP BY effect_id
),
report AS (
    SELECT
        effect_id,
        kind,
        ROUND(requested / 1000000.0, 2) AS requested_ms,
        ROUND((started - queued) / 1000000.0, 2) AS queue_wait_ms,
        ROUND((completed - started) / 1000000.0, 2) AS run_ms,
        ROUND((delivered - completed) / 1000000.0, 2) AS delivery_ms,
        ROUND((delivered - requested) / 1000000.0, 2) AS total_ms,
        outcome,
        turn_id AS delivered_in_turn
    FROM lifecycle
    WHERE delivered IS NOT NULL AND requested IS NOT NULL
    ORDER BY delivered - requested DESC
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC;
