# Windows chart performance

Compare two builds with the same native gestures in `bench/app`. Each
sample includes the full duration of a host scenario step. For a single
build across several input sizes, use `blueprint run bench`. For the
Roc planners alone, use [`blueprint run bench-viz`](visualization-growth.md).

## Reproduce the comparison

On Windows, start in the current checkout with the x64 host already staged
in `platform/targets/x64mingw`. Use Roc 0.1.0. For this comparison the
host sources are identical at both revisions, so both builds can share
the same startup objects and libraries. For a change to the host itself,
stage each revision's own host.

```powershell
git worktree add --detach ../chart-base c96cadf
New-Item -ItemType Directory -Force ../chart-base/platform/targets/x64mingw
Copy-Item platform/targets/x64mingw/* ../chart-base/platform/targets/x64mingw
foreach ($root in @('../chart-base', '.')) {
    Push-Location "$root/bench/app"
    roc ../../cli/windows.roc -- test --stage-native --skip-expects --profile speed --target x64mingw
    Pop-Location
}
roc scripts/bench.roc -- --charts ../chart-base --repeat 21
```

The benchmark reads the staged files without rebuilding them. Restage after
changing the platform, application or scenarios. Add `--only chart-selection`
to time one case. The controlled selection and crosshair cases can run even if the
earlier checkout lacks those scenarios.

Read `build/bench/charts.md` for the comparison and
`build/bench/charts.csv` for the individual samples. Each run replaces
these files. The CSV includes elapsed nanoseconds, turn, paint and sync
spans in microseconds, geometry and buffer preparation counts, peak
working set in bytes, and allocations in Roc turns. Spans can overlap.
Allocation totals include only turns wholly inside the measured step.
They exclude the host heap and worker jobs.

## What the numbers mean

Each scenario gets two warmups per build. The runner then alternates
which build goes first for each pair. Each trial starts a fresh app in a
fresh workspace. The cache benefits are from repeated process launches
and the app state established by earlier steps in the same trial.
The runner checks the PNG result, brush state and selection text. It
substitutes measurement probes for the templates' size-specific work limits.

The host records `spec_steps.end_ns - start_ns` in its observatory. This
includes input, Roc code, synchronization and the message pump. An
`await-work` following an action extends the action through completion.
Mount covers app startup to the first step. These scenarios use the
native test runner's hidden window. They do not measure input to visible
screen presentation. Drag times cover the entire gesture. A 30-step
drag need not result in 30 separate paints.

For 21 samples, median and p95 are ranks 11 and 20. Changes compare the
same statistic across the two builds. Variations in scheduling and
background activity can affect a tail sample substantially. The 5% target
is a diagnostic threshold for further investigation. Host work counters
remain the regression gate in the ordinary benchmark.

## Reference run

The baseline was `c96cadf` and the candidate was `6ab78a1`. Both used
the speed profile, x64mingw and the same staged host on Windows 11 Pro
10.0.26300 with an AMD Ryzen 7 9700X and 32 GB of memory. All benchmark
sets are synthetic. The summary uses milliseconds. The candidate adds
a controlled-selection case to the benchmark app.

- The line and brush start with 100,000 samples. The line decimates the
  visible range to a 640-DIP panel. The brush uses min/max decimation.
- Scatter uses 100,000 four-DIP symbols and 30-step drags.
- The crosshair moves over four lines of 60 samples. The dashboard
  switches all six charts to dark mode, then back to light.
- Export renders 10,000 symbols at twice the 640 × 360 canvas dimensions.
- Selection changes only the controlled key and status text. The 500-mark
  `Viz.Plan` and its coordinates remain fixed.

### Time and memory per step

Each duration below covers a whole action. Allocation counts and bytes
come from one additional run per build after two warmups. These columns
refer to the candidate only.

