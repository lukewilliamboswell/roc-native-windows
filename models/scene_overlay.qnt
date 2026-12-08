// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the overlay stack that the scene shell
 * (`host/src/scene/`) keeps above one owner window: borderless DirectComposition
 * `ScenePopup` surfaces for `Menu`, `Submenu`, `Flyout` and `Tooltip`, and the
 * owned top-level `ModalDialog` that disables its owner while it is open.
 *
 * Grounded in:
 * - `docs/design/fluent/flyout.md` (light dismiss, focus on open and close,
 *   nesting only when the target is inside the open flyout),
 * - `docs/design/fluent/menu.md` (Escape closes one submenu level; outside
 *   click and item invoke close the whole menu chain; at most 3 levels),
 * - `docs/design/fluent/tooltip.md` (one tooltip at a time, never focusable,
 *   closed by key down, pointer press and focus loss),
 * - `docs/design/fluent/dialog.md` (one dialog per owner, no light dismiss,
 *   focus trapped, `EnableWindow(owner, FALSE)` while open, focus restored to
 *   the element saved on open),
 * - the shell's `ScenePopup` and `DismissReason` (`Escape`, `FocusLost`,
 *   `Programmatic`) in `host/src/scene/popup.rs`, and `Scene::cancel_capture`
 *   in `host-scene` for pointer capture.
 *
 * Scope & Fidelity Notes:
 * - The stack is ordered bottom to top. A `ModalDialog` is always at the
 *   bottom: opening it deactivates the owner, which light-dismisses every
 *   popup first. Popups then nest above it (a combo box or menu inside the
 *   dialog). A `Tooltip`, when shown, is always the top entry.
 * - Focus is abstracted to an owner control, the focused item of one overlay,
 *   or nothing (owner destroyed). Item navigation inside an overlay does not
 *   change the abstract target.
 * - `lastFocusBeforeOverlay` is the shell's saved-focus ledger: the target
 *   focused when each focus-taking overlay opened, restored when it closes if
 *   it is still live, otherwise the new top overlay or the first owner control.
 * - Bounded domains (`OWNER_CONTROLS = {1, 2}`, `MAX_STACK = 5`,
 *   `MAX_MENU_DEPTH = 3`, `MAX_ID = 24`) keep simulation and bounded checking
 *   fast while reaching every nesting order.
 */
module scene_overlay {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Overlay surface kinds hosted above one owner window.
  type OverlayKind =
    | Menu
    | Submenu
    | Flyout
    | Tooltip
    | ModalDialog

  /// One entry of the overlay stack (`ScenePopup` or the owned dialog HWND).
  type OverlayEntry = { kind: OverlayKind, id: int }

  /// Keyboard focus target.
  type FocusTarget =
    | NoFocus
    | OwnerFocus(int)
    | OverlayFocus(int)

  /// Focusable controls inside the owner window's scene.
  pure val OWNER_CONTROLS: Set[int] = Set(1, 2)

  /// Bound on simultaneously open overlays (dialog, flyout, 3-level menu
  /// chain would be 5; the tooltip slot is checked separately).
  pure val MAX_STACK: int = 5

  /// Menu plus at most two submenu levels (`menu.md`: keep at most 3 levels).
  pure val MAX_MENU_DEPTH: int = 3

  /// Bound on monotonic overlay identities.
  pure val MAX_ID: int = 24

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// Whether the owner window exists (`SceneHost` attached to a live HWND).
  var ownerAlive: bool

  /// Whether the owner window accepts input (`EnableWindow(owner, ...)`).
  var ownerEnabled: bool

  /// Open overlays, bottom to top.
  var stack: List[OverlayEntry]

  /// Current keyboard focus target.
  var focusedTarget: FocusTarget

  /// Whether a tooltip popup is shown.
  var tooltipVisible: bool

  /// Tooltip re-show window: a tooltip was shown recently, so the next one
  /// opens after the shorter between-show delay.
  var tooltipWarm: bool

  /// Whether the owner holds pointer capture (`Scene.captured` with `SetCapture`).
  var capturedPointer: bool

  /// Focus saved when each focus-taking overlay opened, keyed by overlay id.
  var lastFocusBeforeOverlay: int -> FocusTarget

  /// Next overlay identity.
  var nextId: int

  // --- Ghost / Specification Observers -------------------------------------

