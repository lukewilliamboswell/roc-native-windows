-- rises.sql: which turns do more work, or take longer, than they did before?
--
--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" -cmd "ATTACH 'after.db' AS other" before.db < observatory/queries/rises.sql
--
-- Compares two recordings of the same steps, turn by turn: the third event
-- of one with the third event of the other. Answers arrive in any order, so
-- an answer is compared with the one to the same request: the same effect,
-- asked for by the same turn.
-- `compare` runs it after compare.sql. Record both with the same build
-- profile.
--
-- verdict   fails           find the cause, or accept a rise you intended
--           known           a turn that was as slow before. It still needs
--                           a fix. findings.sql judges a freeze.
--           look            worth a look, but nothing fails
--           not comparable  the recordings do not have the same turns, so
--                           no other row is given. what names the reason.
-- change    more work     a count rose by over a tenth, and by enough to
--                         matter: 10 allocations, 1,024 allocated bytes, 64
--                         command bytes or one native operation. Repeated
--                         runs of the same code agree on counts, so look at
--                         the change you made.
--           new miss      time was within its target (see findings.sql) and
--                         is now at least twice it.
--           slower        time was over its target and has more than doubled.
--           still slow    at least twice its target before and after, not
--                         a freeze, and at most a quarter longer now.
--           other order   answers arrived in another order. The work of one
--                         can depend on which came before it, so an answer
--                         fails only when it more than doubles, and the
--                         answers put in order of size do so at its size too.
--                         Work that every answer gained raises the one in the
--                         middle, which fails for a tenth. What an answer
--                         copies depends on those before it, so allocated
--                         bytes fail only when every answer rose, or when
--                         their sum more than doubled.
--           other counters
--                         an update has a counter that the other recording
--                         does not have, so it is not compared.
--           other jobs    a worker task ran another number of jobs, or
--                         prepared its state another number of times, so
--                         that work is not compared.
-- place     a turn as in findings.sql, or the jobs of one worker task. An
--           answer that came at another place before says so. A job's
--           preparation is counted apart from its call, and only jobs that
--           ended well are counted.
-- before and after are counts, or milliseconds for a time.
--
-- Two recordings of one build with different amounts of data show how its
-- work grows: a count that rises with the data is listed here.

-- Each part that is used more than once is a table. SQLite plans a CTE again
-- at every use, and those of the parts inside it each time. The savepoint
-- drops the tables at the end, and one state of the capture answers for all.
SAVEPOINT report;

CREATE TEMP TABLE side_caps (side, is_macos, has_main_thread);
INSERT INTO side_caps
SELECT 'a',
    COALESCE((SELECT value FROM main.metadata WHERE key = 'platform'), '') = 'macos',
    EXISTS (SELECT 1 FROM main.measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial'))
UNION ALL
SELECT 'b',
    COALESCE((SELECT value FROM other.metadata WHERE key = 'platform'), '') = 'macos',
    EXISTS (SELECT 1 FROM other.measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial'));

CREATE TEMP TABLE wanted (family, always_required);
INSERT INTO wanted
VALUES ('ticks', 1), ('turns', 1), ('syncs', 1), ('sync_work', 1), ('alloc_totals', 1), ('effects', 1), ('worker_jobs', 1), ('main_thread', 0);

CREATE TEMP TABLE turned (side, id, kind, place, total, engine, rest, allocs, alloc_bytes, bytes, tick_id, start_ns, end_ns, effect_id, worked);
INSERT INTO turned
SELECT 'a', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) + COALESCE(s.waited, 0))
         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END,
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
         THEN MIN(t.engine_ns, t.engine_cpu_ns + COALESCE(s.engine_waited, 0))
         ELSE t.engine_ns END,
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a') AND k.id IS NOT NULL
         THEN CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
             WHEN 1 THEN MAX(k.cpu_ns - k.suspended_cpu_ns - MAX(t.cpu_ns) OVER (PARTITION BY t.tick_id), 0) END
         ELSE NULL END,
    t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
    CAST(CASE t.kind WHEN 'effect-answer' THEN t.effect_id END AS INTEGER),
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'a')
         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0))
         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END
