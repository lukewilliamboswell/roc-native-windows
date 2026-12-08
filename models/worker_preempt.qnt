// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of Roc worker preemption: carrying out
 * the scheduler's decisions on fibers and threads. The code it speaks for
 * stays in the host crate (`docs/contributing.adoc`, "Host crates"):
 * - `host/src/effects/preempt.rs` (per-thread control block, depth protocol,
 *   APC routine, Tier-3 suspend/inspect/redirect, tickless ticker, fiber
 *   phases, the wait yield, claims and the hand-off of a claim to the reaper)
 * - `host/src/effects/arena.rs` (per-job arena, credit, decommit/purge,
 *   wholesale release, observatory `LIVE_BYTES` adjustment)
 * - `host/src/effects/workers.rs` (job record: request + run parts, hosted calls)
 *
 * What this model does NOT decide (Stage 0b split, `docs/internal/
 * w0-workers-that-wait.md`):
 * - Scheduling decisions (admission, budgets, Invariant B, the protected job,
 *   victim selection, re-admission, D7 eviction preference, fairness) belong
 *   to the `host-scheduler` crate and are modelled in
 *   `models/worker_scheduler.qnt`. Here the scheduler is an ABSTRACT oracle
 *   at the interface fixed in `host/crates/host-scheduler/src/directive.rs`:
 *   `schedStart` (`Directive::Start`), the gate outcome, `schedGrantParked`
 *   (`GrantParked`), `takeControlWait`'s mode choice (`Wait`), `schedResume`
 *   (`Resume`), `schedPreempt` (`Preempt`), `schedStopRunning`
 *   (`StopRunning`) and `schedClaim` (`Claim`). Each may fire whenever its
 *   preconditions hold, so every decision the real scheduler can make is
 *   covered.
 * - The wait latch's own protocol (deadline heap, cancel against completion)
 *   belongs to the `host-reactor` crate and is modelled in
 *   `models/host_reactor.qnt`. Here each latch transition is ONE atomic
 *   compare-and-swap step (`host/crates/host-reactor/src/wait.rs`).
 *
 * Scope & Fidelity Notes:
 * - `THREADS = {1, 2}` dedicated worker threads, `JOBS = {1, 2, 3}`,
 *   `MAX_SLOTS = 2` admission slots, so a detached waiter can exist beside
 *   two slot holders. Fibers stay pinned to the thread that started them,
 *   including across a wait.
 * - Host-call exit splits `lowerDepth` and `recheckWant` into two distinct steps,
 *   and separates `claim` -> `purgeClaimed`/`reapClaimed` -> `finaliseClaim` and
 *   `t3MarkBusy` -> `t3Suspend` -> `t3InspectRedirect` -> `t3Resume` vs
 *   `threadStartExit` -> `threadFinishExit`, and `registerWait` ->
 *   `waitYield` -> `takeControlWait`, so every interleaving can be checked.
 * - A stop of a waiting or ready job is claimed in constant work and handed
 *   to the REAPER (claimer `REAPER`), which releases the arena and deletes
 *   the fiber itself: never the UI thread, never the owner thread.
 * - `lastAction` records every transition for ITF trace replay.
 */
module worker_preempt {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Dedicated Roc worker threads (`cores - 1`, separate from `pool.rs`).
  pure val THREADS: Set[int] = Set(1, 2)

  /// Job identities (`u32` effect ids); 3 jobs on 2 threads allows one thread
  /// to own a paused/parked fiber while running a different job.
  pure val JOBS: Set[int] = Set(1, 2, 3)

  /// Admission slots granted by the abstract scheduler (fewer than JOBS, so a
  /// detached waiter can coexist with a full set of slot holders).
  pure val MAX_SLOTS: int = 2

  /// The reaper thread's claimer id (distinct from `0` = external stopper and
  /// from every worker thread).
  pure val REAPER: int = 9

  /// Incremental gate reserve requests (`gate_reserve(g)`).
  pure val GATE_ASKS: Set[int] = Set(1, 2)

  /// Bound on `charged` for a granted gate request. Not a policy: it only
  /// keeps the model's state finite (the real limits live in the scheduler).
  pure val MAX_CHARGE: int = 5

  /// Input bytes held in the request part from submission until finish/abandon
  /// (kept across evictions; Section 4.6).
  pure val REQ_BYTES: int = 1

  /// Why a latch fired (`host_reactor::wait::FireCause`).
  type FireCause =
    | FireReady     // `WakeCause::Ready`
    | FireDeadline  // `WakeCause::Deadline`
    | FireStop      // a stop; the job is claimed and never resumed

  /// One registration's latch (`host_reactor::wait::LatchState`).
  type Latch =
    | LatchNone
    | Armed
    | LatchParked
    | Fired(FireCause)

  /// How a waiting job waits (`host_scheduler::directive::WaitMode`).
  type WaitMode =
    | ModeNone
    | Detached
    | InSlot

  /// Worker thread lifecycle (`ControlBlock.state`, Section 4.3).
  type ThreadState =
    | ThreadLive
    | ThreadAsleep
    | ThreadExiting
    | ThreadExited

  /// Fiber currently executing on a worker thread (`GetCurrentFiber()` / `TEB->FiberData`).
  type FiberId =
    | SchedFiber
    | JobFiber(int)

  /// Tier-3 suspend/inspect/redirect protocol phase (`ticker`, Section 4.3).
  type T3Phase =
    | T3Idle
    | T3MarkedBusy
    | T3Suspended
    | T3Inspected

  /// Job scheduling phase (Section 5.1).
  type Phase =
    | Idle
    | Queued
    | Running
    | Paused
    | Parked
    | Finished
    | Abandoned
    | Dropped
    | WaitingIo      // detached wait: owns no slot, fiber pinned to its owner
    | ReadyIo        // detached wait fired: owns no slot, needs `schedResume`
    | WaitingInSlot  // in-slot wait: keeps its slot while waiting

  /// Fine-grained execution point of an admitted job on its fiber.
  type JobPc =
    | PcNone
    | PcEnterRoc       // depth == 1, about to lower depth in `enter_roc`
    | PcRecheckWant    // depth == 0, after `lowerDepth`, before `recheckWant`
    | PcRaiseAndYield  // depth == 0, `recheckWant` saw `want`, before raising depth & yielding
    | PcInRoc          // depth == 0, executing Roc code
    | PcInHost         // depth >= 1, inside a host call (may own a resource / host lock)
    | PcAtGate         // depth == 1, ownsResource == false, inside `gate_reserve`
    | PcT3Trampoline   // depth == 0, redirected by Tier 3, before raising depth & yielding
    | PcNotRunning     // Paused or Parked at a safe point
    | PcAtWait         // depth == 1, owns nothing, latch armed, about to yield for the wait

  /// Why a running job initiated a fiber switch to the scheduler fiber.
  type YieldReason =
    | YieldNone
    | YieldWant        // `enter_roc` observed `want == true`
    | YieldClock       // APC routine or Tier-3 trampoline
    | YieldPark        // `gate_reserve` parked the job for memory
    | YieldOom         // `gate_reserve` exceeded `memory_limit`
    | YieldCancel      // `gate_reserve` abandoned a cancelled `Finish` job
    | YieldCrash       // `roc_crashed`
    | YieldFinish      // normal return from Roc call
    | YieldWait        // a waiting effect yields after `registerWait`

  /// Cross-thread claim on a `Paused` or `Parked` job (Section 4.7).
  type ClaimState =
    | ClaimNone
    | ClaimedReap(int)   // claimed by thread `t` (0 = external) to stop & release run
    | ClaimedPurge(int)  // claimed by thread `t` (0 = external) to decommit free spans

  /// Per-run arena lifecycle (Section 4.5, 4.7).
  type ArenaState =
    | ArenaNone
    | ArenaLive
    | ArenaReleased

  /// Reason a job has been marked for stop under the scheduler lock.
  type StopCause =
    | StopNone
    | StopCancel
    | StopTimeout
    | StopEvict
    | StopCrash
    | StopOom

  /// Terminal outcome fate of a request.
  type Fate =
    | FateNone
    | FateOk
    | FateCancelled
    | FateTimeout
    | FateCrash
    | FateOom

  /// Action tag for ITF trace replay (`lastAction`).
  type Action =
    | ActInit
    | ActSubmit({ job: int, finishPolicy: bool })
    | ActSchedStart({ thread: int, job: int })
    | ActEnterHost({ job: int, owns: bool })
    | ActDropLocals(int)
    | ActLowerDepth(int)
    | ActRecheckWant(int)
    | ActRaiseAndYield(int)
    | ActAllocCredit(int)
    | ActReuseFree(int)
    | ActFreeBlock(int)
    | ActTakeHostBytes(int)
    | ActGateReserve({ job: int, need: int })
    | ActGateGrant(int)
    | ActGatePark(int)
    | ActGateFail(int)
    | ActGateStop(int)
    | ActSchedGrantParked(int)
    | ActSchedStopRunning({ job: int, cause: StopCause })
    | ActSchedClaim({ job: int, cause: StopCause })
    | ActSchedPreempt(int)
    | ActRegisterWait(int)
    | ActWaitYield(int)
    | ActTakeControlWait({ thread: int, mode: WaitMode })
    | ActWake(int)
    | ActDeadlineFires(int)
    | ActSchedResume({ thread: int, job: int })
    | ActStopWaiter({ job: int, cause: StopCause })
    | ActReaperReap(int)
    | ActPurgeAtTail(int)
    | ActClaim({ claimer: int, job: int, forReap: bool })
    | ActPurgeClaimed(int)
    | ActReapClaimed(int)
    | ActFinaliseClaim(int)
    | ActRequestSlice(int)
    | ActTickerAttemptApc(int)
    | ActApcFails(int)
    | ActRefuseApc({ thread: int, ipInImage: bool })
    | ActApcSwitch(int)
    | ActTickerDisarm
    | ActT3MarkBusy(int)
    | ActT3Suspend(int)
    | ActT3InspectRedirect({ thread: int, ipInImage: bool })
    | ActT3Resume(int)
    | ActT3TrampolineSwitch(int)
    | ActTakeControl(int)
    | ActSwitchIn({ thread: int, job: int })
    | ActUpkeep(int)
    | ActDeleteFiber(int)
    | ActThreadSleep(int)
    | ActThreadWake(int)
    | ActThreadStartExit(int)
    | ActThreadFinishExit(int)
    | ActThreadRespawn(int)
    | ActCancel(int)
    | ActTimeout(int)
    | ActCrash(int)
    | ActFinish(int)

  /// Snapshot of the lock-protected fields an action updates together.
  type SchedSnap = {
    phase: int -> Phase,
    charged: int -> int,
    credit: int -> int,
    gateNeed: int -> int,
    stopRequested: int -> bool,
    stopCause: int -> StopCause,
    want: int -> bool,
    wakeSignalled: int -> bool,
    tickerArmed: bool,
  }

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  // --- 2a. Per-Thread Control Block (`ControlBlock`, Section 4.3) ----------

  /// Call-depth counter: 0 only while executing Roc code on a job fiber.
  var depth: int -> int

  /// Job id switched in on thread `t` (`0` = null / scheduler fiber running).
  var jobFiber: int -> int

  /// Lock-free signal that thread `t`'s scheduler fiber has a reason to run.
  var want: int -> bool

  /// Whether a preemption attempt (APC queued or Tier-3 redirect) is outstanding.
  var inFlight: int -> bool

  /// Whether an APC is currently queued on thread `t` awaiting kernel delivery.
  var apcQueued: int -> bool

  /// Fiber currently executing on thread `t` (`GetCurrentFiber()` / `TEB->FiberData`).
  var currentFiber: int -> FiberId

  /// True while a fiber switch from job fiber to scheduler fiber is in progress.
  var switching: int -> bool

  /// Reason the current switch-out on thread `t` was initiated.
  var yieldReason: int -> YieldReason

  /// Thread lifecycle state (`Live`, `Asleep`, `Exiting`, `Exited`).
  var tState: int -> ThreadState

  /// Wake event signalled for an idle/asleep scheduler fiber (`ControlBlock.wake`).
  var wakeSignalled: int -> bool

  /// True while the ticker is inspecting or suspending thread `t`'s handle.
  var tickerBusy: int -> bool

  /// Current Tier-3 step on thread `t`.
  var t3Phase: int -> T3Phase

  /// Whether a slice-end preemption reason is recorded for thread `t`.
  var sliceRequested: int -> bool

  /// Dead fibers belonging to thread `t` waiting for `DeleteFiber` (step 7).
  var deadFibers: int -> int

  // --- 2b. Per-Job Record (Request + Run Parts, Sections 4.1, 4.5-4.7) -----

  /// Lifecycle phase of job `j`.
  var phase: int -> Phase

  /// Worker thread that owns job `j`'s pinned fiber (`0` when not admitted).
  var ownerThread: int -> int

  /// Live fiber owner (`t` while admitted with a live fiber, `0` otherwise).
  var liveFiber: int -> int

  /// Fine-grained execution point of job `j`.
  var jobPc: int -> JobPc

  /// Where job `j` resumes when switched back in (`PcEnterRoc` or `PcInHost`).
  var resumePc: int -> JobPc

  /// Number of times job `j` was evicted and re-queued.
  var restarts: int -> int

  /// Whether job `j`'s request has been cancelled.
  var cancelled: int -> bool

  /// `on_cancel: Finish` policy fixed at request time.
  var finishPolicy: int -> bool

  /// `charged(j)`: committed + pendingDecommit + credit + reqHostBytes + runHostBytes.
  /// Changes ONLY under the scheduler lock.
  var charged: int -> int

  /// Unused memory credit held by job `j`'s arena (counts as `charged`).
  var credit: int -> int

  /// Committed bytes in job `j`'s arena (`arenaLiveBytes + arenaFreeBytes`).
  var arenaCommitted: int -> int

  /// Usable live bytes in job `j`'s arena (tracked in `obsLiveBytes`).
  var arenaLiveBytes: int -> int

  /// Free committed spans/runs in job `j`'s arena eligible for decommit/purge.
  var arenaFreeBytes: int -> int

  /// Bytes decommitted outside the lock awaiting `finaliseClaim` under the lock.
  var pendingDecommit: int -> int

  /// Host bytes owned by the request part (`REQ_BYTES` while `hasRequest`, else 0).
  var reqHostBytes: int -> int

  /// Host bytes owned by the run part (builders/buffers; 0 on exit/evict).
  var runHostBytes: int -> int

  /// Open host handles in the run part (0 on exit/evict).
  var runHandles: int -> int

  /// Bytes requested at the reserve gate (`> 0` while `PcAtGate` or `Parked`).
  var gateNeed: int -> int

  /// Cross-thread claim state on a `Paused` or `Parked` job.
  var claim: int -> ClaimState

  /// True after `purgeClaimed` or `reapClaimed` completes outside the lock.
  var claimedWorkDone: int -> bool

  /// Per-run arena state (`ArenaNone`, `ArenaLive`, `ArenaReleased`).
  var arena: int -> ArenaState

  /// Ghost release count for the current/latest run of job `j`.
  var arenaReleases: int -> int

  /// Ghost: true while a host frame on job `j` owns a Rust resource (Rule R2).
  var ownsResource: int -> bool

  /// Ghost: true while job `j` holds a host lock inside a host call.
  var holdsHostLock: int -> bool

  /// Whether a stop has been requested under the scheduler lock for job `j`.
  var stopRequested: int -> bool

  /// Cause of the pending stop on job `j`.
  var stopCause: int -> StopCause

  /// Terminal fate recorded for job `j`.
  var fate: int -> Fate

  /// Whether the immutable request part is currently allocated for job `j`.
  var hasRequest: int -> bool

  /// Ghost count of terminal outcomes delivered for the current request of `j`.
  var outcomeCount: int -> int

  // --- 2c. Wait State (`host_reactor::wait`, `WaitMode`) -------------------

  /// The current registration's latch (`LatchNone` when no wait is registered).
  var latch: int -> Latch

  /// Registration sequence number: bumped by every `registerWait`, so a late
  /// wake names an old `seq` and cannot fire a newer registration.
  var waitSeq: int -> int

  /// Ghost: how many times the latch of registration `waitSeq[j]` fired.
  var fires: int -> int

  /// Run marked as waiting by `registerWait` (the run keeps no resource across).
  var waitMarked: int -> bool

  /// How the current wait holds (or gives up) its slot.
  var waitMode: int -> WaitMode

  // --- 2d. Ticker State (Section 4.9) --------------------------------------

  /// True while the tickless ticker is armed (any thread has `want` set).
  var tickerArmed: bool

  // --- 2e. Global Ghost Observers ------------------------------------------

  /// Observatory global `LIVE_BYTES` (must equal sum of live arenas always).
  var obsLiveBytes: int

  /// Count of `QueueUserAPC2` failures (telemetry).
  var apcFailCount: int

  /// Ghost violation flags (must stay false in every reachable state).
  var unsafeSwitch: bool
  var redirectedSchedFiber: bool
  var switchWhileSwitching: bool
  var switchAtWrongDepth: bool
  var doubleArenaRelease: bool
  var usedAfterStop: bool
  var resumedClaimed: bool
  var badFiberDelete: bool
  var chargedChangedWithoutLock: bool
  var lostWake: bool
  var resumedWithoutSlot: bool
  var doubleFire: bool
  var waitingResumedAfterStop: bool
  var secondAttemptInFlight: bool
  var lateDeliveryChangedPhase: bool
  var usedExitedHandle: bool

  /// Ghost counter: host-call exits into `PcInRoc` that missed an active `want`.
  var tailExitsWhileWant: int

  /// Label of the last action taken (for ITF trace replay).
  var lastAction: Action

