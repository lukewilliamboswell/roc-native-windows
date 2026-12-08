// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the virtualized collection views
 * composed from `prim-*` primitives: a list view is the depth-1 case of a tree
 * view, so one model covers both. It projects a forest of keyed items onto
 * the flattened visible order (pre-order over expanded branches), renders a
 * contiguous viewport slice of it, drives Single-mode keyboard navigation
 * (selection follows focus), branch expand and collapse, programmatic
 * reorder, remove and insert, and syncs the UIA projection that `host-a11y`
 * builds from the scene (`A11yTree`: `ExpandCollapse` state from
 * `a11y-expanded`, `SelectionItem.IsSelected`, `IsEnabled`).
 *
 * Grounded in:
 * - `docs/design/fluent/list-view.md` (Single mode, selection follows focus,
 *   one tab stop, virtualisation keeps the focused item realised),
 * - `docs/design/fluent/tree-view.md` (Right expands then enters the first
 *   child; Left collapses then walks to the parent; collapsing an ancestor of
 *   the focused item moves focus to the collapsed item; removing the
 *   selected node clears the selection; disabled tree ignores input; UIA
 *   `ExpandCollapseState` Expanded / Collapsed / LeafNode),
 * - the pure-Roc Fluent collection controls in `platform/FluentControls.roc`,
 *   which keep this state in Roc and render the viewport slice as `prim-box`
 *   rows inside a `prim-scroll`, and `host-a11y` (`A11yTree`), which exposes
 *   the rendered rows to UIA through `accesskit_windows`.
 *
 * Scope & Fidelity Notes:
 * - Parent links are fixed (`PARENT`); structural edits toggle `live` and swap
 *   sibling `order`, so the forest stays well formed and depth stays <= 3.
 * - Removing an item removes its live descendants. Inserting revives an item
 *   under a live parent (or at the root), collapsed.
 * - Item `enabled` flags are fixed (item 4 is disabled); keyboard focus and
 *   selection skip disabled items.
 * - UIA sync is a separate step (`syncUia`), as the shell publishes one
 *   `TreeUpdate` per committed frame; parity is required once synced, and any
 *   edit that changes what UIA reports clears `uiaSynced`.
 */
module scene_collections {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Stable item keys.
  pure val KEYS: Set[int] = Set(1, 2, 3, 4, 5)

  /// Fixed parent links (`0` = root). Shape:
  /// `1 { 2 { 3 }, 4 }`, `5`.
  pure val PARENT: int -> int = Map(1 -> 0, 2 -> 1, 3 -> 2, 4 -> 1, 5 -> 0)

  /// Fixed 1-based depth (UIA `Level`).
  pure val DEPTH: int -> int = Map(1 -> 1, 2 -> 2, 3 -> 3, 4 -> 2, 5 -> 1)

  /// Viewport heights in rows the window can resize between.
  pure val VIEWPORT_LENS: Set[int] = Set(1, 2, 3)

  /// Optional item key.
  type KeyRef =
    | NoKey
    | SomeKey(int)

  /// UIA `ExpandCollapseState`.
  type ExpandState =
    | Expanded
    | Collapsed
    | LeafNode

  /// One keyed item.
  type ItemState = {
    live: bool,
    expanded: bool,
    enabled: bool,
    order: int, // position among siblings
  }

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// Keyed items (live flag, expansion, enabled flag, sibling order).
  var items: int -> ItemState

  /// Whether the whole collection accepts input.
  var collectionEnabled: bool

  /// First rendered row (index into the flattened visible order).
  var viewportStart: int

  /// Rendered row count.
  var viewportLen: int

  /// Selected item (Single mode).
  var selectedKey: KeyRef

  /// Keyboard-focused item.
  var focusedKey: KeyRef

  /// Whether the UIA projection reflects the current model.
  var uiaSynced: bool

  /// UIA `ExpandCollapseState` per exposed item.
  var uiaExpandedMap: int -> ExpandState

  /// UIA `SelectionItem.IsSelected` per exposed item.
  var uiaSelectedMap: int -> bool

  /// UIA `IsEnabled` of the collection.
  var uiaEnabled: bool

