-- native.sql: which Win32 calls did each sync make, on which windows, and
-- which window messages took the UI thread's time?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/native.sql
--
-- Needs --host-observe-detail=full. native_calls holds every counted
-- native call (work::touch), named by its work::Op, with the window it
-- touched and the sync it ran in (0 outside a sync). messages holds every
-- dispatched window message.

-- 1. Calls by counter.
WITH
wanted (family) AS (SELECT 'native_calls'),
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
        op,
        COUNT(*) AS calls,
        COUNT(DISTINCT hwnd) AS windows,
        COUNT(DISTINCT sync_id) AS syncs,
        SUM(sync_id = 0) AS outside_syncs
    FROM native_calls
    GROUP BY op
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.calls DESC;

-- 2. The 20 syncs with the most native calls, their busiest counter and
--    how many windows they touched.
WITH
wanted (family) AS (SELECT 'native_calls' UNION ALL SELECT 'syncs'),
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
per_op AS (
    SELECT sync_id, op, COUNT(*) AS calls FROM native_calls WHERE sync_id <> 0 GROUP BY sync_id, op
),
top_op AS (
    SELECT sync_id, op, calls FROM (
        SELECT sync_id, op, calls, ROW_NUMBER() OVER (PARTITION BY sync_id ORDER BY calls DESC, op) AS rn FROM per_op
    ) WHERE rn = 1
),
per_sync AS (
    SELECT sync_id, COUNT(*) AS calls, COUNT(DISTINCT hwnd) AS windows
    FROM native_calls
    WHERE sync_id <> 0
    GROUP BY sync_id
    ORDER BY calls DESC
    LIMIT 20
),
report AS (
    SELECT
        p.sync_id,
        p.calls,
        p.windows,
        s.changed,
        ROUND(1.0 * p.calls / NULLIF(s.changed, 0), 2) AS calls_per_changed_node,
        t.op || '=' || t.calls AS top_counter,
        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS sync_ms,
        s.changed_paths
    FROM per_sync AS p
    LEFT JOIN syncs AS s ON s.id = p.sync_id
    LEFT JOIN top_op AS t ON t.sync_id = p.sync_id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.calls DESC;

-- 3. The 20 most-touched windows. hwnd is the window handle, the same
--    value Spy++ shows; the capture has no class names.
WITH
wanted (family) AS (SELECT 'native_calls'),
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
per_op AS (
    SELECT hwnd, op, COUNT(*) AS calls FROM native_calls GROUP BY hwnd, op
),
report AS (
    SELECT
        printf('0x%X', hwnd) AS hwnd,
        SUM(calls) AS calls,
        COUNT(*) AS counters,
        group_concat(op || '=' || calls, ' ') AS by_counter
    FROM (SELECT * FROM per_op ORDER BY hwnd, calls DESC)
    GROUP BY hwnd
    ORDER BY SUM(calls) DESC
    LIMIT 20
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.calls DESC;

-- 4. Window messages by id: how often and how long they took.
WITH
wanted (family) AS (SELECT 'messages'),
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
        printf('0x%04X', msg) AS msg,
        COUNT(*) AS messages,
        COUNT(DISTINCT hwnd) AS windows,
        ROUND(SUM(end_ns - start_ns) / 1000000.0, 2) AS total_ms,
        ROUND(MAX(end_ns - start_ns) / 1000000.0, 2) AS max_ms
    FROM messages
    GROUP BY msg
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total_ms DESC
LIMIT 30;