  // =========================================================================
  // 3. Pure Helpers & Derived Queries
  // =========================================================================

  pure def max2(a: int, b: int): int = if (a > b) a else b

  /// A phase with a live run: an arena, a pinned fiber and an owner thread.
  pure def isAdmittedPhase(p: Phase): bool =
    p == Running or p == Paused or p == Parked
    or p == WaitingIo or p == ReadyIo or p == WaitingInSlot

  /// A phase that holds one of the scheduler's `MAX_SLOTS` admission slots.
  /// A detached wait (`WaitingIo`, `ReadyIo`) holds none.
  pure def holdsSlotPhase(p: Phase): bool =
    p == Running or p == Paused or p == Parked or p == WaitingInSlot

  /// A detached wait: the run is alive but has given its slot back.
  pure def isDetachedPhase(p: Phase): bool =
    p == WaitingIo or p == ReadyIo

  pure def isCancelledFinishOf(j: int, cMap: int -> bool, fpMap: int -> bool): bool =
    cMap.get(j) and fpMap.get(j)

  pure def admittedSetOf(pMap: int -> Phase): Set[int] =
    JOBS.filter(j => isAdmittedPhase(pMap.get(j)))

  pure def isFired(l: Latch): bool =
    match l { | Fired(_) => true | _ => false }

  /// Derived state helpers.
  def admittedJobs: Set[int] = admittedSetOf(phase)
  def slotsUsed: int = JOBS.filter(j => holdsSlotPhase(phase.get(j))).size()
  def slotFree: bool = slotsUsed < MAX_SLOTS
  def isCancelledFinish(j: int): bool = isCancelledFinishOf(j, cancelled, finishPolicy)

  def threadNotSuspended(t: int): bool =
    t3Phase.get(t) != T3Suspended and t3Phase.get(t) != T3Inspected

  def threadOwnsAnyFiber(t: int): bool =
    deadFibers.get(t) > 0 or JOBS.exists(j => liveFiber.get(j) == t)

  def hasRunnablePausedOn(t: int): bool =
    JOBS.exists(j =>
      phase.get(j) == Paused
      and ownerThread.get(j) == t
      and claim.get(j) == ClaimNone
      and not(stopRequested.get(j))
    )

  def currentSnap: SchedSnap = {
    phase: phase,
    charged: charged,
    credit: credit,
    gateNeed: gateNeed,
    stopRequested: stopRequested,
    stopCause: stopCause,
    want: want,
    wakeSignalled: wakeSignalled,
    tickerArmed: tickerArmed,
  }

  /// Check whether `j` is currently running on live, unsuspended thread `t`,
  /// not mid-switch.
  def isActivelyRunning(j: int): bool = and {
    phase.get(j) == Running,
    val t = ownerThread.get(j)
    and {
      t.in(THREADS),
      tState.get(t) == ThreadLive,
      threadNotSuspended(t),
      not(switching.get(t)),
      jobFiber.get(t) == j,
      currentFiber.get(t) == JobFiber(j),
    },
  }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    depth' = THREADS.mapBy(_ => 1),
    jobFiber' = THREADS.mapBy(_ => 0),
    want' = THREADS.mapBy(_ => false),
    inFlight' = THREADS.mapBy(_ => false),
    apcQueued' = THREADS.mapBy(_ => false),
    currentFiber' = THREADS.mapBy(_ => SchedFiber),
    switching' = THREADS.mapBy(_ => false),
    yieldReason' = THREADS.mapBy(_ => YieldNone),
    tState' = THREADS.mapBy(_ => ThreadLive),
    wakeSignalled' = THREADS.mapBy(_ => false),
    tickerBusy' = THREADS.mapBy(_ => false),
    t3Phase' = THREADS.mapBy(_ => T3Idle),
    sliceRequested' = THREADS.mapBy(_ => false),
    deadFibers' = THREADS.mapBy(_ => 0),

    phase' = JOBS.mapBy(_ => Idle),
    ownerThread' = JOBS.mapBy(_ => 0),
    liveFiber' = JOBS.mapBy(_ => 0),
    jobPc' = JOBS.mapBy(_ => PcNone),
    resumePc' = JOBS.mapBy(_ => PcEnterRoc),
    restarts' = JOBS.mapBy(_ => 0),
    cancelled' = JOBS.mapBy(_ => false),
    finishPolicy' = JOBS.mapBy(_ => false),
    charged' = JOBS.mapBy(_ => 0),
    credit' = JOBS.mapBy(_ => 0),
    arenaCommitted' = JOBS.mapBy(_ => 0),
    arenaLiveBytes' = JOBS.mapBy(_ => 0),
    arenaFreeBytes' = JOBS.mapBy(_ => 0),
    pendingDecommit' = JOBS.mapBy(_ => 0),
    reqHostBytes' = JOBS.mapBy(_ => 0),
    runHostBytes' = JOBS.mapBy(_ => 0),
    runHandles' = JOBS.mapBy(_ => 0),
    gateNeed' = JOBS.mapBy(_ => 0),
    claim' = JOBS.mapBy(_ => ClaimNone),
    claimedWorkDone' = JOBS.mapBy(_ => false),
    arena' = JOBS.mapBy(_ => ArenaNone),
    arenaReleases' = JOBS.mapBy(_ => 0),
    ownsResource' = JOBS.mapBy(_ => false),
    holdsHostLock' = JOBS.mapBy(_ => false),
    stopRequested' = JOBS.mapBy(_ => false),
    stopCause' = JOBS.mapBy(_ => StopNone),
    fate' = JOBS.mapBy(_ => FateNone),
    hasRequest' = JOBS.mapBy(_ => false),
    outcomeCount' = JOBS.mapBy(_ => 0),
    latch' = JOBS.mapBy(_ => LatchNone),
    waitSeq' = JOBS.mapBy(_ => 0),
    fires' = JOBS.mapBy(_ => 0),
    waitMarked' = JOBS.mapBy(_ => false),
    waitMode' = JOBS.mapBy(_ => ModeNone),
    tickerArmed' = false,

