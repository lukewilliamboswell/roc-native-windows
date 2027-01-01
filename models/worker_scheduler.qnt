// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Roc worker scheduler as
 * redesigned for jobs that wait: the crate `host-scheduler`
 * (`host/crates/host-scheduler`). One model, one crate: this model names
 * that crate and nothing else. Its action names match the crate's public
 * transitions in `scheduler.rs` (marking a run, entering wait, waking,
 * reaping, and the request, admission, gate, cancel, deadline, and budget
 * transitions).
 *
 * It replaces `worker_memory.qnt` (which described a deleted `budget.rs`)
 * and owns the scheduling half that `worker_preempt.qnt` used to carry:
 * admission, the waiting and ready sets, re-admission, budgets, eviction,
 * D7 and fairness. Re-admission is modelled here and nowhere else.
 * `worker_preempt.qnt` carries the decisions out on fibers.
 *
 * The design:
 * - Admitted jobs split into the active set (Active, ParkedMem, WaitSlot,
 *   and a stopping job that still holds its slot) and the waiting pool
 *   (Waiting, Ready, and a stopping job that had detached). Only the active
 *   set holds admission slots.
 * - An active job holds `max(ask, charged)`; a job in the waiting pool
 *   counts only what it has `charged`. Invariant B becomes: active holds
 *   plus waiting charged fit the budget, unless at most one job is in the
 *   active set or a budget shrink is being worked off.
 * - Waiting memory is carved out of the budget under its own cap,
 *   `waitCap(B) = B / 2`, and waiting jobs are counted under
 *   `WAIT_COUNT_CAP`. A job that waits when either cap is full waits in
 *   its slot (`WaitSlot`) instead: nothing fails. Both kinds of wait return
 *   unspent credit (`ask := charged`).
 * - A ready job re-admits on what it has charged, never on a fresh first
 *   ask: its memory is already counted, so re-admission needs only a slot.
 * - Ready jobs go ahead of fresh requests, oldest first, under a quota of
 *   `READY_BURST` consecutive re-admissions while a fresh request that fits
 *   waits.
 * - A memory request evicts only from the active set (Active, ParkedMem),
 *   preferring cancelled `Finish` jobs, then runs that can be re-run
 *   (unmarked), then marked runs, youngest first within each class. A
 *   waiter (WaitSlot, Waiting, Ready) is never stopped for memory, not even
 *   on a budget shrink.
 * - A run is marked by its first waiting effect (D7). A marked run that is
 *   evicted ends `Interrupted` and is never requeued.
 *
 * Scope & Fidelity Notes:
 * - Units are 8 MiB, so the minimum budget of 64 MiB (`MIN_BUDGET`,
 *   `scheduler.rs`) is 8 units and the first ask of 16 MiB (`FIRST_ASK`) is
 *   2 units. At the minimum budget the waiting cap is 4 units (32 MiB),
 *   which always leaves room for one first ask beside the waiters. The
 *   budget moves between 8 and 12 units, so a shrink from 12 to 8 is
 *   explored.
 * - `JOBS = {1..4}` with `SLOTS = 2`, so waiting beyond the slot count is
 *   expressible. Jobs are not reused once done.
 * - Threads, time slices and fibers are out of scope (`worker_preempt.qnt`).
 *   Aging barriers among fresh requests are not modelled.
 * - The state is one record `s` so the release procedure and victim
 *   selection are pure functions over it, as they are over the scheduler's
 *   lock-protected state in the crate.
 */
