# Check Windows host behaviour with Quint

Use [Quint](https://quint-lang.org/) 0.35.0 to explore how operations
can interleave across the window loop, dialogs and worker threads.
For example, a model can check whether a job that loses a race with a
wake-up can stay parked forever. The Rust tests in `host/src/oracle/`
check the wire tree and how the cost of edits grows.

## Run the suite

Put Quint on your path or set `ROC_WINDOWS_QUINT` to the executable.
From the repository root, run all models or name the ones to check.

```powershell
blueprint run test-models
blueprint run test-models -- --max-samples 5000 host_pump http_policy
```

For each model, `scripts/models.roc` parses and type-checks the file,
runs its witness tests, then checks `allInvariants` in random simulations.
The defaults are 2,000 samples and 40 steps. With Roc 0.1.0 on your path,
you can also run `roc scripts/models.roc --` directly.

### Replay the canvas witnesses against the host

Use `--trace-dir` to save an ITF file for each named witness. The runner
prefixes each filename with the model name. Use `--seed` to repeat a
simulation with the same Quint version, backend and sample count.

```powershell
roc scripts/models.roc -- --seed 815656 --trace-dir build/quint-traces scene_canvas grid_columns toast_timers
```

When you include `scene_canvas` with `--trace-dir`, the runner invokes
Cargo with `ROC_WINDOWS_QUINT_TRACES` set to the absolute path of that
directory. The Rust tests use Node.js to read the two canvas
witnesses and compare each host step's zoom state, events and cache counts
with Quint. Ordinary test runs check the same sequences against the
expected values in Rust.

### Check zoom, clipping and column order with Apalache

```powershell
quint verify models/scene_canvas.qnt --init=wheelCacheInit --step=wheelCacheStep --invariant=wheelCacheInvariants --max-steps=6 --apalache-config=models/apalache-after.json
quint verify models/grid_columns.qnt --init=allOrdersInit --invariant=allInvariants --max-steps=1 --apalache-config=models/apalache-after.json
```

The canvas check covers six transitions in the wheel and cache model.
The grid check starts in each of the six column orders with each of the
three editor positions. Every edit or drop must preserve the permutation
and keep the editor attached to its column key.

## Write a model

Match each `models/<subsystem>.qnt` filename to its module. Use doc comments
to tie the state and actions to Rust symbols. For a workspace crate, name
the crate and follow its public transition names. For code in `host/src/`,
name the relevant files.

| Section | What to include |
|---|---|
| Types and constants | Small bounded domains that let the simulation reach edge cases. |
| State (`var`) | Relevant host fields and only the extra observations needed to test them. |
| Helpers (`pure val`, `pure def`, `val`) | Shared predicates and collection queries. |
| Actions (`action`) | `init`, parameterized transitions and a top-level `step`. Group choices by subsystem so the simulation samples rare interleavings. |
| Safety invariants | Named `val inv...` predicates combined in `allInvariants`. |
| Witness tests | Deterministic `run ...Test = ...` scenarios. The `Test` suffix lets `quint test` find them. |

## Models and crates

Property tests exercise the Rust transitions against the model's
invariants. Run `cargo test --manifest-path host/Cargo.toml --workspace`
for the Rust tests. `blueprint run check` also runs `loom` on the
lock-free handle and reactor protocols.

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
| `grid_columns.qnt` | `FluentDataGrid.roc` | Header, editor, row and export tests in `platform/FluentDataGrid.roc` | none |
| `toast_timers.qnt` | `Dashboard.roc` | `examples/fluent/tests/specs/toast-lifetime.scm` | none |
| `scene_collections.qnt` | `host-scene` | `host-scene/tests/virtual_scroll_model.rs`, `host-scene/tests/sticky_layout_model.rs` | none |
| `scene_dnd.qnt` | `host-scene` | `host-scene/tests/drag_drop_model.rs` | none |

`host-net`, `host-cmd`, `host-desktop`, `host-a11y` and `host-spec-io`
also have Rust tests. The inventory below includes models for other
parts of the host and for Roc controls.

## Run one model directly

To check the event pump, run Quint from the repository root.

```powershell
quint parse models/host_pump.qnt
quint typecheck models/host_pump.qnt
quint test models/host_pump.qnt
quint run models/host_pump.qnt --invariant=allInvariants --max-steps=40 --max-samples=2000
```

For bounded symbolic verification with Apalache, run
`quint verify models/host_pump.qnt --invariant=allInvariants --max-steps=12`.

### Apalache bounds for the scene models

`scene_overlay.qnt` and `scene_collections.qnt` are checked with Apalache
to the depth that finishes in about ten minutes, with invariants checked
once per step. Both commands use the checked-in [Apalache configuration](apalache-after.json).

| Model | Command | Depth | Time | Peak JVM memory |
|---|---|---|---|---|
| `scene_overlay.qnt` | `quint verify models/scene_overlay.qnt --invariant=allInvariants --max-steps=7 --apalache-config=models/apalache-after.json` | 7 steps | 5.5 min | 0.65 GB |
| `scene_collections.qnt` | `quint verify models/scene_collections.qnt --invariant=allInvariants --max-steps=2 --apalache-config=models/apalache-after.json` | 2 steps | 1.3 min | 0.70 GB |

Every conjunct of `allInvariants` holds in every state up to that depth.
One step deeper does not fit: `scene_overlay.qnt` more than doubles per
step, and in `scene_collections.qnt` step 3 alone took 8.5 minutes,
then 1 to 6.5 minutes per invariant. Deeper behaviour of both models is
covered by `quint run` (40 steps, 2,000 samples) in
`scripts/models.roc`. Apalache writes its work files to `_apalache-out/`
in the current directory; delete it afterwards.

## Model inventory

| Model | Crate or host files | Key Safety Invariants |
|---|---|---|
| `models/host_pump.qnt` | `App` pump timer, turn coalescing, deferred sync, private raster-bind drain, and modal shell dialog queue (`host/src/window/mod.rs`, `host/src/effects.rs`) | `invNoLostWakeup`, `invSingleModalDialog`, `invNoStaleCancelledDialog`, `invIdleMeansSettled`, `invStructuralNeverDeferred`, `invExitedStopsTurns` |
| `models/file_capabilities.qnt` | Scoped file/folder capability table (`MAX_HANDLES = 4096`, backed by `host-handles`), reservations, traversal/reparse rejection, folder writes, Save As TOCTOU checks, and bookmarks (`host/src/effects/{files,folders,folder_write,bookmarks,pickers}.rs`) | `invHandleCeilingRespected`, `invScopedAuthority`, `invConflictPolicyRespected`, `invDenialLeavesTargetUntouched`, `invNoStaleHandleAccess`, `invBookmarkAuthorityBounded` |
| `models/window_ownership.qnt` | `SurfaceRegistry`, managed/legacy windows, owned `Ui.dialog` owner-disable balance, `Calendar` popups, focus restoration, and `close-request` draining (`host/src/surfaces.rs`, `host/src/modal.rs`, `host/src/window/mod.rs`) | `invOwnerDisableBalanced`, `invNoOrphanedModal`, `invNoOrphanedCalendar`, `invFocusOnLiveEnabledWindow`, `invCloseRequestsValid`, `invLastWindowClosesApp` |
| `models/effect_pool.qnt` | Shared non-worker effect pool admission (`MAX_THREADS`, `WORKER_LIMIT`), queued-job cancellation, `Stop` handle abort protocol, streaming/one-shot delivery, and `raster_bridge` byte/job accounting; Roc worker jobs run on dedicated threads (`models/worker_preempt.qnt`) (`host/src/effects.rs`, `host/src/effects/{pool,http}.rs`, `host/src/raster_bridge.rs`) | `invThreadCeilingRespected`, `invNoSlotLeak`, `invStopProtocolSafe`, `invNoStaleAnswerAfterCancel`, `invAtMostOneTerminalOutcome`, `invRasterAccountingExact` |
| `models/data_grid.qnt` | DataGrid active cell & rectangular selection, in-place editor row-identity tracking across sync mutations, queued Ctrl+V paste validation, and UIA table snapshot parity (`platform/FluentDataGrid.roc`, `host/crates/host-a11y/`) | `invSelectionInBounds`, `invEditorOnLiveEditableCell`, `invEditorFollowsRowIdentity`, `invPasteAtomic`, `invUiaSnapshotMatchesGrid` |
| `models/grid_columns.qnt` | `GridController.move_column` in `platform/FluentDataGrid.roc`. Drop a column before or after another while editing. Use `--init=allOrdersInit --max-steps=1` to check every three-column order and editor position. | `allInvariants` checks that each key still appears once and the editor follows its key. |
| `models/surface_input.qnt` | Pointer capture (`CaptureOnPress`, `WM_CAPTURECHANGED`), `LatestMove` coalescing, zone coordinate freshness, and IME composition vs controlled `value` sync & `ApplyValue` (`host/src/surface_input.rs`, `host/src/window/input_runtime.rs`, `host/src/view/focus.rs`, `host/crates/host-scene/src/text_edit.rs`) | `invCaptureNeverStuck`, `invCaptureTerminalProtocol`, `invCoalescingOrderAndFreshness`, `invImeCompositionSafe`, `invFocusAndRoutingValid` |
| `models/shader_worker.qnt` | Background D3D11 shader worker, monotonic Hardware → WARP → fallback → diagnostic ladder on device loss, dynamic resize/texture-swap freshness, and `shader::ready()` semantics (`host/src/shader/{native,worker,d3d}.rs`) | `invFallbackLadderMonotonic`, `invFrameFreshness`, `invReadySemantics`, `invCleanUnmountAndShutdown`, `invBoundedCoalescing` |
| `models/http_policy.qnt` | Exact `(scheme, host, port)` origin allowlist across redirects, header/body/redirect ceilings, fail-closed denial, WinHTTP child-before-parent handle closure vs `Stop`, and streaming/terminal delivery order (crate `host-policy`; its shell is `host/src/effects/http.rs`, and the origins are the grant sealed by `host/src/grants.rs`) | `invOriginAllowlistAndNoCredentialLeak`, `invCeilingsEnforced`, `invFailClosedDenial`, `invHandleLifetimeSafe`, `invStreamingAndTerminalOrder` |
| `models/worker_preempt.qnt` | Dedicated Roc worker preemption only (the scheduling half is `worker_scheduler.qnt`, here an abstract oracle for `host-scheduler` decisions): per-job arenas, cross-thread claims/upkeep, Tier-3 suspend/redirect + lock-free thread-exit handshake, tickless ticker, the wait yield (`WaitingIo`, `ReadyIo`, in-slot waits, `YieldWait`), register/yield/resume, and stop-while-waiting with the claim handed to the reaper (`host/src/effects/preempt.rs`, with `arena.rs` and `workers.rs`) | `invSafeSwitch`, `invSwitchDepthOne`, `invNothingOwnedAtSwitch`, `invArenaReleaseAndObs`, `invNoUseAfterStopAndClaimSafe`, `invAtMostOneOutcome`, `invOneAttemptInFlight`, `invNoLeakOnExit`, `invThreadLifetimeSafe`, `invProgressSafety`, `invNoLostWake`, `invOneWakePerRegistration`, `invNoResumeWithoutSlot`, `invDetachedHoldsNoSlot`, `invWaitStopClaimSafe` |
| `models/worker_scheduler.qnt` | `host-scheduler` admits jobs, tracks active, waiting and ready sets, and limits memory and slots. Eviction prefers jobs that can run again. An interrupted job stays off the queue. The model checks the ready-job quota and the 64 MiB minimum budget. | `invBudget`, `invWaitingCap`, `invSlots`, `invWaitingCount`, `invMarkedNeverRequeued`, `invNoWaiterStoppedForMemory`, `invEvictionPrefersRerunnable`, `invProtectedProgress`, `invReadyFifo`, `invReadyQuota`, `invNoDeadlock`, `invPlacesAgree` |
| `models/host_reactor.qnt` | Crate `host-reactor`: the register-against-wake latch (one fire per registration, stale wakes, early wakes), the deadline heap, and the ownership and cancel state of operations in flight, including the name-lookup and process-exit bridges | `invNoLostWake`, `invOneFirePerRegistration`, `invStaleWakeHarmless`, `invDeadlineHeapConsistent`, `invNoFreeBeforeCompletion`, `invNoCompletionAfterFree` |
| `models/host_handles.qnt` | Crate `host-handles`: slot states (free, live, moved, retired), the one-step drop published by its owner (past an engine batch on the page, past the answer in a job), retirement on stop by ledger and generation, transfer on crossing (move, duplicates, refused requests), and waiting at a cap | `invDestroyedOnce`, `invNoUseAfterMove`, `invStaleTokenRefused`, `invStopNeverTouchesReusedSlot`, `invNeverHalfRetired`, `invBatchRule`, `invCapCountsLiveAndRetired`, `invMovedHoldsNoResource`, `invExclusiveOneHolder`, `invCapWaitHasRetirement`, `invNoLeakAtQuiescence` |
| `models/stream_delivery.qnt` | Module `stream` of crate `host-scheduler` (`host-scheduler/src/stream.rs`; its shell is `host/src/effects/streams.rs`): a streaming task's bounded buffer of updates emitted and not yet read, the producer's wait on its latch when it is full (armed with nothing on its frame), the pump's take once every handed turn has run, keep-only-latest, the job's end after its updates, and disposal | `invBounded`, `invInOrder`, `invNoneLost`, `invEndLast`, `invNoLostWake`, `invOneWakePerWait`, `invHeldOnlyWhileWaiting`, `invNothingAfterClose` |
| `models/tcp_policy.qnt` | Crate `host-policy` (`tcp.rs`): the three TCP grant forms (`Exact`, `AnyHostOn`, `AnyEndpoint`), normalisation of the name as written (case, a trailing dot, IPv6 brackets, `localhost` only itself and never asked of DNS), and the order of a connect: context, then policy, then a slot, a lookup, a socket or the simulation; the shell is `host/src/effects/tcp/mod.rs`. Property test: `host-policy/tests/tcp_policy_model.rs` | `invAdmittedOnlyIfGranted`, `invDenialTouchesNothing`, `invContextFirst`, `invNameAsWritten`, `invCanonicalForms`, `invLocalhostIsOnlyItself`, `invFormsAdmitWhatTheyName` |
| `models/scene_input.qnt` | Crate `host-scene`: pointer capture (`CapturePolicy::OnPress`, `cancel_capture`), `LatestMove` coalescing, focus validity and Tab traversal, IME preedit-vs-controlled-sync guard (`TextEditState::sync_controlled_value`, `ime_*`), and property transition + damage tracking lifecycle (`step_transitions`, `clear_damage`). Property test: `host-scene/tests/scene_input_model.rs` | `invCaptureNeverStuck`, `invCaptureTerminalProtocol`, `invFocusValid`, `invImeCompositionSafe`, `invTransitionAndDamageValid` |
| `models/scene_canvas.qnt` | Crate `host-scene`: `prim-canvas` / `prim-layer` buffers per `(layer, slot, revision)` with stale revisions dropped by `BufferBridge`, mark visibility and removal, world-space picking with strictly paired `mark-enter` / `mark-leave`, and `mark-press` / `mark-click` re-picked at the event; the controlled viewport with its live preview, echo-safe commits, clamping, inertia and reconciliation (`viewport.rs`); keyboard and UIA mark focus; and the world-layer raster cache (`layer_cache.rs`). Property test: `host-scene/tests/scene_canvas_model.rs` | `invBufferRevisionsMonotonic`, `invViewportPreviewReconciles`, `invViewportClamped`, `invHoverPairing`, `invPickConsistency`, `invCacheValidity`, `invMarkFocusValid` |
| `models/scene_overlay.qnt` | Overlay stack above one owner window: `ScenePopup` menus, submenus, flyouts and the tooltip, and the owned modal dialog; owner disabling, Escape / outside-click / deactivation / invoke dismissal, saved-focus restoration, and pointer capture release (`host/src/scene/popup.rs`, `host/src/scene/mod.rs`) | `invStackWellFormed`, `invModalOwnerDiscipline`, `invTooltipNonFocusable`, `invSubmenuAncestry`, `invLightDismissAtomic`, `invPointerCaptureReleased` |
| `models/scene_dnd.qnt` | Drag thresholds, pointer capture and reordering (`host-scene`) | `invDragDropSafety` |
| `models/scene_collections.qnt` | Virtualized list and tree views built from `prim-*` primitives: keyed items with parent links, expansion and enabled flags; the flattened visible order and its viewport slice; Single-mode keyboard navigation, expand and collapse; reorder, remove and insert; and the UIA `ExpandCollapse` / `SelectionItem` projection (`platform/FluentControls.roc`, crate `host-a11y`) | `invForestWellFormed`, `invNoDanglingSelection`, `invViewportBounds`, `invCollapseHidesFocusSafely`, `invUiaParity`, `invVirtualScrollBounds`, `invStickyHitTestParity`, `invUiaVirtualParity` |
