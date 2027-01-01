-- findings.sql: what would a person notice as slow, and which updates did
-- more work than their change needed?
--
--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" cap.db < observatory/queries/findings.sql
--
-- verdict   fails     a freeze, or native work out of proportion to its
--                     change. Find the cause and fix it.
--           over      a freeze over the limit that its spec gives it. A CI
--                     runner is slower, so there it only warns.
--           unsure    too little was seen of a long wait to tell whether the
--                     app or another program caused it. Record it again.
--           accepted  a freeze within a limit of its spec
--           look      worth a look, but nothing fails
--           unneeded  a limit whose freeze is gone, so remove it
-- finding   stopped   the app ended or was ended while this turn ran
--           freeze    over its freeze time in targets.sql: the app looks stuck
--           miss      over its target: a person may notice the delay
--           work      native operations out of proportion to the change
--           held      the app took too long to decide what a click or a key on
--                     a list means, and the window heard nothing meanwhile
--           limit     a limit that nothing needs, or whose turn never ran
-- place     The turn, in the order the app ran them: 'event 3' is its third
--           event and 'mount 2' its first reload. Look turn_id up in turns.
--           An input wait names what filled it, such as '400 event turns'.
-- measured  What took the time. targets.sql gives the target of each.
-- value     The time that the main thread worked or waited there, or was
--           ready while the app's own threads had the processors. Time in
--           which another program had them is not counted. When main_thread
--           is not recorded (such as on Windows), wall duration is used.
-- mostly    The part that took longest, and part_ms its time. When more than
--           half of value was a wait, or the app's own threads, it names that
--           and detail names the part.
--
-- An empty report with complete evidence is a good result. A lost or partial
-- family can hide a finding. Work is judged only in a recording made with the
-- sentry.
--
-- The recording of a spec holds the limits that the spec accepts, in
-- spec_rules. A limit covers one measure of one turn, and none covers an
-- input wait.
-- most is the multiple of the target it accepts, before the room in targets.sql.

-- Each part that is used more than once is a table. SQLite plans a CTE again
-- at every use, and those of the parts inside it each time. The savepoint
-- drops the tables at the end, and one state of the capture answers for all.
SAVEPOINT report;

CREATE TEMP TABLE host_caps (has_main_thread, has_input_waits, is_macos, has_spec_steps);
INSERT INTO host_caps
SELECT
    EXISTS (SELECT 1 FROM measurement_status WHERE family = 'main_thread' AND status IN ('complete', 'partial')),
    EXISTS (SELECT 1 FROM measurement_status WHERE family = 'input_waits' AND status IN ('complete', 'partial')),
    COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') = 'macos',
    EXISTS (SELECT 1 FROM spec_steps) OR EXISTS (SELECT 1 FROM measurement_status WHERE family = 'spec_steps' AND status IN ('complete', 'partial'));

CREATE TEMP TABLE limits (place, measure, most);
INSERT INTO limits
SELECT place, measure, most FROM spec_rules WHERE rule = 'limit' AND place NOT LIKE 'growth %';

-- What the sampler saw of the main thread, for each turn, each tick and each
-- input wait as a whole. The thread also waited while it was ready and the
-- app's own threads had the processors, and own is that part. engine_waited
-- and engine_own are the parts in which the engine and Roc ran.
CREATE TEMP TABLE seen (wait_ns, tick_id, turn_id, waited, engine_waited, own, engine_own, suspended, known);
INSERT INTO seen
SELECT wait_ns, tick_id, turn_id, SUM(waiting_ns + own_threads_ns), SUM(engine_waiting_ns + engine_own_threads_ns), SUM(own_threads_ns), SUM(engine_own_threads_ns),
    SUM(suspended_ns), SUM(working_ns + waiting_ns + recorder_ns)
FROM main_thread GROUP BY wait_ns, tick_id, turn_id;

CREATE TEMP TABLE seen_turns AS
SELECT turn_id, SUM(waited) AS waited, SUM(engine_waited) AS engine_waited, SUM(own) AS own, SUM(engine_own) AS engine_own, SUM(suspended) AS suspended, SUM(known) AS known
FROM seen WHERE turn_id <> 0 GROUP BY turn_id;

CREATE TEMP TABLE seen_waits AS
SELECT wait_ns, waited, own, known FROM seen WHERE wait_ns <> 0;

