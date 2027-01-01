-- targets.sql: how long may each part of the main thread's work take?
--
-- findings.sql and rises.sql judge with these, so load this file first:
--
--   sqlite3 -readonly -header -column -cmd ".read observatory/queries/targets.sql" cap.db < observatory/queries/findings.sql
--
-- A person may notice work over target_ns. Over freeze_ns the app looks
-- stuck. Both are compared with a cost, which is the time that the main
-- thread worked, and the time that it waited for something else. The time
-- that it was ready and the app's own threads had the processors counts too,
-- in proportion to how many they had. The time that another program had them
-- is left out. A wait for the system, such as for memory, counts whatever
-- caused it.

CREATE TEMP TABLE targets (measure TEXT PRIMARY KEY, target_ns INTEGER NOT NULL, freeze_ns INTEGER NOT NULL);
INSERT INTO targets VALUES
    ('engine and Roc',    10000000,  100000000), -- one turn, before the window changes
    ('whole turn',        16000000,  160000000), -- a frame at 60 Hz, with its update
    ('mount or window',  100000000, 1000000000), -- a mount, or a turn that opens a window
    ('main thread',      100000000, 1000000000), -- a tick, less a slow turn listed on its own
    ('input wait',       100000000, 1000000000), -- from one look at input to the next, less what is listed
    ('run loop pass',    100000000, 1000000000), -- what AppKit and the system do in one pass, besides its ticks
    ('unasked passes',   100000000, 1000000000); -- passes that nothing asked for, with little rest between them

-- The same work costs more time on an efficiency core or at a lower clock
-- speed. A limit in a spec leaves this room above what it names, and a CI
-- runner fails only over ci_room times that ceiling.
CREATE TEMP TABLE rooms (limit_room REAL NOT NULL, ci_room REAL NOT NULL);
INSERT INTO rooms VALUES (2.0, 2.0);
