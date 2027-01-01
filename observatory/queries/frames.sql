-- Frame pacing by surface and renderer. Durations are milliseconds.
-- Read clocks in draw order. Metal callbacks can finish out of order.
-- A manual step has no display deadline and supplies its own refresh time.
WITH
evidence AS (
    SELECT CASE WHEN m.status = 'complete' THEN 'complete'
                WHEN m.status = 'partial' THEN 'partial: ' || m.omitted_events || ' omitted'
                ELSE 'not known' END AS evidence_status,
           'surface_frames=' || COALESCE(m.status, 'no status row')
           || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END
           || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
                   THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM (SELECT 1) LEFT JOIN measurement_status AS m ON m.family = 'surface_frames'
),
frames AS (
    SELECT surface_id, renderer, skipped, draw_ns, gpu_ns, presented_ns,
           FIRST_VALUE(surface) OVER (PARTITION BY surface_id, renderer ORDER BY tick_id DESC, id DESC) AS label,
           CASE WHEN (target_ns > refresh_ns) = LAG(target_ns > refresh_ns) OVER sequence
                THEN refresh_ns - LAG(refresh_ns) OVER sequence END AS interval_ns,
           CASE WHEN target_ns > refresh_ns THEN presented_ns - target_ns END AS offset_ns
    FROM surface_frames
    WINDOW sequence AS (PARTITION BY surface_id, renderer ORDER BY tick_id, id)
),
totals AS (
    SELECT surface_id, MAX(label) AS surface, renderer, COUNT(*) AS frames, SUM(skipped) AS skipped,
           COUNT(gpu_ns) AS gpu_samples, COUNT(presented_ns) AS presented,
           COUNT(offset_ns) AS deadlines, SUM(offset_ns > 0) AS late
    FROM frames GROUP BY surface_id, renderer
),
samples (surface_id, renderer, metric, ns) AS (
    SELECT surface_id, renderer, 'interval', interval_ns FROM frames WHERE interval_ns > 0
    UNION ALL SELECT surface_id, renderer, 'draw', draw_ns FROM frames
    UNION ALL SELECT surface_id, renderer, 'gpu', gpu_ns FROM frames WHERE gpu_ns IS NOT NULL
    UNION ALL SELECT surface_id, renderer, 'offset', offset_ns FROM frames WHERE offset_ns IS NOT NULL
),
ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY surface_id, renderer, metric ORDER BY ns) AS rn,
           COUNT(*) OVER (PARTITION BY surface_id, renderer, metric) AS n
    FROM samples
),
stats AS (
    SELECT surface_id, renderer, metric, COUNT(*) AS samples,
           ROUND(MAX(CASE WHEN rn = (n * 50 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p50_ms,
           ROUND(MAX(CASE WHEN rn = (n * 95 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p95_ms,
           ROUND(MAX(CASE WHEN rn = (n * 99 + 99) / 100 THEN ns END) / 1000000.0, 3) AS p99_ms,
           ROUND(MAX(ns) / 1000000.0, 3) AS max_ms
    FROM ranked GROUP BY surface_id, renderer, metric
)
SELECT e.*, t.*, s.metric, s.samples, s.p50_ms, s.p95_ms, s.p99_ms, s.max_ms
FROM evidence AS e
LEFT JOIN totals AS t ON e.evidence_status <> 'not known'
LEFT JOIN stats AS s ON s.surface_id = t.surface_id AND s.renderer = t.renderer
ORDER BY t.surface, t.surface_id, t.renderer, s.metric;

-- The 20 most recent presentations with a display deadline. Signed offsets
-- include early presentations. Prefer the turn with the longest overlap
-- between refresh and presentation. A frame need not overlap any turn.
WITH
wanted (family) AS (VALUES ('surface_frames'), ('turns')),
evidence AS (
    SELECT CASE WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
                WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
                ELSE 'complete' END AS evidence_status,
           group_concat(w.family || '=' || COALESCE(m.status, 'no status row'), '; ')
           || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
                   THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w LEFT JOIN measurement_status AS m ON m.family = w.family
),
latest AS (
    SELECT *, presented_ns - target_ns AS offset_ns
    FROM surface_frames WHERE presented_ns IS NOT NULL AND target_ns > refresh_ns
    ORDER BY presented_ns DESC, id DESC LIMIT 20
),
overlaps AS (
    SELECT f.id AS frame_id, t.id AS turn_id, t.node, t.handler, t.kind,
           MIN(t.end_ns, f.presented_ns) - MAX(t.start_ns, f.refresh_ns) AS overlap_ns
    FROM latest AS f
    JOIN turns AS t ON t.start_ns < f.presented_ns AND t.end_ns > f.refresh_ns
    WHERE t.end_ns > t.start_ns AND f.presented_ns > f.refresh_ns
),
ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY frame_id ORDER BY overlap_ns DESC, turn_id) AS rn
    FROM overlaps
)
SELECT e.*, f.id AS frame_id, f.tick_id, f.surface_id, f.surface, f.renderer,
       ROUND(f.target_ns / 1000000.0, 3) AS target_ms,
       ROUND(f.presented_ns / 1000000.0, 3) AS presented_ms,
       ROUND(f.offset_ns / 1000000.0, 3) AS offset_ms,
       ROUND(f.draw_ns / 1000000.0, 3) AS draw_ms,
       ROUND(f.gpu_ns / 1000000.0, 3) AS gpu_ms,
       r.turn_id, r.kind, r.node, r.handler,
       ROUND(r.overlap_ns / 1000000.0, 3) AS overlap_ms
FROM evidence AS e
LEFT JOIN latest AS f ON e.evidence_status <> 'not known'
LEFT JOIN ranked AS r ON r.frame_id = f.id AND r.rn = 1
ORDER BY f.presented_ns DESC, f.id DESC;