-- cost is what the thread worked and was seen to wait. most_cost adds what
-- nobody saw, so a wait between the two leaves the verdict open.
-- When main_thread is not recorded, fall back to wall-clock duration.
CREATE TEMP TABLE named AS
WITH
-- A nested run loop suspends the tick that started it, and the turn in it.
-- A tick with one turn has the exact time.
timed_turns AS MATERIALIZED (
    SELECT t.id, t.tick_id, t.engine_cpu_ns, MAX(t.cpu_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_cpu_ns ELSE 0 END, 0) AS cpu, t.kind, t.start_ns, t.end_ns, t.engine_ns, t.apply_ns, t.alloc_calls, t.command_bytes,
        t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id) AS place,
        MAX(t.end_ns - t.start_ns - CASE WHEN k.id IS NOT NULL AND k.turns = 1 THEN k.suspended_ns ELSE COALESCE(s.suspended, 0) END, 0) AS total,
        COALESCE(s.waited, 0) AS waited, COALESCE(s.engine_waited, 0) AS engine_waited, COALESCE(s.own, 0) AS own, COALESCE(s.engine_own, 0) AS engine_own, COALESCE(s.known, 0) AS known,
        ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id) AS nth_in_tick,
        ROW_NUMBER() OVER (ORDER BY t.start_ns, t.id) AS nth,
        (SELECT has_main_thread FROM host_caps) AS has_main
    FROM turns AS t LEFT JOIN ticks AS k ON k.id = t.tick_id LEFT JOIN seen_turns AS s ON s.turn_id = t.id
)
SELECT *,
    CASE WHEN has_main THEN MIN(total, cpu + waited) ELSE total END AS cost,
    CASE WHEN has_main THEN MIN(total, cpu + waited + MAX(total - known, 0)) ELSE total END AS most_cost,
    CASE WHEN has_main THEN MIN(engine_ns, engine_cpu_ns + engine_waited) ELSE engine_ns END AS engine_cost,
    CASE WHEN has_main THEN MIN(engine_ns, engine_cpu_ns + engine_waited + MAX(total - known, 0)) ELSE engine_ns END AS most_engine_cost
FROM timed_turns;

CREATE TEMP TABLE updates AS
WITH
-- An update belongs to the last turn of its tick that started before it.
-- One pass in time order finds that turn even in a tick of many thousands.
timeline (tick_id, start_ns, is_sync, id, nth) AS (
    SELECT tick_id, start_ns, 0, id, nth FROM named
    UNION ALL SELECT tick_id, start_ns, 1, id, NULL FROM syncs
),
owners AS MATERIALIZED (
    SELECT id AS sync_id, is_sync,
        MAX(nth) OVER (PARTITION BY tick_id ORDER BY start_ns, is_sync, id ROWS UNBOUNDED PRECEDING) AS nth
    FROM timeline
)
SELECT o.nth, s.id, s.layout_ns, s.arrange_ns, s.end_ns,
    MIN(s.id) OVER (PARTITION BY s.window_id) = s.id AS opens,
    ROW_NUMBER() OVER (PARTITION BY o.nth ORDER BY s.end_ns - s.start_ns DESC, s.id) AS longest
FROM owners AS o JOIN syncs AS s ON s.id = o.sync_id WHERE o.is_sync = 1;

CREATE TEMP TABLE compared_turns AS
WITH
updated AS MATERIALIZED (
    SELECT n.nth, SUM(u.layout_ns) AS layout, SUM(u.arrange_ns) AS arrange, MAX(u.opens) AS opens,
        MIN(CASE u.longest WHEN 1 THEN u.id END) AS sync_id
    FROM updates AS u JOIN named AS n ON n.nth = u.nth WHERE u.end_ns <= n.end_ns GROUP BY n.nth
),
-- AppKit asks the window server about a window that it closes, and waits.
closing AS MATERIALIZED (
    SELECT DISTINCT n.id FROM idle_work AS w JOIN named AS n ON w.end_ns >= n.start_ns AND w.end_ns <= n.end_ns WHERE w.op = 'window-close'
),
long_turns AS (
    SELECT n.*, COALESCE(u.layout, 0) AS layout, COALESCE(u.arrange, 0) AS arrange, u.sync_id,
        n.kind = 'mount' OR COALESCE(u.opens, 0) AS opens, n.id IN (SELECT id FROM closing) AS closes,
        CASE WHEN n.has_main THEN MIN(n.total, n.cpu) ELSE n.total END AS worked
    FROM named AS n LEFT JOIN updated AS u ON u.nth = n.nth WHERE n.total > (SELECT MIN(target_ns) FROM targets)
)
SELECT t.*, most_engine_cost > e.freeze_ns AS engine_may, CASE WHEN engine_cost > e.freeze_ns THEN engine_cost ELSE 0 END AS frozen,
    engine_cost * w.target_ns > cost * e.target_ns AS engine_first, w.freeze_ns AS whole_freeze
FROM long_turns AS t JOIN targets AS w ON w.measure = 'whole turn' JOIN targets AS e ON e.measure = 'engine and Roc';

