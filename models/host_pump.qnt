// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host event pump, async UI
 * turns on a dedicated engine thread, cross-turn batch coalescing, held client
 * input replay, sent-message dirty/focus guards, IME composition safety,
 * private turn priority, modal loops, and modal shell dialog lifecycle in
 * `host/src/window/mod.rs`, `host/src/window/input_runtime.rs`, and
 * `host/src/effects.rs` (see `wip/worker-design.md` Section 4.10 & Section 6).
 *
 * Scope & Fidelity Notes:
 * - Pump states: `Idle`, `InFlight` (turn running on the engine thread), and
 *   `Applying` (turn output being applied on the window thread).
 * - Events from any source queue in arrival order (`eventQueue`), with private
 *   turns (`privateCount`) drained first, then `opportunity`, then `eventQueue`,
 *   then queued UI Automation actions (`automationCount`), only from `Idle`.
 * - Coalescing survives across async turns as a batch (`batchOpen`, `unsynced`):
 *   structural turns flush immediately; non-structural turns defer into
 *   `unsynced = true`; `flushBatch` flushes once when the queue empties or the
 *   50 ms batch timer expires (`batchTimedOut` / `MAX_BATCH_TURNS`).
 * - Client input arriving while `InFlight` (or while earlier input remains
 *   held) is removed from the Win32 queue and held in `heldInput` with
 *   per-window mouse-move coalescing. Replay runs only from `Idle` outside
 *   modal loops and pauses immediately if a replayed message starts a turn.
 * - Sent messages cannot be held: native control changes and IME composition
 *   mark controls `nativeDirty` and queue events without starting turns or
 *   touching `treeVersion`; focus changes bump `focusCounter`. On `apply`, the
 *   dirty guard skips controlled writes to `nativeDirty` controls (preserving
 *   `APPLY_PENDING_EDIT` for IME) and skips programmatic focus moves if
 *   `focusCounter` changed since the turn began. A control clears `nativeDirty`
 *   once all pending events reporting its changes have been delivered and
 *   applied (and IME composition is inactive).
 * - Modal loops (`enterModal` / `exitModal`, e.g. title-bar drag or menus)
 *   receive posted completion messages on the pump window; `Applying` prevents
 *   nested apply; held input replay is deferred until `exitModal`.
 * - Bounded small domains (`IDLE_TICKS = 3`, `ASK_IDS = {1, 2, 3}`,
 *   `CONTROL_IDS = {1, 2}`, `WINDOW_IDS = {1, 2}`, `MAX_QUEUE = 6`,
 *   `MAX_HELD = 4`, `MAX_BATCH_TURNS = 3`) keep simulation and bounded model
 *   checking fast while exercising every control-flow interleaving.
 */
module host_pump {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Mirrors `IDLE_TICKS: u8 = 8` (`host/src/window/mod.rs:59`).
  /// Scaled to 3 so short traces cover full idle countdown, disarm, and re-wake.
  pure val IDLE_TICKS: int = 3

  /// Bounded set of service ask identifiers (opcode 32 / opcode 14 cancel).
  pure val ASK_IDS: Set[int] = Set(1, 2, 3)

  /// Bounded opportunity generation numbers (`App.opportunity: Option<u64>`).
  pure val OPP_GENS: Set[int] = Set(1, 2)

  /// Bounded set of native controls tracked for dirty/IME/focus guards.
  pure val CONTROL_IDS: Set[int] = Set(1, 2)

  /// Bounded set of top-level windows for per-window mouse-move coalescing.
  pure val WINDOW_IDS: Set[int] = Set(1, 2)

  /// Bounded capacity for event, private, automation, and dialog queues.
  pure val MAX_QUEUE: int = 6

  /// Bounded capacity for the held client input queue.
  pure val MAX_HELD: int = 4

  /// Maximum consecutive non-structural turns in one open batch before the
  /// 50 ms batch timeout forces a flush.
  pure val MAX_BATCH_TURNS: int = 3

  /// Async pump execution state (Section 4.10):
  /// - `Idle`: no turn running and `APP` not borrowed.
  /// - `InFlight`: one Roc turn is running on the engine thread.
  /// - `Applying`: the completed turn's wire output is being applied on the
  ///   window thread (`APP` borrowed; prevents nested apply).
  type PumpState =
    | Idle
    | InFlight
    | Applying

  /// Outcome of a single Roc turn's wire command batch (`App::apply`).
  /// - `NonStructural`: text/attribute/raster-attachment updates only; deferred
  ///   to `unsynced = true` when `batchOpen` is active.
  /// - `Structural`: child-list mutation, `LISTEN` (opcode 11), or reference
  ///   (opcode 18); always flushes immediately.
  /// - `StructuralWithBindings(n)`: structural/listener turn whose immediate
  ///   `flush` enqueues `n` raster-bind private turns (`rasters.sync`).
  /// - `StructuralExit`: structural turn removing the last mounted window so
  ///   `flush` -> `finish_exit` sets `exited` and `quitPosted`.
  type TurnEffect =
    | NonStructural
    | Structural
    | StructuralWithBindings(int)
    | StructuralExit

  /// Additional host opcode side-effect emitted by a turn's `apply`.
  type TurnHostOp =
    | HostNone
    | HostOpcode29
    | HostStartEffect(int)
    | HostQueueAskDialog(int)
    | HostCancelAsk(int)
    | HostScheduleOpp(int)
    | HostClearOpp(int)

  /// Optional native control target for a controlled write or programmatic
  /// focus move emitted during `apply`.
  type ControlTarget =
    | NoTarget
    | TargetControl(int)

  /// Events queued in arrival order in the host event queue.
  type QueuedEvent =
    | EvUi
    | EvIncoming
    | EvNativeChange(int)
    | EvImeCommit(int)
    | EvFocusChange

  /// Identity of the turn currently `InFlight` or `Applying`.
  type InFlightTurn =
    | NoTurn
    | TurnPrivate
    | TurnOpportunity
    | TurnEvent(QueuedEvent)
    | TurnAutomation

  /// Client input message removed from the Win32 queue and held while
  /// `InFlight` (or queued behind still-held input).
  type HeldInput =
    | HeldKey(int)
    | HeldMouseMove(int)

  /// Modal shell dialog descriptor (`crate::effects::ModalDialog`).
  /// - `AskDialog(id)`: `OpenAsk` / `FolderAsk`, cancellable via opcode 14.
  /// - `ControlDialog`: `Open` / `Folder` / `Save` / `SaveError` (`ask_id() == None`).
  type DialogEntry =
    | AskDialog(int)
    | ControlDialog

  /// Active modal dialog state (`App.dialog_active: bool` + identity).
  type ActiveDialog =
    | NoDialog
    | Active(DialogEntry)

  /// Optional scheduled opportunity (`App.opportunity: Option<u64>`).
  type Opportunity =
    | NoOpportunity
    | SomeOpportunity(int)

  /// Per-control native-dirty and IME composition bookkeeping
  /// (`APPLY_PENDING_EDIT`, `window/mod.rs:2397`).
  type ControlState = {
    pendingReports: int,
    composing: bool,
    deferredWrite: bool,
    applyPendingEdit: bool,
  }

  /// Ghost violation flags asserted false by the safety invariants.
  type ViolationFlags = {
    dialogOpenedWhileExited: bool,
    dialogOpenedWhileBorrowed: bool,
    dialogOpenedWhileInFlight: bool,
    openedCancelledDialog: bool,
    deliveredWhileInFlight: bool,
    automationDrainedWhileBusy: bool,
    inputDispatchedWhileInFlight: bool,
    heldReplayedWhileBusyOrModal: bool,
    doubleApplyViolation: bool,
    nestedApplyViolation: bool,
    treeMutatedOutsideApply: bool,
    wroteToDirtyControl: bool,
    staleFocusApplied: bool,
    imeClobbered: bool,
  }

  /// Witness counters for deterministic scenario assertions.
  type WitnessCounters = {
    replayedInputs: int,
    skippedDirtyWrites: int,
    appliedControlWrites: int,
    skippedStaleFocus: int,
    appliedFocusMoves: int,
    imeReconciled: int,
    nonClientPaints: int,
  }

  // =========================================================================
  // 2. State Variables (grounded in `struct App` & Section 4.10)
  // =========================================================================

  /// Current async pump state (`Idle` / `InFlight` / `Applying`).
  var pumpState: PumpState

  /// Event currently being processed on the engine thread or applied.
  var inFlightTurn: InFlightTurn

  /// Cross-turn coalescing batch open flag (`App.coalescing` generalized).
  var batchOpen: bool

  /// Number of deferred non-structural turns accumulated in the open batch.
  var batchTurns: int

  /// True once the 50 ms batch timer has expired for the currently open batch.
  var batchTimedOut: bool

  /// `App.unsynced: bool` (`window/mod.rs:102`)
  var unsynced: bool

  /// `App.pump_armed: bool` (`window/mod.rs:103`)
  var pumpArmed: bool

  /// `App.idle_ticks: u8` (`window/mod.rs:104`)
  var idleTicks: int

  /// Host arrival-order event queue (`EvUi`, `EvIncoming`, `EvNativeChange`,
  /// `EvImeCommit`, `EvFocusChange`).
  var eventQueue: List[QueuedEvent]

  /// `App.private: VecDeque<Event>` length (`window/mod.rs:90`), drained first.
  var privateCount: int

  /// `App.automation_actions` length (`window/mod.rs:1390`), drained only at `Idle`.
  var automationCount: int

  /// `App.opportunity: Option<u64>` (`window/mod.rs:91`)
  var opportunity: Opportunity

  /// Held client input queue during `InFlight` (per-window mouse moves coalesced).
  var heldInput: List[HeldInput]

  /// Per-control native-dirty & IME composition state.
  var controls: int -> ControlState

  /// Monotonic focus/activation counter bumped by sent focus messages.
  var focusCounter: int

  /// Snapshot of `focusCounter` captured when the current turn began.
  var turnStartFocusCounter: int

  /// Applied native UI tree version (mutated exclusively inside `apply`).
  var treeVersion: int

