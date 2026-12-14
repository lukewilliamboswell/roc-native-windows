-- The host's turn pump records, the answers threads hand it, a spec
-- runner's own ticks and the record that ends the run, in order, as the
-- rows `decode` in pump.roc reads. Most are debug records, so the capture
-- must be recorded with --host-observe-trace=debug: `detail` says whether
-- it was, the same on every row.
--
-- The facts a record carries are NULL on the records without them. A JSON
-- true is 1 and a false 0.
--
-- `lost` is the number of records missing from the whole capture, the same
-- on every row: the host numbers records from 1 and leaves a number unused
-- when it drops one.
SELECT seq,
       name,
       phase,
       outcome,
       payload ->> 'kind' AS kind,
       payload ->> 'pending' AS pending,
       payload ->> 'private' AS private_turns,
       payload ->> 'effects_idle' AS effects_idle,
       payload ->> 'unsynced' AS unsynced,
       payload ->> 'batch_open' AS batch_open,
       payload ->> 'flush' AS flush,
       payload ->> 'in_flight' AS in_flight,
       payload ->> 'ending' AS ending,
       (SELECT value FROM trace_meta WHERE key = 'detail') AS detail,
       (SELECT lost FROM trace_integrity) AS lost
FROM trace
WHERE scope = 'host'
  AND name IN ('pump.arm', 'pump.disarm', 'pump.exit', 'event.queued', 'event.taken',
               'turn', 'turn.returned', 'batch.open', 'batch.close', 'effect.sent',
               'effect.drained', 'spec.tick', 'run.end')
ORDER BY seq;
