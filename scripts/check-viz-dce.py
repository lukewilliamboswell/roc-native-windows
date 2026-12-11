#!/usr/bin/env python3
"""Measure unreachable and reachable visualization costs on staged Windows targets."""

import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
COUNTER = ROOT / "examples/counter"
TARGETS = {"x64mingw": 0x8664, "arm64mingw": 0xAA64}
PROFILES = ("size", "speed")
MARKERS = {
    # Implementation strings from both compiler targets. ARM64 can split
    # short UI keys into immediates, so use a shared prefix of the bar axis.
    "bar": b"axis-bot",
    "tree": b"Hierarchy in outline order",
    "graph": b"A card blocks the route.",
    "svg": b'<svg xmlns="http://www.w3.org/2000/svg" width="',
    "xlsx": b"spreadsheetml/2006/main",
    "docx": b"wordprocessingml/2006/main",
    "pdf": b"ROC-PDF-PDFA4-6-2-10-8-ACTUAL-TEXT",
}
EXPECTED = {
    "base": set(),
    "unused": set(),
    "bar": {"bar"},
    "tree": {"tree"},
    "report": {"graph", "svg", "xlsx", "docx", "pdf"},
}
RUNS = ((1, ("base", "unused")), (2, tuple(EXPECTED)))
IMPORTS = """import pf.Engine exposing [Elem, Signal]
import pf.Ui
import pf.Charts
import pf.Diagrams
import pf.Evidence
import pf.Reports
import pf.Viz

"""
MODULE = """Probe := [].{
    label : I64 -> Str
    label = |n| "Count: ${n.to_str()}"
"""
HELPERS = """
    bar : Signal(ctx, I64) -> Elem(ctx)
    bar = |count| Charts.bar_chart({
        categories: Engine.const(["Plan", "Actual"]),
        series: count.map(|n| [Charts.BarSeries.{ key: "s", label: "Units", values: [12, n.to_f64()] }]),
        description: Described({ label: Engine.const("Production") }),
    })

    tree : Signal(ctx, I64) -> Elem(ctx)
    tree = |count| Viz.view({
        plan: count.map(|n| Diagrams.tree({
            title: "Units",
            root: "all",
            nodes: [
                { key: "all", label: "Total" },
                { key: "s", label: "Actual", parent: Parent("all"), detail: n.to_str() },
            ],
        }) ?? crash "Invalid hierarchy"),
    })

    report : Signal(ctx, I64) -> Elem(ctx)
    report = |count| Ui.text(count.map(|n| {
        graph = Diagrams.directed({
            title: "Production",
            nodes: [{ key: "a", label: "Plant" }, { key: "b", label: n.to_str() }],
            edges: [{ key: "ab", source: "a", target: "b" }],
        }) ?? crash "Invalid route"
        origin = Evidence.Measure.{ key: "units", label: "Actual", period: "Q1", unit: "units", origin: Recorded({ unscaled: n.to_i128(), scale: 0 }) }
        observations = Evidence.evaluate([origin]) ?? crash "Invalid measure"
        item = observations.first() ?? crash "No result"
        snapshot = Reports.freeze({
            title: "Units",
            revision: 1,
            columns: [{ key: "s", label: "Output", unit: "units" }],
            rows: [{ key: "b", label: "Delivered", values: [Number(item.amount)] }],
            sources: [{ row: "b", column: "s", observation: item }],
        }) ?? crash "Invalid report"
        workbook = Reports.chart_workbook(snapshot, Columns) ?? []
        document = Reports.document(snapshot) ?? []
        pdf = Reports.pdf(snapshot) ?? []
        Str.concat(Viz.svg(graph), (workbook.len() + document.len() + pdf.len()).to_str())
    }))
"""


def fixture(path, variant):
    """Change the local module and a single call site in the same Counter app."""
    src = path / "src"
    src.mkdir(exist_ok=True)
    text = (COUNTER / "src/main.roc").read_text(encoding="utf-8")
    original = 'Ui.text_with(value.map(|n| "Count: ${n.to_str()}"), design.readout),'
    if text.count(original) != 1:
        raise ValueError("Counter readout changed. Update the visualization fixture.")
    body = "Ui.text_with(value.map(Probe.label), design.readout),"
    if variant not in ("base", "unused"):
        body += f"\nProbe.{variant}(value),"
    main = text.replace("import pf.Ui", "import pf.Ui\nimport Probe").replace(original, body)
    helper = MODULE if variant == "base" else IMPORTS + MODULE + HELPERS
    (src / "main.roc").write_text(main, encoding="utf-8")
    (src / "Probe.roc").write_text(helper + "}\n", encoding="utf-8")


