# How visualization planners scale

On 12 December 2026 all 56 workloads met their declared linear growth limits across 310 combinations of workload and input size. The three suites use the same Roc source as the Windows platform. An attempt to call a Windows effect fails the test.

## Reproduce

Run `blueprint run test-star` for the correctness campaigns. Run `blueprint run bench-viz` for the growth checks on Linux x64 or Apple Silicon macOS. Add `-- charts`, `-- plots` or `-- diagrams` to measure one family. Each CI job uploads its own `bench.json`.

These measurements used Roc 0.1.0, roc-star 0.9.0 and Linux x64 under Docker. The executable includes debug information and uses no fuzz instrumentation. Setup runs outside the measured function. The growth check exits unsuccessfully on a failed case, an exceeded budget or a superlinear finding. For each workload the runner has to judge the declared limit before we record it as passing.

## Read the tables

The first two numbers in each row are the smallest and largest input sizes. Each measurement pair shows the median per call at those endpoints. The runner uses every intermediate size when fitting growth. Retired instructions were available for this run, so the classification uses those counts. The allocation count and total requested bytes help identify copying or capacity growth. A change in allocation size alone can move a workload across a buffer boundary.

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
| Forecast envelope | 256 → 4,096 | 4,503,603 → 70,721,242 | 5,536 → 89,066 | 489.9 → 6,618.4 |
| Packed ties | 64 → 1,024 | 728,869 → 11,191,128 | 890 → 13,410 | 95.8 → 1,884.8 |
| Density | 64 → 1,024 | 524,391 → 7,366,130 | 520 → 7,246 | 71.3 → 852.4 |
| Shipments | 64 → 1,024 | 1,718,747 → 26,503,763 | 775 → 10,462 | 371.8 → 5,241.6 |
| Region emphasis | 64 → 1,024 | 820,325 → 11,800,635 | 727 → 9,519 | 215.3 → 3,630.2 |
| Market tiles | 64 → 1,024 | 1,315,325 → 20,544,432 | 1,542 → 23,702 | 115.4 → 2,235.1 |
| Ranked peers | 64 → 1,024 | 1,474,290 → 22,572,106 | 1,492 → 22,729 | 360.2 → 4,783.6 |
| Reading lookup | 64 → 1,024 | 1,181,716 → 18,271,764 | 1,109 → 16,607 | 388.8 → 6,120.3 |
| Strip positions | 64 → 1,024 | 765,895 → 11,453,213 | 895 → 13,367 | 111.9 → 1,907.3 |
| Cumulative shares | 64 → 1,024 | 730,534 → 10,839,988 | 834 → 12,355 | 75.1 → 990.4 |
| Quantile steps | 64 → 1,024 | 730,601 → 10,841,015 | 834 → 12,355 | 75.2 → 990.5 |
| Calendar entries | 64 → 1,024 | 530,883 → 8,127,578 | 561 → 8,415 | 129.5 → 2,216.3 |
| Shared strata | 64 → 1,024 | 1,717,332 → 26,480,610 | 775 → 10,462 | 371.8 → 5,241.6 |
| Network routes | 64 → 1,024 | 1,250,264 → 19,007,720 | 385 → 4,309 | 350.0 → 4,970.8 |
| Segment columns | 64 → 1,024 | 1,298,913 → 20,487,629 | 1,514 → 23,625 | 114.2 → 2,269.1 |
| Nested strips | 64 → 1,024 | 1,298,902 → 20,486,655 | 1,514 → 23,625 | 114.2 → 2,269.1 |
| Signed costs | 64 → 1,024 | 1,389,831 → 23,752,338 | 1,800 → 32,611 | 137.2 → 2,359.3 |
| Tornado ranks | 64 → 1,024 | 1,718,256 → 27,581,676 | 2,180 → 35,768 | 265.2 → 3,306.4 |
| Scenario ranges | 64 → 1,024 | 1,682,258 → 27,255,176 | 2,168 → 35,756 | 242.1 → 3,178.3 |
| Confidence intervals | 64 → 1,024 | 1,116,181 → 17,300,248 | 1,455 → 22,512 | 216.7 → 2,743.9 |
| Trading sessions | 64 → 1,024 | 1,419,130 → 22,162,942 | 1,968 → 30,796 | 310.4 → 4,441.0 |
| Funnel conversion | 64 → 1,024 | 749,603 → 11,654,336 | 799 → 12,341 | 194.8 → 2,406.5 |
| Retention cells | 64 → 1,024 | 1,100,008 → 17,101,040 | 1,193 → 18,483 | 423.0 → 7,170.1 |
| Survey responses | 64 → 1,024 | 1,306,506 → 20,263,782 | 1,506 → 23,607 | 441.3 → 4,595.9 |
| Pareto shares | 64 → 1,024 | 473,588 → 7,211,130 | 495 → 7,247 | 142.3 → 2,372.2 |
| Indicator cards | 64 → 1,024 | 1,229,684 → 19,292,242 | 1,529 → 24,015 | 299.5 → 4,243.1 |
| Shared domains | 64 → 1,024 | 1,912,459 → 29,711,023 | 1,958 → 30,227 | 611.7 → 7,589.6 |
| Sparkline history | 64 → 1,024 | 320,683 → 4,655,544 | 409 → 5,902 | 157.8 → 2,522.1 |

## [Diagram workloads](../tests/star/diagrams/perf.roc)

| Workload | Input size | Retired instructions | Allocations | Requested KiB |
| --- | ---: | ---: | ---: | ---: |
| Ownership lanes | 4 → 64 | 236,593 → 3,103,114 | 238 → 1,614 | 37.4 → 928.9 |
| Migration changes | 32 → 512 | 215,253 → 3,089,533 | 224 → 3,125 | 167.5 → 1,936.6 |
| Supplier ecosystem | 32 → 512 | 99,316 → 1,403,896 | 91 → 1,073 | 50.5 → 1,119.7 |
| Membership regions | 32 → 512 | 224,970 → 3,205,227 | 156 → 1,644 | 24.4 → 482.2 |
| Offer matrix | 32 → 512 | 189,052 → 2,797,739 | 189 → 2,611 | 109.9 → 1,866.1 |
| Driver cards and connectors | 32 → 512 | 793,408 → 12,049,062 | 629 → 8,360 | 191.3 → 3,255.7 |
| Directed handoffs | 4 → 64 | 423,306 → 5,185,196 | 592 → 5,031 | 43.3 → 1,070.0 |
| Nested operations | 4 → 64 | 1,830,356 → 13,100,748 | 1,973 → 11,212 | 158.1 → 1,750.2 |
| Workdays and dependencies | 4 → 64 | 93,760 → 1,533,451 | 91 → 930 | 20.8 → 408.7 |
| Alternating messages | 32 → 512 | 226,507 → 3,225,554 | 286 → 4,146 | 171.3 → 1,975.2 |
| Regional coverage | 32 → 512 | 314,075 → 4,620,432 | 322 → 4,663 | 250.8 → 3,431.1 |
| Decision labels | 32 → 512 | 458,577 → 8,249,275 | 194 → 2,168 | 104.4 → 2,219.5 |
| Approval history | 32 → 512 | 406,207 → 6,068,841 | 223 → 2,231 | 60.1 → 1,211.6 |
