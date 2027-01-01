"""Check the example recordings named in one test-native --observe transcript."""

import argparse
import os
import re
import sqlite3
from collections import Counter
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QUERIES = ROOT / "observatory" / "queries"
REQUIRED = ("ticks", "turns", "syncs", "findings", "logs", "sync_work", "alloc_totals")
MACOS_ONLY = ("main_thread", "input_waits", "request_work", "surface_frames", "idle_work")
SIZED_RE = re.compile(r"^(?P<base>.+)@(?P<size>\d+)\.scm$")


def _strip_comments(sql):
    lines = []
    for line in sql.splitlines():
        stripped = line.lstrip()
        if not stripped.startswith("--"):
            lines.append(line)
    return "\n".join(lines).strip()


def split_statements(sql):
    """Split a multi-statement SQL script into executable statements."""
    statements = []
    buf = []
    for line in sql.splitlines(keepends=True):
        buf.append(line)
        chunk = "".join(buf)
        if sqlite3.complete_statement(chunk):
            if _strip_comments(chunk):
                statements.append(chunk)
            buf = []
    tail = "".join(buf)
    if _strip_comments(tail):
        statements.append(tail)
    return statements


def run_sql_script(db, sql, params=None):
    """Execute a multi-statement SQL script and return all SELECT result sets."""
    results = []
    for stmt in split_statements(sql):
        cursor = db.execute(stmt, params or ())
        if cursor.description is not None:
            results.append(cursor.fetchall())
    return results


def load_query(name):
    return (QUERIES / f"{name}.sql").read_text(encoding="utf-8")


def _app_cases(app_dir, label):
    tests = set()
    for folder in ("specs", "dev"):
        for file in (app_dir / "tests" / folder).glob("*.scm"):
            if re.search(r"(?m)^\s*\(test\s", file.read_text(encoding="utf-8-sig")):
                tests.add((label, file.relative_to(app_dir).as_posix()))
    if not tests:
        raise ValueError(f"{label} has no test scenarios")
    return tests


def expected_cases(root):
    cases = set()
    for entry in sorted((root / "examples").glob("*/src/main.roc")):
        app = entry.parents[1]
        cases.update(_app_cases(app, app.name))
    bench_tea = root / "bench" / "tea"
    if (bench_tea / "src" / "main.roc").is_file():
        cases.update(_app_cases(bench_tea, "bench/tea"))
    if not cases:
        raise ValueError("No examples found")
    return cases


def recordings(root, lines):
    # A new directory is created per scenario. Never glob build/specs, where
    # a previous good recording can mask a missing or failed one.
    captures = {}
    passed = None
    examples_root = root / "examples"
    bench_tea_root = root / "bench" / "tea"
    for line in lines:
        line = line.strip()
        if line.startswith("PASS "):
            passed = line[5:].replace("\\", "/")
        elif line.startswith("Artifacts in ") and passed:
            folder = Path(line.removeprefix("Artifacts in ")).resolve()
            key = None
            build_specs_name = None
            if folder.is_relative_to(examples_root):
                parts = folder.relative_to(examples_root).parts
                if len(parts) != 4:
                    raise ValueError(f"Unexpected recording path for {passed}: {folder}")
                app, build, specs, name = parts
                key = (app, passed)
                build_specs_name = (build, specs, name)
            elif folder.is_relative_to(bench_tea_root):
                parts = folder.relative_to(bench_tea_root).parts
                if len(parts) != 3:
                    raise ValueError(f"Unexpected recording path for {passed}: {folder}")
                build, specs, name = parts
                key = ("bench/tea", passed)
                build_specs_name = (build, specs, name)
            if key is not None:
                build, specs, name = build_specs_name
                if (build, specs) != ("build", "specs") or not name.startswith(Path(passed).stem + "-"):
                    raise ValueError(f"Unexpected recording path for {passed}: {folder}")
                if key in captures:
                    raise ValueError(f"Duplicate recording for {key[0]}/{passed}")
                captures[key] = folder / "observatory.db"
            passed = None
    return captures


