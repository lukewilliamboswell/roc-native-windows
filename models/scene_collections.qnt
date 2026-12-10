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
 * - the pure-Roc Fluent collection controls in `platform/FluentCollections.roc`
 *   (with the editable DataGrid companion in `platform/FluentDataGrid.roc`),
 *   which keep this state in Roc and render the viewport slice as `prim-box`
 *   rows inside a `prim-scroll`, and `host-a11y` (`A11yTree`), which exposes
 *   the rendered rows to UIA through `accesskit_windows`.
 *
 * Scope & Fidelity Notes:
 * - Parent links are fixed (`PARENT`); structural edits toggle `live` and swap
 *   sibling `order`, so the forest stays well formed and depth stays <= 2.
 * - Removing an item removes its live children. Inserting revives an item
 *   under a live parent (or at the root), collapsed.
 * - Item `enabled` flags are fixed (item 3 is disabled); keyboard focus and
 *   selection skip disabled items.
 * - UIA sync is a separate step (`syncUia`), as the shell publishes one
 *   `TreeUpdate` per committed frame; parity is required once synced, and any
 *   edit that changes what UIA reports clears `uiaSynced`.
 * - Model checking: flattened positions are explicit integer sums over the
 *   four fixed keys with a one-integer pre-order sort key (no set
 *   comprehensions, folds or cardinalities); ranks are computed once per
 *   step and helpers only ever receive bound names, so Apalache's inliner
 *   does not duplicate large expressions; the UIA maps are total over
 *   `KEYS` with an `uiaExposedMap` flag.
 */
module scene_collections {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Stable item keys.
  pure val KEYS: Set[int] = Set(1, 2, 3, 4)

  /// Fixed parent links (`0` = root). Shape: `1 { 2, 3 }`, `4`.
  pure val PARENT: int -> int = Map(1 -> 0, 2 -> 1, 3 -> 1, 4 -> 0)

  /// The sibling groups as key pairs: the roots, and the children of 1.
  pure val SIBLING_GROUPS: int -> (int, int) = Map(0 -> (1, 4), 1 -> (2, 3))

  /// Viewport heights in rows the window can resize between.
  pure val VIEWPORT_LENS: Set[int] = Set(1, 2)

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

  /// Whether UIA exposes each item (total over `KEYS`).
  var uiaExposedMap: int -> bool

  /// UIA `ExpandCollapseState` per item (meaningful where exposed).
  var uiaExpandedMap: int -> ExpandState

  /// UIA `SelectionItem.IsSelected` per item (meaningful where exposed).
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

  // --- Virtual Scroll Hysteresis & Sticky Parity State (0.4.0) -------------

  /// Quarter-DIP row height (`ROW_H = 128` == 32.0 DIP).
  pure val ROW_H: int = 128
  /// Overscan in rows (`OVERSCAN = 2`, hysteresis `TRIGGER_MARGIN = 1`).
  pure val OVERSCAN: int = 2
  pure val TRIGGER_MARGIN: int = 1
  /// Sampled virtual table sizes (including 1,000,000 rows in exact integer quarter-DIPs).
  pure val VIRTUAL_TOTALS: Set[int] = Set(0, 1, 4, 1000000)

  var vTotalRows: int
  var vScrollY: int
  var vViewH: int
  var vWindowStart: int
  var vWindowCount: int
  var vWindowSettled: bool
  var vSubRowScrollTriggeredRocTurn: bool
  var vRocTurns: int
  var vUiaRowCount: int

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def parentOf(k: int): int = PARENT.get(k)

  /// Whether `a` is a proper ancestor of `k` (depth <= 2: the parent).
  pure def isAncestor(a: int, k: int): bool =
    a != 0 and parentOf(k) == a

  /// `1` if `b`, else `0`.
  pure def ind(b: bool): int = if (b) 1 else 0

  /// The key of `ref`, or `fallback` when it is absent.
  pure def keyOr(ref: KeyRef, fallback: int): int =
    match ref {
      | NoKey => fallback
      | SomeKey(x) => x
    }

  /// Live and not hidden under a collapsed or removed parent.
  pure def isVisible(its: int -> ItemState, k: int): bool =
    its.get(k).live
      and (if (parentOf(k) == 0) true
           else (its.get(parentOf(k)).live and its.get(parentOf(k)).expanded))

  pure def isFocusable(its: int -> ItemState, k: int): bool =
    isVisible(its, k) and its.get(k).enabled

