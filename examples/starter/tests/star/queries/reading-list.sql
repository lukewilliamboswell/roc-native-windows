-- The reading list's own records, the end of each turn and the record that
-- ends the run, in order, as the rows `decode` in trace.roc reads.
--
-- The app records each action a handler applied as `reading_list.action`
-- and the list it then shows as `reading_list.changed`. `value` is the
-- app's value as JSON text, and NULL on the host's rows.
--
-- `payloads` is what the run kept of the app's values, and `lost` the
-- number of records missing from the whole capture: the host numbers
-- records from 1 and leaves a number unused when it drops one. Both are
-- the same on every row.
SELECT seq,
       scope,
       name,
       payload -> '$.value' AS value,
       (SELECT value FROM trace_meta WHERE key = 'payloads') AS payloads,
       (SELECT value FROM trace_meta WHERE key = 'lost') + 0 AS lost
FROM trace
WHERE scope = 'app'
   OR (scope = 'host' AND name = 'run.end')
   OR (scope = 'host' AND name = 'turn' AND phase = 'end')
ORDER BY seq;
