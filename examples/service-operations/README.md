# Service Operations

The layout worker measures card titles and details in one `System.measure_labels!` call before routing connectors. Press F6 or Shift+F6 to move between the workflow diagram and the ordered details.

From the repository root, run `blueprint run example -- service-operations`.
Order #7184 is due by 10:00 UTC. A stock recount adds two hours and pushes
dispatch to 11:10. The order, route times, delivery counts and territories
are synthetic. The app uses local workers and needs no network or map service.

## Trace the delay

1. In **Team hand-offs**, follow the red dashed line from Picking to Stock
   check. Select a service or hand-off on the diagram or in **Details**.
   With the diagram focused, use the arrow keys, then Enter or Space.
   The line above the list announces the selected row.
2. Choose **Trace downstream**. Switch to **Dependencies** to see which
   steps wait on Picking. **Service ownership** groups Warehouse and
   Transport under Fulfilment.
3. Open **Messages** for the exchange with Warehouse. The dashed replies
   run back to Store. In **Timeline**, select Picking. Its shift runs
   from 10:35 to 11:10 UTC. Turn off **Recount stock**. The loop disappears
   and the same row now runs from 08:35 to 09:10.
4. In **Region breakdown**, inspect Central Depot. It has 9 late deliveries
   in 120 orders after the change, or 7.5 per 100. Restore the recount
   and the figure returns to 10 in 120. Colour and circle area encode the
   normalized rate. The table ranks territories by that rate.
5. In **Service topology**, switch on **Collapse Warehouse** to replace
   Stock check and Picking with one two-member group. Internal links
   disappear. Turn the switch off to restore the separate steps.

Below 1008 DIPs the table takes the place of the diagram. Select any row
to read its full details. A service absent from the current view stays
selected by key and reappears when you return.

## How it works

`src/Order.roc` supplies the graph, messages, elapsed-time schedule and
territories. The graph has one key per service and hand-off. The timeline
reuses those keys. It records the extra work as elapsed time in Stock check
because reciprocal scheduling prerequisites would be impossible.

`src/main.roc` runs the four graph layouts in a worker. Switching views or
changing the recount replaces the active request through
`Engine.watch_latest`. The display accepts a result only when its settings
match the current request. Selection and tracing reuse the placed cards.
The region data uses local polygons and explicit order counts. Each view
keeps an ordered table and a spoken description of the current selection.

## Checks

From this directory, run the following commands with the Windows host
staged. Native scenarios cover keyboard activation, rapid view changes,
selection across refreshes and the 320-DIP table fallback.

```powershell
roc test tests/star/correctness.roc
roc test tests/probe.roc
$env:ROC_WINDOWS_SPEC_VERIFY = 'fresh'
roc ../../cli/windows.roc -- test --target x64mingw
```

The roc-star campaign varies branch depth, measured dimensions, orientation,
duplicate labels, loops and impossible pins. It checks navigation, folding,
determinism, finite bounds and routing past unrelated cards. Run `blueprint run test-star` from the checkout for the fixed examples and
seeded campaigns on Windows x64, Linux x64 or Apple Silicon macOS.

## Layout timings

From this directory build the pure Roc probe with basic-cli and run it
three times. It reports nanoseconds and a checksum for each workload.

```powershell
New-Item -ItemType Directory -Force build
roc build --opt=speed --target=x64win --output=build/probe.exe tests/probe.roc
1..3 | ForEach-Object { ./build/probe.exe }
```

These samples used Roc 0.1.0 on Windows 11 Pro (10.0.26300), an AMD
Ryzen 7 9700X and 32 GB of memory. The fixture branches four ways. Tree
and directed layout alternate orientations. Network placement alternates
two seeds with a 64-iteration limit. Each process records the first call,
skips five warmups and takes the median and nearest-rank p95 of 61 calls.
The ranges below span three process runs. All times are in milliseconds.

| Workload | First call | Warm median | Warm p95 |
| --- | ---: | ---: | ---: |
| Tree, 500 cards | 1.166–1.179 | 0.978–1.074 | 1.097–1.430 |
| Find parent, 500 cards | 0.0066–0.0089 | 0.0011–0.0012 | 0.0013–0.0014 |
| Directed, 25 cards | 0.431–0.481 | 0.186–0.196 | 0.236–0.256 |
| Network, 25 cards | 0.631–0.972 | 0.498–0.550 | 0.680–0.803 |
| Upstream trace, 25 cards | 0.038–0.043 | 0.0120–0.0122 | 0.0126–0.0140 |
| Directed, 250 cards | 1.878–1.899 | 1.730–1.766 | 2.041–2.494 |
| Network, 250 cards | 21.347–21.719 | 25.915–28.168 | 39.010–43.737 |
| Upstream trace, 250 cards | 0.155–0.325 | 0.109–0.112 | 0.118–0.215 |

The 500-card layout finished within the proposed 100 ms budget on this
machine. The 250-card network exceeded a 16 ms frame in every warm p95
measurement. This is why the app uses a worker. Timings exclude fixture
construction, worker transport, painting and export. Selection measurements
here cover logical navigation and graph traversal only.