FROM main.turns AS t LEFT JOIN main.ticks AS k ON k.id = t.tick_id
LEFT JOIN (SELECT turn_id, SUM(waiting_ns + own_threads_ns) AS waited, SUM(engine_waiting_ns + engine_own_threads_ns) AS engine_waited FROM main.main_thread GROUP BY turn_id) AS s ON s.turn_id = t.id
UNION ALL
SELECT 'b', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) + COALESCE(s.waited, 0))
         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END,
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
         THEN MIN(t.engine_ns, t.engine_cpu_ns + COALESCE(s.engine_waited, 0))
         ELSE t.engine_ns END,
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b') AND k.id IS NOT NULL
         THEN CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
             WHEN 1 THEN MAX(k.cpu_ns - k.suspended_cpu_ns - MAX(t.cpu_ns) OVER (PARTITION BY t.tick_id), 0) END
         ELSE NULL END,
    t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
    CAST(CASE t.kind WHEN 'effect-answer' THEN t.effect_id END AS INTEGER),
    CASE WHEN (SELECT has_main_thread FROM side_caps WHERE side = 'b')
         THEN MIN(t.end_ns - t.start_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0))
         ELSE MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) END
FROM other.turns AS t LEFT JOIN other.ticks AS k ON k.id = t.tick_id
LEFT JOIN (SELECT turn_id, SUM(waiting_ns + own_threads_ns) AS waited, SUM(engine_waiting_ns + engine_own_threads_ns) AS engine_waited FROM other.main_thread GROUP BY turn_id) AS s ON s.turn_id = t.id;

CREATE TEMP TABLE updates (side, place, sync_id, changed, opens);
INSERT INTO updates
WITH
-- An update belongs to the last turn of its tick that started before it.
-- One pass in time order finds that turn even in a tick of many thousands.
timeline (side, tick_id, start_ns, end_ns, is_sync, id, place, turn_end, opens, changed) AS (
    SELECT side, tick_id, start_ns, end_ns, 0, id, place, end_ns, 0, 0 FROM turned
    UNION ALL
    SELECT 'a', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM main.syncs WHERE tick_id IS NOT NULL
    UNION ALL
    SELECT 'b', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM other.syncs WHERE tick_id IS NOT NULL
),
grouped AS (
    SELECT *, SUM(is_sync = 0) OVER (PARTITION BY side, tick_id ORDER BY start_ns, is_sync, id) AS turn FROM timeline
),
owned AS (
    SELECT *, MAX(place) OVER (PARTITION BY side, tick_id, turn) AS turn_place,
        MAX(turn_end) OVER (PARTITION BY side, tick_id, turn) AS until
    FROM grouped
)
SELECT side, turn_place, id, changed, opens FROM owned WHERE is_sync = 1 AND turn_place IS NOT NULL AND end_ns <= until;

CREATE TEMP TABLE unlike (reason);
INSERT INTO unlike
WITH
kinds AS (
    SELECT kind, SUM(side = 'a') AS a, SUM(side = 'b') AS b FROM turned GROUP BY kind
)
SELECT kind || ' turns: ' || a || ' before, ' || b || ' after' FROM kinds WHERE a <> b;

CREATE TEMP TABLE answers (side, asked, link, id);
INSERT INTO answers
WITH
-- A turn asks for its effects in the same order in both recordings, so an
-- answer is known by the turn that asked, the kind of effect, its number
-- among them and, for a stream, the number of the answer.
requests (side, turn_id, link, effect_id, from_ns, until_ns) AS MATERIALIZED (
    SELECT 'a', turn_id, kind || '.' || ROW_NUMBER() OVER (PARTITION BY turn_id, kind ORDER BY ts_ns, id), effect_id, ts_ns,
        LEAD(ts_ns, 1, 9223372036854775807) OVER (PARTITION BY effect_id ORDER BY ts_ns, id)
    FROM main.effects WHERE event = 'requested'
    UNION ALL
    SELECT 'b', turn_id, kind || '.' || ROW_NUMBER() OVER (PARTITION BY turn_id, kind ORDER BY ts_ns, id), effect_id, ts_ns,
        LEAD(ts_ns, 1, 9223372036854775807) OVER (PARTITION BY effect_id ORDER BY ts_ns, id)
    FROM other.effects WHERE event = 'requested'
)
SELECT t.side, r.turn_id, r.link || '.' || ROW_NUMBER() OVER (PARTITION BY t.side, r.effect_id, r.from_ns ORDER BY t.start_ns, t.id), t.id
FROM turned AS t JOIN requests AS r
    ON r.side = t.side AND r.effect_id = t.effect_id AND t.start_ns >= r.from_ns AND t.start_ns < r.until_ns;

