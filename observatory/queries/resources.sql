-- Memory and queue depth over the session, in sample order.
-- sqlite3 -readonly -header -column capture.db < observatory/queries/resources.sql

WITH evidence AS (
    SELECT CASE WHEN status = 'complete' THEN 'complete'
                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
                ELSE 'not known' END AS evidence_status,
           CASE WHEN status = 'partial' THEN reason
                WHEN status = 'complete' THEN 'every sample is recorded'
                ELSE COALESCE(reason, 'No sample status in this capture.') END AS evidence_reason
    FROM (SELECT 1) AS session
    LEFT JOIN measurement_status ON family = 'samples'
),
trend AS (
    SELECT id,
           ROUND(ts_ns / 1000000.0, 2) AS at_ms,
           gdi_handles,
           user_handles,
           working_set AS resident_bytes,
           private_bytes AS footprint_bytes,
           roc_live_bytes, roc_peak_bytes, recorder_bytes,
           MAX(0, private_bytes - roc_live_bytes - recorder_bytes) AS other_bytes_estimate,
           recorder_backlog_bytes, effects_queued, workers_running, threads_live, threads_os,
           wakeups - LAG(wakeups, 1, wakeups) OVER (ORDER BY id) AS wakeups,
           fds_open,
           (SELECT GROUP_CONCAT(kind || ' ' || open, ', ') FROM handle_samples WHERE sample_id = samples.id) AS handles_open
    FROM samples
)
SELECT evidence_status, evidence_reason, trend.*
FROM evidence
LEFT JOIN trend ON 1
ORDER BY trend.at_ms, trend.id;
