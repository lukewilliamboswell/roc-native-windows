# Run programs from worker tasks

The app in `src/main.roc` grants `Grants.cmd`, which lets it run any
program with the user's permissions. It also grants access to workers,
file pickers, the clipboard and single-instance activation.

| Action | What the task does |
|---|---|
| Run tool | Start `assets/progress.exe` with `spawn!`. Stream lines from `stdout_lines` to the page, then send the exit code. Stop cancels the job and ends the tool. |
| Run script | Pass `assets/system-report.ps1` to Windows PowerShell with `-File` and `arg_asset`. Collect the output with `output!`. |
| Choose a file | Pass the selected file to `certutil.exe -hashfile FILE SHA256` with `arg_file` and display its digest. |

`assets.json` gives the bundled tool and script the names `progress` and
`system-report`. `src/CmdStyle.roc` sets the light and dark themes.

## Build the tool and run the specs

`blueprint run check` and `blueprint run build` compile `tool/progress.c`
for x64. `blueprint run test-native` compiles it for the scenario target.
Git ignores the resulting `assets/progress.exe`.

To test the fixture directly, run `blueprint run bundle` in the repository
root, then run the following in `tests/cmd-app` on Windows with Zig 0.17.1
and Roc 0.1.0 on your path.

```powershell
zig cc -target x86_64-windows-gnu -Os -s tool/progress.c -o assets/progress.exe
roc ../../cli/windows.roc -- test --check
roc ../../cli/windows.roc -- test --target x64mingw
roc ../../cli/windows.roc -- package --target x64mingw --format zip
```

The launcher names the app `cmd-app.exe` after the directory. For a native
ARM64 tool, compile with `-target aarch64-windows-gnu` and pass
`--target arm64mingw` to the launcher. Windows 11 on Arm can also emulate
the x64 tool. Windows 10 on Arm cannot start it.

## Record process fixtures

Ordinary specs use `process-fixture` to simulate each program.
`tool.scm` advances virtual time through the tool's output. `stop.scm`
cancels it midway. `script.scm` checks the report and `hash.scm` checks
the digest of `tests/fixtures/notes.txt`.

`everything.scm` checks results common to the fixtures and the real
programs. The command below runs all three programs on Windows and
overwrites their fixtures if the spec passes.

```powershell
roc ../../cli/windows.roc -- record-fixtures tests/specs/everything.scm
```

The recorder omits timing and comments. Restore the `wait` lines in
`tests/fixtures/progress.run`, remove machine-specific details from
`report.run` and replace the full path in `certutil.run` before committing.
