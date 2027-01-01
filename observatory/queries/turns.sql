-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- turns.sql: which of the app's handlers cost the most?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/turns.sql
--
-- Groups Roc turns by (kind, node, handler): the node and handler ids the
-- app's view gave the event, 0 for turns that have none (mount, effect
-- answers). Sorted by total time, so the top row is where the app's own
-- time went. answers counts the service answers that shared those turns.
-- p95 is nearest rank. Allocation columns are populated
-- when the recorder measures Roc allocation totals.

WITH
wanted (family) AS (SELECT 'turns'),
allocation AS (
    SELECT EXISTS (
        SELECT 1 FROM measurement_status
        WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
    ) AS measured
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN NOT (SELECT measured FROM allocation)
                THEN '; allocation totals were not recorded' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
ranked AS (
    SELECT
        kind, node, handler,
        end_ns - start_ns AS v,
        command_bytes, payload_bytes, alloc_bytes, alloc_calls, readers_tested, coalesced, answers,
        ROW_NUMBER() OVER (PARTITION BY kind, node, handler ORDER BY end_ns - start_ns) AS rn,
        COUNT(*) OVER (PARTITION BY kind, node, handler) AS n
    FROM turns
),
grouped AS (
    SELECT
        kind, node, handler,
        COUNT(*) AS turns,
        SUM(coalesced) AS coalesced,
        SUM(answers) AS answers,
        SUM(v) AS total,
        MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) AS p95,
        MAX(v) AS max,
        SUM(command_bytes) AS command_bytes,
        SUM(payload_bytes) AS payload_bytes,
        SUM(alloc_bytes) AS alloc_bytes,
        SUM(alloc_calls) AS alloc_calls,
        SUM(readers_tested) AS readers_tested
    FROM ranked
    GROUP BY kind, node, handler
),
everything AS (
    SELECT SUM(total) AS total FROM grouped
),
report AS (
    SELECT
        g.kind,
        g.node,
        g.handler,
        g.turns,
        g.coalesced,
        g.answers,
        ROUND(g.total / 1000000.0, 2) AS total_ms,
        ROUND(100.0 * g.total / NULLIF(everything.total, 0), 2) AS pct_of_turn_time,
        ROUND(g.total / 1000000.0 / g.turns, 2) AS mean_ms,
        ROUND(g.p95 / 1000000.0, 2) AS p95_ms,
        ROUND(g.max / 1000000.0, 2) AS max_ms,
        g.command_bytes,
        g.payload_bytes,
        CASE WHEN allocation.measured THEN g.alloc_bytes END AS alloc_bytes,
        CASE WHEN allocation.measured THEN g.alloc_calls END AS alloc_calls,
        g.readers_tested
    FROM grouped AS g, everything, allocation
    ORDER BY g.total DESC
    LIMIT 40
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC;