  /// Whether the window thread is inside a system modal loop (title-bar drag,
  /// menu loop), tracked via `WM_ENTERSIZEMOVE`/`WM_ENTERMENULOOP`.
  var inModal: bool

  /// `App.effects` live flights/timers (`effects.rs:533,539`, `!effects.idle()`).
  var activeEffects: Set[int]

  /// `Effects.completed` answers finished off-thread, awaiting `Effects::poll()`.
  var completedEffects: Set[int]

  /// `App.rasters` worker busy (`!rasters.ready()`, `window/mod.rs:293`).
  var rastersPending: bool

  /// Finished raster batch waiting for `rasters.poll()` + `publish_rasters()`.
  var rastersReadyToPublish: bool

  /// `App.dialogs: VecDeque<ModalDialog>` (`window/mod.rs:83`).
  var dialogs: List[DialogEntry]

  /// `App.dialog_active: bool` + active dialog identity (`window/mod.rs:84`).
  var activeDialog: ActiveDialog

  /// Whether a `PostMessageW(pump, DIALOG_EVENTS, 0, 0)` message is queued.
  var dialogMsgPending: bool

  /// Ask ids cancelled by opcode 14 (`window/mod.rs:340-344`).
  var cancelledAsks: Set[int]

  /// Ask ids already allocated (engine allocates fresh ids per service ask).
  var usedAskIds: Set[int]

  /// `App.surface.exited()` (`window/mod.rs:695`).
  var exited: bool

  /// `App.quit_posted: bool` (`window/mod.rs:86,699`).
  var quitPosted: bool

  // --- Ghost / Specification Observers for Invariants & Witnesses ----------

  /// Total Roc turns started (`Op::RocTurn`, initial mount = 1).
  var turnCount: int

  /// Total Roc turn outputs applied (initial mount = 1).
  var appliedTurnCount: int

  /// Whether the most recently started turn's output has been applied.
  var turnOutputApplied: bool

  /// Active `apply` nesting depth (0 outside `Applying`, 1 inside `Applying`).
  var applyDepth: int

  /// Total native flushes executed (`Op::SurfaceSync`, initial mount = 1).
  var flushCount: int

  /// Snapshot of `turnCount` when `exited` became true.
  var turnCountAtExit: int

  /// Total modal shell dialogs opened (`dialog.run()`).
  var dialogOpens: int

  /// Snapshot of `dialogOpens` when `exited` became true.
  var dialogOpensAtExit: int

  /// High-water mark of concurrently open modal dialogs.
  var maxConcurrentDialogs: int

  /// True iff the most recent turn or sync was structural/listener/reference.
  var lastTurnStructural: bool

  /// Ghost violation flags.
  var violations: ViolationFlags

  /// Witness counters.
  var counters: WitnessCounters

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  pure val initControlState: ControlState = {
    pendingReports: 0,
    composing: false,
    deferredWrite: false,
    applyPendingEdit: false,
  }

  pure val initViolations: ViolationFlags = {
    dialogOpenedWhileExited: false,
    dialogOpenedWhileBorrowed: false,
    dialogOpenedWhileInFlight: false,
    openedCancelledDialog: false,
    deliveredWhileInFlight: false,
    automationDrainedWhileBusy: false,
    inputDispatchedWhileInFlight: false,
    heldReplayedWhileBusyOrModal: false,
    doubleApplyViolation: false,
    nestedApplyViolation: false,
    treeMutatedOutsideApply: false,
    wroteToDirtyControl: false,
    staleFocusApplied: false,
    imeClobbered: false,
  }

  pure val initCounters: WitnessCounters = {
    replayedInputs: 0,
    skippedDirtyWrites: 0,
    appliedControlWrites: 0,
    skippedStaleFocus: 0,
    appliedFocusMoves: 0,
    imeReconciled: 0,
    nonClientPaints: 0,
  }

  /// Whether control `c` is currently `nativeDirty` (has an unapplied native
  /// change/IME commit event or an active IME composition).
  pure def isControlDirty(cs: ControlState): bool =
    cs.pendingReports > 0 or cs.composing

  /// Mirrors `ModalDialog::ask_id` (`host/src/effects.rs:296`).
  pure def isAskId(entry: DialogEntry, id: int): bool =
    match entry {
      | AskDialog(askId) => askId == id
      | ControlDialog => false
    }

  /// Whether a dialog entry carries a valid ask identifier.
  pure def validDialogEntry(entry: DialogEntry): bool =
    match entry {
      | AskDialog(id) => id.in(ASK_IDS)
      | ControlDialog => true
    }

  /// Mirrors `self.dialogs.retain(|d| d.ask_id() != Some(id))` (`window/mod.rs:343`).
  pure def retainOtherDialogs(q: List[DialogEntry], id: int): List[DialogEntry] =
    q.select(d => not(isAskId(d, id)))

  /// Whether a dialog entry refers to an ask already cancelled via opcode 14.
  pure def isEntryCancelled(entry: DialogEntry, cancelled: Set[int]): bool =
    match entry {
      | AskDialog(id) => id.in(cancelled)
      | ControlDialog => false
    }

  /// Whether the active modal dialog refers to a cancelled ask.
  pure def isActiveCancelled(active: ActiveDialog, cancelled: Set[int]): bool =
    match active {
      | Active(entry) => isEntryCancelled(entry, cancelled)
      | NoDialog => false
    }

  /// Whether a queued event reports a native change or IME commit for control `c`.
  pure def eventReportsControl(ev: QueuedEvent, c: int): bool =
    match ev {
      | EvNativeChange(cid) => cid == c
      | EvImeCommit(cid) => cid == c
      | _ => false
    }

  /// Whether the in-flight turn reports a native change or IME commit for `c`.
  pure def turnReportsControl(t: InFlightTurn, c: int): bool =
    match t {
      | TurnEvent(ev) => eventReportsControl(ev, c)
      | _ => false
    }

  /// Exact count of queued and in-flight events reporting control `c`.
  pure def countPendingReports(
    q: List[QueuedEvent],
    t: InFlightTurn,
    c: int
  ): int =
    q.foldl(0, (acc, ev) => if (eventReportsControl(ev, c)) acc + 1 else acc)
      + (if (turnReportsControl(t, c)) 1 else 0)

  /// Appends `msg` to the held input queue, coalescing mouse moves per window.
  pure def pushHeldInput(q: List[HeldInput], msg: HeldInput): List[HeldInput] =
    match msg {
      | HeldMouseMove(w) =>
          q.select(m => m != HeldMouseMove(w)).append(HeldMouseMove(w))
      | HeldKey(_) =>
          q.append(msg)
    }

  /// Appends `n` (in `0..3`) `EvIncoming` entries to `eventQueue`.
  pure def appendIncoming(q: List[QueuedEvent], n: int): List[QueuedEvent] =
    if (n <= 0) q
    else if (n == 1) q.append(EvIncoming)
    else if (n == 2) q.append(EvIncoming).append(EvIncoming)
    else q.append(EvIncoming).append(EvIncoming).append(EvIncoming)

  /// Validates a queued event's control id domain.
  pure def validQueuedEvent(ev: QueuedEvent): bool =
    match ev {
      | EvNativeChange(c) => c.in(CONTROL_IDS)
      | EvImeCommit(c) => c.in(CONTROL_IDS)
      | _ => true
    }

  /// Validates a held input's window/control id domain.
  pure def validHeldInput(msg: HeldInput): bool =
    match msg {
      | HeldMouseMove(w) => w.in(WINDOW_IDS)
      | HeldKey(c) => c.in(CONTROL_IDS)
    }

  /// Mirrors `App::apply` structural check (`window/mod.rs:465-466`).
  pure def isStructuralEffect(eff: TurnEffect): bool =
    match eff {
      | NonStructural => false
      | Structural => true
      | StructuralWithBindings(_) => true
      | StructuralExit => true
    }

  /// Number of raster-binding private turns produced by a flush.
  pure def bindingsFromEffect(eff: TurnEffect): int =
    match eff {
      | StructuralWithBindings(n) => n
      | _ => 0
    }

  /// Whether a turn effect unmounts the last window.
  pure def exitsFromEffect(eff: TurnEffect): bool =
    match eff {
      | StructuralExit => true
      | _ => false
    }

  /// Saturating idle-tick increment (`idle_ticks.saturating_add(1)`).
  pure def satIncIdle(ticks: int): int =
    if (ticks < IDLE_TICKS) ticks + 1 else IDLE_TICKS

  /// Whether any control has a posted `APPLY_PENDING_EDIT` reconciliation pending.
  val hasPendingImeEdit: bool =
    CONTROL_IDS.exists(c => controls.get(c).applyPendingEdit)

  /// Whether any deliverable turn work is queued.
  val hasQueuedTurnWork: bool = or {
    privateCount > 0,
    opportunity != NoOpportunity,
    eventQueue.length() > 0,
    automationCount > 0,
  }

  /// Whether a queued modal shell dialog is waiting with no active modal dialog.
  val hasRunnableDialog: bool =
    dialogs.length() > 0 and activeDialog == NoDialog

  /// Mirrors `App::busy` extended for async UI turns and held input.
  val isBusy: bool = or {
    pumpState != Idle,
    batchOpen,
    unsynced,
    activeEffects.size() > 0,
    rastersPending,
    rastersReadyToPublish,
    hasQueuedTurnWork,
    heldInput.length() > 0,
    hasPendingImeEdit,
  }

  /// All work requiring future host progress while the app is alive.
  val hasPendingWork: bool = or {
    isBusy,
    hasRunnableDialog,
  }

