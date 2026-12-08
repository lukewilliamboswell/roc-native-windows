# T1: simulated connections and processes in specs

Status: built in the Stage 2 T1 shard, 2026-12-08, and wired into the
TCP and `Cmd` hosted functions, with the recorder, in T2. Code:
`host/crates/host-spec-io` (the pure core), `host/src/spec/io.rs` (the
carry path), `host/src/effects/tcp/simulated.rs` and
`host/src/effects/cmd/simulated.rs` (the shells), `cli/windows.roc`
(`spec_setup`, `spec_check_setup`). User docs:
`docs/spec-runner.adoc#simulate-connections-and-processes`.

## Spec forms and plan steps

| Form | Plan step |
|---|---|
| `(tcp-fixture "host" PORT "path")` | `setup-tcp-fixture host port path` |
| `(process-fixture "name" "path")` | `setup-process-fixture named name path` |
| `(process-fixture (asset "alias") "path")` | `setup-process-fixture asset alias path` |
| `(job-inputs "path")` | `setup-job-inputs path` |
| `(live-effects tcp)`, `(live-effects cmd)` | `setup-live-effects tcp`, `... cmd` |

The CLI rejects a second fixture for one target, a second `job-inputs`, a
fixture beside `live-effects` for the same effect, and absolute or `..`
paths. The host reads and parses every fixture in `read_setup`, before the
app mounts, so a bad fixture fails the spec at setup with
`path: line N: ...`, and installs the result process-wide
(`spec::io::install`); `spec::io::with` is the T2 hook. A bare
`(live-effects)` and a `demo` leave TCP and `Cmd` simulated: by default a
spec opens no socket and starts no process.

## What N and P call (T2)

Order in every hosted function: caller context (G6), then the grant
check, then, if the effect is not live in spec mode, the simulation.

