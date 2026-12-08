# Formal Models (`models/`)

This directory holds [Quint](https://quint-lang.org/) (0.35.0) state-machine models for the Windows host's control planes (`host/src/`).

## Role alongside `host/src/oracle/`

- `host/src/oracle/` verifies **data-plane fidelity and scaling** of concrete Rust code (wire tree, layout engine, incremental sync differential tests, work budgets).
- `models/` verifies **control-plane interleavings and lifecycle invariants** across Win32 message loops, modal loops, background worker threads, and capability handle lifetimes.

## Conventions

- One model per host subsystem: `models/<subsystem>.qnt`, with a matching module name `<subsystem>`.
- Anchor state variables and actions with doc comments naming the corresponding Rust symbols in `host/src/`.
- Structure every model into six sections:
  1. **Types & Constants**: small bounded domains so simulation and bounded verification reach deep corner cases quickly.
  2. **State Variables (`var`)**: projections of host struct fields plus minimal ghost observers.
  3. **Pure Helpers (`pure val`, `pure def`, `val`)**: shared predicates and queue/collection queries.
  4. **Actions (`action`)**: `init`, parameterized transitions, and a top-level `step` grouped by subsystem (`any { uiStep, workerStep, ... }`) so rare interleavings are sampled evenly.
  5. **Safety Invariants (`val inv...` + `val allInvariants`)**: individual named invariants combined into `allInvariants`.
  6. **Witness Tests (`run ...Test = ...`)**: deterministic scenarios named with the `Test` suffix for automatic discovery by `quint test`.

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

## Model Inventory

| Model | Host Subsystems | Key Safety Invariants |
|---|---|---|
| `models/host_pump.qnt` | `App` pump timer, turn coalescing, deferred sync, private raster-bind drain, and modal shell dialog queue (`host/src/window/mod.rs`, `host/src/effects.rs`) | `invNoLostWakeup`, `invSingleModalDialog`, `invNoStaleCancelledDialog`, `invIdleMeansSettled`, `invStructuralNeverDeferred`, `invExitedStopsTurns` |
| `models/file_capabilities.qnt` | Scoped file/folder capability handle table, reservations, traversal/reparse rejection, folder writes, Save As TOCTOU checks, and bookmarks (`host/src/effects/{files,folders,folder_write,bookmarks,pickers}.rs`) | `invHandleCeilingRespected`, `invScopedAuthority`, `invConflictPolicyRespected`, `invDenialLeavesTargetUntouched`, `invNoStaleHandleAccess`, `invBookmarkAuthorityBounded` |
| `models/window_ownership.qnt` | `SurfaceRegistry`, managed/legacy windows, owned `Ui.dialog` owner-disable balance, `Calendar` popups, focus restoration, and `close-request` draining (`host/src/surfaces.rs`, `host/src/modal.rs`, `host/src/window/mod.rs`) | `invOwnerDisableBalanced`, `invNoOrphanedModal`, `invNoOrphanedCalendar`, `invFocusOnLiveEnabledWindow`, `invCloseRequestsValid`, `invLastWindowClosesApp` |
| `models/effect_pool.qnt` | Shared non-worker effect pool admission (`MAX_THREADS`, `WORKER_LIMIT`), queued-job cancellation, `Stop` handle abort protocol, streaming/one-shot delivery, and `raster_bridge` byte/job accounting; Roc worker jobs run on dedicated threads (`models/worker_preempt.qnt`) and `WORKER_LIVE_FACTOR` is removed (`host/src/effects.rs`, `host/src/effects/{pool,http}.rs`, `host/src/raster_bridge.rs`) | `invThreadCeilingRespected`, `invNoSlotLeak`, `invStopProtocolSafe`, `invNoStaleAnswerAfterCancel`, `invAtMostOneTerminalOutcome`, `invRasterAccountingExact` |
| `models/data_grid.qnt` | DataGrid active cell & rectangular selection, in-place editor row-identity tracking across sync mutations, queued Ctrl+V paste validation, and UIA table snapshot parity (`host/src/controls/grid.rs`, `host/src/accessibility/grid.rs`) | `invSelectionInBounds`, `invEditorOnLiveEditableCell`, `invEditorFollowsRowIdentity`, `invPasteAtomic`, `invUiaSnapshotMatchesGrid` |
| `models/surface_input.qnt` | Pointer capture (`CaptureOnPress`, `WM_CAPTURECHANGED`), `LatestMove` coalescing, zone coordinate freshness, and IME composition vs controlled `value` sync & `ApplyValue` (`host/src/surface_input.rs`, `host/src/window/input_runtime.rs`, `host/src/view/focus.rs`, `host/src/civil/edit.rs`) | `invCaptureNeverStuck`, `invCaptureTerminalProtocol`, `invCoalescingOrderAndFreshness`, `invImeCompositionSafe`, `invFocusAndRoutingValid` |
| `models/shader_worker.qnt` | Background D3D11 shader worker, monotonic Hardware → WARP → fallback → diagnostic ladder on device loss, dynamic resize/texture-swap freshness, and `shader::ready()` semantics (`host/src/shader/{native,worker,d3d}.rs`) | `invFallbackLadderMonotonic`, `invFrameFreshness`, `invReadySemantics`, `invCleanUnmountAndShutdown`, `invBoundedCoalescing` |
| `models/http_policy.qnt` | Exact `(scheme, host, port)` origin allowlist across redirects, header/body/redirect ceilings, fail-closed denial, WinHTTP child-before-parent handle closure vs `Stop`, and streaming/terminal delivery order (`host/crates/host-policy/src/http.rs`, `host/src/effects/http.rs`, `host/src/effects.rs`; the origins are the grant sealed by `host/src/grants.rs`) | `invOriginAllowlistAndNoCredentialLeak`, `invCeilingsEnforced`, `invFailClosedDenial`, `invHandleLifetimeSafe`, `invStreamingAndTerminalOrder` |
| `models/worker_memory.qnt` | Roc worker memory budget scheduler: reservations as `max(grant, live)`, admission against a budget that shrinks on low memory, a job larger than the budget running alone, aging barriers against starvation, cancelled-but-running jobs keeping their reservation until they return, and the bounded queue answering Busy (`host/src/effects/budget.rs`, `host/src/effects/heap.rs`, `host/src/effects.rs`) | `invCountersExact`, `invPlacesAgree`, `invBudgetRespected`, `invNoDeadlock`, `invBoundedBypass` |
| `models/worker_preempt.qnt` | Dedicated Roc worker preemption, per-job arenas, cross-thread claims/upkeep, Tier-3 suspend/redirect + lock-free thread-exit handshake, tickless ticker, and gated memory scheduler with Invariant B, protected-job eviction, and cancelled-`Finish` victim ordering (`wip/worker-design.md`, `host/src/effects/{workers,preempt,arena,budget}.rs`) | `invSafeSwitch`, `invSwitchDepthOne`, `invNothingOwnedAtSwitch`, `invArenaReleaseAndObs`, `invNoUseAfterStopAndClaimSafe`, `invAtMostOneOutcome`, `invBudgetB`, `invProtectedProgress`, `invCancelledFinishNeverProtected`, `invOneAttemptInFlight`, `invNoLeakOnExit`, `invThreadLifetimeSafe`, `invProgressSafety` |
