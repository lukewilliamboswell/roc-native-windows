# Workers that wait: the crawl benchmark

Local results of `blueprint run bench -- --io` (`scripts/bench.roc`), which
runs the host's ignored `crawl_benchmark` test
(`host/src/effects/crawl_bench.rs`) once per size. It never runs in CI
(D26). The targets are the W1 table of
`wip/tcp-job-effects-and-portable-ldap-plan.md` §6.

## What the scenario does

The harness drives the worker coordinator directly, from a thread that plays
the UI thread: it polls completions on a 16 ms heartbeat and records how late
each beat is. The jobs are Rust bodies on the real worker pool (fibers,
arenas, the scheduler, the memory gate), not Roc tasks: sockets do not exist
yet (workstream N), and `System.sleep!` has no Roc binding yet (see "What is
not measured").

1. Baseline: `cores - 1` spinning CPU jobs for one second.
2. Ramp: N waiter jobs. Each allocates 300 KiB, writes it, frees it, then
   waits until one shared instant (the herd).
3. Hold: memory per waiter (private bytes), handles, and process CPU while
   only waiters exist; then the spinners again beside the waiters.
4. Herd: every waiter wakes at once; how long until all have resumed, wake
   latency against the deadline, and spinner throughput meanwhile.
5. Cancel-all: a second batch of N waiters, cancelled from the UI thread;
   time on the UI thread, time until every job has ended, and memory after.

`CRAWL_WAIT=block` waits the only way today's host can: by blocking the
worker thread in a host call, in chunks that notice a stop. `CRAWL_WAIT=sleep`
parks the fiber on the reactor (`waits::sleep_until`, the host side of
`System.sleep!`).

Machine: 16 logical cores (15 worker threads, 23 admission slots), release
build, Windows 11 x64.

## Before: blocking waits (commit c7eaac8)

| N | refused | waiting at once | KiB / waiter | CPU-job throughput while waiting | herd resumed | wake p99 | cancel-all | heartbeat p99 / max |
|---|---|---|---|---|---|---|---|---|
| 100 | 0 | 15 | 319 | 0% | 100 | 4.0 ms | 15.6 ms | 18.3 / 22.8 ms |
| 300 | 21 | 15 | 326 | 0% (spinners refused) | 279 | 9.7 ms | 15.7 ms | 0.5 / 2.7 ms |
| 1,000 | 721 | 15 | 323 | 0% (spinners refused) | 279 | 19.4 ms | 15.8 ms | 26.0 / 42.6 ms |
| 5,000 | 4,721 | 15 | 326 | 0% (spinners refused) | 279 | 10.7 ms | 15.7 ms | 17.4 / 30.6 ms |

Today's host cannot let a job wait. Fifteen waiters fill the fifteen worker
threads; the rest of the 23 slots and the 256-request queue hold the next
264; everything after that is refused, the spinners included. While the
waiters wait, no CPU job runs at all. Each blocked waiter holds a thread and
its fiber's whole 64 KiB commit plus its arena's free pages.

## After: parked waits (`CRAWL_WAIT=sleep`, commit 9570340 and later)

| N | refused | waiting at once | KiB / waiter | idle CPU (% of a core) | CPU-job throughput while waiting / herd | herd resumed (time) | wake p50 / p99 / max | cancel-all: UI thread / until all ended | heartbeat p99 / max |
|---|---|---|---|---|---|---|---|---|---|
| 100 | 0 | 100 | 36.5 | 0.00 | 95% / (herd under one beat) | 100 | 10.1 / 10.5 / 10.5 ms | 0.1 / 16 ms | 0.5 / 1.9 ms |
| 300 | 0 | 300 | 38.9 | 0.00 | 97% / 115% | 300 (32 ms) | 8.9 / 10.8 / 16.5 ms | 0.3 / 16 ms | 0.6 / 26.3 ms |
| 1,000 | 0 | 1,000 | 40.0 | 0.00 | 100% / 97% | 1,000 (17 ms) | 12.3 / 15.3 / 16.8 ms | 0.8 / 16 ms | 0.6 / 1.9 ms |
| 3,000 | 0 | 3,000 | 39.9 | 1.55 | 99% / 94% | 3,000 (32 ms) | 20.2 / 31.0 / 32.1 ms | 2.5 / 64 ms | 0.9 / 20.3 ms |
| 5,000 | 0 | 5,000 | 40.0 | 0.00 | 115% / 122% | 5,000 (31 ms) | 22.9 / 33.5 / 33.7 ms | 3.2 / 64 ms | 2.0 / 70.8 ms |
| 10,000 | 0 | 10,000 | 39.9 | 0.00 | 100% / 77% | 10,000 (32 ms) | 20.6 / 37.9 / 38.1 ms | 5.9 / 128 ms | 0.6 / 246 ms |

Threads stay at the 15 workers plus the reactor and reaper threads at
every N; the handle count grows by one (the reactor's completion port).

How to read it:

- **Memory.** About 40 KiB per waiting job, flat in N: the fiber's 16 KiB
  initial commit plus what its stack and arena keep after the wait returns
  free pages and unspent credit. Target: at most 128 KiB. Met.
- **Idle CPU.** Process CPU over one second while only waiters exist.
  `GetProcessTimes` counts in 15.6 ms ticks, so one tick reads 1.55%; most
  runs read 0. Target: under 1%. Met, within the clock's resolution.
- **CPU-job throughput.** Spinner iterations per second against the
  spinners alone. Above 100% is noise from other load on the machine (the
  baseline second is short). Targets: 95% while waiting, 50% during the
  herd. Met at every N.
- **Wake latency.** The time from the shared deadline to each job
  resuming, for a herd of N with every worker busy. The reactor's timeout
  is whole milliseconds at the system timer's resolution (about 15.6 ms),
  which sets the floor: an idle single wake lands within one timer tick.
  The table's target (p99 at most 5 ms idle, 25 ms busy) is for one wake;
  a herd of 3,000 or more resumes within 31 to 38 ms at p99. Not met as
  written: meeting 5 ms needs a high-resolution timer on the reactor
  (`CreateWaitableTimerExW` with `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`,
  posted to the port), which is the next step for the reactor.
- **Herd.** All N resumed, none starved, in 17 to 32 ms.
- **Heartbeat.** p99 at most 2 ms. The worst beat at 5,000 is 71 ms and
  at 10,000 is 246 ms: the harness submits all N requests from its UI
  thread in one loop without beating (`ramp_ui_ms`), which a real app does
  not do in one turn. Target: p99 33 ms, worst 100 ms. Met at 5,000.
- **Cancel-all.** The UI thread spends 3.2 ms at 5,000 (a constant amount
  per stop); the reaper finishes in 64 ms; memory falls back below the
  baseline. Target: under one second at 5,000. Met.
- **Correctness.** No refusal up to 10,000; a job that waited is never
  re-run (the scheduler's property test and `complete_evict`).

## What is not measured

- These are Rust job bodies on the real pool, not Roc tasks:
  `System.sleep!` has no Roc binding yet, and sockets are workstream N.
- The log-log slope of scheduler work per event against N: the crawl
  harness does not read the observatory's work counters.
- Debug builds: the region's address space at N = 10,000 is checked only
  in release (the debug quarantine keeps released segments longer).
