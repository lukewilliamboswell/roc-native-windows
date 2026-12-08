# P: `Cmd`, running other programs

This note describes how `Win.Cmd` is built (plan section 10). The
user-facing guide is "Run other programs" in `docs/apps.adoc`. The
quoting and batch-file research is in `p-cmd-quoting.md`.

## The security position (D16)

The app author is responsible for what their app runs. A granted `Cmd`
is not confined: it can run any program, with any arguments, with the
app's full Windows identity. The platform guarantees one thing: **an app
without the `Cmd` grant cannot start a process, and does not link the
code that could.** It follows that every dependency of an app that has
the grant can run anything.

Two things are kept because they are the platform working correctly,
not policy:

- **Arguments reach the child exactly as given.** The quoting is ported
  from Rust's standard library. A batch file is refused, under every
  spelling Windows would still run as one (`p-cmd-quoting.md`).
- **Children end when the app does.** Each child is in two job objects.
  The app's job ends every child when the app's process ends, however it
  ends. The child's own job, nested inside the app's, ends one child and
  its descendants.

## Layers

| Layer | Where | What |
|---|---|---|
| Roc API | `platform/Cmd.roc` | `Command`, `Process`, `RunError`, `IoError`; the request encoder and answer decoders, with expects |
| Hosted functions | `platform/CmdHost.roc` | `roc_cmd_*`, imported only by `Cmd.roc` |
| Registration | `Features.cmd`, `FeatureHost.cmd!` | `roc_windows_register_cmd`, no payload |
| Pure core | `host/crates/host-cmd` | quoting, the batch-file rule, `PATH` names, the request wire, the environment block, the pipe buffers |
| Win32 shell | `host/src/effects/cmd.rs`, `cmd/launch.rs`, `cmd/process.rs` | admission, `CreateProcessW`, pipes, job objects, the process kind |

`host-cmd` has no `windows-sys` dependency. Its property tests check the
quoting and the pipe buffers without starting a process.

## Admission

Every hosted call checks, in order:

1. **The caller context.** Only a worker task may call (`Effect::Wait`,
   because each call may wait). A preparation and the page get 254
   `WrongContext`.
2. **The grant.** `Feature::Cmd` (24) must be in the sealed grant table,
   or the call gets 253 `NotPermitted`. A host test runs the echo fixture
   with a trace file and proves the file is never written without the
   grant.
3. **Simulation.** In a spec without `(live-effects cmd)`, the process
   simulator plays the program (`cmd/simulated.rs`, T2). Only `admit`
   makes `cmd::Admitted`, the proof `host_spec_io::process` asks for, so
   a fixture cannot grant. The shell's refusals that need no machine
   (program name, batch file, NUL argument, file argument, settings, an
   undeclared packaged file) come first; then the fixture decides,
   and a program with no fixture answers 160.

Calls on a process the job already holds check only the context: a
process exists only if the grant admitted its launch.

## Linking (D11)

`roc_cmd_*` are reached only from `Cmd.roc`, and `roc_windows_register_cmd`
only from `Features.cmd`. An app that uses neither links none of the
launcher. The process kind's table is made lazily, by the registration
or the first launch. `scripts/build.roc`'s `check_linked_features!`
asserts that the size-profile starter, http and files examples contain
none of `CreateProcessW`, `CreateJobObjectW` or `CreateNamedPipeW`. Those
functions are in kernel32, which every app imports, so the check looks
for the names, not the DLL.

## Launch (`cmd/launch.rs`)

1. **Resolve the program.** A name with a separator is a path. A bare
   name is looked up in the app's startup `PATH`, trying the name and
   then the name with `.exe` (`host_cmd::search_name`). An asset resolves
   through the catalog to `assets/<path>` beside the executable. The
   result goes through `GetFullPathNameW` (`std::path::absolute`), so the
   batch-file check sees the name Windows will act on, with trailing dots
   and spaces removed.
2. **Resolve each argument.** Text is used as is. An asset becomes its
   real path. A held file becomes its path, or the launch is refused with
   `FileArgument` (see "`arg_file`" below).