  // --- Ghost / Specification Observers -------------------------------------

  /// True iff a collapse ever left focus or selection on a descendant of the
  /// collapsed item instead of moving it to the collapsed item.
  var collapseLeftFocusHidden: bool

  /// Witness counters for deterministic tests.
  var navCount: int
  var uiaSyncCount: int

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def parentOf(k: int): int = PARENT.get(k)

  pure def grandparentOf(k: int): int =
    if (PARENT.get(k) == 0) 0 else PARENT.get(PARENT.get(k))

  /// Whether `a` is a proper ancestor of `k`.
  pure def isAncestor(a: int, k: int): bool =
    a != 0 and (parentOf(k) == a or grandparentOf(k) == a)

  /// An ancestor slot is open if it is the root or a live expanded item.
  pure def slotOpen(its: int -> ItemState, a: int): bool =
    if (a == 0) true else (its.get(a).live and its.get(a).expanded)

  /// Live and not hidden under a collapsed or removed ancestor.
  pure def isVisible(its: int -> ItemState, k: int): bool =
    its.get(k).live and slotOpen(its, parentOf(k)) and slotOpen(its, grandparentOf(k))

  pure def visibleSet(its: int -> ItemState): Set[int] =
    KEYS.filter(k => isVisible(its, k))

  pure def isFocusable(its: int -> ItemState, k: int): bool =
    isVisible(its, k) and its.get(k).enabled

  pure def hasLiveChildren(its: int -> ItemState, k: int): bool =
    KEYS.exists(c => parentOf(c) == k and its.get(c).live)

  pure def expandStateOf(its: int -> ItemState, k: int): ExpandState =
    if (not(hasLiveChildren(its, k))) LeafNode
    else if (its.get(k).expanded) Expanded
    else Collapsed

  /// Pre-order sort key: sibling orders from the root down, padded with `-1`
  /// so an ancestor sorts before its descendants.
  pure def pathOf(its: int -> ItemState, k: int): (int, int, int) =
    if (DEPTH.get(k) == 1)
      (its.get(k).order, -1, -1)
    else if (DEPTH.get(k) == 2)
      (its.get(parentOf(k)).order, its.get(k).order, -1)
    else
      (its.get(grandparentOf(k)).order, its.get(parentOf(k)).order, its.get(k).order)

  pure def lexLess(a: (int, int, int), b: (int, int, int)): bool =
    a._1 < b._1 or (a._1 == b._1 and (a._2 < b._2 or (a._2 == b._2 and a._3 < b._3)))

  /// Index of a visible item in the flattened visible order.
  pure def rankOf(its: int -> ItemState, k: int): int =
    visibleSet(its).filter(j => lexLess(pathOf(its, j), pathOf(its, k))).size()

  pure def visibleCount(its: int -> ItemState): int =
    visibleSet(its).size()

  /// First focusable item strictly after flattened index `r`.
  pure def nextFocusableAfter(its: int -> ItemState, r: int): KeyRef =
    KEYS.fold(NoKey, (acc, k) =>
      if (isFocusable(its, k) and rankOf(its, k) > r) {
        match acc {
          | NoKey => SomeKey(k)
          | SomeKey(b) => if (rankOf(its, k) < rankOf(its, b)) SomeKey(k) else acc
        }
      } else acc
    )

  /// Last focusable item strictly before flattened index `r`.
  pure def prevFocusableBefore(its: int -> ItemState, r: int): KeyRef =
    KEYS.fold(NoKey, (acc, k) =>
      if (isFocusable(its, k) and rankOf(its, k) < r) {
        match acc {
          | NoKey => SomeKey(k)
          | SomeKey(b) => if (rankOf(its, k) > rankOf(its, b)) SomeKey(k) else acc
        }
      } else acc
    )

  pure def maxStart(n: int, len: int): int =
    if (n > len) n - len else 0

  pure def clampStart(start: int, n: int, len: int): int =
    if (start < 0) 0
    else if (start > maxStart(n, len)) maxStart(n, len)
    else start

  /// Smallest scroll that brings flattened index `r` into the viewport.
  pure def scrollIntoView(start: int, len: int, r: int, n: int): int =
    val wanted =
      if (r < start) r
      else if (r >= start + len) r - len + 1
      else start
    clampStart(wanted, n, len)

