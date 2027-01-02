-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- slow_ticks.sql: which UI-thread ticks were slowest, where did their time
-- go, and which Roc turn ran longest in each?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/slow_ticks.sql
--
-- On macOS, apply_ns already excludes sync_ns, and layout is inside sync.
-- Layout and arrangement are included in sync. Paint spans the whole
-- display tick, which may contain turns. The slowest turn names the
-- node and handler IDs the app assigned to the event. A poll's AppKit
-- and system time excludes the union of host tick intervals belonging
-- to that pass's loop. An outer tick is suspended during an inner pass.

WITH
wanted (family) AS (VALUES ('ticks'), ('turns')),
paint_recorded (ok) AS (
    SELECT COALESCE(
        (SELECT status IN ('complete', 'partial') FROM measurement_status WHERE family = 'paint'),
        COALESCE((SELECT value FROM metadata WHERE key = 'platform'), '') <> 'macos'
            AND EXISTS (SELECT 1 FROM measurement_status WHERE family = 'ticks' AND status IN ('complete', 'partial'))
    )
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN NOT (SELECT ok FROM paint_recorded) THEN '; paint timings were not recorded' ELSE '' END
            || CASE WHEN NOT EXISTS (
                SELECT 1 FROM measurement_status
                WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
            ) THEN '; allocation totals were not recorded' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
slow AS (
    SELECT *, MAX(end_ns - start_ns - suspended_ns, 0) AS active_ns
    FROM ticks ORDER BY active_ns DESC, id LIMIT 20
),
host_intervals AS (
    SELECT p.id, t.id AS tick_id, MAX(t.start_ns, p.start_ns) AS start_ns, MIN(t.end_ns, p.end_ns) AS end_ns
    FROM slow AS p
    JOIN ticks AS t ON t.thread_id = p.thread_id AND t.kind <> 'poll'
                   AND t.run_loop_id = p.run_loop_id
                   AND t.start_ns < p.end_ns AND t.end_ns > p.start_ns
    WHERE p.kind = 'poll'
),
host_coverage AS (
    SELECT id, SUM(MAX(end_ns - MAX(start_ns, COALESCE(previous_end, start_ns)), 0)) AS host_ns
    FROM (
        SELECT *, MAX(end_ns) OVER (
            PARTITION BY id ORDER BY start_ns, tick_id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS previous_end
        FROM host_intervals
    )
    GROUP BY id
),
split AS (
    SELECT
        id,
        active_ns AS dur,
        suspended_ns,
        turn_ns AS turn,
        apply_ns AS apply,
        MAX(sync_ns - layout_ns, 0) AS sync,
        layout_ns AS layout,
        CASE WHEN kind <> 'poll' AND suspended_ns = 0 THEN MAX(active_ns - turn_ns - apply_ns - sync_ns, 0) END AS host_other,
        CASE WHEN kind = 'poll' THEN COALESCE(host_ns, 0) END AS host_ticks,
        CASE WHEN kind = 'poll' THEN end_ns - start_ns - COALESCE(host_ns, 0) END AS appkit_system
    FROM slow LEFT JOIN host_coverage USING (id)
),
phases (id, phase, ns) AS (
    SELECT id, 'turn', turn FROM split WHERE suspended_ns = 0
    UNION ALL SELECT id, 'apply', apply FROM split WHERE suspended_ns = 0
    UNION ALL SELECT id, 'sync', sync FROM split WHERE suspended_ns = 0
    UNION ALL SELECT id, 'layout', layout FROM split WHERE suspended_ns = 0
    UNION ALL SELECT id, 'host active', dur FROM split WHERE suspended_ns > 0
    UNION ALL SELECT id, 'host other', host_other FROM split WHERE host_other IS NOT NULL
    UNION ALL SELECT id, 'host ticks', host_ticks FROM split WHERE host_ticks IS NOT NULL
    UNION ALL SELECT id, 'AppKit and system', appkit_system FROM split WHERE appkit_system IS NOT NULL
),
dominant AS (
    SELECT id, phase, ns FROM (
        SELECT id, phase, ns, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC) AS rn FROM phases
    ) WHERE rn = 1
),
slowest_turn AS (
    SELECT tick_id, kind, node, handler, dur FROM (
        SELECT
            tick_id, kind, node, handler, end_ns - start_ns AS dur,
            ROW_NUMBER() OVER (PARTITION BY tick_id ORDER BY end_ns - start_ns DESC, id) AS rn
        FROM turns
        WHERE tick_id IN (SELECT id FROM slow)
    ) WHERE rn = 1
),
report AS (
    SELECT
        t.id AS tick_id,
        t.kind,
        ROUND(t.start_ns / 1000000.0, 2) AS start_ms,
        ROUND(s.dur / 1000000.0, 2) AS duration_ms,
        ROUND(s.suspended_ns / 1000000.0, 2) AS suspended_ms,
        d.phase AS dominant_phase,
        ROUND(d.ns / 1000000.0, 2) AS dominant_ms,
        ROUND(s.turn / 1000000.0, 2) AS turn_ms,
        ROUND(s.apply / 1000000.0, 2) AS apply_ms,
        ROUND(s.sync / 1000000.0, 2) AS sync_ms,
        ROUND(s.layout / 1000000.0, 2) AS layout_ms,
        CASE WHEN EXISTS (
            SELECT 1 FROM measurement_status WHERE family = 'syncs' AND status IN ('complete', 'partial')
        ) THEN ROUND(t.arrange_ns / 1000000.0, 2) END AS arrange_ms,
        CASE WHEN t.paint_ns > 0 AND (SELECT ok FROM paint_recorded) THEN ROUND(t.paint_ns / 1000000.0, 2) END AS paint_ms,
        ROUND(s.host_other / 1000000.0, 2) AS host_other_ms,
        ROUND(s.host_ticks / 1000000.0, 2) AS host_ticks_ms,
        ROUND(s.appkit_system / 1000000.0, 2) AS appkit_system_ms,
        t.turns,
        t.command_bytes,
        CASE WHEN EXISTS (
            SELECT 1 FROM measurement_status
            WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
        ) THEN t.alloc_bytes END AS alloc_bytes,
        CASE WHEN st.tick_id IS NULL THEN NULL ELSE st.kind || ' ' || st.node || '/' || st.handler END AS slowest_turn,
        ROUND(st.dur / 1000000.0, 2) AS slowest_turn_ms
    FROM slow AS t
    JOIN split AS s ON s.id = t.id
    JOIN dominant AS d ON d.id = t.id
    LEFT JOIN slowest_turn AS st ON st.tick_id = t.id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.duration_ms DESC, r.tick_id;