CREATE TEMP TABLE judged_turns AS
WITH
-- Each measure of a turn that may be a freeze has a row, because a limit on
-- one accepts nothing of the other. The engine answers for its own freeze, so
-- the whole turn then has a row only when the rest of it may be one too. A
-- turn that is no freeze has one row, for what is furthest over its target.
measured_turns AS (
    SELECT *, 'mount or window' AS measured, cost AS took, most_cost AS at_most, 0 AS besides, waited AS held, own AS held_own FROM compared_turns WHERE opens OR closes
    UNION ALL
    SELECT *, 'engine and Roc', engine_cost, most_engine_cost, 0, engine_waited, engine_own FROM compared_turns
    WHERE NOT opens AND (engine_may OR engine_first AND NOT closes AND most_cost <= whole_freeze)
    UNION ALL
    -- Only the wait to close a window has the longer time. What the thread
    -- itself works is held to the freeze of any other turn.
    SELECT *, 'whole turn', CASE WHEN closes THEN worked ELSE cost END - frozen, CASE WHEN closes THEN worked ELSE most_cost END - frozen, frozen,
        CASE WHEN closes THEN 0 ELSE waited - CASE WHEN frozen > 0 THEN engine_waited ELSE 0 END END,
        CASE WHEN closes THEN 0 ELSE own - CASE WHEN frozen > 0 THEN engine_own ELSE 0 END END FROM compared_turns
    WHERE NOT opens AND (CASE WHEN closes THEN worked ELSE most_cost END - frozen > whole_freeze OR NOT closes AND NOT engine_may AND NOT engine_first)
)
SELECT m.*, g.target_ns AS target, g.freeze_ns AS freeze FROM measured_turns AS m JOIN targets AS g ON g.measure = m.measured;

-- What the first turn of a process makes for the first time, which AppKit
-- prepares then. Only that turn has these spans.
CREATE TEMP TABLE firsts AS
SELECT t.id, SUM(CASE WHEN s.span IN ('first-window', 'first-content', 'first-declaration') THEN s.end_ns - s.start_ns ELSE 0 END) AS window,
    SUM(CASE WHEN s.span IN ('first-window', 'first-content', 'first-declaration') THEN 0 ELSE s.end_ns - s.start_ns END) AS views
FROM judged_turns AS t JOIN spans AS s ON s.span GLOB 'first-*' AND s.start_ns >= t.start_ns AND s.end_ns <= t.end_ns
WHERE t.kind = 'mount' GROUP BY t.id;

-- Work that is listed already leaves the rest of its tick to judge. A miss
-- fails nothing, so only a freeze is taken off before the rest is held to the
-- time of a freeze. Otherwise ten slow turns in a row would pass.
CREATE TEMP TABLE listed AS
SELECT id, tick_id, total, cpu, MAX(took > freeze OR at_most > freeze) AS froze FROM judged_turns WHERE took > target OR at_most > freeze GROUP BY id;

CREATE TEMP TABLE listed_turns AS
SELECT j.tick_id, froze, SUM(total) AS total, SUM(cpu) AS cpu, SUM(s.waited) AS waited, SUM(s.own) AS own, SUM(s.known) AS known
FROM listed AS j LEFT JOIN seen_turns AS s ON s.turn_id = j.id GROUP BY tick_id, froze;

CREATE TEMP TABLE whole_ticks AS
WITH
seen_ticks AS MATERIALIZED (SELECT tick_id, waited, own, known FROM seen WHERE tick_id <> 0 AND turn_id = 0)
SELECT k.id, k.kind, k.start_ns, k.end_ns, k.thread_id, k.turns, k.turn_ns, k.apply_ns, k.sync_ns, k.paint_ns, k.alloc_calls, k.command_bytes,
    MAX(k.end_ns - k.start_ns - k.suspended_ns, 0) AS total, MAX(k.cpu_ns - k.suspended_cpu_ns, 0) AS cpu,
    COALESCE(s.waited, 0) AS waited, COALESCE(s.own, 0) AS own, COALESCE(s.known, 0) AS known,
    (SELECT has_main_thread FROM host_caps) AS has_main
FROM ticks AS k LEFT JOIN seen_ticks AS s ON s.tick_id = k.id WHERE k.kind <> 'poll';

CREATE TEMP TABLE costed_ticks AS
WITH
rest_ticks AS MATERIALIZED (
    SELECT k.*, n.place AS first_place, n.id AS first_turn,
        k.total - COALESCE(f.total, 0) AS thawed_total, k.cpu - COALESCE(f.cpu, 0) AS thawed_cpu,
        k.waited - COALESCE(f.waited, 0) AS thawed_waited, k.own - COALESCE(f.own, 0) AS thawed_own, k.known - COALESCE(f.known, 0) AS thawed_known,
        k.total - COALESCE(f.total, 0) - COALESCE(m.total, 0) AS rest_total, k.cpu - COALESCE(f.cpu, 0) - COALESCE(m.cpu, 0) AS rest_cpu,
        k.waited - COALESCE(f.waited, 0) - COALESCE(m.waited, 0) AS rest_waited,
        ROW_NUMBER() OVER (PARTITION BY k.kind ORDER BY k.start_ns, k.id) AS nth
    FROM whole_ticks AS k
    LEFT JOIN listed_turns AS f ON f.tick_id = k.id AND f.froze
    LEFT JOIN listed_turns AS m ON m.tick_id = k.id AND NOT m.froze
    LEFT JOIN named AS n ON n.tick_id = k.id AND n.nth_in_tick = 1
)
SELECT *,
    CASE WHEN has_main THEN MAX(0, MIN(thawed_total, MAX(thawed_cpu, 0) + MAX(thawed_waited, 0))) ELSE MAX(0, thawed_total) END AS thawed,
    CASE WHEN has_main THEN MAX(0, MIN(thawed_total, MAX(thawed_cpu, 0) + MAX(thawed_waited, 0) + MAX(thawed_total - MAX(thawed_known, 0), 0))) ELSE MAX(0, thawed_total) END AS at_most,
    CASE WHEN has_main THEN MAX(0, MIN(rest_total, MAX(rest_cpu, 0) + MAX(rest_waited, 0))) ELSE MAX(0, rest_total) END AS rest