  /// Rows rendered for the viewport: a contiguous slice of the visible order.
  pure def renderedRows(its: int -> ItemState, start: int, len: int): Set[int] =
    visibleSet(its).filter(k => rankOf(its, k) >= start and rankOf(its, k) < start + len)

  /// Collapsing `k` moves a reference on one of its descendants to `k`.
  pure def collapseRefocus(ref: KeyRef, k: int): KeyRef =
    match ref {
      | NoKey => NoKey
      | SomeKey(x) => if (isAncestor(k, x)) SomeKey(k) else ref
    }

  /// The key of `ref`, or `fallback` when it is absent.
  pure def keyOr(ref: KeyRef, fallback: int): int =
    match ref {
      | NoKey => fallback
      | SomeKey(x) => x
    }

  pure def refInSet(ref: KeyRef, s: Set[int]): bool =
    match ref {
      | NoKey => false
      | SomeKey(x) => s.contains(x)
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Assign every state variable at once.
  action commit(
    its: int -> ItemState,
    collectionOn: bool,
    start: int,
    len: int,
    sel: KeyRef,
    foc: KeyRef,
    synced: bool,
    uExp: int -> ExpandState,
    uSel: int -> bool,
    uEn: bool,
    collapseBad: bool,
    navs: int,
    syncs: int
  ): bool = all {
    items' = its,
    collectionEnabled' = collectionOn,
    viewportStart' = start,
    viewportLen' = len,
    selectedKey' = sel,
    focusedKey' = foc,
    uiaSynced' = synced,
    uiaExpandedMap' = uExp,
    uiaSelectedMap' = uSel,
    uiaEnabled' = uEn,
    collapseLeftFocusHidden' = collapseBad,
    navCount' = navs,
    uiaSyncCount' = syncs,
  }

  /// Commit a model change that UIA has not seen yet.
  action commitDirty(
    its: int -> ItemState,
    collectionOn: bool,
    start: int,
    len: int,
    sel: KeyRef,
    foc: KeyRef,
    collapseBad: bool,
    navs: int
  ): bool =
    commit(
      its, collectionOn, start, len, sel, foc,
      false, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
      collapseBad, navs, uiaSyncCount
    )

  pure val INIT_ITEMS: int -> ItemState = Map(
    1 -> { live: true, expanded: false, enabled: true, order: 0 },
    2 -> { live: true, expanded: false, enabled: true, order: 0 },
    3 -> { live: true, expanded: false, enabled: true, order: 0 },
    4 -> { live: true, expanded: false, enabled: false, order: 1 },
    5 -> { live: true, expanded: false, enabled: true, order: 1 }
  )

  action init: bool = all {
    items' = INIT_ITEMS,
    collectionEnabled' = true,
    viewportStart' = 0,
    viewportLen' = 2,
    selectedKey' = NoKey,
    focusedKey' = NoKey,
    uiaSynced' = true,
    uiaExpandedMap' = visibleSet(INIT_ITEMS).mapBy(k => expandStateOf(INIT_ITEMS, k)),
    uiaSelectedMap' = visibleSet(INIT_ITEMS).mapBy(k => false),
    uiaEnabled' = true,
    collapseLeftFocusHidden' = false,
    navCount' = 0,
    uiaSyncCount' = 0,
  }

  // --- 4a. Selection & Keyboard Navigation ---------------------------------

  /// Click a rendered, enabled row: focus and select it.
  action selectItem(k: int): bool = all {
    collectionEnabled,
    KEYS.contains(k),
    isFocusable(items, k),
    renderedRows(items, viewportStart, viewportLen).contains(k),
    commitDirty(
      items, collectionEnabled, viewportStart, viewportLen,
      SomeKey(k), SomeKey(k), collapseLeftFocusHidden, navCount
    ),
  }

  /// Move focus (and selection) to `target`, scrolling it into view.
  action focusAndSelect(target: KeyRef): bool = all {
    target != NoKey,
    val t = keyOr(target, 0)
    commitDirty(
      items,
      collectionEnabled,
      scrollIntoView(viewportStart, viewportLen, rankOf(items, t), visibleCount(items)),
      viewportLen,
      target,
      target,
      collapseLeftFocusHidden,
      navCount + 1
    ),
  }

  /// Down: next enabled visible item (the first one when nothing is focused).
  action arrowDown: bool = all {
    collectionEnabled,
    focusAndSelect(
      match focusedKey {
        | NoKey => nextFocusableAfter(items, -1)
        | SomeKey(f) => nextFocusableAfter(items, rankOf(items, f))
      }
    ),
  }

  /// Up: previous enabled visible item (the last one when nothing is focused).
  action arrowUp: bool = all {
    collectionEnabled,
    focusAndSelect(
      match focusedKey {
        | NoKey => prevFocusableBefore(items, visibleCount(items))
        | SomeKey(f) => prevFocusableBefore(items, rankOf(items, f))
      }
    ),
  }

  /// Collapse branch `k`: focus and selection on a hidden descendant move to
  /// `k`, and the viewport is clamped to the shorter visible order.
  action collapse(k: int, navs: int): bool = all {
    hasLiveChildren(items, k),
    items.get(k).expanded,
    val nextItems = items.put(k, { ...items.get(k), expanded: false })
    val nextFocus = collapseRefocus(focusedKey, k)
    val nextSel = collapseRefocus(selectedKey, k)
    val hidden = not(refInSet(nextFocus, visibleSet(nextItems)) or nextFocus == NoKey)
      or not(refInSet(nextSel, visibleSet(nextItems)) or nextSel == NoKey)
    commitDirty(
      nextItems,
      collectionEnabled,
      clampStart(viewportStart, visibleCount(nextItems), viewportLen),
      viewportLen,
      nextSel,
      nextFocus,
      collapseLeftFocusHidden or hidden,
      navs
    ),
  }

  /// Expand branch `k`; focus stays.
  action expand(k: int, navs: int): bool = all {
    hasLiveChildren(items, k),
    not(items.get(k).expanded),
    commitDirty(
      items.put(k, { ...items.get(k), expanded: true }),
      collectionEnabled, viewportStart, viewportLen,
      selectedKey, focusedKey, collapseLeftFocusHidden, navs
    ),
  }

  /// Right: a collapsed branch expands; an expanded branch moves focus to its
  /// first enabled child. A leaf is unhandled.
  action arrowRight: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    val f = keyOr(focusedKey, 0)
    if (not(items.get(f).expanded)) expand(f, navCount + 1)
    else {
      val child = nextFocusableAfter(items, rankOf(items, f))
      all {
        hasLiveChildren(items, f),
        child != NoKey,
        parentOf(keyOr(child, 0)) == f,
        focusAndSelect(child),
      }
    },
  }