    obsLiveBytes' = 0,
    apcFailCount' = 0,
    unsafeSwitch' = false,
    redirectedSchedFiber' = false,
    switchWhileSwitching' = false,
    switchAtWrongDepth' = false,
    doubleArenaRelease' = false,
    usedAfterStop' = false,
    resumedClaimed' = false,
    badFiberDelete' = false,
    chargedChangedWithoutLock' = false,
    lostWake' = false,
    resumedWithoutSlot' = false,
    doubleFire' = false,
    waitingResumedAfterStop' = false,
    secondAttemptInFlight' = false,
    lateDeliveryChangedPhase' = false,
    usedExitedHandle' = false,
    tailExitsWhileWant' = 0,
    lastAction' = ActInit,
  }

  /// Frame helpers to keep actions concise and readable.
  action unchangedGhosts: bool = all {
    obsLiveBytes' = obsLiveBytes,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
  }

  action unchangedThreads: bool = all {
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
  }

  action unchangedMemoryFields: bool = all {
    charged' = charged,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
  }

  action unchangedSchedMeta: bool = all {
    unchangedWaitState,
    tickerArmed' = tickerArmed,
  }

  action unchangedWaitState: bool = all {
    latch' = latch,
    waitSeq' = waitSeq,
    fires' = fires,
    waitMarked' = waitMarked,
    waitMode' = waitMode,
  }

  action unchangedWaitGhosts: bool = all {
    lostWake' = lostWake,
    resumedWithoutSlot' = resumedWithoutSlot,
    doubleFire' = doubleFire,
    waitingResumedAfterStop' = waitingResumedAfterStop,
  }

  // --- 4a. Request Submission & Abstract Admission (`Directive::Start`) ----

  /// Submit a new Roc worker request with its immutable request part
  /// (`hasRequest = true`, `reqHostBytes = REQ_BYTES`). The queue order and
  /// admission policy are the scheduler's (`models/worker_scheduler.qnt`).
  action submitRequest(j: int, fp: bool): bool = all {
    j.in(JOBS),
    phase.get(j) == Idle or phase.get(j) == Finished or phase.get(j) == Abandoned or phase.get(j) == Dropped,
    phase' = phase.put(j, Queued),
    ownerThread' = ownerThread.put(j, 0),
    liveFiber' = liveFiber.put(j, 0),
    jobPc' = jobPc.put(j, PcNone),
    resumePc' = resumePc.put(j, PcEnterRoc),
    restarts' = restarts.put(j, 0),
    cancelled' = cancelled.put(j, false),
    finishPolicy' = finishPolicy.put(j, fp),
    charged' = charged.put(j, REQ_BYTES),
    credit' = credit.put(j, 0),
    arenaCommitted' = arenaCommitted.put(j, 0),
    arenaLiveBytes' = arenaLiveBytes.put(j, 0),
    arenaFreeBytes' = arenaFreeBytes.put(j, 0),
    pendingDecommit' = pendingDecommit.put(j, 0),
    reqHostBytes' = reqHostBytes.put(j, REQ_BYTES),
    runHostBytes' = runHostBytes.put(j, 0),
    runHandles' = runHandles.put(j, 0),
    gateNeed' = gateNeed.put(j, 0),
    claim' = claim.put(j, ClaimNone),
    claimedWorkDone' = claimedWorkDone.put(j, false),
    arena' = arena.put(j, ArenaNone),
    arenaReleases' = arenaReleases.put(j, 0),
    ownsResource' = ownsResource.put(j, false),
    holdsHostLock' = holdsHostLock.put(j, false),
    stopRequested' = stopRequested.put(j, false),
    stopCause' = stopCause.put(j, StopNone),
    fate' = fate.put(j, FateNone),
    hasRequest' = hasRequest.put(j, true),
    outcomeCount' = outcomeCount.put(j, 0),
    unchangedWaitState,
    tickerArmed' = tickerArmed,
    // Wake any asleep worker thread so it can start the new request.
    wakeSignalled' = THREADS.mapBy(t => if (tState.get(t) == ThreadAsleep) true else wakeSignalled.get(t)),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    unchangedGhosts,
    lastAction' = ActSubmit({ job: j, finishPolicy: fp }),
  }

  /// `Directive::Start { job }` carried out by worker thread `t` on its
  /// scheduler fiber: the abstract scheduler admits ANY queued job while a
  /// slot is free; `t` pins a fresh fiber and live arena and switches into
  /// `PcEnterRoc`. Which job, and when, is the scheduler's choice.
  action schedStart(t: int, j: int): bool = all {
    t.in(THREADS),
    j.in(JOBS),
    phase.get(j) == Queued,
    slotFree,
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    deadFibers.get(t) == 0,
    phase' = phase.put(j, Running),
    ownerThread' = ownerThread.put(j, t),
    liveFiber' = liveFiber.put(j, t),
    jobPc' = jobPc.put(j, PcEnterRoc),
    resumePc' = resumePc.put(j, PcEnterRoc),
    arena' = arena.put(j, ArenaLive),
    arenaReleases' = arenaReleases.put(j, 0),
    arenaCommitted' = arenaCommitted.put(j, 0),
    arenaLiveBytes' = arenaLiveBytes.put(j, 0),
    arenaFreeBytes' = arenaFreeBytes.put(j, 0),
    pendingDecommit' = pendingDecommit.put(j, 0),
    credit' = credit.put(j, 0),
    runHostBytes' = runHostBytes.put(j, 0),
    runHandles' = runHandles.put(j, 0),
    charged' = charged.put(j, reqHostBytes.get(j)),
    gateNeed' = gateNeed.put(j, 0),
    claim' = claim.put(j, ClaimNone),
    claimedWorkDone' = claimedWorkDone.put(j, false),
    ownsResource' = ownsResource.put(j, false),
    holdsHostLock' = holdsHostLock.put(j, false),
    stopRequested' = stopRequested.put(j, false),
    stopCause' = stopCause.put(j, StopNone),
    depth' = depth.put(t, 1),
    jobFiber' = jobFiber.put(t, j),
    currentFiber' = currentFiber.put(t, JobFiber(j)),
    tickerArmed' = if (want.get(t)) true else tickerArmed,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    reqHostBytes' = reqHostBytes,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    latch' = latch.put(j, LatchNone),
    waitSeq' = waitSeq,
    fires' = fires,
    waitMarked' = waitMarked.put(j, false),
    waitMode' = waitMode.put(j, ModeNone),
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    unchangedGhosts,
    lastAction' = ActSchedStart({ thread: t, job: j }),
  }
  // --- 4b. Host Calls & Depth Protocol (Sections 4.3, 4.4) -----------------

  /// `host_call` entry: Roc enters an outermost host call (`depth: 0 -> 1`,
  /// optionally acquiring an owned local resource), or an outermost host call
  /// enters a nested host call (`depth: 1 -> 2`).
  action enterHost(j: int, owns: bool): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    val d = depth.get(t)
    val pc = jobPc.get(j)
    all {
      (pc == PcInRoc and d == 0) or (pc == PcInHost and d == 1),
      depth' = depth.put(t, d + 1),
      jobPc' = jobPc.put(j, PcInHost),
      ownsResource' = ownsResource.put(j, if (d == 0) owns else (ownsResource.get(j) or owns)),
      holdsHostLock' = holdsHostLock.put(j, true),
      // Optional run handle acquired inside host call (closed on abandon/finish).
      runHandles' = if (owns and runHandles.get(j) < 2) runHandles.put(j, runHandles.get(j) + 1) else runHandles,
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      switching' = switching,
      yieldReason' = yieldReason,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      charged' = charged,
      credit' = credit,
      arenaCommitted' = arenaCommitted,
      arenaLiveBytes' = arenaLiveBytes,
      arenaFreeBytes' = arenaFreeBytes,
      pendingDecommit' = pendingDecommit,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      gateNeed' = gateNeed,
      claim' = claim,
      claimedWorkDone' = claimedWorkDone,
      arena' = arena,
      arenaReleases' = arenaReleases,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActEnterHost({ job: j, owns: owns }),
    },
  }

  /// Drop owned locals & host lock at the end of a host call body (Rule R2):
  /// - If nested (`depth == 2`), unwinds to `depth == 1` and never yields.
  /// - If outermost (`depth == 1`), clears `ownsResource` and `holdsHostLock`
  ///   so the job is ready for `lowerDepth`, `gateReserve`, `crash`, or `purgeAtTail`.
  action dropLocals(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcInHost,
    val t = ownerThread.get(j)
    val d = depth.get(t)
    all {
      d == 2 or (d == 1 and (ownsResource.get(j) or holdsHostLock.get(j))),
      if (d == 2) all {
        depth' = depth.put(t, 1),
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
      } else all {
        depth' = depth,
        ownsResource' = ownsResource.put(j, false),
        holdsHostLock' = holdsHostLock.put(j, false),
      },
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      switching' = switching,
      yieldReason' = yieldReason,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      jobPc' = jobPc,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActDropLocals(j),
    },
  }

  /// Step 1 of `enter_roc()`: lower `depth` from 1 to 0 FIRST (Section 4.3).
  /// Deliberately separated from `recheckWant` so requests and APCs can land
  /// between the store of `depth = 0` and the load of `want`.
  action lowerDepth(t: int): bool = all {
    t.in(THREADS),
    val j = jobFiber.get(t)
    all {
      j != 0,
      isActivelyRunning(j),
      depth.get(t) == 1,
      jobPc.get(j) == PcEnterRoc or jobPc.get(j) == PcInHost,
      not(ownsResource.get(j)),
      not(holdsHostLock.get(j)),
      depth' = depth.put(t, 0),
      jobPc' = jobPc.put(j, PcRecheckWant),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      switching' = switching,
      yieldReason' = yieldReason,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActLowerDepth(t),
    },
  }

  /// Step 2 of `enter_roc()`: re-check `want` AFTER `depth = 0` (Section 4.3).
  /// - If `want` is clear, enter/return to Roc code (`PcInRoc`).
  /// - If `want` is set, move to `PcRaiseAndYield` to raise depth to 1 and yield.
  action recheckWant(t: int): bool = all {
    t.in(THREADS),
    val j = jobFiber.get(t)
    all {
      j != 0,
      isActivelyRunning(j),
      depth.get(t) == 0,
      jobPc.get(j) == PcRecheckWant,
      jobPc' = jobPc.put(j, if (want.get(t)) PcRaiseAndYield else PcInRoc),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActRecheckWant(t),
    },
  }

  /// Step 3 of `enter_roc()` when `want` was observed: raise `depth = 1` and
  /// initiate fiber switch to the scheduler fiber (`switching = true`).
  action raiseAndYield(t: int): bool = all {
    t.in(THREADS),
    val j = jobFiber.get(t)
    all {
      j != 0,
      isActivelyRunning(j),
      depth.get(t) == 0,
      jobPc.get(j) == PcRaiseAndYield,
      depth' = depth.put(t, 1),
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldWant),
      resumePc' = resumePc.put(j, PcEnterRoc),
      jobPc' = jobPc.put(j, PcNotRunning),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActRaiseAndYield(t),
    },
  }

  // --- 4c. Arena Fast Path, Gate Outcomes, Purge & Claims (Sections 4.5-4.7)

  /// Fast-path allocation from unused credit (no scheduler lock; `charged`
  /// unchanged because `credit - 1` offsets `arenaCommitted + 1`).
  action allocFromCredit(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcInHost,
    arena.get(j) == ArenaLive,
    credit.get(j) >= 1,
    credit' = credit.put(j, credit.get(j) - 1),
    arenaCommitted' = arenaCommitted.put(j, arenaCommitted.get(j) + 1),
    arenaLiveBytes' = arenaLiveBytes.put(j, arenaLiveBytes.get(j) + 1),
    obsLiveBytes' = obsLiveBytes + 1,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    charged' = charged,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
    lastAction' = ActAllocCredit(j),
  }

  /// Allocate a block from already-committed free spans in `j`'s arena.
  action reuseArenaFree(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcInHost,
    arena.get(j) == ArenaLive,
    arenaFreeBytes.get(j) >= 1,
    arenaFreeBytes' = arenaFreeBytes.put(j, arenaFreeBytes.get(j) - 1),
    arenaLiveBytes' = arenaLiveBytes.put(j, arenaLiveBytes.get(j) + 1),
    obsLiveBytes' = obsLiveBytes + 1,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    charged' = charged,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
    lastAction' = ActReuseFree(j),
  }

  /// `roc_dealloc`: free a live block in `j`'s arena into free committed spans,
  /// decrementing observatory `obsLiveBytes` by usable bytes (Section 4.5).
  action freeArenaBlock(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcInHost,
    arena.get(j) == ArenaLive,
    arenaLiveBytes.get(j) >= 1,
    arenaLiveBytes' = arenaLiveBytes.put(j, arenaLiveBytes.get(j) - 1),
    arenaFreeBytes' = arenaFreeBytes.put(j, arenaFreeBytes.get(j) + 1),
    obsLiveBytes' = obsLiveBytes - 1,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    charged' = charged,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
    lastAction' = ActFreeBlock(j),
  }

  /// `try_take` (Rule R4, Section 4.6): draw reserved credit into run host bytes
  /// (builders/output buffers) without changing `charged`.
  action takeHostBytes(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcInHost,
    credit.get(j) >= 1,
    credit' = credit.put(j, credit.get(j) - 1),
    runHostBytes' = runHostBytes.put(j, runHostBytes.get(j) + 1),
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    charged' = charged,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActTakeHostBytes(j),
  }

  /// Enter `gate_reserve(g)` (Rule R2/R3): only at `depth == 1` with nothing
  /// owned (`not(ownsResource)` and `not(holdsHostLock)`).
  action gateReserve(j: int, g: int): bool = all {
    j.in(JOBS),
    g.in(GATE_ASKS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    all {
      depth.get(t) == 1,
      jobPc.get(j) == PcInHost,
      not(ownsResource.get(j)),
      not(holdsHostLock.get(j)),
      gateNeed.get(j) == 0,
      jobPc' = jobPc.put(j, PcAtGate),
      gateNeed' = gateNeed.put(j, g),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      charged' = charged,
      credit' = credit,
      arenaCommitted' = arenaCommitted,
      arenaLiveBytes' = arenaLiveBytes,
      arenaFreeBytes' = arenaFreeBytes,
      pendingDecommit' = pendingDecommit,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      runHandles' = runHandles,
      claim' = claim,
      claimedWorkDone' = claimedWorkDone,
      arena' = arena,
      arenaReleases' = arenaReleases,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGateReserve({ job: j, need: g }),
    },
  }

  /// Gate outcome `OutOfMemory` (abstract scheduler): the request would pass
  /// `memory_limit`. The job yields with `YieldOom` and is abandoned (`FateOom`).
  action gateFail(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    gateYield(j, YieldOom, PcNotRunning, resumePc),
    lastAction' = ActGateFail(j),
  }

  /// Gate outcome `Stop` (abstract scheduler): the scheduler stops the job at
  /// the gate (for example a cancelled `Finish` job that does not fit). The job
  /// yields with `YieldCancel` and is abandoned.
  action gateStop(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    gateYield(j, YieldCancel, PcNotRunning, resumePc),
    lastAction' = ActGateStop(j),
  }

  /// Gate outcome `Park` (abstract scheduler): the job yields with `YieldPark`
  /// and later resumes in its host call after `schedGrantParked`.
  action gatePark(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    gateYield(j, YieldPark, PcNotRunning, resumePc.put(j, PcInHost)),
    lastAction' = ActGatePark(j),
  }

  /// Shared frame of the three gate outcomes that switch to the scheduler fiber.
  action gateYield(j: int, why: YieldReason, pc: JobPc, nextResumePc: int -> JobPc): bool = all {
    val t = ownerThread.get(j)
    all {
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, why),
      jobPc' = jobPc.put(j, pc),
      resumePc' = nextResumePc,
      // A parked job keeps its request at the gate; the others drop it.
      gateNeed' = if (why == YieldPark) gateNeed else gateNeed.put(j, 0),
      depth' = depth,
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      charged' = charged,
      credit' = credit,
      arenaCommitted' = arenaCommitted,
      arenaLiveBytes' = arenaLiveBytes,
      arenaFreeBytes' = arenaFreeBytes,
      pendingDecommit' = pendingDecommit,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      runHandles' = runHandles,
      claim' = claim,
      claimedWorkDone' = claimedWorkDone,
      arena' = arena,
      arenaReleases' = arenaReleases,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
    },
  }

  /// Gate outcome `Grant` (abstract scheduler): grant `g` bytes under the
  /// scheduler lock as arena credit. `MAX_CHARGE` only bounds the model's state.
  action gateGrant(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    val g = gateNeed.get(j)
    val newCh = charged.get(j) + g
    all {
      newCh <= MAX_CHARGE,
      charged' = charged.put(j, newCh),
      credit' = credit.put(j, credit.get(j) + g),
      gateNeed' = gateNeed.put(j, 0),
      jobPc' = jobPc.put(j, PcInHost),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      arenaCommitted' = arenaCommitted,
      arenaLiveBytes' = arenaLiveBytes,
      arenaFreeBytes' = arenaFreeBytes,
      pendingDecommit' = pendingDecommit,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      runHandles' = runHandles,
      claim' = claim,
      claimedWorkDone' = claimedWorkDone,
      arena' = arena,
      arenaReleases' = arenaReleases,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGateGrant(j),
    },
  }

  /// Running job purges its own free spans at a host tail (`depth == 1`),
  /// and lowers `charged` under the lock (never recycled into `credit`;
  /// Section 4.5). What the scheduler does with the room is its business.
  action purgeAtTail(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    val f = arenaFreeBytes.get(j)
    all {
      depth.get(t) == 1,
      jobPc.get(j) == PcInHost,
      not(ownsResource.get(j)),
      not(holdsHostLock.get(j)),
      arena.get(j) == ArenaLive,
      f > 0,
      val snapPre = {
        ...currentSnap,
        charged: charged.put(j, charged.get(j) - f),
      }
      val snapPost = snapPre
      val snapPost = snapPre
      all {
        arenaFreeBytes' = arenaFreeBytes.put(j, 0),
        arenaCommitted' = arenaCommitted.put(j, arenaCommitted.get(j) - f),
        phase' = snapPost.phase,
        charged' = snapPost.charged,
        credit' = snapPost.credit,
        gateNeed' = snapPost.gateNeed,
        stopRequested' = snapPost.stopRequested,
        stopCause' = snapPost.stopCause,
        want' = snapPost.want,
        wakeSignalled' = snapPost.wakeSignalled,
        tickerArmed' = snapPost.tickerArmed,
        depth' = depth,
        jobFiber' = jobFiber,
        inFlight' = inFlight,
        apcQueued' = apcQueued,
        currentFiber' = currentFiber,
        switching' = switching,
        yieldReason' = yieldReason,
        tState' = tState,
        tickerBusy' = tickerBusy,
        t3Phase' = t3Phase,
        sliceRequested' = sliceRequested,
        deadFibers' = deadFibers,
        ownerThread' = ownerThread,
        liveFiber' = liveFiber,
        jobPc' = jobPc,
        resumePc' = resumePc,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        arenaLiveBytes' = arenaLiveBytes,
        pendingDecommit' = pendingDecommit,
        reqHostBytes' = reqHostBytes,
        runHostBytes' = runHostBytes,
        runHandles' = runHandles,
        claim' = claim,
        claimedWorkDone' = claimedWorkDone,
        arena' = arena,
        arenaReleases' = arenaReleases,
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
        fate' = fate,
        hasRequest' = hasRequest,
        outcomeCount' = outcomeCount,
        unchangedWaitState,
        unchangedGhosts,
        lastAction' = ActPurgeAtTail(j),
      },
    },
  }

  /// Cross-thread claim (Section 4.7): any thread (`claimer in {0, 1, 2}`,
  /// including a thread other than `ownerThread(j)`) claims a `Paused` or
  /// `Parked` job under the scheduler lock to either reap it (`forReap = true`)
  /// or decommit its free spans (`forReap = false`).
  action claimJob(claimer: int, j: int, forReap: bool): bool = all {
    claimer.in(THREADS.union(Set(0))),
    j.in(JOBS),
    phase.get(j) == Paused or phase.get(j) == Parked,
    claim.get(j) == ClaimNone,
    not(claimedWorkDone.get(j)),
    not(ownsResource.get(j)),
    if (forReap) stopRequested.get(j)
    else (not(stopRequested.get(j)) and arenaFreeBytes.get(j) > 0 and admittedJobs.size() > 1),
    claim' = claim.put(j, if (forReap) ClaimedReap(claimer) else ClaimedPurge(claimer)),
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    charged' = charged,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActClaim({ claimer: claimer, job: j, forReap: forReap }),
  }

  /// Claimant decommits free spans of a claimed job OUTSIDE the scheduler lock
  /// (Section 4.5, 4.7). `charged` is NOT changed until `finaliseClaim`.
  action purgeClaimed(j: int): bool = all {
    j.in(JOBS),
    match claim.get(j) { | ClaimedPurge(_) => true | _ => false },
    not(claimedWorkDone.get(j)),
    arena.get(j) == ArenaLive,
    arenaFreeBytes.get(j) > 0,
    val f = arenaFreeBytes.get(j)
    all {
      arenaFreeBytes' = arenaFreeBytes.put(j, 0),
      arenaCommitted' = arenaCommitted.put(j, arenaCommitted.get(j) - f),
      pendingDecommit' = pendingDecommit.put(j, f),
      claimedWorkDone' = claimedWorkDone.put(j, true),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      jobPc' = jobPc,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      charged' = charged,
      credit' = credit,
      arenaLiveBytes' = arenaLiveBytes,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      runHandles' = runHandles,
      gateNeed' = gateNeed,
      claim' = claim,
      arena' = arena,
      arenaReleases' = arenaReleases,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActPurgeClaimed(j),
    },
  }

  /// Claimant executes release steps 1-5 OUTSIDE the scheduler lock (Section 4.7):
  /// drops run host possessions, subtracts usable live bytes from `obsLiveBytes`,
  /// and releases the arena wholesale. `charged` moves in `finaliseClaim`.
  action reapClaimed(j: int): bool = all {
    j.in(JOBS),
    match claim.get(j) { | ClaimedReap(c) => c != REAPER | _ => false },
    not(claimedWorkDone.get(j)),
    arena.get(j) == ArenaLive,
    val runBytes = arenaCommitted.get(j) + credit.get(j) + runHostBytes.get(j)
    val liveB = arenaLiveBytes.get(j)
    all {
      arena' = arena.put(j, ArenaReleased),
      arenaReleases' = arenaReleases.put(j, arenaReleases.get(j) + 1),
      doubleArenaRelease' = (doubleArenaRelease or arenaReleases.get(j) >= 1),
      obsLiveBytes' = obsLiveBytes - liveB,
      arenaLiveBytes' = arenaLiveBytes.put(j, 0),
      arenaFreeBytes' = arenaFreeBytes.put(j, 0),
      arenaCommitted' = arenaCommitted.put(j, 0),
      credit' = credit.put(j, 0),
      runHostBytes' = runHostBytes.put(j, 0),
      runHandles' = runHandles.put(j, 0),
      pendingDecommit' = pendingDecommit.put(j, runBytes),
      claimedWorkDone' = claimedWorkDone.put(j, true),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      jobPc' = jobPc,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      charged' = charged,
      reqHostBytes' = reqHostBytes,
      gateNeed' = gateNeed,
      claim' = claim,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      apcFailCount' = apcFailCount,
      unsafeSwitch' = unsafeSwitch,
      redirectedSchedFiber' = redirectedSchedFiber,
      switchWhileSwitching' = switchWhileSwitching,
      switchAtWrongDepth' = switchAtWrongDepth,
      usedAfterStop' = usedAfterStop,
      resumedClaimed' = resumedClaimed,
      badFiberDelete' = badFiberDelete,
      chargedChangedWithoutLock' = chargedChangedWithoutLock,
      unchangedWaitGhosts,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActReapClaimed(j),
    },
  }

  /// Finalise a completed claim UNDER the scheduler lock (step 6, Section 4.7):
  /// - For `ClaimedPurge`: lowers `charged` by `pendingDecommit`, releases claim.
  /// - For `ClaimedReap` (a worker thread's or the external stopper's, never
  ///   the reaper's): lowers `charged` (to `REQ_BYTES` on evict or `0` on
  ///   abandon), re-queues or abandons `j`, and queues dead-fiber upkeep +
  ///   signals `want`/`wake` for `ownerThread(j)`.
  action finaliseClaim(j: int): bool = all {
    j.in(JOBS),
    claimedWorkDone.get(j),
    claim.get(j) != ClaimNone,
    val isPurge = match claim.get(j) { | ClaimedPurge(_) => true | _ => false }
    if (isPurge) {
      val ow = ownerThread.get(j)
      val wakeOw = phase.get(j) == Paused and not(stopRequested.get(j)) and tState.get(ow) == ThreadAsleep
      val snapPre = {
        ...currentSnap,
        charged: charged.put(j, charged.get(j) - pendingDecommit.get(j)),
        wakeSignalled: if (wakeOw) wakeSignalled.put(ow, true) else wakeSignalled,
      }
      val snapPost = snapPre
      all {
        pendingDecommit' = pendingDecommit.put(j, 0),
        claim' = claim.put(j, ClaimNone),
        claimedWorkDone' = claimedWorkDone.put(j, false),
        phase' = snapPost.phase,
        charged' = snapPost.charged,
        credit' = snapPost.credit,
        gateNeed' = snapPost.gateNeed,
        stopRequested' = snapPost.stopRequested,
        stopCause' = snapPost.stopCause,
        want' = snapPost.want,
        wakeSignalled' = snapPost.wakeSignalled,
        tickerArmed' = snapPost.tickerArmed,
        depth' = depth,
        jobFiber' = jobFiber,
        inFlight' = inFlight,
        apcQueued' = apcQueued,
        currentFiber' = currentFiber,
        switching' = switching,
        yieldReason' = yieldReason,
        tState' = tState,
        tickerBusy' = tickerBusy,
        t3Phase' = t3Phase,
        sliceRequested' = sliceRequested,
        deadFibers' = deadFibers,
        ownerThread' = ownerThread,
        liveFiber' = liveFiber,
        jobPc' = jobPc,
        resumePc' = resumePc,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        arenaCommitted' = arenaCommitted,
        arenaLiveBytes' = arenaLiveBytes,
        arenaFreeBytes' = arenaFreeBytes,
        reqHostBytes' = reqHostBytes,
        runHostBytes' = runHostBytes,
        runHandles' = runHandles,
        arena' = arena,
        arenaReleases' = arenaReleases,
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
        fate' = fate,
        hasRequest' = hasRequest,
        outcomeCount' = outcomeCount,
        unchangedWaitState,
        unchangedGhosts,
        lastAction' = ActFinaliseClaim(j),
      }
    } else {
      val ow = ownerThread.get(j)
      val sc = stopCause.get(j)
      val isEvict = sc == StopEvict and not(isCancelledFinish(j))
      val nextPhase = phase.put(j, if (isEvict) Queued else Abandoned)
      val nextCh = charged.put(j, if (isEvict) reqHostBytes.get(j) else 0)
      val nextReqBytes = if (isEvict) reqHostBytes else reqHostBytes.put(j, 0)
      val nextHasReq = if (isEvict) hasRequest else hasRequest.put(j, false)
      val nextFate =
        if (isEvict) fate
        else if (sc == StopTimeout and not(cancelled.get(j))) fate.put(j, FateTimeout)
        else fate.put(j, FateCancelled)
      val nextOut =
        if (not(isEvict) and sc == StopTimeout and not(cancelled.get(j)))
          outcomeCount.put(j, outcomeCount.get(j) + 1)
        else outcomeCount
      // Maintenance request for owner thread to delete the dead fiber.
      val owAsleep = tState.get(ow) == ThreadAsleep
      val owRunningJob = tState.get(ow) == ThreadLive and jobFiber.get(ow) != 0
      val snapPre = {
        ...currentSnap,
        phase: nextPhase,
        charged: nextCh,
        gateNeed: gateNeed.put(j, 0),
        stopRequested: stopRequested.put(j, false),
        stopCause: stopCause.put(j, StopNone),
        want: if (owRunningJob or owAsleep) want.put(ow, true) else want,
        wakeSignalled: if (owAsleep) wakeSignalled.put(ow, true) else wakeSignalled,
        tickerArmed: if (owRunningJob) true else tickerArmed,
      }
      val snapPost = snapPre
      all {
        pendingDecommit' = pendingDecommit.put(j, 0),
        claim' = claim.put(j, ClaimNone),
        claimedWorkDone' = claimedWorkDone.put(j, false),
        liveFiber' = liveFiber.put(j, 0),
        ownerThread' = ownerThread.put(j, 0),
        deadFibers' = deadFibers.put(ow, deadFibers.get(ow) + 1),
        jobPc' = jobPc.put(j, PcNone),
        restarts' = if (isEvict) restarts.put(j, restarts.get(j) + 1) else restarts,
        reqHostBytes' = nextReqBytes,
        hasRequest' = nextHasReq,
        fate' = nextFate,
        outcomeCount' = nextOut,
        phase' = snapPost.phase,
        charged' = snapPost.charged,
        credit' = snapPost.credit,
        gateNeed' = snapPost.gateNeed,
        stopRequested' = snapPost.stopRequested,
        stopCause' = snapPost.stopCause,
        want' = snapPost.want,
        wakeSignalled' = snapPost.wakeSignalled,
        tickerArmed' = snapPost.tickerArmed,
        depth' = depth,
        jobFiber' = jobFiber,
        inFlight' = inFlight,
        apcQueued' = apcQueued,
        currentFiber' = currentFiber,
        switching' = switching,
        yieldReason' = yieldReason,
        tState' = tState,
        tickerBusy' = tickerBusy,
        t3Phase' = t3Phase,
        sliceRequested' = sliceRequested,
        resumePc' = resumePc,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        arenaCommitted' = arenaCommitted,
        arenaLiveBytes' = arenaLiveBytes,
        arenaFreeBytes' = arenaFreeBytes,
        runHostBytes' = runHostBytes,
        runHandles' = runHandles,
        arena' = arena,
        arenaReleases' = arenaReleases,
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
        unchangedWaitState,
        unchangedGhosts,
        lastAction' = ActFinaliseClaim(j),
      }
    },
  }

  // --- 4d. Clock Path (Tickless Ticker, APCs) & Tier-3 + Exit Handshake ----

  /// Slice end requested on thread `t` when another runnable paused job waits
  /// on `t` (Section 5.5). Sets `want[t]` and arms the ticker.
  action requestSlice(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    jobFiber.get(t) != 0,
    hasRunnablePausedOn(t),
    not(sliceRequested.get(t)),
    sliceRequested' = sliceRequested.put(t, true),
    want' = want.put(t, true),
    tickerArmed' = true,
    depth' = depth,
    jobFiber' = jobFiber,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedWaitState,
    unchangedGhosts,
    lastAction' = ActRequestSlice(t),
  }

  /// Ticker queues a special user APC (`QueueUserAPC2` succeeds) to thread `t`
  /// when armed, `want[t]` is set, a job fiber is switched in, and no attempt
  /// is currently in flight (Section 4.3, 4.9).
  action tickerAttemptApc(t: int): bool = all {
    t.in(THREADS),
    tickerArmed,
    tState.get(t) == ThreadLive,
    want.get(t),
    jobFiber.get(t) != 0,
    not(inFlight.get(t)),
    t3Phase.get(t) == T3Idle,
    inFlight' = inFlight.put(t, true),
    apcQueued' = apcQueued.put(t, true),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActTickerAttemptApc(t),
  }

  /// `QueueUserAPC2` fails: ticker leaves `inFlight == false`, increments
  /// failure count, and stays armed to retry (Section 4.3).
  action apcFails(t: int): bool = all {
    t.in(THREADS),
    tickerArmed,
    tState.get(t) == ThreadLive,
    want.get(t),
    jobFiber.get(t) != 0,
    not(inFlight.get(t)),
    t3Phase.get(t) == T3Idle,
    apcFailCount' = apcFailCount + 1,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    obsLiveBytes' = obsLiveBytes,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
    lastAction' = ActApcFails(t),
  }

  /// APC delivered on thread `t` at ANY later point (including mid-switch,
  /// after the job left, inside a host call, or outside the image) and REFUSED
  /// by the 4-condition safe-point check (Section 4.3). Clears `inFlight` as
  /// its last action and changes NO job phase.
  action refuseApc(t: int, ipInImage: bool): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive or tState.get(t) == ThreadExiting,
    threadNotSuspended(t),
    apcQueued.get(t),
    val ok = and {
      want.get(t),
      depth.get(t) == 0,
      jobFiber.get(t) != 0,
      currentFiber.get(t) == JobFiber(jobFiber.get(t)),
      ipInImage,
    }
    all {
      not(ok),
      apcQueued' = apcQueued.put(t, false),
      inFlight' = inFlight.put(t, false),
      depth' = depth,
      jobFiber' = jobFiber,
      want' = want,
      currentFiber' = currentFiber,
      switching' = switching,
      yieldReason' = yieldReason,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      jobPc' = jobPc,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActRefuseApc({ thread: t, ipInImage: ipInImage }),
    },
  }

  /// APC delivered on thread `t` passes all 4 safe-point conditions (`want`,
  /// `depth == 0`, `currentFiber == JobFiber(jobFiber)`, `ipInImage`): raises
  /// `depth = 1`, keeps `inFlight = true` until `takeControl`, and initiates
  /// switch to the scheduler fiber (Section 4.3).
  action apcSwitch(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    apcQueued.get(t),
    want.get(t),
    depth.get(t) == 0,
    val j = jobFiber.get(t)
    all {
      j != 0,
      currentFiber.get(t) == JobFiber(j),
      depth' = depth.put(t, 1),
      apcQueued' = apcQueued.put(t, false),
      // `inFlight` stays true across the switch; cleared in `takeControl`.
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldClock),
      resumePc' = resumePc.put(j, PcEnterRoc),
      jobPc' = jobPc.put(j, PcNotRunning),
      switchWhileSwitching' = (switchWhileSwitching or switching.get(t)),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      obsLiveBytes' = obsLiveBytes,
      apcFailCount' = apcFailCount,
      unsafeSwitch' = unsafeSwitch,
      redirectedSchedFiber' = redirectedSchedFiber,
      switchAtWrongDepth' = switchAtWrongDepth,
      doubleArenaRelease' = doubleArenaRelease,
      usedAfterStop' = usedAfterStop,
      resumedClaimed' = resumedClaimed,
      badFiberDelete' = badFiberDelete,
      chargedChangedWithoutLock' = chargedChangedWithoutLock,
      unchangedWaitGhosts,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActApcSwitch(t),
    },
  }

  /// Tickless ticker disarms and sleeps ONLY when no thread has `want` set
  /// (Section 4.9).
  action tickerDisarm: bool = all {
    tickerArmed,
    THREADS.forall(t => not(want.get(t))),
    tickerArmed' = false,
    unchangedWaitState,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedGhosts,
    lastAction' = ActTickerDisarm,
  }

  /// Tier 3 step 1 (Section 4.3): ticker sets `tickerBusy = true` BEFORE
  /// reading `tState`, forming the lock-free handshake with `threadStartExit`.
  action t3MarkBusy(t: int): bool = all {
    t.in(THREADS),
    tickerArmed,
    t3Phase.get(t) == T3Idle,
    want.get(t),
    not(inFlight.get(t)),
    jobFiber.get(t) != 0,
    tickerBusy' = tickerBusy.put(t, true),
    t3Phase' = t3Phase.put(t, T3MarkedBusy),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActT3MarkBusy(t),
  }

  /// Tier 3 step 2: check `tState == ThreadLive`. If not live (e.g. exiting or
  /// asleep), clear `tickerBusy` and skip without touching the thread handle;
  /// otherwise call `SuspendThread(t)`.
  action t3Suspend(t: int): bool = all {
    t.in(THREADS),
    t3Phase.get(t) == T3MarkedBusy,
    if (tState.get(t) != ThreadLive) all {
      tickerBusy' = tickerBusy.put(t, false),
      t3Phase' = t3Phase.put(t, T3Idle),
      usedExitedHandle' = usedExitedHandle,
    } else all {
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase.put(t, T3Suspended),
      usedExitedHandle' = (usedExitedHandle or tState.get(t) == ThreadExited),
    },
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    obsLiveBytes' = obsLiveBytes,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    unchangedWaitGhosts,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    tailExitsWhileWant' = tailExitsWhileWant,
    lastAction' = ActT3Suspend(t),
  }

  /// Tier 3 step 3: inspect suspended thread's context & TEB fiber; if all 4
  /// safe-point conditions hold and no attempt is already in flight, save
  /// extended state into the job record, set `inFlight = true`, and redirect
  /// IP to the trampoline (never writing to the target's stack).
  action t3InspectRedirect(t: int, ipInImage: bool): bool = all {
    t.in(THREADS),
    t3Phase.get(t) == T3Suspended,
    val j = jobFiber.get(t)
    val ok = and {
      not(inFlight.get(t)),
      want.get(t),
      depth.get(t) == 0,
      j != 0,
      currentFiber.get(t) == JobFiber(j),
      ipInImage,
    }
    all {
      t3Phase' = t3Phase.put(t, T3Inspected),
      inFlight' = if (ok) inFlight.put(t, true) else inFlight,
      jobPc' = if (ok) jobPc.put(j, PcT3Trampoline) else jobPc,
      redirectedSchedFiber' = (redirectedSchedFiber or (ok and currentFiber.get(t) == SchedFiber)),
      depth' = depth,
      jobFiber' = jobFiber,
      want' = want,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      switching' = switching,
      yieldReason' = yieldReason,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      obsLiveBytes' = obsLiveBytes,
      apcFailCount' = apcFailCount,
      unsafeSwitch' = unsafeSwitch,
      switchWhileSwitching' = switchWhileSwitching,
      switchAtWrongDepth' = switchAtWrongDepth,
      doubleArenaRelease' = doubleArenaRelease,
      usedAfterStop' = usedAfterStop,
      resumedClaimed' = resumedClaimed,
      badFiberDelete' = badFiberDelete,
      chargedChangedWithoutLock' = chargedChangedWithoutLock,
      unchangedWaitGhosts,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActT3InspectRedirect({ thread: t, ipInImage: ipInImage }),
    },
  }

  /// Tier 3 step 4: call `ResumeThread(t)` and clear `tickerBusy = false`.
  action t3Resume(t: int): bool = all {
    t.in(THREADS),
    t3Phase.get(t) == T3Inspected,
    t3Phase' = t3Phase.put(t, T3Idle),
    tickerBusy' = tickerBusy.put(t, false),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActT3Resume(t),
  }

  /// Tier-3 trampoline executing on resumed thread `t`: raises `depth = 1` and
  /// initiates fiber switch to the scheduler fiber (`inFlight` cleared in `takeControl`).
  action t3TrampolineSwitch(t: int): bool = all {
    t.in(THREADS),
    val j = jobFiber.get(t)
    all {
      j != 0,
      isActivelyRunning(j),
      depth.get(t) == 0,
      jobPc.get(j) == PcT3Trampoline,
      depth' = depth.put(t, 1),
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldClock),
      resumePc' = resumePc.put(j, PcEnterRoc),
      jobPc' = jobPc.put(j, PcNotRunning),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActT3TrampolineSwitch(t),
    },
  }

  // --- 4e. Scheduler Fiber: takeControl, switchIn, upkeep, sleep/wake/exit -

  /// Scheduler fiber on thread `t` regains control after a switch-out:
  /// - Completes switch to `SchedFiber`, clears `jobFiber = 0`, `want = false`,
  ///   and clears `inFlight` iff the switch came through `YieldClock`.
  /// - Under the scheduler lock, finishes / abandons / evicts / parks / pauses
  ///   job `j`. A `YieldWait` goes to `takeControlWait` unless a stop was
  ///   marked before the yield, in which case the job abandons here.
  action takeControl(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    switching.get(t),
    val j = jobFiber.get(t)
    val yr = yieldReason.get(t)
    all {
      j != 0,
      depth.get(t) == 1,
      // A wait yield is `takeControlWait`'s, unless a stop was marked first.
      yr != YieldWait or stopRequested.get(j),
      val nextInFlight = if (yr == YieldClock) inFlight.put(t, false) else inFlight
      val wantCleared = want.put(t, false)
      val sc = stopCause.get(j)
      val isStopping =
        yr == YieldFinish or yr == YieldCrash or yr == YieldOom or yr == YieldCancel or stopRequested.get(j)
      if (yr == YieldFinish) {
        // Normal return from Roc call: release arena wholesale (subtracting
        // usable live bytes from obsLiveBytes!), drop request part, deliver
        // outcome iff not cancelled.
        val liveB = arenaLiveBytes.get(j)
        val deliver = not(cancelled.get(j)) and sc != StopTimeout
        val snapPre = {
          ...currentSnap,
          phase: phase.put(j, Finished),
          charged: charged.put(j, 0),
          credit: credit.put(j, 0),
          gateNeed: gateNeed.put(j, 0),
          stopRequested: stopRequested.put(j, false),
          stopCause: stopCause.put(j, StopNone),
          want: wantCleared,
        }
        val snapPost = snapPre
        all {
          switching' = switching.put(t, false),
          yieldReason' = yieldReason.put(t, YieldNone),
          currentFiber' = currentFiber.put(t, SchedFiber),
          jobFiber' = jobFiber.put(t, 0),
          inFlight' = nextInFlight,
          sliceRequested' = sliceRequested.put(t, false),
          liveFiber' = liveFiber.put(j, 0),
          ownerThread' = ownerThread.put(j, 0),
          jobPc' = jobPc.put(j, PcNone),
          arena' = arena.put(j, ArenaReleased),
          arenaReleases' = arenaReleases.put(j, arenaReleases.get(j) + 1),
          doubleArenaRelease' = (doubleArenaRelease or arenaReleases.get(j) >= 1),
          obsLiveBytes' = obsLiveBytes - liveB,
          arenaLiveBytes' = arenaLiveBytes.put(j, 0),
          arenaFreeBytes' = arenaFreeBytes.put(j, 0),
          arenaCommitted' = arenaCommitted.put(j, 0),
          runHostBytes' = runHostBytes.put(j, 0),
          runHandles' = runHandles.put(j, 0),
          reqHostBytes' = reqHostBytes.put(j, 0),
          hasRequest' = hasRequest.put(j, false),
          fate' = fate.put(j, if (cancelled.get(j)) FateCancelled else FateOk),
          outcomeCount' = if (deliver) outcomeCount.put(j, outcomeCount.get(j) + 1) else outcomeCount,
          phase' = snapPost.phase,
          charged' = snapPost.charged,
          credit' = snapPost.credit,
          gateNeed' = snapPost.gateNeed,
          stopRequested' = snapPost.stopRequested,
          stopCause' = snapPost.stopCause,
          want' = snapPost.want,
          wakeSignalled' = snapPost.wakeSignalled,
          tickerArmed' = snapPost.tickerArmed,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          deadFibers' = deadFibers,
          resumePc' = resumePc,
          restarts' = restarts,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          pendingDecommit' = pendingDecommit,
          claim' = claim,
          claimedWorkDone' = claimedWorkDone,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          unchangedWaitState,
          apcFailCount' = apcFailCount,
          unsafeSwitch' = unsafeSwitch,
          redirectedSchedFiber' = redirectedSchedFiber,
          switchWhileSwitching' = switchWhileSwitching,
          switchAtWrongDepth' = switchAtWrongDepth,
          usedAfterStop' = usedAfterStop,
          resumedClaimed' = resumedClaimed,
          badFiberDelete' = badFiberDelete,
          chargedChangedWithoutLock' = chargedChangedWithoutLock,
          unchangedWaitGhosts,
          secondAttemptInFlight' = secondAttemptInFlight,
          lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
          usedExitedHandle' = usedExitedHandle,
          tailExitsWhileWant' = tailExitsWhileWant,
          lastAction' = ActTakeControl(t),
        }
      } else if (isStopping) {
        // Stop on own thread: abandon (cancel, timeout, crash, OOM, cancelled Finish)
        // or evict (live job evicted for memory -> keeps request & age!).
        val liveB = arenaLiveBytes.get(j)
        val isEvict = (yr != YieldCrash and yr != YieldOom and yr != YieldCancel)
                      and sc == StopEvict and not(isCancelledFinish(j))
        val nextPhase = phase.put(j, if (isEvict) Queued else Abandoned)
        val nextCh = charged.put(j, if (isEvict) reqHostBytes.get(j) else 0)
        val nextFateVal =
          if (isEvict) fate.get(j)
          else if (yr == YieldCrash) FateCrash
          else if (yr == YieldOom) FateOom
          else if (yr == YieldCancel or sc == StopCancel or isCancelledFinish(j)) FateCancelled
          else FateTimeout
        val delivers = not(isEvict) and not(cancelled.get(j)) and nextFateVal != FateCancelled
        val snapPre = {
          ...currentSnap,
          phase: nextPhase,
          charged: nextCh,
          credit: credit.put(j, 0),
          gateNeed: gateNeed.put(j, 0),
          stopRequested: stopRequested.put(j, false),
          stopCause: stopCause.put(j, StopNone),
          want: wantCleared,
        }
        val snapPost = snapPre
        all {
          switching' = switching.put(t, false),
          yieldReason' = yieldReason.put(t, YieldNone),
          currentFiber' = currentFiber.put(t, SchedFiber),
          jobFiber' = jobFiber.put(t, 0),
          inFlight' = nextInFlight,
          sliceRequested' = sliceRequested.put(t, false),
          liveFiber' = liveFiber.put(j, 0),
          ownerThread' = ownerThread.put(j, 0),
          deadFibers' = deadFibers.put(t, deadFibers.get(t) + 1),
          jobPc' = jobPc.put(j, PcNone),
          arena' = arena.put(j, ArenaReleased),
          arenaReleases' = arenaReleases.put(j, arenaReleases.get(j) + 1),
          doubleArenaRelease' = (doubleArenaRelease or arenaReleases.get(j) >= 1),
          obsLiveBytes' = obsLiveBytes - liveB,
          arenaLiveBytes' = arenaLiveBytes.put(j, 0),
          arenaFreeBytes' = arenaFreeBytes.put(j, 0),
          arenaCommitted' = arenaCommitted.put(j, 0),
          runHostBytes' = runHostBytes.put(j, 0),
          runHandles' = runHandles.put(j, 0),
          restarts' = if (isEvict) restarts.put(j, restarts.get(j) + 1) else restarts,
          reqHostBytes' = if (isEvict) reqHostBytes else reqHostBytes.put(j, 0),
          hasRequest' = if (isEvict) hasRequest else hasRequest.put(j, false),
          fate' = fate.put(j, nextFateVal),
          outcomeCount' = if (delivers) outcomeCount.put(j, outcomeCount.get(j) + 1) else outcomeCount,
          phase' = snapPost.phase,
          charged' = snapPost.charged,
          credit' = snapPost.credit,
          gateNeed' = snapPost.gateNeed,
          stopRequested' = snapPost.stopRequested,
          stopCause' = snapPost.stopCause,
          want' = snapPost.want,
          wakeSignalled' = snapPost.wakeSignalled,
          tickerArmed' = snapPost.tickerArmed,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          resumePc' = resumePc,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          pendingDecommit' = pendingDecommit,
          claim' = claim,
          claimedWorkDone' = claimedWorkDone,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          // A stop marked while the latch was still `Armed` lands here.
          latch' = latch.put(j, LatchNone),
          waitMarked' = waitMarked.put(j, false),
          waitMode' = waitMode.put(j, ModeNone),
          waitSeq' = waitSeq,
          fires' = fires,
          apcFailCount' = apcFailCount,
          unsafeSwitch' = unsafeSwitch,
          redirectedSchedFiber' = redirectedSchedFiber,
          switchWhileSwitching' = switchWhileSwitching,
          switchAtWrongDepth' = switchAtWrongDepth,
          usedAfterStop' = usedAfterStop,
          resumedClaimed' = resumedClaimed,
          badFiberDelete' = badFiberDelete,
          chargedChangedWithoutLock' = chargedChangedWithoutLock,
          unchangedWaitGhosts,
          secondAttemptInFlight' = secondAttemptInFlight,
          lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
          usedExitedHandle' = usedExitedHandle,
          tailExitsWhileWant' = tailExitsWhileWant,
          lastAction' = ActTakeControl(t),
        }
      } else if (yr == YieldPark) {
        // Job parked at the gate; `schedGrantParked` resumes it later.
        val snapPre = {
          ...currentSnap,
          phase: phase.put(j, Parked),
          want: wantCleared,
        }
        val snapPost = snapPre
        all {
          switching' = switching.put(t, false),
          yieldReason' = yieldReason.put(t, YieldNone),
          currentFiber' = currentFiber.put(t, SchedFiber),
          jobFiber' = jobFiber.put(t, 0),
          inFlight' = nextInFlight,
          sliceRequested' = sliceRequested.put(t, false),
          jobPc' = jobPc.put(j, PcNotRunning),
          phase' = snapPost.phase,
          charged' = snapPost.charged,
          credit' = snapPost.credit,
          gateNeed' = snapPost.gateNeed,
          stopRequested' = snapPost.stopRequested,
          stopCause' = snapPost.stopCause,
          want' = snapPost.want,
          wakeSignalled' = snapPost.wakeSignalled,
          tickerArmed' = snapPost.tickerArmed,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          deadFibers' = deadFibers,
          ownerThread' = ownerThread,
          liveFiber' = liveFiber,
          resumePc' = resumePc,
          restarts' = restarts,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          arenaCommitted' = arenaCommitted,
          arenaLiveBytes' = arenaLiveBytes,
          arenaFreeBytes' = arenaFreeBytes,
          pendingDecommit' = pendingDecommit,
          reqHostBytes' = reqHostBytes,
          runHostBytes' = runHostBytes,
          runHandles' = runHandles,
          claim' = claim,
          claimedWorkDone' = claimedWorkDone,
          arena' = arena,
          arenaReleases' = arenaReleases,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          fate' = fate,
          hasRequest' = hasRequest,
          outcomeCount' = outcomeCount,
          unchangedWaitState,
          unchangedGhosts,
          lastAction' = ActTakeControl(t),
        }
      } else {
        // Slice end or maintenance yield: move `j` to `Paused`.
        all {
          switching' = switching.put(t, false),
          yieldReason' = yieldReason.put(t, YieldNone),
          currentFiber' = currentFiber.put(t, SchedFiber),
          jobFiber' = jobFiber.put(t, 0),
          want' = wantCleared,
          inFlight' = nextInFlight,
          sliceRequested' = sliceRequested.put(t, false),
          phase' = phase.put(j, Paused),
          jobPc' = jobPc.put(j, PcNotRunning),
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          wakeSignalled' = wakeSignalled,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          deadFibers' = deadFibers,
          ownerThread' = ownerThread,
          liveFiber' = liveFiber,
          resumePc' = resumePc,
          restarts' = restarts,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          unchangedMemoryFields,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          stopRequested' = stopRequested,
          stopCause' = stopCause,
          fate' = fate,
          hasRequest' = hasRequest,
          outcomeCount' = outcomeCount,
          unchangedSchedMeta,
          unchangedGhosts,
          lastAction' = ActTakeControl(t),
        }
      },
    },
  }

  /// Scheduler fiber on thread `t` performs upkeep: deletes one dead fiber
  /// owned by `t` (`DeleteFiber`, step 7 of Section 4.7) while `SchedFiber` is
  /// current (never while the dead fiber is current; Invariant 5).
  action deleteFiber(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    deadFibers.get(t) > 0,
    deadFibers' = deadFibers.put(t, deadFibers.get(t) - 1),
    // Clear `want[t]` once no dead fibers remain (maintenance complete).
    want' = if (deadFibers.get(t) == 1) want.put(t, false) else want,
    depth' = depth,
    jobFiber' = jobFiber,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActDeleteFiber(t),
  }

  /// Scheduler fiber on thread `t` switches in a runnable `Paused` job `j` that
  /// `t` owns (never resuming a claimed or stopped job; Invariant 5).
  action switchIn(t: int, j: int): bool = all {
    t.in(THREADS),
    j.in(JOBS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    deadFibers.get(t) == 0,
    phase.get(j) == Paused,
    ownerThread.get(j) == t,
    claim.get(j) == ClaimNone,
    not(stopRequested.get(j)),
    arena.get(j) == ArenaLive,
    phase' = phase.put(j, Running),
    jobPc' = jobPc.put(j, resumePc.get(j)),
    depth' = depth.put(t, 1),
    jobFiber' = jobFiber.put(t, j),
    currentFiber' = currentFiber.put(t, JobFiber(j)),
    want' = want.put(t, false),
    tickerArmed' = tickerArmed,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedWaitState,
    unchangedGhosts,
    lastAction' = ActSwitchIn({ thread: t, job: j }),
  }

  /// Idle scheduler fiber on thread `t` goes to sleep waiting on `wake` when
  /// it has no dead fibers to delete, no runnable paused job, and no `want`.
  action threadSleep(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    deadFibers.get(t) == 0,
    not(hasRunnablePausedOn(t)),
    not(want.get(t)),
    tState' = tState.put(t, ThreadAsleep),
    wakeSignalled' = wakeSignalled.put(t, false),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadSleep(t),
  }

  /// Sleeping scheduler fiber on thread `t` wakes on `wakeSignalled` (Section 4.7).
  action threadWake(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadAsleep,
    wakeSignalled.get(t),
    tState' = tState.put(t, ThreadLive),
    wakeSignalled' = wakeSignalled.put(t, false),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadWake(t),
  }

  /// Idle worker thread begins exiting: ONLY permitted when it owns NO fiber
  /// (neither live nor dead; Invariant 12) and is on `SchedFiber`. Sets
  /// `tState = ThreadExiting` first as part of the lock-free handshake with
  /// `tickerBusy` (Section 4.3).
  action threadStartExit(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    not(threadOwnsAnyFiber(t)),
    not(want.get(t)),
    tState' = tState.put(t, ThreadExiting),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadStartExit(t),
  }

  /// Exiting worker thread finishes exit (closes its OS handle) ONLY after
  /// `tickerBusy == false` and any queued late APC has been drained (Section 4.3).
  action threadFinishExit(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadExiting,
    not(tickerBusy.get(t)),
    t3Phase.get(t) == T3Idle,
    not(apcQueued.get(t)),
    tState' = tState.put(t, ThreadExited),
    inFlight' = inFlight.put(t, false),
    depth' = depth,
    jobFiber' = jobFiber,
    want' = want,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadFinishExit(t),
  }

  /// Spawn a fresh worker thread into an exited control-block slot `t`.
  action threadRespawn(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadExited,
    not(tickerBusy.get(t)),
    t3Phase.get(t) == T3Idle,
    tState' = tState.put(t, ThreadLive),
    depth' = depth.put(t, 1),
    currentFiber' = currentFiber.put(t, SchedFiber),
    jobFiber' = jobFiber.put(t, 0),
    want' = want.put(t, false),
    inFlight' = inFlight.put(t, false),
    apcQueued' = apcQueued.put(t, false),
    switching' = switching.put(t, false),
    yieldReason' = yieldReason.put(t, YieldNone),
    wakeSignalled' = wakeSignalled.put(t, false),
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested.put(t, false),
    deadFibers' = deadFibers,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    unchangedMemoryFields,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadRespawn(t),
  }

  // --- 4f. Abstract Scheduler Directives, Cancel, Timeout, Crash & Finish ---

  /// Frame helpers for the directive and wait actions below.
  action unchangedThreadsExceptWantWake: bool = all {
    depth' = depth,
    jobFiber' = jobFiber,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    sliceRequested' = sliceRequested,
    deadFibers' = deadFibers,
  }

  action unchangedRunFields: bool = all {
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    finishPolicy' = finishPolicy,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    reqHostBytes' = reqHostBytes,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    fate' = fate,
    hasRequest' = hasRequest,
    outcomeCount' = outcomeCount,
  }

  action unchangedGhostsExceptWait: bool = all {
    obsLiveBytes' = obsLiveBytes,
    apcFailCount' = apcFailCount,
    unsafeSwitch' = unsafeSwitch,
    redirectedSchedFiber' = redirectedSchedFiber,
    switchWhileSwitching' = switchWhileSwitching,
    switchAtWrongDepth' = switchAtWrongDepth,
    doubleArenaRelease' = doubleArenaRelease,
    usedAfterStop' = usedAfterStop,
    resumedClaimed' = resumedClaimed,
    badFiberDelete' = badFiberDelete,
    chargedChangedWithoutLock' = chargedChangedWithoutLock,
    secondAttemptInFlight' = secondAttemptInFlight,
    lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
    usedExitedHandle' = usedExitedHandle,
    tailExitsWhileWant' = tailExitsWhileWant,
  }

  /// Causes the abstract scheduler may stop a job for.
  pure val STOP_CAUSES: Set[StopCause] = Set(StopCancel, StopTimeout, StopEvict)

  /// `Directive::GrantParked { job }`: the scheduler grants a parked job's
  /// gate request under the lock; the job becomes `Paused` on its owner thread
  /// (still holding its slot) and resumes inside its host call.
  action schedGrantParked(j: int): bool = all {
    j.in(JOBS),
    phase.get(j) == Parked,
    not(stopRequested.get(j)),
    gateNeed.get(j) > 0,
    val g = gateNeed.get(j)
    val ow = ownerThread.get(j)
    all {
      charged.get(j) + g <= MAX_CHARGE,
      phase' = phase.put(j, Paused),
      charged' = charged.put(j, charged.get(j) + g),
      credit' = credit.put(j, credit.get(j) + g),
      gateNeed' = gateNeed.put(j, 0),
      wakeSignalled' = if (tState.get(ow) == ThreadAsleep) wakeSignalled.put(ow, true) else wakeSignalled,
      want' = want,
      unchangedThreadsExceptWantWake,
      unchangedRunFields,
      cancelled' = cancelled,
      claim' = claim,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActSchedGrantParked(j),
    },
  }

  /// `Directive::StopRunning { job, cause }`: mark a `Running` job for stop
  /// under the lock, set `want` on its owner and arm the ticker. The owner's
  /// scheduler fiber tears it down at the next safe point (`takeControl`).
  /// A job whose latch is still `Armed` (between `registerWait` and its
  /// yield) is stopped this way too: it abandons after the yield.
  action schedStopRunning(j: int, cause: StopCause): bool = all {
    j.in(JOBS),
    cause.in(STOP_CAUSES),
    phase.get(j) == Running,
    not(stopRequested.get(j)),
    val ow = ownerThread.get(j)
    all {
      stopRequested' = stopRequested.put(j, true),
      stopCause' = stopCause.put(j, cause),
      cancelled' = if (cause == StopCancel) cancelled.put(j, true) else cancelled,
      want' = want.put(ow, true),
      tickerArmed' = if (tState.get(ow) == ThreadLive and jobFiber.get(ow) != 0) true else tickerArmed,
      wakeSignalled' = wakeSignalled,
      unchangedThreadsExceptWantWake,
      unchangedRunFields,
      phase' = phase,
      charged' = charged,
      credit' = credit,
      gateNeed' = gateNeed,
      claim' = claim,
      unchangedWaitState,
      unchangedGhosts,
      lastAction' = ActSchedStopRunning({ job: j, cause: cause }),
    },
  }

  /// `Directive::Claim { job, cause }` for a `Paused` or `Parked` job: mark the
  /// stop under the lock so any thread can claim, reap and finalise it
  /// (`claimJob(_, j, true)` -> `reapClaimed` -> `finaliseClaim`) without
  /// waiting for its owner thread. Dead-fiber upkeep returns to the owner.
  action schedClaim(j: int, cause: StopCause): bool = all {
    j.in(JOBS),
    cause.in(STOP_CAUSES),
    phase.get(j) == Paused or phase.get(j) == Parked,
    not(stopRequested.get(j)),
    stopRequested' = stopRequested.put(j, true),
    stopCause' = stopCause.put(j, cause),
    cancelled' = if (cause == StopCancel) cancelled.put(j, true) else cancelled,
    want' = want,
    wakeSignalled' = wakeSignalled,
    unchangedThreadsExceptWantWake,
    unchangedRunFields,
    phase' = phase,
    charged' = charged,
    credit' = credit,
    gateNeed' = gateNeed,
    claim' = claim,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActSchedClaim({ job: j, cause: cause }),
  }

  /// `Directive::Preempt { thread }`: the scheduler ends the running slice on
  /// thread `t` (fairness is its business); `want` + ticker do the rest.
  action schedPreempt(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    jobFiber.get(t) != 0,
    not(want.get(t)),
    want' = want.put(t, true),
    sliceRequested' = sliceRequested.put(t, true),
    tickerArmed' = true,
    depth' = depth,
    jobFiber' = jobFiber,
    inFlight' = inFlight,
    apcQueued' = apcQueued,
    currentFiber' = currentFiber,
    switching' = switching,
    yieldReason' = yieldReason,
    tState' = tState,
    wakeSignalled' = wakeSignalled,
    tickerBusy' = tickerBusy,
    t3Phase' = t3Phase,
    deadFibers' = deadFibers,
    unchangedRunFields,
    phase' = phase,
    charged' = charged,
    credit' = credit,
    gateNeed' = gateNeed,
    claim' = claim,
    cancelled' = cancelled,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    unchangedWaitState,
    unchangedGhosts,
    lastAction' = ActSchedPreempt(t),
  }

  /// Cancel job `j` (Section 3.5):
  /// - `Queued`: dropped immediately, request released, no answer.
  /// - Admitted with `on_cancel: Finish`: keeps running with its answer
  ///   dropped. Stopping it, like stopping an `on_cancel: Stop` job, is the
  ///   scheduler's directive (`schedStopRunning`, `schedClaim`, `stopWaiter`
  ///   with `StopCancel`).
  action cancel(j: int): bool = all {
    j.in(JOBS),
    not(cancelled.get(j)),
    phase.get(j) == Queued or (isAdmittedPhase(phase.get(j)) and finishPolicy.get(j)),
    cancelled' = cancelled.put(j, true),
    phase' = if (phase.get(j) == Queued) phase.put(j, Dropped) else phase,
    hasRequest' = if (phase.get(j) == Queued) hasRequest.put(j, false) else hasRequest,
    reqHostBytes' = if (phase.get(j) == Queued) reqHostBytes.put(j, 0) else reqHostBytes,
    charged' = if (phase.get(j) == Queued) charged.put(j, 0) else charged,
    fate' = if (phase.get(j) == Queued) fate.put(j, FateCancelled) else fate,
    unchangedThreads,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    finishPolicy' = finishPolicy,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    outcomeCount' = outcomeCount,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActCancel(j),
  }

  /// Deadline expiry of a `Queued` job: dropped, request released, delivers
  /// `Timeout` once. An admitted job's deadline is a scheduler directive with
  /// cause `StopTimeout`.
  action timeout(j: int): bool = all {
    j.in(JOBS),
    phase.get(j) == Queued,
    phase' = phase.put(j, Dropped),
    hasRequest' = hasRequest.put(j, false),
    reqHostBytes' = reqHostBytes.put(j, 0),
    charged' = charged.put(j, 0),
    fate' = fate.put(j, FateTimeout),
    outcomeCount' = if (cancelled.get(j)) outcomeCount else outcomeCount.put(j, outcomeCount.get(j) + 1),
    unchangedThreads,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    credit' = credit,
    arenaCommitted' = arenaCommitted,
    arenaLiveBytes' = arenaLiveBytes,
    arenaFreeBytes' = arenaFreeBytes,
    pendingDecommit' = pendingDecommit,
    runHostBytes' = runHostBytes,
    runHandles' = runHandles,
    gateNeed' = gateNeed,
    claim' = claim,
    claimedWorkDone' = claimedWorkDone,
    arena' = arena,
    arenaReleases' = arenaReleases,
    ownsResource' = ownsResource,
    holdsHostLock' = holdsHostLock,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActTimeout(j),
  }

  // --- 4g. Waiting Effects (`registerWait` -> `waitYield` -> `takeControlWait`)

  /// A waiting effect registers its wait inside its host call: depth >= 1
  /// (the model registers at the outermost host frame, depth 1, where the
  /// yield happens), owns nothing (Rule R2), and marks the run as waiting.
  /// The latch is armed with a fresh `seq`, so a late wake of an older
  /// registration cannot fire this one.
  action registerWait(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    all {
      depth.get(t) == 1,
      jobPc.get(j) == PcInHost,
      not(ownsResource.get(j)),
      not(holdsHostLock.get(j)),
      not(stopRequested.get(j)),
      latch.get(j) != Armed and latch.get(j) != LatchParked,
      latch' = latch.put(j, Armed),
      waitSeq' = waitSeq.put(j, waitSeq.get(j) + 1),
      fires' = fires.put(j, 0),
      waitMarked' = waitMarked.put(j, true),
      waitMode' = waitMode.put(j, ModeNone),
      tickerArmed' = tickerArmed,
      jobPc' = jobPc.put(j, PcAtWait),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedGhosts,
      lastAction' = ActRegisterWait(j),
    },
  }

  /// The waiting effect yields to the scheduler fiber (`YieldWait`) at
  /// depth 1 with nothing owned; it resumes inside its host call.
  action waitYield(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtWait,
    val t = ownerThread.get(j)
    all {
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldWait),
      jobPc' = jobPc.put(j, PcNotRunning),
      resumePc' = resumePc.put(j, PcInHost),
      unsafeSwitch' = (unsafeSwitch or ownsResource.get(j) or holdsHostLock.get(j)),
      switchAtWrongDepth' = (switchAtWrongDepth or depth.get(t) != 1),
      switchWhileSwitching' = (switchWhileSwitching or switching.get(t)),
      depth' = depth,
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      obsLiveBytes' = obsLiveBytes,
      apcFailCount' = apcFailCount,
      redirectedSchedFiber' = redirectedSchedFiber,
      doubleArenaRelease' = doubleArenaRelease,
      usedAfterStop' = usedAfterStop,
      resumedClaimed' = resumedClaimed,
      badFiberDelete' = badFiberDelete,
      chargedChangedWithoutLock' = chargedChangedWithoutLock,
      unchangedWaitGhosts,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActWaitYield(j),
    },
  }

  /// The scheduler fiber on thread `t` handles a `YieldWait` (a stop marked
  /// before the yield is handled by `takeControl`, which abandons the job).
  /// Under the lock it compare-and-swaps the latch `Armed -> Parked`:
  /// - Success, `Directive::Wait { mode: Detached }`: the job becomes
  ///   `WaitingIo`, gives its slot back, and its free arena pages are purged.
  /// - Success, `Directive::Wait { mode: InSlot }`: the job becomes
  ///   `WaitingInSlot` and keeps its slot.
  /// - Failure (the latch already `Fired`: an early wake or deadline): the
  ///   job resumes at once on `t`, inside its host call, never having
  ///   released its slot. `mode` is ignored.
  action takeControlWait(t: int, mode: WaitMode): bool = all {
    t.in(THREADS),
    mode == Detached or mode == InSlot,
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    switching.get(t),
    yieldReason.get(t) == YieldWait,
    depth.get(t) == 1,
    val j = jobFiber.get(t)
    all {
      j != 0,
      not(stopRequested.get(j)),
      if (latch.get(j) == Armed) {
        val f = if (mode == Detached) arenaFreeBytes.get(j) else 0
        all {
          latch' = latch.put(j, LatchParked),
          waitMode' = waitMode.put(j, mode),
          phase' = phase.put(j, if (mode == Detached) WaitingIo else WaitingInSlot),
          arenaFreeBytes' = arenaFreeBytes.put(j, arenaFreeBytes.get(j) - f),
          arenaCommitted' = arenaCommitted.put(j, arenaCommitted.get(j) - f),
          charged' = charged.put(j, charged.get(j) - f),
          switching' = switching.put(t, false),
          yieldReason' = yieldReason.put(t, YieldNone),
          currentFiber' = currentFiber.put(t, SchedFiber),
          jobFiber' = jobFiber.put(t, 0),
          want' = want.put(t, false),
          sliceRequested' = sliceRequested.put(t, false),
          jobPc' = jobPc.put(j, PcNotRunning),
        }
      } else all {
        isFired(latch.get(j)),
        latch' = latch,
        waitMode' = waitMode.put(j, ModeNone),
        phase' = phase,
        arenaFreeBytes' = arenaFreeBytes,
        arenaCommitted' = arenaCommitted,
        charged' = charged,
        switching' = switching.put(t, false),
        yieldReason' = yieldReason.put(t, YieldNone),
        currentFiber' = currentFiber,
        jobFiber' = jobFiber,
        want' = want,
        sliceRequested' = sliceRequested,
        jobPc' = jobPc.put(j, PcInHost),
      },
      waitSeq' = waitSeq,
      fires' = fires,
      waitMarked' = if (latch.get(j) == Armed) waitMarked else waitMarked.put(j, false),
      tickerArmed' = tickerArmed,
      depth' = depth,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      deadFibers' = deadFibers,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      credit' = credit,
      arenaLiveBytes' = arenaLiveBytes,
      pendingDecommit' = pendingDecommit,
      reqHostBytes' = reqHostBytes,
      runHostBytes' = runHostBytes,
      runHandles' = runHandles,
      gateNeed' = gateNeed,
      claim' = claim,
      claimedWorkDone' = claimedWorkDone,
      arena' = arena,
      arenaReleases' = arenaReleases,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedGhosts,
      lastAction' = ActTakeControlWait({ thread: t, mode: mode }),
    },
  }

  /// Fire job `j`'s latch with `cause` (one compare-and-swap into `Fired`;
  /// whichever of wake, deadline or stop gets there first wins):
  /// - `Armed -> Fired`: an early fire; nothing else happens (the yield's
  ///   own compare-and-swap will fail and the job resumes at once).
  /// - `Parked -> Fired`: a detached waiter becomes `ReadyIo` (it still needs
  ///   a slot); an in-slot waiter becomes `Paused` on its owner thread.
  /// - Anything else (already fired, or no live registration): a late wake,
  ///   a no-op.
  action fireLatch(j: int, cause: FireCause): bool = all {
    j.in(JOBS),
    waitSeq.get(j) > 0,
    val l = latch.get(j)
    val live = l == Armed or l == LatchParked
    val ow = ownerThread.get(j)
    val toPaused = l == LatchParked and phase.get(j) == WaitingInSlot
    val toReady = l == LatchParked and phase.get(j) == WaitingIo
    all {
      latch' = if (live) latch.put(j, Fired(cause)) else latch,
      fires' = if (live) fires.put(j, fires.get(j) + 1) else fires,
      doubleFire' = (doubleFire or (live and fires.get(j) >= 1)),
      lostWake' = (lostWake or (l == LatchParked and not(toPaused or toReady))),
      phase' =
        if (toPaused) phase.put(j, Paused)
        else if (toReady) phase.put(j, ReadyIo)
        else phase,
      waitMarked' = if (toPaused) waitMarked.put(j, false) else waitMarked,
      waitMode' = if (toPaused) waitMode.put(j, ModeNone) else waitMode,
      wakeSignalled' =
        if (toPaused and tState.get(ow) == ThreadAsleep) wakeSignalled.put(ow, true)
        else wakeSignalled,
      waitSeq' = waitSeq,
      tickerArmed' = tickerArmed,
      want' = want,
      unchangedThreadsExceptWantWake,
      unchangedRunFields,
      charged' = charged,
      credit' = credit,
      gateNeed' = gateNeed,
      claim' = claim,
      cancelled' = cancelled,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      resumedWithoutSlot' = resumedWithoutSlot,
      waitingResumedAfterStop' = waitingResumedAfterStop,
      unchangedGhostsExceptWait,
    },
  }

  /// The awaited I/O completed (`WakeCause::Ready`).
  action wake(j: int): bool = all {
    fireLatch(j, FireReady),
    lastAction' = ActWake(j),
  }

  /// The wait's deadline passed (`WakeCause::Deadline`).
  action deadlineFires(j: int): bool = all {
    fireLatch(j, FireDeadline),
    lastAction' = ActDeadlineFires(j),
  }

  /// `Directive::Resume { job }`: a woken detached job needs a slot again.
  /// Under the lock the scheduler gives it one; it becomes `Paused` on its
  /// owner thread (the fiber is pinned there) and `switchIn` resumes it.
  action schedResume(t: int, j: int): bool = all {
    t.in(THREADS),
    j.in(JOBS),
    phase.get(j) == ReadyIo,
    ownerThread.get(j) == t,
    claim.get(j) == ClaimNone,
    not(stopRequested.get(j)),
    slotFree,
    phase' = phase.put(j, Paused),
    waitMarked' = waitMarked.put(j, false),
    waitMode' = waitMode.put(j, ModeNone),
    latch' = latch,
    waitSeq' = waitSeq,
    fires' = fires,
    resumedWithoutSlot' = (resumedWithoutSlot or not(slotFree)),
    waitingResumedAfterStop' =
      (waitingResumedAfterStop or stopRequested.get(j) or latch.get(j) == Fired(FireStop)),
    lostWake' = lostWake,
    doubleFire' = doubleFire,
    wakeSignalled' = if (tState.get(t) == ThreadAsleep) wakeSignalled.put(t, true) else wakeSignalled,
    want' = want,
    tickerArmed' = tickerArmed,
    unchangedThreadsExceptWantWake,
    unchangedRunFields,
    charged' = charged,
    credit' = credit,
    gateNeed' = gateNeed,
    claim' = claim,
    cancelled' = cancelled,
    stopRequested' = stopRequested,
    stopCause' = stopCause,
    unchangedGhostsExceptWait,
    lastAction' = ActSchedResume({ thread: t, job: j }),
  }

  /// Stop a waiting or ready job (`WaitingIo`, `ReadyIo`, `WaitingInSlot`):
  /// the stopper fires a parked latch with `FireStop`, marks the stop, and
  /// claims the job for the reaper, all in constant work under the lock. It
  /// touches neither the arena nor the owner thread; the fiber is never
  /// resumed. A later wake finds the latch fired and is a no-op.
  action stopWaiter(j: int, cause: StopCause): bool = all {
    j.in(JOBS),
    cause.in(STOP_CAUSES),
    phase.get(j) == WaitingIo or phase.get(j) == ReadyIo or phase.get(j) == WaitingInSlot,
    claim.get(j) == ClaimNone,
    not(stopRequested.get(j)),
    val parked = latch.get(j) == LatchParked
    all {
      latch' = if (parked) latch.put(j, Fired(FireStop)) else latch,
      fires' = if (parked) fires.put(j, fires.get(j) + 1) else fires,
      doubleFire' = (doubleFire or (parked and fires.get(j) >= 1)),
      claim' = claim.put(j, ClaimedReap(REAPER)),
      stopRequested' = stopRequested.put(j, true),
      stopCause' = stopCause.put(j, cause),
      cancelled' = if (cause == StopCancel) cancelled.put(j, true) else cancelled,
      waitSeq' = waitSeq,
      waitMarked' = waitMarked,
      waitMode' = waitMode,
      tickerArmed' = tickerArmed,
      lostWake' = lostWake,
      resumedWithoutSlot' = resumedWithoutSlot,
      waitingResumedAfterStop' = waitingResumedAfterStop,
      want' = want,
      wakeSignalled' = wakeSignalled,
      unchangedThreadsExceptWantWake,
      unchangedRunFields,
      phase' = phase,
      charged' = charged,
      credit' = credit,
      gateNeed' = gateNeed,
      unchangedGhostsExceptWait,
      lastAction' = ActStopWaiter({ job: j, cause: cause }),
    },
  }

  /// The reaper takes a claim handed over by `stopWaiter`: it drops the run's
  /// host possessions, releases the arena wholesale (subtracting its live
  /// bytes from `obsLiveBytes`), deletes the never-again-current fiber
  /// itself, and under the lock re-queues (eviction) or abandons the job.
  /// Neither the owner thread nor the UI thread does any of this work.
  action reaperReap(j: int): bool = all {
    j.in(JOBS),
    claim.get(j) == ClaimedReap(REAPER),
    arena.get(j) == ArenaLive,
    val ow = ownerThread.get(j)
    val sc = stopCause.get(j)
    val liveB = arenaLiveBytes.get(j)
    val isEvict = sc == StopEvict and not(isCancelledFinish(j))
    val deliversTimeout = not(isEvict) and sc == StopTimeout and not(cancelled.get(j))
    all {
      arena' = arena.put(j, ArenaReleased),
      arenaReleases' = arenaReleases.put(j, arenaReleases.get(j) + 1),
      doubleArenaRelease' = (doubleArenaRelease or arenaReleases.get(j) >= 1),
      obsLiveBytes' = obsLiveBytes - liveB,
      arenaLiveBytes' = arenaLiveBytes.put(j, 0),
      arenaFreeBytes' = arenaFreeBytes.put(j, 0),
      arenaCommitted' = arenaCommitted.put(j, 0),
      credit' = credit.put(j, 0),
      runHostBytes' = runHostBytes.put(j, 0),
      runHandles' = runHandles.put(j, 0),
      pendingDecommit' = pendingDecommit.put(j, 0),
      gateNeed' = gateNeed.put(j, 0),
      charged' = charged.put(j, if (isEvict) reqHostBytes.get(j) else 0),
      phase' = phase.put(j, if (isEvict) Queued else Abandoned),
      reqHostBytes' = if (isEvict) reqHostBytes else reqHostBytes.put(j, 0),
      hasRequest' = if (isEvict) hasRequest else hasRequest.put(j, false),
      fate' =
        if (isEvict) fate
        else if (deliversTimeout) fate.put(j, FateTimeout)
        else fate.put(j, FateCancelled),
      outcomeCount' = if (deliversTimeout) outcomeCount.put(j, outcomeCount.get(j) + 1) else outcomeCount,
      restarts' = if (isEvict) restarts.put(j, restarts.get(j) + 1) else restarts,
      claim' = claim.put(j, ClaimNone),
      claimedWorkDone' = claimedWorkDone.put(j, false),
      stopRequested' = stopRequested.put(j, false),
      stopCause' = stopCause.put(j, StopNone),
      // DeleteFiber on a fiber that is current on no thread.
      liveFiber' = liveFiber.put(j, 0),
      ownerThread' = ownerThread.put(j, 0),
      jobPc' = jobPc.put(j, PcNone),
      badFiberDelete' = (badFiberDelete or THREADS.exists(t => currentFiber.get(t) == JobFiber(j))),
      latch' = latch.put(j, LatchNone),
      waitMarked' = waitMarked.put(j, false),
      waitMode' = waitMode.put(j, ModeNone),
      waitSeq' = waitSeq,
      fires' = fires,
      tickerArmed' = tickerArmed,
      unchangedThreads,
      resumePc' = resumePc,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      apcFailCount' = apcFailCount,
      unsafeSwitch' = unsafeSwitch,
      redirectedSchedFiber' = redirectedSchedFiber,
      switchWhileSwitching' = switchWhileSwitching,
      switchAtWrongDepth' = switchAtWrongDepth,
      usedAfterStop' = usedAfterStop,
      resumedClaimed' = resumedClaimed,
      chargedChangedWithoutLock' = chargedChangedWithoutLock,
      unchangedWaitGhosts,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActReaperReap(j),
    },
  }
  /// `roc_crashed` on a worker job (Section 4.4, 4.8): drops locals, raises
  /// `depth = 1` if called from Roc, and initiates abandon switch (`YieldCrash`).
  action crash(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    all {
      (jobPc.get(j) == PcInRoc and depth.get(t) == 0)
      or (jobPc.get(j) == PcInHost and depth.get(t) == 1 and not(ownsResource.get(j)) and not(holdsHostLock.get(j))),
      depth' = depth.put(t, 1),
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldCrash),
      jobPc' = jobPc.put(j, PcNotRunning),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActCrash(j),
    },
  }

  /// Normal return from the Roc call (Section 4.3 fiber entry: `depth = 1`
  /// then hand back to the scheduler fiber with `YieldFinish`).
  action finish(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    val t = ownerThread.get(j)
    all {
      jobPc.get(j) == PcInRoc,
      depth.get(t) == 0,
      not(ownsResource.get(j)),
      not(holdsHostLock.get(j)),
      depth' = depth.put(t, 1),
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldFinish),
      jobPc' = jobPc.put(j, PcNotRunning),
      jobFiber' = jobFiber,
      want' = want,
      inFlight' = inFlight,
      apcQueued' = apcQueued,
      currentFiber' = currentFiber,
      tState' = tState,
      wakeSignalled' = wakeSignalled,
      tickerBusy' = tickerBusy,
      t3Phase' = t3Phase,
      sliceRequested' = sliceRequested,
      deadFibers' = deadFibers,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      ownsResource' = ownsResource,
      holdsHostLock' = holdsHostLock,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActFinish(j),
    },
  }

  // --- 4h. Subsystem-Grouped Top-Level Step Relation -----------------------

  action hostAndAllocStep: bool = any {
    { nondet j = JOBS.oneOf(); nondet owns = Set(false, true).oneOf(); enterHost(j, owns) },
    { nondet j = JOBS.oneOf(); dropLocals(j) },
    { nondet t = THREADS.oneOf(); lowerDepth(t) },
    { nondet t = THREADS.oneOf(); recheckWant(t) },
    { nondet t = THREADS.oneOf(); raiseAndYield(t) },
    { nondet j = JOBS.oneOf(); allocFromCredit(j) },
    { nondet j = JOBS.oneOf(); reuseArenaFree(j) },
    { nondet j = JOBS.oneOf(); freeArenaBlock(j) },
    { nondet j = JOBS.oneOf(); takeHostBytes(j) },
    { nondet j = JOBS.oneOf(); purgeAtTail(j) },
  }

  action memoryAndClaimStep: bool = any {
    { nondet j = JOBS.oneOf(); nondet g = GATE_ASKS.oneOf(); gateReserve(j, g) },
    { nondet j = JOBS.oneOf(); gateGrant(j) },
    { nondet j = JOBS.oneOf(); gateFail(j) },
    { nondet j = JOBS.oneOf(); gateStop(j) },
    { nondet j = JOBS.oneOf(); gatePark(j) },
    {
      nondet c = THREADS.union(Set(0)).oneOf()
      nondet j = JOBS.oneOf()
      nondet r = Set(false, true).oneOf()
      claimJob(c, j, r)
    },
    { nondet j = JOBS.oneOf(); purgeClaimed(j) },
    { nondet j = JOBS.oneOf(); reapClaimed(j) },
    { nondet j = JOBS.oneOf(); finaliseClaim(j) },
  }

  action clockAndT3Step: bool = any {
    { nondet t = THREADS.oneOf(); requestSlice(t) },
    { nondet t = THREADS.oneOf(); tickerAttemptApc(t) },
    { nondet t = THREADS.oneOf(); apcFails(t) },
    { nondet t = THREADS.oneOf(); nondet ipOk = Set(false, true).oneOf(); refuseApc(t, ipOk) },
    { nondet t = THREADS.oneOf(); apcSwitch(t) },
    tickerDisarm,
    { nondet t = THREADS.oneOf(); t3MarkBusy(t) },
    { nondet t = THREADS.oneOf(); t3Suspend(t) },
    { nondet t = THREADS.oneOf(); nondet ipOk = Set(false, true).oneOf(); t3InspectRedirect(t, ipOk) },
    { nondet t = THREADS.oneOf(); t3Resume(t) },
    { nondet t = THREADS.oneOf(); t3TrampolineSwitch(t) },
  }

  action schedulerStep: bool = any {
    { nondet t = THREADS.oneOf(); nondet j = JOBS.oneOf(); schedStart(t, j) },
    { nondet j = JOBS.oneOf(); schedGrantParked(j) },
    { nondet j = JOBS.oneOf(); nondet c = STOP_CAUSES.oneOf(); schedStopRunning(j, c) },
    { nondet j = JOBS.oneOf(); nondet c = STOP_CAUSES.oneOf(); schedClaim(j, c) },
    { nondet t = THREADS.oneOf(); schedPreempt(t) },
    { nondet t = THREADS.oneOf(); nondet j = JOBS.oneOf(); schedResume(t, j) },
    { nondet t = THREADS.oneOf(); takeControl(t) },
    { nondet t = THREADS.oneOf(); deleteFiber(t) },
    { nondet t = THREADS.oneOf(); nondet j = JOBS.oneOf(); switchIn(t, j) },
    { nondet t = THREADS.oneOf(); threadSleep(t) },
    { nondet t = THREADS.oneOf(); threadWake(t) },
    { nondet t = THREADS.oneOf(); threadStartExit(t) },
    { nondet t = THREADS.oneOf(); threadFinishExit(t) },
    { nondet t = THREADS.oneOf(); threadRespawn(t) },
  }

  action endingAndEnvStep: bool = any {
    {
      nondet j = JOBS.oneOf()
      nondet fp = Set(false, true).oneOf()
      submitRequest(j, fp)
    },
    { nondet j = JOBS.oneOf(); cancel(j) },
    { nondet j = JOBS.oneOf(); timeout(j) },
    { nondet j = JOBS.oneOf(); crash(j) },
    { nondet j = JOBS.oneOf(); finish(j) },
  }

  action waitStep: bool = any {
    { nondet j = JOBS.oneOf(); registerWait(j) },
    { nondet j = JOBS.oneOf(); waitYield(j) },
    { nondet t = THREADS.oneOf(); nondet m = Set(Detached, InSlot).oneOf(); takeControlWait(t, m) },
    { nondet j = JOBS.oneOf(); wake(j) },
    { nondet j = JOBS.oneOf(); deadlineFires(j) },
    { nondet j = JOBS.oneOf(); nondet c = STOP_CAUSES.oneOf(); stopWaiter(j, c) },
    { nondet j = JOBS.oneOf(); reaperReap(j) },
  }

  action step: bool = any {
    hostAndAllocStep,
    memoryAndClaimStep,
    clockAndT3Step,
    schedulerStep,
    endingAndEnvStep,
    waitStep,
  }

  // =========================================================================
  // 5. Safety Invariants (Section 6, Invariants 1-12 + Bounded Progress Safety)
  // =========================================================================

  /// Invariant 1: Switch only at a safe point; scheduler fiber never redirected;
  /// no non-running job holds a host lock.
  val invSafeSwitch: bool = and {
    not(unsafeSwitch),
    not(redirectedSchedFiber),
    JOBS.forall(j => phase.get(j) != Running implies not(holdsHostLock.get(j))),
    JOBS.forall(j =>
      (phase.get(j) == Running and switching.get(ownerThread.get(j)))
        implies not(holdsHostLock.get(j))
    ),
    // A wait yield happens only after `registerWait` marked the run.
    THREADS.forall(t =>
      (switching.get(t) and yieldReason.get(t) == YieldWait) implies (
        jobFiber.get(t) != 0
        and waitMarked.get(jobFiber.get(t))
        and latch.get(jobFiber.get(t)) != LatchNone
        and depth.get(t) == 1
      )
    ),
  }

  /// Invariant 2: No switch while switching; every switch happens at depth 1;
  /// scheduler fiber always runs at depth 1 with `jobFiber == 0`.
  val invSwitchDepthOne: bool = and {
    not(switchWhileSwitching),
    not(switchAtWrongDepth),
    THREADS.forall(t => depth.get(t) >= 0 and depth.get(t) <= 2),
    THREADS.forall(t => switching.get(t) implies depth.get(t) == 1),
    THREADS.forall(t =>
      currentFiber.get(t) == SchedFiber implies (depth.get(t) == 1 and jobFiber.get(t) == 0)
    ),
    JOBS.forall(j =>
      phase.get(j) == Running implies (
        ownerThread.get(j).in(THREADS)
        and jobFiber.get(ownerThread.get(j)) == j
        and currentFiber.get(ownerThread.get(j)) == JobFiber(j)
      )
    ),
  }

  /// Invariant 3: Nothing owned at a switch, a claim, or a stop (Rule R2).
  val invNothingOwnedAtSwitch: bool = and {
    JOBS.forall(j => phase.get(j) != Running implies not(ownsResource.get(j))),
    JOBS.forall(j => claim.get(j) != ClaimNone implies not(ownsResource.get(j))),
    JOBS.forall(j =>
      (phase.get(j) == Running and switching.get(ownerThread.get(j)))
        implies not(ownsResource.get(j))
    ),
    JOBS.forall(j =>
      (jobPc.get(j) != PcInHost) implies not(ownsResource.get(j))
    ),
    // Nothing owned from `registerWait` through the wait yield and the wait.
    JOBS.forall(j =>
      (jobPc.get(j) == PcAtWait or latch.get(j) == Armed or latch.get(j) == LatchParked)
        implies (not(ownsResource.get(j)) and not(holdsHostLock.get(j)))
    ),
  }

  /// Invariant 4: A run's arena is released at most once and exactly once on
  /// finish/abandon; `obsLiveBytes` equals the exact sum over live arenas.
  val invArenaReleaseAndObs: bool = and {
    not(doubleArenaRelease),
    JOBS.forall(j => arenaReleases.get(j) >= 0 and arenaReleases.get(j) <= 1),
    JOBS.forall(j =>
      arena.get(j) == ArenaLive implies (
        arenaReleases.get(j) == 0
        and isAdmittedPhase(phase.get(j))
        and arenaLiveBytes.get(j) >= 0
        and arenaFreeBytes.get(j) >= 0
        and arenaCommitted.get(j) == arenaLiveBytes.get(j) + arenaFreeBytes.get(j)
      )
    ),
    JOBS.forall(j =>
      arena.get(j) == ArenaReleased implies (
        arenaReleases.get(j) == 1
        and arenaLiveBytes.get(j) == 0
        and arenaFreeBytes.get(j) == 0
        and arenaCommitted.get(j) == 0
      )
    ),
    JOBS.forall(j =>
      (phase.get(j) == Finished or phase.get(j) == Abandoned) implies (
        arena.get(j) == ArenaReleased and arenaReleases.get(j) == 1
      )
    ),
    obsLiveBytes == JOBS.fold(0, (acc, j) =>
      if (arena.get(j) == ArenaLive) acc + arenaLiveBytes.get(j) else acc
    ),
  }

  /// Invariant 5: No use after stop; a claimed job is not resumed; a fiber is
  /// deleted only by its owner and only while not current.
  val invNoUseAfterStopAndClaimSafe: bool = and {
    not(usedAfterStop),
    not(resumedClaimed),
    not(badFiberDelete),
    JOBS.forall(j =>
      claim.get(j) != ClaimNone implies (
        phase.get(j) == Paused or phase.get(j) == Parked
        or (claim.get(j) == ClaimedReap(REAPER) and isAdmittedPhase(phase.get(j)))
      )
    ),
    JOBS.forall(j =>
      phase.get(j) == Running implies (claim.get(j) == ClaimNone and arena.get(j) == ArenaLive)
    ),
    JOBS.forall(j =>
      liveFiber.get(j) != 0 implies (isAdmittedPhase(phase.get(j)) and liveFiber.get(j) == ownerThread.get(j))
    ),
  }

  /// Invariant 6: At most one terminal outcome per request; an evicted job
  /// keeps its request part and has no terminal outcome yet.
  val invAtMostOneOutcome: bool = and {
    JOBS.forall(j => outcomeCount.get(j) >= 0 and outcomeCount.get(j) <= 1),
    JOBS.forall(j =>
      (phase.get(j) == Queued or isAdmittedPhase(phase.get(j))) implies (
        hasRequest.get(j) and outcomeCount.get(j) == 0 and reqHostBytes.get(j) == REQ_BYTES
      )
    ),
    JOBS.forall(j =>
      (phase.get(j) == Finished or phase.get(j) == Abandoned or phase.get(j) == Dropped)
        implies not(hasRequest.get(j))
    ),
  }

  /// Invariant 10: At most one attempt in flight per thread; `inFlight` protocol
  /// respected; late or mid-switch delivery changes no phase.
  val invOneAttemptInFlight: bool = and {
    not(secondAttemptInFlight),
    not(lateDeliveryChangedPhase),
    THREADS.forall(t => apcQueued.get(t) implies inFlight.get(t)),
    THREADS.forall(t =>
      (switching.get(t) and yieldReason.get(t) == YieldClock) implies inFlight.get(t)
    ),
    THREADS.forall(t =>
      (jobFiber.get(t) != 0 and jobPc.get(jobFiber.get(t)) == PcT3Trampoline)
        implies (inFlight.get(t) and not(apcQueued.get(t)))
    ),
    THREADS.forall(t =>
      (want.get(t) and tState.get(t) == ThreadLive and jobFiber.get(t) != 0)
        implies tickerArmed
    ),
  }

  /// Invariant 11: No leak on finish, abandon, or evict.
  val invNoLeakOnExit: bool = and {
    JOBS.forall(j =>
      not(isAdmittedPhase(phase.get(j))) implies (
        credit.get(j) == 0
        and runHostBytes.get(j) == 0
        and runHandles.get(j) == 0
        and arenaCommitted.get(j) == 0
        and arenaLiveBytes.get(j) == 0
        and arenaFreeBytes.get(j) == 0
        and pendingDecommit.get(j) == 0
        and liveFiber.get(j) == 0
        and claim.get(j) == ClaimNone
        and gateNeed.get(j) == 0
      )
    ),
    JOBS.forall(j =>
      (phase.get(j) == Idle or phase.get(j) == Finished or phase.get(j) == Abandoned or phase.get(j) == Dropped)
        implies (not(hasRequest.get(j)) and reqHostBytes.get(j) == 0 and charged.get(j) == 0)
    ),
    THREADS.forall(t => deadFibers.get(t) >= 0),
  }

  /// Invariant 12: A thread owning a job's fiber (live or dead) does not exit,
  /// and the ticker never uses the handle of a thread that has finished exiting.
  val invThreadLifetimeSafe: bool = and {
    not(usedExitedHandle),
    THREADS.forall(t =>
      (tState.get(t) == ThreadExiting or tState.get(t) == ThreadExited) implies (
        not(threadOwnsAnyFiber(t))
        and jobFiber.get(t) == 0
        and currentFiber.get(t) == SchedFiber
        and not(switching.get(t))
      )
    ),
    THREADS.forall(t =>
      tState.get(t) == ThreadExited implies (
        not(tickerBusy.get(t))
        and t3Phase.get(t) == T3Idle
        and not(apcQueued.get(t))
      )
    ),
  }

  /// Progress safety invariants (Section 6):
  /// - No tail exit misses an active `want` (`tailExitsWhileWant == 0`).
  /// - No lost wakeup on sleeping threads with dead fibers, runnable paused jobs,
  ///   or `want` set.
  val invProgressSafety: bool = and {
    tailExitsWhileWant == 0,
    THREADS.forall(t =>
      (tState.get(t) == ThreadAsleep and (deadFibers.get(t) > 0 or hasRunnablePausedOn(t) or want.get(t)))
        implies wakeSignalled.get(t)
    ),
  }

  /// Wait 1: no lost wake. A parked latch always has a waiter to wake, and a
  /// waiter whose latch fired has been moved on (or claimed by the reaper).
  val invNoLostWake: bool = and {
    not(lostWake),
    JOBS.forall(j =>
      latch.get(j) == LatchParked implies (phase.get(j) == WaitingIo or phase.get(j) == WaitingInSlot)
    ),
    JOBS.forall(j =>
      (phase.get(j) == WaitingIo or phase.get(j) == WaitingInSlot) implies (
        latch.get(j) == LatchParked
        or (claim.get(j) == ClaimedReap(REAPER) and latch.get(j) == Fired(FireStop))
      )
    ),
    JOBS.forall(j => phase.get(j) == ReadyIo implies isFired(latch.get(j))),
  }

  /// Wait 2: each registration's latch fires at most once.
  val invOneWakePerRegistration: bool = and {
    not(doubleFire),
    JOBS.forall(j => fires.get(j) >= 0 and fires.get(j) <= 1),
    JOBS.forall(j => isFired(latch.get(j)) implies fires.get(j) == 1),
    JOBS.forall(j => (latch.get(j) == Armed or latch.get(j) == LatchParked) implies fires.get(j) == 0),
  }

  /// Wait 3: no job resumes without a slot; slots never exceed `MAX_SLOTS`.
  val invNoResumeWithoutSlot: bool = and {
    not(resumedWithoutSlot),
    slotsUsed <= MAX_SLOTS,
  }

  /// Wait 4: a detached waiter holds no slot, is current on no thread, and
  /// keeps no free arena pages (purged at the detach).
  val invDetachedHoldsNoSlot: bool = and {
    JOBS.forall(j =>
      isDetachedPhase(phase.get(j)) implies (
        not(holdsSlotPhase(phase.get(j)))
        and waitMode.get(j) == Detached
        and waitMarked.get(j)
        and arenaFreeBytes.get(j) == 0
        and THREADS.forall(t => jobFiber.get(t) != j and currentFiber.get(t) != JobFiber(j))
        and liveFiber.get(j) == ownerThread.get(j)
      )
    ),
    JOBS.forall(j =>
      phase.get(j) == WaitingInSlot implies (
        waitMode.get(j) == InSlot
        and THREADS.forall(t => jobFiber.get(t) != j and currentFiber.get(t) != JobFiber(j))
      )
    ),
  }

  /// Wait 5: a stopped waiter is claimed for the reaper, its latch has fired,
  /// it is never resumed, and nothing of it is on its owner thread.
  val invWaitStopClaimSafe: bool = and {
    not(waitingResumedAfterStop),
    JOBS.forall(j =>
      ((phase.get(j) == WaitingIo or phase.get(j) == ReadyIo or phase.get(j) == WaitingInSlot)
        and stopRequested.get(j)) implies claim.get(j) == ClaimedReap(REAPER)
    ),
    JOBS.forall(j =>
      claim.get(j) == ClaimedReap(REAPER) implies (
        (phase.get(j) == WaitingIo or phase.get(j) == ReadyIo or phase.get(j) == WaitingInSlot)
        and stopRequested.get(j)
        and isFired(latch.get(j))
        and arena.get(j) == ArenaLive
        and liveFiber.get(j) != 0
        and THREADS.forall(t => jobFiber.get(t) != j and currentFiber.get(t) != JobFiber(j))
      )
    ),
  }

  /// Top-level conjunction of all safety & progress-safety invariants.
  val allInvariants: bool = and {
    invSafeSwitch,
    invSwitchDepthOne,
    invNothingOwnedAtSwitch,
    invArenaReleaseAndObs,
    invNoUseAfterStopAndClaimSafe,
    invAtMostOneOutcome,
    invOneAttemptInFlight,
    invNoLeakOnExit,
    invThreadLifetimeSafe,
    invProgressSafety,
    invNoLostWake,
    invOneWakePerRegistration,
    invNoResumeWithoutSlot,
    invDetachedHoldsNoSlot,
    invWaitStopClaimSafe,
  }

  // =========================================================================
  // 6. Witness Tests (`quint test models/worker_preempt.qnt`)
  // =========================================================================

  /// Pure non-allocating Roc loop stopped promptly via clock APC path:
  /// schedStopRunning -> tickerAttemptApc -> apcSwitch -> takeControl -> deleteFiber.
  run clockPreemptPureLoopApcTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .expect(jobPc.get(1) == PcInRoc and depth.get(1) == 0 and allInvariants)
      .then(schedStopRunning(1, StopCancel))
      .expect(want.get(1) and tickerArmed and stopRequested.get(1) and allInvariants)
      .then(tickerAttemptApc(1))
      .expect(inFlight.get(1) and apcQueued.get(1) and allInvariants)
      .then(apcSwitch(1))
      .expect(switching.get(1) and depth.get(1) == 1 and inFlight.get(1) and allInvariants)
      .then(takeControl(1))
      .expect(
        phase.get(1) == Abandoned
        and not(want.get(1))
        and not(inFlight.get(1))
        and deadFibers.get(1) == 1
        and arena.get(1) == ArenaReleased
        and arenaReleases.get(1) == 1
        and outcomeCount.get(1) == 0
        and allInvariants
      )
      .then(deleteFiber(1))
      .then(tickerDisarm)
      .expect(deadFibers.get(1) == 0 and not(tickerArmed) and allInvariants)

  /// Host-call exit depth protocol (`lowerDepth` then `recheckWant`):
  /// APC refused at depth 1 inside host call; then `enter_roc` catches `want`
  /// after lowering depth; also tests a late APC arriving on `SchedFiber`
  /// changing no phase and clearing `inFlight`.
  run enterRocLowerThenRecheckAndLateApcTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, true))
      .expect(depth.get(1) == 1 and ownsResource.get(1) and allInvariants)
      // Stop arrives while inside host call -> APC refused because depth == 1.
      .then(schedStopRunning(1, StopCancel))
      .then(tickerAttemptApc(1))
      .then(refuseApc(1, true))
      .expect(not(inFlight.get(1)) and want.get(1) and tickerArmed and allInvariants)
      // Ticker queues a retry APC; meanwhile host call drops locals, lowers
      // depth, rechecks want, and yields before the APC delivers.
      .then(tickerAttemptApc(1))
      .then(dropLocals(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .expect(jobPc.get(1) == PcRaiseAndYield and allInvariants)
      .then(raiseAndYield(1))
      .then(takeControl(1))
      // Late APC is still queued on SchedFiber -> refused without changing phase!
      .expect(phase.get(1) == Abandoned and apcQueued.get(1) and inFlight.get(1) and allInvariants)
      .then(refuseApc(1, true))
      .expect(not(apcQueued.get(1)) and not(inFlight.get(1)) and phase.get(1) == Abandoned and allInvariants)
      .then(deleteFiber(1))
      .then(tickerDisarm)
      .expect(allInvariants)

  /// Tier-3 suspend/inspect/redirect + lock-free thread-exit handshake:
  /// 1) Pure loop preempted by Tier 3 (`t3MarkBusy` -> `t3Suspend` ->
  ///    `t3InspectRedirect` -> `t3Resume` -> `t3TrampolineSwitch` -> `takeControl`).
  /// 2) Thread 2 (owning no fibers) exits through the handshake and respawns.
  run tier3SuspendRedirectAndExitHandshakeTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(schedStopRunning(1, StopTimeout))
      .then(t3MarkBusy(1))
      .then(t3Suspend(1))
      .then(t3InspectRedirect(1, true))
      .expect(jobPc.get(1) == PcT3Trampoline and inFlight.get(1) and allInvariants)
      .then(t3Resume(1))
      .then(t3TrampolineSwitch(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Abandoned
        and fate.get(1) == FateTimeout
        and outcomeCount.get(1) == 1
        and not(inFlight.get(1))
        and allInvariants
      )
      .then(deleteFiber(1))
      .then(threadStartExit(2))
      .expect(tState.get(2) == ThreadExiting and allInvariants)
      .then(threadFinishExit(2))
      .expect(tState.get(2) == ThreadExited and not(usedExitedHandle) and allInvariants)
      .then(threadRespawn(2))
      .expect(tState.get(2) == ThreadLive and allInvariants)

  /// Cross-thread claim stops a parked job pinned to a busy owner thread:
  /// Thread 2 owns Job 2 (Parked) AND runs Job 3 in a pure Roc loop. The
  /// scheduler claims Job 2 for eviction; Thread 1 claims, reaps and finalises
  /// it WITHOUT waiting for Thread 2. Then Job 3 is stopped through a clock
  /// APC and Thread 2 deletes both dead fibers.
  run claimStopsParkedJobOnBusyOwnerTest =
    init
      .then(submitRequest(2, false))
      .then(schedStart(2, 2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 1))
      .then(gateGrant(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      .expect(phase.get(2) == Parked and allInvariants)
      .then(submitRequest(3, false))
      .then(schedStart(2, 3))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .expect(phase.get(3) == Running and phase.get(2) == Parked and ownerThread.get(2) == 2 and allInvariants)
      .then(schedClaim(2, StopEvict))
      .then(claimJob(1, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(
        phase.get(2) == Queued
        and restarts.get(2) == 1
        and hasRequest.get(2)
        and outcomeCount.get(2) == 0
        and deadFibers.get(2) == 1
        and want.get(2)
        and allInvariants
      )
      .then(schedStopRunning(3, StopEvict))
      .then(tickerAttemptApc(2))
      .then(apcSwitch(2))
      .then(takeControl(2))
      .expect(phase.get(3) == Queued and deadFibers.get(2) == 2 and allInvariants)
      .then(deleteFiber(2))
      .then(deleteFiber(2))
      .expect(deadFibers.get(2) == 0 and allInvariants)

  /// Observatory `obsLiveBytes` stays exact across allocFromCredit, freeArenaBlock,
  /// purgeAtTail, cross-thread purgeClaimed + finaliseClaim, normal finish, and abandon.
  run obsLiveBytesAndPurgeExactTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, false))
      .then(dropLocals(1))
      .then(gateReserve(1, 2))
      .then(gateGrant(1))
      .then(allocFromCredit(1))
      .then(allocFromCredit(1))
      .expect(obsLiveBytes == 2 and arenaLiveBytes.get(1) == 2 and allInvariants)
      .then(freeArenaBlock(1))
      .expect(obsLiveBytes == 1 and arenaFreeBytes.get(1) == 1 and allInvariants)
      .then(purgeAtTail(1))
      .expect(obsLiveBytes == 1 and arenaFreeBytes.get(1) == 0 and charged.get(1) == 2 and allInvariants)
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(finish(1))
      .then(takeControl(1))
      .expect(phase.get(1) == Finished and obsLiveBytes == 0 and allInvariants)
      // Job 3 on Thread 2; Job 2 on Thread 1 allocates 2, frees 1, parks, and
      // is claimed by Thread 2 for purge.
      .then(submitRequest(3, false))
      .then(schedStart(2, 3))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(submitRequest(2, false))
      .then(schedStart(1, 2))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 2))
      .then(gateGrant(2))
      .then(allocFromCredit(2))
      .then(allocFromCredit(2))
      .then(freeArenaBlock(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(1))
      .then(claimJob(2, 2, false))
      .then(purgeClaimed(2))
      .expect(pendingDecommit.get(2) == 1 and charged.get(2) == 3 and allInvariants)
      .then(finaliseClaim(2))
      .expect(pendingDecommit.get(2) == 0 and charged.get(2) == 2 and obsLiveBytes == 1 and allInvariants)
      // Stop Job 2 -> reapClaimed subtracts the remaining live byte.
      .then(schedClaim(2, StopCancel))
      .then(claimJob(2, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(phase.get(2) == Abandoned and obsLiveBytes == 0 and allInvariants)

  /// Gate outcome `OutOfMemory` (`FateOom`) and `roc_crashed` (`FateCrash`)
  /// isolate failures cleanly with zero leaks and exact `outcomeCount == 1`.
  run memoryLimitAndCrashIsolationTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, false))
      .then(dropLocals(1))
      .then(gateReserve(1, 2))
      .then(gateGrant(1))
      .expect(charged.get(1) == 3 and allInvariants)
      .then(gateReserve(1, 1))
      .then(gateFail(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Abandoned
        and fate.get(1) == FateOom
        and outcomeCount.get(1) == 1
        and charged.get(1) == 0
        and allInvariants
      )
      .then(deleteFiber(1))
      .then(submitRequest(2, false))
      .then(schedStart(1, 2))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(crash(2))
      .then(takeControl(1))
      .expect(
        phase.get(2) == Abandoned
        and fate.get(2) == FateCrash
        and outcomeCount.get(2) == 1
        and allInvariants
      )
      .then(deleteFiber(1))
      .expect(deadFibers.get(1) == 0 and allInvariants)

  /// Nested host calls (`depth: 0 -> 1 -> 2 -> 1 -> 0`) never yield while
  /// nested; sleeping owner thread is woken when upkeep dead fibers arrive.
  run nestedHostAndSleepWakeUpkeepTest =
    init
      .then(submitRequest(1, false))
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, true))
      .then(enterHost(1, false))
      .expect(depth.get(1) == 2 and allInvariants)
      .then(dropLocals(1))
      .expect(depth.get(1) == 1 and ownsResource.get(1) and allInvariants)
      .then(dropLocals(1))
      .expect(depth.get(1) == 1 and not(ownsResource.get(1)) and allInvariants)
      // Job 2 parks on Thread 2, then Thread 2 goes to sleep.
      .then(submitRequest(2, false))
      .then(schedStart(2, 2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      .then(threadSleep(2))
      .expect(tState.get(2) == ThreadAsleep and not(wakeSignalled.get(2)) and allInvariants)
      // Claim Job 2 -> Thread 1 claims/reaps/finalises it -> wakes sleeping Thread 2.
      .then(schedClaim(2, StopCancel))
      .then(claimJob(1, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(deadFibers.get(2) == 1 and wakeSignalled.get(2) and allInvariants)
      .then(threadWake(2))
      .then(deleteFiber(2))
      .expect(deadFibers.get(2) == 0 and tState.get(2) == ThreadLive and allInvariants)

  // --- Waiting effects -----------------------------------------------------

  /// Job 1 starts on Thread 1 and enters a host call with nothing owned.
  action startJob1InHost: bool =
    submitRequest(1, false)
      .then(schedStart(1, 1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, false))
      .then(dropLocals(1))

  /// Register -> yield -> detach (slot released, free pages purged) -> both
  /// slots taken by others -> wake (ReadyIo) -> no resume without a slot ->
  /// a slot frees -> `schedResume` -> `switchIn` back inside the host call.
  run waitDetachedWakeResumeWithSlotTest =
    init
      .then(startJob1InHost)
      .then(gateReserve(1, 2))
      .then(gateGrant(1))
      .then(allocFromCredit(1))
      .then(allocFromCredit(1))
      .then(freeArenaBlock(1))
      .expect(arenaFreeBytes.get(1) == 1 and charged.get(1) == 3 and allInvariants)
      .then(registerWait(1))
      .expect(latch.get(1) == Armed and waitMarked.get(1) and jobPc.get(1) == PcAtWait and allInvariants)
      .then(waitYield(1))
      .then(takeControlWait(1, Detached))
      .expect(
        phase.get(1) == WaitingIo
        and latch.get(1) == LatchParked
        and arenaFreeBytes.get(1) == 0
        and charged.get(1) == 2
        and obsLiveBytes == 1
        and slotsUsed == 0
        and jobFiber.get(1) == 0
        and liveFiber.get(1) == 1
        and allInvariants
      )
      // Both slots go to other jobs while Job 1 waits detached.
      .then(submitRequest(2, false))
      .then(schedStart(2, 2))
      .then(submitRequest(3, false))
      .then(schedStart(1, 3))
      .expect(slotsUsed == 2 and allInvariants)
      .then(wake(1))
      .expect(phase.get(1) == ReadyIo and latch.get(1) == Fired(FireReady) and fires.get(1) == 1 and not(slotFree) and allInvariants)
      // Job 2 finishes, freeing a slot; Job 3 finishes, freeing Thread 1.
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(finish(2))
      .then(takeControl(2))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(finish(3))
      .then(takeControl(1))
      .expect(slotFree and phase.get(1) == ReadyIo and allInvariants)
      .then(schedResume(1, 1))
      .expect(phase.get(1) == Paused and slotsUsed == 1 and not(waitMarked.get(1)) and allInvariants)
      .then(switchIn(1, 1))
      .expect(phase.get(1) == Running and jobPc.get(1) == PcInHost and depth.get(1) == 1 and allInvariants)

  /// An early wake (latch still `Armed`) makes the park compare-and-swap fail:
  /// the job resumes at once and never gives its slot back. A second wake of
  /// the same registration is a no-op.
  run waitEarlyWakeKeepsSlotTest =
    init
      .then(startJob1InHost)
      .then(registerWait(1))
      .then(wake(1))
      .expect(latch.get(1) == Fired(FireReady) and phase.get(1) == Running and allInvariants)
      .then(waitYield(1))
      .then(takeControlWait(1, Detached))
      .expect(
        phase.get(1) == Running
        and jobPc.get(1) == PcInHost
        and currentFiber.get(1) == JobFiber(1)
        and not(switching.get(1))
        and slotsUsed == 1
        and waitMode.get(1) == ModeNone
        and allInvariants
      )
      .then(wake(1))
      .expect(fires.get(1) == 1 and not(doubleFire) and phase.get(1) == Running and allInvariants)
      // The job can register again; the new `seq` starts unfired.
      .then(registerWait(1))
      .expect(waitSeq.get(1) == 2 and fires.get(1) == 0 and latch.get(1) == Armed and allInvariants)

  /// A deadline and a wake race on an in-slot wait: the deadline's
  /// compare-and-swap wins, the wake is a no-op, the latch fires once.
  run waitDeadlineWakeRaceFiresOnceTest =
    init
      .then(startJob1InHost)
      .then(registerWait(1))
      .then(waitYield(1))
      .then(takeControlWait(1, InSlot))
      .expect(phase.get(1) == WaitingInSlot and latch.get(1) == LatchParked and allInvariants)
      .then(deadlineFires(1))
      .expect(phase.get(1) == Paused and latch.get(1) == Fired(FireDeadline) and fires.get(1) == 1 and allInvariants)
      .then(wake(1))
      .expect(
        phase.get(1) == Paused
        and latch.get(1) == Fired(FireDeadline)
        and fires.get(1) == 1
        and not(doubleFire)
        and not(lostWake)
        and allInvariants
      )
      .then(switchIn(1, 1))
      .expect(phase.get(1) == Running and jobPc.get(1) == PcInHost and allInvariants)

  /// An in-slot wait keeps its slot: with Job 2 running, no third job starts
  /// while Job 1 waits; the wake makes Job 1 `Paused` with the same slot.
  run waitInSlotKeepsSlotTest =
    init
      .then(startJob1InHost)
      .then(registerWait(1))
      .then(waitYield(1))
      .then(takeControlWait(1, InSlot))
      .then(submitRequest(2, false))
      .then(schedStart(2, 2))
      .then(submitRequest(3, false))
      .expect(
        phase.get(1) == WaitingInSlot
        and slotsUsed == 2
        and not(slotFree)
        and phase.get(3) == Queued
        and waitMode.get(1) == InSlot
        and allInvariants
      )
      .then(wake(1))
      .expect(phase.get(1) == Paused and slotsUsed == 2 and allInvariants)
      .then(switchIn(1, 1))
      .expect(phase.get(1) == Running and allInvariants)

  /// Stopping a detached waiter on a sleeping owner thread: the stopper
  /// claims it for the reaper in constant work; the reaper releases the arena
  /// and deletes the fiber. The owner thread is never woken and gets no dead
  /// fiber; the fiber is never resumed; a late wake is a no-op.
  run waitStopGoesToReaperTest =
    init
      .then(startJob1InHost)
      .then(gateReserve(1, 1))
      .then(gateGrant(1))
      .then(allocFromCredit(1))
      .then(registerWait(1))
      .then(waitYield(1))
      .then(takeControlWait(1, Detached))
      .then(threadSleep(1))
      .expect(tState.get(1) == ThreadAsleep and phase.get(1) == WaitingIo and obsLiveBytes == 1 and allInvariants)
      .then(stopWaiter(1, StopCancel))
      .expect(
        claim.get(1) == ClaimedReap(REAPER)
        and latch.get(1) == Fired(FireStop)
        and phase.get(1) == WaitingIo
        and arena.get(1) == ArenaLive
        and not(wakeSignalled.get(1))
        and allInvariants
      )
      .then(reaperReap(1))
      .expect(
        phase.get(1) == Abandoned
        and fate.get(1) == FateCancelled
        and arena.get(1) == ArenaReleased
        and obsLiveBytes == 0
        and liveFiber.get(1) == 0
        and deadFibers.get(1) == 0
        and not(want.get(1))
        and not(wakeSignalled.get(1))
        and tState.get(1) == ThreadAsleep
        and allInvariants
      )
      .then(wake(1))
      .expect(phase.get(1) == Abandoned and not(lostWake) and not(waitingResumedAfterStop) and allInvariants)

  /// A stop marked while the latch is still `Armed` (before the yield): the
  /// job yields as usual and `takeControl` abandons it on its owner thread.
  run waitStopWhileArmedAbandonsAfterYieldTest =
    init
      .then(startJob1InHost)
      .then(registerWait(1))
      .then(schedStopRunning(1, StopTimeout))
      .expect(want.get(1) and tickerArmed and latch.get(1) == Armed and allInvariants)
      .then(waitYield(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Abandoned
        and fate.get(1) == FateTimeout
        and latch.get(1) == LatchNone
        and deadFibers.get(1) == 1
        and allInvariants
      )
      .then(deleteFiber(1))
      .expect(deadFibers.get(1) == 0 and allInvariants)
}
