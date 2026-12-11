# Missing grants

The app grants only `Grants.workers`. A spec supplies a process fixture and
a simulated audio endpoint. The page and its worker still have to receive
`NotGranted` for Cmd, Pty, Serial, Hid, Sqlite, Telemetry and Audio.
The optimized build also checks that the native entry points for launching
programs, opening devices and playing audio are absent.

After `blueprint run build`, run the spec on Windows from this directory.

```sh
roc ../../cli/windows.roc -- test
```
