-- launch.sql: what did the app's start spend its time on, until its first
-- window was drawn?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/launch.sql
--
-- part      a phase of the start, a part of the first turn or the first view
--           of a kind. The phases follow each other without a gap.
-- within    the part that this one belongs to. A first view is made while
--           commands are applied, and its row has its attributes too.
-- start_ms  Zero is when the recording began, so what came before is negative.
--
-- A first view costs more than the next of its kind, because the host then
-- prepares what they all share. The rest of 'applying commands' is what no
-- row below it names.

WITH
wanted (family) AS (VALUES ('spans'), ('turns'), ('syncs')),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
mount AS (
    SELECT * FROM turns WHERE kind = 'mount' ORDER BY start_ns, id LIMIT 1
),
laid_out AS (
    SELECT MIN(s.start_ns) AS start_ns, SUM(s.layout_ns) AS layout, SUM(s.arrange_ns) AS arrange
    FROM syncs AS s JOIN mount AS t ON s.tick_id = t.tick_id AND s.start_ns >= t.start_ns AND s.end_ns <= t.end_ns
),
parts (part, within, start_ns, ns, level) AS (
    SELECT substr(span, 8), NULL, start_ns, end_ns - start_ns, 0 FROM spans WHERE span GLOB 'launch-*'
    UNION ALL SELECT 'engine and Roc', 'mount', start_ns, engine_ns, 1 FROM mount
    UNION ALL SELECT 'applying commands', 'mount', start_ns + engine_ns, apply_ns, 1 FROM mount
    UNION ALL SELECT 'layout', 'mount', start_ns, layout, 1 FROM laid_out WHERE start_ns IS NOT NULL
    UNION ALL SELECT 'arranging views', 'mount', start_ns, arrange, 2 FROM laid_out WHERE start_ns IS NOT NULL
    UNION ALL SELECT 'first ' || substr(span, 7), 'applying commands', start_ns, end_ns - start_ns, 2 FROM spans WHERE span GLOB 'first-*'
)
SELECT e.evidence_status, e.evidence_reason, p.part, p.within,
    ROUND(p.start_ns / 1000000.0, 2) AS start_ms, ROUND(p.ns / 1000000.0, 2) AS ms
FROM evidence AS e
LEFT JOIN parts AS p ON EXISTS (SELECT 1 FROM spans WHERE span GLOB 'launch-*')
ORDER BY p.start_ns, p.level, p.part;
