-- allocations.sql: where does the app allocate, and does its live heap
-- grow?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/allocations.sql
--
-- Sections 1 to 4 use what every capture has: each turn's totals, the
-- alloc_totals of every turn and worker job, and the samples' Roc heap.
-- They count every allocator call. Sections 5 and 6 need
-- --host-observe-detail=full, which records a sample of the calls, one
-- in metadata alloc_sample_rate by address, plus every block of
-- alloc_sample_always_bytes or more. They scale each row by its weight,
-- so their counts and bytes are estimates of the whole.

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

-- 2. Live Roc heap over time, one row per second: the live size at the
--    second's last sample and the peak so far, from the samples, with
--    the calls and bytes allocated and released in that second.
WITH
wanted (family) AS (SELECT 'samples' UNION ALL SELECT 'alloc_totals'),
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
heap AS (
    SELECT second, roc_live_bytes, roc_peak_bytes FROM (
        SELECT
            ts_ns / 1000000000 AS second,
            roc_live_bytes,
            roc_peak_bytes,
            ROW_NUMBER() OVER (PARTITION BY ts_ns / 1000000000 ORDER BY ts_ns DESC, id DESC) AS rn
        FROM samples
    ) WHERE rn = 1
),
calls AS (
    SELECT
        end_ns / 1000000000 AS second,
        SUM(allocs) AS allocs,
        SUM(reallocs) AS reallocs,
        SUM(frees) AS frees,
        SUM(allocated_bytes) AS allocated_bytes,
        SUM(released_bytes) AS released_bytes
    FROM alloc_totals
    GROUP BY 1
),
report AS (
    SELECT
        h.second,
        ROUND(h.roc_live_bytes / 1048576.0, 2) AS live_mib,
        ROUND(h.roc_peak_bytes / 1048576.0, 2) AS peak_mib,
        c.allocs,
        c.reallocs,
        c.frees,
        ROUND(c.allocated_bytes / 1048576.0, 2) AS allocated_mib,
        ROUND(c.released_bytes / 1048576.0, 2) AS released_mib
    FROM heap AS h
    LEFT JOIN calls AS c ON c.second = h.second
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.second;

-- 3. Allocation by owner: each UI handler's turns and each kind of worker
--    job (its effect kind), with the net bytes they left allocated. A
--    worker job is named by the effect whose 'started' row ran under its
--    id; 'outside' is allocation outside any turn or job.
WITH
wanted (family) AS (SELECT 'alloc_totals' UNION ALL SELECT 'turns' UNION ALL SELECT 'effects'),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial', 'not_recorded')) > 0 THEN 'not known'
            WHEN SUM(m.status IN ('partial', 'not_recorded')) > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ') AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
job AS (
    SELECT turn_id AS job_id, MIN(kind) AS effect_kind FROM effects
    WHERE event = 'started' AND turn_id <> 0
    GROUP BY turn_id
),
owned AS (
    SELECT
        CASE
            WHEN a.turn_id = 0 THEN 'outside'
            WHEN t.id IS NOT NULL THEN 'turn ' || t.kind || ' ' || t.node || '/' || t.handler
            WHEN j.job_id IS NOT NULL THEN 'job of effect kind ' || j.effect_kind
            ELSE 'turn or job ' || a.turn_id
        END AS owner,
        a.*
    FROM alloc_totals AS a
    LEFT JOIN turns AS t ON t.id = a.turn_id
    LEFT JOIN job AS j ON j.job_id = a.turn_id
),
report AS (
    SELECT
        owner,
        COUNT(DISTINCT turn_id) AS turns_or_jobs,
        COUNT(DISTINCT thread_id) AS threads,
        SUM(allocs) AS allocs,
        SUM(reallocs) AS reallocs,
        SUM(frees) AS frees,
        ROUND(SUM(allocated_bytes) / 1048576.0, 2) AS allocated_mib,
        ROUND(SUM(released_bytes) / 1048576.0, 2) AS released_mib,
        ROUND(SUM(allocated_bytes - released_bytes) / 1048576.0, 2) AS net_mib
    FROM owned
    GROUP BY owner
    ORDER BY SUM(allocated_bytes) DESC
    LIMIT 30
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.allocated_mib DESC;

-- 4. Allocation sizes: how many allocs and reallocs of each size class,
--    from every call.
WITH
wanted (family) AS (SELECT 'alloc_totals'),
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
totals AS (
    SELECT SUM(class_64) AS c1, SUM(class_1k) AS c2, SUM(class_64k) AS c3,
           SUM(class_1m) AS c4, SUM(class_large) AS c5
    FROM alloc_totals
),
report (class, size, calls) AS (
    SELECT 1, '<= 64 B', c1 FROM totals
    UNION ALL SELECT 2, '<= 1 KiB', c2 FROM totals
    UNION ALL SELECT 3, '<= 64 KiB', c3 FROM totals
    UNION ALL SELECT 4, '<= 1 MiB', c4 FROM totals
    UNION ALL SELECT 5, '> 1 MiB', c5 FROM totals
)
SELECT e.evidence_status, e.evidence_reason, r.size, r.calls
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.class;

-- 5. Allocator calls per handler (full detail, estimated from the
--    sample): reallocs that moved the block copy up to the smaller of
--    the two sizes.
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
        SUM(CASE WHEN a.kind = 'alloc' THEN a.weight ELSE 0 END) AS allocs,
        SUM(CASE WHEN a.kind = 'alloc' THEN a.weight * a.bytes ELSE 0 END) AS alloc_bytes,
        SUM(CASE WHEN a.kind = 'realloc' THEN a.weight ELSE 0 END) AS reallocs,
        SUM(CASE WHEN a.kind = 'realloc' AND a.address <> a.prior_address THEN a.weight ELSE 0 END) AS moved_reallocs,
        SUM(CASE WHEN a.kind = 'realloc' AND a.address <> a.prior_address THEN a.weight * MIN(a.bytes, a.prior_bytes) ELSE 0 END) AS bytes_copied,
        SUM(CASE WHEN a.kind = 'free' THEN a.prior_weight ELSE 0 END) AS frees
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

-- 6. Surviving blocks by owner (full detail, estimated from the sample):
--    blocks allocated during the capture and never freed, by the turn or
--    worker job that allocated them. A sampled block's alloc, reallocs
--    and free are all recorded, so a block with no later end survived;
--    live_mib scales each by its weight. 'orphan' blocks were created
--    again at an address without an end in between, which means lost
--    allocation rows: check gaps.
WITH
wanted (family) AS (SELECT 'allocations' UNION ALL SELECT 'turns' UNION ALL SELECT 'effects'),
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
touches AS (
    -- Births: an alloc, or a realloc's new block.
    SELECT address AS addr, ts_ns, id, 1 AS role, bytes, weight, turn_id
    FROM allocations WHERE kind IN ('alloc', 'realloc') AND weight > 0
    UNION ALL
    -- Ends: a free, or a realloc's old block.
    SELECT address, ts_ns, id, 0, 0, 0, turn_id
    FROM allocations WHERE kind = 'free' AND prior_weight > 0
    UNION ALL
    SELECT prior_address, ts_ns, id, 0, 0, 0, turn_id
    FROM allocations WHERE kind = 'realloc' AND prior_weight > 0
),
ordered AS (
    SELECT *, LEAD(role) OVER (PARTITION BY addr ORDER BY ts_ns, id, role) AS next_role
    FROM touches
),
survivors AS (
    SELECT turn_id, bytes, weight,
           CASE WHEN next_role IS NULL THEN 'live' ELSE 'orphan' END AS state
    FROM ordered
    WHERE role = 1 AND (next_role IS NULL OR next_role = 1)
),
job AS (
    SELECT turn_id AS job_id, MIN(kind) AS effect_kind FROM effects
    WHERE event = 'started' AND turn_id <> 0
    GROUP BY turn_id
),
report AS (
    SELECT
        CASE
            WHEN s.turn_id = 0 THEN 'outside'
            WHEN t.id IS NOT NULL THEN 'turn ' || t.kind || ' ' || t.node || '/' || t.handler
            WHEN j.job_id IS NOT NULL THEN 'job of effect kind ' || j.effect_kind
            ELSE 'turn or job ' || s.turn_id
        END AS owner,
        s.state,
        SUM(s.weight) AS blocks,
        ROUND(SUM(s.weight * s.bytes) / 1048576.0, 2) AS live_mib
    FROM survivors AS s
    LEFT JOIN turns AS t ON t.id = s.turn_id
    LEFT JOIN job AS j ON j.job_id = s.turn_id
    GROUP BY 1, 2
    ORDER BY SUM(s.weight * s.bytes) DESC
    LIMIT 30
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.live_mib DESC;
