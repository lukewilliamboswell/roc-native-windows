# R: streaming tasks

Architecture note for workstream R of the effects-that-wait plan
(`wip/tcp-job-effects-and-portable-ldap-plan.md`, section 9). It describes
what is built. The app-facing contract is in `platform/Worker.roc` and in
"Stream updates from a worker task" in `docs/apps.adoc`.

## 1. Shape

A streaming task is a worker task whose `run!` answers
`Try(Stream(Try(update, error)), error)`. The page asks for it like any
task, through one engine request; the job sends updates as it goes and
then ends.

```
page turn                host (window thread)        worker fiber (job)
---------                --------------------        ------------------
stream_resource ─ask──▶  start_kind(184)
                         streams.open(id) ──────────▶ run!(input)
                         submit job (request.stream)  pump!: Stream.next!
                                                      emitted! ─▶ roc_stream_emit
                                                        Delivery.emit
                                                        Queued: wake_pump
                                                        Held: wait_register,
                                                              arm, wait_park
◀─turn per update──────  poll: streams.take()
                           fires a parked producer
◀─turn: the end───────── poll: completion
                           streams.end(id) first,
                           then the job's answer
dispose ─cancel───────▶  streams.close(id), stop job
```

## 2. Pieces

| Piece | Where | Role |
|---|---|---|
| Delivery queue, pure | `host/crates/host-scheduler/src/stream.rs` | `Delivery`: `emit`, `arm`, `take`, `close`, `quiet`. No locks, no Win32. |
| Its model | `models/stream_delivery.qnt` | The queue, the producer's wait and the page's turns. Checked by `blueprint run test-models`. |
| Model-based test | `host/crates/host-scheduler/src/stream_model.rs` | Proptest driving `Delivery` with the model's actions, checking its invariants. |
| Host shell | `host/src/effects/streams.rs` | `Channel` (a `Delivery` and a parked producer's latch under one mutex), `Streams` (the page's open channels by effect id), and the hosted `roc_stream_emit`. |
| Effects wiring | `host/src/effects.rs` | `start_worker` (kinds 8 and 184), `poll`, `cancel`, `work_done`. |
| Job wiring | `host/src/effects/workers.rs`, `worker_coordinator.rs` | `JobRequest.stream`, `JobRun.stream`, `active_stream()`. |
| Hosted declaration | `platform/StreamHost.roc` | `emit! : List(U8) => List(U8)`. Imported only by `WorkerRuntime.roc` (D11). |
| Pull loop | `platform/WorkerRuntime.roc` | `pump!`, `stream_request`, `stream_outcome`. |
| App API | `platform/Worker.roc` | `stream`, `StreamTask`, `Frame`, `StreamError`, `Streaming`, `stream_resource`, `stream_resource_when`. |

## 3. Wire

R's allocations (`docs/internal/allocations.adoc`):

- **Service kind 184**: a streaming worker request. Payload: one keep byte
  (0 `All`, 1 `Latest`), then an ordinary worker request (kind 8's payload).
  `WorkerRuntime.check` reads the task name after the keep byte.
- **Answer tag 192**: one update, a non-final frame (`final = 0`) whose
  body is the update's `Wire` bytes. The app never sees the frame's final
  bit (stage-0 spike 3), so update vs end is the tag.
- **The end** is the job's ordinary answer (tag 10, or 7, 11, 12 as for any
  worker request), final. Its task answer's flag byte says how the stream
  ended: 0 with an empty body ran out, 1 `run!` answered `Err`
  (`NotStarted`), 5 an item was `Err` (`Failed`), and 2, 3, 4 as for a task
  (`TooDeep`, `TooManyFiles`, `NanKeys`).
- **Job effect answers 144 and 145**: `roc_stream_emit` from a job that is
  not a stream's (an internal error), and an update larger than the byte
  bound, followed by the bound as a U32 (a contract crash in the job).
  254 `WrongContext` outside a worker task.
- Worker failure codes 48–55, handle kinds 56–63 and features 32–35 are
  unused: the end needs no failure of its own, updates carry no handles,
  and streaming extends `workers`.

The request's policy is `delivery: Subscription` (a `OneShot` request is
retired by its first frame), `keep_current: Forbid` (the engine crashes on
a kept subscription), `dispose: Cancel` and `supersede: Cancel`. Each open
stream holds one engine in-flight slot until its final frame or its
disposal.

## 4. Delivery and backpressure

