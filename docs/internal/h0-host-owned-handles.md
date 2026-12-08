# H0: host-owned handles

Design note for workstream H of the effects-that-wait plan, written in Stage 0b
beside `w0-workers-that-wait.md`. It settles the plan's ten design points (§7)
against the code on `integration-0.3.0`, fixes the interfaces H shares with W,
and decides the bulk limits (H6). It will become a section of the architecture
guide once built.

Status: settled for building. Nothing here is built. Line references are to
`integration-0.3.0`.

## 1. What the code does today, in brief

- A handle is `EngineHost.HostHandle`, a Roc `Box(U64)`: a refcount word followed
  by the token (`abi.rs:257-268`). On the page it comes from the global allocator
  with a header flag set and its address recorded in `files.rs`'s `HANDLES`, two
  hash maps behind one global mutex (`abi.rs:270-283`, `files.rs:294-338`). Its
  token is `((id & !0xffff) << 8) | (1 << 16) | (id & 0xffff)`: kind 1 in bits
  16-23 (`files.rs:313-317`). Capacity is 512 for everything (`files.rs:22`).
- In a job, handles are a per-job `HashMap` of `Resource::{File, Builder}` with
  room for 64 (`workers.rs:27`, `:416-424`, `:440-460`). Their boxes come from the
  job's arena (`try_box_worker_handle`, `abi.rs:295-303`) and carry no flag, so a
  dropped job handle is never released until the job ends; the 64 counts dropped
  handles.
- `roc_dealloc` asks first whether the pointer is in the active job's arena
  (`abi.rs:565-574`, `preempt.rs:2305-2326`), and frees it inside the depth guard
  if so. Otherwise it reads the allocation header, and for a flagged box queues
  the token on `released` (`abi.rs:582-596`, `files.rs:326-338`). The page's
  releases are applied by `collect_released` from the effect pump
  (`effects.rs:1018`, `:1731`, `:2484`): the deferral the engine's batch rule
  needs.
- Crossing shares: a request's tokens are resolved against `HANDLES` and the job
  gets clones of the `Entry` under fresh job-local tokens; an answer's handles are
  cloned into new global tokens (`workers.rs:362-380`). An evicted job re-runs with
  the same request.
- Bulk limits disagree: Roc allows 192 handles in a request
  (`WorkerRuntime.roc:213`), the host's per-job table 64 (`workers.rs:27`, checked
  on input at `:106` and on output at `:353`, `:365`); Roc allows 16 in an answer
  (`FileInternal.roc:354`).
- `FileInternal.handle_kind` reads bits 16-23 (`FileInternal.roc:409-410`) and is
  checked against 1 in two places (`FileInternal.roc:332`, `:490`).
- Builders are kind-1 handles too, and their bytes live in the job's arena
  (`workers.rs:385-424`, `:831`). So a builder's destructor must run before the
  arena is released, which fixes the reaper's order (section 2, interface 1).

## 2. The four interfaces (shared with W0)

Fixed in Stage 0b and written down as traits in the pure crates (commit "Fix the
four seams shared by W and H as traits in the pure crates"). The same text is in
`w0-workers-that-wait.md`. If building shows one is wrong, change it in both
crates together and say so in the hand-back.

1. **The reaper** (`host_scheduler::reap`, `host_handles::reap`). One reaper
   thread in the host crate does all teardown. It has two doors:
   `Reaper<C>::hand_over(ReapOrder { attempt, cause, request_ends, claim })` for a
   claimed job, and `ReaperSignal::notify()` when a retire stack goes from empty
   to non-empty. Both are constant work, callable from any thread, never block.
   For a claimed attempt the reaper, in order: asks the reactor to cancel the
   attempt's operations (without waiting); retires every handle on the attempt's
   list still live and still its own (and the request's list if the request
   ends); releases the arena; deletes the fiber; reports `FiberEvent::Reaped`. For
   retired handles it runs each kind's `Destroy::destroy`, then frees the slot
   with its generation bumped, then wakes jobs waiting at that kind's cap.
2. **The wait primitive** (`host_reactor::wait`). `WaitPrimitive::register(deadline)
   -> WaitToken` marks the run (D7) and arms a latch; the caller starts its
   operation with the token as its key; `WaitPrimitive::park(token) -> WakeCause`
   yields. `Waker::wake(token) -> WakeOutcome` fires the latch from any thread.
   Latch: `Armed -> Parked` by the scheduler fiber's compare-and-swap after the
   switch; `Armed | Parked -> Fired(cause)` by the first of wake, deadline or stop.
   One fire per registration; a token carries a sequence number so a stale wake
   changes nothing; `park` never returns to a stopped job.
3. **The per-attempt list of a job's handles** (`host_handles::ledger`).
   `OwnerLedger` per owner: one for the request (handles it carried; survive an
   evicted, unmarked attempt) and one per attempt (handles it minted). Entries are
   `SlotRef { kind, index, generation }`. Only the job's fiber (inside a host
   call) and, after the claim, the reaper touch a list, never both, so it has no
   lock. On a stop the reaper retires each entry still live, still the owner's,
   with a matching generation.
