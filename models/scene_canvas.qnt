// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the `prim-canvas` control plane of
 * `host-scene` (`host/crates/host-scene`): prepared binary buffers arriving per
 * `(layer, slot, revision)` (`Scene::attach_buffer`; stale revisions are
 * dropped by the host's `BufferBridge`, layers leave with `Scene::remove_node`),
 * world-space mark picking and the `mark-*` events (`Scene::pointer_move`,
 * `pointer_leave`, `pointer_down`, `pointer_up`), mark visibility and removal
 * (`layer-visible`, a geometry update), the controlled viewport with its
 * host-side live preview, clamping, inertia and reconciliation, the
 * world-layer raster cache, and keyboard / UIA mark focus.
 *
 * The buffer, visibility, hover, pick and mark-focus actions describe
 * `Scene`, the viewport actions `ViewportState` (`viewport.rs`) and the
 * cache actions `SceneRenderer`'s world-layer cache (`layer_cache.rs`), as
 * built. The property test mirrors them. A quiet wheel frame advances one
 * abstract level toward its target. Rust checks the actual time to settle.
 *
 * Abstractions:
 * - Only the horizontal pan `tx` is modelled; `ty` is symmetric.
 * - Zoom is an integer `level` in half-octave steps (`scale = 2^((level - 2) / 2)`),
 *   so `scale_bucket = floor(log2(scale))` is `level / 2` up to a constant.
 * - The pointer and the marks live on four abstract positions; picking maps a
 *   pointer position through the live preview `tx` into world space and takes
 *   the topmost shown mark covering that world position.
 * - Marks exist once their layer's geometry slot has a prepared buffer.
 *
 * One model, one crate: `host-scene`.
 * Property test mirror: `host/crates/host-scene/tests/scene_canvas_model.rs`.
 */
module scene_canvas {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// `prim-layer` children of the one modelled `prim-canvas`, in draw order.
  pure val LAYERS: Set[int] = Set(1, 2)

  /// Slot `0` (`geometry`, prepared into `PreparedGeometry`) and slot `1`
  /// (`fill`, a recolour column) of the `prim-layer` slot table (`host-scene/src/buffer.rs`).
  pure val SLOT_GEOMETRY: int = 0
  pure val SLOT_FILL: int = 1
  pure val SLOTS: Set[int] = Set(SLOT_GEOMETRY, SLOT_FILL)

  /// Buffer revisions a worker may deliver (`u32 revision`); `0` means none applied.
  pure val REVS: Set[int] = Set(1, 2, 3, 4)

  /// Mark ids of the canvas (`layer-ids` column values).
  pure val MARKS: Set[int] = Set(1, 2, 3)

  /// Owning layer of each mark: marks `1, 2` on layer `1`, mark `3` on layer `2`.
  pure val MARK_LAYER: int -> int = Map(1 -> 1, 2 -> 1, 3 -> 2)

  /// Effective draw order of all marks (layer order, then mark order); keyboard
  /// navigation (`key_nav`) walks it.
  pure val MARK_ORDER: List[int] = [1, 2, 3]

  /// Abstract pointer and world positions.
  pure val POSITIONS: Set[int] = Set(0, 1, 2, 3)

  /// Marks covering world position `w`, topmost (last drawn) first: position
  /// `0` is canvas background, mark `3` (layer 2) overlaps mark `2` at `2`.
  pure def cover(w: int): List[int] =
    if (w == 1) [1]
    else if (w == 2) [3, 2]
    else if (w == 3) [2]
    else []

  /// Zoom levels allowed by `canvas-interaction` `zoom:<min>..<max>`.
  pure val MIN_LEVEL: int = 0
  pure val MAX_LEVEL: int = 4

  /// Rest zoom level (`scale = 1`, the default `canvas-viewport` `0,0,1`).
  pure val REST_LEVEL: int = 2

  /// Per-event gesture deltas (`ViewportGesture::Continuous` `dx_dip`, `scale_factor`).
  pure val TX_DELTAS: Set[int] = Set(-2, -1, 0, 1, 2)
  pure val LEVEL_DELTAS: Set[int] = Set(-1, 0, 1)

  /// Viewports Roc may commit through `canvas-viewport`, including values
  /// outside the zoom range and the pan bounds.
  pure val COMMIT_TXS: Set[int] = (-3).to(3)
  pure val COMMIT_LEVELS: Set[int] = (-1).to(5)

  /// Wire syncs after `end` / `cancel` with no commit before the preview
  /// reconciles to the committed viewport.
  pure val RECONCILE_SYNCS: int = 2

  /// Canvas content-box size and DPI classes (`width_px`, `height_px`, `dpi_bits`).
  pure val SIZES: Set[int] = Set(1, 2)
  pure val DPIS: Set[int] = Set(1, 2)

  /// Optional mark (`Option<MarkRef>`; `NoMark` on focus is the canvas container).
  type MarkOpt =
    | NoMark
    | SomeMark(int)

  /// Pointer location relative to the canvas.
  type PointerState =
    | Outside
    | At(int)

  /// Primary button state and the mark picked at `pointer_down`.
  type PressState =
    | Released
    | Pressed(MarkOpt)

  /// `Viewport { tx, ty, scale }` projected to `(tx, level)`.
  type Viewport = { tx: int, level: int }

  /// `canvas-interaction` policy plus the OS reduced-motion flag.
  type Policy = { clampToWorld: bool, inertia: bool, reducedMotion: bool, maxLevel: int }

  /// `ViewportGesture` phase as input and `viewport-change` phase as output.
  type GesturePhase =
    | PhaseBegin
    | PhaseUpdate
    | PhaseEnd
    | PhaseCancel

  /// Host gesture state (`ViewportState::gesture`).
  type GestureState =
    | Idle
    | Active
    | Coasting
    | WheelZooming(Viewport)
    | Settling(int) // syncs seen since `end` / `cancel` without a commit

  /// Last `SceneEvent::ViewportChange` emitted.
  type ViewportEvent =
    | NoViewportEvent
    | ViewportChange({ phase: GesturePhase, vp: Viewport })

  /// `SceneEvent::Mark*` events emitted on `prim-canvas`.
  type MarkEvent =
    | MarkEnter(int)
    | MarkLeave(int)
    | MarkPress(int)
    | MarkClick(int)
    | MarkFocus(int)

  /// `LayerCacheKey`: `(content_rev, scale_bucket, width_px x height_px, dpi_bits)`;
  /// `level` is the exact raster scale, its `scaleBucket` the 2x bucket.
  type CacheKey = { contentRev: int, tx: int, level: int, size: int, dpi: int, mixedClips: bool }

  /// The renderer's cached entry for one canvas (`LayerCaches`).
  type CacheState =
    | NoCache
    | Cached(CacheKey)

  /// Ghost record of one `attach_buffer` call.
  type AttachRecord =
    | NoAttach
    | Attached({
        layer: int,
        slot: int,
        rev: int,
        prevRev: int,
        layerWasLive: bool,
        applied: bool,
        revAfter: int,
      })

  /// Ghost record of the pick made by `pointer_down` / `pointer_up`.
  type PickRecord =
    | NoPick
    | Picked({
        pos: int,
        tx: int,
        shown: Set[int],
        picked: MarkOpt,
        pressTarget: MarkOpt,
        emitted: MarkOpt,
      })

  /// Ghost record of one `paint` decision.
  type PaintRecord =
    | NoPaint
    | Painted({ composited: bool, cached: CacheState, current: CacheKey, live: bool })

  /// Ghost record of one `commit_viewport` call.
  type CommitRecord =
    | NoCommit
    | Committed({ echo: bool, gestureBefore: GestureState, previewBefore: Viewport, previewAfter: Viewport })

  // =========================================================================
  // 2. State Variables (grounded in `host_scene::Scene` canvas state)
  // =========================================================================

  // --- Buffers, layers and marks (`prim-layer` children, `BufferBridge` delivery) ---

  /// Whether each `prim-layer` is mounted (a child of the canvas); a
  /// removed layer never comes back (a re-added layer takes a fresh `WireKey`).
  var layerLive: int -> bool

  /// Last applied revision per `(layer, slot)` (in the order `BufferBridge` delivers them).
  var lastRev: (int, int) -> int

  /// Mark membership after `remove_mark` (`ids` / geometry feature removal).
  var markLive: int -> bool

  /// `visible` column bit per mark (slot `11`).
  var markVisible: int -> bool

  /// Combined world-layer content revision (`SceneNode::content_rev` summed
  /// over world layers).
  var contentRev: int

  /// `Op::GeometryPrepare` counter: geometry buffers turned into `PreparedGeometry`.
  var geometryPrepares: int

  /// Count of stale or orphaned buffers dropped by `attach_buffer`.
  var droppedBuffers: int

  // --- Pointer, hover, press and mark focus (`CanvasInput`) ---

  /// Pointer location (`CanvasInput::pointer`).
  var pointer: PointerState

  /// Hovered mark (`CanvasInput::hovered`); may be stale until the next move.
  var hovered: MarkOpt

  /// Button state and press target (`CanvasInput::press`).
  var press: PressState

  /// Focused mark, `NoMark` = the canvas container (`CanvasInput::focused_mark`).
  var focusedMark: MarkOpt

  // --- Viewport (`ViewportState`) ---

  /// `canvas-interaction` policy and `Scene::set_reduced_motion`.
  var policy: Policy

  /// Committed `canvas-viewport` as Roc last set it (unclamped).
  var committed: Viewport

  /// Live preview viewport used for paint and picking (`ViewportState::preview`).
  var preview: Viewport

  /// Gesture state (`ViewportState::gesture`).
  var gesture: GestureState

  /// Momentum velocity in `tx` units per inertia step (`ViewportState::velocity`).
  var velocity: int

  /// Previews emitted in `viewport-change` and not yet settled
  /// (`ViewportState::in_flight`); a commit equal to one is an echo.
  var emitted: Set[Viewport]

  // --- World-layer raster cache (`LayerCache`) ---

  /// Canvas size class and DPI class (`Scene::layout`).
  var surface: { size: int, dpi: int, mixedClips: bool }

  /// The cached world-layer `Pixmap` key (`LayerCacheKey`).
  var cache: CacheState

  /// `Op::LayerCacheHit` / `Op::LayerCacheMiss` counters.
  var cacheHits: int
  var cacheMisses: int

  // --- Ghost / Specification Observers -------------------------------------

  /// Last `attach_buffer` decision.
  var lastAttach: AttachRecord

  /// Mark entered and not yet left, folded from every emitted `MarkEvent`.
  var hoverOpen: MarkOpt

  /// True iff an emitted `MarkEnter` / `MarkLeave` ever broke strict pairing.
  var hoverPairingViolated: bool

  /// `mark-*` events emitted by the last input, tree or focus transition.
  var lastEvents: List[MarkEvent]

  /// Last `pointer_down` / `pointer_up` pick.
  var lastPress: PickRecord
  var lastClick: PickRecord

  /// Last `paint` decision.
  var lastPaint: PaintRecord

  /// Last `commit_viewport` effect on the preview.
  var lastCommit: CommitRecord

  /// Last `viewport-change` event.
  var lastViewportEvent: ViewportEvent

  // =========================================================================
  // 3. Pure Helpers
  // =========================================================================

  pure def clampInt(x: int, lo: int, hi: int): int =
    if (x < lo) lo else if (x > hi) hi else x

  pure def absInt(x: int): int = if (x < 0) -x else x

  /// 2x scale bucket of a zoom level (`scale_bucket = scale.log2().floor()`).
  pure def scaleBucket(level: int): int = level / 2

  /// Pan bound at a zoom level under `bounds:clamp`: zooming in exposes more
  /// world to pan over.
  pure def txBound(level: int): int = level

  /// `Viewport::clamp`: `scale` into `[min_zoom, max_zoom]`, then `(tx, ty)`
  /// into the world bounds when `bounds:clamp` is active.
  pure def clampVp(p: Policy, v: Viewport): Viewport =
    val lvl = clampInt(v.level, MIN_LEVEL, p.maxLevel)
    {
      level: lvl,
      tx: if (p.clampToWorld) clampInt(v.tx, -txBound(lvl), txBound(lvl)) else v.tx,
    }

  pure def isWheel(g: GestureState): bool = match g {
    | WheelZooming(_) => true
    | _ => false
  }

  /// Whether the host owns the preview.
  pure def isLive(g: GestureState): bool = g == Active or g == Coasting or isWheel(g)

  /// Momentum decay toward rest (`v * exp(-dt / tau)`, stop below threshold).
  pure def decay(v: int): int =
    if (v > 0) v / 2 else if (v < 0) -((-v) / 2) else 0

  /// Marks that exist and are visible: layer live, geometry prepared, mark not
  /// removed, `visible` bit set (`Canvas::is_mark_shown`).
  pure def shownSet(
    ll: int -> bool,
    lr: (int, int) -> int,
    ml: int -> bool,
    mv: int -> bool
  ): Set[int] =
    MARKS.filter(m => {
      val l = MARK_LAYER.get(m)
      ll.get(l) and lr.get((l, SLOT_GEOMETRY)) > 0 and ml.get(m) and mv.get(m)
    })

  /// Topmost shown mark of a cover list.
  pure def firstShown(l: List[int], shown: Set[int]): MarkOpt =
    l.foldl(NoMark, (acc, m) => if (acc == NoMark and shown.contains(m)) SomeMark(m) else acc)

  /// World-space pick (`Canvas::pick`): device position through the live
  /// preview into world space, then the topmost shown mark there.
  pure def pickAt(pos: int, tx: int, shown: Set[int]): MarkOpt =
    val w = pos - tx
    if (POSITIONS.contains(w)) firstShown(cover(w), shown) else NoMark

  /// Hover transition events: leave the old mark, then enter the new one.
  pure def hoverEvents(old: MarkOpt, new: MarkOpt): List[MarkEvent] =
    if (old == new) []
    else {
      val leave = match old { | NoMark => [] | SomeMark(m) => [MarkLeave(m)] }
      val enter = match new { | NoMark => [] | SomeMark(m) => [MarkEnter(m)] }
      leave.concat(enter)
    }

  /// Fold emitted events into the hover ghost `(open, violated)`.
  pure def foldHover(
    open: MarkOpt,
    violated: bool,
    events: List[MarkEvent]
  ): { open: MarkOpt, violated: bool } =
    events.foldl({ open: open, violated: violated }, (acc, e) => match e {
      | MarkEnter(m) => { open: SomeMark(m), violated: acc.violated or acc.open != NoMark }
      | MarkLeave(m) => { open: NoMark, violated: acc.violated or acc.open != SomeMark(m) }
      | MarkPress(_) => acc
      | MarkClick(_) => acc
      | MarkFocus(_) => acc
    })

  /// Shown marks in draw order.
  pure def orderedShown(shown: Set[int]): List[int] =
    MARK_ORDER.select(m => shown.contains(m))

  /// Focus after the focused mark may have been hidden or removed
  /// (`Scene::validate_mark_focus`): keep it, else the next shown mark,
  /// else the previous one, else the canvas container.
  pure def refocus(cur: MarkOpt, shown: Set[int]): MarkOpt =
    match cur {
      | NoMark => NoMark
      | SomeMark(m) =>
          if (shown.contains(m)) cur
          else {
            val after = MARK_ORDER.select(x => x > m and shown.contains(x))
            val before = MARK_ORDER.select(x => x < m and shown.contains(x))
            if (after.length() > 0) SomeMark(after[0])
            else if (before.length() > 0) SomeMark(before[before.length() - 1])
            else NoMark
          }
    }

  /// `key_nav` target: next (`dir > 0`) or previous shown mark, no wrap;
  /// from the container, the first or last shown mark.
  pure def navTarget(cur: MarkOpt, dir: int, shown: Set[int]): MarkOpt =
    val order = orderedShown(shown)
    if (order.length() == 0) NoMark
    else match cur {
      | NoMark => if (dir > 0) SomeMark(order[0]) else SomeMark(order[order.length() - 1])
      | SomeMark(m) =>
          val after = MARK_ORDER.select(x => x > m and shown.contains(x))
          val before = MARK_ORDER.select(x => x < m and shown.contains(x))
          if (dir > 0) { if (after.length() > 0) SomeMark(after[0]) else cur }
          else { if (before.length() > 0) SomeMark(before[before.length() - 1]) else cur }
    }

  /// `mark-focus` event when focus lands on a different mark.
  pure def focusEvents(old: MarkOpt, new: MarkOpt): List[MarkEvent] =
    if (old == new) []
    else match new { | NoMark => [] | SomeMark(m) => [MarkFocus(m)] }

  /// Only a shared clip can stay fixed while the raster underneath it moves.
  pure def cacheUsable(cached: CacheState, cur: CacheKey, live: bool): bool =
    match cached {
      | NoCache => false
      | Cached(k) =>
          k.contentRev == cur.contentRev
            and k.size == cur.size
            and k.dpi == cur.dpi
            and k.mixedClips == cur.mixedClips
            and ((k.level == cur.level and k.tx == cur.tx)
              or (live and not(cur.mixedClips) and absInt(k.level - cur.level) <= 4
                and absInt(scaleBucket(k.level) - scaleBucket(cur.level)) <= 2))
    }

  /// Current shown marks.
  val shown: Set[int] = shownSet(layerLive, lastRev, markLive, markVisible)

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action keepBuffers: bool = all {
    layerLive' = layerLive,
    lastRev' = lastRev,
    markLive' = markLive,
    markVisible' = markVisible,
    contentRev' = contentRev,
    geometryPrepares' = geometryPrepares,
    droppedBuffers' = droppedBuffers,
    lastAttach' = lastAttach,
  }

  action keepInput: bool = all {
    pointer' = pointer,
    hovered' = hovered,
    press' = press,
    focusedMark' = focusedMark,
    hoverOpen' = hoverOpen,
    hoverPairingViolated' = hoverPairingViolated,
    lastEvents' = lastEvents,
    lastPress' = lastPress,
    lastClick' = lastClick,
  }

  action keepViewport: bool = all {
    policy' = policy,
    committed' = committed,
    preview' = preview,
    gesture' = gesture,
    velocity' = velocity,
    emitted' = emitted,
    lastCommit' = lastCommit,
    lastViewportEvent' = lastViewportEvent,
  }

  action keepCache: bool = all {
    surface' = surface,
    cache' = cache,
    cacheHits' = cacheHits,
    cacheMisses' = cacheMisses,
    lastPaint' = lastPaint,
  }

  /// Mount one canvas with two layers (no buffers yet) under a fixed policy.
  action initWith(clampToWorld: bool, inertia: bool, reducedMotion: bool): bool = all {
    layerLive' = LAYERS.mapBy(_ => true),
    lastRev' = tuples(LAYERS, SLOTS).mapBy(_ => 0),
    markLive' = MARKS.mapBy(_ => true),
    markVisible' = MARKS.mapBy(_ => true),
    contentRev' = 0,
    geometryPrepares' = 0,
    droppedBuffers' = 0,
    lastAttach' = NoAttach,
    pointer' = Outside,
    hovered' = NoMark,
    press' = Released,
    focusedMark' = NoMark,
    hoverOpen' = NoMark,
    hoverPairingViolated' = false,
    lastEvents' = [],
    lastPress' = NoPick,
    lastClick' = NoPick,
    policy' = { clampToWorld: clampToWorld, inertia: inertia, reducedMotion: reducedMotion, maxLevel: MAX_LEVEL },
    committed' = { tx: 0, level: REST_LEVEL },
    preview' = { tx: 0, level: REST_LEVEL },
    gesture' = Idle,
    velocity' = 0,
    emitted' = Set(),
    lastCommit' = NoCommit,
    lastViewportEvent' = NoViewportEvent,
    surface' = { size: 1, dpi: 1, mixedClips: false },
    cache' = NoCache,
    cacheHits' = 0,
    cacheMisses' = 0,
    lastPaint' = NoPaint,
  }

  action init = {
    nondet c = Set(true, false).oneOf()
    nondet i = Set(true, false).oneOf()
    nondet r = Set(true, false).oneOf()
    initWith(c, i, r)
  }

  // --- 4a. Buffers, layers and marks ----------------------------------------

  /// `Scene::attach_buffer(layer, slot, prepared)` at `revision`: a prepared buffer
  /// from `roc-buffer-prepare` is applied only to a live layer and only when
  /// its revision is strictly newer; otherwise it is dropped.
  action attachBuffer(layer: int, slot: int, rev: int): bool = all {
    layer.in(LAYERS),
    slot.in(SLOTS),
    rev.in(REVS),
    val prev = lastRev.get((layer, slot))
    val live = layerLive.get(layer)
    val apply = live and rev > prev
    all {
      layerLive' = layerLive,
      lastRev' = if (apply) lastRev.put((layer, slot), rev) else lastRev,
      markLive' = markLive,
      markVisible' = markVisible,
      contentRev' = if (apply) contentRev + 1 else contentRev,
      geometryPrepares' =
        if (apply and slot == SLOT_GEOMETRY) geometryPrepares + 1 else geometryPrepares,
      droppedBuffers' = if (apply) droppedBuffers else droppedBuffers + 1,
      lastAttach' = Attached({
        layer: layer,
        slot: slot,
        rev: rev,
        prevRev: prev,
        layerWasLive: live,
        applied: apply,
        revAfter: if (apply) rev else prev,
      }),
      keepInput,
      keepViewport,
      keepCache,
    }
  }

  /// Shared tail of tree changes: leave a hovered mark that is no longer
  /// shown, and move focus off a mark that is no longer shown.
  action reconcileInputAfterTreeChange(nextShown: Set[int]): bool =
    val hoverGone = match hovered {
      | NoMark => false
      | SomeMark(m) => not(nextShown.contains(m))
    }
    val nextHovered = if (hoverGone) NoMark else hovered
    val nextFocus = refocus(focusedMark, nextShown)
    val events = hoverEvents(hovered, nextHovered).concat(focusEvents(focusedMark, nextFocus))
    val ghost = foldHover(hoverOpen, hoverPairingViolated, events)
    all {
      pointer' = pointer,
      hovered' = nextHovered,
      press' = press,
      focusedMark' = nextFocus,
      hoverOpen' = ghost.open,
      hoverPairingViolated' = ghost.violated,
      lastEvents' = events,
      lastPress' = lastPress,
      lastClick' = lastClick,
    }

  /// Layer removal (`Scene::remove_node`, `BufferBridge::retain`):
  /// drops all slot state, so a late buffer for it is dropped.
  action removeLayer(layer: int): bool = all {
    layer.in(LAYERS),
    layerLive.get(layer),
    val nextLive = layerLive.put(layer, false)
    val nextRev = SLOTS.fold(lastRev, (acc, s) => acc.put((layer, s), 0))
    all {
      layerLive' = nextLive,
      lastRev' = nextRev,
      markLive' = markLive,
      markVisible' = markVisible,
      contentRev' = contentRev + 1,
      geometryPrepares' = geometryPrepares,
      droppedBuffers' = droppedBuffers,
      lastAttach' = lastAttach,
      reconcileInputAfterTreeChange(shownSet(nextLive, nextRev, markLive, markVisible)),
      keepViewport,
      keepCache,
    }
  }

  /// Mark visibility (slot `11` / `layer-visible` update).
  action setVisible(mark: int, visible: bool): bool = all {
    mark.in(MARKS),
    markLive.get(mark),
    layerLive.get(MARK_LAYER.get(mark)),
    markVisible.get(mark) != visible,
    val nextVisible = markVisible.put(mark, visible)
    all {
      layerLive' = layerLive,
      lastRev' = lastRev,
      markLive' = markLive,
      markVisible' = nextVisible,
      contentRev' = contentRev + 1,
      geometryPrepares' = geometryPrepares,
      droppedBuffers' = droppedBuffers,
      lastAttach' = lastAttach,
      reconcileInputAfterTreeChange(shownSet(layerLive, lastRev, markLive, nextVisible)),
      keepViewport,
      keepCache,
    }
  }

  /// Mark removal (a geometry / `ids` column update dropping a mark).
  action removeMark(mark: int): bool = all {
    mark.in(MARKS),
    markLive.get(mark),
    layerLive.get(MARK_LAYER.get(mark)),
    val nextMarkLive = markLive.put(mark, false)
    all {
      layerLive' = layerLive,
      lastRev' = lastRev,
      markLive' = nextMarkLive,
      markVisible' = markVisible,
      contentRev' = contentRev + 1,
      geometryPrepares' = geometryPrepares,
      droppedBuffers' = droppedBuffers,
      lastAttach' = lastAttach,
      reconcileInputAfterTreeChange(shownSet(layerLive, lastRev, nextMarkLive, markVisible)),
      keepViewport,
      keepCache,
    }
  }

  /// Restyle: a constant style attribute change on a layer (`layer-fill`,
  /// `layer-stroke`, ...) bumps `content_rev` and prepares nothing.
  action restyle: bool = all {
    layerLive' = layerLive,
    lastRev' = lastRev,
    markLive' = markLive,
    markVisible' = markVisible,
    contentRev' = contentRev + 1,
    geometryPrepares' = geometryPrepares,
    droppedBuffers' = droppedBuffers,
    lastAttach' = lastAttach,
    keepInput,
    keepViewport,
    keepCache,
  }

  // --- 4b. Pointer, hover, press and mark focus -------------------------------

  /// `Scene::pointer_move(x_dip, y_dip, ..)` over the canvas: re-pick, then
  /// `mark-leave` for the old hover and `mark-enter` for the new one.
  action pointerMove(pos: int): bool = all {
    pos.in(POSITIONS),
    val picked = pickAt(pos, preview.tx, shown)
    val events = hoverEvents(hovered, picked)
    val ghost = foldHover(hoverOpen, hoverPairingViolated, events)
    all {
      pointer' = At(pos),
      hovered' = picked,
      press' = press,
      focusedMark' = focusedMark,
      hoverOpen' = ghost.open,
      hoverPairingViolated' = ghost.violated,
      lastEvents' = events,
      lastPress' = lastPress,
      lastClick' = lastClick,
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  /// `Scene::pointer_leave`: the pointer leaves the canvas.
  action pointerLeave: bool = all {
    pointer != Outside,
    val events = hoverEvents(hovered, NoMark)
    val ghost = foldHover(hoverOpen, hoverPairingViolated, events)
    all {
      pointer' = Outside,
      hovered' = NoMark,
      press' = press,
      focusedMark' = focusedMark,
      hoverOpen' = ghost.open,
      hoverPairingViolated' = ghost.violated,
      lastEvents' = events,
      lastPress' = lastPress,
      lastClick' = lastClick,
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  /// `Scene::pointer_down(x_dip, y_dip, Primary)`: re-picks at the press
  /// point (hover may be stale) and emits `mark-press` for that mark.
  action pointerDown(pos: int): bool = all {
    pos.in(POSITIONS),
    press == Released,
    val picked = pickAt(pos, preview.tx, shown)
    val events = match picked { | NoMark => [] | SomeMark(m) => [MarkPress(m)] }
    all {
      pointer' = At(pos),
      hovered' = hovered,
      press' = Pressed(picked),
      focusedMark' = focusedMark,
      hoverOpen' = hoverOpen,
      hoverPairingViolated' = hoverPairingViolated,
      lastEvents' = events,
      lastPress' = Picked({
        pos: pos,
        tx: preview.tx,
        shown: shown,
        picked: picked,
        pressTarget: picked,
        emitted: picked,
      }),
      lastClick' = lastClick,
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  /// `Scene::pointer_up(x_dip, y_dip, Primary)`: re-picks at the release
  /// point and emits `mark-click` when it is the mark pressed.
  action pointerUp(pos: int): bool = all {
    pos.in(POSITIONS),
    press != Released,
    val pressTarget = match press { | Released => NoMark | Pressed(t) => t }
    val picked = pickAt(pos, preview.tx, shown)
    val clicked = if (picked != NoMark and picked == pressTarget) picked else NoMark
    val events = match clicked { | NoMark => [] | SomeMark(m) => [MarkClick(m)] }
    all {
      pointer' = At(pos),
      hovered' = hovered,
      press' = Released,
      focusedMark' = focusedMark,
      hoverOpen' = hoverOpen,
      hoverPairingViolated' = hoverPairingViolated,
      lastEvents' = events,
      lastPress' = lastPress,
      lastClick' = Picked({
        pos: pos,
        tx: preview.tx,
        shown: shown,
        picked: picked,
        pressTarget: pressTarget,
        emitted: clicked,
      }),
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  /// `Scene::focus_mark(mark)` (UIA `Action::Focus` on a `GraphicsSymbol`, or
  /// a click focusing a mark): only a shown mark takes focus.
  action focusMark(mark: int): bool = all {
    mark.in(MARKS),
    shown.contains(mark),
    val target = SomeMark(mark)
    all {
      pointer' = pointer,
      hovered' = hovered,
      press' = press,
      focusedMark' = target,
      hoverOpen' = hoverOpen,
      hoverPairingViolated' = hoverPairingViolated,
      lastEvents' = focusEvents(focusedMark, target),
      lastPress' = lastPress,
      lastClick' = lastClick,
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  /// `Scene::key_nav(dir)` (arrow keys on a focused canvas): next (`1`) or
  /// previous (`-1`) shown mark in draw order.
  action keyNav(dir: int): bool = all {
    dir.in(Set(1, -1)),
    val target = navTarget(focusedMark, dir, shown)
    all {
      pointer' = pointer,
      hovered' = hovered,
      press' = press,
      focusedMark' = target,
      hoverOpen' = hoverOpen,
      hoverPairingViolated' = hoverPairingViolated,
      lastEvents' = focusEvents(focusedMark, target),
      lastPress' = lastPress,
      lastClick' = lastClick,
      keepBuffers,
      keepViewport,
      keepCache,
    }
  }

  // --- 4c. Viewport: gestures, commits, syncs and inertia ---------------------

  /// Assign the viewport variables that every viewport action may change.
  action setViewport(
    nextCommitted: Viewport,
    nextPreview: Viewport,
    nextGesture: GestureState,
    nextVelocity: int,
    nextEmitted: Set[Viewport],
    event: ViewportEvent
  ): bool = all {
    policy' = policy,
    committed' = nextCommitted,
    preview' = nextPreview,
    gesture' = nextGesture,
    velocity' = nextVelocity,
    // Reaching rest settles every in-flight preview.
    emitted' = if (nextGesture == Idle) Set() else nextEmitted,
    lastCommit' = lastCommit,
    lastViewportEvent' = event,
  }

  /// `Scene::viewport_gesture(canvas, ViewportGesture::Continuous { phase, delta, scale_factor, .. })`.
  /// `Update` moves the live preview by bounded deltas and clamps it; `End`
  /// starts an inertia coast when momentum is allowed, else settles.
  action viewportGesture(phase: GesturePhase, dTx: int, dLevel: int): bool = all {
    dTx.in(TX_DELTAS),
    dLevel.in(LEVEL_DELTAS),
    phase == PhaseUpdate or (dTx == 0 and dLevel == 0),
    match phase {
      | PhaseBegin => all {
          gesture != Active,
          setViewport(committed, preview, Active, 0, emitted.union(Set(preview)),
            ViewportChange({ phase: PhaseBegin, vp: preview })),
        }
      | PhaseUpdate => all {
          gesture == Active,
          val moved = clampVp(policy, { tx: preview.tx + dTx, level: preview.level + dLevel })
          setViewport(committed, moved, Active, dTx, emitted.union(Set(moved)),
            ViewportChange({ phase: PhaseUpdate, vp: moved })),
        }
      | PhaseEnd => all {
          gesture == Active,
          val coast = policy.inertia and not(policy.reducedMotion) and velocity != 0
          if (coast)
            setViewport(committed, preview, Coasting, velocity, emitted, lastViewportEvent)
          else
            setViewport(committed, preview, Settling(0), 0, emitted.union(Set(preview)),
              ViewportChange({ phase: PhaseEnd, vp: preview })),
        }
      | PhaseCancel => all {
          isLive(gesture),
          setViewport(committed, preview, Settling(0), 0, emitted.union(Set(preview)),
            ViewportChange({ phase: PhaseCancel, vp: preview })),
        }
    },
    keepBuffers,
    keepInput,
    keepCache,
  }

  /// `ViewportState::step(now_ms)` (driven by `Scene::step_transitions`): the coast
  /// moves the preview by the decaying velocity; at rest it emits `end`.
  action stepInertia: bool = all {
    gesture == Coasting,
    val stop = policy.reducedMotion
    val moved = if (stop) preview else clampVp(policy, { tx: preview.tx + velocity, level: preview.level })
    val nextV = if (stop) 0 else decay(velocity)
    val settled = nextV == 0
    all {
      setViewport(
        committed,
        moved,
        if (settled) Settling(0) else Coasting,
        nextV,
        emitted.union(Set(moved)),
        ViewportChange({ phase: if (settled) PhaseEnd else PhaseUpdate, vp: moved })
      ),
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// A wheel burst starts or extends one gesture. The first frame advances
  /// one level and the remaining distance is covered by animation ticks.
  action wheelTick(delta: int): bool = all {
    not(policy.reducedMotion),
    gesture != Active,
    val base = match gesture { | WheelZooming(t) => t | _ => preview }
    val candidate = clampVp(policy, { ...base, level: base.level + delta })
    val target =
      if ((candidate.level - preview.level) * delta > 0) candidate
      else clampVp(policy, { ...preview, level: preview.level + delta })
    val moved = clampVp(policy, { ...preview, level: preview.level + clampInt(target.level - preview.level, -1, 1) })
    all {
      target != preview or isWheel(gesture),
      setViewport(committed, moved, WheelZooming(target), 0, emitted.union(Set(preview, moved)),
        if (isLive(gesture)) lastViewportEvent else ViewportChange({ phase: PhaseBegin, vp: preview })),
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// A frame after the quiet window must either make progress or emit End.
  action stepWheel: bool = all {
    isWheel(gesture),
    val target = match gesture { | WheelZooming(t) => t | _ => preview }
    val nextLevel = preview.level + clampInt(target.level - preview.level, -1, 1)
    val moved = clampVp(policy, { ...target, level: nextLevel })
    val done = moved == target
    all {
      setViewport(committed, moved, if (done) Settling(0) else gesture, 0, emitted.union(Set(moved)),
        ViewportChange({ phase: if (done) PhaseEnd else PhaseUpdate, vp: moved })),
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// `canvas-interaction` can change before the next animation frame.
  action setZoomLimit(limit: int): bool = all {
    limit >= REST_LEVEL and limit <= MAX_LEVEL,
    limit != policy.maxLevel,
    val newPolicy = { ...policy, maxLevel: limit }
    all {
      policy' = newPolicy,
      committed' = committed,
      preview' = clampVp(newPolicy, if (gesture == Idle) committed else preview),
      gesture' = match gesture { | WheelZooming(t) => WheelZooming(clampVp(newPolicy, t)) | _ => gesture },
      velocity' = velocity,
      emitted' = emitted,
      lastCommit' = lastCommit,
      lastViewportEvent' = lastViewportEvent,
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// Turning reduced motion on ends a coast or wheel zoom at once.
  action setReducedMotion(on: bool): bool = all {
    policy.reducedMotion != on,
    val stop = on and (gesture == Coasting or isWheel(gesture))
    val finalVp = match gesture { | WheelZooming(t) => t | _ => preview }
    all {
      policy' = { ...policy, reducedMotion: on },
      committed' = committed,
      preview' = finalVp,
      gesture' = if (stop) Settling(0) else gesture,
      velocity' = if (stop) 0 else velocity,
      emitted' = if (stop) emitted.union(Set(finalVp)) else emitted,
      lastCommit' = lastCommit,
      lastViewportEvent' =
        if (stop) ViewportChange({ phase: PhaseEnd, vp: finalVp }) else lastViewportEvent,
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// `ViewportState::commit(v)` (Roc sets `canvas-viewport` in a sync).
  /// While the host owns the preview, a commit echoing an emitted preview only
  /// updates the committed value; any other commit is an explicit app jump.
  /// After `end` / `cancel`, any commit settles the preview on it.
  action commitViewport(v: Viewport): bool = all {
    v.tx.in(COMMIT_TXS),
    v.level.in(COMMIT_LEVELS),
    val echo = emitted.contains(v)
    val target = clampVp(policy, v)
    val res = match gesture {
      | Idle => { preview: target, gesture: Idle, velocity: 0 }
      | Active =>
          if (echo) { preview: preview, gesture: Active, velocity: velocity }
          else { preview: target, gesture: Active, velocity: 0 }
      | Coasting =>
          if (echo) { preview: preview, gesture: Coasting, velocity: velocity }
          else { preview: target, gesture: Idle, velocity: 0 }
      | WheelZooming(_) =>
          if (echo) { preview: preview, gesture: gesture, velocity: 0 }
          else { preview: target, gesture: Idle, velocity: 0 }
      | Settling(_) => { preview: target, gesture: Idle, velocity: 0 }
    }
    // An explicit jump during a live gesture forgets older in-flight previews.
    val nextEmitted = if (isLive(gesture) and not(echo)) Set() else emitted
    val stopped = isLive(gesture) and res.gesture == Idle
    all {
      policy' = policy,
      committed' = v,
      preview' = res.preview,
      gesture' = res.gesture,
      velocity' = res.velocity,
      emitted' = if (res.gesture == Idle) Set() else nextEmitted,
      lastCommit' = Committed({
        echo: echo,
        gestureBefore: gesture,
        previewBefore: preview,
        previewAfter: res.preview,
      }),
      lastViewportEvent' =
        if (stopped) ViewportChange({ phase: PhaseEnd, vp: res.preview }) else lastViewportEvent,
      keepBuffers,
      keepInput,
      keepCache,
    }
  }

  /// `Scene::sync_completed()`: a wire sync that did not change `canvas-viewport`.
  /// After `end` / `cancel`, the `RECONCILE_SYNCS`-th such sync reconciles the
  /// preview to the committed viewport.
  action sync: bool = all {
    match gesture {
      | Settling(n) =>
          if (n + 1 >= RECONCILE_SYNCS)
            setViewport(committed, clampVp(policy, committed), Idle, 0, emitted, lastViewportEvent)
          else
            setViewport(committed, preview, Settling(n + 1), velocity, emitted, lastViewportEvent)
      | Idle => keepViewport
      | Active => keepViewport
      | Coasting => keepViewport
      | WheelZooming(_) => keepViewport
    },
    keepBuffers,
    keepInput,
    keepCache,
  }

  // --- 4d. World-layer raster cache --------------------------------------------

  /// Painting a canvas with `canvas-cache: auto`: composite the
  /// cached world-layer `Pixmap` when usable (`Op::LayerCacheHit`), otherwise
  /// re-rasterize and refresh the key (`Op::LayerCacheMiss`).
  action paint: bool = all {
    val cur = {
      contentRev: contentRev, level: preview.level, tx: preview.tx,
      size: surface.size, dpi: surface.dpi, mixedClips: surface.mixedClips,
    }
    val live = isLive(gesture)
    val hit = cacheUsable(cache, cur, live)
    all {
      surface' = surface,
      cache' = if (hit) cache else Cached(cur),
      cacheHits' = if (hit) cacheHits + 1 else cacheHits,
      cacheMisses' = if (hit) cacheMisses else cacheMisses + 1,
      lastPaint' = Painted({ composited: hit, cached: cache, current: cur, live: live }),
      keepBuffers,
      keepInput,
      keepViewport,
    }
  }

  /// `Scene::layout(width, height, dpi_scale)` (layout size or DPI change).
  action resize(sizeClass: int, dpi: int): bool = all {
    sizeClass.in(SIZES),
    dpi.in(DPIS),
    sizeClass != surface.size or dpi != surface.dpi,
    surface' = { ...surface, size: sizeClass, dpi: dpi },
    cache' = cache,
    cacheHits' = cacheHits,
    cacheMisses' = cacheMisses,
    lastPaint' = lastPaint,
    keepBuffers,
    keepInput,
    keepViewport,
  }

  action toggleClips: bool = all {
    surface' = { ...surface, mixedClips: not(surface.mixedClips) },
    cache' = cache,
    cacheHits' = cacheHits,
    cacheMisses' = cacheMisses,
    lastPaint' = lastPaint,
    keepBuffers,
    keepInput,
    keepViewport,
  }

  /// Focused transitions for bounded checking without unrelated pointer and buffer actions.
  action wheelCacheInit = initWith(true, false, false)
  action wheelCacheStep: bool = any {
    wheelTick(2),
    wheelTick(-2),
    stepWheel,
    nondet limit = REST_LEVEL.to(MAX_LEVEL).oneOf()
    setZoomLimit(limit),
    setReducedMotion(true),
    toggleClips,
    paint,
    sync,
  }

  /// Top-level nondeterministic step grouped by subsystem for balanced sampling.
  action step: bool = any {
    // Buffers, layers and marks
    any {
      nondet l = LAYERS.oneOf()
      nondet s = SLOTS.oneOf()
      nondet r = REVS.oneOf()
      attachBuffer(l, s, r),
      nondet l = LAYERS.oneOf()
      removeLayer(l),
      nondet m = MARKS.oneOf()
      nondet b = Set(true, false).oneOf()
      setVisible(m, b),
      nondet m = MARKS.oneOf()
      removeMark(m),
      restyle,
    },
    // Pointer, hover, press and mark focus
    any {
      nondet p = POSITIONS.oneOf()
      pointerMove(p),
      pointerLeave,
      nondet p = POSITIONS.oneOf()
      pointerDown(p),
      nondet p = POSITIONS.oneOf()
      pointerUp(p),
      nondet m = MARKS.oneOf()
      focusMark(m),
      nondet d = Set(1, -1).oneOf()
      keyNav(d),
    },
    // Viewport gestures, inertia and reduced motion
    any {
      viewportGesture(PhaseBegin, 0, 0),
      nondet dx = TX_DELTAS.oneOf()
      nondet dl = LEVEL_DELTAS.oneOf()
      viewportGesture(PhaseUpdate, dx, dl),
      viewportGesture(PhaseEnd, 0, 0),
      viewportGesture(PhaseCancel, 0, 0),
      wheelTick(2),
      wheelTick(-2),
      stepWheel,
      nondet limit = REST_LEVEL.to(MAX_LEVEL).oneOf()
      setZoomLimit(limit),
      stepInertia,
      nondet on = Set(true, false).oneOf()
      setReducedMotion(on),
    },
    // Roc commits and wire syncs
    any {
      all {
        emitted != Set(),
        nondet v = emitted.oneOf()
        commitViewport(v),
      },
      nondet tx = COMMIT_TXS.oneOf()
      nondet lvl = COMMIT_LEVELS.oneOf()
      commitViewport({ tx: tx, level: lvl }),
      sync,
    },
    // Paint and the raster cache
    any {
      paint,
      toggleClips,
      nondet sz = SIZES.oneOf()
      nondet d = DPIS.oneOf()
      resize(sz, d),
    },
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// A buffer is applied only to a live layer with a strictly newer revision,
  /// a dropped one leaves the revision alone, and a removed layer holds no
  /// slot state (so it never resurrects).
  val invBufferRevisionsMonotonic: bool = all {
    match lastAttach {
      | NoAttach => true
      | Attached(r) =>
          if (r.applied) r.layerWasLive and r.rev > r.prevRev and r.revAfter == r.rev
          else r.revAfter == r.prevRev
    },
    LAYERS.forall(l => not(layerLive.get(l)) implies SLOTS.forall(s => lastRev.get((l, s)) == 0)),
    LAYERS.forall(l => not(layerLive.get(l)) implies
      MARKS.forall(m => MARK_LAYER.get(m) == l implies not(shown.contains(m)))),
  }

  /// After `end` / `cancel` the preview reconciles within `RECONCILE_SYNCS`
  /// syncs; at rest it equals the (clamped) committed viewport; an echoed
  /// commit never moves a live preview.
  val invViewportPreviewReconciles: bool = all {
    match gesture {
      | Settling(n) => n < RECONCILE_SYNCS
      | Idle => preview == clampVp(policy, committed) and emitted == Set()
      | Active => true
      | Coasting => true
      | WheelZooming(target) =>
          not(policy.reducedMotion) and target == clampVp(policy, target) and velocity == 0
    },
    match lastCommit {
      | NoCommit => true
      | Committed(c) => (c.echo and isLive(c.gestureBefore)) implies c.previewAfter == c.previewBefore
    },
    // Inertia never runs when disabled or under reduced motion.
    gesture == Coasting implies (policy.inertia and not(policy.reducedMotion) and velocity != 0),
  }

  /// The live preview scale is within `[min_zoom, max_zoom]`, and its pan is
  /// within the bounds when `bounds:clamp` is active.
  val invViewportClamped: bool = all {
    preview.level >= MIN_LEVEL,
    preview.level <= policy.maxLevel,
    policy.clampToWorld implies absInt(preview.tx) <= txBound(preview.level),
  }

  /// `mark-enter` / `mark-leave` strictly alternate per mark, the hover state
  /// is exactly what was emitted, a hovered mark is shown (removal or hiding
  /// emitted `mark-leave`), and outside the canvas nothing is hovered.
  val invHoverPairing: bool = all {
    not(hoverPairingViolated),
    hoverOpen == hovered,
    match hovered { | NoMark => true | SomeMark(m) => shown.contains(m) },
    pointer == Outside implies hovered == NoMark,
  }

  /// `mark-press` and `mark-click` target the mark picked under the pointer
  /// at that moment, never the (possibly stale) hover; a click is on the
  /// pressed mark.
  val invPickConsistency: bool = all {
    match lastPress {
      | NoPick => true
      | Picked(r) => r.picked == pickAt(r.pos, r.tx, r.shown) and r.emitted == r.picked
    },
    match lastClick {
      | NoPick => true
      | Picked(r) =>
          r.picked == pickAt(r.pos, r.tx, r.shown)
            and (r.emitted != NoMark implies (r.emitted == r.picked and r.emitted == r.pressTarget))
    },
  }

  /// A mixed clip or settled viewport requires the exact raster mapping.
  val invCacheValidity: bool = all {
    match lastPaint {
      | NoPaint => true
      | Painted(p) =>
          p.composited implies match p.cached {
            | NoCache => false
            | Cached(k) =>
                k.contentRev == p.current.contentRev
                  and k.size == p.current.size
                  and k.dpi == p.current.dpi
                  and k.mixedClips == p.current.mixedClips
                  and ((not(p.live) or p.current.mixedClips) implies k == p.current)
                  and absInt(k.level - p.current.level) <= 4
                  and absInt(scaleBucket(k.level) - scaleBucket(p.current.level)) <= 2
          }
    },
    match cache { | NoCache => true | Cached(k) => k.contentRev <= contentRev },
  }

  /// A focused mark exists and is shown; otherwise focus is on the canvas.
  val invMarkFocusValid: bool =
    match focusedMark {
      | NoMark => true
      | SomeMark(m) => shown.contains(m)
    }

  val wheelCacheInvariants: bool = all {
    invViewportPreviewReconciles,
    invViewportClamped,
    invCacheValidity,
  }

  /// Combined invariant checked by `quint run --invariant=allInvariants`.
  val allInvariants: bool = all {
    invBufferRevisionsMonotonic,
    wheelCacheInvariants,
    invHoverPairing,
    invPickConsistency,
    invMarkFocusValid,
  }

  // =========================================================================
  // 6. Deterministic Witness Tests (`quint test`)
  // =========================================================================

  run wheelLimitSettlementTest =
    initWith(true, false, false)
      .then(paint)
      .then(wheelTick(2))
      .expect(gesture == WheelZooming({ tx: 0, level: 4 }) and preview.level == 3)
      .then(setZoomLimit(3))
      .expect(gesture == WheelZooming(preview) and allInvariants)
      .then(paint)
      .expect(cacheHits == 1)
      .then(stepWheel)
      .expect(gesture == Settling(0) and lastViewportEvent == ViewportChange({ phase: PhaseEnd, vp: preview }))
      .then(paint)
      .expect(cacheMisses == 2 and allInvariants)
      .then(sync)
      .then(sync)
      .expect(gesture == Idle and preview == committed and allInvariants)

  run mixedClipsWheelTest =
    initWith(true, false, false)
      .then(toggleClips)
      .then(paint)
      .then(wheelTick(-2))
      .then(paint)
      .expect(cacheHits == 0 and cacheMisses == 2 and allInvariants)
      .then(setReducedMotion(true))
      .expect(gesture == Settling(0) and preview.level == 0 and allInvariants)
      .then(paint)
      .then(paint)
      .expect(cacheHits == 1 and cacheMisses == 3 and allInvariants)

  /// Pinch zoom composites the cache scaled within its bucket, inertia coasts
  /// to rest, and the first paint at rest is a crisp re-raster (cache miss).
  run pinchInertiaSettleCrispRerasterTest =
    initWith(true, true, false)
      .then(attachBuffer(1, SLOT_GEOMETRY, 1))
      .then(paint)
      .expect(cacheMisses == 1 and cache == Cached({ contentRev: 1, level: 2, tx: 0, size: 1, dpi: 1, mixedClips: false }))
      .then(viewportGesture(PhaseBegin, 0, 0))
      .then(viewportGesture(PhaseUpdate, 2, 1))
      .expect(preview == { tx: 2, level: 3 } and allInvariants)
      .then(paint)
      .expect(cacheHits == 1 and cacheMisses == 1 and allInvariants)
      .then(viewportGesture(PhaseEnd, 0, 0))
      .expect(gesture == Coasting and velocity == 2)
      .then(stepInertia)
      .expect(gesture == Coasting and preview == { tx: 3, level: 3 } and velocity == 1)
      .then(stepInertia)
      .expect(
        gesture == Settling(0)
          and lastViewportEvent == ViewportChange({ phase: PhaseEnd, vp: { tx: 3, level: 3 } })
          and allInvariants
      )
      .then(paint)
      .expect(
        cacheHits == 1
          and cacheMisses == 2
          and cache == Cached({ contentRev: 1, level: 3, tx: 3, size: 1, dpi: 1, mixedClips: false })
          and allInvariants
      )
      .then(commitViewport({ tx: 3, level: 3 }))
      .expect(gesture == Idle and preview == { tx: 3, level: 3 } and allInvariants)
      .then(paint)
      .expect(cacheHits == 2 and cacheMisses == 2 and allInvariants)

  /// Recolouring (a constant restyle or a new fill column) invalidates the
  /// cache but never re-prepares geometry.
  run recolourWithoutReprepareTest =
    initWith(false, false, false)
      .then(attachBuffer(1, SLOT_GEOMETRY, 1))
      .then(paint)
      .expect(geometryPrepares == 1 and cacheMisses == 1)
      .then(restyle)
      .then(paint)
      .expect(geometryPrepares == 1 and cacheMisses == 2 and contentRev == 2 and allInvariants)
      .then(attachBuffer(1, SLOT_FILL, 1))
      .then(paint)
      .expect(geometryPrepares == 1 and cacheMisses == 3 and contentRev == 3 and allInvariants)
      .then(paint)
      .expect(geometryPrepares == 1 and cacheMisses == 3 and cacheHits == 1 and allInvariants)

  /// Removing the hovered layer emits `mark-leave`, and a late buffer for the
  /// removed layer is dropped.
  run removeLayerWhileHoveredLeaveTest =
    initWith(false, false, false)
      .then(attachBuffer(1, SLOT_GEOMETRY, 1))
      .then(pointerMove(1))
      .expect(hovered == SomeMark(1) and lastEvents == [MarkEnter(1)])
      .then(removeLayer(1))
      .expect(
        hovered == NoMark
          and lastEvents == [MarkLeave(1)]
          and hoverOpen == NoMark
          and allInvariants
      )
      .then(attachBuffer(1, SLOT_GEOMETRY, 2))
      .expect(
        droppedBuffers == 1
          and lastRev.get((1, SLOT_GEOMETRY)) == 0
          and not(shown.contains(1))
          and allInvariants
      )

  /// A stale worker revision arriving after a newer one is dropped.
  run staleWorkerRevisionDroppedTest =
    initWith(false, false, false)
      .then(attachBuffer(2, SLOT_GEOMETRY, 3))
      .expect(lastRev.get((2, SLOT_GEOMETRY)) == 3 and geometryPrepares == 1 and contentRev == 1)
      .then(attachBuffer(2, SLOT_GEOMETRY, 2))
      .expect(
        lastRev.get((2, SLOT_GEOMETRY)) == 3
          and geometryPrepares == 1
          and contentRev == 1
          and droppedBuffers == 1
          and allInvariants
      )
      .then(attachBuffer(2, SLOT_GEOMETRY, 3))
      .expect(droppedBuffers == 2 and allInvariants)

  /// With no Roc commit, the preview reconciles to the committed viewport on
  /// the second sync after `end`.
  run previewReconcilesAfterUncommittedEndTest =
    initWith(true, false, false)
      .then(viewportGesture(PhaseBegin, 0, 0))
      .then(viewportGesture(PhaseUpdate, 1, 1))
      .then(viewportGesture(PhaseEnd, 0, 0))
      .expect(gesture == Settling(0) and preview == { tx: 1, level: 3 })
      .then(sync)
      .expect(gesture == Settling(1) and preview == { tx: 1, level: 3 } and allInvariants)
      .then(sync)
      .expect(gesture == Idle and preview == { tx: 0, level: REST_LEVEL } and allInvariants)

  /// A Roc commit echoing an older in-flight preview does not move the live
  /// preview; an explicit jump does, clamped.
  run echoCommitNoJumpTest =
    initWith(true, false, false)
      .then(viewportGesture(PhaseBegin, 0, 0))
      .then(viewportGesture(PhaseUpdate, 1, 0))
      .then(viewportGesture(PhaseUpdate, 1, 1))
      .then(commitViewport({ tx: 1, level: 2 }))
      .expect(preview == { tx: 2, level: 3 } and committed == { tx: 1, level: 2 } and allInvariants)
      .then(commitViewport({ tx: -3, level: 5 }))
      .expect(preview == { tx: -3, level: 4 } and gesture == Active and allInvariants)

  /// Hover goes stale when a mark appears on top; the press re-picks it.
  run staleHoverPressRepicksTest =
    initWith(false, false, false)
      .then(attachBuffer(1, SLOT_GEOMETRY, 1))
      .then(attachBuffer(2, SLOT_GEOMETRY, 1))
      .then(setVisible(3, false))
      .then(pointerMove(2))
      .expect(hovered == SomeMark(2))
      .then(setVisible(3, true))
      .expect(hovered == SomeMark(2) and lastEvents == [])
      .then(pointerDown(2))
      .expect(lastEvents == [MarkPress(3)] and allInvariants)
      .then(pointerUp(2))
      .expect(lastEvents == [MarkClick(3)] and allInvariants)

  /// Hiding or removing the focused mark moves focus to a shown neighbour,
  /// then back to the canvas container.
  run markFocusNeighbourTest =
    initWith(false, false, false)
      .then(attachBuffer(1, SLOT_GEOMETRY, 1))
      .then(attachBuffer(2, SLOT_GEOMETRY, 1))
      .then(keyNav(1))
      .then(keyNav(1))
      .expect(focusedMark == SomeMark(2) and lastEvents == [MarkFocus(2)])
      .then(setVisible(2, false))
      .expect(focusedMark == SomeMark(3) and lastEvents == [MarkFocus(3)] and allInvariants)
      .then(removeLayer(2))
      .expect(focusedMark == SomeMark(1) and allInvariants)
      .then(removeMark(1))
      .expect(focusedMark == NoMark and lastEvents == [] and allInvariants)
}
