# Report snapshot memory

Freezing 500,000 numeric cells took a median peak working set of 94.02 MiB
for 100,000 rows and 5 columns on Windows x64. For 2,000 rows and 250
columns the median peak was 67.72 MiB. Both shapes reached their process
peak during the freeze. Reading the projection one row at a time kept
private memory within 0.02 MiB of the frozen baseline in each shape at
the median.

## Reproduce

From the repository root, use Roc 0.1.0 and PowerShell on Windows x64.

```powershell
New-Item -Path build -ItemType Directory -Force | Out-Null
roc build --opt=speed --specialize=no bench/report-snapshots.roc --output=build/report-snapshots.exe
./bench/report-snapshots.ps1 | Export-Csv -Path build/report-snapshots.csv
```

The script launches five fresh processes per shape, alternating the two
shapes. The program builds rows of distinct decimal amounts with the
cells in reverse column order. It freezes them, reads the projected rows
once and then collects a second projection into a list. Both passes
verify column keys, amounts, scales and the count of 500,000 cells.
The basic CLI process pauses at each checkpoint while PowerShell samples
its memory.

## Measurements

The table gives medians across those five processes in MiB. Peak is
the cumulative process peak working set through each checkpoint.
Resident is the current working set. Private is the process's current
private memory. The process includes its runtime, allocator and libraries.
These numbers exclude compilation and the PowerShell parent.

| Shape | Checkpoint | Peak | Resident | Private |
| --- | --- | ---: | ---: | ---: |
| 100,000 × 5 | Startup | 4.41 | 4.41 | 0.87 |
| | Input rows | 54.37 | 54.37 | 52.20 |
| | Frozen snapshot | 94.02 | 40.04 | 36.94 |
| | Iterated once | 94.02 | 40.04 | 36.94 |
| | Collected all projected rows | 94.02 | 89.35 | 92.16 |
| 2,000 × 250 | Startup | 4.41 | 4.41 | 0.87 |
| | Input rows | 42.89 | 42.89 | 39.39 |
| | Frozen snapshot | 67.72 | 29.43 | 27.47 |
| | Iterated once | 67.72 | 29.44 | 27.48 |
| | Collected all projected rows | 67.72 | 67.54 | 65.01 |

Retaining a projected list alongside the snapshot increased median
private memory by 55.22 MiB for the tall case and 37.53 MiB for the wide
case compared with the iteration checkpoint. A writer can avoid this
second table by consuming `snapshot.table().rows` directly.

The inputs contain short keys, repeated labels and no evidence sources.
Long text, provenance and an app that retains its original model will
change the results. This measures the pure report module in isolation.
Document generation still allocates the destination format's model and
encoded bytes.
