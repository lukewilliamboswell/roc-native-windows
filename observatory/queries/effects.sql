-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- effects.sql: how long do effects wait, run and take to reach the app?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/effects.sql
--
-- Each effect is a run of lifecycle events with one request.
-- Check evidence_reason to see whether the host recorded this family.
-- Per effect kind:
--
--   slot wait   waiting -> requested  a post, while as many requests are in
--                                   flight as the app may have
--   queue wait  queued -> started     waiting for a worker
--   run         started -> completed  the work itself
--   delivery    completed -> delivered  waiting for the UI thread's turn
--   total       requested -> delivered, or from waiting on
--
-- Kinds are the platform's service numbers. A page that reloads counts its
-- effect_ids from 1 again, and request tells them apart. A command has a negative
-- capture-local effect_id and no delivery.
--
-- A post that waits has the number of its ticket as its effect_id, from 2^52 on,
-- and gets its own when it is sent.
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
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
lifecycle AS (
    SELECT
        MAX(kind) AS kind,
        MIN(CASE WHEN event = 'waiting' THEN ts_ns END) AS waiting,
        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN ts_ns END) AS completed,
        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered
    FROM effects
    GROUP BY request
),
latencies (kind, ord, metric, v) AS (
    SELECT kind, 0, 'slot wait', requested - waiting FROM lifecycle WHERE requested IS NOT NULL AND waiting IS NOT NULL
    UNION ALL SELECT kind, 1, 'queue wait', started - queued FROM lifecycle WHERE started IS NOT NULL AND queued IS NOT NULL
    UNION ALL SELECT kind, 2, 'run', completed - started FROM lifecycle WHERE completed IS NOT NULL AND started IS NOT NULL
    UNION ALL SELECT kind, 3, 'delivery', delivered - completed FROM lifecycle WHERE delivered IS NOT NULL AND completed IS NOT NULL
    UNION ALL SELECT kind, 4, 'total', delivered - COALESCE(waiting, requested) FROM lifecycle WHERE delivered IS NOT NULL AND requested IS NOT NULL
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
            WHEN 2 THEN 'local storage get'
            WHEN 3 THEN 'timer'
            WHEN 4 THEN 'interval'
            WHEN 8 THEN 'roc worker'
            WHEN 11 THEN 'file read'
            WHEN 12 THEN 'upload'
            WHEN 13 THEN 'file digest'
            WHEN 14 THEN 'file url'
            WHEN 16 THEN 'media changes'
            WHEN 17 THEN 'session storage get'
            WHEN 22 THEN 'environment'
            WHEN 61 THEN 'store file'
            WHEN 62 THEN 'open stored file'
            WHEN 63 THEN 'remove stored file'
            WHEN 65 THEN 'save file'
            WHEN 102 THEN 'local storage set'
            WHEN 103 THEN 'local storage remove'
            WHEN 104 THEN 'session storage set'
            WHEN 105 THEN 'session storage remove'
            WHEN 106 THEN 'window title'
            WHEN 184 THEN 'worker stream'
            WHEN 185 THEN 'keep a worker''s input'
            WHEN 340 THEN 'audio control'
            WHEN 341 THEN 'audio events'
            WHEN 342 THEN 'audio status'
            WHEN 343 THEN 'audio analysis'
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

-- 2. Outcomes by kind: how many waited for a slot, were requested, finished, cancelled or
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
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
per_effect AS (
    SELECT
        MAX(kind) AS kind,
        MAX(event = 'waiting') AS waited,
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
    GROUP BY request
),
report AS (
    SELECT
        kind,
        COUNT(*) AS effects,
        SUM(waited) AS waited,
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

-- 3. The 20 effects that took longest from the request or the start of its wait to delivery.
WITH
wanted (family) AS (SELECT 'effects'),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
lifecycle AS (
    SELECT
        MIN(effect_id) AS effect_id,
        MAX(kind) AS kind,
        MIN(CASE WHEN event = 'waiting' THEN ts_ns END) AS waiting,
        MIN(CASE WHEN event = 'requested' THEN ts_ns END) AS requested,
        MIN(CASE WHEN event = 'queued' THEN ts_ns END) AS queued,
        MIN(CASE WHEN event = 'started' THEN ts_ns END) AS started,
        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN ts_ns END) AS completed,
        MAX(CASE WHEN event = 'delivered' THEN ts_ns END) AS delivered,
        MAX(CASE WHEN event = 'requested' THEN turn_id END) AS requested_in_turn,
        MAX(CASE WHEN event = 'delivered' THEN turn_id END) AS turn_id,
        MAX(CASE WHEN event IN ('completed', 'timed-out') THEN outcome END) AS outcome
    FROM effects
    GROUP BY request
),
report AS (
    SELECT
        effect_id,
        kind,
        ROUND(requested / 1000000.0, 2) AS requested_ms,
        ROUND((requested - waiting) / 1000000.0, 2) AS slot_wait_ms,
        ROUND((started - queued) / 1000000.0, 2) AS queue_wait_ms,
        ROUND((completed - started) / 1000000.0, 2) AS run_ms,
        ROUND((delivered - completed) / 1000000.0, 2) AS delivery_ms,
        ROUND((delivered - COALESCE(waiting, requested)) / 1000000.0, 2) AS total_ms,
        outcome,
        requested_in_turn,
        turn_id AS delivered_in_turn
    FROM lifecycle
    WHERE delivered IS NOT NULL AND requested IS NOT NULL
    ORDER BY delivered - COALESCE(waiting, requested) DESC
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC;

-- 4. What one request of each kind did: the median and the largest count. A
--    request that did none of a kind's work counts as zero. most_in_request is
--    the request of the largest, for `request` in request_work and effects.
--    part 'prepare' is what a job read to prepare a state, and 'after-end' is
--    what was still done for a request that had ended. 'request-bytes' is what
--    the page encoded for the request on the main thread, and `advice` says
--    what to do when a worker's requests carry too much of the app's data. When the app quit while
--    such work went on, its 'after-end' part can be missing or incomplete.
WITH
wanted (family) AS (VALUES ('effects'), ('request_work')),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
ended AS (
    SELECT request, MAX(kind) AS kind
    FROM effects
    GROUP BY request
    HAVING MAX(event IN ('completed', 'timed-out', 'cancelled'))
),
ops AS (
    SELECT DISTINCT e.kind, w.part, w.op
    FROM request_work AS w
    JOIN ended AS e ON e.request = w.request
),
counts AS (
    SELECT e.kind, o.part, o.op, e.request, COALESCE(w.count, 0) AS count
    FROM ended AS e
    JOIN ops AS o ON o.kind = e.kind
    LEFT JOIN request_work AS w ON w.request = e.request AND w.part = o.part AND w.op = o.op
),
ranked AS (
    SELECT
        kind, part, op, request, count,
        ROW_NUMBER() OVER (PARTITION BY kind, part, op ORDER BY count, request DESC) AS rn,
        COUNT(*) OVER (PARTITION BY kind, part, op) AS n
    FROM counts
),
report AS (
    SELECT
        kind,
        CASE kind
            WHEN 1 THEN 'http'
            WHEN 2 THEN 'local storage get'
            WHEN 3 THEN 'timer'
            WHEN 4 THEN 'interval'
            WHEN 8 THEN 'roc worker'
            WHEN 11 THEN 'file read'
            WHEN 12 THEN 'upload'
            WHEN 13 THEN 'file digest'
            WHEN 14 THEN 'file url'
            WHEN 16 THEN 'media changes'
            WHEN 17 THEN 'session storage get'
            WHEN 22 THEN 'environment'
            WHEN 61 THEN 'store file'
            WHEN 62 THEN 'open stored file'
            WHEN 63 THEN 'remove stored file'
            WHEN 65 THEN 'save file'
            WHEN 102 THEN 'local storage set'
            WHEN 103 THEN 'local storage remove'
            WHEN 104 THEN 'session storage set'
            WHEN 105 THEN 'session storage remove'
            WHEN 106 THEN 'window title'
            WHEN 184 THEN 'worker stream'
            WHEN 185 THEN 'keep a worker''s input'
            WHEN 340 THEN 'audio control'
            WHEN 341 THEN 'audio events'
            WHEN 342 THEN 'audio status'
            WHEN 343 THEN 'audio analysis'
            ELSE 'kind ' || kind
        END AS kind_name,
        part,
        op,
        MAX(n) AS requests,
        MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN count END) AS p50,
        MAX(count) AS max,
        SUM(count) AS total,
        MAX(CASE WHEN rn = n THEN request END) AS most_in_request,
        CASE WHEN op = 'request-bytes' AND kind IN (8, 184) AND MAX(count) > 65536
             THEN 'The main thread encodes this data. Name it, load it in the worker''s prepare! and ask over Preparation.keep.' END AS advice
    FROM ranked
    GROUP BY kind, part, op
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.kind, r.part DESC, r.op;