  pure def hasLiveChildren(its: int -> ItemState, k: int): bool =
    KEYS.exists(c => parentOf(c) == k and its.get(c).live)

  pure def expandStateOf(its: int -> ItemState, k: int): ExpandState =
    if (not(hasLiveChildren(its, k))) LeafNode
    else if (its.get(k).expanded) Expanded
    else Collapsed

  /// Pre-order sort key as one integer: a root at sibling order `o` sorts
  /// at `3 * o`, its children right after it at `3 * o + 1 + order`. Sibling
  /// orders are a permutation of `{0, 1}`, so keys are distinct.
  pure def sortKey(its: int -> ItemState, k: int): int =
    if (parentOf(k) == 0) 3 * its.get(k).order
    else 3 * its.get(parentOf(k)).order + 1 + its.get(k).order

  /// Visibility, focusability and flattened rank of every item, computed
  /// once from four visibility flags and four sort keys.
  type Ranks = {
    v1: bool, v2: bool, v3: bool, v4: bool,
    f1: bool, f2: bool, f3: bool, f4: bool,
    r1: int, r2: int, r3: int, r4: int,
    n: int,
  }

  pure def ranksOf(its: int -> ItemState): Ranks =
    val v1 = isVisible(its, 1)
    val v2 = isVisible(its, 2)
    val v3 = isVisible(its, 3)
    val v4 = isVisible(its, 4)
    val s1 = sortKey(its, 1)
    val s2 = sortKey(its, 2)
    val s3 = sortKey(its, 3)
    val s4 = sortKey(its, 4)
    {
      v1: v1, v2: v2, v3: v3, v4: v4,
      f1: v1 and its.get(1).enabled,
      f2: v2 and its.get(2).enabled,
      f3: v3 and its.get(3).enabled,
      f4: v4 and its.get(4).enabled,
      r1: ind(v2 and s2 < s1) + ind(v3 and s3 < s1) + ind(v4 and s4 < s1),
      r2: ind(v1 and s1 < s2) + ind(v3 and s3 < s2) + ind(v4 and s4 < s2),
      r3: ind(v1 and s1 < s3) + ind(v2 and s2 < s3) + ind(v4 and s4 < s3),
      r4: ind(v1 and s1 < s4) + ind(v2 and s2 < s4) + ind(v3 and s3 < s4),
      n: ind(v1) + ind(v2) + ind(v3) + ind(v4),
    }

  /// Rank of `k` read from precomputed ranks.
  pure def rankIn(rk: Ranks, k: int): int =
    if (k == 1) rk.r1 else if (k == 2) rk.r2 else if (k == 3) rk.r3 else rk.r4

  /// Visibility of `k` read from precomputed ranks.
  pure def visibleIn(rk: Ranks, k: int): bool =
    if (k == 1) rk.v1 else if (k == 2) rk.v2 else if (k == 3) rk.v3 else rk.v4

  /// Index of a visible item in the flattened visible order.
  pure def rankOf(its: int -> ItemState, k: int): int =
    rankIn(ranksOf(its), k)

  pure def visibleCount(its: int -> ItemState): int =
    ranksOf(its).n

  /// The focusable item at flattened index `p`, if any.
  pure def focusableKeyAt(rk: Ranks, p: int): KeyRef =
    if (rk.f1 and rk.r1 == p) SomeKey(1)
    else if (rk.f2 and rk.r2 == p) SomeKey(2)
    else if (rk.f3 and rk.r3 == p) SomeKey(3)
    else if (rk.f4 and rk.r4 == p) SomeKey(4)
    else NoKey

  /// First focusable item strictly after flattened index `r` (`r >= -1`).
  pure def nextFocusableAfter(rk: Ranks, r: int): KeyRef =
    val k1 = focusableKeyAt(rk, r + 1)
    val k2 = focusableKeyAt(rk, r + 2)
    val k3 = focusableKeyAt(rk, r + 3)
    val k4 = focusableKeyAt(rk, r + 4)
    if (k1 != NoKey) k1 else if (k2 != NoKey) k2 else if (k3 != NoKey) k3 else k4

  /// Last focusable item strictly before flattened index `r` (`r <= 4`).
  pure def prevFocusableBefore(rk: Ranks, r: int): KeyRef =
    val k1 = focusableKeyAt(rk, r - 1)
    val k2 = focusableKeyAt(rk, r - 2)
    val k3 = focusableKeyAt(rk, r - 3)
    val k4 = focusableKeyAt(rk, r - 4)
    if (k1 != NoKey) k1 else if (k2 != NoKey) k2 else if (k3 != NoKey) k3 else k4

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