def inspect(db, *, shared=None):
    """Judge one observatory.db connection via checks.sql, targets.sql, and findings.sql."""
    if shared is None:
        shared = bool(os.environ.get("CI"))

    errors = []
    findings = Counter()

    checks_rows = run_sql_script(db, load_query("checks"))[-1]
    for rule, detail in checks_rows:
        errors.append(f"{rule}: {detail}" if detail else str(rule))

    db.execute("SAVEPOINT check_observatory_inspect;")
    try:
        run_sql_script(db, load_query("targets"))
        findings_rows = run_sql_script(db, load_query("findings"))[-1]
    finally:
        db.execute("ROLLBACK TO check_observatory_inspect;")
        db.execute("RELEASE check_observatory_inspect;")

    if not findings_rows:
        errors.append("findings query returned no rows")
    else:
        evidence_status, evidence_reason = findings_rows[0][0], findings_rows[0][1]
        if evidence_status != "complete" and not checks_rows:
            errors.append(f"incomplete findings evidence: {evidence_status} ({evidence_reason})")

        for row in findings_rows:
            (
                _ev_status,
                _ev_reason,
                verdict,
                finding,
                place,
                _turn_id,
                _sync_id,
                measured,
                value,
                target,
                _times_target,
                mostly,
                _part_ms,
                detail,
            ) = row
            if verdict is None:
                continue
            bucket = mostly if finding == "work" and mostly in ("per-node", "whole-redraw", "paint-in-sync") else finding
            if bucket:
                findings[bucket] += 1

            if verdict == "fails" or (verdict in ("over", "unsure") and not shared):
                if finding == "limit":
                    errors.append(f"limit at {place}, {measured}: {detail}")
                elif finding == "stopped":
                    errors.append(f"stopped during {place} after {value}: {detail}")
                elif finding == "work":
                    errors.append(f"{mostly} finding at {place}: {measured} {value} (allowance {target}, {detail})")
                else:
                    errors.append(f"{finding} at {place}: {measured} {value} of {target}, mostly {mostly} ({detail})")

    ms_row = db.execute("SELECT coalesce(max(end_ns-start_ns),0)/1e6 FROM syncs WHERE is_mount=0").fetchone()
    ms = float(ms_row[0]) if ms_row else 0.0
    return errors, findings, ms


def inspect_growth(db):
    """Judge a 3-size capture set with medium and large attached to db."""
    errors = []
    findings = Counter()
    rows = run_sql_script(db, load_query("growth"))[-1]
    if not rows:
        errors.append("growth query returned no rows")
        return errors, findings

    evidence_status, evidence_reason = rows[0][0], rows[0][1]
    if evidence_status != "complete":
        errors.append(f"incomplete growth evidence: {evidence_status} ({evidence_reason})")

    for row in rows:
        (
            _ev_status,
            ev_reason,
            verdict,
            step,
            line,
            action,
            declared,
            count,
            small,
            medium,
            large,
            growth,
            ceiling,
            lower_to,
        ) = row
        if verdict is None:
            continue
        findings[f"growth:{verdict}"] += 1
        if verdict in ("ok", "accepted", "loose"):
            continue
        if verdict == "no work":
            errors.append(f"growth step {step} (line {line}): {action} did nothing at one of its sizes")
        elif verdict == "unneeded":
            errors.append(f"growth step {step} (line {line}): {count} needs no limit")
        elif verdict == "not comparable":
            errors.append(f"growth step {step} ({action}): recordings are not comparable ({ev_reason})")
        elif verdict == "over":
            errors.append(
                f"growth step {step} (line {line}): {action} exceeded most-for-each {ceiling} "
                f"for {count} ({small}, {medium}, {large})"
            )
        else:
            errors.append(
                f"growth step {step} (line {line}): {action} should be {declared}, "
                f"but {count} went {small}, {medium}, {large} (growth {growth})"
            )
    return errors, findings