  /// Whether the window thread is inside any system modal loop (drag/menu or
  /// modal shell dialog).
  val inAnyModal: bool =
    inModal or activeDialog != NoDialog

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Mirrors `App::start` after initial mount (`host/src/window/mod.rs:113-167`).
  action init: bool = all {
    pumpState' = Idle,
    inFlightTurn' = NoTurn,
    batchOpen' = false,
    batchTurns' = 0,
    batchTimedOut' = false,
    unsynced' = false,
    pumpArmed' = true,
    idleTicks' = 0,
    eventQueue' = List(),
    privateCount' = 0,
    automationCount' = 0,
    opportunity' = NoOpportunity,
    heldInput' = List(),
    controls' = CONTROL_IDS.mapBy(_ => initControlState),
    focusCounter' = 0,
    turnStartFocusCounter' = 0,
    treeVersion' = 1,
    inModal' = false,
    activeEffects' = Set(),
    completedEffects' = Set(),
    rastersPending' = false,
    rastersReadyToPublish' = false,
    dialogs' = List(),
    activeDialog' = NoDialog,
    dialogMsgPending' = false,
    cancelledAsks' = Set(),
    usedAskIds' = Set(),
    exited' = false,
    quitPosted' = false,
    turnCount' = 1,
    appliedTurnCount' = 1,
    turnOutputApplied' = true,
    applyDepth' = 0,
    flushCount' = 1,
    turnCountAtExit' = 0,
    dialogOpens' = 0,
    dialogOpensAtExit' = 0,
    maxConcurrentDialogs' = 0,
    lastTurnStructural' = false,
    violations' = initViolations,
    counters' = initCounters,
  }

  // --- 4a. Async Turn Lifecycle (`beginTurn`, `completionArrives`, `apply`, `flushBatch`) ---

