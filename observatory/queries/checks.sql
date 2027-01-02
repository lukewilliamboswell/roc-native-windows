-- Is a spec's recording whole, and did its app end as the spec expects?
--
-- Read this with `observe --judge`, which `test --observe` and the check gate
-- use. A row is a rule that failed, and a sentence that says how. A good
-- recording returns no rows. findings.sql judges times and native work.
WITH
is_macos(flag) AS (
    SELECT COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') = 'macos'
),
has_spec_steps(flag) AS (
    SELECT EXISTS (SELECT 1 FROM spec_steps)
        OR EXISTS (SELECT 1 FROM measurement_status WHERE family = 'spec_steps' AND status IN ('complete', 'partial'))
),
required(family) AS (
    VALUES ('ticks'), ('turns'), ('syncs'), ('findings'), ('logs'), ('sync_work'), ('alloc_totals')
    UNION ALL
    SELECT 'spec_rules' WHERE (SELECT flag FROM is_macos) OR (SELECT flag FROM has_spec_steps)
    UNION ALL
    SELECT column1 FROM (VALUES ('main_thread'), ('input_waits'), ('request_work'))
    WHERE (SELECT flag FROM is_macos)
),
-- A worker fault produces both a log and a terminal job row. Judge it
-- once through the job, which the spec must expect in expect-jobs.
-- An unrelated page crash, a second crash or a failed expect always fails.
logged_fault AS (
    SELECT min(l.id) AS id
    FROM logs AS l
    JOIN threads AS t ON t.id = l.thread_id AND t.role = 'worker'
    JOIN worker_jobs AS j ON j.id = l.turn_id AND j.thread_id = l.thread_id
    WHERE l.kind = 'crashed' AND j.outcome IN ('lost-crash', 'lost-memory', 'failed')
    GROUP BY j.id
)
SELECT 'quick_check' AS rule, 'Its recording fails the integrity check of SQLite.' AS detail
WHERE (SELECT count(*) = 1 AND min(quick_check) = 'ok' FROM pragma_quick_check) IS NOT 1
UNION ALL
SELECT 'foreign_key_check', 'Its recording has a row that refers to a missing one.'
WHERE EXISTS (SELECT 1 FROM pragma_foreign_key_check)
UNION ALL
SELECT 'final_state', 'Its recording did not end, and its final state is ' || coalesce((SELECT value FROM metadata WHERE key = 'final_state'), 'missing') || '.'
WHERE (SELECT value FROM metadata WHERE key = 'final_state') IS NOT 'complete'
UNION ALL
SELECT 'clean_shutdown', 'Its app did not shut down cleanly.'
WHERE (SELECT value FROM metadata WHERE key = 'clean_shutdown') IS NOT '1'
UNION ALL
-- They are counted at a clean end. A kept node is one that the engine removed.
SELECT 'nodes_kept', CASE
    WHEN n.kept IS NULL THEN 'Its recording does not say whether the nodes that the engine removed were freed.'
    ELSE n.kept || ' of ' || COALESCE(n.removed, '0') || ' nodes that the engine removed are still in memory, which is a fault of the platform.' END
FROM (SELECT (SELECT value FROM metadata WHERE key = 'nodes_kept') AS kept, (SELECT value FROM metadata WHERE key = 'nodes_removed') AS removed) AS n
WHERE n.kept IS NOT '0' AND (SELECT value FROM metadata WHERE key = 'final_state') = 'complete'
UNION ALL
SELECT 'pressure', 'Its recording was made without `lossless`, so it could lose events.'
WHERE (SELECT flag FROM is_macos) AND (SELECT value FROM metadata WHERE key = 'pressure') IS NOT 'wait'
UNION ALL
SELECT 'recorder_health', 'Its recorder ' || CASE
    WHEN h.id IS NULL THEN 'left no record of its health'
    WHEN COALESCE(h.writer_failed, 0) <> 0 THEN 'could not write the file'
    WHEN COALESCE(h.output_limited, 0) <> 0 THEN 'reached the size that `max` allows'
    ELSE 'left out ' || COALESCE(h.omitted_events, 0) || ' events' END || '.'
FROM (SELECT 1 AS one) LEFT JOIN recorder_health AS h ON h.id = 1
WHERE h.id IS NULL OR COALESCE(h.writer_failed, 0) <> 0 OR COALESCE(h.output_limited, 0) <> 0 OR COALESCE(h.omitted_events, 0) <> 0
UNION ALL
SELECT 'gaps', 'Its recording lost events.' WHERE EXISTS (SELECT 1 FROM gaps)
UNION ALL
SELECT 'family', 'Its recording cannot be judged, because ' || r.family || ' is ' || coalesce(replace(m.status, '_', ' '), 'missing') || '.'
FROM required AS r LEFT JOIN measurement_status AS m USING (family)
WHERE m.status IS NOT 'complete'
UNION ALL
SELECT 'partial', CASE status
    WHEN 'partial' THEN 'Its recording holds only a part of ' || family || '.'
    ELSE 'Its recording never finalized ' || family || '.' END
FROM measurement_status
WHERE status IN ('partial', 'unfinalized') AND family NOT IN (SELECT family FROM required)
UNION ALL
SELECT 'mount_turn', 'No turn started its app.' WHERE NOT EXISTS (SELECT 1 FROM turns WHERE kind = 'mount')
UNION ALL
SELECT 'mount_sync', 'Its app never filled a window.' WHERE NOT EXISTS (SELECT 1 FROM syncs WHERE is_mount = 1)
UNION ALL
SELECT 'logs', CASE kind WHEN 'crashed' THEN 'Its app crashed' ELSE 'An `expect` in its app failed' END
    || CASE WHEN message = '' THEN '.' ELSE ' with the message: ' || replace(replace(replace(message, char(13), ' '), char(10), ' '), char(9), ' ') END
FROM logs
WHERE kind IN ('crashed', 'expect_failed') AND id NOT IN (SELECT id FROM logged_fault)
UNION ALL
SELECT 'spec_steps', 'A work assertion in step ' || id || ' (' || step_text || ') failed.'
FROM spec_steps
WHERE passed <> 1
UNION ALL
-- expect-jobs names every outcome but ok, with its number of jobs.
SELECT 'worker', 'The number of worker jobs that ended as ' || outcome || ' is ' || SUM(jobs) || ', and the spec expects ' || SUM(expected) || '.'
FROM (
    SELECT outcome, 1 AS jobs, 0 AS expected FROM worker_jobs WHERE outcome <> 'ok'
    UNION ALL SELECT measure, 0, CAST(most AS INTEGER) FROM spec_rules WHERE rule = 'jobs'
) GROUP BY outcome HAVING SUM(jobs) <> SUM(expected);
