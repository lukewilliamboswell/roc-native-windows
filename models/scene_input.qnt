// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of `host-scene` (`host/crates/host-scene`):
 * pointer capture (`CapturePolicy::OnPress`, `cancel_capture`), `LatestMove`
 * coalescing, focus validity and Tab traversal, IME preedit-vs-controlled-sync
 * guard (`TextEditState::sync_controlled_value`, `ime_start_composition`,
 * `ime_preedit`, `ime_commit`, `ime_end_composition`), and property transition
 * + damage tracking lifecycle (`step_transitions`, `clear_damage`).
 *
 * One model, one crate: `host-scene`.
 * Property test mirror: `host/crates/host-scene/tests/scene_input_model.rs`.
 */
module scene_input {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Bounded node IDs in the scene (`1`: button/capture box, `2`: slider/capture
  /// box, `3`: `prim-text-edit`).
  pure val NODE_IDS: Set[int] = Set(1, 2, 3)

  /// Subset of nodes that are `prim-text-edit` controls.
  pure val EDIT_IDS: Set[int] = Set(3)

  /// Abstract controlled text values (`0..2`).
  pure val TEXT_VALS: Set[int] = Set(0, 1, 2)

  /// Abstract `max-length` caps (`-1` = unlimited, `2` / `4` = scalar caps).
  pure val MAX_LENGTH_VALS: Set[int] = Set(-1, 2, 4)

  /// Abstract selection scalar index inputs (including out-of-bounds `5` to exercise clamping).
  pure val SEL_IDX_VALS: Set[int] = Set(0, 2, 5)

  /// Abstract property values for transitions (`0..2`).
  pure val PROP_VALS: Set[int] = Set(0, 1, 2)

  /// Bounded clock ceiling for simulation traces.
  pure val MAX_TIME: int = 30

  /// Fixed transition duration in ticks.
  pure val TRANSITION_DUR: int = 3

  /// Pointer capture state (`Scene.captured`).
  type CaptureState =
    | NoCapture
    | Captured({ nodeId: int, dragId: int })

  /// Coalesced pending move (`Scene.pending_move`).
  type PendingMoveState =
    | NoMove
    | SomeMove({ nodeId: int, seq: int })

  /// Focus state (`Scene.focused`).
  type FocusState =
    | NoFocus
    | Focused(int)

  /// Terminal lifecycle state of each captured press (`dragId`).
  type DragPhase =
    | DragOpen
    | DragEndedUp
    | DragEndedCancel

  /// Retained node projection (`host_scene::SceneNode`).
  type SceneNodeState = {
    live: bool,
    isEdit: bool,
    enabled: bool,
    focusable: bool,
    captureOnPress: bool,
    // TextEdit IME & controlled value fields (`TextEditState`).
    composing: bool,
    hasPreedit: bool,
    committedText: int,
    committedLen: int,
    preeditLen: int,
    maxLength: int,        // -1 = unlimited, >= 0 = Unicode scalar cap
    selAnchor: int,        // 0..=committedLen
    selFocus: int,         // 0..=committedLen
    pendingSync: int,      // -1 = none, >= 0 = deferred controlled value
    pendingSelAnchor: int, // -1 = none, >= 0 = deferred controlled selection anchor
    pendingSelFocus: int,  // -1 = none, >= 0 = deferred controlled selection focus
    // Property transition fields (`NodeTransitions`).
    hasTransitionSpec: bool,
    targetVal: int,
    animActive: bool,
    animEndMs: int,
  }

  // =========================================================================
  // 2. State Variables (grounded in `host_scene::Scene`)
  // =========================================================================

  /// Whether the host window is active (`Scene.window_active`).
  var windowActive: bool

  /// Whether a modal blocks input (`Scene.modal_blocked`).
  var modalBlocked: bool

  /// Retained nodes indexed by `NODE_IDS` (`Scene.nodes`).
  var nodes: int -> SceneNodeState

  /// Focused node (`Scene.focused`).
  var focused: FocusState

  /// Pointer capture owner (`Scene.captured`).
  var captured: CaptureState

  /// Coalesced latest move waiting to flush (`Scene.pending_move`).
  var pendingMove: PendingMoveState

  /// Monotonic scene clock in ms (`Scene.now_ms`).
  var nowMs: int

  /// Whether damage rects are currently dirty (`Scene.damage.is_dirty()`).
  var damageDirty: bool

  /// Monotonic event sequence number.
  var nextSeq: int

  /// Monotonic captured-press gesture ID.
  var nextDragId: int

  // --- Ghost / Specification Observers -------------------------------------

  /// Lifecycle of every captured press `dragId`.
  var dragLedger: int -> DragPhase

  /// True iff any captured press emitted both `Up` and `Cancel` (or two terminals).
  var duplicateTerminal: bool

  /// True iff a terminal `Up` or `Cancel` was ever emitted while a `pendingMove`
  /// was still unflushed.
  var terminalBeforeMoveFlush: bool

  /// True iff `sync_controlled_value` ever overwrote `committedText` while
  /// `composing` was true.
  var imeClobbered: bool

  /// True iff `ime_end_composition` finished with an unresolved `pendingSync`.
  var imeDroppedPending: bool

  /// True iff `sync_controlled_selection` ever clobbered selection during IME
  /// composition or `ime_end_composition` dropped a deferred selection.
  var selectionImeViolated: bool

  /// True iff user insert / `ime_commit` ever exceeded `maxLength` or active IME
  /// preedit was truncated by `maxLength`.
  var maxLengthViolated: bool

  /// True iff `step_transitions` ever stepped an active transition without
  /// marking `damageDirty`.
  var transitionMissedDamage: bool

  /// Witness counters for deterministic tests.
  var pointerUpCount: int
  var pointerCancelCount: int
  var moveCoalescedCount: int
  var imeDeferredCount: int
  var imeSettledCount: int
  var selDeferredCount: int
  var selSettledCount: int
  var transitionStepCount: int

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def minInt(a: int, b: int): int = if (a <= b) a else b
  pure def maxInt(a: int, b: int): int = if (a >= b) a else b
  pure def absDiff(a: int, b: int): int = if (a >= b) a - b else b - a
  pure def clampInt(v: int, lo: int, hi: int): int = maxInt(lo, minInt(v, hi))

  /// Scalar length of abstract controlled text value `v`.
  pure def textValLen(v: int): int = if (v == 0) 0 else if (v == 1) 2 else 4

  /// `Scene::input_open`
  pure def inputOpen(active: bool, blocked: bool): bool =
    active and not(blocked)

  /// `SceneNode::is_focus_eligible`
  pure def isFocusEligible(n: SceneNodeState): bool =
    n.live and n.enabled and (n.focusable or n.isEdit)

  /// `Scene::is_capture_eligible`
  pure def isCaptureEligible(
    n: SceneNodeState,
    active: bool,
    blocked: bool
  ): bool =
    inputOpen(active, blocked) and n.live and n.enabled and n.captureOnPress

  /// `Scene::has_active_transitions`
  pure def anyActiveTransition(ns: int -> SceneNodeState): bool =
    NODE_IDS.exists(id => ns.get(id).live and ns.get(id).animActive)

  /// Reconcile `focused` after a tree/attr mutation (`Scene::reconcile_input_state`).
  pure def reconcileFocus(
    cur: FocusState,
    ns: int -> SceneNodeState
  ): FocusState =
    match cur {
      | NoFocus => NoFocus
      | Focused(id) =>
          if (isFocusEligible(ns.get(id))) Focused(id) else NoFocus
    }

  /// Next live focusable node in `NODE_IDS` order (`Scene::focus_next`).
  pure def nextFocusable(cur: FocusState, ns: int -> SceneNodeState): FocusState =
    val order = List(1, 2, 3).select(id => isFocusEligible(ns.get(id)))
    if (order.length() == 0) {
      NoFocus
    } else {
      match cur {
        | NoFocus => Focused(order[0])
        | Focused(f) =>
            if (order.length() == 1) Focused(order[0])
            else if (order[0] == f) Focused(order[1])
            else if (order.length() == 3 and order[1] == f) Focused(order[2])
            else Focused(order[0])
      }
    }

  /// Cancel active capture if any (`Scene::cancel_capture`).
  pure def computeCancelCapture(
    cap: CaptureState,
    ledger: int -> DragPhase,
    dup: bool,
    cancels: int
  ): {
    captured: CaptureState,
    ledger: int -> DragPhase,
    duplicateTerminal: bool,
    pointerCancelCount: int,
  } =
    match cap {
      | NoCapture => {
          captured: NoCapture,
          ledger: ledger,
          duplicateTerminal: dup,
          pointerCancelCount: cancels,
        }
      | Captured(c) =>
          val prev = ledger.get(c.dragId)
          {
            captured: NoCapture,
            ledger: ledger.put(c.dragId, DragEndedCancel),
            duplicateTerminal: dup or (prev != DragOpen),
            pointerCancelCount: cancels + 1,
          }
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    windowActive' = true,
    modalBlocked' = false,
    nodes' = Map(
      1 -> {
        live: true,
        isEdit: false,
        enabled: true,
        focusable: true,
        captureOnPress: true,
        composing: false,
        hasPreedit: false,
        committedText: 0,
        committedLen: 0,
        preeditLen: 0,
        maxLength: -1,
        selAnchor: 0,
        selFocus: 0,
        pendingSync: -1,
        pendingSelAnchor: -1,
        pendingSelFocus: -1,
        hasTransitionSpec: true,
        targetVal: 0,
        animActive: false,
        animEndMs: 0,
      },
      2 -> {
        live: true,
        isEdit: false,
        enabled: true,
        focusable: true,
        captureOnPress: true,
        composing: false,
        hasPreedit: false,
        committedText: 0,
        committedLen: 0,
        preeditLen: 0,
        maxLength: -1,
        selAnchor: 0,
        selFocus: 0,
        pendingSync: -1,
        pendingSelAnchor: -1,
        pendingSelFocus: -1,
        hasTransitionSpec: true,
        targetVal: 0,
        animActive: false,
        animEndMs: 0,
      },
      3 -> {
        live: true,
        isEdit: true,
        enabled: true,
        focusable: true,
        captureOnPress: false,
        composing: false,
        hasPreedit: false,
        committedText: 0,
        committedLen: 0,
        preeditLen: 0,
        maxLength: -1,
        selAnchor: 0,
        selFocus: 0,
        pendingSync: -1,
        pendingSelAnchor: -1,
        pendingSelFocus: -1,
        hasTransitionSpec: false,
        targetVal: 0,
        animActive: false,
        animEndMs: 0,
      }
    ),
    focused' = NoFocus,
    captured' = NoCapture,
    pendingMove' = NoMove,
    nowMs' = 0,
    damageDirty' = true,
    nextSeq' = 1,
    nextDragId' = 1,
    dragLedger' = Map(),
    duplicateTerminal' = false,
    terminalBeforeMoveFlush' = false,
    imeClobbered' = false,
    imeDroppedPending' = false,
    selectionImeViolated' = false,
    maxLengthViolated' = false,
    transitionMissedDamage' = false,
    pointerUpCount' = 0,
    pointerCancelCount' = 0,
    moveCoalescedCount' = 0,
    imeDeferredCount' = 0,
    imeSettledCount' = 0,
    selDeferredCount' = 0,
    selSettledCount' = 0,
    transitionStepCount' = 0,
  }