  /// Whether item `k` is a rendered row: a visible item in `[start, start + len)`.
  pure def renderedIn(rk: Ranks, start: int, len: int, k: int): bool =
    val r = rankIn(rk, k)
    visibleIn(rk, k) and r >= start and r < start + len

  pure def isRendered(its: int -> ItemState, start: int, len: int, k: int): bool =
    renderedIn(ranksOf(its), start, len, k)

  pure def renderedCount(rk: Ranks, start: int, len: int): int =
    ind(renderedIn(rk, start, len, 1)) + ind(renderedIn(rk, start, len, 2))
      + ind(renderedIn(rk, start, len, 3)) + ind(renderedIn(rk, start, len, 4))

  /// Collapsing `k` moves a reference on one of its descendants to `k`.
  pure def collapseRefocus(ref: KeyRef, k: int): KeyRef =
    match ref {
      | NoKey => NoKey
      | SomeKey(x) => if (isAncestor(k, x)) SomeKey(k) else ref
    }

  /// Whether `ref` names `k` or one of its descendants.
  pure def refInSubtree(ref: KeyRef, k: int): bool =
    match ref {
      | NoKey => false
      | SomeKey(x) => x == k or isAncestor(k, x)
    }

  /// A present reference must name a visible item.
  pure def refVisibleOrNone(its: int -> ItemState, ref: KeyRef): bool =
    match ref {
      | NoKey => true
      | SomeKey(x) => isVisible(its, x)
    }

  /// `its` with item `j` removed if `j` is `k` or a child of `k`.
  pure def removeIfIn(its: int -> ItemState, k: int, j: int): int -> ItemState =
    if (j == k or parentOf(j) == k)
      its.put(j, { ...its.get(j), live: false, expanded: false })
    else
      its

  // =========================================================================
  // 4. Actions
  // =========================================================================

  pure def minInt(a: int, b: int): int = if (a < b) a else b
  pure def maxInt(a: int, b: int): int = if (a > b) a else b

  pure def vMaxScroll(totalRows: int, viewH: int): int =
    maxInt(0, totalRows * ROW_H - viewH)

  pure def vFirstInView(scrollY: int, totalRows: int): int =
    if (totalRows <= 0) 0 else minInt(scrollY / ROW_H, totalRows - 1)

  pure def vEndInView(scrollY: int, viewH: int, totalRows: int): int =
    if (totalRows <= 0 or viewH <= 0) 0
    else minInt((scrollY + viewH + ROW_H - 1) / ROW_H, totalRows)

  pure def vDesiredStart(scrollY: int, totalRows: int): int =
    maxInt(0, vFirstInView(scrollY, totalRows) - OVERSCAN)

  pure def vDesiredEnd(scrollY: int, viewH: int, totalRows: int): int =
    minInt(vEndInView(scrollY, viewH, totalRows) + OVERSCAN, totalRows)

  /// Sticky stacking rank: 3 (corner) > 2 (top/bottom) > 1 (left/right) > 0 (normal).
  pure def stickyRank(isVert: bool, isHoriz: bool): int =
    if (isVert and isHoriz) 3
    else if (isVert) 2
    else if (isHoriz) 1
    else 0

  /// Assign every state variable at once.
  action commit(
    its: int -> ItemState,
    collectionOn: bool,
    start: int,
    len: int,
    sel: KeyRef,
    foc: KeyRef,
    synced: bool,
    uExposed: int -> bool,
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
    uiaExposedMap' = uExposed,
    uiaExpandedMap' = uExp,
    uiaSelectedMap' = uSel,
    uiaEnabled' = uEn,
    collapseLeftFocusHidden' = collapseBad,
    navCount' = navs,
    uiaSyncCount' = syncs,
    vTotalRows' = vTotalRows,
    vScrollY' = vScrollY,
    vViewH' = vViewH,
    vWindowStart' = vWindowStart,
    vWindowCount' = vWindowCount,
    vWindowSettled' = vWindowSettled,
    vSubRowScrollTriggeredRocTurn' = vSubRowScrollTriggeredRocTurn,
    vRocTurns' = vRocTurns,
    vUiaRowCount' = if (synced) vTotalRows else vUiaRowCount,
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
      false, uiaExposedMap, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
      collapseBad, navs, uiaSyncCount
    )

