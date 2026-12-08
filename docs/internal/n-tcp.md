# N: TCP and TLS for worker jobs

Workstream N of `wip/tcp-job-effects-and-portable-ldap-plan.md` (N1, N2,
N4, N6): `Win.Tcp`, its grant, and the host's sockets. The TLS engine (N3)
is described in `n-tls-engine.md`, and job-side clocks (N5) in
`n5-job-inputs.md`. App-facing text is in `docs/apps.adoc` ("Grant TCP
endpoints", "Open TCP connections").

## Layers

| Layer | Where | What |
|---|---|---|
| Roc API | `platform/Tcp.roc` | `ConnectProps`, `Connection` (opaque, `Wire.Sendable` on `HandleWire`, kind 24), the typed errors, and the one decoder of every host answer, with `expect`s. |
| Hosted functions | `platform/TcpHost.roc` | `connect!`, `boxed!`, `read!`, `read_line!`, `write!`, `start_tls!`, `close!`. Imported only by `Tcp.roc`, so never through `Effects.job` (D11). |
| Grant | `platform/Features.roc`, `host-policy` (`tcp.rs`, `grants.rs`) | `Win.Features.tcp({ endpoints })`, sealed in the process-wide grant table. Model: `models/tcp_policy.qnt`. |
| Shell | `host/src/effects/tcp/mod.rs` | The hosted functions, the order of checks, answer encoding, observatory records. |
| Connection | `host/src/effects/tcp/conn.rs` | Kind 24 in H's heap; every wait; connect, read, write, StartTLS, close. |
| Sockets | `host/src/effects/tcp/socket.rs`, `lookup.rs` | Overlapped Winsock on the reactor's port; `GetAddrInfoExW` bridged to it. |
| Reactor | `host/src/effects/reactor.rs` | Deadlines, and overlapped completions through `IoOp`/`IoTarget` (P's, shared with `Cmd`); N adds `OpCell`, a job's wait on one operation. |
| Pure cores | `host-net` (`conn`, `io`, `budget`, `tls`), `host-reactor` | Connection state, read bound, write chunks, budgets, the StartTLS guard, close states. |

## The order of a connect

1. The context check (`Effect::Tcp`, a task only): `WrongContext` (254).
2. Decode the request.
3. The policy, on the name as written (`Target::parse`, then
   `Policy::admits`): `NotPermitted` (253). Nothing has been looked up,
   opened or taken; a host test counts lookups, sockets and slots on the
   job's thread to prove it (`without_a_grant_nothing_is_resolved_opened_or_taken`).
4. In a spec that has not made TCP live, the simulation (T2; see "T2"
   below): the spec's fixture for the endpoint, or `NO_FIXTURE` (160).
5. A slot of kind 24, owned by the attempt and in its ledger:
   `TooManyConnections` (68) at a cap.
6. Resolve: an address as written; `localhost` as `::1` then `127.0.0.1`
   with no lookup; a name through `GetAddrInfoExW`.
7. Each address in turn, with `host-net`'s share of the budget
   (`ConnectBudget::phase_deadline`): a socket, `ConnectEx`, then
   `SO_UPDATE_CONNECT_CONTEXT`, non-blocking mode and `TCP_NODELAY`.
8. `connect_tls!`: the handshake, within what is left of the budget.

A failed connect gives its slot back at once (`conn::abandon`): it closes
what it opened and retires the slot.

## Waiting

Every wait parks the job's fiber through W's primitive. `conn::park`
registers (which marks the run, D7), optionally adds a deadline to the
reactor's heap, hands the waiter to the operation's `OpCell`, and parks.
An `OpCell` (in `reactor.rs`) records that its packet was dequeued and
fires the waiter; a waiter handed to a cell whose packet already came
fires at once, so the park returns at once.

Rule R2: nothing owned is on the job's stack across a park, since a
stopped job's fiber is deleted with no destructor run. The job holds only
the connection's token; each step resolves the token, works under the
connection's lock without waiting, and lets every `Arc` and `Vec` go
before it parks. What a connect needs across its waits (the host, the
roots, the addresses) lives in the connection. A read's bytes wait in the
connection (`stash`) while the job reserves memory for the answer, which
may also park.

At a deadline the job cancels the operation (`CancelIoEx` on that one
`OVERLAPPED`, or `GetAddrInfoExCancel`) and parks again until the
cancelled completion arrives, then answers `TimedOut`. A read that timed
out leaves the connection usable (`Connection::on_receive_timed_out`).
A certificate verdict is not cancelled: it owns nothing of the
connection's, so the job simply stops waiting for it.

## Operation memory

Sockets and lookups use the reactor's one completion mechanism, P's
`IoOp` and `IoTarget` (completion key `KEY_IO`), shared with `Cmd`'s pipes.
Each of a connection's two operations is an `Op` (`socket.rs`): an
`OpCell` and the send buffer, in an `Arc`, implementing `IoTarget`. Each
overlapped call is a fresh `IoOp` (the `OVERLAPPED`, on the host heap)
whose target is that `Op`, so the packet holds a reference on the `Op`,
and with it the buffer, until the reactor dequeues it, cancelled or not.
The target records the outcome in the cell, which wakes the job. A call
that fails at once takes its `IoOp` back itself. `CancelIoEx` names the
call in flight by the pointer the `Op` recorded; Windows only compares it
with the socket's pending calls, so a stale one matches nothing.

The reactor turns a packet's NTSTATUS into a Windows `ERROR_*` code;
`socket.rs` maps the connection codes back to the `WSAE*` codes that
`conn.rs` reads (1225 and 1234 refused, 1231 and 1232 unreachable, 121
timed out, 64 reset, 1236 aborted).

A `Lookup` is the target of its `GetAddrInfoExW` call's `IoOp`, so the
name and the result pointer Windows writes live until the packet. Windows
calls the completion routine on its own thread; the routine posts the
operation to the reactor's port with the lookup's status as the byte
count (it clears `Internal`, where Windows leaves its own status, which
the reactor would read as an NTSTATUS). So whichever of the job, the
reaper and the kernel finishes last frees the memory, and never before
the kernel is done with it (`host_reactor::ops`,
`invNoFreeBeforeCompletion`). The host test
`a_connection_stopped_mid_read_is_freed_only_after_its_completion` holds
completions on their way to their targets (a test hook in the reactor's
delivery): the slot is destroyed and the receive cancelled, but the `Op`
lives until the held completion is released.

Reads wait with a zero-byte overlapped receive, so an idle connection
holds no receive buffer, then take what arrived with a non-blocking
`recv` (64 KiB at most). Writes go out in `host-net`'s 64 KiB chunks,
each copied into the send operation's own buffer (never sent from the
job's arena), with a stop check before each.

## TLS

The connection drives N3's `TlsClient`. When it asks for validation the
request goes to a pool of its own threads (`validation_pool`), never a
worker thread, and the job parks on the verdict; nothing is received
until the verdict is in. The host test
`validation_does_not_hold_the_worker_thread` stalls validation on a pool
with one worker thread and runs another job meanwhile (local only: it
needs the OpenLDAP container). Plaintext decrypted during the handshake
is kept for the first read. Small post-handshake replies (key updates)
are sent without waiting.

## Close

`close!`, and the reaper's destructor once the handle's last reference is
gone or its owner ended: cancel what is in flight; on an established TLS
session write `close_notify` with a non-blocking send; then close.
**Departure from the plan:** after a `close_notify` the socket closes
gracefully (no linger), because an abortive close would discard the
queued alert; Windows sends it and a FIN in the background, so nothing
waits. Without a `close_notify` (plain, or a TLS send that did not go
out whole) the close is abortive. Nothing in the reaper blocks.

## Moving between jobs

Kind 24 is exclusive. A task answering with a connection moves the slot
to the page; a request carrying it moves it to the request, and its
attempts use it as a held handle (`JobRun::may_use`). The `OVERLAPPED`s,
buffers, socket and TLS session move with the slot, so the next job
carries on mid-conversation. Host tests: plain
(`a_connection_answered_by_one_job_carries_on_in_another`) and TLS
against the OpenLDAP container (local only). The sender's token answers
H's dead handle (48), which `Tcp.roc` reads as `Closed`.

## Answers and codes

Every answer is `[0]` and the payload, or a code and its payload, from
N's range (`docs/internal/allocations.adoc`): 64 `NameNotFound`, 65
`Refused`, 66 `Unreachable`, 67 connect `TimedOut`, 68
`TooManyConnections` + u64, 69 connect `Unavailable` + u32, 72 `Closed`,
73 `Truncated`, 74 `Reset`, 75 `TimedOut`, 76 `TooLarge` + u64, 77
`Unavailable` + u32, 80 `UnknownIssuer`, 81 `Expired`, 82
`NameMismatch`, 83 `HandshakeFailed` + u32, 85 `UnreadPlaintext` + u64,
86 `AlreadyTls`; and the shared 48 (dead handle), 253 `NotPermitted`,
254 `WrongContext`, and 160â€“175 from a spec's simulation
(`Unavailable(code)`). The observatory records each call as an effect of
kind 64 (connect), 65 (read), 66 (write), 67 (StartTLS) or 68 (close),
with its bytes and outcome; its waits appear as the job's `Waiting`
slices.

## Linking (D11)

The hosted functions are bound only in `TcpHost.roc`. An app that never
names `Win.Tcp` links none of the shell, so its optimised build imports
neither `secur32` nor `crypt32`. `check_linked_features!` in
`scripts/build.roc` asserts that for `starter`, `http` and `files`, and
that `tests/native-input`, which uses `Win.Tcp`, imports both and
`ws2_32`.

## T2

The spec hook sits where the plan puts it: after the policy, before
anything real (`admit` in `mod.rs`). In a spec without
`(live-effects tcp)` a granted connect is served by the spec's network
(`simulated.rs`), so a spec never opens a real socket: the slot (kind
24, as for a real connection) holds a `host_spec_io::net::SimConnection`
in place of a socket, `conn.rs`'s steps dispatch on it, and a job parks
on the simulation's clock until the transcript's `Until` or its
`io_timeout`. `Admitted` in `mod.rs` is the policy's proof the
simulation asks for. Under `record-fixtures`, an endpoint a
`tcp-fixture` names is connected to for real with a `spec::io::ConnLog`
in its slot, which `conn.rs` fills with the plaintext and the ends it
sees (`docs/internal/t1-spec-io.md`).

## Measurements

Local, release build, x64, 16 logical cores (15 worker threads), on the
reactor shared with `Cmd` (after the rebase onto P and the W/H follow-up):

- The crawl benchmark with real sockets (`blueprint run bench -- --io
  --wait socket --sizes 5000`, W1's scenario with `CRAWL_WAIT=socket`):
  5,000 jobs each open a loopback connection on port 47210 and park on a
  zero-byte read until the server sends a line to all of them at once.
  The single-wake phases measure the sleep primitive and are skipped for
  sockets. Ranges are over seven clean runs; the sleep row is one run on
  the same build.

  | wait | waiting | KiB per waiter | handles | hold CPU % | herd ms | wake p50 / p99 ms | cancel-all ms | connections after | heartbeat p99 / max ms |
  |---|---|---|---|---|---|---|---|---|---|
  | socket | 5,000 | 42.2–42.4 | +10,043 | 81–109 | 138–576 | 88–391 / 139–545 | 79.6–80.3 | 0 | 0.5–0.7 / 60–77 |
  | sleep | 5,000 | 40.2 | 0 | 102 | 100 | 41 / 82 | 63.8 | n/a | 0.75 / 70 |

  The two handles per waiter are the job's socket and the server's
  accepted one, both in this process. The socket herd's wake latency is
  mostly the server writing 5,000 lines in turn from one thread.

  Two runs went wrong and are not explained. Before the rebase, one run
  (the first after a rebuild) failed one connection and stopped. After
  it, one run (again the first after a rebuild, beside a crashed badssl
  test) hung until killed. Neither came back in nine more runs, six of
  them in a loop that would have taken every thread's stack on a hang.
  The bench prints a failed connect or read.
- 1,000 jobs stopped mid-read (half on connections they opened, half on
  connections they were sent): every job stopped and every connection
  freed in 23–26 ms; the heap's live count for kind 24 is then zero
  (`a_thousand_jobs_stopped_mid_read_leave_no_connection`, ignored in
  CI).
