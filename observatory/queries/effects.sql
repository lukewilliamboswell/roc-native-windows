-- effects.sql: how long do effects wait, run and take to reach the app?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/effects.sql
--
-- Recorded at every detail level. Each effect is a run of lifecycle
-- records in `trace` with one effect_id, read here through the `effects`
-- view. Per effect kind:
--
--   queue wait  queued -> started     waiting for a worker
--   run         started -> completed  the work itself
--   delivery    completed -> delivered  waiting for the UI thread's turn
--   total       requested -> delivered
--
-- `kind` is the request's kind number and `kind_name` the host's name for
-- it, such as `http`, `worker` or `file`.
--
-- Timers and other effects that never visit a worker have no queue wait
-- or run. Percentiles are nearest rank.

-- 1. Latencies by kind.
WITH
wanted (family) AS (SELECT 'trace'),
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
        MAX(kind_name) AS kind_name,
        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
        MAX(CASE WHEN event = 'completed' THEN ts_ns END) AS completed,
        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered
    FROM effects
    GROUP BY effect_id
),
latencies (kind, kind_name, ord, metric, v) AS (
    SELECT kind, kind_name, 1, 'queue wait', started - queued FROM lifecycle WHERE started IS NOT NULL AND queued IS NOT NULL
    UNION ALL SELECT kind, kind_name, 2, 'run', completed - started FROM lifecycle WHERE completed IS NOT NULL AND started IS NOT NULL
    UNION ALL SELECT kind, kind_name, 3, 'delivery', delivered - completed FROM lifecycle WHERE delivered IS NOT NULL AND completed IS NOT NULL
    UNION ALL SELECT kind, kind_name, 4, 'total', delivered - requested FROM lifecycle WHERE delivered IS NOT NULL AND requested IS NOT NULL
),
ranked AS (
    SELECT
        kind, kind_name, ord, metric, v,
        ROW_NUMBER() OVER (PARTITION BY kind, metric ORDER BY v) AS rn,
        COUNT(*) OVER (PARTITION BY kind, metric) AS n
    FROM latencies
),
report AS (
    SELECT
        kind,
        MAX(kind_name) AS kind_name,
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
wanted (family) AS (SELECT 'trace'),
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
wanted (family) AS (SELECT 'trace'),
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
