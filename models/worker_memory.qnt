// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Roc worker memory budget: the
 * scheduler that decides when a queued Roc worker job (effect kind 8) may
 * start, in:
 * - `host/src/effects/budget.rs` (`Scheduler`, `Waiting`, `Running`)
 * - `host/src/effects.rs` (`Effects::start_queued`, `Effects::cancel`,
 *   `WorkerGuard::drop`)
 * - `host/src/effects/heap.rs` (each job's live Roc heap, `Account`)
 *
 * A Roc call cannot be interrupted, so the host bounds memory only by when
 * jobs start. A job asks for a reservation (its declared or learned peak);
 * a running job's reservation is `max(grant, live)`, where `grant` is what
 * it was admitted with and `live` its measured heap, so a job that overruns
 * holds more. A queued job starts when a CPU slot is free and its ask fits
 * beside the running jobs' reservations, or when no worker runs at all (so
 * a job larger than the whole budget runs alone). Smaller jobs may pass a
 * blocked larger one, but a job passed `AGING_BYPASSES` times, or waiting
 * past the aging time, becomes a barrier: no job behind it starts until it
 * does. A cancelled running job gives back its CPU slot at once but keeps
 * its reservation until its call returns. The queue is bounded; a request
 * past it is answered Busy.
 *
 * Scope & Fidelity Notes:
 * - Sizes are abstract units (MiB in the host). `JOBS = {1..5}` are reused:
 *   a job that ended may be requested again as a new job.
 * - Other effect kinds appear only as `otherSlots`, the admission slots
 *   they hold; they share `SLOTS` with worker jobs.
 * - Time is abstract: `tick` ages the oldest queued job not yet aged, as
 *   the host's wall-clock threshold does.
 * - `lastAction` labels each step so `quint run --out-itf` traces replay
 *   against the Rust scheduler (`budget::tests::model_traces_replay`).
 */
module worker_memory {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Job identities (`u32` effect ids).
  pure val JOBS: Set[int] = Set(1, 2, 3, 4, 5)

  /// Declared peaks a request may ask for; 5 is larger than any budget.
  pure val SIZES: Set[int] = Set(1, 2, 3, 5)

  /// Budgets the host may set: start/refresh, and shrunk on low memory.
  pure val BUDGETS: Set[int] = Set(2, 3, 4)

  /// The budget at start (`Budget::initial`).
  pure val INITIAL_BUDGET: int = 4

  /// The most heap a model job reaches (overruns included).
  pure val LIVE_MAX: int = 6

  /// Admission slots shared with other effects (`worker_limit`).
  pure val SLOTS: int = 2

  /// Live worker jobs, cancelled ones included (`WORKER_LIVE_FACTOR`).
  pure val LIVE_CAP: int = 3

  /// Queued worker jobs before a request is answered Busy (`QUEUE_BOUND`).
  pure val QUEUE_BOUND: int = 3

  /// Times a job may be passed before it bars later jobs (`MAX_BYPASSES`).
  pure val AGING_BYPASSES: int = 2

  /// Admission slots other effect kinds may hold at once in the model.
  pure val OTHER_MAX: int = 1

  type Phase =
    | Idle
    | Queued
    | Running
    | Ended

  type Action =
    | Init
    | Request({ job: int, size: int })
    | Busy(int)
    | Admit(int)
    | Grow(int)
    | Shrink(int)
    | Finish(int)
    | CancelQueued(int)
    | CancelRunning(int)
    | SetBudget(int)
    | Tick(int)
    | OtherAcquire
    | OtherRelease

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// Each job's lifecycle.
  var phase: int -> Phase

  /// `Waiting.ask`: the reservation a request asks for.
  var declared: int -> int

  /// `Running.grant`: the reservation a job was admitted with.
  var grant: int -> int

  /// `heap::live(ledger)`: a running job's live Roc heap.
  var live: int -> int

  /// `Scheduler.queue`: worker jobs waiting, in arrival order.
  var queue: List[int]

  /// `Scheduler.running`: worker jobs whose call has not returned,
  /// cancelled or not. A job leaves exactly when its call returns.
  var running: Set[int]

  /// `Running.cancelled`: running jobs whose request was cancelled.
  var cancelledRunning: Set[int]

  /// `Effects.admitted` counted for worker jobs: running, not cancelled.
  var admittedWorkers: int

  /// `Scheduler::live_workers()`: `running.len()` kept as a counter.
  var workersLive: int

  /// Admission slots held by other effect kinds.
  var otherSlots: int