FROM rest_ticks;

CREATE TEMP TABLE long_ticks AS
SELECT c.*, CASE WHEN at_most > freeze_ns THEN thawed ELSE rest END AS took, target_ns AS target, freeze_ns AS freeze
FROM costed_ticks AS c JOIN targets AS g ON g.measure = 'main thread' WHERE rest > target_ns OR at_most > freeze_ns;

-- Input waits for all that runs between two looks at it, however short each
-- part is. A tick that a panel keeps open can span many waits. Waits never
-- overlap, so the last that starts before a tick or a turn is the first it is in.
CREATE TEMP TABLE long_waits AS
SELECT w.id, w.start_ns, w.end_ns, w.end_ns - w.start_ns AS total, w.cpu_ns AS cpu, COALESCE(s.waited, 0) AS waited, COALESCE(s.own, 0) AS own, COALESCE(s.known, 0) AS known
FROM input_waits AS w LEFT JOIN seen_waits AS s ON s.wait_ns = MAX(1, w.start_ns)
WHERE w.end_ns - w.start_ns > (SELECT target_ns FROM targets WHERE measure = 'input wait');

CREATE TEMP TABLE costed_waits AS
WITH
wait_ticks AS MATERIALIZED (
    SELECT w.id AS wait_id, t.id AS tick_id, MIN(t.end_ns, w.end_ns) - MAX(t.start_ns, w.start_ns) AS shared
    FROM whole_ticks AS t CROSS JOIN input_waits AS w ON w.start_ns < t.end_ns AND w.end_ns > t.start_ns
        AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= t.start_ns), t.start_ns)
    WHERE +w.id IN (SELECT id FROM long_waits)
),
-- froze is what a turn or a tick already answers for as a freeze, and listed
-- what one answers for at all.
wait_work AS MATERIALIZED (
    SELECT i.wait_id, COUNT(*) AS ticks, SUM(k.turns) AS turns,
        SUM(MIN(shared, k.total - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_total END)) AS froze_total,
        SUM(MIN(shared, k.cpu - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_cpu END)) AS froze_cpu,
        SUM(MIN(shared, k.waited - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_waited END)) AS froze_waited,
        SUM(MIN(shared, k.own - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_own END)) AS froze_own,
        SUM(MIN(shared, k.known - CASE WHEN l.at_most > l.freeze THEN 0 ELSE k.thawed_known END)) AS froze_known,
        SUM(CASE WHEN l.id IS NULL THEN MIN(shared, k.rest) ELSE 0 END) AS rest
    FROM wait_ticks AS i JOIN costed_ticks AS k ON k.id = i.tick_id LEFT JOIN long_ticks AS l ON l.id = k.id GROUP BY i.wait_id
)
SELECT w.*, COALESCE(k.ticks, 0) AS ticks, COALESCE(k.turns, 0) AS turns, COALESCE(k.rest, 0) AS rest,
    w.total - COALESCE(froze_total, 0) AS thawed_total, MAX(0, w.cpu - COALESCE(froze_cpu, 0)) + MAX(0, w.waited - COALESCE(froze_waited, 0)) AS thawed,
    MAX(0, w.waited - COALESCE(froze_waited, 0)) AS held, MAX(0, w.own - COALESCE(froze_own, 0)) AS held_own,
    MAX(0, w.total - COALESCE(froze_total, 0) - MAX(0, w.known - COALESCE(froze_known, 0))) AS unseen
FROM long_waits AS w LEFT JOIN wait_work AS k ON k.wait_id = w.id;

CREATE TEMP TABLE judged_waits AS
SELECT w.id, w.start_ns, w.end_ns, w.ticks, w.turns, CASE WHEN MIN(thawed_total, thawed + unseen) > freeze_ns THEN MIN(thawed_total, thawed) ELSE rest END AS took,
    MIN(thawed_total, thawed + unseen) AS at_most, thawed_total AS total, held, held_own, target_ns AS target, freeze_ns AS freeze
FROM costed_waits AS w JOIN targets AS g ON g.measure = 'input wait'
WHERE rest > target_ns OR MIN(thawed_total, thawed + unseen) > freeze_ns;

CREATE TEMP TABLE passes AS
WITH
-- The longest tick bounds how far back one that overlaps a pass can start.
longest (ns) AS (SELECT MAX(end_ns - start_ns) FROM whole_ticks)
SELECT p.id, p.start_ns, p.end_ns, p.end_ns - p.start_ns AS total, p.dispatched OR COUNT(t.id) > 0 AS asked,
    MAX(p.cpu_ns - COALESCE(SUM(t.cpu_ns - t.suspended_cpu_ns), 0), 0) AS cpu
