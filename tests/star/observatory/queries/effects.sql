-- The host's effect lifecycle records, a spec run's answers and clock
-- moves, and the record that ends the run, in order, as the rows `decode`
-- in effects.roc reads. `id` is the ask's id,
-- 0 on the end record. `outcome` is NULL where a record has none, and
-- `ending` on every record but the last.
--
-- `lost` is the number of records missing from the whole capture, the same
-- on every row: the host numbers records from 1 and leaves a number unused
-- when it drops one.
SELECT seq,
       name,
       phase,
       effect_id AS id,
       outcome,
       payload ->> 'ending' AS ending,
       (SELECT lost FROM trace_integrity) AS lost
FROM trace
WHERE scope = 'host'
  AND level = 'boundary'
  AND (name LIKE 'effect.%' OR name IN ('spec.answer', 'spec.clock', 'run.end'))
ORDER BY seq;
