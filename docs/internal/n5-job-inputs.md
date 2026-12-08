# N5: a worker task's clocks and random bytes

Status: built in the Stage 2 shard H4-Roc/N5, 2026-12-08. Code:
`platform/System.roc` (`random_bytes!`, `now_ms!`, `monotonic_ms!` and
their decoders), `platform/JobInputHost.roc` (the hosted declarations),
`host/src/effects/job_input.rs` (the host), `host/src/spec/io.rs` (the
simulation mirror and the spec-failure hook). User docs:
`docs/apps.adoc` ("Read time and regional settings"),
`docs/spec-runner.adoc` ("Pin a job's random bytes and clock").

## Names and numbers

From N's ranges in `allocations.adoc`:

| What | Value |
|---|---|
| Hosted functions | `roc_job_random_bytes`, `roc_job_clock_now`, `roc_job_clock_monotonic` |
| Job effect answers | 108 `TooLarge` (past 65,536 bytes), 109 `Unavailable` |

N5 takes 108 and 109 from the top of N's job-effect range (64-111), so
the TCP and TLS codes can grow from 64 without meeting them. 110 and 111
are left free. Every answer is `[0]` and the value, or one code byte:
108, 109, a T code (160-175, read as `Unavailable`), or 254
`WrongContext`.

`System.sleep!` (W, `roc_wait_sleep`) belongs beside these in `System`;
nothing here takes its name or a W code.

## Context

`host_policy::context::Effect::JobInput`, permitted in `Context::Task`
only. A preparation and the page get 254 and nothing is read. The
reason is the preparation's contract: its state must depend on its input
alone. These effects never wait, so they do not register with the wait
primitive and do not mark the run (D7, as W0 says): a job that only
reads a clock may still be evicted and re-run, and the re-run reads
afresh (in a spec, the same values again).

## Sources

- Random: `win32::crypto::random` (CNG, system-preferred RNG), the same
  call `System.secure_random` uses, under the same cap
  (`regional::MAX_RANDOM`).
- Wall clock: `regional::unix_ms(SystemTime::now())`, as the page's
  timers.
- Monotonic: milliseconds since `job_input::epoch()`, a process-wide
  `Instant`. `Effects::started`, the epoch of the page's
  `System.monotonic` marks, is now that same instant, so a `Mark` from a
  job and one from the page compare.

## Spec mode

- **Ordinal.** The request's `arrival_seq` (one-based, in the order the
  effect pump read the page's requests), copied into the attempt's
  `JobRun` when the attempt starts. A re-run is a new `JobRun` and starts
  its `Draws` again, with the same ordinal.
- **Draws.** `spec::io::with(|io| io.inputs.for_job(n))`, created at an
  attempt's first simulated read and kept in its `JobRun`
  (`Inputs::default()` if no `SpecIo` was installed).
- **Clocks.** The spec's virtual clocks live in `Simulated` on the effect
  pump. Worker threads cannot see it, so `spec::io` keeps a mirror
  (`JobSimulation`): set when the spec configures its effects, updated by
  `Simulated::advance` and the new `Simulated::set_wall_time`
  (`set-wall-time`). `(live-effects time)` and `(live-effects entropy)`
  turn the simulation off for jobs as for the page.
- **Failing the spec.** A `job-inputs` job that draws past its bytes gets
  163 (`INPUTS_EXHAUSTED`), and `spec::io::fail` records the message; the
  runner checks `spec::io::check_failure()` after each step and before
  `PASS`. T2 can use the same hook for mismatches (162).

`tests/native-input` has a `draw` task; `simulated-io.scm` checks the
values its `job-inputs` fixture pins, and `job-draws.scm` the default
stream for job 1 and the virtual clock.

## Linking (D11)

The hosted functions are declared in their own hosted module and called
only from `System.random_bytes!`, `System.now_ms!` and
`System.monotonic_ms!`. They are not fields of `Effects.job`, the record
`work_for_host!` passes into every job, which every app with a worker
entry references. What that implies:

- An optimised app that never calls them references none of the three
  symbols, so the linker need not keep their host code. This rests on
  the behaviour G0a measured (an unreferenced hosted function's host code
  is dropped at `--profile size`); it was not measured for these three,
  because they import no DLL of their own for `check_linked_features!`
  to see: CNG (`bcrypt`) is linked for the host's other uses (SHA-256,
  `secure_random`, regional seeding). So `check_linked_features!` is not
  extended, and no import library is added.
- The dev backend links every host function, as for every feature.
- Adding them to `Effects.job` instead would have tied them to every app
  with a worker and widened `JobEffects`, which `HandleWire` says no new
  feature should do.
- They need no `Win.Features` registration: like `System.secure_random`,
  they read the current process's clock and entropy and grant no
  external authority. The caller-context check is the only gate.

## `workers.rs` hunks (W owns the file)

Named so W can carry them through its rewrite:

1. `JobRequest::arrival_seq` loses `#[allow(dead_code)]`; its comment says
   the spec's draws key on it.
2. `JobRun` gains `ordinal: u64` and `draws: Option<Draws>`, initialised
   in `for_request` and cleared in `clear`.
3. `call_request_on_fiber` copies `request.arrival_seq` into the
   attempt's `JobRun` first.
4. `job_effect`, `with_job_run` and `reserve_bytes_for_list` become
   `pub(super)` so `job_input.rs` uses the same guard, attempt state and
   reservation as the file effects.
5. The test helper `answers_in` also runs `job_input::tests::answers_in`,
   so the context checks run in a real job for a preparation and a task.
