-- One row per native-work expectation, with process peak RSS and phase times.
WITH
wanted (family) AS (
    SELECT 'spec_steps'
    UNION ALL SELECT 'spec_step_work'
    UNION ALL SELECT 'spec_step_spans'
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' ||
                SUM(CASE WHEN w.family = 'spec_steps' THEN m.omitted_events ELSE 0 END) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status ||
            CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
                THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
phase_times AS (
    SELECT step_id,
           MAX(CASE WHEN phase = 'engine' THEN duration_ns ELSE 0 END) AS engine_ns,
           MAX(CASE WHEN phase = 'apply' THEN duration_ns ELSE 0 END) AS apply_ns,
           MAX(CASE WHEN phase = 'layout' THEN duration_ns ELSE 0 END) AS layout_ns
    FROM spec_step_spans
    GROUP BY step_id
),
report AS (
    SELECT s.id AS step_id, s.spec_file, s.test_name, s.line, s.col, s.step_text,
           s.start_ns, s.end_ns, s.end_ns - s.start_ns AS elapsed_ns,
           s.peak_rss_bytes, p.engine_ns, p.apply_ns, p.layout_ns,
           0 AS gdi_before, 0 AS gdi_after, 0 AS user_before, 0 AS user_after,
           COALESCE((SELECT group_concat(moved.entry, ', ')
                     FROM (SELECT w.op || ' ' || w.count AS entry
                           FROM spec_step_work w WHERE w.step_id = s.id
                           ORDER BY w.op) AS moved), '') AS work,
           s.expectation, s.passed
    FROM spec_steps s
    LEFT JOIN phase_times p ON p.step_id = s.id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence e
LEFT JOIN report r ON 1
ORDER BY r.step_id;
