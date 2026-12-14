"""Measure Harbourline investment layouts with the Windows observatory.

Run python examples/business-dashboard/tests/probe.py with a staged native host.
The first click builds one plan. Five warmup clicks precede the timed batches.
The CSV includes the initial event in nanoseconds, then amortized Roc turn
time and allocation per plan. It includes event and checksum costs and omits
painting. The control takes the same path without preparing a plan.
"""
import argparse
import csv
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import tempfile

TESTS = Path(__file__).resolve().parent
APP = TESTS.parent
ROOT = APP.parents[1]
BATCH = int(re.search(r"batch = (\d+)", (APP / "src/probe.roc").read_text(encoding="utf-8"))[1])
WARMUPS = 5


def prepare(app, samples):
    (app / "src").mkdir()
    (app / "tests/specs").mkdir(parents=True)
    shutil.copytree(APP / "logic", app / "logic")
    shutil.copy2(APP / "windows.json", app / "windows.json")
    shutil.copy2(APP / "src/Analytics.roc", app / "src/Analytics.roc")
    shutil.copy2(APP / "src/probe.roc", app / "src/main.roc")

    source = (app / "src/Analytics.roc").read_text(encoding="utf-8")
    # Read only the public menu definitions. Button handlers use the real Analytics module.
    reports = re.findall(r'key: "([^"]+)", label:', source.split("first_report :", 1)[0])
    if not reports or len(set(reports)) != len(reports) or "forecast" not in reports:
        raise ValueError("Expected unique report keys including forecast in Analytics.reports")
    steps = ['(test "layout" (setup (window-size 1000 720)) (steps']
    labels = []
    for name in ["control", *reports, "forecast-svg"]:
        for _ in range(1 + WARMUPS + samples):
            labels.append(name)
            steps.append(f'  (click (button "{name}"))')
            steps.append("  (expect-work (roc-turn >= 1))")
    (app / "tests/specs/layout.scm").write_text("\n".join(steps) + "))\n", encoding="utf-8")
    return labels


def run(app, target, profile):
    command = [
        "roc", "../../cli/windows.roc", "--", "test", "--stage-native", "--skip-expects",
        "--target", target, "--profile", profile,
    ]
    subprocess.run(command, cwd=app, check=True)
    out = app / "build/spec-executables" / target
    plan, = (out / "plans").glob("*.plan")
    exe, = out.glob("*.exe")
    capture = app / "observatory.db"
    env = dict(os.environ, ROC_WINDOWS_SPEC=str(plan), ROC_WINDOWS_SPEC_OUT=str(app),
               ROC_WINDOWS_SPEC_FILE="layout.scm", ROC_WINDOWS_SPEC_RECORD="",
               ROC_WINDOWS_SPEC_VERIFY="", ROC_HOST_OBSERVE=str(capture),
               ROC_HOST_OBSERVE_DETAIL="summary")
    subprocess.run([str(exe)], cwd=app, env=env, check=True, timeout=180)
    return capture


def read_results(capture):
    with sqlite3.connect(capture) as db:
        return db.execute("""
            SELECT p.total_ns, COALESCE((SELECT SUM(t.alloc_bytes) FROM turns t
                WHERE t.start_ns >= s.start_ns AND t.end_ns <= s.end_ns),0)
            FROM spec_steps AS s JOIN spec_step_spans AS p ON p.step_id = s.id
            WHERE p.span = 'turn' ORDER BY s.id
        """).fetchall()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=61)
    parser.add_argument("--target", choices=["x64mingw", "arm64mingw"], default="x64mingw")
    parser.add_argument("--profile", choices=["dev", "size", "speed"], default="speed")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    (ROOT / "build").mkdir(exist_ok=True)
    app = Path(tempfile.mkdtemp(prefix="harbourline-probe-", dir=ROOT / "build"))
    print(f"Staging {app}", flush=True)
    labels = prepare(app, args.samples)
    capture = run(app, args.target, args.profile)
    rows = read_results(capture)
    if len(rows) != len(labels):
        raise ValueError(f"Expected {len(labels)} measurements but found {len(rows)}")
    results = {}
    for name, row in zip(labels, rows):
        results.setdefault(name, []).append(row)
    path = app / "measurements.csv"
    with path.open("w", newline="", encoding="utf-8") as out:
        writer = csv.writer(out)
        writer.writerow(["report", "first_ns", "median_ns", "p95_ns", "median_allocated_bytes"])
        for name, series in results.items():
            timed = series[1 + WARMUPS:]
            times = sorted(elapsed // BATCH for elapsed, _ in timed)
            memory = sorted(size // BATCH for _, size in timed)
            median = (len(times) - 1) // 2
            writer.writerow([name, series[0][0], times[median], times[-1 - len(times) // 20], memory[median]])
    print(path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    main()
