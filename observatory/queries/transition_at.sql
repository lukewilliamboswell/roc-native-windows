-- The ten transitions immediately before @seq, across all threads.
-- In the sqlite3 CLI, set @seq with `.parameter set @seq SEQUENCE`.
WITH
wanted (family) AS (VALUES ('transitions'), ('turns'), ('ticks')),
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
preceding AS (
    SELECT * FROM transitions WHERE seq < @seq ORDER BY seq DESC LIMIT 10
),
report AS (
    SELECT p.seq, COALESCE(th.name, '#' || p.thread_id) AS thread, p.at_ns,
           p.model, p.instance, p.kind, p.action, p.args,
           NULLIF(p.turn_id, 0) AS turn_id, r.tick_id, k.kind AS tick_kind, r.kind AS turn_kind, r.node, r.handler
    FROM preceding AS p
    LEFT JOIN threads AS th ON th.id = p.thread_id
    LEFT JOIN turns AS r ON r.id = p.turn_id AND r.thread_id = p.thread_id
    LEFT JOIN ticks AS k ON k.id = r.tick_id AND k.thread_id = r.thread_id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.seq;
