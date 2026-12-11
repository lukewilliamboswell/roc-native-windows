# Reading List keyboard test

The test drives the Starter example through the Windows keyboard message loop
and reads the focused HWND from the app's UI thread. It checks forward and
reverse Tab order, focus recovery when Add disables itself, and automatic
scrolling to reveal focus in a narrow window. It also opens the native
Status filter and verifies Enter and Escape close it. Run from a Windows desktop where
the probe can send keyboard input to the app at the same privilege level.

The probes send real keystrokes with `SendInput`, which go to whichever window
is in front. Before each key a probe checks that the app under test owns the
foreground window. If it does not, for example because you clicked elsewhere
or Windows refused to bring the app forward, the probe closes the app and exits
with code 90 without typing anything. Code 91 means Windows blocked the input.
Leave the desktop alone while a probe runs.

Spec scenarios do not replace these probes. The scenario runner drives
controls directly and ignores queued desktop keyboard input (see
`docs/spec-runner.adoc`), so it has no Tab or Shift+Tab traversal step and
cannot open the native drop-down or date chooser with real keys.

From the repository root, use PowerShell with Roc, Zig, and the built local
platform. Build through the launcher so it embeds the app metadata and
stages the assets.

```powershell
New-Item -ItemType Directory -Force build/native-keyboard
Push-Location examples/starter
try { roc ../../cli/windows.roc -- build --target x64mingw }
finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "Starter build failed with exit code $LASTEXITCODE" }
zig cc -target x86_64-windows-gnu -O2 tests/native-keyboard/reading-list.c -luser32 -o build/native-keyboard/probe.exe
$app = Start-Process examples/starter/build/x64mingw/starter.exe -PassThru
try {
    & build/native-keyboard/probe.exe
    if ($LASTEXITCODE -ne 0) { throw "Keyboard probe failed with exit code $LASTEXITCODE" }
} finally {
    if (!$app.WaitForExit(5000)) { $app.Kill() }
}
```

For native ARM64 use Roc's `arm64mingw` and Zig's `aarch64-windows-gnu` targets.

## Todos calendar

The calendar probe uses the same keyboard path to open the owned date chooser,
navigate across a leap-day boundary, verify a single Tab stop for the days,
and check that selecting and cancelling both return focus to the opener.

```powershell
Push-Location tests/todos-fixture
try { roc ../../cli/windows.roc -- build --target x64mingw }
finally { Pop-Location }
if ($LASTEXITCODE -ne 0) { throw "Todos build failed with exit code $LASTEXITCODE" }
zig cc -target x86_64-windows-gnu -O2 tests/native-keyboard/calendar.c -luser32 -o build/native-keyboard/calendar.exe
$app = Start-Process tests/todos-fixture/build/x64mingw/todos-fixture.exe -PassThru
try {
    & build/native-keyboard/calendar.exe
    if ($LASTEXITCODE -ne 0) { throw "Calendar probe failed with exit code $LASTEXITCODE" }
} finally {
    if (!$app.WaitForExit(5000)) { $app.Kill() }
}
```
