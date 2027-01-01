//! The short report printed to stderr when a capture is saved: where it
//! is, whether it is complete, a timing table, and the few facts most
//! worth chasing, so a recording says something useful before anyone
//! opens the query pack. Every figure is read back from the capture, so it
//! agrees with what the queries report.

use super::sqlite::Db;

/// Summarize a finalized capture.
pub(crate) fn summarize(db: &Db) -> Result<String, String> {
    let q = Query(db);
    let mut out = Report::default();

    out.line("roc-native-windows: observatory capture saved");
    out.field("file", q.meta("path")?);

    let session_ns = q.int(
        "SELECT max(x) FROM (SELECT max(ts_ns) AS x FROM samples \
         UNION ALL SELECT max(end_ns) FROM ticks UNION ALL SELECT max(end_ns) FROM spans)",
    )?;
    out.field(
        "recorded",
        format!(
            "{:.1} s, {} detail, {} rows, {:.1} MiB",
            session_ns as f64 / 1e9,
            q.meta("detail_effective")?,
            thousands(q.int("SELECT rows_written FROM recorder_health WHERE id = 1")?),
            q.int("SELECT output_bytes FROM recorder_health WHERE id = 1")? as f64
                / (1024.0 * 1024.0),
        ),
    );
    out.field("status", status(&q)?);
    if let Some(lost) = summary_losses(&q)? {
        out.field("summary lost", lost);
    }
    if let Some((lost, advice)) = detail_losses(&q)? {
        out.field("detail lost", lost);
        out.field("advice", advice);
    }

    out.blank();
    out.line(format!(
        "  {:<8}{:>8}{:>11}{:>11}{:>11}",
        "", "count", "p50", "p95", "max"
    ));
    for (label, table, filter) in [
        ("tick", "ticks", ""),
        ("turn", "turns", ""),
        ("sync", "syncs", ""),
        ("paint", "spans", "WHERE span = 'paint'"),
    ] {
        let count = q.int(&format!("SELECT count(*) FROM {table} {filter}"))?;
        if count == 0 {
            continue;
        }
        let rank = |p: f64| q.duration_at(table, filter, count, p);
        out.line(format!(
            "  {label:<8}{:>8}{:>11}{:>11}{:>11}",
            thousands(count),
            ms(rank(0.50)?),
            ms(rank(0.95)?),
            ms(rank(1.0)?)
        ));
    }

    out.blank();
    if let Some(row) = q.row(
        "SELECT kind, node, handler, effect_id, end_ns - start_ns FROM turns \
         WHERE kind <> 'mount' ORDER BY end_ns - start_ns DESC LIMIT 1",
        5,
    )? {
        let effect_kind = q.int(&format!(
            "SELECT kind FROM effects WHERE effect_id = {} AND kind <> 0 LIMIT 1",
            num(&row[3])
        ))?;
        out.field(
            "slowest turn",
            format!(
                "{}  {}",
                ms(num(&row[4])),
                describe_turn(
                    &text(&row[0]),
                    num(&row[1]),
                    num(&row[2]),
                    num(&row[3]),
                    effect_kind
                )
            ),
        );
    }
    if let Some(row) = q.row(
        "SELECT end_ns - start_ns, changed + structure + removed FROM syncs \
         ORDER BY end_ns - start_ns DESC LIMIT 1",
        2,
    )? {
        out.field(
            "slowest sync",
            format!(
                "{}  {} nodes changed",
                ms(num(&row[0])),
                thousands(num(&row[1]))
            ),
        );
    }
    let effects = q.rows(
        "SELECT kind, count(DISTINCT effect_id) FROM effects \
         WHERE event = 'requested' GROUP BY kind ORDER BY 2 DESC",
        2,
    )?;
    if !effects.is_empty() {
        let total: i64 = effects.iter().map(|row| num(&row[1])).sum();
        let mut parts: Vec<String> = effects
            .iter()
            .take(3)
            .map(|row| format!("{} {}", num(&row[1]), effect_name(num(&row[0]))))
            .collect();
        let rest: i64 = effects.iter().skip(3).map(|row| num(&row[1])).sum();
        if rest > 0 {
            parts.push(format!("{rest} other"));
        }
        let mut line = format!("{} ({})", thousands(total), parts.join(", "));
        for (event, label) in [("cancelled", "cancelled"), ("timed-out", "timed out")] {
            let n = q.int(&format!(
                "SELECT count(DISTINCT effect_id) FROM effects WHERE event = '{event}'"
            ))?;
            if n > 0 {
                line.push_str(&format!(", {n} {label}"));
            }
        }
        out.field("effects", line);
    }
    if let Some(line) = workers(&q)? {
        out.field("workers", line);
    }
    let findings = q.rows(
        "SELECT kind, coalesce(op, ''), count(*) FROM findings GROUP BY 1, 2 ORDER BY 3 DESC",
        3,
    )?;
    if !findings.is_empty() {
        let total: i64 = findings.iter().map(|row| num(&row[2])).sum();
        let parts: Vec<String> = findings
            .iter()
            .map(|row| match (text(&row[0]).as_str(), text(&row[1])) {
                ("per-node", op) => format!("{} {op} per node", num(&row[2])),
                ("whole-redraw", _) => format!("{} whole redraw", num(&row[2])),
                ("paint-in-sync", _) => format!("{} paint in sync", num(&row[2])),
                (_, _) => format!("{} over a frame", num(&row[2])),
            })
            .collect();
        out.field(
            "sentry",
            format!("{} findings ({})", thousands(total), parts.join(", ")),
        );
    }
    if let Some(row) = q.row(
        "SELECT max(private_bytes), max(gdi_handles), max(user_handles) FROM samples",
        3,
    )? && row[0].is_some()
    {
        // Samples carry the Roc heap whether or not ticks were lost;
        // captures from before they did have it on ticks only.
        let roc = q
            .int(
                "SELECT max(x) FROM (SELECT max(roc_peak_bytes) AS x FROM samples \
                 UNION ALL SELECT max(peak_live_bytes) FROM ticks)",
            )
            .or_else(|_| q.int("SELECT max(peak_live_bytes) FROM ticks"))?;
        let mut line = format!("peak {} private", mib(num(&row[0])));
        if roc > 0 {
            line.push_str(&format!(", {} Roc heap", mib(roc)));
        }
        line.push_str(&format!("; GDI {}, USER {}", num(&row[1]), num(&row[2])));
        out.field("memory", line);
    }
    let logs = q.int("SELECT count(*) FROM logs")?;
    if logs > 0 {
        let noun = if logs == 1 { "line" } else { "lines" };
        out.field(
            "logs",
            format!("{logs} {noun} of dbg, expect or crash output"),
        );
    }

    out.blank();
    out.line("  Query it with observatory/queries; see docs/observatory.adoc.");
    Ok(out.0.join("\n"))
}

