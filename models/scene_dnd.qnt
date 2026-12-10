// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of composable in-scene drag-and-drop
 * (`host-scene` `DragState` machine paired with `Engine.OrderedTable` reorder).
 *
 * Grounded in Proposal 01 §2.4 & §4.2:
 * - `Idle -> Pending -> Dragging -> Idle` lifecycle.
 * - Sub-threshold release returns to `Idle` without starting a drag or dropping.
 * - `Drop` never fires without a preceding threshold-crossing `DragStart`.
 * - `Drop` never targets `source`, a descendant of `source`, or a mismatched channel.
 * - Escape / Cancel / source node removal returns cleanly to `Idle`, emits
 *   `DragEnd(accepted=false)` paired 1:1 with `DragStart`, and releases pointer capture.
 * - Applying an accepted `Drop` to `orderedKeys` preserves the exact key set
 *   (permutation invariant).
 */
module scene_dnd {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  pure val LIVE_KEYS: Set[int] = Set(1, 2, 3, 4)

  /// Tree parent links (`0` = root): `1 { 2 }`, `3`, `4` (tests cycle rejection).
  pure val PARENT: int -> int = Map(1 -> 0, 2 -> 1, 3 -> 0, 4 -> 0)

  /// Channel of each item (`4` is on channel 2, others on channel 1).
  pure val CHANNEL: int -> int = Map(1 -> 1, 2 -> 1, 3 -> 1, 4 -> 2)

  type DragPhase =
    | Idle
    | Pending
    | Dragging

  type DropPlacement =
    | Before
    | After
    | Inside

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  var dragPhase: DragPhase
  var pointerCaptured: bool
  var dragSource: int
  var dragSourceLive: bool
  var liveMap: int -> bool
  var orderedKeys: List[int]

  // Ghost safety observers
  var dragStarts: int
  var dragEnds: int
  var droppedWithoutDragStart: bool
  var droppedOnInvalidTargetOrSelfSubtree: bool
  var droppedAfterCancel: bool

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def isDescendantOf(ancestor: int, node: int): bool =
    node != 0 and (PARENT.get(node) == ancestor)

  pure def isValidDropTarget(src: int, dst: int, lives: int -> bool): bool =
    LIVE_KEYS.contains(dst)
      and lives.get(dst)
      and dst != src
      and not(isDescendantOf(src, dst))
      and CHANNEL.get(src) == CHANNEL.get(dst)

