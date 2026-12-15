# Test missing grants

This fixture grants only `Grants.workers`. The app can run a job, but the
page and its worker must still receive `NotGranted` when they request Cmd,
Pty, Serial, HID, SQLite, telemetry or audio. A process fixture cannot
grant permission.

From the repository root, `blueprint run build` checks that the optimized
x64 executable omits native entry points for launching programs, opening
devices and playing audio. Then run the behaviour spec on Windows.

```powershell
cd tests/cmd-ungranted
roc ../../cli/windows.roc -- test
```
