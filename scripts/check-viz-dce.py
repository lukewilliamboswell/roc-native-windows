#!/usr/bin/env python3
"""Measure unreachable and reachable visualization costs on staged Windows targets."""

import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
COUNTER = ROOT / "examples/counter"
REVIEW = ROOT / "examples/business-dashboard/src"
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
    # Speed builds can inline the short asvg:svgBlip tag as immediates.
    "chart": b"drawingml/2006/chart",
    # The x64 size backend splits the longer xdr:cNvCxnSpPr tag.
    "diagram": b"a:stCxn",
    "preview": b"office/drawing/2016/SVG/main",
    "docx": b"wordprocessingml/2006/main",
    "pdf": b"ROC-PDF-PDFA4-6-2-10-8-ACTUAL-TEXT",
}
EXPECTED = {
    "base": set(),
    "pinned": set(),
    "unused": set(),
    "bar": {"bar"},
    "tree": {"tree"},
    "sheet": {"xlsx"},
    "chart": {"xlsx", "chart"},
    "diagram": {"xlsx", "diagram"},
    "preview": {"xlsx", "preview"},
    "report": {"graph", "svg", "xlsx", "chart", "docx", "pdf"},
}
RUNS = ((1, ("base", "pinned", "unused")), (2, tuple(EXPECTED)))
IMPORTS = """import pf.Charts
import pf.Diagrams
import pf.Evidence
import pf.Reports
import pf.Signals
import pf.Tea
import pf.TeaUi
import pf.Viz
"""
MODULE = """Probe := [].{
    label : I64 -> Str
    label = |n| "Count: ${n.to_str()}"
"""
HELPERS = """
    BarIslandTag := [BarIsland]
    bar_island_store = Signals.store(
        BarIslandTag.BarIsland,
        { count: Signals.cell(0.I64), unused: Signals.cell(Bool.False) }.Signals.Cells,
    )
    bar_island_cells = bar_island_store.cells()

    bar_island : Tea.Island(I64, {})
    bar_island = Tea.island_store({
        start: || bar_island_store,
        view: || Charts.bar_chart({
            categories: Signals.const(["Plan", "Actual"]),
            series: bar_island_cells.count.signal().map(|n| [Charts.BarSeries.{ key: "s", label: "Units", values: [12, n.to_f64()] }]),
            description: Described({ label: Signals.const("Production") }),
        }),
        on_props: Signals.handle(|n| [bar_island_cells.count.set(n)]),
    })

    bar : I64 -> TeaUi.View(msg)
    bar = |count| Tea.island({
        key: "probe-bar",
        props: count,
        mount: bar_island,
        on_emit: |_| crash "unreachable: probe-bar emits no events",
    })

    tree : I64 -> TeaUi.View(msg)
    tree = |count| {
        plan = Diagrams.tree({
            title: "Units",
            root: "all",
            nodes: [
                { key: "all", label: "Total" },
                { key: "s", label: "Actual", parent: Parent("all"), detail: count.to_str() },
            ],
        }) ?? crash "Invalid hierarchy"
        Viz.tea_view(plan, {})
    }

    freeze : I64 -> Reports.Snapshot
    freeze = |count| {
        measure = Evidence.Measure.{
            key: "units",
            label: "Actual",
            period: "Q1",
            unit: "units",
            origin: Recorded({ unscaled: count.to_i128(), scale: 0 }),
        }
        observations = Evidence.evaluate([measure]) ?? crash "Probe.freeze: one valid measure"
        observation = observations.first() ?? crash "Probe.freeze: expected one observation"
        Reports.freeze({
            title: "Units",
            revision: 1,
            columns: [{ key: "output", label: "Output", unit: Unit("units") }],
            rows: [{
                key: "plant",
                label: "Plant",
                cells: [{ column: "output", value: Number({
                    unscaled: observation.amount.unscaled,
                    scale: observation.amount.scale,
                }) }],
            }],
            sources: [{ row: "plant", column: "output", observation }],
        }) ?? crash "Probe.freeze: expected a valid row"
    }
"""

SHEETS = """
    sheet : I64 -> TeaUi.View(msg)
    sheet = |value| {
        bytes = Xlsx.create_tables([{ name: "Review", table: Probe.freeze(value).table() }])
            ?? crash "Probe.sheet: expected a valid worksheet"
        TeaUi.text(bytes.len().to_str())
    }

    chart : I64 -> TeaUi.View(msg)
    chart = |value| {
        bytes = Probe.chart_bytes(Probe.freeze(value))
        TeaUi.text(bytes.len().to_str())
    }

    chart_bytes : Reports.Snapshot -> List(U8)
    chart_bytes = |snapshot| Xlsx.create_tables([{
        name: "Review",
        table: snapshot.table(),
        drawings: [Xlsx.chart({ series: ["output"] })],
    }]) ?? crash "Probe.chart_bytes: expected an editable chart"

    diagram : I64 -> TeaUi.View(msg)
    diagram = |value| {
        snapshot = Probe.freeze(value)
        drawing = Xlsx.diagram({
            page: snapshot.page(),
            cards: [
                { key: "plant", label: "Plant", x: 10, y: 10, width: 110, height: 40 },
                { key: "units", label: value.to_str(), x: 190, y: 10, width: 110, height: 40 },
            ],
            links: [{ from: "plant", to: "units" }],
        })
        bytes = Xlsx.create_tables([{ name: "Review", table: snapshot.table(), drawings: [drawing] }])
            ?? crash "Probe.diagram: expected connected shapes"
        TeaUi.text(bytes.len().to_str())
    }

    preview : I64 -> TeaUi.View(msg)
    preview = |value| {
        # One opaque pixel in both formats. The SVG literal keeps the
        # worksheet image encoder independent from the chart serializer.
        drawing = Xlsx.preview({
            description: "Black square",
            svg: "<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'><rect width='1' height='1'/></svg>",
            png: [
                137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
                0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0, 58, 126, 155, 85,
                0, 0, 0, 10, 73, 68, 65, 84, 120, 156, 99, 96, 0, 0, 0, 2, 0, 1,
                72, 175, 164, 113, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
            ],
        })
        bytes = Xlsx.create_tables([{ name: "Review", table: Probe.freeze(value).table(), drawings: [drawing] }])
            ?? crash "Probe.preview: expected an embedded image"
        TeaUi.text(bytes.len().to_str())
    }
"""

