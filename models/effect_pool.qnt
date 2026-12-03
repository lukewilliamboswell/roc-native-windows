// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host effect worker pool,
 * `Stop` handle abort protocol, effect flight/timer lifecycle, and raster
 * bridge job queue in:
 * - `host/src/effects.rs` (`Effects`, `Stop`, `Flight`, `Queued`, `Timer`)
 * - `host/src/effects/workers.rs` (`Order`, `finish_on_cancel`)
 * - `host/src/effects/http.rs` (`Guarded`, streaming progress, abort handle)
 * - `host/src/raster_bridge.rs` (`Bridge`, `Worker`, `Mailbox`)
 *
 * - `host/src/effects/pool.rs` (`Pool`: reused threads; `activeThreads`
 *   counts jobs on them, not OS threads, and an idle pool thread holds no
 *   slot)
 *
 * Scope & Fidelity Notes:
 * - Bounded small domains (`WORKER_LIMIT = 2`, `MAX_THREADS = 3`,
 *   `WORKER_LIVE_CAP = 2`,
 *   `MAX_QUEUED = 2`, `ASK_IDS = {1..6}`, `RASTER_KEYS = {1, 2, 3}`,
 *   `RASTER_MAX_JOBS = 2`, `RASTER_MAX_BYTES = 5`) keep simulation and
 *   bounded model checking fast while exercising every saturation, refusal,
 *   cancellation race, handle-abort, and supersede/backlog code path.
 */
module effect_pool {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Mirrors `WORKER_LIMIT: usize = 32` (`host/src/effects.rs:43`).
  pure val WORKER_LIMIT: int = 2

  /// Mirrors `MAX_THREADS: usize = 128` (`host/src/effects.rs:47`).
  pure val MAX_THREADS: int = 3

  /// Mirrors `min(limit * WORKER_LIVE_FACTOR, MAX_THREADS)` in
  /// `Effects::start_queued`: live Roc worker jobs (effect kind 8), admitted
  /// or cancelled but still inside their uninterruptible Roc call. Scaled
  /// down below `MAX_THREADS` as production's 30 is below 128.
  pure val WORKER_LIVE_CAP: int = 2

  /// Mirrors `MAX_QUEUED: usize = 1024` (`host/src/effects.rs:48`).
  pure val MAX_QUEUED: int = 2

  /// Bounded set of service ask identifiers (`u32` ask ids).
  pure val ASK_IDS: Set[int] = Set(1, 2, 3, 4, 5, 6)

  /// Bounded set of mounted raster binding keys (`wire::Key`).
  pure val RASTER_KEYS: Set[int] = Set(1, 2, 3)

  /// Abstract queued raster byte sizes (`Source::queued_bytes`).
  pure val RASTER_SIZES: Set[int] = Set(1, 2, 4)

  /// Mirrors `PRESSURE_JOBS: usize = 64` (`host/src/raster_bridge.rs:41`).
  pure val RASTER_MAX_JOBS: int = 2

  /// Mirrors `PRESSURE_BYTES: usize = 64 MiB` (`host/src/raster_bridge.rs:42`).
  pure val RASTER_MAX_BYTES: int = 5

  /// Bounded capacity for `Bridge.deferred` attachments between syncs.
  pure val MAX_DEFERRED: int = 4

  /// Sentinel larger than any reachable raster revision (`u64::MAX`).
  pure val NO_OUTSTANDING_REV: int = 1000000

  /// Native handle lifecycle guarded by `Stop::guard` / `Stop::unguard` /
  /// `Stop::cancel` (`host/src/effects.rs:57-99`, `host/src/effects/http.rs:446-487`).
  type HandleState =
    | HandleNone
    | HandleGuarded
    | HandleClosed

  /// Per-ask cancellation & abort handle state (`struct Stop`).
  type StopState = {
    flag: bool,
    slotHeld: bool,
    handleState: HandleState,
    workerGuardedOnce: bool,
    workerUnguarded: bool,
    closeCount: int,
    useAfterClose: bool,
  }

  /// Execution lifecycle of an async effect worker (`Effects.queued` + OS thread).
  type WorkerPhase =
    | WorkerIdle
    | WorkerQueued
    | WorkerRunning
    | WorkerFinished

  /// Live flight metadata (`struct Flight`, `host/src/effects.rs:484-489`).
  type FlightState = {
    finishOnCancel: bool,
    delivers: bool,
    hasDeadline: bool,
  }

  /// Completion channel item kind (`enum Outcome`, `host/src/effects.rs:444-476`).
  type OutcomeKind =
    | OutcomeProgress
    | OutcomeTerminal

  /// Entry queued in `Effects.completed` (`mpsc::Receiver<Completion>`).
  type CompletionEntry = {
    id: int,
    kind: OutcomeKind,
  }

  /// Raster job kind (`enum Job { Source(Key), Resize(Key) }`, `raster_bridge.rs:54-57`).
  type RasterJobKind =
    | JobSource
    | JobResize

  /// Unique key for a raster job in `Bridge.pending` and `Mailbox`.
  type RasterJobKey = {
    key: int,
    kind: RasterJobKind,
  }

  /// Entry in `Bridge.pending: BTreeMap<Job, (u64, usize)>`.
  type RasterPendingEntry = {
    rev: int,
    bytes: int,
  }

  /// Deferred raster attachment (`Bridge.deferred: Vec<Attachment>`).
  type RasterAttachment = {
    key: int,
    bytes: int,
    isReady: bool,
  }

  /// Active job running on the single raster worker (`Mailbox.running`).
  type RasterRunning =
    | NoRasterRunning
    | RunningRaster({ job: RasterJobKey, rev: int })

  /// Snapshot of raster bridge accounting & mailbox state for pure helpers.
  type RasterSnapshot = {
    revision: int,
    pending: RasterJobKey -> RasterPendingEntry,
    pendingJobs: int,
    pendingBytes: int,
    openBatch: int,
    queued: RasterJobKey -> int,
    completed: RasterJobKey -> int,
    sinceSet: bool,
    queuedCount: int,
    droppedCount: int,
    backlogCount: int,
  }

  // =========================================================================
  // 2. State Variables (grounded in `Effects`, `Stop`, `Bridge`, `Mailbox`)
  // =========================================================================

  // --- 2a. Effect Pool & Stop Protocol (`host/src/effects.rs`) -------------

  /// `Effects.running: Arc<AtomicUsize>` (live effect threads, cancelled or not).
  var activeThreads: int

  /// `Effects.admitted: Arc<AtomicUsize>` (jobs holding an admission slot).
  var admittedSlots: int

  /// `Effects.flights: HashMap<u32, Flight>` (active effect flights).
  var flights: int -> FlightState

  /// Asks that are Roc worker jobs (`Queued.kind == WORKER_KIND`).
  var workerAsks: Set[int]

  /// `Effects.workers_live: Arc<AtomicUsize>`: Roc worker jobs running,
  /// cancelled or not. Given back only when the job's thread returns.
  var workersLive: int

  /// `Effects.queued: VecDeque<Queued>` (ask ids waiting for admission/thread).
  var queuedEffects: List[int]

  /// `Effects.completed: mpsc::Receiver<Completion>` (buffered worker outcomes).
  var completed: List[CompletionEntry]

  /// `Effects.timers: HashMap<u32, Timer>` (`id -> recurring`).
  var timers: int -> bool

  /// Per-ask `Stop` state (flag, admission slot bit, guarded abort handle).
  var stops: int -> StopState

  /// Per-ask worker thread phase.
  var workerPhase: int -> WorkerPhase

  /// Ask ids allocated so far (engine allocates fresh ids per ask).
  var usedAsks: Set[int]

  /// Ask ids cancelled via `Effects::cancel` (opcode 14).
  var cancelledAsks: Set[int]

  /// Ask ids that are recurring timers (permitted to deliver multiple ticks).
  var recurringTimerAsks: Set[int]

  // --- Ghost / Specification Observers for Effect Pool ---------------------

  /// Number of terminal answers delivered to Roc per ask id (`Effects.send`).
  var terminalDelivered: int -> int

  /// Number of progress notifications delivered to Roc per ask id.
  var progressDelivered: int -> int

  /// Number of requests immediately refused due to `MAX_QUEUED` saturation.
  var refusedCount: int

  /// Ghost flag: true if any answer or progress was delivered after `cancel(id)`.
  var staleDeliveryAfterCancel: bool

  // --- 2b. Raster Bridge & Worker Mailbox (`host/src/raster_bridge.rs`) ----

  /// Mounted image nodes in `wire::Tree` (`tree.contains(key)`).
  var rasterMounted: Set[int]

  /// `Bridge.bindings: BTreeSet<Key>`.
  var rasterBound: Set[int]

  /// `Bridge.deferred: Vec<Attachment>`.
  var rasterDeferred: List[RasterAttachment]

  /// `Bridge.revision: u64` (monotonically increasing job revision).
  var rasterRevision: int

  /// `Bridge.pending: BTreeMap<Job, (u64, usize)>`.
  var rasterPending: RasterJobKey -> RasterPendingEntry

  /// Tracked count of `Bridge.pending` entries.
  var rasterPendingJobs: int

  /// `Bridge.pending_bytes: usize`.
  var rasterPendingBytes: int

  /// `Bridge.open: Option<u64>` (`0` encodes `None`).
  var rasterOpenBatch: int

