-- Which actions ran in each model instance, and how often?
WITH
evidence AS (
    SELECT
        CASE
            WHEN m.status = 'complete' THEN 'complete'
            WHEN m.status = 'partial' THEN 'partial: ' || m.omitted_events || ' omitted'
            ELSE 'not known'
        END AS evidence_status,
        'transitions=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
                    THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM (SELECT 'transitions' AS family) AS wanted
    LEFT JOIN measurement_status AS m ON m.family = wanted.family
),
instances AS (
    SELECT model, instance, COUNT(CASE WHEN kind = 'snapshot' THEN 1 END) AS snapshots
    FROM transitions
    GROUP BY model, instance
),
actions AS (
    SELECT model, instance, action, COUNT(*) AS runs, MIN(seq) AS first_seq, MAX(seq) AS last_seq
    FROM transitions
    WHERE kind = 'step'
    GROUP BY model, instance, action
),
report AS (
    SELECT i.model, i.instance, a.action, COALESCE(a.runs, 0) AS runs, a.first_seq, a.last_seq, i.snapshots
    FROM instances AS i
    LEFT JOIN actions AS a ON a.model = i.model AND a.instance = i.instance
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.model, r.instance, r.runs DESC, r.action;
