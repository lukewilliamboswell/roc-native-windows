# Native input fixture

This fixture exercises mouse capture, paced and ordinary movement, navigation
keys, mount retirement, and the native trackbar through the behavior runner.
The bitmap gives each input surface a stable client area. A third spec
checks that setup reads and carries simulated connection, process and
job-input fixtures, and that a worker task's random bytes and clocks
answer what its `job-inputs` fixture pins. A fourth shows a task's own
random stream and the spec's virtual time without a fixture. A fifth runs
a sleeping task and another on one worker thread and checks that the
second answers while the first sleeps. A sixth runs `cmd.exe` from a
task with `Win.Cmd`, to its end and then line by line, with
`(live-effects cmd)`. The `cmd-*` specs run on simulated processes:
the same task against a fixture with exact arguments and a non-zero exit,
a streaming task following paced lines on virtual time, a program that
fails to start, a program killed while it runs, and a program with no
fixture, which is unavailable. The `dial` specs open no real socket: a
granted endpoint with no fixture is unavailable, and one the grant does
not list is refused even when the spec scripts a fixture for it.
Two more follow a streaming task:
its three paced updates arrive one turn each, in order, before the end;
a stream that fails part way keeps the updates before the failure; and one
whose `run!` fails shows that it never started.

From the repository root, prepare the host with `blueprint run bundle`. Then
run the fixture from its app directory on a Windows desktop.

```sh
cd tests/native-input
roc ../../cli/windows.roc -- test
```

Use `test --check` on macOS or Linux to check the Roc source and spec syntax.