  /// True iff showing or hiding a tooltip ever moved focus or changed
  /// `ownerEnabled`.
  var tooltipTouchedOwner: bool

  /// True iff a dismissal of part of a menu chain left another level of that
  /// chain open on top.
  var chainLeftOpen: bool

  /// Witness counters for deterministic tests.
  var dismissCount: int
  var focusFallbackCount: int

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  /// Menu kinds that form a cascading menu chain.
  pure def isMenuKind(k: OverlayKind): bool =
    k == Menu or k == Submenu

  /// Overlays that close on outside click or app deactivation.
  pure def isLightDismiss(k: OverlayKind): bool =
    k != ModalDialog

  /// The stack without its tooltip (the focus-taking overlays). Every action
  /// shows the tooltip on top, so dropping it is a slice (cheaper for
  /// Apalache than a filter); `invTooltipNonFocusable` checks it stays there.
  pure def focusLayers(s: List[OverlayEntry]): List[OverlayEntry] =
    if (s.length() > 0 and s[s.length() - 1].kind == Tooltip) s.slice(0, s.length() - 1)
    else s

  pure def hasKind(s: List[OverlayEntry], k: OverlayKind): bool =
    s.indices().exists(i => s[i].kind == k)

  pure def hasModal(s: List[OverlayEntry]): bool =
    hasKind(s, ModalDialog)

  pure def hasTooltip(s: List[OverlayEntry]): bool =
    hasKind(s, Tooltip)

  /// Kind of the top entry, or `Tooltip` as a neutral answer for an empty list
  /// (callers check `length() > 0` first).
  pure def topKind(s: List[OverlayEntry]): OverlayKind =
    if (s.length() > 0) s[s.length() - 1].kind else Tooltip

  pure def topId(s: List[OverlayEntry]): int =
    if (s.length() > 0) s[s.length() - 1].id else 0

  /// Index of the `Menu` that starts the menu chain on top of `s`, or
  /// `s.length()` if the top is not a menu.
  pure def menuChainStart(s: List[OverlayEntry]): int =
    if (s.length() > 0 and isMenuKind(topKind(s)))
      s.indices().fold(0, (acc, i) => if (s[i].kind == Menu and i > acc) i else acc)
    else
      s.length()

  /// Depth of the menu chain on top of `s` (0 when the top is not a menu).
  pure def menuChainDepth(s: List[OverlayEntry]): int =
    s.length() - menuChainStart(s)

  /// Restore the saved target if it is still live once only `remaining`
  /// (focus layers) stays open; otherwise fall back to the new top overlay or
  /// the first owner control.
  pure def restoreTarget(saved: FocusTarget, remaining: List[OverlayEntry]): FocusTarget =
    if (remaining.length() > 0) {
      val top = topId(remaining)
      match saved {
        | OverlayFocus(id) => if (id == top) saved else OverlayFocus(top)
        | _ => OverlayFocus(top)
      }
    } else {
      match saved {
        | OwnerFocus(c) => if (OWNER_CONTROLS.contains(c)) saved else OwnerFocus(1)
        | _ => OwnerFocus(1)
      }
    }