4. **The guard around `roc_dealloc` on a worker fiber** (`host_handles::guard`).
   `DeallocGuard::without_switch(f)`: the host crate runs `f` inside
   `preempt.rs`'s depth guard (as arena frees are today), so no preemption, fiber
   switch or abandon lands inside a retire; a pending stop runs at the outermost
   tail, after. On the engine thread it is the identity. What runs inside must
   not allocate from the arena, lock, block or switch.

H uses the wait primitive only for point 7 (waiting at a cap, H7, after W lands).
Every other H change is independent of W's code.

## 3. The ten design points, settled

### Point 1. Layout

One reservation of 4 GiB of address space (`host_handles::memory`,
`RESERVATION_BYTES`), split into a 16 MiB range for each of the 256 kind numbers.
A range holds 2^20 slots of 16 bytes: Roc's refcount word, then the token Roc
reads as the box's payload. Ranges are committed in 64 KiB steps (4,096 slots) as
a kind's slots are first used; a kind nobody uses costs address space only.
Beside each kind, a metadata array indexed by slot holds the state, generation,
owner, an intrusive retire-stack link and the resource. Metadata is allocated in
chunks of 4,096 entries and published through an atomic pointer per chunk, so
readers never lock and the array never moves.

The kind's number is the offset shifted right by 24 and the index is the offset
within the range divided by 16, so recognising a slot and finding its metadata is
a subtract, a compare and two shifts. The pure core sees the range through
`SlotMemory` and is tested over an ordinary allocation.

*Why not size ranges by each kind's cap:* the shift then becomes a table lookup,
and kinds register at startup in an order the app chooses; equal ranges make the
layout a constant.

### Point 2. Tokens

`generation | kind | index`, checked on every use (`host_handles::token`):
index low 16 bits in 0-15, **kind in 16-23 as today**, index high 8 bits in
24-31, generation in 32-63. The index is 24 bits (more than the 2^20 a range
holds). Keeping the kind where it is means `FileInternal.handle_kind`
(`FileInternal.roc:410`) and the engine's view do not change: the plan expected
to move the field, and need not. Kind 0 is never a kind, so no token is 0; tokens
are unique across kinds and, with the generation, across reuse, as the engine
requires. Generations start at 1 and wrap after 2^32 reuses of one slot.

### Point 3. Recognition, and the choice: inside the guard

`roc_dealloc` checks the reservation first: `ptr - base < RESERVATION_BYTES`, one
load (the base, in a static written once at startup) and a compare, no lock. Only
if that fails does it go on to the arena check and the global allocator. Every
handle box, on the page and in a job, is a slot; `try_box_worker_handle` and
`box_handle`'s header flag, `register_handle_box`, `released_box`, `HANDLES.boxes`
and `LIVE_BOXES` all go (H2). `roc_realloc` panics on a slot (a handle box never
grows; reaching it is a bug).

**On a worker fiber the retire runs inside the host-call depth guard**, chosen
over a single atomic transition that a stop reconciles:

- Retiring is two steps: compare-and-swap the slot `Live -> Retired`, then push it
  on the kind's retire stack and notify the reaper if the stack was empty. A
  preemption between them is harmless; an **abandon** between them would leave a
  slot retired but on no stack, never destroyed and never freed.
- The guard already exists for exactly this, around arena frees
  (`preempt.rs:2318`): with `depth >= 1` the clock path refuses to switch
  (`preempt.rs:1270`), and a stop or out-of-memory fate waits for the outermost
  tail (`preempt.rs:2547-2553`), which runs after the retire returned.
