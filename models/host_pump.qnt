// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host event pump, turn
 * coalescing, deferred native sync, private turn queue, and modal shell
 * dialog lifecycle in `host/src/window/mod.rs` (and `host/src/effects.rs`).
 *
 * Scope & Fidelity Notes:
 * - Maps directly to `App` fields and methods in `host/src/window/mod.rs`:
 *   `apply`, `flush`, `poll`, `deliver_queued`, `drain_private`,
 *   `deliver_private`, `wake`, `busy`, `settle_pump`, `queue_dialog`,
 *   `run_queued_dialogs`, `DIALOG_EVENTS`, opcode 14 (`cancel`), opcode 29
 *   (private turn), opcode 31 (`opportunity`), and `finish_exit`.
 * - Bounded small domains (`IDLE_TICKS = 3`, `ASK_IDS = {1, 2, 3}`,
 *   `MAX_QUEUE = 6`) keep simulation and bounded model checking fast while
 *   preserving every control-flow path.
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

  /// Bounded capacity for incoming, private, and dialog queues.
  pure val MAX_QUEUE: int = 6

  /// Bounded opportunity generation numbers (`App.opportunity: Option<u64>`).
  pure val OPP_GENS: Set[int] = Set(1, 2)

  /// Outcome of a single Roc turn's wire command batch (`App::apply`).
  /// - `NonStructural`: text/attribute/raster-attachment updates only; deferred
  ///   to `unsynced = true` when `coalescing` is active.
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

  /// Execution phase of the single-threaded Win32 host loop.
  /// - `IdleLoop`: `APP` RefCell is not borrowed.
  /// - `InPrivateDrain`: inside `App::drain_private` with `outer == false`
  ///   (called after a direct UI turn outside `App::poll`).
  /// - `InPollCoalescing`: inside `App::poll` between `self.coalescing = true`
  ///   and `self.coalescing = false` (`deliver_queued` + nested `drain_private`).
  /// - `InPollFinish`: after `deliver_queued` and `self.coalescing = false`,
  ///   pending final deferred `flush` and `settle_pump`.
  type PollPhase =
    | IdleLoop
    | InPrivateDrain
    | InPollCoalescing
    | InPollFinish

  // =========================================================================
  // 2. State Variables (grounded in `struct App`, `host/src/window/mod.rs:76`)
  // =========================================================================

  /// `App.coalescing: bool` (`window/mod.rs:100`)
  var coalescing: bool

  /// `App.unsynced: bool` (`window/mod.rs:102`)
  var unsynced: bool

  /// `App.pump_armed: bool` (`window/mod.rs:103`)
  var pumpArmed: bool

  /// `App.idle_ticks: u8` (`window/mod.rs:104`)
  var idleTicks: int

  /// `App.incoming: Receiver<Event>` length (`window/mod.rs:89`)
  var incomingCount: int

  /// `App.private: VecDeque<Event>` length (`window/mod.rs:90`)
  var privateCount: int

  /// `App.opportunity: Option<u64>` (`window/mod.rs:91`)
  var opportunity: Opportunity

  /// `App.effects` live flights/timers (`effects.rs:533,539`, `!effects.idle()`)
  var activeEffects: Set[int]

  /// `Effects.completed` answers finished off-thread, awaiting `Effects::poll()`
  /// (`effects.rs:532,726`). Still in `activeEffects` (`flights`) until polled.
  var completedEffects: Set[int]

  /// `App.rasters` worker busy (`!rasters.ready()`, `window/mod.rs:293`)
  var rastersPending: bool

  /// Finished raster batch waiting for `rasters.poll()` + `publish_rasters()`
  /// (`window/mod.rs:232-236`)
  var rastersReadyToPublish: bool

  /// `App.dialogs: VecDeque<ModalDialog>` (`window/mod.rs:83`)
  var dialogs: List[DialogEntry]

  /// `App.dialog_active: bool` + active dialog identity (`window/mod.rs:84`)
  var activeDialog: ActiveDialog

  /// Whether a `PostMessageW(pump, DIALOG_EVENTS, 0, 0)` message is queued in
  /// the Win32 thread message queue (`window/mod.rs:858,1964`).
  var dialogMsgPending: bool

  /// Ask ids cancelled by opcode 14 (`window/mod.rs:340-344`).
  var cancelledAsks: Set[int]

  /// Ask ids already allocated (engine allocates fresh ids per service ask).
  var usedAskIds: Set[int]

  /// `App.surface.exited()` (`window/mod.rs:695`)
  var exited: bool

  /// `App.quit_posted: bool` (`window/mod.rs:86,699`)
  var quitPosted: bool

  /// Current host loop phase / `APP` RefCell borrow discipline.
  var pollPhase: PollPhase

  // --- Ghost / Specification Observers for Invariants & Witnesses ----------

  /// Total Roc turns delivered (`Op::RocTurn`).
  var turnCount: int

  /// Total native flushes executed (`Op::SurfaceSync`).
  var flushCount: int

  /// Snapshot of `turnCount` when `exited` became true.
  var turnCountAtExit: int

  /// Total modal shell dialogs opened (`dialog.run()`).
  var dialogOpens: int

  /// Snapshot of `dialogOpens` when `exited` became true.
  var dialogOpensAtExit: int

  /// High-water mark of concurrently open modal dialogs.
  var maxConcurrentDialogs: int

  /// True iff the most recent turn was structural/listener/reference.
  var lastTurnStructural: bool

  /// Ghost flags catching invariant violations on dialog open.
  var dialogOpenedWhileExited: bool
  var dialogOpenedWhileBorrowed: bool
  var openedCancelledDialog: bool

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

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

  /// Whether a queued dialog is waiting to start with no active modal loop.
  val hasRunnableDialog: bool =
    dialogs.length() > 0 and activeDialog == NoDialog

  /// Mirrors `App::busy` (`host/src/window/mod.rs:291-298`).
  val isBusy: bool = or {
    activeEffects.size() > 0,
    rastersPending,
    rastersReadyToPublish,
    opportunity != NoOpportunity,
    privateCount > 0,
    unsynced,
  }

  /// All work that requires future host progress while the app is alive.
  val hasPendingWork: bool = or {
    isBusy,
    incomingCount > 0,
    hasRunnableDialog,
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

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Mirrors `App::start` after initial mount (`host/src/window/mod.rs:113-167`).
  action init: bool = all {
    coalescing' = false,
    unsynced' = false,
    pumpArmed' = true,
    idleTicks' = 0,
    incomingCount' = 0,
    privateCount' = 0,
    opportunity' = NoOpportunity,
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
    pollPhase' = IdleLoop,
    turnCount' = 1,
    flushCount' = 1,
    turnCountAtExit' = 0,
    dialogOpens' = 0,
    dialogOpensAtExit' = 0,
    maxConcurrentDialogs' = 0,
    lastTurnStructural' = false,
    dialogOpenedWhileExited' = false,
    dialogOpenedWhileBorrowed' = false,
    openedCancelledDialog' = false,
  }

  /// Internal helper applying one Roc turn (`App::apply` + optional `App::flush`,
  /// `host/src/window/mod.rs:315-517`).
  ///
  /// Precondition: `not(exited)`. Caller supplies the new `privateBase`
  /// (after popping a private turn if applicable, or adding opcode 29),
  /// `nextIncoming`, `nextOpp`, and target `nextPhase`/`nextCoalescing`.
  action applyTurnCore(
    eff: TurnEffect,
    privateBase: int,
    nextIncoming: int,
    nextOpp: Opportunity,
    nextActiveEffects: Set[int],
    nextCompletedEffects: Set[int],
    nextDialogs: List[DialogEntry],
    nextDialogMsgPending: bool,
    nextCancelledAsks: Set[int],
    nextUsedAskIds: Set[int],
    enterPrivateDrainIfNeeded: bool
  ): bool = {
    val structural = isStructuralEffect(eff)
    val shouldDefer = coalescing and not(structural)
    val addedBindings = if (shouldDefer) 0 else bindingsFromEffect(eff)
    val nextPrivate = privateBase + addedBindings
    val causesExit = not(shouldDefer) and exitsFromEffect(eff)
    val nextTurnCount = turnCount + 1
    val nextFlushCount = if (shouldDefer) flushCount else flushCount + 1
    val willEnterDrain =
      enterPrivateDrainIfNeeded and not(causesExit) and nextPrivate > 0
    all {
      // `apply` always calls `self.wake()` (`window/mod.rs:464`).
      pumpArmed' = true,
      idleTicks' = 0,
      unsynced' = if (shouldDefer) true else false,
      lastTurnStructural' = structural,
      privateCount' = nextPrivate,
      incomingCount' = nextIncoming,
      opportunity' = nextOpp,
      activeEffects' = nextActiveEffects,
      completedEffects' = nextCompletedEffects,
      dialogs' = if (causesExit) List() else nextDialogs,
      dialogMsgPending' = nextDialogMsgPending,
      cancelledAsks' = nextCancelledAsks,
      usedAskIds' = nextUsedAskIds,
      exited' = causesExit,
      quitPosted' = if (causesExit) true else quitPosted,
      turnCount' = nextTurnCount,
      flushCount' = nextFlushCount,
      turnCountAtExit' = if (causesExit) nextTurnCount else turnCountAtExit,
      dialogOpensAtExit' = if (causesExit) dialogOpens else dialogOpensAtExit,
      pollPhase' = if (willEnterDrain) InPrivateDrain else pollPhase,
      coalescing' = if (willEnterDrain) true else coalescing,
      // Unchanged variables
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      activeDialog' = activeDialog,
      dialogOpens' = dialogOpens,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      dialogOpenedWhileExited' = dialogOpenedWhileExited,
      dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
      openedCancelledDialog' = openedCancelledDialog,
    }
  }

  // --- 4a. Direct UI Event Turns (outside `App::poll`) ---------------------

  /// Direct UI control/toolbar/close turn (`deliver` + `drain_private`,
  /// `window/mod.rs:677,728,1065,1204,1272`). Runs with `coalescing == false`,
  /// so it always flushes immediately; if `flush` produces raster bindings, it
  /// enters `InPrivateDrain` (`App::drain_private`).
  action uiEventTurn(eff: TurnEffect): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    privateCount + bindingsFromEffect(eff) <= MAX_QUEUE,
    applyTurnCore(
      eff,
      privateCount,
      incomingCount,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      true
    ),
  }

  /// Direct UI turn emitting opcode 29 (`private.push_front`, `window/mod.rs:365`),
  /// immediately flushing and then entering `InPrivateDrain` to drain it.
  action uiTurnOpcode29: bool = all {
    pollPhase == IdleLoop,
    not(exited),
    privateCount + 1 <= MAX_QUEUE,
    applyTurnCore(
      NonStructural,
      privateCount + 1,
      incomingCount,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      true
    ),
  }

  /// Direct UI turn starting an async effect `id` (opcode 32, `window/mod.rs:401`).
  action uiTurnStartEffect(id: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    id.in(ASK_IDS),
    not(id.in(usedAskIds)),
    incomingCount + activeEffects.size() < MAX_QUEUE,
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount,
      opportunity,
      activeEffects.union(Set(id)),
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds.union(Set(id)),
      true
    ),
  }

  /// Direct UI turn queuing an ask-backed modal picker (`OpenAsk`/`FolderAsk`,
  /// opcode 32 kinds 59/60, `window/mod.rs:388-399`, `queue_dialog:854`).
  action uiTurnQueueAskDialog(id: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    id.in(ASK_IDS),
    not(id.in(usedAskIds)),
    dialogs.length() < MAX_QUEUE,
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs.append(AskDialog(id)),
      if (activeDialog == NoDialog) true else dialogMsgPending,
      cancelledAsks,
      usedAskIds.union(Set(id)),
      true
    ),
  }

  /// Native `FileButton` / `FolderButton` click (`window/mod.rs:808-848`):
  /// `run_message_loop` calls `wake_app()`, then `command` calls `queue_dialog`
  /// with a non-ask `ControlDialog` without running a Roc turn.
  action uiClickPickerButton: bool = all {
    pollPhase == IdleLoop,
    not(exited),
    dialogs.length() < MAX_QUEUE,
    dialogs' = dialogs.append(ControlDialog),
    dialogMsgPending' = if (activeDialog == NoDialog) true else dialogMsgPending,
    pumpArmed' = true,
    idleTicks' = 0,
    coalescing' = coalescing,
    unsynced' = unsynced,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    activeDialog' = activeDialog,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    pollPhase' = pollPhase,
    turnCount' = turnCount,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  /// Direct UI turn cancelling ask `id` (opcode 14, `window/mod.rs`):
  /// cancels in-flight effect `id`, removes any queued `AskDialog(id)`, and
  /// marks an already-open `AskDialog(id)` cancelled so `Effects::finish_modal`
  /// suppresses delivery and discards any minted handles when it closes.
  action uiTurnCancelAsk(id: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    id.in(usedAskIds),
    not(id.in(cancelledAsks)),
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount,
      opportunity,
      activeEffects.exclude(Set(id)),
      completedEffects.exclude(Set(id)),
      retainOtherDialogs(dialogs, id),
      dialogMsgPending,
      cancelledAsks.union(Set(id)),
      usedAskIds,
      true
    ),
  }

  /// Direct UI turn scheduling an opportunity generation (opcode 31 action 1,
  /// `window/mod.rs:373`).
  action uiTurnScheduleOpportunity(gen: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    gen.in(OPP_GENS),
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount,
      SomeOpportunity(gen),
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      true
    ),
  }

  /// Direct UI turn clearing an opportunity generation (opcode 31 action 0,
  /// `window/mod.rs:371-372`: clears only if `self.opportunity == Some(gen)`).
  action uiTurnClearOpportunity(gen: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    gen.in(OPP_GENS),
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount,
      if (opportunity == SomeOpportunity(gen)) NoOpportunity else opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      true
    ),
  }

  /// Legacy window close (`drain_closes`, `window/mod.rs:685-688`): shuts down
  /// surface and posts quit without a Roc turn.
  action legacyCloseExit: bool = all {
    pollPhase == IdleLoop,
    not(exited),
    exited' = true,
    quitPosted' = true,
    turnCountAtExit' = turnCount,
    dialogOpensAtExit' = dialogOpens,
    coalescing' = coalescing,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    rastersPending' = rastersPending,
    rastersReadyToPublish' = rastersReadyToPublish,
    dialogs' = List(),
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    pollPhase' = pollPhase,
    turnCount' = turnCount,
    flushCount' = flushCount,
    dialogOpens' = dialogOpens,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  // --- 4b. `App::drain_private` outside `App::poll` (`outer == false`) -----

  /// Delivers one private turn (e.g., raster binding) during `InPrivateDrain`
  /// (`window/mod.rs:196-202`). Non-structural turns coalesce (`unsynced = true`);
  /// structural turns flush immediately and may enqueue more bindings.
  action drainPrivateTurn(eff: TurnEffect): bool = all {
    pollPhase == InPrivateDrain,
    not(exited),
    privateCount > 0,
    (privateCount - 1) + bindingsFromEffect(eff) <= MAX_QUEUE,
    applyTurnCore(
      eff,
      privateCount - 1,
      incomingCount,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      false
    ),
  }

  /// Completes `App::deliver_private(outer = false)` (`window/mod.rs:204-207`):
  /// if `unsynced` and not `exited`, performs one coalesced `flush` (which may
  /// enqueue background raster worker jobs, `rastersPending = true`) and
  /// restores `coalescing = false`.
  action finishPrivateDrain(enqueuesRasterJob: bool): bool = all {
    pollPhase == InPrivateDrain,
    privateCount == 0 or exited,
    val doFlush = unsynced and not(exited)
    all {
      pollPhase' = IdleLoop,
      coalescing' = false,
      unsynced' = if (doFlush) false else unsynced,
      flushCount' = if (doFlush) flushCount + 1 else flushCount,
      lastTurnStructural' = if (doFlush) false else lastTurnStructural,
      rastersPending' =
        if (doFlush and enqueuesRasterJob) true else rastersPending,
      pumpArmed' = pumpArmed,
      idleTicks' = idleTicks,
      incomingCount' = incomingCount,
      privateCount' = privateCount,
      opportunity' = opportunity,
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
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      dialogOpenedWhileExited' = dialogOpenedWhileExited,
      dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
      openedCancelledDialog' = openedCancelledDialog,
    }
  }

  // --- 4c. Background Worker Completions (`WAKE_PUMP`) ---------------------

  /// Off-thread effect worker finishes (`host/src/effects.rs:946-951`):
  /// sends completion to `Effects.completed` and posts `WAKE_PUMP` (`app.wake`).
  action effectWorkerComplete(id: int): bool = all {
    pollPhase == IdleLoop,
    not(exited),
    id.in(activeEffects),
    not(id.in(completedEffects)),
    completedEffects' = completedEffects.union(Set(id)),
    pumpArmed' = true,
    idleTicks' = 0,
    coalescing' = coalescing,
    unsynced' = unsynced,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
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
    pollPhase' = pollPhase,
    turnCount' = turnCount,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  /// Background raster worker finishes a batch (`raster_bridge.rs`), marking
  /// images ready for `publish_rasters` and waking the pump (`WAKE_PUMP`).
  action rasterWorkerReady: bool = all {
    pollPhase == IdleLoop,
    not(exited),
    rastersPending,
    rastersPending' = false,
    rastersReadyToPublish' = true,
    pumpArmed' = true,
    idleTicks' = 0,
    coalescing' = coalescing,
    unsynced' = unsynced,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
    activeEffects' = activeEffects,
    completedEffects' = completedEffects,
    dialogs' = dialogs,
    activeDialog' = activeDialog,
    dialogMsgPending' = dialogMsgPending,
    cancelledAsks' = cancelledAsks,
    usedAskIds' = usedAskIds,
    exited' = exited,
    quitPosted' = quitPosted,
    pollPhase' = pollPhase,
    turnCount' = turnCount,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  // --- 4d. Pump Tick (`App::poll`, `host/src/window/mod.rs:211-278`) -------

  /// `WM_TIMER` (`PUMP`) enters `App::poll`.
  /// On Win32, posted messages (`DIALOG_EVENTS`) are dispatched by `GetMessageW`
  /// before synthesized `WM_TIMER` messages (`not(dialogMsgPending)`).
  /// Runs `effects.poll()` (moving `completedEffects` into `incomingCount`) and
  /// `rasters.poll()` + `publish_rasters()`, then sets `coalescing = true`.
  action beginPoll: bool = all {
    pumpArmed,
    pollPhase == IdleLoop,
    not(exited),
    not(dialogMsgPending),
    val published = rastersReadyToPublish
    all {
      pollPhase' = InPollCoalescing,
      coalescing' = true,
      incomingCount' = incomingCount + completedEffects.size(),
      activeEffects' = activeEffects.exclude(completedEffects),
      completedEffects' = Set(),
      rastersReadyToPublish' = false,
      unsynced' = if (published) true else unsynced,
      lastTurnStructural' = if (published) false else lastTurnStructural,
      pumpArmed' = pumpArmed,
      idleTicks' = idleTicks,
      privateCount' = privateCount,
      opportunity' = opportunity,
      rastersPending' = rastersPending,
      dialogs' = dialogs,
      activeDialog' = activeDialog,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      turnCount' = turnCount,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      dialogOpenedWhileExited' = dialogOpenedWhileExited,
      dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
      openedCancelledDialog' = openedCancelledDialog,
    }
  }

  /// `deliver_queued` delivers pending `opportunity` first (`window/mod.rs:265-270`).
  action pollDeliverOpportunity(eff: TurnEffect): bool = all {
    pollPhase == InPollCoalescing,
    not(exited),
    opportunity != NoOpportunity,
    privateCount == 0,
    privateCount + bindingsFromEffect(eff) <= MAX_QUEUE,
    applyTurnCore(
      eff,
      privateCount,
      incomingCount,
      NoOpportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      false
    ),
  }

  /// `deliver_queued` pops and delivers one `incoming` event (`window/mod.rs:271-276`).
  action pollDeliverIncoming(eff: TurnEffect): bool = all {
    pollPhase == InPollCoalescing,
    not(exited),
    opportunity == NoOpportunity,
    privateCount == 0,
    incomingCount > 0,
    privateCount + bindingsFromEffect(eff) <= MAX_QUEUE,
    applyTurnCore(
      eff,
      privateCount,
      incomingCount - 1,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      false
    ),
  }

  /// Incoming effect turn inside `deliver_queued` that cancels ask `id`
  /// (opcode 14, `window/mod.rs:340-344`).
  action pollDeliverIncomingCancel(id: int): bool = all {
    pollPhase == InPollCoalescing,
    not(exited),
    opportunity == NoOpportunity,
    privateCount == 0,
    incomingCount > 0,
    id.in(usedAskIds),
    not(id.in(cancelledAsks)),
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount - 1,
      opportunity,
      activeEffects.exclude(Set(id)),
      completedEffects.exclude(Set(id)),
      retainOtherDialogs(dialogs, id),
      dialogMsgPending,
      cancelledAsks.union(Set(id)),
      usedAskIds,
      false
    ),
  }

  /// Incoming effect turn inside `deliver_queued` that queues `AskDialog(id)`
  /// (opcode 32 kinds 59/60, `window/mod.rs:388-399`).
  action pollDeliverIncomingQueueAsk(id: int): bool = all {
    pollPhase == InPollCoalescing,
    not(exited),
    opportunity == NoOpportunity,
    privateCount == 0,
    incomingCount > 0,
    id.in(ASK_IDS),
    not(id.in(usedAskIds)),
    dialogs.length() < MAX_QUEUE,
    applyTurnCore(
      NonStructural,
      privateCount,
      incomingCount - 1,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs.append(AskDialog(id)),
      if (activeDialog == NoDialog) true else dialogMsgPending,
      cancelledAsks,
      usedAskIds.union(Set(id)),
      false
    ),
  }

  /// Nested `drain_private` inside `deliver_queued` (`outer == true`,
  /// `window/mod.rs:196-205,269,275`): drains `private` turns while staying in
  /// `InPollCoalescing` (non-structural turns defer flush to `finishPoll`).
  action pollDeliverPrivate(eff: TurnEffect): bool = all {
    pollPhase == InPollCoalescing,
    not(exited),
    privateCount > 0,
    (privateCount - 1) + bindingsFromEffect(eff) <= MAX_QUEUE,
    applyTurnCore(
      eff,
      privateCount - 1,
      incomingCount,
      opportunity,
      activeEffects,
      completedEffects,
      dialogs,
      dialogMsgPending,
      cancelledAsks,
      usedAskIds,
      false
    ),
  }

  /// `deliver_queued` finishes and `App::poll` sets `self.coalescing = false`
  /// (`window/mod.rs:255`).
  action endPollCoalescing: bool = all {
    pollPhase == InPollCoalescing,
    exited or (opportunity == NoOpportunity and incomingCount == 0 and privateCount == 0),
    pollPhase' = InPollFinish,
    coalescing' = false,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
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
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  /// End of `App::poll`: runs the single coalesced `flush` if `unsynced`
  /// (`window/mod.rs:257-259`), then runs `settle_pump()` (`window/mod.rs:302-313`).
  action finishPoll: bool = all {
    pollPhase == InPollFinish,
    val doFlush = unsynced and not(exited)
    val nextUnsynced = if (doFlush) false else unsynced
    val busyAfterFlush = or {
      activeEffects.size() > 0,
      rastersPending,
      rastersReadyToPublish,
      opportunity != NoOpportunity,
      privateCount > 0,
      nextUnsynced,
    }
    val nextIdle = if (busyAfterFlush) 0 else satIncIdle(idleTicks)
    val disarm = not(busyAfterFlush) and pumpArmed and nextIdle >= IDLE_TICKS
    all {
      pollPhase' = IdleLoop,
      unsynced' = nextUnsynced,
      flushCount' = if (doFlush) flushCount + 1 else flushCount,
      lastTurnStructural' = if (doFlush) false else lastTurnStructural,
      idleTicks' = nextIdle,
      pumpArmed' = if (disarm) false else pumpArmed,
      coalescing' = coalescing,
      incomingCount' = incomingCount,
      privateCount' = privateCount,
      opportunity' = opportunity,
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
      turnCountAtExit' = turnCountAtExit,
      dialogOpens' = dialogOpens,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      dialogOpenedWhileExited' = dialogOpenedWhileExited,
      dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
      openedCancelledDialog' = openedCancelledDialog,
    }
  }

  /// `App::poll` early exit when `self.exited()` is true (`window/mod.rs:215`).
  action pollAfterExit: bool = all {
    exited,
    pollPhase == IdleLoop,
    coalescing' = coalescing,
    unsynced' = unsynced,
    pumpArmed' = pumpArmed,
    idleTicks' = idleTicks,
    incomingCount' = incomingCount,
    privateCount' = privateCount,
    opportunity' = opportunity,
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
    pollPhase' = pollPhase,
    turnCount' = turnCount,
    flushCount' = flushCount,
    turnCountAtExit' = turnCountAtExit,
    dialogOpens' = dialogOpens,
    dialogOpensAtExit' = dialogOpensAtExit,
    maxConcurrentDialogs' = maxConcurrentDialogs,
    lastTurnStructural' = lastTurnStructural,
    dialogOpenedWhileExited' = dialogOpenedWhileExited,
    dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    openedCancelledDialog' = openedCancelledDialog,
  }

  // --- 4e. Modal Shell Dialog Lifecycle (`run_queued_dialogs`) -------------

  /// `window_proc(DIALOG_EVENTS)` -> `run_queued_dialogs` (`window/mod.rs`):
  /// runs outside `APP.borrow_mut()` (`pollPhase == IdleLoop`), discards
  /// pending dialogs if `exited`, otherwise pops the front queued dialog,
  /// marks `dialog_active = true`, and starts `dialog.run()`.
  action openQueuedDialog: bool = all {
    pollPhase == IdleLoop,
    activeDialog == NoDialog,
    dialogMsgPending,
    if (exited or dialogs.length() == 0) {
      all {
        dialogs' = if (exited) List() else dialogs,
        activeDialog' = NoDialog,
        dialogMsgPending' = false,
        dialogOpens' = dialogOpens,
        maxConcurrentDialogs' = maxConcurrentDialogs,
        dialogOpenedWhileExited' = dialogOpenedWhileExited,
        dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
        openedCancelledDialog' = openedCancelledDialog,
        coalescing' = coalescing,
        unsynced' = unsynced,
        pumpArmed' = pumpArmed,
        idleTicks' = idleTicks,
        incomingCount' = incomingCount,
        privateCount' = privateCount,
        opportunity' = opportunity,
        activeEffects' = activeEffects,
        completedEffects' = completedEffects,
        rastersPending' = rastersPending,
        rastersReadyToPublish' = rastersReadyToPublish,
        cancelledAsks' = cancelledAsks,
        usedAskIds' = usedAskIds,
        exited' = exited,
        quitPosted' = quitPosted,
        pollPhase' = pollPhase,
        turnCount' = turnCount,
        flushCount' = flushCount,
        turnCountAtExit' = turnCountAtExit,
        dialogOpensAtExit' = dialogOpensAtExit,
        lastTurnStructural' = lastTurnStructural,
      }
    } else {
      val nextDialog = dialogs.head()
      val isCancelled = match nextDialog {
        | AskDialog(id) => id.in(cancelledAsks)
        | ControlDialog => false
      }
      all {
        dialogs' = dialogs.tail(),
        activeDialog' = Active(nextDialog),
        dialogMsgPending' = false,
        dialogOpens' = dialogOpens + 1,
        maxConcurrentDialogs' = if (maxConcurrentDialogs < 1) 1 else maxConcurrentDialogs,
        dialogOpenedWhileExited' = (dialogOpenedWhileExited or exited),
        dialogOpenedWhileBorrowed' = (dialogOpenedWhileBorrowed or (pollPhase != IdleLoop)),
        openedCancelledDialog' = (openedCancelledDialog or isCancelled),
        coalescing' = coalescing,
        unsynced' = unsynced,
        pumpArmed' = pumpArmed,
        idleTicks' = idleTicks,
        incomingCount' = incomingCount,
        privateCount' = privateCount,
        opportunity' = opportunity,
        activeEffects' = activeEffects,
        completedEffects' = completedEffects,
        rastersPending' = rastersPending,
        rastersReadyToPublish' = rastersReadyToPublish,
        cancelledAsks' = cancelledAsks,
        usedAskIds' = usedAskIds,
        exited' = exited,
        quitPosted' = quitPosted,
        pollPhase' = pollPhase,
        turnCount' = turnCount,
        flushCount' = flushCount,
        turnCountAtExit' = turnCountAtExit,
        dialogOpensAtExit' = dialogOpensAtExit,
        lastTurnStructural' = lastTurnStructural,
      }
    }
  }

  /// Active modal dialog closes (`dialog.run()` returns, `window/mod.rs`):
  /// re-borrows `APP`, calls `effects.finish_modal(outcome)` (suppressing
  /// delivery if the active picker ask was cancelled while open) + `app.wake()`,
  /// and loops in `run_queued_dialogs` to open the next queued dialog unless
  /// the queue is empty or the app has exited.
  action finishModalDialog(producesIncoming: bool): bool = all {
    pollPhase == IdleLoop,
    activeDialog != NoDialog,
    val activeCancelled = isActiveCancelled(activeDialog, cancelledAsks)
    val deliverOutcome =
      not(exited)
        and not(activeCancelled)
        and producesIncoming
        and (incomingCount + activeEffects.size() < MAX_QUEUE)
    val openNext = not(exited) and dialogs.length() > 0
    val nextCancelled =
      if (openNext) {
        match dialogs.head() {
          | AskDialog(id) => id.in(cancelledAsks)
          | ControlDialog => false
        }
      } else {
        false
      }
    all {
      incomingCount' = if (deliverOutcome) incomingCount + 1 else incomingCount,
      // `run_queued_dialogs` calls `app.wake()` after `finish_modal` (`window/mod.rs:2228`).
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
      openedCancelledDialog' = (openedCancelledDialog or nextCancelled),
      coalescing' = coalescing,
      unsynced' = unsynced,
      privateCount' = privateCount,
      opportunity' = opportunity,
      activeEffects' = activeEffects,
      completedEffects' = completedEffects,
      rastersPending' = rastersPending,
      rastersReadyToPublish' = rastersReadyToPublish,
      dialogMsgPending' = dialogMsgPending,
      cancelledAsks' = cancelledAsks,
      usedAskIds' = usedAskIds,
      exited' = exited,
      quitPosted' = quitPosted,
      pollPhase' = pollPhase,
      turnCount' = turnCount,
      flushCount' = flushCount,
      turnCountAtExit' = turnCountAtExit,
      dialogOpensAtExit' = dialogOpensAtExit,
      maxConcurrentDialogs' = maxConcurrentDialogs,
      lastTurnStructural' = lastTurnStructural,
      dialogOpenedWhileExited' = dialogOpenedWhileExited,
      dialogOpenedWhileBorrowed' = dialogOpenedWhileBorrowed,
    }
  }

  /// Direct UI and native window event transitions.
  action uiStep: bool = any {
    uiEventTurn(NonStructural),
    uiEventTurn(Structural),
    uiEventTurn(StructuralWithBindings(1)),
    uiEventTurn(StructuralExit),
    uiTurnOpcode29,
    { nondet id = ASK_IDS.oneOf(); uiTurnStartEffect(id) },
    { nondet id = ASK_IDS.oneOf(); uiTurnQueueAskDialog(id) },
    uiClickPickerButton,
    { nondet id = ASK_IDS.oneOf(); uiTurnCancelAsk(id) },
    { nondet g = OPP_GENS.oneOf(); uiTurnScheduleOpportunity(g) },
    { nondet g = OPP_GENS.oneOf(); uiTurnClearOpportunity(g) },
    legacyCloseExit,
  }

  /// Private turn drain transitions outside `App::poll`.
  action privateDrainStep: bool = any {
    drainPrivateTurn(NonStructural),
    drainPrivateTurn(Structural),
    drainPrivateTurn(StructuralWithBindings(1)),
    drainPrivateTurn(StructuralExit),
    finishPrivateDrain(false),
    finishPrivateDrain(true),
  }

  /// Background effect and raster worker completion transitions.
  action workerStep: bool = any {
    { nondet id = ASK_IDS.oneOf(); effectWorkerComplete(id) },
    rasterWorkerReady,
  }

  /// Pump tick (`App::poll`) transitions.
  action pollStep: bool = any {
    beginPoll,
    pollDeliverOpportunity(NonStructural),
    pollDeliverOpportunity(Structural),
    pollDeliverOpportunity(StructuralWithBindings(1)),
    pollDeliverOpportunity(StructuralExit),
    pollDeliverIncoming(NonStructural),
    pollDeliverIncoming(Structural),
    pollDeliverIncoming(StructuralWithBindings(1)),
    pollDeliverIncoming(StructuralExit),
    { nondet id = ASK_IDS.oneOf(); pollDeliverIncomingCancel(id) },
    { nondet id = ASK_IDS.oneOf(); pollDeliverIncomingQueueAsk(id) },
    pollDeliverPrivate(NonStructural),
    pollDeliverPrivate(Structural),
    pollDeliverPrivate(StructuralWithBindings(1)),
    pollDeliverPrivate(StructuralExit),
    endPollCoalescing,
    finishPoll,
    pollAfterExit,
  }

  /// Modal shell dialog (`DIALOG_EVENTS` / `run_queued_dialogs`) transitions.
  action dialogStep: bool = any {
    openQueuedDialog,
    finishModalDialog(false),
    finishModalDialog(true),
  }

  /// Nondeterministic step relation grouped by subsystem so simulation explores
  /// UI events, pump ticks, private drains, workers, and modal dialogs evenly.
  action step: bool = any {
    uiStep,
    privateDrainStep,
    workerStep,
    pollStep,
    dialogStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Domain bounds and structural well-formedness.
  val invTypeOk: bool = and {
    idleTicks >= 0,
    idleTicks <= IDLE_TICKS,
    incomingCount >= 0,
    incomingCount <= MAX_QUEUE,
    privateCount >= 0,
    privateCount <= MAX_QUEUE,
    dialogs.length() >= 0,
    dialogs.length() <= MAX_QUEUE,
    activeEffects.subseteq(ASK_IDS),
    completedEffects.subseteq(activeEffects),
    cancelledAsks.subseteq(usedAskIds),
    usedAskIds.subseteq(ASK_IDS),
    incomingCount + activeEffects.size() <= MAX_QUEUE,
    coalescing == (pollPhase == InPollCoalescing or pollPhase == InPrivateDrain),
    exited implies quitPosted,
    turnCount >= 1,
    flushCount >= 1,
    dialogOpens >= 0,
    maxConcurrentDialogs >= 0,
    match opportunity {
      | NoOpportunity => true
      | SomeOpportunity(g) => g.in(OPP_GENS)
    },
    dialogs.indices().forall(i => validDialogEntry(dialogs[i])),
    match activeDialog {
      | NoDialog => true
      | Active(d) => validDialogEntry(d)
    },
  }

  /// No lost wakeup: if any work is pending and the app has not exited, either
  /// the pump timer is armed or a poll/private-drain cycle is currently running.
  val invNoLostWakeup: bool =
    (hasPendingWork and not(exited)) implies (pumpArmed or pollPhase != IdleLoop)

  /// Modal dialog discipline: at most one modal shell dialog runs at once,
  /// never overlapping, never opened after exit or while `APP` is borrowed.
  val invSingleModalDialog: bool = and {
    maxConcurrentDialogs <= 1,
    not(dialogOpenedWhileExited),
    not(dialogOpenedWhileBorrowed),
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
    not(openedCancelledDialog),
  }

  /// Idle timer means completely settled: when the pump timer has disarmed on a
  /// live app, no deferred sync, private/incoming turn, opportunity, effect,
  /// raster job, or runnable dialog is stranded.
  val invIdleMeansSettled: bool =
    (not(pumpArmed) and not(exited)) implies and {
      not(unsynced),
      privateCount == 0,
      incomingCount == 0,
      opportunity == NoOpportunity,
      activeEffects.size() == 0,
      completedEffects.size() == 0,
      not(rastersPending),
      not(rastersReadyToPublish),
      not(hasRunnableDialog),
      pollPhase == IdleLoop,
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

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invNoLostWakeup,
    invSingleModalDialog,
    invNoStaleCancelledDialog,
    invIdleMeansSettled,
    invStructuralNeverDeferred,
    invExitedStopsTurns,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/host_pump.qnt`)
  // =========================================================================

  /// Coalesces two non-structural effect completions into a single native flush
  /// at the end of one pump tick (mirrors `queued_completions_share_one_native_sync`).
  run coalescedNonStructuralTurnsTest =
    init
      .then(uiTurnStartEffect(1))
      .then(uiTurnStartEffect(2))
      .then(effectWorkerComplete(1))
      .then(effectWorkerComplete(2))
      .expect(flushCount == 3 and turnCount == 3)
      .then(beginPoll)
      .then(pollDeliverIncoming(NonStructural))
      .expect(unsynced and flushCount == 3 and allInvariants)
      .then(pollDeliverIncoming(NonStructural))
      .expect(unsynced and flushCount == 3 and allInvariants)
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(not(unsynced) and flushCount == 4 and turnCount == 5 and allInvariants)

  /// A structural turn mid-coalescing forces an immediate flush without leaving
  /// `unsynced` true, while a following non-structural turn still defers until
  /// the end of the tick (mirrors `structural_turns_still_sync_in_order`).
  run structuralForcesImmediateFlushTest =
    init
      .then(uiTurnStartEffect(1))
      .then(uiTurnStartEffect(2))
      .then(uiTurnStartEffect(3))
      .then(effectWorkerComplete(1))
      .then(effectWorkerComplete(2))
      .then(effectWorkerComplete(3))
      .expect(flushCount == 4)
      .then(beginPoll)
      .then(pollDeliverIncoming(NonStructural))
      .expect(unsynced and flushCount == 4 and allInvariants)
      .then(pollDeliverIncoming(Structural))
      .expect(not(unsynced) and flushCount == 5 and lastTurnStructural and allInvariants)
      .then(pollDeliverIncoming(NonStructural))
      .expect(unsynced and flushCount == 5 and allInvariants)
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(not(unsynced) and flushCount == 6 and allInvariants)

  /// Mounting images flushes immediately, queues two raster-binding private turns,
  /// drains them coalesced into one flush (`effects-4`), waits for the raster
  /// worker, publishes in one tick, and only then settles to idle.
  run rasterBindingsDrainBeforeIdleTest =
    init
      .then(uiEventTurn(StructuralWithBindings(2)))
      .expect(pollPhase == InPrivateDrain and privateCount == 2 and flushCount == 2 and allInvariants)
      .then(drainPrivateTurn(NonStructural))
      .expect(unsynced and privateCount == 1 and flushCount == 2 and allInvariants)
      .then(drainPrivateTurn(NonStructural))
      .expect(unsynced and privateCount == 0 and flushCount == 2 and allInvariants)
      .then(finishPrivateDrain(true))
      .expect(pollPhase == IdleLoop and not(unsynced) and flushCount == 3 and rastersPending and allInvariants)
      // Worker still busy -> poll tick must keep pump armed and idleTicks == 0.
      .then(beginPoll)
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(pumpArmed and idleTicks == 0 and rastersPending and allInvariants)
      // Worker finishes -> next poll publishes raster in one flush.
      .then(rasterWorkerReady)
      .then(beginPoll)
      .expect(unsynced and allInvariants)
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(not(unsynced) and flushCount == 4 and idleTicks == 1 and allInvariants)

  /// Modal dialog lifecycle: queue two ask dialogs, cancel the second ask before
  /// it opens, open and finish the first safely without re-entrancy, and verify
  /// the cancelled ask never opens.
  run modalDialogQueueCancelAndRunTest =
    init
      .then(uiTurnQueueAskDialog(1))
      .then(uiTurnQueueAskDialog(2))
      .expect(dialogs.length() == 2 and dialogMsgPending and allInvariants)
      .then(uiTurnCancelAsk(2))
      .expect(dialogs.length() == 1 and 2.in(cancelledAsks) and allInvariants)
      .then(openQueuedDialog)
      .expect(activeDialog == Active(AskDialog(1)) and not(dialogMsgPending) and dialogOpens == 1 and allInvariants)
      // Pump ticks may safely run while the modal shell dialog is open.
      .then(beginPoll)
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(activeDialog == Active(AskDialog(1)) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and incomingCount == 1 and pumpArmed and dialogOpens == 1 and allInvariants)
      .then(beginPoll)
      .then(pollDeliverIncoming(NonStructural))
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(incomingCount == 0 and not(openedCancelledDialog) and allInvariants)

  /// Idle countdown disarms the pump timer after `IDLE_TICKS` ticks, and a
  /// subsequent UI/effect turn or opportunity re-arms it (mirrors
  /// `idle_pump_stops_its_timer_until_work_arrives`).
  run idleDisarmAndRewakeTest =
    init
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .expect(pumpArmed and idleTicks == 1 and allInvariants)
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .expect(pumpArmed and idleTicks == 2 and allInvariants)
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .expect(not(pumpArmed) and idleTicks == IDLE_TICKS and allInvariants)
      // A UI turn scheduling an opportunity immediately re-arms the pump.
      .then(uiTurnScheduleOpportunity(1))
      .expect(pumpArmed and idleTicks == 0 and opportunity == SomeOpportunity(1) and allInvariants)
      .then(beginPoll)
      .then(pollDeliverOpportunity(NonStructural))
      .then(endPollCoalescing)
      .then(finishPoll)
      .expect(opportunity == NoOpportunity and allInvariants)

  /// While a modal dialog sits open, idle pump ticks may disarm the timer; when
  /// the dialog finishes, `run_queued_dialogs` calls `app.wake()` so the
  /// resulting `incoming` answer is never stranded (`window/mod.rs:2228`).
  run modalDialogIdleDisarmAndRewakeTest =
    init
      .then(uiClickPickerButton)
      .then(openQueuedDialog)
      .expect(activeDialog == Active(ControlDialog) and pumpArmed and allInvariants)
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .then(beginPoll).then(endPollCoalescing).then(finishPoll)
      .expect(activeDialog == Active(ControlDialog) and not(pumpArmed) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and incomingCount == 1 and pumpArmed and idleTicks == 0 and allInvariants)

  /// Clean exit halts further Roc turns and prevents any queued modal dialog
  /// from opening after exit.
  run cleanExitHaltsTurnsAndDialogsTest =
    init
      .then(uiTurnQueueAskDialog(1))
      .then(uiEventTurn(StructuralExit))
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
      .then(uiTurnQueueAskDialog(1))
      .then(openQueuedDialog)
      .expect(activeDialog == Active(AskDialog(1)) and allInvariants)
      .then(uiTurnCancelAsk(1))
      .expect(activeDialog == Active(AskDialog(1)) and 1.in(cancelledAsks) and allInvariants)
      .then(finishModalDialog(true))
      .expect(activeDialog == NoDialog and incomingCount == 0 and allInvariants)
}
