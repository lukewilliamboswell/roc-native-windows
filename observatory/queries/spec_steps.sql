-- spec_steps.sql: what work and time did each measured spec step take?
--
--   sqlite3 -readonly -header -column build/specs/<spec>/observatory.db < observatory/queries/spec_steps.sql
--
-- Scenario runs record one spec_steps row per measured step: the step
-- before each (expect-work ...) or bench probe, and the mount (line 0).
-- Record them with `roc windows.roc -- test --observe`, or by setting
-- ROC_HOST_OBSERVE for a spec run. scripts/bench.roc reads the same rows.
-- Work counters are the non-zero work::Op counts; span times are
-- inclusive milliseconds with their entry counts in brackets.

WITH
wanted (family) AS (SELECT 'spec_steps'),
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
work AS (
    SELECT step_id, group_concat(op || '=' || count, ' ') AS work
    FROM (SELECT * FROM spec_step_work ORDER BY step_id, count DESC, op)
    GROUP BY step_id
),
timed AS (
    SELECT step_id, group_concat(span || '=' || printf('%.2f', total_ns / 1000000.0) || '[' || calls || ']', ' ') AS spans
    FROM (SELECT * FROM spec_step_spans ORDER BY step_id, total_ns DESC, span)
    GROUP BY step_id
),
report AS (
    SELECT
        s.id AS step_id,
        s.spec,
        s.test,
        s.line || ':' || s."column" AS at,
        s.step,
        s.args,
        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS duration_ms,
        s.gdi_after - s.gdi_before AS gdi_change,
        s.user_after - s.user_before AS user_change,
        ROUND(s.peak_working_set / 1048576.0, 2) AS peak_working_set_mib,
        s.expectation,
        s.passed,
        COALESCE(w.work, '') AS work,
        COALESCE(t.spans, '') AS spans_ms
    FROM spec_steps AS s
    LEFT JOIN work AS w ON w.step_id = s.id
    LEFT JOIN timed AS t ON t.step_id = s.id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.step_id;
