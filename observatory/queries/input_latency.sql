-- Input delivered to the host, with time to each recorded milestone.
-- The queue uses the event's uptime timestamp at millisecond precision.
-- Turn, sync and pass times start at the host's receipt of the event.

WITH
event_type (msg, name) AS (
    VALUES (1, 'leftMouseDown'), (2, 'leftMouseUp'), (3, 'rightMouseDown'), (4, 'rightMouseUp'),
           (5, 'mouseMoved'), (6, 'leftMouseDragged'), (7, 'rightMouseDragged'),
           (8, 'mouseEntered'), (9, 'mouseExited'), (10, 'keyDown'), (11, 'keyUp'),
           (12, 'flagsChanged'), (22, 'scrollWheel'), (25, 'otherMouseDown'),
           (26, 'otherMouseUp'), (27, 'otherMouseDragged'),
           (256, 'WM_KEYDOWN'), (257, 'WM_KEYUP'), (258, 'WM_CHAR'),
           (260, 'WM_SYSKEYDOWN'), (261, 'WM_SYSKEYUP'),
           (512, 'WM_MOUSEMOVE'), (513, 'WM_LBUTTONDOWN'), (514, 'WM_LBUTTONUP'),
           (515, 'WM_LBUTTONDBLCLK'), (516, 'WM_RBUTTONDOWN'), (517, 'WM_RBUTTONUP'),
           (522, 'WM_MOUSEWHEEL'), (526, 'WM_MOUSEHWHEEL')
),
evidence AS (
    SELECT
        COALESCE(m.status, 'not known') AS evidence_status,
        COALESCE(NULLIF(m.reason, ''), 'No input measurement status.')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
                THEN ' Lossless recording includes producer waits.' ELSE '' END AS evidence_reason
    FROM (SELECT 1)
    LEFT JOIN measurement_status AS m ON m.family = 'input'
)
SELECT e.evidence_status, e.evidence_reason,
       i.id, i.window_id, COALESCE(t.name, CAST(i.msg AS TEXT)) AS event_type,
       ROUND(i.received_ns / 1000000.0, 2) AS received_ms,
       ROUND(((SELECT CAST(value AS INTEGER) FROM metadata WHERE key = 'clock_origin_ns')
              + i.received_ns - i.os_time_ms * 1000000) / 1000000.0, 2) AS queue_ms,
       i.turn_id, ROUND((i.turn_end_ns - i.received_ns) / 1000000.0, 2) AS turn_ms,
       i.sync_id, ROUND((i.sync_end_ns - i.received_ns) / 1000000.0, 2) AS sync_ms,
       ROUND((i.painted_ns - i.received_ns) / 1000000.0, 2) AS painted_ms
FROM evidence AS e
LEFT JOIN input AS i ON 1
LEFT JOIN event_type AS t ON t.msg = i.msg
ORDER BY i.received_ns, i.id;