  /// `Bridge.batches: VecDeque<u64>`.
  var rasterBatches: List[int]

  /// `Mailbox.index` / `Mailbox.queued` (`job -> revision`).
  var rasterQueued: RasterJobKey -> int

  /// `Mailbox.running: Option<u64>` (together with the running job key).
  var rasterRunning: RasterRunning

  /// `Mailbox.completed: BTreeMap<Job, (u64, Result<Prepared>)>` (`job -> rev`).
  var rasterCompleted: RasterJobKey -> int

  /// `Mailbox.since: Option<Instant>` (whether an unpublished result waits).
  var rasterSinceSet: bool

  /// Telemetry counters mirroring `Op::RasterQueued`, `Op::RasterDropped`,
  /// `Op::RasterBacklog`, and published updates.
  var rasterQueuedCount: int
  var rasterDroppedCount: int
  var rasterBacklogCount: int
  var rasterPublishedCount: int

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  pure val defaultStop: StopState = {
    flag: false,
    slotHeld: false,
    handleState: HandleNone,
    workerGuardedOnce: false,
    workerUnguarded: false,
    closeCount: 0,
    useAfterClose: false,
  }

  /// Remove key `k` from a map `m`.
  pure def removeKey(m: a -> b, k: a): a -> b =
    m.keys().exclude(Set(k)).mapBy(x => m.get(x))

  /// Restrict a map `m` to keys satisfying predicate `pred`.
  pure def retainKeys(m: a -> b, pred: (a) => bool): a -> b =
    m.keys().filter(pred).mapBy(x => m.get(x))

  /// Apply `Stop::cancel()` to a `StopState`: sets `flag = true` and closes
  /// any currently guarded handle exactly once.
  pure def stopCancel(s: StopState): StopState =
    if (s.handleState == HandleGuarded) {
      {
        ...s,
        flag: true,
        handleState: HandleClosed,
        closeCount: s.closeCount + 1,
      }
    } else {
      { ...s, flag: true }
    }

  /// Apply `Stop::release()` to a `StopState`: clears `slotHeld`.
  pure def stopRelease(s: StopState): StopState =
    { ...s, slotHeld: false }

  /// Apply `Stop::guard()` + `Guarded::new()` to a `StopState`:
  /// - If `flag` is already true, `guard` returns false and the caller
  ///   immediately closes its unguarded handle once.
  /// - Otherwise, the handle transitions to `HandleGuarded`.
  pure def stopGuard(s: StopState): StopState =
    if (s.flag) {
      {
        ...s,
        handleState: HandleClosed,
        workerGuardedOnce: true,
        workerUnguarded: true,
        closeCount: s.closeCount + 1,
      }
    } else {
      {
        ...s,
        handleState: HandleGuarded,
        workerGuardedOnce: true,
      }
    }

  /// Apply `Guarded::drop()` -> `Stop::unguard()` to a `StopState`:
  /// - If still `HandleGuarded`, `unguard` returns true and the worker closes
  ///   the handle once.
  /// - If already `HandleClosed` (by `cancel`), `unguard` returns false and
  ///   the worker does not touch or close it again.
  pure def stopUnguard(s: StopState): StopState =
    if (s.handleState == HandleGuarded) {
      {
        ...s,
        handleState: HandleClosed,
        workerUnguarded: true,
        closeCount: s.closeCount + 1,
      }
    } else {
      {
        ...s,
        workerUnguarded: true,
      }
    }

  /// Exact sum of pending bytes across `Bridge.pending`.
  pure def sumPendingBytes(pending: RasterJobKey -> RasterPendingEntry): int =
    pending.keys().fold(0, (acc, j) => acc + pending.get(j).bytes)

  /// All valid `RasterJobKey` values for mounted/known keys.
  pure val ALL_RASTER_JOBS: Set[RasterJobKey] =
    RASTER_KEYS.fold(Set(), (acc, k) =>
      acc.union(Set({ key: k, kind: JobSource }, { key: k, kind: JobResize }))
    )

  /// Smallest revision waiting in `Mailbox.queued` (`NO_OUTSTANDING_REV` if empty).
  pure def minQueuedRev(q: RasterJobKey -> int): int =
    q.keys().fold(NO_OUTSTANDING_REV, (acc, j) =>
      if (q.get(j) < acc) q.get(j) else acc
    )

  /// Mirrors `Mailbox::outstanding()` (`host/src/raster_bridge.rs:409-412`).
  pure def mailboxOutstanding(q: RasterJobKey -> int, r: RasterRunning): int = {
    val qMin = minQueuedRev(q)
    match r {
      | NoRasterRunning => qMin
      | RunningRaster(info) => if (info.rev < qMin) info.rev else qMin
    }
  }

  /// Pop batch end revisions strictly less than `outstanding`, returning
  /// `(throughRev, remainingBatches)` (`0` means no batch finished).
  pure def popFinishedBatches(batches: List[int], outstanding: int): { through: int, rest: List[int] } =
    batches.foldl({ through: 0, rest: List() }, (acc, b) =>
      if (acc.rest.length() == 0 and b < outstanding) {
        { through: b, rest: List() }
      } else {
        { through: acc.through, rest: acc.rest.append(b) }
      }
    )

  /// Helper to increment a map counter for key `id`.
  pure def incCount(m: int -> int, id: int): int -> int =
    if (id.in(m.keys())) m.put(id, m.get(id) + 1) else m.put(id, 1)

  /// Count how many ask ids satisfy a predicate on `workerPhase`.
  pure def countRunningWorkers(phases: int -> WorkerPhase): int =
    phases.keys().filter(id => phases.get(id) == WorkerRunning).size()

  /// Whether `start_queued` may take queued ask `id` now: anything when the
  /// Roc worker bound has room; otherwise only another effect kind, or a
  /// cancelled tombstone, which it drops.
  def eligibleToStart(id: int): bool =
    workersLive < WORKER_LIVE_CAP or not(id.in(workerAsks)) or stops.get(id).flag

  /// Count how many ask ids currently hold an admission slot.
  pure def countHeldSlots(sMap: int -> StopState): int =
    sMap.keys().filter(id => sMap.get(id).slotHeld).size()

  /// Apply one `Bridge::queue` (or supersede) step to a raster state snapshot.
  pure def applyRasterQueue(
    st: RasterSnapshot,
    job: RasterJobKey,
    bytes: int
  ): RasterSnapshot = {
    val nextRev = st.revision + 1
    val wasPending = job.in(st.pending.keys())
    val pendingAfterDrop = if (wasPending) removeKey(st.pending, job) else st.pending
    val jobsAfterDrop = if (wasPending) st.pendingJobs - 1 else st.pendingJobs
    val bytesAfterDrop = if (wasPending) st.pendingBytes - st.pending.get(job).bytes else st.pendingBytes
    val nextDropped = if (wasPending) st.droppedCount + 1 else st.droppedCount
    val underPressure = jobsAfterDrop >= RASTER_MAX_JOBS or (bytesAfterDrop + bytes > RASTER_MAX_BYTES)
    val nextBacklog = if (underPressure) st.backlogCount + 1 else st.backlogCount
    val nextCompleted = removeKey(st.completed, job)
    val nextSince = if (nextCompleted.keys().size() == 0) false else st.sinceSet
    {
      revision: nextRev,
      pending: pendingAfterDrop.put(job, { rev: nextRev, bytes: bytes }),
      pendingJobs: jobsAfterDrop + 1,
      pendingBytes: bytesAfterDrop + bytes,
      openBatch: nextRev,
      queued: st.queued.put(job, nextRev),
      completed: nextCompleted,
      sinceSet: nextSince,
      queuedCount: st.queuedCount + 1,
      droppedCount: nextDropped,
      backlogCount: nextBacklog,
    }
  }

  /// Apply one `Bridge::cancel(key)` (`Source::Ready` attachment) to a raster state.
  pure def applyRasterCancel(
    st: RasterSnapshot,
    key: int
  ): RasterSnapshot = {
    val job = { key: key, kind: JobSource }
    val wasPending = job.in(st.pending.keys())
    val nextPending = if (wasPending) removeKey(st.pending, job) else st.pending
    val nextJobs = if (wasPending) st.pendingJobs - 1 else st.pendingJobs
    val nextBytes = if (wasPending) st.pendingBytes - st.pending.get(job).bytes else st.pendingBytes
    val nextCompleted = removeKey(st.completed, job)
    val nextSince = if (nextCompleted.keys().size() == 0) false else st.sinceSet
    {
      ...st,
      pending: nextPending,
      pendingJobs: nextJobs,
      pendingBytes: nextBytes,
      queued: removeKey(st.queued, job),
      completed: nextCompleted,
      sinceSet: nextSince,
    }
  }

  // =========================================================================
  // 4. Subsystem-Grouped Actions
  // =========================================================================

  /// Unchanged frame for raster bridge variables.
  action unchangedRaster: bool = all {
    rasterMounted' = rasterMounted,
    rasterBound' = rasterBound,
    rasterDeferred' = rasterDeferred,
    rasterRevision' = rasterRevision,
    rasterPending' = rasterPending,
    rasterPendingJobs' = rasterPendingJobs,
    rasterPendingBytes' = rasterPendingBytes,
    rasterOpenBatch' = rasterOpenBatch,
    rasterBatches' = rasterBatches,
    rasterQueued' = rasterQueued,
    rasterRunning' = rasterRunning,
    rasterCompleted' = rasterCompleted,
    rasterSinceSet' = rasterSinceSet,
    rasterQueuedCount' = rasterQueuedCount,
    rasterDroppedCount' = rasterDroppedCount,
    rasterBacklogCount' = rasterBacklogCount,
    rasterPublishedCount' = rasterPublishedCount,
  }

