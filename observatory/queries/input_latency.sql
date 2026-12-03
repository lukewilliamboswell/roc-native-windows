-- input_latency.sql: how long after a key press or click did the window
-- show its result?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/input_latency.sql
--
-- Needs --host-observe-detail=standard or full. Each input row follows
-- one input message from the moment the UI thread received it, through
-- the Roc turn it caused and the sync that applied that turn, to the end
-- of the next paint. Times are from receipt. An input that caused no
-- turn, or whose result never painted (a hidden window), has no time for
-- the later stages. Percentiles are nearest rank.

-- 1. Latency by message and stage.
WITH
wanted (family) AS (SELECT 'input'),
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
named AS (
    SELECT
        i.*,
        CASE i.msg
            WHEN 256 THEN 'WM_KEYDOWN'
            WHEN 257 THEN 'WM_KEYUP'
            WHEN 258 THEN 'WM_CHAR'
            WHEN 260 THEN 'WM_SYSKEYDOWN'
            WHEN 261 THEN 'WM_SYSKEYUP'
            WHEN 512 THEN 'WM_MOUSEMOVE'
            WHEN 513 THEN 'WM_LBUTTONDOWN'
            WHEN 514 THEN 'WM_LBUTTONUP'
            WHEN 515 THEN 'WM_LBUTTONDBLCLK'
            WHEN 516 THEN 'WM_RBUTTONDOWN'
            WHEN 517 THEN 'WM_RBUTTONUP'
            WHEN 522 THEN 'WM_MOUSEWHEEL'
            WHEN 526 THEN 'WM_MOUSEHWHEEL'
            ELSE 'msg ' || i.msg
        END AS message
    FROM input AS i
),
stages (message, ord, stage, v) AS (
    SELECT message, 1, 'to turn end', turn_end_ns - received_ns FROM named WHERE turn_end_ns IS NOT NULL
    UNION ALL SELECT message, 2, 'to sync end', sync_end_ns - received_ns FROM named WHERE sync_end_ns IS NOT NULL
    UNION ALL SELECT message, 3, 'to paint', painted_ns - received_ns FROM named WHERE painted_ns IS NOT NULL
),
ranked AS (
    SELECT
        message, ord, stage, v,
        ROW_NUMBER() OVER (PARTITION BY message, stage ORDER BY v) AS rn,
        COUNT(*) OVER (PARTITION BY message, stage) AS n
    FROM stages
),
report AS (
    SELECT
        r.message,
        r.ord,
        r.stage,
        (SELECT COUNT(*) FROM named AS n WHERE n.message = r.message) AS inputs,
        MAX(r.n) AS measured,
        ROUND(MAX(CASE WHEN r.rn = (r.n * 50 + 99) / 100 THEN r.v END) / 1000000.0, 2) AS p50_ms,
        ROUND(MAX(CASE WHEN r.rn = (r.n * 95 + 99) / 100 THEN r.v END) / 1000000.0, 2) AS p95_ms,
        ROUND(MAX(r.v) / 1000000.0, 2) AS max_ms
    FROM ranked AS r
    GROUP BY r.message, r.ord, r.stage
)
SELECT e.evidence_status, e.evidence_reason, r.message, r.stage, r.inputs, r.measured, r.p50_ms, r.p95_ms, r.max_ms
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.message, r.ord;

-- 2. The 20 slowest inputs to paint, with the turn each caused.
WITH
wanted (family) AS (SELECT 'input' UNION ALL SELECT 'turns'),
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
report AS (
    SELECT
        i.id AS input_id,
        i.msg,
        ROUND(i.received_ns / 1000000.0, 2) AS received_ms,
        ROUND((i.turn_end_ns - i.received_ns) / 1000000.0, 2) AS to_turn_end_ms,
        ROUND((i.sync_end_ns - i.received_ns) / 1000000.0, 2) AS to_sync_end_ms,
        ROUND((i.painted_ns - i.received_ns) / 1000000.0, 2) AS to_paint_ms,
        CASE WHEN t.id IS NULL THEN NULL ELSE t.kind || ' ' || t.node || '/' || t.handler END AS turn,
        ROUND((t.end_ns - t.start_ns) / 1000000.0, 2) AS turn_ms,
        i.sync_id
    FROM input AS i
    LEFT JOIN turns AS t ON t.id = i.turn_id
    WHERE i.painted_ns IS NOT NULL
    ORDER BY i.painted_ns - i.received_ns DESC
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.to_paint_ms DESC;