REPORT = """
    report : I64 -> TeaUi.View(msg)
    report = |value| {
        graph = Diagrams.directed({
            title: "Production",
            nodes: [{ key: "a", label: "Plant" }, { key: "b", label: value.to_str() }],
            edges: [{ key: "ab", source: "a", target: "b" }],
        }) ?? crash "Probe.report: expected a valid route"
        snapshot = Probe.freeze(value)
        workbook = Probe.chart_bytes(snapshot)
        document = Word.document(snapshot) ?? crash "Probe.report: expected a Word table"
        pdf = PrintReview.pdf(snapshot) ?? crash "Probe.report: expected a PDF table"
        total = workbook.len() + document.len() + pdf.len()
        TeaUi.text("${Viz.svg(graph)} ${total.to_str()}")
    }
"""


def writer_packages():
    """Use Harbourline's actual writer pins. Counter and the platform stay independent."""
    for path in (ROOT / "platform/main.roc", COUNTER / "src/main.roc"):
        if re.search(r"/roc-(?:xlsx|docx|pdf|zip)/releases/", path.read_text(encoding="utf-8")):
            raise ValueError(f"{path} must not import document writers or ZIP")
    source = (REVIEW / "main.roc").read_text(encoding="utf-8")
    pins = dict(re.findall(r'(xlsx|docx|pdf):\s*"([^"]+)"', source))
    for name in ("xlsx", "docx", "pdf"):
        if f"/roc-{name}/releases/download/" not in pins.get(name, ""):
            raise ValueError(f"Harbourline must pin roc-{name}")
    return pins


def fixture(path, variant):
    """Change the local module and a single call site in the same Counter app."""
    src = path / "src"
    src.mkdir(exist_ok=True)
    text = (COUNTER / "src/main.roc").read_text(encoding="utf-8")
    original = 'Ui.text_with("Count: ${count.to_str()}", design.readout),'
    if text.count(original) != 1:
        raise ValueError("Counter readout changed. Update the visualization fixture.")
    body = "Ui.text_with(Probe.label(count), design.readout),"
    if variant not in ("base", "pinned", "unused"):
        body += f"\nProbe.{variant}(count),"
    main = text.replace("import pf.TeaUi as Ui", "import pf.TeaUi as Ui\nimport Probe").replace(original, body)
    imports = ""
    helper = MODULE
    if variant != "base":
        imports = IMPORTS
        if variant != "pinned":
            helper += HELPERS
    if variant in ("pinned", "unused") or "xlsx" in EXPECTED[variant]:
        pins = writer_packages()
        # The two negative controls must declare exactly the same packages.
        packages = ["xlsx", "docx", "pdf"] if variant in ("pinned", "unused", "report") else ["xlsx"]
        declarations = "".join(f'{name}: "{pins[name]}", ' for name in packages)
        main = main.replace("pf: platform", declarations + "pf: platform", 1)
    if variant in ("pinned", "unused") or "xlsx" in EXPECTED[variant]:
        imports += "import xlsx.Xlsx\n"
        if variant != "pinned":
            helper += SHEETS
        if variant in ("pinned", "unused", "report"):
            imports += "import Word\nimport PrintReview\n"
            if variant != "pinned":
                helper += REPORT
            for module in ("Brief.roc", "Word.roc", "PrintReview.roc"):
                shutil.copy2(REVIEW / module, src / module)
    (src / "main.roc").write_text(main, encoding="utf-8")
    (src / "Probe.roc").write_text(imports + helper + "}\n", encoding="utf-8")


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
    command = ["roc", "../../cli/main.roc", "--", "build", "--target", target, "--profile", profile]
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
            if variant in ("pinned", "unused"):
                if result["delta_bytes"]:
                    errors.append(f"{stem} changed image size by {result['delta_bytes']} bytes")
                sections = result["sections"]
                if sections[".text"]["virtual_bytes"] != base["sections"][".text"]["virtual_bytes"] or sections[".text"]["file_bytes"] != base["sections"][".text"]["file_bytes"]:
                    errors.append(f"{stem} changed code size")
                # Unused helper definitions can reorder two existing symbol
                # offsets without adding any code bytes; enforce exact .text
                # virtual/file size parity against both pinned and base, and
                # bit-for-bit .text reproducibility across runs.
                pinned_text = results[f"pinned-{run}"]["sections"][".text"]
                if variant == "unused" and (sections[".text"]["virtual_bytes"] != pinned_text["virtual_bytes"] or sections[".text"]["file_bytes"] != pinned_text["file_bytes"]):
                    errors.append(f"{stem} changed .text size compared to pinned-{run}")
            if variant in ("base", "pinned", "unused") and run == 2:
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
    writers = writer_packages()
    roc_version = subprocess.check_output(["roc", "version"], text=True).strip()
    for target, _, _ in configs:
        if not (ROOT / "platform/targets" / target / "libhost.a").is_file():
            parser.error(f"Stage the {target} host before running this audit.")
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        lanes = list(pool.map(measure, configs))
    report = {"roc": roc_version, "writers": writers, "markers": {k: v.decode() for k, v in MARKERS.items()}, "results": lanes}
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
