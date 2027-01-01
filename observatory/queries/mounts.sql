-- mounts.sql: what does it cost Roc to make each view?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/mounts.sql
--
-- Each row is a turn whose window updates made views: the first mount of a
-- page, or a later turn that showed more of it. An update belongs to the
-- last turn of its tick that began before it, if it ended within that turn.
-- The rates divide the turn's allocations by the views it made and the views
-- it removed, because Roc works for both, and by its bytes of commands.
--
-- An update that belongs to no turn is still a row, one for each tick, with
-- no allocations. Its owner says why:
--
--   turn          the turn's own updates
--   no turn       views were made in a tick that ran no turn
--   not divided   the tick ran turns, and an update came outside them, so
--                 nothing says which of them it served
--
-- A rate includes what the turn costs with no views at all, so it is high for
-- a turn with few of them. One capture cannot separate the two. Record the
-- page at two sizes: the extra bytes divided by the extra views are what one
-- more view costs, and the rest is fixed.

WITH
wanted (family) AS (VALUES ('turns'), ('syncs'), ('sync_work')),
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
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(
                CASE WHEN w.family = 'sync_work' AND (SELECT value FROM metadata WHERE key = 'platform') = 'macos'
                     THEN 0 ELSE m.omitted_events END
            ) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN NOT (SELECT measured FROM allocation)
                THEN '; allocation totals were not recorded' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
updates (id, tick_id, start_ns, end_ns, is_mount, made, removed) AS (
    SELECT
        s.id, s.tick_id, s.start_ns, s.end_ns, s.is_mount,
        COALESCE(SUM(CASE w.op WHEN 'view-create' THEN w.count END), 0),
        COALESCE(SUM(CASE w.op WHEN 'view-remove' THEN w.count END), 0)
    FROM syncs AS s
    JOIN sync_work AS w ON w.sync_id = s.id AND w.op IN ('view-create', 'view-remove')
    GROUP BY s.id
),
-- One pass in time order finds the turn before each update, even in a tick of
-- many thousands. An update sorts after a turn that begins with it.
timeline AS (
    SELECT tick_id, start_ns, 0 AS is_update, id, id AS turn_id, end_ns FROM turns
    WHERE tick_id IN (SELECT tick_id FROM updates)
    UNION ALL
    SELECT tick_id, start_ns, 1, id, NULL, end_ns FROM updates
),
grouped AS (
    SELECT *, SUM(is_update = 0) OVER (PARTITION BY tick_id ORDER BY start_ns, is_update, id) AS place FROM timeline
),
before AS (
    SELECT is_update, id,
        MAX(turn_id) OVER (PARTITION BY tick_id, place) AS turn_id,
        MAX(CASE is_update WHEN 0 THEN end_ns END) OVER (PARTITION BY tick_id, place) AS until
    FROM grouped
),
made AS (
    SELECT
        u.tick_id,
        CASE WHEN u.end_ns <= b.until THEN b.turn_id END AS turn_id,
        MAX(u.is_mount) AS is_mount,
        SUM(u.made) AS views_made,
        SUM(u.removed) AS views_removed
    FROM updates AS u
    JOIN before AS b ON b.is_update = 1 AND b.id = u.id
    GROUP BY u.tick_id, CASE WHEN u.end_ns <= b.until THEN b.turn_id END
    HAVING views_made > 0
),
report AS (
    SELECT
        m.tick_id,
        m.turn_id,
        CASE
            WHEN m.turn_id IS NOT NULL THEN 'turn'
            WHEN EXISTS (SELECT 1 FROM turns AS o WHERE o.tick_id = m.tick_id) THEN 'not divided'
            ELSE 'no turn'
        END AS owner,
        t.kind,
        m.is_mount,
        m.views_made,
        m.views_removed,
        t.command_bytes,
        CASE WHEN a.measured THEN t.alloc_calls END AS alloc_calls,
        CASE WHEN a.measured THEN t.alloc_bytes END AS alloc_bytes,
        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_calls / (m.views_made + m.views_removed), 1) END AS allocs_per_view,
        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_bytes / (m.views_made + m.views_removed), 0) END AS bytes_per_view,
        CASE WHEN a.measured THEN ROUND(1.0 * t.alloc_bytes / NULLIF(t.command_bytes, 0), 1) END AS bytes_per_command_byte
    FROM made AS m
    LEFT JOIN turns AS t ON t.id = m.turn_id
    CROSS JOIN allocation AS a
    ORDER BY m.views_made DESC, m.tick_id, m.turn_id
    LIMIT 40
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.views_made DESC, r.tick_id, r.turn_id;