- The alternative needs the stop path to find slots that are `Retired` but on no
  stack and push them itself, which means the reaper must know which retires were
  in flight on a stopped fiber: more state, and a second protocol for `loom` to
  check, to save one atomic add and one compare at the tail of each handle free.
  Handle frees are rare beside arena frees.
- The variant used is the one without the purge check
  (`host_call_on_slot::<false, _>`), as `roc_alloc`'s fast path does: a handle
  free decommits nothing.

The page side (engine thread) has no fibers and no guard; its retires go to a
pending list (point 6).

This also closes a latent hole: today a non-arena `roc_dealloc` on a worker fiber
runs `abi::release` unguarded (`abi.rs:571-575`). It is unreachable now (every
worker allocation is in the arena) and stays so: the slot check comes first and
runs guarded, and the W0 note proposes a debug assertion for anything else.

### Point 4. Kinds

A kind is one `KindSpec` (`host_handles::slot`): its number, a global cap, a
per-owner cap, `Shared` or `Exclusive`, and a byte cap for the resources' own
buffers; plus its resource type implementing `Destroy`. The declaration is made by
the feature's registration entry point (G's `roc_windows_register_<feature>`),
during the startup pass and before the grant table is sealed, so a kind the app
does not register references no destructor and its code is not linked (D11).
Files register with `files`; the probe kind (H5) is test-only, kind 2, from H's
range 2-15. Initial caps: files 4,096 global, 256 per owner (the 512 global today
was a table size, not a policy); the probe 64 and 16.

`Destroy::destroy` runs on the reaper only and must not block. A file's destroy
drops its `Arc<Mutex<File>>` share, closing the OS handle when the last share
goes; a builder's frees its buffer.

### Point 5. Deferred destruction

Dropping a live slot does three cheap things: mark it `Retired`, push it on the
kind's retire stack, and notify the reaper if the stack was empty. The stack is a
Treiber stack through the metadata's link field: many threads push, only the
reaper takes, and it takes the whole stack with one swap, so there is no ABA
problem to solve. No destructor runs inline on any thread. The reaper runs the
destructor, and only then returns the slot to the kind's free list with its
generation bumped. A slot in `Moved` state has no resource: freeing its box
returns the slot alone (no destructor).

### Point 6. The engine's batch rule

The engine requires tokens to stay valid through a batch. A page-side drop
(engine thread) therefore retires into a pending list owned by the engine thread,
not the shared stack; the list is published to the retire stacks once the batch
has been applied, at the point where `collect_released` runs today. Until then the
slot is `Retired` and cannot be freed or reused, so a token named in the batch
still resolves to the same slot (as a dead handle if the batch uses it after the
drop). Precisely, the rule covers the slots whose box the page still held when the
batch began; a token the page copied out of a box it dropped in an earlier batch
names a slot that may since have been reused, and fails the generation check
(found by `host_handles.qnt`, whose first version over-stated the rule).
Job-side drops publish at once: a job's tokens are not part of an engine batch.

### Point 7. Caps

A kind's caps count live plus retired resources, globally and per owner; moved
slots hold no resource and count against neither (they use address space, which is
ample). At a cap:

- with retirements pending, **a job** waits (H7, W's primitive): it registers a
  token on the kind's cap-waiter list and parks; the reaper wakes the oldest
  waiter each time it frees a slot of that kind. This waiting marks the run (D7),
  as every wait does.
- with none pending, or on the **page** (which cannot wait), the open answers the
  typed `AtCap` error, job effect answer code 49 (H's range 48-63).

### Point 8. A job that is stopped

Each owner keeps an `OwnerLedger` (interface 3). The attempt's ledger records
every slot minted for the attempt (opened, or received from a hosted call); it is
kept in the attempt's run part on the host heap, never in the arena. On a stop the
reaper drains it and retires each slot that is still `Live`, still owned by the
attempt and of the same generation. The generation matters: a slot the job dropped
earlier may since have been destroyed, freed and minted to another job; that
entry is `Stale` and skipped (`host_handles::ledger::StopRetire`). The ledger is
compacted when it reaches twice the per-owner cap, dropping entries whose slot is
no longer the owner's, so a job that opens and drops 10,000 handles keeps a short
list and stays under its cap (it counts live plus retired, and the reaper frees
retired slots promptly).

### Point 9. Crossing (D5), by transfer between slots

- **Exclusive kinds move.** Sending moves the resource out of the sender's slot
  into a fresh slot owned by the receiver; the sender's slot becomes `Moved`, dead
  for good: any use answers code 48 `Closed`, and freeing its box releases the slot
  only. A handle that comes back in an answer is a new handle, so the page
  replacing the old value in its state (which frees the old box) cannot destroy the
  live resource.
- **Shared kinds copy access.** Sending a file mints a fresh slot for the receiver
  on the same `Entry` (an `Arc` clone), as today's clone does; the sender's slot is
  untouched. Files stay shared.
- **Into a request.** Transfer happens at submission, under the coordinator's
  lock, in one step with the scheduler's admission check: the host first checks
  that the scheduler will accept the request, then transfers every handle
  all-or-nothing into the request's ledger, then submits. A refused request moves
  nothing. A token that appears twice in one request, or whose slot is no longer
  `Live` (moved by an earlier request in the same turn, retired, stale), refuses
  the whole request before anything moves, with a new worker job failure byte
  **24** (`HandleUnavailable`, H's range 24-31), added to `WorkFault` and
  `work_fault` in `WorkerRuntime.roc` in the same commit as the host.
- **A request cancelled after it was queued** is a stopped job (D6): its
  request's ledger is retired. The handles are not handed back; a return path is a
  follow-up (plan §18).
- **A job that is re-run.** Handles the request carried belong to the request, so
  an unmarked, evicted attempt's successor has them. Using one in a way that waits
  (a read, a write) goes through the wait primitive and so marks the run (W6). An
  attempt that drops a request-carried handle does not retire it: it stays live,
  owned by the request, until the request ends, so a re-run finds it as the first
  run did (its refcount word is reset when the next attempt is handed the slot). This refines the plan's
  "released promptly wherever dropped" for this one case.
- **Out of an answer.** The attempt's handles named in the answer move to fresh
  page-owned slots when the answer is delivered (`OwnerLedger::transferred` takes
  them off the attempt's list); what the job does not return is retired when the
  attempt ends.
- **Preparations.** A preparation's `init` may carry handles
  (`Worker.roc:373-375`). An exclusive handle there is refused at submission with
  failure byte **25** (`ExclusiveInPreparation`): a preparation may be cached and
  re-run, which a moved handle cannot survive. Shared handles are allowed as today.

### Point 10. Accounting

A slot's 16 bytes and its metadata entry sit outside the arena. A job's slots are
charged through the existing host-bytes path (`preempt::note_host_bytes`,
`preempt.rs:2067`) at mint and credited at retire, so they show in the job's
`host_peak`. A resource's own buffers (a TLS context, pipe buffers) are counted
against its kind's `resource_byte_cap`, process-wide, because they can outlive the
job that opened them by the time the reaper destroys them. Exceeding it is an
`AtCap` refusal of the open.

## 4. Bulk limits (H6)

One limit for every message, both directions, every kind: **64 handles**
(`MAX_HANDLES_PER_MESSAGE`).

- Requests: `WorkerRuntime.roc:213` refuses past 64 instead of 192, so Roc's local
  refusal (`Refused([3])`, `TooManyFiles`) and the host's check agree.
- Answers: `FileInternal.roc:354` accepts up to 64 instead of 16, matching the
  host's check on output (`workers.rs:353`, `:365`).
- `workers.rs`'s `MAX_HANDLES` (64) then means only the per-message limit. What a
  job may hold at once is each kind's per-owner cap (point 7), which counts live
  plus retired, not dropped handles.
- Exclusive kinds need no tighter message limit: a request of 64 connections moves
  64 slots in one step under the lock, and each is checked against the receiving
  request's per-owner cap before anything moves.

This is a breaking change in the edge cases (a request of 65 to 192 files is now
refused locally; an answer of 17 to 64 files is now accepted) and goes in
`unreleased.adoc`.

## 5. Order of work

- **H1** fills `host-handles` behind the interfaces: tokens, slot states, owners,
  ledgers, retire stacks and caps as a pure core over `SlotMemory`; the
  reservation and the `roc_dealloc`/`roc_realloc` hooks in the host crate. Atomics
  through one alias module that switches on `cfg(loom)`.
- **H2** moves files onto it and deletes the header flag, the box map and the
  live-box counter; every caller of `files::resolve` resolves through the heap.
- **H3** mints job boxes from the heap, keeps the per-attempt ledger, and retires
  on stop. Until W's reaper lands, H's shell provides a minimal reaper thread
  behind the same two traits; W replaces it with the shared one at integration.
- **H4** generalises the worker wire from file to handle of a kind (the places in
  plan §7). The Stage 0 read of the engine's handle wire found no engine change is
  needed (engine never reads the kind; tokens unique across kinds).
- **H5** moves exclusive kinds, with the probe kind.
- **H6** is section 4.
- **H7** waiting at a cap, after W and H are integrated.

Files H changes outside its own area, all narrow: `abi.rs` (the hooks; H owns
them), `preempt.rs` (only the `DeallocGuard` implementation, a few lines next to
`try_worker_roc_dealloc`), `workers.rs` and `worker_coordinator.rs` (resolving
tokens through the heap, the ledgers in `JobRun`, transfer at submission).

## 6. Model

`models/host_handles.qnt` names the crate `host-handles`. It covers slot states
including `Moved`, the retire split into its two guarded steps, retirement
deferred past a batch, retirement on stop by ledger with generations, transfer on
crossing (move and the duplicate and refused-request rules), and waiting at a cap.
Its action names are the crate's (`mint`, `retireMark`, `retirePush`, `batchEnd`,
`reaperDestroy`, `send`, `answer`, `stopAttempt`, `endRequest`, `evictRequeue`,
`useToken`, `waitAtCap`); a property test in the crate drives the core with them
(D30), and `loom` covers live to retired to free, the retire stack, and a stop
racing a drop.

## 7. Departures from the plan

- The kind field stays in bits 16-23, so `FileInternal.roc:410` does not change.
- Slot ranges are equal-sized (16 MiB each, 4 GiB in all) rather than sized per
  kind, so the kind is a shift.
- Two ledgers per request (the request's and the attempt's), which the plan's
  "handles a request carried belong to the request" implies but did not name.
- The bulk limit is one number, 64, for requests and answers alike.
- A request-carried handle dropped by an attempt is retired when the request
  ends, not at the drop (point 9).

## 8. As built

Building H1 changed three things the points above settled. The crate, the
model and its property test agree on the version here.

- **A drop is one step, published by the slot's owner (points 3, 5, 6).**
  `roc_dealloc` marks the slot dropped in one compare-and-swap on its state
  word, with no lock, and pushes nothing. The owner publishes the drop
  (retires the slot and pushes it on the retire stack) once nothing can
  still name it: the page after the engine's batch has been applied, as
  before; a job attempt as each hosted effect returns (not as it starts:
  Roc may free a box just before the effect that makes its handle's last
  use) and so after its answer has been read; and a stop, through the
  owner's ledger, at once. The reason is
  a rule point 6 missed, the **answer rule**: Roc frees the box of a handle
  a job returns before the host reads the answer (the token is copied into
  the answer's bytes and the value dropped), so a job-side drop published at
  once would retire a handle the answer is about to move to the page. With
  the drop one atomic step, no abandon can leave a slot half retired, and
  the guard (interface 4) is kept but no longer load-bearing. A dropped slot
  still counts against its caps until the reaper frees it.
- **One retire stack for the heap**, not one per kind: the reaper takes it
  whole and dispatches on the kind in each link.
- **A request's own slots ignore an attempt's free** (`Dropped::Kept`, a
  variant added to `host_handles::guard::Dropped`): a re-run is handed the
  same box with its refcount reset, and the request retires the slot when
  it ends (point 9, "a job that is re-run").

- **A job's builders and files stay in the job's own table.** The file
  kind's slot holds the file for the page, and a marker for a job's own
  handle: the slot gives the job's handle its token, box, caps and
  retirement, and the job's table keeps the builder (charged to the job's
  arena) or the file it finished. Publishing a job's drops forgets the
  entries of the handles that retired.
- **The transfer at admission is one added line in the coordinator.**
  `JobRequest::read` checks every handle (fault 24 for one moved, closed or
  carried twice, 25 for one given to a preparation, a resource limit past
  the request's cap) and moves nothing; `JobRequest::admit`, called under
  the coordinator's lock when the scheduler accepts the request and before
  any dispatch, moves each exclusive handle to a request-owned slot. A
  refused request moves nothing. The request's slots are retired when the
  last reference to the request drops. A request is numbered by a counter
  of its own, not by its effect id, which the engine may reuse while an
  abandoned attempt still holds the old request.
- **`KindOps` gained `check_usable`, `room_for` and `move_to`**, so the
  host can move a handle of a kind it knows only by number.
- **The wire is generalised on the host only.** A request's per-handle
  record follows the token's kind (a file's range for kind 1, nothing for
  any other), and an answer's handles of other kinds move to the page and
  reach Roc with no record. Roc still sends and decodes files only: its
  `Scope`, `decode_worker_answer` and `Outcome` were not generalised, since
  no kind but files exists in Roc yet.
- **The Roc side of H4 followed (Stage 2, shard H4-Roc/N5).** A new
  platform module, `HandleWire.roc`, holds what every kind shares: the
  wire `Scope` (where the receiving value lives, and on the way out the
  handle's request record), `Held` (a handle leaving with its record),
  `attach` for a type's encoder, `take(attachment, kind)` for its parser
  (refusing another kind), `in_job`/`on_page` for the receiving side, and
  `kind`. `FileWire` encodes to `List(Held)` and decodes from attachments;
  `WorkerRuntime`'s request props carry `handles : List(Held)` and
  `request_payload` writes each record verbatim (a file's range; nothing
  for a kind without one, as `JobRequest::read` expects); `task_answer`
  writes any handle's token; `decode_worker_answer` skips a file's
  snapshot and expects no record for any other kind, as `work_answer`
  writes; `Outcome.Reply` carries the page's handles and the reader turns
  them into attachments. `JobEffects` moved to `HandleWire` unchanged: it
  stays the file effects every job is handed, and a new kind does not
  extend it, because its feature's module calls its own hosted functions
  (D11). So a new kind (a connection, a process) is an opaque type with
  an encoder that calls `HandleWire.attach(handle, record)` and a parser
  that calls `HandleWire.take(attachment, kind)`; nothing else in the
  platform names it. `FileWire.roc`'s test-only `Probe` (kind 2, the
  host's probe kind) shows it: it travels beside a file in a request with
  no record, comes back in an answer with no snapshot, and a parser handed
  the wrong kind refuses the payload. The engine needed no change.
  `WorkFault`'s `HandleUnavailable` (24) and `ExclusiveInPreparation` (25)
  were already decoded.

The reaper is W's (`preempt.rs`): its handle thread drains the retire
stack behind `ReaperSignal`, and calls the `CapWake` hook for each kind
that freed slots.

- **Waiting at a cap (H7, point 7) is built.** "Retirements pending" is
  made exact: retired slots, on the retire stack or being destroyed, and
  for a per-owner cap the owner's own (`KindTable`'s `Refused::AtCap`
  `pending`, the model's `pendingFor`). Another owner's retirement frees
  no room under a per-owner cap, and a dropped box its owner has yet to
  publish may never be published (an answer moves it; the page's batch
  may stay open), so neither may hold a job waiting. An open that names
  no handle (`mint!`) publishes the attempt's own drops first, so they
  count. At the cap with retirements pending, `roc_task_mint` calls
  `waits::wait_for_slot`: it registers on the wait primitive (marking
  the run, D7), lists the job under the kind in `waits::CAP_WAITERS`,
  checks the cap again (a free between the refused open and the listing
  would otherwise be lost; if room is there the job fires its own latch
  and resumes at once), and parks. The reaper's `CapWake`
  (`waits::CapWaiters`) wakes every waiter of a kind after a free, as
  the model's `reaperDestroy` does; each opens again and waits again if
  it is still capped. A stopped waiter's entry is dropped at the next
  free of its kind, which is sure to come. With nothing pending, in a
  preparation, or on the page, the open is refused as before
  (`TooManyHandles` on `open!`).

## 9. New questions for the owner

- **N-H1.** Raising the global file cap from 512 to 4,096 (and 256 per job): any
  reason to keep 512?
- **N-H2.** Sending a moved or duplicate handle refuses the whole request with a
  new `WorkFault` (`HandleUnavailable`). The alternative is a contract crash on the
  Roc side, as other contract errors are. A typed fault seemed kinder because a
  page can easily hold a stale copy of a value; say if you prefer the crash.