CREATE TEMP TABLE matched (a_id, b_id);
INSERT INTO matched
WITH RECURSIVE found (a_id, b_id) AS (
    SELECT a.id, b.id FROM turned AS a JOIN turned AS b ON b.place = a.place
    WHERE a.side = 'a' AND b.side = 'b' AND a.effect_id IS NULL
    UNION ALL
    SELECT a.id, b.id FROM found AS m
    JOIN answers AS a ON a.side = 'a' AND a.asked = m.a_id
    JOIN answers AS b ON b.side = 'b' AND b.asked = m.b_id AND b.link = a.link
)
SELECT * FROM found;

-- An answer without a partner is compared by its place, and counts as one
-- that arrived in another order.
CREATE TEMP TABLE partners (a_id, b_id, answer);
INSERT INTO partners
SELECT m.a_id, m.b_id, a.effect_id IS NOT NULL FROM matched AS m JOIN turned AS a ON a.side = 'a' AND a.id = m.a_id
UNION ALL
SELECT a.id, b.id, 1 FROM (
    SELECT id, ROW_NUMBER() OVER (ORDER BY start_ns, id) AS nth FROM turned WHERE side = 'a' AND effect_id IS NOT NULL AND id NOT IN (SELECT a_id FROM matched)
) AS a JOIN (
    SELECT id, ROW_NUMBER() OVER (ORDER BY start_ns, id) AS nth FROM turned WHERE side = 'b' AND effect_id IS NOT NULL AND id NOT IN (SELECT b_id FROM matched)
) AS b USING (nth);

CREATE TEMP TABLE arrivals (differ);
INSERT INTO arrivals
SELECT EXISTS (SELECT 1 FROM (
    SELECT ROW_NUMBER() OVER (ORDER BY a_id) AS a, ROW_NUMBER() OVER (ORDER BY b_id) AS b FROM partners WHERE answer
) WHERE a <> b) OR EXISTS (SELECT 1 FROM turned WHERE side = 'a' AND effect_id IS NOT NULL AND id NOT IN (SELECT a_id FROM matched));

-- The measured turns: b_place names one, and says where it was before.
CREATE TEMP TABLE named AS
SELECT p.a_id, p.b_id, p.answer, a.place AS a_place, b.place AS b_place, a.kind,
    CASE WHEN a.place = b.place THEN b.place ELSE b.place || ' (before, ' || a.place || ')' END AS shown,
    a.total AS a_total, b.total AS b_total, a.engine AS a_engine, b.engine AS b_engine, a.rest AS a_rest, b.rest AS b_rest,
    a.worked AS a_worked, b.worked AS b_worked
FROM partners AS p JOIN turned AS a ON a.side = 'a' AND a.id = p.a_id JOIN turned AS b ON b.side = 'b' AND b.id = p.b_id;

-- The counters that both recordings have. A recording names its counters in
-- metadata, so one it names and has no row for is zero.
CREATE TEMP TABLE gaps (op, gap);
INSERT INTO gaps
SELECT o.op, 'not recorded ' || l.side
FROM (SELECT op FROM main.sync_work UNION SELECT op FROM other.sync_work) AS o
CROSS JOIN (
    SELECT 'before' AS side, (SELECT value FROM main.metadata WHERE key = 'work_counters') AS names
    UNION ALL SELECT 'after', (SELECT value FROM other.metadata WHERE key = 'work_counters')
) AS l
WHERE COALESCE(instr(',' || l.names || ',', ',' || o.op || ','), 0) = 0;

CREATE TEMP TABLE operations (side, place, what, value, floor);
INSERT INTO operations
SELECT side, place, 'allocations', allocs, 10 FROM turned
UNION ALL SELECT side, place, 'allocated-bytes', alloc_bytes, 1024 FROM turned
UNION ALL SELECT side, place, 'command-bytes', bytes, 64 FROM turned
UNION ALL SELECT side, place, 'changed nodes', changed, 1 FROM updates
UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN main.sync_work AS w ON w.sync_id = u.sync_id
    WHERE u.side = 'a' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps)
UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN other.sync_work AS w ON w.sync_id = u.sync_id
    WHERE u.side = 'b' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps);

CREATE TEMP TABLE operated AS
SELECT side, place, what, floor, SUM(value) AS value FROM operations GROUP BY side, place, what, floor;

CREATE TEMP TABLE counts (b_id, answer, shown, what, floor, a, b);
INSERT INTO counts
WITH
whats AS MATERIALIZED (SELECT DISTINCT what, floor FROM operations)
SELECT n.b_id, n.answer, n.shown, w.what, w.floor, COALESCE(a.value, 0), COALESCE(b.value, 0)
FROM named AS n JOIN whats AS w
LEFT JOIN operated AS a ON a.side = 'a' AND a.place = n.a_place AND a.what = w.what
LEFT JOIN operated AS b ON b.side = 'b' AND b.place = n.b_place AND b.what = w.what
WHERE a.value IS NOT NULL OR b.value IS NOT NULL OR n.answer;