  /// Close every focus layer from index `cut` up, hide the tooltip, and
  /// compute the restored focus. `cut` must be a valid index of `layers`.
  pure def closeFrom(
    layers: List[OverlayEntry],
    cut: int,
    saved: int -> FocusTarget
  ): { remaining: List[OverlayEntry], focus: FocusTarget, fellBack: bool, closed: int } =
    val remaining = layers.slice(0, cut)
    val savedFocus = saved.get(layers[cut].id)
    val focus = restoreTarget(savedFocus, remaining)
    {
      remaining: remaining,
      focus: focus,
      fellBack: focus != savedFocus,
      closed: layers.length() - cut,
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Assign every state variable at once.
  action commit(
    alive: bool,
    ownerOn: bool,
    s: List[OverlayEntry],
    f: FocusTarget,
    tv: bool,
    warm: bool,
    cap: bool,
    lf: int -> FocusTarget,
    nid: int,
    ttTouched: bool,
    chainOpen: bool,
    dismissed: int,
    fallbacks: int
  ): bool = all {
    ownerAlive' = alive,
    ownerEnabled' = ownerOn,
    stack' = s,
    focusedTarget' = f,
    tooltipVisible' = tv,
    tooltipWarm' = warm,
    capturedPointer' = cap,
    lastFocusBeforeOverlay' = lf,
    nextId' = nid,
    tooltipTouchedOwner' = ttTouched,
    chainLeftOpen' = chainOpen,
    dismissCount' = dismissed,
    focusFallbackCount' = fallbacks,
  }

  action init: bool = all {
    ownerAlive' = true,
    ownerEnabled' = true,
    stack' = List(),
    focusedTarget' = OwnerFocus(1),
    tooltipVisible' = false,
    tooltipWarm' = false,
    capturedPointer' = false,
    lastFocusBeforeOverlay' = Map(),
    nextId' = 1,
    tooltipTouchedOwner' = false,
    chainLeftOpen' = false,
    dismissCount' = 0,
    focusFallbackCount' = 0,
  }

  // --- 4a. Opening Overlays -------------------------------------------------

  /// Open a `Flyout` or a context `Menu` from the focused element: on the
  /// owner, inside the dialog, or nested inside an open flyout. The new
  /// surface takes focus (`ShowMode` Standard); the tooltip closes first and
  /// the owner's pointer capture is cancelled as the popup activates.
  action openOverlay(kind: OverlayKind): bool = all {
    ownerAlive,
    kind == Flyout or kind == Menu,
    nextId <= MAX_ID,
    val layers = focusLayers(stack)
    all {
      layers.length() < MAX_STACK,
      not(isMenuKind(topKind(layers))) or layers.length() == 0,
      layers.length() > 0 or ownerEnabled,
      commit(
        ownerAlive,
        ownerEnabled,
        layers.append({ kind: kind, id: nextId }),
        OverlayFocus(nextId),
        false,
        tooltipWarm,
        false,
        lastFocusBeforeOverlay.put(nextId, focusedTarget),
        nextId + 1,
        tooltipTouchedOwner,
        chainLeftOpen,
        dismissCount,
        focusFallbackCount
      ),
    }
  }

  /// Open a `Submenu` from the focused sub-item of the top menu level.
  action openSubmenu: bool = all {
    ownerAlive,
    nextId <= MAX_ID,
    val layers = focusLayers(stack)
    all {
      layers.length() > 0,
      layers.length() < MAX_STACK,
      isMenuKind(topKind(layers)),
      menuChainDepth(layers) < MAX_MENU_DEPTH,
      commit(
        ownerAlive,
        ownerEnabled,
        layers.append({ kind: Submenu, id: nextId }),
        OverlayFocus(nextId),
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay.put(nextId, focusedTarget),
        nextId + 1,
        tooltipTouchedOwner,
        chainLeftOpen,
        dismissCount,
        focusFallbackCount
      ),
    }
  }

  /// Open the owned modal dialog: the owner deactivates (every light-dismiss
  /// popup and the tooltip close), stale pointer capture is released, the
  /// owner is disabled, and focus moves into the dialog. The focus saved for
  /// restoration is the owner control the closing popups would restore.
  action openModalDialog: bool = all {
    ownerAlive,
    not(hasModal(stack)),
    nextId <= MAX_ID,
    val layers = focusLayers(stack)
    val saved =
      if (layers.length() > 0)
        restoreTarget(lastFocusBeforeOverlay.get(layers[0].id), List())
      else
        focusedTarget
    commit(
      ownerAlive,
      false,
      List({ kind: ModalDialog, id: nextId }),
      OverlayFocus(nextId),
      false,
      tooltipWarm,
      false,
      lastFocusBeforeOverlay.put(nextId, saved),
      nextId + 1,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount + layers.length(),
      focusFallbackCount
    )
  }

  // --- 4b. Tooltip ---------------------------------------------------------

  /// Show the one automatic tooltip on top of everything. It never takes
  /// focus (`WS_EX_NOACTIVATE`, `MA_NOACTIVATE`) and never touches the owner.
  action showTooltip: bool = all {
    ownerAlive,
    not(tooltipVisible),
    nextId <= MAX_ID,
    commit(
      ownerAlive,
      ownerEnabled,
      stack.append({ kind: Tooltip, id: nextId }),
      focusedTarget,
      true,
      true,
      capturedPointer,
      lastFocusBeforeOverlay,
      nextId + 1,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  /// Hide the tooltip (pointer left the safe zone, timeout). The re-show
  /// window stays warm.
  action hideTooltip: bool = all {
    tooltipVisible,
    commit(
      ownerAlive,
      ownerEnabled,
      focusLayers(stack),
      focusedTarget,
      false,
      tooltipWarm,
      capturedPointer,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  /// The between-show delay elapses with no tooltip shown.
  action tooltipCooldown: bool = all {
    tooltipWarm,
    not(tooltipVisible),
    commit(
      ownerAlive,
      ownerEnabled,
      stack,
      focusedTarget,
      tooltipVisible,
      false,
      capturedPointer,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  // --- 4c. Dismissal --------------------------------------------------------

  /// Escape (key down): the tooltip closes, then the top focus layer closes
  /// (`DismissReason::Escape`): one submenu level, the menu, the flyout, or
  /// the dialog (its Close action). Focus returns to the target saved on open.
  action escapeKey: bool = all {
    ownerAlive,
    stack.length() > 0,
    val layers = focusLayers(stack)
    if (layers.length() == 0) {
      commit(
        ownerAlive,
        ownerEnabled,
        layers,
        focusedTarget,
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay,
        nextId,
        tooltipTouchedOwner,
        chainLeftOpen,
        dismissCount,
        focusFallbackCount
      )
    } else {
      val r = closeFrom(layers, layers.length() - 1, lastFocusBeforeOverlay)
      commit(
        ownerAlive,
        not(hasModal(r.remaining)),
        r.remaining,
        r.focus,
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay,
        nextId,
        tooltipTouchedOwner,
        chainLeftOpen,
        dismissCount + r.closed,
        if (r.fellBack) focusFallbackCount + 1 else focusFallbackCount
      )
    }
  }

  /// Pointer press outside every overlay (`DismissReason::FocusLost`): the
  /// tooltip and the top light-dismiss overlay close in one step. A menu
  /// closes with its whole chain. The press is consumed. A dialog on top
  /// has no light dismiss, so the press does nothing.
  action outsideClick: bool = all {
    ownerAlive,
    val layers = focusLayers(stack)
    all {
      layers.length() > 0,
      isLightDismiss(topKind(layers)),
      val cut =
        if (isMenuKind(topKind(layers))) menuChainStart(layers)
        else layers.length() - 1
      val r = closeFrom(layers, cut, lastFocusBeforeOverlay)
      commit(
        ownerAlive,
        not(hasModal(r.remaining)),
        r.remaining,
        r.focus,
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay,
        nextId,
        tooltipTouchedOwner,
        chainLeftOpen
          or (isMenuKind(topKind(layers)) and isMenuKind(topKind(r.remaining)) and r.remaining.length() > 0),
        dismissCount + r.closed,
        if (r.fellBack) focusFallbackCount + 1 else focusFallbackCount
      ),
    }
  }

  /// The app window deactivates, moves or resizes (`WM_ACTIVATE(WA_INACTIVE)`,
  /// `WM_CANCELMODE`): every light-dismiss overlay and the tooltip close and
  /// pointer capture is cancelled. A dialog stays open.
  action appDeactivate: bool = all {
    ownerAlive,
    val layers = focusLayers(stack)
    val cut = if (hasModal(layers)) 1 else 0
    all {
      layers.length() > cut or tooltipVisible or capturedPointer,
      if (layers.length() > cut) {
        val r = closeFrom(layers, cut, lastFocusBeforeOverlay)
        commit(
          ownerAlive,
          not(hasModal(r.remaining)),
          r.remaining,
          r.focus,
          false,
          tooltipWarm,
          false,
          lastFocusBeforeOverlay,
          nextId,
          tooltipTouchedOwner,
          chainLeftOpen,
          dismissCount + r.closed,
          if (r.fellBack) focusFallbackCount + 1 else focusFallbackCount
        )
      } else {
        commit(
          ownerAlive,
          ownerEnabled,
          layers,
          focusedTarget,
          false,
          tooltipWarm,
          false,
          lastFocusBeforeOverlay,
          nextId,
          tooltipTouchedOwner,
          chainLeftOpen,
          dismissCount,
          focusFallbackCount
        )
      }
    }
  }

  /// Invoke the focused item of the top layer (`DismissReason::Programmatic`):
  /// a menu item closes the whole menu chain; a dialog button closes the
  /// dialog and re-enables the owner. Invoking flyout content keeps it open
  /// and is not modelled.
  action invokeItem: bool = all {
    ownerAlive,
    val layers = focusLayers(stack)
    all {
      layers.length() > 0,
      isMenuKind(topKind(layers)) or topKind(layers) == ModalDialog,
      val cut =
        if (isMenuKind(topKind(layers))) menuChainStart(layers)
        else layers.length() - 1
      val r = closeFrom(layers, cut, lastFocusBeforeOverlay)
      commit(
        ownerAlive,
        not(hasModal(r.remaining)),
        r.remaining,
        r.focus,
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay,
        nextId,
        tooltipTouchedOwner,
        chainLeftOpen
          or (isMenuKind(topKind(layers)) and isMenuKind(topKind(r.remaining)) and r.remaining.length() > 0),
        dismissCount + r.closed,
        if (r.fellBack) focusFallbackCount + 1 else focusFallbackCount
      ),
    }
  }

  // --- 4d. Focus & Pointer on the Owner ---------------------------------------

  /// Tab / arrow focus move. Inside an overlay focus stays in the top layer
  /// (menus swallow Tab, dialogs and flyouts cycle). With no overlay it moves
  /// between owner controls. Either way the tooltip closes.
  action focusMove: bool = all {
    ownerAlive,
    val layers = focusLayers(stack)
    val nextFocus =
      if (layers.length() > 0) focusedTarget
      else match focusedTarget {
        | OwnerFocus(c) => if (c == 1) OwnerFocus(2) else OwnerFocus(1)
        | _ => OwnerFocus(1)
      }
    all {
      layers.length() > 0 or ownerEnabled,
      commit(
        ownerAlive,
        ownerEnabled,
        layers,
        nextFocus,
        false,
        tooltipWarm,
        capturedPointer,
        lastFocusBeforeOverlay,
        nextId,
        tooltipTouchedOwner,
        chainLeftOpen,
        dismissCount,
        focusFallbackCount
      ),
    }
  }

  /// Pointer press on owner control `c` with no focus layer open: the tooltip
  /// closes, `c` takes focus and the owner captures the pointer
  /// (`CapturePolicy::OnPress`). With a layer open the press is an
  /// `outsideClick`; with the dialog open the owner is disabled.
  action pointerDownOwner(c: int): bool = all {
    ownerAlive,
    ownerEnabled,
    OWNER_CONTROLS.contains(c),
    not(capturedPointer),
    focusLayers(stack).length() == 0,
    commit(
      ownerAlive,
      ownerEnabled,
      List(),
      OwnerFocus(c),
      false,
      tooltipWarm,
      true,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  /// Pointer release ends the capture.
  action pointerUpOwner: bool = all {
    capturedPointer,
    commit(
      ownerAlive,
      ownerEnabled,
      stack,
      focusedTarget,
      tooltipVisible,
      tooltipWarm,
      false,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  // --- 4e. Owner Lifecycle ----------------------------------------------------

  /// Owner close or destroy: the owner is re-enabled before destruction (as
  /// `Modal::release_owner` does), every overlay is destroyed with it, and
  /// capture and focus are released.
  action ownerDestroy: bool = all {
    ownerAlive,
    commit(
      false,
      true,
      List(),
      NoFocus,
      false,
      false,
      false,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount + focusLayers(stack).length(),
      focusFallbackCount
    ),
  }

  /// A new owner window mounts (keeps traces going after teardown).
  action ownerRecreate: bool = all {
    not(ownerAlive),
    commit(
      true,
      true,
      List(),
      OwnerFocus(1),
      false,
      false,
      false,
      lastFocusBeforeOverlay,
      nextId,
      tooltipTouchedOwner,
      chainLeftOpen,
      dismissCount,
      focusFallbackCount
    ),
  }

  /// Top-level nondeterministic step grouped by subsystem for balanced sampling.
  action step: bool = any {
    // Opening overlays
    any {
      nondet kind = Set(Flyout, Menu).oneOf()
      openOverlay(kind),
      openSubmenu,
      openModalDialog,
    },
    // Tooltip
    any {
      showTooltip,
      hideTooltip,
      tooltipCooldown,
    },
    // Dismissal
    any {
      escapeKey,
      outsideClick,
      appDeactivate,
      invokeItem,
    },
    // Focus & pointer on the owner
    any {
      focusMove,
      nondet c = OWNER_CONTROLS.oneOf()
      pointerDownOwner(c),
      pointerUpOwner,
    },
    // Owner lifecycle
    any {
      ownerDestroy,
      ownerRecreate,
    },
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// The focus layers of the current stack, shared by the invariants.
  val layersNow: List[OverlayEntry] = focusLayers(stack)

  /// Structural sanity: bounded stack, unique ids, saved focus recorded for
  /// every focus layer, nothing open without an owner.
  val invStackWellFormed: bool = and {
    layersNow.length() <= MAX_STACK,
    stack.indices().forall(i => stack.indices().forall(j => i != j implies stack[i].id != stack[j].id)),
    layersNow.indices().forall(i =>
      lastFocusBeforeOverlay.keys().contains(layersNow[i].id)
    ),
    not(ownerAlive) implies stack.length() == 0,
  }

  /// Modal owner discipline: the owner is disabled exactly while the one
  /// dialog is on the stack (never left disabled once the stack empties), and
  /// the dialog is the bottom entry.
  val invModalOwnerDiscipline: bool = and {
    ownerEnabled == not(hasModal(stack)),
    stack.indices().forall(i => stack[i].kind == ModalDialog implies i == 0),
  }

  /// Tooltip non-focusability: at most one tooltip, always on top, mirrored by
  /// `tooltipVisible`; focus never rests on it and it never moved focus or
  /// changed the owner's enabled state.
  val invTooltipNonFocusable: bool = and {
    tooltipVisible == hasTooltip(stack),
    stack.indices().forall(i => stack[i].kind == Tooltip implies i == stack.length() - 1),
    tooltipVisible implies tooltipWarm,
    match focusedTarget {
      | OverlayFocus(id) => not(stack.indices().exists(i => stack[i].id == id and stack[i].kind == Tooltip))
      | _ => true
    },
    not(tooltipTouchedOwner),
  }

  /// Submenu ancestry: every `Submenu` sits directly above a menu level, so a
  /// `Menu` is below it, and a chain never exceeds 3 levels.
  val invSubmenuAncestry: bool = and {
    stack.indices().forall(i =>
      stack[i].kind == Submenu implies (i > 0 and isMenuKind(stack[i - 1].kind))
    ),
    menuChainDepth(layersNow) <= MAX_MENU_DEPTH,
  }

  /// Light-dismiss atomicity: a dismissal never leaves part of a menu chain
  /// open, and focus is always on a live target: the top focus layer while
  /// one is open, otherwise an enabled owner control, and nothing only once
  /// the owner is gone. Focus is therefore never on a closed overlay.
  val invLightDismissAtomic: bool = and {
    not(chainLeftOpen),
    match focusedTarget {
      | NoFocus => not(ownerAlive)
      | OwnerFocus(c) => and {
          ownerAlive,
          ownerEnabled,
          OWNER_CONTROLS.contains(c),
          layersNow.length() == 0,
        }
      | OverlayFocus(id) => and {
          layersNow.length() > 0,
          topId(layersNow) == id,
        }
    },
  }

  /// Pointer capture release: the owner holds capture only with no focus
  /// layer open, so opening the dialog (or any popup) clears stale capture.
  val invPointerCaptureReleased: bool = and {
    capturedPointer implies (ownerAlive and layersNow.length() == 0),
    hasModal(stack) implies not(capturedPointer),
  }

  /// Combined invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = and {
    invStackWellFormed,
    invModalOwnerDiscipline,
    invTooltipNonFocusable,
    invSubmenuAncestry,
    invLightDismissAtomic,
    invPointerCaptureReleased,
  }

  // =========================================================================
  // 6. Deterministic Witness Tests (`quint test`)
  // =========================================================================

  /// Opening the dialog while the owner holds capture releases it, disables
  /// the owner and takes focus; Escape re-enables the owner and restores the
  /// opener's focus.
  run modalOpenAndCloseRestoresOwnerTest =
    init
      .then(pointerDownOwner(2))
      .expect(capturedPointer and focusedTarget == OwnerFocus(2) and allInvariants)
      .then(openModalDialog)
      .expect(
        not(ownerEnabled)
          and not(capturedPointer)
          and focusedTarget == OverlayFocus(1)
          and allInvariants
      )
      .then(escapeKey)
      .expect(
        ownerEnabled
          and stack.length() == 0
          and focusedTarget == OwnerFocus(2)
          and allInvariants
      )

  /// Escape closes one submenu level at a time; focus walks back down the
  /// chain to the owner control.
  run nestedMenuEscapeOneLevelTest =
    init
      .then(openOverlay(Menu))
      .then(openSubmenu)
      .then(openSubmenu)
      .expect(menuChainDepth(stack) == 3 and focusedTarget == OverlayFocus(3) and allInvariants)
      .then(escapeKey)
      .expect(stack.length() == 2 and focusedTarget == OverlayFocus(2) and allInvariants)
      .then(escapeKey)
      .expect(stack.length() == 1 and focusedTarget == OverlayFocus(1) and allInvariants)
      .then(escapeKey)
      .expect(stack.length() == 0 and focusedTarget == OwnerFocus(1) and allInvariants)

  /// An outside click on a submenu closes the whole chain at once, and the
  /// flyout the menu was opened from stays open with focus back on it.
  run nestedMenuOutsideClickClosesChainTest =
    init
      .then(openOverlay(Flyout))
      .then(openOverlay(Menu))
      .then(openSubmenu)
      .then(showTooltip)
      .expect(stack.length() == 4 and tooltipVisible and allInvariants)
      .then(outsideClick)
      .expect(
        stack == List({ kind: Flyout, id: 1 })
          and not(tooltipVisible)
          and focusedTarget == OverlayFocus(1)
          and dismissCount == 2
          and allInvariants
      )
      .then(outsideClick)
      .expect(stack.length() == 0 and focusedTarget == OwnerFocus(1) and allInvariants)

  /// A tooltip never takes focus or touches the owner, over the owner, over a
  /// menu and over the dialog; opening a menu hides it first.
  run tooltipNeverStealsFocusTest =
    init
      .then(showTooltip)
      .expect(focusedTarget == OwnerFocus(1) and ownerEnabled and tooltipVisible and allInvariants)
      .then(openOverlay(Menu))
      .expect(not(tooltipVisible) and focusedTarget == OverlayFocus(2) and allInvariants)
      .then(showTooltip)
      .expect(focusedTarget == OverlayFocus(2) and stack.length() == 2 and allInvariants)
      .then(escapeKey)
      .expect(stack.length() == 0 and focusedTarget == OwnerFocus(1) and allInvariants)
      .then(openModalDialog)
      .then(showTooltip)
      .expect(not(ownerEnabled) and focusedTarget == OverlayFocus(4) and allInvariants)
      .then(hideTooltip)
      .then(tooltipCooldown)
      .expect(not(tooltipWarm) and not(ownerEnabled) and allInvariants)

  /// The dialog has no light dismiss; a flyout inside it does, and closing it
  /// returns focus to the dialog while the owner stays disabled.
  run flyoutInsideDialogTest =
    init
      .then(openModalDialog)
      .then(openOverlay(Flyout))
      .expect(not(ownerEnabled) and focusedTarget == OverlayFocus(2) and allInvariants)
      .then(outsideClick)
      .expect(
        stack == List({ kind: ModalDialog, id: 1 })
          and not(ownerEnabled)
          and focusedTarget == OverlayFocus(1)
          and allInvariants
      )
      .then(appDeactivate)
      .fail()

  /// A menu item opens the dialog: invoke closes the menu chain, the dialog
  /// opens, and its button closes it again.
  run menuInvokeOpensDialogTest =
    init
      .then(focusMove)
      .then(openOverlay(Menu))
      .then(openSubmenu)
      .then(invokeItem)
      .expect(stack.length() == 0 and focusedTarget == OwnerFocus(2) and allInvariants)
      .then(openModalDialog)
      .then(invokeItem)
      .expect(ownerEnabled and focusedTarget == OwnerFocus(2) and allInvariants)

  /// Destroying the owner with a dialog, a flyout, a menu and a tooltip open
  /// re-enables it, closes everything and releases capture and focus.
  run ownerTeardownCleanupTest =
    init
      .then(openModalDialog)
      .then(openOverlay(Flyout))
      .then(openOverlay(Menu))
      .then(showTooltip)
      .expect(stack.length() == 4 and not(ownerEnabled) and allInvariants)
      .then(ownerDestroy)
      .expect(
        not(ownerAlive)
          and ownerEnabled
          and stack.length() == 0
          and not(tooltipVisible)
          and not(capturedPointer)
          and focusedTarget == NoFocus
          and allInvariants
      )
      .then(ownerRecreate)
      .expect(ownerAlive and focusedTarget == OwnerFocus(1) and allInvariants)
}