3. **Quote.** `host_cmd::prepare` refuses a batch file and builds the
   command line.
4. **Build the environment block** when `env` set anything:
   `host_cmd::env::block` merges onto the startup environment. Names are
   compared case-insensitively, the block is sorted, and hidden `=C:`
   variables are kept.
5. **Make the pipes.** Our ends are named pipes,
   `\\.\pipe\roc-cmd-<pid>-<n>`, opened overlapped with
   `FILE_FLAG_FIRST_PIPE_INSTANCE` and `PIPE_REJECT_REMOTE_CLIENTS`. The
   child's ends are opened with `CreateFileW` and are not inheritable.
   `output!`'s child reads the NUL device, so it sees the end of its
   input at once. `Discard` gives stderr the NUL device. `MergeStdout`
   gives stderr the stdout handle.
6. **Under the launch lock:** mark the child's ends inheritable, call
   `CreateProcessW`, then clear the flag again. The call uses:
   - the resolved path as `lpApplicationName`;
   - `CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT |
     EXTENDED_STARTUPINFO_PRESENT`;
   - `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`, holding exactly the child's ends;
   - `PROC_THREAD_ATTRIBUTE_JOB_LIST`, holding the app's job and then the
     child's own, so the child is in both from its first instruction.

   The handle list must name inheritable handles. Any other launch at the
   same moment would inherit them too, which is why launches are
   serialised.
7. **Associate our ends with the reactor** (`Reactor::associate`,
   completion key `KEY_IO`). The child's ends close as the launch
   returns.

Both job objects are kill-on-close. The app's job lives in a static and
is never closed, so the kernel closes it when the process ends.

## A running process (`cmd/process.rs`)

A process is an **exclusive** resource in H's heap. Its kind is 40, its
app cap is 1,024 (`TooManyProcesses`), and one attempt may hold 64. It
moves when a request or an answer carries it.

What the kernel and the reactor touch is one `Shared` on the host heap:
the process and job handles, our pipe ends, and `host_cmd::Pipes`. Each
operation in flight holds an `Arc` on it, so nothing the kernel may still
write to is freed before its completion is dequeued. An operation is a
pipe read, a write, or the exit bridge.

- **Draining.** The host reads stdout and stderr whether or not the job
  does. While a buffer has room, one overlapped `ReadFile` is posted on
  its pipe. Its completion, on the reactor thread, records the bytes and
  posts the next read. A streamed buffer holds 1 MiB. `output!` collects
  up to 16 MiB per stream, and past that the child is ended
  (`TooLarge`).
- **Exit.** A thread-pool wait on the process handle posts a packet to
  the reactor when the direct child exits. `wait!` uses this exit, not
  the job object's "no processes left" message, so it answers while a
  grandchild still runs.
- **Waiting.** A job that reads, writes or waits checks the state under
  its lock. If nothing is ready, it registers with W's wait primitive,
  checks again with the waiter in place, and parks. Any completion that
  changes the state wakes it. Nothing owned lives on the fiber across a
  park. Short answers are plain data (`Small`, `Failure`), and their
  list is reserved only after the last park (Rule R3). Output answers
  reserve their size before they take the bytes.
- **Ending.** `kill!` and the destructor call `TerminateJobObject` on the
  child's job, with exit code 1. The destructor also closes the input and
  cancels the reads in flight. It never blocks: the cancelled reads
  complete on the reactor and release their references. A process ends
  when its slot retires, which happens when Roc drops the last box, when
  the attempt's ledger retires it as the job ends however it ends, and
  when the app's process ends (the app's job).
- **D7.** `spawn!` and `output!` mark the run, so a job that started a
  program is never re-run.

`spawn!` first mints an empty slot (`roc_cmd_mint`), so Roc holds the box,
and then fills it (`roc_cmd_spawn`). A refused mint answers a box that
names no process, and `roc_cmd_spawn` answers the reason. `output!` mints
and retires a slot of its own, so a stop ends its child too.

## Decisions

- **`arg_file`.** A file a job built has no path of its own, and its
  bytes live in temporary storage. Rather than write it out, the launch
  answers `FileArgument({ index })`. A slice of a file is refused the
  same way, because a path would give the child the whole file.