  /// `Scheduler.budget`.
  var budget: int

  /// `Waiting.bypassed`: later jobs admitted while this one waited.
  var bypassed: int -> int

  /// `Waiting.aged`: this job bars the jobs behind it.
  var aged: Set[int]

  // --- Ghost observers -------------------------------------------------------

  /// The budget at the most recent admission.
  var lastAdmitBudget: int

  /// Whether the most recent admission was of a job alone (no worker live).
  var aloneAdmit: bool

  /// Reservation growth from overruns since the most recent admission.
  var overrunSinceAdmit: int

  /// Requests answered Busy.
  var busyCount: int

  /// The step just taken, for trace replay.
  var lastAction: Action

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def max2(a: int, b: int): int = if (a > b) a else b

  /// A running job's reservation (`Running::reservation`).
  def reservation(j: int): int = max2(grant.get(j), live.get(j))

  /// `Scheduler::reserved`: the reservations of every running job,
  /// cancelled ones included.
  def reserved: int = running.fold(0, (acc, j) => acc + reservation(j))

  /// Whether queued job `j` fits now (`Scheduler::fits`): beside the
  /// running jobs' reservations, or alone when no worker is live.
  def fits(j: int): bool =
    running.size() == 0 or reserved + declared.get(j) <= budget

  /// A CPU slot and a worker thread are free (`Effects::start_queued`).
  def cpuFree: bool =
    admittedWorkers + otherSlots < SLOTS and workersLive < LIVE_CAP

  /// `Scheduler::pick`: the index of the first queued job that fits,
  /// scanning in arrival order and stopping at an aged job that does not
  /// fit (a barrier). -1 when none may start.
  def pickIndex: int =
    queue.foldl((-1, false, 0), (acc, j) =>
      if (acc._1 >= 0 or acc._2) (acc._1, acc._2, acc._3 + 1)
      else if (fits(j)) (acc._3, false, acc._3 + 1)
      else if (j.in(aged)) (-1, true, acc._3 + 1)
      else (-1, false, acc._3 + 1)
    )._1

  /// Remove the element at index `i` of `l`.
  pure def removeAt(l: List[int], i: int): List[int] =
    l.foldl((List(), 0), (acc, x) =>
      (if (acc._2 == i) acc._1 else acc._1.append(x), acc._2 + 1)
    )._1