`Delivery` holds the queued updates, the count and bytes of the last take
the page has not yet run (`unread`), and at most one update the producer
is holding while it waits. The bound (`Limits::DEFAULT`) is 8 updates and
4 MiB across queued and unread; a single update larger than 4 MiB is
refused (145). The first update into an empty buffer is always admitted.

- `emit` (job): `Queued` wakes the pump; `Held` means the buffer is full.
  The job registers a wait (`preempt::wait_register`, which also marks the
  run, D7), then arms under the channel lock: `Sleep` stores the latch,
  `Wake` (the page took in between) fires its own latch. Then
  `wait_park`. No owned host value is on the fiber frame across the park
  (Rule R2): the update is already in the queue's `held` slot on the host
  heap.
- `take` (page, in `Effects::poll`): acknowledges the previous take, admits
  a held update if there is room now, and returns the queue. If it
  admitted one from a parked producer, the pump fires the latch outside the
  lock; the job resumes as `Fire::Delivered { was_parked: true }` reports.
- `Keep::Latest` replaces the newest queued update instead; the producer
  never waits.

`poll` runs only when the pump is idle, so a take happens after the turns
of the previous take ran: `unread` counts what the page has been handed but
not acknowledged, and memory stays within two takes. Updates go out
through `self.answer` immediately, before any completion in the same poll;
a completing stream's last updates are taken first (`streams.end`), then
its final answer. Each `answer` is its own `Event::Turn`, so each update
is its own Roc turn, in order.

`work_done` is false while any stream has an update queued, unread or
held, so a spec's `await-work` waits for the whole stream.

## 5. Lifecycle

- **Dispose or supersede**: the engine cancels the request; `cancel`
  closes the channel (dropping its updates and a parked producer's latch
  reference) and stops the job through the worker coordinator. A stop
  fires the job's latch itself, and a stopped job never returns from
  `wait_park`. What the request carried is destroyed when the request
  drops (host test with probe kind 2).
- **Refusal**: a request that cannot be submitted closes its channel
  before answering.
- **Re-runs**: the first emit marks the run, as a wait does, so a job that
  has sent an update is never re-run from the start; stopped for memory it
  answers `Lost(Interrupted)`. A job is never stopped for memory while it
  waits.
- **Admission**: a job waiting at a full buffer holds no worker thread and
  no admission slot, so open streams never starve CPU jobs (host test).

## 6. The view

`stream_resource` and `stream_resource_when` are their own configuration
of `Engine.resource` (`{ init, pending, plan, resolve }`), not `follow` or
`gather`, which treat every frame as settled (stage-0 spike 3). `resolve`
runs once per frame: an update sets `latest` and counts it; the end sets
`state`. A new input resets the record to `Open` with no updates.

## 7. Verification

| What | How |
|---|---|
| Queue invariants: bounded, in order, none lost, end last, no lost wake, one wake per wait, held only while waiting, nothing after close | `models/stream_delivery.qnt` (`blueprint run test-models`), and the proptest in `stream_model.rs` against the Rust core |
| More streams than admission slots; a CPU job starts promptly | `effects::streams::tests::more_streams_than_slots_leave_room_for_a_cpu_job` |
| A slow page makes the producer wait, with bounded memory, then all updates arrive in order before the end | `effects::streams::tests::a_slow_page_makes_the_producer_wait` |
| `Latest` never waits | `effects::streams::tests::keeping_the_latest_never_waits` |
| Disposal stops the job and destroys what it held (probe kind 2) | `effects::streams::tests::disposing_the_site_stops_the_job_and_destroys_what_it_held` |
| Three paced updates, one turn each, in order, then the end | `tests/native-input/tests/specs/stream.scm` (`roc-turn = 5`: the click and four frames) |
| Failure part way, and never started | `tests/native-input/tests/specs/stream-failure.scm` |
| Frame decoding, view record, request equality | `expect`s at the end of `platform/Worker.roc` |

The stage-0 spike (a builtin `Stream` from `run!`) is re-verified by the
native-input specs in both the `dev` and `speed` profiles on x64.

## 8. Departures from the plan

- `keep: Latest` is added (the brief allowed it if cheap); `All` is the
  default.
- The end is the job's ordinary answer with a flag byte, not a worker
  failure code; R's failure codes 48–55 stay unused.
- A stream's timeout defaults to `Unlimited`, as a task's does.
- `Stream.map` takes an effectful function, so docs and code use the
  lambda form `.map(|x| f(x))`. Whether the compiler should accept a named
  pure function there is an upstream question (stage-0 spike 2); nothing
  works around it.
