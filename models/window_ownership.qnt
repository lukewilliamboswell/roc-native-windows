// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of native window ownership, owned modal
 * `Ui.dialog` blocking and focus restoration, `App.calendars` popup ownership,
 * `WM_CLOSE` / `close_requests` dispatch, and clean application exit in
 * `host/src/surfaces.rs`, `host/src/modal.rs`, `host/src/window/mod.rs`, and
 * `host/src/civil/calendar_native.rs`.
 *
 * Scope & Fidelity Notes:
 * - Maps directly to `SurfaceRegistry`, `Mounted`, `Modal`, `Calendar`,
 *   `App.calendars`, `App.close_requests`, `App.quit_posted`,
 *   `SurfaceRegistry.selected`, and `SurfaceRegistry.exited`.
 * - Covers both managed multi-window mode (`Ui.windows`) and legacy
 *   single-window mode (`Ui.window` / `ROOT`), including owned modal
 *   `Ui.dialog`s and date-picker `Calendar` popups (on top-level windows or
 *   inside modal dialogs).
 * - Models the Win32 ownership contract: disabling an owner on modal/calendar
 *   entry (`Modal::begin`), re-enabling the owner BEFORE native destruction
 *   (`Modal::release_owner`), restoring activation and opener focus only when
 *   the modal was active and its owner survives unblocked (`Modal::finish`),
 *   retiring calendars before surface sync (`App::reconcile_calendars`), and
 *   exiting cleanly once no top-level windows remain mounted.
 * - Bounded small domains (`TOP_IDS = {1, 2, 3}`, `MAX_CLOSE_QUEUE = 6`,
 *   `MAX_GEN = 40`) keep simulation and bounded checking fast while exploring
 *   every ownership interleaving.
 */