/// `complete`, or what makes the capture incomplete.
fn status(q: &Query) -> Result<String, String> {
    let state = q.meta("final_state")?;
    let lost = q.rows(
        "SELECT family, sum(lost) FROM gaps GROUP BY family ORDER BY 2 DESC",
        2,
    )?;
    let total: i64 = lost.iter().map(|row| num(&row[1])).sum();
    if total == 0 {
        return Ok(state.replace('_', " "));
    }
    let families: Vec<String> = lost.iter().map(|row| text(&row[0])).collect();
    Ok(format!(
        "{}, {} {} lost ({})",
        state.replace('_', " "),
        thousands(total),
        if total == 1 { "record" } else { "records" },
        families.join(", ")
    ))
}

/// Losses of summary families, which leave holes in the timing table
/// (detail is shed first by design, so these mean the buffer ran dry).
fn summary_losses(q: &Query) -> Result<Option<String>, String> {
    let lost = q.rows(
        "SELECT g.family, sum(g.lost) FROM gaps g          JOIN measurement_status m ON m.family = g.family          WHERE m.required_detail = 'summary' GROUP BY g.family ORDER BY 2 DESC",
        2,
    )?;
    if lost.is_empty() {
        return Ok(None);
    }
    let families: Vec<String> = lost
        .iter()
        .map(|row| format!("{} {}", text(&row[0]), thousands(num(&row[1]))))
        .collect();
    Ok(Some(format!(
        "{}; the timing table below is incomplete",
        families.join(", ")
    )))
}