  pure val INIT_ITEMS: int -> ItemState = Map(
    1 -> { live: true, expanded: false, enabled: true, order: 0 },
    2 -> { live: true, expanded: false, enabled: true, order: 0 },
    3 -> { live: true, expanded: false, enabled: false, order: 1 },
    4 -> { live: true, expanded: false, enabled: true, order: 1 }
  )

  action init: bool = all {
    items' = INIT_ITEMS,
    collectionEnabled' = true,
    viewportStart' = 0,
    viewportLen' = 2,
    selectedKey' = NoKey,
    focusedKey' = NoKey,
    uiaSynced' = true,
    uiaExposedMap' = KEYS.mapBy(k => isVisible(INIT_ITEMS, k)),
    uiaExpandedMap' = KEYS.mapBy(k => expandStateOf(INIT_ITEMS, k)),
    uiaSelectedMap' = KEYS.mapBy(k => false),
    uiaEnabled' = true,
    collapseLeftFocusHidden' = false,
    navCount' = 0,
    uiaSyncCount' = 0,
    vTotalRows' = 1000000,
    vScrollY' = 0,
    vViewH' = 256,
    vWindowStart' = 0,
    vWindowCount' = 4,
    vWindowSettled' = true,
    vSubRowScrollTriggeredRocTurn' = false,
    vRocTurns' = 0,
    vUiaRowCount' = 1000000,
  }

  // --- 4a. Selection & Keyboard Navigation ---------------------------------

  /// Click a rendered, enabled row: focus and select it.
  action selectItem(k: int): bool = all {
    collectionEnabled,
    KEYS.contains(k),
    isFocusable(items, k),
    isRendered(items, viewportStart, viewportLen, k),
    commitDirty(
      items, collectionEnabled, viewportStart, viewportLen,
      SomeKey(k), SomeKey(k), collapseLeftFocusHidden, navCount
    ),
  }

  /// Move focus (and selection) to `target`, scrolling it into view.
  action focusAndSelect(target: KeyRef): bool = all {
    target != NoKey,
    val t = keyOr(target, 1)
    val rk = ranksOf(items)
    val r = rankIn(rk, t)
    val n = rk.n
    commitDirty(
      items,
      collectionEnabled,
      scrollIntoView(viewportStart, viewportLen, r, n),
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
    val rk = ranksOf(items)
    val from = if (focusedKey == NoKey) -1 else rankIn(rk, keyOr(focusedKey, 1))
    val target = nextFocusableAfter(rk, from)
    focusAndSelect(target),
  }

  /// Up: previous enabled visible item (the last one when nothing is focused).
  action arrowUp: bool = all {
    collectionEnabled,
    val rk = ranksOf(items)
    val from = if (focusedKey == NoKey) rk.n else rankIn(rk, keyOr(focusedKey, 1))
    val target = prevFocusableBefore(rk, from)
    focusAndSelect(target),
  }

  /// Collapse branch `k`: focus and selection on a hidden descendant move to
  /// `k`, and the viewport is clamped to the shorter visible order.
  action collapse(k: int, navs: int): bool = all {
    hasLiveChildren(items, k),
    items.get(k).expanded,
    val nextItems = items.put(k, { ...items.get(k), expanded: false })
    val nextFocus = collapseRefocus(focusedKey, k)
    val nextSel = collapseRefocus(selectedKey, k)
    val hidden = not(refVisibleOrNone(nextItems, nextFocus))
      or not(refVisibleOrNone(nextItems, nextSel))
    val n = visibleCount(nextItems)
    commitDirty(
      nextItems,
      collectionEnabled,
      clampStart(viewportStart, n, viewportLen),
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

  /// Right on a collapsed branch: expand it, focus stays.
  action arrowRightExpand: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    expand(keyOr(focusedKey, 1), navCount + 1),
  }

  /// Right on an expanded branch: focus its first enabled child.
  action arrowRightToChild: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    val f = keyOr(focusedKey, 1)
    val rk = ranksOf(items)
    val from = rankIn(rk, f)
    val child = nextFocusableAfter(rk, from)
    val c = keyOr(child, 1)
    all {
      hasLiveChildren(items, f),
      items.get(f).expanded,
      child != NoKey,
      parentOf(c) == f,
      focusAndSelect(child),
    }
  }

  /// Right: expand a collapsed branch, or enter an expanded one. A leaf is
  /// unhandled.
  action arrowRight: bool = any {
    arrowRightExpand,
    arrowRightToChild,
  }

  /// Left on an expanded branch: collapse it, focus stays.
  action arrowLeftCollapse: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    collapse(keyOr(focusedKey, 1), navCount + 1),
  }