module window_ownership {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Bounded set of top-level window identifiers (`Ui.windows` entries, or `1`
  /// for legacy `ROOT`).
  pure val TOP_IDS: Set[int] = Set(1, 2, 3)

  /// Bounded capacity for `App.close_requests`.
  pure val MAX_CLOSE_QUEUE: int = 6

  /// Upper bound on monotonic native HWND generation identifiers.
  pure val MAX_GEN: int = 40

  /// Outermost windowing mode (`SurfaceRegistry.managed: Option<bool>`).
  /// - `Managed`: `Ui.windows` collection; every top-level window requires a
  ///   `close-request` handler and unmounting the last window exits the app.
  /// - `Legacy(hasCloseHandler)`: single `ROOT` window; without a handler,
  ///   `WM_CLOSE` shuts down the surface and posts quit directly.
  type WindowMode =
    | Managed
    | Legacy(bool)

  /// Owning surface for a date-picker `Calendar` popup (`App.calendars`).
  type CalendarOwner =
    | CalOnWindow(int)
    | CalOnDialog(int)

  /// Native top-level HWND roles managed by the host.
  /// - `TopWindow(w)`: independent application window (`Declaration.owner == None`)
  /// - `ModalDialog(w)`: owned `Ui.dialog` (`Declaration.owner == Some(w)`)
  /// - `CalendarPopup(co)`: owned native date-picker dialog (`App.calendars`)
  type SurfaceId =
    | TopWindow(int)
    | ModalDialog(int)
    | CalendarPopup(CalendarOwner)

  /// Optional surface reference (active Win32 window or `SurfaceRegistry.selected`).
  type OptionSurface =
    | NoSurface
    | SomeSurface(SurfaceId)

  /// Focusable control slots within a `TopWindow` or `ModalDialog`.
  /// - `DefaultControl`: first tab-stop control (`modal::focus_first`)
  /// - `OpenerControl`: control that triggered a `Ui.dialog` (`Modal.opener`)
  /// - `DateChooserControl`: date-picker button (`CalendarOrigin.button`)
  type FocusSlot =
    | DefaultControl
    | OpenerControl
    | DateChooserControl

  /// Native `Modal` guard metadata (`host/src/modal.rs:174-180`) plus the
  /// dialog HWND generation used to detect stale `close_requests`.
  type ModalGuard = {
    opener: FocusSlot,
    activateOnShow: bool,
    restoreEnabled: bool,
    generation: int,
  }

  /// Open `Calendar` popup metadata (`host/src/civil/calendar_native.rs:49-64`).
  type CalendarState = {
    opener: FocusSlot,
    activateOnShow: bool,
    restoreEnabled: bool,
  }

  /// Pending close request (`App.close_requests: VecDeque<(Key, usize)>`).
  type CloseRequest = {
    target: SurfaceId,
    generation: int,
  }

  // =========================================================================
  // 2. State Variables (grounded in `SurfaceRegistry`, `Modal`, `Calendar`, `App`)
  // =========================================================================

  /// Outermost windowing mode (`SurfaceRegistry.managed`); immutable after boot.
  var mode: WindowMode

  /// Currently mounted top-level windows (`SurfaceRegistry.mounted`, `owner == None`).
  var topWindows: Set[int]

  /// Native HWND generation for each mounted top-level window.
  var topGens: int -> int

  /// Mounted `Ui.dialog`s keyed by owning top-level window (`Declaration.owner == Some(w)`).
  var modals: int -> ModalGuard

  /// Open date-picker popups (`App.calendars: BTreeMap<Key, Calendar>`).
  var calendars: CalendarOwner -> CalendarState

  /// Win32 `IsWindowEnabled(hwnd)` state for every live `SurfaceId`.
  var windowEnabled: SurfaceId -> bool

  /// Win32 active / foreground window (`GetActiveWindow` / `GetForegroundWindow`).
  var activeSurface: OptionSurface

  /// Registry-selected surface (`SurfaceRegistry.selected`), always a mounted
  /// `TopWindow` or `ModalDialog` when the app is alive.
  var selectedSurface: OptionSurface

  /// Currently focused control slot inside each live `TopWindow` or `ModalDialog`.
  var focusedSlot: SurfaceId -> FocusSlot

  /// FIFO queue of pending `WM_CLOSE` requests (`App.close_requests`).
  var closeRequests: List[CloseRequest]

  /// Next native HWND generation identifier.
  var nextGen: int

  /// `SurfaceRegistry.exited: bool` (`surfaces.rs:748`).
  var exited: bool

  /// `App.quit_posted: bool` (`window/mod.rs:86,699`).
  var quitPosted: bool

  // --- Ghost / Specification Observers for Invariants & Witnesses ----------

  /// True iff any modal dialog or calendar popup was destroyed while its live
  /// owner was still disabled (`EnableWindow(owner, TRUE)` must precede
  /// `DestroyWindow`).
  var destroyBeforeReenable: bool

  /// True iff a `close-request` was ever dispatched after `exited`.
  var closeDispatchedAfterExit: bool

  /// True iff a `close-request` was ever dispatched for a blocked surface.
  var closeDispatchedWhileBlocked: bool

  /// True iff queuing or declining a close request ever mounted a new window.
  var closeOpenedWindow: bool

  /// Most recent surface whose `close-request` was declined by Roc.
  var lastCloseDeclined: OptionSurface

  /// Counters for witness assertions.
  var declinedCloses: int
  var acceptedCloses: int

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  /// Maps a `CalendarOwner` to the owning `SurfaceId`.
  pure def calOwnerSurface(co: CalendarOwner): SurfaceId =
    match co {
      | CalOnWindow(w) => TopWindow(w)
      | CalOnDialog(w) => ModalDialog(w)
    }

  /// Whether a `SurfaceId` belongs to the `SurfaceRegistry` (`TopWindow` or `ModalDialog`).
  pure def isRegistrySurface(s: SurfaceId): bool =
    match s {
      | TopWindow(_) => true
      | ModalDialog(_) => true
      | CalendarPopup(_) => false
    }

  /// Whether a `CalendarOwner` carries an identifier within `TOP_IDS`.
  pure def validCalOwner(co: CalendarOwner): bool =
    match co {
      | CalOnWindow(w) => w.in(TOP_IDS)
      | CalOnDialog(w) => w.in(TOP_IDS)
    }

  /// Whether a `SurfaceId` carries identifiers within `TOP_IDS`.
  pure def validSurfaceId(s: SurfaceId): bool =
    match s {
      | TopWindow(w) => w.in(TOP_IDS)
      | ModalDialog(w) => w.in(TOP_IDS)
      | CalendarPopup(co) => validCalOwner(co)
    }

  /// Set of all currently live `SurfaceId`s across windows, dialogs, and calendars.
  pure def liveSurfaces(
    tops: Set[int],
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): Set[SurfaceId] =
    tops.map(w => TopWindow(w))
      .union(ms.keys().map(w => ModalDialog(w)))
      .union(cs.keys().map(co => CalendarPopup(co)))

  /// Set of all mounted `SurfaceRegistry` surfaces (`TopWindow` and `ModalDialog`).
  pure def registrySurfaces(
    tops: Set[int],
    ms: int -> ModalGuard
  ): Set[SurfaceId] =
    tops.map(w => TopWindow(w)).union(ms.keys().map(w => ModalDialog(w)))

  /// Whether top-level window `w` is currently blocked by an owned modal dialog
  /// or calendar popup (`App::window_blocked`).
  pure def isTopBlocked(
    w: int,
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): bool =
    w.in(ms.keys()) or CalOnWindow(w).in(cs.keys())

  /// Whether modal dialog `ModalDialog(w)` is currently blocked by an open calendar popup.
  pure def isDialogBlocked(
    w: int,
    cs: CalendarOwner -> CalendarState
  ): bool =
    CalOnDialog(w).in(cs.keys())

  /// Whether surface `s` is currently blocked by any owned modal panel.
  pure def isSurfaceBlocked(
    s: SurfaceId,
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): bool =
    match s {
      | TopWindow(w) => isTopBlocked(w, ms, cs)
      | ModalDialog(w) => isDialogBlocked(w, cs)
      | CalendarPopup(_) => false
    }

  /// Whether surface `s` is blocked specifically by a `Ui.dialog` (`SurfaceRegistry::blocked`).
  pure def isDialogOwnerBlocked(s: SurfaceId, ms: int -> ModalGuard): bool =
    match s {
      | TopWindow(w) => w.in(ms.keys())
      | ModalDialog(_) => false
      | CalendarPopup(_) => false
    }

  /// Native HWND generation of a live `TopWindow` or `ModalDialog`, or `-1`.
  pure def surfaceGen(
    s: SurfaceId,
    tGens: int -> int,
    ms: int -> ModalGuard
  ): int =
    match s {
      | TopWindow(w) => if (w.in(tGens.keys())) tGens.get(w) else -1
      | ModalDialog(w) => if (w.in(ms.keys())) ms.get(w).generation else -1
      | CalendarPopup(_) => -1
    }

  /// Whether a `CloseRequest` is already present in `q` (dedup in `App::request_close`).
  pure def containsCloseRequest(q: List[CloseRequest], req: CloseRequest): bool =
    q.indices().exists(i => q[i] == req)

  /// Deterministic minimum of a non-empty set of window IDs.
  pure def minWindowId(s: Set[int]): int =
    s.fold(999, (acc, x) => if (x < acc) x else acc)

  /// The highest enabled surface owned by top-level window `w`.
  pure def topMostEnabledFor(
    w: int,
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): SurfaceId =
    if (CalOnWindow(w).in(cs.keys())) CalendarPopup(CalOnWindow(w))
    else if (w.in(ms.keys())) (
      if (CalOnDialog(w).in(cs.keys())) CalendarPopup(CalOnDialog(w))
      else ModalDialog(w)
    )
    else TopWindow(w)

  /// The unblocked `SurfaceRegistry` surface for top-level window `w`.
  pure def unblockedRegistryFor(w: int, ms: int -> ModalGuard): SurfaceId =
    if (w.in(ms.keys())) ModalDialog(w) else TopWindow(w)

  /// Fallback Win32 active surface when the previous active window closes.
  pure def fallbackActive(
    tops: Set[int],
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): OptionSurface =
    if (tops.size() == 0) NoSurface
    else SomeSurface(topMostEnabledFor(minWindowId(tops), ms, cs))

  /// Fallback `SurfaceRegistry.selected` when the previous selection is unmounted
  /// or becomes blocked by an owned `Ui.dialog` (`SurfaceRegistry::sync_with`).
  pure def resolveSelected(
    prev: OptionSurface,
    prevDialogOwner: OptionSurface,
    tops: Set[int],
    ms: int -> ModalGuard
  ): OptionSurface =
    if (tops.size() == 0) {
      NoSurface
    } else {
      val mounted = registrySurfaces(tops, ms)
      match prev {
        | SomeSurface(s) =>
            if (s.in(mounted) and not(isDialogOwnerBlocked(s, ms))) {
              SomeSurface(s)
            } else {
              match s {
                | TopWindow(w) =>
                    if (w.in(tops) and w.in(ms.keys())) SomeSurface(ModalDialog(w))
                    else SomeSurface(unblockedRegistryFor(minWindowId(tops), ms))
                | ModalDialog(_) =>
                    match prevDialogOwner {
                      | SomeSurface(owner) =>
                          if (owner.in(mounted) and not(isDialogOwnerBlocked(owner, ms)))
                            SomeSurface(owner)
                          else
                            SomeSurface(unblockedRegistryFor(minWindowId(tops), ms))
                      | NoSurface =>
                          SomeSurface(unblockedRegistryFor(minWindowId(tops), ms))
                    }
                | CalendarPopup(_) =>
                    SomeSurface(unblockedRegistryFor(minWindowId(tops), ms))
              }
            }
        | NoSurface =>
            SomeSurface(unblockedRegistryFor(minWindowId(tops), ms))
      }
    }

  /// Removes a key from an `int -> a` map.
  pure def removeIntKey(m: int -> a, k: int): int -> a =
    m.keys().exclude(Set(k)).mapBy(x => m.get(x))

  /// Removes a set of keys from a `SurfaceId -> a` map.
  pure def removeSurfaceKeys(m: SurfaceId -> a, dropSet: Set[SurfaceId]): SurfaceId -> a =
    m.keys().exclude(dropSet).mapBy(x => m.get(x))

  /// Removes a set of keys from a `CalendarOwner -> a` map.
  pure def removeCalKeys(m: CalendarOwner -> a, dropSet: Set[CalendarOwner]): CalendarOwner -> a =
    m.keys().exclude(dropSet).mapBy(x => m.get(x))

  /// True iff `req` cannot be dispatched in `App::drain_closes`: the app has
  /// exited, the surface was unmounted or recreated with a new HWND generation,
  /// or the surface is currently blocked by an owned modal dialog or calendar.
  pure def isStaleOrBlockedClose(
    req: CloseRequest,
    isExited: bool,
    tops: Set[int],
    tGens: int -> int,
    ms: int -> ModalGuard,
    cs: CalendarOwner -> CalendarState
  ): bool = or {
    isExited,
    not(req.target.in(registrySurfaces(tops, ms))),
    surfaceGen(req.target, tGens, ms) != req.generation,
    isSurfaceBlocked(req.target, ms, cs),
  }

  /// Whether `req.target` has a Roc `close-request` handler in `m`.
  pure def hasCloseHandler(m: WindowMode, target: SurfaceId): bool =
    match target {
      | ModalDialog(_) => true
      | TopWindow(_) =>
          match m {
            | Managed => true
            | Legacy(hasHandler) => hasHandler
          }
      | CalendarPopup(_) => false
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Initializes the host in managed multi-window mode (`Ui.windows`) with
  /// initial window `TopWindow(1)` mounted and active.
  action initManaged: bool = all {
    mode' = Managed,
    topWindows' = Set(1),
    topGens' = Map(1 -> 1),
    modals' = Map(),
    calendars' = Map(),
    windowEnabled' = Map(TopWindow(1) -> true),
    activeSurface' = SomeSurface(TopWindow(1)),
    selectedSurface' = SomeSurface(TopWindow(1)),
    focusedSlot' = Map(TopWindow(1) -> DefaultControl),
    closeRequests' = List(),
    nextGen' = 2,
    exited' = false,
    quitPosted' = false,
    destroyBeforeReenable' = false,
    closeDispatchedAfterExit' = false,
    closeDispatchedWhileBlocked' = false,
    closeOpenedWindow' = false,
    lastCloseDeclined' = NoSurface,
    declinedCloses' = 0,
    acceptedCloses' = 0,
  }

  /// Initializes the host in legacy single-window mode (`Ui.window` / `ROOT`),
  /// with or without an explicit `close-request` handler.
  action initLegacy(hasHandler: bool): bool = all {
    mode' = Legacy(hasHandler),
    topWindows' = Set(1),
    topGens' = Map(1 -> 1),
    modals' = Map(),
    calendars' = Map(),
    windowEnabled' = Map(TopWindow(1) -> true),
    activeSurface' = SomeSurface(TopWindow(1)),
    selectedSurface' = SomeSurface(TopWindow(1)),
    focusedSlot' = Map(TopWindow(1) -> DefaultControl),
    closeRequests' = List(),
    nextGen' = 2,
    exited' = false,
    quitPosted' = false,
    destroyBeforeReenable' = false,
    closeDispatchedAfterExit' = false,
    closeDispatchedWhileBlocked' = false,
    closeOpenedWindow' = false,
    lastCloseDeclined' = NoSurface,
    declinedCloses' = 0,
    acceptedCloses' = 0,
  }

  /// Nondeterministic startup covering managed and legacy modes.
  action init: bool = any {
    initManaged,
    initLegacy(false),
    initLegacy(true),
  }

  // --- Internal Teardown Helpers -------------------------------------------

  /// Unmounts top-level window `w` along with any owned `ModalDialog(w)` and
  /// `CalendarPopup`s, following `App::flush` ordering:
  /// 1. `reconcile_calendars`: re-enable owner then destroy calendar.
  /// 2. `SurfaceRegistry::sync_with`: re-enable owner then destroy owned modal,
  ///    followed by destroying top-level window `w`.
  /// 3. Update `activeSurface`, `selectedSurface`, and `exited`/`quitPosted`.
  action unmountTopWindowCore(
    w: int,
    nextQueue: List[CloseRequest],
    nextAccepted: int
  ): bool = {
    val hadCalWin = CalOnWindow(w).in(calendars.keys())
    val hadCalDlg = CalOnDialog(w).in(calendars.keys())
    val hadModal = w.in(modals.keys())
    // Step 1: `reconcile_calendars` re-enables calendar owners before destroying calendars.
    val enabledAfterCal =
      if (hadCalWin) windowEnabled.put(TopWindow(w), true)
      else if (hadCalDlg) windowEnabled.put(ModalDialog(w), true)
      else windowEnabled
    val calViolation =
      (hadCalWin and not(enabledAfterCal.get(TopWindow(w)))) or
      (hadCalDlg and not(enabledAfterCal.get(ModalDialog(w))))
    // Step 2: `sync_with` sorts owned modal before owner and calls `release_owner`
    // before `DestroyWindow(dialog)`.
    val enabledAfterModalRelease =
      if (hadModal) enabledAfterCal.put(TopWindow(w), true)
      else enabledAfterCal
    val modalViolation =
      hadModal and not(enabledAfterModalRelease.get(TopWindow(w)))

    val nextTops = topWindows.exclude(Set(w))
    val nextTopGens = removeIntKey(topGens, w)
    val nextModals = if (hadModal) removeIntKey(modals, w) else modals
    val nextCals = removeCalKeys(calendars, Set(CalOnWindow(w), CalOnDialog(w)))
    val droppedSurfaces = Set(
      TopWindow(w),
      ModalDialog(w),
      CalendarPopup(CalOnWindow(w)),
      CalendarPopup(CalOnDialog(w))
    )
    val nextEnabled = removeSurfaceKeys(enabledAfterModalRelease, droppedSurfaces)
    val nextFocused = removeSurfaceKeys(focusedSlot, droppedSurfaces)
    val willExit = nextTops.size() == 0
    val activeLost = match activeSurface {
      | SomeSurface(s) => s.in(droppedSurfaces)
      | NoSurface => true
    }
    val nextActive =
      if (willExit) NoSurface
      else if (activeLost) fallbackActive(nextTops, nextModals, nextCals)
      else activeSurface
    val nextSelected =
      if (willExit) NoSurface
      else resolveSelected(selectedSurface, NoSurface, nextTops, nextModals)
    all {
      mode' = mode,
      topWindows' = nextTops,
      topGens' = nextTopGens,
      modals' = nextModals,
      calendars' = nextCals,
      windowEnabled' = nextEnabled,
      activeSurface' = nextActive,
      selectedSurface' = nextSelected,
      focusedSlot' = nextFocused,
      closeRequests' = if (willExit) List() else nextQueue,
      nextGen' = nextGen,
      exited' = willExit,
      quitPosted' = if (willExit) true else quitPosted,
      destroyBeforeReenable' = (destroyBeforeReenable or calViolation or modalViolation),
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = nextAccepted,
    }
  }

  /// Unmounts owned `ModalDialog(w)` while `TopWindow(w)` survives, following
  /// `App::flush` ordering:
  /// 1. `reconcile_calendars`: close any calendar on `ModalDialog(w)` first.
  /// 2. `Modal::release_owner()`: re-enable `TopWindow(w)` BEFORE `DestroyWindow`.
  /// 3. `Modal::finish(canRestore)`: restore activation and opener focus if the
  ///    dialog (or its just-closed calendar) held focus.
  action unmountModalCore(
    w: int,
    openerStillEligible: bool,
    nextQueue: List[CloseRequest],
    nextAccepted: int
  ): bool = {
    val guard = modals.get(w)
    val hadCalDlg = CalOnDialog(w).in(calendars.keys())
    // Closing `CalOnDialog(w)` first re-enables `ModalDialog(w)` and restores
    // activation to `ModalDialog(w)` if the calendar was active.
    val enabledAfterCal =
      if (hadCalDlg) windowEnabled.put(ModalDialog(w), true) else windowEnabled
    val calViolation =
      hadCalDlg and not(enabledAfterCal.get(ModalDialog(w)))
    val activeAfterCal =
      if (hadCalDlg and activeSurface == SomeSurface(CalendarPopup(CalOnDialog(w))))
        SomeSurface(ModalDialog(w))
      else
        activeSurface

    val canRestore = activeAfterCal == SomeSurface(ModalDialog(w))
    // `modal.release_owner()` runs BEFORE `DestroyWindow(dialog)`.
    val enabledAfterRelease =
      if (guard.restoreEnabled) enabledAfterCal.put(TopWindow(w), true)
      else enabledAfterCal
    val modalViolation = not(enabledAfterRelease.get(TopWindow(w)))

    val nextModals = removeIntKey(modals, w)
    val nextCals = removeCalKeys(calendars, Set(CalOnDialog(w)))
    val droppedSurfaces = Set(ModalDialog(w), CalendarPopup(CalOnDialog(w)))
    val nextEnabled = removeSurfaceKeys(enabledAfterRelease, droppedSurfaces)
    val restoredSlot =
      if (openerStillEligible) guard.opener else DefaultControl
    val nextFocusedBase = removeSurfaceKeys(focusedSlot, droppedSurfaces)
    val nextFocused =
      if (canRestore) nextFocusedBase.put(TopWindow(w), restoredSlot)
      else nextFocusedBase
    val nextActive =
      if (canRestore) SomeSurface(TopWindow(w))
      else activeAfterCal
    val nextSelected =
      resolveSelected(selectedSurface, SomeSurface(TopWindow(w)), topWindows, nextModals)
    all {
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = nextModals,
      calendars' = nextCals,
      windowEnabled' = nextEnabled,
      activeSurface' = nextActive,
      selectedSurface' = nextSelected,
      focusedSlot' = nextFocused,
      closeRequests' = nextQueue,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = (destroyBeforeReenable or calViolation or modalViolation),
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = nextAccepted,
    }
  }

  /// Closes `CalendarPopup(co)` (`Calendar::close(true)`):
  /// re-enables owner BEFORE destroying the popup and restores activation and
  /// `DateChooserControl` focus when the popup was active.
  action closeCalendarCore(co: CalendarOwner): bool = {
    val owner = calOwnerSurface(co)
    val cal = calendars.get(co)
    val canRestore = activeSurface == SomeSurface(CalendarPopup(co))
    val enabledAfterRelease =
      if (cal.restoreEnabled) windowEnabled.put(owner, true) else windowEnabled
    val calViolation = not(enabledAfterRelease.get(owner))
    val nextCals = removeCalKeys(calendars, Set(co))
    val nextEnabled = removeSurfaceKeys(enabledAfterRelease, Set(CalendarPopup(co)))
    val nextActive =
      if (canRestore) SomeSurface(owner) else activeSurface
    val nextFocused =
      if (canRestore) focusedSlot.put(owner, cal.opener) else focusedSlot
    all {
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = modals,
      calendars' = nextCals,
      windowEnabled' = nextEnabled,
      activeSurface' = nextActive,
      selectedSurface' = selectedSurface,
      focusedSlot' = nextFocused,
      closeRequests' = closeRequests,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = (destroyBeforeReenable or calViolation),
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  // --- 4a. Managed Window & Focus Transitions ------------------------------

  /// Managed `Ui.windows` mounts a new independent top-level window `w`.
  action mountTopWindow(w: int): bool = all {
    mode == Managed,
    not(exited),
    w.in(TOP_IDS),
    not(w.in(topWindows)),
    nextGen < MAX_GEN,
    mode' = mode,
    topWindows' = topWindows.union(Set(w)),
    topGens' = topGens.put(w, nextGen),
    modals' = modals,
    calendars' = calendars,
    windowEnabled' = windowEnabled.put(TopWindow(w), true),
    activeSurface' = SomeSurface(TopWindow(w)),
    selectedSurface' = SomeSurface(TopWindow(w)),
    focusedSlot' = focusedSlot.put(TopWindow(w), DefaultControl),
    closeRequests' = closeRequests,
    nextGen' = nextGen + 1,
    exited' = exited,
    quitPosted' = quitPosted,
    destroyBeforeReenable' = destroyBeforeReenable,
    closeDispatchedAfterExit' = closeDispatchedAfterExit,
    closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
    closeOpenedWindow' = closeOpenedWindow,
    lastCloseDeclined' = lastCloseDeclined,
    declinedCloses' = declinedCloses,
    acceptedCloses' = acceptedCloses,
  }

  /// Roc turn unmounts top-level window `w` in managed mode (e.g., from another
  /// window or an async effect), even if `w` currently owns a modal dialog or
  /// calendar popup.
  action unmountTopWindow(w: int): bool = all {
    mode == Managed,
    not(exited),
    w.in(topWindows),
    unmountTopWindowCore(w, closeRequests, acceptedCloses),
  }

  /// User switches Win32 activation to another live, enabled surface `s`
  /// (Win32 refuses activation of a disabled modal owner).
  action switchActiveSurface(s: SurfaceId): bool = all {
    not(exited),
    s.in(liveSurfaces(topWindows, modals, calendars)),
    windowEnabled.get(s),
    activeSurface' = SomeSurface(s),
    selectedSurface' =
      if (isRegistrySurface(s)) SomeSurface(s) else selectedSurface,
    mode' = mode,
    topWindows' = topWindows,
    topGens' = topGens,
    modals' = modals,
    calendars' = calendars,
    windowEnabled' = windowEnabled,
    focusedSlot' = focusedSlot,
    closeRequests' = closeRequests,
    nextGen' = nextGen,
    exited' = exited,
    quitPosted' = quitPosted,
    destroyBeforeReenable' = destroyBeforeReenable,
    closeDispatchedAfterExit' = closeDispatchedAfterExit,
    closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
    closeOpenedWindow' = closeOpenedWindow,
    lastCloseDeclined' = lastCloseDeclined,
    declinedCloses' = declinedCloses,
    acceptedCloses' = acceptedCloses,
  }

  /// User moves keyboard focus to control `slot` inside the active `TopWindow`
  /// or `ModalDialog`.
  action focusControlSlot(slot: FocusSlot): bool = all {
    not(exited),
    match activeSurface {
      | SomeSurface(s) => isRegistrySurface(s) and s.in(focusedSlot.keys())
      | NoSurface => false
    },
    val target = match activeSurface {
      | SomeSurface(s) => s
      | NoSurface => TopWindow(1)
    }
    all {
      focusedSlot' = focusedSlot.put(target, slot),
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = modals,
      calendars' = calendars,
      windowEnabled' = windowEnabled,
      activeSurface' = activeSurface,
      selectedSurface' = selectedSurface,
      closeRequests' = closeRequests,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = destroyBeforeReenable,
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  // --- 4b. Owned Modal `Ui.dialog` Transitions -----------------------------

  /// Roc mounts an owned `Ui.dialog` on `TopWindow(w)`.
  /// `App::flush` first retires any open `CalOnWindow(w)`, then `Modal::begin`
  /// snapshots `activateOnShow` and `opener` and calls `EnableWindow(w, FALSE)`.
  action openModalDialog(w: int): bool = all {
    not(exited),
    w.in(topWindows),
    not(w.in(modals.keys())),
    nextGen < MAX_GEN,
    val hadCal = CalOnWindow(w).in(calendars.keys())
    // Step 1: `reconcile_calendars` closes `CalOnWindow(w)` and re-enables `w`.
    val enabledAfterCal =
      if (hadCal) windowEnabled.put(TopWindow(w), true) else windowEnabled
    val calViolation =
      hadCal and not(enabledAfterCal.get(TopWindow(w)))
    val activeAfterCal =
      if (hadCal and activeSurface == SomeSurface(CalendarPopup(CalOnWindow(w))))
        SomeSurface(TopWindow(w))
      else
        activeSurface
    val focusedAfterCal =
      if (hadCal and activeSurface == SomeSurface(CalendarPopup(CalOnWindow(w))))
        focusedSlot.put(TopWindow(w), calendars.get(CalOnWindow(w)).opener)
      else
        focusedSlot
    // Step 2: `Modal::begin` snapshots activation/focus and disables `TopWindow(w)`.
    val willActivate = activeAfterCal == SomeSurface(TopWindow(w))
    val guard: ModalGuard = {
      opener: focusedAfterCal.get(TopWindow(w)),
      activateOnShow: willActivate,
      restoreEnabled: enabledAfterCal.get(TopWindow(w)),
      generation: nextGen,
    }
    val nextModals = modals.put(w, guard)
    val nextCals = removeCalKeys(calendars, Set(CalOnWindow(w)))
    val nextEnabled =
      removeSurfaceKeys(enabledAfterCal, Set(CalendarPopup(CalOnWindow(w))))
        .put(TopWindow(w), false)
        .put(ModalDialog(w), true)
    val nextActive =
      if (willActivate) SomeSurface(ModalDialog(w)) else activeAfterCal
    val nextSelected =
      resolveSelected(selectedSurface, NoSurface, topWindows, nextModals)
    all {
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = nextModals,
      calendars' = nextCals,
      windowEnabled' = nextEnabled,
      activeSurface' = nextActive,
      selectedSurface' = nextSelected,
      focusedSlot' = focusedAfterCal.put(ModalDialog(w), DefaultControl),
      closeRequests' = closeRequests,
      nextGen' = nextGen + 1,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = (destroyBeforeReenable or calViolation),
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  /// Roc replaces `ModalDialog(w)` with a new `Ui.dialog` on the same owner `w`
  /// in a single turn (`surfaces.rs:863-993`): releases `w` and destroys the old
  /// dialog before `Modal::begin` disables `w` for the replacement dialog.
  action replaceModalDialog(w: int): bool = all {
    not(exited),
    w.in(topWindows),
    w.in(modals.keys()),
    nextGen < MAX_GEN,
    val oldGuard = modals.get(w)
    val hadCalDlg = CalOnDialog(w).in(calendars.keys())
    val enabledAfterCal =
      if (hadCalDlg) windowEnabled.put(ModalDialog(w), true) else windowEnabled
    val calViolation =
      hadCalDlg and not(enabledAfterCal.get(ModalDialog(w)))
    val activeAfterCal =
      if (hadCalDlg and activeSurface == SomeSurface(CalendarPopup(CalOnDialog(w))))
        SomeSurface(ModalDialog(w))
      else
        activeSurface
    // Old modal releases owner before destruction; Win32 activates owner if old
    // modal was active, so the replacement modal inherits activation cleanly.
    val enabledAfterRelease =
      if (oldGuard.restoreEnabled) enabledAfterCal.put(TopWindow(w), true)
      else enabledAfterCal
    val oldViolation = not(enabledAfterRelease.get(TopWindow(w)))
    val willActivate = activeAfterCal == SomeSurface(ModalDialog(w))
    val newGuard: ModalGuard = {
      opener: focusedSlot.get(TopWindow(w)),
      activateOnShow: willActivate,
      restoreEnabled: enabledAfterRelease.get(TopWindow(w)),
      generation: nextGen,
    }
    val nextModals = modals.put(w, newGuard)
    val nextCals = removeCalKeys(calendars, Set(CalOnDialog(w)))
    val nextEnabled =
      removeSurfaceKeys(enabledAfterRelease, Set(CalendarPopup(CalOnDialog(w))))
        .put(TopWindow(w), false)
        .put(ModalDialog(w), true)
    val nextActive =
      if (willActivate) SomeSurface(ModalDialog(w)) else activeAfterCal
    val nextSelected =
      resolveSelected(selectedSurface, SomeSurface(TopWindow(w)), topWindows, nextModals)
    all {
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = nextModals,
      calendars' = nextCals,
      windowEnabled' = nextEnabled,
      activeSurface' = nextActive,
      selectedSurface' = nextSelected,
      focusedSlot' = focusedSlot.put(ModalDialog(w), DefaultControl),
      closeRequests' = closeRequests,
      nextGen' = nextGen + 1,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = (destroyBeforeReenable or calViolation or oldViolation),
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  /// Roc unmounts `ModalDialog(w)` directly (e.g., via Save/Cancel button click
  /// or an effect completion) while `TopWindow(w)` remains mounted.
  action unmountModalDialog(w: int, openerStillEligible: bool): bool = all {
    not(exited),
    w.in(modals.keys()),
    unmountModalCore(w, openerStillEligible, closeRequests, acceptedCloses),
  }

  // --- 4c. Calendar Popup Transitions (`App.calendars`) --------------------

  /// User opens a date-picker `Calendar` popup owned by `co` (`App::open_calendar`).
  /// Refused if the owning surface is already blocked by a modal dialog or calendar.
  action openCalendarPopup(co: CalendarOwner): bool = all {
    not(exited),
    val owner = calOwnerSurface(co)
    all {
      owner.in(registrySurfaces(topWindows, modals)),
      not(isSurfaceBlocked(owner, modals, calendars)),
      not(co.in(calendars.keys())),
      val willActivate = activeSurface == SomeSurface(owner)
      val cal: CalendarState = {
        opener: DateChooserControl,
        activateOnShow: willActivate,
        restoreEnabled: windowEnabled.get(owner),
      }
      val nextFocused =
        if (willActivate) focusedSlot.put(owner, DateChooserControl)
        else focusedSlot
      all {
        mode' = mode,
        topWindows' = topWindows,
        topGens' = topGens,
        modals' = modals,
        calendars' = calendars.put(co, cal),
        windowEnabled' = windowEnabled.put(owner, false).put(CalendarPopup(co), true),
        activeSurface' =
          if (willActivate) SomeSurface(CalendarPopup(co)) else activeSurface,
        selectedSurface' = selectedSurface,
        focusedSlot' = nextFocused,
        closeRequests' = closeRequests,
        nextGen' = nextGen,
        exited' = exited,
        quitPosted' = quitPosted,
        destroyBeforeReenable' = destroyBeforeReenable,
        closeDispatchedAfterExit' = closeDispatchedAfterExit,
        closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
        closeOpenedWindow' = closeOpenedWindow,
        lastCloseDeclined' = lastCloseDeclined,
        declinedCloses' = declinedCloses,
        acceptedCloses' = acceptedCloses,
      }
    }
  }

  /// User dismisses `CalendarPopup(co)` via Escape, Cancel button, or `WM_CLOSE`.
  action closeCalendarEscape(co: CalendarOwner): bool = all {
    not(exited),
    co.in(calendars.keys()),
    closeCalendarCore(co),
  }

  /// User picks a date in `CalendarPopup(co)` (`CalendarAction::Choose`):
  /// closes the popup cleanly, restores owner focus, and commits the date.
  action chooseCalendarDate(co: CalendarOwner): bool = all {
    not(exited),
    co.in(calendars.keys()),
    closeCalendarCore(co),
  }

  /// Roc disables or unmounts the backing date field while `CalendarPopup(co)`
  /// is open; `App::reconcile_calendars` closes the popup cleanly.
  action retireCalendarField(co: CalendarOwner): bool = all {
    not(exited),
    co.in(calendars.keys()),
    closeCalendarCore(co),
  }

  // --- 4d. `WM_CLOSE` & `close_requests` Queue Transitions -----------------

  /// Native `WM_CLOSE` (or Escape on a `ModalDialog`, or Alt+F4 on fullscreen)
  /// queues `(id, hwnd)` onto `App.close_requests` (`App::request_close`).
  /// Blocked surfaces (owning a modal dialog or calendar popup) ignore close.
  action wmCloseRequest(s: SurfaceId): bool = all {
    not(exited),
    s.in(registrySurfaces(topWindows, modals)),
    not(isSurfaceBlocked(s, modals, calendars)),
    closeRequests.length() < MAX_CLOSE_QUEUE,
    val req: CloseRequest = {
      target: s,
      generation: surfaceGen(s, topGens, modals),
    }
    val nextQueue =
      if (containsCloseRequest(closeRequests, req)) closeRequests
      else closeRequests.append(req)
    all {
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = modals,
      calendars' = calendars,
      windowEnabled' = windowEnabled,
      activeSurface' = activeSurface,
      selectedSurface' = selectedSurface,
      focusedSlot' = focusedSlot,
      closeRequests' = nextQueue,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = destroyBeforeReenable,
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  /// `App::drain_closes` discards a queued close request whose target is no
  /// longer live, has a mismatched HWND generation, or became blocked by a
  /// modal dialog or calendar popup before `CLOSE_EVENTS` ran.
  action drainCloseSkipStaleOrBlocked: bool = all {
    closeRequests.length() > 0,
    val req = closeRequests.head()
    all {
      isStaleOrBlockedClose(req, exited, topWindows, topGens, modals, calendars),
      closeRequests' = closeRequests.tail(),
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = modals,
      calendars' = calendars,
      windowEnabled' = windowEnabled,
      activeSurface' = activeSurface,
      selectedSurface' = selectedSurface,
      focusedSlot' = focusedSlot,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = destroyBeforeReenable,
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses,
    }
  }

  /// `App::drain_closes` delivers `close-request` to Roc and the handler
  /// declines, keeping the target window/dialog live and enabled.
  action drainCloseDecline: bool = all {
    not(exited),
    closeRequests.length() > 0,
    val req = closeRequests.head()
    all {
      not(isStaleOrBlockedClose(req, exited, topWindows, topGens, modals, calendars)),
      hasCloseHandler(mode, req.target),
      closeRequests' = closeRequests.tail(),
      selectedSurface' = SomeSurface(req.target),
      lastCloseDeclined' = SomeSurface(req.target),
      declinedCloses' = declinedCloses + 1,
      closeDispatchedAfterExit' = (closeDispatchedAfterExit or exited),
      closeDispatchedWhileBlocked' =
        (closeDispatchedWhileBlocked or isSurfaceBlocked(req.target, modals, calendars)),
      mode' = mode,
      topWindows' = topWindows,
      topGens' = topGens,
      modals' = modals,
      calendars' = calendars,
      windowEnabled' = windowEnabled,
      activeSurface' = activeSurface,
      focusedSlot' = focusedSlot,
      nextGen' = nextGen,
      exited' = exited,
      quitPosted' = quitPosted,
      destroyBeforeReenable' = destroyBeforeReenable,
      closeOpenedWindow' = closeOpenedWindow,
      acceptedCloses' = acceptedCloses,
    }
  }

  /// `App::drain_closes` delivers `close-request` to Roc and the handler
  /// accepts by removing the window or dialog declaration.
  action drainCloseAccept(openerStillEligible: bool): bool = all {
    not(exited),
    closeRequests.length() > 0,
    val req = closeRequests.head()
    all {
      not(isStaleOrBlockedClose(req, exited, topWindows, topGens, modals, calendars)),
      hasCloseHandler(mode, req.target),
      match req.target {
        | TopWindow(w) => all {
            mode == Managed,
            unmountTopWindowCore(w, closeRequests.tail(), acceptedCloses + 1),
          }
        | ModalDialog(w) =>
            unmountModalCore(w, openerStillEligible, closeRequests.tail(), acceptedCloses + 1)
        | CalendarPopup(_) => all { false, postExitQuiescent }
      }
    }
  }

  /// `App::drain_closes` (`Some(None)`) in legacy single-window mode without a
  /// `close-request` handler: shuts down the surface and posts quit directly.
  action drainCloseLegacyShutdown: bool = all {
    not(exited),
    mode == Legacy(false),
    closeRequests.length() > 0,
    val req = closeRequests.head()
    all {
      req.target == TopWindow(1),
      not(isStaleOrBlockedClose(req, exited, topWindows, topGens, modals, calendars)),
      mode' = mode,
      topWindows' = Set(),
      topGens' = Map(),
      modals' = Map(),
      calendars' = Map(),
      windowEnabled' = Map(),
      activeSurface' = NoSurface,
      selectedSurface' = NoSurface,
      focusedSlot' = Map(),
      closeRequests' = List(),
      nextGen' = nextGen,
      exited' = true,
      quitPosted' = true,
      destroyBeforeReenable' = destroyBeforeReenable,
      closeDispatchedAfterExit' = closeDispatchedAfterExit,
      closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
      closeOpenedWindow' = closeOpenedWindow,
      lastCloseDeclined' = lastCloseDeclined,
      declinedCloses' = declinedCloses,
      acceptedCloses' = acceptedCloses + 1,
    }
  }

  /// Post-exit quiescence: once `exited` is true, residual events do not reopen
  /// windows or dispatch turns.
  action postExitQuiescent: bool = all {
    exited,
    mode' = mode,
    topWindows' = topWindows,
    topGens' = topGens,
    modals' = modals,
    calendars' = calendars,
    windowEnabled' = windowEnabled,
    activeSurface' = activeSurface,
    selectedSurface' = selectedSurface,
    focusedSlot' = focusedSlot,
    closeRequests' = closeRequests,
    nextGen' = nextGen,
    exited' = exited,
    quitPosted' = quitPosted,
    destroyBeforeReenable' = destroyBeforeReenable,
    closeDispatchedAfterExit' = closeDispatchedAfterExit,
    closeDispatchedWhileBlocked' = closeDispatchedWhileBlocked,
    closeOpenedWindow' = closeOpenedWindow,
    lastCloseDeclined' = lastCloseDeclined,
    declinedCloses' = declinedCloses,
    acceptedCloses' = acceptedCloses,
  }

  // --- Subsystem Step Grouping ---------------------------------------------

  /// Managed window mount/unmount and activation/focus transitions.
  action windowStep: bool = any {
    { nondet w = TOP_IDS.oneOf(); mountTopWindow(w) },
    { nondet w = TOP_IDS.oneOf(); unmountTopWindow(w) },
    { nondet s = liveSurfaces(topWindows, modals, calendars).oneOf(); switchActiveSurface(s) },
    { nondet slot = Set(DefaultControl, OpenerControl, DateChooserControl).oneOf(); focusControlSlot(slot) },
  }

  /// Owned modal `Ui.dialog` transitions.
  action modalStep: bool = any {
    { nondet w = TOP_IDS.oneOf(); openModalDialog(w) },
    { nondet w = TOP_IDS.oneOf(); replaceModalDialog(w) },
    { nondet w = TOP_IDS.oneOf(); unmountModalDialog(w, true) },
    { nondet w = TOP_IDS.oneOf(); unmountModalDialog(w, false) },
  }

  /// Owned date-picker `Calendar` popup transitions.
  action calendarStep: bool = {
    val allCalOwners = TOP_IDS.map(w => CalOnWindow(w)).union(TOP_IDS.map(w => CalOnDialog(w)))
    any {
      { nondet co = allCalOwners.oneOf(); openCalendarPopup(co) },
      { nondet co = allCalOwners.oneOf(); closeCalendarEscape(co) },
      { nondet co = allCalOwners.oneOf(); chooseCalendarDate(co) },
      { nondet co = allCalOwners.oneOf(); retireCalendarField(co) },
    }
  }

  /// `WM_CLOSE` queueing, `close_requests` drain, and post-exit quiescence.
  action closeStep: bool = any {
    { nondet s = registrySurfaces(topWindows, modals).oneOf(); wmCloseRequest(s) },
    drainCloseSkipStaleOrBlocked,
    drainCloseDecline,
    drainCloseAccept(true),
    drainCloseAccept(false),
    drainCloseLegacyShutdown,
    postExitQuiescent,
  }

  /// Nondeterministic step relation grouped by subsystem so simulation explores
  /// window lifecycle, modals, calendars, and close requests evenly.
  action step: bool = any {
    windowStep,
    modalStep,
    calendarStep,
    closeStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Domain bounds and structural well-formedness.
  val invTypeOk: bool = and {
    topWindows.subseteq(TOP_IDS),
    topGens.keys() == topWindows,
    topGens.keys().forall(w => topGens.get(w) >= 1 and topGens.get(w) < nextGen),
    modals.keys().subseteq(TOP_IDS),
    modals.keys().forall(w => modals.get(w).generation >= 1 and modals.get(w).generation < nextGen),
    calendars.keys().forall(co => validSurfaceId(CalendarPopup(co))),
    windowEnabled.keys() == liveSurfaces(topWindows, modals, calendars),
    focusedSlot.keys() == registrySurfaces(topWindows, modals),
    closeRequests.length() >= 0,
    closeRequests.length() <= MAX_CLOSE_QUEUE,
    closeRequests.indices().forall(i =>
      isRegistrySurface(closeRequests[i].target) and validSurfaceId(closeRequests[i].target)
    ),
    nextGen >= 2,
    nextGen <= MAX_GEN,
    declinedCloses >= 0,
    acceptedCloses >= 0,
    exited implies quitPosted,
    match mode {
      | Managed => true
      | Legacy(_) => topWindows.subseteq(Set(1))
    },
  }

  /// Owner enable/disable balance: a live top-level window is disabled if and
  /// only if it currently owns an open modal dialog or calendar popup; a live
  /// modal dialog is disabled if and only if it owns an open calendar popup;
  /// every open calendar popup is enabled; and no modal/calendar is ever
  /// destroyed before its live owner is re-enabled.
  val invOwnerDisableBalanced: bool = and {
    not(destroyBeforeReenable),
    topWindows.forall(w =>
      not(windowEnabled.get(TopWindow(w))) == isTopBlocked(w, modals, calendars)
    ),
    modals.keys().forall(w =>
      not(windowEnabled.get(ModalDialog(w))) == isDialogBlocked(w, calendars)
    ),
    calendars.keys().forall(co =>
      windowEnabled.get(CalendarPopup(co))
    ),
  }

  /// Every open modal `Ui.dialog` has a live top-level owner window.
  val invNoOrphanedModal: bool =
    modals.keys().subseteq(topWindows)

  /// Every open `Calendar` popup has a live owning surface (`TopWindow` or
  /// `ModalDialog`), and a top-level window never simultaneously owns both a
  /// `Ui.dialog` and a `Calendar` popup.
  val invNoOrphanedCalendar: bool = and {
    calendars.keys().forall(co =>
      match co {
        | CalOnWindow(w) => w.in(topWindows) and not(w.in(modals.keys()))
        | CalOnDialog(w) => w.in(modals.keys())
      }
    ),
  }

  /// Active and selected window discipline: while any window is live, the
  /// active Win32 surface is live and enabled (never destroyed and never a
  /// modal-blocked disabled owner), and `SurfaceRegistry.selected` is a live
  /// mounted surface that is not blocked by an owned `Ui.dialog`. After exit,
  /// neither references a window.
  val invFocusOnLiveEnabledWindow: bool =
    if (topWindows.size() == 0) {
      activeSurface == NoSurface and selectedSurface == NoSurface
    } else {
      and {
        match activeSurface {
          | SomeSurface(s) =>
              s.in(liveSurfaces(topWindows, modals, calendars)) and windowEnabled.get(s)
          | NoSurface => false
        },
        match selectedSurface {
          | SomeSurface(s) =>
              s.in(registrySurfaces(topWindows, modals)) and not(isDialogOwnerBlocked(s, modals))
          | NoSurface => false
        },
      }
    }

  /// Close-request validity: pending close requests never open new windows,
  /// never dispatch after exit or while blocked, are empty once exited, and
  /// deduplicate identical `(target, generation)` entries.
  val invCloseRequestsValid: bool = and {
    not(closeDispatchedAfterExit),
    not(closeDispatchedWhileBlocked),
    not(closeOpenedWindow),
    exited implies closeRequests.length() == 0,
    closeRequests.indices().forall(i =>
      closeRequests.indices().forall(j =>
        (i != j) implies (closeRequests[i] != closeRequests[j])
      )
    ),
  }

  /// Clean shutdown: no top-level windows mounted if and only if `exited` is
  /// true, in which case `quitPosted` is true and no owned modals or calendars
  /// remain.
  val invLastWindowClosesApp: bool = and {
    (topWindows.size() == 0) == exited,
    exited implies and {
      quitPosted,
      modals.keys().size() == 0,
      calendars.keys().size() == 0,
    },
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invOwnerDisableBalanced,
    invNoOrphanedModal,
    invNoOrphanedCalendar,
    invFocusOnLiveEnabledWindow,
    invCloseRequestsValid,
    invLastWindowClosesApp,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/window_ownership.qnt`)
  // =========================================================================

  /// 1. Modal open disables owner and saves opener focus; Escape (`WM_CLOSE`)
  /// re-enables owner before destroying dialog and restores focus to opener.
  run modalOpenAndEscapeRestoresFocusTest =
    initManaged
      .then(focusControlSlot(OpenerControl))
      .expect(focusedSlot.get(TopWindow(1)) == OpenerControl and allInvariants)
      .then(openModalDialog(1))
      .expect(and {
        not(windowEnabled.get(TopWindow(1))),
        windowEnabled.get(ModalDialog(1)),
        activeSurface == SomeSurface(ModalDialog(1)),
        selectedSurface == SomeSurface(ModalDialog(1)),
        modals.get(1).opener == OpenerControl,
        allInvariants,
      })
      .then(wmCloseRequest(ModalDialog(1)))
      .expect(closeRequests.length() == 1 and allInvariants)
      .then(drainCloseAccept(true))
      .expect(and {
        not(1.in(modals.keys())),
        windowEnabled.get(TopWindow(1)),
        activeSurface == SomeSurface(TopWindow(1)),
        selectedSurface == SomeSurface(TopWindow(1)),
        focusedSlot.get(TopWindow(1)) == OpenerControl,
        not(destroyBeforeReenable),
        allInvariants,
      })

  /// 2. Unmounting an owner window while its modal `Ui.dialog` is open cleans
  /// up the owned dialog first (without leaving orphans) and shifts focus to
  /// the surviving window.
  run ownerUnmountWhileModalOpenTest =
    initManaged
      .then(mountTopWindow(2))
      .then(switchActiveSurface(TopWindow(1)))
      .then(openModalDialog(1))
      .expect(and {
        1.in(modals.keys()),
        not(windowEnabled.get(TopWindow(1))),
        activeSurface == SomeSurface(ModalDialog(1)),
        allInvariants,
      })
      .then(unmountTopWindow(1))
      .expect(and {
        not(1.in(topWindows)),
        not(1.in(modals.keys())),
        topWindows == Set(2),
        activeSurface == SomeSurface(TopWindow(2)),
        selectedSurface == SomeSurface(TopWindow(2)),
        not(destroyBeforeReenable),
        allInvariants,
      })

  /// 3. Opening a `Calendar` popup disables its owner; unmounting the owner
  /// while the calendar is open retires the calendar cleanly before destroying
  /// the owner, leaving no orphaned calendar.
  run calendarOpenAndOwnerUnmountTest =
    initManaged
      .then(mountTopWindow(2))
      .then(switchActiveSurface(TopWindow(1)))
      .then(openCalendarPopup(CalOnWindow(1)))
      .expect(and {
        CalOnWindow(1).in(calendars.keys()),
        not(windowEnabled.get(TopWindow(1))),
        activeSurface == SomeSurface(CalendarPopup(CalOnWindow(1))),
        allInvariants,
      })
      .then(unmountTopWindow(1))
      .expect(and {
        not(1.in(topWindows)),
        calendars.keys().size() == 0,
        activeSurface == SomeSurface(TopWindow(2)),
        selectedSurface == SomeSurface(TopWindow(2)),
        not(destroyBeforeReenable),
        allInvariants,
      })

  /// 4. Multi-window `close-request`: declining keeps window 1 live and
  /// enabled; accepting unmounts window 2 cleanly while keeping window 1 open.
  run multiWindowCloseDeclineVsAcceptTest =
    initManaged
      .then(mountTopWindow(2))
      .then(wmCloseRequest(TopWindow(1)))
      .then(drainCloseDecline)
      .expect(and {
        1.in(topWindows),
        windowEnabled.get(TopWindow(1)),
        declinedCloses == 1,
        lastCloseDeclined == SomeSurface(TopWindow(1)),
        allInvariants,
      })
      .then(wmCloseRequest(TopWindow(2)))
      .then(drainCloseAccept(true))
      .expect(and {
        topWindows == Set(1),
        not(exited),
        acceptedCloses == 1,
        activeSurface == SomeSurface(TopWindow(1)),
        allInvariants,
      })

  /// 5. Closing the last managed window triggers `exited` and `quitPosted`,
  /// clears pending close requests, and keeps post-exit state quiescent.
  run closingLastWindowTriggersExitTest =
    initManaged
      .then(wmCloseRequest(TopWindow(1)))
      .then(drainCloseAccept(true))
      .expect(and {
        topWindows.size() == 0,
        exited,
        quitPosted,
        activeSurface == NoSurface,
        selectedSurface == NoSurface,
        closeRequests.length() == 0,
        allInvariants,
      })
      .then(postExitQuiescent)
      .expect(exited and quitPosted and allInvariants)

  /// 6. Switching between multiple windows with independent modals: closing
  /// window 1's modal while window 2's modal is active re-enables window 1
  /// without stealing focus from window 2's modal; then closing window 2's
  /// modal restores focus to window 2.
  run multiWindowSwitchingWithModalsTest =
    initManaged
      .then(focusControlSlot(OpenerControl))
      .then(openModalDialog(1))
      .then(mountTopWindow(2))
      .then(focusControlSlot(OpenerControl))
      .then(openModalDialog(2))
      .expect(and {
        not(windowEnabled.get(TopWindow(1))),
        not(windowEnabled.get(TopWindow(2))),
        activeSurface == SomeSurface(ModalDialog(2)),
        selectedSurface == SomeSurface(ModalDialog(2)),
        allInvariants,
      })
      // Background close of window 1's modal re-enables W1 without stealing focus from M2.
      .then(unmountModalDialog(1, true))
      .expect(and {
        windowEnabled.get(TopWindow(1)),
        not(windowEnabled.get(TopWindow(2))),
        activeSurface == SomeSurface(ModalDialog(2)),
        selectedSurface == SomeSurface(ModalDialog(2)),
        allInvariants,
      })
      // Closing W2's active modal restores focus to W2's saved opener.
      .then(wmCloseRequest(ModalDialog(2)))
      .then(drainCloseAccept(true))
      .expect(and {
        windowEnabled.get(TopWindow(1)),
        windowEnabled.get(TopWindow(2)),
        activeSurface == SomeSurface(TopWindow(2)),
        selectedSurface == SomeSurface(TopWindow(2)),
        focusedSlot.get(TopWindow(2)) == OpenerControl,
        allInvariants,
      })

  /// 7. Close-request vs calendar open race: a queued `WM_CLOSE` on window 1 is
  /// skipped by `drain_closes` once a calendar popup opens and blocks window 1;
  /// dismissing the calendar via Escape restores focus to window 1.
  run calendarBlocksQueuedCloseRequestTest =
    initManaged
      .then(wmCloseRequest(TopWindow(1)))
      .then(openCalendarPopup(CalOnWindow(1)))
      .expect(and {
        not(windowEnabled.get(TopWindow(1))),
        closeRequests.length() == 1,
        activeSurface == SomeSurface(CalendarPopup(CalOnWindow(1))),
        allInvariants,
      })
      .then(drainCloseSkipStaleOrBlocked)
      .expect(and {
        1.in(topWindows),
        closeRequests.length() == 0,
        CalOnWindow(1).in(calendars.keys()),
        allInvariants,
      })
      .then(closeCalendarEscape(CalOnWindow(1)))
      .expect(and {
        windowEnabled.get(TopWindow(1)),
        activeSurface == SomeSurface(TopWindow(1)),
        focusedSlot.get(TopWindow(1)) == DateChooserControl,
        allInvariants,
      })

  /// 8. Legacy single-window mode with nested calendar inside a modal dialog:
  /// unmounting the modal retires the calendar first, restores the legacy
  /// window, and `WM_CLOSE` without a handler shuts down directly.
  run legacyModalCalendarAndDirectShutdownTest =
    initLegacy(false)
      .then(openModalDialog(1))
      .then(openCalendarPopup(CalOnDialog(1)))
      .expect(and {
        not(windowEnabled.get(TopWindow(1))),
        not(windowEnabled.get(ModalDialog(1))),
        windowEnabled.get(CalendarPopup(CalOnDialog(1))),
        activeSurface == SomeSurface(CalendarPopup(CalOnDialog(1))),
        allInvariants,
      })
      .then(unmountModalDialog(1, false))
      .expect(and {
        calendars.keys().size() == 0,
        modals.keys().size() == 0,
        windowEnabled.get(TopWindow(1)),
        activeSurface == SomeSurface(TopWindow(1)),
        focusedSlot.get(TopWindow(1)) == DefaultControl,
        allInvariants,
      })
      .then(wmCloseRequest(TopWindow(1)))
      .then(drainCloseLegacyShutdown)
      .expect(and {
        exited,
        quitPosted,
        topWindows.size() == 0,
        allInvariants,
      })
}