/// Detail families that lost most of their records, and what to record
/// instead: a capture whose spans or allocations are mostly missing
/// answers little about them, and its tables read as if the app did
/// less than it did.
fn detail_losses(q: &Query) -> Result<Option<(String, String)>, String> {
    let lost = q.rows(
        "SELECT family, required_detail, rows_recorded, omitted_events FROM measurement_status \
         WHERE required_detail <> 'summary' AND omitted_events > 0 \
         AND omitted_events * 2 >= omitted_events + rows_recorded \
         ORDER BY omitted_events DESC",
        4,
    )?;
    if lost.is_empty() {
        return Ok(None);
    }
    let families: Vec<String> = lost
        .iter()
        .map(|row| {
            let (rows, omitted) = (num(&row[2]), num(&row[3]));
            format!(
                "{} {}% ({} of {})",
                text(&row[0]),
                omitted * 100 / (rows + omitted),
                thousands(omitted),
                thousands(rows + omitted)
            )
        })
        .collect();
    let summary = format!(
        "{}; the writer could not keep up, so these tables are mostly missing",
        families.join(", ")
    );
    let has = |name: &str| lost.iter().any(|row| text(&row[0]) == name);
    let full = lost.iter().any(|row| text(&row[1]) == "full");
    let mut advice = Vec::new();
    if has("allocations") {
        let rate = q.meta("alloc_sample_rate")?.parse::<u64>().unwrap_or(1);
        advice.push(format!(
            "sample fewer allocations with --host-observe-alloc-sample={} (this capture used {rate})",
            (rate * 4).max(64)
        ));
    }
    if full {
        advice.push("record at --host-observe-detail=standard".into());
    } else {
        advice.push("record at --host-observe-detail=summary".into());
        advice.push("give the writer more room with --host-observe-buffer-mib".into());
    }
    let last = advice.pop().unwrap_or_default();
    let advice = if advice.is_empty() {
        last
    } else {
        format!("{}, or {last}", advice.join(", "))
    };
    Ok(Some((summary, upper_first(&advice))))
}

fn upper_first(text: &str) -> String {
    let mut chars = text.chars();
    chars
        .next()
        .map(|first| first.to_uppercase().chain(chars).collect())
        .unwrap_or_default()
}

/// Roc worker jobs: how many waited and why, the longest wait, and the
/// task whose job held the most heap beside what it declared.
fn workers(q: &Query) -> Result<Option<String>, String> {
    let jobs = q.int("SELECT count(*) FROM worker_jobs")?;
    if jobs == 0 {
        return Ok(None);
    }
    let mut parts = vec![format!("{} jobs", thousands(jobs))];
    for (reason, label) in [("memory", "for memory"), ("cpu", "for a thread")] {
        let Some(row) = q.row(
            &format!(
                "SELECT count(*), max(started_ns - queued_ns) FROM worker_jobs \
                 WHERE wait = '{reason}'"
            ),
            2,
        )?
        else {
            continue;
        };
        let deferred = num(&row[0]);
        if deferred > 0 {
            parts.push(format!(
                "{} deferred {label}, longest wait {}",
                thousands(deferred),
                wait(num(&row[1]))
            ));
        }
    }
    if let Some(row) = q.row(
        "SELECT task, peak_bytes, declared_bytes FROM worker_jobs \
         ORDER BY peak_bytes DESC LIMIT 1",
        3,
    )? {
        let mut peak = format!("`{}` peaked {}", text(&row[0]), mib(num(&row[1])));
        let declared = num(&row[2]);
        if declared > 0 {
            peak.push_str(&format!(" (declared {})", mib(declared)));
        }
        parts.push(peak);
    }
    Ok(Some(parts.join("; ")))
}

