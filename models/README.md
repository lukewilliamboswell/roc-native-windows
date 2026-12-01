# Formal Models (`models/`)

This directory holds [Quint](https://quint-lang.org/) (0.35.0) state-machine specifications for high-risk control planes in the Windows host (`host/src/`).

## Why Quint alongside `host/src/oracle/`

The repository already carries in-tree Rust oracles in `host/src/oracle/` (seeded property tests, shrinker, wire-tree reference model, layout comparison, and work-scaling checks). Those verify **data-plane fidelity and performance** of concrete Rust code.

Quint models complement them by verifying **control-plane interleavings and lifecycle protocols** across Win32 message-loop boundaries, background threads, and re-entrant modal loops:

- **Lost wakeups & timer disarms**: proving the host can never disarm its pump timer while pending work exists.
- **Coalescing & flush ordering**: proving structural/listener/reference turns never defer while non-structural batches share one native sync.
- **Re-entrancy & cancellation races**: exploring adversarial orderings of `WM_TIMER`, `DIALOG_EVENTS`, `WAKE_PUMP`, opcode 14 cancellation, and shutdown that rarely surface in deterministic unit tests.

## Directory Layout & Naming Conventions

- One model per host subsystem: `models/<subsystem>.qnt`.
- Name the top-level module `<subsystem>` (matching the filename) so `quint run` and `quint test` work without `--main`.
- Keep every state variable and action anchored with a doc comment naming the exact Rust symbol and file location it abstracts.

## Standard Module Structure

Follow the six-section structure established by `models/host_pump.qnt`:

1. **Types & Constants**: Small bounded domains (`IDLE_TICKS = 3`, `ASK_IDS = Set(1, 2, 3)`, `MAX_QUEUE = 6`) so both random simulation and bounded verification reach deep edge cases quickly.
2. **State Variables (`var`)**: Direct projections of Rust struct fields plus minimal ghost observers (`turnCount`, `flushCount`, `turnCountAtExit`, etc.) for quantitative invariants.
3. **Pure Helpers (`pure val`, `pure def`, `val`)**: Shared predicates such as `isBusy`, `hasPendingWork`, and queue filters.
4. **Actions (`action`)**:
   - `init` matching post-mount state.
   - Named, parameterized sub-actions for each protocol transition.
   - **Group `step` by subsystem** (`uiStep`, `privateDrainStep`, `workerStep`, `pollStep`, `dialogStep` inside top-level `any { ... }`) rather than a flat list of 30+ actions. Uniform branch sampling in a flat `any` starves rare sequences like an idle countdown occurring while a modal dialog is open; subsystem grouping explores them evenly.
5. **Safety Invariants (`val inv...` + `val allInvariants`)**: Individual named invariants combined into `allInvariants` so both `--invariant=allInvariants` and `--invariants invA invB` work cleanly.
6. **Witness / Reachability `run` Tests (`run ...Test = ...`)**:
   - Name every deterministic `run` test with the `Test` suffix so `quint test` discovers it automatically (Quint's default `--match` filter).
   - Pair positive witness tests with negative sanity checks (via `--observation` or temporary bug-injection probes) to verify invariants are non-vacuous.

## Running Quint Locally

Assuming Quint 0.35.0 is available as `quint` (or via its full path, e.g. `C:\Users\bosyl\Documents\Github\quint\out\quint-windows-x64\quint.exe`):

```powershell
# 1. Syntax check
quint parse models/host_pump.qnt

# 2. Type and effect check
quint typecheck models/host_pump.qnt

# 3. Deterministic witness / reachability tests
quint test models/host_pump.qnt

# 4. Randomized invariant checking (Rust evaluator backend)
quint run models/host_pump.qnt --invariant=allInvariants --max-steps=40 --max-samples=2000

# 5. Deeper simulation or targeted reachability observations
quint run models/host_pump.qnt --invariant=allInvariants --max-steps=60 --max-samples=10000
quint run models/host_pump.qnt --observation="not(pumpArmed) and not(exited)" --max-steps=40 --max-samples=2000

# 6. Optional bounded symbolic verification (requires Apalache)
quint verify models/host_pump.qnt --invariant=allInvariants --max-steps=12
```

## Model Inventory: `models/host_pump.qnt`

### Rust Symbol Mapping

| Quint symbol (`models/host_pump.qnt`) | Host Rust symbol |
|---|---|
| `coalescing`, `unsynced` | `App.coalescing`, `App.unsynced` (`host/src/window/mod.rs:100-102`) |
| `pumpArmed`, `idleTicks`, `IDLE_TICKS` | `App.pump_armed`, `App.idle_ticks`, `IDLE_TICKS` (`host/src/window/mod.rs:59,103-104`) |
| `incomingCount`, `privateCount`, `opportunity` | `App.incoming`, `App.private`, `App.opportunity` (`host/src/window/mod.rs:89-91`) |
| `activeEffects`, `completedEffects` | `Effects.flights`, `Effects.timers`, `Effects.completed` (`host/src/effects.rs:532-539`) |
| `rastersPending`, `rastersReadyToPublish` | `App.rasters` (`!rasters.ready()`, `publish_rasters`, `host/src/window/mod.rs:232-236,293`) |
| `dialogs`, `activeDialog`, `dialogMsgPending` | `App.dialogs`, `App.dialog_active`, `PostMessageW(pump, DIALOG_EVENTS)` (`host/src/window/mod.rs:83-84,854-860`) |
| `exited`, `quitPosted` | `App::exited()`, `App.quit_posted`, `App::finish_exit` (`host/src/window/mod.rs:86,695-705`) |
| `isBusy` | `App::busy` (`host/src/window/mod.rs:291-298`) |
| `applyTurnCore` | `App::apply` + `App::flush` (`host/src/window/mod.rs:315-517`) |
| `drainPrivateTurn`, `finishPrivateDrain` | `App::drain_private` / `App::deliver_private(outer = false)` (`host/src/window/mod.rs:189-209`) |
| `beginPoll`, `pollDeliver*`, `endPollCoalescing`, `finishPoll` | `App::poll`, `App::deliver_queued`, `App::settle_pump` (`host/src/window/mod.rs:211-313`) |
| `uiTurnCancelAsk`, `pollDeliverIncomingCancel` | Opcode 14 `effects.cancel(id)` + `dialogs.retain(...)` (`host/src/window/mod.rs:340-344`) |
| `openQueuedDialog`, `finishModalDialog` | `window_proc(DIALOG_EVENTS)` -> `run_queued_dialogs` (`host/src/window/mod.rs:1964,2196-2246`) |

### Audit Findings in `host/src/window/mod.rs` & `host/src/effects.rs`

Modeling `host/src/window/mod.rs` uncovered three real edge cases in the current host code. `models/host_pump.qnt` verifies the normative contract and documents these gaps explicitly:

1. **Modal dialog can open after `exited` (`host/src/window/mod.rs:2196-2213`)**:
   - `run_queued_dialogs` pops `app.dialogs.pop_front()` without checking `app.exited()`, and `finish_exit()` does not clear `self.dialogs`.
   - Removing the `exited` guard from `openQueuedDialog` in Quint produces a 5-step counterexample violating `invSingleModalDialog` and `invExitedStopsTurns`:
     1. `uiTurnQueueAskDialog(1)` pushes `AskDialog(1)` and posts `DIALOG_EVENTS`.
     2. `uiEventTurn(StructuralExit)` unmounts the last window (`exited = true`, `quitPosted = true`, `PostQuitMessage(0)`).
     3. Because `DIALOG_EVENTS` was posted before `WM_QUIT` (or when `run_queued_dialogs` loops to a second queued dialog after an earlier dialog closes), `run_queued_dialogs` pops `AskDialog(1)` and calls `dialog.run()` after `exited == true`.
   - **Recommended host fix**: check `if app.exited() { app.dialogs.clear(); app.dialog_active = false; return None; }` in `run_queued_dialogs` (and clear `self.dialogs` in `finish_exit`).

2. **Cancelling an already-open ask dialog (`host/src/window/mod.rs:340-344`, `host/src/effects.rs:1616-1628`)**:
   - Opcode 14 (`cancel(id)`) removes *queued* `OpenAsk`/`FolderAsk` entries via `self.dialogs.retain(...)`.
   - However, because `dialog.run()` executes without holding `APP`, a `WM_TIMER` tick during the modal loop can deliver `cancel(id)` while that ask's dialog is already open. Since `prepare_picker` does not register `id` in `Effects.flights`, `finish_modal` still sends `ModalOutcome::AskFiles { id, ... }` to `incoming` once the user dismisses the OS dialog.
   - **Recommended host fix**: track cancelled picker ask ids (or active picker ask id) so `finish_modal` drops outcomes for cancelled asks and discards minted file handles cleanly.

3. **Potential stranded `DIALOG_EVENTS` during synchronous `MessageBoxW` inside `App::poll` (`host/src/effects.rs:1795-1808`, `host/src/window/mod.rs:2199`)**:
   - `Effects::poll()` -> `report_save_failures()` calls `pickers::save_error` (`MessageBoxW`) while `APP` is mutably borrowed by `App::poll()`.
   - If a posted `DIALOG_EVENTS` message is dispatched by `MessageBoxW`'s nested Win32 modal loop, `run_queued_dialogs` sees `state.try_borrow_mut()` fail and returns `0` without re-posting `DIALOG_EVENTS`, leaving queued dialogs stranded until another `queue_dialog` call.
   - **Recommended host fix**: defer `save_error` message boxes outside `APP.borrow_mut()` (like `ModalDialog`) or re-post `DIALOG_EVENTS` when `try_borrow_mut()` fails.

## Suggested Next Models

- **`models/file_capabilities.qnt`**: Scoped file/folder capability handle table (`host/src/effects/files.rs`, `folders.rs`, `folder_write.rs`) — proving handle limits, drop-on-send-error reclamation, and no path escape or stale token reuse.
- **`models/window_ownership.qnt`**: Multi-window registry, modal dialog owner blocking, calendar popups, focus restoration, and `close-request` draining (`host/src/surfaces.rs`, `host/src/window/mod.rs`).
- **`models/layout_invalidation.qnt`**: Incremental change sets vs full sync equivalence (`Tree::take_changes`, layout memo invalidation, and `sync_changed` in `host/src/view/`).
- **`models/effect_pool.qnt`**: Worker pool admission slots, `MAX_THREADS`, `finish_on_cancel`, and `Stop::guard`/`unguard`/`cancel` handle abort protocol (`host/src/effects.rs:54-106,867-988`).