- **Batch files are refused** (`BatchFile`), not quoted for `cmd.exe`
  (`p-cmd-quoting.md`).
- **`PATH`** is the app's startup `PATH`, read once. `env("PATH", ...)`
  changes the child's `PATH`, not where the platform looks for the
  program.
- **`output!`'s input** is the NUL device, so a child that reads its
  input sees the end at once. T1's simulator assumes the same.
- **`output!` waits for the streams to close.** A child that leaves a
  grandchild holding stdout keeps `output!` waiting until the grandchild
  ends. `spawn!` with `wait!` answers at the direct child's exit.
- **`kill!`'s exit code** is 1.
- **Caller context.** Cmd's calls reuse `Effect::Wait` rather than add a
  new effect class. They are admitted exactly where `sleep!` is.
- **`IoError`** is Cmd's own: `[Closed, WrongContext, Unavailable(U32)]`.
  N's TCP `IoError` was not available to share when this landed.

## Codes

These are P's ranges in `allocations.adoc`.

| Code | Meaning | Followed by |
|---|---|---|
| 112 | `NotFound` | |
| 113 | `BatchFile` | |
| 114 | `InvalidProgram` | |
| 115 | `InvalidArgument` | `u32` index |
| 116 | `TooManyProcesses` | `u64` limit |
| 117 | `TooLarge` | `u64` limit |
| 118 | `Unavailable` | `u32` Windows error, sometimes absent (read as 0) |
| 119 | `FileArgument` | `u32` index |
| 120 | `InvalidSetting` | |
| 121 | a request the host cannot read (a contract error; the Roc side crashes) | |
| 48 | `Closed` (H's) | |
| 160-175 | simulation codes, read as `Unavailable(code)` | |
| 253 | `NotPermitted` | |
| 254 | `WrongContext` | |

The feature number is 24, and the handle kind is 40.

## Tests

The host tests are in `host/src/effects/cmd/tests.rs`. They start real
children of the fixture programs in `tests/cmd-fixtures`, which are built
on first use into `host/target/cmd-fixtures`:

- **echo-args** writes its arguments NUL-separated, can report variables,
  and can write a trace file.
- **paced** writes paced lines and can flood stderr first.
- **read-stdin** echoes its input until the input closes.
- **spawn-child** starts a child of its own, then exits or stays.
- **scripts/args.ps1** is the PowerShell fixture.

The tests cover:

- no grant: nothing starts;
- wrong context;
- exact arguments;
- batch-file refusal, under five spellings with hostile arguments;
- each refusal;
- `env` keeps `SystemRoot`;
- input and output;
- the stderr flood with `Pipe`, `Discard` and `MergeStdout`;
- the documented stall, and that a stop still ends it;
- `kill!` ends one tree while another keeps running;
- `wait!` answers while a grandchild is still alive;
- `TooLarge`;
- a waiting job does not hold its thread;
- the end of a job ends its children;
- closing the app leaves no children, checked with a helper process that
  exits without cleanup.

`a_thousand_cancelled_jobs_leave_nothing` is `#[ignore]`d and runs only
locally (`cargo test -p roc-native-windows --lib a_thousand -- --ignored`).
It starts 2,000 processes.

`tests/native-input`'s `cmd.scm` runs `cmd.exe` from a task through the
whole Roc API, with `(live-effects cmd)`. The `cmd-*.scm` specs beside
it run on simulated processes: the same task with exact arguments and a
non-zero exit, paced lines on virtual time in a streaming task, a
failure to start, a kill, and a program with no fixture
(`Unavailable(160)`). `tests/cmd-ungranted` checks that a process
fixture does not stand in for the grant. The simulated host tests are
at the end of `cmd/tests.rs`.

## Not yet

- **MSI.** Installing an MSI that packages an executable and a script is
  a stop-and-ask item and has not been done.
- **ARM64 fixtures.** The `gnullvm` targets need a MinGW linker
  (`aarch64-w64-mingw32-clang`) that the toolchain does not supply.
  Because of that, the fixtures are built only for the machine's own
  target, by the tests.
