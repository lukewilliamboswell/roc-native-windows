# System Monitor

Run `blueprint run example -- system-monitor` from the repository root on
Windows. `Grants.telemetry` lets the app and its dependencies see what other
programs are running. No administrator privileges are needed.

Performance keeps 60 readings. The horizontal axis counts samples. Memory
and commit use GiB, and disk and network lines use MiB/s. Click a legend
entry to isolate one direction of traffic. Each GPU card plots dedicated
memory in use across the adapter. Windows sets a local memory budget for
each app, so total use can exceed the displayed app budget.

Open Processes to start collecting process snapshots. Search for part of
a name or a complete PID. Click a numeric heading to sort, then click it
again to reverse the order. A new process needs two snapshots to show its
CPU use. Protected processes can have zero counters. The table stops at
2,048 rows.

## Check a live session

1. Compare CPU, memory and the process count with Task Manager. Expect
   small differences from the sampling windows and CPU accounting.
2. Run a build while watching the CPU and disk charts. Switch to Processes
   and sort by CPU to find the busy compiler processes.
3. Choose 250 ms, then 2 s. Pause and check that the values stop moving.
   Use Sample once for a single update, then resume.
4. Filter by `roc` or `explorer` while new snapshots arrive. Clear the
   filter and scroll through the table.

## Automated checks

Run `roc ../../cli/windows.roc -- test --target x64mingw` here to exercise
the virtual clock, pause and resume, process sorting and filtering. The
scenario reads synthetic counters. Run `cargo test --manifest-path
host/Cargo.toml --lib telemetry` from the repository root for Windows API
checks. The roc-star target in `tests/star/correctness.roc` checks history
rollover and full-width byte comparisons.
