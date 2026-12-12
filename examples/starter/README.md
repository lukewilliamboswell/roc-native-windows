# Reading list

Add a title, then select a row and use the toolbar to mark it read or remove it. Double-click a row or press Enter to toggle its read status. Click the Title header to switch between alphabetical and entry order. The list lives in memory for the current session, while window placement is saved to local storage.

## Where to make changes

| File or directory | What it controls |
| --- | --- |
| `src/main.roc` | View, state and events |
| `src/ReadingStyle.roc` | Theme colors, title font and layout defaults |
| `logic/ReadingList.roc` | Adding, validating, toggling and removing titles. The app and both Star suites share this model. |
| `assets/` | Artwork, app icon and Crimson Text font with its license |
| `windows.json` | MSI identity, version, publisher, display name and icon |
| `tests/specs/` | Windows behaviour specs and a recording demo |
| `tests/star/` | Generated action sequences in `correctness.roc` and edit benchmarks in `perf.roc` |

## Check and package

Run these commands from the app directory. In a platform checkout,
replace `windows.roc` with `../../cli/windows.roc` throughout. The
`roc test` commands run the fixed expectations.

```sh
roc windows.roc -- test --check
roc test tests/star/correctness.roc
roc test tests/star/perf.roc
roc windows.roc -- package --target x64mingw
```

On Windows, run `roc windows.roc -- test` to execute the behaviour specs
or `roc windows.roc -- record tests/specs/demo.scm` for an animated GIF.

## Run generated tests and benchmarks

Use [roc-star](https://github.com/lukewilliamboswell/roc-star) on Windows
x64, Linux x64 or Apple Silicon macOS. The campaign generates 10,000
inputs. Each benchmark measures a full pass over 30, 60, 120, 240 and
480 titles. The four workloads add titles, reject duplicates, toggle every
title and remove every title. Each has a linear growth limit.

In PowerShell on Windows, run the suites directly without Docker.

```powershell
New-Item -ItemType Directory -Force build
roc build --fuzz tests/star/correctness.roc --output=build/reading-list.exe
roc build --debug tests/star/perf.roc --output=build/perf.exe
Push-Location build
./reading-list.exe run --runs=10000 --seed=1
./perf.exe bench
Pop-Location
```

On Linux or macOS, run the same suites from a shell.

```sh
mkdir -p build
roc build --fuzz tests/star/correctness.roc --output=build/reading-list
roc build --debug tests/star/perf.roc --output=build/perf
cd build
./reading-list run --runs=10000 --seed=1
./perf bench
```