  // --- 4a. Pointer Capture & Coalescing Actions ----------------------------

  /// `Scene::pointer_down` on node `id`.
  action pointerDown(id: int): bool = all {
    id.in(NODE_IDS),
    inputOpen(windowActive, modalBlocked),
    val n = nodes.get(id)
    all {
      n.live,
      n.enabled,
      // Flush any coalesced move and cancel prior capture before acquiring a new one.
      val cancelled = computeCancelCapture(
        captured, dragLedger, duplicateTerminal, pointerCancelCount
      )
      val willCap = n.captureOnPress
      val dId = nextDragId
      val nextCap =
        if (willCap) Captured({ nodeId: id, dragId: dId }) else NoCapture
      val nextLedger =
        if (willCap) cancelled.ledger.put(dId, DragOpen) else cancelled.ledger
      val nextFoc = if (isFocusEligible(n)) Focused(id) else focused
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes,
        focused' = nextFoc,
        captured' = nextCap,
        pendingMove' = NoMove,
        nowMs' = nowMs,
        damageDirty' = (damageDirty or (nextFoc != focused)),
        nextSeq' = nextSeq + 1,
        nextDragId' = if (willCap) nextDragId + 1 else nextDragId,
        dragLedger' = nextLedger,
        duplicateTerminal' = cancelled.duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = cancelled.pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::pointer_move` targeting captured node (or `hitId` when uncaptured).
  /// Consecutive moves for the same target coalesce via `LatestMove`.
  action pointerMove(hitId: int): bool = all {
    hitId.in(NODE_IDS),
    inputOpen(windowActive, modalBlocked),
    val target = match captured {
      | Captured(c) => c.nodeId
      | NoCapture => hitId
    }
    val n = nodes.get(target)
    all {
      n.live,
      n.enabled,
      val coalesced = match pendingMove {
        | SomeMove(m) => m.nodeId == target
        | NoMove => false
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes,
        focused' = focused,
        captured' = captured,
        pendingMove' = SomeMove({ nodeId: target, seq: nextSeq }),
        nowMs' = nowMs,
        damageDirty' = damageDirty,
        nextSeq' = nextSeq + 1,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = if (coalesced) moveCoalescedCount + 1 else moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::pointer_up`: flushes `pendingMove`, releases capture, emits terminal `Up`.
  action pointerUp: bool = all {
    inputOpen(windowActive, modalBlocked),
    captured != NoCapture,
    val dId = match captured {
      | Captured(c) => c.dragId
      | NoCapture => 0
    }
    val prev = dragLedger.get(dId)
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      nodes' = nodes,
      focused' = focused,
      captured' = NoCapture,
      pendingMove' = NoMove,
      nowMs' = nowMs,
      damageDirty' = damageDirty,
      nextSeq' = nextSeq + 1,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger.put(dId, DragEndedUp),
      duplicateTerminal' = (duplicateTerminal or (prev != DragOpen)),
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = transitionMissedDamage,
      pointerUpCount' = pointerUpCount + 1,
      pointerCancelCount' = pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = transitionStepCount,
    }
  }

  /// `Scene::cancel_capture` (external `WM_CAPTURECHANGED`, deactivation, modal).
  action cancelCapture: bool = all {
    captured != NoCapture,
    val cancelled = computeCancelCapture(
      captured, dragLedger, duplicateTerminal, pointerCancelCount
    )
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      nodes' = nodes,
      focused' = focused,
      captured' = cancelled.captured,
      pendingMove' = NoMove,
      nowMs' = nowMs,
      damageDirty' = damageDirty,
      nextSeq' = nextSeq + 1,
      nextDragId' = nextDragId,
      dragLedger' = cancelled.ledger,
      duplicateTerminal' = cancelled.duplicateTerminal,
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = transitionMissedDamage,
      pointerUpCount' = pointerUpCount,
      pointerCancelCount' = cancelled.pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = transitionStepCount,
    }
  }

  /// `Scene::set_window_active` / `Scene::set_modal_blocked`.
  action setInputGate(active: bool, blocked: bool): bool = all {
    (active != windowActive) or (blocked != modalBlocked),
    val closing = not(inputOpen(active, blocked))
    val cancelled =
      if (closing)
        computeCancelCapture(captured, dragLedger, duplicateTerminal, pointerCancelCount)
      else
        {
          captured: captured,
          ledger: dragLedger,
          duplicateTerminal: duplicateTerminal,
          pointerCancelCount: pointerCancelCount,
        }
    all {
      windowActive' = active,
      modalBlocked' = blocked,
      nodes' = nodes,
      focused' = focused,
      captured' = cancelled.captured,
      pendingMove' = if (closing) NoMove else pendingMove,
      nowMs' = nowMs,
      damageDirty' = damageDirty,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = cancelled.ledger,
      duplicateTerminal' = cancelled.duplicateTerminal,
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = transitionMissedDamage,
      pointerUpCount' = pointerUpCount,
      pointerCancelCount' = cancelled.pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = transitionStepCount,
    }
  }

  // --- 4b. Focus & Tree Lifecycle Actions ----------------------------------

  /// `Scene::focus_next` (`Tab`).
  action focusNext: bool = all {
    inputOpen(windowActive, modalBlocked),
    val nextFoc = nextFocusable(focused, nodes)
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      nodes' = nodes,
      focused' = nextFoc,
      captured' = captured,
      pendingMove' = pendingMove,
      nowMs' = nowMs,
      damageDirty' = (damageDirty or (nextFoc != focused)),
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger,
      duplicateTerminal' = duplicateTerminal,
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = transitionMissedDamage,
      pointerUpCount' = pointerUpCount,
      pointerCancelCount' = pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = transitionStepCount,
    }
  }

  /// `Scene::remove_node` / `Scene::create_node` toggle on node `id`.
  action toggleLive(id: int): bool = all {
    id.in(NODE_IDS),
    val cur = nodes.get(id)
    val nextLive = not(cur.live)
    val updatedNode = {
      ...cur,
      live: nextLive,
      composing: if (nextLive) cur.composing else false,
      hasPreedit: if (nextLive) cur.hasPreedit else false,
      preeditLen: if (nextLive) cur.preeditLen else 0,
      pendingSync: if (nextLive) cur.pendingSync else -1,
      pendingSelAnchor: if (nextLive) cur.pendingSelAnchor else -1,
      pendingSelFocus: if (nextLive) cur.pendingSelFocus else -1,
      animActive: if (nextLive) cur.animActive else false,
    }
    val nextNodes = nodes.put(id, updatedNode)
    val capInvalid = match captured {
      | Captured(c) => not(isCaptureEligible(nextNodes.get(c.nodeId), windowActive, modalBlocked))
      | NoCapture => false
    }
    val cancelled =
      if (capInvalid)
        computeCancelCapture(captured, dragLedger, duplicateTerminal, pointerCancelCount)
      else
        {
          captured: captured,
          ledger: dragLedger,
          duplicateTerminal: duplicateTerminal,
          pointerCancelCount: pointerCancelCount,
        }
    val nextPendingMove = match pendingMove {
      | SomeMove(m) => if (m.nodeId == id and not(nextLive)) NoMove else pendingMove
      | NoMove => NoMove
    }
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      nodes' = nextNodes,
      focused' = reconcileFocus(focused, nextNodes),
      captured' = cancelled.captured,
      pendingMove' = if (capInvalid) NoMove else nextPendingMove,
      nowMs' = nowMs,
      damageDirty' = true,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = cancelled.ledger,
      duplicateTerminal' = cancelled.duplicateTerminal,
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = transitionMissedDamage,
      pointerUpCount' = pointerUpCount,
      pointerCancelCount' = cancelled.pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = transitionStepCount,
    }
  }

  /// `Scene::set_attr("a11y-disabled" | "enabled")` toggle on live node `id`.
  action toggleEnabled(id: int): bool = all {
    id.in(NODE_IDS),
    val cur = nodes.get(id)
    all {
      cur.live,
      val nextEnabled = not(cur.enabled)
      val nextNodes = nodes.put(id, { ...cur, enabled: nextEnabled })
      val capInvalid = match captured {
        | Captured(c) => not(isCaptureEligible(nextNodes.get(c.nodeId), windowActive, modalBlocked))
        | NoCapture => false
      }
      val cancelled =
        if (capInvalid)
          computeCancelCapture(captured, dragLedger, duplicateTerminal, pointerCancelCount)
        else
          {
            captured: captured,
            ledger: dragLedger,
            duplicateTerminal: duplicateTerminal,
            pointerCancelCount: pointerCancelCount,
          }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nextNodes,
        focused' = reconcileFocus(focused, nextNodes),
        captured' = cancelled.captured,
        pendingMove' = if (capInvalid) NoMove else pendingMove,
        nowMs' = nowMs,
        damageDirty' = true,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = cancelled.ledger,
        duplicateTerminal' = cancelled.duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = cancelled.pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  // --- 4c. IME Preedit, Max-Length & Controlled Sync Actions ---------------

  /// `Scene::set_attr("max-length", ...)` on a live edit node.
  action setMaxLength(id: int, cap: int): bool = all {
    id.in(EDIT_IDS),
    cap.in(MAX_LENGTH_VALS),
    val cur = nodes.get(id)
    all {
      cur.live,
      val updated = { ...cur, maxLength: cap }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = damageDirty,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::text_input` / `paste_text` -> `TextEditState::insert_str` enforcing
  /// `max_length` (Unicode scalar cap) cleanly when not composing.
  action userInsertText(id: int, insertLen: int): bool = all {
    id.in(EDIT_IDS),
    insertLen.in(Set(1, 3)),
    focused == Focused(id),
    inputOpen(windowActive, modalBlocked),
    val cur = nodes.get(id)
    all {
      cur.live,
      cur.enabled,
      not(cur.composing),
      val selected = absDiff(cur.selAnchor, cur.selFocus)
      val remaining = maxInt(0, cur.committedLen - selected)
      val allowed =
        if (cur.maxLength == -1) insertLen
        else maxInt(0, cur.maxLength - remaining)
      val added = minInt(insertLen, allowed)
      val nextLen = if (added > 0) remaining + added else cur.committedLen
      val selStart = minInt(cur.selAnchor, cur.selFocus)
      val nextCaret = if (added > 0) clampInt(selStart + added, 0, nextLen) else cur.selFocus
      val nextAnchor = if (added > 0) nextCaret else cur.selAnchor
      val violated = (cur.maxLength != -1 and cur.committedLen <= cur.maxLength and nextLen > cur.maxLength)
      val updated = {
        ...cur,
        committedLen: nextLen,
        selAnchor: nextAnchor,
        selFocus: nextCaret,
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = (damageDirty or added > 0),
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = (maxLengthViolated or violated),
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::ime_start_composition` + `ime_preedit` on a focused live edit node.
  /// Active IME preedit is NEVER truncated by `maxLength`.
  action imeStartOrPreedit(id: int, nonEmptyPreedit: bool): bool = all {
    id.in(EDIT_IDS),
    focused == Focused(id),
    val cur = nodes.get(id)
    all {
      cur.live,
      cur.enabled,
      val nextPreeditLen = if (nonEmptyPreedit) 5 else 0
      val updated = {
        ...cur,
        composing: true,
        hasPreedit: nonEmptyPreedit,
        preeditLen: nextPreeditLen,
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = true,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = (maxLengthViolated or (nonEmptyPreedit and updated.preeditLen != 5)),
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::set_text` / `set_attr("value", ...)` -> `TextEditState::sync_controlled_value`.
  /// Defers when `composing` is true so active IME preedit is never clobbered.
  action syncControlledValue(id: int, newVal: int): bool = all {
    id.in(EDIT_IDS),
    newVal.in(TEXT_VALS),
    val cur = nodes.get(id)
    all {
      cur.live,
      val deferred = cur.composing
      val nextLen = textValLen(newVal)
      val updated =
        if (deferred) {
          { ...cur, pendingSync: newVal }
        } else {
          {
            ...cur,
            committedText: newVal,
            committedLen: nextLen,
            selAnchor: clampInt(cur.selAnchor, 0, nextLen),
            selFocus: clampInt(cur.selFocus, 0, nextLen),
          }
        }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = if (deferred) damageDirty else (damageDirty or cur.committedText != newVal),
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = if (deferred) imeDeferredCount + 1 else imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::set_attr("selection-range", ...)` -> `TextEditState::sync_controlled_selection`.
  /// Defers when `composing` is true so active IME composition is never clobbered;
  /// clamps scalar indices to `0..=committedLen` when applied immediately.
  action syncControlledSelection(id: int, anchor: int, focus: int): bool = all {
    id.in(EDIT_IDS),
    anchor.in(SEL_IDX_VALS),
    focus.in(SEL_IDX_VALS),
    val cur = nodes.get(id)
    all {
      cur.live,
      val deferred = cur.composing
      val clampedA = clampInt(anchor, 0, cur.committedLen)
      val clampedF = clampInt(focus, 0, cur.committedLen)
      val updated =
        if (deferred) {
          { ...cur, pendingSelAnchor: anchor, pendingSelFocus: focus }
        } else {
          { ...cur, selAnchor: clampedA, selFocus: clampedF }
        }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = if (deferred) damageDirty else (damageDirty or cur.selAnchor != clampedA or cur.selFocus != clampedF),
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = if (deferred) selDeferredCount + 1 else selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::ime_commit`: clears preedit, enforces `maxLength` on committed text,
  /// and supersedes stale `pendingSync` and `pendingSel`.
  action imeCommit(id: int, commitVal: int): bool = all {
    id.in(EDIT_IDS),
    commitVal.in(TEXT_VALS),
    val cur = nodes.get(id)
    all {
      cur.live,
      cur.enabled,
      cur.composing,
      val hadPending = cur.pendingSync != -1
      val hadPendingSel = cur.pendingSelAnchor != -1
      val commitChars = textValLen(commitVal)
      val selected = absDiff(cur.selAnchor, cur.selFocus)
      val remaining = maxInt(0, cur.committedLen - selected)
      val allowed =
        if (cur.maxLength == -1) commitChars
        else maxInt(0, cur.maxLength - remaining)
      val added = minInt(commitChars, allowed)
      val nextLen = if (added > 0) remaining + added else cur.committedLen
      val selStart = minInt(cur.selAnchor, cur.selFocus)
      val nextCaret = if (added > 0) clampInt(selStart + added, 0, nextLen) else clampInt(cur.selFocus, 0, nextLen)
      val nextAnchor = if (added > 0) nextCaret else clampInt(cur.selAnchor, 0, nextLen)
      val violated = (cur.maxLength != -1 and cur.committedLen <= cur.maxLength and nextLen > cur.maxLength)
      val updated = {
        ...cur,
        hasPreedit: false,
        preeditLen: 0,
        committedText: commitVal,
        committedLen: nextLen,
        selAnchor: nextAnchor,
        selFocus: nextCaret,
        pendingSync: -1,
        pendingSelAnchor: -1,
        pendingSelFocus: -1,
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = true,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = (maxLengthViolated or violated),
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = if (hadPending) imeSettledCount + 1 else imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = if (hadPendingSel) selSettledCount + 1 else selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::ime_end_composition`: clears preedit and settles any deferred value
  /// sync and deferred controlled selection.
  action imeEndComposition(id: int): bool = all {
    id.in(EDIT_IDS),
    val cur = nodes.get(id)
    all {
      cur.live,
      cur.composing,
      val hadPending = cur.pendingSync != -1
      val hadPendingSel = cur.pendingSelAnchor != -1
      val nextCommitted = if (hadPending) cur.pendingSync else cur.committedText
      val nextLen = if (hadPending) textValLen(cur.pendingSync) else cur.committedLen
      val nextAnchor =
        if (hadPendingSel) clampInt(cur.pendingSelAnchor, 0, nextLen)
        else clampInt(cur.selAnchor, 0, nextLen)
      val nextFocus =
        if (hadPendingSel) clampInt(cur.pendingSelFocus, 0, nextLen)
        else clampInt(cur.selFocus, 0, nextLen)
      val updated = {
        ...cur,
        composing: false,
        hasPreedit: false,
        preeditLen: 0,
        committedText: nextCommitted,
        committedLen: nextLen,
        selAnchor: nextAnchor,
        selFocus: nextFocus,
        pendingSync: -1,
        pendingSelAnchor: -1,
        pendingSelFocus: -1,
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = (damageDirty or hadPending or hadPendingSel or cur.hasPreedit),
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = if (hadPending) imeSettledCount + 1 else imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = if (hadPendingSel) selSettledCount + 1 else selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  // --- 4d. Transitions & Damage Lifecycle Actions --------------------------

  /// `Scene::set_attr` changing a transitioning visual property on node `id`.
  action startTransition(id: int, newVal: int): bool = all {
    id.in(NODE_IDS),
    newVal.in(PROP_VALS),
    nowMs + TRANSITION_DUR <= MAX_TIME,
    val cur = nodes.get(id)
    all {
      cur.live,
      cur.hasTransitionSpec,
      cur.targetVal != newVal,
      val updated = {
        ...cur,
        targetVal: newVal,
        animActive: true,
        animEndMs: nowMs + TRANSITION_DUR,
      }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        nodes' = nodes.put(id, updated),
        focused' = focused,
        captured' = captured,
        pendingMove' = pendingMove,
        nowMs' = nowMs,
        damageDirty' = true,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        duplicateTerminal' = duplicateTerminal,
        terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        selectionImeViolated' = selectionImeViolated,
        maxLengthViolated' = maxLengthViolated,
        transitionMissedDamage' = transitionMissedDamage,
        pointerUpCount' = pointerUpCount,
        pointerCancelCount' = pointerCancelCount,
        moveCoalescedCount' = moveCoalescedCount,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
        selDeferredCount' = selDeferredCount,
        selSettledCount' = selSettledCount,
        transitionStepCount' = transitionStepCount,
      }
    }
  }

  /// `Scene::step_transitions(nowMs + dt)`.
  action stepTransitions(dt: int): bool = all {
    dt.in(Set(1, 2, 3)),
    nowMs + dt <= MAX_TIME,
    val nextNow = nowMs + dt
    val hadActive = anyActiveTransition(nodes)
    val nextNodes = NODE_IDS.mapBy(id => {
      val n = nodes.get(id)
      if (n.live and n.animActive) {
        if (nextNow >= n.animEndMs) {
          { ...n, animActive: false }
        } else {
          n
        }
      } else {
        n
      }
    })
    val nextDirty = damageDirty or hadActive
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      nodes' = nextNodes,
      focused' = focused,
      captured' = captured,
      pendingMove' = pendingMove,
      nowMs' = nextNow,
      damageDirty' = nextDirty,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger,
      duplicateTerminal' = duplicateTerminal,
      terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      selectionImeViolated' = selectionImeViolated,
      maxLengthViolated' = maxLengthViolated,
      transitionMissedDamage' = (transitionMissedDamage or (hadActive and not(nextDirty))),
      pointerUpCount' = pointerUpCount,
      pointerCancelCount' = pointerCancelCount,
      moveCoalescedCount' = moveCoalescedCount,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
      selDeferredCount' = selDeferredCount,
      selSettledCount' = selSettledCount,
      transitionStepCount' = if (hadActive) transitionStepCount + 1 else transitionStepCount,
    }
  }

  /// `Scene::clear_damage` after rendering & presenting a frame.
  action clearDamage: bool = all {
    damageDirty,
    windowActive' = windowActive,
    modalBlocked' = modalBlocked,
    nodes' = nodes,
    focused' = focused,
    captured' = captured,
    pendingMove' = pendingMove,
    nowMs' = nowMs,
    damageDirty' = false,
    nextSeq' = nextSeq,
    nextDragId' = nextDragId,
    dragLedger' = dragLedger,
    duplicateTerminal' = duplicateTerminal,
    terminalBeforeMoveFlush' = terminalBeforeMoveFlush,
    imeClobbered' = imeClobbered,
    imeDroppedPending' = imeDroppedPending,
    selectionImeViolated' = selectionImeViolated,
    maxLengthViolated' = maxLengthViolated,
    transitionMissedDamage' = transitionMissedDamage,
    pointerUpCount' = pointerUpCount,
    pointerCancelCount' = pointerCancelCount,
    moveCoalescedCount' = moveCoalescedCount,
    imeDeferredCount' = imeDeferredCount,
    imeSettledCount' = imeSettledCount,
    selDeferredCount' = selDeferredCount,
    selSettledCount' = selSettledCount,
    transitionStepCount' = transitionStepCount,
  }

  /// Top-level nondeterministic step grouped by subsystem for balanced sampling.
  action step: bool = any {
    // Pointer capture & coalescing
    any {
      nondet id = NODE_IDS.oneOf()
      pointerDown(id),
      nondet hit = NODE_IDS.oneOf()
      pointerMove(hit),
      pointerUp,
      cancelCapture,
      nondet active = Set(true, false).oneOf()
      nondet blocked = Set(true, false).oneOf()
      setInputGate(active, blocked),
    },
    // Focus & tree lifecycle
    any {
      focusNext,
      nondet id = NODE_IDS.oneOf()
      toggleLive(id),
      nondet id = NODE_IDS.oneOf()
      toggleEnabled(id),
    },
    // IME preedit, max-length & controlled sync
    any {
      nondet id = EDIT_IDS.oneOf()
      nondet cap = MAX_LENGTH_VALS.oneOf()
      setMaxLength(id, cap),
      nondet id = EDIT_IDS.oneOf()
      nondet n = Set(1, 3).oneOf()
      userInsertText(id, n),
      nondet id = EDIT_IDS.oneOf()
      nondet nonEmpty = Set(true, false).oneOf()
      imeStartOrPreedit(id, nonEmpty),
      nondet id = EDIT_IDS.oneOf()
      nondet v = TEXT_VALS.oneOf()
      syncControlledValue(id, v),
      nondet id = EDIT_IDS.oneOf()
      nondet a = SEL_IDX_VALS.oneOf()
      nondet f = SEL_IDX_VALS.oneOf()
      syncControlledSelection(id, a, f),
      nondet id = EDIT_IDS.oneOf()
      nondet v = TEXT_VALS.oneOf()
      imeCommit(id, v),
      nondet id = EDIT_IDS.oneOf()
      imeEndComposition(id),
    },
    // Transitions & damage lifecycle
    any {
      nondet id = NODE_IDS.oneOf()
      nondet v = PROP_VALS.oneOf()
      startTransition(id, v),
      nondet dt = Set(1, 2, 3).oneOf()
      stepTransitions(dt),
      clearDamage,
    },
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Capture is never held on an unmounted, disabled, non-capturing, or
  /// input-closed node.
  val invCaptureNeverStuck: bool =
    match captured {
      | NoCapture => true
      | Captured(c) =>
          c.nodeId.in(NODE_IDS)
            and isCaptureEligible(nodes.get(c.nodeId), windowActive, modalBlocked)
            and dragLedger.get(c.dragId) == DragOpen
    }

  /// Every captured press terminates at most once (`Up` XOR `Cancel`), and
  /// never before flushing a coalesced `LatestMove`.
  val invCaptureTerminalProtocol: bool =
    not(duplicateTerminal) and not(terminalBeforeMoveFlush)

  /// Focus is always `NoFocus` or a live, enabled, focus-eligible node.
  val invFocusValid: bool =
    match focused {
      | NoFocus => true
      | Focused(id) => id.in(NODE_IDS) and isFocusEligible(nodes.get(id))
    }

  /// Controlled value and selection syncs never clobber active IME preedit, and
  /// ending composition never leaves a stale deferred value or selection behind.
  val invImeCompositionSafe: bool =
    not(imeClobbered)
      and not(imeDroppedPending)
      and not(selectionImeViolated)
      and EDIT_IDS.forall(id => {
        val n = nodes.get(id)
        (not(n.composing) implies (
          not(n.hasPreedit)
            and n.preeditLen == 0
            and n.pendingSync == -1
            and n.pendingSelAnchor == -1
            and n.pendingSelFocus == -1
        ))
          and (not(n.live) implies (
            not(n.composing)
              and n.pendingSync == -1
              and n.pendingSelAnchor == -1
              and n.pendingSelFocus == -1
          ))
      })

  /// `max-length` never truncates active IME preedit, user inserts / commits
  /// respect `max-length`, and selection endpoints always stay clamped to
  /// `0..=committedLen`.
  val invTextEditBoundsSafe: bool =
    not(maxLengthViolated)
      and EDIT_IDS.forall(id => {
        val n = nodes.get(id)
        n.committedLen >= 0
          and n.preeditLen >= 0
          and n.selAnchor >= 0 and n.selAnchor <= n.committedLen
          and n.selFocus >= 0 and n.selFocus <= n.committedLen
      })

  /// Active transitions only exist on live nodes with `animEndMs > nowMs`, and
  /// stepping an active transition always marks damage dirty.
  val invTransitionAndDamageValid: bool =
    not(transitionMissedDamage)
      and NODE_IDS.forall(id => {
        val n = nodes.get(id)
        n.animActive implies (n.live and n.animEndMs > nowMs)
      })

  /// Combined invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = all {
    invCaptureNeverStuck,
    invCaptureTerminalProtocol,
    invFocusValid,
    invImeCompositionSafe,
    invTextEditBoundsSafe,
    invTransitionAndDamageValid,
  }

  // =========================================================================
  // 6. Deterministic Witness Tests (`quint test`)
  // =========================================================================

  /// Capturing press -> coalesced moves -> release emits exactly one terminal Up.
  run captureCoalesceAndReleaseTest =
    init
      .then(pointerDown(1))
      .then(pointerMove(1))
      .then(pointerMove(2))
      .then(pointerUp)
      .expect(
        captured == NoCapture
          and pointerUpCount == 1
          and pointerCancelCount == 0
          and moveCoalescedCount == 1
          and allInvariants
      )

  /// Removing or deactivating during capture cancels cleanly and never sticks.
  run captureCancelOnDisableAndDeactivateTest =
    init
      .then(pointerDown(1))
      .then(toggleEnabled(1))
      .expect(
        captured == NoCapture
          and pointerCancelCount == 1
          and focused == NoFocus
          and allInvariants
      )
      .then(pointerDown(2))
      .then(setInputGate(false, false))
      .expect(
        captured == NoCapture
          and pointerCancelCount == 2
          and allInvariants
      )

  /// Controlled value sync during IME composition is deferred and settled on end.
  run imeDeferredSyncSettledOnEndTest =
    init
      .then(pointerDown(3))
      .then(imeStartOrPreedit(3, true))
      .then(syncControlledValue(3, 2))
      .expect(
        nodes.get(3).composing
          and nodes.get(3).committedText == 0
          and nodes.get(3).pendingSync == 2
          and imeDeferredCount == 1
          and allInvariants
      )
      .then(imeEndComposition(3))
      .expect(
        not(nodes.get(3).composing)
          and nodes.get(3).committedText == 2
          and nodes.get(3).pendingSync == -1
          and imeSettledCount == 1
          and allInvariants
      )

  /// Transition steps mark damage and complete cleanly at `animEndMs`.
  run transitionLifecycleAndDamageTest =
    init
      .then(clearDamage)
      .then(startTransition(1, 2))
      .expect(damageDirty and nodes.get(1).animActive)
      .then(clearDamage)
      .then(stepTransitions(1))
      .expect(damageDirty and nodes.get(1).animActive and transitionStepCount == 1)
      .then(clearDamage)
      .then(stepTransitions(2))
      .expect(
        damageDirty
          and not(nodes.get(1).animActive)
          and transitionStepCount == 2
          and allInvariants
      )

  /// IME preedit is NOT truncated by `max-length`, while `imeCommit` enforces the cap.
  run imePreeditNotTruncatedAndCommitCappedByMaxLengthTest =
    init
      .then(setMaxLength(3, 2))
      .then(pointerDown(3))
      .then(imeStartOrPreedit(3, true))
      .expect(
        nodes.get(3).composing
          and nodes.get(3).preeditLen == 5
          and nodes.get(3).committedLen == 0
          and allInvariants
      )
      .then(imeCommit(3, 2))
      .expect(
        nodes.get(3).preeditLen == 0
          and nodes.get(3).committedLen == 2
          and allInvariants
      )
      .then(imeEndComposition(3))
      .expect(
        not(nodes.get(3).composing)
          and nodes.get(3).committedLen == 2
          and allInvariants
      )

  /// Controlled `selection-range` pushed during IME composition defers and settles clamped on end.
  run selectionRangeDeferredDuringImeAndSettledOnEndTest =
    init
      .then(syncControlledValue(3, 2))
      .then(syncControlledSelection(3, 0, 2))
      .then(pointerDown(3))
      .then(imeStartOrPreedit(3, true))
      .then(syncControlledSelection(3, 2, 5))
      .expect(
        nodes.get(3).composing
          and nodes.get(3).selAnchor == 0
          and nodes.get(3).selFocus == 2
          and nodes.get(3).pendingSelAnchor == 2
          and nodes.get(3).pendingSelFocus == 5
          and selDeferredCount == 1
          and allInvariants
      )
      .then(imeEndComposition(3))
      .expect(
        not(nodes.get(3).composing)
          and nodes.get(3).selAnchor == 2
          and nodes.get(3).selFocus == 4
          and nodes.get(3).pendingSelAnchor == -1
          and nodes.get(3).pendingSelFocus == -1
          and selSettledCount == 1
          and allInvariants
      )
}