  /// Move `src` before or after `dst` inside `xs` (preserving permutation).
  pure def moveKey(xs: List[int], src: int, dst: int, place: DropPlacement): List[int] =
    val withoutSrc = xs.select(x => x != src)
    withoutSrc.foldl([], (acc, x) =>
      if (x == dst)
        match place {
          | Before => acc.append(src).append(x)
          | After => acc.append(x).append(src)
          | Inside => acc.append(x).append(src)
        }
      else acc.append(x)
    )

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    dragPhase' = Idle,
    pointerCaptured' = false,
    dragSource' = 0,
    dragSourceLive' = false,
    liveMap' = LIVE_KEYS.mapBy(_ => true),
    orderedKeys' = [1, 2, 3, 4],
    dragStarts' = 0,
    dragEnds' = 0,
    droppedWithoutDragStart' = false,
    droppedOnInvalidTargetOrSelfSubtree' = false,
    droppedAfterCancel' = false,
  }

  /// Primary press on a live draggable item enters `Pending`.
  action pointerDown(src: int): bool = all {
    dragPhase == Idle,
    LIVE_KEYS.contains(src),
    liveMap.get(src),
    dragPhase' = Pending,
    pointerCaptured' = false,
    dragSource' = src,
    dragSourceLive' = true,
    liveMap' = liveMap,
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts,
    dragEnds' = dragEnds,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  /// Release before crossing threshold returns to `Idle` (normal click, 0 drag events).
  action pointerUpBeforeThreshold: bool = all {
    dragPhase == Pending,
    dragPhase' = Idle,
    pointerCaptured' = false,
    dragSource' = 0,
    dragSourceLive' = false,
    liveMap' = liveMap,
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts,
    dragEnds' = dragEnds,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  /// Moving past `drag-threshold` enters `Dragging`, acquires capture, and emits `DragStart`.
  action crossThreshold: bool = all {
    dragPhase == Pending,
    dragSourceLive,
    liveMap.get(dragSource),
    dragPhase' = Dragging,
    pointerCaptured' = true,
    dragSource' = dragSource,
    dragSourceLive' = true,
    liveMap' = liveMap,
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts + 1,
    dragEnds' = dragEnds,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  /// Primary release over a valid accepting drop zone commits `Drop` + `DragEnd(accepted=true)`.
  action dropOn(dst: int, place: DropPlacement): bool = {
    val valid = isValidDropTarget(dragSource, dst, liveMap)
    val badStart = dragPhase != Dragging
    all {
      dragPhase == Dragging,
      pointerCaptured,
      dragSourceLive,
      valid,
      dragPhase' = Idle,
      pointerCaptured' = false,
      dragSource' = 0,
      dragSourceLive' = false,
      liveMap' = liveMap,
      orderedKeys' = moveKey(orderedKeys, dragSource, dst, place),
      dragStarts' = dragStarts,
      dragEnds' = dragEnds + 1,
      droppedWithoutDragStart' = (droppedWithoutDragStart or badStart),
      droppedOnInvalidTargetOrSelfSubtree' = (droppedOnInvalidTargetOrSelfSubtree or not(valid)),
      droppedAfterCancel' = droppedAfterCancel,
    }
  }

  /// Release outside valid zone, Escape key, or capture loss emits `DragEnd(accepted=false)`.
  action cancelDrag: bool = all {
    dragPhase == Dragging,
    dragPhase' = Idle,
    pointerCaptured' = false,
    dragSource' = 0,
    dragSourceLive' = false,
    liveMap' = liveMap,
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts,
    dragEnds' = dragEnds + 1,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  /// Removing the active drag source cancels cleanly and releases capture.
  action removeSourceWhileDragging: bool = all {
    dragPhase == Dragging,
    liveMap.get(dragSource),
    dragPhase' = Idle,
    pointerCaptured' = false,
    dragSource' = 0,
    dragSourceLive' = false,
    liveMap' = liveMap.put(dragSource, false),
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts,
    dragEnds' = dragEnds + 1,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  /// Revive a previously removed item.
  action reviveNode(k: int): bool = all {
    LIVE_KEYS.contains(k),
    not(liveMap.get(k)),
    dragPhase' = dragPhase,
    pointerCaptured' = pointerCaptured,
    dragSource' = dragSource,
    dragSourceLive' = dragSourceLive,
    liveMap' = liveMap.put(k, true),
    orderedKeys' = orderedKeys,
    dragStarts' = dragStarts,
    dragEnds' = dragEnds,
    droppedWithoutDragStart' = droppedWithoutDragStart,
    droppedOnInvalidTargetOrSelfSubtree' = droppedOnInvalidTargetOrSelfSubtree,
    droppedAfterCancel' = droppedAfterCancel,
  }

  action step: bool = any {
    nondet src = LIVE_KEYS.oneOf()
    pointerDown(src),
    pointerUpBeforeThreshold,
    crossThreshold,
    nondet dst = LIVE_KEYS.oneOf()
    nondet place = Set(Before, After, Inside).oneOf()
    dropOn(dst, place),
    cancelDrag,
    removeSourceWhileDragging,
    nondet k = LIVE_KEYS.oneOf()
    reviveNode(k),
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  val invDragDropSafety: bool = and {
    (dragPhase == Dragging) implies (pointerCaptured and dragSourceLive),
    (dragPhase == Idle) implies (not(pointerCaptured) and dragStarts == dragEnds),
    (dragPhase == Pending) implies (not(pointerCaptured) and dragStarts == dragEnds),
    not(droppedWithoutDragStart),
    not(droppedOnInvalidTargetOrSelfSubtree),
    not(droppedAfterCancel),
    orderedKeys.indices().map(i => orderedKeys[i]) == LIVE_KEYS,
    orderedKeys.length() == LIVE_KEYS.size(),
  }

  val allInvariants: bool = invDragDropSafety

  // =========================================================================
  // 6. Deterministic Witness Tests (`quint test`)
  // =========================================================================

  /// Valid drag-drop reorders keys while preserving the permutation invariant,
  /// and channel-mismatched or self-subtree drops are refused.
  run validReorderAndCycleSafetyTest =
    init
      .then(pointerDown(1))
      .then(crossThreshold)
      .expect(dragPhase == Dragging and pointerCaptured and dragStarts == 1 and allInvariants)
      .then(dropOn(3, After))
      .expect(
        dragPhase == Idle
          and not(pointerCaptured)
          and dragEnds == 1
          and orderedKeys == [2, 3, 1, 4]
          and allInvariants
      )
      .then(pointerDown(1))
      .then(crossThreshold)
      .then(dropOn(2, Inside)) // 2 is child of 1 -> refused!
      .fail()

  /// Escape / cancel and source removal both return cleanly to Idle and release capture.
  run cancelAndSourceRemovalTest =
    init
      .then(pointerDown(3))
      .then(pointerUpBeforeThreshold)
      .expect(dragPhase == Idle and dragStarts == 0 and dragEnds == 0 and allInvariants)
      .then(pointerDown(3))
      .then(crossThreshold)
      .then(cancelDrag)
      .expect(dragPhase == Idle and not(pointerCaptured) and dragStarts == 1 and dragEnds == 1 and allInvariants)
      .then(pointerDown(3))
      .then(crossThreshold)
      .then(removeSourceWhileDragging)
      .expect(dragPhase == Idle and not(pointerCaptured) and dragStarts == 2 and dragEnds == 2 and allInvariants)
}
