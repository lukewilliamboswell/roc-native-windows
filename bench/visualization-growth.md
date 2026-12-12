# How visualization planners scale

On 12 December 2026 all 56 workloads met their declared linear growth limits across 325 combinations of workload and input size. The three suites use the same Roc source as the Windows platform. An attempt to call a Windows effect fails the test.

## Reproduce

With roc-star 0.10.0, run these commands directly on Windows x64, Linux x64
or Apple Silicon macOS. Windows no longer needs Docker.

| Command from the repository root | What it checks |
| --- | --- |
| `blueprint run test-star` | Fixed examples and 10,000 generated inputs per correctness campaign |
| `blueprint run bench-viz` | Growth across all three visualization families |
| `blueprint run bench-viz -- plots` | Just the plots. Substitute `charts` or `diagrams` for another family. |

Check `build/star/viz-<family>/results/bench.json` for each family. The
runner builds a debug executable without fuzz instrumentation and prepares
inputs outside the timed function. It exits with an error on a failed case,
an exceeded budget or a superlinear finding. Check that each workload's
`max_growth` has `judged: true` and `over: false` before counting a pass.
A noisy sample can leave the verdict undecided even if the command succeeds.

Windows measures elapsed time and reports `no_pmu` for hardware counters.
The growth command disables allocation tracking. For a longer sample of
the plots on Windows, run this after building that family. The
`--in-process` option keeps the cases in one process, so a crash stops
the family.

```powershell
Push-Location build/star/viz-plots
./measure.exe bench --time=2 --min-time=0.65 --in-process --no-cpu --no-allocs --fail-on=super-linear,max-growth --output=native-long --agent
Pop-Location
```

## How CI measures growth

The hosted Linux VMs lack hardware counters. Native timings sometimes
assigned different growth classes to the same code. CI pins each family
to one logical CPU and runs the cases in one process under Valgrind's
Cachegrind with cache simulation off. The timings include tracing overhead.
Use them only for growth checks. Each CI job requires a verdict for
every linear limit and uploads its own `bench.json`.

To run the instrumented check locally on Linux, install Valgrind and run
`ROC_WINDOWS_CACHEGRIND=1 blueprint run bench-viz`. The same cases and
limits apply to both modes.

## Read the tables

We recorded these tables with Roc 0.1.0 and roc-star 0.9.0 on Linux x64 under Docker, with hardware counters enabled. The first two numbers in each row are the smallest and largest input sizes. Each measurement pair shows the median per call at those endpoints. The runner uses every intermediate size when fitting growth. Retired instructions were available for this run, so the classification uses those counts. The allocation count and total requested bytes help identify copying or capacity growth. A change in allocation size alone can move a workload across a buffer boundary.

These are measurements of specific input distributions. They cannot establish a worst-case complexity bound for arbitrary graphs or coincident labels. The native host, paint time, document writers and interactive latency have separate tests.

## [Chart workloads](../tests/star/charts/perf.roc)

| Workload | Input size | Retired instructions | Allocations | Requested KiB |
| --- | ---: | ---: | ---: | ---: |
| normalized bars | 64 → 2,048 | 579,809 → 15,747,350 | 214 → 2,292 | 148.2 → 5,417.8 |
| paired endpoints | 64 → 2,048 | 1,219,101 → 37,954,341 | 1,521 → 47,183 | 218.4 → 5,608.8 |
| slope | 64 → 2,048 | 1,859,115 → 55,521,980 | 2,064 → 62,476 | 406.1 → 11,661.0 |
| lollipop | 64 → 2,048 | 1,193,328 → 37,359,108 | 1,520 → 47,181 | 166.1 → 5,468.9 |
| variance | 64 → 2,048 | 1,176,291 → 36,783,402 | 1,458 → 45,135 | 131.2 → 4,061.2 |
| line scene | 64 → 65,536 | 52,651 → 10,717,314 | 51 → 45 | 9.8 → 2,310.8 |
| ranked comparisons | 64 → 2,048 | 1,213,924 → 37,543,176 | 1,467 → 45,144 | 157.3 → 4,397.2 |
| ledger bridge | 64 → 2,048 | 490,821 → 14,734,128 | 630 → 18,521 | 154.8 → 4,902.1 |
| histogram | 64 → 65,536 | 39,643 → 23,264,386 | 14 → 14 | 20.2 → 4,240.1 |
| box summary | 64 → 65,536 | 35,398 → 19,414,719 | 12 → 12 | 19.6 → 3,600.1 |
| pick index | 64 → 2,048 | 234,122 → 7,158,206 | 233 → 6,224 | 23.2 → 1,173.6 |
| time series decimation | 1,024 → 32,768 | 68,545 → 670,803 | 1 → 1 | 4.0 → 4.0 |
| label diagnostics | 64 → 2,048 | 281,677 → 8,772,414 | 214 → 6,187 | 32.3 → 1,179.7 |
| label reflow | 64 → 2,048 | 500,805 → 15,710,984 | 284 → 8,241 | 77.9 → 2,635.8 |
| accessible SVG | 64 → 2,048 | 3,407,048 → 93,715,800 | 3,519 → 95,812 | 263.4 → 7,030.0 |

## [Plot workloads](../tests/star/plots/perf.roc)

