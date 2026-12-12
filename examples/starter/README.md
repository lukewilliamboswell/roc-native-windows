# Reading list

Add a title, then select a row and use the toolbar to mark it read or remove it. Double-click a row or press Enter to toggle its read status. Click the Title header to switch between alphabetical and entry order. The list lives in memory for the current session, while window placement is saved to local storage.

- `src/main.roc` defines the view, state, and events. `src/ReadingStyle.roc` holds the theme colors, title font, and layout defaults.
- `logic/` is a Roc package with the pure reading-list decisions shared by the app and test suites.
- `assets/` holds the artwork and icon shown in the app, and the Crimson Text title font with its license.
- `windows.json` sets the MSI identity, version, and publisher, plus the name and icon shown in Windows.
- `tests/specs/` contains Win32 behaviour specs and a recording demo in `.scm` files.
- `tests/star/` contains the state-machine correctness suite (`correctness.roc`) and performance benchmark suite (`perf.roc`) over `logic.ReadingList`.

Run the checks, pure logic tests, and packaging command from the app directory:

```sh
roc windows.roc -- test --check
roc test tests/star/correctness.roc
roc test tests/star/perf.roc
roc windows.roc -- package --target x64mingw
```

On Windows x64, Linux x64 or Apple Silicon macOS, use [roc-star](https://github.com/lukewilliamboswell/roc-star) to explore action sequences and measure the cost of editing larger lists. Run these commands from the app directory.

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

On Windows, run `roc windows.roc -- test` to execute the behaviour specs or `roc windows.roc -- record tests/specs/demo.scm` for an animated GIF. From the platform checkout, substitute `../../cli/windows.roc` for `windows.roc`.