FROM ticks AS p LEFT JOIN ticks AS t ON t.start_ns < p.end_ns AND t.start_ns >= p.start_ns - (SELECT ns FROM longest) AND t.end_ns > p.start_ns
    AND t.kind <> 'poll' AND +t.thread_id = p.thread_id AND +t.run_loop_id = p.run_loop_id
WHERE p.kind = 'poll' AND (SELECT has_main_thread FROM host_caps) GROUP BY p.id;

CREATE TEMP TABLE rest_passes AS
WITH
-- The passes in one wait are a run loop that takes no input. What a wait that
-- is reported as a freeze shares with a pass is listed there. Of each other
-- wait, a pass has its part of what no freeze in it answers for. A sampler
-- that is on time does not see the first 20 ms of a wait and the last 5, so
-- only what is more than that counts as unseen.
pass_waits AS MATERIALIZED (
    SELECT id, SUM(CASE WHEN listed THEN shared ELSE 0 END) AS listed,
        CAST(SUM(CASE WHEN listed THEN 0 ELSE held * part END) AS INTEGER) AS held,
        CAST(SUM(CASE WHEN listed THEN 0 ELSE held_own * part END) AS INTEGER) AS held_own,
        CAST(SUM(CASE WHEN listed THEN 0 ELSE unseen * part END) AS INTEGER) AS unseen
    FROM (
        SELECT *, MIN(1.0, 1.0 * shared / MAX(total, 1)) AS part FROM (
            SELECT p.id, MIN(p.end_ns, w.end_ns) - MAX(p.start_ns, w.start_ns) AS shared, COALESCE(j.at_most > j.freeze, 0) AS listed,
                COALESCE(c.thawed_total, w.end_ns - w.start_ns) AS total, COALESCE(c.held, s.waited, 0) AS held, COALESCE(c.held_own, s.own, 0) AS held_own,
                MAX(COALESCE(c.unseen, w.end_ns - w.start_ns - COALESCE(s.known, 0)) - 25000000, 0) AS unseen
            FROM passes AS p CROSS JOIN input_waits AS w ON w.start_ns < p.end_ns AND w.end_ns > p.start_ns
                AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= p.start_ns), p.start_ns)
            LEFT JOIN seen_waits AS s ON s.wait_ns = MAX(1, w.start_ns) LEFT JOIN costed_waits AS c ON c.id = w.id LEFT JOIN judged_waits AS j ON j.id = w.id
        )
    ) GROUP BY id
)
SELECT p.*, MAX(p.total - COALESCE(w.listed, 0), 0) AS rest, CAST(p.cpu * MAX(1 - 1.0 * COALESCE(w.listed, 0) / MAX(p.total, 1), 0) AS INTEGER) AS rest_cpu,
    COALESCE(w.held, 0) AS held, COALESCE(w.held_own, 0) AS held_own, COALESCE(w.unseen, 0) AS unseen,
    SUM(p.total) OVER (ORDER BY p.start_ns, p.id ROWS UNBOUNDED PRECEDING) - p.total AS busy_before,
    SUM(p.asked) OVER (ORDER BY p.start_ns, p.id ROWS UNBOUNDED PRECEDING) AS asked_before
FROM passes AS p LEFT JOIN pass_waits AS w ON w.id = p.id;

CREATE TEMP TABLE filled_waits AS
WITH
-- What filled the wait: the kind of turn that took longest, or AppKit and
-- the system when that took longer.
wait_kinds AS MATERIALIZED (
    SELECT w.id AS wait_id, n.kind, COUNT(*) AS n, SUM(MIN(n.total, MIN(n.end_ns, w.end_ns) - MAX(n.start_ns, w.start_ns))) AS ns, MIN(n.nth) AS nth
    FROM named AS n CROSS JOIN input_waits AS w ON w.start_ns < n.end_ns AND w.end_ns > n.start_ns
        AND w.start_ns >= COALESCE((SELECT MAX(start_ns) FROM input_waits WHERE start_ns <= n.start_ns), n.start_ns)
    LEFT JOIN listed AS j ON j.id = n.id LEFT JOIN long_ticks AS l ON l.id = n.tick_id
    WHERE +w.id IN (SELECT id FROM judged_waits) AND COALESCE(j.froze, 0) = 0 AND COALESCE(l.at_most > l.freeze, 0) = 0 GROUP BY w.id, n.kind
),
wait_fills AS MATERIALIZED (
    SELECT w.*, k.kind, k.n, k.ns, k.nth, w.total - COALESCE(SUM(k.ns) OVER (PARTITION BY w.id), 0) AS other,
        ROW_NUMBER() OVER (PARTITION BY w.id ORDER BY k.ns DESC, k.kind) AS rn
    FROM judged_waits AS w LEFT JOIN wait_kinds AS k ON k.wait_id = w.id
)
SELECT id, start_ns, end_ns, ticks, turns, took, at_most, held, held_own, target, freeze, CASE WHEN ns >= other THEN kind END AS kind, n, nth, MAX(COALESCE(ns, 0), other) AS ns
FROM wait_fills WHERE rn = 1;