  /// Unchanged frame for effect pool & Stop variables.
  action unchangedEffects: bool = all {
    workerAsks' = workerAsks,
    workersLive' = workersLive,
    activeThreads' = activeThreads,
    admittedSlots' = admittedSlots,
    flights' = flights,
    queuedEffects' = queuedEffects,
    completed' = completed,
    timers' = timers,
    stops' = stops,
    workerPhase' = workerPhase,
    usedAsks' = usedAsks,
    cancelledAsks' = cancelledAsks,
    recurringTimerAsks' = recurringTimerAsks,
    terminalDelivered' = terminalDelivered,
    progressDelivered' = progressDelivered,
    refusedCount' = refusedCount,
    staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
  }

  /// Initial state (`Effects::new` + `Bridge::default`).
  action init: bool = all {
    activeThreads' = 0,
    admittedSlots' = 0,
    flights' = Map(),
    queuedEffects' = List(),
    completed' = List(),
    timers' = Map(),
    stops' = ASK_IDS.mapBy(_ => defaultStop),
    workerPhase' = ASK_IDS.mapBy(_ => WorkerIdle),
    usedAsks' = Set(),
    cancelledAsks' = Set(),
    recurringTimerAsks' = Set(),
    terminalDelivered' = ASK_IDS.mapBy(_ => 0),
    progressDelivered' = ASK_IDS.mapBy(_ => 0),
    refusedCount' = 0,
    workerAsks' = Set(),
    workersLive' = 0,
    staleDeliveryAfterCancel' = false,
    rasterMounted' = Set(),
    rasterBound' = Set(),
    rasterDeferred' = List(),
    rasterRevision' = 0,
    rasterPending' = Map(),
    rasterPendingJobs' = 0,
    rasterPendingBytes' = 0,
    rasterOpenBatch' = 0,
    rasterBatches' = List(),
    rasterQueued' = Map(),
    rasterRunning' = NoRasterRunning,
    rasterCompleted' = Map(),
    rasterSinceSet' = false,
    rasterQueuedCount' = 0,
    rasterDroppedCount' = 0,
    rasterBacklogCount' = 0,
    rasterPublishedCount' = 0,
  }

  // --- 4a. Effect Pool Admission, Queueing, Timers & Spawn -----------------

  /// `Effects::spawn` (`host/src/effects.rs:867-902`):
  /// - If `queuedEffects.length() >= MAX_QUEUED`, refuses immediately with
  ///   `unavailable` consuming ZERO admission/thread/flight slots.
  /// - Otherwise registers the flight in `flights` and enqueues `id` into
  ///   `queuedEffects` (waiting for `startQueuedEffect` to admit/spawn it).
  action spawnEffect(id: int, finishOnCancel: bool, hasDeadline: bool): bool =
    spawnEffectKind(id, finishOnCancel, hasDeadline, false)

