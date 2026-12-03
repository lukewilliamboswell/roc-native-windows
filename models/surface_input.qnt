// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of native surface input, pointer capture
 * (`CaptureOnPress`), `LatestMove` (`PACED`) coalescing, IME composition
 * (`COMPOSING` / `WM_IME_*`), controlled edit sync / `ApplyValue` (`op == 4`),
 * and focus/input routing in `host/src/surface_input.rs`,
 * `host/src/window/input_runtime.rs`, `host/src/view/focus.rs`,
 * `host/src/view/mod.rs`, `host/src/civil/edit.rs`, and `host/src/window/mod.rs`.
 *
 * Scope & Fidelity Notes:
 * - Maps directly to `surface_input::Queue` (`ready`, `paced`), `InputState`
 *   (`queue`, `captured`, `spec_pressed`), `App::reconcile_input`,
 *   `App::drain_input`, `App::pointer`, `App::key_input`,
 *   `queue_surface_mouse`, `focus::COMPOSING`, `focus::edit_subclass`,
 *   `Surface::settle_edit`, `View::update`, `Surface::restore_controlled_value`,
 *   `Surface::reference` (`ApplyValue`), `CivilEdit::set_value`, and
 *   `Surface::restore_focus`.
 * - Bounded small domains (`SURFACE_IDS = {1, 2}`, `EDIT_IDS = {1, 2, 3}`,
 *   `TEXT_VALS = {0, 1, 2}`, `ZONE_IDS = {1, 2}`, `MAX_QUEUE = 6`,
 *   `MAX_GEN = 24`, `MAX_SEQ = 40`) keep randomized simulation and bounded
 *   checking fast while exercising capture races, move coalescing, stale hit
 *   targets, modal/deactivation cancellation, and IME deferral interleavings.
 */