  /// The oldest queued job not yet aged, or -1.
  def oldestUnaged: int =
    queue.foldl(-1, (acc, j) =>
      if (acc >= 0 or j.in(aged)) acc else j
    )

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    phase' = JOBS.mapBy(_ => Idle),
    declared' = JOBS.mapBy(_ => 0),
    grant' = JOBS.mapBy(_ => 0),
    live' = JOBS.mapBy(_ => 0),
    queue' = List(),
    running' = Set(),
    cancelledRunning' = Set(),
    admittedWorkers' = 0,
    workersLive' = 0,
    otherSlots' = 0,
    budget' = INITIAL_BUDGET,
    bypassed' = JOBS.mapBy(_ => 0),
    aged' = Set(),
    lastAdmitBudget' = INITIAL_BUDGET,
    aloneAdmit' = false,
    overrunSinceAdmit' = 0,
    busyCount' = 0,
    lastAction' = Init,
  }

  action unchangedGhosts: bool = all {
    lastAdmitBudget' = lastAdmitBudget,
    aloneAdmit' = aloneAdmit,
    overrunSinceAdmit' = overrunSinceAdmit,
  }

  /// `Effects::spawn_worker` -> `Scheduler::request`: queue job `j` asking
  /// for `ask`, or answer Busy when the queue is full.
  action request(j: int, ask: int): bool = all {
    phase.get(j) == Idle or phase.get(j) == Ended,
    if (queue.length() >= QUEUE_BOUND) all {
      phase' = phase.put(j, Ended),
      queue' = queue,
      declared' = declared,
      bypassed' = bypassed,
      aged' = aged.exclude(Set(j)),
      busyCount' = busyCount + 1,
      lastAction' = Busy(j),
    } else all {
      phase' = phase.put(j, Queued),
      queue' = queue.append(j),
      declared' = declared.put(j, ask),
      bypassed' = bypassed.put(j, 0),
      aged' = aged.exclude(Set(j)),
      busyCount' = busyCount,
      lastAction' = Request({ job: j, size: ask }),
    },
    grant' = grant,
    live' = live,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    unchangedGhosts,
  }

  /// `Effects::start_queued` -> `Scheduler::pick`: start the job the scan
  /// picks. Every job ahead of it was passed once more; one passed
  /// `AGING_BYPASSES` times becomes a barrier.
  action admit: bool = all {
    cpuFree,
    val i = pickIndex
    all {
      i >= 0,
      val j = queue[i]
      val ahead = queue.slice(0, i)
      val passed = ahead.foldl(bypassed, (m, k) => m.put(k, m.get(k) + 1))
      all {
        phase' = phase.put(j, Running),
        queue' = removeAt(queue, i),
        grant' = grant.put(j, declared.get(j)),
        live' = live.put(j, 0),
        running' = running.union(Set(j)),
        admittedWorkers' = admittedWorkers + 1,
        workersLive' = workersLive + 1,
        bypassed' = passed,
        aged' = aged.union(ahead.foldl(Set(), (acc, k) =>
          if (passed.get(k) >= AGING_BYPASSES) acc.union(Set(k)) else acc
        )).exclude(Set(j)),
        lastAdmitBudget' = budget,
        aloneAdmit' = running.size() == 0,
        overrunSinceAdmit' = 0,
        lastAction' = Admit(j),
      },
    },
    declared' = declared,
    cancelledRunning' = cancelledRunning,
    otherSlots' = otherSlots,
    budget' = budget,
    busyCount' = busyCount,
  }

  /// A running job's Roc heap grows by one unit, possibly past its grant.
  action grow(j: int): bool = all {
    j.in(running),
    live.get(j) < LIVE_MAX,
    val before = reservation(j)
    val after = max2(grant.get(j), live.get(j) + 1)
    all {
      live' = live.put(j, live.get(j) + 1),
      overrunSinceAdmit' = overrunSinceAdmit + (after - before),
    },
    lastAction' = Grow(j),
    phase' = phase,
    declared' = declared,
    grant' = grant,
    queue' = queue,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    aged' = aged,
    lastAdmitBudget' = lastAdmitBudget,
    aloneAdmit' = aloneAdmit,
    busyCount' = busyCount,
  }

  /// A running job frees one unit of its heap.
  action shrink(j: int): bool = all {
    j.in(running),
    live.get(j) > 0,
    live' = live.put(j, live.get(j) - 1),
    lastAction' = Shrink(j),
    phase' = phase,
    declared' = declared,
    grant' = grant,
    queue' = queue,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    aged' = aged,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// `WorkerGuard::drop` -> `Scheduler::finish`: a job's call returns. Its
  /// reservation goes now, cancelled or not; its slot only if it held one.
  action finish(j: int): bool = all {
    j.in(running),
    phase' = phase.put(j, Ended),
    running' = running.exclude(Set(j)),
    cancelledRunning' = cancelledRunning.exclude(Set(j)),
    admittedWorkers' = if (j.in(cancelledRunning)) admittedWorkers else admittedWorkers - 1,
    workersLive' = workersLive - 1,
    live' = live.put(j, 0),
    lastAction' = Finish(j),
    declared' = declared,
    grant' = grant,
    queue' = queue,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    aged' = aged,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// `Effects::cancel` of a queued job: it leaves the queue.
  action cancelQueued(j: int): bool = all {
    phase.get(j) == Queued,
    phase' = phase.put(j, Ended),
    queue' = queue.select(k => k != j),
    aged' = aged.exclude(Set(j)),
    lastAction' = CancelQueued(j),
    declared' = declared,
    grant' = grant,
    live' = live,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// `Effects::cancel` of a running job: its slot frees now, but its call
  /// cannot be interrupted, so it stays live and keeps its reservation.
  action cancelRunning(j: int): bool = all {
    j.in(running),
    not(j.in(cancelledRunning)),
    cancelledRunning' = cancelledRunning.union(Set(j)),
    admittedWorkers' = admittedWorkers - 1,
    lastAction' = CancelRunning(j),
    phase' = phase,
    declared' = declared,
    grant' = grant,
    live' = live,
    queue' = queue,
    running' = running,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    aged' = aged,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// `Scheduler::set_budget`: a periodic refresh, an app override, or a
  /// low-memory notification shrinking it. Running jobs are never stopped.
  action setBudget(b: int): bool = all {
    b != budget,
    budget' = b,
    lastAction' = SetBudget(b),
    phase' = phase,
    declared' = declared,
    grant' = grant,
    live' = live,
    queue' = queue,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    bypassed' = bypassed,
    aged' = aged,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// Time passes: the oldest queued job not yet aged waits past the aging
  /// threshold (`Scheduler::age`).
  action tick: bool = all {
    val j = oldestUnaged
    all {
      j >= 0,
      aged' = aged.union(Set(j)),
      lastAction' = Tick(j),
    },
    phase' = phase,
    declared' = declared,
    grant' = grant,
    live' = live,
    queue' = queue,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    otherSlots' = otherSlots,
    budget' = budget,
    bypassed' = bypassed,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  /// Another effect kind takes or gives back an admission slot.
  action otherSlot(acquire: bool): bool = all {
    if (acquire) all {
      otherSlots < OTHER_MAX,
      admittedWorkers + otherSlots < SLOTS,
      otherSlots' = otherSlots + 1,
      lastAction' = OtherAcquire,
    } else all {
      otherSlots > 0,
      otherSlots' = otherSlots - 1,
      lastAction' = OtherRelease,
    },
    phase' = phase,
    declared' = declared,
    grant' = grant,
    live' = live,
    queue' = queue,
    running' = running,
    cancelledRunning' = cancelledRunning,
    admittedWorkers' = admittedWorkers,
    workersLive' = workersLive,
    budget' = budget,
    bypassed' = bypassed,
    aged' = aged,
    unchangedGhosts,
    busyCount' = busyCount,
  }

  action step: bool = any {
    { nondet j = JOBS.oneOf(); nondet ask = SIZES.oneOf(); request(j, ask) },
    admit,
    { nondet j = JOBS.oneOf(); grow(j) },
    { nondet j = JOBS.oneOf(); shrink(j) },
    { nondet j = JOBS.oneOf(); finish(j) },
    { nondet j = JOBS.oneOf(); cancelQueued(j) },
    { nondet j = JOBS.oneOf(); cancelRunning(j) },
    { nondet b = BUDGETS.oneOf(); setBudget(b) },
    tick,
    { nondet acquire = Set(false, true).oneOf(); otherSlot(acquire) },
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Counters match what they count and never underflow; the queue bound,
  /// the slot limit and the live-worker cap hold.
  val invCountersExact: bool = and {
    admittedWorkers >= 0,
    workersLive >= 0,
    otherSlots >= 0,
    admittedWorkers == running.exclude(cancelledRunning).size(),
    workersLive == running.size(),
    cancelledRunning.subseteq(running),
    admittedWorkers + otherSlots <= SLOTS,
    workersLive <= LIVE_CAP,
    queue.length() <= QUEUE_BOUND,
    JOBS.forall(j => live.get(j) >= 0),
  }

  /// Every job is in exactly the place its phase says: queued jobs once in
  /// the queue, running jobs (cancelled or not) in `running` until their
  /// call returns, so a cancelled job releases its reservation exactly
  /// when it returns and never before.
  val invPlacesAgree: bool = and {
    JOBS.forall(j => (phase.get(j) == Queued) == queue.indices().exists(i => queue[i] == j)),
    JOBS.forall(j => (phase.get(j) == Running) == j.in(running)),
    queue.indices().forall(i => queue.indices().forall(k => i == k or queue[i] != queue[k])),
    aged.forall(j => phase.get(j) == Queued),
  }

  /// The budget, stated exactly. Reservations never exceed the budget at
  /// the most recent admission except by overrun growth since then, unless
  /// that admission started a job alone (no worker live), which then runs
  /// alone. The budget itself may have shrunk since (low memory); running
  /// jobs are never stopped for it, only later admissions wait.
  val invBudgetRespected: bool = and {
    aloneAdmit implies running.size() <= 1,
    not(aloneAdmit) implies reserved <= lastAdmitBudget + overrunSinceAdmit,
    running.forall(j => grant.get(j) <= reservation(j)),
  }

  /// No deadlock: with no worker live and a slot free, some queued job can
  /// start, a job larger than the whole budget included.
  val invNoDeadlock: bool =
    (queue.length() > 0 and running.size() == 0 and otherSlots < SLOTS)
      implies pickIndex >= 0

  /// Bounded overtaking, the safety half of no starvation: a waiting job
  /// is passed at most `AGING_BYPASSES` times, after which nothing behind
  /// it starts before it does. With `invNoDeadlock` (an empty pool always
  /// starts the head) and running jobs eventually returning, every queued
  /// job eventually starts.
  val invBoundedBypass: bool =
    queue.indices().forall(i => bypassed.get(queue[i]) <= AGING_BYPASSES)

  val allInvariants: bool = and {
    invCountersExact,
    invPlacesAgree,
    invBudgetRespected,
    invNoDeadlock,
    invBoundedBypass,
  }

  // --- Reachability witnesses (`quint run --witnesses=...`) ----------------

  /// A job that fits waits behind an aged barrier.
  val witnessBarrierHolds: bool =
    cpuFree and pickIndex == -1 and queue.indices().exists(i => fits(queue[i]))

  /// A job larger than the budget runs alone.
  val witnessOversizedAlone: bool = aloneAdmit and running.size() == 1 and reserved > budget

  /// A cancelled job's reservation keeps a queued job waiting.
  val witnessCancelledHolds: bool =
    cancelledRunning.size() > 0 and cpuFree and queue.length() > 0 and pickIndex == -1

  /// Overruns or a shrunk budget leave reservations over the budget.
  val witnessOverBudget: bool = running.size() >= 2 and reserved > budget

  /// A request was answered Busy.
  val witnessBusy: bool = busyCount > 0

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// A job larger than the whole budget waits for the pool to empty, then
  /// runs alone; nothing starts beside it.
  run oversizedJobRunsAloneTest =
    init
      .then(request(1, 2))
      .then(admit)
      .then(request(2, 5))
      .then(request(3, 1))
      .expect(pickIndex == 1 and allInvariants)
      .then(admit)
      .expect(phase.get(3) == Running and queue == [2] and allInvariants)
      .then(finish(1))
      .then(finish(3))
      .expect(pickIndex == 0)
      .then(admit)
      .expect(running == Set(2) and aloneAdmit and allInvariants)
      .then(request(4, 1))
      .expect(pickIndex == -1 and allInvariants)

  /// Smaller jobs pass a blocked larger one until it has been passed
  /// `AGING_BYPASSES` times; then it bars them until it fits.
  run agingStopsSmallerJobsTest =
    init
      .then(request(1, 3))
      .then(admit)
      .then(request(2, 3))
      .then(request(3, 1))
      .then(admit)
      .expect(bypassed.get(2) == 1 and not(2.in(aged)) and allInvariants)
      .then(finish(3))
      .then(request(4, 1))
      .then(admit)
      .expect(bypassed.get(2) == 2 and 2.in(aged) and allInvariants)
      .then(finish(4))
      .then(request(5, 1))
      .expect(pickIndex == -1 and fits(5) and allInvariants)
      .then(finish(1))
      .then(admit)
      .expect(phase.get(2) == Running and queue == [5] and allInvariants)

  /// Time ages a waiting job without any bypass.
  run timeAgesTheOldestJobTest =
    init
      .then(request(1, 3))
      .then(admit)
      .then(request(2, 3))
      .then(request(3, 1))
      .then(tick)
      .expect(aged == Set(2) and pickIndex == -1 and allInvariants)

  /// A cancelled running job frees its slot but keeps its reservation
  /// until its call returns.
  run cancelKeepsReservationUntilReturnTest =
    init
      .then(request(1, 3))
      .then(admit)
      .then(cancelRunning(1))
      .expect(admittedWorkers == 0 and reserved == 3 and allInvariants)
      .then(request(2, 2))
      .expect(pickIndex == -1 and cpuFree)
      .then(finish(1))
      .expect(reserved == 0 and pickIndex == 0 and allInvariants)
      .then(admit)
      .expect(phase.get(2) == Running and allInvariants)

  /// Low memory shrinks the budget: running jobs go on, later ones wait.
  run lowMemoryShrinkDefersAdmissionTest =
    init
      .then(request(1, 2))
      .then(admit)
      .then(setBudget(2))
      .then(request(2, 1))
      .expect(pickIndex == -1 and reserved == 2 and allInvariants)
      .then(setBudget(4))
      .expect(pickIndex == 0)

  /// An overrunning job holds its measured heap, not its declaration.
  run overrunGrowsTheReservationTest =
    init
      .then(request(1, 1))
      .then(admit)
      .then(grow(1))
      .then(grow(1))
      .then(grow(1))
      .expect(reserved == 3 and overrunSinceAdmit == 2 and allInvariants)
      .then(request(2, 2))
      .expect(pickIndex == -1 and allInvariants)

  /// A request past the queue bound is answered Busy and never runs.
  run fullQueueAnswersBusyTest =
    init
      .then(request(1, 5))
      .then(admit)
      .then(request(2, 1))
      .then(request(3, 1))
      .then(request(4, 1))
      .then(request(5, 1))
      .expect(busyCount == 1 and phase.get(5) == Ended and queue == [2, 3, 4] and allInvariants)
}
