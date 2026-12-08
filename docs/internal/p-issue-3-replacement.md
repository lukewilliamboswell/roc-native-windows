# Replacement text for issue #3

Written for the owner to post. Not posted.

**Title:** Run other programs from worker tasks (`Win.Cmd`)

---

## Goal

Let a Roc Windows app run other programs from its worker tasks. There
are three uses:

- a tool packaged with the app;
- a script packaged with the app, given to an interpreter on the
  machine, such as PowerShell;
- a program already installed on the machine, run on something the user
  chose.

The interactive terminal control this issue first described has moved
to a follow-up issue. It builds on the process layer described here.

## The security position

The app author is responsible for what their app runs. The platform
does not confine a granted `Cmd`: any program, any arguments, with the
app's full Windows identity. It guarantees one thing: **an app without
the grant cannot start a process, and does not link the code that
could.** It follows that every package an app with the grant depends on
can run anything too. The docs say this plainly.

Two things are kept because they are the platform working correctly,
not policy:

- **Arguments reach the child exactly as given.** The platform quotes
  them, with logic ported from Rust's standard library. It refuses to
  launch a batch file directly, under every spelling Windows would still
  run as one (trailing dots and spaces included). `cmd.exe` reads a batch
  file's arguments by its own rules, which ordinary quoting cannot make
  safe. This is the class of bug several language runtimes fixed in
  2024.
- **Children end when the app does.** Each child is in two nested job
  objects. The app's job ends every child when the app ends. The child's
  own job ends one child with its descendants.

This replaces the per-command declarations in `windows.json` from the
original proposal. Grants now live in `native` in the app's source, and
for `Cmd` the grant is the feature itself.

## API

The API is close to basic-cli's `Cmd`:

```roc
native = Win.Features.use([Win.Features.workers, Win.Features.cmd])

# A command
Win.Cmd.new("git")               # a path, or a name on the startup PATH (.exe)
Win.Cmd.asset("converter")       # a packaged program, by catalog name
    .args(["--flag"]) .arg_asset("config") .arg_file(file)
    .cwd(folder) .env("NAME", "value") .stderr(Pipe | Discard | MergeStdout)

# Run it
output! : Command => Try({ exit_code : I32, stdout : List(U8), stderr : List(U8) }, RunError)
spawn!  : Command => Try(Process, RunError)

# Process
stdout, stderr : Process -> Stream(Try(List(U8), IoError))
stdout_lines   : Process -> Stream(Try(Str, LineError))
write!, close_input!, wait!, kill!
```

`RunError` is `NotPermitted`, `WrongContext`, `NotFound`, `BatchFile`,
`InvalidProgram`, `InvalidArgument({ index })`, `FileArgument({ index })`,
`InvalidSetting`, `TooManyProcesses({ limit })`, `TooLarge({ limit })` or
`Unavailable(U32)`.

## Behaviour

- Calls run only in a worker task. A preparation and the page get
  `WrongContext`. A job that started a program is never re-run.
- `env` adds to the environment the app started with, so `SystemRoot`
  and `PATH` survive.
- `arg_file` passes a path. A file a task built has no path, and a slice
  is not a whole file, so both answer `FileArgument`.
- The host reads both output streams into a bounded buffer for each,
  whether or not the task reads. A task that reads only stdout, from a
  program that writes a lot of error output, would stall. `Discard` and
  `MergeStdout` are for that case, and the docs say so beside `spawn!`.
- A process is a handle in the host's heap. It moves when a task's
  answer carries it. Dropping it, the end of its job, and the end of the
  app each end the process tree, and none of them blocks.
- There is a per-app cap on live processes, with a typed refusal.

## Acceptance

- [ ] Without the grant, no process starts, shown by a host test. An app
  without `Cmd` links none of it, shown by the build's import check.
- [ ] The echo fixture receives spaces, quotes, backslashes and
  non-ASCII text exactly. Property tests in `host-cmd` cover quoting and
  the pipe buffers.
- [ ] Batch files are refused, tested with the hostile arguments from
  the research.
- [ ] The stderr-flood cases, and the documented stall, are tested, and
  a stop still ends the stall.
- [ ] Killing one child tree leaves another running.
- [ ] `wait!` answers while a grandchild runs.
- [ ] 1,000 cancelled jobs leave no child (local only), and closing the
  app leaves none.
- [ ] A job waiting on a process does not hold its worker thread.
- [ ] `examples/programs` shows all three uses, from an ordinary build and a
  staged ZIP. Its specs pass on simulated processes.
- [ ] The packaged executable and script install from an MSI. This needs
  a manual check.
- [ ] Native runs pass on x64 and ARM64.
