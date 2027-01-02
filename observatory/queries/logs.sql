-- logs.sql: what did the app and the host say, and in what order?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/logs.sql
--
-- dbg, expect_failed and crashed are the app's. A notice is the host's: input that
-- it ignored, a reload, what a drag of a window's edge asked for and got, and each
-- side pane that came or went, with the cause.
WITH evidence AS (
    SELECT CASE WHEN status = 'complete' THEN 'complete'
                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
                ELSE 'not known' END AS evidence_status,
           CASE WHEN status = 'complete' THEN 'every message is recorded'
                ELSE COALESCE(reason, 'No logs status in this capture.') END AS evidence_reason
    FROM (SELECT 1) AS session
    LEFT JOIN measurement_status ON family = 'logs'
),
report AS (
    SELECT id, at_ns, ROUND(at_ns / 1000000.0, 2) AS at_ms, NULLIF(turn_id, 0) AS turn_id, kind, message
    FROM logs
)
SELECT e.evidence_status, e.evidence_reason, r.id, r.at_ms, r.turn_id, r.kind, r.message
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.at_ns, r.id;
