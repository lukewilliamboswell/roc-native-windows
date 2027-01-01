-- idle_work.sql: what work happened between updates, which no turn, update or request asked for?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/idle_work.sql
--
-- A row covers a window from the end of one turn or update to the start
-- of the next. A live resize works on every frame, so large counts there
-- are normal. In a window at rest they show a control that never settles.
-- analysis-wake counts how often the worker that measures audio woke. It is
-- zero while playback is paused. text-draw counts the characters given to
-- AppKit to draw long labels, whenever it drew them. It follows what a window
-- shows, and never the length of a text. file-open counts the files opened
-- for a choice or a drop, and pasteboard-read those that a paste or a drop
-- asked the pasteboard for. wake-without-turn counts the times a timer or a
-- callback of the host ran and changed nothing. window-close has a row for
-- each window that closed, at the time of the close. picture-decode counts the
-- pictures of assets that began to be decoded, and
-- mark-draw the marks of drawing surfaces that were drawn on the main thread.
-- Only macOS captures record this table.

-- The 20 largest counts, with the turn that ended each one.
WITH evidence AS (
    SELECT CASE WHEN status = 'complete' THEN 'complete'
                WHEN status = 'partial' THEN 'partial: ' || omitted_events || ' omitted'
                ELSE 'not known' END AS evidence_status,
           CASE WHEN status = 'partial' THEN reason
                WHEN status = 'complete' THEN 'every count is recorded'
                ELSE COALESCE(reason, 'No idle work status in this capture.') END AS evidence_reason
    FROM (SELECT 1) AS session
    LEFT JOIN measurement_status ON family = 'idle_work'
),
report AS (
    SELECT
        i.id,
        i.window_id,
        ROUND(i.end_ns / 1000000.0, 2) AS end_ms,
        i.op,
        i.count,
        (SELECT t.id FROM turns AS t WHERE t.start_ns >= i.end_ns ORDER BY t.start_ns, t.id LIMIT 1) AS next_turn_id
    FROM idle_work AS i
    ORDER BY i.count DESC, i.id
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.count DESC, r.id;