module worker_scheduler {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Request identities (`JobId`, the engine's effect ids).
  pure val JOBS: Set[int] = Set(1, 2, 3, 4)

  /// Admission slots (`Limits.max_admitted`).
  pure val SLOTS: int = 2

  /// Detached waiting jobs at most (the waiting cap, W5).
  pure val WAIT_COUNT_CAP: int = 2

  /// Consecutive ready re-admissions while a fresh request that fits waits.
  pure val READY_BURST: int = 2

  /// Budgets in 8 MiB units: 64 MiB (the minimum) and 96 MiB.
  pure val MIN_BUDGET: int = 8
  pure val BUDGETS: Set[int] = Set(8, 12)
  pure val INITIAL_BUDGET: int = 8

  /// The first ask (16 MiB).
  pure val FIRST_ASK: int = 2

  /// Declared asks: below, at, and above the first ask (9 runs alone).
  pure val ASKS: Set[int] = Set(1, FIRST_ASK, 9)

  /// `memory_limit`: 3 units, or unlimited.
  pure val UNLIMITED: int = 99
  pure val LIMITS: Set[int] = Set(3, UNLIMITED)

  /// Gate requests (`gate_reserve` deficits); 6 forces eviction.
  pure val GATE_ASKS: Set[int] = Set(1, 2, 6)

  /// Bytes a fresh attempt is charged on admission (its input).
  pure val INPUT: int = 1

  /// Why a job is being stopped (`host_scheduler::StopCause`, plus the
  /// out-of-memory abandon of the memory gate).
  type StopCause =
    | StopCancel
    | StopTimeout
    | StopEvict
    | StopOom

  /// How a request ended, as the page sees it.
  type Outcome =
    | OutOk
    | OutCancelled
    | OutTimedOut
    | OutInterrupted   // D7: a marked run that was evicted; new `WorkFault`
    | OutOutOfMemory

  /// A request's scheduling phase.
  type Phase =
    | Idle
    | Queued
    | Active              // running or paused on its thread; holds a slot
    | ParkedMem           // at the memory gate; holds a slot
    | WaitSlot            // waiting on I/O in its slot (`WaitMode::InSlot`)
    | Waiting             // waiting on I/O detached (`WaitMode::Detached`)
    | Ready               // woken, detached, awaiting re-admission
    | Stopping(StopCause) // claimed or told to stop; the reaper is pending
    | Done(Outcome)

  /// The scheduler's lock-protected state (`Scheduler` in the crate).
  type Sched = {
    phase: int -> Phase,
    // Arrival order; kept across eviction and requeue.
    age: int -> int,
    // `ask`: the reservation beyond what is charged.
    ask: int -> int,
    // `charged`: what the job's arena and host bytes have taken.
    charged: int -> int,
    // `pending_grant`: what a ParkedMem job waits for.
    need: int -> int,
    // D7: the attempt has called a waiting effect.
    marked: int -> bool,
    cancelled: int -> bool,
    // `on_cancel: Finish`.
    finishPolicy: int -> bool,
    limit: int -> int,
    restarts: int -> int,
    // Whether the job occupies an admission slot.
    holdsSlot: int -> bool,
    budget: int,
    nextAge: int,
    // `shrunk_over_budget`: a shrink left active holds over the budget.
    shrunk: bool,
    // A shrink left the waiting pool over its cap.
    waitShrunk: bool,
    // Consecutive ready re-admissions while a fresh request waited.
    readyStreak: int,
    // Ghost: a waiter (WaitSlot, Waiting, Ready) was chosen as a victim.
    waiterStoppedForMemory: bool,
    // Ghost: a marked victim was chosen while an unmarked one could be.
    markedVictimOverRerunnable: bool,
  }

  /// Action tag for trace replay against the crate's property test.
  type Action =
    | ActInit
    | ActSubmit({ job: int, ask: int, limit: int, finishPolicy: bool })
    | ActAdmitFresh(int)
    | ActReadmitReady(int)
    | ActGate({ job: int, bytes: int })
    | ActDecommit(int)
    | ActMarkRun(int)
    | ActEnterWait({ job: int, charged: int })
    | ActWoken(int)
    | ActFinish(int)
    | ActCancel(int)
    | ActTimeout(int)
    | ActReaped(int)
    | ActSetBudget(int)

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// `host_scheduler::Scheduler`.
  var s: Sched

  /// Ghost: a marked run was requeued (D7 broken).
  var requeuedMarked: bool

  /// Ghost: a ready job was re-admitted ahead of an older ready job.
  var readyOutOfOrder: bool

  /// Ghost: a fresh request was admitted while a ready job could have been,
  /// within the ready quota.
  var freshPassedReady: bool

  /// Ghost: a ready job was re-admitted past the quota while a fresh
  /// request that fits waited.
  var readyPassedQuota: bool

  /// The last transition, for trace replay.
  var lastAction: Action

  // =========================================================================
  // 3. Pure Helpers & Derived Queries
  // =========================================================================

  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  /// The waiting pool's memory cap, carved out of the budget.
  pure def waitCap(b: int): int = b / 2

  pure def isStopping(p: Phase): bool = match p { | Stopping(_) => true | _ => false }
  pure def isDone(p: Phase): bool = match p { | Done(_) => true | _ => false }
  pure def causeOf(p: Phase): StopCause = match p { | Stopping(c) => c | _ => StopCancel }

  /// Competes for memory: may run, or waits at the memory gate.
  pure def isCompeting(p: Phase): bool = p == Active or p == ParkedMem

  pure def isWaiter(p: Phase): bool = p == WaitSlot or p == Waiting or p == Ready

  pure def isLive(p: Phase): bool = isCompeting(p) or isWaiter(p)

  pure def inActiveSet(st: Sched, j: int): bool = {
    val p = st.phase.get(j)
    isCompeting(p) or p == WaitSlot or (isStopping(p) and st.holdsSlot.get(j))
  }

  pure def inWaitPool(st: Sched, j: int): bool = {
    val p = st.phase.get(j)
    p == Waiting or p == Ready or (isStopping(p) and not(st.holdsSlot.get(j)))
  }

  pure def holdOf(st: Sched, j: int): int = max2(st.ask.get(j), st.charged.get(j))

  pure def activeCount(st: Sched): int = JOBS.filter(j => inActiveSet(st, j)).size()
  pure def waitCount(st: Sched): int = JOBS.filter(j => inWaitPool(st, j)).size()

  pure def activeHold(st: Sched): int =
    JOBS.fold(0, (acc, j) => if (inActiveSet(st, j)) acc + holdOf(st, j) else acc)

  pure def waitPool(st: Sched): int =
    JOBS.fold(0, (acc, j) => if (inWaitPool(st, j)) acc + st.charged.get(j) else acc)

  pure def total(st: Sched): int = activeHold(st) + waitPool(st)

  pure def slotFree(st: Sched): bool = activeCount(st) < SLOTS

  pure def cancelledFinish(st: Sched, j: int): bool =
    st.cancelled.get(j) and st.finishPolicy.get(j)

  /// The protected job: the oldest competing job that is not a cancelled
  /// `Finish` job (`protected_id`), or 0.
  pure def protectedOf(st: Sched): int =
    JOBS.fold(0, (best, j) =>
      if (not(isCompeting(st.phase.get(j))) or cancelledFinish(st, j)) best
      else if (best == 0 or st.age.get(j) < st.age.get(best)) j
      else best
    )

  /// Victim class: cancelled `Finish` first, then re-runnable, then marked.
  pure def victimClass(st: Sched, j: int): int =
    if (cancelledFinish(st, j)) 0
    else if (not(st.marked.get(j))) 1
    else 2

  /// Only competing jobs other than the protected one may be victims.
  pure def isCandidate(st: Sched, prot: int, j: int): bool =
    j != prot and isCompeting(st.phase.get(j))

  pure def betterVictim(st: Sched, a: int, b: int): bool =
    victimClass(st, a) < victimClass(st, b)
    or (victimClass(st, a) == victimClass(st, b) and st.age.get(a) > st.age.get(b))

  /// `select_victims_for`, one victim at a time; 0 if none.
  pure def pickVictimOf(st: Sched, prot: int): int =
    JOBS.fold(0, (best, j) =>
      if (not(isCandidate(st, prot, j))) best
      else if (best == 0 or betterVictim(st, j, best)) j
      else best
    )

  pure def markVictim(st: Sched, prot: int, v: int): Sched = {
    val cause = if (cancelledFinish(st, v)) StopCancel else StopEvict
    val rerunnableExisted = JOBS.exists(k =>
      isCandidate(st, prot, k) and not(st.marked.get(k)) and not(cancelledFinish(st, k))
    )
    val badChoice = st.marked.get(v) and not(cancelledFinish(st, v)) and rerunnableExisted
    {
      ...st,
      phase: st.phase.set(v, Stopping(cause)),
      need: st.need.set(v, 0),
      waiterStoppedForMemory: st.waiterStoppedForMemory or isWaiter(st.phase.get(v)),
      markedVictimOverRerunnable: st.markedVictimOverRerunnable or badChoice,
    }
  }

  /// Memory left once every job already stopping has been reaped, with the
  /// protected job holding `protHold`.
  pure def futureTotal(st: Sched, prot: int, protHold: int): int =
    waitPool(st) + protHold + JOBS.fold(0, (acc, j) =>
      if (j == prot or not(inActiveSet(st, j)) or isStopping(st.phase.get(j))) acc
      else acc + holdOf(st, j)
    )

  pure def evictStep(st: Sched, prot: int, protHold: int): Sched = {
    val v = if (futureTotal(st, prot, protHold) > st.budget) pickVictimOf(st, prot) else 0
    if (v != 0) markVictim(st, prot, v) else st
  }

  /// Mark victims until the protected job would fit, or none remain.
  pure def evictFor(st: Sched, prot: int, protHold: int): Sched =
    evictStep(evictStep(evictStep(st, prot, protHold), prot, protHold), prot, protHold)

  pure def fitsWith(st: Sched, j: int, newHold: int): bool =
    total(st) - holdOf(st, j) + newHold <= st.budget

  /// Gate step 2 for a parked job: grant if it fits or competes alone.
  pure def tryGrant(st: Sched, j: int): Sched = {
    val g = st.need.get(j)
    val newCh = st.charged.get(j) + g
    val newHold = max2(st.ask.get(j), newCh)
    if (st.phase.get(j) == ParkedMem and g > 0 and (fitsWith(st, j, newHold) or activeCount(st) == 1))
      {
        ...st,
        phase: st.phase.set(j, Active),
        charged: st.charged.set(j, newCh),
        need: st.need.set(j, 0),
      }
    else st
  }

  pure def oldestParkedExcept(st: Sched, excl: Set[int]): int =
    JOBS.fold(0, (best, j) =>
      if (j.in(excl) or st.phase.get(j) != ParkedMem) best
      else if (best == 0 or st.age.get(j) < st.age.get(best)) j
      else best
    )

  /// The release procedure (`run_release`), run after every transition:
  /// 1. the protected job, if parked, gets the whole gate: a grant, or
  ///    victims from the active set;
  /// 2. other parked jobs, oldest first, get step 2 only.
  pure def release(st: Sched): Sched = {
    val prot = protectedOf(st)
    val s1 =
      if (prot != 0 and st.phase.get(prot) == ParkedMem) {
        val granted = tryGrant(st, prot)
        if (granted.phase.get(prot) != ParkedMem) granted
        else evictFor(st, prot, max2(st.ask.get(prot), st.charged.get(prot) + st.need.get(prot)))
      } else st
    val o1 = oldestParkedExcept(s1, Set(prot))
    val s2 = if (o1 != 0) tryGrant(s1, o1) else s1
    val o2 = oldestParkedExcept(s2, Set(prot, o1))
    val s3 = if (o2 != 0) tryGrant(s2, o2) else s2
    val o3 = oldestParkedExcept(s3, Set(prot, o1, o2))
    if (o3 != 0) tryGrant(s3, o3) else s3
  }

  /// Clear the shrink flags once the budget and the waiting cap hold again.
  pure def refreshFlags(st: Sched): Sched = {
    ...st,
    shrunk: st.shrunk and activeCount(st) > 1 and total(st) > st.budget,
    waitShrunk: st.waitShrunk and waitPool(st) > waitCap(st.budget),
  }

  pure def settle(st: Sched): Sched = refreshFlags(release(st))

  pure def oldestReady(st: Sched): int =
    JOBS.fold(0, (best, j) =>
      if (st.phase.get(j) != Ready) best
      else if (best == 0 or st.age.get(j) < st.age.get(best)) j
      else best
    )

  pure def anyQueued(st: Sched): bool = JOBS.exists(j => st.phase.get(j) == Queued)

  /// A ready job could take a free slot: re-admission needs no new memory,
  /// but is held while a job competing alone has the budget overrun.
  pure def readyReadmittable(st: Sched): bool = and {
    oldestReady(st) != 0,
    slotFree(st),
    total(st) <= st.budget or activeCount(st) == 0,
  }

  /// A fresh request fits a free slot (or nothing is active: it runs alone).
  pure def freshFits(st: Sched, j: int): bool = and {
    st.phase.get(j) == Queued,
    slotFree(st),
    activeCount(st) == 0 or (not(st.shrunk) and total(st) + st.ask.get(j) <= st.budget),
  }

  pure def anyFreshFits(st: Sched): bool = JOBS.exists(j => freshFits(st, j))

  pure def canReadmit(st: Sched, j: int): bool = and {
    j == oldestReady(st),
    readyReadmittable(st),
    st.readyStreak < READY_BURST or not(anyFreshFits(st)),
  }

  pure def canAdmitFresh(st: Sched, j: int): bool = and {
    freshFits(st, j),
    not(readyReadmittable(st)) or st.readyStreak >= READY_BURST,
  }

  /// Clear what an ended or requeued request holds.
  pure def cleared(st: Sched, j: int, p: Phase): Sched = {
    ...st,
    phase: st.phase.set(j, p),
    charged: st.charged.set(j, 0),
    need: st.need.set(j, 0),
    holdsSlot: st.holdsSlot.set(j, false),
  }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    s' = {
      phase: JOBS.mapBy(_ => Idle),
      age: JOBS.mapBy(_ => 0),
      ask: JOBS.mapBy(_ => 0),
      charged: JOBS.mapBy(_ => 0),
      need: JOBS.mapBy(_ => 0),
      marked: JOBS.mapBy(_ => false),
      cancelled: JOBS.mapBy(_ => false),
      finishPolicy: JOBS.mapBy(_ => false),
      limit: JOBS.mapBy(_ => UNLIMITED),
      restarts: JOBS.mapBy(_ => 0),
      holdsSlot: JOBS.mapBy(_ => false),
      budget: INITIAL_BUDGET,
      nextAge: 1,
      shrunk: false,
      waitShrunk: false,
      readyStreak: 0,
      waiterStoppedForMemory: false,
      markedVictimOverRerunnable: false,
    },
    requeuedMarked' = false,
    readyOutOfOrder' = false,
    freshPassedReady' = false,
    readyPassedQuota' = false,
    lastAction' = ActInit,
  }

  action unchangedGhosts: bool = all {
    requeuedMarked' = requeuedMarked,
    readyOutOfOrder' = readyOutOfOrder,
    freshPassedReady' = freshPassedReady,
    readyPassedQuota' = readyPassedQuota,
  }

  // --- 4a. Requests and admission --------------------------------------------

  /// `Scheduler::request`: a new request joins the queue.
  action submit(j: int, a: int, l: int, fp: bool): bool = all {
    s.phase.get(j) == Idle,
    s' = {
      ...s,
      phase: s.phase.set(j, Queued),
      age: s.age.set(j, s.nextAge),
      ask: s.ask.set(j, a),
      limit: s.limit.set(j, l),
      finishPolicy: s.finishPolicy.set(j, fp),
      nextAge: s.nextAge + 1,
    },
    unchangedGhosts,
    lastAction' = ActSubmit({ job: j, ask: a, limit: l, finishPolicy: fp }),
  }

  /// `Scheduler::admit_fresh`: a queued request takes a free slot.
  action admitFresh(j: int): bool = all {
    canAdmitFresh(s, j),
    s' = settle({
      ...s,
      phase: s.phase.set(j, Active),
      holdsSlot: s.holdsSlot.set(j, true),
      charged: s.charged.set(j, INPUT),
      need: s.need.set(j, 0),
      marked: s.marked.set(j, false),
      readyStreak: 0,
    }),
    requeuedMarked' = requeuedMarked,
    readyOutOfOrder' = readyOutOfOrder,
    freshPassedReady' = (freshPassedReady or (readyReadmittable(s) and s.readyStreak < READY_BURST)),
    readyPassedQuota' = readyPassedQuota,
    lastAction' = ActAdmitFresh(j),
  }

  /// `Scheduler::readmit_ready`: the oldest ready job takes a free slot, on
  /// what it has charged. Answers `Directive::Resume`.
  action readmitReady(j: int): bool = all {
    canReadmit(s, j),
    s' = settle({
      ...s,
      phase: s.phase.set(j, Active),
      holdsSlot: s.holdsSlot.set(j, true),
      ask: s.ask.set(j, s.charged.get(j)),
      readyStreak: if (anyQueued(s)) min2(s.readyStreak + 1, READY_BURST) else 0,
    }),
    requeuedMarked' = requeuedMarked,
    readyOutOfOrder' = (readyOutOfOrder or j != oldestReady(s)),
    freshPassedReady' = freshPassedReady,
    readyPassedQuota' = (readyPassedQuota or (s.readyStreak >= READY_BURST and anyFreshFits(s))),
    lastAction' = ActReadmitReady(j),
  }

  // --- 4b. Memory --------------------------------------------------------------

  /// `Scheduler::gate`: an active job asks for `g` more.
  action gate(j: int, g: int): bool = {
    val newCh = s.charged.get(j) + g
    val newHold = max2(s.ask.get(j), newCh)
    val nxt =
      if (newCh > s.limit.get(j))
        { ...s, phase: s.phase.set(j, Stopping(StopOom)) }
      else if (fitsWith(s, j, newHold) or activeCount(s) == 1)
        { ...s, charged: s.charged.set(j, newCh) }
      else if (cancelledFinish(s, j))
        { ...s, phase: s.phase.set(j, Stopping(StopCancel)) }
      else
        { ...s, phase: s.phase.set(j, ParkedMem), need: s.need.set(j, g) }
    all {
      s.phase.get(j) == Active,
      s' = settle(nxt),
      unchangedGhosts,
      lastAction' = ActGate({ job: j, bytes: g }),
    }
  }


  /// `Scheduler::finalize_decommit`: an active job returned a page.
  action decommit(j: int): bool = all {
    s.phase.get(j) == Active,
    s.charged.get(j) > INPUT,
    s' = settle({ ...s, charged: s.charged.set(j, s.charged.get(j) - 1) }),
    unchangedGhosts,
    lastAction' = ActDecommit(j),
  }

  /// `Scheduler::set_budget`: a shrink evicts from the active set only.
  action setBudget(b: int): bool = {
    val shrink = b < s.budget
    val s0 = { ...s, budget: b }
    val over = total(s0) > b and activeCount(s0) > 1
    val s1 =
      if (shrink)
        { ...s0, shrunk: s0.shrunk or over, waitShrunk: s0.waitShrunk or waitPool(s0) > waitCap(b) }
      else s0
    val prot = protectedOf(s1)
    val protHold = if (prot == 0) 0 else max2(s1.ask.get(prot), s1.charged.get(prot) + s1.need.get(prot))
    all {
      b.in(BUDGETS),
      b != s.budget,
      s' = settle(if (shrink and over) evictFor(s1, prot, protHold) else s1),
      unchangedGhosts,
      lastAction' = ActSetBudget(b),
    }
  }


  // --- 4c. Waiting (FiberEvent) -----------------------------------------------

  /// `FiberEvent::MarkRun`: the attempt's first waiting effect (D7).
  action markRun(j: int): bool = all {
    s.phase.get(j) == Active,
    not(s.marked.get(j)),
    s' = { ...s, marked: s.marked.set(j, true) },
    unchangedGhosts,
    lastAction' = ActMarkRun(j),
  }

  /// `FiberEvent::EnterWait`: the job yielded to wait, charged `c` after its
  /// arena returned its free pages. Answers `Directive::Wait`.
  action enterWait(j: int, c: int): bool = {
    val detached = and {
      waitCount(s) < WAIT_COUNT_CAP,
      waitPool(s) + c <= waitCap(s.budget),
      not(s.waitShrunk),
      not(s.shrunk),
    }
    all {
      s.phase.get(j) == Active,
      s.marked.get(j),
      c >= INPUT,
      c <= s.charged.get(j),
      s' = settle({
        ...s,
        phase: s.phase.set(j, if (detached) Waiting else WaitSlot),
        holdsSlot: s.holdsSlot.set(j, not(detached)),
        ask: s.ask.set(j, c),
        charged: s.charged.set(j, c),
      }),
      unchangedGhosts,
      lastAction' = ActEnterWait({ job: j, charged: c }),
    }
  }


  /// `FiberEvent::Woken`: the latch fired with a wake or a deadline.
  action woken(j: int): bool = all {
    s.phase.get(j) == Waiting or s.phase.get(j) == WaitSlot,
    s' = settle({
      ...s,
      phase: s.phase.set(j, if (s.phase.get(j) == Waiting) Ready else Active),
    }),
    unchangedGhosts,
    lastAction' = ActWoken(j),
  }

  // --- 4d. Endings ---------------------------------------------------------------

  /// `Scheduler::complete_finish`: the job returned.
  action finish(j: int): bool = all {
    s.phase.get(j) == Active,
    s' = settle(cleared(s, j, Done(if (s.cancelled.get(j)) OutCancelled else OutOk))),
    unchangedGhosts,
    lastAction' = ActFinish(j),
  }

  /// `Scheduler::cancel`.
  action cancel(j: int): bool = {
    val c = { ...s, cancelled: s.cancelled.set(j, true) }
    val nxt =
      if (s.phase.get(j) == Queued) cleared(c, j, Done(OutCancelled))
      else if (s.finishPolicy.get(j) and s.phase.get(j) != ParkedMem) c
      else { ...c, phase: c.phase.set(j, Stopping(StopCancel)), need: c.need.set(j, 0) }
    all {
      s.phase.get(j) == Queued or isLive(s.phase.get(j)),
      not(s.cancelled.get(j)),
      s' = settle(nxt),
      unchangedGhosts,
      lastAction' = ActCancel(j),
    }
  }


  /// `Scheduler::expire_deadlines`, for one job.
  action timeout(j: int): bool = {
    val nxt =
      if (s.phase.get(j) == Queued) cleared(s, j, Done(OutTimedOut))
      else { ...s, phase: s.phase.set(j, Stopping(StopTimeout)), need: s.need.set(j, 0) }
    all {
      s.phase.get(j) == Queued or isLive(s.phase.get(j)),
      s' = settle(nxt),
      unchangedGhosts,
      lastAction' = ActTimeout(j),
    }
  }


  /// `FiberEvent::Reaped`: the reaper tore the attempt down. An unmarked
  /// evicted attempt is requeued with its age; a marked one is
  /// `Interrupted` (D7).
  action reaped(j: int): bool = {
    val cause = causeOf(s.phase.get(j))
    val requeue = cause == StopEvict and not(s.marked.get(j))
    val nxt =
      if (requeue) {
        val q = cleared(s, j, Queued)
        {
          ...q,
          ask: q.ask.set(j, min2(holdOf(s, j), 9)),
          restarts: q.restarts.set(j, s.restarts.get(j) + 1),
        }
      }
      else if (cause == StopEvict) cleared(s, j, Done(OutInterrupted))
      else if (cause == StopTimeout) cleared(s, j, Done(OutTimedOut))
      else if (cause == StopOom) cleared(s, j, Done(OutOutOfMemory))
      else cleared(s, j, Done(OutCancelled))
    all {
      isStopping(s.phase.get(j)),
      s' = settle(nxt),
      requeuedMarked' = (requeuedMarked or (requeue and s.marked.get(j))),
      readyOutOfOrder' = readyOutOfOrder,
      freshPassedReady' = freshPassedReady,
      readyPassedQuota' = readyPassedQuota,
      lastAction' = ActReaped(j),
    }
  }


  // --- 4e. Step -------------------------------------------------------------------

  action admissionStep: bool = {
    nondet j = JOBS.oneOf()
    nondet a = ASKS.oneOf()
    nondet l = LIMITS.oneOf()
    nondet fp = Set(true, false).oneOf()
    any { submit(j, a, l, fp), admitFresh(j), readmitReady(j) }
  }

  action memoryStep: bool = {
    nondet j = JOBS.oneOf()
    nondet g = GATE_ASKS.oneOf()
    nondet b = BUDGETS.oneOf()
    any { gate(j, g), decommit(j), setBudget(b) }
  }

  action waitStep: bool = {
    nondet j = JOBS.oneOf()
    nondet c = Set(1, 2, 3).oneOf()
    any { markRun(j), enterWait(j, c), woken(j) }
  }

  action endingStep: bool = {
    nondet j = JOBS.oneOf()
    any { finish(j), cancel(j), timeout(j), reaped(j) }
  }

  action step: bool = any { admissionStep, memoryStep, waitStep, endingStep }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Invariant B, restated for waiters: active holds plus waiting charged
  /// fit the budget, unless at most one job is in the active set or a
  /// shrink is being worked off.
  val invBudget: bool = total(s) <= s.budget or activeCount(s) <= 1 or s.shrunk

  /// Waiting memory stays under its carve-out, except after a shrink.
  val invWaitingCap: bool = waitPool(s) <= waitCap(s.budget) or s.waitShrunk

  /// Admission slots bound the active set.
  val invSlots: bool = activeCount(s) <= SLOTS

  /// Detached waiting jobs stay under the waiting count cap.
  val invWaitingCount: bool = waitCount(s) <= WAIT_COUNT_CAP

  /// D7: a marked run is never requeued; `Interrupted` means marked.
  val invMarkedNeverRequeued: bool = and {
    not(requeuedMarked),
    JOBS.forall(j => s.phase.get(j) == Done(OutInterrupted) implies s.marked.get(j)),
    JOBS.forall(j => s.phase.get(j) == Queued implies not(s.marked.get(j))),
  }

  /// Isolation (W5): a waiter is never stopped for memory.
  val invNoWaiterStoppedForMemory: bool = not(s.waiterStoppedForMemory)

  /// W6: eviction prefers victims that can be re-run.
  val invEvictionPrefersRerunnable: bool = not(s.markedVictimOverRerunnable)

  /// The protected job is never parked alone, and if parked, either a stop
  /// that will free memory is in progress or the rest of the active set is
  /// waiting in its slot on the outside world.
  val invProtectedProgress: bool = {
    val prot = protectedOf(s)
    (prot != 0 and s.phase.get(prot) == ParkedMem) implies and {
      activeCount(s) > 1,
      JOBS.exists(k => k != prot and inActiveSet(s, k)
        and (isStopping(s.phase.get(k)) or s.phase.get(k) == WaitSlot)),
    }
  }

  /// Ready jobs are re-admitted oldest first.
  val invReadyFifo: bool = not(readyOutOfOrder)

  /// Ready jobs go ahead of fresh requests, under the quota.
  val invReadyQuota: bool = and {
    s.readyStreak >= 0,
    s.readyStreak <= READY_BURST,
    not(freshPassedReady),
    not(readyPassedQuota),
  }

  /// No deadlock: with nothing active, something queued or ready can be
  /// admitted; a ready job that could take a slot can, or a fresh request
  /// is due its turn.
  val invNoDeadlock: bool = and {
    (activeCount(s) == 0 and JOBS.exists(j => s.phase.get(j) == Queued or s.phase.get(j) == Ready))
      implies JOBS.exists(j => canReadmit(s, j) or canAdmitFresh(s, j)),
    readyReadmittable(s) implies JOBS.exists(j => canReadmit(s, j) or canAdmitFresh(s, j)),
  }

  /// Each phase's holdings agree with where the job is.
  val invPlacesAgree: bool = JOBS.forall(j => {
    val p = s.phase.get(j)
    and {
      (p == Idle or p == Queued or isDone(p)) implies
        (not(s.holdsSlot.get(j)) and s.charged.get(j) == 0 and s.need.get(j) == 0),
      (isCompeting(p) or p == WaitSlot) implies s.holdsSlot.get(j),
      (p == Waiting or p == Ready) implies not(s.holdsSlot.get(j)),
      (s.need.get(j) > 0) iff (p == ParkedMem),
      isWaiter(p) implies (s.marked.get(j) and s.ask.get(j) == s.charged.get(j)),
    }
  })

  val allInvariants: bool = and {
    invBudget,
    invWaitingCap,
    invSlots,
    invWaitingCount,
    invMarkedNeverRequeued,
    invNoWaiterStoppedForMemory,
    invEvictionPrefersRerunnable,
    invProtectedProgress,
    invReadyFifo,
    invReadyQuota,
    invNoDeadlock,
    invPlacesAgree,
  }

  // =========================================================================
  // 6. Witness Tests (the W5 budget traces among them)
  // =========================================================================

  /// W5 trace 1, at the minimum budget (64 MiB = 8 units): waiters fill the
  /// waiting cap (4 units), a further waiter waits in its slot, and a fresh
  /// 16 MiB job is still admitted. Nothing deadlocks; no waiter is stopped.
  run smallWaitersAtMinimumBudgetTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(submit(3, FIRST_ASK, UNLIMITED, false))
      .then(submit(4, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(gate(1, 1))
      .then(markRun(1))
      .then(enterWait(1, 2))
      .then(admitFresh(3))
      .then(gate(2, 1))
      .then(markRun(2))
      .then(enterWait(2, 2))
      .then(admitFresh(4))
      .then(markRun(3))
      .then(enterWait(3, 1))
      .expect(and {
        s.budget == MIN_BUDGET,
        s.phase.get(1) == Waiting,
        s.phase.get(2) == Waiting,
        s.phase.get(3) == WaitSlot,
        s.phase.get(4) == Active,
        waitPool(s) == waitCap(MIN_BUDGET),
        total(s) <= s.budget,
        allInvariants,
      })

  /// W5 trace 2: a large CPU job (72 MiB, over the budget beside the
  /// waiters) arrives when only waiters exist. It runs alone; a woken
  /// waiter is not re-admitted while the overrun lasts, and is re-admitted
  /// once the large job finishes.
  run largeCpuJobBesideWaitersTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(gate(1, 1))
      .then(gate(2, 1))
      .then(markRun(1))
      .then(enterWait(1, 2))
      .then(markRun(2))
      .then(enterWait(2, 2))
      .then(submit(3, 9, UNLIMITED, false))
      .then(admitFresh(3))
      .expect(and { s.phase.get(3) == Active, total(s) > s.budget, allInvariants })
      .then(woken(1))
      .expect(and { s.phase.get(1) == Ready, not(readyReadmittable(s)), allInvariants })
      .then(finish(3))
      .then(readmitReady(1))
      .expect(and {
        s.phase.get(1) == Active,
        s.phase.get(2) == Waiting,
        s.phase.get(3) == Done(OutOk),
        allInvariants,
      })

  /// A ready job re-admits on what it has charged, not on a fresh first ask.
  run readmitOnChargedNotFirstAskTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(markRun(1))
      .then(enterWait(1, 1))
      .then(woken(1))
      .then(readmitReady(1))
      .expect(and {
        s.phase.get(1) == Active,
        s.ask.get(1) == 1,
        s.charged.get(1) == 1,
        holdOf(s, 1) < FIRST_ASK,
        allInvariants,
      })

  /// D7: the protected job's large request evicts a marked run, which ends
  /// `Interrupted` and is not requeued; the protected job then runs alone.
  run markedVictimInterruptedNotRequeuedTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(markRun(2))
      .then(gate(1, 6))
      .expect(and {
        s.phase.get(1) == ParkedMem,
        s.phase.get(2) == Stopping(StopEvict),
        allInvariants,
      })
      .then(reaped(2))
      .expect(and {
        s.phase.get(1) == Active,
        s.charged.get(1) == 7,
        s.phase.get(2) == Done(OutInterrupted),
        not(requeuedMarked),
        allInvariants,
      })

  /// An unmarked victim is requeued with its age and runs again.
  run unmarkedVictimRequeuedTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(gate(1, 6))
      .then(reaped(2))
      .expect(and {
        s.phase.get(2) == Queued,
        s.restarts.get(2) == 1,
        s.age.get(2) == 2,
        allInvariants,
      })

  /// A snapshot with three candidates beside the protected job 1: job 2 is
  /// marked and youngest, job 3 is unmarked, job 4 is a cancelled `Finish`.
  pure val victimSnapshot: Sched = {
    phase: Map(1 -> Active, 2 -> Active, 3 -> Active, 4 -> Active),
    age: Map(1 -> 1, 2 -> 4, 3 -> 3, 4 -> 2),
    ask: JOBS.mapBy(_ => FIRST_ASK),
    charged: JOBS.mapBy(_ => INPUT),
    need: JOBS.mapBy(_ => 0),
    marked: Map(1 -> false, 2 -> true, 3 -> false, 4 -> false),
    cancelled: Map(1 -> false, 2 -> false, 3 -> false, 4 -> true),
    finishPolicy: Map(1 -> false, 2 -> false, 3 -> false, 4 -> true),
    limit: JOBS.mapBy(_ => UNLIMITED),
    restarts: JOBS.mapBy(_ => 0),
    holdsSlot: JOBS.mapBy(_ => true),
    budget: MIN_BUDGET,
    nextAge: 5,
    shrunk: false,
    waitShrunk: false,
    readyStreak: 0,
    waiterStoppedForMemory: false,
    markedVictimOverRerunnable: false,
  }

  /// W6: victims are cancelled `Finish` jobs first, then runs that can be
  /// re-run, and marked runs last, although the marked run is youngest.
  /// (With two slots the simulation has one candidate at a time, so the
  /// order is checked on a wider snapshot.)
  run evictionPrefersRerunnableTest =
    init.expect(and {
      protectedOf(victimSnapshot) == 1,
      pickVictimOf(victimSnapshot, 1) == 4,
      pickVictimOf(markVictim(victimSnapshot, 1, 4), 1) == 3,
      pickVictimOf(markVictim(markVictim(victimSnapshot, 1, 4), 1, 3), 1) == 2,
      not(markVictim(markVictim(markVictim(victimSnapshot, 1, 4), 1, 3), 1, 2).markedVictimOverRerunnable),
      markVictim(victimSnapshot, 1, 2).markedVictimOverRerunnable,
    })

  /// W5 trace 3: a shrink from 96 MiB to 64 MiB leaves the waiting pool over
  /// its new cap. No waiter is stopped; new waits stay in their slots until
  /// the pool drains.
  run budgetShrinkNeverStopsWaiterTest =
    init
      .then(setBudget(12))
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(submit(3, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(gate(1, 2))
      .then(markRun(1))
      .then(enterWait(1, 3))
      .then(admitFresh(3))
      .then(gate(2, 2))
      .then(markRun(2))
      .then(enterWait(2, 3))
      .then(gate(3, 2))
      .then(setBudget(8))
      .expect(and {
        s.phase.get(1) == Waiting,
        s.phase.get(2) == Waiting,
        s.phase.get(3) == Active,
        s.waitShrunk,
        not(s.waiterStoppedForMemory),
        allInvariants,
      })
      .then(markRun(3))
      .then(enterWait(3, 1))
      .expect(and { s.phase.get(3) == WaitSlot, allInvariants })

  /// Ready jobs go ahead of a fresh request, oldest first, for
  /// `READY_BURST` re-admissions; then the fresh request gets its turn.
  run readyBeforeFreshUnderQuotaTest =
    init
      .then(submit(1, FIRST_ASK, UNLIMITED, false))
      .then(submit(2, FIRST_ASK, UNLIMITED, false))
      .then(admitFresh(1))
      .then(admitFresh(2))
      .then(markRun(1))
      .then(enterWait(1, 1))
      .then(markRun(2))
      .then(enterWait(2, 1))
      .then(submit(3, FIRST_ASK, UNLIMITED, false))
      .then(woken(2))
      .then(woken(1))
      .expect(and {
        not(canAdmitFresh(s, 3)),
        canReadmit(s, 1),
        not(canReadmit(s, 2)),
      })
      .then(readmitReady(1))
      .then(readmitReady(2))
      .then(enterWait(1, 1))
      .then(woken(1))
      .expect(and {
        s.readyStreak == READY_BURST,
        canAdmitFresh(s, 3),
        not(canReadmit(s, 1)),
        allInvariants,
      })
      .then(admitFresh(3))
      .expect(and { s.readyStreak == 0, s.phase.get(1) == Ready, allInvariants })
}

// Capture-replay rules for Windows `WorkerCoordinator` (`host/src/effects/worker_coordinator.rs`):
// - `request [effect_id, declared_bytes]`
// - `requestRefused [effect_id, declared_bytes]`
// - `gate [effect_id, requested_want, code]` (`code`: 0=Granted, 1=Park, 2=OutOfMemory, 3=Stop)
// - `finish [effect_id, reserved, outcome]` (`outcome`: 0..6 `WorkerOutcome`)
module worker_scheduler_rules {
  type LiveJob = { declared: int, reserved: int, parked: bool, evicted: bool }
  var live: int -> LiveJob
  var done: Set[int]
  var refused: int

  action restore(data) = all {
    data == List(),
    live' = Map(),
    done' = Set(),
    refused' = 0,
  }
  def matches(data) = data == List()

  action unchanged = all { live' = live, done' = done, refused' = refused }

  action capture_request(args) = {
    val id = args[0]
    val declared = args[1]
    all {
      args.length() == 2,
      id > 0 and declared >= 0,
      not(id.in(live.keys())) and not(id.in(done)),
      live' = live.put(id, { declared: declared, reserved: declared, parked: false, evicted: false }),
      done' = done,
      refused' = refused,
    }
  }

  action capture_requestRefused(args) = {
    val id = args[0]
    val declared = args[1]
    all {
      args.length() == 2,
      id > 0 and declared >= 0,
      not(id.in(live.keys())) and not(id.in(done)),
      live.keys().size() > 0,
      unchanged,
    }
  }

  action capture_gate(args) = {
    val id = args[0]
    val want = args[1]
    val code = args[2]
    all {
      args.length() == 3,
      id > 0 and want >= 0 and code >= 0 and code <= 3,
      id.in(live.keys()),
      val cur = live.get(id)
      val nextReserved = if (code == 0 and want > cur.reserved) want else cur.reserved
      live' = live.set(id, { ...cur, reserved: nextReserved, parked: code == 1 }),
      done' = done,
      refused' = refused,
    }
  }

  action capture_finish(args) = {
    val id = args[0]
    val reserved = args[1]
    val outcome = args[2]
    all {
      args.length() == 3,
      id > 0 and reserved >= 0 and outcome >= 0 and outcome <= 6,
      id.in(live.keys()),
      if (outcome == 4) all {
        live' = live.setBy(id, cur => { ...cur, reserved: reserved, evicted: true, parked: false }),
        done' = done,
        refused' = refused,
      } else all {
        live' = live.keys().exclude(Set(id)).mapBy(k => live.get(k)),
        done' = done.union(Set(id)),
        refused' = refused,
      },
    }
  }

  action checkpoint = all {
    live.keys().intersect(done) == Set(),
    unchanged,
  }
}