def verify_growth(small_path, medium_path, large_path):
    """Open three capture files read-only and judge them via growth.sql."""
    with closing(sqlite3.connect(small_path.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("ATTACH DATABASE ? AS medium", (medium_path.as_uri() + "?mode=ro",))
        db.execute("ATTACH DATABASE ? AS large", (large_path.as_uri() + "?mode=ro",))
        return inspect_growth(db)


def _split_sized_key(key):
    app, spec = key
    match = SIZED_RE.match(spec)
    if not match:
        return None
    return (app, f"{match.group('base')}.scm"), int(match.group("size"))


def verify(root, lines):
    cases = expected_cases(root)
    captures = recordings(root, lines)
    failed = 0
    totals = Counter()
    slowest = []

    sized_groups = {}
    for key in sorted(captures):
        parsed = _split_sized_key(key)
        if parsed is not None:
            base_key, size = parsed
            if base_key in cases:
                sized_groups.setdefault(base_key, []).append((size, key, captures[key]))

    covered_cases = set(sized_groups.keys())
    sized_capture_keys = {
        key for entries in sized_groups.values() for _, key, _ in entries
    }

    for key in sorted((cases - covered_cases) | (captures.keys() - sized_capture_keys)):
        name = "/".join(key)
        path = captures.get(key)
        if key not in cases or path is None:
            print(f"FAIL {name}: unexpected capture" if path else f"FAIL {name}: missing recording")
            failed += 1
            continue
        try:
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
                errors, findings, ms = inspect(db)
        except sqlite3.Error as exc:
            print(f"FAIL {name}: {exc} ({path})")
            failed += 1
            continue
        totals.update(findings)
        slowest.append((ms, name))
        if errors:
            print(f"FAIL {name}: {', '.join(errors)} ({path})")
            failed += 1
        elif findings:
            print(f"{name}: {dict(findings)} ({path.parent.name})")

    for base_key, entries in sorted(sized_groups.items()):
        entries.sort(key=lambda item: item[0])
        for _size, run_key, path in entries:
            name = "/".join(run_key)
            try:
                with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
                    errors, findings, ms = inspect(db)
            except sqlite3.Error as exc:
                print(f"FAIL {name}: {exc} ({path})")
                failed += 1
                continue
            totals.update(findings)
            slowest.append((ms, name))
            if errors:
                print(f"FAIL {name}: {', '.join(errors)} ({path})")
                failed += 1
            elif findings:
                print(f"{name}: {dict(findings)} ({path.parent.name})")

        base_name = "/".join(base_key)
        if len(entries) != 3:
            print(f"FAIL {base_name}: expected 3 sized captures for growth check, got {len(entries)}")
            failed += 1
            continue
        try:
            g_errors, g_findings = verify_growth(entries[0][2], entries[1][2], entries[2][2])
        except sqlite3.Error as exc:
            print(f"FAIL {base_name} (growth): {exc}")
            failed += 1
            continue
        totals.update(g_findings)
        if g_errors:
            print(f"FAIL {base_name} (growth): {', '.join(g_errors)}")
            failed += 1

    print(f"Observatory: {len(captures)}/{len(cases)} scenarios in "
          f"{len({app for app, _ in cases})} examples, {failed} failures. Findings: {dict(totals)}")
    for ms, name in sorted(slowest, reverse=True)[:5]:
        print(f"  {ms:7.2f} ms  longest post-mount sync  {name}")
    return int(bool(failed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    try:
        data = args.log.read_bytes()
        encoding = "utf-16" if data.startswith(b"\xff\xfe") else "utf-8-sig"
        raise SystemExit(verify(ROOT, data.decode(encoding).splitlines()))
    except (OSError, ValueError) as error:
        parser.error(str(error))