module surface_input {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Bounded set of custom surface control keys (`ui-image` / `ui-shader-view`
  /// / `ui-panel` with `surface_input::native::attach`).
  pure val SURFACE_IDS: Set[int] = Set(1, 2)

  /// Bounded set of edit control keys:
  /// - `1`: single-line `Control::Edit` (`ui-text-field`)
  /// - `2`: multiline `Control::TextArea` (`textarea`)
  /// - `3`: civil date/time editor `Control::DatePicker` (`CivilEdit`)
  pure val EDIT_IDS: Set[int] = Set(1, 2, 3)

  /// Bounded abstract text values for controlled edit values and native buffers.
  pure val TEXT_VALS: Set[int] = Set(0, 1, 2)

  /// Bounded `pointer-zone` identifiers (`0` denotes no `pointer-zone` attr).
  pure val ZONE_IDS: Set[int] = Set(1, 2)

  /// Bounded normalized pointer coordinates (`0..10_000` projected to `{1, 2}`).
  pure val COORDS: Set[int] = Set(1, 2)

  /// Bounded capacity for `readyQueue` + `pacedQueue`.
  pure val MAX_QUEUE: int = 6

  /// Upper bound on monotonic native HWND generations.
  pure val MAX_GEN: int = 24

  /// Upper bound on monotonic event sequence numbers.
  pure val MAX_SEQ: int = 40

  /// Input phases (`surface_input::Phase`).
  type Phase =
    | Down
    | Move
    | Up
    | Cancel
    | KeyDown

  /// Edit control kind (`view::Control` edit variants).
  type EditKind =
    | SingleLine
    | MultiLine
    | Civil

  /// Current keyboard focus target (`GetFocus()` / `Surface::focused`).
  type FocusTarget =
    | NoFocus
    | FocusSurface(int)
    | FocusEdit(int)

  /// Captured hit-zone sample attached to a queued pointer packet.
  type ZoneSample =
    | NoSample
    | SomeSample({
        hitId: int,
        hitGen: int,
        zone: int,
        coord: int,
      })

  /// Queued surface input packet (`surface_input::Packet`).
  type InputPacket = {
    targetId: int,
    targetGen: int,
    phase: Phase,
    seq: int,
    dragId: int,
    sample: ZoneSample,
  }

  /// Active captured pointer drag (`input_runtime::Drag`).
  type DragState =
    | NoDrag
    | SomeDrag({
        surfaceId: int,
        hwndGen: int,
        dragId: int,
        nativeCaptured: bool,
      })

  /// Custom surface control state (`View` + `Tree` listeners/attributes).
  type SurfaceCtrl = {
    mounted: bool,
    hwndGen: int,
    enabled: bool,
    visible: bool,
    zone: int,
    capturePolicy: bool,
    pacedPolicy: bool,
    hasUp: bool,
    hasCancel: bool,
    hasKey: bool,
  }

  /// Native edit control state (`View` + `focus::COMPOSING` + `CivilEdit`).
  type EditCtrl = {
    kind: EditKind,
    mounted: bool,
    enabled: bool,
    visible: bool,
    editable: bool,
    composing: bool,
    rocValue: int,
    nativeBuffer: int,
    compBuffer: int,
    forcePending: bool,
    applyPosted: bool,
  }

  /// Lifecycle state of a captured press gesture (`dragId`) for terminal
  /// delivery accounting.
  type DragPhase =
    | DragOpen
    | DragQueuedUp
    | DragQueuedCancel
    | DragDeliveredUp
    | DragDeliveredCancel
    | DragClosedNoHandler

  // =========================================================================
  // 2. State Variables (grounded in `InputState`, `Queue`, `Surface`, `View`)
  // =========================================================================

  /// Whether the host top-level window currently has Win32 activation
  /// (`GetActiveWindow() == self.window`).
  var windowActive: bool

  /// Whether the host window is blocked by an owned `Ui.dialog`, `Calendar`
  /// popup, or modal shell dialog (`App::window_blocked`, `App.dialog_active`).
  var modalBlocked: bool

  /// Whether the host application has exited (`SurfaceRegistry.exited`).
  var exited: bool

  /// Mounted custom surface controls keyed by `SURFACE_IDS`.
  var surfaces: int -> SurfaceCtrl

  /// Mounted edit controls keyed by `EDIT_IDS`.
  var edits: int -> EditCtrl

  /// Currently focused control (`GetFocus()` / `Surface::focused`).
  var focus: FocusTarget

  /// Host-tracked pointer capture (`InputState.captured: Option<Drag>`).
  var captured: DragState

  /// Win32 thread capture HWND generation (`GetCapture()`), or `0` if none.
  var win32CaptureGen: int

  /// Ordered ready packet queue (`surface_input::Queue.ready`).
  var readyQueue: List[InputPacket]

  /// Coalesced paced-move queue (`surface_input::Queue.paced`).
  var pacedQueue: List[InputPacket]

  /// Next monotonic HWND generation identifier.
  var nextGen: int

  /// Next monotonic input sequence number.
  var nextSeq: int

  /// Next monotonic captured-press gesture identifier.
  var nextDragId: int

  // --- Ghost / Specification Observers for Invariants & Witnesses ----------

  /// Per-`dragId` lifecycle state tracking terminal `Up`/`Cancel` delivery.
  var dragLedger: int -> DragPhase

  /// Per-surface maximum sequence number delivered to Roc.
  var lastDeliveredSeq: int -> int

  /// True iff any captured press ever produced both `Up` and `Cancel`, or more
  /// than one terminal event.
  var duplicateTerminal: bool

  /// True iff a captured press lost capture while its control stayed mounted
  /// with a `pointercancel` listener and failed to queue `Cancel`.
  var missingCancel: bool

  /// True iff coalescing or stale-zone handling ever dropped a terminal `Up`
  /// or `Cancel` for a live open target.
  var droppedTerminal: bool

  /// True iff a terminal `Up` or `Cancel` was ever delivered out of order
  /// relative to an older `Move` for the same surface.
  var reorderedTerminal: bool

  /// True iff any delivered pointer packet carried zone coordinates from an
  /// unmounted, disabled, hidden, or changed-zone control.
  var staleZoneDelivered: bool

  /// True iff any non-`Cancel` pointer or key packet was ever delivered to an
  /// unmounted, disabled, hidden, or modal-blocked control.
  var invalidRouteDelivered: bool

  /// True iff controlled `value` sync, `restore_controlled_value`, or
  /// `ApplyValue` ever overwrote `nativeBuffer` while `composing` was true.
  var imeClobbered: bool

  /// True iff an edit finished composition and processed `APPLY_PENDING_EDIT`
  /// without reconciling a pending deferred sync or `ApplyValue`.
  var imeDroppedPending: bool

  /// Witness counters for deterministic scenario assertions.
  var deliveredMoves: int
  var deliveredUps: int
  var deliveredCancels: int
  var deliveredKeys: int
  var imeDeferredCount: int
  var imeSettledCount: int

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  /// Whether custom surface `id` is currently live, enabled, visible, and
  /// unblocked (`App::input_open` + `Surface::input_eligible`).
  pure def isSurfaceOpen(
    s: SurfaceCtrl,
    blocked: bool,
    isExited: bool
  ): bool =
    not(isExited) and not(blocked) and s.mounted and s.enabled and s.visible

  /// Whether edit control `e` is eligible to hold focus (`Surface::focus_eligible`).
  pure def isEditEligible(e: EditCtrl, isExited: bool): bool =
    not(isExited) and e.mounted and e.enabled and e.visible

  /// Whether custom surface `s` is eligible to hold keyboard focus.
  pure def isSurfaceFocusEligible(s: SurfaceCtrl, isExited: bool): bool =
    not(isExited) and s.mounted and s.enabled and s.visible and s.hasKey

  /// Whether a `ZoneSample` matches the live hit control and `pointer-zone`
  /// at delivery time (`App::drain_input` zone validation).
  pure def isSampleFresh(
    sample: ZoneSample,
    surfs: int -> SurfaceCtrl,
    blocked: bool,
    isExited: bool
  ): bool =
    match sample {
      | NoSample => true
      | SomeSample(z) =>
          z.hitId.in(SURFACE_IDS) and {
            val hit = surfs.get(z.hitId)
            isSurfaceOpen(hit, blocked, isExited)
              and hit.hwndGen == z.hitGen
              and hit.zone == z.zone
              and z.zone != 0
          }
    }

  /// Whether `surfaces.get(id)` currently listens for `phase` with matching
  /// HWND generation (`App::input_target`).
  pure def matchesTarget(
    s: SurfaceCtrl,
    gen: int,
    phase: Phase
  ): bool =
    s.mounted and s.hwndGen == gen and match phase {
      | Down => s.zone != 0
      | Move => s.zone != 0
      | Up => s.hasUp
      | Cancel => s.hasCancel
      | KeyDown => s.hasKey
    }

  /// Filters `paced` to remove any prior paced `Move` for `(targetId, targetGen)`
  /// (`surface_input::Queue::push` `self.paced.retain`).
  pure def dropPacedFor(
    paced: List[InputPacket],
    targetId: int,
    targetGen: int
  ): List[InputPacket] =
    paced.select(p => not(p.targetId == targetId and p.targetGen == targetGen))

  /// Appends `paced` to `ready` (`surface_input::Queue::frame`).
  pure def frameQueues(
    ready: List[InputPacket],
    paced: List[InputPacket]
  ): List[InputPacket] =
    ready.concat(paced)

  /// Pushes `pkt` into `(ready, paced)` following `surface_input::Queue::push`:
  /// - `Move` with `pacedPolicy`: replaces prior paced move for the same target.
  /// - All other phases: flushes `paced` into `ready`, then appends `pkt`.
  pure def enqueuePacket(
    ready: List[InputPacket],
    paced: List[InputPacket],
    pkt: InputPacket,
    pacedPolicy: bool
  ): { ready: List[InputPacket], paced: List[InputPacket] } =
    if (pkt.phase == Move and pacedPolicy) {
      {
        ready: ready,
        paced: dropPacedFor(paced, pkt.targetId, pkt.targetGen).append(pkt),
      }
    } else {
      {
        ready: frameQueues(ready, paced).append(pkt),
        paced: List(),
      }
    }

  /// Whether `edit_is_active(hwnd)` holds for `e` (`focus.rs:310`).
  pure def editIsActive(e: EditCtrl, id: int, f: FocusTarget): bool =
    (f == FocusEdit(id)) or e.composing

  /// Fallback focus target when the currently focused control becomes
  /// ineligible (`Surface::restore_focus`).
  pure def fallbackFocus(
    cur: FocusTarget,
    surfs: int -> SurfaceCtrl,
    eds: int -> EditCtrl,
    isExited: bool
  ): FocusTarget =
    if (isExited) {
      NoFocus
    } else {
      val stillValid = match cur {
        | NoFocus => true
        | FocusSurface(s) => isSurfaceFocusEligible(surfs.get(s), isExited)
        | FocusEdit(e) => isEditEligible(eds.get(e), isExited)
      }
      if (stillValid) cur
      else if (isEditEligible(eds.get(1), isExited)) FocusEdit(1)
      else if (isEditEligible(eds.get(2), isExited)) FocusEdit(2)
      else if (isEditEligible(eds.get(3), isExited)) FocusEdit(3)
      else if (isSurfaceFocusEligible(surfs.get(1), isExited)) FocusSurface(1)
      else if (isSurfaceFocusEligible(surfs.get(2), isExited)) FocusSurface(2)
      else NoFocus
    }

  /// Pure computation of `App::cancel_drag` given current state.
  pure def computeCancelDrag(
    cap: DragState,
    w32Cap: int,
    surfs: int -> SurfaceCtrl,
    ready: List[InputPacket],
    paced: List[InputPacket],
    seq: int,
    ledger: int -> DragPhase,
    dupTerm: bool,
    missCancel: bool
  ): {
    captured: DragState,
    win32CaptureGen: int,
    ready: List[InputPacket],
    paced: List[InputPacket],
    nextSeq: int,
    ledger: int -> DragPhase,
    duplicateTerminal: bool,
    missingCancel: bool,
  } =
    match cap {
      | NoDrag => {
          captured: NoDrag,
          win32CaptureGen: w32Cap,
          ready: ready,
          paced: paced,
          nextSeq: seq,
          ledger: ledger,
          duplicateTerminal: dupTerm,
          missingCancel: missCancel,
        }
      | SomeDrag(d) =>
          val nextW32 =
            if (d.nativeCaptured and w32Cap == d.hwndGen) 0 else w32Cap
          val ctrl = surfs.get(d.surfaceId)
          val canQueueCancel = matchesTarget(ctrl, d.hwndGen, Cancel)
          val prevState = ledger.get(d.dragId)
          if (canQueueCancel) {
            val pkt: InputPacket = {
              targetId: d.surfaceId,
              targetGen: d.hwndGen,
              phase: Cancel,
              seq: seq,
              dragId: d.dragId,
              sample: NoSample,
            }
            val q = enqueuePacket(ready, paced, pkt, false)
            val isDup = prevState != DragOpen
            {
              captured: NoDrag,
              win32CaptureGen: nextW32,
              ready: q.ready,
              paced: q.paced,
              nextSeq: seq + 1,
              ledger: ledger.put(d.dragId, DragQueuedCancel),
              duplicateTerminal: dupTerm or isDup,
              missingCancel: missCancel,
            }
          } else {
            // Gesture boundary flushes prior paced moves even without a cancel handler.
            {
              captured: NoDrag,
              win32CaptureGen: nextW32,
              ready: frameQueues(ready, paced),
              paced: List(),
              nextSeq: seq,
              ledger: ledger.put(d.dragId, DragClosedNoHandler),
              duplicateTerminal: dupTerm,
              missingCancel: missCancel,
            }
          }
    }

  /// Pure computation of `App::reconcile_input` after sync, modal open,
  /// deactivation, or control state changes.
  pure def computeReconcileInput(
    cap: DragState,
    w32Cap: int,
    surfs: int -> SurfaceCtrl,
    active: bool,
    blocked: bool,
    isExited: bool,
    ready: List[InputPacket],
    paced: List[InputPacket],
    seq: int,
    ledger: int -> DragPhase,
    dupTerm: bool,
    missCancel: bool
  ): {
    captured: DragState,
    win32CaptureGen: int,
    ready: List[InputPacket],
    paced: List[InputPacket],
    nextSeq: int,
    ledger: int -> DragPhase,
    duplicateTerminal: bool,
    missingCancel: bool,
  } =
    match cap {
      | NoDrag => {
          captured: NoDrag,
          win32CaptureGen: w32Cap,
          ready: ready,
          paced: paced,
          nextSeq: seq,
          ledger: ledger,
          duplicateTerminal: dupTerm,
          missingCancel: missCancel,
        }
      | SomeDrag(d) =>
          val ctrl = surfs.get(d.surfaceId)
          val stillValid =
            active
              and isSurfaceOpen(ctrl, blocked, isExited)
              and ctrl.hwndGen == d.hwndGen
              and (not(d.nativeCaptured) or w32Cap == d.hwndGen)
          if (stillValid) {
            {
              captured: cap,
              win32CaptureGen: w32Cap,
              ready: ready,
              paced: paced,
              nextSeq: seq,
              ledger: ledger,
              duplicateTerminal: dupTerm,
              missingCancel: missCancel,
            }
          } else {
            computeCancelDrag(
              cap, w32Cap, surfs, ready, paced, seq, ledger, dupTerm, missCancel
            )
          }
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Initial mounted state: two custom surfaces (`1` with CaptureOnPress +
  /// LatestMove + keys, `2` with CaptureOnPress + LatestMove) and three edit
  /// controls (`1`: SingleLine, `2`: MultiLine, `3`: Civil).
  action init: bool = all {
    windowActive' = true,
    modalBlocked' = false,
    exited' = false,
    surfaces' = Map(
      1 -> {
        mounted: true,
        hwndGen: 1,
        enabled: true,
        visible: true,
        zone: 1,
        capturePolicy: true,
        pacedPolicy: true,
        hasUp: true,
        hasCancel: true,
        hasKey: true,
      },
      2 -> {
        mounted: true,
        hwndGen: 2,
        enabled: true,
        visible: true,
        zone: 2,
        capturePolicy: true,
        pacedPolicy: true,
        hasUp: true,
        hasCancel: true,
        hasKey: false,
      }
    ),
    edits' = Map(
      1 -> {
        kind: SingleLine,
        mounted: true,
        enabled: true,
        visible: true,
        editable: true,
        composing: false,
        rocValue: 0,
        nativeBuffer: 0,
        compBuffer: 0,
        forcePending: false,
        applyPosted: false,
      },
      2 -> {
        kind: MultiLine,
        mounted: true,
        enabled: true,
        visible: true,
        editable: true,
        composing: false,
        rocValue: 0,
        nativeBuffer: 0,
        compBuffer: 0,
        forcePending: false,
        applyPosted: false,
      },
      3 -> {
        kind: Civil,
        mounted: true,
        enabled: true,
        visible: true,
        editable: true,
        composing: false,
        rocValue: 0,
        nativeBuffer: 0,
        compBuffer: 0,
        forcePending: false,
        applyPosted: false,
      }
    ),
    focus' = FocusEdit(1),
    captured' = NoDrag,
    win32CaptureGen' = 0,
    readyQueue' = List(),
    pacedQueue' = List(),
    nextGen' = 3,
    nextSeq' = 1,
    nextDragId' = 1,
    dragLedger' = Map(),
    lastDeliveredSeq' = Map(1 -> 0, 2 -> 0),
    duplicateTerminal' = false,
    missingCancel' = false,
    droppedTerminal' = false,
    reorderedTerminal' = false,
    staleZoneDelivered' = false,
    invalidRouteDelivered' = false,
    imeClobbered' = false,
    imeDroppedPending' = false,
    deliveredMoves' = 0,
    deliveredUps' = 0,
    deliveredCancels' = 0,
    deliveredKeys' = 0,
    imeDeferredCount' = 0,
    imeSettledCount' = 0,
  }

  // --- 4a. Pointer Input, Capture & Coalescing Actions ---------------------

  /// `WM_LBUTTONDOWN` on custom surface `sid` (`App::pointer` with `Phase::Down`).
  /// Cancels any prior drag, focuses `sid` if it listens to keys, captures when
  /// `capturePolicy` is enabled and the window is active, and enqueues `Down`.
  action pointerDown(sid: int, coord: int, real: bool): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    coord.in(COORDS),
    nextSeq + 2 <= MAX_SEQ,
    readyQueue.length() + pacedQueue.length() + 2 <= MAX_QUEUE,
    val ctrl = surfaces.get(sid)
    all {
      ctrl.mounted,
      isSurfaceOpen(ctrl, modalBlocked, exited),
      windowActive,
      // Step 1: `self.cancel_drag()` before starting a new press.
      val cancelled = computeCancelDrag(
        captured, win32CaptureGen, surfaces, readyQueue, pacedQueue,
        nextSeq, dragLedger, duplicateTerminal, missingCancel
      )
      // Step 2: Acquire capture if `CAPTURE` policy is set.
      val willCapture = ctrl.zone != 0 and ctrl.capturePolicy
      val dId = if (willCapture) nextDragId else 0
      val nextCap =
        if (willCapture)
          SomeDrag({
            surfaceId: sid,
            hwndGen: ctrl.hwndGen,
            dragId: dId,
            nativeCaptured: real,
          })
        else
          NoDrag
      val nextW32 =
        if (willCapture and real) ctrl.hwndGen else cancelled.win32CaptureGen
      val nextLedger =
        if (willCapture) cancelled.ledger.put(dId, DragOpen) else cancelled.ledger
      val nextFocus =
        if (real and ctrl.hasKey) FocusSurface(sid) else focus
      // Step 3: Enqueue `Phase::Down` if surface has a `pointerdown` target.
      val hasTarget = matchesTarget(ctrl, ctrl.hwndGen, Down)
      val sample =
        if (ctrl.zone != 0)
          SomeSample({ hitId: sid, hitGen: ctrl.hwndGen, zone: ctrl.zone, coord: coord })
        else
          NoSample
      val q =
        if (hasTarget)
          enqueuePacket(
            cancelled.ready,
            cancelled.paced,
            {
              targetId: sid,
              targetGen: ctrl.hwndGen,
              phase: Down,
              seq: cancelled.nextSeq,
              dragId: dId,
              sample: sample,
            },
            false
          )
        else
          { ready: frameQueues(cancelled.ready, cancelled.paced), paced: List() }
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        edits' = edits,
        focus' = nextFocus,
        captured' = nextCap,
        win32CaptureGen' = nextW32,
        readyQueue' = q.ready,
        pacedQueue' = q.paced,
        nextGen' = nextGen,
        nextSeq' = if (hasTarget) cancelled.nextSeq + 1 else cancelled.nextSeq,
        nextDragId' = if (willCapture) nextDragId + 1 else nextDragId,
        dragLedger' = nextLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = cancelled.duplicateTerminal,
        missingCancel' = cancelled.missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// `WM_MOUSEMOVE` on custom surface `sid` hovering over `hitId` (or outside
  /// when `outside == true`). Paced moves coalesce in `pacedQueue` by target.
  action pointerMove(sid: int, hitId: int, coord: int, outside: bool): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    hitId.in(SURFACE_IDS),
    coord.in(COORDS),
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val ctrl = surfaces.get(sid)
    val hit = surfaces.get(hitId)
    all {
      isSurfaceOpen(ctrl, modalBlocked, exited),
      matchesTarget(ctrl, ctrl.hwndGen, Move),
      // While another surface owns native capture, moves route to the captured surface.
      match captured {
        | NoDrag => true
        | SomeDrag(d) => d.surfaceId == sid
      },
      val sample =
        if (outside or not(isSurfaceOpen(hit, modalBlocked, exited)) or hit.zone == 0)
          NoSample
        else
          SomeSample({ hitId: hitId, hitGen: hit.hwndGen, zone: hit.zone, coord: coord })
      val dId = match captured {
        | SomeDrag(d) => if (d.surfaceId == sid and d.hwndGen == ctrl.hwndGen) d.dragId else 0
        | NoDrag => 0
      }
      val pkt: InputPacket = {
        targetId: sid,
        targetGen: ctrl.hwndGen,
        phase: Move,
        seq: nextSeq,
        dragId: dId,
        sample: sample,
      }
      val q = enqueuePacket(readyQueue, pacedQueue, pkt, ctrl.pacedPolicy)
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        edits' = edits,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = q.ready,
        pacedQueue' = q.paced,
        nextGen' = nextGen,
        nextSeq' = nextSeq + 1,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// `WM_LBUTTONUP` on custom surface `sid` (`App::pointer` with `Phase::Up`).
  /// Releases capture before enqueuing `Up` so `ReleaseCapture`'s synchronous
  /// `WM_CAPTURECHANGED` never emits a duplicate `Cancel`.
  action pointerUp(sid: int, hitId: int, coord: int, outside: bool): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    hitId.in(SURFACE_IDS),
    coord.in(COORDS),
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val ctrl = surfaces.get(sid)
    val hit = surfaces.get(hitId)
    all {
      isSurfaceOpen(ctrl, modalBlocked, exited),
      val releasing = match captured {
        | SomeDrag(d) => d.surfaceId == sid and d.hwndGen == ctrl.hwndGen
        | NoDrag => false
      }
      val dId = match captured {
        | SomeDrag(d) => if (releasing) d.dragId else 0
        | NoDrag => 0
      }
      val nextCap = if (releasing) NoDrag else captured
      val nextW32 = match captured {
        | SomeDrag(d) =>
            if (releasing and d.nativeCaptured and win32CaptureGen == d.hwndGen) 0
            else win32CaptureGen
        | NoDrag => win32CaptureGen
      }
      val hasTarget = matchesTarget(ctrl, ctrl.hwndGen, Up)
      val sample =
        if (outside or not(isSurfaceOpen(hit, modalBlocked, exited)) or hit.zone == 0)
          NoSample
        else
          SomeSample({ hitId: hitId, hitGen: hit.hwndGen, zone: hit.zone, coord: coord })
      val q =
        if (hasTarget)
          enqueuePacket(
            readyQueue,
            pacedQueue,
            {
              targetId: sid,
              targetGen: ctrl.hwndGen,
              phase: Up,
              seq: nextSeq,
              dragId: dId,
              sample: sample,
            },
            false
          )
        else
          { ready: frameQueues(readyQueue, pacedQueue), paced: List() }
      val isDup =
        releasing and hasTarget and dragLedger.get(dId) != DragOpen
      val nextLedger =
        if (releasing)
          dragLedger.put(dId, if (hasTarget) DragQueuedUp else DragClosedNoHandler)
        else
          dragLedger
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        edits' = edits,
        focus' = focus,
        captured' = nextCap,
        win32CaptureGen' = nextW32,
        readyQueue' = q.ready,
        pacedQueue' = q.paced,
        nextGen' = nextGen,
        nextSeq' = if (hasTarget) nextSeq + 1 else nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = nextLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = (duplicateTerminal or isDup),
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// OS-initiated `WM_CAPTURECHANGED` or `WM_CANCELMODE` on surface `sid`
  /// (`queue_surface_mouse` -> `App::cancel_drag`). Runs even if the window is
  /// blocked; idempotent if capture was already released.
  action osCaptureChanged(sid: int): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val ctrl = surfaces.get(sid)
    val matchesDrag = match captured {
      | SomeDrag(d) => d.surfaceId == sid and d.hwndGen == ctrl.hwndGen
      | NoDrag => false
    }
    val clearedW32 = if (win32CaptureGen == ctrl.hwndGen) 0 else win32CaptureGen
    val res =
      if (matchesDrag)
        computeCancelDrag(
          captured, clearedW32, surfaces, readyQueue, pacedQueue,
          nextSeq, dragLedger, duplicateTerminal, missingCancel
        )
      else
        {
          captured: captured,
          win32CaptureGen: clearedW32,
          ready: readyQueue,
          paced: pacedQueue,
          nextSeq: nextSeq,
          ledger: dragLedger,
          duplicateTerminal: duplicateTerminal,
          missingCancel: missingCancel,
        }
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      edits' = edits,
      focus' = focus,
      captured' = res.captured,
      win32CaptureGen' = res.win32CaptureGen,
      readyQueue' = res.ready,
      pacedQueue' = res.paced,
      nextGen' = nextGen,
      nextSeq' = res.nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = res.ledger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = res.duplicateTerminal,
      missingCancel' = res.missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// Navigation key press on focused custom surface `sid` (`App::key_input`).
  action surfaceKeyDown(sid: int): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    focus == FocusSurface(sid),
    windowActive,
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val ctrl = surfaces.get(sid)
    all {
      isSurfaceOpen(ctrl, modalBlocked, exited),
      matchesTarget(ctrl, ctrl.hwndGen, KeyDown),
      val pkt: InputPacket = {
        targetId: sid,
        targetGen: ctrl.hwndGen,
        phase: KeyDown,
        seq: nextSeq,
        dragId: 0,
        sample: NoSample,
      }
      val q = enqueuePacket(readyQueue, pacedQueue, pkt, false)
      all {
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        edits' = edits,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = q.ready,
        pacedQueue' = q.paced,
        nextGen' = nextGen,
        nextSeq' = nextSeq + 1,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// Drains one packet from `surface_input::Queue` (`App::drain_input`),
  /// framing `pacedQueue` into `readyQueue` first if needed.
  /// Validates target liveness, open/enabled status (allowing `Cancel` on
  /// blocked/disabled surfaces), and zone-sample freshness before delivery.
  action drainOneInput: bool = all {
    not(exited),
    readyQueue.length() > 0 or pacedQueue.length() > 0,
    val framed = frameQueues(readyQueue, pacedQueue)
    val pkt = framed[0]
    val rest = framed.slice(1, framed.length())
    val ctrl = surfaces.get(pkt.targetId)
    val open = isSurfaceOpen(ctrl, modalBlocked, exited)
    val targetOk = matchesTarget(ctrl, pkt.targetGen, pkt.phase)
    val sampleFresh = isSampleFresh(pkt.sample, surfaces, modalBlocked, exited)
    // `Phase::Cancel` delivers even when the window is blocked or the control
    // was disabled; all other phases require an open/enabled/visible control.
    val routeAllowed = (pkt.phase == Cancel) or open
    // Stale zone samples: drop stale `Move` packets, strip stale location on
    // `Up` so terminal `Up` is never dropped and never carries stale zone data.
    val dropStaleMove = (pkt.phase == Move) and not(sampleFresh)
    val willDeliver = routeAllowed and targetOk and not(dropStaleMove)
    val effectiveSample =
      if (sampleFresh) pkt.sample else NoSample
    val badStaleZone =
      willDeliver and not(isSampleFresh(effectiveSample, surfaces, modalBlocked, exited))
    val badRoute =
      willDeliver and pkt.phase != Cancel and not(open)
    val prevSeq = lastDeliveredSeq.get(pkt.targetId)
    val badOrder =
      willDeliver and pkt.seq < prevSeq
    val nextLastSeq =
      if (willDeliver) lastDeliveredSeq.put(pkt.targetId, pkt.seq) else lastDeliveredSeq
    val nextLedger =
      if (willDeliver and pkt.dragId != 0 and pkt.phase == Up)
        dragLedger.put(pkt.dragId, DragDeliveredUp)
      else if (willDeliver and pkt.dragId != 0 and pkt.phase == Cancel)
        dragLedger.put(pkt.dragId, DragDeliveredCancel)
      else
        dragLedger
    val badDup =
      willDeliver and pkt.dragId != 0 and (
        (pkt.phase == Up and dragLedger.get(pkt.dragId) != DragQueuedUp) or
        (pkt.phase == Cancel and dragLedger.get(pkt.dragId) != DragQueuedCancel)
      )
    val badDroppedTerm =
      not(willDeliver)
        and (pkt.phase == Up or pkt.phase == Cancel)
        and routeAllowed
        and targetOk
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      edits' = edits,
      focus' = focus,
      captured' = captured,
      win32CaptureGen' = win32CaptureGen,
      readyQueue' = rest,
      pacedQueue' = List(),
      nextGen' = nextGen,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = nextLedger,
      lastDeliveredSeq' = nextLastSeq,
      duplicateTerminal' = (duplicateTerminal or badDup),
      missingCancel' = missingCancel,
      droppedTerminal' = (droppedTerminal or badDroppedTerm),
      reorderedTerminal' = (reorderedTerminal or badOrder),
      staleZoneDelivered' = (staleZoneDelivered or badStaleZone),
      invalidRouteDelivered' = (invalidRouteDelivered or badRoute),
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = if (willDeliver and pkt.phase == Move) deliveredMoves + 1 else deliveredMoves,
      deliveredUps' = if (willDeliver and pkt.phase == Up) deliveredUps + 1 else deliveredUps,
      deliveredCancels' = if (willDeliver and pkt.phase == Cancel) deliveredCancels + 1 else deliveredCancels,
      deliveredKeys' = if (willDeliver and pkt.phase == KeyDown) deliveredKeys + 1 else deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  // --- 4b. Surface Lifecycle, Modal & Window Activation Transitions --------

  /// Roc sync mutates custom surface `sid` (enable/disable, show/hide, change
  /// or clear `pointer-zone`, or unmount/remount) and immediately runs
  /// `App::reconcile_input` and `Surface::restore_focus`.
  action mutateSurface(
    sid: int,
    newMounted: bool,
    newEnabled: bool,
    newVisible: bool,
    newZone: int
  ): bool = all {
    not(exited),
    sid.in(SURFACE_IDS),
    newZone.in(Set(0, 1, 2)),
    nextGen < MAX_GEN,
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val old = surfaces.get(sid)
    val remounted = not(old.mounted) and newMounted
    val nextCtrl: SurfaceCtrl = {
      ...old,
      mounted: newMounted,
      hwndGen: if (remounted) nextGen else old.hwndGen,
      enabled: if (newMounted) newEnabled else false,
      visible: if (newMounted) newVisible else false,
      zone: if (newMounted) newZone else 0,
    }
    val nextSurfs = surfaces.put(sid, nextCtrl)
    // Win32 synchronously drops capture if the captured HWND is destroyed or disabled.
    val w32AfterSync =
      if (win32CaptureGen == old.hwndGen and (not(newMounted) or not(newEnabled))) 0
      else win32CaptureGen
    val rec = computeReconcileInput(
      captured, w32AfterSync, nextSurfs, windowActive, modalBlocked, exited,
      readyQueue, pacedQueue, nextSeq, dragLedger, duplicateTerminal, missingCancel
    )
    val nextFocus = fallbackFocus(focus, nextSurfs, edits, exited)
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = nextSurfs,
      edits' = edits,
      focus' = nextFocus,
      captured' = rec.captured,
      win32CaptureGen' = rec.win32CaptureGen,
      readyQueue' = rec.ready,
      pacedQueue' = rec.paced,
      nextGen' = if (remounted) nextGen + 1 else nextGen,
      nextSeq' = rec.nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = rec.ledger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = rec.duplicateTerminal,
      missingCancel' = rec.missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// Opens an owned `Ui.dialog`, `Calendar` popup, or shell modal dialog,
  /// blocking the host window (`modalBlocked = true`) and cancelling any
  /// active capture via `App::reconcile_input` / `App::cancel_drag`.
  action openModal: bool = all {
    not(exited),
    not(modalBlocked),
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    // Disabling the owner window also releases Win32 capture.
    val rec = computeReconcileInput(
      captured, 0, surfaces, windowActive, true, exited,
      readyQueue, pacedQueue, nextSeq, dragLedger, duplicateTerminal, missingCancel
    )
    all {
      windowActive' = windowActive,
      modalBlocked' = true,
      exited' = exited,
      surfaces' = surfaces,
      edits' = edits,
      focus' = focus,
      captured' = rec.captured,
      win32CaptureGen' = rec.win32CaptureGen,
      readyQueue' = rec.ready,
      pacedQueue' = rec.paced,
      nextGen' = nextGen,
      nextSeq' = rec.nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = rec.ledger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = rec.duplicateTerminal,
      missingCancel' = rec.missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// Dismisses the blocking modal dialog or calendar popup.
  action closeModal: bool = all {
    not(exited),
    modalBlocked,
    windowActive' = windowActive,
    modalBlocked' = false,
    exited' = exited,
    surfaces' = surfaces,
    edits' = edits,
    focus' = focus,
    captured' = captured,
    win32CaptureGen' = win32CaptureGen,
    readyQueue' = readyQueue,
    pacedQueue' = pacedQueue,
    nextGen' = nextGen,
    nextSeq' = nextSeq,
    nextDragId' = nextDragId,
    dragLedger' = dragLedger,
    lastDeliveredSeq' = lastDeliveredSeq,
    duplicateTerminal' = duplicateTerminal,
    missingCancel' = missingCancel,
    droppedTerminal' = droppedTerminal,
    reorderedTerminal' = reorderedTerminal,
    staleZoneDelivered' = staleZoneDelivered,
    invalidRouteDelivered' = invalidRouteDelivered,
    imeClobbered' = imeClobbered,
    imeDroppedPending' = imeDroppedPending,
    deliveredMoves' = deliveredMoves,
    deliveredUps' = deliveredUps,
    deliveredCancels' = deliveredCancels,
    deliveredKeys' = deliveredKeys,
    imeDeferredCount' = imeDeferredCount,
    imeSettledCount' = imeSettledCount,
  }

  /// Top-level window loses Win32 activation (`WM_ACTIVATE` with `WA_INACTIVE`
  /// or `WM_CANCELMODE`): cancels any active drag on the window.
  action deactivateWindow: bool = all {
    not(exited),
    windowActive,
    nextSeq < MAX_SEQ,
    readyQueue.length() + pacedQueue.length() < MAX_QUEUE,
    val rec = computeReconcileInput(
      captured, 0, surfaces, false, modalBlocked, exited,
      readyQueue, pacedQueue, nextSeq, dragLedger, duplicateTerminal, missingCancel
    )
    all {
      windowActive' = false,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      edits' = edits,
      focus' = focus,
      captured' = rec.captured,
      win32CaptureGen' = rec.win32CaptureGen,
      readyQueue' = rec.ready,
      pacedQueue' = rec.paced,
      nextGen' = nextGen,
      nextSeq' = rec.nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = rec.ledger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = rec.duplicateTerminal,
      missingCancel' = rec.missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// Top-level window regains Win32 activation (`WM_ACTIVATE` with `WA_ACTIVE`).
  action activateWindow: bool = all {
    not(exited),
    not(windowActive),
    windowActive' = true,
    modalBlocked' = modalBlocked,
    exited' = exited,
    surfaces' = surfaces,
    edits' = edits,
    focus' = focus,
    captured' = captured,
    win32CaptureGen' = win32CaptureGen,
    readyQueue' = readyQueue,
    pacedQueue' = pacedQueue,
    nextGen' = nextGen,
    nextSeq' = nextSeq,
    nextDragId' = nextDragId,
    dragLedger' = dragLedger,
    lastDeliveredSeq' = lastDeliveredSeq,
    duplicateTerminal' = duplicateTerminal,
    missingCancel' = missingCancel,
    droppedTerminal' = droppedTerminal,
    reorderedTerminal' = reorderedTerminal,
    staleZoneDelivered' = staleZoneDelivered,
    invalidRouteDelivered' = invalidRouteDelivered,
    imeClobbered' = imeClobbered,
    imeDroppedPending' = imeDroppedPending,
    deliveredMoves' = deliveredMoves,
    deliveredUps' = deliveredUps,
    deliveredCancels' = deliveredCancels,
    deliveredKeys' = deliveredKeys,
    imeDeferredCount' = imeDeferredCount,
    imeSettledCount' = imeSettledCount,
  }

  // --- 4c. Focus, IME Composition & Controlled Edit Sync Actions -----------

  /// Moves keyboard focus to an eligible edit or key-enabled custom surface.
  /// If focus leaves an edit control, `edit_subclass` posts `APPLY_PENDING_EDIT`.
  action moveFocus(target: FocusTarget): bool = all {
    not(exited),
    windowActive,
    not(modalBlocked),
    target != focus,
    match target {
      | NoFocus => true
      | FocusSurface(s) => s.in(SURFACE_IDS) and isSurfaceFocusEligible(surfaces.get(s), exited)
      | FocusEdit(e) => e.in(EDIT_IDS) and isEditEligible(edits.get(e), exited)
    },
    val nextEdits = match focus {
      | FocusEdit(oldId) =>
          val old = edits.get(oldId)
          if (old.mounted) edits.put(oldId, { ...old, applyPosted: true }) else edits
      | _ => edits
    }
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      edits' = nextEdits,
      focus' = target,
      captured' = captured,
      win32CaptureGen' = win32CaptureGen,
      readyQueue' = readyQueue,
      pacedQueue' = pacedQueue,
      nextGen' = nextGen,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = duplicateTerminal,
      missingCancel' = missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// IME starts composing in focused edit `eid` (`WM_IME_STARTCOMPOSITION` in
  /// `focus::edit_subclass`, inserting into `COMPOSING`).
  action imeStartComposition(eid: int, compVal: int): bool = all {
    not(exited),
    windowActive,
    not(modalBlocked),
    eid.in(EDIT_IDS),
    compVal.in(TEXT_VALS),
    focus == FocusEdit(eid),
    val e = edits.get(eid)
    all {
      isEditEligible(e, exited),
      e.editable,
      not(e.composing),
      edits' = edits.put(eid, { ...e, composing: true, compBuffer: compVal }),
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      focus' = focus,
      captured' = captured,
      win32CaptureGen' = win32CaptureGen,
      readyQueue' = readyQueue,
      pacedQueue' = pacedQueue,
      nextGen' = nextGen,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = duplicateTerminal,
      missingCancel' = missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// IME finishes composition in edit `eid` (`WM_IME_ENDCOMPOSITION` in
  /// `focus::edit_subclass`): removes from `COMPOSING`, optionally commits
  /// `compBuffer` into `nativeBuffer` (if `committed`), and posts
  /// `APPLY_PENDING_EDIT` for ALL edit kinds.
  action imeEndComposition(eid: int, committed: bool): bool = all {
    not(exited),
    eid.in(EDIT_IDS),
    val e = edits.get(eid)
    all {
      e.mounted,
      e.composing,
      val nextBuf = if (committed) e.compBuffer else e.nativeBuffer
      val nextEdit: EditCtrl = {
        ...e,
        composing: false,
        nativeBuffer: nextBuf,
        applyPosted: true,
      }
      all {
        edits' = edits.put(eid, nextEdit),
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = readyQueue,
        pacedQueue' = pacedQueue,
        nextGen' = nextGen,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeClobbered' = imeClobbered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// Incoming controlled `value` / `editable` sync from Roc (`View::update` and
  /// `CivilEdit::set_value`). While `composing` is true, `nativeBuffer` is
  /// never overwritten; instead `forcePending` defers reconciliation until
  /// `WM_IME_ENDCOMPOSITION` posts `APPLY_PENDING_EDIT`.
  action syncEditValue(eid: int, newVal: int, newEditable: bool): bool = all {
    not(exited),
    eid.in(EDIT_IDS),
    newVal.in(TEXT_VALS),
    val e = edits.get(eid)
    all {
      e.mounted,
      val effEditable = if (e.kind == MultiLine) newEditable else true
      val valueChanged = newVal != e.rocValue
      val writeNow =
        valueChanged and not(e.composing) and (
          match e.kind {
            | SingleLine => true
            | Civil => true
            | MultiLine => not(effEditable) or not(editIsActive(e, eid, focus))
          }
        )
      val deferPending =
        valueChanged and e.composing and (
          match e.kind {
            | SingleLine => true
            | Civil => true
            | MultiLine => not(effEditable)
          }
        )
      val nextBuf = if (writeNow) newVal else e.nativeBuffer
      val nextPending =
        if (writeNow) false
        else if (deferPending) true
        else e.forcePending
      val clobbered = e.composing and (nextBuf != e.nativeBuffer)
      all {
        edits' = edits.put(eid, {
          ...e,
          editable: effEditable,
          rocValue: newVal,
          nativeBuffer: nextBuf,
          forcePending: nextPending,
        }),
        imeClobbered' = (imeClobbered or clobbered),
        imeDeferredCount' = if (deferPending) imeDeferredCount + 1 else imeDeferredCount,
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = readyQueue,
        pacedQueue' = pacedQueue,
        nextGen' = nextGen,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// Imperative `ApplyValue` reference command (`Surface::reference` `op == 4`).
  /// Defers via `forcePending` while `composing` is true; writes immediately
  /// otherwise without moving focus.
  action applyEditValue(eid: int): bool = all {
    not(exited),
    not(modalBlocked),
    eid.in(EDIT_IDS),
    val e = edits.get(eid)
    all {
      e.mounted,
      val writeNow = not(e.composing)
      val nextBuf = if (writeNow) e.rocValue else e.nativeBuffer
      val nextPending = e.composing
      val clobbered = e.composing and (nextBuf != e.nativeBuffer)
      all {
        edits' = edits.put(eid, {
          ...e,
          nativeBuffer: nextBuf,
          forcePending: nextPending,
        }),
        imeClobbered' = (imeClobbered or clobbered),
        imeDeferredCount' = if (e.composing) imeDeferredCount + 1 else imeDeferredCount,
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = readyQueue,
        pacedQueue' = pacedQueue,
        nextGen' = nextGen,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// `EN_CHANGE` turn + `Surface::restore_controlled_value` when the user types
  /// or IME updates `nativeBuffer` and Roc either accepts or rejects the edit.
  /// While `composing` is true, `restore_controlled_value` defers via
  /// `forcePending` instead of clobbering the active composition buffer.
  action editInputNotification(eid: int, typedVal: int, rocAccepts: bool): bool = all {
    not(exited),
    not(modalBlocked),
    eid.in(EDIT_IDS),
    typedVal.in(TEXT_VALS),
    val e = edits.get(eid)
    all {
      e.mounted,
      e.enabled,
      e.visible,
      e.editable,
      e.kind != Civil,
      val nextRoc = if (rocAccepts) typedVal else e.rocValue
      val restoreNow =
        not(rocAccepts) and not(e.composing) and (
          match e.kind {
            | SingleLine => true
            | MultiLine => not(editIsActive(e, eid, focus))
            | Civil => false
          }
        )
      val deferRestore =
        not(rocAccepts) and e.composing and e.kind == SingleLine
      val nextBuf = if (restoreNow) nextRoc else typedVal
      val nextPending =
        if (restoreNow) false
        else if (deferRestore) true
        else e.forcePending
      val clobbered = e.composing and (nextBuf != typedVal)
      all {
        edits' = edits.put(eid, {
          ...e,
          rocValue: nextRoc,
          nativeBuffer: nextBuf,
          forcePending: nextPending,
        }),
        imeClobbered' = (imeClobbered or clobbered),
        imeDeferredCount' = if (deferRestore) imeDeferredCount + 1 else imeDeferredCount,
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = readyQueue,
        pacedQueue' = pacedQueue,
        nextGen' = nextGen,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        imeDroppedPending' = imeDroppedPending,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeSettledCount' = imeSettledCount,
      }
    }
  }

  /// Processes a posted `APPLY_PENDING_EDIT` message (`window_proc` ->
  /// `Surface::settle_edit`). Reconciles deferred controlled value / `ApplyValue`
  /// updates once `composing` is false, without changing focus.
  action handleApplyPendingEdit(eid: int): bool = all {
    not(exited),
    eid.in(EDIT_IDS),
    val e = edits.get(eid)
    all {
      e.mounted,
      e.applyPosted,
      val shouldWrite =
        not(e.composing) and (
          match e.kind {
            | SingleLine => e.forcePending
            | Civil => e.forcePending
            | MultiLine => e.forcePending or not(editIsActive(e, eid, focus))
          }
        )
      val nextBuf = if (shouldWrite) e.rocValue else e.nativeBuffer
      val nextPending = if (shouldWrite) false else e.forcePending
      val clobbered = e.composing and (nextBuf != e.nativeBuffer)
      val dropped =
        not(e.composing) and e.forcePending and (nextBuf != e.rocValue or nextPending)
      all {
        edits' = edits.put(eid, {
          ...e,
          nativeBuffer: nextBuf,
          forcePending: nextPending,
          applyPosted: false,
        }),
        imeClobbered' = (imeClobbered or clobbered),
        imeDroppedPending' = (imeDroppedPending or dropped),
        imeSettledCount' = if (shouldWrite and e.forcePending) imeSettledCount + 1 else imeSettledCount,
        windowActive' = windowActive,
        modalBlocked' = modalBlocked,
        exited' = exited,
        surfaces' = surfaces,
        focus' = focus,
        captured' = captured,
        win32CaptureGen' = win32CaptureGen,
        readyQueue' = readyQueue,
        pacedQueue' = pacedQueue,
        nextGen' = nextGen,
        nextSeq' = nextSeq,
        nextDragId' = nextDragId,
        dragLedger' = dragLedger,
        lastDeliveredSeq' = lastDeliveredSeq,
        duplicateTerminal' = duplicateTerminal,
        missingCancel' = missingCancel,
        droppedTerminal' = droppedTerminal,
        reorderedTerminal' = reorderedTerminal,
        staleZoneDelivered' = staleZoneDelivered,
        invalidRouteDelivered' = invalidRouteDelivered,
        deliveredMoves' = deliveredMoves,
        deliveredUps' = deliveredUps,
        deliveredCancels' = deliveredCancels,
        deliveredKeys' = deliveredKeys,
        imeDeferredCount' = imeDeferredCount,
      }
    }
  }

  /// Roc sync mounts/unmounts or enables/disables/hides edit control `eid`,
  /// clearing `COMPOSING` on unmount (`WM_NCDESTROY`) and restoring focus off
  /// ineligible controls (`Surface::restore_focus`).
  action mutateEdit(
    eid: int,
    newMounted: bool,
    newEnabled: bool,
    newVisible: bool
  ): bool = all {
    not(exited),
    eid.in(EDIT_IDS),
    val e = edits.get(eid)
    val nextEdit: EditCtrl = {
      ...e,
      mounted: newMounted,
      enabled: if (newMounted) newEnabled else false,
      visible: if (newMounted) newVisible else false,
      composing: if (newMounted and newEnabled and newVisible) e.composing else false,
      forcePending: if (newMounted) e.forcePending else false,
      applyPosted:
        if (not(newMounted)) false
        else if (e.composing and (not(newEnabled) or not(newVisible))) true
        else e.applyPosted,
    }
    val nextEdits = edits.put(eid, nextEdit)
    val nextFocus = fallbackFocus(focus, surfaces, nextEdits, exited)
    all {
      windowActive' = windowActive,
      modalBlocked' = modalBlocked,
      exited' = exited,
      surfaces' = surfaces,
      edits' = nextEdits,
      focus' = nextFocus,
      captured' = captured,
      win32CaptureGen' = win32CaptureGen,
      readyQueue' = readyQueue,
      pacedQueue' = pacedQueue,
      nextGen' = nextGen,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = dragLedger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = duplicateTerminal,
      missingCancel' = missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  /// Application exit (`App::finish_exit`): releases capture, clears queued
  /// input, unmounts controls, and clears focus.
  action exitApp: bool = all {
    not(exited),
    val closedSurfs = SURFACE_IDS.mapBy(id => {
      ...surfaces.get(id),
      mounted: false,
      enabled: false,
      visible: false,
      zone: 0,
    })
    val closedEdits = EDIT_IDS.mapBy(id => {
      ...edits.get(id),
      mounted: false,
      enabled: false,
      visible: false,
      composing: false,
      forcePending: false,
      applyPosted: false,
    })
    val closedLedger = match captured {
      | SomeDrag(d) => dragLedger.put(d.dragId, DragClosedNoHandler)
      | NoDrag => dragLedger
    }
    all {
      windowActive' = false,
      modalBlocked' = false,
      exited' = true,
      surfaces' = closedSurfs,
      edits' = closedEdits,
      focus' = NoFocus,
      captured' = NoDrag,
      win32CaptureGen' = 0,
      readyQueue' = List(),
      pacedQueue' = List(),
      nextGen' = nextGen,
      nextSeq' = nextSeq,
      nextDragId' = nextDragId,
      dragLedger' = closedLedger,
      lastDeliveredSeq' = lastDeliveredSeq,
      duplicateTerminal' = duplicateTerminal,
      missingCancel' = missingCancel,
      droppedTerminal' = droppedTerminal,
      reorderedTerminal' = reorderedTerminal,
      staleZoneDelivered' = staleZoneDelivered,
      invalidRouteDelivered' = invalidRouteDelivered,
      imeClobbered' = imeClobbered,
      imeDroppedPending' = imeDroppedPending,
      deliveredMoves' = deliveredMoves,
      deliveredUps' = deliveredUps,
      deliveredCancels' = deliveredCancels,
      deliveredKeys' = deliveredKeys,
      imeDeferredCount' = imeDeferredCount,
      imeSettledCount' = imeSettledCount,
    }
  }

  // --- 4d. Grouped Top-Level Step ------------------------------------------

  action pointerStep: bool = any {
    nondet sid = SURFACE_IDS.oneOf()
    nondet coord = COORDS.oneOf()
    nondet real = Set(true, false).oneOf()
    pointerDown(sid, coord, real),

    nondet sid = SURFACE_IDS.oneOf()
    nondet hitId = SURFACE_IDS.oneOf()
    nondet coord = COORDS.oneOf()
    nondet outside = Set(true, false).oneOf()
    pointerMove(sid, hitId, coord, outside),

    nondet sid = SURFACE_IDS.oneOf()
    nondet hitId = SURFACE_IDS.oneOf()
    nondet coord = COORDS.oneOf()
    nondet outside = Set(true, false).oneOf()
    pointerUp(sid, hitId, coord, outside),

    nondet sid = SURFACE_IDS.oneOf()
    osCaptureChanged(sid),

    nondet sid = SURFACE_IDS.oneOf()
    surfaceKeyDown(sid),
  }

  action drainStep: bool = drainOneInput

  action lifecycleStep: bool = any {
    nondet sid = SURFACE_IDS.oneOf()
    nondet m = Set(true, false).oneOf()
    nondet en = Set(true, false).oneOf()
    nondet vis = Set(true, false).oneOf()
    nondet z = Set(0, 1, 2).oneOf()
    mutateSurface(sid, m, en, vis, z),

    openModal,
    closeModal,
    deactivateWindow,
    activateWindow,
    exitApp,
  }

  action imeStep: bool = any {
    nondet eid = EDIT_IDS.oneOf()
    nondet compVal = TEXT_VALS.oneOf()
    imeStartComposition(eid, compVal),

    nondet eid = EDIT_IDS.oneOf()
    nondet committed = Set(true, false).oneOf()
    imeEndComposition(eid, committed),

    nondet eid = EDIT_IDS.oneOf()
    nondet newVal = TEXT_VALS.oneOf()
    nondet newEd = Set(true, false).oneOf()
    syncEditValue(eid, newVal, newEd),

    nondet eid = EDIT_IDS.oneOf()
    applyEditValue(eid),

    nondet eid = EDIT_IDS.oneOf()
    nondet typedVal = TEXT_VALS.oneOf()
    nondet accepts = Set(true, false).oneOf()
    editInputNotification(eid, typedVal, accepts),

    nondet eid = EDIT_IDS.oneOf()
    handleApplyPendingEdit(eid),

    nondet eid = EDIT_IDS.oneOf()
    nondet m = Set(true, false).oneOf()
    nondet en = Set(true, false).oneOf()
    nondet vis = Set(true, false).oneOf()
    mutateEdit(eid, m, en, vis),

    nondet sid = SURFACE_IDS.oneOf()
    moveFocus(FocusSurface(sid)),

    nondet eid = EDIT_IDS.oneOf()
    moveFocus(FocusEdit(eid)),

    moveFocus(NoFocus),
  }

  action step: bool = any {
    pointerStep,
    drainStep,
    lifecycleStep,
    imeStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Pointer capture is never stuck on an unmounted, disabled, hidden,
  /// modal-blocked, deactivated, or Win32-capture-lost surface, and Win32
  /// capture never leaks outside `InputState.captured`.
  val invCaptureNeverStuck: bool = and {
    match captured {
      | NoDrag => win32CaptureGen == 0
      | SomeDrag(d) =>
          val ctrl = surfaces.get(d.surfaceId)
          and {
            not(exited),
            windowActive,
            not(modalBlocked),
            ctrl.mounted,
            ctrl.enabled,
            ctrl.visible,
            ctrl.hwndGen == d.hwndGen,
            if (d.nativeCaptured) win32CaptureGen == d.hwndGen
            else win32CaptureGen == 0,
          }
    },
  }

  /// Every captured press terminates with at most one `Up` or `Cancel` (never
  /// both, never duplicated, and never silently lost when its cancel handler
  /// remains live).
  val invCaptureTerminalProtocol: bool = and {
    not(duplicateTerminal),
    not(missingCancel),
    match captured {
      | NoDrag => true
      | SomeDrag(d) =>
          d.dragId.in(dragLedger.keys()) and dragLedger.get(d.dragId) == DragOpen
    },
    dragLedger.keys().forall(id =>
      match captured {
        | SomeDrag(d) => (id == d.dragId) or (dragLedger.get(id) != DragOpen)
        | NoDrag => dragLedger.get(id) != DragOpen
      }
    ),
  }

  /// `LatestMove` coalescing never drops a terminal `Up`/`Cancel`, never
  /// reorders `Up`/`Cancel` before an older move, never delivers stale zone
  /// coordinates, and keeps at most one paced `Move` per target in `pacedQueue`.
  val invCoalescingOrderAndFreshness: bool = and {
    not(droppedTerminal),
    not(reorderedTerminal),
    not(staleZoneDelivered),
    pacedQueue.indices().forall(i => pacedQueue[i].phase == Move),
    pacedQueue.indices().forall(i =>
      pacedQueue.indices().forall(j =>
        (i == j) or not(
          pacedQueue[i].targetId == pacedQueue[j].targetId
            and pacedQueue[i].targetGen == pacedQueue[j].targetGen
        )
      )
    ),
  }

  /// Active IME composition is never clobbered by controlled `value` sync,
  /// `restore_controlled_value`, or `ApplyValue`; deferred syncs always settle
  /// cleanly once composition ends and `APPLY_PENDING_EDIT` runs.
  val invImeCompositionSafe: bool = and {
    not(imeClobbered),
    not(imeDroppedPending),
    EDIT_IDS.forall(id => {
      val e = edits.get(id)
      and {
        not(e.mounted) implies (not(e.composing) and not(e.forcePending) and not(e.applyPosted)),
        (e.mounted and not(e.composing) and not(e.applyPosted)) implies not(e.forcePending),
      }
    }),
  }

  /// Keyboard and pointer routing only target live, enabled, visible controls,
  /// and focus never remains on an unmounted, disabled, or hidden control.
  val invFocusAndRoutingValid: bool = and {
    not(invalidRouteDelivered),
    exited implies (
      focus == NoFocus
        and captured == NoDrag
        and win32CaptureGen == 0
        and readyQueue.length() == 0
        and pacedQueue.length() == 0
    ),
    match focus {
      | NoFocus => true
      | FocusSurface(s) => isSurfaceFocusEligible(surfaces.get(s), exited)
      | FocusEdit(e) => isEditEligible(edits.get(e), exited)
    },
  }

  /// Combined safety invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = and {
    invCaptureNeverStuck,
    invCaptureTerminalProtocol,
    invCoalescingOrderAndFreshness,
    invImeCompositionSafe,
    invFocusAndRoutingValid,
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// Rapid paced moves coalesce to the latest move while preserving terminal
  /// `Up` strictly after the coalesced move and releasing capture cleanly.
  run coalescedMovesPreserveReleaseTest =
    init
      .then(pointerDown(1, 1, true))
      .then(pointerMove(1, 1, 1, false))
      .then(pointerMove(1, 1, 2, false))
      .then(pointerUp(1, 1, 2, true))
      .then(all {
        assert(captured == NoDrag),
        assert(win32CaptureGen == 0),
        assert(pacedQueue.length() == 0),
        // Down + coalesced Move + Up = 3 packets.
        assert(readyQueue.length() == 3),
        assert(readyQueue[0].phase == Down),
        assert(readyQueue[1].phase == Move),
        assert(readyQueue[2].phase == Up),
        assert(allInvariants),
        drainOneInput,
      })
      .then(drainOneInput)
      .then(drainOneInput)
      .then(all {
        assert(deliveredMoves == 1),
        assert(deliveredUps == 1),
        assert(deliveredCancels == 0),
        assert(allInvariants),
        deactivateWindow,
      })

  /// Modal open, control disable, and window deactivation each cancel an
  /// active capture and deliver exactly one `Cancel` (idempotent if OS also
  /// sends `WM_CAPTURECHANGED`).
  run captureCancelledByModalDisableAndDeactivateTest =
    init
      // Case 1: Modal opens mid-drag.
      .then(pointerDown(1, 1, true))
      .then(openModal)
      .then(osCaptureChanged(1)) // Duplicate OS notification must be idempotent.
      .then(all {
        assert(captured == NoDrag),
        assert(win32CaptureGen == 0),
        assert(allInvariants),
        drainOneInput, // Down skipped while blocked; Cancel next.
      })
      .then(drainOneInput)
      .then(all {
        assert(deliveredCancels == 1),
        assert(allInvariants),
        closeModal,
      })
      // Case 2: Captured surface disabled mid-drag.
      .then(pointerDown(1, 1, true))
      .then(mutateSurface(1, true, false, true, 1))
      .then(all {
        assert(captured == NoDrag),
        assert(win32CaptureGen == 0),
        assert(allInvariants),
        drainOneInput,
      })
      .then(drainOneInput)
      .then(all {
        assert(deliveredCancels == 2),
        assert(allInvariants),
        mutateSurface(1, true, true, true, 1),
      })
      // Case 3: Window deactivates mid-drag.
      .then(pointerDown(1, 1, true))
      .then(deactivateWindow)
      .then(all {
        assert(captured == NoDrag),
        assert(win32CaptureGen == 0),
        assert(allInvariants),
        drainOneInput,
      })
      .then(drainOneInput)
      .then(all {
        assert(deliveredCancels == 3),
        assert(allInvariants),
        activateWindow,
      })

  /// Stale hit-zone coordinates are never delivered when the hit surface
  /// unmounts or changes its `pointer-zone` before `drain_input` runs, while
  /// a queued terminal `Up` is still delivered (without stale zone data).
  run staleZoneDroppedForMoveAndStrippedForUpTest =
    init
      .then(pointerDown(1, 1, true))
      .then(pointerMove(1, 2, 2, false))
      .then(pointerUp(1, 2, 2, false))
      // Surface 2 changes its pointer-zone before queued events drain.
      .then(mutateSurface(2, true, true, true, 1))
      .then(drainOneInput) // Down on 1 (fresh)
      .then(drainOneInput) // Move hitting stale zone on 2 -> dropped
      .then(drainOneInput) // Up hitting stale zone on 2 -> delivered with NoSample
      .then(all {
        assert(deliveredMoves == 0),
        assert(deliveredUps == 1),
        assert(not(staleZoneDelivered)),
        assert(not(droppedTerminal)),
        assert(allInvariants),
        deactivateWindow,
      })

  /// IME composition on `Control::Edit` (SingleLine), `Control::TextArea`
  /// (MultiLine), and `CivilEdit` defers controlled sync and `ApplyValue` until
  /// `WM_IME_ENDCOMPOSITION` + `APPLY_PENDING_EDIT`, reconciling cleanly
  /// without clobbering composition or losing focus.
  run imeDefersControlledSyncAndApplyValueTest =
    init
      // SingleLine (`Control::Edit`): sync + ApplyValue deferred until composition ends.
      .then(imeStartComposition(1, 2))
      .then(syncEditValue(1, 1, true))
      .then(applyEditValue(1))
      .then(all {
        assert(edits.get(1).composing),
        assert(edits.get(1).nativeBuffer == 0),
        assert(edits.get(1).forcePending),
        assert(focus == FocusEdit(1)),
        assert(allInvariants),
        imeEndComposition(1, false),
      })
      .then(handleApplyPendingEdit(1))
      .then(all {
        assert(not(edits.get(1).composing)),
        assert(not(edits.get(1).forcePending)),
        assert(edits.get(1).nativeBuffer == 1),
        assert(focus == FocusEdit(1)),
        assert(allInvariants),
        moveFocus(FocusEdit(2)),
      })
      // MultiLine (`Control::TextArea`): becoming read-only during composition defers.
      .then(handleApplyPendingEdit(1))
      .then(imeStartComposition(2, 2))
      .then(syncEditValue(2, 1, false))
      .then(all {
        assert(edits.get(2).nativeBuffer == 0),
        assert(edits.get(2).forcePending),
        assert(allInvariants),
        imeEndComposition(2, true),
      })
      .then(handleApplyPendingEdit(2))
      .then(all {
        assert(edits.get(2).nativeBuffer == 1),
        assert(not(edits.get(2).forcePending)),
        assert(focus == FocusEdit(2)),
        assert(allInvariants),
        moveFocus(FocusEdit(3)),
      })
      // Civil (`CivilEdit`): controlled value sync deferred during composition.
      .then(handleApplyPendingEdit(2))
      .then(imeStartComposition(3, 2))
      .then(syncEditValue(3, 1, true))
      .then(all {
        assert(edits.get(3).nativeBuffer == 0),
        assert(edits.get(3).forcePending),
        assert(allInvariants),
        imeEndComposition(3, false),
      })
      .then(handleApplyPendingEdit(3))
      .then(all {
        assert(edits.get(3).nativeBuffer == 1),
        assert(not(edits.get(3).forcePending)),
        assert(focus == FocusEdit(3)),
        assert(imeDeferredCount >= 3),
        assert(imeSettledCount >= 3),
        assert(allInvariants),
        exitApp,
      })

  /// Unmounting and remounting a captured, focused key-enabled surface releases
  /// capture without sending a stale `Cancel` to the new HWND generation,
  /// restores focus to a live eligible control, and drops queued stale keys.
  run unmountRemountClearsCaptureAndRestoresFocusTest =
    init
      .then(pointerDown(1, 1, true))
      .then(all {
        assert(focus == FocusSurface(1)),
        assert(win32CaptureGen == 1),
        surfaceKeyDown(1),
      })
      // Unmount surface 1 before queued Down/KeyDown drain.
      .then(mutateSurface(1, false, false, false, 0))
      .then(all {
        assert(captured == NoDrag),
        assert(win32CaptureGen == 0),
        assert(focus != FocusSurface(1)),
        assert(allInvariants),
        // Remount surface 1 with a fresh HWND generation.
        mutateSurface(1, true, true, true, 1),
      })
      .then(drainOneInput) // Stale Down for old gen 1 dropped.
      .then(drainOneInput) // Stale KeyDown for old gen 1 dropped.
      .then(all {
        assert(deliveredKeys == 0),
        assert(deliveredCancels == 0),
        assert(not(invalidRouteDelivered)),
        assert(allInvariants),
        moveFocus(FocusSurface(1)),
      })
      .then(surfaceKeyDown(1))
      .then(drainOneInput)
      .then(all {
        assert(deliveredKeys == 1),
        assert(allInvariants),
        exitApp,
      })

  /// Rejected `EN_CHANGE` during IME composition on `Control::Edit` does not
  /// clobber the in-progress composition buffer and reconciles cleanly after
  /// `WM_IME_ENDCOMPOSITION` and `APPLY_PENDING_EDIT`.
  run imeRejectedInputDefersRestoreUntilEndCompositionTest =
    init
      .then(imeStartComposition(1, 2))
      .then(editInputNotification(1, 2, false))
      .then(all {
        assert(edits.get(1).composing),
        assert(edits.get(1).nativeBuffer == 2),
        assert(edits.get(1).rocValue == 0),
        assert(edits.get(1).forcePending),
        assert(not(imeClobbered)),
        assert(allInvariants),
        imeEndComposition(1, true),
      })
      .then(handleApplyPendingEdit(1))
      .then(all {
        assert(not(edits.get(1).composing)),
        assert(not(edits.get(1).forcePending)),
        assert(edits.get(1).nativeBuffer == 0),
        assert(focus == FocusEdit(1)),
        assert(allInvariants),
        exitApp,
      })
}