  /// `spawnEffect` for a job of either kind; `worker` marks a Roc worker
  /// job (effect kind 8), which counts against `WORKER_LIVE_CAP`.
  action spawnEffectKind(id: int, finishOnCancel: bool, hasDeadline: bool, worker: bool): bool = all {
    id.in(ASK_IDS),
    not(id.in(usedAsks)),
    if (queuedEffects.length() >= MAX_QUEUED) {
      all {
        usedAsks' = usedAsks.union(Set(id)),
        terminalDelivered' = incCount(terminalDelivered, id),
        refusedCount' = refusedCount + 1,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        flights' = flights,
        queuedEffects' = queuedEffects,
        completed' = completed,
        timers' = timers,
        stops' = stops,
        workerPhase' = workerPhase,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        progressDelivered' = progressDelivered,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    } else {
      all {
        usedAsks' = usedAsks.union(Set(id)),
        flights' = flights.put(id, {
          finishOnCancel: finishOnCancel,
          delivers: true,
          hasDeadline: hasDeadline,
        }),
        queuedEffects' = queuedEffects.append(id),
        workerPhase' = workerPhase.put(id, WorkerQueued),
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        completed' = completed,
        timers' = timers,
        stops' = stops,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = if (worker) workerAsks.union(Set(id)) else workerAsks,
        workersLive' = workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    },
  }

  /// `Effects::start_queued` (`host/src/effects.rs`):
  /// Takes the first eligible queued job when `admittedSlots < WORKER_LIMIT`
  /// and `activeThreads < MAX_THREADS`. With `workersLive` at
  /// `WORKER_LIVE_CAP`, Roc worker jobs keep their place in the queue and
  /// other effects (and cancelled tombstones) may pass them.
  /// - `spawnOk == true`: spawns OS worker thread, increments `activeThreads`
  ///   and `admittedSlots`, marks `Stop.slotHeld = true`.
  /// - `spawnOk == false`: OS thread spawn failure — rolls back both counters
  ///   immediately, removes flight, and delivers `unavailable` if `delivers`.
  action startQueuedEffect(spawnOk: bool): bool = all {
    admittedSlots < WORKER_LIMIT,
    activeThreads < MAX_THREADS,
    queuedEffects.indices().exists(i => eligibleToStart(queuedEffects[i])),
    val eligible = queuedEffects.indices().filter(i => eligibleToStart(queuedEffects[i]))
    val id = queuedEffects[eligible.fold(MAX_QUEUED, (a, i) => if (i < a) i else a)]
    val rest = queuedEffects.select(q => q != id)
    val s = stops.get(id)
    if (s.flag) {
      all {
        queuedEffects' = rest,
        workerPhase' = workerPhase.put(id, WorkerFinished),
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        flights' = flights,
        completed' = completed,
        timers' = timers,
        stops' = stops,
        usedAsks' = usedAsks,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    } else if (spawnOk) {
      all {
        queuedEffects' = rest,
        activeThreads' = activeThreads + 1,
        admittedSlots' = admittedSlots + 1,
        stops' = stops.put(id, { ...s, slotHeld: true }),
        workerPhase' = workerPhase.put(id, WorkerRunning),
        flights' = flights,
        completed' = completed,
        timers' = timers,
        usedAsks' = usedAsks,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = if (id.in(workerAsks)) workersLive + 1 else workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    } else {
      val delivers = id.in(flights.keys()) and flights.get(id).delivers
      all {
        queuedEffects' = rest,
        flights' = removeKey(flights, id),
        workerPhase' = workerPhase.put(id, WorkerFinished),
        terminalDelivered' = if (delivers) incCount(terminalDelivered, id) else terminalDelivered,
        staleDeliveryAfterCancel' = (staleDeliveryAfterCancel or (delivers and id.in(cancelledAsks))),
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        completed' = completed,
        timers' = timers,
        stops' = stops,
        usedAsks' = usedAsks,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        unchangedRaster,
      }
    },
  }

  /// `Effects::start` kinds 3 (one-shot timer) and 4 (recurring interval)
  /// (`host/src/effects.rs:1046-1066`).
  action startTimer(id: int, recurring: bool): bool = all {
    id.in(ASK_IDS),
    not(id.in(usedAsks)),
    usedAsks' = usedAsks.union(Set(id)),
    timers' = timers.put(id, recurring),
    recurringTimerAsks' = if (recurring) recurringTimerAsks.union(Set(id)) else recurringTimerAsks,
    activeThreads' = activeThreads,
    admittedSlots' = admittedSlots,
    flights' = flights,
    queuedEffects' = queuedEffects,
    completed' = completed,
    stops' = stops,
    workerPhase' = workerPhase,
    cancelledAsks' = cancelledAsks,
    terminalDelivered' = terminalDelivered,
    progressDelivered' = progressDelivered,
    refusedCount' = refusedCount,
    workerAsks' = workerAsks,
    workersLive' = workersLive,
    staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
    unchangedRaster,
  }

  // --- 4b. `Stop` Handle Abort Protocol & Worker Execution -----------------

  /// Worker thread guards a blocking native request handle (`Guarded::new` ->
  /// `Stop::guard`, `host/src/effects.rs:86-93`, `host/src/effects/http.rs:451-463`).
  action workerGuardHandle(id: int): bool = all {
    id.in(ASK_IDS),
    workerPhase.get(id) == WorkerRunning,
    not(stops.get(id).workerGuardedOnce),
    stops.get(id).handleState == HandleNone,
    stops' = stops.put(id, stopGuard(stops.get(id))),
    activeThreads' = activeThreads,
    admittedSlots' = admittedSlots,
    flights' = flights,
    queuedEffects' = queuedEffects,
    completed' = completed,
    timers' = timers,
    workerPhase' = workerPhase,
    usedAsks' = usedAsks,
    cancelledAsks' = cancelledAsks,
    recurringTimerAsks' = recurringTimerAsks,
    terminalDelivered' = terminalDelivered,
    progressDelivered' = progressDelivered,
    refusedCount' = refusedCount,
    workerAsks' = workerAsks,
    workersLive' = workersLive,
    staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
    unchangedRaster,
  }

  /// Worker thread drops `Guarded` (`Guarded::drop` -> `Stop::unguard`,
  /// `host/src/effects.rs:97-99`, `host/src/effects/http.rs:474-481`).
  /// Closes the handle if and only if `Stop::cancel` has not already closed it.
  action workerUnguardHandle(id: int): bool = all {
    id.in(ASK_IDS),
    workerPhase.get(id) == WorkerRunning,
    stops.get(id).workerGuardedOnce,
    not(stops.get(id).workerUnguarded),
    stops' = stops.put(id, stopUnguard(stops.get(id))),
    activeThreads' = activeThreads,
    admittedSlots' = admittedSlots,
    flights' = flights,
    queuedEffects' = queuedEffects,
    completed' = completed,
    timers' = timers,
    workerPhase' = workerPhase,
    usedAsks' = usedAsks,
    cancelledAsks' = cancelledAsks,
    recurringTimerAsks' = recurringTimerAsks,
    terminalDelivered' = terminalDelivered,
    progressDelivered' = progressDelivered,
    refusedCount' = refusedCount,
    workerAsks' = workerAsks,
    workersLive' = workersLive,
    staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
    unchangedRaster,
  }

  /// Worker emits a streaming progress update (`Outcome::Progress`,
  /// `host/src/effects.rs:936-944`, `host/src/effects/http.rs:269,323,328`).
  action workerEmitProgress(id: int): bool = all {
    id.in(ASK_IDS),
    workerPhase.get(id) == WorkerRunning,
    not(stops.get(id).flag),
    completed.length() < 8,
    completed' = completed.append({ id: id, kind: OutcomeProgress }),
    activeThreads' = activeThreads,
    admittedSlots' = admittedSlots,
    flights' = flights,
    queuedEffects' = queuedEffects,
    timers' = timers,
    stops' = stops,
    workerPhase' = workerPhase,
    usedAsks' = usedAsks,
    cancelledAsks' = cancelledAsks,
    recurringTimerAsks' = recurringTimerAsks,
    terminalDelivered' = terminalDelivered,
    progressDelivered' = progressDelivered,
    refusedCount' = refusedCount,
    workerAsks' = workerAsks,
    workersLive' = workersLive,
    staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
    unchangedRaster,
  }

  /// Worker thread completes normally or unwinds via RAII slot guard
  /// (`host/src/effects.rs:935-951`):
  /// - Any guarded handle must already be unguarded before thread exit
  ///   (Rust drops `Guarded` before returning from `run`).
  /// - Sends `OutcomeTerminal` to `completed` if `!flag` (including fallback
  ///   `unavailable` on panic unwind).
  /// - Releases admission slot (`Stop::release`) and decrements `activeThreads`.
  action workerFinish(id: int, panicked: bool): bool = all {
    id.in(ASK_IDS),
    workerPhase.get(id) == WorkerRunning,
    val s = stops.get(id)
    all {
      // Any handle guarded during `run` is dropped/unguarded on return or unwind.
      val sAfterDrop = if (s.workerGuardedOnce and not(s.workerUnguarded)) stopUnguard(s) else s
      val releasesSlot = sAfterDrop.slotHeld
      val sendCompletion = not(sAfterDrop.flag)
      all {
        completed' = if (sendCompletion) completed.append({ id: id, kind: OutcomeTerminal }) else completed,
        stops' = stops.put(id, stopRelease(sAfterDrop)),
        admittedSlots' = if (releasesSlot) admittedSlots - 1 else admittedSlots,
        activeThreads' = activeThreads - 1,
        workerPhase' = workerPhase.put(id, WorkerFinished),
        // `panicked` selects the unwind branch; both branches execute the same
        // RAII cleanup contract and send a terminal outcome iff not cancelled.
        flights' = flights,
        queuedEffects' = queuedEffects,
        timers' = timers,
        usedAsks' = usedAsks,
        cancelledAsks' = cancelledAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = if (id.in(workerAsks)) workersLive - 1 else workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    },
  }

  // --- 4c. Cancellation, Deadlines & `Effects::poll` -----------------------

  /// `Effects::cancel(id)` (`host/src/effects.rs:968-988`):
  /// - Removes any matching timer.
  /// - If `flight.finishOnCancel`: suppresses delivery (`delivers = false`)
  ///   and ensures a deadline is armed while letting the worker finish.
  /// - Otherwise: removes `id` from `flights`, calls `Stop::cancel()` (closing
  ///   any guarded handle immediately), releases any held admission slot, and
  ///   purges `id` from `queuedEffects` so cancelled tombstones never occupy
  ///   `MAX_QUEUED` slots.
  action cancelEffect(id: int): bool = all {
    id.in(usedAsks),
    not(id.in(cancelledAsks)),
    val inFlights = id.in(flights.keys())
    val inTimers = id.in(timers.keys())
    val nextTimers = if (inTimers) removeKey(timers, id) else timers
    if (inFlights and flights.get(id).finishOnCancel) {
      val f = flights.get(id)
      all {
        flights' = flights.put(id, { ...f, delivers: false, hasDeadline: true }),
        timers' = nextTimers,
        cancelledAsks' = cancelledAsks.union(Set(id)),
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        queuedEffects' = queuedEffects,
        completed' = completed,
        stops' = stops,
        workerPhase' = workerPhase,
        usedAsks' = usedAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    } else if (inFlights) {
      val s = stops.get(id)
      val sAfterCancel = stopRelease(stopCancel(s))
      val releasesSlot = s.slotHeld
      val wasQueued = workerPhase.get(id) == WorkerQueued
      all {
        flights' = removeKey(flights, id),
        timers' = nextTimers,
        stops' = stops.put(id, sAfterCancel),
        admittedSlots' = if (releasesSlot) admittedSlots - 1 else admittedSlots,
        queuedEffects' = queuedEffects.select(q => q != id),
        workerPhase' = if (wasQueued) workerPhase.put(id, WorkerFinished) else workerPhase,
        cancelledAsks' = cancelledAsks.union(Set(id)),
        activeThreads' = activeThreads,
        completed' = completed,
        usedAsks' = usedAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    } else {
      all {
        timers' = nextTimers,
        cancelledAsks' = cancelledAsks.union(Set(id)),
        activeThreads' = activeThreads,
        admittedSlots' = admittedSlots,
        flights' = flights,
        queuedEffects' = queuedEffects,
        completed' = completed,
        stops' = stops,
        workerPhase' = workerPhase,
        usedAsks' = usedAsks,
        recurringTimerAsks' = recurringTimerAsks,
        terminalDelivered' = terminalDelivered,
        progressDelivered' = progressDelivered,
        refusedCount' = refusedCount,
        workerAsks' = workerAsks,
        workersLive' = workersLive,
        staleDeliveryAfterCancel' = staleDeliveryAfterCancel,
        unchangedRaster,
      }
    },
  }

  /// `Effects::poll()` timer firing (`host/src/effects.rs:699-710`).
  /// One-shot timers are removed upon firing; recurring timers remain active.
  action pollFireTimer(id: int): bool = all {
    id.in(timers.keys()),
    val recurring = timers.get(id)
    all {
      timers' = if (recurring) timers else removeKey(timers, id),
      terminalDelivered' = incCount(terminalDelivered, id),
      staleDeliveryAfterCancel' = (staleDeliveryAfterCancel or id.in(cancelledAsks)),
      activeThreads' = activeThreads,
      admittedSlots' = admittedSlots,
      flights' = flights,
      queuedEffects' = queuedEffects,
      completed' = completed,
      stops' = stops,
      workerPhase' = workerPhase,
      usedAsks' = usedAsks,
      cancelledAsks' = cancelledAsks,
      recurringTimerAsks' = recurringTimerAsks,
      progressDelivered' = progressDelivered,
      refusedCount' = refusedCount,
      workerAsks' = workerAsks,
      workersLive' = workersLive,
      unchangedRaster,
    },
  }

  /// `Effects::poll()` deadline expiration (`host/src/effects.rs:711-723`).
  /// Cancels the flight's `Stop`, releases its admission slot, removes it from
  /// `flights` and `queuedEffects`, and delivers a timeout answer iff `delivers`.
  action pollExpireDeadline(id: int): bool = all {
    id.in(flights.keys()),
    flights.get(id).hasDeadline,
    val f = flights.get(id)
    val s = stops.get(id)
    val sAfterCancel = stopRelease(stopCancel(s))
    val releasesSlot = s.slotHeld
    val wasQueued = workerPhase.get(id) == WorkerQueued
    all {
      flights' = removeKey(flights, id),
      stops' = stops.put(id, sAfterCancel),
      admittedSlots' = if (releasesSlot) admittedSlots - 1 else admittedSlots,
      queuedEffects' = queuedEffects.select(q => q != id),
      workerPhase' = if (wasQueued) workerPhase.put(id, WorkerFinished) else workerPhase,
      terminalDelivered' = if (f.delivers) incCount(terminalDelivered, id) else terminalDelivered,
      staleDeliveryAfterCancel' = (staleDeliveryAfterCancel or (f.delivers and id.in(cancelledAsks))),
      activeThreads' = activeThreads,
      completed' = completed,
      timers' = timers,
      usedAsks' = usedAsks,
      cancelledAsks' = cancelledAsks,
      recurringTimerAsks' = recurringTimerAsks,
      progressDelivered' = progressDelivered,
      refusedCount' = refusedCount,
      workerAsks' = workerAsks,
      workersLive' = workersLive,
      unchangedRaster,
    },
  }

  /// `Effects::poll()` draining one entry from `completed`
  /// (`host/src/effects.rs:726-833`):
  /// - Ignores any entry whose `id` is no longer in `flights` (cancelled or
  ///   already timed out).
  /// - Removes `id` from `flights` on `OutcomeTerminal`; keeps it on `OutcomeProgress`.
  /// - Delivers to Roc iff `flight.delivers == true`.
  action pollDrainOneCompleted: bool = all {
    completed.length() > 0,
    val entry = completed.head()
    val rest = completed.tail()
    val id = entry.id
    val inFlights = id.in(flights.keys())
    val delivers = inFlights and flights.get(id).delivers
    val isProgress = entry.kind == OutcomeProgress
    all {
      completed' = rest,
      flights' = if (inFlights and not(isProgress)) removeKey(flights, id) else flights,
      terminalDelivered' = if (delivers and not(isProgress)) incCount(terminalDelivered, id) else terminalDelivered,
      progressDelivered' = if (delivers and isProgress) incCount(progressDelivered, id) else progressDelivered,
      staleDeliveryAfterCancel' = (staleDeliveryAfterCancel or (delivers and id.in(cancelledAsks))),
      activeThreads' = activeThreads,
      admittedSlots' = admittedSlots,
      queuedEffects' = queuedEffects,
      timers' = timers,
      stops' = stops,
      workerPhase' = workerPhase,
      usedAsks' = usedAsks,
      cancelledAsks' = cancelledAsks,
      recurringTimerAsks' = recurringTimerAsks,
      refusedCount' = refusedCount,
      workerAsks' = workerAsks,
      workersLive' = workersLive,
      unchangedRaster,
    },
  }

  // --- 4d. Raster Bridge (`host/src/raster_bridge.rs`) ---------------------

  /// Mount a raster-bound image node in the UI tree (`Bridge::sync` will bind it).
  action rasterMount(key: int): bool = all {
    key.in(RASTER_KEYS),
    not(key.in(rasterMounted)),
    rasterMounted' = rasterMounted.union(Set(key)),
    rasterBound' = rasterBound,
    rasterDeferred' = rasterDeferred,
    rasterRevision' = rasterRevision,
    rasterPending' = rasterPending,
    rasterPendingJobs' = rasterPendingJobs,
    rasterPendingBytes' = rasterPendingBytes,
    rasterOpenBatch' = rasterOpenBatch,
    rasterBatches' = rasterBatches,
    rasterQueued' = rasterQueued,
    rasterRunning' = rasterRunning,
    rasterCompleted' = rasterCompleted,
    rasterSinceSet' = rasterSinceSet,
    rasterQueuedCount' = rasterQueuedCount,
    rasterDroppedCount' = rasterDroppedCount,
    rasterBacklogCount' = rasterBacklogCount,
    rasterPublishedCount' = rasterPublishedCount,
    unchangedEffects,
  }

  /// `Bridge::defer` (`host/src/raster_bridge.rs:278-280`): records a turn's
  /// raster attachment (raw pixels or ready/clear) for the next `Bridge::sync`.
  action rasterDefer(key: int, bytes: int, isReady: bool): bool = all {
    key.in(RASTER_KEYS),
    bytes.in(RASTER_SIZES),
    rasterDeferred.length() < MAX_DEFERRED,
    rasterDeferred' = rasterDeferred.append({
      key: key,
      bytes: if (isReady) 0 else bytes,
      isReady: isReady,
    }),
    rasterMounted' = rasterMounted,
    rasterBound' = rasterBound,
    rasterRevision' = rasterRevision,
    rasterPending' = rasterPending,
    rasterPendingJobs' = rasterPendingJobs,
    rasterPendingBytes' = rasterPendingBytes,
    rasterOpenBatch' = rasterOpenBatch,
    rasterBatches' = rasterBatches,
    rasterQueued' = rasterQueued,
    rasterRunning' = rasterRunning,
    rasterCompleted' = rasterCompleted,
    rasterSinceSet' = rasterSinceSet,
    rasterQueuedCount' = rasterQueuedCount,
    rasterDroppedCount' = rasterDroppedCount,
    rasterBacklogCount' = rasterBacklogCount,
    rasterPublishedCount' = rasterPublishedCount,
    unchangedEffects,
  }

  /// `Bridge::sync` (`host/src/raster_bridge.rs:178-225`):
  /// Binds newly mounted keys and drains `Bridge.deferred` in turn order,
  /// queueing or superseding `JobSource(key)` (or cancelling on `Source::Ready`).
  action rasterSync: bool = all {
    (rasterMounted != rasterBound) or (rasterDeferred.length() > 0),
    val nextBound = rasterMounted
    val initSt = {
      revision: rasterRevision,
      pending: rasterPending,
      pendingJobs: rasterPendingJobs,
      pendingBytes: rasterPendingBytes,
      openBatch: rasterOpenBatch,
      queued: rasterQueued,
      completed: rasterCompleted,
      sinceSet: rasterSinceSet,
      queuedCount: rasterQueuedCount,
      droppedCount: rasterDroppedCount,
      backlogCount: rasterBacklogCount,
    }
    val finalSt = rasterDeferred.foldl(initSt, (st, att) =>
      if (not(att.key.in(rasterMounted)) or not(att.key.in(nextBound))) {
        st
      } else if (att.isReady) {
        applyRasterCancel(st, att.key)
      } else {
        applyRasterQueue(st, { key: att.key, kind: JobSource }, att.bytes)
      }
    )
    all {
      rasterBound' = nextBound,
      rasterDeferred' = List(),
      rasterRevision' = finalSt.revision,
      rasterPending' = finalSt.pending,
      rasterPendingJobs' = finalSt.pendingJobs,
      rasterPendingBytes' = finalSt.pendingBytes,
      rasterOpenBatch' = finalSt.openBatch,
      rasterQueued' = finalSt.queued,
      rasterCompleted' = finalSt.completed,
      rasterSinceSet' = finalSt.sinceSet,
      rasterQueuedCount' = finalSt.queuedCount,
      rasterDroppedCount' = finalSt.droppedCount,
      rasterBacklogCount' = finalSt.backlogCount,
      rasterMounted' = rasterMounted,
      rasterBatches' = rasterBatches,
      rasterRunning' = rasterRunning,
      rasterPublishedCount' = rasterPublishedCount,
      unchangedEffects,
    },
  }

  /// `Bridge::resize` (`host/src/raster_bridge.rs:309-311`): queues or
  /// supersedes a `JobResize(key)` for a mounted image.
  action rasterResize(key: int, bytes: int): bool = all {
    key.in(rasterMounted),
    key.in(rasterBound),
    bytes.in(RASTER_SIZES),
    val initSt = {
      revision: rasterRevision,
      pending: rasterPending,
      pendingJobs: rasterPendingJobs,
      pendingBytes: rasterPendingBytes,
      openBatch: rasterOpenBatch,
      queued: rasterQueued,
      completed: rasterCompleted,
      sinceSet: rasterSinceSet,
      queuedCount: rasterQueuedCount,
      droppedCount: rasterDroppedCount,
      backlogCount: rasterBacklogCount,
    }
    val finalSt = applyRasterQueue(initSt, { key: key, kind: JobResize }, bytes)
    all {
      rasterRevision' = finalSt.revision,
      rasterPending' = finalSt.pending,
      rasterPendingJobs' = finalSt.pendingJobs,
      rasterPendingBytes' = finalSt.pendingBytes,
      rasterOpenBatch' = finalSt.openBatch,
      rasterQueued' = finalSt.queued,
      rasterCompleted' = finalSt.completed,
      rasterSinceSet' = finalSt.sinceSet,
      rasterQueuedCount' = finalSt.queuedCount,
      rasterDroppedCount' = finalSt.droppedCount,
      rasterBacklogCount' = finalSt.backlogCount,
      rasterMounted' = rasterMounted,
      rasterBound' = rasterBound,
      rasterDeferred' = rasterDeferred,
      rasterBatches' = rasterBatches,
      rasterRunning' = rasterRunning,
      rasterPublishedCount' = rasterPublishedCount,
      unchangedEffects,
    },
  }

  /// Node unmount + `Bridge::sync` removal sweep (`host/src/raster_bridge.rs:181-194`):
  /// drops all bindings, pending jobs, queued jobs, and completed results for
  /// `key`, recomputing `pendingJobs`/`pendingBytes` and clearing `since` if
  /// `completed` becomes empty.
  action rasterUnmount(key: int): bool = all {
    key.in(rasterMounted),
    val nextMounted = rasterMounted.exclude(Set(key))
    val nextPending = retainKeys(rasterPending, j => j.key.in(nextMounted))
    val nextCompleted = retainKeys(rasterCompleted, j => j.key.in(nextMounted))
    all {
      rasterMounted' = nextMounted,
      rasterBound' = rasterBound.intersect(nextMounted),
      rasterPending' = nextPending,
      rasterPendingJobs' = nextPending.keys().size(),
      rasterPendingBytes' = sumPendingBytes(nextPending),
      rasterQueued' = retainKeys(rasterQueued, j => j.key.in(nextMounted)),
      rasterCompleted' = nextCompleted,
      rasterSinceSet' = if (nextCompleted.keys().size() == 0) false else rasterSinceSet,
      rasterDeferred' = rasterDeferred,
      rasterRevision' = rasterRevision,
      rasterOpenBatch' = rasterOpenBatch,
      rasterBatches' = rasterBatches,
      rasterRunning' = rasterRunning,
      rasterQueuedCount' = rasterQueuedCount,
      rasterDroppedCount' = rasterDroppedCount,
      rasterBacklogCount' = rasterBacklogCount,
      rasterPublishedCount' = rasterPublishedCount,
      unchangedEffects,
    },
  }

  /// Background raster worker pops the oldest-revision queued job
  /// (`host/src/raster_bridge.rs:532-535`).
  action rasterWorkerStart: bool = all {
    rasterRunning == NoRasterRunning,
    rasterQueued.keys().size() > 0,
    val minRev = minQueuedRev(rasterQueued)
    nondet job = rasterQueued.keys().filter(j => rasterQueued.get(j) == minRev).oneOf()
    all {
      rasterQueued' = removeKey(rasterQueued, job),
      rasterRunning' = RunningRaster({ job: job, rev: minRev }),
      rasterMounted' = rasterMounted,
      rasterBound' = rasterBound,
      rasterDeferred' = rasterDeferred,
      rasterRevision' = rasterRevision,
      rasterPending' = rasterPending,
      rasterPendingJobs' = rasterPendingJobs,
      rasterPendingBytes' = rasterPendingBytes,
      rasterOpenBatch' = rasterOpenBatch,
      rasterBatches' = rasterBatches,
      rasterCompleted' = rasterCompleted,
      rasterSinceSet' = rasterSinceSet,
      rasterQueuedCount' = rasterQueuedCount,
      rasterDroppedCount' = rasterDroppedCount,
      rasterBacklogCount' = rasterBacklogCount,
      rasterPublishedCount' = rasterPublishedCount,
      unchangedEffects,
    },
  }

  /// Background raster worker finishes its active job
  /// (`host/src/raster_bridge.rs:607-613`): drops the result if a newer input
  /// for the same job was queued meanwhile (`index.contains_key(&job)`).
  action rasterWorkerFinish: bool = all {
    rasterRunning != NoRasterRunning,
    val nextCompleted = match rasterRunning {
      | NoRasterRunning => rasterCompleted
      | RunningRaster(info) =>
          if (info.job.in(rasterQueued.keys())) rasterCompleted
          else rasterCompleted.put(info.job, info.rev)
    }
    val nextSince = match rasterRunning {
      | NoRasterRunning => rasterSinceSet
      | RunningRaster(info) =>
          if (info.job.in(rasterQueued.keys())) rasterSinceSet else true
    }
    all {
      rasterRunning' = NoRasterRunning,
      rasterCompleted' = nextCompleted,
      rasterSinceSet' = nextSince,
      rasterMounted' = rasterMounted,
      rasterBound' = rasterBound,
      rasterDeferred' = rasterDeferred,
      rasterRevision' = rasterRevision,
      rasterPending' = rasterPending,
      rasterPendingJobs' = rasterPendingJobs,
      rasterPendingBytes' = rasterPendingBytes,
      rasterOpenBatch' = rasterOpenBatch,
      rasterBatches' = rasterBatches,
      rasterQueued' = rasterQueued,
      rasterQueuedCount' = rasterQueuedCount,
      rasterDroppedCount' = rasterDroppedCount,
      rasterBacklogCount' = rasterBacklogCount,
      rasterPublishedCount' = rasterPublishedCount,
      unchangedEffects,
    },
  }

  /// `Bridge::poll` + `Worker::take` (`host/src/raster_bridge.rs:350-374,470-495`):
  /// Closes any open batch, publishes every finished batch (or everything
  /// completed once `PUBLISH_AFTER` elapses), and unpends every matching
  /// pending job (even when a batch entry decodes with an error).
  action rasterPoll(publishAfterElapsed: bool): bool = all {
    (rasterOpenBatch > 0) or (rasterBatches.length() > 0) or (rasterCompleted.keys().size() > 0),
    val batchesWithOpen =
      if (rasterOpenBatch > 0) rasterBatches.append(rasterOpenBatch) else rasterBatches
    val outstanding = mailboxOutstanding(rasterQueued, rasterRunning)
    val popped = popFinishedBatches(batchesWithOpen, outstanding)
    val through =
      if (publishAfterElapsed and rasterSinceSet) NO_OUTSTANDING_REV else popped.through
    val readyJobs =
      if (through == 0) Set()
      else rasterCompleted.keys().filter(j => rasterCompleted.get(j) <= through)
    val laterCompleted =
      if (through == 0) rasterCompleted
      else retainKeys(rasterCompleted, j => rasterCompleted.get(j) > through)
    val matchedReady = readyJobs.filter(j =>
      j.in(rasterPending.keys()) and rasterPending.get(j).rev == rasterCompleted.get(j)
    )
    val nextPending = retainKeys(rasterPending, j => not(j.in(matchedReady)))
    val freedBytes = matchedReady.fold(0, (acc, j) => acc + rasterPending.get(j).bytes)
    all {
      rasterOpenBatch' = 0,
      rasterBatches' = popped.rest,
      rasterCompleted' = laterCompleted,
      rasterSinceSet' =
        if (through == 0) rasterSinceSet else (laterCompleted.keys().size() > 0),
      rasterPending' = nextPending,
      rasterPendingJobs' = rasterPendingJobs - matchedReady.size(),
      rasterPendingBytes' = rasterPendingBytes - freedBytes,
      rasterPublishedCount' = rasterPublishedCount + matchedReady.size(),
      rasterMounted' = rasterMounted,
      rasterBound' = rasterBound,
      rasterDeferred' = rasterDeferred,
      rasterRevision' = rasterRevision,
      rasterQueued' = rasterQueued,
      rasterRunning' = rasterRunning,
      rasterQueuedCount' = rasterQueuedCount,
      rasterDroppedCount' = rasterDroppedCount,
      rasterBacklogCount' = rasterBacklogCount,
      unchangedEffects,
    },
  }

  // --- 4e. Subsystem Step Relations ----------------------------------------

  /// Effect pool admission, timers, cancellation, and poll transitions.
  action effectPoolStep: bool = any {
    {
      nondet id = ASK_IDS.oneOf()
      nondet foc = Set(false, true).oneOf()
      nondet dl = Set(false, true).oneOf()
      nondet worker = Set(false, true).oneOf()
      spawnEffectKind(id, foc, dl, worker)
    },
    startQueuedEffect(true),
    startQueuedEffect(false),
    {
      nondet id = ASK_IDS.oneOf()
      nondet rec = Set(false, true).oneOf()
      startTimer(id, rec)
    },
    { nondet id = ASK_IDS.oneOf(); cancelEffect(id) },
    { nondet id = ASK_IDS.oneOf(); pollFireTimer(id) },
    { nondet id = ASK_IDS.oneOf(); pollExpireDeadline(id) },
    pollDrainOneCompleted,
  }

  /// Effect worker thread & `Stop` handle abort transitions.
  action workerAndStopStep: bool = any {
    { nondet id = ASK_IDS.oneOf(); workerGuardHandle(id) },
    { nondet id = ASK_IDS.oneOf(); workerUnguardHandle(id) },
    { nondet id = ASK_IDS.oneOf(); workerEmitProgress(id) },
    {
      nondet id = ASK_IDS.oneOf()
      nondet panicked = Set(false, true).oneOf()
      workerFinish(id, panicked)
    },
  }

  /// Raster bridge UI-thread and worker-thread transitions.
  action rasterStep: bool = any {
    { nondet k = RASTER_KEYS.oneOf(); rasterMount(k) },
    {
      nondet k = RASTER_KEYS.oneOf()
      nondet b = RASTER_SIZES.oneOf()
      nondet ready = Set(false, true).oneOf()
      rasterDefer(k, b, ready)
    },
    rasterSync,
    {
      nondet k = RASTER_KEYS.oneOf()
      nondet b = RASTER_SIZES.oneOf()
      rasterResize(k, b)
    },
    { nondet k = RASTER_KEYS.oneOf(); rasterUnmount(k) },
    rasterWorkerStart,
    rasterWorkerFinish,
    rasterPoll(false),
    rasterPoll(true),
  }

  /// Top-level nondeterministic step relation balanced across subsystems.
  action step: bool = any {
    effectPoolStep,
    workerAndStopStep,
    rasterStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Domain bounds and structural well-formedness.
  val invTypeOk: bool = and {
    usedAsks.subseteq(ASK_IDS),
    cancelledAsks.subseteq(usedAsks),
    recurringTimerAsks.subseteq(usedAsks),
    flights.keys().subseteq(usedAsks),
    timers.keys().subseteq(usedAsks),
    flights.keys().intersect(timers.keys()) == Set(),
    queuedEffects.indices().forall(i => queuedEffects[i].in(usedAsks)),
    completed.indices().forall(i => completed[i].id.in(usedAsks)),
    refusedCount >= 0,
    rasterMounted.subseteq(RASTER_KEYS),
    rasterBound.subseteq(rasterMounted),
    rasterDeferred.length() >= 0,
    rasterDeferred.length() <= MAX_DEFERRED,
    rasterRevision >= 0,
    rasterOpenBatch >= 0,
    rasterOpenBatch <= rasterRevision,
    rasterPending.keys().subseteq(ALL_RASTER_JOBS),
    rasterQueued.keys().subseteq(ALL_RASTER_JOBS),
    rasterCompleted.keys().subseteq(ALL_RASTER_JOBS),
    rasterQueuedCount >= 0,
    rasterDroppedCount >= 0,
    rasterBacklogCount >= 0,
    rasterPublishedCount >= 0,
  }

  /// Worker thread admission and `MAX_THREADS` / `WORKER_LIMIT` / `MAX_QUEUED`
  /// ceilings are strictly respected at every step.
  val invThreadCeilingRespected: bool = and {
    activeThreads >= 0,
    activeThreads <= MAX_THREADS,
    admittedSlots >= 0,
    admittedSlots <= WORKER_LIMIT,
    admittedSlots <= activeThreads,
    queuedEffects.length() >= 0,
    queuedEffects.length() <= MAX_QUEUED,
  }

  /// Exact thread/admission slot accounting with zero leaks:
  /// - `activeThreads` equals the exact count of running worker threads.
  /// - `admittedSlots` equals the exact count of held `Stop.slot` flags.
  /// - Cancelled jobs never linger as tombstones in `queuedEffects`.
  /// - Once all workers finish and `completed` drains, `activeThreads == 0`,
  ///   `admittedSlots == 0`, `queuedEffects` is empty, and `flights` is empty.
  val invNoSlotLeak: bool = and {
    activeThreads == countRunningWorkers(workerPhase),
    admittedSlots == countHeldSlots(stops),
    queuedEffects.indices().forall(i => not(stops.get(queuedEffects[i]).flag)),
    val noWorkersActive = ASK_IDS.forall(id =>
      workerPhase.get(id) != WorkerQueued and workerPhase.get(id) != WorkerRunning
    )
    (noWorkersActive and completed.length() == 0) implies and {
      activeThreads == 0,
      admittedSlots == 0,
      queuedEffects.length() == 0,
      flights.keys().size() == 0,
    },
  }

  /// `Stop` abort handle protocol safety (`host/src/effects.rs:57-99`,
  /// `host/src/effects/http.rs:446-487`):
  /// - No guarded native handle is ever closed more than once (`closeCount <= 1`).
  /// - Handle state and close count agree (`HandleClosed <=> closeCount == 1`).
  /// - No use-after-close ever occurs.
  /// - Once `Stop.flag` is set, no handle remains `HandleGuarded` (cancel
  ///   closes any guarded handle immediately and rejects subsequent guards).
  /// - After `unguard()`, any handle that was guarded is `HandleClosed`.
  val invStopProtocolSafe: bool =
    ASK_IDS.forall(id => {
      val s = stops.get(id)
      and {
        s.closeCount >= 0,
        s.closeCount <= 1,
        (s.handleState == HandleClosed) == (s.closeCount == 1),
        not(s.useAfterClose),
        (s.flag and s.handleState != HandleNone) implies (s.handleState == HandleClosed),
        s.workerUnguarded implies (s.handleState == HandleClosed and s.closeCount == 1),
        (workerPhase.get(id) == WorkerFinished and s.workerGuardedOnce)
          implies (s.handleState == HandleClosed and s.closeCount == 1),
      }
    })

  /// A cancelled ask never delivers a terminal answer, progress update, or
  /// timer tick to Roc after cancellation (covers immediate cancel,
  /// `finish_on_cancel`, and timer cancellation).
  val invNoStaleAnswerAfterCancel: bool = and {
    not(staleDeliveryAfterCancel),
    cancelledAsks.forall(id =>
      not(id.in(timers.keys()))
      and (id.in(flights.keys()) implies not(flights.get(id).delivers))
    ),
  }

  /// Every non-recurring ask delivers at most one terminal completion to Roc
  /// (never both timeout and worker completion, or refusal and completion).
  val invAtMostOneTerminalOutcome: bool =
    ASK_IDS.exclude(recurringTimerAsks).forall(id =>
      terminalDelivered.get(id) <= 1
    )

  /// Raster bridge accounting exactness (`host/src/raster_bridge.rs`):
  /// - `rasterPendingJobs` and `rasterPendingBytes` always equal the exact
  ///   count and byte sum over `Bridge.pending` (never underflowing, drifting,
  ///   or leaking on supersede, cancel, unmount, or poll).
  /// - `Mailbox.queued` and `Mailbox.completed` are always disjoint (a newer
  ///   queued input drops any unpublished older result for the same job).
  /// - Every pending job belongs to a currently mounted key.
  /// - `Mailbox.since` is cleared whenever `Mailbox.completed` becomes empty.
  val invRasterAccountingExact: bool = and {
    rasterPendingJobs == rasterPending.keys().size(),
    rasterPendingBytes == sumPendingBytes(rasterPending),
    rasterPendingJobs >= 0,
    rasterPendingBytes >= 0,
    rasterQueued.keys().intersect(rasterCompleted.keys()) == Set(),
    rasterPending.keys().forall(j => j.key.in(rasterMounted)),
    (rasterCompleted.keys().size() == 0) implies not(rasterSinceSet),
  }

  /// The Roc worker bound (`WORKER_LIVE_FACTOR`): `workersLive` counts
  /// exactly the running worker jobs, cancelled ones included, and never
  /// passes `WORKER_LIVE_CAP`; a worker job waits only while it is full.
  val invWorkerLiveBound: bool = and {
    workersLive >= 0,
    workersLive <= WORKER_LIVE_CAP,
    workersLive == workerAsks.filter(id => workerPhase.get(id) == WorkerRunning).size(),
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invWorkerLiveBound,
    invThreadCeilingRespected,
    invNoSlotLeak,
    invStopProtocolSafe,
    invNoStaleAnswerAfterCancel,
    invAtMostOneTerminalOutcome,
    invRasterAccountingExact,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/effect_pool.qnt`)
  // =========================================================================

  /// Thread pool saturation (`WORKER_LIMIT` and `MAX_THREADS` with stalled
  /// cancelled threads) plus `MAX_QUEUED` refusal consuming zero slots, then
  /// complete reclamation back to 0 active threads and empty flights.
  run threadPoolSaturationAndRefusalTest =
    init
      // Fill WORKER_LIMIT = 2 with jobs 1 and 2.
      .then(spawnEffect(1, false, false))
      .then(startQueuedEffect(true))
      .then(spawnEffect(2, false, false))
      .then(startQueuedEffect(true))
      .expect(activeThreads == 2 and admittedSlots == 2 and allInvariants)
      // Cancel jobs 1 and 2 while their threads stay stalled -> frees admission
      // slots immediately while activeThreads stays 2.
      .then(cancelEffect(1))
      .then(cancelEffect(2))
      .expect(activeThreads == 2 and admittedSlots == 0 and allInvariants)
      // Job 3 takes the last thread up to MAX_THREADS = 3.
      .then(spawnEffect(3, false, false))
      .then(startQueuedEffect(true))
      .expect(activeThreads == MAX_THREADS and admittedSlots == 1 and allInvariants)
      // Jobs 4 and 5 fill MAX_QUEUED = 2 while activeThreads == MAX_THREADS.
      .then(spawnEffect(4, false, false))
      .then(spawnEffect(5, false, false))
      .expect(queuedEffects.length() == MAX_QUEUED and activeThreads == MAX_THREADS and allInvariants)
      // Job 6 is refused immediately with zero slot consumption.
      .then(spawnEffect(6, false, false))
      .expect(
        refusedCount == 1
        and terminalDelivered.get(6) == 1
        and activeThreads == MAX_THREADS
        and admittedSlots == 1
        and queuedEffects.length() == MAX_QUEUED
        and not(6.in(flights.keys()))
        and allInvariants
      )
      // Stalled threads 1 and 2 finish, letting queued jobs 4 and 5 start.
      .then(workerFinish(1, false))
      .then(workerFinish(2, false))
      .then(startQueuedEffect(true))
      .then(workerFinish(3, false))
      .then(startQueuedEffect(true))
      .then(workerFinish(4, false))
      .then(workerFinish(5, false))
      .then(pollDrainOneCompleted)
      .then(pollDrainOneCompleted)
      .then(pollDrainOneCompleted)
      .expect(
        activeThreads == 0
        and admittedSlots == 0
        and flights.keys().size() == 0
        and queuedEffects.length() == 0
        and terminalDelivered.get(3) == 1
        and terminalDelivered.get(4) == 1
        and terminalDelivered.get(5) == 1
        and allInvariants
      )

  /// Superseded Roc worker jobs keep `workersLive` until their calls return:
  /// two cancelled orphans fill `WORKER_LIVE_CAP`, so a third worker job
  /// waits in place while another effect passes it, and starts once an
  /// orphan returns.
  run supersededWorkersHoldTheLiveBoundTest =
    init
      .then(spawnEffectKind(1, false, false, true))
      .then(startQueuedEffect(true))
      .then(spawnEffectKind(2, false, false, true))
      .then(startQueuedEffect(true))
      .then(cancelEffect(1))
      .then(cancelEffect(2))
      .expect(workersLive == 2 and admittedSlots == 0 and allInvariants)
      .then(spawnEffectKind(3, false, false, true))
      .then(spawnEffect(4, false, false))
      .expect(eligibleToStart(4) and not(eligibleToStart(3)))
      .then(startQueuedEffect(true))
      .expect(workerPhase.get(4) == WorkerRunning and queuedEffects == [3] and allInvariants)
      .then(workerFinish(1, false))
      .then(startQueuedEffect(true))
      .expect(workerPhase.get(3) == WorkerRunning and workersLive == 2 and allInvariants)

  /// `Stop` abort handle protocol across all three races:
  /// (1) `guard` -> `cancel` closes handle -> `unguard` is a no-op;
  /// (2) `guard` -> `unguard` closes handle -> `cancel` is a no-op;
  /// (3) `cancel` -> `guard` returns false and caller closes handle once.
  run stopCancelRacesWithUnguardTest =
    init
      // Case 1: cancel wins the handle before unguard.
      .then(spawnEffect(1, false, false))
      .then(startQueuedEffect(true))
      .then(workerGuardHandle(1))
      .expect(stops.get(1).handleState == HandleGuarded and stops.get(1).closeCount == 0 and allInvariants)
      .then(cancelEffect(1))
      .expect(stops.get(1).handleState == HandleClosed and stops.get(1).closeCount == 1 and allInvariants)
      .then(workerUnguardHandle(1))
      .expect(stops.get(1).handleState == HandleClosed and stops.get(1).closeCount == 1 and allInvariants)
      .then(workerFinish(1, false))
      // Case 2: unguard wins the handle before cancel.
      .then(spawnEffect(2, false, false))
      .then(startQueuedEffect(true))
      .then(workerGuardHandle(2))
      .then(workerUnguardHandle(2))
      .expect(stops.get(2).handleState == HandleClosed and stops.get(2).closeCount == 1 and allInvariants)
      .then(cancelEffect(2))
      .expect(stops.get(2).handleState == HandleClosed and stops.get(2).closeCount == 1 and allInvariants)
      .then(workerFinish(2, false))
      // Case 3: cancel arrives before guard -> guard fails and closes once.
      .then(spawnEffect(3, false, false))
      .then(startQueuedEffect(true))
      .then(cancelEffect(3))
      .then(workerGuardHandle(3))
      .expect(stops.get(3).handleState == HandleClosed and stops.get(3).closeCount == 1 and allInvariants)
      .then(workerFinish(3, false))
      .expect(activeThreads == 0 and admittedSlots == 0 and flights.keys().size() == 0 and allInvariants)

  /// Worker completes and buffers its answer in `completed`, then `cancel(id)`
  /// arrives BEFORE `poll()` drains `completed`: verifies no stale answer is
  /// delivered and all slots are reclaimed.
  run cancelAfterFinishBeforePollTest =
    init
      .then(spawnEffect(1, false, false))
      .then(startQueuedEffect(true))
      .then(workerFinish(1, false))
      .expect(completed.length() == 1 and 1.in(flights.keys()) and activeThreads == 0 and allInvariants)
      .then(cancelEffect(1))
      .expect(not(1.in(flights.keys())) and 1.in(cancelledAsks) and allInvariants)
      .then(pollDrainOneCompleted)
      .expect(
        completed.length() == 0
        and terminalDelivered.get(1) == 0
        and not(staleDeliveryAfterCancel)
        and activeThreads == 0
        and admittedSlots == 0
        and allInvariants
      )

  /// Streaming progress updates (`Outcome::Progress`) deliver while keeping the
  /// flight alive, and a subsequent `cancel(id)` suppresses both buffered
  /// progress and buffered terminal completion in `completed`.
  run streamingProgressAndCancelTest =
    init
      .then(spawnEffect(1, false, false))
      .then(startQueuedEffect(true))
      .then(workerEmitProgress(1))
      .then(pollDrainOneCompleted)
      .expect(
        progressDelivered.get(1) == 1
        and terminalDelivered.get(1) == 0
        and 1.in(flights.keys())
        and allInvariants
      )
      // Worker emits another progress update and finishes before cancel arrives.
      .then(workerEmitProgress(1))
      .then(workerFinish(1, false))
      .expect(completed.length() == 2 and allInvariants)
      .then(cancelEffect(1))
      .then(pollDrainOneCompleted)
      .then(pollDrainOneCompleted)
      .expect(
        progressDelivered.get(1) == 1
        and terminalDelivered.get(1) == 0
        and not(staleDeliveryAfterCancel)
        and flights.keys().size() == 0
        and activeThreads == 0
        and allInvariants
      )

  /// `finish_on_cancel` lets a cancelled worker finish without delivering an
  /// answer, and a panicking worker releases its slots cleanly via RAII guard.
  run finishOnCancelAndPanicRecoveryTest =
    init
      // Job 1: finish_on_cancel = true; cancel suppresses delivery while running.
      .then(spawnEffect(1, true, false))
      .then(startQueuedEffect(true))
      .then(cancelEffect(1))
      .expect(1.in(flights.keys()) and not(flights.get(1).delivers) and admittedSlots == 1 and allInvariants)
      .then(workerFinish(1, false))
      .then(pollDrainOneCompleted)
      .expect(terminalDelivered.get(1) == 0 and not(1.in(flights.keys())) and admittedSlots == 0 and allInvariants)
      // Job 2: worker panics mid-flight -> RAII guard releases slots and delivers fallback.
      .then(spawnEffect(2, false, false))
      .then(startQueuedEffect(true))
      .then(workerGuardHandle(2))
      .then(workerFinish(2, true))
      .expect(
        activeThreads == 0
        and admittedSlots == 0
        and stops.get(2).handleState == HandleClosed
        and stops.get(2).closeCount == 1
        and allInvariants
      )
      .then(pollDrainOneCompleted)
      .expect(terminalDelivered.get(2) == 1 and flights.keys().size() == 0 and allInvariants)

  /// Raster latest-wins superseding: replacing a queued job and then replacing
  /// an in-flight job updates `rasterPendingBytes` and `rasterDroppedCount`
  /// with exact accounting and publishes only the latest revision once.
  run rasterSupersedeExactBytesTest =
    init
      .then(rasterMount(1))
      .then(rasterSync)
      // Queue rev 1 (4 bytes) for key 1.
      .then(rasterDefer(1, 4, false))
      .then(rasterSync)
      .expect(rasterPendingJobs == 1 and rasterPendingBytes == 4 and rasterDroppedCount == 0 and allInvariants)
      // Supersede rev 1 while still queued with rev 2 (1 byte).
      .then(rasterDefer(1, 1, false))
      .then(rasterSync)
      .expect(rasterPendingJobs == 1 and rasterPendingBytes == 1 and rasterDroppedCount == 1 and allInvariants)
      // Worker starts rev 2; supersede in-flight rev 2 with rev 3 (2 bytes).
      .then(rasterWorkerStart)
      .then(rasterDefer(1, 2, false))
      .then(rasterSync)
      .expect(rasterPendingJobs == 1 and rasterPendingBytes == 2 and rasterDroppedCount == 2 and allInvariants)
      // Worker finishes stale rev 2 (dropped because rev 3 is queued), then runs rev 3.
      .then(rasterWorkerFinish)
      .expect(rasterCompleted.keys().size() == 0 and not(rasterSinceSet) and allInvariants)
      .then(rasterWorkerStart)
      .then(rasterWorkerFinish)
      .then(rasterPoll(false))
      .expect(
        rasterPendingJobs == 0
        and rasterPendingBytes == 0
        and rasterPublishedCount == 1
        and not(rasterSinceSet)
        and allInvariants
      )

  /// Raster backlog pressure enforcement (`RASTER_MAX_JOBS` and
  /// `RASTER_MAX_BYTES`) without refusing work, plus mid-flight unmount cleanup
  /// keeping `pendingJobs`, `pendingBytes`, and `since` exact.
  run rasterBacklogPressureAndUnmountTest =
    init
      .then(rasterMount(1))
      .then(rasterMount(2))
      .then(rasterMount(3))
      .then(rasterSync)
      // Queue key 1 (4 bytes) and key 2 (2 bytes -> total 6 > RASTER_MAX_BYTES = 5 => backlog!).
      .then(rasterDefer(1, 4, false))
      .then(rasterDefer(2, 2, false))
      .then(rasterSync)
      .expect(
        rasterPendingJobs == 2
        and rasterPendingBytes == 6
        and rasterBacklogCount == 1
        and allInvariants
      )
      // Queue key 3 (1 byte) while pendingJobs == RASTER_MAX_JOBS => backlog!
      .then(rasterDefer(3, 1, false))
      .then(rasterSync)
      .expect(
        rasterPendingJobs == 3
        and rasterPendingBytes == 7
        and rasterBacklogCount == 2
        and allInvariants
      )
      // Worker finishes key 1, then key 1 is unmounted before poll -> removes key 1
      // from pending & completed and clears `since` because completed is now empty.
      .then(rasterWorkerStart)
      .then(rasterWorkerFinish)
      .expect(rasterSinceSet and allInvariants)
      .then(rasterUnmount(1))
      .expect(
        rasterPendingJobs == 2
        and rasterPendingBytes == 3
        and not(rasterSinceSet)
        and allInvariants
      )
      // Finish keys 2 and 3 and publish cleanly.
      .then(rasterWorkerStart)
      .then(rasterWorkerFinish)
      .then(rasterWorkerStart)
      .then(rasterWorkerFinish)
      .then(rasterPoll(false))
      .expect(
        rasterPendingJobs == 0
        and rasterPendingBytes == 0
        and rasterPublishedCount == 2
        and allInvariants
      )
}