CREATE TEMP TABLE judged_passes AS
WITH
-- AppKit can go on laying out a window that nothing changes, or wait again and
-- again. Such a pass has no input and no tick. Each one is short, so they are
-- added up until the main thread rests for more than half of the time and
-- something asks for a pass. A timer alone does not start the sum again.
unasked_passes AS MATERIALIZED (
    SELECT *, MIN(rest, rest_cpu + held) AS cost, MIN(rest, rest_cpu + held + unseen) AS most_cost FROM rest_passes WHERE NOT asked
),
stretches AS MATERIALIZED (
    SELECT *, SUM(starts) OVER (ORDER BY start_ns, id ROWS UNBOUNDED PRECEDING) AS stretch FROM (
        SELECT *, asked_before > LAG(asked_before, 1, asked_before) OVER (ORDER BY start_ns, id)
                AND start_ns - LAG(start_ns, 1, start_ns) OVER (ORDER BY start_ns, id) > 2 * (busy_before - LAG(busy_before, 1, busy_before) OVER (ORDER BY start_ns, id)) AS starts
        FROM unasked_passes WHERE most_cost > (SELECT target_ns FROM targets WHERE measure = 'whole turn')
    )
),
unasked AS MATERIALIZED (
    SELECT MIN(id) AS id, MAX(end_ns) AS end_ns, SUM(CASE WHEN cost > (SELECT target_ns FROM targets WHERE measure = 'whole turn') THEN cost ELSE 0 END) AS took,
        SUM(most_cost) AS at_most, COUNT(*) AS n, SUM(held) AS held, SUM(held_own) AS held_own FROM stretches GROUP BY stretch
)
SELECT g.measure, u.*, g.target_ns AS target, g.freeze_ns AS freeze FROM unasked AS u JOIN targets AS g ON g.measure = 'unasked passes' WHERE took > target_ns OR at_most > freeze_ns
UNION ALL
-- AppKit lays out and draws after the ticks of a pass, and no turn has
-- that time.
SELECT g.measure, p.id, p.end_ns, p.rest_cpu, p.rest_cpu, 1, 0, 0, g.target_ns, g.freeze_ns FROM rest_passes AS p JOIN targets AS g ON g.measure = 'run loop pass'
WHERE p.asked AND p.rest_cpu > g.target_ns;

-- The last turn before each of these passes and waits.
CREATE TEMP TABLE before (measure, id, at_ns, nth);
INSERT INTO before
SELECT measure, id, at_ns, MAX(nth) OVER (ORDER BY at_ns, id IS NULL ROWS UNBOUNDED PRECEDING) FROM (
    SELECT NULL AS measure, NULL AS id, nth, start_ns AS at_ns FROM named
    UNION ALL SELECT measure, id, NULL, end_ns FROM judged_passes
    UNION ALL SELECT 'input wait', id, NULL, start_ns FROM filled_waits
);