  /// Left: an expanded branch collapses (focus stays); a collapsed branch or
  /// leaf moves focus to its parent. A root is unhandled.
  action arrowLeft: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    val f = keyOr(focusedKey, 0)
    if (hasLiveChildren(items, f) and items.get(f).expanded) collapse(f, navCount + 1)
    else all {
      parentOf(f) != 0,
      isFocusable(items, parentOf(f)),
      focusAndSelect(SomeKey(parentOf(f))),
    },
  }

  /// Pointer press on the chevron of visible branch `k`: toggle expansion on
  /// press, without changing selection unless a descendant hides.
  action toggleExpand(k: int): bool = all {
    collectionEnabled,
    KEYS.contains(k),
    isVisible(items, k),
    if (items.get(k).expanded) collapse(k, navCount) else expand(k, navCount),
  }

  // --- 4b. Structural Edits (from the app's state) ----------------------------

  /// Swap the order of two live siblings (Alt+Shift+Arrow or the app). Keys
  /// keep their identity, so focus and selection stay on the same items.
  action reorder(a: int, b: int): bool = all {
    KEYS.contains(a),
    KEYS.contains(b),
    a != b,
    parentOf(a) == parentOf(b),
    items.get(a).live,
    items.get(b).live,
    val nextItems = items
      .put(a, { ...items.get(a), order: items.get(b).order })
      .put(b, { ...items.get(b), order: items.get(a).order })
    commitDirty(
      nextItems, collectionEnabled, viewportStart, viewportLen,
      selectedKey, focusedKey, collapseLeftFocusHidden, navCount
    ),
  }

  /// Remove `k` and its live descendants. A removed selection clears; a
  /// removed focus moves to the enabled item now at its flattened position
  /// (else the one before it, else nothing). The viewport is clamped.
  action removeItem(k: int): bool = all {
    KEYS.contains(k),
    items.get(k).live,
    val removed = KEYS.filter(j => j == k or isAncestor(k, j))
    val nextItems = KEYS.mapBy(j =>
      if (removed.contains(j)) { ...items.get(j), live: false, expanded: false }
      else items.get(j)
    )
    val oldRank = rankOf(items, k)
    val fallback = {
      val after = nextFocusableAfter(nextItems, oldRank - 1)
      if (after != NoKey) after else prevFocusableBefore(nextItems, oldRank)
    }
    commitDirty(
      nextItems,
      collectionEnabled,
      clampStart(viewportStart, visibleCount(nextItems), viewportLen),
      viewportLen,
      if (refInSet(selectedKey, removed)) NoKey else selectedKey,
      if (refInSet(focusedKey, removed)) fallback else focusedKey,
      collapseLeftFocusHidden,
      navCount
    ),
  }

  /// Insert (revive) `k` under a live parent or at the root, collapsed.
  action insertItem(k: int): bool = all {
    KEYS.contains(k),
    not(items.get(k).live),
    parentOf(k) == 0 or items.get(parentOf(k)).live,
    val nextItems = items.put(k, { ...items.get(k), live: true, expanded: false })
    commitDirty(
      nextItems,
      collectionEnabled,
      clampStart(viewportStart, visibleCount(nextItems), viewportLen),
      viewportLen,
      selectedKey,
      focusedKey,
      collapseLeftFocusHidden,
      navCount
    ),
  }

  // --- 4c. Viewport ------------------------------------------------------------

  /// Wheel or scrollbar scroll by one row. UIA still exposes every item, so
  /// the projection stays synced.
  action scrollBy(delta: int): bool = all {
    delta == 1 or delta == -1,
    val nextStart = clampStart(viewportStart + delta, visibleCount(items), viewportLen)
    all {
      nextStart != viewportStart,
      commit(
        items, collectionEnabled, nextStart, viewportLen,
        selectedKey, focusedKey,
        uiaSynced, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
        collapseLeftFocusHidden, navCount, uiaSyncCount
      ),
    }
  }

  /// The window resizes the viewport to `len` rows.
  action resizeViewport(len: int): bool = all {
    VIEWPORT_LENS.contains(len),
    len != viewportLen,
    commit(
      items, collectionEnabled,
      clampStart(viewportStart, visibleCount(items), len), len,
      selectedKey, focusedKey,
      uiaSynced, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
      collapseLeftFocusHidden, navCount, uiaSyncCount
    ),
  }

  // --- 4d. Enabled State & UIA Sync ------------------------------------------

  /// The app enables or disables the whole collection. Selection is kept.
  action setCollectionEnabled(on: bool): bool = all {
    on != collectionEnabled,
    commitDirty(
      items, on, viewportStart, viewportLen,
      selectedKey, focusedKey, collapseLeftFocusHidden, navCount
    ),
  }

  /// The shell publishes the committed frame's accessibility tree.
  action syncUia: bool = all {
    not(uiaSynced),
    val vis = visibleSet(items)
    commit(
      items, collectionEnabled, viewportStart, viewportLen,
      selectedKey, focusedKey,
      true,
      vis.mapBy(k => expandStateOf(items, k)),
      vis.mapBy(k => selectedKey == SomeKey(k)),
      collectionEnabled,
      collapseLeftFocusHidden, navCount, uiaSyncCount + 1
    ),
  }

  /// Top-level nondeterministic step grouped by subsystem for balanced sampling.
  action step: bool = any {
    // Selection & keyboard navigation
    any {
      nondet k = KEYS.oneOf()
      selectItem(k),
      arrowDown,
      arrowUp,
      arrowRight,
      arrowLeft,
      nondet k = KEYS.oneOf()
      toggleExpand(k),
    },
    // Structural edits
    any {
      nondet a = KEYS.oneOf()
      nondet b = KEYS.oneOf()
      reorder(a, b),
      nondet k = KEYS.oneOf()
      removeItem(k),
      nondet k = KEYS.oneOf()
      insertItem(k),
    },
    // Viewport
    any {
      nondet d = Set(-1, 1).oneOf()
      scrollBy(d),
      nondet len = VIEWPORT_LENS.oneOf()
      resizeViewport(len),
    },
    // Enabled state & UIA sync
    any {
      nondet on = Set(true, false).oneOf()
      setCollectionEnabled(on),
      syncUia,
    },
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Structural sanity: the forest is well formed (a live item has a live
  /// parent) and sibling orders are distinct.
  val invForestWellFormed: bool = and {
    KEYS.forall(k => items.get(k).live implies (parentOf(k) == 0 or items.get(parentOf(k)).live)),
    KEYS.forall(a => KEYS.forall(b =>
      (a != b and parentOf(a) == parentOf(b)) implies items.get(a).order != items.get(b).order
    )),
  }

  /// No dangling selection or focus: when present they name a live item that
  /// is visible (not hidden under a collapsed ancestor); focus is enabled.
  val invNoDanglingSelection: bool = and {
    match selectedKey {
      | NoKey => true
      | SomeKey(k) => KEYS.contains(k) and isFocusable(items, k)
    },
    match focusedKey {
      | NoKey => true
      | SomeKey(k) => KEYS.contains(k) and isFocusable(items, k)
    },
  }

  /// Viewport bounds: the start is in range and never scrolled past the end,
  /// the visible order is a bijection onto `0..N-1`, and the rendered rows
  /// are the contiguous slice `[start, start + len)` of it.
  val invViewportBounds: bool = {
    val n = visibleCount(items)
    and {
      viewportStart >= 0,
      VIEWPORT_LENS.contains(viewportLen),
      viewportStart <= maxStart(n, viewportLen),
      visibleSet(items).forall(k => rankOf(items, k) < n),
      visibleSet(items).map(k => rankOf(items, k)).size() == n,
      renderedRows(items, viewportStart, viewportLen).size()
        == (if (n - viewportStart < viewportLen) n - viewportStart else viewportLen),
    }
  }

  /// Collapse hides focus safely: no collapse ever left focus or selection on
  /// a hidden descendant, and every ancestor of the focused item is expanded.
  val invCollapseHidesFocusSafely: bool = and {
    not(collapseLeftFocusHidden),
    match focusedKey {
      | NoKey => true
      | SomeKey(f) => slotOpen(items, parentOf(f)) and slotOpen(items, grandparentOf(f))
    },
  }

  /// UIA parity: once synced, UIA exposes exactly the visible items, each with
  /// the model's `ExpandCollapseState` and `IsSelected`, and the collection's
  /// enabled state.
  val invUiaParity: bool =
    uiaSynced implies and {
      uiaExpandedMap.keys() == visibleSet(items),
      uiaSelectedMap.keys() == visibleSet(items),
      visibleSet(items).forall(k => and {
        uiaExpandedMap.get(k) == expandStateOf(items, k),
        uiaSelectedMap.get(k) == (selectedKey == SomeKey(k)),
      }),
      uiaEnabled == collectionEnabled,
    }

  /// Combined invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = and {
    invForestWellFormed,
    invNoDanglingSelection,
    invViewportBounds,
    invCollapseHidesFocusSafely,
    invUiaParity,
  }

  // =========================================================================
  // 6. Deterministic Witness Tests (`quint test`)
  // =========================================================================

  /// Down/Right navigation selects with focus, skips the disabled item, and
  /// scrolls the focused row into the viewport.
  run arrowNavigationFollowsFocusTest =
    init
      .then(arrowDown)
      .expect(focusedKey == SomeKey(1) and selectedKey == SomeKey(1) and allInvariants)
      .then(arrowRight)
      .expect(items.get(1).expanded and focusedKey == SomeKey(1) and allInvariants)
      .then(arrowDown)
      .expect(focusedKey == SomeKey(2) and viewportStart == 0 and allInvariants)
      .then(arrowDown)
      .expect(
        focusedKey == SomeKey(5)
          and selectedKey == SomeKey(5)
          and viewportStart == 2
          and renderedRows(items, viewportStart, viewportLen) == Set(4, 5)
          and allInvariants
      )
      .then(arrowUp)
      .expect(focusedKey == SomeKey(2) and viewportStart == 1 and allInvariants)

  /// Collapsing an ancestor of the focused, selected grandchild moves both to
  /// the collapsed item and clamps the viewport.
  run collapseAncestorMovesFocusTest =
    init
      .then(toggleExpand(1))
      .then(toggleExpand(2))
      .then(selectItem(2))
      .then(arrowDown)
      .expect(focusedKey == SomeKey(3) and selectedKey == SomeKey(3) and allInvariants)
      .then(scrollBy(1))
      .then(scrollBy(1))
      .expect(viewportStart == 3 and allInvariants)
      .then(toggleExpand(1))
      .expect(
        focusedKey == SomeKey(1)
          and selectedKey == SomeKey(1)
          and viewportStart == 0
          and not(collapseLeftFocusHidden)
          and allInvariants
      )

  /// Left from a leaf walks to its parent; Left on an expanded branch
  /// collapses it; Right expands then enters the first child.
  run leftRightExpandCollapseTest =
    init
      .then(arrowDown)
      .then(arrowRight)
      .then(arrowRight)
      .expect(focusedKey == SomeKey(2) and allInvariants)
      .then(arrowRight)
      .then(arrowRight)
      .expect(focusedKey == SomeKey(3) and items.get(2).expanded and allInvariants)
      .then(arrowLeft)
      .expect(focusedKey == SomeKey(2) and allInvariants)
      .then(arrowLeft)
      .expect(focusedKey == SomeKey(2) and not(items.get(2).expanded) and allInvariants)
      .then(arrowLeft)
      .expect(focusedKey == SomeKey(1) and allInvariants)
      .then(arrowLeft)
      .expect(not(items.get(1).expanded) and visibleSet(items) == Set(1, 5) and allInvariants)

  /// Removing the selected branch clears the selection, drops its subtree, and
  /// moves focus past the disabled item to the next enabled one.
  run removeSelectedClearsSelectionTest =
    init
      .then(toggleExpand(1))
      .then(toggleExpand(2))
      .then(selectItem(2))
      .then(removeItem(2))
      .expect(
        selectedKey == NoKey
          and focusedKey == SomeKey(5)
          and not(items.get(3).live)
          and visibleSet(items) == Set(1, 4, 5)
          and allInvariants
      )
      .then(insertItem(3))
      .fail()

  /// UIA parity after each sync: selection and expansion changes clear the
  /// synced flag, and the next sync exposes exactly the visible items.
  run uiaSyncParityTest =
    init
      .expect(uiaSynced and invUiaParity)
      .then(arrowDown)
      .expect(not(uiaSynced) and allInvariants)
      .then(syncUia)
      .expect(uiaSynced and uiaSelectedMap.get(1) and uiaExpandedMap.get(1) == Collapsed and allInvariants)
      .then(toggleExpand(1))
      .then(syncUia)
      .expect(
        uiaExpandedMap.keys() == Set(1, 2, 4, 5)
          and uiaExpandedMap.get(1) == Expanded
          and uiaExpandedMap.get(4) == LeafNode
          and uiaSyncCount == 2
          and allInvariants
      )
      .then(scrollBy(1))
      .expect(uiaSynced and allInvariants)

  /// A disabled collection ignores keyboard input; structural edits still
  /// apply, and reordering keeps focus on the same key.
  run disabledCollectionAndReorderTest =
    init
      .then(arrowDown)
      .then(setCollectionEnabled(false))
      .expect(focusedKey == SomeKey(1) and allInvariants)
      .then(reorder(1, 5))
      .expect(focusedKey == SomeKey(1) and rankOf(items, 1) == 1 and rankOf(items, 5) == 0 and allInvariants)
      .then(syncUia)
      .expect(not(uiaEnabled) and allInvariants)
      .then(arrowDown)
      .fail()
}
