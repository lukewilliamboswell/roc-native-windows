-- growth.sql: does a step's cost grow faster than the size it runs at?
--
--   sqlite3 -readonly -header -column \
--     -cmd "ATTACH 'medium.db' AS medium" -cmd "ATTACH 'large.db' AS large" \
--     small.db < observatory/queries/growth.sql
--
-- The three captures are one spec's runs at the sizes its setup gives with
-- (sizes "key" SMALL MEDIUM LARGE). A run's size is at the end of its spec
-- name, as in tests/specs/list@1000.scm.
--
-- Each (expect-growth constant) or (expect-growth linear) step declares
-- what the action before it may cost. The report has a row for each count of
-- each such step that changed between the sizes, and a row for each step
-- in which none did:
--
--   growth is the power of the size that the cost follows: 0 for a cost
--   that stays the same, 1 for one in proportion, 2 for a quadratic one.
--   It compares what each added item costs in the two steps from one size
--   to the next, so a fixed cost cannot hide growth. A `constant` step is
--   also judged by the least-squares slope of ln(count) on ln(size) and by
--   the slope of each rise of its floor or more from one size to the next, and
--   growth is the greatest of them.
--
--   A count can also level off after the middle size, as when the smallest
--   size does not fill a window. In a `constant` step it then stays the same
--   to the largest size, by the same bounds. In a `linear` step the added
--   items follow a power of 0.5 or less. Then growth is the slope of the rise
--   to the middle size. A `constant` step may rise there in proportion, up to
--   1.15. In a `linear` step no third size can take a fixed part out of that
--   slope, so it may be up to 1.5.
--
-- Each count has a floor in its unit, in the table floors. A count or a first
-- rise below it is taken as the floor, because the slope between counts such
-- as 0, 1 and 2 means nothing. The verdicts are:
--
--   grows           a constant step with a slope above 0.15, or whose added
--                   items each cost something, or above 1.15 where it levels
--                   off
--   superlinear     a linear step above 1.15, or above 1.5 where it levels off
--
-- Three sizes cannot tell everything apart. 1000n + n^2 passes as linear while
-- the first part is the larger, and n ln(n) is above 1.15 at sizes such as 16,
-- 64 and 256. A constant step whose count follows the size up to the middle one
-- and then stays passes, so the smallest size should fill the window.
--
-- The other verdicts are:
--
--   accepted        one of those two, within the ceiling of a limit
--   loose           the same, but the ceiling is more than 0.2 above the
--                   growth, so that the count could grow faster unnoticed.
--                   lower_to is the ceiling to write. It leaves 0.05 or
--                   more, because three recordings cannot tell whether
--                   the next ones count the same
--   over            a count above the limit that its step gives it, at any of the
--                   three sizes. ceiling is that limit
--   unneeded        a limit for a count that no longer grows, or a step's own limit
--                   for a count that never moved
--   no work         a step that did nothing at some size, so its cost says
--                   nothing
--   not comparable  a capture lost rows, or they are not three sizes of the
--                   same steps
--   ok              anything else
--
-- The spec's limits on growth are in the largest run's spec_rules, with a
-- place such as 'growth 2', the count as measure and its ceiling as most.
--
-- A count that depends on how the threads happen to run, or on when the host draws,
-- says nothing by how it grows. A step can give it a limit instead: the most at every
-- size, as in (expect-growth constant (constraint-pass <= 260)), or the most for each
-- of the size, as in (expect-growth linear (main-wake <= 2 :times size)). It is a rule
-- 'most-for-each' in spec_rules, with the same place, and the only thing that
-- judges the count there.
--
-- Only counts are judged, never times. Allocations are those of the turns
-- in the step, so compare captures of one build profile. payload-bytes is
-- what those turns were given: typed text, a reply or a selection.
-- job-allocations and job-allocated-bytes are those of the worker jobs whose
-- answer the page took in the step, with the preparations that ran for them. A
-- job runs on while the page waits, so the step in which it ended is chance. A
-- job without an answer counts where it ended.
WITH
-- The least that says how a count grows, 8 where nothing else is given. A
-- buffer that passes a power of two takes its new size at once, so allocated
-- bytes also step where nothing grows. 192 is above the step to 128 bytes, and
-- shows one more word for each of 24 items. The bytes sent, received and read
-- are exact.
floors (name, floor) AS (
    VALUES ('allocated-bytes', 192), ('job-allocated-bytes', 192)
),
limits (step, name, most) AS (
    SELECT CAST(substr(place, 8) AS INTEGER), measure, most
    FROM large.spec_rules WHERE rule = 'limit' AND place LIKE 'growth %'
),
most_for_each (step, name, most) AS (
    SELECT CAST(substr(place, 8) AS INTEGER), measure, CAST(most AS INTEGER)
    FROM large.spec_rules WHERE rule = 'most-for-each'
),
steps (part, id, file, step, action, line, declared, start_ns, end_ns) AS MATERIALIZED (
    SELECT 1, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
    FROM main.spec_steps WHERE expectation LIKE '(expect-growth %'
    UNION ALL
    SELECT 2, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
    FROM medium.spec_steps WHERE expectation LIKE '(expect-growth %'
    UNION ALL
    SELECT 3, id, spec_file, row_number() OVER (ORDER BY id), step_text, line, expectation, start_ns, end_ns
    FROM large.spec_steps WHERE expectation LIKE '(expect-growth %'
),
stems (part, stem) AS (
    SELECT part, substr(min(file), 1, length(min(file)) - 4) FROM steps GROUP BY part
),
runs (part, name, size) AS (
    SELECT part, rtrim(stem, '0123456789'), CAST(substr(stem, length(rtrim(stem, '0123456789')) + 1) AS INTEGER)
    FROM stems
),
sizes (small, medium, large) AS (
    SELECT max(CASE part WHEN 1 THEN size END), max(CASE part WHEN 2 THEN size END), max(CASE part WHEN 3 THEN size END)
    FROM runs
    HAVING count(*) = 3 AND count(DISTINCT name) = 1
),
-- A family that lost rows cannot give its true count.
statuses (run, family, status, omitted) AS (
    SELECT r.column1, f.column1, m.status, m.omitted_events
    FROM (VALUES ('small'), ('medium'), ('large')) AS r
    CROSS JOIN (VALUES ('turns'), ('worker_jobs'), ('effects'), ('spec_steps'), ('spec_step_work'), ('spec_rules')) AS f
    LEFT JOIN (
        SELECT 'small' AS run, family, status, omitted_events FROM main.measurement_status
        UNION ALL SELECT 'medium', family, status, omitted_events FROM medium.measurement_status
        UNION ALL SELECT 'large', family, status, omitted_events FROM large.measurement_status
    ) AS m ON m.run = r.column1 AND m.family = f.column1
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        COALESCE(group_concat(CASE WHEN status IS NOT 'complete' THEN run || ' ' || family || '=' || COALESCE(status, 'no status row') END, '; '), 'every family is complete') AS evidence_reason
    FROM statuses
),
-- One row a step, with what does not match between the runs.
plan (step, action, line, declared, matched) AS MATERIALIZED (
    SELECT s.step, min(s.action), min(s.line), min(s.declared),
           count(*) = 3 AND count(DISTINCT s.action) = 1 AND count(DISTINCT s.declared) = 1
           AND (SELECT evidence_status = 'complete' FROM evidence)
           AND COALESCE((SELECT z.small > 0 AND z.small < z.medium AND z.medium < z.large FROM sizes AS z), 0)
    FROM steps AS s GROUP BY s.step
),
-- Each turn, and each job as its answer came, with when the last action before it
-- began, in one pass over all.
-- Two steps may follow one action, the second after (await-work). The cast lets
-- SQLite look the action up by that time.
owned (part, began, is_turn, at_ns, allocs, bytes, payload, job_allocs, job_bytes) AS (
    SELECT part, CAST(max(CASE WHEN is_turn THEN NULL ELSE at_ns END) OVER (PARTITION BY part ORDER BY at_ns, is_turn ROWS UNBOUNDED PRECEDING) AS INTEGER), is_turn, at_ns, allocs, bytes, payload, job_allocs, job_bytes
    FROM (
        SELECT part, 0 AS is_turn, start_ns AS at_ns, 0 AS allocs, 0 AS bytes, 0 AS payload, 0 AS job_allocs, 0 AS job_bytes FROM steps
        UNION ALL SELECT 1, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM main.turns
        UNION ALL SELECT 2, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM medium.turns
        UNION ALL SELECT 3, 1, start_ns, alloc_calls, alloc_bytes, payload_bytes, 0, 0 FROM large.turns
        UNION ALL SELECT 1, 1, COALESCE((SELECT min(e.ts_ns) FROM main.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM main.worker_jobs AS j
        UNION ALL SELECT 2, 1, COALESCE((SELECT min(e.ts_ns) FROM medium.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM medium.worker_jobs AS j
        UNION ALL SELECT 3, 1, COALESCE((SELECT min(e.ts_ns) FROM large.effects AS e WHERE e.request = j.id AND e.event = 'delivered'), j.ended_ns), 0, 0, 0, j.alloc_calls + j.prepare_alloc_calls, j.alloc_bytes + j.prepare_alloc_bytes FROM large.worker_jobs AS j
    )
),
counts (part, step, name, count) AS MATERIALIZED (
    SELECT s.part, s.step, w.op, w.count
    FROM steps AS s JOIN main.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 1
    UNION ALL
    SELECT s.part, s.step, w.op, w.count
    FROM steps AS s JOIN medium.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 2
    UNION ALL
    SELECT s.part, s.step, w.op, w.count
    FROM steps AS s JOIN large.spec_step_work AS w ON w.step_id = s.id WHERE s.part = 3
    UNION ALL
    SELECT s.part, s.step, c.name, sum(CASE c.name WHEN 'allocations' THEN o.allocs WHEN 'payload-bytes' THEN o.payload WHEN 'job-allocations' THEN o.job_allocs WHEN 'job-allocated-bytes' THEN o.job_bytes ELSE o.bytes END)
    FROM owned AS o JOIN steps AS s ON s.part = o.part AND s.start_ns = o.began AND o.at_ns <= s.end_ns
    CROSS JOIN (SELECT 'allocations' AS name UNION ALL SELECT 'allocated-bytes' UNION ALL SELECT 'payload-bytes' UNION ALL SELECT 'job-allocations' UNION ALL SELECT 'job-allocated-bytes') AS c
    WHERE o.is_turn
    GROUP BY s.part, s.step, c.name
),
sides (step, name, small, medium, large, floor) AS MATERIALIZED (
    SELECT step, name,
           sum(CASE part WHEN 1 THEN count ELSE 0 END),
           sum(CASE part WHEN 2 THEN count ELSE 0 END),
           sum(CASE part WHEN 3 THEN count ELSE 0 END),
           COALESCE((SELECT f.floor FROM floors AS f WHERE f.name = c.name), 8)
    FROM counts AS c GROUP BY step, name
),
-- Steps that recorded nothing at one of the sizes.
idle (step) AS (
    SELECT step FROM plan
    WHERE step NOT IN (SELECT step FROM counts WHERE count > 0 GROUP BY step HAVING count(DISTINCT part) = 3)
),
-- Compute natural logs in pure SQL without requiring SQLITE_ENABLE_MATH_FUNCTIONS.
ln_in (id, v) AS MATERIALIZED (
    SELECT k.p || ':' || s.step || ':' || s.name,
           CASE k.p
               WHEN 'a' THEN max(s.small, s.floor) * 1.0
               WHEN 'b' THEN max(s.medium, s.floor) * 1.0
               WHEN 'c' THEN max(s.large, s.floor) * 1.0
               ELSE (max(s.large - s.medium, 0) * 1.0 / (z.large - z.medium))
                    / (max(s.medium - s.small, s.floor) * 1.0 / (z.medium - z.small))
           END
    FROM sides AS s CROSS JOIN sizes AS z
    CROSS JOIN (SELECT 'a' AS p UNION ALL SELECT 'b' UNION ALL SELECT 'c' UNION ALL SELECT 'r') AS k
    WHERE (s.small <> s.medium OR s.medium <> s.large) AND (k.p <> 'r' OR s.large > s.medium)
    UNION ALL
    SELECT 'z:' || k.p,
           CASE k.p WHEN 'small' THEN z.small * 1.0 WHEN 'medium' THEN z.medium * 1.0 ELSE z.large * 1.0 END
    FROM sizes AS z
    CROSS JOIN (SELECT 'small' AS p UNION ALL SELECT 'medium' AS p UNION ALL SELECT 'large' AS p) AS k
),
ln_norm (id, m, k) AS (
    SELECT id, v, 0 FROM ln_in WHERE v > 0
    UNION ALL
    SELECT id,
           CASE WHEN m >= 1.4142135623730951 THEN m / 2.0 ELSE m * 2.0 END,
           CASE WHEN m >= 1.4142135623730951 THEN k + 1 ELSE k - 1 END
    FROM ln_norm WHERE m >= 1.4142135623730951 OR m < 0.7071067811865476
),
ln_u (id, k, u, u2) AS (
    SELECT id, k, (m - 1.0) / (m + 1.0), ((m - 1.0) / (m + 1.0)) * ((m - 1.0) / (m + 1.0))
    FROM ln_norm WHERE m >= 0.7071067811865476 AND m < 1.4142135623730951
),
ln_val (id, val) AS MATERIALIZED (
    SELECT id,
           k * 0.6931471805599453 + 2.0 * u * (
               1.0 + u2 * (1.0 / 3.0 + u2 * (1.0 / 5.0 + u2 * (1.0 / 7.0 + u2 / 9.0)))
           )
    FROM ln_u
),
logs (step, name, a, b, c, x, y, z, first, second, up, further, floor) AS (
    SELECT s.step, s.name,
           la.val, lb.val, lc.val,
           lx.val, ly.val, lz.val,
           -- What the added items cost, each rise against the items added.
           max(s.medium - s.small, s.floor) * 1.0 / (z.medium - z.small),
           max(s.large - s.medium, 0) * 1.0 / (z.large - z.medium),
           s.medium - s.small, s.large - s.medium, s.floor
    FROM sides AS s CROSS JOIN sizes AS z
    JOIN ln_val AS la ON la.id = 'a:' || s.step || ':' || s.name
    JOIN ln_val AS lb ON lb.id = 'b:' || s.step || ':' || s.name
    JOIN ln_val AS lc ON lc.id = 'c:' || s.step || ':' || s.name
    JOIN ln_val AS lx ON lx.id = 'z:small'
    JOIN ln_val AS ly ON ly.id = 'z:medium'
    JOIN ln_val AS lz ON lz.id = 'z:large'
    WHERE s.small <> s.medium OR s.medium <> s.large
),
-- to_medium and to_large are the slopes of the two rises, 0 for one below
-- the floor.
rates (step, name, constant, slope, added, to_medium, to_large, last, rose) AS (
    SELECT l.step, l.name, p.declared LIKE '(expect-growth constant%',
           (3 * (l.a * l.x + l.b * l.y + l.c * l.z) - (l.a + l.b + l.c) * (l.x + l.y + l.z))
           / (3 * (l.x * l.x + l.y * l.y + l.z * l.z) - (l.x + l.y + l.z) * (l.x + l.y + l.z)),
           CASE WHEN l.second <= 0 THEN 0 ELSE max(0, 1 + lr.val * 2 / (l.z - l.x)) END,
           CASE WHEN l.up >= l.floor THEN round((l.b - l.a) / (l.y - l.x), 2) ELSE 0 END,
           CASE WHEN l.further >= l.floor THEN (l.c - l.b) / (l.z - l.y) ELSE 0 END,
           (l.c - l.b) / (l.z - l.y), l.further >= l.floor
    FROM logs AS l JOIN plan AS p ON p.step = l.step
    LEFT JOIN ln_val AS lr ON lr.id = 'r:' || l.step || ':' || l.name
),
-- Whether the count levels off after the middle size, so that only its first
-- rise is left to judge. A constant count does when it stays level over the
-- last step, and a linear one when its added items cost much less than before.
levels (step, name, constant, slope, added, to_medium, to_large, rose, levelled) AS (
    SELECT step, name, constant, slope, added, to_medium, to_large, rose,
           CASE WHEN constant THEN abs(last) <= 0.15 AND NOT (rose AND added > 0.5) ELSE added <= 0.5 END
    FROM rates
),
-- A constant step's added items count only when the last rise is real. A cost
-- that follows the logarithm of the size stays near 0 there.
grown (step, name, growth, over) AS MATERIALIZED (
    SELECT step, name,
           CASE WHEN levelled THEN to_medium
                WHEN constant THEN max(slope, to_medium, to_large, CASE WHEN rose THEN added ELSE 0 END)
                ELSE added END,
           CASE WHEN levelled THEN to_medium > CASE WHEN constant THEN 1.15 ELSE 1.5 END
                WHEN constant THEN max(slope, to_medium, to_large) > 0.15 OR (rose AND added > 0.5)
                ELSE added > 1.15 END
    FROM levels
),
-- What each step declares, in one word.
declarations (step, word) AS (
    SELECT step, CASE WHEN declared LIKE '(expect-growth constant%' THEN 'constant' ELSE 'linear' END FROM plan
),
report (step, line, action, declared, name, small, medium, large, growth, ceiling, verdict) AS (
    SELECT p.step, p.line, p.action, d.word,
           s.name, s.small, s.medium, s.large, round(g.growth, 2), m.most,
           CASE
               WHEN NOT p.matched THEN 'not comparable'
               WHEN p.step IN (SELECT step FROM idle) THEN 'no work'
               WHEN g.over AND round(m.most - round(g.growth, 2), 2) > 0.2 THEN 'loose'
               WHEN g.over AND round(g.growth, 2) <= m.most THEN 'accepted'
               WHEN g.over AND p.declared LIKE '(expect-growth constant%' THEN 'grows'
               WHEN g.over THEN 'superlinear'
               ELSE 'ok'
           END
    FROM plan AS p
    JOIN declarations AS d ON d.step = p.step
    LEFT JOIN grown AS g ON g.step = p.step AND p.matched AND p.step NOT IN (SELECT step FROM idle)
         AND NOT EXISTS (SELECT 1 FROM most_for_each AS e WHERE e.step = g.step AND e.name = g.name)
    LEFT JOIN sides AS s ON s.step = g.step AND s.name = g.name
    LEFT JOIN limits AS m ON m.step = g.step AND m.name = g.name
    UNION ALL
    SELECT p.step, p.line, p.action, d.word, e.name, s.small, s.medium, s.large, round(g.growth, 2), e.most,
           CASE WHEN s.name IS NULL THEN 'unneeded' WHEN d.word = 'constant' THEN CASE WHEN max(s.small, s.medium, s.large) > e.most THEN 'over' ELSE 'ok' END WHEN s.small > e.most * z.small OR s.medium > e.most * z.medium OR s.large > e.most * z.large THEN 'over' ELSE 'ok' END
    FROM most_for_each AS e
    JOIN plan AS p ON p.step = e.step AND p.matched AND p.step NOT IN (SELECT step FROM idle)
    JOIN declarations AS d ON d.step = p.step
    LEFT JOIN sides AS s ON s.step = e.step AND s.name = e.name
    CROSS JOIN sizes AS z
    LEFT JOIN grown AS g ON g.step = e.step AND g.name = e.name
    UNION ALL
    SELECT m.step, COALESCE(p.line, 0), COALESCE(p.action, 'no such growth step'), COALESCE(d.word, ''),
           m.name, NULL, NULL, NULL, NULL, m.most, 'unneeded'
    FROM limits AS m LEFT JOIN plan AS p ON p.step = m.step LEFT JOIN declarations AS d ON d.step = m.step
    WHERE COALESCE(p.matched, 1) AND m.step NOT IN (SELECT step FROM idle)
      AND NOT EXISTS (SELECT 1 FROM grown AS g WHERE g.step = m.step AND g.name = m.name AND g.over)
    UNION ALL
    SELECT 0, 0, 'no expect-growth step was recorded', '', NULL, NULL, NULL, NULL, NULL, NULL, 'not comparable'
    WHERE NOT EXISTS (SELECT 1 FROM steps)
)
SELECT e.evidence_status, e.evidence_reason, r.verdict, r.step, r.line,
       replace(replace(r.action, char(10), ' '), char(9), ' ') AS action,
       r.declared, r.name AS count, r.small, r.medium, r.large, r.growth,
       r.ceiling, CASE r.verdict WHEN 'loose' THEN ((CAST(round(r.growth * 100) AS INTEGER) + 4) / 10 + 1) / 10.0 END AS lower_to
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.verdict IN ('ok', 'accepted', 'loose'), r.verdict = 'ok', r.step, r.growth DESC;