  /// Left on a collapsed branch or a leaf: focus its parent.
  action arrowLeftToParent: bool = all {
    collectionEnabled,
    focusedKey != NoKey,
    val f = keyOr(focusedKey, 1)
    val p = parentOf(f)
    val target = SomeKey(p)
    all {
      not(hasLiveChildren(items, f) and items.get(f).expanded),
      p != 0,
      isFocusable(items, p),
      focusAndSelect(target),
    }
  }

  /// Left: collapse an expanded branch, or walk to the parent. A root is
  /// unhandled.
  action arrowLeft: bool = any {
    arrowLeftCollapse,
    arrowLeftToParent,
  }

  /// Pointer press on the chevron of expanded visible branch `k`: collapse it
  /// on press, without changing selection unless a descendant hides.
  action chevronCollapse(k: int): bool = all {
    collectionEnabled,
    KEYS.contains(k),
    isVisible(items, k),
    collapse(k, navCount),
  }

  /// Pointer press on the chevron of collapsed visible branch `k`: expand it.
  action chevronExpand(k: int): bool = all {
    collectionEnabled,
    KEYS.contains(k),
    isVisible(items, k),
    expand(k, navCount),
  }

  /// Pointer press on the chevron of visible branch `k`: toggle expansion.
  action toggleExpand(k: int): bool = any {
    chevronCollapse(k),
    chevronExpand(k),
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
    val oa = items.get(a).order
    val ob = items.get(b).order
    val nextItems = items
      .put(a, { ...items.get(a), order: ob })
      .put(b, { ...items.get(b), order: oa })
    commitDirty(
      nextItems, collectionEnabled, viewportStart, viewportLen,
      selectedKey, focusedKey, collapseLeftFocusHidden, navCount
    ),
  }

  /// Swap the two siblings of group `g` (`SIBLING_GROUPS`). Every sibling
  /// group has exactly two members, so this is every distinct `reorder`.
  action reorderSiblings(g: int): bool = all {
    SIBLING_GROUPS.keys().contains(g),
    reorder(SIBLING_GROUPS.get(g)._1, SIBLING_GROUPS.get(g)._2),
  }