fn describe_turn(kind: &str, node: i64, handler: i64, effect_id: i64, effect_kind: i64) -> String {
    match kind {
        "effect-answer" => format!(
            "answer to effect {effect_id} ({})",
            effect_name(effect_kind)
        ),
        "event" => format!("event on node {node}, handler {handler}"),
        "handles" | "files" => format!("handles dropped on node {node}, handler {handler}"),
        "opportunity" => "idle opportunity".into(),
        "private" => "host bookkeeping turn".into(),
        other => other.into(),
    }
}

/// The effect kinds the host serves, by the number `Effects::start` sees.
fn effect_name(kind: i64) -> String {
    match kind {
        1 => "HTTP",
        3 => "timer",
        4 => "interval",
        8 => "Roc worker",
        11 | 13 | 14 => "file",
        19 => "clipboard",
        21 => "random",
        22 => "environment",
        23 => "worker capacity",
        40 | 47 => "folder list",
        41 => "image decode",
        42 => "clock",
        43 => "regional",
        44 => "timestamp format",
        45 | 46 => "folder write",
        48 => "file path",
        49 => "bookmark",
        50 => "open bookmark",
        51 => "open folder",
        52 => "open file",
        61 => "machine id",
        64 => "TCP connect",
        65 => "TCP read",
        66 => "TCP write",
        67 => "TCP start TLS",
        68 => "TCP close",
        0 => "unknown kind",
        other => return format!("kind {other}"),
    }
    .into()
}

struct Query<'a>(&'a Db);

impl Query<'_> {
    fn rows(&self, sql: &str, columns: usize) -> Result<Vec<Vec<Option<String>>>, String> {
        self.0.query_rows(sql, columns)
    }

    fn row(&self, sql: &str, columns: usize) -> Result<Option<Vec<Option<String>>>, String> {
        Ok(self.rows(sql, columns)?.into_iter().next())
    }

    fn int(&self, sql: &str) -> Result<i64, String> {
        Ok(self.0.query_i64(sql)?.unwrap_or(0))
    }

    fn meta(&self, key: &str) -> Result<String, String> {
        Ok(self
            .row(
                &format!("SELECT value FROM metadata WHERE key = '{key}'"),
                1,
            )?
            .and_then(|row| row.into_iter().next().flatten())
            .unwrap_or_default())
    }

    /// The nearest-rank `p` duration of `count` rows: the smallest value
    /// with at least that share of the rows at or below it.
    fn duration_at(&self, table: &str, filter: &str, count: i64, p: f64) -> Result<i64, String> {
        let offset = ((p * count as f64).ceil() as i64 - 1).clamp(0, count - 1);
        self.int(&format!(
            "SELECT end_ns - start_ns FROM {table} {filter} \
             ORDER BY end_ns - start_ns LIMIT 1 OFFSET {offset}"
        ))
    }
}

#[derive(Default)]
struct Report(Vec<String>);

impl Report {
    fn line(&mut self, text: impl Into<String>) {
        self.0.push(text.into());
    }

    fn field(&mut self, label: &str, value: impl Into<String>) {
        self.0.push(format!("  {label:<14}{}", value.into()));
    }

    fn blank(&mut self) {
        if self.0.last().is_some_and(|last| !last.is_empty()) {
            self.0.push(String::new());
        }
    }
}

fn text(cell: &Option<String>) -> String {
    cell.clone().unwrap_or_default()
}

