-- syncs.sql: what native work did each sync do for the change it made?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/syncs.sql
--
-- A sync (App::flush) brings native windows up to date with the turns
-- before it. Its work should scale with `changed`, the nodes it created
-- or changed. Counters are work::Op names, as in (expect-work ...).
-- Findings are the budget sentry's judgements, recorded for every sync.

-- 1. Overview. p50 and p95 are nearest rank.
WITH
wanted (family) AS (SELECT 'syncs' UNION ALL SELECT 'sync_work'),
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
ranked AS (
    SELECT
        end_ns - start_ns AS v,
        ROW_NUMBER() OVER (ORDER BY end_ns - start_ns) AS rn,
        COUNT(*) OVER () AS n
    FROM syncs
),
overview AS (
    SELECT
        (SELECT COUNT(*) FROM syncs) AS syncs,
        (SELECT SUM(full_sync) FROM syncs) AS full_syncs,
        (SELECT SUM(changed) FROM syncs) AS changed,
        (SELECT SUM(structure) FROM syncs) AS structure,
        (SELECT SUM(removed) FROM syncs) AS removed,
        (SELECT SUM(count) FROM sync_work) AS work,
        (SELECT MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN v END) FROM ranked) AS p50,
        (SELECT MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN v END) FROM ranked) AS p95,
        (SELECT MAX(v) FROM ranked) AS max,
        (SELECT SUM(layout_ns) FROM syncs) AS layout,
        (SELECT SUM(arrange_ns) FROM syncs) AS arrange,
        (SELECT SUM(paint_ns) FROM syncs) AS paint
)
SELECT
    e.evidence_status,
    e.evidence_reason,
    o.syncs,
    o.full_syncs,
    o.changed,
    o.structure,
    o.removed,
    o.work,
    ROUND(1.0 * o.work / NULLIF(o.changed, 0), 2) AS work_per_changed_node,
    ROUND(o.p50 / 1000000.0, 2) AS p50_ms,
    ROUND(o.p95 / 1000000.0, 2) AS p95_ms,
    ROUND(o.max / 1000000.0, 2) AS max_ms,
    ROUND(o.layout / 1000000.0, 2) AS layout_ms,
    ROUND(o.arrange / 1000000.0, 2) AS arrange_ms,
    ROUND(o.paint / 1000000.0, 2) AS paint_ms
FROM evidence AS e, overview AS o;

-- 2. Top counters: total, in how many syncs, and per changed node over
--    the syncs that did any of it.
WITH
wanted (family) AS (SELECT 'syncs' UNION ALL SELECT 'sync_work'),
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
        w.op,
        SUM(w.count) AS total,
        COUNT(*) AS syncs,
        MAX(w.count) AS max_in_one_sync,
        ROUND(1.0 * SUM(w.count) / NULLIF(SUM(s.changed), 0), 2) AS per_changed_node
    FROM sync_work AS w
    LEFT JOIN syncs AS s ON s.id = w.sync_id
    GROUP BY w.op
    ORDER BY total DESC
    LIMIT 25
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.total DESC;

-- 3. The 20 slowest syncs, with their biggest counter and what changed.
WITH
wanted (family) AS (SELECT 'syncs' UNION ALL SELECT 'sync_work'),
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
    SELECT * FROM syncs ORDER BY end_ns - start_ns DESC, id LIMIT 20
),
top_op AS (
    SELECT sync_id, op, count FROM (
        SELECT sync_id, op, count, ROW_NUMBER() OVER (PARTITION BY sync_id ORDER BY count DESC, op) AS rn
        FROM sync_work
        WHERE sync_id IN (SELECT id FROM slow)
    ) WHERE rn = 1
),
report AS (
    SELECT
        s.id AS sync_id,
        s.tick_id,
        ROUND(s.start_ns / 1000000.0, 2) AS start_ms,
        ROUND((s.end_ns - s.start_ns) / 1000000.0, 2) AS duration_ms,
        ROUND(s.layout_ns / 1000000.0, 2) AS layout_ms,
        ROUND(s.arrange_ns / 1000000.0, 2) AS arrange_ms,
        ROUND(s.paint_ns / 1000000.0, 2) AS paint_ms,
        s.turns,
        s.command_bytes,
        s.changed,
        s.structure,
        s.removed,
        s.full_sync,
        t.op || '=' || t.count AS top_counter,
        s.changed_paths
    FROM slow AS s
    LEFT JOIN top_op AS t ON t.sync_id = s.id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.duration_ms DESC, r.sync_id;

-- 4. Budget sentry findings, by kind and counter. A finding is a lead:
--    reproduce the sync in a spec or a test_host budget test.
WITH
wanted (family) AS (SELECT 'findings'),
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
        f.kind,
        COALESCE(f.op, '') AS op,
        COUNT(*) AS findings,
        MAX(f.value) AS max_value,
        MAX(f.per_node) AS max_per_node,
        MIN(f.sync_id) AS first_sync,
        MAX(f.sync_id) AS last_sync
    FROM findings AS f
    GROUP BY f.kind, f.op
    ORDER BY findings DESC
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.findings DESC;
