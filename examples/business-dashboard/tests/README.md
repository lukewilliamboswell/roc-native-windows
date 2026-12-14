# Harbourline performance probes

Run these commands from the repository root in Windows x64 PowerShell with Roc 0.1.0.

## Investment reports

The investment probe needs Python 3 and the native host under `platform/targets/`.
Run `blueprint run bundle` if the host has not been staged.

```powershell
python examples/business-dashboard/tests/probe.py
```

The script stages a test app in `build/harbourline-probe-*` and saves
`measurements.csv` and `observatory.db` there. It exercises all 29
`Analytics.plan` reports, forecast SVG export and a control that skips plan
creation. The first click measures one event. Five warmups precede 61 timed
batches of 32. The CSV reports median and p95 nanoseconds and median allocated
bytes per plan, including Roc event handling and excluding painting.
Use `--profile dev --samples 1` for a smoke test.

## Service diagrams

```powershell
New-Item -ItemType Directory -Force build | Out-Null
roc build --opt=speed --target=x64win --output=build/layout-probe.exe examples/business-dashboard/tests/layout-probe.roc
./build/layout-probe.exe
```

This standalone probe measures layout and navigation for a 500-node tree,
then directed layout, network layout and upstream tracing for graphs of
25 and 250 nodes. Each CSV row includes the first call, median and p95
nanoseconds across 61 calls after five warmups, and a result checksum.