| Workload | Input size | Retired instructions | Allocations | Requested KiB |
| --- | ---: | ---: | ---: | ---: |
| Forecast envelope | 256 → 4,096 | 4,501,947 → 70,705,329 | 5,536 → 89,066 | 489.9 → 6,618.4 |
| Packed ties | 64 → 1,024 | 727,646 → 11,182,801 | 890 → 13,410 | 95.8 → 1,884.8 |
| Density | 64 → 1,024 | 522,921 → 7,358,126 | 520 → 7,246 | 71.3 → 852.4 |
| Shipments | 64 → 1,024 | 1,699,503 → 26,226,945 | 775 → 10,462 | 371.8 → 5,241.6 |
| Region emphasis | 64 → 1,024 | 818,509 → 11,793,811 | 727 → 9,519 | 215.3 → 3,630.2 |
| Market tiles | 64 → 1,024 | 1,313,914 → 20,538,050 | 1,542 → 23,702 | 115.4 → 2,235.1 |
| Ranked peers | 8 → 4,096 | 189,941 → 94,578,526 | 214 → 99,550 | 39.3 → 18,171.1 |
| Reading lookup | 64 → 1,024 | 1,179,444 → 18,261,263 | 1,109 → 16,607 | 388.8 → 6,120.3 |
| Strip positions | 64 → 1,024 | 764,426 → 11,446,321 | 895 → 13,367 | 111.9 → 1,907.3 |
| Cumulative shares | 64 → 1,024 | 729,065 → 10,831,989 | 834 → 12,355 | 75.1 → 990.4 |
| Quantile steps | 64 → 1,024 | 729,132 → 10,833,384 | 834 → 12,355 | 75.2 → 990.5 |
| Calendar entries | 64 → 1,024 | 529,442 → 8,121,014 | 561 → 8,415 | 129.5 → 2,216.3 |
| Shared strata | 64 → 1,024 | 1,697,758 → 26,204,115 | 775 → 10,462 | 371.8 → 5,241.6 |
| Network routes | 8 → 2,048 | 181,567 → 37,784,956 | 108 → 8,425 | 39.8 → 9,440.8 |
| Segment columns | 64 → 1,024 | 1,297,502 → 20,481,242 | 1,514 → 23,625 | 114.2 → 2,269.1 |
| Nested strips | 64 → 1,024 | 1,297,491 → 20,480,274 | 1,514 → 23,625 | 114.2 → 2,269.1 |
| Signed costs | 64 → 1,024 | 1,388,390 → 23,745,765 | 1,800 → 32,611 | 137.2 → 2,359.3 |
| Tornado ranks | 64 → 1,024 | 1,716,815 → 27,575,064 | 2,180 → 35,768 | 265.2 → 3,306.4 |
| Scenario ranges | 64 → 1,024 | 1,680,817 → 27,248,312 | 2,168 → 35,756 | 242.1 → 3,178.3 |
| Confidence intervals | 64 → 1,024 | 1,114,740 → 17,293,681 | 1,455 → 22,512 | 216.7 → 2,743.9 |
| Trading sessions | 64 → 1,024 | 1,417,689 → 22,156,273 | 1,968 → 30,796 | 310.4 → 4,441.0 |
| Funnel conversion | 64 → 1,024 | 748,162 → 11,647,753 | 799 → 12,341 | 194.8 → 2,406.5 |
| Retention cells | 64 → 1,024 | 1,098,567 → 17,094,440 | 1,193 → 18,483 | 423.0 → 7,170.1 |
| Survey responses | 64 → 1,024 | 1,305,065 → 20,257,008 | 1,506 → 23,607 | 441.3 → 4,595.9 |
| Pareto shares | 64 → 1,024 | 472,147 → 7,204,552 | 495 → 7,247 | 142.3 → 2,372.2 |
| Indicator cards | 64 → 1,024 | 1,228,243 → 19,285,627 | 1,529 → 24,015 | 299.5 → 4,243.1 |
| Shared domains | 8 → 1,024 | 257,068 → 29,708,382 | 281 → 30,227 | 71.7 → 7,589.6 |
| Sparkline history | 64 → 1,024 | 320,631 → 4,655,542 | 409 → 5,902 | 157.8 → 2,522.1 |

## [Diagram workloads](../tests/star/diagrams/perf.roc)

| Workload | Input size | Retired instructions | Allocations | Requested KiB |
| --- | ---: | ---: | ---: | ---: |
| Ownership lanes | 4 → 64 | 237,227 → 3,116,553 | 238 → 1,614 | 37.4 → 928.9 |
| Migration changes | 32 → 512 | 215,912 → 3,086,298 | 224 → 3,125 | 167.5 → 1,936.6 |
| Supplier ecosystem | 32 → 512 | 99,855 → 1,401,307 | 91 → 1,073 | 50.5 → 1,119.7 |
| Membership regions | 32 → 512 | 226,659 → 3,192,809 | 156 → 1,644 | 24.4 → 482.2 |
| Offer matrix | 32 → 512 | 189,711 → 2,794,504 | 189 → 2,611 | 109.9 → 1,866.1 |
| Driver cards and connectors | 32 → 512 | 797,796 → 12,049,018 | 629 → 8,360 | 191.3 → 3,255.7 |
| Directed handoffs | 4 → 64 | 423,641 → 5,193,847 | 592 → 5,031 | 43.3 → 1,070.0 |
| Nested operations | 4 → 64 | 1,830,701 → 13,108,990 | 1,973 → 11,212 | 158.1 → 1,750.2 |
| Workdays and dependencies | 4 → 64 | 94,089 → 1,548,134 | 91 → 930 | 20.8 → 408.7 |
| Alternating messages | 32 → 512 | 226,476 → 3,214,338 | 286 → 4,146 | 171.3 → 1,975.2 |
| Regional coverage | 32 → 512 | 314,734 → 4,617,179 | 322 → 4,663 | 250.8 → 3,431.1 |
| Decision labels | 32 → 4,096 | 306,772 → 43,577,159 | 168 → 16,479 | 78.1 → 11,188.1 |
| Approval history | 32 → 512 | 411,900 → 6,047,731 | 223 → 2,231 | 60.1 → 1,211.6 |
