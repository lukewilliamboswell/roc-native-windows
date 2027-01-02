-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- workers.sql: which threads used the CPU, what did worker threads spend
-- their time on, and did work queue up?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/workers.sql
--
-- CPU time comes from per-thread samples. The other sections use job
-- spans and queue samples. Check evidence_reason for the families this
-- capture provides.

-- 1. CPU time per thread, from its last sample.
WITH
wanted (family) AS (SELECT 'threads' UNION ALL SELECT 'samples' UNION ALL SELECT 'thread_samples'),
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

-- 2. Spans off the UI thread, by thread and span type. One job can make several calls.
--    `database-busy` is how long jobs waited for a database, and `database-close`
--    how long each close took. The threads of the system's pool have no names.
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
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
ranked AS (
    SELECT
        COALESCE(t.name, 'system pool') AS thread,
        s.span,
        s.end_ns - s.start_ns AS v,
        ROW_NUMBER() OVER (PARTITION BY t.name, s.span ORDER BY s.end_ns - s.start_ns) AS rn,
        COUNT(*) OVER (PARTITION BY t.name, s.span) AS n
    FROM spans AS s
    LEFT JOIN threads AS t ON t.id = s.thread_id
    WHERE t.name IS NOT 'ui' AND s.depth = 0
),
report AS (
    SELECT
        thread,
        span,
        MAX(n) AS spans,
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
--    and the most running workers seen in its samples.
WITH
wanted (family) AS (SELECT 'samples'),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
             THEN '; raster and storage queues were not measured on macOS' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
report AS (
    SELECT
        ts_ns / 1000000000 AS second,
        COUNT(*) AS samples,
        MAX(effects_queued) AS max_effects_queued,
        MAX(workers_running) AS max_workers_running,
        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE MAX(raster_backlog) END AS max_raster_backlog,
        CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN NULL ELSE MAX(storage_queued) END AS max_storage_queued
    FROM samples
    GROUP BY ts_ns / 1000000000
    HAVING MAX(effects_queued) + MAX(workers_running)
         + CASE WHEN (SELECT value FROM metadata WHERE key = 'platform') = 'macos' THEN 0 ELSE MAX(raster_backlog) + MAX(storage_queued) END > 0
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.second;

-- 4. Ended jobs, with time waiting for a free worker, time in Roc and waits in hosted functions.
--    `ready_ms` is how long a started job could have run and had no thread. `gave_way` counts
--    how often it let others go first after a slice of 10 ms.
--    A job whose cpu_ms is far below its run_ms waited for a processor, a lock or the system.
-- `task_peak_mib` is the largest peak of any job of the task. Compare it with `limit_mib`.
-- The peak of a `lost-memory` job has the size that it asked for as it passed its limit.
WITH
wanted (family) AS (SELECT 'worker_jobs'),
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
report AS (
    SELECT j.id AS job_id, j.effect_id, t.name AS thread, j.task, j.outcome, j.wait,
           ROUND(j.queued_ns / 1000000.0, 2) AS queued_ms,
           ROUND((j.started_ns - j.queued_ns) / 1000000.0, 2) AS wait_ms,
           ROUND(j.run_ns / 1000000.0, 2) AS run_ms, ROUND(j.cpu_ns / 1000000.0, 2) AS cpu_ms, j.waits,
           ROUND(j.ready_ns / 1000000.0, 2) AS ready_ms, j.gave_way, j.refusals,
           ROUND((j.cancel_done_ns - j.cancel_requested_ns) / 1000000.0, 2) AS stop_ms, j.stop_tries,
           ROUND((j.ended_ns - j.queued_ns) / 1000000.0, 2) AS total_ms,
           j.alloc_calls, j.alloc_bytes, j.prepare_alloc_calls, j.prepare_alloc_bytes,
           ROUND(j.peak_bytes / 1048576.0, 2) AS peak_mib,
           ROUND(MAX(j.peak_bytes) OVER (PARTITION BY j.task) / 1048576.0, 2) AS task_peak_mib,
           NULLIF(j.declared_bytes, 0) / 1048576 AS limit_mib,
           ROUND(j.retained_bytes / 1048576.0, 2) AS kept_mib
    FROM worker_jobs AS j JOIN threads AS t ON t.id = j.thread_id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC, r.job_id;

-- 5. Each task's jobs, and how many of them prepared a state. `alloc_bytes` is
--    what the jobs' own calls allocated, and `prepare_alloc_bytes` what the
--    preparations did. A task that prepares for nearly every job gets no use of
--    what its workers keep: its input changes each time, or its jobs are stopped.
--    `gave_way` counts how often its jobs let others go first after a slice, and
--    `refusals` how often one was asked once more because it was in a call of the
--    host. `ready_ms` is how long its started jobs had no thread though they could run.
WITH
wanted (family) AS (SELECT 'worker_jobs'),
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
report AS (
    SELECT task, COUNT(*) AS jobs,
           SUM(prepare_alloc_calls > 0) AS prepared,
           SUM(alloc_calls) AS alloc_calls, SUM(alloc_bytes) AS alloc_bytes,
           SUM(prepare_alloc_calls) AS prepare_alloc_calls, SUM(prepare_alloc_bytes) AS prepare_alloc_bytes,
           ROUND(MAX(retained_bytes) / 1048576.0, 2) AS most_kept_mib,
           SUM(waits) AS waits, SUM(gave_way) AS gave_way, SUM(refusals) AS refusals,
           ROUND(SUM(ready_ns) / 1000000.0, 2) AS ready_ms, ROUND(MAX(ready_ns) / 1000000.0, 2) AS longest_ready_ms
    FROM worker_jobs GROUP BY task
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e LEFT JOIN report AS r ON 1
ORDER BY r.prepared DESC, r.jobs DESC, r.task;