fn num(cell: &Option<String>) -> i64 {
    cell.as_deref()
        .and_then(|cell| cell.parse::<f64>().ok())
        .unwrap_or(0.0) as i64
}

fn ms(ns: i64) -> String {
    format!("{:.2} ms", ns as f64 / 1e6)
}

/// A wait: milliseconds under a second, else seconds.
fn wait(ns: i64) -> String {
    if ns < 1_000_000_000 {
        ms(ns)
    } else {
        format!("{:.1} s", ns as f64 / 1e9)
    }
}

fn mib(bytes: i64) -> String {
    format!("{} MiB", thousands(bytes / (1024 * 1024)))
}

/// `12345` as `12,345`.
fn thousands(n: i64) -> String {
    let digits = n.unsigned_abs().to_string();
    let mut out = String::new();
    for (i, digit) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(digit);
    }
    if n < 0 { format!("-{out}") } else { out }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `ROC_HOST_TEST_SUMMARY=<capture.db> cargo test summary_of -- --nocapture`
    /// prints the summary of an existing capture.
    #[test]
    fn summary_of_a_named_capture() {
        let Some(path) = std::env::var_os("ROC_HOST_TEST_SUMMARY") else {
            return;
        };
        let db = Db::open(
            std::path::Path::new(&path),
            super::super::sqlite::OPEN_READONLY,
        )
        .unwrap();
        eprintln!("{}", summarize(&db).unwrap());
    }

    #[test]
    fn summary_family_losses_stand_out() {
        use super::super::sqlite;
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let db = Db::open(
            std::path::Path::new(":memory:"),
            sqlite::OPEN_READWRITE | sqlite::OPEN_CREATE,
        )
        .unwrap();
        db.exec(include_str!("schema.sql")).unwrap();
        db.exec(
            "INSERT INTO threads (id, os_tid, name, first_ns, exited_ns) VALUES (1, 7, 'ui', 0, NULL);
             INSERT INTO measurement_status (family, required_detail, status, reason) VALUES
                 ('ticks', 'summary', 'partial', ''), ('turns', 'summary', 'partial', ''),
                 ('allocations', 'full', 'partial', '');
             INSERT INTO gaps (thread_id, family, lost, first_ns, last_ns) VALUES
                 (1, 'allocations', 5000, 0, 1), (1, 'turns', 23, 0, 1),
                 (1, 'ticks', 400, 0, 1), (1, 'ticks', 47, 2, 3);",
        )
        .unwrap();
        assert_eq!(
            summary_losses(&Query(&db)).unwrap().as_deref(),
            Some("ticks 447, turns 23; the timing table below is incomplete")
        );
        db.exec("DELETE FROM gaps WHERE family <> 'allocations'")
            .unwrap();
        assert_eq!(summary_losses(&Query(&db)).unwrap(), None);
    }

    #[test]
    fn mostly_lost_detail_says_what_to_record_instead() {
        use super::super::sqlite;
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let db = Db::open(
            std::path::Path::new(":memory:"),
            sqlite::OPEN_READWRITE | sqlite::OPEN_CREATE,
        )
        .unwrap();
        db.exec(include_str!("schema.sql")).unwrap();
        db.exec(
            "INSERT INTO metadata VALUES ('alloc_sample_rate', '1');
             INSERT INTO measurement_status (family, required_detail, status, reason, rows_recorded, omitted_events) VALUES
                 ('allocations', 'full', 'partial', '', 5204650, 34799153),
                 ('spans', 'standard', 'partial', '', 900, 100),
                 ('ticks', 'summary', 'complete', '', 626, 0);",
        )
        .unwrap();
        let (lost, advice) = detail_losses(&Query(&db)).unwrap().unwrap();
        assert_eq!(
            lost,
            "allocations 86% (34,799,153 of 40,003,803); \
             the writer could not keep up, so these tables are mostly missing"
        );
        assert_eq!(
            advice,
            "Sample fewer allocations with --host-observe-alloc-sample=64 \
             (this capture used 1), or record at --host-observe-detail=standard"
        );
        db.exec(
            "UPDATE measurement_status SET omitted_events = 0 WHERE family = 'allocations';
             UPDATE measurement_status SET omitted_events = 5000 WHERE family = 'spans';",
        )
        .unwrap();
        let (lost, advice) = detail_losses(&Query(&db)).unwrap().unwrap();
        assert!(lost.starts_with("spans 84% (5,000 of 5,900)"), "{lost}");
        assert_eq!(
            advice,
            "Record at --host-observe-detail=summary, \
             or give the writer more room with --host-observe-buffer-mib"
        );
        db.exec("UPDATE measurement_status SET omitted_events = 10")
            .unwrap();
        assert_eq!(detail_losses(&Query(&db)).unwrap(), None);
    }

    #[test]
    fn worker_waits_and_heap_peaks_are_summarized() {
        use super::super::sqlite;
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let db = Db::open(
            std::path::Path::new(":memory:"),
            sqlite::OPEN_READWRITE | sqlite::OPEN_CREATE,
        )
        .unwrap();
        db.exec(include_str!("schema.sql")).unwrap();
        assert_eq!(workers(&Query(&db)).unwrap(), None);
        db.exec(
            "INSERT INTO threads (id, os_tid, name, first_ns, exited_ns) VALUES (1, 7, 'roc-effect', 0, NULL);
             INSERT INTO worker_jobs (thread_id, effect_id, task, queued_ns, started_ns,
                 ended_ns, wait, declared_bytes, reserved_bytes, peak_bytes,
                 retained_bytes, outcome, run_ns, host_ns, paused_cpu_ns,
                 paused_memory_ns, slices, restarts, clock_deliveries, tail_deliveries,
                 host_stops, max_host_call_ns, max_host_gap_ns, cancel_requested_ns,
                 cancel_done_ns, arena_peak_usable, arena_peak_committed,
                 host_peak_bytes, stack_peak_bytes, released_bytes, released_by) VALUES
                 (1, 1, 'classify', 0, 3100000000, 4000000000, 'memory', 67108864,
                  67108864, 429916160, 0, 'ok', 900000000, 0, 0, 0, 1, 0, 0, 0, 0,
                  0, 0, NULL, NULL, 429916160, 429916160, 0, 0, 429916160, 'owner'),
                 (1, 2, 'classify', 0, 5000000, 9000000, 'cpu', 67108864,
                  67108864, 1048576, 0, 'ok', 4000000, 0, 0, 0, 1, 0, 0, 0, 0,
                  0, 0, NULL, NULL, 1048576, 1048576, 0, 0, 1048576, 'owner'),
                 (1, 3, 'count', 0, 0, 1000, 'none', 0, 16777216, 2048, 0, 'cancelled',
                  1000, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 500, 1000, 2048, 4096, 0, 0,
                  2048, 'owner');",
        )
        .unwrap();
        assert_eq!(
            workers(&Query(&db)).unwrap().as_deref(),
            Some(
                "3 jobs; 1 deferred for memory, longest wait 3.1 s; \
                 1 deferred for a thread, longest wait 5.00 ms; \
                 `classify` peaked 410 MiB (declared 64 MiB)"
            )
        );
    }

    #[test]
    fn numbers_read_well() {
        assert_eq!(thousands(0), "0");
        assert_eq!(thousands(999), "999");
        assert_eq!(thousands(26018), "26,018");
        assert_eq!(thousands(1234567), "1,234,567");
        assert_eq!(ms(67_050_000), "67.05 ms");
        assert_eq!(mib(1_758_000_000), "1,676 MiB");
        assert_eq!(
            describe_turn("effect-answer", 0, 0, 10, 8),
            "answer to effect 10 (Roc worker)"
        );
        assert_eq!(effect_name(99), "kind 99");
    }
}
