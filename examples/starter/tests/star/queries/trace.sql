-- The reading list's own records, the end of each turn and the record that
-- ends the run, in order, as the rows `decode` in trace.roc reads.
--
-- The app records each action a handler applied as `reading_list.action`
-- and the list it then shows as `reading_list.changed`. An app record's
-- payload is the app's value itself, so `value` is that value as JSON
-- text, and NULL on the host's rows. The suite reads it into the app's
-- own type.
--
-- `payloads` is what the run kept of the app's values, and `lost` the
-- number of records missing from the whole capture: the host numbers
-- records from 1 and leaves a number unused when it drops one. Both are
-- the same on every row.
SELECT seq,
       scope,
       name,
       CASE scope WHEN 'app' THEN payload END AS value,
       (SELECT value FROM trace_meta WHERE key = 'payloads') AS payloads,
       (SELECT lost FROM trace_integrity) AS lost
FROM trace
WHERE scope = 'app'
   OR (scope = 'host' AND name = 'run.end')
   OR (scope = 'host' AND name = 'turn' AND phase = 'end')
ORDER BY seq;