  /// Pump starts one async Roc turn on the engine thread from `Idle`.
  /// Priority: private turns (`drain_private`) before `opportunity`, then
  /// arrival-order `eventQueue`, then queued UI Automation actions.
  /// If `batchOpen` is false and `openBatch` is true, opens a coalescing batch.
  action beginTurn(openBatch: bool): bool = all {
    pumpState == Idle,
    not(exited),
    hasQueuedTurnWork,
    not(batchOpen) or (batchTurns < MAX_BATCH_TURNS and not(batchTimedOut)),
    val nextTurn =
      if (privateCount > 0) TurnPrivate
      else if (opportunity != NoOpportunity) TurnOpportunity
      else if (eventQueue.length() > 0) TurnEvent(eventQueue.head())
      else TurnAutomation
    val nextPrivate =
      if (privateCount > 0) privateCount - 1 else privateCount
    val nextOpp =
      if (privateCount == 0 and opportunity != NoOpportunity) NoOpportunity
      else opportunity
    val nextQueue =
      if (privateCount == 0 and opportunity == NoOpportunity and eventQueue.length() > 0)
        eventQueue.tail()
      else eventQueue
    val nextAuto =
      if (privateCount == 0 and opportunity == NoOpportunity and eventQueue.length() == 0)
        automationCount - 1
      else automationCount
    all {
      pumpState' = InFlight,
      inFlightTurn' = nextTurn,
      privateCount' = nextPrivate,
      opportunity' = nextOpp,
      eventQueue' = nextQueue,
      automationCount' = nextAuto,
      batchOpen' = if (batchOpen) true else openBatch,
      batchTurns' = if (batchOpen) batchTurns else 0,
      batchTimedOut' = if (batchOpen) batchTimedOut else false,
      turnStartFocusCounter' = focusCounter,
      turnCount' = turnCount + 1,
      turnOutputApplied' = false,
      pumpArmed' = true,
      idleTicks' = 0,
      // Unchanged
      unsynced' = unsynced,
      heldInput' = heldInput,
      controls' = controls,
      focusCounter' = focusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      appliedTurnCount' = appliedTurnCount,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// Posted completion message arrives at the pump window (allowed both in the
  /// main loop and inside a modal loop `inModal` or `activeDialog != NoDialog`).
  /// Transitions `InFlight -> Applying`; `Applying` prevents any nested apply.
  action completionArrives: bool = all {
    pumpState == InFlight,
    not(exited),
    not(turnOutputApplied),
    applyDepth == 0,
    pumpState' = Applying,
    applyDepth' = applyDepth + 1,
    // Unchanged
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Applies the completed turn's output on the window thread (`Applying -> Idle`).
  /// - Bumps `treeVersion` (the ONLY action that mutates `treeVersion`).
  /// - Enforces the dirty guard on `writeCtrl` (skipping controlled writes to
  ///   `nativeDirty` controls and recording `deferredWrite` for active IME).
  /// - Enforces the focus counter guard on `focusMove`.
  /// - Clears one pending report for any control reported by `inFlightTurn`
  ///   (so the control stops being dirty once all its reporting events apply).
  /// - Flushes immediately on structural changes or when no batch is open;
  ///   defers non-structural turns to `unsynced = true` when `batchOpen`.
  action apply(
    eff: TurnEffect,
    hostOp: TurnHostOp,
    writeCtrl: ControlTarget,
    focusMove: ControlTarget
  ): bool = {
    val structural = isStructuralEffect(eff)
    val shouldDefer = batchOpen and not(structural)
    val addedBindings = if (shouldDefer) 0 else bindingsFromEffect(eff)
    val addedOpcode29 = match hostOp { | HostOpcode29 => 1 | _ => 0 }
    val causesExit = not(shouldDefer) and exitsFromEffect(eff)
    val hostOpValid = match hostOp {
      | HostNone => true
      | HostOpcode29 => privateCount + addedBindings + 1 <= MAX_QUEUE
      | HostStartEffect(id) => id.in(ASK_IDS) and not(id.in(usedAskIds))
      | HostQueueAskDialog(id) =>
          id.in(ASK_IDS) and not(id.in(usedAskIds)) and dialogs.length() < MAX_QUEUE
      | HostCancelAsk(id) => id.in(usedAskIds) and not(id.in(cancelledAsks))
      | HostScheduleOpp(g) => g.in(OPP_GENS)
      | HostClearOpp(g) => g.in(OPP_GENS)
    }
    val writeValid = match writeCtrl {
      | NoTarget => true
      | TargetControl(c) => c.in(CONTROL_IDS)
    }
    val focusValid = match focusMove {
      | NoTarget => true
      | TargetControl(c) => c.in(CONTROL_IDS)
    }
    // Evaluate dirty guard against pre-clear control state.
    val writeSkipped = match writeCtrl {
      | NoTarget => false
      | TargetControl(c) => isControlDirty(controls.get(c))
    }
    val writeLanded = match writeCtrl {
      | NoTarget => false
      | TargetControl(c) => not(isControlDirty(controls.get(c)))
    }
    // Evaluate focus counter guard.
    val focusSkipped = match focusMove {
      | NoTarget => false
      | TargetControl(_) => focusCounter != turnStartFocusCounter
    }
    val focusLanded = match focusMove {
      | NoTarget => false
      | TargetControl(_) => focusCounter == turnStartFocusCounter
    }
    // Update per-control state: record deferredWrite if IME composing blocked a
    // write, and decrement pendingReports for the control reported by this turn.
    val nextControls = CONTROL_IDS.mapBy(c => {
      val cs = controls.get(c)
      val writeHitComposing =
        (writeCtrl == TargetControl(c)) and cs.composing
      val decReport =
        if (turnReportsControl(inFlightTurn, c) and cs.pendingReports > 0) 1 else 0
      {
        pendingReports: cs.pendingReports - decReport,
        composing: cs.composing,
        deferredWrite: cs.deferredWrite or writeHitComposing,
        applyPendingEdit: cs.applyPendingEdit,
      }
    })
    val nextPrivate = privateCount + addedBindings + addedOpcode29
    val nextOpp = match hostOp {
      | HostScheduleOpp(g) => SomeOpportunity(g)
      | HostClearOpp(g) =>
          if (opportunity == SomeOpportunity(g)) NoOpportunity else opportunity
      | _ => opportunity
    }
    val nextActiveEffects = match hostOp {
      | HostStartEffect(id) => activeEffects.union(Set(id))
      | HostCancelAsk(id) => activeEffects.exclude(Set(id))
      | _ => activeEffects
    }
    val nextCompletedEffects = match hostOp {
      | HostCancelAsk(id) => completedEffects.exclude(Set(id))
      | _ => completedEffects
    }
    val nextDialogs =
      if (causesExit) List()
      else match hostOp {
        | HostQueueAskDialog(id) => dialogs.append(AskDialog(id))
        | HostCancelAsk(id) => retainOtherDialogs(dialogs, id)
        | _ => dialogs
      }
    val nextDialogMsgPending =
      if (causesExit) dialogMsgPending
      else match hostOp {
        | HostQueueAskDialog(_) =>
            if (activeDialog == NoDialog) true else dialogMsgPending
        | _ => dialogMsgPending
      }
    val nextCancelledAsks = match hostOp {
      | HostCancelAsk(id) => cancelledAsks.union(Set(id))
      | _ => cancelledAsks
    }
    val nextUsedAskIds = match hostOp {
      | HostStartEffect(id) => usedAskIds.union(Set(id))
      | HostQueueAskDialog(id) => usedAskIds.union(Set(id))
      | _ => usedAskIds
    }
    // If a non-batched flush produced private turns (raster bindings or opcode 29),
    // open a coalescing batch so those private turns coalesce just like `drain_private`.
    val openBatchForPrivate =
      not(causesExit) and not(batchOpen) and nextPrivate > 0
    val nextBatchOpen =
      if (causesExit) false
      else if (batchOpen) true
      else openBatchForPrivate
    val nextBatchTurns =
      if (causesExit) 0
      else if (shouldDefer) batchTurns + 1
      else 0
    val nextBatchTimedOut =
      if (causesExit) false
      else if (shouldDefer) batchTimedOut
      else false
    all {
      pumpState == Applying,
      not(exited),
      not(turnOutputApplied),
      applyDepth == 1,
      privateCount + addedBindings <= MAX_QUEUE,
      hostOpValid,
      writeValid,
      focusValid,
      // Core state transitions
      pumpState' = Idle,
      inFlightTurn' = NoTurn,
      applyDepth' = applyDepth - 1,
      appliedTurnCount' = appliedTurnCount + 1,
      turnOutputApplied' = true,
      treeVersion' = treeVersion + 1,
      controls' = nextControls,
      batchOpen' = nextBatchOpen,
      batchTurns' = nextBatchTurns,
      batchTimedOut' = nextBatchTimedOut,
      unsynced' = if (causesExit) false else if (shouldDefer) true else false,
      flushCount' = if (shouldDefer) flushCount else flushCount + 1,
      lastTurnStructural' = structural,
      pumpArmed' = true,
      idleTicks' = 0,
      privateCount' = nextPrivate,
      opportunity' = nextOpp,
      activeEffects' = nextActiveEffects,
      completedEffects' = nextCompletedEffects,
      dialogs' = nextDialogs,
      dialogMsgPending' = nextDialogMsgPending,
      cancelledAsks' = nextCancelledAsks,
      usedAskIds' = nextUsedAskIds,
      exited' = causesExit,
      quitPosted' = if (causesExit) true else quitPosted,
      turnCountAtExit' = if (causesExit) turnCount else turnCountAtExit,
      dialogOpensAtExit' = if (causesExit) dialogOpens else dialogOpensAtExit,
      counters' = {
        ...counters,
        skippedDirtyWrites:
          if (writeSkipped) counters.skippedDirtyWrites + 1
          else counters.skippedDirtyWrites,
        appliedControlWrites:
          if (writeLanded) counters.appliedControlWrites + 1
          else counters.appliedControlWrites,
        skippedStaleFocus:
          if (focusSkipped) counters.skippedStaleFocus + 1
          else counters.skippedStaleFocus,
        appliedFocusMoves:
          if (focusLanded) counters.appliedFocusMoves + 1
          else counters.appliedFocusMoves,
      },
      // Unchanged
      eventQueue' = eventQueue,
      automationCount' = automationCount,
      heldInput' = heldInput,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      inModal' = inModal,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      activeDialog' = activeDialog,
      turnCount' = turnCount,
      dialogOpens' = dialogOpens,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      violations' = violations,
    }
  }

  /// The 50 ms batch timer expires while a coalescing batch is open, forcing
  /// `flushBatch` before another turn can start in the same batch.
  action batchTimerExpire: bool = all {
    batchOpen,
    not(batchTimedOut),
    not(exited),
    pumpState != Applying,
    batchTimedOut' = true,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Flushes once (if `unsynced`) and closes the open coalescing batch when
  /// the event queue is empty OR the 50 ms batch timer has expired.
  /// May enqueue a background raster job (`rastersPending = true`) on flush.
  action flushBatch(enqueuesRasterJob: bool): bool = all {
    pumpState == Idle,
    batchOpen,
    not(exited),
    not(hasQueuedTurnWork) or batchTimedOut or batchTurns >= MAX_BATCH_TURNS,
    val doFlush = unsynced and not(exited)
    all {
      batchOpen' = false,
      batchTurns' = 0,
      batchTimedOut' = false,
      unsynced' = if (doFlush) false else unsynced,
      flushCount' = if (doFlush) flushCount + 1 else flushCount,
      lastTurnStructural' = if (doFlush) false else lastTurnStructural,
      rastersPending' =
        if (doFlush and enqueuesRasterJob) true else rastersPending,
      pumpArmed' = if (doFlush and enqueuesRasterJob) true else pumpArmed,
      idleTicks' = if (doFlush and enqueuesRasterJob) 0 else idleTicks,
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      eventQueue' = eventQueue,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      controls' = controls,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      violations' = violations,
      counters' = counters,
    }
  }

  // --- 4b. Message Removal, Held Input Replay & Non-Client Dispatch --------

  /// Window loop removes a client input message (`removeMessage`: hold or dispatch).
  /// - While `InFlight` or while earlier input remains in `heldInput`, the
  ///   message is held (untranslated and undispatched) with per-window mouse
  ///   move coalescing.
  /// - When `Idle` with empty `heldInput` (and outside modal loops), dispatches
  ///   to the control and enqueues `EvUi` in arrival order.
  action removeClientInput(msg: HeldInput): bool = {
    val shouldHold = (pumpState == InFlight) or (heldInput.length() > 0)
    val nextHeld = pushHeldInput(heldInput, msg)
    all {
      pumpState != Applying,
      not(inAnyModal),
      not(exited),
      validHeldInput(msg),
      if (shouldHold) {
        all {
          nextHeld.length() <= MAX_HELD,
          heldInput' = nextHeld,
          eventQueue' = eventQueue,
          pumpArmed' = true,
          idleTicks' = 0,
        }
      } else {
        all {
          eventQueue.length() < MAX_QUEUE,
          heldInput' = heldInput,
          eventQueue' = eventQueue.append(EvUi),
          pumpArmed' = true,
          idleTicks' = 0,
        }
      },
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      controls' = controls,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// Window loop removes and dispatches a paint / non-client / tooltip / cursor
  /// message while `Idle` or `InFlight` (never modifying `treeVersion` or
  /// starting a Roc turn).
  action removeNonClientOrPaint: bool = all {
    pumpState != Applying,
    not(exited),
    counters' = { ...counters, nonClientPaints: counters.nonClientPaints + 1 },
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
  }

  /// Non-client / window lifecycle event (size, DPI, theme, close request)
  /// queued in arrival order without starting a turn or mutating `treeVersion`.
  action enqueueUiEvent: bool = all {
    pumpState != Applying,
    not(exited),
    eventQueue.length() < MAX_QUEUE,
    eventQueue' = eventQueue.append(EvUi),
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Replays the oldest held client input message from `Idle` outside modal
  /// loops. If `startsTurn` is true, dispatches it and transitions immediately
  /// to `InFlight` (preserving arrival order), pausing further replay so the
  /// rest stay held and any new input queues behind them.
  action replayHeld(startsTurn: bool): bool = {
    val qWithUi = eventQueue.append(EvUi)
    val nextTurn =
      if (privateCount > 0) TurnPrivate
      else if (opportunity != NoOpportunity) TurnOpportunity
      else TurnEvent(qWithUi.head())
    val nextPrivate =
      if (privateCount > 0) privateCount - 1 else privateCount
    val nextOpp =
      if (privateCount == 0 and opportunity != NoOpportunity) NoOpportunity
      else opportunity
    val nextQueue =
      if (privateCount == 0 and opportunity == NoOpportunity) qWithUi.tail()
      else qWithUi
    all {
      pumpState == Idle,
      not(inAnyModal),
      not(exited),
      heldInput.length() > 0,
      if (startsTurn) {
        all {
          not(batchOpen) or (batchTurns < MAX_BATCH_TURNS and not(batchTimedOut)),
          (privateCount > 0 or opportunity != NoOpportunity) implies (eventQueue.length() < MAX_QUEUE),
          heldInput' = heldInput.tail(),
          pumpState' = InFlight,
          inFlightTurn' = nextTurn,
          privateCount' = nextPrivate,
          opportunity' = nextOpp,
          eventQueue' = nextQueue,
          turnStartFocusCounter' = focusCounter,
          turnCount' = turnCount + 1,
          turnOutputApplied' = false,
          pumpArmed' = true,
          idleTicks' = 0,
          counters' = { ...counters, replayedInputs: counters.replayedInputs + 1 },
        }
      } else {
        all {
          heldInput' = heldInput.tail(),
          pumpState' = pumpState,
          inFlightTurn' = inFlightTurn,
          privateCount' = privateCount,
          opportunity' = opportunity,
          eventQueue' = eventQueue,
          turnStartFocusCounter' = turnStartFocusCounter,
          turnCount' = turnCount,
          turnOutputApplied' = turnOutputApplied,
          pumpArmed' = pumpArmed,
          idleTicks' = idleTicks,
          counters' = { ...counters, replayedInputs: counters.replayedInputs + 1 },
        }
      },
      // Unchanged
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      automationCount' = automationCount,
      controls' = controls,
      focusCounter' = focusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      appliedTurnCount' = appliedTurnCount,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
    }
  }

  // --- 4c. Sent Messages & Automation Actions (Section 4.10) ---------------

  /// Sent native control notification (text, selection, scroll, check) arriving
  /// while `Idle` or `InFlight`: marks control `c` `nativeDirty` and queues
  /// `EvNativeChange(c)`, never starting a turn or touching `treeVersion`.
  action sentNativeChange(c: int): bool = all {
    pumpState != Applying,
    not(exited),
    c.in(CONTROL_IDS),
    eventQueue.length() < MAX_QUEUE,
    controls.get(c).pendingReports < MAX_QUEUE,
    val cs = controls.get(c)
    all {
      controls' = controls.set(c, { ...cs, pendingReports: cs.pendingReports + 1 }),
      eventQueue' = eventQueue.append(EvNativeChange(c)),
      pumpArmed' = true,
      idleTicks' = 0,
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// Sent `WM_IME_STARTCOMPOSITION` on control `c`: marks `composing = true`
  /// (making `c` `nativeDirty`) without starting a turn or touching the tree.
  action sentImeStart(c: int): bool = all {
    pumpState != Applying,
    not(exited),
    c.in(CONTROL_IDS),
    not(controls.get(c).composing),
    val cs = controls.get(c)
    all {
      controls' = controls.set(c, {
        ...cs,
        composing: true,
        applyPendingEdit: false,
      }),
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      pumpArmed' = pumpArmed,
      idleTicks' = idleTicks,
      eventQueue' = eventQueue,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// Sent `WM_IME_ENDCOMPOSITION` on control `c`: ends composition, posts
  /// `APPLY_PENDING_EDIT` if a controlled write was deferred during composition,
  /// and queues `EvImeCommit(c)` (keeping `c` dirty until that turn applies).
  action sentImeEnd(c: int): bool = all {
    pumpState != Applying,
    not(exited),
    c.in(CONTROL_IDS),
    controls.get(c).composing,
    eventQueue.length() < MAX_QUEUE,
    controls.get(c).pendingReports < MAX_QUEUE,
    val cs = controls.get(c)
    all {
      controls' = controls.set(c, {
        pendingReports: cs.pendingReports + 1,
        composing: false,
        deferredWrite: cs.deferredWrite,
        applyPendingEdit: cs.deferredWrite,
      }),
      eventQueue' = eventQueue.append(EvImeCommit(c)),
      pumpArmed' = true,
      idleTicks' = 0,
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// Posted `APPLY_PENDING_EDIT` (`window/mod.rs:2397`) reconciles a deferred
  /// edit write only at `Idle` once composition ended and `c` is no longer dirty.
  action applyPendingEdit(c: int): bool = all {
    pumpState == Idle,
    not(exited),
    c.in(CONTROL_IDS),
    controls.get(c).applyPendingEdit,
    not(isControlDirty(controls.get(c))),
    val cs = controls.get(c)
    all {
      controls' = controls.set(c, {
        ...cs,
        deferredWrite: false,
        applyPendingEdit: false,
      }),
      counters' = { ...counters, imeReconciled: counters.imeReconciled + 1 },
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      pumpArmed' = pumpArmed,
      idleTicks' = idleTicks,
      eventQueue' = eventQueue,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
    }
  }

  /// Sent focus/activation message: bumps `focusCounter` and queues
  /// `EvFocusChange`, never starting a turn or mutating `treeVersion`.
  action sentFocusChange: bool = all {
    pumpState != Applying,
    not(exited),
    eventQueue.length() < MAX_QUEUE,
    focusCounter' = focusCounter + 1,
    eventQueue' = eventQueue.append(EvFocusChange),
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// UI Automation action (invoke, set value, select) arrives via sent message:
  /// queued in `automation_actions` (`window/mod.rs:1390`) and never drained
  /// until `Idle`.
  action automationAction: bool = all {
    pumpState != Applying,
    not(exited),
    automationCount < MAX_QUEUE,
    automationCount' = automationCount + 1,
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  // --- 4d. Background Worker Completions & Pump Timer (`App::poll`) --------

  /// Off-thread effect worker finishes (`host/src/effects.rs:946-951`):
  /// records completion in `completedEffects` and posts `WAKE_PUMP`.
  action effectWorkerComplete(id: int): bool = all {
    pumpState != Applying,
    not(exited),
    id.in(activeEffects),
    not(id.in(completedEffects)),
    completedEffects' = completedEffects.union(Set(id)),
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Background raster worker finishes a batch (`raster_bridge.rs`), marking
  /// images ready for `publish_rasters` and waking the pump (`WAKE_PUMP`).
  action rasterWorkerReady: bool = all {
    pumpState != Applying,
    not(exited),
    rastersPending,
    rastersPending' = false,
    rastersReadyToPublish' = true,
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// `WM_TIMER` (`PUMP`) collects completed background effects into `eventQueue`
  /// and publishes ready rasters (`effects.poll()` + `publish_rasters()`).
  /// Allowed while `Idle` or `InFlight` (window thread accepts worker
  /// completions into the event queue while a turn is in flight, Section 4.10;
  /// raster publish only at `Idle` so tree/surface isn't touched mid-turn).
  action pollCollectCompletions: bool = {
    val canPublishRasters = rastersReadyToPublish and (pumpState == Idle)
    val nDone = completedEffects.size()
    all {
      pumpArmed,
      pumpState != Applying,
      not(exited),
      not(dialogMsgPending),
      nDone > 0 or canPublishRasters,
      eventQueue.length() + nDone <= MAX_QUEUE,
      eventQueue' = appendIncoming(eventQueue, nDone),
      activeEffects' = activeEffects.exclude(completedEffects),
      completedEffects' = Set(),
      rastersReadyToPublish' = if (canPublishRasters) false else rastersReadyToPublish,
      unsynced' = if (canPublishRasters) true else unsynced,
      batchOpen' = if (canPublishRasters) true else batchOpen,
      lastTurnStructural' = if (canPublishRasters) false else lastTurnStructural,
      idleTicks' = 0,
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      pumpArmed' = pumpArmed,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      controls' = controls,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      rastersPending' = rastersPending,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      violations' = violations,
      counters' = counters,
    }
  }

  /// `WM_TIMER` (`PUMP`) idle settlement (`App::settle_pump`, `window/mod.rs:302-313`):
  /// increments `idleTicks` when completely idle and disarms the pump timer once
  /// `idleTicks >= IDLE_TICKS`; resets `idleTicks` to 0 whenever `isBusy`.
  action pumpIdleTick: bool = {
    val nextIdle = if (isBusy) 0 else satIncIdle(idleTicks)
    val disarm = not(isBusy) and pumpArmed and nextIdle >= IDLE_TICKS
    all {
      pumpArmed,
      pumpState == Idle,
      not(exited),
      not(dialogMsgPending),
      completedEffects.size() == 0,
      not(rastersReadyToPublish),
      idleTicks' = nextIdle,
      pumpArmed' = if (disarm) false else pumpArmed,
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      eventQueue' = eventQueue,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      controls' = controls,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      violations' = violations,
      counters' = counters,
    }
  }

  /// `App::poll` early exit when `self.exited()` is true (`window/mod.rs:215`).
  action pollAfterExit: bool = all {
    exited,
    pumpState == Idle,
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  // --- 4e. System Modal Loops (`enterModal` / `exitModal`) & Modal Dialogs ---

  /// Enters a Win32 modal loop (e.g. title-bar drag or system menu) from
  /// non-client dispatch, with `APP` not borrowed (`pumpState != Applying`).
  action enterModal: bool = all {
    not(inModal),
    pumpState != Applying,
    not(exited),
    inModal' = true,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Exits the Win32 modal loop; held input replay may resume when `Idle`.
  action exitModal: bool = all {
    inModal,
    pumpState != Applying,
    inModal' = false,
    pumpArmed' = if (not(exited) and heldInput.length() > 0) true else pumpArmed,
    idleTicks' = if (not(exited) and heldInput.length() > 0) 0 else idleTicks,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// Native `FileButton` / `FolderButton` click (`window/mod.rs:808-848`):
  /// queues a non-ask `ControlDialog` from `Idle` (never while `InFlight`).
  action uiClickPickerButton: bool = all {
    pumpState == Idle,
    not(inAnyModal),
    heldInput.length() == 0,
    not(exited),
    dialogs.length() < MAX_QUEUE,
    dialogs' = dialogs.append(ControlDialog),
    dialogMsgPending' = if (activeDialog == NoDialog) true else dialogMsgPending,
    pumpArmed' = true,
    idleTicks' = 0,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    activeDialog' = activeDialog,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  /// `window_proc(DIALOG_EVENTS)` -> `run_queued_dialogs` (`window/mod.rs`):
  /// runs only at `Idle` outside `inModal` (never while `InFlight` or `Applying`).
  /// Discards queued dialogs on `exited`; otherwise pops and opens the front one.
  action openQueuedDialog: bool = all {
    pumpState == Idle,
    not(inModal),
    activeDialog == NoDialog,
    dialogMsgPending,
    if (exited or dialogs.length() == 0) {
      all {
        dialogs' = if (exited) List() else dialogs,
        activeDialog' = NoDialog,
        dialogMsgPending' = false,
        dialogOpens' = dialogOpens,
        maxConcurrentDialogs' = maxConcurrentDialogs,
        violations' = violations,
      }
    } else {
      val nextDialog = dialogs.head()
      val isCancelled = isEntryCancelled(nextDialog, cancelledAsks)
      all {
        dialogs' = dialogs.tail(),
        activeDialog' = Active(nextDialog),
        dialogMsgPending' = false,
        dialogOpens' = dialogOpens + 1,
        maxConcurrentDialogs' = if (maxConcurrentDialogs < 1) 1 else maxConcurrentDialogs,
        violations' = {
          ...violations,
          dialogOpenedWhileExited: violations.dialogOpenedWhileExited or exited,
          dialogOpenedWhileBorrowed: violations.dialogOpenedWhileBorrowed or (pumpState == Applying),
          dialogOpenedWhileInFlight: violations.dialogOpenedWhileInFlight or (pumpState == InFlight),
          openedCancelledDialog: violations.openedCancelledDialog or isCancelled,
        },
      }
    },
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    batchOpen' = batchOpen,
    batchTurns' = batchTurns,
    batchTimedOut' = batchTimedOut,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpensAtExit' = dialogOpensAtExit,
    lastTurnStructural' = lastTurnStructural,
    counters' = counters,
  }

  /// Active modal shell dialog closes (`dialog.run()` returns): calls
  /// `effects.finish_modal(outcome)` (suppressing delivery if cancelled while
  /// open) + `app.wake()`, then loops to open the next queued dialog if any.
  action finishModalDialog(producesIncoming: bool): bool = {
    val activeCancelled = isActiveCancelled(activeDialog, cancelledAsks)
    val deliverOutcome =
      not(exited)
        and not(activeCancelled)
        and producesIncoming
        and (eventQueue.length() < MAX_QUEUE)
    val openNext = not(exited) and dialogs.length() > 0
    val nextCancelled =
      if (openNext) isEntryCancelled(dialogs.head(), cancelledAsks) else false
    all {
      pumpState == Idle,
      activeDialog != NoDialog,
      eventQueue' = if (deliverOutcome) eventQueue.append(EvIncoming) else eventQueue,
      pumpArmed' = if (not(exited)) true else pumpArmed,
      idleTicks' = if (not(exited)) 0 else idleTicks,
      dialogs' =
        if (exited) List()
        else if (openNext) dialogs.tail()
        else dialogs,
      activeDialog' =
        if (openNext) Active(dialogs.head()) else NoDialog,
      dialogOpens' =
        if (openNext) dialogOpens + 1 else dialogOpens,
      violations' = {
        ...violations,
        openedCancelledDialog: violations.openedCancelledDialog or nextCancelled,
      },
      // Unchanged
      pumpState' = pumpState,
      inFlightTurn' = inFlightTurn,
      batchOpen' = batchOpen,
      batchTurns' = batchTurns,
      batchTimedOut' = batchTimedOut,
      unsynced' = unsynced,
      privateCount' = privateCount,
      automationCount' = automationCount,
      opportunity' = opportunity,
      heldInput' = heldInput,
      controls' = controls,
      focusCounter' = focusCounter,
      turnStartFocusCounter' = turnStartFocusCounter,
      treeVersion' = treeVersion,
      inModal' = inModal,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      appliedTurnCount' = appliedTurnCount,
      turnOutputApplied' = turnOutputApplied,
      applyDepth' = applyDepth,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      counters' = counters,
    }
  }

  /// Legacy window close (`drain_closes`, `window/mod.rs:685-688`): shuts down
  /// surface and posts quit without a Roc turn (only from `Idle`, never while
  /// a turn is `InFlight` or `Applying`).
  action legacyCloseExit: bool = all {
    pumpState == Idle,
    not(exited),
    exited' = true,
    quitPosted' = true,
    batchOpen' = false,
    batchTurns' = 0,
    batchTimedOut' = false,
    unsynced' = false,
    dialogs' = List(),
    turnCountAtExit' = turnCount,
    dialogOpensAtExit' = dialogOpens,
    // Unchanged
    pumpState' = pumpState,
    inFlightTurn' = inFlightTurn,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    eventQueue' = eventQueue,
    privateCount' = privateCount,
    automationCount' = automationCount,
    opportunity' = opportunity,
    heldInput' = heldInput,
    controls' = controls,
    focusCounter' = focusCounter,
    turnStartFocusCounter' = turnStartFocusCounter,
    treeVersion' = treeVersion,
    inModal' = inModal,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    turnCount' = turnCount,
    appliedTurnCount' = appliedTurnCount,
    turnOutputApplied' = turnOutputApplied,
    applyDepth' = applyDepth,
    flushCount' = flushCount,
    dialogOpens' = dialogOpens,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    violations' = violations,
    counters' = counters,
  }

  // --- 4f. Subsystem Step Partition ----------------------------------------

  /// Async turn lifecycle & batch coalescing transitions.
  action turnStep: bool = any {
    { nondet ob = Set(false, true).oneOf(); beginTurn(ob) },
    completionArrives,
    {
      nondet eff = Set(
        NonStructural,
        Structural,
        StructuralWithBindings(1),
        StructuralExit
      ).oneOf()
      nondet hostOp = Set(
        HostNone,
        HostOpcode29,
        HostStartEffect(1),
        HostStartEffect(2),
        HostStartEffect(3),
        HostQueueAskDialog(1),
        HostQueueAskDialog(2),
        HostQueueAskDialog(3),
        HostCancelAsk(1),
        HostCancelAsk(2),
        HostCancelAsk(3),
        HostScheduleOpp(1),
        HostScheduleOpp(2),
        HostClearOpp(1),
        HostClearOpp(2)
      ).oneOf()
      nondet w = Set(NoTarget, TargetControl(1), TargetControl(2)).oneOf()
      nondet f = Set(NoTarget, TargetControl(1), TargetControl(2)).oneOf()
      apply(eff, hostOp, w, f)
    },
    batchTimerExpire,
    { nondet r = Set(false, true).oneOf(); flushBatch(r) },
  }

  /// Message removal, held client input, replay, and window events.
  action inputStep: bool = any {
    {
      nondet msg = Set(
        HeldKey(1),
        HeldKey(2),
        HeldMouseMove(1),
        HeldMouseMove(2)
      ).oneOf()
      removeClientInput(msg)
    },
    removeNonClientOrPaint,
    enqueueUiEvent,
    { nondet st = Set(false, true).oneOf(); replayHeld(st) },
    uiClickPickerButton,
    legacyCloseExit,
  }

  /// Sent messages (native change, IME composition, focus) and automation.
  action sentStep: bool = any {
    { nondet c = CONTROL_IDS.oneOf(); sentNativeChange(c) },
    { nondet c = CONTROL_IDS.oneOf(); sentImeStart(c) },
    { nondet c = CONTROL_IDS.oneOf(); sentImeEnd(c) },
    { nondet c = CONTROL_IDS.oneOf(); applyPendingEdit(c) },
    sentFocusChange,
    automationAction,
  }

  /// Background worker completions and pump timer polling.
  action workerAndPollStep: bool = any {
    { nondet id = ASK_IDS.oneOf(); effectWorkerComplete(id) },
    rasterWorkerReady,
    pollCollectCompletions,
    pumpIdleTick,
    pollAfterExit,
  }

  /// Modal loops (`enterModal`/`exitModal`) and modal shell dialogs.
  action modalStep: bool = any {
    enterModal,
    exitModal,
    openQueuedDialog,
    { nondet p = Set(false, true).oneOf(); finishModalDialog(p) },
  }

  /// Nondeterministic step relation grouped by subsystem so simulation and
  /// bounded verification sample async turns, held input, sent messages,
  /// workers, and modal loops evenly.
  action step: bool = any {
    turnStep,
    inputStep,
    sentStep,
    workerAndPollStep,
    modalStep,
  }

  // =========================================================================
  // 5. Safety Invariants (Existing + Invariant 13)
  // =========================================================================

  /// Domain bounds and structural well-formedness.
  val invTypeOk: bool = and {
    idleTicks >= 0,
    idleTicks <= IDLE_TICKS,
    eventQueue.length() >= 0,
    eventQueue.length() <= MAX_QUEUE,
    privateCount >= 0,
    privateCount <= MAX_QUEUE,
    automationCount >= 0,
    automationCount <= MAX_QUEUE,
    heldInput.length() >= 0,
    heldInput.length() <= MAX_HELD,
    dialogs.length() >= 0,
    dialogs.length() <= MAX_QUEUE,
    activeEffects.subseteq(ASK_IDS),
    completedEffects.subseteq(activeEffects),
    cancelledAsks.subseteq(usedAskIds),
    usedAskIds.subseteq(ASK_IDS),
    exited implies quitPosted,
    turnCount >= 1,
    appliedTurnCount >= 1,
    flushCount >= 1,
    treeVersion >= 1,
    focusCounter >= 0,
    turnStartFocusCounter >= 0,
    turnStartFocusCounter <= focusCounter,
    batchTurns >= 0,
    not(batchOpen) implies (batchTurns == 0 and not(batchTimedOut)),
    (pumpState == Idle) == (inFlightTurn == NoTurn),
    dialogOpens >= 0,
    maxConcurrentDialogs >= 0,
    match opportunity {
      | NoOpportunity => true
      | SomeOpportunity(g) => g.in(OPP_GENS)
    },
    eventQueue.indices().forall(i => validQueuedEvent(eventQueue[i])),
    heldInput.indices().forall(i => validHeldInput(heldInput[i])),
    dialogs.indices().forall(i => validDialogEntry(dialogs[i])),
    match activeDialog {
      | NoDialog => true
      | Active(d) => validDialogEntry(d)
    },
    CONTROL_IDS.forall(c => controls.get(c).pendingReports >= 0),
  }

  /// No lost wakeup: if any work is pending and the app has not exited, either
  /// the pump timer is armed or an async turn/apply is currently active.
  val invNoLostWakeup: bool =
    (hasPendingWork and not(exited)) implies (pumpArmed or pumpState != Idle)

  /// Modal shell dialog discipline: at most one modal shell dialog runs at once,
  /// never overlapping, never opened after exit, while `InFlight`, or while
  /// `APP` is borrowed (`Applying`).
  val invSingleModalDialog: bool = and {
    maxConcurrentDialogs <= 1,
    not(violations.dialogOpenedWhileExited),
    not(violations.dialogOpenedWhileBorrowed),
    not(violations.dialogOpenedWhileInFlight),
    activeDialog != NoDialog implies not(dialogMsgPending),
  }

  /// Cancelled ask discipline: an ask cancelled via opcode 14 never remains in
  /// `App.dialogs` and never opens after cancellation.
  val invNoStaleCancelledDialog: bool = and {
    dialogs.indices().forall(i =>
      match dialogs[i] {
        | AskDialog(id) => not(id.in(cancelledAsks))
        | ControlDialog => true
      }
    ),
    not(violations.openedCancelledDialog),
  }

  /// Idle means settled (Invariant 13 + pump disarm discipline):
  /// - When `Idle` with empty queue and not `batchOpen`, nothing is `unsynced`.
  /// - When the pump timer has disarmed on a live app, no deferred sync, open
  ///   batch, queued event, automation action, held input, pending IME edit,
  ///   opportunity, effect, raster job, or runnable dialog is stranded.
  val invIdleMeansSettled: bool = and {
    (pumpState == Idle and not(batchOpen) and not(hasQueuedTurnWork) and not(exited))
      implies not(unsynced),
    (not(pumpArmed) and not(exited)) implies and {
      pumpState == Idle,
      not(batchOpen),
      not(unsynced),
      privateCount == 0,
      eventQueue.length() == 0,
      automationCount == 0,
      heldInput.length() == 0,
      not(hasPendingImeEdit),
      opportunity == NoOpportunity,
      activeEffects.size() == 0,
      completedEffects.size() == 0,
      not(rastersPending),
      not(rastersReadyToPublish),
      not(hasRunnableDialog),
    },
  }

  /// Structural, listener (opcode 11), and reference (opcode 18) turns always
  /// flush immediately and are never left `unsynced`.
  val invStructuralNeverDeferred: bool =
    lastTurnStructural implies not(unsynced)

  /// Clean shutdown halts execution: after `exited`, `quitPosted` is set and no
  /// further Roc turns or modal dialogs start.
  val invExitedStopsTurns: bool =
    exited implies and {
      quitPosted,
      turnCount == turnCountAtExit,
      dialogOpens == dialogOpensAtExit,
    }

  /// Invariant 13a: No event is delivered while a turn is `InFlight` (or
  /// `Applying`), and no automation action is drained while the pump is busy.
  val invSingleTurnInFlight: bool = and {
    not(violations.deliveredWhileInFlight),
    not(violations.automationDrainedWhileBusy),
    turnCount == (if (pumpState == Idle) appliedTurnCount else appliedTurnCount + 1),
  }

  /// Invariant 13b: No held client input reaches a control while `InFlight`,
  /// `Applying`, or inside a modal loop; at most one coalesced mouse move per
  /// window is kept in `heldInput`.
  val invHeldInputSafe: bool = and {
    not(violations.inputDispatchedWhileInFlight),
    not(violations.heldReplayedWhileBusyOrModal),
    heldInput.indices().forall(i =>
      heldInput.indices().forall(j =>
        (i == j) or match heldInput[i] {
          | HeldMouseMove(w) => heldInput[j] != HeldMouseMove(w)
          | HeldKey(_) => true
        }
      )
    ),
  }

  /// Invariant 13c: Each turn output is applied at most once, never nested,
  /// before the next delivery; `treeVersion` changes only in `apply`.
  val invApplyDiscipline: bool = and {
    not(violations.doubleApplyViolation),
    not(violations.nestedApplyViolation),
    not(violations.treeMutatedOutsideApply),
    applyDepth <= 1,
    applyDepth == (if (pumpState == Applying) 1 else 0),
    pumpState == Idle implies turnOutputApplied,
    treeVersion == appliedTurnCount,
  }

  /// Invariant 13d: A controlled write never lands on a `nativeDirty` (or IME
  /// composing) control; programmatic focus moves never land after a focus
  /// change; `APPLY_PENDING_EDIT` never fires while composing; `pendingReports`
  /// tracks queued and in-flight reporting events exactly.
  val invDirtyAndFocusGuard: bool = and {
    not(violations.wroteToDirtyControl),
    not(violations.staleFocusApplied),
    not(violations.imeClobbered),
    CONTROL_IDS.forall(c => {
      val cs = controls.get(c)
      not(cs.composing and cs.applyPendingEdit)
    }),
    not(exited) implies CONTROL_IDS.forall(c =>
      controls.get(c).pendingReports == countPendingReports(eventQueue, inFlightTurn, c)
    ),
  }

  /// Invariant 13e: A coalescing batch is bounded (must flush when the 50 ms
  /// timer expires or `MAX_BATCH_TURNS` is reached), and `unsynced` never
  /// outlives its batch on a live app.
  val invBatchBounded: bool = and {
    batchOpen implies batchTurns <= MAX_BATCH_TURNS,
    not(exited) implies (unsynced implies batchOpen),
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invNoLostWakeup,
    invSingleModalDialog,
    invNoStaleCancelledDialog,
    invIdleMeansSettled,
    invStructuralNeverDeferred,
    invExitedStopsTurns,
    invSingleTurnInFlight,
    invHeldInputSafe,
    invApplyDiscipline,
    invDirtyAndFocusGuard,
    invBatchBounded,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/host_pump.qnt`)
  // =========================================================================

  /// Normal async UI turn lifecycle: enqueue -> `Idle -> InFlight -> Applying -> Idle`,
  /// verifying non-client paint runs while `InFlight` without changing `treeVersion`
  /// and `treeVersion` advances exclusively inside `apply`.
  run asyncTurnLifecycleTest =
    init
      .then(removeClientInput(HeldKey(1)))
      .expect(pumpState == Idle and eventQueue.length() == 1 and treeVersion == 1 and allInvariants)
      .then(beginTurn(false))
      .expect(pumpState == InFlight and eventQueue.length() == 0 and treeVersion == 1 and turnCount == 2 and allInvariants)
      .then(removeNonClientOrPaint)
      .expect(pumpState == InFlight and counters.nonClientPaints == 1 and treeVersion == 1 and allInvariants)
      .then(completionArrives)
      .expect(pumpState == Applying and applyDepth == 1 and treeVersion == 1 and allInvariants)
      .then(apply(NonStructural, HostNone, TargetControl(1), TargetControl(1)))
      .expect(
        pumpState == Idle
          and treeVersion == 2
          and appliedTurnCount == 2
          and flushCount == 2
          and not(unsynced)
          and not(batchOpen)
          and counters.appliedControlWrites == 1
          and counters.appliedFocusMoves == 1
          and allInvariants
      )

  /// Coalesces two async non-structural effect completions across turns into a
  /// single native flush when the queue empties (`flushBatch`).
  run coalescedNonStructuralTurnsTest =
    init
      // Turn 1 starts effect 1; Turn 2 starts effect 2.
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostStartEffect(1), NoTarget, NoTarget))
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostStartEffect(2), NoTarget, NoTarget))
      .then(effectWorkerComplete(1))
      .then(effectWorkerComplete(2))
      .expect(flushCount == 3 and turnCount == 3 and allInvariants)
      // Poll collects both completed effects into eventQueue.
      .then(pollCollectCompletions)
      .expect(eventQueue.length() == 2 and activeEffects.size() == 0 and allInvariants)
      // Open coalescing batch across both async turns.
      .then(beginTurn(true))
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(pumpState == Idle and batchOpen and unsynced and flushCount == 3 and allInvariants)
      .then(beginTurn(true))
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(pumpState == Idle and batchOpen and unsynced and flushCount == 3 and eventQueue.length() == 0 and allInvariants)
      // Queue empty -> single flush closes batch.
      .then(flushBatch(false))
      .expect(not(batchOpen) and not(unsynced) and flushCount == 4 and turnCount == 5 and allInvariants)

  /// 50 ms batch timeout forces a single flush and closes the batch even while
  /// more events remain queued, preventing indefinite deferral.
  run batchTimeoutFlushesWhileQueueNonEmptyTest =
    init
      .then(enqueueUiEvent)
      .then(enqueueUiEvent)
      .then(enqueueUiEvent)
      .then(beginTurn(true))
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(batchOpen and unsynced and flushCount == 1 and eventQueue.length() == 2 and allInvariants)
      // 50 ms batch timer expires while 2 events are still queued.
      .then(batchTimerExpire)
      .expect(batchTimedOut and batchOpen and unsynced and allInvariants)
      .then(flushBatch(false))
      .expect(not(batchOpen) and not(unsynced) and flushCount == 2 and eventQueue.length() == 2 and allInvariants)
      // Next turn opens a fresh batch for the remaining queued events.
      .then(beginTurn(true))
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(batchOpen and unsynced and batchTurns == 1 and eventQueue.length() == 1 and allInvariants)

  /// A structural turn mid-batch forces an immediate flush without leaving
  /// `unsynced` true, while surrounding non-structural turns still coalesce.
  run structuralForcesImmediateFlushTest =
    init
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostStartEffect(1), NoTarget, NoTarget))
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostStartEffect(2), NoTarget, NoTarget))
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostStartEffect(3), NoTarget, NoTarget))
      .then(effectWorkerComplete(1))
      .then(effectWorkerComplete(2))
      .then(effectWorkerComplete(3))
      .expect(flushCount == 4 and allInvariants)
      .then(pollCollectCompletions)
      .expect(eventQueue.length() == 3 and allInvariants)
      // Turn 1 (NonStructural): deferred.
      .then(beginTurn(true)).then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(unsynced and flushCount == 4 and allInvariants)
      // Turn 2 (Structural): flushes immediately!
      .then(beginTurn(true)).then(completionArrives)
      .then(apply(Structural, HostNone, NoTarget, NoTarget))
      .expect(not(unsynced) and flushCount == 5 and lastTurnStructural and allInvariants)
      // Turn 3 (NonStructural): defers again until batch flush.
      .then(beginTurn(true)).then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(unsynced and flushCount == 5 and allInvariants)
      .then(flushBatch(false))
      .expect(not(unsynced) and not(batchOpen) and flushCount == 6 and allInvariants)

  /// Mounting images flushes immediately, queues two raster-binding private turns,
  /// drains them ahead of incoming events coalesced into one flush, waits for
  /// the raster worker, publishes in one flush, and only then settles to idle.
  run rasterBindingsDrainBeforeIdleTest =
    init
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .then(completionArrives)
      .then(apply(StructuralWithBindings(2), HostNone, NoTarget, NoTarget))
      .expect(batchOpen and privateCount == 2 and flushCount == 2 and allInvariants)
      // Even if a UI event arrives now, private turns drain first!
      .then(enqueueUiEvent)
      .then(beginTurn(true))
      .expect(inFlightTurn == TurnPrivate and privateCount == 1 and eventQueue.length() == 1 and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(unsynced and privateCount == 1 and flushCount == 2 and allInvariants)
      .then(beginTurn(true))
      .expect(inFlightTurn == TurnPrivate and privateCount == 0 and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(unsynced and privateCount == 0 and flushCount == 2 and allInvariants)
      // Drain the queued UI event, then flush once and enqueue raster worker job.
      .then(beginTurn(true)).then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .then(flushBatch(true))
      .expect(not(batchOpen) and not(unsynced) and flushCount == 3 and rastersPending and allInvariants)
      // Worker still busy -> idle tick must keep pump armed and idleTicks == 0.
      .then(pumpIdleTick)
      .expect(pumpArmed and idleTicks == 0 and rastersPending and allInvariants)
      // Worker finishes -> poll publishes raster into unsynced batch, flushBatch syncs once.
      .then(rasterWorkerReady)
      .then(pollCollectCompletions)
      .expect(unsynced and batchOpen and allInvariants)
      .then(flushBatch(false))
      .expect(not(unsynced) and not(batchOpen) and flushCount == 4 and allInvariants)
      .then(pumpIdleTick)
      .expect(idleTicks == 1 and allInvariants)

  /// Client input held during `InFlight` (with per-window mouse-move coalescing),
  /// replayed in order at `Idle`, pausing immediately if a replayed message
  /// triggers a new turn so remaining input stays held and new input queues behind it.
  run heldInputReplayAndPauseTest =
    init
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .expect(pumpState == InFlight and allInvariants)
      // While InFlight, client input is held and mouse moves coalesce per window.
      .then(removeClientInput(HeldMouseMove(1)))
      .then(removeClientInput(HeldKey(1)))
      .then(removeClientInput(HeldMouseMove(1)))
      .then(removeClientInput(HeldKey(2)))
      .expect(
        heldInput == List(HeldKey(1), HeldMouseMove(1), HeldKey(2))
          and eventQueue.length() == 0
          and allInvariants
      )
      // Complete Turn 1 -> Idle.
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(pumpState == Idle and heldInput.length() == 3 and allInvariants)
      // Replay HeldKey(1) -> triggers Turn 2 -> pump enters InFlight and pauses replay!
      .then(replayHeld(true))
      .expect(
        pumpState == InFlight
          and heldInput == List(HeldMouseMove(1), HeldKey(2))
          and counters.replayedInputs == 1
          and allInvariants
      )
      // New input arriving during Turn 2 queues behind still-held messages.
      .then(removeClientInput(HeldMouseMove(2)))
      .expect(
        heldInput == List(HeldMouseMove(1), HeldKey(2), HeldMouseMove(2))
          and allInvariants
      )
      // Complete Turn 2 -> Idle; replay remaining non-turn messages in order.
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .then(replayHeld(false))
      .then(replayHeld(false))
      .then(replayHeld(false))
      .expect(heldInput.length() == 0 and counters.replayedInputs == 4 and allInvariants)

  /// Sent native control change during `InFlight` marks control 1 `nativeDirty`
  /// without starting a turn or touching `treeVersion`; stale controlled write
  /// to control 1 and stale programmatic focus move are skipped on `apply`,
  /// while control 1 clears `nativeDirty` once its reporting event's turn applies.
  /// Also exercises IME composition + `APPLY_PENDING_EDIT` reconciliation.
  run sentNativeChangeDirtyGuardAndImeTest =
    init
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .expect(pumpState == InFlight and turnStartFocusCounter == 0 and allInvariants)
      // Sent native change on control 1 + sent focus change arrive mid-turn.
      .then(sentNativeChange(1))
      .then(sentFocusChange)
      .expect(
        pumpState == InFlight
          and isControlDirty(controls.get(1))
          and not(isControlDirty(controls.get(2)))
          and focusCounter == 1
          and treeVersion == 1
          and eventQueue == List(EvNativeChange(1), EvFocusChange)
          and allInvariants
      )
      // Turn 1 applies: controlled write to dirty control 1 AND focus move are skipped!
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, TargetControl(1), TargetControl(2)))
      .expect(
        pumpState == Idle
          and counters.skippedDirtyWrites == 1
          and counters.skippedStaleFocus == 1
          and counters.appliedControlWrites == 0
          and counters.appliedFocusMoves == 0
          and isControlDirty(controls.get(1))
          and allInvariants
      )
      // Turn 2 delivers EvNativeChange(1); once its output applies, control 1 clears dirty!
      .then(beginTurn(false))
      .expect(inFlightTurn == TurnEvent(EvNativeChange(1)) and isControlDirty(controls.get(1)) and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, TargetControl(2), TargetControl(2)))
      .expect(
        not(isControlDirty(controls.get(1)))
          and counters.appliedControlWrites == 1
          and counters.appliedFocusMoves == 1
          and allInvariants
      )
      // IME composition on control 2 during Turn 3 (EvFocusChange): write deferred -> APPLY_PENDING_EDIT.
      .then(beginTurn(false))
      .then(sentImeStart(2))
      .expect(controls.get(2).composing and isControlDirty(controls.get(2)) and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, TargetControl(2), NoTarget))
      .expect(counters.skippedDirtyWrites == 2 and controls.get(2).deferredWrite and allInvariants)
      .then(sentImeEnd(2))
      .expect(not(controls.get(2).composing) and controls.get(2).applyPendingEdit and isControlDirty(controls.get(2)) and allInvariants)
      // Deliver EvImeCommit(2) -> dirty clears -> APPLY_PENDING_EDIT reconciles safely.
      .then(beginTurn(false))
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(not(isControlDirty(controls.get(2))) and controls.get(2).applyPendingEdit and allInvariants)
      .then(applyPendingEdit(2))
      .expect(not(controls.get(2).applyPendingEdit) and counters.imeReconciled == 1 and allInvariants)

  /// UI Automation actions arriving while `InFlight` are queued and never
  /// drained until the pump returns to `Idle`.
  run automationActionQueuedDuringInFlightTest =
    init
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .expect(pumpState == InFlight and allInvariants)
      .then(automationAction)
      .expect(pumpState == InFlight and automationCount == 1 and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(pumpState == Idle and automationCount == 1 and allInvariants)
      // Now at Idle, pump drains the queued automation action.
      .then(beginTurn(false))
      .expect(pumpState == InFlight and inFlightTurn == TurnAutomation and automationCount == 0 and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(pumpState == Idle and appliedTurnCount == 3 and allInvariants)

  /// Modal loop (`enterModal` / `exitModal`): completion arrives and applies
  /// inside the modal loop without nesting, while held client input waits until
  /// `exitModal` before replaying.
  run modalLoopCompletionAndDeferredReplayTest =
    init
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .then(removeClientInput(HeldKey(1)))
      .expect(pumpState == InFlight and heldInput.length() == 1 and allInvariants)
      // Title-bar drag starts a modal loop while turn is InFlight.
      .then(enterModal)
      .expect(inModal and pumpState == InFlight and allInvariants)
      // Completion arrives and applies inside the modal loop!
      .then(completionArrives)
      .expect(inModal and pumpState == Applying and applyDepth == 1 and allInvariants)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(inModal and pumpState == Idle and treeVersion == 2 and heldInput.length() == 1 and allInvariants)
      // Exit modal loop -> held input can now replay cleanly.
      .then(exitModal)
      .expect(not(inModal) and heldInput.length() == 1 and pumpArmed and allInvariants)
      .then(replayHeld(false))
      .expect(heldInput.length() == 0 and counters.replayedInputs == 1 and allInvariants)

  /// Modal shell dialog lifecycle: queue two ask dialogs, cancel the second ask
  /// before it opens, open and finish the first safely without re-entrancy, and
  /// verify the cancelled ask never opens.
  run modalDialogQueueCancelAndRunTest =
    init
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostQueueAskDialog(1), NoTarget, NoTarget))
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostQueueAskDialog(2), NoTarget, NoTarget))
      .expect(dialogs.length() == 2 and dialogMsgPending and allInvariants)
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostCancelAsk(2), NoTarget, NoTarget))
      .expect(dialogs.length() == 1 and 2.in(cancelledAsks) and allInvariants)
      .then(openQueuedDialog)
      .expect(activeDialog == Active(AskDialog(1)) and not(dialogMsgPending) and dialogOpens == 1 and allInvariants)
      // Pump idle ticks may safely run while the modal shell dialog is open.
      .then(pumpIdleTick)
      .expect(activeDialog == Active(AskDialog(1)) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and eventQueue.length() == 1 and pumpArmed and dialogOpens == 1 and allInvariants)
      .then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(eventQueue.length() == 0 and not(violations.openedCancelledDialog) and allInvariants)

  /// Idle countdown disarms the pump timer after `IDLE_TICKS` ticks, and a
  /// subsequent UI turn scheduling an opportunity re-arms it.
  run idleDisarmAndRewakeTest =
    init
      .then(pumpIdleTick)
      .expect(pumpArmed and idleTicks == 1 and allInvariants)
      .then(pumpIdleTick)
      .expect(pumpArmed and idleTicks == 2 and allInvariants)
      .then(pumpIdleTick)
      .expect(not(pumpArmed) and idleTicks == IDLE_TICKS and allInvariants)
      // A UI event + turn scheduling an opportunity immediately re-arms the pump.
      .then(enqueueUiEvent)
      .then(beginTurn(false))
      .then(completionArrives)
      .then(apply(NonStructural, HostScheduleOpp(1), NoTarget, NoTarget))
      .expect(pumpArmed and idleTicks == 0 and opportunity == SomeOpportunity(1) and allInvariants)
      .then(beginTurn(false))
      .expect(inFlightTurn == TurnOpportunity and opportunity == NoOpportunity and allInvariants)
      .then(completionArrives)
      .then(apply(NonStructural, HostNone, NoTarget, NoTarget))
      .expect(opportunity == NoOpportunity and allInvariants)

  /// While a modal shell dialog sits open, idle pump ticks may disarm the timer;
  /// when the dialog finishes, `run_queued_dialogs` calls `app.wake()` so the
  /// resulting `EvIncoming` answer is never stranded (`window/mod.rs:2228`).
  run modalDialogIdleDisarmAndRewakeTest =
    init
      .then(uiClickPickerButton)
      .then(openQueuedDialog)
      .expect(activeDialog == Active(ControlDialog) and pumpArmed and allInvariants)
      .then(pumpIdleTick)
      .then(pumpIdleTick)
      .then(pumpIdleTick)
      .expect(activeDialog == Active(ControlDialog) and not(pumpArmed) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and eventQueue.length() == 1 and pumpArmed and idleTicks == 0 and allInvariants)

  /// Clean exit halts further Roc turns and prevents any queued modal dialog
  /// from opening after exit.
  run cleanExitHaltsTurnsAndDialogsTest =
    init
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostQueueAskDialog(1), NoTarget, NoTarget))
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(StructuralExit, HostNone, NoTarget, NoTarget))
      .expect(exited and quitPosted and allInvariants)
      // Dispatched DIALOG_EVENTS after exit discards the queued dialog instead of opening it.
      .then(openQueuedDialog)
      .expect(activeDialog == NoDialog and dialogs.length() == 0 and dialogOpens == 0 and allInvariants)
      // Any residual timer tick after exit is a no-op.
      .then(pollAfterExit)
      .expect(turnCount == turnCountAtExit and dialogOpens == dialogOpensAtExit and allInvariants)

  /// Cancelling a picker ask while its modal dialog is already open suppresses
  /// answer delivery when `finish_modal` runs.
  run cancelActiveAskDialogSuppressesAnswerTest =
    init
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostQueueAskDialog(1), NoTarget, NoTarget))
      .then(openQueuedDialog)
      .expect(activeDialog == Active(AskDialog(1)) and allInvariants)
      .then(enqueueUiEvent).then(beginTurn(false)).then(completionArrives)
      .then(apply(NonStructural, HostCancelAsk(1), NoTarget, NoTarget))
      .expect(activeDialog == Active(AskDialog(1)) and 1.in(cancelledAsks) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and eventQueue.length() == 0 and allInvariants)
}
