-- resources.sql: do GDI and USER handles or memory keep growing?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/resources.sql
--
-- The sampler thread samples the process every 100 ms at every detail level. A
-- count that climbs while the app repeats the same thing is a leak lead:
-- reproduce it as a round trip in a spec and check the handle counts.

-- 1. Trend: first, last, least and most of each counter, and the change
--    per minute from the first sample to the last.
WITH
wanted (family) AS (SELECT 'samples'),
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
first_sample AS (SELECT * FROM samples ORDER BY ts_ns, id LIMIT 1),
last_sample AS (SELECT * FROM samples ORDER BY ts_ns DESC, id DESC LIMIT 1),
minutes AS (
    SELECT (l.ts_ns - f.ts_ns) / 60000000000.0 AS m FROM first_sample AS f, last_sample AS l
),
counters (ord, counter, first, last, least, most) AS (
    SELECT 1, 'gdi handles', f.gdi_handles, l.gdi_handles, (SELECT MIN(gdi_handles) FROM samples), (SELECT MAX(gdi_handles) FROM samples)
    FROM first_sample AS f, last_sample AS l
    UNION ALL
    SELECT 2, 'user handles', f.user_handles, l.user_handles, (SELECT MIN(user_handles) FROM samples), (SELECT MAX(user_handles) FROM samples)
    FROM first_sample AS f, last_sample AS l
    UNION ALL
    SELECT 3, 'working set MiB', ROUND(f.working_set / 1048576.0, 2), ROUND(l.working_set / 1048576.0, 2),
        (SELECT ROUND(MIN(working_set) / 1048576.0, 2) FROM samples), (SELECT ROUND(MAX(working_set) / 1048576.0, 2) FROM samples)
    FROM first_sample AS f, last_sample AS l
    UNION ALL
    SELECT 4, 'private MiB', ROUND(f.private_bytes / 1048576.0, 2), ROUND(l.private_bytes / 1048576.0, 2),
        (SELECT ROUND(MIN(private_bytes) / 1048576.0, 2) FROM samples), (SELECT ROUND(MAX(private_bytes) / 1048576.0, 2) FROM samples)
    FROM first_sample AS f, last_sample AS l
),
report AS (
    SELECT
        c.ord,
        c.counter,
        c.first,
        c.last,
        c.least,
        c.most,
        ROUND(c.last - c.first, 2) AS change,
        ROUND((c.last - c.first) / NULLIF(minutes.m, 0), 2) AS change_per_minute,
        ROUND(minutes.m * 60, 2) AS over_s
    FROM counters AS c, minutes
)
SELECT e.evidence_status, e.evidence_reason, r.counter, r.first, r.last, r.least, r.most, r.change, r.change_per_minute, r.over_s
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.ord;

-- 2. The counters every 10 seconds, from the last sample in each window.
WITH
wanted (family) AS (SELECT 'samples'),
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
        bucket * 10 AS from_s,
        gdi_handles,
        user_handles,
        ROUND(working_set / 1048576.0, 2) AS working_set_mib,
        ROUND(private_bytes / 1048576.0, 2) AS private_mib
    FROM (
        SELECT
            ts_ns / 10000000000 AS bucket,
            gdi_handles, user_handles, working_set, private_bytes,
            ROW_NUMBER() OVER (PARTITION BY ts_ns / 10000000000 ORDER BY ts_ns DESC, id DESC) AS rn
        FROM samples
    )
    WHERE rn = 1
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.from_s;

-- 3. Where private bytes are, every 10 seconds: the live Roc heap, the
--    recorder's own buffers (and how much of them is waiting to be
--    written), and the rest (the host, native controls, thread stacks).
--    A climb in "other" with a flat Roc heap is host or native memory.
WITH
wanted (family) AS (SELECT 'samples'),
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
        bucket * 10 AS from_s,
        ROUND(private_bytes / 1048576.0, 2) AS private_mib,
        ROUND(roc_live_bytes / 1048576.0, 2) AS roc_heap_mib,
        ROUND(roc_peak_bytes / 1048576.0, 2) AS roc_peak_mib,
        ROUND(recorder_bytes / 1048576.0, 2) AS recorder_mib,
        ROUND(recorder_backlog_bytes / 1048576.0, 2) AS recorder_backlog_mib,
        ROUND(MAX(private_bytes - roc_live_bytes - recorder_bytes, 0) / 1048576.0, 2) AS other_mib,
        threads_live
    FROM (
        SELECT
            ts_ns / 10000000000 AS bucket, *,
            ROW_NUMBER() OVER (PARTITION BY ts_ns / 10000000000 ORDER BY ts_ns DESC, id DESC) AS rn
        FROM samples
    )
    WHERE rn = 1
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.from_s;