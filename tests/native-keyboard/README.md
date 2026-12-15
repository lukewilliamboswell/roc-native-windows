# Keyboard checks on Windows

For Aurora and Todos, run the UI Automation probe
on an interactive Windows desktop. It sends real input, so leave the
desktop alone while it runs. From the repository root, run the following.

```powershell
blueprint run bundle
blueprint run test-accessibility -- -Mode Full
```

The [accessibility guide](../../docs/accessibility.adoc#verify-uia)
describes the checks to repeat manually. The scenario runner sends actions
directly to named controls and ignores queued desktop keyboard input.

## Legacy Todos calendar probe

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
