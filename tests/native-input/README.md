# Native input and worker scenarios

Run the scenarios on Windows from the repository root. The bundle task
builds the host and stages its link inputs.

```powershell
blueprint run bundle
cd tests/native-input
roc ../../cli/windows.roc -- test
```

On macOS or Linux, use `test --check` to check Roc source and spec syntax.

| Specs under `tests/specs/` | What they check |
|---|---|
| `input.scm`, `uncaptured.scm` | Slider keys, pointer capture, move coalescing, cancellation and removal of a surface during input. The bitmap keeps the input area stable. |
| `simulated-io.scm`, `job-draws.scm` | Load connection, process and job fixtures. Compare a worker's clock and random bytes with pinned inputs or the spec's virtual clock and random stream. |
| `sleep.scm` | A second task can finish on the same worker thread while the first sleeps. |
| `cmd.scm` | `(live-effects cmd)` runs `cmd.exe` for real, reads the output in bulk and line by line, and checks the exit code. |
| `cmd-*.scm` | Simulate exact arguments and a nonzero exit, paced output, a missing program, termination and a missing fixture. |
| `dial*.scm` | A granted endpoint without a fixture returns `Unavailable(160)`. An ungranted endpoint returns `NotGranted` even with a fixture. Neither opens a socket. |
| `stream.scm`, `stream-failure.scm` | Each update gets its own turn. Earlier updates survive a later failure. If `run!` fails before the stream starts, the page sees no updates. |
