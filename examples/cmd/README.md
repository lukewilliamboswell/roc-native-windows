# Run other programs

Three common ways an app runs another program with `Win.Cmd`, each from a worker task:

- **A bundled tool, as it runs.** Run tool starts `assets/progress.exe` with `spawn!`. A streaming task sends each line of its `stdout_lines` to the page as the tool prints it, and then the exit code. Stop ends the job, which ends the tool.
- **A bundled PowerShell script.** Run script gives `assets/system-report.ps1` to Windows PowerShell with `-File` and `arg_asset`, collects its output with `output!`, and lists the lines.
- **An installed program, on a file you pick.** Choose a file passes the picked file to `certutil.exe -hashfile <file> SHA256` with `arg_file`, and shows the SHA-256 digest.

The app registers `Win.Features.cmd`, so it may run any program as the user running it. Read "Run other programs" in the app guide before granting it in your own app.

- `src/main.roc` holds the three tasks and the page. `src/CmdStyle.roc` holds the appearance: Fluent's neutral greys with the Windows accent, in light or dark mode.
- `assets/` holds the tool and the script, and `assets.json` names them `progress` and `system-report`.
- `tool/progress.c` is the tool's source.
- `tests/specs/` runs each use, and Stop, on simulated processes. `tests/fixtures/` holds what each program printed.

Run the checks and the specs from the app directory, and package it as a ZIP:

```sh
roc windows.roc -- test --check
roc windows.roc -- test
roc windows.roc -- package --target x64mingw --format zip
```

From the platform checkout, substitute `../../cli/windows.roc` for `windows.roc`. The executable is named after the folder, so it builds as `cmd.exe`. It does not stand in for Windows' `cmd.exe` when an app runs `Win.Cmd.new("cmd.exe")`: the platform looks a bare name up only in the folders on the app's startup `PATH`, not in the app's own folder.

## The bundled tool

`assets/progress.exe` is built from `tool/progress.c` with the pinned Zig and is never checked in. `blueprint run check`, `build` and `test-native` build it before they use the example. To build it yourself, run this from this directory before `roc windows.roc -- build`:

```sh
zig cc -target x86_64-windows-gnu -Os -s tool/progress.c -o assets/progress.exe
```

The example ships this one x64 tool for both targets, to keep a single asset. On ARM64, Windows 11 runs it under its x64 emulation, and its output reaches the ARM64 app the same way. Windows 10 on ARM emulates only 32-bit x86, so there Run tool reports that Windows could not start the program. An app that needs a native ARM64 tool can build one with `zig cc -target aarch64-windows-gnu` and declare one asset for each target.

## Specs and fixtures

No program runs in the specs. Each `process-fixture` in `setup` scripts what its program prints, and the fixture's `wait` lines pace the tool on the spec's virtual clock, so `advance-time` shows each line in turn. `tool.scm` follows the paced lines, `stop.scm` stops the tool part way, `script.scm` lists the script's lines, and `hash.scm` hashes `tests/fixtures/notes.txt`.

The fixtures were recorded from the real programs. `everything.scm` asserts only what holds for any machine, so on Windows this command runs the tool, the script and certutil for real and writes all three fixtures:

```sh
roc windows.roc -- record-fixtures tests/specs/everything.scm
```

A recording keeps no time and no comments, and it holds what the programs really printed. After recording, add the `wait` lines back to `progress.run`, and replace the machine facts in `report.run` and the full path certutil repeats in `certutil.run`.