- **N** (wired in T2: `host/src/effects/tcp/simulated.rs`). The TCP
  policy's admitted endpoint (`tcp::Admitted`, made only by `tcp::admit`)
  implements `host_spec_io::net::Admitted`, with the host in the policy's
  canonical form (`Host::text`); `SpecIo::setup` binds a fixture under the
  same form (`spec::io::canonical_host`). `Network::connect` returns
  `Opening::At { at, outcome }` or `Opening::Silent`; the shell takes the
  slot at once (so nothing owned waits on the fiber), then parks until
  virtual `at`, or answers `TimedOut` at the `connect_timeout` budget in
  virtual time for a later or silent answer, giving the slot back. The
  `SimConnection` is held in the same kind-24 slot as a real connection
  (`conn::State::sim`), so it is exclusive and moves between jobs like a
  real one; `conn::{read, write, start_tls, close}` dispatch on it.
  `SimConnection::{read, read_line, write, start_tls}` answer `Pending`
  with an `Until`; the job parks until `Until::Time(t)` or the
  `io_timeout` deadline (taken at the call's start), whichever first, and
  on the other `Until`s until `io_timeout` or a stop. Host tests: a
  connection moved between jobs mid-transcript, a fixture for an
  ungranted endpoint, a mismatch naming its offset, declared handshakes and
  virtual timeouts (`effects::tcp::tests`).
- **P** (wired in T2: `host/src/effects/cmd/simulated.rs`). The `Cmd`
  grant check implements `host_spec_io::process::CmdAdmitted`. `Programs::launch` takes the
  program as the app named it (`Program::Named` / `Program::Asset`), the
  arguments, the `stderr` setting and `Consumer::Stream` (`spawn!`) or
  `Consumer::Collect` (`output!`). `SimProcess::{read, write, close_input,
  wait, kill, output}` answer `ProcAnswer`. `start too-many` maps to
  `TooManyProcesses` with the host's limit.
- **Codes.** T's job-effect answers: 160 no fixture, 161 fixture
  exhausted, 162 mismatch, 163 job inputs exhausted. N's and P's Roc
  decoders read 160–175 as `Unavailable(code)`. `SimFailure::fails_spec`
  says which also fail the spec (162, 163); the runner reports the
  mismatch text, which names the fixture, connection or run, byte offset
  and fixture line.
- The simulator drives `host_net::conn::Connection` and `host_cmd::Pipes`
  themselves, so a change to those cores changes the simulation with them.

## Waiting on the simulation (T2)

A simulator that answers `Pending` parks the job through
`effects::waits::park_on_simulation(deadline)`: a waiter list beside the
reactor's, keyed by virtual millisecond. `spec::io::publish_clocks`
(each `advance-time`) calls `effects::simulation_time(mono)`, which wakes
the due waiters outside the list's lock. `None` is a wait only a stop
ends. Under real clocks (`demo`, `(live-effects time)`),
`spec::io::real_instant` turns a virtual deadline into a reactor
deadline instead. `spec::io::simulation_now` is the time the simulator
is asked at. TCP's simulation uses the same three calls.

`await-work` (`Effects::work_settled`) returns when the work is done or
when every admitted job is parked on the simulation
(`waits::parked_on_simulation` against the scheduler's waiting set, with
nothing active, queued or calling back). The count is taken before the
scheduler's lock, and any race makes the counts differ, so it errs
towards waiting.

## Job-side random and clocks (N5)

Built as described here; `n5-job-inputs.md` records how (the ordinal is
the request's `arrival_seq`; the virtual clocks reach worker threads
through a mirror in `spec::io`; `spec::io::fail` fails the spec).

The UI side's simulated entropy is a held request answered by a
`(random-bytes N fixture)` step. A job's `random_bytes!` is synchronous,
so it cannot use that model without a step per draw. In spec mode N5
must instead:

- keep a job ordinal: the worker request's issue order, which the spec's
  UI turns fix (re-runs of the same request keep it);
- answer `random_bytes!` from `spec::io::with(|io| io.inputs.for_job(n))`,
  one `Draws` per attempt, after the 65,536-byte cap;
- answer `now_ms!` and `monotonic_ms!` through `Draws::now` and
  `Draws::monotonic`, passing the existing virtual clocks
  (`Simulated::now`, `Simulated::mono`), which are what the UI side's
  `System` asks read.

The virtual clocks change only at a step, so a job's reading is fixed by
the steps before it. That plus the per-job random stream makes an NTLM
authenticate message (client challenge and session key from random bytes,
timestamp from the clock or the server's `MsvAvTimestamp`) replay byte for
byte once the recorder writes the recorded job's draws as `job-inputs`.

## Recorder rules (T2 enforces)

- `record::may_record(host, allow)`: loopback only (`localhost`,
  `127.0.0.0/8`, `::1`) unless the person names the host.
- A recorded fixture may hold only the test containers' seeded accounts.
  Code cannot tell a seeded password from a real one; the recorder's docs
  say so.
- Builders (`ConnectionRecorder`, `RunRecorder`, `JobInputs::record_*`)
  merge consecutive client writes, keep server segmentation, and write no
  real-time `wait`.
- **Process recorder (T2, built).** `record-fixtures <spec>` sets
  `ROC_WINDOWS_SPEC_RECORD_FIXTURES=1`. `SpecIo::setup` then registers
  each `process-fixture` program for recording without reading its file,
  and `cmd::start` launches those programs for real with a
  `spec::io::RunLog` hooked into the shell's `Shared`: reads as their
  completions land, writes, `close_input`, the exit bridge, and a kill
  (killed or still running → no `exit`). A start failure is recorded
  with `RunRecorder::failed`. `spec_run` writes the fixtures under
  `ROC_WINDOWS_SPEC_OUT/fixtures/` after a passing run; the CLI copies
  them to the app's paths. Other programs stay simulated (160).
- **Connection recorder (T2, built).** In the same mode `SpecIo::setup`
  registers each `tcp-fixture` endpoint (canonical name, port) for
  recording, after `record::may_record` (loopback, or a host named with
  `record-fixtures --allow-host`, which reaches the host as
  `ROC_WINDOWS_SPEC_RECORD_ALLOW`); a refusal fails the spec at that
  setup form. `tcp::admit` connects such an endpoint for real, after the
  policy, with a `spec::io::ConnLog` in the slot: `conn::write` logs the
  plaintext it sent, `conn::read`/`receive` the plaintext each receive
  took (TLS decrypted, so the fixture is written above TLS) and the
  peer's end (`clean`, `truncated` for TLS without `close_notify`,
  `reset`), `conn::start_tls` its outcome, and a failed connect its
  `connect` or `tls` outcome. Other endpoints stay simulated (160).
- **Job-input recorder (T2, built).** A `job-inputs` form in the same
  mode names where the draws go. `job_input::{random, now, monotonic}`
  note every value an attempt reads, live or simulated, by its request's
  ordinal (`SpecIo::record_draw`); a new attempt of the same request
  starts its record again. Written as a `job-inputs` fixture, it makes
  the replayed job draw the same bytes, which with the connection fixture
  makes an NTLM bind replay byte for byte.
