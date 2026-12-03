-- allocations.sql: where does the app allocate, and does its live heap
-- grow?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/allocations.sql
--
-- Sections 1 and 2 use the per-turn and per-tick totals every capture
-- has. Sections 3 and 4 need --host-observe-detail=full, which records
-- each Roc allocator call.

-- 1. Allocation per handler, from the turns' totals.
WITH
wanted (family) AS (SELECT 'turns'),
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
        kind,
        node,
        handler,
        COUNT(*) AS turns,
        SUM(alloc_bytes) AS alloc_bytes,
        SUM(alloc_calls) AS alloc_calls,
        ROUND(1.0 * SUM(alloc_bytes) / COUNT(*), 2) AS bytes_per_turn,
        ROUND(1.0 * SUM(alloc_calls) / COUNT(*), 2) AS calls_per_turn,
        MAX(alloc_bytes) AS max_bytes_in_one_turn
    FROM turns
    GROUP BY kind, node, handler
    HAVING SUM(alloc_calls) > 0
    ORDER BY alloc_bytes DESC
    LIMIT 30
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.alloc_bytes DESC;

-- 2. Live Roc heap over time, one row per second: the last live size and
--    the peak seen, with the bytes and calls allocated and freed.
WITH
wanted (family) AS (SELECT 'ticks'),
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
last_in_second AS (
    SELECT second, live_bytes FROM (
        SELECT
            end_ns / 1000000000 AS second,
            live_bytes,
            ROW_NUMBER() OVER (PARTITION BY end_ns / 1000000000 ORDER BY end_ns DESC, id DESC) AS rn
        FROM ticks
    ) WHERE rn = 1
),
report AS (
    SELECT
        t.end_ns / 1000000000 AS second,
        COUNT(*) AS ticks,
        l.live_bytes AS live_bytes,
        MAX(t.peak_live_bytes) AS peak_live_bytes,
        SUM(t.alloc_bytes) AS alloc_bytes,
        SUM(t.alloc_calls) AS alloc_calls,
        SUM(t.free_calls) AS free_calls
    FROM ticks AS t
    JOIN last_in_second AS l ON l.second = t.end_ns / 1000000000
    GROUP BY t.end_ns / 1000000000
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.second;

-- 3. Allocator calls per handler (full detail): reallocs that moved the
--    block copy up to the smaller of the two sizes.
WITH
wanted (family) AS (SELECT 'allocations' UNION ALL SELECT 'turns'),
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
        CASE
            WHEN a.turn_id = 0 THEN 'outside a turn'
            WHEN t.id IS NULL THEN 'turn ' || a.turn_id
            ELSE t.kind || ' ' || t.node || '/' || t.handler
        END AS turn,
        COALESCE(th.name, '#' || a.thread_id) AS thread,
        SUM(a.kind = 'alloc') AS allocs,
        SUM(CASE WHEN a.kind = 'alloc' THEN a.bytes ELSE 0 END) AS alloc_bytes,
        SUM(a.kind = 'realloc') AS reallocs,
        SUM(a.kind = 'realloc' AND a.address <> a.prior_address) AS moved_reallocs,
        SUM(CASE WHEN a.kind = 'realloc' AND a.address <> a.prior_address THEN MIN(a.bytes, a.prior_bytes) ELSE 0 END) AS bytes_copied,
        SUM(a.kind = 'free') AS frees
    FROM allocations AS a
    LEFT JOIN turns AS t ON t.id = a.turn_id
    LEFT JOIN threads AS th ON th.id = a.thread_id
    GROUP BY 1, 2
    ORDER BY alloc_bytes + bytes_copied DESC
    LIMIT 30
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.alloc_bytes + r.bytes_copied DESC;

-- 4. Allocation sizes (full detail): how many calls of each size class.
WITH
wanted (family) AS (SELECT 'allocations'),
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
sized AS (
    SELECT
        kind,
        bytes,
        CASE
            WHEN bytes <= 64 THEN 1
            WHEN bytes <= 1024 THEN 2
            WHEN bytes <= 65536 THEN 3
            WHEN bytes <= 1048576 THEN 4
            ELSE 5
        END AS class
    FROM allocations
    WHERE kind IN ('alloc', 'realloc')
),
report AS (
    SELECT
        class,
        CASE class
            WHEN 1 THEN '<= 64 B'
            WHEN 2 THEN '<= 1 KiB'
            WHEN 3 THEN '<= 64 KiB'
            WHEN 4 THEN '<= 1 MiB'
            ELSE '> 1 MiB'
        END AS size,
        SUM(kind = 'alloc') AS allocs,
        SUM(kind = 'realloc') AS reallocs,
        SUM(bytes) AS bytes
    FROM sized
    GROUP BY class
)
SELECT e.evidence_status, e.evidence_reason, r.size, r.allocs, r.reallocs, r.bytes
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.class;
