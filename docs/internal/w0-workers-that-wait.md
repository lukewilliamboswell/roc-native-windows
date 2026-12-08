# W0: workers that wait

Design note for workstream W of the effects-that-wait plan, written in Stage 0b
beside `h0-host-owned-handles.md`. It settles the design W2 to W7 build, against
the code on `integration-0.3.0`. It will become a section of the architecture
guide once built; until then it is the reference W's shards work from.

Status: settled for building. Nothing here is built. Measured numbers do not
exist yet; every number below is a target or a count from the code.

Where this note departs from the plan's recommended design, it says so and why
("Departures", at the end). Line references are to `integration-0.3.0`.

## 1. What the code does today, in brief

The scheduler as built is a careful design for a few dozen short, CPU-bound,
re-runnable jobs. The facts this note builds on, checked in the code:

- Two layers. `scheduler.rs` decides (admission, memory, eviction, slices) under
  the coordinator's lock, keyed by effect id. `preempt.rs`'s `WorkerPool` carries
  decisions out on fibers, keyed by pool job id, under its own lock.
  `worker_coordinator.rs` joins them and applies plans outside both locks
  (`execute_plan`, `worker_coordinator.rs:337`).
- "Parked" means waiting at the memory gate only: `YieldReason::Park { requested }`
  (`preempt.rs:1838`), `JobState::Parked` (`scheduler.rs:142`), and the one wake,
  `wake_parked_job(job_id, granted_bytes)` (`preempt.rs:3048`).
- The memory gate already has the latch a wait needs: a grant that arrives while
  the job is still switching out is stashed in `pending_park_grant`
  (`preempt.rs:3057-3067`) and consumed by the scheduler fiber after the switch
  (`preempt.rs:3860-3887`).
- An admitted job holds a slot and `max(ask, charged)` (`scheduler.rs:643`); the
  first ask is 16 MiB and the minimum budget 64 MiB (`scheduler.rs:32-34`).
  Admission is `ceil(1.5 x threads)`; the queue holds 256 (`scheduler.rs:38`).
- A stop of a job that is not running claims it: the stopper takes the run part
  under the pool lock and releases it on its own thread (`preempt.rs:3242-3378`).
  From a page cancel that is the UI thread. The fiber is queued for deletion on
  its owner thread (`preempt.rs:3270`), which deletes it at its next upkeep
  (`preempt.rs:3476-3495`, `:3764-3783`).
- Deadlines, slices and budget refresh are driven by `CoordinatorState::poll`
  from the UI pump (`worker_coordinator.rs:992-1095`).
- Fibers are created with 64 KiB committed and 8 MiB reserved
  (`preempt.rs:53-55`, `:3599-3607`). Each job's arena takes 4 MiB segments of
  one shared region of `clamp(2 x commit limit, 16 GiB, 1 TiB)`
  (`arena.rs:43`, `:61-62`, `:314-330`); debug and test builds quarantine up to
  8 GiB of it (`arena.rs:66`). An arena returns free pages only past 1 MiB free
  (`arena.rs:71`).
- On a worker fiber `roc_alloc` always takes the arena path
  (`preempt.rs:2272-2294`), and `roc_dealloc` frees an arena pointer inside the
  host-call depth guard (`preempt.rs:2305-2326`). A non-arena pointer falls
  through to `abi::release` **outside** the guard (`abi.rs:565-596`). No worker
  frees a non-arena pointer today (every worker allocation is in the arena, and
  handle boxes minted in a job come from the arena via `try_box_worker_handle`),
  so this is latent. It stops being latent the moment a handle slot lives outside
  the arena, which is why interface 4 exists.
- ARM64 is cooperative: the self-test returns `SpecCooperative`
  (`preempt.rs:1439-1443`), the TEB helpers return null (`preempt.rs:942-947`,
  `:986-990`), and the Tier 1 routine reads an x64 `CONTEXT` (`preempt.rs:1292`).

## 2. The four interfaces (shared with H0)