  /// Remove `k` and its live children. A removed selection clears; a removed
  /// focus moves to the enabled item now at its flattened position (else the
  /// one before it, else nothing). The viewport is clamped.
  action removeItem(k: int): bool = all {
    KEYS.contains(k),
    items.get(k).live,
    val i1 = removeIfIn(items, k, 1)
    val i2 = removeIfIn(i1, k, 2)
    val i3 = removeIfIn(i2, k, 3)
    val nextItems = removeIfIn(i3, k, 4)
    val oldRank = rankOf(items, k)
    val nextRanks = ranksOf(nextItems)
    val n = nextRanks.n
    val after = nextFocusableAfter(nextRanks, oldRank - 1)
    val before = prevFocusableBefore(nextRanks, oldRank)
    val fallback = if (after != NoKey) after else before
    commitDirty(
      nextItems,
      collectionEnabled,
      clampStart(viewportStart, n, viewportLen),
      viewportLen,
      if (refInSubtree(selectedKey, k)) NoKey else selectedKey,
      if (refInSubtree(focusedKey, k)) fallback else focusedKey,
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
        uiaSynced, uiaExposedMap, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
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
      uiaSynced, uiaExposedMap, uiaExpandedMap, uiaSelectedMap, uiaEnabled,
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
    commit(
      items, collectionEnabled, viewportStart, viewportLen,
      selectedKey, focusedKey,
      true,
      KEYS.mapBy(k => isVisible(items, k)),
      KEYS.mapBy(k => expandStateOf(items, k)),
      KEYS.mapBy(k => selectedKey == SomeKey(k)),
      collectionEnabled,
      collapseLeftFocusHidden, navCount, uiaSyncCount + 1
    ),
  }

  /// Keep collection variables unchanged while stepping virtual scroll state.
  action keepCollection: bool = all {
    items' = items,
    collectionEnabled' = collectionEnabled,
    viewportStart' = viewportStart,
    viewportLen' = viewportLen,
    selectedKey' = selectedKey,
    focusedKey' = focusedKey,
    uiaSynced' = uiaSynced,
    uiaExposedMap' = uiaExposedMap,
    uiaExpandedMap' = uiaExpandedMap,
    uiaSelectedMap' = uiaSelectedMap,
    uiaEnabled' = uiaEnabled,
    collapseLeftFocusHidden' = collapseLeftFocusHidden,
    navCount' = navCount,
    uiaSyncCount' = uiaSyncCount,
  }

  /// Sub-row virtual scroll inside the hysteresis cushion: 0 Roc turns!
  action virtualSubRowScroll(deltaQdip: int): bool = all {
    deltaQdip >= -64,
    deltaQdip <= 64,
    deltaQdip != 0,
    vWindowSettled,
    val maxS = vMaxScroll(vTotalRows, vViewH)
    val nextY = maxInt(0, minInt(maxS, vScrollY + deltaQdip))
    val first = vFirstInView(nextY, vTotalRows)
    val end = vEndInView(nextY, vViewH, vTotalRows)
    val wEnd = vWindowStart + vWindowCount
    val triggersUp = vWindowStart > 0 and first < vWindowStart + TRIGGER_MARGIN
    val triggersDown = wEnd < vTotalRows and end + TRIGGER_MARGIN > wEnd
    all {
      not(triggersUp),
      not(triggersDown),
      vWindowStart <= first,
      end <= wEnd,
      keepCollection,
      vTotalRows' = vTotalRows,
      vScrollY' = nextY,
      vViewH' = vViewH,
      vWindowStart' = vWindowStart,
      vWindowCount' = vWindowCount,
      vWindowSettled' = true,
      vSubRowScrollTriggeredRocTurn' = vSubRowScrollTriggeredRocTurn,
      vRocTurns' = vRocTurns,
      vUiaRowCount' = vUiaRowCount,
    }
  }

  /// Jump virtual scroll to an arbitrary row index (including row 999,990 of 1,000,000)
  /// and settle the mounted window in one Roc turn.
  action virtualScrollToRow(rowIdx: int): bool = all {
    rowIdx >= 0,
    val maxS = vMaxScroll(vTotalRows, vViewH)
    val nextY = maxInt(0, minInt(maxS, rowIdx * ROW_H))
    val dStart = vDesiredStart(nextY, vTotalRows)
    val dEnd = vDesiredEnd(nextY, vViewH, vTotalRows)
    all {
      keepCollection,
      vTotalRows' = vTotalRows,
      vScrollY' = nextY,
      vViewH' = vViewH,
      vWindowStart' = dStart,
      vWindowCount' = dEnd - dStart,
      vWindowSettled' = true,
      vSubRowScrollTriggeredRocTurn' = vSubRowScrollTriggeredRocTurn,
      vRocTurns' = vRocTurns + 1,
      vUiaRowCount' = vUiaRowCount,
    }
  }

  /// Change total virtual row count (e.g. filter / table clear / 1M dataset) and clamp scroll + window.
  action virtualSetTotalRows(n: int): bool = all {
    VIRTUAL_TOTALS.contains(n),
    val maxS = vMaxScroll(n, vViewH)
    val nextY = maxInt(0, minInt(maxS, vScrollY))
    val dStart = vDesiredStart(nextY, n)
    val dEnd = vDesiredEnd(nextY, vViewH, n)
    all {
      items' = items,
      collectionEnabled' = collectionEnabled,
      viewportStart' = viewportStart,
      viewportLen' = viewportLen,
      selectedKey' = selectedKey,
      focusedKey' = focusedKey,
      uiaSynced' = false,
      uiaExposedMap' = uiaExposedMap,
      uiaExpandedMap' = uiaExpandedMap,
      uiaSelectedMap' = uiaSelectedMap,
      uiaEnabled' = uiaEnabled,
      collapseLeftFocusHidden' = collapseLeftFocusHidden,
      navCount' = navCount,
      uiaSyncCount' = uiaSyncCount,
      vTotalRows' = n,
      vScrollY' = nextY,
      vViewH' = vViewH,
      vWindowStart' = dStart,
      vWindowCount' = dEnd - dStart,
      vWindowSettled' = true,
      vSubRowScrollTriggeredRocTurn' = vSubRowScrollTriggeredRocTurn,
      vRocTurns' = vRocTurns + 1,
      vUiaRowCount' = vUiaRowCount,
    }
  }

  /// Top-level nondeterministic step grouped by subsystem for balanced sampling.
  action step: bool = any {
    // Selection & keyboard navigation
    any {
      nondet k = KEYS.oneOf()
      selectItem(k),
      arrowDown,
      arrowUp,
      arrowRightExpand,
      arrowRightToChild,
      arrowLeftCollapse,
      arrowLeftToParent,
      nondet k = KEYS.oneOf()
      chevronExpand(k),
      nondet k = KEYS.oneOf()
      chevronCollapse(k),
    },
    // Structural edits
    any {
      nondet g = SIBLING_GROUPS.keys().oneOf()
      reorderSiblings(g),
      nondet k = KEYS.oneOf()
      removeItem(k),
      nondet k = KEYS.oneOf()
      insertItem(k),
    },
    // Viewport & Virtual Viewport (0.4.0)
    any {
      nondet d = Set(-1, 1).oneOf()
      scrollBy(d),
      nondet len = VIEWPORT_LENS.oneOf()
      resizeViewport(len),
      nondet dq = Set(-32, 32).oneOf()
      virtualSubRowScroll(dq),
      nondet r = Set(0, 2, 500000, 999999).oneOf()
      virtualScrollToRow(r),
      nondet n = VIRTUAL_TOTALS.oneOf()
      virtualSetTotalRows(n),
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
  /// the visible order is a bijection onto `0..N-1` (distinct ranks below
  /// `N` for `N` visible items), and the rendered rows are the contiguous
  /// slice `[start, start + len)` of it.
  val invViewportBounds: bool = {
    val rk = ranksOf(items)
    val n = rk.n
    and {
      viewportStart >= 0,
      VIEWPORT_LENS.contains(viewportLen),
      viewportStart <= maxStart(n, viewportLen),
      KEYS.forall(k => visibleIn(rk, k) implies rankIn(rk, k) < n),
      KEYS.forall(j => KEYS.forall(k =>
        (j != k and visibleIn(rk, j) and visibleIn(rk, k))
          implies rankIn(rk, j) != rankIn(rk, k)
      )),
      renderedCount(rk, viewportStart, viewportLen)
        == (if (n - viewportStart < viewportLen) n - viewportStart else viewportLen),
    }
  }

  /// Collapse hides focus safely: no collapse ever left focus or selection on
  /// a hidden descendant, and the parent of the focused item is expanded.
  val invCollapseHidesFocusSafely: bool = and {
    not(collapseLeftFocusHidden),
    match focusedKey {
      | NoKey => true
      | SomeKey(f) =>
          if (parentOf(f) == 0) true
          else (items.get(parentOf(f)).live and items.get(parentOf(f)).expanded)
    },
  }

  /// UIA parity: once synced, UIA exposes exactly the visible items, each with
  /// the model's `ExpandCollapseState` and `IsSelected`, and the collection's
  /// enabled state.
  val invUiaParity: bool =
    uiaSynced implies and {
      KEYS.forall(k => uiaExposedMap.get(k) == isVisible(items, k)),
      KEYS.forall(k => isVisible(items, k) implies and {
        uiaExpandedMap.get(k) == expandStateOf(items, k),
        uiaSelectedMap.get(k) == (selectedKey == SomeKey(k)),
      }),
      uiaEnabled == collectionEnabled,
    }

  /// Virtual scroll bounds & hysteresis invariant (exact quarter-DIP math up to 1M rows).
  val invVirtualScrollBounds: bool = {
    val maxScroll = vMaxScroll(vTotalRows, vViewH)
    val firstInView = vFirstInView(vScrollY, vTotalRows)
    val endInView = vEndInView(vScrollY, vViewH, vTotalRows)
    and {
      vScrollY >= 0,
      vScrollY <= maxScroll,
      vWindowStart >= 0,
      vWindowCount >= 0,
      vWindowStart + vWindowCount <= vTotalRows,
      vWindowSettled implies (
        vTotalRows == 0 or vViewH == 0 or (
          vWindowStart <= firstInView and endInView <= vWindowStart + vWindowCount
        )
      ),
      not(vSubRowScrollTriggeredRocTurn),
    }
  }

  /// Sticky rank ordering parity: corner (3) > header/footer (2) > pinned col (1) > normal (0).
  val invStickyHitTestParity: bool = and {
    stickyRank(true, true) > stickyRank(true, false),
    stickyRank(true, false) > stickyRank(false, true),
    stickyRank(false, true) > stickyRank(false, false),
    stickyRank(false, false) == 0,
  }

  /// UIA virtual parity: once synced, UIA reports total virtual rows (not just windowCount)
  /// alongside collection visibility/selection/collapse safety.
  val invUiaVirtualParity: bool =
    uiaSynced implies and {
      vUiaRowCount == vTotalRows,
      invNoDanglingSelection,
      invCollapseHidesFocusSafely,
    }

  /// Combined invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = and {
    invForestWellFormed,
    invNoDanglingSelection,
    invViewportBounds,
    invCollapseHidesFocusSafely,
    invUiaParity,
    invVirtualScrollBounds,
    invStickyHitTestParity,
    invUiaVirtualParity,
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
      .then(arrowRightExpand)
      .expect(items.get(1).expanded and focusedKey == SomeKey(1) and allInvariants)
      .then(arrowDown)
      .expect(focusedKey == SomeKey(2) and viewportStart == 0 and allInvariants)
      .then(arrowDown)
      .expect(
        focusedKey == SomeKey(4)
          and selectedKey == SomeKey(4)
          and viewportStart == 2
          and isRendered(items, viewportStart, viewportLen, 3)
          and isRendered(items, viewportStart, viewportLen, 4)
          and allInvariants
      )
      .then(arrowUp)
      .expect(focusedKey == SomeKey(2) and viewportStart == 1 and allInvariants)

  /// Collapsing the parent of the focused, selected child moves both to the
  /// collapsed item and clamps the viewport.
  run collapseAncestorMovesFocusTest =
    init
      .then(chevronExpand(1))
      .then(selectItem(2))
      .expect(focusedKey == SomeKey(2) and selectedKey == SomeKey(2) and allInvariants)
      .then(scrollBy(1))
      .then(scrollBy(1))
      .expect(viewportStart == 2 and allInvariants)
      .then(chevronCollapse(1))
      .expect(
        focusedKey == SomeKey(1)
          and selectedKey == SomeKey(1)
          and viewportStart == 0
          and not(collapseLeftFocusHidden)
          and allInvariants
      )

  /// Right expands then enters the first child; Right on a leaf is unhandled;
  /// Left from a leaf walks to its parent; Left on an expanded branch
  /// collapses it.
  run leftRightExpandCollapseTest =
    init
      .then(arrowDown)
      .then(arrowRightExpand)
      .then(arrowRightToChild)
      .expect(focusedKey == SomeKey(2) and allInvariants)
      .then(arrowLeftToParent)
      .expect(focusedKey == SomeKey(1) and items.get(1).expanded and allInvariants)
      .then(arrowLeftCollapse)
      .expect(
        focusedKey == SomeKey(1)
          and not(items.get(1).expanded)
          and visibleCount(items) == 2
          and allInvariants
      )
      .then(arrowLeftToParent)
      .fail()

  /// Removing the selected item clears the selection and moves focus past the
  /// disabled item; removing a branch drops its children.
  run removeSelectedClearsSelectionTest =
    init
      .then(chevronExpand(1))
      .then(selectItem(2))
      .then(removeItem(2))
      .expect(
        selectedKey == NoKey
          and focusedKey == SomeKey(4)
          and not(items.get(2).live)
          and allInvariants
      )
      .then(removeItem(1))
      .expect(
        not(items.get(3).live)
          and focusedKey == SomeKey(4)
          and visibleCount(items) == 1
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
      .then(chevronExpand(1))
      .then(syncUia)
      .expect(
        KEYS.forall(k => uiaExposedMap.get(k))
          and uiaExpandedMap.get(1) == Expanded
          and uiaExpandedMap.get(3) == LeafNode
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
      .then(reorder(1, 4))
      .expect(focusedKey == SomeKey(1) and rankOf(items, 1) == 1 and rankOf(items, 4) == 0 and allInvariants)
      .then(syncUia)
      .expect(not(uiaEnabled) and allInvariants)
      .then(arrowDown)
      .fail()

  /// Virtual scroll handles 1,000,000 rows in exact quarter-DIPs with 0 Roc turns
  /// during sub-row scroll inside the hysteresis cushion.
  run virtualScrollOneMillionRowsTest =
    init
      .then(virtualScrollToRow(500000))
      .expect(vScrollY == 500000 * ROW_H and vRocTurns == 1 and allInvariants)
      .then(virtualSubRowScroll(32))
      .expect(vScrollY == 500000 * ROW_H + 32 and vRocTurns == 1 and allInvariants)
      .then(virtualSetTotalRows(0))
      .expect(vScrollY == 0 and vWindowCount == 0 and allInvariants)
      .then(syncUia)
      .expect(vUiaRowCount == 0 and allInvariants)
}
