-- Run against a new SQLite file. Fixed project IDs, times and durations
-- make pagination, joins and the aggregate view repeatable.
CREATE TABLE projects (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);
INSERT INTO projects VALUES
    (1, 'Catalog'), (2, 'Checkout'), (3, 'Inventory'), (4, 'Search');

CREATE TABLE events (
    id INTEGER PRIMARY KEY,
    project_id INTEGER NOT NULL REFERENCES projects(id),
    recorded_at TEXT NOT NULL,
    latency_ms REAL NOT NULL,
    error TEXT,
    trace BLOB
);
WITH RECURSIVE counter(n) AS (
    VALUES (1) UNION ALL SELECT n + 1 FROM counter WHERE n < 50000
)
INSERT INTO events
SELECT n, 1 + (n - 1) % 4,
       datetime('2026-01-01', '+' || n || ' seconds'),
       10.5 + (n * 37 % 1300) / 10.0,
       CASE WHEN n % 43 = 0 THEN 'timeout' END,
       CASE WHEN n % 19 = 0 THEN X'1FA0DE' END
FROM counter;
CREATE INDEX events_by_project ON events(project_id, recorded_at);
CREATE VIEW summary AS
    SELECT p.name, count(*) AS requests, round(avg(e.latency_ms), 2) AS mean_ms,
           count(e.error) AS timeouts
    FROM events AS e JOIN projects AS p ON p.id = e.project_id
    GROUP BY p.id;
