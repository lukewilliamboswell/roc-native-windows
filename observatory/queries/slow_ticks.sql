-- slow_ticks.sql: which UI-thread ticks were slowest, where did their time
-- go, and which Roc turn ran longest in each?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/slow_ticks.sql
--
-- A tick's phase columns are inclusive span times, and spans nest:
-- `apply` usually holds the sync it triggers, `sync` holds layout,
-- arrange and any paint it forces, and `arrange` holds its own layout.
-- This query splits them into exclusive phases:
--
--   turn        Roc turns
--   apply       reading commands, less the sync inside it
--   sync        native sync, less its arrange, layout and paint
--   layout      measuring and placing
--   arrange     moving windows, less the layout inside it
--   paint       WM_PAINT handling
--   host other  the rest of the tick: message dispatch, timers, effects
--
-- A sync outside any apply (a resize, an opportunity flush) makes the
-- split approximate; each phase is clamped at 0. dominant_phase is the
-- largest. The slowest turn is named as kind node/handler, the ids the
-- app's view gave its event handler.

WITH
wanted (family) AS (SELECT 'ticks' UNION ALL SELECT 'turns' UNION ALL SELECT 'syncs'),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
slow AS (
    SELECT * FROM ticks ORDER BY end_ns - start_ns DESC, id LIMIT 20
),
sync_paint AS (
    SELECT tick_id, SUM(paint_ns) AS paint_ns FROM syncs WHERE tick_id IN (SELECT id FROM slow) GROUP BY tick_id
),
split AS (
    SELECT
        t.id,
        t.end_ns - t.start_ns AS dur,
        t.turn_ns AS turn,
        MAX(t.apply_ns - t.sync_ns, 0) AS apply,
        MAX(t.sync_ns - MAX(t.arrange_ns, t.layout_ns) - MIN(COALESCE(p.paint_ns, 0), t.paint_ns), 0) AS sync,
        t.layout_ns AS layout,
        MAX(t.arrange_ns - t.layout_ns, 0) AS arrange,
        t.paint_ns AS paint,
        MAX(t.apply_ns, t.sync_ns) AS apply_and_sync,
        t.paint_ns - MIN(COALESCE(p.paint_ns, 0), t.paint_ns) AS paint_outside_sync
    FROM slow AS t
    LEFT JOIN sync_paint AS p ON p.tick_id = t.id
),
phases (id, phase, ns) AS (
    SELECT id, 'turn', turn FROM split
    UNION ALL SELECT id, 'apply', apply FROM split
    UNION ALL SELECT id, 'sync', sync FROM split
    UNION ALL SELECT id, 'layout', layout FROM split
    UNION ALL SELECT id, 'arrange', arrange FROM split
    UNION ALL SELECT id, 'paint', paint FROM split
    UNION ALL SELECT id, 'host other', MAX(dur - turn - apply_and_sync - paint_outside_sync, 0) FROM split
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
        d.phase AS dominant_phase,
        ROUND(d.ns / 1000000.0, 2) AS dominant_ms,
        ROUND(s.turn / 1000000.0, 2) AS turn_ms,
        ROUND(s.apply / 1000000.0, 2) AS apply_ms,
        ROUND(s.sync / 1000000.0, 2) AS sync_ms,
        ROUND(s.layout / 1000000.0, 2) AS layout_ms,
        ROUND(s.arrange / 1000000.0, 2) AS arrange_ms,
        ROUND(s.paint / 1000000.0, 2) AS paint_ms,
        ROUND((SELECT ns FROM phases AS p WHERE p.id = t.id AND p.phase = 'host other') / 1000000.0, 2) AS host_other_ms,
        t.turns,
        t.command_bytes,
        t.alloc_bytes,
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