| Action | Base median | Median | Change | Base p95 | p95 | Change | Roc bytes | Calls |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100k line, mount | 84.124 | 82.589 | -1.82% | 134.757 | 129.768 | -3.70% | 13,900,519 | 109,236 |
| Zoom in | 16.863 | 17.536 | +4.00% | 20.533 | 19.908 | -3.04% | 298,469 | 492 |
| Pan, 20 steps | 58.691 | 63.215 | +7.71% | 94.658 | 78.707 | -16.85% | 310,588 | 522 |
| Zoom out | 22.025 | 21.853 | -0.78% | 34.446 | 27.740 | -19.47% | 298,147 | 490 |
| 100k scatter, mount | 296.376 | 251.609 | -15.10% | 352.659 | 352.752 | +0.03% | 43,068,437 | 309,223 |
| Pan right | 2285.449 | 2254.373 | -1.36% | 3259.214 | 2674.529 | -17.94% | 110,718 | 398 |
| Pan left | 1454.008 | 1432.789 | -1.46% | 2191.632 | 1997.047 | -8.88% | 110,556 | 396 |
| Pan down | 2395.881 | 2608.931 | +8.89% | 3217.406 | 2973.589 | -7.58% | 110,718 | 398 |
| Crosshair, mount | 30.487 | 30.307 | -0.59% | 36.661 | 39.779 | +8.51% | 2,960,165 | 14,819 |
| Sweep right | 1.754 | 1.851 | +5.54% | 2.208 | 2.702 | +22.37% | 0 | 0 |
| Sweep left | 0.126 | 0.128 | +1.19% | 0.220 | 0.225 | +2.46% | 0 | 0 |
| 100k brush, mount | 53.292 | 55.754 | +4.62% | 70.181 | 80.409 | +14.57% | 13,701,557 | 109,225 |
| Brush across the plot | 46.372 | 46.328 | -0.09% | 61.430 | 53.591 | -12.76% | 173,724 | 680 |
| Dashboard, mount | 38.340 | 40.246 | +4.97% | 42.924 | 46.074 | +7.34% | 7,052,920 | 32,221 |
| Switch to dark | 5.069 | 4.970 | -1.95% | 6.348 | 6.068 | -4.40% | 140,839 | 63 |
| Return to light | 4.836 | 4.594 | -5.00% | 6.673 | 6.035 | -9.56% | 140,840 | 63 |
| Export chart, mount | 45.890 | 46.600 | +1.55% | 50.335 | 57.905 | +15.04% | 6,322,234 | 40,428 |
| Encode 2× PNG | 49.968 | 50.050 | +0.16% | 53.300 | 53.024 | -0.52% | 1,258,149 | 417 |
| 500 points, mount | n/a | 34.947 | n/a | n/a | 41.332 | n/a | 7,277,089 | 23,489 |
| Select second | n/a | 5.250 | n/a | n/a | 7.378 | n/a | 122,229 | 265 |
| Select first | n/a | 5.041 | n/a | n/a | 6.559 | n/a | 122,229 | 265 |

### Follow-up measurements

The pointer sweep recorded no Roc turns in either build. Treat it as
a measurement of event handling. To measure crosshair work explicitly,
the follow-up build (`2aba06a`) moves a shared vertical line and four
series markers between ticks 15 and 45, then clears them. Its native
scenario checks the selected tick at every step.

I ran the following cases separately with 41 trials per build. For
example, `roc scripts/bench.roc -- --charts ../chart-base --only chart-theme-flip --repeat 41`
repeats the dashboard. Substitute `chart-crosshair-step`, `chart-selection`
or `chart-100k-line-zoom-x` for the other cases. The table gives the
median and p95 in milliseconds (ranks 21 and 39). Allocation columns
show the medians for the candidate.

| Action | Base median | Median | Base p95 | p95 | Roc bytes | Calls |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Show crosshair | n/a | 5.093 | n/a | 6.782 | 157,712 | 331 |
| Move crosshair | n/a | 4.723 | n/a | 6.250 | 155,824 | 318 |
| Clear crosshair | n/a | 4.591 | n/a | 5.375 | 143,392 | 207 |
| Select second | n/a | 5.355 | n/a | 8.099 | 122,229 | 265 |
| Select first | n/a | 5.081 | n/a | 7.807 | 122,229 | 265 |
| Dashboard, mount | 41.332 | 42.076 | 54.364 | 53.762 | 7,052,920 | 32,221 |
| Switch to dark | 5.164 | 5.332 | 7.464 | 8.097 | 140,839 | 63 |
| Return to light | 5.001 | 4.746 | 7.113 | 7.459 | 140,840 | 63 |
| 100k line, mount | 59.691 | 60.037 | 73.379 | 72.889 | 13,900,519 | 109,236 |
| Zoom in | 11.961 | 11.979 | 18.062 | 17.360 | 298,469 | 492 |
| Pan, 20 steps | 49.405 | 48.522 | 59.267 | 56.453 | 310,588 | 522 |
| Zoom out | 15.939 | 15.889 | 24.806 | 22.362 | 298,147 | 490 |

Both selection runs stayed below the proposed 16 ms p95 budget. Selection
prepared one buffer and no new geometry. Moving the controlled crosshair
prepared neither buffers nor geometry.

The comparison did not consistently meet the proposed 5% relative
target. In the 21-run comparison, median line pan and vertical scatter
pan increased by 7.71% and 8.89%. Both p95 values decreased. The line pan repeat improved by 1.79% at
the median and 4.75% at p95. The first
crosshair sweep and several mount p95 values also rose by more than 5%.
In the 41-run repeat, changing the dashboard to dark mode took 8.48%
longer at p95. Both dashboard builds allocated the same number of Roc
bytes and made 63 allocator calls per switch, without preparing geometry
or buffers. These runs shared a development machine with other work.
Recheck on an idle machine before using the differences as a release gate.

The scatter drags took seconds even with zero new geometry preparations
and zero buffer preparations. Test a smaller visible subset or a density
view before offering a 100,000-symbol interactive pan.