CREATE TEMP TABLE judged AS
WITH
parts (id, measured, part, ns) AS (
    SELECT id, measured, 'engine and Roc', engine_ns FROM judged_turns WHERE besides = 0
    UNION ALL SELECT id, measured, 'applying commands', apply_ns - COALESCE(f.window + f.views, 0) FROM judged_turns LEFT JOIN firsts AS f USING (id)
    UNION ALL SELECT id, measured, 'the first window', f.window FROM judged_turns JOIN firsts AS f USING (id)
    UNION ALL SELECT id, measured, 'the first view of each kind', f.views FROM judged_turns JOIN firsts AS f USING (id)
    UNION ALL SELECT id, measured, 'layout', layout FROM judged_turns
    UNION ALL SELECT id, measured, 'arranging views', arrange FROM judged_turns
    UNION ALL SELECT id, measured, 'the rest of the turn', total - engine_ns - apply_ns - layout - arrange FROM judged_turns
),
largest AS MATERIALIZED (
    SELECT id, measured, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id, measured ORDER BY ns DESC, part) AS rn FROM parts) WHERE rn = 1
),
tick_parts (id, part, ns) AS (
    SELECT id, 'engine and Roc', turn_ns FROM long_ticks
    UNION ALL SELECT id, 'applying commands', apply_ns FROM long_ticks
    UNION ALL SELECT id, 'updating windows', sync_ns FROM long_ticks
    UNION ALL SELECT id, 'drawing', paint_ns FROM long_ticks
),
largest_tick AS MATERIALIZED (
    SELECT id, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC, part) AS rn FROM tick_parts) WHERE rn = 1
),
timed (at_place, place, turn_id, sync_id, measured, took, at_most, target, freeze, held, held_own, mostly, part_ns, detail) AS MATERIALIZED (
    SELECT j.place, j.place, j.id, j.sync_id, j.measured, j.took, j.at_most, j.target, j.freeze, j.held, j.held_own, l.part, l.ns,
        CASE WHEN j.besides > 0 THEN 'besides the ' || ROUND(j.besides / 1000000.0, 1) || ' ms of its engine, ' ELSE '' END || j.alloc_calls || ' allocations, ' || j.command_bytes || ' command bytes'
            || COALESCE((SELECT ', ' || s.changed || ' changed nodes, first '
                || CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END
                FROM syncs AS s WHERE s.id = j.sync_id), '')
    FROM judged_turns AS j JOIN largest AS l USING (id, measured) WHERE j.took > j.target OR j.at_most > j.freeze
    UNION ALL
    SELECT first_place, kind || COALESCE(' tick at ' || first_place, ' tick ' || nth), first_turn, NULL, 'main thread', took, at_most, target, freeze, thawed_waited, thawed_own, l.part, l.ns,
        turns || ' turns, ' || alloc_calls || ' allocations, ' || command_bytes || ' command bytes'
    FROM long_ticks JOIN largest_tick AS l USING (id)
    UNION ALL
    -- No place, because no limit accepts these passes or an input wait.
    SELECT NULL, 'run loop after ' || COALESCE(n.place, 'the start'), n.id, NULL, p.measure, p.took, p.at_most, p.target, p.freeze, p.held, p.held_own, 'AppKit and system', p.took,
        CASE p.measure WHEN 'run loop pass' THEN 'layout, drawing and other work besides the ticks of pass '
            ELSE p.n || ' passes that no input, turn or answer asked for, from pass ' END || p.id
    FROM judged_passes AS p JOIN before AS b ON b.id = p.id AND b.measure = p.measure LEFT JOIN named AS n ON n.nth = b.nth
    UNION ALL
    SELECT NULL, CASE WHEN w.kind IS NOT NULL THEN w.n || ' ' || w.kind || CASE w.n WHEN 1 THEN ' turn from ' ELSE ' turns from ' END || n.place ELSE 'run loop after ' || COALESCE(n.place, 'the start') END,
        n.id, NULL, 'input wait', w.took, w.at_most, w.target, w.freeze, w.held, w.held_own, CASE WHEN w.kind IS NOT NULL THEN w.kind || ' turns' ELSE 'AppKit and system' END, w.ns,
        w.ticks || ' ticks with ' || w.turns || ' turns ran before the app looked at input again, in input wait ' || w.id
    FROM filled_waits AS w JOIN before AS b ON b.id = w.id AND b.measure = 'input wait' LEFT JOIN named AS n ON n.nth = COALESCE(w.nth, b.nth)
)
SELECT t.*, l.most, l.most * t.target * r.limit_room AS ceiling, r.ci_room, t.took > t.freeze AS froze, t.took <= t.freeze AND t.at_most > t.freeze AS unsure,
    CASE WHEN 2 * MIN(t.held_own, t.took) > t.took THEN 'the app''s own threads' WHEN 2 * MIN(t.held - t.held_own, t.took) > t.took THEN 'waiting' END AS cause
FROM timed AS t JOIN rooms AS r LEFT JOIN limits AS l ON l.place = t.at_place AND l.measure = replace(lower(t.measured), ' ', '-');