Fixed in Stage 0b, written down as traits in the pure crates (commit "Fix the four
seams shared by W and H as traits in the pure crates"). The same text is in
`h0-host-owned-handles.md`. If building shows one is wrong, change it in both
crates together and say so in the hand-back (plan §18, risk 21).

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

And what the scheduler asks `preempt.rs` to do (`host_scheduler::directive`):
`Directive::{Start, GrantParked, Wait { mode }, Resume, Preempt, StopRunning,
Claim}`, applied outside the scheduler's lock through `PoolControl::apply`; and
what `preempt.rs` reports, `FiberEvent::{MarkRun, EnterWait { charged }, Woken,
Reaped}`, each a scheduler transition of the same name. This one vocabulary
replaces `ReleaseActions`, `EvictVictim`, `CancelAction` and `DeadlineAction`.

*As built, and deferred:* `host_scheduler::directive` exists but nothing
uses it yet; the scheduler still returns `ReleaseActions` and the
coordinator applies them (`worker_coordinator.rs`, `apply_release` into a
`DispatchPlan`). The follow-up shard looked at adopting it and left it,
because it is not a contained refactor with no behaviour change:

- `Directive::Start { attempt, thread }` has no place for what `AdmittedJob`
  carries (the admission's `ask` and how long it waited), which the
  coordinator reports to the job; the vocabulary would have to grow first.
- `ReleaseActions` is the return type of the scheduler's public transitions
  (`complete_finish`, `finalize_decommit`, `run_release`, the `EnterWait`
  and `Ready` outcomes) and is read field by field by the scheduler's own
  tests, the property tests (`scheduler.rs`, about line 2974) and
  `wait_model.rs`. Swapping it is a change to every one of those, not a move.
- `EvictVictim`, `CancelAction` and `DeadlineAction` are applied in a fixed
  order inside `apply_release` (victims, then grants, then admissions, then
  resumes). A list of directives makes that order the producer's to keep,
  which needs its own model check before it replaces a tested path.

It should land as its own move-then-change pair once a shard owns the
coordinator and can run the scheduler model alongside: first
`ReleaseActions -> Vec<Directive>` inside the crate with the order kept,
then `PoolControl` over the pool.

## 3. Crates and the order of work

- **Move first.** `scheduler.rs` moves to `host-scheduler` unchanged, in its own
  commit, with its tests unaltered. What stays in the host crate: `BudgetSource`
  (`scheduler.rs:469-523`, the low-memory notification), `env_budget_override_mib`
  (reads the environment), and `Capacity::to_observe_record` (`observe` types).
  Visibility goes from `pub(crate)` to `pub` and nothing else changes. The
  scheduler never calls `Instant::now()` outside tests, so it is already
  clock-free; the redesign may replace `Instant` with `host_reactor::time::Nanos`.
- **Then change.** The redesign below happens in later commits on the pure side.
- `host-reactor` is new code and starts in its crate: the latch, the deadline
  heap, the operation ledger. Its shell (the completion port thread, posting,
  `CancelIoEx`, the bridges) is a module in the host crate.
- `preempt.rs` and `arena.rs` stay in the host crate (plan §4 rule 8). W changes
  them: the wait yield, smaller stacks, the arena limits, the reaper hand-off, SP-4
  fixes, ARM64 Tier 1.
- No pure crate depends on another. Each defines the small id types it needs
  (`JobId`, `AttemptKey`, ...) and the host crate maps between them; that keeps
  each seam reviewable alone and each model about one crate.

## 4. The waiting state (W2)

### 4.1 States

Admitted jobs split into the **active set** and the **waiting set**.

| State | Slot | Memory counted | Wakes on |
|---|---|---|---|
| Queued | no | input bytes (queue bound) | admission |
| Active: running or paused | yes | `max(ask, charged)` | slice, grant |
| Active: parked at the memory gate | yes | `max(ask, charged)` | grant, stop |
| Active: waiting in its slot | yes | `charged` (ask lowered to charged) | latch fire, stop |
| Waiting (detached) | no | `charged`, in the waiting pool | latch fire, stop |
| Ready (woken, detached) | no | `charged`, in the waiting pool | re-admission, stop |

"Waiting in its slot" is the fallback when the waiting set is at its cap
(section 8). It costs a slot but nothing fails and nothing deadlocks: the job is
woken by the outside world, not by another job.

### 4.2 Transitions

- **Running to waiting.** Inside a host call, with nothing owned on the host
  frame, the effect calls `register(deadline)`, starts its operation with the
  token, and calls `park(token)`. Before yielding, `park` purges the arena's free
  pages whatever the threshold says, drops unspent credit (the arena's credit and
  `pre_reserved_credit`) and notes the decommit, so `charged` is what the job
  really holds. It then yields with a new `YieldReason::Wait { token }`. On the
  scheduler fiber, under the coordinator's lock: compare-and-swap the latch
  `Armed -> Parked`. If that fails the latch fired early: resume the job at once,
  slot kept, nothing reported. If it succeeds, report `EnterWait { charged }`; the
  scheduler answers `Directive::Wait { mode }`. `Detached` frees the slot, sets the
  hold to `charged` and moves the job to the waiting pool; `InSlot` keeps the slot
  and lowers the ask to `charged`. Either way the pool phase becomes `WaitingIo`
  and the thread runs its next job.
- **Waiting to ready.** A waker (the reactor on a completion or deadline, the
  reaper at a handle cap) fires `Parked -> Fired`, then takes the coordinator's
  lock and reports `Woken`. A detached job joins the ready set; an in-slot job is
  put straight back on its thread's run queue. The latch CAS on the fiber side
  happens inside the same lock as `EnterWait`, so a waker that fires a `Parked`
  latch always finds the scheduler already told: no lost wake, and `Woken` never
  precedes `EnterWait`.
- **Ready to active.** Re-admission (section 8.3) gives the job a slot and a hold
  of `charged`, then `Directive::Resume`. A job never resumes without a slot.
- **Stop while waiting or ready.** The stopper fires `Fired(Stop)` (or finds the
  latch already fired), claims the job in constant work and hands the claim to the
  reaper. A completion that arrives later finds `Fired` and only releases its
  operation's reference.
- **Stop while still armed** (the job is running toward its park). As today: stop
  flag and `want`; after the yield the scheduler fiber sees the stop cause and
  abandons, as the `Park` branch does (`preempt.rs:3847-3859`), except that the
  teardown goes to the reaper (section 6).

### 4.3 The primitive

`host_reactor::wait`, as in section 2. It is the only way host code waits on a
job's behalf. Every waiting effect, `sleep!` first, is `register`, start, `park`.
A job waits on one thing at a time; `register` while a registration is armed is
`WaitRefused::AlreadyRegistered`, a contract error. `wait_any` is a later
addition and fits by letting one token stand for several operations.

`System.sleep!(ms)` (hosted `roc_wait_sleep`) is the proving effect: a wait with
only a deadline. It is refused outside a task: `host_policy::context::Effect`
gains a `Wait` variant permitted in `Context::Task` only, so a preparation (whose
answer must depend on its input alone) and the page get 254 `WrongContext`. It
marks the run (D7) like every waiting effect.

## 5. The reactor (W2)

One thread, `roc-reactor`, started lazily on the first registration.

- **Loop.** `GetQueuedCompletionStatusEx` with a batch of up to 64 entries and a
  timeout equal to the next deadline in the heap (or `INFINITE`). For each batch
  it takes the coordinator's lock once (W4) and processes every entry: an
  operation completion releases the operation's reference and fires its token; a
  posted wake fires its token; a posted stop or shutdown is handled; then it pops
  every expired deadline and fires those tokens with `Deadline`.
  *As built:* that timeout is whole milliseconds and the system timer rounds
  it up to its 15.6 ms tick, so the earliest deadline also arms a
  high-resolution waitable timer (`CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`),
  re-armed only when the earliest deadline changes; a `roc-reactor-timer`
  thread waits on it and posts a packet to the port. One wake then lands
  within about a millisecond (`w-bench-results.md`, "Single wakes"). The
  coarse timeout remains as a backstop, and is all there is where Windows
  lacks the high-resolution timer (before 10 1803).
- **Deadline heap.** A binary heap of `(Deadline, WaitToken)` in `host-reactor`.
  Entries are not removed on an early fire; a popped entry whose latch already
  fired is stale and ignored (one fire per registration makes that safe).
  *As built:* a stopped attempt's entry is removed when the attempt is torn
  down (`reactor::cancel`, from `RunPart::release_memory`; the model's
  `deadlineCancel`), so a cancel-heavy load does not hold entries, with the
  latch and scheduler hook they keep, until they fall due. Removal is lazy
  (skipped at the top, rebuilt once half the heap is cancelled), so the
  heap holds at most about twice its live entries. The heap
  also carries job deadlines (`timeout`) and the coordinator's periodic budget
  refresh, so neither depends on the UI pump (section 7).
- **Posting.** `PostQueuedCompletionStatus` with reserved completion keys carries
  wakes from other threads, stops, and shutdown. A wake from the reaper (a handle
  cap) is a post, so all latch fires that hand jobs to the ready set funnel
  through one thread when convenient; the `Waker` trait permits firing from any
  thread and the latch makes either safe.
- **Overlapped operations own their memory.** Each operation in flight holds a
  reference on its resource's I/O state (`OVERLAPPED`, buffers, TLS context), in
  the host heap, never in the arena or on the fiber stack. `CancelIoEx` or a close
  only requests completion; the kernel may write until the cancelled completion is
  dequeued, and only then is the operation's reference dropped. The reaper drops
  the resource's own reference. Memory is freed when both are gone
  (`host_reactor::ops`; `models/host_reactor.qnt`, `invNoFreeBeforeCompletion`).
- **Name resolution bridge.** `GetAddrInfoExW` with an `OVERLAPPED` whose event
  is waited on by a thread-pool wait (`CreateThreadpoolWait` + `SetThreadpoolWait`);
  its callback posts the operation's completion to the port. We do not use the
  completion-routine form: it would require the reactor to wait alertably, and an
  alertable reactor would also run any other APC queued to it. A stop calls
  `GetAddrInfoExCancel` on the lookup's handle; the lookup then completes with
  `WSA_E_CANCELLED`, the event fires, and the bridge posts as usual. The callback's
  context is the operation, kept alive by its reference.
- **Process exit bridge.** A thread-pool wait on the process handle, posting to
  the port. To cancel: `SetThreadpoolWait(wait, NULL, NULL)` then
  `CloseThreadpoolWait`, which returns at once and frees the wait after any
  running callback; the bridge then posts a synthetic completion so the operation
  still sees exactly one completion. `WaitForThreadpoolWaitCallbacks` is never
  called: it blocks. (Killing the process is P's decision, not the reactor's.)
- **Named pipes** (P) are overlapped handles associated with the port, like
  sockets.

The reactor's pure core (latch, heap, operation ledger) is in `host-reactor`; its
shell is a host-crate module. Its latch and cancel protocol is modelled in its own
file, `models/host_reactor.qnt`, which names the crate. W0 decided on a file of
its own (plan §4 left it open) because of the rule "one model, one crate": the
latch belongs to `host-reactor`, not `host-scheduler`. `worker_preempt.qnt` uses
the latch as single compare-and-swap steps and does not re-check its internals.

## 6. Stopping, off the UI thread (W3)

Every stop of an admitted job ends at the reaper (interface 1):

- **Not running** (paused, parked for memory, waiting, ready): the stopper, which
  may be the UI thread, claims the job under the pool lock (as today,
  `preempt.rs:3242-3287`) and calls `Reaper::hand_over`. Constant work: no arena
  release, no fiber deletion, no handle retire on the caller's thread.
- **Running**: stop flag and `want`, as today; at the outermost host-call tail the
  job abandons; the scheduler fiber hands the claim to the reaper instead of
  calling `release_memory` and `DeleteFiber` itself (`preempt.rs:4044-4076`). The
  worker thread is free again at once.
- **Fiber deletion moves to the reaper.** A claimed fiber is not running and is
  never resumed, so `DeleteFiber` from another thread is safe. Fiber-local storage
  callbacks (the C runtime's per-fiber data) then run on the reaper thread, which
  is harmless. A stopped job's fiber is never recycled (as today). A fiber that
  completes normally is still recycled on its own thread (`preempt.rs:3984-3995`);
  that is not teardown of a stopped job and costs nothing extra.
- **Cancel-all is linear.** Today each completion reruns the release procedure,
  which scans every admitted job (`run_release`, `scheduler.rs:1514`). With
  running totals and indexed maps (section 7) a completion is `O(log n)`, and the
  reaper reports completions to the scheduler in batches under one lock
  acquisition.
- **Teardown never blocks**, on any thread: the reaper requests cancels and does
  not wait for them; destructors must not block (`host_handles::slot::Destroy`).

The test that proves "no teardown on the UI thread" records the thread id of
every arena release and fiber deletion and asserts it is the reaper's.

## 7. Arena limits and smaller stacks (W2)

### 7.1 Address space

One 4 MiB segment per live job caps live jobs at the region's segment count:
4,096 at the 16 GiB floor, fewer with the debug quarantine. The options:

| Option | Verdict |
|---|---|
| Smaller segments for small jobs | Rejected. The segment header is found by masking the address with the segment size (`arena.rs:7`, `:43-44`, `MAX_ALIGN`); a second size breaks that one-instruction lookup everywhere a block is freed. |
| No segment until a job needs one | Not enough on its own. Every job allocates (its input is decoded into the arena), so a waiting job always has at least one segment. |
| **A larger region** | **Chosen.** Reserved address space costs one VAD entry, not memory. |

The region becomes `clamp(2 x commit limit, 64 GiB, 1 TiB)`: 16,384 segments at
the floor. The debug and test quarantine stays `min(region / 4, 8 GiB)`, at most
2,048 segments, leaving 14,336 at the floor in a debug build. The waiting cap
(section 8.1) is clamped so that `admission limit + waiting cap + 1,024` fits in
the segments the region can give, so the cap is reached before the region is.
The 128 TiB user address space on x64 and ARM64 makes 64 GiB unremarkable; fiber
stack reservations (8 MiB each, 80 GiB at 10,000 jobs) are separate reservations
and fit the same way.

### 7.2 Purge on wait

`park` purges the job's free pages before yielding, whatever
`PURGE_MIN_FREE_BYTES` says (`arena.rs:71` stays the threshold for purges
elsewhere). A job that allocated 300 KiB, freed it, and then waits returns those
pages. The purge runs on the job's own thread on its own arena, so it needs no
claim.

### 7.3 Smaller fiber stacks

Lower `FIBER_COMMIT_BYTES` from 64 KiB to 16 KiB as the starting point; keep the
8 MiB reservation and the 256 KiB recycle limit. W2 measures the committed stack
at a typical wait (`current_committed_stack_bytes`, sampled into
`last_stack_bytes` at every yield, `preempt.rs:2409`) across the examples and the
benchmark, and sets the constant to the measured depth rounded up to a page, never
below 8 KiB. A parked fiber's used stack is not trimmed.

### 7.4 What a waiter costs

Estimated, to be measured by W1 (O1's limit is 128 KiB): fiber stack at the wait,
16 to 32 KiB; arena segment header and the pages holding live data after the purge,
8 to 64 KiB; run part, including the boxed `XStateSave` (about 4 KiB) and the job
state, a few KiB; per-registration records, under 1 KiB. No kernel object per
waiter; one per operation in flight (a socket, an event for a lookup).

## 8. Bounds and the app-facing contract (W5)

### 8.1 Caps

- **Waiting count cap** `Cw`: default 10,000, clamped by the arena segments
  (section 7.1). A job reaching a wait when `Cw` jobs are detached waits in its
  slot (section 4.1). Nothing fails.
- **Waiting memory cap** `W = budget / 2`. A job reaching a wait whose `charged`
  would push the waiting pool past `W` waits in its slot.
- **Outstanding limit.** A submission is refused with the existing `Refused`
  (answer tag 12) when `queued + active + waiting + ready` would exceed
  `admission limit + queue bound + Cw`, or when the queue's byte bound is reached,
  and never when the queue is empty (today's rule, `scheduler.rs:875-880`). This
  is "no refusal under the declared cap": a crawler of `Cw` jobs is not refused
  for submitting them in one turn. The queue's count bound becomes
  `max(256, Cw)` so jobs queue while earlier ones move to waiting; its byte bound
  (256 MiB of request input) is unchanged.

### 8.2 Memory rules, traced at the minimum budget

Restated invariant (plan §6, made exact):

- `Σ active-set max(ask, charged) + Σ waiting-and-ready charged <= B`, unless the
  active set holds at most one job (it runs alone, as today) or the budget just
  shrank (today's `shrunk_over_budget`, cleared once it holds again).
- `Σ waiting-and-ready charged <= W = B / 2`, unless the budget just shrank.

Why `B / 2`: it leaves the active side at least `B / 2`, which at the minimum
budget (64 MiB) is 32 MiB, twice the 16 MiB first ask. So however many jobs
wait, a fresh job with the default ask always fits beside them, and the oldest
active job can always grow by evicting other active jobs.

**Re-admission on charged.** A ready job is re-admitted with `ask := charged`.
Its `charged` is already counted in the pool, so re-admission moves it from the
waiting pool to the active set without needing a byte: it needs only a slot. So
memory can never block a ready job, and a thousand small waiters cannot leave
room for none of them to resume (the deadlock the plan warned of). It then grows
through the gate like any job.

**Isolation.** An active job's memory request evicts **active-set** victims only:
cancelled `Finish` jobs first, then unmarked jobs youngest first, then marked
jobs youngest first (section 9). Victims and the protected job come from the
jobs that are running, paused or parked at the memory gate. Detached waiters,
ready jobs **and jobs waiting in their slot** are never victims. **A waiter is
never stopped for memory**, under any rule: only cancel, timeout or shutdown stop
it. An in-slot waiter that wakes is an ordinary active job again and may then be
evicted (as a marked run). A budget shrink that leaves the pool over the new
budget, or the waiting pool over the new `W` (tracked separately: the total can
fit while the waiting pool does not), makes every new wait an in-slot wait and
blocks fresh admission until it holds again; the active side still progresses
because a lone active job may run over budget.

**Progress.** The oldest active job keeps today's protection (it evicts others,
is never parked alone). Its protection is widened by one case: it may be parked
while no stop is in progress if another job waits in its slot, holding the rest of
the memory until it wakes (it is never evicted while it waits). Ready jobs are
re-admitted oldest first, ahead of fresh requests, under a quota: at most
`READY_BURST` (4) re-admissions in a row while a fresh request waits, then one
fresh admission if it fits; if the fresh request does not fit, re-admission goes
on, so the quota can never stall the ready set. Re-admission is held only while a
lone active job runs over budget: re-admitting beside it would break the budget
invariant even though re-admission adds no memory. So a herd cannot starve
fresh work and fresh work cannot starve the herd; the oldest ready job waits at
most for the ready jobs older than it plus one fresh job per burst, for slots to
free. Slots free whenever an active job finishes, waits or stops; jobs with no
timeout that compute forever can hold every slot, which starves fresh requests
today too and is what `timeout` is for.

**The traces**, at `B = 64 MiB`, `W = 32 MiB`, 11 slots, first ask 16 MiB:

1. *A thousand small waiters.* Each job is admitted at 16 MiB (four fit at
   once), allocates a little, purges and waits with `charged` of about 64 KiB:
   its hold drops from 16 MiB to 64 KiB and its slot frees. About 500 detach
   before `W` is full; the rest wait in their slots (11 at most); the remainder
   stay queued, never refused (outstanding limit). As waiters wake and finish,
   queued jobs move in. No state lacks an enabled move: a free slot plus a ready
   job always permits re-admission, and an empty active set plus a queued job
   always permits admission. Modelled as `smallWaitersAtMinimumBudgetTest`.
2. *A large CPU job beside them.* With `W` full (32 MiB) a 16 MiB CPU job is
   admitted into the active side's 32 MiB. If it grows past that it is the oldest
   active job or it parks; the oldest evicts active victims, never waiters; alone,
   it may run over. Modelled as `largeCpuJobBesideWaitersTest`.
3. *A ready herd.* All 500 wake at once: each needs only a slot; they re-admit
   oldest first, four at a time between fresh admissions; memory does not move.
   Modelled as `readyBeforeFreshUnderQuotaTest` and
   `readmitOnChargedNotFirstAskTest`.
4. *Low memory.* Budget shrinks from 512 MiB to 64 MiB with 200 MiB of waiters:
   active victims are evicted (re-runnable first) until one active job remains;
   no waiter is stopped; nothing detaches until the pool is under 32 MiB.
   Modelled as `budgetShrinkNeverStopsWaiterTest`.

### 8.3 The contract

- `Worker.Capacity` gains `waiting_io : U32`, the detached waiting and ready jobs
  (`running`, `waiting_cpu` and `waiting_memory` keep their meaning, and become
  exact, section 10). The answer grows from 37 to 41 bytes
  (`scheduler.rs:377`); a breaking change, recorded in `unreleased.adoc`.
- **Timeouts.** `Ms` keeps its ten-minute cap: it bounds a job that is expected to
  answer. A job meant to wait for hours uses `Unlimited`, which is the normal
  setting for a stream; the `Finish` backstop (ten minutes after a cancel,
  `scheduler.rs:52`) still applies to a cancelled `Finish` job, waiting or not.
  The guide says so.
- **`max_inflight`.** The engine refuses past 32 in flight by default
  (`Boot.roc:99`); an app with many waiting jobs raises it in `ProgramProps`. The
  guide gives the crawler example and says that the worker pool's own limit is the
  outstanding limit above, which is larger.
- **The contract text** (`platform/Worker.roc:9-65`) is rewritten: a task may wait
  (`sleep!`, and later connections and processes); a waiting job holds no thread
  and no slot and costs tens of KiB; preparations may not wait; a job that has
  waited is never run again from the start (D7), and may be stopped with
  `Lost(Interrupted)` when memory is short.

## 9. Jobs that cannot be re-run (D7, W6)

- **Marked runs.** The first `register` of an attempt reports
  `FiberEvent::MarkRun`. Every waiting effect registers, `sleep!` included, so the
  rule is one rule. Reading a clock or drawing random bytes does not register and
  does not mark. Using a handle the request carried marks the run only if the use
  waits (a read, a write); H's handle code calls `register` for those, so the
  marking needs no code in H.
- **Never requeued.** `reaped` with cause `Evict` requeues an unmarked attempt as
  today (`scheduler.rs:1051-1105`) and abandons a marked one with the new fault.
- **The new fault.** `WorkFault` gains `Interrupted`: "stopped for memory after a
  waiting effect; the platform does not run it again". Worker job failure byte
  **16** (W's range 16-23, `allocations.adoc`), added to `work_fault` in
  `platform/WorkerRuntime.roc:324-333` and to the host's fault codes
  (`workers.rs:28-31`) in one commit: Roc crashes on a fault byte it does not
  know.
- **Eviction prefers re-runnable victims.** Victim order becomes: cancelled
  `Finish` jobs, then unmarked jobs youngest first, then marked jobs youngest
  first. For a crawler this protects its connections from being the first to go.
- Modelled: `invMarkedNeverRequeued` and `invEvictionPrefersRerunnable` in
  `worker_scheduler.qnt`; a host test drives a marked job into eviction and checks
  the answer is `Lost(Interrupted)` and the request did not run again.

## 10. Scale and fairness (W4)

- **Running totals and indexed maps.** `reserved_bytes`, `committed_bytes`, the
  waiting pool's charge and the per-state counts become totals kept on every
  transition. Jobs live in a map by id; the protected job and the oldest ready job
  come from ordered sets by age; victim order from an ordered set by
  (marked, age); each thread's runnable set is indexed. Nothing scans every
  admitted job on an event.
- **One source of run state.** The pool's phase is authoritative: `preempt.rs`
  reports `Running`/`Paused` transitions to the scheduler's per-thread state (the
  calls that would do it exist only in tests today, `scheduler.rs:1352-1391`), so
  `Worker.Capacity`'s counts are exact.
- **Time off the UI pump.** Job deadlines and the budget refresh move to the
  reactor's deadline heap; contended slices to the existing ticker thread, which
  already sleeps until signalled. The UI pump then sleeps while only waiters
  exist.
- **Batched completions.** The reactor applies a whole
  `GetQueuedCompletionStatusEx` batch under one coordinator lock.
- **CPU and I/O fairness per thread.** Each thread alternates between ready I/O
  jobs and paused CPU jobs under a quota (`IO_BURST`, 4 resumptions, then one CPU
  slice). An I/O job that uses a full quantum without waiting is demoted to the
  CPU queue until it next waits.

### 10.1 Fiber migration (SP-4): what the code shows

`wip/worker-design.md` left SP-4 open: can a job parked at a wait resume on
another thread? Reading `preempt.rs`, migration today is **not safe**, for
concrete reasons, each fixable:

1. **Host frames cache the slot across a park.** `host_call_on_slot` reads the
   thread's control-block slot once and keeps it and `ctrl` across `f()`
   (`preempt.rs:2495-2559`). A park inside `f` (the memory gate today, the wait
   tomorrow) returns on the same frame; on another thread the tail would lower
   `depth` and test `want` on the **old** thread's control block, so the new
   thread's `depth` stays at 1 and the old thread's goes wrong. Fix: re-read the
   slot from `RunPart.worker_slot` (which the scheduler fiber sets at every
   switch-in, `preempt.rs:3658`) after any call that may park.
2. **Thread-local addresses may be cached.** `ACTIVE_JOB` and `CURRENT_SLOT` are
   `thread_local!` (`preempt.rs:1921-1924`). LLVM treats a thread-local's address
   as invariant within a function, so where `yield_to_scheduler` is inlined the
   address computed before `SwitchToFiber` can be reused after it. Fix: after a
   park, read them only through `#[inline(never)]` accessors, and check the
   release build's code for the two functions that park.
3. **The arena's debug owner check** is bound only when a job first starts
   (`preempt.rs:3619-3623`); a migrated job would trip it. Fix: rebind at every
   switch-in (`arena.rs:3847` already tests a migrated free).
4. Not a problem: deleting a fiber from another thread (section 6); the
   observatory's per-thread turn, which the scheduler fiber sets at each
   switch-in; caller context, which is read from the run part
   (`context.rs:24`).

*As built (follow-up shard, checked against the code):* none of the three
fixes has landed, and migration does not happen. The scheduler resumes a
waiter on the thread it parked on (`ResumedJob::owner_thread`; the gate
puts it on that thread's I/O queue), so the herd is balanced per thread and
SP-4 is not exercised. The three blockers stand, at their current places:
the slot and `ctrl` cached across `f()` in `host_call_on_slot`
(`preempt.rs`, about line 2673); the `thread_local!` `CURRENT_SLOT` and
`ACTIVE_JOB` (about line 1969); and `bind_to_current_thread`, called only
when a job's fiber is first created (about line 4003). The run part's
`worker_slot` is already set at every switch-in (about line 4039), which
fix 1 needs. The fixes were not made here: each is small, but they only
matter with a scheduler that resumes on another thread, the proof needs a
release-build test run outside the debug suite, and `preempt.rs` is being
changed for ARM64 Tier 1 (W7) at the same time. They should land together
with re-pinning at re-admission and the SP-4 test, as one piece of work.

**Decision.** Pinning stays for paused and memory-parked jobs. A **detached
waiter** may be re-pinned at re-admission to the least-loaded thread, because its
only host frames are the wait path's, which fixes 1 to 3 cover. W4 makes the
three fixes and proves them with the SP-4 test: in a release build, a job that
waits 1,000 times and is resumed each time on a different thread, with a canary
in its run part checked against each thread's control block after every resume.
If that test cannot be made to pass, ready jobs resume on their owner thread and
the fairness quota is per thread; the benchmark's herd numbers then say how much
balance is lost, and that is reported, not hidden.

## 11. Clock preemption on ARM64 (W7)

Tier 1 only; Tier 3 stays x64-only. As built:

- **TEB.** `x18` holds the TEB on Windows ARM64: `winnt.h` (Windows SDK
  10.0.26100.0) defines `NtCurrentTeb()` for `_M_ARM64` as `__getReg(18)`, and
  `GetCurrentFiber()` as a read of `FIELD_OFFSET(NT_TIB, FiberData)` from it. The
  TEB starts with `NT_TIB` on both architectures, and `NT_TIB` is all
  pointer-sized fields, so `StackBase` 0x08, `StackLimit` 0x10 and `FiberData`
  0x20 hold on both. `current_teb` reads `x18` (`mov {}, x18`); `current_fiber`
  and `current_committed_stack_bytes` read through `windows-sys`'s `NT_TIB`, and a
  compile-time assertion checks its offsets against those numbers on both
  targets. A host test checks the helpers against the thread's real stack and
  `ConvertThreadToFiberEx`'s fiber (run on x64 here; on ARM64 only in CI).
- **Context.** `context_pc` reads `Pc` from
  `windows_sys::Win32::System::Diagnostics::Debug::CONTEXT` on `aarch64`, so the
  layout is the crate's; a compile-time assertion checks size 0x390 and `Pc` at
  0x108 (`winnt.h`), and an x64 test checks the same on `ARM64_NT_CONTEXT`.
  `ApcCallbackData` is declared once for every architecture in
  `processthreadsapi.h`. The manifest gains the `Win32_System_Diagnostics_Debug`
  and `Win32_System_Kernel` features (the lockfile does not change).
- **Enabled** for `aarch64`: `tier1_apc_routine`, `probe_tier1_apc`,
  `deliver_tier1_slot`, `ip_in_image`, and a `queue_user_apc2` resolver that
  loads only `QueueUserAPC2`.
- **Off by default.** `ARM64_CLOCK_PREEMPTION_DEFAULT = false`. The environment
  variable `ROC_WINDOWS_ARM64_PREEMPT` overrides it: `1` on, `0` off, anything
  else keeps the default. It is read once, by the startup self-test, which then
  probes Tier 1 and falls back to `SpecCooperative` if the probe fails. Host tests
  that force Tier 1 on a pool exercise it whatever the variable says.
- **Where it runs.** O5 is settled: the hosted `windows-11-arm` CI job
  (`windows-arm-host`) runs `cargo test --workspace` with the variable set, so
  `startup_self_test_and_pe_sections` requires the probe to pass and the forced
  Tier 1 tests run. When it has passed, the default flips in its own commit.
  Until then ARM64 Tier 1 is cross-built only.
- **The docs say** what cooperative ARM64 cannot do: preempt a loop that never
  allocates, waits or calls the host; with pinned fibers such a loop can starve
  ready jobs on its thread. I/O jobs are served, since every wait yields.

## 12. Models

| Model | Names | Owns |
|---|---|---|
| `models/worker_scheduler.qnt` | crate `host-scheduler` | Admission; active, waiting and ready sets; re-admission on charged; budgets and the waiting cap; eviction and D7; the ready quota; the W5 traces. Replaces `worker_memory.qnt`. |
| `models/worker_preempt.qnt` | `host/src/effects/preempt.rs` (with `arena.rs`, `workers.rs`) | Fiber phases incl. `WaitingIo`, the depth guard, clock paths, `YieldWait`, register/yield/resume, stop-while-waiting with the claim handed to the reaper; ghosts for a lost wake and a resume without a slot. The scheduler is an oracle at the `Directive` interface. |
| `models/host_reactor.qnt` | crate `host-reactor` | The latch (one fire per registration, stale wakes), the deadline heap, operation ownership and cancel against completion. |

A property test in each crate drives it with the model's action names and asserts
its invariants (D30); `loom` covers the latch and the cancel-against-completion
race in `host-reactor`.

What the models leave to W. `worker_preempt.qnt` hands waiting and ready jobs to
the reaper, but still models a stop of a paused or memory-parked job by the old
path (claim, release, fiber deleted on the owner thread). W3 moves those stops to
the reaper too (section 6) and extends the model in the same commit.
`worker_scheduler.qnt` has two slots, so a gate never has more than one victim
candidate; the victim order is checked on a fixed four-job state
(`evictionPrefersRerunnableTest`) and by the crate's property test.

## 13. Departures from the plan's recommended design

- **In-slot waiting** is added as the fallback at the waiting caps. The plan asked
  for "a cap on waiting jobs with a typed refusal". Refusing a wait would turn a
  busy machine into failed connections; refusing at submission (the outstanding
  limit, with the existing `Refused`) is the typed refusal, and a job that is
  already running degrades to holding its slot.
- **Waiters are never stopped for memory**, a stronger rule than "say exactly when
  a waiter may be stopped". The `B / 2` carve makes it affordable.
- **The reactor's model is its own file**, by the one-model-one-crate rule.
- **The region floor rises to 64 GiB** rather than changing segment sizes.
- **Every stop goes through the reaper**, including a running job that abandons
  itself, so no worker thread does teardown either (the plan required this only
  of the UI thread).
- **Migration** is limited to detached waiters at re-admission, behind the SP-4
  test.
- **In-slot waiters are never eviction victims**, found by the scheduler model:
  making them victims would break "a waiter is never stopped for memory". The
  protected-progress invariant is widened to allow it (section 8.2).

## 14. New questions for the owner

O1 and O5 are answered. New:

- **N-W1. The outstanding limit and the queue's count bound.** Raising the queue's
  count bound to `max(256, Cw)` lets a crawler submit 10,000 jobs in a turn; the
  queue's 256 MiB byte bound still limits request input held. Acceptable, or keep
  256 and let crawlers submit in waves?
- **N-W2. The `roc_dealloc` fallback on a worker fiber is unguarded**
  (`abi.rs:571-575`). It is unreachable today; H's change makes slot frees go
  through the guard, and W proposes a debug assertion that no other non-arena
  pointer is freed on a worker fiber. Say if you would rather guard the whole
  fallback.
