-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- health.sql: is this capture complete, and what did recording cost?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/health.sql
--
-- Read this first. The other queries only report what the capture can
-- support, but this one says why a family is partial or missing: how the
-- session ended, which families lost records (gaps), and how much time
-- the roc-observe writer thread spent.

-- 1. Verdict. evidence_status is 'complete' only when the session ended
--    normally, every recorded family is complete and nothing was lost.
WITH
meta AS (
    SELECT
        (SELECT value FROM metadata WHERE key = 'final_state') AS final_state,
        (SELECT value FROM metadata WHERE key = 'clean_shutdown') AS clean_shutdown,
        (SELECT value FROM metadata WHERE key = 'pressure') AS pressure
),
lost AS (
    SELECT COALESCE(SUM(lost), 0) AS lost, COUNT(DISTINCT family) AS families FROM gaps
),
status AS (
    SELECT
        SUM(status = 'complete') AS complete,
        SUM(status = 'partial') AS partial,
        SUM(status IN ('not_recorded', 'unavailable')) AS absent,
        SUM(status NOT IN ('complete', 'partial', 'not_recorded', 'unavailable')) AS unfinalized
    FROM measurement_status
)
SELECT
    CASE
        WHEN meta.final_state IS NULL OR status.complete IS NULL OR status.unfinalized > 0 THEN 'not known'
        WHEN meta.final_state = 'complete' AND meta.clean_shutdown = '1'
            AND lost.lost = 0 AND COALESCE(status.partial, 0) = 0 THEN 'complete'
        WHEN lost.lost > 0 THEN 'partial: ' || lost.lost || ' omitted'
        ELSE 'partial: 0 omitted'
    END AS evidence_status,
    CASE
        WHEN meta.final_state IS NULL THEN 'no final_state: the recorder did not finish (hard kill?); committed batches are still readable'
        WHEN status.complete IS NULL THEN 'no measurement status rows'
        WHEN status.unfinalized > 0 THEN status.unfinalized || ' families were never finalized'
        ELSE 'final_state=' || meta.final_state || ', clean_shutdown=' || COALESCE(meta.clean_shutdown, '?')
    END
        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
    meta.final_state,
    meta.clean_shutdown,
    meta.pressure,
    COALESCE(status.complete, 0) AS families_complete,
    COALESCE(status.partial, 0) AS families_partial,
    COALESCE(status.absent, 0) AS families_absent,
    lost.lost AS records_lost,
    lost.families AS families_with_gaps
FROM meta, lost, status;

-- 2. Every family: what it needs, what it got, and why.
SELECT
    family,
    required_detail,
    CASE
        WHEN status = 'complete' THEN 'complete'
        WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
        ELSE 'not known'
    END AS evidence_status,
    status || CASE WHEN reason <> '' THEN ': ' || reason ELSE '' END
        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
    rows_recorded,
    omitted_events
FROM measurement_status
ORDER BY
    CASE status WHEN 'partial' THEN 0 WHEN 'unfinalized' THEN 1 WHEN 'complete' THEN 3 ELSE 2 END,
    family;

-- 3. Losses, by family and thread. Empty when nothing was lost.
SELECT
    'partial: ' || SUM(g.lost) || ' omitted' AS evidence_status,
    'records were dropped'
        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
    g.family,
    COALESCE(t.name, '#' || g.thread_id) AS thread,
    SUM(g.lost) AS lost,
    ROUND(MIN(g.first_ns) / 1000000.0, 2) AS first_ms,
    ROUND(MAX(g.last_ns) / 1000000.0, 2) AS last_ms
FROM gaps AS g
LEFT JOIN threads AS t ON t.id = g.thread_id
GROUP BY g.family, g.thread_id
ORDER BY lost DESC;

-- 4. The recorder's own cost. writer_cpu_ms is the roc-observe thread's
--    CPU time; its share is against the session's length.
WITH
session AS (
    SELECT MAX(end_ns) AS end_ns FROM (
        SELECT MAX(end_ns) AS end_ns FROM ticks
        UNION ALL SELECT MAX(ts_ns) FROM samples
        UNION ALL SELECT MAX(end_ns) FROM spans
    )
)
SELECT
    CASE WHEN h.id IS NULL OR h.writer_failed <> 0 THEN 'not known' ELSE 'complete' END AS evidence_status,
    CASE
        WHEN h.id IS NULL THEN 'no recorder_health row: the session did not stop'
        WHEN h.writer_failed <> 0 THEN 'writer failed: ' || COALESCE(h.writer_error, '?')
        WHEN h.output_limited <> 0 THEN 'output limit reached: detail was shed'
        ELSE 'recorder_health'
    END
        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason,
    h.transactions,
    h.chunks,
    h.chunk_high_water,
    ROUND(h.output_bytes / 1048576.0, 2) AS output_mib,
    h.rows_written,
    h.omitted_events,
    h.output_limited,
    h.writer_failed,
    ROUND(h.writer_active_ns / 1000000.0, 2) AS writer_active_ms,
    ROUND(h.writer_idle_ns / 1000000.0, 2) AS writer_idle_ms,
    ROUND(h.writer_cpu_ns / 1000000.0, 2) AS writer_cpu_ms,
    ROUND(100.0 * h.writer_cpu_ns / NULLIF(session.end_ns, 0), 2) AS writer_cpu_pct_of_session,
    ROUND(session.end_ns / 1000000.0, 2) AS session_ms
FROM session LEFT JOIN recorder_health AS h ON 1;

-- 5. Everything the session recorded about itself.
SELECT key, value, 'complete' AS evidence_status,
    'recorded metadata'
        || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
FROM metadata ORDER BY key;
