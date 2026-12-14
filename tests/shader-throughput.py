"""Check the last steady interval in a Shader Studio observatory capture."""

import argparse
import sqlite3
from pathlib import Path
from statistics import mean, median, quantiles


def measure(path, seconds):
    db = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        status = db.execute("SELECT status FROM measurement_status WHERE family='spans'").fetchone()
        if status != ("complete",):
            raise ValueError(f"Incomplete shader timing capture in {path}: {status}")
        # The probe leaves one animated shader running with no input during
        # sampling. Count worker batches. Nonzero args are asset preparation.
        starts = [
            row[0]
            for row in db.execute(
                """SELECT start_ns FROM spans
                   WHERE span='shader-render' AND arg=0 ORDER BY start_ns"""
            )
        ]
    finally:
        db.close()
    if len(starts) < 2 or starts[-1] - starts[0] < seconds * 1e9:
        raise ValueError(f"Expected at least {seconds}s of shader work in {path}")
    times = [t for t in starts if t >= starts[-1] - seconds * 1e9]
    intervals = [(b - a) / 1e6 for a, b in zip(times, times[1:])]
    if len(intervals) < 2:
        raise ValueError(f"Insufficient shader intervals in {path}")
    print(
        f"{path.name} worker over {seconds:g}s: {1000 / mean(intervals):.2f} batches/s, "
        f"p50 {median(intervals):.3f} ms, "
        f"p95 {quantiles(intervals, n=20, method='inclusive')[18]:.3f} ms"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--seconds", default=4, type=float)
    args = parser.parse_args()
    measure(args.capture, args.seconds)
