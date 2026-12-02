// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host Direct3D 11 shader
 * worker, asset-decode lane, monotonic device fallback ladder, and UI-thread
 * surface lifecycle in:
 * - `host/src/shader/native.rs` (`NativeShaderView`, `PENDING_SUBMIT`,
 *   `RENDERER`, `Display`, `FrameSize`, `Source`, `Inputs`, `Snapshot`,
 *   `ready`, `shutdown`)
 * - `host/src/shader/worker.rs` (`Worker`, `Mailbox`, `View`, `Decode`,
 *   `Decoded`, `BackendTier`, `DeviceLadder`, `decode_loop`, `render_loop`,
 *   `apply_batch`, `publish`)
 * - `host/src/shader/d3d.rs` (`Driver`, `Gpu`, `ViewGpu`)
 * - `host/src/view/mod.rs` (`View::drop`, `Surface::poll_shaders`)
 * - `host/src/view/sync.rs` (`Surface::sync_view` -> `ShaderView::set_inputs`)
 * - `host/src/view/layout_bridge.rs` (`Surface::place` -> `ShaderView::set_size`)
 *
 * Scope & Fidelity Notes:
 * - Bounded small domains (`SURFACE_IDS = {1, 2}`, `SIZES = {1, 2}`,
 *   `TEX_VERSIONS = {1, 2}`, `PROG_VERSIONS = {1, 2}`) keep simulation and
 *   bounded verification fast while covering multi-surface interleavings,
 *   dynamic `width: Fill` resizes, texture swaps, `DXGI_ERROR_DEVICE_REMOVED`
 *   / `DXGI_ERROR_DEVICE_RESET` fallback recovery, retire/resubmit races,
 *   and worker shutdown.
 */
