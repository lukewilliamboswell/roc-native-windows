"""Check the example recordings named in one test-native --observe transcript."""

import argparse
import re
import sqlite3
from collections import Counter
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REQUIRED = {"ticks", "turns", "syncs", "findings", "logs", "spec_steps", "worker_jobs"}


def expected_cases(root):
    cases = set()
    for entry in sorted((root / "examples").glob("*/src/main.roc")):
        app = entry.parents[1]
        tests = set()
        for folder in ("specs", "dev"):
            for file in (app / "tests" / folder).glob("*.scm"):
                if re.search(r"(?m)^\s*\(test\s", file.read_text(encoding="utf-8-sig")):
                    tests.add((app.name, file.relative_to(app).as_posix()))
        if not tests:
            raise ValueError(f"{app.name} has no test scenarios")
        cases.update(tests)
    if not cases:
        raise ValueError("No examples found")
    return cases


def recordings(root, lines):
    # A new directory is created per scenario. Never glob build/specs, where
    # a previous good recording can mask a missing or failed one.
    captures = {}
    passed = None
    for line in lines:
        line = line.strip()
        if line.startswith("PASS "):
            passed = line[5:].replace("\\", "/")
        elif line.startswith("Artifacts in ") and passed:
            folder = Path(line.removeprefix("Artifacts in ")).resolve()
            if folder.is_relative_to(root / "examples"):
                app, build, specs, name = folder.relative_to(root / "examples").parts
                key = (app, passed)
                if (build, specs) != ("build", "specs") or not name.startswith(Path(passed).stem + "-"):
                    raise ValueError(f"Unexpected recording path for {passed}: {folder}")
                if key in captures:
                    raise ValueError(f"Duplicate recording for {app}/{passed}")
                captures[key] = folder / "observatory.db"
            passed = None
    return captures


def inspect(db):
    def scalar(query):
        return db.execute(query).fetchone()[0]

    errors = []
    if scalar("PRAGMA quick_check") != "ok" or db.execute("PRAGMA foreign_key_check").fetchone():
        errors.append("database integrity failure")
    meta = dict(db.execute("SELECT key, value FROM metadata"))
    if meta.get("final_state") != "complete" or meta.get("clean_shutdown") != "1":
        errors.append("incomplete session or unclean shutdown")
    if db.execute("SELECT writer_failed, output_limited, omitted_events FROM recorder_health").fetchall() != [(0, 0, 0)]:
        errors.append("missing or unhealthy recorder")
    if scalar("SELECT count(*) FROM gaps"):
        errors.append("lost records")
    status = dict(db.execute("SELECT family, status FROM measurement_status"))
    incomplete = {family for family in REQUIRED if status.get(family) != "complete"}
    incomplete.update(family for family, state in status.items() if state in ("partial", "unfinalized"))
    if incomplete:
        errors.append("incomplete families: " + ", ".join(sorted(incomplete)))
    checks = {
        "missing UI ticks": "NOT EXISTS (SELECT 1 FROM ticks)",
        "missing mount turn": "NOT EXISTS (SELECT 1 FROM turns WHERE kind='mount')",
        "missing mount sync": "NOT EXISTS (SELECT 1 FROM syncs WHERE is_mount=1)",
        "Roc crash or failed expect": "EXISTS (SELECT 1 FROM logs WHERE level IN ('crash','expect'))",
        "failed work assertion": "EXISTS (SELECT 1 FROM spec_steps WHERE passed<>1)",
        "lost worker": "EXISTS (SELECT 1 FROM worker_jobs WHERE outcome IN ('lost-crash','lost-memory'))",
    }
    errors.extend(label for label, query in checks.items() if scalar("SELECT " + query))
    findings = Counter(dict(db.execute("SELECT kind, count(*) FROM findings GROUP BY kind")))
    for kind in ("whole-redraw", "paint-in-sync", "per-node"):
        if findings[kind]:
            errors.append(f"{findings[kind]} {kind} findings")
    # Exclude the initial mount. Timings are diagnostic on shared CI runners.
    ms = scalar("SELECT coalesce(max(end_ns-start_ns),0)/1e6 FROM syncs WHERE is_mount=0")
    return errors, findings, ms


def verify(root, lines):
    cases = expected_cases(root)
    captures = recordings(root, lines)
    failed = 0
    totals = Counter()
    slowest = []
    for key in sorted(cases | captures.keys()):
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