def prepare(target, profile):
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix=f"dce-{target}-{profile}-", dir=build))
    for name in ("windows.json", "assets.json"):
        shutil.copy2(COUNTER / name, path / name)
    shutil.copytree(COUNTER / "assets", path / "assets")
    print(f"Staging {path}", flush=True)
    return path


def compile_app(path, target, profile, variant, run):
    fixture(path, variant)
    output = path / "build" / target
    command = ["roc", "../../cli/windows.roc", "--", "build", "--target", target, "--profile", profile]
    label = f"{target} {profile} {variant} {run}"
    start = time.monotonic()
    result = subprocess.run(command, cwd=path, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    elapsed = round(time.monotonic() - start, 2)
    (path / f"{variant}-{run}.log").write_bytes(result.stdout)
    if result.returncode:
        raise RuntimeError(f"{label}\n" + result.stdout.decode(errors="replace")[-2200:])
    exe, = output.glob("*.exe")
    # Keep each result and force the next build to produce a fresh executable.
    archived = path / f"{variant}-{run}.exe"
    exe.replace(archived)
    print(f"{label} {archived.stat().st_size:,} bytes {elapsed}s", flush=True)
    installed = {
        f.relative_to(output).as_posix(): hashlib.sha256(f.read_bytes()).hexdigest()
        for f in output.rglob("*") if f.is_file()
    }
    return {"seconds": elapsed, "assets": installed}


def inspect_image(path, target):
    """Read PE32+ sections and static imports without relying on a Windows SDK."""
    data = path.read_bytes()

    def unpack(fmt, pos):
        return struct.unpack_from("<" + fmt, data, pos)

    pe, = unpack("I", 0x3C)
    signature, machine, count = unpack("4sHH", pe)
    optional = pe + 24
    size, = unpack("H", pe + 20)
    magic, = unpack("H", optional)
    if signature != b"PE\0\0" or machine != TARGETS[target] or magic != 0x20B:
        raise ValueError(f"{path} is not a {target} PE32+ image")
    sections = {}
    addresses = []
    for i in range(count):
        name, virtual, address, raw, offset = unpack("8sIIII", optional + size + i * 40)
        if offset + raw > len(data):
            raise ValueError(f"Truncated PE section in {path}")
        name = name.rstrip(b"\0").decode("ascii")
        sections[name] = {
            "virtual_bytes": virtual,
            "file_bytes": raw,
            "sha256": hashlib.sha256(data[offset:offset + raw]).hexdigest(),
        }
        addresses.append((address, raw, offset))

    def file_offset(rva):
        for address, raw, offset in addresses:
            if address <= rva < address + raw:
                return offset + rva - address
        raise ValueError(f"Unknown address {rva:#x} in {path}")

    def symbol(rva):
        start = file_offset(rva)
        return data[start:data.index(b"\0", start)].decode("ascii")

    imports = set()
    table, length = unpack("II", optional + 120)
    for descriptor in range(table, table + length, 20):
        lookup, _, _, name, iat = unpack("IIIII", file_offset(descriptor))
        if not name:
            break
        dll = symbol(name).lower()
        cursor = file_offset(lookup or iat)
        while True:
            entry, = unpack("Q", cursor)
            if not entry:
                break
            func = f"#{entry & 0xffff}" if entry >> 63 else symbol(entry + 2)
            imports.add(f"{dll}!{func}")
            cursor += 8

    return {
        "exe_bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "sections": sections,
        "imports": sorted(imports),
        "markers": sorted(key for key, value in MARKERS.items() if value in data),
    }


def inspect_run(path, target, profile, builds):
    errors = []
    results = {}
    for run, variants in RUNS:
        for variant in variants:
            stem = f"{variant}-{run}"
            result = inspect_image(path / f"{stem}.exe", target)
            result.update(builds[stem])
            results[stem] = result
            base = results[f"base-{run}"]
            result["delta_bytes"] = result["exe_bytes"] - base["exe_bytes"]
            result["new_imports"] = sorted(set(result["imports"]) - set(base["imports"]))
            result["removed_imports"] = sorted(set(base["imports"]) - set(result["imports"]))
            if result["new_imports"] or result["removed_imports"]:
                errors.append(f"{stem} changed static imports")
            if result["assets"] != base["assets"]:
                errors.append(f"{stem} changed installed assets")
            if result["sections"][".rsrc"]["virtual_bytes"] != base["sections"][".rsrc"]["virtual_bytes"]:
                errors.append(f"{stem} changed resource size")
            expected = EXPECTED[variant]
            if set(result["markers"]) != expected:
                errors.append(f"{stem} markers {result['markers']}, expected {sorted(expected)}")
            if variant == "unused":
                if result["delta_bytes"]:
                    errors.append(f"{stem} changed image size by {result['delta_bytes']} bytes")
                if result["sections"][".text"] != base["sections"][".text"]:
                    errors.append(f"{stem} changed .text")
            if variant in ("base", "unused") and run == 2:
                first = results[f"{variant}-1"]
                if result["exe_bytes"] != first["exe_bytes"] or result["sections"][".text"] != first["sections"][".text"]:
                    errors.append(f"{stem} failed to reproduce the first build")
            if expected and result["sections"][".text"] == base["sections"][".text"]:
                errors.append(f"{stem} positive control had no code effect")

    return {
        "target": target,
        "profile": profile,
        "host_sha256": hashlib.sha256((ROOT / "platform/targets" / target / "libhost.a").read_bytes()).hexdigest(),
        "asset_bytes": sum(f.stat().st_size for f in (path / "build" / target).rglob("*") if f.is_file()),
        "directory": path.name,
        "errors": errors,
        "builds": results,
    }


def compiler_times(path, target, profile):
    """Compare direct compiler runs separately from CLI packaging and resource injection."""
    timings = {}
    flags = [f"--opt={profile}"]
    if profile == "speed":
        flags.append("--specialize=no")
    for variant in ("base", "unused"):
        fixture(path, variant)
        for state, cache in (("cold", ["--no-cache"]), ("warm", [])):
            label = f"{variant}-{state}"
            command = [
                "roc", "build", "src/main.roc", f"--target={target}", *flags, *cache,
                f"--output={label}.exe",
            ]
            start = time.monotonic()
            result = subprocess.run(command, cwd=path, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            timings[label] = round(time.monotonic() - start, 2)
            (path / f"{label}.log").write_bytes(result.stdout)
            if result.returncode:
                raise RuntimeError(f"{label}\n" + result.stdout.decode(errors="replace")[-2200:])
            print(f"{target} {profile} {label} {timings[label]}s", flush=True)
    return timings


def measure(config):
    target, profile, timings = config
    path = prepare(target, profile)
    builds = {}
    for run, variants in RUNS:
        for variant in variants:
            builds[f"{variant}-{run}"] = compile_app(path, target, profile, variant, run)
    result = inspect_run(path, target, profile, builds)
    if timings:
        result["compiler_seconds"] = compiler_times(path, target, profile)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=TARGETS, action="append", help="Repeatable. Defaults to both targets.")
    parser.add_argument("--profile", choices=PROFILES, action="append", help="Repeatable. Defaults to size and speed.")
    parser.add_argument("--jobs", type=int, default=1, help="Independent target/profile builds in parallel.")
    parser.add_argument("--output", type=Path, default=ROOT / "build/viz-dce.json")
    parser.add_argument("--timings", action="store_true", help="Also time compiler runs with and without cache.")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    configs = [(t, p, args.timings) for t in args.target or TARGETS for p in args.profile or PROFILES]
    roc_version = subprocess.check_output(["roc", "version"], text=True).strip()
    for target, _, _ in configs:
        if not (ROOT / "platform/targets" / target / "libhost.a").is_file():
            parser.error(f"Stage the {target} host before running this audit.")
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        lanes = list(pool.map(measure, configs))
    report = {"roc": roc_version, "markers": {k: v.decode() for k, v in MARKERS.items()}, "results": lanes}
    args.output.parent.mkdir(exist_ok=True, parents=True)
    args.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    for lane in lanes:
        if not lane["errors"]:
            print(lane["target"], lane["profile"], "PASS")
        for issue in lane["errors"]:
            print(lane["target"], lane["profile"], issue)
    print(f"Wrote {args.output}")
    return int(any(lane["errors"] for lane in lanes))


if __name__ == "__main__":
    raise SystemExit(main())