WITH
wanted (family, required) AS (
    SELECT 'ticks', 1
    UNION ALL SELECT 'turns', 1
    UNION ALL SELECT 'syncs', 1
    UNION ALL SELECT 'findings', 0
    UNION ALL SELECT 'spec_rules', (SELECT is_macos OR has_spec_steps FROM host_caps)
    UNION ALL SELECT 'main_thread', (SELECT is_macos FROM host_caps)
    UNION ALL SELECT 'input_waits', (SELECT is_macos FROM host_caps)
),
evidence AS (
    SELECT
        -- Without the sentry there are no work rows, and times are still known.
        -- On Windows, main_thread and input_waits are not_recorded, and
        -- spec_rules is optional when no spec_steps exist.
        CASE
            WHEN SUM(
                CASE WHEN w.required THEN (m.status IS NULL OR m.status NOT IN ('complete', 'partial'))
                     ELSE m.status IN ('unfinalized') END
            ) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
-- A turn or a tick is written when it ends, so one that the sampler saw and
-- that has no row was still running when the app stopped.
stopped (place, turn_id, ns) AS (
    SELECT COALESCE(NULLIF(m.turn_kind, '') || ' ' || (1 + (SELECT COUNT(*) FROM turns AS t WHERE t.kind = m.turn_kind AND t.start_ns < m.end_ns)),
            'the main thread''s work after ' || COALESCE((SELECT place FROM named ORDER BY nth DESC LIMIT 1), 'the start')), NULLIF(m.turn_id, 0),
        (SELECT SUM(end_ns - start_ns) FROM main_thread AS a WHERE a.turn_id = m.turn_id AND a.tick_id = m.tick_id AND a.wait_ns = m.wait_ns)
    FROM main_thread AS m
    WHERE m.id = (SELECT id FROM main_thread ORDER BY end_ns DESC, turn_id DESC, tick_id DESC LIMIT 1)
      AND (SELECT value FROM metadata WHERE key = 'final_state') <> 'complete'
      AND CASE WHEN m.turn_id <> 0 THEN NOT EXISTS (SELECT 1 FROM turns AS t WHERE t.id = m.turn_id)
          WHEN m.tick_id <> 0 THEN NOT EXISTS (SELECT 1 FROM ticks AS t WHERE t.id = m.tick_id)
          ELSE NOT EXISTS (SELECT 1 FROM input_waits AS w WHERE MAX(1, w.start_ns) = m.wait_ns) END
),
report (verdict, finding, place, turn_id, sync_id, measured, value, target, times_target, mostly, part_ms, detail, rank) AS (
    SELECT 'fails', 'stopped', place, turn_id, NULL, 'whole turn', ROUND(ns / 1000000.0, 1) || ' ms', NULL, NULL, NULL, NULL, 'the app stopped here, and this work never ended', 0
    FROM stopped
    UNION ALL
    SELECT CASE WHEN unsure THEN 'unsure' WHEN NOT froze THEN 'look' WHEN took <= ceiling THEN 'accepted' WHEN took <= COALESCE(ceiling, CASE WHEN measured IN ('whole turn', 'engine and Roc') THEN freeze END) * ci_room THEN 'over' ELSE 'fails' END,
        CASE WHEN froze OR unsure THEN 'freeze' ELSE 'miss' END, place, turn_id, sync_id, measured,
        ROUND(CASE WHEN unsure THEN at_most ELSE took END / 1000000.0, 1) || ' ms', target / 1000000 || ' ms', ROUND(1.0 * took / target, 1), COALESCE(cause, mostly),
        ROUND(CASE cause WHEN 'waiting' THEN held - held_own WHEN 'the app''s own threads' THEN held_own ELSE part_ns END / 1000000.0, 1),
        CASE WHEN unsure THEN 'only ' || ROUND(took / 1000000.0, 1) || ' ms of it was seen, ' WHEN froze AND took > ceiling THEN 'over its limit of ' || most || ' times the target, ' ELSE '' END
            || CASE WHEN cause IS NOT NULL THEN 'in ' || mostly || ', ' ELSE '' END || replace(detail, char(9), ' '),
        CASE WHEN unsure THEN 1 WHEN NOT froze THEN 3 WHEN took <= ceiling THEN 2 ELSE 0 END
    FROM judged
    UNION ALL
    SELECT 'fails', 'work', COALESCE(n.place, 'sync ' || s.id), n.id, s.id,
        f.op, f.value, f.per_node, ROUND(1.0 * f.value / NULLIF(f.per_node, 0), 1), f.kind, NULL,
        s.changed || ' changed nodes, first '
            || replace(CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END, char(9), ' ')
            || CASE WHEN f.op = 'size-request' THEN COALESCE((SELECT ', most asked by ' || q.view || ' in ' || COALESCE(NULLIF(q.path, ''), 'no element') || ' (' || q.count || ')'
                FROM size_requests AS q WHERE q.sync_id = s.id ORDER BY q.count DESC, q.id LIMIT 1), '') ELSE '' END, 1
    FROM findings AS f JOIN syncs AS s ON s.id = f.sync_id
    LEFT JOIN updates AS u ON u.id = s.id LEFT JOIN named AS n ON n.nth = u.nth
    WHERE f.kind IN ('per-node', 'whole-redraw', 'paint-in-sync')
    UNION ALL
    SELECT 'look', 'held', COALESCE('after ' || (SELECT place FROM named WHERE start_ns < w.end_ns ORDER BY nth DESC LIMIT 1), 'the start'), NULL, NULL,
        'gesture on a list', w.count, NULL, NULL, 'waiting', NULL, 'the app had not decided it after 5 s, so the input behind it went on', 3
    FROM (SELECT end_ns, count FROM idle_work WHERE op = 'gesture-overdue'
        UNION ALL SELECT s.end_ns, k.count FROM sync_work AS k JOIN syncs AS s ON s.id = k.sync_id WHERE k.op = 'gesture-overdue') AS w
    UNION ALL
    SELECT 'fails', 'limit', l.place, NULL, NULL, replace(l.measure, '-', ' '), NULL, NULL, NULL, NULL, NULL, 'its limit names a turn that never ran', 0
    FROM limits AS l WHERE l.place NOT IN (SELECT place FROM named)
    UNION ALL
    -- Half a freeze leaves room for a faster machine or a quiet moment.
    SELECT 'unneeded', 'limit', l.place, NULL, NULL, replace(l.measure, '-', ' '), NULL, NULL, NULL, NULL, NULL, 'no longer near a freeze, so remove its limit', 4
    FROM limits AS l WHERE l.place IN (SELECT place FROM named) AND NOT EXISTS (
        SELECT 1 FROM judged AS j WHERE j.at_place = l.place AND replace(lower(j.measured), ' ', '-') = l.measure AND 2 * j.at_most > j.freeze)
)
SELECT e.evidence_status, e.evidence_reason, r.verdict, r.finding, r.place, r.turn_id, r.sync_id, r.measured, r.value, r.target,
    r.times_target, r.mostly, r.part_ms, r.detail
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.rank, r.times_target DESC, r.turn_id;

ROLLBACK TO report;
RELEASE report;
