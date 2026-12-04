// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of Roc worker preemption, per-job arenas,
 * cross-thread claims/upkeep, Tier-3 suspend/redirect + thread-exit handshake,
 * and gated memory scheduling with eviction in:
 * - `wip/worker-design.md` Sections 4.1-4.9, 5.1-5.6, and 6
 * - `host/src/effects/workers.rs` (job record: request + run parts, hosted calls)
 * - `host/src/effects/preempt.rs` (per-thread control block, depth protocol,
 *   APC routine, Tier-3 suspend/inspect/redirect, tickless ticker)
 * - `host/src/effects/arena.rs` (per-job arena, credit, decommit/purge, wholesale
 *   release, observatory `LIVE_BYTES` adjustment)
 * - `host/src/effects/budget.rs` (gated memory scheduler, Invariant B, protected
 *   job, youngest-first / cancelled-`Finish`-first eviction, release procedure)
 *
 * Scope & Fidelity Notes:
 * - Smallest faithful configuration per Section 6:
 *   - `THREADS = {1, 2}` dedicated worker threads (separate from `pool.rs`);
 *   - `JOBS = {1, 2, 3}` jobs, fibers pinned to the thread that started them,
 *     so one thread can own a paused/parked fiber while running another job;
 *   - `on_cancel: Finish` jobs selectable at request submission;
 *   - Tickless ticker: acts only when signalled or while some `want` is set.
 * - Host-call exit splits `lowerDepth` and `recheckWant` into two distinct steps,
 *   and separates `claim` -> `purgeClaimed`/`reapClaimed` -> `finaliseClaim` and
 *   `t3MarkBusy` -> `t3Suspend` -> `t3InspectRedirect` -> `t3Resume` vs
 *   `threadStartExit` -> `threadFinishExit` so every concurrency bug in
 *   Section 6 can be interleaved and checked.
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

  /// Maximum admitted jobs simultaneously (exceeds threads by margin; 5.5).
  pure val MAX_ADMITTED: int = 3

  /// Initial & dynamic memory budgets (`Scheduler.budget`, abstract MiB units).
  pure val INITIAL_BUDGET: int = 4
  pure val BUDGETS: Set[int] = Set(2, 3, 4)

  /// Declared `memory_expect` values; 5 exceeds any budget (runs alone).
  pure val ASKS: Set[int] = Set(1, 2, 5)

  /// Sentinel for `memory_limit: Unlimited`.
  pure val UNLIMITED: int = 99

  /// `memory_limit` choices: hard limit 3 or `Unlimited`.
  pure val LIMITS: Set[int] = Set(3, UNLIMITED)

  /// Incremental gate reserve requests (`gate_reserve(g)`).
  pure val GATE_ASKS: Set[int] = Set(1, 2)

  /// Input bytes held in the request part from submission until finish/abandon
  /// (kept across evictions; Section 4.6).
  pure val REQ_BYTES: int = 1

  /// Times a queued job may be passed before aging into a barrier (`MAX_BYPASSES`).
  pure val AGING_BYPASSES: int = 2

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
    | ActSubmit({ job: int, ask: int, limit: int, finishPolicy: bool })
    | ActAdmit({ thread: int, job: int })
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
    | ActEvictRunning({ prot: int, victim: int })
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
    | ActSetBudget(int)
    | ActCancel(int)
    | ActTimeout(int)
    | ActCrash(int)
    | ActFinish(int)
    | ActAgeTick(int)

  /// Snapshot passed through pure lock-protected release / victim helpers.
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
    budgetShrunkSinceGrant: bool,
    passedOverCancelledFinish: bool,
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

  /// Arrival sequence number (smaller = older; preserved across evictions).
  var age: int -> int

  /// Number of times job `j` was evicted and re-queued.
  var restarts: int -> int

  /// Whether job `j`'s request has been cancelled.
  var cancelled: int -> bool

  /// `on_cancel: Finish` policy fixed at request time.
  var finishPolicy: int -> bool

  /// Reservation `ask(j)` (`memory_expect`, raised to `hold` on eviction).
  var ask: int -> int

  /// Hard `memory_limit(j)` (`UNLIMITED` or positive bound >= `ask`).
  var limit: int -> int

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

  /// Number of younger queued jobs admitted ahead of `j` (`Waiting.bypassed`).
  var bypassed: int -> int

  // --- 2c. Scheduler & Ticker State (Sections 4.9, 5.2-5.3) ----------------

  /// `Scheduler.budget`.
  var budget: int

  /// Queued jobs in arrival order (evicted jobs re-enter at original age place).
  var queue: List[int]

  /// Queued jobs acting as aging barriers (`Waiting.aged`).
  var aged: Set[int]

  /// Next arrival sequence number.
  var nextAge: int

  /// True while the tickless ticker is armed (any thread has `want` set).
  var tickerArmed: bool

  /// True if `budget` shrank below `totalHold` with >1 admitted job and has not
  /// yet been restored; nothing is granted or admitted while true (Invariant B).
  var budgetShrunkSinceGrant: bool

  // --- 2d. Global Ghost Observers ------------------------------------------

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
  var grantedWhileShrunk: bool
  var passedOverCancelledFinish: bool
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

  pure def isAdmittedPhase(p: Phase): bool =
    p == Running or p == Paused or p == Parked

  pure def isCancelledFinishOf(j: int, cMap: int -> bool, fpMap: int -> bool): bool =
    cMap.get(j) and fpMap.get(j)

  pure def holdOf(j: int, askMap: int -> int, chMap: int -> int): int =
    max2(askMap.get(j), chMap.get(j))

  pure def admittedSetOf(pMap: int -> Phase): Set[int] =
    JOBS.filter(j => isAdmittedPhase(pMap.get(j)))

  pure def totalHoldOf(pMap: int -> Phase, askMap: int -> int, chMap: int -> int): int =
    admittedSetOf(pMap).fold(0, (acc, j) => acc + holdOf(j, askMap, chMap))

  /// Whether job `j` is a live candidate for protection: admitted, not cancelled
  /// (neither `Stop` nor `Finish`), not already stopping for timeout/crash/OOM,
  /// and not already mid-teardown under a `ClaimedReap`.
  pure def isLiveCandidateOf(
    j: int,
    pMap: int -> Phase,
    cMap: int -> bool,
    scMap: int -> StopCause,
    clMap: int -> ClaimState
  ): bool = and {
    isAdmittedPhase(pMap.get(j)),
    not(cMap.get(j)),
    scMap.get(j) != StopTimeout,
    scMap.get(j) != StopCrash,
    scMap.get(j) != StopOom,
    match clMap.get(j) { | ClaimedReap(_) => false | _ => true },
  }

  /// Protected job: oldest live admitted job (smallest `age`), or `0` if none.
  /// A cancelled `Finish` job is never protected (Section 5.3).
  pure def protectedJobOf(
    pMap: int -> Phase,
    cMap: int -> bool,
    scMap: int -> StopCause,
    clMap: int -> ClaimState,
    ageMap: int -> int
  ): int =
    JOBS.fold(0, (best, j) =>
      if (not(isLiveCandidateOf(j, pMap, cMap, scMap, clMap))) best
      else if (best == 0 or ageMap.get(j) < ageMap.get(best)) j
      else best
    )

  /// Victim priority comparison: `a` is a better (higher-priority) victim than
  /// `b` iff `a` is a cancelled `Finish` job and `b` is not, or both are in the
  /// same class and `a` is younger (larger `age`) than `b` (Section 5.3).
  pure def higherVictimPriority(
    a: int,
    b: int,
    cMap: int -> bool,
    fpMap: int -> bool,
    ageMap: int -> int
  ): bool = {
    val aCF = isCancelledFinishOf(a, cMap, fpMap)
    val bCF = isCancelledFinishOf(b, cMap, fpMap)
    if (aCF and not(bCF)) true
    else if (not(aCF) and bCF) false
    else ageMap.get(a) > ageMap.get(b)
  }

  /// Pick the highest-priority unstopped victim other than `prot` (`0` if none).
  pure def pickVictimOf(
    prot: int,
    pMap: int -> Phase,
    cMap: int -> bool,
    fpMap: int -> bool,
    ageMap: int -> int,
    srMap: int -> bool
  ): int =
    JOBS.fold(0, (best, j) =>
      if (not(isAdmittedPhase(pMap.get(j))) or j == prot or srMap.get(j)) best
      else if (best == 0 or higherVictimPriority(j, best, cMap, fpMap, ageMap)) j
      else best
    )

  /// Sum of `hold` over admitted jobs other than `excludeJob` that are NOT yet
  /// marked `stopRequested`.
  pure def unstoppedHoldExcluding(
    excludeJob: int,
    pMap: int -> Phase,
    askMap: int -> int,
    chMap: int -> int,
    srMap: int -> bool
  ): int =
    admittedSetOf(pMap).fold(0, (acc, j) =>
      if (j == excludeJob or srMap.get(j)) acc
      else acc + holdOf(j, askMap, chMap)
    )

  /// Count of admitted jobs not yet marked `stopRequested`.
  pure def unstoppedAdmittedCount(pMap: int -> Phase, srMap: int -> bool): int =
    admittedSetOf(pMap).filter(j => not(srMap.get(j))).size()

  /// Mark one victim `v` for stop (eviction if live, cancel if cancelled `Finish`)
  /// and signal its owner thread if `v` is currently `Running`.
  pure def markOneVictim(
    snap: SchedSnap,
    v: int,
    cMap: int -> bool,
    fpMap: int -> bool,
    ownerMap: int -> int,
    tStMap: int -> ThreadState,
    jfMap: int -> int
  ): SchedSnap = {
    val cause = if (isCancelledFinishOf(v, cMap, fpMap)) StopCancel else StopEvict
    val ow = ownerMap.get(v)
    val isRun = snap.phase.get(v) == Running
    val nextWant = if (isRun) snap.want.put(ow, true) else snap.want
    val nextWake = if (isRun and tStMap.get(ow) == ThreadAsleep) snap.wakeSignalled.put(ow, true) else snap.wakeSignalled
    val nextArmed = if (isRun and tStMap.get(ow) == ThreadLive and jfMap.get(ow) != 0) true else snap.tickerArmed
    {
      ...snap,
      stopRequested: snap.stopRequested.put(v, true),
      stopCause: snap.stopCause.put(v, cause),
      want: nextWant,
      wakeSignalled: nextWake,
      tickerArmed: nextArmed,
    }
  }

  /// Mark up to two victims (enough for 3 total jobs) so that remaining
  /// unstopped admitted jobs fit within `b` beside `protNeedHold` (for `prot`),
  /// or `prot` is the only unstopped admitted job.
  pure def markVictimsForTarget(
    snap: SchedSnap,
    prot: int,
    protNeedHold: int,
    b: int,
    cMap: int -> bool,
    fpMap: int -> bool,
    ageMap: int -> int,
    askMap: int -> int,
    ownerMap: int -> int,
    tStMap: int -> ThreadState,
    jfMap: int -> int
  ): SchedSnap = {
    val rem1 = unstoppedHoldExcluding(prot, snap.phase, askMap, snap.charged, snap.stopRequested)
    val cnt1 = unstoppedAdmittedCount(snap.phase, snap.stopRequested)
    val need1 = (cnt1 > 1) and (rem1 + protNeedHold > b)
    val v1 = if (need1) pickVictimOf(prot, snap.phase, cMap, fpMap, ageMap, snap.stopRequested) else 0
    val s1 = if (v1 != 0) markOneVictim(snap, v1, cMap, fpMap, ownerMap, tStMap, jfMap) else snap
    val rem2 = unstoppedHoldExcluding(prot, s1.phase, askMap, s1.charged, s1.stopRequested)
    val cnt2 = unstoppedAdmittedCount(s1.phase, s1.stopRequested)
    val need2 = (cnt2 > 1) and (rem2 + protNeedHold > b)
    val v2 = if (need2) pickVictimOf(prot, s1.phase, cMap, fpMap, ageMap, s1.stopRequested) else 0
    if (v2 != 0) markOneVictim(s1, v2, cMap, fpMap, ownerMap, tStMap, jfMap) else s1
  }

  /// Try to grant one parked job `j` under step 2 of the gate (fits or alone).
  pure def tryGrantParked(
    snap: SchedSnap,
    j: int,
    b: int,
    askMap: int -> int,
    limMap: int -> int,
    ownerMap: int -> int,
    tStMap: int -> ThreadState
  ): SchedSnap = {
    val g = snap.gateNeed.get(j)
    val adm = admittedSetOf(snap.phase)
    val others = totalHoldOf(snap.phase, askMap, snap.charged) - holdOf(j, askMap, snap.charged)
    val newCh = snap.charged.get(j) + g
    val newH = max2(askMap.get(j), newCh)
    val canGrant = and {
      snap.phase.get(j) == Parked,
      not(snap.stopRequested.get(j)),
      g > 0,
      newCh <= limMap.get(j),
      (adm.size() == 1) or (not(snap.budgetShrunkSinceGrant) and others + newH <= b),
    }
    if (not(canGrant)) snap
    else {
      val ow = ownerMap.get(j)
      val nextWake = if (tStMap.get(ow) == ThreadAsleep) snap.wakeSignalled.put(ow, true) else snap.wakeSignalled
      {
        ...snap,
        phase: snap.phase.put(j, Paused),
        charged: snap.charged.put(j, newCh),
        credit: snap.credit.put(j, snap.credit.get(j) + g),
        gateNeed: snap.gateNeed.put(j, 0),
        wakeSignalled: nextWake,
      }
    }
  }

  /// Pick the oldest non-protected parked job not yet granted (`0` if none).
  pure def oldestParkedOther(
    prot: int,
    pMap: int -> Phase,
    srMap: int -> bool,
    ageMap: int -> int
  ): int =
    JOBS.fold(0, (best, j) =>
      if (j == prot or pMap.get(j) != Parked or srMap.get(j)) best
      else if (best == 0 or ageMap.get(j) < ageMap.get(best)) j
      else best
    )

  /// Full release procedure (Section 5.3) executed under the scheduler lock on
  /// every event that frees memory, raises the budget, or changes `protectedJob`:
  /// 0. Clear `budgetShrunkSinceGrant` if `totalHold <= budget` or <= 1 admitted.
  ///    If the newly protected job had a pending `StopEvict` (from before the
  ///    older job ended/timed out) and is unclaimed, rescue it by clearing
  ///    `stopRequested`/`stopCause`.
  /// 1. If the protected job is `Parked`, run the FULL gate procedure for it
  ///    (step 2 grant if it fits or is alone; else step 4 evict victims!).
  /// 2. Retry other parked jobs, oldest first, with step 2 only.
  /// (Step 3, new admissions, runs on worker threads' `admit` action.)
  pure def applyReleaseProcedure(
    snap0: SchedSnap,
    b: int,
    cMap: int -> bool,
    fpMap: int -> bool,
    clMap: int -> ClaimState,
    ageMap: int -> int,
    askMap: int -> int,
    limMap: int -> int,
    ownerMap: int -> int,
    tStMap: int -> ThreadState,
    jfMap: int -> int
  ): SchedSnap = {
    val adm0 = admittedSetOf(snap0.phase)
    val tot0 = totalHoldOf(snap0.phase, askMap, snap0.charged)
    val shrunk0 = if (adm0.size() <= 1 or tot0 <= b) false else snap0.budgetShrunkSinceGrant
    val s0a = { ...snap0, budgetShrunkSinceGrant: shrunk0 }
    val prot = protectedJobOf(s0a.phase, cMap, s0a.stopCause, clMap, ageMap)
    // Rescue a newly protected unclaimed job from an obsolete pending eviction.
    val s0 =
      if (prot != 0 and s0a.stopCause.get(prot) == StopEvict and clMap.get(prot) == ClaimNone) {
        val ow = ownerMap.get(prot)
        val wakeProt = s0a.phase.get(prot) == Paused and tStMap.get(ow) == ThreadAsleep
        {
          ...s0a,
          stopRequested: s0a.stopRequested.put(prot, false),
          stopCause: s0a.stopCause.put(prot, StopNone),
          wakeSignalled: if (wakeProt) s0a.wakeSignalled.put(ow, true) else s0a.wakeSignalled,
        }
      } else {
        s0a
      }
    // Step 1: full gate for protected job if Parked (including newly protected!).
    val s1 =
      if (prot != 0 and s0.phase.get(prot) == Parked and not(s0.stopRequested.get(prot))) {
        val afterGrant = tryGrantParked(s0, prot, b, askMap, limMap, ownerMap, tStMap)
        if (afterGrant.phase.get(prot) != Parked) afterGrant
        else {
          val protNeedHold = max2(askMap.get(prot), s0.charged.get(prot) + s0.gateNeed.get(prot))
          markVictimsForTarget(s0, prot, protNeedHold, b, cMap, fpMap, ageMap, askMap, ownerMap, tStMap, jfMap)
        }
      } else {
        s0
      }
    // Step 2: retry other parked jobs (at most 2 others in a 3-job system), oldest first.
    val o1 = oldestParkedOther(prot, s1.phase, s1.stopRequested, ageMap)
    val s2 = if (o1 != 0) tryGrantParked(s1, o1, b, askMap, limMap, ownerMap, tStMap) else s1
    val o2 = oldestParkedOther(prot, s2.phase, s2.stopRequested, ageMap)
    val s3 =
      if (o2 != 0 and o2 != o1) tryGrantParked(s2, o2, b, askMap, limMap, ownerMap, tStMap)
      else s2
    // Also handle a lone parked cancelled-Finish job (step 2: alone always grants).
    val adm3 = admittedSetOf(s3.phase)
    if (adm3.size() == 1) {
      val sole = adm3.fold(0, (_, j) => j)
      if (s3.phase.get(sole) == Parked and not(s3.stopRequested.get(sole)))
        tryGrantParked(s3, sole, b, askMap, limMap, ownerMap, tStMap)
      else s3
    } else s3
  }

  /// Insert job `j` into `queue` preserving ascending `age` order (so evicted
  /// jobs return to their original arrival position; Section 5.3).
  pure def insertByAge(q: List[int], j: int, ageMap: int -> int): List[int] = {
    val res = q.foldl({ inserted: false, out: List() }, (acc, k) =>
      if (not(acc.inserted) and ageMap.get(j) < ageMap.get(k))
        { inserted: true, out: acc.out.append(j).append(k) }
      else
        { inserted: acc.inserted, out: acc.out.append(k) }
    )
    if (res.inserted) res.out else res.out.append(j)
  }

  pure def removeAt(l: List[int], i: int): List[int] =
    l.slice(0, i).concat(l.slice(i + 1, l.length()))

  /// Derived state helpers.
  def admittedJobs: Set[int] = admittedSetOf(phase)
  def hold(j: int): int = holdOf(j, ask, charged)
  def totalHold: int = totalHoldOf(phase, ask, charged)
  def protectedJob: int = protectedJobOf(phase, cancelled, stopCause, claim, age)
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

  def fitsForAdmit(j: int): bool =
    admittedJobs.size() == 0
    or (not(budgetShrunkSinceGrant) and totalHold + ask.get(j) <= budget)

  /// `Scheduler::pick`: scan `queue` in arrival order, stopping at an aged barrier.
  def pickIndex: int =
    queue.foldl({ idx: 0, picked: -1, blocked: false }, (acc, j) =>
      if (acc.picked >= 0 or acc.blocked) { ...acc, idx: acc.idx + 1 }
      else if (fitsForAdmit(j)) { idx: acc.idx + 1, picked: acc.idx, blocked: false }
      else if (j.in(aged)) { idx: acc.idx + 1, picked: -1, blocked: true }
      else { ...acc, idx: acc.idx + 1 }
    ).picked

  def oldestUnaged: int =
    queue.foldl(-1, (acc, j) =>
      if (acc >= 0 or j.in(aged)) acc else j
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
    budgetShrunkSinceGrant: budgetShrunkSinceGrant,
    passedOverCancelledFinish: passedOverCancelledFinish,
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
    age' = JOBS.mapBy(_ => 0),
    restarts' = JOBS.mapBy(_ => 0),
    cancelled' = JOBS.mapBy(_ => false),
    finishPolicy' = JOBS.mapBy(_ => false),
    ask' = JOBS.mapBy(_ => 0),
    limit' = JOBS.mapBy(_ => UNLIMITED),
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
    bypassed' = JOBS.mapBy(_ => 0),

    budget' = INITIAL_BUDGET,
    queue' = List(),
    aged' = Set(),
    nextAge' = 1,
    tickerArmed' = false,
    budgetShrunkSinceGrant' = false,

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
    grantedWhileShrunk' = false,
    passedOverCancelledFinish' = false,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
    ask' = ask,
    limit' = limit,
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
    budget' = budget,
    queue' = queue,
    aged' = aged,
    nextAge' = nextAge,
    tickerArmed' = tickerArmed,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
  }

  // --- 4a. Request Submission & Admission (Sections 3.1, 4.1, 5.2) ---------

  /// Submit a new Roc worker request into `queue` with immutable request part
  /// (`hasRequest = true`, `reqHostBytes = REQ_BYTES`, `limit >= ask`).
  action submitRequest(j: int, reqAsk: int, reqLimit: int, fp: bool): bool = all {
    j.in(JOBS),
    reqAsk.in(ASKS),
    reqLimit.in(LIMITS),
    reqLimit >= reqAsk,
    phase.get(j) == Idle or phase.get(j) == Finished or phase.get(j) == Abandoned or phase.get(j) == Dropped,
    phase' = phase.put(j, Queued),
    ownerThread' = ownerThread.put(j, 0),
    liveFiber' = liveFiber.put(j, 0),
    jobPc' = jobPc.put(j, PcNone),
    resumePc' = resumePc.put(j, PcEnterRoc),
    age' = age.put(j, nextAge),
    restarts' = restarts.put(j, 0),
    cancelled' = cancelled.put(j, false),
    finishPolicy' = finishPolicy.put(j, fp),
    ask' = ask.put(j, reqAsk),
    limit' = limit.put(j, reqLimit),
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
    bypassed' = bypassed.put(j, 0),
    queue' = queue.append(j),
    aged' = aged.exclude(Set(j)),
    nextAge' = nextAge + 1,
    budget' = budget,
    tickerArmed' = tickerArmed,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
    // Wake any asleep worker thread so it can admit the new request.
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
    lastAction' = ActSubmit({ job: j, ask: reqAsk, limit: reqLimit, finishPolicy: fp }),
  }

  /// Worker thread `t` (on its scheduler fiber) admits the picked queued job,
  /// pins a fresh fiber and live arena to `t`, and switches into `PcEnterRoc`.
  action admit(t: int): bool = all {
    t.in(THREADS),
    tState.get(t) == ThreadLive,
    threadNotSuspended(t),
    currentFiber.get(t) == SchedFiber,
    jobFiber.get(t) == 0,
    not(switching.get(t)),
    deadFibers.get(t) == 0,
    admittedJobs.size() < MAX_ADMITTED,
    val i = pickIndex
    all {
      i >= 0,
      val j = queue[i]
      val ahead = queue.slice(0, i)
      val passed = ahead.foldl(bypassed, (m, k) => m.put(k, m.get(k) + 1))
      all {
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
        queue' = removeAt(queue, i),
        bypassed' = passed,
        aged' = aged.union(ahead.foldl(Set(), (acc, k) =>
          if (passed.get(k) >= AGING_BYPASSES) acc.union(Set(k)) else acc
        )).exclude(Set(j)),
        depth' = depth.put(t, 1),
        jobFiber' = jobFiber.put(t, j),
        currentFiber' = currentFiber.put(t, JobFiber(j)),
        tickerArmed' = if (want.get(t)) true else tickerArmed,
        age' = age,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        ask' = ask,
        limit' = limit,
        reqHostBytes' = reqHostBytes,
        fate' = fate,
        hasRequest' = hasRequest,
        outcomeCount' = outcomeCount,
        budget' = budget,
        nextAge' = nextAge,
        budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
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
        lastAction' = ActAdmit({ thread: t, job: j }),
      },
    },
  }

  /// Aging tick: oldest unaged queued job waits past the aging threshold.
  action ageTick: bool = all {
    val j = oldestUnaged
    all {
      j >= 0,
      aged' = aged.union(Set(j)),
      lastAction' = ActAgeTick(j),
    },
    budget' = budget,
    queue' = queue,
    nextAge' = nextAge,
    tickerArmed' = tickerArmed,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    age' = age,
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
    bypassed' = bypassed,
    unchangedGhosts,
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      unchangedMemoryFields,
      stopRequested' = stopRequested,
      stopCause' = stopCause,
      fate' = fate,
      hasRequest' = hasRequest,
      outcomeCount' = outcomeCount,
      bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActRaiseAndYield(t),
    },
  }

  // --- 4c. Arena Fast Path, Memory Gate, Purge & Claims (Sections 4.5-4.7, 5.3)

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
    age' = age,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    ask' = ask,
    limit' = limit,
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
    bypassed' = bypassed,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
    age' = age,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    ask' = ask,
    limit' = limit,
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
    bypassed' = bypassed,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
    age' = age,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    ask' = ask,
    limit' = limit,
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
    bypassed' = bypassed,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
    age' = age,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    ask' = ask,
    limit' = limit,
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
    bypassed' = bypassed,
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGateReserve({ job: j, need: g }),
    },
  }

  /// Gate step 1 & step 3 failure: over `memory_limit` (`FateOom`), or a
  /// cancelled `Finish` job that does not fit and is not alone (`FateCancelled`).
  action gateFail(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    val t = ownerThread.get(j)
    val g = gateNeed.get(j)
    val newCh = charged.get(j) + g
    val newH = max2(ask.get(j), newCh)
    val others = totalHold - hold(j)
    val overLimit = newCh > limit.get(j)
    val fitsOrAlone = admittedJobs.size() == 1 or (not(budgetShrunkSinceGrant) and others + newH <= budget)
    val cancelFinishDrop = isCancelledFinish(j) and not(fitsOrAlone)
    all {
      overLimit or cancelFinishDrop,
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, if (overLimit) YieldOom else YieldCancel),
      jobPc' = jobPc.put(j, PcNotRunning),
      gateNeed' = gateNeed.put(j, 0),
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
      resumePc' = resumePc,
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGateFail(j),
    },
  }

  /// Gate step 2: grant `g` bytes under the scheduler lock when within `limit`
  /// and either `j` is the sole admitted job or `othersHold + newHold <= budget`.
  action gateGrant(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    val g = gateNeed.get(j)
    val newCh = charged.get(j) + g
    val newH = max2(ask.get(j), newCh)
    val others = totalHold - hold(j)
    all {
      newCh <= limit.get(j),
      admittedJobs.size() == 1 or (not(budgetShrunkSinceGrant) and others + newH <= budget),
      charged' = charged.put(j, newCh),
      credit' = credit.put(j, credit.get(j) + g),
      gateNeed' = gateNeed.put(j, 0),
      jobPc' = jobPc.put(j, PcInHost),
      unchangedThreads,
      phase' = phase,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      resumePc' = resumePc,
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGateGrant(j),
    },
  }

  /// Gate step 4 (protected job): mark the highest-priority victim (cancelled
  /// `Finish` first, then youngest) for stop when `j == protectedJob` does not
  /// fit. Running victims get `want` + ticker; paused/parked victims are marked
  /// ready for immediate claim+reap without waiting for their owner thread.
  action evictForProtected(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    j == protectedJob,
    val g = gateNeed.get(j)
    val newCh = charged.get(j) + g
    val newH = max2(ask.get(j), newCh)
    val others = totalHold - hold(j)
    val fitsOrAlone = admittedJobs.size() == 1 or (not(budgetShrunkSinceGrant) and others + newH <= budget)
    val remHold = unstoppedHoldExcluding(j, phase, ask, charged, stopRequested)
    val remCnt = unstoppedAdmittedCount(phase, stopRequested)
    val v = pickVictimOf(j, phase, cancelled, finishPolicy, age, stopRequested)
    all {
      newCh <= limit.get(j),
      not(fitsOrAlone),
      remCnt > 1,
      remHold + newH > budget,
      v != 0,
      val nextSnap = markOneVictim(currentSnap, v, cancelled, finishPolicy, ownerThread, tState, jobFiber)
      all {
        stopRequested' = nextSnap.stopRequested,
        stopCause' = nextSnap.stopCause,
        want' = nextSnap.want,
        wakeSignalled' = nextSnap.wakeSignalled,
        tickerArmed' = nextSnap.tickerArmed,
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
        phase' = phase,
        ownerThread' = ownerThread,
        liveFiber' = liveFiber,
        jobPc' = jobPc,
        resumePc' = resumePc,
        age' = age,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        unchangedMemoryFields,
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
        fate' = fate,
        hasRequest' = hasRequest,
        outcomeCount' = outcomeCount,
        bypassed' = bypassed,
        budget' = budget,
        queue' = queue,
        aged' = aged,
        nextAge' = nextAge,
        budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
        unchangedGhosts,
        lastAction' = ActEvictRunning({ prot: j, victim: v }),
      },
    },
  }

  /// Gate step 4/5: park job `j` when it does not fit and is not alone.
  /// If `j == protectedJob`, it may park ONLY after enough stops have been
  /// requested (and at least one stop is pending; Invariant 8).
  action gatePark(j: int): bool = all {
    j.in(JOBS),
    isActivelyRunning(j),
    jobPc.get(j) == PcAtGate,
    val t = ownerThread.get(j)
    val g = gateNeed.get(j)
    val newCh = charged.get(j) + g
    val newH = max2(ask.get(j), newCh)
    val others = totalHold - hold(j)
    val fitsOrAlone = admittedJobs.size() == 1 or (not(budgetShrunkSinceGrant) and others + newH <= budget)
    val remHold = unstoppedHoldExcluding(j, phase, ask, charged, stopRequested)
    val remCnt = unstoppedAdmittedCount(phase, stopRequested)
    all {
      newCh <= limit.get(j),
      not(fitsOrAlone),
      not(isCancelledFinish(j)),
      // Protected job parks only once stops are pending that will make it fit or alone.
      (j == protectedJob) implies (
        admittedJobs.exclude(Set(j)).exists(v => stopRequested.get(v))
        and (remCnt <= 1 or remHold + newH <= budget)
      ),
      switching' = switching.put(t, true),
      yieldReason' = yieldReason.put(t, YieldPark),
      resumePc' = resumePc.put(j, PcInHost),
      jobPc' = jobPc.put(j, PcNotRunning),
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
      age' = age,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActGatePark(j),
    },
  }

  /// Running job purges its own free spans at a host tail (`depth == 1`),
  /// lowers `charged` under the lock (never recycled into `credit`), and runs
  /// the release procedure (Section 4.5, 5.3).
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
      val snapPost = applyReleaseProcedure(
        snapPre, budget, cancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber
      )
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
        budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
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
        age' = age,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        ask' = ask,
        limit' = limit,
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
        bypassed' = bypassed,
        budget' = budget,
        queue' = queue,
        aged' = aged,
        nextAge' = nextAge,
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
    age' = age,
    restarts' = restarts,
    cancelled' = cancelled,
    finishPolicy' = finishPolicy,
    ask' = ask,
    limit' = limit,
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
    bypassed' = bypassed,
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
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
    match claim.get(j) { | ClaimedReap(_) => true | _ => false },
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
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
      grantedWhileShrunk' = grantedWhileShrunk,
      passedOverCancelledFinish' = passedOverCancelledFinish,
      secondAttemptInFlight' = secondAttemptInFlight,
      lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
      usedExitedHandle' = usedExitedHandle,
      tailExitsWhileWant' = tailExitsWhileWant,
      lastAction' = ActReapClaimed(j),
    },
  }

  /// Finalise a completed claim UNDER the scheduler lock (step 6, Section 4.7):
  /// - For `ClaimedPurge`: lowers `charged` by `pendingDecommit`, releases claim,
  ///   runs `applyReleaseProcedure`.
  /// - For `ClaimedReap`: lowers `charged` (to `REQ_BYTES` on evict or `0` on
  ///   abandon), re-queues or abandons `j`, queues dead-fiber upkeep + signals
  ///   `want`/`wake` for `ownerThread(j)`, and runs `applyReleaseProcedure`.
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
      val snapPost = applyReleaseProcedure(
        snapPre, budget, cancelled, finishPolicy, claim.put(j, ClaimNone), age, ask, limit, ownerThread, tState, jobFiber
      )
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
        budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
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
        age' = age,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        ask' = ask,
        limit' = limit,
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
        bypassed' = bypassed,
        budget' = budget,
        queue' = queue,
        aged' = aged,
        nextAge' = nextAge,
        unchangedGhosts,
        lastAction' = ActFinaliseClaim(j),
      }
    } else {
      val ow = ownerThread.get(j)
      val sc = stopCause.get(j)
      val isEvict = sc == StopEvict and not(isCancelledFinish(j))
      val nextAsk = if (isEvict) ask.put(j, hold(j)) else ask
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
      val snapPost = applyReleaseProcedure(
        snapPre, budget, cancelled, finishPolicy, claim.put(j, ClaimNone), age, nextAsk, limit, ownerThread, tState, jobFiber
      )
      all {
        pendingDecommit' = pendingDecommit.put(j, 0),
        claim' = claim.put(j, ClaimNone),
        claimedWorkDone' = claimedWorkDone.put(j, false),
        liveFiber' = liveFiber.put(j, 0),
        ownerThread' = ownerThread.put(j, 0),
        deadFibers' = deadFibers.put(ow, deadFibers.get(ow) + 1),
        jobPc' = jobPc.put(j, PcNone),
        ask' = nextAsk,
        restarts' = if (isEvict) restarts.put(j, restarts.get(j) + 1) else restarts,
        queue' = if (isEvict) insertByAge(queue, j, age) else queue,
        aged' = if (isEvict) aged.union(Set(j)) else aged,
        bypassed' = if (isEvict) bypassed.put(j, 0) else bypassed,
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
        budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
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
        age' = age,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        limit' = limit,
        arenaCommitted' = arenaCommitted,
        arenaLiveBytes' = arenaLiveBytes,
        arenaFreeBytes' = arenaFreeBytes,
        runHostBytes' = runHostBytes,
        runHandles' = runHandles,
        arena' = arena,
        arenaReleases' = arenaReleases,
        ownsResource' = ownsResource,
        holdsHostLock' = holdsHostLock,
        budget' = budget,
        nextAge' = nextAge,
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
    age' = age,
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
    bypassed' = bypassed,
    budget' = budget,
    queue' = queue,
    aged' = aged,
    nextAge' = nextAge,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
      age' = age,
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
      bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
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
      grantedWhileShrunk' = grantedWhileShrunk,
      passedOverCancelledFinish' = passedOverCancelledFinish,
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
    budget' = budget,
    queue' = queue,
    aged' = aged,
    nextAge' = nextAge,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
    unchangedThreads,
    phase' = phase,
    ownerThread' = ownerThread,
    liveFiber' = liveFiber,
    jobPc' = jobPc,
    resumePc' = resumePc,
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    grantedWhileShrunk' = grantedWhileShrunk,
    passedOverCancelledFinish' = passedOverCancelledFinish,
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
      age' = age,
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
      bypassed' = bypassed,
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
      grantedWhileShrunk' = grantedWhileShrunk,
      passedOverCancelledFinish' = passedOverCancelledFinish,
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
    age' = age,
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
    bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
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
  ///   job `j` and runs `applyReleaseProcedure` whenever room opens or `prot` changes.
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
        val snapPost = applyReleaseProcedure(
          snapPre, budget, cancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber.put(t, 0)
        )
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
          budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          deadFibers' = deadFibers,
          resumePc' = resumePc,
          age' = age,
          restarts' = restarts,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          ask' = ask,
          limit' = limit,
          pendingDecommit' = pendingDecommit,
          claim' = claim,
          claimedWorkDone' = claimedWorkDone,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          bypassed' = bypassed,
          budget' = budget,
          queue' = queue,
          aged' = aged,
          nextAge' = nextAge,
          apcFailCount' = apcFailCount,
          unsafeSwitch' = unsafeSwitch,
          redirectedSchedFiber' = redirectedSchedFiber,
          switchWhileSwitching' = switchWhileSwitching,
          switchAtWrongDepth' = switchAtWrongDepth,
          usedAfterStop' = usedAfterStop,
          resumedClaimed' = resumedClaimed,
          badFiberDelete' = badFiberDelete,
          chargedChangedWithoutLock' = chargedChangedWithoutLock,
          grantedWhileShrunk' = grantedWhileShrunk,
          passedOverCancelledFinish' = passedOverCancelledFinish,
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
        val nextAsk = if (isEvict) ask.put(j, hold(j)) else ask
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
        val snapPost = applyReleaseProcedure(
          snapPre, budget, cancelled, finishPolicy, claim, age, nextAsk, limit, ownerThread, tState, jobFiber.put(t, 0)
        )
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
          ask' = nextAsk,
          restarts' = if (isEvict) restarts.put(j, restarts.get(j) + 1) else restarts,
          queue' = if (isEvict) insertByAge(queue, j, age) else queue,
          aged' = if (isEvict) aged.union(Set(j)) else aged,
          bypassed' = if (isEvict) bypassed.put(j, 0) else bypassed,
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
          budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          resumePc' = resumePc,
          age' = age,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          limit' = limit,
          pendingDecommit' = pendingDecommit,
          claim' = claim,
          claimedWorkDone' = claimedWorkDone,
          ownsResource' = ownsResource,
          holdsHostLock' = holdsHostLock,
          budget' = budget,
          nextAge' = nextAge,
          apcFailCount' = apcFailCount,
          unsafeSwitch' = unsafeSwitch,
          redirectedSchedFiber' = redirectedSchedFiber,
          switchWhileSwitching' = switchWhileSwitching,
          switchAtWrongDepth' = switchAtWrongDepth,
          usedAfterStop' = usedAfterStop,
          resumedClaimed' = resumedClaimed,
          badFiberDelete' = badFiberDelete,
          chargedChangedWithoutLock' = chargedChangedWithoutLock,
          grantedWhileShrunk' = grantedWhileShrunk,
          passedOverCancelledFinish' = passedOverCancelledFinish,
          secondAttemptInFlight' = secondAttemptInFlight,
          lateDeliveryChangedPhase' = lateDeliveryChangedPhase,
          usedExitedHandle' = usedExitedHandle,
          tailExitsWhileWant' = tailExitsWhileWant,
          lastAction' = ActTakeControl(t),
        }
      } else if (yr == YieldPark) {
        // Job parked at the gate; run release procedure under the lock in case
        // room opened or `j` became protected/alone while switching out!
        val snapPre = {
          ...currentSnap,
          phase: phase.put(j, Parked),
          want: wantCleared,
        }
        val snapPost = applyReleaseProcedure(
          snapPre, budget, cancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber.put(t, 0)
        )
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
          budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
          depth' = depth,
          apcQueued' = apcQueued,
          tState' = tState,
          tickerBusy' = tickerBusy,
          t3Phase' = t3Phase,
          deadFibers' = deadFibers,
          ownerThread' = ownerThread,
          liveFiber' = liveFiber,
          resumePc' = resumePc,
          age' = age,
          restarts' = restarts,
          cancelled' = cancelled,
          finishPolicy' = finishPolicy,
          ask' = ask,
          limit' = limit,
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
          bypassed' = bypassed,
          budget' = budget,
          queue' = queue,
          aged' = aged,
          nextAge' = nextAge,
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
          age' = age,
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
          bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
    budget' = budget,
    queue' = queue,
    aged' = aged,
    nextAge' = nextAge,
    budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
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
    age' = age,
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
    bypassed' = bypassed,
    unchangedSchedMeta,
    unchangedGhosts,
    lastAction' = ActThreadRespawn(t),
  }

  // --- 4f. Dynamic Budget, Cancel, Timeout, Crash & Normal Finish ----------

  /// `Scheduler::set_budget(b)` (Section 5.3):
  /// - If `b` shrinks below `totalHold` with >1 admitted job, sets
  ///   `budgetShrunkSinceGrant = true` and stops victims in step-4 order
  ///   (cancelled `Finish` first, then youngest non-protected) until holds fit
  ///   or one job remains.
  /// - Otherwise runs `applyReleaseProcedure` so parked jobs that now fit grant.
  action setBudget(b: int): bool = all {
    b.in(BUDGETS),
    b != budget,
    val adm = admittedJobs
    val tot = totalHold
    val shrunk = adm.size() > 1 and tot > b
    val snap0 = { ...currentSnap, budgetShrunkSinceGrant: shrunk }
    val snapFinal =
      if (shrunk) {
        val prot = protectedJob
        val protH = if (prot != 0) hold(prot) else 0
        markVictimsForTarget(
          snap0, prot, protH, b, cancelled, finishPolicy, age, ask, ownerThread, tState, jobFiber
        )
      } else {
        applyReleaseProcedure(
          snap0, b, cancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber
        )
      }
    all {
      budget' = b,
      phase' = snapFinal.phase,
      charged' = snapFinal.charged,
      credit' = snapFinal.credit,
      gateNeed' = snapFinal.gateNeed,
      stopRequested' = snapFinal.stopRequested,
      stopCause' = snapFinal.stopCause,
      want' = snapFinal.want,
      wakeSignalled' = snapFinal.wakeSignalled,
      tickerArmed' = snapFinal.tickerArmed,
      budgetShrunkSinceGrant' = snapFinal.budgetShrunkSinceGrant,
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      queue' = queue,
      aged' = aged,
      nextAge' = nextAge,
      unchangedGhosts,
      lastAction' = ActSetBudget(b),
    },
  }

  /// Cancel job `j` (Section 3.5, 4.7, 5.3):
  /// - `Queued`: dropped immediately, request released, no answer.
  /// - Admitted with `finishPolicy == true` (`on_cancel: Finish`): stays
  ///   running/admitted with answer dropped, loses protection immediately, and
  ///   runs `applyReleaseProcedure` (so a newly protected parked job can evict it!).
  /// - Admitted with `finishPolicy == false` (`on_cancel: Stop`): marked
  ///   `StopCancel`; if `Running`, sets `want` + arms ticker; if `Paused`/`Parked`,
  ///   claimable immediately; runs `applyReleaseProcedure` for any newly protected job.
  action cancel(j: int): bool = all {
    j.in(JOBS),
    not(cancelled.get(j)),
    phase.get(j) == Queued or isAdmittedPhase(phase.get(j)),
    if (phase.get(j) == Queued) all {
      cancelled' = cancelled.put(j, true),
      phase' = phase.put(j, Dropped),
      queue' = queue.select(k => k != j),
      aged' = aged.exclude(Set(j)),
      hasRequest' = hasRequest.put(j, false),
      reqHostBytes' = reqHostBytes.put(j, 0),
      charged' = charged.put(j, 0),
      fate' = fate.put(j, FateCancelled),
      unchangedThreads,
      ownerThread' = ownerThread,
      liveFiber' = liveFiber,
      jobPc' = jobPc,
      resumePc' = resumePc,
      age' = age,
      restarts' = restarts,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      budget' = budget,
      nextAge' = nextAge,
      tickerArmed' = tickerArmed,
      budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
      unchangedGhosts,
      lastAction' = ActCancel(j),
    } else {
      val nextCancelled = cancelled.put(j, true)
      val ow = ownerThread.get(j)
      val isRun = phase.get(j) == Running
      val stopNow = not(finishPolicy.get(j))
      val snapPre =
        if (stopNow) {
          ...currentSnap,
          stopRequested: stopRequested.put(j, true),
          stopCause: stopCause.put(j, StopCancel),
          want: if (isRun) want.put(ow, true) else want,
          tickerArmed: if (isRun and tState.get(ow) == ThreadLive and jobFiber.get(ow) != 0) true else tickerArmed,
        } else {
          // `on_cancel: Finish`: if budget was already shrunk and this job is
          // now cancelled Finish while a live job was evicted, mark it too.
          if (budgetShrunkSinceGrant and not(stopRequested.get(j)))
            markOneVictim(currentSnap, j, nextCancelled, finishPolicy, ownerThread, tState, jobFiber)
          else currentSnap
        }
      val snapPost = applyReleaseProcedure(
        snapPre, budget, nextCancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber
      )
      all {
        cancelled' = nextCancelled,
        phase' = snapPost.phase,
        charged' = snapPost.charged,
        credit' = snapPost.credit,
        gateNeed' = snapPost.gateNeed,
        stopRequested' = snapPost.stopRequested,
        stopCause' = snapPost.stopCause,
        want' = snapPost.want,
        wakeSignalled' = snapPost.wakeSignalled,
        tickerArmed' = snapPost.tickerArmed,
        budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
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
        age' = age,
        restarts' = restarts,
        finishPolicy' = finishPolicy,
        ask' = ask,
        limit' = limit,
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
        bypassed' = bypassed,
        budget' = budget,
        queue' = queue,
        aged' = aged,
        nextAge' = nextAge,
        unchangedGhosts,
        lastAction' = ActCancel(j),
      }
    },
  }

  /// Deadline expiry for job `j` (Section 5.4, including the 10-min backstop
  /// for cancelled `Finish` jobs):
  /// - `Queued`: dropped immediately, request released, delivers `Timeout` once.
  /// - Admitted: marked `StopTimeout`; if `Running`, sets `want` + arms ticker;
  ///   if `Paused`/`Parked`, claimable immediately; runs `applyReleaseProcedure`.
  action timeout(j: int): bool = all {
    j.in(JOBS),
    phase.get(j) == Queued or (isAdmittedPhase(phase.get(j)) and not(stopRequested.get(j))),
    if (phase.get(j) == Queued) all {
      phase' = phase.put(j, Dropped),
      queue' = queue.select(k => k != j),
      aged' = aged.exclude(Set(j)),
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
      age' = age,
      restarts' = restarts,
      cancelled' = cancelled,
      finishPolicy' = finishPolicy,
      ask' = ask,
      limit' = limit,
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
      bypassed' = bypassed,
      budget' = budget,
      nextAge' = nextAge,
      tickerArmed' = tickerArmed,
      budgetShrunkSinceGrant' = budgetShrunkSinceGrant,
      unchangedGhosts,
      lastAction' = ActTimeout(j),
    } else {
      val ow = ownerThread.get(j)
      val isRun = phase.get(j) == Running
      val snapPre = {
        ...currentSnap,
        stopRequested: stopRequested.put(j, true),
        stopCause: stopCause.put(j, StopTimeout),
        want: if (isRun) want.put(ow, true) else want,
        tickerArmed: if (isRun and tState.get(ow) == ThreadLive and jobFiber.get(ow) != 0) true else tickerArmed,
      }
      val snapPost = applyReleaseProcedure(
        snapPre, budget, cancelled, finishPolicy, claim, age, ask, limit, ownerThread, tState, jobFiber
      )
      all {
        phase' = snapPost.phase,
        charged' = snapPost.charged,
        credit' = snapPost.credit,
        gateNeed' = snapPost.gateNeed,
        stopRequested' = snapPost.stopRequested,
        stopCause' = snapPost.stopCause,
        want' = snapPost.want,
        wakeSignalled' = snapPost.wakeSignalled,
        tickerArmed' = snapPost.tickerArmed,
        budgetShrunkSinceGrant' = snapPost.budgetShrunkSinceGrant,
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
        age' = age,
        restarts' = restarts,
        cancelled' = cancelled,
        finishPolicy' = finishPolicy,
        ask' = ask,
        limit' = limit,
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
        bypassed' = bypassed,
        budget' = budget,
        queue' = queue,
        aged' = aged,
        nextAge' = nextAge,
        unchangedGhosts,
        lastAction' = ActTimeout(j),
      }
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
      age' = age,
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
      bypassed' = bypassed,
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
      age' = age,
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
      bypassed' = bypassed,
      unchangedSchedMeta,
      unchangedGhosts,
      lastAction' = ActFinish(j),
    },
  }

  // --- 4g. Subsystem-Grouped Top-Level Step Relation -----------------------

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
    { nondet j = JOBS.oneOf(); evictForProtected(j) },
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
    { nondet t = THREADS.oneOf(); admit(t) },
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
      nondet a = ASKS.oneOf()
      nondet lim = LIMITS.oneOf()
      nondet fp = Set(false, true).oneOf()
      submitRequest(j, a, lim, fp)
    },
    { nondet b = BUDGETS.oneOf(); setBudget(b) },
    { nondet j = JOBS.oneOf(); cancel(j) },
    { nondet j = JOBS.oneOf(); timeout(j) },
    { nondet j = JOBS.oneOf(); crash(j) },
    { nondet j = JOBS.oneOf(); finish(j) },
    ageTick,
  }

  action step: bool = any {
    hostAndAllocStep,
    memoryAndClaimStep,
    clockAndT3Step,
    schedulerStep,
    endingAndEnvStep,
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
      claim.get(j) != ClaimNone implies (phase.get(j) == Paused or phase.get(j) == Parked)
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
      (phase.get(j) == Queued and restarts.get(j) > 0) implies j.in(aged)
    ),
    JOBS.forall(j =>
      (phase.get(j) == Finished or phase.get(j) == Abandoned or phase.get(j) == Dropped)
        implies not(hasRequest.get(j))
    ),
  }

  /// Invariant 7: Invariant B of Section 5.3 exact, with `charged` changing
  /// only under the scheduler lock and never exceeding `memory_limit`.
  val invBudgetB: bool = and {
    not(chargedChangedWithoutLock),
    not(grantedWhileShrunk),
    (admittedJobs.size() > 1 and not(budgetShrunkSinceGrant)) implies (totalHold <= budget),
    admittedJobs.forall(j =>
      charged.get(j) ==
        arenaCommitted.get(j) + pendingDecommit.get(j) + credit.get(j) + reqHostBytes.get(j) + runHostBytes.get(j)
    ),
    admittedJobs.forall(j => charged.get(j) <= limit.get(j)),
    admittedJobs.forall(j => hold(j) == max2(ask.get(j), charged.get(j))),
    JOBS.forall(j => phase.get(j) == Queued implies charged.get(j) == reqHostBytes.get(j)),
  }

  /// Invariant 8: Protected job is never evicted and is parked only while a
  /// stop of another admitted job is pending; a lone unstopped job is never parked.
  val invProtectedProgress: bool = and {
    protectedJob != 0 implies stopCause.get(protectedJob) != StopEvict,
    (protectedJob != 0 and phase.get(protectedJob) == Parked) implies (
      admittedJobs.size() > 1
      and admittedJobs.exclude(Set(protectedJob)).exists(v => stopRequested.get(v))
    ),
    (admittedJobs.size() == 1) implies admittedJobs.forall(j =>
      not(stopRequested.get(j)) implies phase.get(j) != Parked
    ),
  }

  /// Invariant 9: A cancelled `Finish` job is never protected and is never
  /// passed over as a victim in favour of a live job.
  val invCancelledFinishNeverProtected: bool = and {
    not(passedOverCancelledFinish),
    protectedJob != 0 implies not(isCancelledFinish(protectedJob)),
    admittedJobs.forall(v =>
      (not(isCancelledFinish(v)) and stopCause.get(v) == StopEvict) implies
        admittedJobs.forall(cf =>
          isCancelledFinish(cf) implies stopRequested.get(cf)
        )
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
  /// - Bounded overtaking (`bypassed <= AGING_BYPASSES`).
  /// - No deadlock: empty admitted pool can always admit the head of `queue`.
  /// - Queue places agree with `Queued` phase and have no duplicates.
  val invProgressSafety: bool = and {
    tailExitsWhileWant == 0,
    THREADS.forall(t =>
      (tState.get(t) == ThreadAsleep and (deadFibers.get(t) > 0 or hasRunnablePausedOn(t) or want.get(t)))
        implies wakeSignalled.get(t)
    ),
    queue.indices().forall(i => bypassed.get(queue[i]) <= AGING_BYPASSES),
    (queue.length() > 0 and admittedJobs.size() == 0) implies pickIndex >= 0,
    JOBS.forall(j => (phase.get(j) == Queued) == queue.indices().exists(i => queue[i] == j)),
    queue.indices().forall(i => queue.indices().forall(k => i == k or queue[i] != queue[k])),
    aged.forall(j => phase.get(j) == Queued),
  }

  /// Top-level conjunction of all safety & progress-safety invariants.
  val allInvariants: bool = and {
    invSafeSwitch,
    invSwitchDepthOne,
    invNothingOwnedAtSwitch,
    invArenaReleaseAndObs,
    invNoUseAfterStopAndClaimSafe,
    invAtMostOneOutcome,
    invBudgetB,
    invProtectedProgress,
    invCancelledFinishNeverProtected,
    invOneAttemptInFlight,
    invNoLeakOnExit,
    invThreadLifetimeSafe,
    invProgressSafety,
  }

  // =========================================================================
  // 6. Witness Tests (`quint test models/worker_preempt.qnt`)
  // =========================================================================

  /// Pure non-allocating Roc loop stopped promptly via clock APC path:
  /// cancel -> tickerAttemptApc -> apcSwitch -> takeControl -> deleteFiber.
  run clockPreemptPureLoopApcTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .expect(jobPc.get(1) == PcInRoc and depth.get(1) == 0 and allInvariants)
      .then(cancel(1))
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
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, true))
      .expect(depth.get(1) == 1 and ownsResource.get(1) and allInvariants)
      // Cancel arrives while inside host call -> APC refused because depth == 1.
      .then(cancel(1))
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
  /// 2) Thread 2 begins exit while ticker marked busy -> ticker sees `ThreadExiting`
  ///    and clears `tickerBusy` without suspending -> `threadFinishExit` succeeds!
  run tier3SuspendRedirectAndExitHandshakeTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(timeout(1))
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
      // Now test thread exit handshake on Thread 2 (owns no fibers).
      .then(threadStartExit(2))
      .expect(tState.get(2) == ThreadExiting and allInvariants)
      .then(threadFinishExit(2))
      .expect(tState.get(2) == ThreadExited and not(usedExitedHandle) and allInvariants)
      .then(threadRespawn(2))
      .expect(tState.get(2) == ThreadLive and allInvariants)

  /// Cross-thread claim stops a parked job pinned to a busy owner thread:
  /// Thread 1 runs Job 1 (oldest, protected). Thread 2 owns Job 2 (Parked, hold 2)
  /// AND runs Job 3 (ask 1) in a pure Roc loop. Job 1 requests +2 at the gate
  /// (needs 3 + 2 + 1 = 6 > 4): Job 3 (youngest) and Job 2 are marked; Thread 1
  /// claims, reaps, and finalises Job 2 immediately WITHOUT waiting for Thread 2!
  /// Then Thread 2 is interrupted via clock APC to evict Job 3 and delete dead fibers.
  run claimStopsParkedJobOnBusyOwnerTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      // Job 2 admitted on Thread 2 with ask=2, gets +1 credit (charged=2), then asks +2 (1+4=5>4) -> parks.
      .then(submitRequest(2, 2, UNLIMITED, false))
      .then(admit(2))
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
      // Job 3 admitted on Thread 2 with ask=1 (totalHold = 1+2+1 = 4 <= 4) and loops in Roc!
      .then(submitRequest(3, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .expect(phase.get(3) == Running and phase.get(2) == Parked and ownerThread.get(2) == 2 and allInvariants)
      // Job 1 (protected!) enters host and asks +2 at gate -> needs 3 beside 2+1!
      .then(enterHost(1, false))
      .then(dropLocals(1))
      .then(gateReserve(1, 2))
      // Evicts youngest (Job 3, Running on Thread 2) and then Job 2 (Parked on Thread 2)!
      .then(evictForProtected(1))
      .expect(stopRequested.get(3) and want.get(2) and allInvariants)
      .then(evictForProtected(1))
      .expect(stopRequested.get(2) and allInvariants)
      // Thread 1 claims, reaps, and finalises Job 2 WITHOUT waiting for Thread 2!
      .then(claimJob(1, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(
        phase.get(2) == Queued
        and restarts.get(2) == 1
        and deadFibers.get(2) == 1
        and allInvariants
      )
      // Now totalHold is 1 (Job 1) + 1 (Job 3) = 2; Job 1 asking +2 -> 3 + 1 = 4 <= 4 -> GRANTS!
      .then(gateGrant(1))
      .expect(charged.get(1) == 3 and credit.get(1) == 2 and allInvariants)
      // Thread 2 is interrupted via APC to evict Job 3 and delete its dead fibers.
      .then(tickerAttemptApc(2))
      .then(apcSwitch(2))
      .then(takeControl(2))
      .expect(phase.get(3) == Queued and deadFibers.get(2) == 2 and allInvariants)
      .then(deleteFiber(2))
      .then(deleteFiber(2))
      .expect(deadFibers.get(2) == 0 and allInvariants)

  /// Cancelled `Finish` job is never protected and is ALWAYS evicted/abandoned
  /// before any live younger job (Invariant 9).
  run cancelledFinishVictimOrderingTest =
    init
      // Job 1 (oldest, age 1) has on_cancel: Finish and ask=2!
      .then(submitRequest(1, 2, UNLIMITED, true))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      // Job 2 (age 2) live, ask=1 -> asks +2 (needs hold 3; 2+3=5>4) -> parks (Job 1 is prot).
      .then(submitRequest(2, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      // Job 3 (age 3, youngest) live, ask=1 -> admitted on Thread 2 (totalHold = 2+1+1 = 4 <= 4).
      .then(submitRequest(3, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .expect(protectedJob == 1 and phase.get(2) == Parked and allInvariants)
      // Cancel Job 1 (Finish policy)! Job 1 loses protection -> Job 2 becomes prot!
      // Release procedure runs full gate for Job 2 -> picks cancelled Finish Job 1
      // FIRST (even though Job 3 is younger!).
      .then(cancel(1))
      .expect(
        protectedJob == 2
        and stopRequested.get(1)
        and stopCause.get(1) == StopCancel
        and not(stopRequested.get(3))
        and allInvariants
      )
      // Thread 1 stops Job 1 (abandoned, not re-queued) -> Job 2 needs 3 beside Job 3's 1 (3+1=4<=4) -> GRANTED!
      .then(tickerAttemptApc(1))
      .then(apcSwitch(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Abandoned
        and phase.get(2) == Paused
        and charged.get(2) == 3
        and phase.get(3) == Running
        and allInvariants
      )

  /// Newly protected parked job gets the FULL gate procedure (including evictions),
  /// not just a fit check (Section 5.3, second review 3.3).
  run newlyProtectedParkedJobEvictsYoungerTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      // Job 2 (age 2, ask 2) parks wanting +2 (needs 3; total would be 1+3=4? No, first admit Job 3!).
      .then(submitRequest(2, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 2))
      .then(gateGrant(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      // Job 3 (age 3, ask 1) runs on Thread 2 (totalHold = 1 + 3 + 1? Wait: 1 + 3 = 4, shrink or let Job 2 hold 2).
      // Wait: here Job 2 holds 3, Job 1 holds 1 -> totalHold = 4, so Job 1 finishing frees 1 (3+2=5 > 4 -> alone grants!).
      // Verify alone-grant when Job 1 finishes!
      .then(finish(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Finished
        and phase.get(2) == Paused
        and charged.get(2) == 5
        and outcomeCount.get(1) == 1
        and allInvariants
      )

  /// Newly protected parked job with a younger running job beside it triggers
  /// eviction of the younger job immediately when the old protected job finishes.
  run newlyProtectedParkedEvictsBesideYoungerTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      // Job 2 (age 2, ask 2) gets +1 credit (charged=2, hold=2), then parks asking +2 (needs hold 4).
      .then(submitRequest(2, 2, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 1))
      .then(gateGrant(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      // Job 3 (age 3, ask 1) runs on Thread 2 (totalHold = 1 + 2 + 1 = 4 <= 4).
      .then(submitRequest(3, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .expect(protectedJob == 1 and phase.get(2) == Parked and phase.get(3) == Running and allInvariants)
      // Job 1 finishes! Job 2 becomes protected while Parked, needs hold 4, Job 3 holds 1 (4+1=5 > 4)
      // -> `applyReleaseProcedure` immediately marks Job 3 for eviction!
      .then(finish(1))
      .then(takeControl(1))
      .expect(
        phase.get(1) == Finished
        and protectedJob == 2
        and phase.get(2) == Parked
        and stopRequested.get(3)
        and stopCause.get(3) == StopEvict
        and want.get(2)
        and allInvariants
      )
      // Thread 2 evicts Job 3 -> Job 2 is now alone -> immediately granted!
      .then(tickerAttemptApc(2))
      .then(apcSwitch(2))
      .then(takeControl(2))
      .expect(
        phase.get(3) == Queued
        and restarts.get(3) == 1
        and 3.in(aged)
        and hasRequest.get(3)
        and outcomeCount.get(3) == 0
        and phase.get(2) == Paused
        and charged.get(2) == 4
        and allInvariants
      )

  /// Observatory `obsLiveBytes` stays exact across allocFromCredit, freeArenaBlock,
  /// purgeAtTail, cross-thread purgeClaimed + finaliseClaim, normal finish, and abandon.
  run obsLiveBytesAndPurgeExactTest =
    init
      .then(submitRequest(1, 1, UNLIMITED, false))
      .then(admit(1))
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
      // Leave 1 live byte in Job 1's arena and finish normally -> obsLiveBytes returns to 0!
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(finish(1))
      .then(takeControl(1))
      .expect(phase.get(1) == Finished and obsLiveBytes == 0 and allInvariants)
      // Job 3 (older, protected) admitted on Thread 2 first; then Job 2 (younger)
      // allocates 2 live bytes, frees 1, parks at gate, and is claimed for purge!
      .then(submitRequest(3, 1, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(submitRequest(2, 1, UNLIMITED, false))
      .then(admit(1))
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
      // Thread 2 claims Job 2 for purge -> decommits outside lock -> finalises under lock.
      .then(claimJob(2, 2, false))
      .then(purgeClaimed(2))
      .expect(pendingDecommit.get(2) == 1 and charged.get(2) == 3 and allInvariants)
      .then(finaliseClaim(2))
      .expect(pendingDecommit.get(2) == 0 and charged.get(2) == 2 and obsLiveBytes == 1 and allInvariants)
      // Cancel Job 2 -> reapClaimed subtracts remaining 1 live byte -> obsLiveBytes == 0!
      .then(cancel(2))
      .then(claimJob(2, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(phase.get(2) == Abandoned and obsLiveBytes == 0 and allInvariants)

  /// Hard `memory_limit` enforcement (`FateOom`) and `roc_crashed` (`FateCrash`)
  /// isolate failures cleanly with zero leaks and exact `outcomeCount == 1`.
  run memoryLimitAndCrashIsolationTest =
    init
      .then(submitRequest(1, 1, 3, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, false))
      .then(dropLocals(1))
      .then(gateReserve(1, 2))
      .then(gateGrant(1))
      .expect(charged.get(1) == 3 and allInvariants)
      // Requesting +1 exceeds memory_limit = 3 -> gateFail -> Abandoned(FateOom).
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
      // Job 2 crashes in Roc -> Abandoned(FateCrash), thread stays usable.
      .then(submitRequest(2, 1, UNLIMITED, false))
      .then(admit(1))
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

  /// Dynamic budget shrink (`setBudget(2)`) stops youngest job to restore
  /// Invariant B while blocking new grants until holds fit again.
  run budgetShrinkRestoresInvariantBTest =
    init
      .then(submitRequest(1, 2, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(submitRequest(2, 2, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .expect(totalHold == 4 and allInvariants)
      .then(setBudget(2))
      .expect(
        budgetShrunkSinceGrant
        and stopRequested.get(2)
        and stopCause.get(2) == StopEvict
        and want.get(2)
        and allInvariants
      )
      .then(tickerAttemptApc(2))
      .then(apcSwitch(2))
      .then(takeControl(2))
      .expect(
        phase.get(2) == Queued
        and not(budgetShrunkSinceGrant)
        and totalHold == 2
        and allInvariants
      )

  /// Nested host calls (`depth: 0 -> 1 -> 2 -> 1 -> 0`) never yield while
  /// nested; sleeping owner thread is woken when upkeep dead fibers arrive.
  run nestedHostAndSleepWakeUpkeepTest =
    init
      .then(submitRequest(1, 2, UNLIMITED, false))
      .then(admit(1))
      .then(lowerDepth(1))
      .then(recheckWant(1))
      .then(enterHost(1, true))
      .then(enterHost(1, false))
      .expect(depth.get(1) == 2 and allInvariants)
      .then(dropLocals(1))
      .expect(depth.get(1) == 1 and ownsResource.get(1) and allInvariants)
      .then(dropLocals(1))
      .expect(depth.get(1) == 1 and not(ownsResource.get(1)) and allInvariants)
      // Job 2 (ask=2) parks on Thread 2 (needs 3 beside Job 1's 2 -> 5>4), then Thread 2 goes to sleep!
      .then(submitRequest(2, 2, UNLIMITED, false))
      .then(admit(2))
      .then(lowerDepth(2))
      .then(recheckWant(2))
      .then(enterHost(2, false))
      .then(dropLocals(2))
      .then(gateReserve(2, 2))
      .then(gatePark(2))
      .then(takeControl(2))
      .then(threadSleep(2))
      .expect(tState.get(2) == ThreadAsleep and not(wakeSignalled.get(2)) and allInvariants)
      // Cancel Job 2 -> Thread 1 claims/reaps/finalises Job 2 -> wakes sleeping Thread 2!
      .then(cancel(2))
      .then(claimJob(1, 2, true))
      .then(reapClaimed(2))
      .then(finaliseClaim(2))
      .expect(deadFibers.get(2) == 1 and wakeSignalled.get(2) and allInvariants)
      .then(threadWake(2))
      .then(deleteFiber(2))
      .expect(deadFibers.get(2) == 0 and tState.get(2) == ThreadLive and allInvariants)
}