-- Each answer's count beside the one of the same rank before.
CREATE TEMP TABLE ranked (b_id, what, was);
INSERT INTO ranked
SELECT b.b_id, b.what, a.a
FROM (SELECT b_id, what, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, b_id) AS nth FROM counts WHERE answer) AS b
JOIN (SELECT what, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, b_id) AS nth FROM counts WHERE answer) AS a USING (what, nth);

-- Jobs run beside each other, so those of one task are counted together.
CREATE TEMP TABLE jobs (task, what, floor, a_jobs, b_jobs, a, b);
INSERT INTO jobs
SELECT task, what, CASE WHEN what LIKE '%bytes' THEN 1024 ELSE 10 END, SUM(side = 'a' AND ran), SUM(side = 'b' AND ran), SUM(CASE side WHEN 'a' THEN calls ELSE 0 END), SUM(CASE side WHEN 'b' THEN calls ELSE 0 END)
FROM (
    SELECT 'a' AS side, task, 'allocations' AS what, 1 AS ran, alloc_calls AS calls FROM main.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'b', task, 'allocations', 1, alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'a', task, 'allocated-bytes', 1, alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'b', task, 'allocated-bytes', 1, alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'a', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM main.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'b', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'a', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
    UNION ALL SELECT 'b', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
) GROUP BY task, what;

CREATE TEMP TABLE openings AS
SELECT DISTINCT place FROM updates WHERE side = 'b' AND opens;

-- Only the wait of a turn that closes a window has the longer time, as in
-- findings.sql.
CREATE TEMP TABLE closings AS
SELECT DISTINCT t.place FROM other.idle_work AS w JOIN turned AS t ON t.side = 'b' AND w.end_ns >= t.start_ns AND w.end_ns <= t.end_ns
WHERE w.op = 'window-close' AND t.place NOT IN openings;

-- The rest of a tick is what its longest turn leaves.
CREATE TEMP TABLE timed (place, turn_id, answer, what, a, b);
INSERT INTO timed
SELECT shown, b_id, answer, CASE WHEN opens THEN 'mount or window' ELSE 'whole turn' END, a_total, b_total
FROM (SELECT *, kind = 'mount' OR b_place IN openings OR b_place IN closings AS opens FROM named)
UNION ALL
SELECT shown, b_id, answer, 'whole turn', a_worked, b_worked FROM named WHERE kind <> 'mount' AND b_place IN closings
UNION ALL
SELECT shown, b_id, answer, 'engine and Roc', a_engine, b_engine FROM named WHERE kind <> 'mount' AND b_place NOT IN openings
UNION ALL
SELECT shown, b_id, answer, 'main thread', a_rest, b_rest FROM named WHERE a_rest IS NOT NULL AND b_rest IS NOT NULL;

CREATE TEMP TABLE times (place, turn_id, what, a, b, target, freeze, was);
INSERT INTO times
SELECT t.place, t.turn_id, t.what, t.a, t.b, g.target_ns, g.freeze_ns,
    CASE WHEN t.answer AND (SELECT differ FROM arrivals) THEN MAX(t.a, COALESCE(r.a, t.a)) ELSE t.a END
FROM timed AS t JOIN targets AS g ON g.measure = t.what LEFT JOIN (
    SELECT b.turn_id, b.what, a.a
    FROM (SELECT turn_id, what, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, turn_id) AS nth FROM timed WHERE answer) AS b
    JOIN (SELECT what, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, turn_id) AS nth FROM timed WHERE answer) AS a USING (what, nth)
) AS r ON r.turn_id = t.turn_id AND r.what = t.what;

