# Formal Models (`models/`)

This directory holds [Quint](https://quint-lang.org/) (0.35.0) state-machine models for the Windows host's control planes: the pure crates under `host/crates/` and the code that stays in the host crate (`host/src/`).

## Role alongside `host/src/oracle/`

- `host/src/oracle/` verifies **data-plane fidelity and scaling** of concrete Rust code (wire tree, layout engine, incremental sync differential tests, work budgets).
- `models/` verifies **control-plane interleavings and lifecycle invariants** across Win32 message loops, modal loops, background worker threads, and capability handle lifetimes.

## Conventions

- One model per host subsystem: `models/<subsystem>.qnt`, with a matching module name `<subsystem>`.
- **One model, one crate.** A model of code extracted into a workspace crate (`host/crates/`) names that one crate, not a list of files, and its actions share names with the crate's public transitions. A model of code that stays in the host crate names its files.
- Anchor state variables and actions with doc comments naming the corresponding Rust symbols in the crate or in `host/src/`.
- Structure every model into six sections:
  1. **Types & Constants**: small bounded domains so simulation and bounded verification reach deep corner cases quickly.
  2. **State Variables (`var`)**: projections of host struct fields plus minimal ghost observers.
  3. **Pure Helpers (`pure val`, `pure def`, `val`)**: shared predicates and queue/collection queries.
  4. **Actions (`action`)**: `init`, parameterized transitions, and a top-level `step` grouped by subsystem (`any { uiStep, workerStep, ... }`) so rare interleavings are sampled evenly.
  5. **Safety Invariants (`val inv...` + `val allInvariants`)**: individual named invariants combined into `allInvariants`.
  6. **Witness Tests (`run ...Test = ...`)**: deterministic scenarios named with the `Test` suffix for automatic discovery by `quint test`.

## Models and crates

Each model of a pure crate is checked three ways: the model checks the design, a property test in the crate drives the Rust code with the model's action names and asserts its invariants (in `cargo test --workspace`), and `loom` checks the lock-free protocols (in `blueprint run check`). The architecture guide's "Host structure" chapter (`docs/architecture.adoc`) has the same table.

| Model | Crate | Property test | `loom` |
|---|---|---|---|
| `http_policy.qnt` | `host-policy` (`http.rs`) | `host-policy/tests/http_policy_model.rs` | none |
| `tcp_policy.qnt` | `host-policy` (`tcp.rs`) | `host-policy/tests/tcp_policy_model.rs` | none |
| `worker_scheduler.qnt` | `host-scheduler` (`scheduler.rs`) | `host-scheduler/src/wait_model.rs` | none |
| `stream_delivery.qnt` | `host-scheduler` (`stream.rs`) | `host-scheduler/src/stream_model.rs` | none |
| `host_reactor.qnt` | `host-reactor` | `host-reactor/tests/latch_model.rs` | `loom_tests` in `latch.rs` |
| `host_handles.qnt` | `host-handles` | `host-handles/tests/model.rs` | `host-handles/tests/loom.rs` |
| `scene_input.qnt` | `host-scene` | `host-scene/tests/scene_input_model.rs` | none |
| `scene_canvas.qnt` | `host-scene` (`canvas.rs`, `buffer.rs`, `viewport.rs`) | `host-scene/tests/scene_canvas_model.rs` | none |

`host-net`, `host-cmd` and `host-spec-io` have no model; they have property tests only. Every other model describes code that stays in the host crate and names its files in the inventory below. `worker_preempt.qnt` covers `preempt.rs`, which is not extracted.

## Running Quint Locally

With Quint 0.35.0 on `PATH` or `ROC_WINDOWS_QUINT` pointing to `quint.exe`, run the full suite through the Blueprint task or script:

```powershell
# Run parse, typecheck, test, and randomized simulation across all models
roc-stable scripts/models.roc --

# Filter to specific models or override simulation bounds
roc-stable scripts/models.roc -- --max-samples 5000 host_pump http_policy
```

Or invoke `quint` directly on a single model:

```powershell
# Parse, typecheck, and run deterministic witness tests
quint parse models/<model>.qnt
quint typecheck models/<model>.qnt
quint test models/<model>.qnt

# Randomized invariant checking (Rust evaluator backend)
quint run models/<model>.qnt --invariant=allInvariants --max-steps=40 --max-samples=2000

# Optional bounded symbolic verification (requires Apalache)
quint verify models/<model>.qnt --invariant=allInvariants --max-steps=12
```

### Apalache bounds for the scene models

`scene_overlay.qnt` and `scene_collections.qnt` are checked with Apalache
to the depth that finishes in about ten minutes, with invariants checked
once per step rather than after every candidate transition. Save this as
an Apalache configuration file outside the repository, for example
`apalache-after.json`:

```json
{ "checker": { "tuning": { "search.invariant.mode": "after" } } }
```

| Model | Command | Depth | Time | Peak JVM memory |
|---|---|---|---|---|
| `scene_overlay.qnt` | `quint verify models/scene_overlay.qnt --invariant=allInvariants --max-steps=7 --apalache-config=apalache-after.json` | 7 steps | 5.5 min | 0.65 GB |
| `scene_collections.qnt` | `quint verify models/scene_collections.qnt --invariant=allInvariants --max-steps=2 --apalache-config=apalache-after.json` | 2 steps | 1.3 min | 0.70 GB |

Every conjunct of `allInvariants` holds in every state up to that depth.
One step deeper does not fit: `scene_overlay.qnt` more than doubles per
step, and in `scene_collections.qnt` step 3 alone took 8.5 minutes,
then 1 to 6.5 minutes per invariant. Deeper behaviour of both models is
covered by `quint run` (40 steps, 2,000 samples) in
`scripts/models.roc`. Apalache writes its work files to `_apalache-out/`
in the current directory; delete it afterwards.

## Model Inventory

| Model | Crate or host files | Key Safety Invariants |
|---|---|---|
| `models/host_pump.qnt` | `App` pump timer, turn coalescing, deferred sync, private raster-bind drain, and modal shell dialog queue (`host/src/window/mod.rs`, `host/src/effects.rs`) | `invNoLostWakeup`, `invSingleModalDialog`, `invNoStaleCancelledDialog`, `invIdleMeansSettled`, `invStructuralNeverDeferred`, `invExitedStopsTurns` |
| `models/file_capabilities.qnt` | Scoped file/folder capability table (`MAX_HANDLES = 4096`, backed by `host-handles`), reservations, traversal/reparse rejection, folder writes, Save As TOCTOU checks, and bookmarks (`host/src/effects/{files,folders,folder_write,bookmarks,pickers}.rs`) | `invHandleCeilingRespected`, `invScopedAuthority`, `invConflictPolicyRespected`, `invDenialLeavesTargetUntouched`, `invNoStaleHandleAccess`, `invBookmarkAuthorityBounded` |
| `models/window_ownership.qnt` | `SurfaceRegistry`, managed/legacy windows, owned `Ui.dialog` owner-disable balance, `Calendar` popups, focus restoration, and `close-request` draining (`host/src/surfaces.rs`, `host/src/modal.rs`, `host/src/window/mod.rs`) | `invOwnerDisableBalanced`, `invNoOrphanedModal`, `invNoOrphanedCalendar`, `invFocusOnLiveEnabledWindow`, `invCloseRequestsValid`, `invLastWindowClosesApp` |
| `models/effect_pool.qnt` | Shared non-worker effect pool admission (`MAX_THREADS`, `WORKER_LIMIT`), queued-job cancellation, `Stop` handle abort protocol, streaming/one-shot delivery, and `raster_bridge` byte/job accounting; Roc worker jobs run on dedicated threads (`models/worker_preempt.qnt`) and `WORKER_LIVE_FACTOR` is removed (`host/src/effects.rs`, `host/src/effects/{pool,http}.rs`, `host/src/raster_bridge.rs`) | `invThreadCeilingRespected`, `invNoSlotLeak`, `invStopProtocolSafe`, `invNoStaleAnswerAfterCancel`, `invAtMostOneTerminalOutcome`, `invRasterAccountingExact` |
| `models/data_grid.qnt` | DataGrid active cell & rectangular selection, in-place editor row-identity tracking across sync mutations, queued Ctrl+V paste validation, and UIA table snapshot parity (`host/src/controls/grid.rs`, `host/src/accessibility/grid.rs`) | `invSelectionInBounds`, `invEditorOnLiveEditableCell`, `invEditorFollowsRowIdentity`, `invPasteAtomic`, `invUiaSnapshotMatchesGrid` |
| `models/surface_input.qnt` | Pointer capture (`CaptureOnPress`, `WM_CAPTURECHANGED`), `LatestMove` coalescing, zone coordinate freshness, and IME composition vs controlled `value` sync & `ApplyValue` (`host/src/surface_input.rs`, `host/src/window/input_runtime.rs`, `host/src/view/focus.rs`, `host/src/civil/edit.rs`) | `invCaptureNeverStuck`, `invCaptureTerminalProtocol`, `invCoalescingOrderAndFreshness`, `invImeCompositionSafe`, `invFocusAndRoutingValid` |
| `models/shader_worker.qnt` | Background D3D11 shader worker, monotonic Hardware → WARP → fallback → diagnostic ladder on device loss, dynamic resize/texture-swap freshness, and `shader::ready()` semantics (`host/src/shader/{native,worker,d3d}.rs`) | `invFallbackLadderMonotonic`, `invFrameFreshness`, `invReadySemantics`, `invCleanUnmountAndShutdown`, `invBoundedCoalescing` |
| `models/http_policy.qnt` | Exact `(scheme, host, port)` origin allowlist across redirects, header/body/redirect ceilings, fail-closed denial, WinHTTP child-before-parent handle closure vs `Stop`, and streaming/terminal delivery order (crate `host-policy`; its shell is `host/src/effects/http.rs`, and the origins are the grant sealed by `host/src/grants.rs`) | `invOriginAllowlistAndNoCredentialLeak`, `invCeilingsEnforced`, `invFailClosedDenial`, `invHandleLifetimeSafe`, `invStreamingAndTerminalOrder` |
| `models/worker_preempt.qnt` | Dedicated Roc worker preemption only (the scheduling half is `worker_scheduler.qnt`, here an abstract oracle for `host-scheduler` decisions): per-job arenas, cross-thread claims/upkeep, Tier-3 suspend/redirect + lock-free thread-exit handshake, tickless ticker, the wait yield (`WaitingIo`, `ReadyIo`, in-slot waits, `YieldWait`), register/yield/resume, and stop-while-waiting with the claim handed to the reaper (`host/src/effects/preempt.rs`, with `arena.rs` and `workers.rs`) | `invSafeSwitch`, `invSwitchDepthOne`, `invNothingOwnedAtSwitch`, `invArenaReleaseAndObs`, `invNoUseAfterStopAndClaimSafe`, `invAtMostOneOutcome`, `invOneAttemptInFlight`, `invNoLeakOnExit`, `invThreadLifetimeSafe`, `invProgressSafety`, `invNoLostWake`, `invOneWakePerRegistration`, `invNoResumeWithoutSlot`, `invDetachedHoldsNoSlot`, `invWaitStopClaimSafe` |
| `models/worker_scheduler.qnt` | Crate `host-scheduler`: admission; the active, waiting and ready sets; re-admission on charged; the budget and the waiting memory and count caps (in-slot waits at a cap); eviction preferring re-runnable jobs and D7 (`Interrupted`, never requeued); the ready-before-fresh quota; the W5 budget traces at the 64 MiB minimum | `invBudget`, `invWaitingCap`, `invSlots`, `invWaitingCount`, `invMarkedNeverRequeued`, `invNoWaiterStoppedForMemory`, `invEvictionPrefersRerunnable`, `invProtectedProgress`, `invReadyFifo`, `invReadyQuota`, `invNoDeadlock`, `invPlacesAgree` |
| `models/host_reactor.qnt` | Crate `host-reactor`: the register-against-wake latch (one fire per registration, stale wakes, early wakes), the deadline heap, and the ownership and cancel state of operations in flight, including the name-lookup and process-exit bridges | `invNoLostWake`, `invOneFirePerRegistration`, `invStaleWakeHarmless`, `invDeadlineHeapConsistent`, `invNoFreeBeforeCompletion`, `invNoCompletionAfterFree` |
| `models/host_handles.qnt` | Crate `host-handles`: slot states (free, live, moved, retired), the one-step drop published by its owner (past an engine batch on the page, past the answer in a job), retirement on stop by ledger and generation, transfer on crossing (move, duplicates, refused requests), and waiting at a cap | `invDestroyedOnce`, `invNoUseAfterMove`, `invStaleTokenRefused`, `invStopNeverTouchesReusedSlot`, `invNeverHalfRetired`, `invBatchRule`, `invCapCountsLiveAndRetired`, `invMovedHoldsNoResource`, `invExclusiveOneHolder`, `invCapWaitHasRetirement`, `invNoLeakAtQuiescence` |
| `models/stream_delivery.qnt` | Module `stream` of crate `host-scheduler` (`host-scheduler/src/stream.rs`; its shell is `host/src/effects/streams.rs`): a streaming task's bounded buffer of updates emitted and not yet read, the producer's wait on its latch when it is full (armed with nothing on its frame), the pump's take once every handed turn has run, keep-only-latest, the job's end after its updates, and disposal | `invBounded`, `invInOrder`, `invNoneLost`, `invEndLast`, `invNoLostWake`, `invOneWakePerWait`, `invHeldOnlyWhileWaiting`, `invNothingAfterClose` |
| `models/tcp_policy.qnt` | Crate `host-policy` (`tcp.rs`): the three TCP grant forms (`Exact`, `AnyHostOn`, `AnyEndpoint`), normalisation of the name as written (case, a trailing dot, IPv6 brackets, `localhost` only itself and never asked of DNS), and the order of a connect: context, then policy, then a slot, a lookup, a socket or the simulation; the shell is `host/src/effects/tcp/mod.rs`. Property test: `host-policy/tests/tcp_policy_model.rs` | `invAdmittedOnlyIfGranted`, `invDenialTouchesNothing`, `invContextFirst`, `invNameAsWritten`, `invCanonicalForms`, `invLocalhostIsOnlyItself`, `invFormsAdmitWhatTheyName` |
| `models/scene_input.qnt` | Crate `host-scene`: pointer capture (`CapturePolicy::OnPress`, `cancel_capture`), `LatestMove` coalescing, focus validity and Tab traversal, IME preedit-vs-controlled-sync guard (`TextEditState::sync_controlled_value`, `ime_*`), and property transition + damage tracking lifecycle (`step_transitions`, `clear_damage`). Property test: `host-scene/tests/scene_input_model.rs` | `invCaptureNeverStuck`, `invCaptureTerminalProtocol`, `invFocusValid`, `invImeCompositionSafe`, `invTransitionAndDamageValid` |
| `models/scene_canvas.qnt` | Crate `host-scene`: `prim-canvas` / `prim-layer` buffers per `(layer, slot, revision)` with stale revisions dropped by `BufferBridge`, mark visibility and removal, world-space picking with strictly paired `mark-enter` / `mark-leave`, and `mark-press` / `mark-click` re-picked at the event; the controlled viewport with its live preview, echo-safe commits, clamping, inertia and reconciliation (`viewport.rs`); keyboard and UIA mark focus; and the world-layer raster cache (`layer_cache.rs`). Property test: `host-scene/tests/scene_canvas_model.rs` | `invBufferRevisionsMonotonic`, `invViewportPreviewReconciles`, `invViewportClamped`, `invHoverPairing`, `invPickConsistency`, `invCacheValidity`, `invMarkFocusValid` |
| `models/scene_overlay.qnt` | Overlay stack above one owner window: `ScenePopup` menus, submenus, flyouts and the tooltip, and the owned modal dialog; owner disabling, Escape / outside-click / deactivation / invoke dismissal, saved-focus restoration, and pointer capture release (`host/src/scene/popup.rs`, `host/src/scene/mod.rs`; specs `docs/design/fluent/{flyout,menu,tooltip,dialog}.md`) | `invStackWellFormed`, `invModalOwnerDiscipline`, `invTooltipNonFocusable`, `invSubmenuAncestry`, `invLightDismissAtomic`, `invPointerCaptureReleased` |
| `models/scene_collections.qnt` | Virtualized list and tree views built from `prim-*` primitives: keyed items with parent links, expansion and enabled flags; the flattened visible order and its viewport slice; Single-mode keyboard navigation, expand and collapse; reorder, remove and insert; and the UIA `ExpandCollapse` / `SelectionItem` projection (`platform/FluentControls.roc`, crate `host-a11y`; specs `docs/design/fluent/{list-view,tree-view}.md`) | `invForestWellFormed`, `invNoDanglingSelection`, `invViewportBounds`, `invCollapseHidesFocusSafely`, `invUiaParity` |