module shader_worker {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Bounded set of shader surface identifiers (`NEXT_SURFACE: Cell<u64>`,
  /// `host/src/shader/native.rs:22`).
  pure val SURFACE_IDS: Set[int] = Set(1, 2)

  /// Bounded valid render target dimensions (`FrameSize`, `native.rs:75-94`),
  /// representing distinct layout widths such as dynamic `width: Fill` resizes.
  pure val SIZES: Set[int] = Set(1, 2)

  /// Bounded texture asset/raster versions (`Source::Asset`, `Source::Raster`).
  pure val TEX_VERSIONS: Set[int] = Set(1, 2)

  /// Bounded shader program & uniform parameter versions (`Inputs.shader`,
  /// `Inputs.parameters`, `Inputs.sampling`).
  pure val PROG_VERSIONS: Set[int] = Set(1, 2)

  /// Primary texture input source (`enum Source`, `native.rs:103-108`).
  type SourceSpec =
    | SrcNone
    | SrcWaiting
    | SrcAsset(int)
    | SrcRaster(int)

  /// All bounded source specifications used in nondeterministic UI updates.
  pure val ALL_SOURCES: Set[SourceSpec] = Set(
    SrcNone,
    SrcWaiting,
    SrcAsset(1),
    SrcAsset(2),
    SrcRaster(1),
    SrcRaster(2)
  )

  /// Surface frame size (`NativeShaderView.size: Option<FrameSize>`).
  type SizeSpec =
    | SizeNone
    | SizeValid(int)

  /// Bound input description (`struct Inputs`, `native.rs:122-128`).
  type InputSpec = {
    prog: int,
    source: SourceSpec,
  }

  /// Last submitted `(FrameSize, Inputs)` pair (`NativeShaderView.sent`).
  type RequestSpec = {
    size: int,
    inputs: InputSpec,
  }

  /// Snapshot sent to `Worker::submit` (`struct Snapshot`, `native.rs:176-180`).
  type SnapshotSpec = {
    rev: int,
    size: int,
    inputs: InputSpec,
  }

  /// Committed display state (`enum Display`, `native.rs:190-195`).
  /// - `DispPending`: placeholder ("pending", no bitmap).
  /// - `DispRendered`: GPU-rendered frame for `(rev, size, inputs)` ("rendered").
  /// - `DispFallback`: unprocessed slot-0 texture fallback ("fallback").
  /// - `DispError`: diagnostic text placeholder ("error", no bitmap).
  type DisplayState =
    | DispPending
    | DispRendered({ rev: int, size: int, inputs: InputSpec })
    | DispFallback({ rev: int, source: SourceSpec })
    | DispError

  /// Optional wanted inputs (`NativeShaderView.wanted: Option<Inputs>`).
  type OptInputs =
    | NoInputs
    | SomeInputs(InputSpec)

  /// Optional sent request (`NativeShaderView.sent: Option<(FrameSize, Inputs)>`).
  type OptSent =
    | NoSent
    | SomeSent(RequestSpec)

  /// UI-thread state of one `NativeShaderView` (`native.rs:223-235`) plus
  /// whether its inner `Picture` currently holds a committed GDI DIB bitmap.
  type UiSurface = {
    mounted: bool,
    visible: bool,
    size: SizeSpec,
    wanted: OptInputs,
    sent: OptSent,
    revision: int,
    awaitingFrame: bool,
    stale: bool,
    display: DisplayState,
    hasBitmap: bool,
  }

  /// Monotonic Direct3D 11 device ladder tier (`DeviceLadder` / `BackendTier`,
  /// `host/src/shader/worker.rs`).
  type BackendTier =
    | TierUninit
    | TierHardware
    | TierHardwareRetried
    | TierWarp
    | TierUnavailable

  /// Decoded slot-0 texture outcome (`Option<Result<Arc<Pixels>>>`).
  type DecodeResult =
    | DecNone
    | DecOk(SourceSpec)
    | DecErr

  /// Worker-side cached decoded images (`Option<Decoded>`, `worker.rs:188`).
  type OptDecoded =
    | NoDecoded
    | SomeDecoded({ source: SourceSpec, result: DecodeResult })

  /// Worker-side in-flight decode marker (`View.preparing`, `worker.rs:187`).
  type OptPreparing =
    | NoPreparing
    | Preparing(SourceSpec)

  /// Render-thread retained per-surface state (`struct View`, `worker.rs:185-191`).
  type WorkerView = {
    wanted: SnapshotSpec,
    preparing: OptPreparing,
    images: OptDecoded,
    hasGpuResources: bool,
  }

  /// Queued decode request (`struct Decode`, `worker.rs:118-122`).
  type DecodeJob = {
    source: SourceSpec,
  }

  /// Completed decode payload (`struct Decoded`, `worker.rs:124-127`).
  type DecodedEntry = {
    source: SourceSpec,
    result: DecodeResult,
  }

  /// Published frame waiting in `Mailbox.frames` (`type Frame = (u64, Display)`).
  type FrameEntry = {
    rev: int,
    display: DisplayState,
  }

  /// Job currently being decoded by `decode_loop` outside the `Mailbox` mutex.
  type InflightDecode =
    | NoInflightDecode
    | Decoding({ id: int, source: SourceSpec })

  /// Nondeterministic outcome of a `Gpu::draw` / `View::display` attempt.
  type DrawOutcome =
    | DrawOk
    | DrawDeviceRemoved
    | DrawShaderError

  // =========================================================================
  // 2. State Variables (grounded in `native.rs`, `worker.rs`, `d3d.rs`)
  // =========================================================================

  // --- 2a. UI-Thread Surface & Registration State (`native.rs`) ------------

  /// Mounted and unmounted `NativeShaderView` instances indexed by `id`.
  var uiSurfaces: int -> UiSurface

  /// `PENDING_SUBMIT: RefCell<BTreeSet<u64>>` (`native.rs:22`): surfaces with
  /// valid `(size, wanted)` changes not yet polled into `Worker::submit`.
  var pendingSubmit: Set[int]

  /// Whether `RENDERER: RefCell<Option<Worker>>` currently holds a live `Worker`.
  var workerRunning: bool

  // --- 2b. Shared `Mailbox` State (`worker.rs:20-29`) ----------------------

  /// `Mailbox.live: BTreeMap<u64, u64>` (`id -> latest submitted revision`).
  var mailboxLive: int -> int

  /// `Mailbox.wanted: BTreeMap<u64, Snapshot>` (coalesced pending snapshots).
  var mailboxWanted: int -> SnapshotSpec

  /// `Mailbox.decode: BTreeMap<u64, Decode>` (coalesced pending asset decodes).
  var mailboxDecode: int -> DecodeJob

  /// `Mailbox.decoded: BTreeMap<u64, Decoded>` (completed decodes awaiting render).
  var mailboxDecoded: int -> DecodedEntry

  /// `Mailbox.frames: BTreeMap<u64, Frame>` (published frames awaiting UI poll).
  var mailboxFrames: int -> FrameEntry

  /// `Mailbox.ready: BTreeMap<u64, u64>` (`id -> last published revision`).
  var mailboxReady: int -> int

  /// `Mailbox.retired: BTreeSet<u64>` (surface ids retired since last render batch).
  var mailboxRetired: Set[int]

  /// `Mailbox.stop: bool` (shutdown signal set by `Worker::drop`).
  var mailboxStop: bool

  // --- 2c. Background Worker Thread State (`worker.rs`, `d3d.rs`) ----------

  /// Whether the `roc-windows-shader-assets` decode thread is still running.
  var decodeAlive: bool

  /// Job currently being decoded by `decode_loop` outside the `Mailbox` lock.
  var inflightDecode: InflightDecode

  /// Whether the `roc-windows-d3d11` render thread is still running.
  var renderAlive: bool

  /// `render_loop`'s retained `views: BTreeMap<u64, View>`.
  var workerViews: int -> WorkerView

  /// `render_loop`'s `DeviceLadder` current tier (`BackendTier`).
  var backendTier: BackendTier

  /// Remaining dirty surface ids in the current `render_loop` batch.
  var activeDirty: Set[int]

  /// Unpublished dirty surface ids queued for device-loss recovery in the
  /// current `render_loop` batch (`retry: Vec<u64>`).
  var activeRetry: Set[int]

  /// Whether the current `render_loop` pass has observed `Gpu::removed()`.
  var batchLost: bool

  // --- 2d. Ghost / Specification Observers ---------------------------------

  /// Highest `tierRank(backendTier)` reached within the current worker instance.
  var maxTierRankInWorker: int

  /// Number of `DeviceLadder::recover` iterations performed in the current batch.
  var recoveryLoopsInBatch: int

  /// Last committed revision per surface (monotonic within a mount lifetime).
  var lastCommittedRev: int -> int

  /// Ghost flag: set if a commit ever overwrote a newer revision or mismatched
  /// the revision's display payload.
  var obsoleteOverwriteDetected: bool

  /// Ghost flag: set if `publish` ever attempted to re-insert an already-ready
  /// `(id, revision)` pair into `Mailbox.frames`.
  var duplicatePublishDetected: bool

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  pure val unmountedSurface: UiSurface = {
    mounted: false,
    visible: false,
    size: SizeNone,
    wanted: NoInputs,
    sent: NoSent,
    revision: 0,
    awaitingFrame: false,
    stale: false,
    display: DispPending,
    hasBitmap: false,
  }

  /// Remove key `k` from map `m`.
  pure def removeKey(m: a -> b, k: a): a -> b =
    m.keys().exclude(Set(k)).mapBy(x => m.get(x))

  /// Restrict map `m` to keys satisfying predicate `pred`.
  pure def retainKeys(m: a -> b, pred: (a) => bool): a -> b =
    m.keys().filter(pred).mapBy(x => m.get(x))

  /// Monotonic numeric rank of a `BackendTier`.
  pure def tierRank(t: BackendTier): int =
    match t {
      | TierUninit => 0
      | TierHardware => 1
      | TierHardwareRetried => 2
      | TierWarp => 3
      | TierUnavailable => 4
    }

  /// Whether a `DisplayState` carries bitmap pixels (`Display::pixels().is_some()`).
  pure def displayHasPixels(d: DisplayState): bool =
    match d {
      | DispPending => false
      | DispRendered(_) => true
      | DispFallback(_) => true
      | DispError => false
    }

  /// Whether a `SourceSpec` carries an actual texture (asset or raster).
  pure def sourceHasTexture(src: SourceSpec): bool =
    match src {
      | SrcNone => false
      | SrcWaiting => false
      | SrcAsset(_) => true
      | SrcRaster(_) => true
    }

  /// Mirrors `NativeShaderView::needs_submit` (`host/src/shader/native.rs`).
  pure def uiNeedsSubmit(s: UiSurface): bool =
    match s.size {
      | SizeNone => false
      | SizeValid(sz) =>
        match s.wanted {
          | NoInputs => false
          | SomeInputs(inp) =>
            match s.sent {
              | NoSent => true
              | SomeSent(req) => req.size != sz or req.inputs != inp
            }
        }
    }

  /// Mirrors `NativeShaderView::matches_committed` (`host/src/shader/native.rs`).
  pure def uiMatchesCommitted(s: UiSurface): bool =
    not(s.awaitingFrame) and
      match s.size {
        | SizeNone => false
        | SizeValid(sz) =>
          match s.wanted {
            | NoInputs => false
            | SomeInputs(inp) =>
              match s.sent {
                | NoSent => false
                | SomeSent(req) => req.size == sz and req.inputs == inp
              }
          }
      }

  /// Mirrors `View::needs_images` (`host/src/shader/worker.rs:216-220`).
  pure def viewNeedsImages(v: WorkerView): bool =
    match v.images {
      | NoDecoded => true
      | SomeDecoded(dec) => dec.source != v.wanted.inputs.source
    }

  /// Initial tier chosen by `DeviceLadder::ensure` (`worker.rs`).
  pure def ensureTier(cur: BackendTier, hwOk: bool, warpOk: bool): BackendTier =
    if (cur != TierUninit) cur
    else if (hwOk) TierHardware
    else if (warpOk) TierWarp
    else TierUnavailable

  /// Next tier chosen by `DeviceLadder::recover` (`worker.rs`).
  pure def recoverTier(cur: BackendTier, hwOk: bool, warpOk: bool): BackendTier =
    match cur {
      | TierHardware =>
        if (hwOk) TierHardwareRetried
        else if (warpOk) TierWarp
        else TierUnavailable
      | TierHardwareRetried =>
        if (warpOk) TierWarp
        else TierUnavailable
      | TierWarp => TierUnavailable
      | TierUnavailable => TierUnavailable
      | TierUninit => TierUnavailable
    }

  /// Mirrors `View::display` fallback construction on failure (`worker.rs:247-278`):
  /// uses unprocessed slot-0 texture (`DispFallback`) when decoded cleanly,
  /// otherwise diagnostic placeholder (`DispError`).
  pure def failureDisplay(v: WorkerView): DisplayState =
    match v.images {
      | SomeDecoded(dec) =>
        match dec.result {
          | DecOk(src) =>
            if (sourceHasTexture(src)) DispFallback({ rev: v.wanted.rev, source: src })
            else DispError
          | DecNone => DispError
          | DecErr => DispError
        }
      | NoDecoded => DispError
    }

  /// Mirrors `Worker::idle` (`worker.rs:93-100`).
  val workerIdle: bool = and {
    mailboxFrames.keys().size() == 0,
    mailboxLive.keys().forall(id =>
      id.in(mailboxReady.keys()) and mailboxReady.get(id) == mailboxLive.get(id)
    ),
  }

  /// Mirrors `shader::ready()` (`native.rs:47-50, 64-66`).
  val isReady: bool = and {
    pendingSubmit.size() == 0,
    if (workerRunning) workerIdle else true,
  }

  /// Apply `NativeShaderView::publish` to a `UiSurface` (`native.rs:399-416`).
  /// If `dibOk == false`, simulates `Picture::update` failing and degrading
  /// to diagnostic `DispError` with no bitmap.
  pure def applyUiPublish(s: UiSurface, d: DisplayState, dibOk: bool): UiSurface = {
    val finalDisp = if (dibOk or not(displayHasPixels(d))) d else DispError
    {
      ...s,
      stale: false,
      display: finalDisp,
      hasBitmap: displayHasPixels(finalDisp),
    }
  }

  /// Check whether a committed `DisplayState` has a valid revision for `s`.
  pure def displayRev(d: DisplayState): int =
    match d {
      | DispPending => 0
      | DispRendered(r) => r.rev
      | DispFallback(f) => f.rev
      | DispError => 0
    }

  // =========================================================================
  // 4. Subsystem-Grouped Actions
  // =========================================================================

  /// Frame helper: leave all worker & mailbox state unchanged.
  action unchangedWorkerAndMailbox: bool = all {
    workerRunning' = workerRunning,
    mailboxLive' = mailboxLive,
    mailboxWanted' = mailboxWanted,
    mailboxDecode' = mailboxDecode,
    mailboxDecoded' = mailboxDecoded,
    mailboxFrames' = mailboxFrames,
    mailboxReady' = mailboxReady,
    mailboxRetired' = mailboxRetired,
    mailboxStop' = mailboxStop,
    decodeAlive' = decodeAlive,
    inflightDecode' = inflightDecode,
    renderAlive' = renderAlive,
    workerViews' = workerViews,
    backendTier' = backendTier,
    activeDirty' = activeDirty,
    activeRetry' = activeRetry,
    batchLost' = batchLost,
    maxTierRankInWorker' = maxTierRankInWorker,
    recoveryLoopsInBatch' = recoveryLoopsInBatch,
    duplicatePublishDetected' = duplicatePublishDetected,
  }

  /// Frame helper: leave UI surface & observer state unchanged.
  action unchangedUi: bool = all {
    uiSurfaces' = uiSurfaces,
    pendingSubmit' = pendingSubmit,
    lastCommittedRev' = lastCommittedRev,
    obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
  }

  /// Initial host state before any shader surface is mounted (`RENDERER = None`).
  action init: bool = all {
    uiSurfaces' = SURFACE_IDS.mapBy(_ => unmountedSurface),
    pendingSubmit' = Set(),
    workerRunning' = false,
    mailboxLive' = Map(),
    mailboxWanted' = Map(),
    mailboxDecode' = Map(),
    mailboxDecoded' = Map(),
    mailboxFrames' = Map(),
    mailboxReady' = Map(),
    mailboxRetired' = Set(),
    mailboxStop' = false,
    decodeAlive' = false,
    inflightDecode' = NoInflightDecode,
    renderAlive' = false,
    workerViews' = Map(),
    backendTier' = TierUninit,
    activeDirty' = Set(),
    activeRetry' = Set(),
    batchLost' = false,
    maxTierRankInWorker' = 0,
    recoveryLoopsInBatch' = 0,
    lastCommittedRev' = SURFACE_IDS.mapBy(_ => 0),
    obsoleteOverwriteDetected' = false,
    duplicatePublishDetected' = false,
  }

  // --- 4a. UI-Thread Surface Actions (`native.rs`, `view/{mod,sync,layout_bridge}.rs`)

  /// Mount a shader surface (`NativeShaderView::attach`, `native.rs:238-268`).
  action uiMount(id: int, visible: bool): bool = all {
    id.in(SURFACE_IDS),
    not(uiSurfaces.get(id).mounted),
    not(mailboxStop),
    uiSurfaces' = uiSurfaces.put(id, {
      ...unmountedSurface,
      mounted: true,
      visible: visible,
    }),
    lastCommittedRev' = lastCommittedRev.put(id, 0),
    pendingSubmit' = pendingSubmit,
    obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
    unchangedWorkerAndMailbox,
  }

  /// Update shader inputs (`NativeShaderView::set_inputs`, `native.rs:272-292`).
  /// Texture swaps keep the prior bitmap on screen while marking `stale = true`;
  /// when no bitmap is committed, clears `sent`, retires in-flight work, and
  /// publishes `DispPending`. Reverting back to committed inputs clears `stale`.
  action uiSetInputs(id: int, prog: int, src: SourceSpec): bool = all {
    id.in(SURFACE_IDS),
    prog.in(PROG_VERSIONS),
    src.in(ALL_SOURCES),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    val nextInputs: InputSpec = { prog: prog, source: src }
    val sourcesChanged = match s.wanted {
      | NoInputs => false
      | SomeInputs(prev) => prev.source != src
    }
    val wipeToPending = sourcesChanged and not(displayHasPixels(s.display))
    val didRetire = wipeToPending and s.sent != NoSent
    val s1 = {
      ...s,
      wanted: SomeInputs(nextInputs),
      stale: if (sourcesChanged and displayHasPixels(s.display)) true else if (wipeToPending) false else s.stale,
      sent: if (wipeToPending) NoSent else s.sent,
      awaitingFrame: if (wipeToPending) false else s.awaitingFrame,
      display: if (wipeToPending) DispPending else s.display,
      hasBitmap: if (wipeToPending) false else s.hasBitmap,
    }
    val s2 = if (uiMatchesCommitted(s1)) { ...s1, stale: false } else s1
    val needs = uiNeedsSubmit(s2)
    val inLive = workerRunning and id.in(mailboxLive.keys())
    val retireNow = didRetire and inLive
    all {
      uiSurfaces' = uiSurfaces.put(id, s2),
      pendingSubmit' = if (needs) pendingSubmit.union(Set(id)) else pendingSubmit.exclude(Set(id)),
      mailboxLive' = if (retireNow) removeKey(mailboxLive, id) else mailboxLive,
      mailboxWanted' = if (retireNow) removeKey(mailboxWanted, id) else mailboxWanted,
      mailboxDecode' = if (retireNow) removeKey(mailboxDecode, id) else mailboxDecode,
      mailboxDecoded' = if (retireNow) removeKey(mailboxDecoded, id) else mailboxDecoded,
      mailboxReady' = if (retireNow) removeKey(mailboxReady, id) else mailboxReady,
      mailboxFrames' = if (retireNow) removeKey(mailboxFrames, id) else mailboxFrames,
      mailboxRetired' = if (retireNow) mailboxRetired.union(Set(id)) else mailboxRetired,
      workerRunning' = workerRunning,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      workerViews' = workerViews,
      backendTier' = backendTier,
      activeDirty' = activeDirty,
      activeRetry' = activeRetry,
      batchLost' = batchLost,
      maxTierRankInWorker' = maxTierRankInWorker,
      recoveryLoopsInBatch' = recoveryLoopsInBatch,
      lastCommittedRev' = lastCommittedRev,
      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
      duplicatePublishDetected' = duplicatePublishDetected,
    },
  }

  /// Resize a shader surface to a valid size (e.g. dynamic `width: Fill`
  /// layout pass -> `NativeShaderView::set_size`, `native.rs:304-314`).
  action uiSetSizeValid(id: int, sz: int): bool = all {
    id.in(SURFACE_IDS),
    sz.in(SIZES),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    val s1 = { ...s, size: SizeValid(sz) }
    val s2 = if (uiMatchesCommitted(s1)) { ...s1, stale: false } else s1
    val needs = uiNeedsSubmit(s2)
    all {
      uiSurfaces' = uiSurfaces.put(id, s2),
      pendingSubmit' = if (needs) pendingSubmit.union(Set(id)) else pendingSubmit.exclude(Set(id)),
      lastCommittedRev' = lastCommittedRev,
      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
      unchangedWorkerAndMailbox,
    },
  }

  /// Resize a shader surface to zero dimensions (`width == 0 || height == 0`,
  /// `native.rs:305-313`). Clears `size`, retires any submitted request, and
  /// removes `id` from `PENDING_SUBMIT`.
  action uiSetSizeZero(id: int): bool = all {
    id.in(SURFACE_IDS),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    val retireNow = s.sent != NoSent and workerRunning and id.in(mailboxLive.keys())
    val s1 = { ...s, size: SizeNone, sent: NoSent, awaitingFrame: false }
    all {
      uiSurfaces' = uiSurfaces.put(id, s1),
      pendingSubmit' = pendingSubmit.exclude(Set(id)),
      mailboxLive' = if (retireNow) removeKey(mailboxLive, id) else mailboxLive,
      mailboxWanted' = if (retireNow) removeKey(mailboxWanted, id) else mailboxWanted,
      mailboxDecode' = if (retireNow) removeKey(mailboxDecode, id) else mailboxDecode,
      mailboxDecoded' = if (retireNow) removeKey(mailboxDecoded, id) else mailboxDecoded,
      mailboxReady' = if (retireNow) removeKey(mailboxReady, id) else mailboxReady,
      mailboxFrames' = if (retireNow) removeKey(mailboxFrames, id) else mailboxFrames,
      mailboxRetired' = if (retireNow) mailboxRetired.union(Set(id)) else mailboxRetired,
      workerRunning' = workerRunning,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      workerViews' = workerViews,
      backendTier' = backendTier,
      activeDirty' = activeDirty,
      activeRetry' = activeRetry,
      batchLost' = batchLost,
      maxTierRankInWorker' = maxTierRankInWorker,
      recoveryLoopsInBatch' = recoveryLoopsInBatch,
      lastCommittedRev' = lastCommittedRev,
      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
      duplicatePublishDetected' = duplicatePublishDetected,
    },
  }

  /// Resize a shader surface to invalid dimensions (negative or >4096px / >8Mi px,
  /// `FrameSize::checked` -> `Err`, `native.rs:315-323`). Immediately retires any
  /// submitted request, clears `sent`, and publishes diagnostic `DispError`.
  action uiSetSizeInvalid(id: int): bool = all {
    id.in(SURFACE_IDS),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    val retireNow = s.sent != NoSent and workerRunning and id.in(mailboxLive.keys())
    val s1 = {
      ...applyUiPublish(s, DispError, true),
      size: SizeNone,
      sent: NoSent,
      awaitingFrame: false,
    }
    all {
      uiSurfaces' = uiSurfaces.put(id, s1),
      pendingSubmit' = pendingSubmit.exclude(Set(id)),
      mailboxLive' = if (retireNow) removeKey(mailboxLive, id) else mailboxLive,
      mailboxWanted' = if (retireNow) removeKey(mailboxWanted, id) else mailboxWanted,
      mailboxDecode' = if (retireNow) removeKey(mailboxDecode, id) else mailboxDecode,
      mailboxDecoded' = if (retireNow) removeKey(mailboxDecoded, id) else mailboxDecoded,
      mailboxReady' = if (retireNow) removeKey(mailboxReady, id) else mailboxReady,
      mailboxFrames' = if (retireNow) removeKey(mailboxFrames, id) else mailboxFrames,
      mailboxRetired' = if (retireNow) mailboxRetired.union(Set(id)) else mailboxRetired,
      workerRunning' = workerRunning,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      workerViews' = workerViews,
      backendTier' = backendTier,
      activeDirty' = activeDirty,
      activeRetry' = activeRetry,
      batchLost' = batchLost,
      maxTierRankInWorker' = maxTierRankInWorker,
      recoveryLoopsInBatch' = recoveryLoopsInBatch,
      lastCommittedRev' = lastCommittedRev,
      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
      duplicatePublishDetected' = duplicatePublishDetected,
    },
  }

  /// Window visibility / iconic toggle (`IsWindowVisible` / `IsIconic`).
  action uiSetVisible(id: int, visible: bool): bool = all {
    id.in(SURFACE_IDS),
    uiSurfaces.get(id).mounted,
    uiSurfaces.get(id).visible != visible,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    uiSurfaces' = uiSurfaces.put(id, { ...s, visible: visible }),
    pendingSubmit' = pendingSubmit,
    lastCommittedRev' = lastCommittedRev,
    obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
    unchangedWorkerAndMailbox,
  }

  /// UI pump tick polling one mounted shader surface (`NativeShaderView::poll`,
  /// `native.rs:326-378`):
  /// - Clears `id` from `PENDING_SUBMIT`.
  /// - Retires `id` if hidden or unsized.
  /// - Lazily starts `Worker` and submits coalesced `Snapshot` if `needs_submit`
  ///   (handling OS thread-start failure via diagnostic `DispError`).
  /// - Consumes a matching published frame from `Mailbox.frames` if `awaitingFrame`.
  action uiPoll(id: int, workerStartOk: bool, dibOk: bool): bool = all {
    id.in(SURFACE_IDS),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val s = uiSurfaces.get(id)
    val nextPending = pendingSubmit.exclude(Set(id))
    if (not(s.visible) or s.size == SizeNone) {
      val retireNow = s.sent != NoSent and workerRunning and id.in(mailboxLive.keys())
      val s1 = if (s.sent != NoSent) { ...s, sent: NoSent, awaitingFrame: false } else s
      all {
        uiSurfaces' = uiSurfaces.put(id, s1),
        pendingSubmit' = nextPending,
        mailboxLive' = if (retireNow) removeKey(mailboxLive, id) else mailboxLive,
        mailboxWanted' = if (retireNow) removeKey(mailboxWanted, id) else mailboxWanted,
        mailboxDecode' = if (retireNow) removeKey(mailboxDecode, id) else mailboxDecode,
        mailboxDecoded' = if (retireNow) removeKey(mailboxDecoded, id) else mailboxDecoded,
        mailboxReady' = if (retireNow) removeKey(mailboxReady, id) else mailboxReady,
        mailboxFrames' = if (retireNow) removeKey(mailboxFrames, id) else mailboxFrames,
        mailboxRetired' = if (retireNow) mailboxRetired.union(Set(id)) else mailboxRetired,
        workerRunning' = workerRunning,
        mailboxStop' = mailboxStop,
        decodeAlive' = decodeAlive,
        inflightDecode' = inflightDecode,
        renderAlive' = renderAlive,
        workerViews' = workerViews,
        backendTier' = backendTier,
        activeDirty' = activeDirty,
        activeRetry' = activeRetry,
        batchLost' = batchLost,
        maxTierRankInWorker' = maxTierRankInWorker,
        recoveryLoopsInBatch' = recoveryLoopsInBatch,
        lastCommittedRev' = lastCommittedRev,
        obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
        duplicatePublishDetected' = duplicatePublishDetected,
      }
    } else {
      match s.size {
        | SizeNone => all {
            false,
            unchangedUi,
            unchangedWorkerAndMailbox,
          }
        | SizeValid(sz) =>
          match s.wanted {
            | NoInputs => all {
                pendingSubmit' = nextPending,
                uiSurfaces' = uiSurfaces,
                lastCommittedRev' = lastCommittedRev,
                obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
                unchangedWorkerAndMailbox,
              }
            | SomeInputs(inp) => {
                val needs = uiNeedsSubmit(s)
                if (needs) {
                  val nextRev = s.revision + 1
                  val req: RequestSpec = { size: sz, inputs: inp }
                  val snap: SnapshotSpec = { rev: nextRev, size: sz, inputs: inp }
                  val willStart = not(workerRunning)
                  if (willStart and not(workerStartOk)) {
                    // `Worker::start()` failed: publish diagnostic error, stay idle.
                    val sFail = {
                      ...applyUiPublish(s, DispError, true),
                      revision: nextRev,
                      sent: SomeSent(req),
                      awaitingFrame: false,
                    }
                    all {
                      uiSurfaces' = uiSurfaces.put(id, sFail),
                      pendingSubmit' = nextPending,
                      lastCommittedRev' = lastCommittedRev,
                      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
                      unchangedWorkerAndMailbox,
                    }
                  } else {
                    // Start worker if needed and submit `snap` to `Mailbox`.
                    val sSub = {
                      ...s,
                      revision: nextRev,
                      sent: SomeSent(req),
                      awaitingFrame: true,
                    }
                    all {
                      uiSurfaces' = uiSurfaces.put(id, sSub),
                      pendingSubmit' = nextPending,
                      workerRunning' = true,
                      decodeAlive' = true,
                      renderAlive' = true,
                      mailboxLive' = mailboxLive.put(id, nextRev),
                      mailboxWanted' = mailboxWanted.put(id, snap),
                      mailboxFrames' = removeKey(mailboxFrames, id),
                      mailboxDecode' = mailboxDecode,
                      mailboxDecoded' = mailboxDecoded,
                      mailboxReady' = mailboxReady,
                      mailboxRetired' = mailboxRetired,
                      mailboxStop' = mailboxStop,
                      inflightDecode' = inflightDecode,
                      workerViews' = workerViews,
                      backendTier' = backendTier,
                      activeDirty' = activeDirty,
                      activeRetry' = activeRetry,
                      batchLost' = batchLost,
                      maxTierRankInWorker' = maxTierRankInWorker,
                      recoveryLoopsInBatch' = recoveryLoopsInBatch,
                      lastCommittedRev' = lastCommittedRev,
                      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
                      duplicatePublishDetected' = duplicatePublishDetected,
                    }
                  }
                } else if (s.awaitingFrame and workerRunning and id.in(mailboxFrames.keys())) {
                  val entry = mailboxFrames.get(id)
                  val matchesRev = entry.rev == s.revision
                  val badOverwrite = matchesRev and entry.rev < lastCommittedRev.get(id)
                  val sDone = if (matchesRev) {
                    {
                      ...applyUiPublish(s, entry.display, dibOk),
                      awaitingFrame: false,
                    }
                  } else s
                  all {
                    uiSurfaces' = uiSurfaces.put(id, sDone),
                    pendingSubmit' = nextPending,
                    mailboxFrames' = removeKey(mailboxFrames, id),
                    lastCommittedRev' = if (matchesRev) lastCommittedRev.put(id, entry.rev) else lastCommittedRev,
                    obsoleteOverwriteDetected' = (obsoleteOverwriteDetected or badOverwrite),
                    workerRunning' = workerRunning,
                    mailboxLive' = mailboxLive,
                    mailboxWanted' = mailboxWanted,
                    mailboxDecode' = mailboxDecode,
                    mailboxDecoded' = mailboxDecoded,
                    mailboxReady' = mailboxReady,
                    mailboxRetired' = mailboxRetired,
                    mailboxStop' = mailboxStop,
                    decodeAlive' = decodeAlive,
                    inflightDecode' = inflightDecode,
                    renderAlive' = renderAlive,
                    workerViews' = workerViews,
                    backendTier' = backendTier,
                    activeDirty' = activeDirty,
                    activeRetry' = activeRetry,
                    batchLost' = batchLost,
                    maxTierRankInWorker' = maxTierRankInWorker,
                    recoveryLoopsInBatch' = recoveryLoopsInBatch,
                    duplicatePublishDetected' = duplicatePublishDetected,
                  }
                } else {
                  all {
                    pendingSubmit' = nextPending,
                    uiSurfaces' = uiSurfaces,
                    lastCommittedRev' = lastCommittedRev,
                    obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
                    unchangedWorkerAndMailbox,
                  }
                }
              }
          }
      }
    },
  }

  /// Unmount a shader surface (`View::drop` -> `NativeShaderView::drop`,
  /// `host/src/view/mod.rs:824`, `native.rs:472-480`).
  /// Removes `id` from `PENDING_SUBMIT`, retires `id` from `Mailbox`, and
  /// releases the surface's `Picture` bitmap before destroying its HWND.
  action uiUnmount(id: int): bool = all {
    id.in(SURFACE_IDS),
    uiSurfaces.get(id).mounted,
    not(mailboxStop),
    val retireNow = workerRunning and id.in(mailboxLive.keys())
    all {
      uiSurfaces' = uiSurfaces.put(id, unmountedSurface),
      pendingSubmit' = pendingSubmit.exclude(Set(id)),
      mailboxLive' = if (retireNow) removeKey(mailboxLive, id) else mailboxLive,
      mailboxWanted' = if (retireNow) removeKey(mailboxWanted, id) else mailboxWanted,
      mailboxDecode' = if (retireNow) removeKey(mailboxDecode, id) else mailboxDecode,
      mailboxDecoded' = if (retireNow) removeKey(mailboxDecoded, id) else mailboxDecoded,
      mailboxReady' = if (retireNow) removeKey(mailboxReady, id) else mailboxReady,
      mailboxFrames' = if (retireNow) removeKey(mailboxFrames, id) else mailboxFrames,
      mailboxRetired' = if (retireNow) mailboxRetired.union(Set(id)) else mailboxRetired,
      lastCommittedRev' = lastCommittedRev.put(id, 0),
      workerRunning' = workerRunning,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      workerViews' = workerViews,
      backendTier' = backendTier,
      activeDirty' = activeDirty,
      activeRetry' = activeRetry,
      batchLost' = batchLost,
      maxTierRankInWorker' = maxTierRankInWorker,
      recoveryLoopsInBatch' = recoveryLoopsInBatch,
      obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
      duplicatePublishDetected' = duplicatePublishDetected,
    },
  }

  // --- 4b. Asset-Decode Thread Actions (`decode_loop`, `worker.rs:132-183`)

  /// `decode_loop` pops one queued decode job from `Mailbox.decode` under lock
  /// and begins decoding it outside the mutex.
  action decodeStart(id: int): bool = all {
    workerRunning,
    decodeAlive,
    not(mailboxStop),
    inflightDecode == NoInflightDecode,
    id.in(mailboxDecode.keys()),
    val job = mailboxDecode.get(id)
    all {
      mailboxDecode' = removeKey(mailboxDecode, id),
      inflightDecode' = Decoding({ id: id, source: job.source }),
      workerRunning' = workerRunning,
      mailboxLive' = mailboxLive,
      mailboxWanted' = mailboxWanted,
      mailboxDecoded' = mailboxDecoded,
      mailboxFrames' = mailboxFrames,
      mailboxReady' = mailboxReady,
      mailboxRetired' = mailboxRetired,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      renderAlive' = renderAlive,
      workerViews' = workerViews,
      backendTier' = backendTier,
      activeDirty' = activeDirty,
      activeRetry' = activeRetry,
      batchLost' = batchLost,
      maxTierRankInWorker' = maxTierRankInWorker,
      recoveryLoopsInBatch' = recoveryLoopsInBatch,
      duplicatePublishDetected' = duplicatePublishDetected,
      unchangedUi,
    },
  }

  /// `decode_loop` finishes decoding `inflightDecode` and writes to
  /// `Mailbox.decoded` iff `!state.stop && state.live.contains_key(&id)`.
  action decodeFinish(decodeOk: bool): bool = all {
    workerRunning,
    decodeAlive,
    match inflightDecode {
      | NoInflightDecode => all {
          false,
          unchangedUi,
          unchangedWorkerAndMailbox,
        }
      | Decoding(job) => {
          val res: DecodeResult = match job.source {
            | SrcNone => DecNone
            | SrcWaiting => DecNone
            | SrcAsset(_) => if (decodeOk) DecOk(job.source) else DecErr
            | SrcRaster(_) => DecOk(job.source)
          }
          val deliver = not(mailboxStop) and job.id.in(mailboxLive.keys())
          val nextDecoded =
            if (deliver) mailboxDecoded.put(job.id, { source: job.source, result: res })
            else mailboxDecoded
          all {
            inflightDecode' = NoInflightDecode,
            mailboxDecoded' = nextDecoded,
            workerRunning' = workerRunning,
            mailboxLive' = mailboxLive,
            mailboxWanted' = mailboxWanted,
            mailboxDecode' = mailboxDecode,
            mailboxFrames' = mailboxFrames,
            mailboxReady' = mailboxReady,
            mailboxRetired' = mailboxRetired,
            mailboxStop' = mailboxStop,
            decodeAlive' = decodeAlive,
            renderAlive' = renderAlive,
            workerViews' = workerViews,
            backendTier' = backendTier,
            activeDirty' = activeDirty,
            activeRetry' = activeRetry,
            batchLost' = batchLost,
            maxTierRankInWorker' = maxTierRankInWorker,
            recoveryLoopsInBatch' = recoveryLoopsInBatch,
            duplicatePublishDetected' = duplicatePublishDetected,
            unchangedUi,
          }
        }
    },
  }

  // --- 4c. D3D11 Render Thread Actions (`render_loop`, `worker.rs:367-497`)

  /// `render_loop` wakes from `take_batch`, coalesces `(wanted, decoded, retired)`
  /// under the `Mailbox` lock, and runs `apply_batch` to update `workerViews`
  /// and compute `activeDirty`.
  action renderTakeBatch: bool = all {
    workerRunning,
    renderAlive,
    not(mailboxStop),
    activeDirty.size() == 0,
    activeRetry.size() == 0,
    (mailboxWanted.keys().size() > 0 or mailboxDecoded.keys().size() > 0 or mailboxRetired.size() > 0),
    val live = mailboxLive.keys()
    // First remove explicitly retired views (handles retire + immediate resubmit),
    // then retain only currently live ids.
    val viewsAfterRetire = retainKeys(
      workerViews,
      id => not(id.in(mailboxRetired)) and id.in(live)
    )
    // Apply coalesced `wanted` snapshots for live ids.
    val liveWantedIds = mailboxWanted.keys().intersect(live)
    val viewsAfterWanted = viewsAfterRetire.keys().union(liveWantedIds).mapBy(id =>
      if (id.in(liveWantedIds)) {
        val snap = mailboxWanted.get(id)
        if (id.in(viewsAfterRetire.keys())) {
          val old = viewsAfterRetire.get(id)
          { ...old, wanted: snap }
        } else {
          {
            wanted: snap,
            preparing: NoPreparing,
            images: NoDecoded,
            hasGpuResources: false,
          }
        }
      } else {
        viewsAfterRetire.get(id)
      }
    )
    // Apply `decoded` images whose sources still match `view.wanted.sources`.
    // Only mark dirty when `view.images` did not already hold matching sources.
    val matchedDecodedIds = mailboxDecoded.keys().filter(id =>
      id.in(viewsAfterWanted.keys())
      and viewsAfterWanted.get(id).wanted.inputs.source == mailboxDecoded.get(id).source
    )
    val newlyLoadedIds = matchedDecodedIds.filter(id =>
      viewNeedsImages(viewsAfterWanted.get(id))
    )
    val viewsAfterDecoded = viewsAfterWanted.keys().mapBy(id =>
      if (id.in(matchedDecodedIds)) {
        val old = viewsAfterWanted.get(id)
        val dec = mailboxDecoded.get(id)
        {
          ...old,
          images: SomeDecoded(dec),
          preparing: NoPreparing,
        }
      } else {
        viewsAfterWanted.get(id)
      }
    )
    val dirty = liveWantedIds.union(newlyLoadedIds)
    all {
      mailboxWanted' = Map(),
      mailboxDecoded' = Map(),
      mailboxRetired' = Set(),
      workerViews' = viewsAfterDecoded,
      activeDirty' = dirty,
      activeRetry' = Set(),
      batchLost' = false,
      recoveryLoopsInBatch' = 0,
      workerRunning' = workerRunning,
      mailboxLive' = mailboxLive,
      mailboxDecode' = mailboxDecode,
      mailboxFrames' = mailboxFrames,
      mailboxReady' = mailboxReady,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      backendTier' = backendTier,
      maxTierRankInWorker' = maxTierRankInWorker,
      duplicatePublishDetected' = duplicatePublishDetected,
      unchangedUi,
    },
  }

  /// `render_loop` processes one dirty surface `id` from `activeDirty`:
  /// - Skips `SrcWaiting` (waiting for `RasterBridge`).
  /// - Enqueues a decode into `Mailbox.decode` via `View::prepare` when
  ///   `viewNeedsImages(view)` holds and `view.preparing != Preparing(src)`.
  /// - Otherwise ensures a D3D11 device on `DeviceLadder` and runs `View::display`:
  ///   - If `batchLost` is already set, defers `id` to `activeRetry`.
  ///   - If `outcome == DrawDeviceRemoved` while the device is live (not `TierUnavailable`),
  ///     sets `batchLost = true` and adds `id` to `activeRetry` without publishing.
  ///   - Otherwise publishes `DispRendered` / `DispFallback` / `DispError` via
  ///     idempotent `publish(id, rev, frame)`.
  action renderProcessOne(
    id: int,
    hwCreateOk: bool,
    warpCreateOk: bool,
    outcome: DrawOutcome
  ): bool = all {
    workerRunning,
    renderAlive,
    not(mailboxStop),
    id.in(activeDirty),
    id.in(workerViews.keys()),
    val view = workerViews.get(id)
    val restDirty = activeDirty.exclude(Set(id))
    val src = view.wanted.inputs.source
    if (src == SrcWaiting) {
      all {
        activeDirty' = restDirty,
        workerRunning' = workerRunning,
        mailboxLive' = mailboxLive,
        mailboxWanted' = mailboxWanted,
        mailboxDecode' = mailboxDecode,
        mailboxDecoded' = mailboxDecoded,
        mailboxFrames' = mailboxFrames,
        mailboxReady' = mailboxReady,
        mailboxRetired' = mailboxRetired,
        mailboxStop' = mailboxStop,
        decodeAlive' = decodeAlive,
        inflightDecode' = inflightDecode,
        renderAlive' = renderAlive,
        workerViews' = workerViews,
        backendTier' = backendTier,
        activeRetry' = activeRetry,
        batchLost' = batchLost,
        maxTierRankInWorker' = maxTierRankInWorker,
        recoveryLoopsInBatch' = recoveryLoopsInBatch,
        duplicatePublishDetected' = duplicatePublishDetected,
        unchangedUi,
      }
    } else if (viewNeedsImages(view)) {
      val alreadyPrep = view.preparing == Preparing(src)
      val canQueue = not(alreadyPrep) and id.in(mailboxLive.keys())
      val nextView = if (alreadyPrep) view else { ...view, preparing: Preparing(src) }
      all {
        activeDirty' = restDirty,
        workerViews' = workerViews.put(id, nextView),
        mailboxDecode' = if (canQueue) mailboxDecode.put(id, { source: src }) else mailboxDecode,
        workerRunning' = workerRunning,
        mailboxLive' = mailboxLive,
        mailboxWanted' = mailboxWanted,
        mailboxDecoded' = mailboxDecoded,
        mailboxFrames' = mailboxFrames,
        mailboxReady' = mailboxReady,
        mailboxRetired' = mailboxRetired,
        mailboxStop' = mailboxStop,
        decodeAlive' = decodeAlive,
        inflightDecode' = inflightDecode,
        renderAlive' = renderAlive,
        backendTier' = backendTier,
        activeRetry' = activeRetry,
        batchLost' = batchLost,
        maxTierRankInWorker' = maxTierRankInWorker,
        recoveryLoopsInBatch' = recoveryLoopsInBatch,
        duplicatePublishDetected' = duplicatePublishDetected,
        unchangedUi,
      }
    } else if (batchLost) {
      all {
        activeDirty' = restDirty,
        activeRetry' = activeRetry.union(Set(id)),
        workerRunning' = workerRunning,
        mailboxLive' = mailboxLive,
        mailboxWanted' = mailboxWanted,
        mailboxDecode' = mailboxDecode,
        mailboxDecoded' = mailboxDecoded,
        mailboxFrames' = mailboxFrames,
        mailboxReady' = mailboxReady,
        mailboxRetired' = mailboxRetired,
        mailboxStop' = mailboxStop,
        decodeAlive' = decodeAlive,
        inflightDecode' = inflightDecode,
        renderAlive' = renderAlive,
        workerViews' = workerViews,
        backendTier' = backendTier,
        batchLost' = batchLost,
        maxTierRankInWorker' = maxTierRankInWorker,
        recoveryLoopsInBatch' = recoveryLoopsInBatch,
        duplicatePublishDetected' = duplicatePublishDetected,
        unchangedUi,
      }
    } else {
      val nextTier = ensureTier(backendTier, hwCreateOk, warpCreateOk)
      val nextMaxRank =
        if (tierRank(nextTier) > maxTierRankInWorker) tierRank(nextTier)
        else maxTierRankInWorker
      val deviceLive = nextTier != TierUnavailable
      val decodeErr = match view.images {
        | SomeDecoded(dec) => dec.result == DecErr
        | NoDecoded => true
      }
      if (deviceLive and not(decodeErr) and outcome == DrawDeviceRemoved) {
        // `DXGI_ERROR_DEVICE_REMOVED` / `DXGI_ERROR_DEVICE_RESET`: defer to recovery.
        all {
          activeDirty' = restDirty,
          activeRetry' = activeRetry.union(Set(id)),
          batchLost' = true,
          backendTier' = nextTier,
          maxTierRankInWorker' = nextMaxRank,
          workerRunning' = workerRunning,
          mailboxLive' = mailboxLive,
          mailboxWanted' = mailboxWanted,
          mailboxDecode' = mailboxDecode,
          mailboxDecoded' = mailboxDecoded,
          mailboxFrames' = mailboxFrames,
          mailboxReady' = mailboxReady,
          mailboxRetired' = mailboxRetired,
          mailboxStop' = mailboxStop,
          decodeAlive' = decodeAlive,
          inflightDecode' = inflightDecode,
          renderAlive' = renderAlive,
          workerViews' = workerViews,
          recoveryLoopsInBatch' = recoveryLoopsInBatch,
          duplicatePublishDetected' = duplicatePublishDetected,
          unchangedUi,
        }
      } else {
        val frameDisp: DisplayState =
          if (deviceLive and not(decodeErr) and outcome == DrawOk) {
            DispRendered({
              rev: view.wanted.rev,
              size: view.wanted.size,
              inputs: view.wanted.inputs,
            })
          } else {
            failureDisplay(view)
          }
        val rev = view.wanted.rev
        val liveMatch = id.in(mailboxLive.keys()) and mailboxLive.get(id) == rev
        val alreadyReady = id.in(mailboxReady.keys()) and mailboxReady.get(id) == rev
        val shouldPub = liveMatch and not(alreadyReady)
        val nextView = if (deviceLive) { ...view, hasGpuResources: true } else view
        all {
          activeDirty' = restDirty,
          workerViews' = workerViews.put(id, nextView),
          backendTier' = nextTier,
          maxTierRankInWorker' = nextMaxRank,
          mailboxFrames' = if (shouldPub) mailboxFrames.put(id, { rev: rev, display: frameDisp }) else mailboxFrames,
          mailboxReady' = if (shouldPub) mailboxReady.put(id, rev) else mailboxReady,
          duplicatePublishDetected' = duplicatePublishDetected,
          workerRunning' = workerRunning,
          mailboxLive' = mailboxLive,
          mailboxWanted' = mailboxWanted,
          mailboxDecode' = mailboxDecode,
          mailboxDecoded' = mailboxDecoded,
          mailboxRetired' = mailboxRetired,
          mailboxStop' = mailboxStop,
          decodeAlive' = decodeAlive,
          inflightDecode' = inflightDecode,
          renderAlive' = renderAlive,
          activeRetry' = activeRetry,
          batchLost' = batchLost,
          recoveryLoopsInBatch' = recoveryLoopsInBatch,
          unchangedUi,
        }
      }
    },
  }

  /// One recovery step in `render_loop`'s `while !retry.is_empty()` loop:
  /// clears all device-specific `ViewGpu` objects, advances `DeviceLadder`
  /// strictly monotonically via `DeviceLadder::recover`, and retries only the
  /// unpublished surfaces in `activeRetry`.
  action renderRecoverStep(hwCreateOk: bool, warpCreateOk: bool): bool = all {
    workerRunning,
    renderAlive,
    not(mailboxStop),
    activeDirty.size() == 0,
    activeRetry.size() > 0,
    val nextTier = recoverTier(backendTier, hwCreateOk, warpCreateOk)
    val nextMaxRank =
      if (tierRank(nextTier) > maxTierRankInWorker) tierRank(nextTier)
      else maxTierRankInWorker
    val resetViews = workerViews.keys().mapBy(id => {
      ...workerViews.get(id),
      hasGpuResources: false,
    })
    all {
      workerViews' = resetViews,
      backendTier' = nextTier,
      maxTierRankInWorker' = nextMaxRank,
      activeDirty' = activeRetry,
      activeRetry' = Set(),
      batchLost' = false,
      recoveryLoopsInBatch' = recoveryLoopsInBatch + 1,
      workerRunning' = workerRunning,
      mailboxLive' = mailboxLive,
      mailboxWanted' = mailboxWanted,
      mailboxDecode' = mailboxDecode,
      mailboxDecoded' = mailboxDecoded,
      mailboxFrames' = mailboxFrames,
      mailboxReady' = mailboxReady,
      mailboxRetired' = mailboxRetired,
      mailboxStop' = mailboxStop,
      decodeAlive' = decodeAlive,
      inflightDecode' = inflightDecode,
      renderAlive' = renderAlive,
      duplicatePublishDetected' = duplicatePublishDetected,
      unchangedUi,
    },
  }

  // --- 4d. Worker Shutdown & Thread Join (`shader::shutdown`, `Worker::drop`)

  /// Begin `shader::shutdown()` (`window/mod.rs:1889`, `native.rs:50-53`,
  /// `worker.rs:103-116`): after all surfaces are unmounted, clears
  /// `PENDING_SUBMIT` and sets `Mailbox.stop = true` to wake and join both lanes.
  action workerBeginShutdown: bool = all {
    workerRunning,
    not(mailboxStop),
    SURFACE_IDS.forall(id => not(uiSurfaces.get(id).mounted)),
    pendingSubmit' = Set(),
    mailboxStop' = true,
    uiSurfaces' = uiSurfaces,
    lastCommittedRev' = lastCommittedRev,
    obsoleteOverwriteDetected' = obsoleteOverwriteDetected,
    workerRunning' = workerRunning,
    mailboxLive' = mailboxLive,
    mailboxWanted' = mailboxWanted,
    mailboxDecode' = mailboxDecode,
    mailboxDecoded' = mailboxDecoded,
    mailboxFrames' = mailboxFrames,
    mailboxReady' = mailboxReady,
    mailboxRetired' = mailboxRetired,
    decodeAlive' = decodeAlive,
    inflightDecode' = inflightDecode,
    renderAlive' = renderAlive,
    workerViews' = workerViews,
    backendTier' = backendTier,
    activeDirty' = activeDirty,
    activeRetry' = activeRetry,
    batchLost' = batchLost,
    maxTierRankInWorker' = maxTierRankInWorker,
    recoveryLoopsInBatch' = recoveryLoopsInBatch,
    duplicatePublishDetected' = duplicatePublishDetected,
  }

  /// Decode thread observes `Mailbox.stop == true` and exits cleanly, discarding
  /// any in-flight decode result.
  action decodeThreadExit: bool = all {
    workerRunning,
    mailboxStop,
    decodeAlive,
    decodeAlive' = false,
    inflightDecode' = NoInflightDecode,
    workerRunning' = workerRunning,
    mailboxLive' = mailboxLive,
    mailboxWanted' = mailboxWanted,
    mailboxDecode' = mailboxDecode,
    mailboxDecoded' = mailboxDecoded,
    mailboxFrames' = mailboxFrames,
    mailboxReady' = mailboxReady,
    mailboxRetired' = mailboxRetired,
    mailboxStop' = mailboxStop,
    renderAlive' = renderAlive,
    workerViews' = workerViews,
    backendTier' = backendTier,
    activeDirty' = activeDirty,
    activeRetry' = activeRetry,
    batchLost' = batchLost,
    maxTierRankInWorker' = maxTierRankInWorker,
    recoveryLoopsInBatch' = recoveryLoopsInBatch,
    duplicatePublishDetected' = duplicatePublishDetected,
    unchangedUi,
  }

  /// Render thread observes `Mailbox.stop == true` and exits cleanly, dropping
  /// all `View`s, `ViewGpu`s, and the D3D11 `Gpu` device.
  action renderThreadExit: bool = all {
    workerRunning,
    mailboxStop,
    renderAlive,
    renderAlive' = false,
    workerViews' = Map(),
    backendTier' = TierUninit,
    activeDirty' = Set(),
    activeRetry' = Set(),
    batchLost' = false,
    recoveryLoopsInBatch' = 0,
    maxTierRankInWorker' = 0,
    workerRunning' = workerRunning,
    mailboxLive' = mailboxLive,
    mailboxWanted' = mailboxWanted,
    mailboxDecode' = mailboxDecode,
    mailboxDecoded' = mailboxDecoded,
    mailboxFrames' = mailboxFrames,
    mailboxReady' = mailboxReady,
    mailboxRetired' = mailboxRetired,
    mailboxStop' = mailboxStop,
    decodeAlive' = decodeAlive,
    inflightDecode' = inflightDecode,
    duplicatePublishDetected' = duplicatePublishDetected,
    unchangedUi,
  }

  /// `Worker::drop()` completes once both `render` and `decode` `JoinHandle`s
  /// have joined, releasing `Arc<Shared>` (`Mailbox`) and leaving `RENDERER = None`.
  action workerCompleteShutdown: bool = all {
    workerRunning,
    mailboxStop,
    not(decodeAlive),
    not(renderAlive),
    workerRunning' = false,
    mailboxLive' = Map(),
    mailboxWanted' = Map(),
    mailboxDecode' = Map(),
    mailboxDecoded' = Map(),
    mailboxFrames' = Map(),
    mailboxReady' = Map(),
    mailboxRetired' = Set(),
    mailboxStop' = false,
    decodeAlive' = false,
    inflightDecode' = NoInflightDecode,
    renderAlive' = false,
    workerViews' = Map(),
    backendTier' = TierUninit,
    activeDirty' = Set(),
    activeRetry' = Set(),
    batchLost' = false,
    maxTierRankInWorker' = 0,
    recoveryLoopsInBatch' = 0,
    duplicatePublishDetected' = duplicatePublishDetected,
    unchangedUi,
  }

  // --- 4e. Subsystem Step Relations ----------------------------------------

  /// UI-thread view sync, layout resize, visibility, and unmount transitions.
  action uiMutateStep: bool = any {
    {
      nondet id = SURFACE_IDS.oneOf()
      uiMount(id, true)
    },
    {
      nondet id = SURFACE_IDS.oneOf()
      nondet prog = PROG_VERSIONS.oneOf()
      nondet src = ALL_SOURCES.oneOf()
      uiSetInputs(id, prog, src)
    },
    {
      nondet id = SURFACE_IDS.oneOf()
      nondet sz = SIZES.oneOf()
      uiSetSizeValid(id, sz)
    },
    any {
      { nondet id = SURFACE_IDS.oneOf(); uiMount(id, false) },
      { nondet id = SURFACE_IDS.oneOf(); uiSetSizeZero(id) },
      { nondet id = SURFACE_IDS.oneOf(); uiSetSizeInvalid(id) },
      {
        nondet id = SURFACE_IDS.oneOf()
        nondet vis = Set(false, true).oneOf()
        uiSetVisible(id, vis)
      },
      { nondet id = SURFACE_IDS.oneOf(); uiUnmount(id) },
    },
  }

  /// UI-thread pump poll transitions (`Surface::poll_shaders` -> `NativeShaderView::poll`).
  action uiPollStep: bool = any {
    {
      nondet id = SURFACE_IDS.oneOf()
      nondet dibOk = Set(false, true).oneOf()
      uiPoll(id, true, dibOk)
    },
    {
      nondet id = SURFACE_IDS.oneOf()
      all {
        not(workerRunning),
        uiPoll(id, false, true),
      }
    },
  }

  /// Asset-decode background thread transitions.
  action decodeStep: bool = any {
    { nondet id = SURFACE_IDS.oneOf(); decodeStart(id) },
    {
      nondet ok = Set(false, true).oneOf()
      decodeFinish(ok)
    },
  }

  /// Direct3D 11 render background thread & device-loss recovery transitions.
  action renderStep: bool = any {
    renderTakeBatch,
    {
      nondet id = SURFACE_IDS.oneOf()
      nondet hwOk = Set(false, true).oneOf()
      nondet warpOk = Set(false, true).oneOf()
      nondet out = Set(DrawOk, DrawDeviceRemoved, DrawShaderError).oneOf()
      renderProcessOne(id, hwOk, warpOk, out)
    },
    {
      nondet hwOk = Set(false, true).oneOf()
      nondet warpOk = Set(false, true).oneOf()
      renderRecoverStep(hwOk, warpOk)
    },
  }

  /// Worker shutdown & thread join transitions.
  action shutdownStep: bool = any {
    workerBeginShutdown,
    decodeThreadExit,
    renderThreadExit,
    workerCompleteShutdown,
  }

  /// Top-level nondeterministic step relation balanced across subsystems.
  action step: bool = any {
    uiMutateStep,
    uiPollStep,
    decodeStep,
    renderStep,
    shutdownStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Structural and domain well-formedness.
  val invTypeOk: bool = and {
    pendingSubmit.subseteq(SURFACE_IDS),
    mailboxLive.keys().subseteq(SURFACE_IDS),
    mailboxWanted.keys().subseteq(SURFACE_IDS),
    mailboxDecode.keys().subseteq(SURFACE_IDS),
    mailboxDecoded.keys().subseteq(SURFACE_IDS),
    mailboxFrames.keys().subseteq(SURFACE_IDS),
    mailboxReady.keys().subseteq(SURFACE_IDS),
    mailboxRetired.subseteq(SURFACE_IDS),
    workerViews.keys().subseteq(SURFACE_IDS),
    activeDirty.subseteq(workerViews.keys()),
    activeRetry.subseteq(workerViews.keys()),
    activeDirty.intersect(activeRetry) == Set(),
    SURFACE_IDS.forall(id => uiSurfaces.get(id).revision >= 0),
    SURFACE_IDS.forall(id => lastCommittedRev.get(id) >= 0),
    recoveryLoopsInBatch >= 0,
  }

  /// Monotonic Direct3D 11 fallback ladder (`Hardware -> HardwareRetried ->
  /// Warp -> Unavailable`), bounded device-loss recovery, and well-defined
  /// unprocessed-texture (`DispFallback`) and diagnostic (`DispError`) states.
  val invFallbackLadderMonotonic: bool = and {
    // Tier never regresses (no Hardware <-> WARP oscillation).
    tierRank(backendTier) == maxTierRankInWorker,
    // Device-loss recovery in any single batch is strictly bounded (<= 3 steps).
    recoveryLoopsInBatch <= 3,
    // Once Unavailable, no recovery retry can remain queued.
    (backendTier == TierUnavailable and activeDirty.size() == 0) implies activeRetry.size() == 0,
    // Display & Picture bitmap states are always well-defined for every surface.
    SURFACE_IDS.forall(id => {
      val s = uiSurfaces.get(id)
      and {
        s.hasBitmap == displayHasPixels(s.display),
        match s.display {
          | DispFallback(f) => sourceHasTexture(f.source) and s.hasBitmap
          | DispError => not(s.hasBitmap)
          | DispPending => not(s.hasBitmap)
          | DispRendered(_) => s.hasBitmap
        },
      }
    }),
  }

  /// Generation & frame freshness across dynamic `width: Fill` resizes,
  /// uniform/program updates, and texture swaps:
  /// - No obsolete render ever overwrites a newer committed revision.
  /// - Every unpublished frame in `Mailbox.frames` belongs to `Mailbox.live`
  ///   and matches the surface's latest submitted revision.
  /// - A surface whose current `(size, wanted)` already matches its committed
  ///   `sent` never remains stuck in `stale == true` or `pendingSubmit`.
  /// - A committed `DispRendered` frame always matches its committed `sent`
  ///   `(size, inputs)` when not awaiting a newer frame.
  val invFrameFreshness: bool = and {
    not(obsoleteOverwriteDetected),
    mailboxFrames.keys().forall(id =>
      id.in(mailboxLive.keys()) and mailboxFrames.get(id).rev == mailboxLive.get(id)
    ),
    SURFACE_IDS.forall(id => {
      val s = uiSurfaces.get(id)
      and {
        displayRev(s.display) <= s.revision,
        uiMatchesCommitted(s) implies (not(s.stale) and not(id.in(pendingSubmit))),
        (s.mounted and not(s.awaitingFrame)) implies match s.sent {
          | NoSent => true
          | SomeSent(req) =>
            match s.display {
              | DispRendered(r) =>
                (r.rev == s.revision) implies (r.size == req.size and r.inputs == req.inputs)
              | _ => true
            }
        },
      }
    }),
  }

  /// `shader::ready()` / settled semantics:
  /// - `isReady` holds iff `pendingSubmit` is empty and (when a worker exists)
  ///   `Mailbox.frames` is empty and every live surface has `ready[id] == live[id]`.
  /// - Whenever `isReady` holds, no live submitted surface is still awaiting a
  ///   frame, stale, or stuck in `DispPending`.
  val invReadySemantics: bool = and {
    isReady implies and {
      pendingSubmit == Set(),
      mailboxFrames.keys() == Set(),
      mailboxLive.keys().forall(id => {
        val s = uiSurfaces.get(id)
        and {
          id.in(mailboxReady.keys()) and mailboxReady.get(id) == mailboxLive.get(id),
          s.mounted implies (not(s.awaitingFrame) and not(s.stale) and s.display != DispPending),
        }
      }),
    },
  }

  /// Surface unmount & worker shutdown cleanliness:
  /// - Unmounted surfaces have no bitmap and no orphaned entries in
  ///   `PENDING_SUBMIT`, `Mailbox.live`, `wanted`, `decode`, `decoded`,
  ///   `frames`, or `ready`.
  /// - Once the worker shuts down (`not(workerRunning)`), both worker threads
  ///   are exited and zero mailbox/view/device state remains.
  val invCleanUnmountAndShutdown: bool = and {
    SURFACE_IDS.forall(id =>
      not(uiSurfaces.get(id).mounted) implies and {
        not(uiSurfaces.get(id).hasBitmap),
        not(id.in(pendingSubmit)),
        not(id.in(mailboxLive.keys())),
        not(id.in(mailboxWanted.keys())),
        not(id.in(mailboxDecode.keys())),
        not(id.in(mailboxDecoded.keys())),
        not(id.in(mailboxFrames.keys())),
        not(id.in(mailboxReady.keys())),
      }
    ),
    not(workerRunning) implies and {
      not(decodeAlive),
      not(renderAlive),
      not(mailboxStop),
      inflightDecode == NoInflightDecode,
      activeDirty == Set(),
      activeRetry == Set(),
      workerViews == Map(),
      backendTier == TierUninit,
      mailboxLive == Map(),
      mailboxWanted == Map(),
      mailboxDecode == Map(),
      mailboxDecoded == Map(),
      mailboxFrames == Map(),
      mailboxReady == Map(),
      mailboxRetired == Set(),
    },
  }

  /// Bounded per-surface coalescing and at-most-once publish per revision:
  /// - Every mailbox map/set holds at most one entry per surface id (rapid
  ///   resizes and parameter/texture updates coalesce in place).
  /// - `publish` never re-populates `Mailbox.frames` for an already-ready revision.
  val invBoundedCoalescing: bool = and {
    not(duplicatePublishDetected),
    mailboxLive.keys().size() <= SURFACE_IDS.size(),
    mailboxWanted.keys().size() <= SURFACE_IDS.size(),
    mailboxDecode.keys().size() <= SURFACE_IDS.size(),
    mailboxDecoded.keys().size() <= SURFACE_IDS.size(),
    mailboxFrames.keys().size() <= SURFACE_IDS.size(),
    mailboxReady.keys().size() <= SURFACE_IDS.size(),
    mailboxRetired.size() <= SURFACE_IDS.size(),
    workerViews.keys().size() <= SURFACE_IDS.size(),
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invFallbackLadderMonotonic,
    invFrameFreshness,
    invReadySemantics,
    invCleanUnmountAndShutdown,
    invBoundedCoalescing,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/shader_worker.qnt`)
  // =========================================================================

  /// Full monotonic fallback ladder:
  /// Hardware -> DXGI_ERROR_DEVICE_REMOVED -> HardwareRetried -> removed ->
  /// WARP -> removed -> Unavailable -> unprocessed texture fallback (`DispFallback`)
  /// on surface 1 (has slot-0 asset) and diagnostic fallback (`DispError`) on
  /// surface 2 (procedural shader with `SrcNone`).
  run fallbackLadderHardwareToWarpToFallbackToErrorTest =
    init
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcAsset(1)))
      .then(uiSetSizeValid(1, 1))
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      // Surface 1 queues decode for SrcAsset(1), completes decode, enters render.
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      // Tier 1: Hardware created, draw hits DXGI_ERROR_DEVICE_REMOVED.
      .then(renderProcessOne(1, true, true, DrawDeviceRemoved))
      .expect(backendTier == TierHardware and activeRetry == Set(1) and allInvariants)
      // Recovery step 1: Hardware -> HardwareRetried; draw hits removed again.
      .then(renderRecoverStep(true, true))
      .expect(backendTier == TierHardwareRetried and recoveryLoopsInBatch == 1 and allInvariants)
      .then(renderProcessOne(1, true, true, DrawDeviceRemoved))
      // Recovery step 2: HardwareRetried -> Warp; draw hits removed again.
      .then(renderRecoverStep(true, true))
      .expect(backendTier == TierWarp and recoveryLoopsInBatch == 2 and allInvariants)
      .then(renderProcessOne(1, true, true, DrawDeviceRemoved))
      // Recovery step 3: Warp -> Unavailable -> publishes unprocessed texture fallback.
      .then(renderRecoverStep(true, true))
      .expect(backendTier == TierUnavailable and recoveryLoopsInBatch == 3 and allInvariants)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(
        uiSurfaces.get(1).display == DispFallback({ rev: 1, source: SrcAsset(1) })
        and uiSurfaces.get(1).hasBitmap
        and isReady
        and allInvariants
      )
      // Surface 2 has no slot-0 texture (`SrcNone`) -> Unavailable yields diagnostic `DispError`.
      .then(uiMount(2, true))
      .then(uiSetInputs(2, 1, SrcNone))
      .then(uiSetSizeValid(2, 1))
      .then(uiPoll(2, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(2, true, true, DrawOk))
      .then(decodeStart(2))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(2, true, true, DrawOk))
      .then(uiPoll(2, true, true))
      .expect(
        backendTier == TierUnavailable
        and uiSurfaces.get(2).display == DispError
        and not(uiSurfaces.get(2).hasBitmap)
        and isReady
        and allInvariants
      )

  /// Dynamic `width: Fill` resize + texture swap while a render is in flight:
  /// verifies stale revision rejection, coalescing, and final frame freshness
  /// matching the newest `(size = 2, prog = 2, source = SrcRaster(2))`.
  run dynamicFillResizeAndTextureSwapFreshnessTest =
    init
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcRaster(1)))
      .then(uiSetSizeValid(1, 1))
      .expect(not(isReady) and 1.in(pendingSubmit) and allInvariants)
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      // While rev 1 is about to draw, UI resizes (`width: Fill` -> size 2) and
      // swaps texture + uniform (`prog = 2, SrcRaster(2)`), then polls rev 2.
      .then(uiSetSizeValid(1, 2))
      .then(uiSetInputs(1, 2, SrcRaster(2)))
      .then(uiPoll(1, true, true))
      // Rev 1 finishes drawing on worker: `publish` drops obsolete rev 1 because live[1] == 2.
      .then(renderProcessOne(1, true, true, DrawOk))
      .expect(mailboxFrames.keys() == Set() and not(isReady) and allInvariants)
      // Worker picks up rev 2, decodes SrcRaster(2), renders size 2, and UI commits.
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(
        uiSurfaces.get(1).display == DispRendered({
          rev: 2,
          size: 2,
          inputs: { prog: 2, source: SrcRaster(2) },
        })
        and not(uiSurfaces.get(1).stale)
        and isReady
        and allInvariants
      )

  /// Retire + immediate resubmit during pending decode:
  /// surface 1 starts preparing `SrcAsset(1)`, becomes hidden (`uiPoll` retires it,
  /// clearing `Mailbox.decode` and recording `1` in `Mailbox.retired`), then
  /// becomes visible again and re-submits `SrcAsset(1)` before `render_loop` runs.
  /// Verifies `apply_batch` clears stale `View.preparing` and schedules a fresh decode.
  run retireAndResubmitDuringDecodeTest =
    init
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcAsset(1)))
      .then(uiSetSizeValid(1, 1))
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .expect(
        1.in(mailboxDecode.keys())
        and workerViews.get(1).preparing == Preparing(SrcAsset(1))
        and allInvariants
      )
      // Surface hides -> poll retires it (clears Mailbox.decode, records Mailbox.retired).
      .then(uiSetVisible(1, false))
      .then(uiPoll(1, true, true))
      .expect(
        not(1.in(mailboxDecode.keys()))
        and 1.in(mailboxRetired)
        and isReady
        and allInvariants
      )
      // Surface becomes visible again and re-submits BEFORE render_loop runs.
      .then(uiSetVisible(1, true))
      .then(uiPoll(1, true, true))
      .expect(1.in(mailboxRetired) and 1.in(mailboxLive.keys()) and not(isReady) and allInvariants)
      // render_loop processes retired + wanted -> resets View.preparing -> queues fresh decode.
      .then(renderTakeBatch)
      .expect(workerViews.get(1).preparing == NoPreparing and allInvariants)
      .then(renderProcessOne(1, true, true, DrawOk))
      .expect(1.in(mailboxDecode.keys()) and allInvariants)
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(
        uiSurfaces.get(1).display == DispRendered({
          rev: 2,
          size: 1,
          inputs: { prog: 1, source: SrcAsset(1) },
        })
        and isReady
        and allInvariants
      )

  /// Multi-surface device loss with an already-settled peer:
  /// Surface 1 renders and settles (`awaitingFrame == false`), then Surface 2
  /// triggers `DXGI_ERROR_DEVICE_REMOVED`. Recovery resets `ViewGpu` on both
  /// views but re-renders and publishes ONLY Surface 2, leaving zero stranded
  /// frames in `Mailbox.frames` so `isReady` settles cleanly.
  run multiSurfaceDeviceLossNoStrandedFrameTest =
    init
      // Surface 1 renders and settles completely.
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcNone))
      .then(uiSetSizeValid(1, 1))
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(not(uiSurfaces.get(1).awaitingFrame) and isReady and allInvariants)
      // Surface 2 mounts and triggers DXGI_ERROR_DEVICE_REMOVED during draw.
      .then(uiMount(2, true))
      .then(uiSetInputs(2, 1, SrcNone))
      .then(uiSetSizeValid(2, 1))
      .then(uiPoll(2, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(2, true, true, DrawOk))
      .then(decodeStart(2))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(2, true, true, DrawDeviceRemoved))
      // Recovery clears GPU resources on both views, retries only surface 2.
      .then(renderRecoverStep(false, true))
      .expect(
        backendTier == TierWarp
        and not(workerViews.get(1).hasGpuResources)
        and activeDirty == Set(2)
        and allInvariants
      )
      .then(renderProcessOne(2, false, true, DrawOk))
      .expect(not(1.in(mailboxFrames.keys())) and 2.in(mailboxFrames.keys()) and allInvariants)
      .then(uiPoll(2, true, true))
      .expect(
        not(uiSurfaces.get(1).awaitingFrame)
        and not(uiSurfaces.get(2).awaitingFrame)
        and isReady
        and allInvariants
      )

  /// Transient texture toggle (`A -> B -> A`) and invalid-size recovery before
  /// `poll()`: verifies `stale` clears when reverting to committed inputs and
  /// invalid size clears `sent` so returning to the prior valid size resubmits.
  run transientInputAndInvalidSizeRecoveryTest =
    init
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcAsset(1)))
      .then(uiSetSizeValid(1, 1))
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(isReady and not(uiSurfaces.get(1).stale) and allInvariants)
      // Toggle SrcAsset(1) -> SrcAsset(2) -> SrcAsset(1) before poll().
      .then(uiSetInputs(1, 1, SrcAsset(2)))
      .expect(uiSurfaces.get(1).stale and not(isReady) and allInvariants)
      .then(uiSetInputs(1, 1, SrcAsset(1)))
      .expect(not(uiSurfaces.get(1).stale) and isReady and allInvariants)
      // Invalid size publishes DispError and clears `sent`.
      .then(uiSetSizeInvalid(1))
      .expect(
        uiSurfaces.get(1).display == DispError
        and uiSurfaces.get(1).sent == NoSent
        and isReady
        and allInvariants
      )
      // Returning to size 1 before poll() marks pendingSubmit and re-renders.
      .then(uiSetSizeValid(1, 1))
      .expect(1.in(pendingSubmit) and not(isReady) and allInvariants)
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      .then(decodeFinish(true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(uiPoll(1, true, true))
      .expect(
        uiSurfaces.get(1).display == DispRendered({
          rev: 2,
          size: 1,
          inputs: { prog: 1, source: SrcAsset(1) },
        })
        and isReady
        and allInvariants
      )

  /// Mid-flight unmount and worker shutdown:
  /// unmounting a surface while decode is active drops the in-flight result
  /// cleanly, and `workerBeginShutdown` -> thread exits -> `workerCompleteShutdown`
  /// reclaims all worker views, D3D11 state, and mailbox entries.
  run unmountAndWorkerShutdownCleanupTest =
    init
      .then(uiMount(1, true))
      .then(uiSetInputs(1, 1, SrcAsset(1)))
      .then(uiSetSizeValid(1, 1))
      .then(uiPoll(1, true, true))
      .then(renderTakeBatch)
      .then(renderProcessOne(1, true, true, DrawOk))
      .then(decodeStart(1))
      // Unmount surface 1 while decode_loop is mid-decode.
      .then(uiUnmount(1))
      .expect(
        not(uiSurfaces.get(1).mounted)
        and not(1.in(mailboxLive.keys()))
        and isReady
        and allInvariants
      )
      // In-flight decode finishes for removed surface 1 -> dropped cleanly.
      .then(decodeFinish(true))
      .expect(mailboxDecoded.keys() == Set() and allInvariants)
      // Worker shuts down cleanly and joins both lanes.
      .then(workerBeginShutdown)
      .then(decodeThreadExit)
      .then(renderThreadExit)
      .then(workerCompleteShutdown)
      .expect(
        not(workerRunning)
        and workerViews == Map()
        and backendTier == TierUninit
        and isReady
        and allInvariants
      )
}