WITH
statuses AS (
    SELECT w.family, w.always_required OR (SELECT is_macos FROM side_caps WHERE side = 'a') AS required, m.status, m.omitted_events, 'before' AS side
    FROM wanted AS w LEFT JOIN main.measurement_status AS m USING (family)
    UNION ALL
    SELECT w.family, w.always_required OR (SELECT is_macos FROM side_caps WHERE side = 'b') AS required, m.status, m.omitted_events, 'after'
    FROM wanted AS w LEFT JOIN other.measurement_status AS m USING (family)
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(CASE WHEN required THEN (status IS NULL OR status NOT IN ('complete', 'partial')) ELSE status IN ('unfinalized') END) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        COALESCE(group_concat(CASE WHEN status IS NOT 'complete' AND (required OR status IN ('partial', 'unfinalized')) THEN side || ' ' || family || '=' || COALESCE(status, 'no status row') END, '; '), 'every required family is complete') AS evidence_reason
    FROM statuses
),
more (b_id, shown, what, floor, a, b) AS (
    SELECT c.b_id, c.shown, c.what, c.floor, c.a, c.b FROM counts AS c LEFT JOIN ranked AS r ON r.b_id = c.b_id AND r.what = c.what
    WHERE CASE WHEN c.answer AND (SELECT differ FROM arrivals)
        THEN c.what <> 'allocated-bytes' AND c.b > 2 * MAX(c.a, r.was, c.floor, 10) ELSE c.b * 10 > c.a * 11 AND c.b - c.a >= c.floor END
),
-- An even number of answers has two in the middle, and both must rise.
middles (what, floor, a, b, a_high, b_high) AS (
    SELECT a.what, a.floor, MIN(a.a), MIN(b.b), MAX(a.a), MAX(b.b)
    FROM (SELECT what, floor, a, ROW_NUMBER() OVER (PARTITION BY what ORDER BY a, b_id) AS nth, COUNT(*) OVER (PARTITION BY what) AS n FROM counts WHERE answer) AS a
    JOIN (SELECT what, b, ROW_NUMBER() OVER (PARTITION BY what ORDER BY b, b_id) AS nth FROM counts WHERE answer) AS b USING (what, nth)
    WHERE nth * 2 BETWEEN n AND n + 2 AND a.what <> 'allocated-bytes' AND (SELECT differ FROM arrivals) GROUP BY a.what, a.floor
),
-- What an answer copies depends on those before it, so another order changes
-- both an answer's bytes and their sum. A rise of every answer is work, each
-- beside the one of the same rank, and so is a sum that more than doubles.
copied (a, b, floor) AS (
    SELECT SUM(r.was), SUM(c.b), c.floor FROM counts AS c JOIN ranked AS r ON r.b_id = c.b_id AND r.what = c.what
    WHERE c.what = 'allocated-bytes' AND (SELECT differ FROM arrivals) GROUP BY c.floor
    HAVING (MIN(c.b - r.was) >= c.floor AND SUM(c.b) * 10 > SUM(r.was) * 11) OR SUM(c.b) > 2 * MAX(SUM(r.was), c.floor)
),
report (verdict, change, place, turn_id, what, before, after, rank, ratio) AS (
    SELECT 'not comparable', NULL, NULL, NULL, reason, NULL, NULL, 0, NULL FROM unlike
    UNION ALL
    SELECT 'fails', 'more work', shown, b_id, what, a, b, 1, 1.0 * b / MAX(a, floor)
    FROM more WHERE NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', 'more work', 'the middle effect-answer', NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
    FROM middles WHERE b * 10 > a * 11 AND b - a >= floor AND b_high * 10 > a_high * 11 AND b_high - a_high >= floor AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', 'more work', 'all effect-answers', NULL, 'allocated-bytes', a, b, 1, 1.0 * b / MAX(a, floor)
    FROM copied WHERE NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', 'more work', 'jobs of ' || task, NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
    FROM jobs WHERE a_jobs = b_jobs AND b * 10 > a * 11 AND b - a >= floor AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other jobs', 'jobs of ' || task, NULL, what || ', by number of jobs', a_jobs, b_jobs, 4, NULL
    FROM jobs WHERE a_jobs <> b_jobs AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', CASE WHEN was <= target THEN 'new miss' ELSE 'slower' END, place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 2, 1.0 * b / MAX(a, 1)
    FROM times WHERE b >= 2 * target AND (was <= target OR b > 2 * was) AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'known', 'still slow', place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 3, 1.0 * b / a
    FROM times WHERE was >= 2 * target AND b >= 2 * target AND b <= freeze AND b * 4 <= was * 5 AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other order', 'effect answers', NULL, 'each with the answer to the same request', NULL, NULL, 4, NULL
    FROM arrivals WHERE differ AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other counters', 'every update', NULL, what, NULL, NULL, 4, NULL
    FROM (SELECT group_concat(what, ', ') AS what FROM (SELECT op || ' (' || gap || ')' AS what FROM gaps WHERE op NOT IN ('command-bytes', 'roc-turn') ORDER BY op))
    WHERE what IS NOT NULL AND NOT EXISTS (SELECT 1 FROM unlike)
)
SELECT e.evidence_status, e.evidence_reason, r.verdict, r.change, r.place, r.turn_id, r.what, r.before, r.after
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.rank, r.ratio DESC, r.turn_id, r.what;

ROLLBACK TO report;
RELEASE report;
