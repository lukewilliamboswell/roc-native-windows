use crate::abi::Engine;
use crate::buffer_bridge::{
    Bridge as BufferBridge, Command as BufferCommand, Outcome as BufferOutcome,
    Update as BufferUpdate,
};
use crate::civil::calendar::native::{Action as CalendarAction, Calendar};
use crate::civil::edit::Commit as CivilCommit;
use crate::controls::grid::Intent as GridIntent;
use crate::controls::menu::{self, PendingMenu, PopupMenu};
use crate::controls::tree_view::TreeIntent;
use crate::display_preferences::DisplaySettings;
use crate::effects::{Effects, SpecOptions};
use crate::modal;
use crate::raster_bridge::{Attachment, Bridge as RasterBridge, Update as RasterUpdate};
use crate::surfaces::{OwnedWindow, SpecSurface, SurfaceRegistry};
use crate::taskbar::native::Taskbar;
use crate::view::composing;
use crate::win32::resources::{APP_NAME, ExecutionMode, embedded_app_data, execution_mode};
use crate::win32::{
    APPLY_PENDING_EDIT, SCENE_A11Y_ACTION, SPLIT_PANE_CHANGED, TURN_COMPLETE, WAKE_PUMP,
    clear_pump_window, last_error, set_pump_window, wide,
};
use crate::wire::{Declarations, EFFECT_NODE, Key, Reader, SYSTEM_FACTS_EVENT, Tree, enabled_flag};
use crate::{Event, Result};
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::ffi::c_void;
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::mpsc::{Receiver, channel};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{COLOR_WINDOW, HDC};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Controls::{
    ICC_BAR_CLASSES, ICC_LISTVIEW_CLASSES, ICC_STANDARD_CLASSES, ICC_TREEVIEW_CLASSES,
    INITCOMMONCONTROLSEX, InitCommonControlsEx, LVIF_STATE, LVIS_SELECTED, LVN_COLUMNCLICK,
    LVN_ENDSCROLL, LVN_ITEMCHANGED, NM_CLICK, NM_CUSTOMDRAW, NM_DBLCLK, NM_KILLFOCUS, NM_RETURN,
    NM_SETFOCUS, NMCUSTOMDRAW, NMHDR, NMITEMACTIVATE, NMLISTVIEW, NMTREEVIEWW, TVN_ITEMEXPANDEDW,
    TVN_ITEMEXPANDINGW, TVN_SELCHANGEDW, WM_MOUSEHOVER, WM_MOUSELEAVE,
};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetActiveWindow, GetFocus, GetKeyState, GetKeyboardState, SetFocus, SetKeyboardState,
    VK_CONTROL, VK_DOWN, VK_END, VK_ESCAPE, VK_F2, VK_F4, VK_HOME, VK_LEFT, VK_MENU, VK_RETURN,
    VK_RIGHT, VK_SHIFT, VK_TAB, VK_UP,
};
use windows_sys::Win32::UI::Shell::HDROP;
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

mod input_runtime;
mod recording;
mod spec_run;
mod turn_executor;
use input_runtime::InputState;
pub(crate) use input_runtime::queue_surface_mouse;
use turn_executor::{
    BatchState, DirtyGuard, HeldInputQueue, InFlightMeta, PostTurn, PumpState, QueuedEvent,
    TurnCompletion, TurnExecutor, is_client_input,
};

const PUMP: usize = 1;
const REPORT_EVENTS: u32 = WM_APP + 1;
const GRID_EVENTS: u32 = WM_APP + 2;
const CLOSE_EVENTS: u32 = WM_APP + 6;
/// Posted to the pump to run a modal shell dialog outside `APP.borrow_mut()`.
const DIALOG_EVENTS: u32 = WM_APP + 8;
/// Posted to the pump to track a native popup menu outside `APP.borrow_mut()`.
/// Every `WM_APP` id the host posts must be distinct: `window_proc` serves
/// the pump and the top-level windows, so a shared id runs the wrong
/// handler (`host_messages_are_distinct`).
const MENU_EVENTS: u32 = WM_APP + 10;
/// The pump's tick while there is work to poll.
const PUMP_MS: u32 = 15;
/// Idle ticks before the pump stops its timer. Any message, turn or
/// pending effect rearms it.
const IDLE_TICKS: u8 = 8;
/// The undocumented system timer that blinks carets.
const WM_SYSTIMER: u32 = 0x0118;
/// A test's stand-in for the Roc engine: one turn's command bytes per event.
#[cfg(test)]
type Script = Box<dyn FnMut(&Event) -> Vec<u8>>;
const WINDOW_CLASS: PCWSTR = w!("RocSignalsWindow");
// Keep this status in sync with the CLI development supervisor.
const RELOAD_EXIT: i32 = 82;

thread_local! {
    // User32 is allowed to send synchronous child notifications during a
    // property update. A nested window callback must not re-enter the app.
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
    static FAILURE: RefCell<Option<String>> = const { RefCell::new(None) };
}

struct App {
    executor: TurnExecutor,
    tree: Tree,
    calendars: BTreeMap<Key, Calendar>,
    surface: SurfaceRegistry,
    pump: OwnedWindow,
    close_requests: VecDeque<(Key, usize)>,
    dialogs: VecDeque<crate::effects::ModalDialog>,
    dialog_active: bool,
    pending_menu: Option<PendingMenu>,
    menu_active: bool,
    modal_depth: u32,
    input: InputState,
    held_input: HeldInputQueue,
    quit_posted: bool,
    effects: Effects,
    rasters: RasterBridge,
    /// Binary `prim-layer` buffers (service kind 121).
    buffers: BufferBridge,
    delivered_system_facts: HashMap<Key, (u32, String)>,
    incoming: Receiver<Event>,
    private: VecDeque<Event>,
    pending_events: VecDeque<QueuedEvent>,
    opportunity: Option<u64>,
    pump_state: PumpState,
    in_flight: Option<InFlightMeta>,
    batch: BatchState,
    dirty: DirtyGuard,
    pending_post_turns: Vec<PostTurn>,
    pending_edits: Vec<(Key, usize)>,
    report_selection: BTreeSet<Key>,
    report_actions: VecDeque<(Key, &'static str, String)>,
    grid_intents: VecDeque<GridIntent>,
    focus_departures: BTreeSet<Key>,
    driven: bool,
    display_settings: DisplaySettings,
    /// A deferred turn changed the tree since the last native sync.
    unsynced: bool,
    pump_armed: bool,
    idle_ticks: u8,
    /// Names disproportionate syncs in a running app; see `sentry_enabled`.
    sentry: Option<Sentry>,
    /// Measures each sync for the sentry and the observatory.
    probes: recording::SyncProbes,
    /// Test turns replace the Roc engine.
    #[cfg(test)]
    script: Option<Script>,
}

impl App {
    fn start(window: OwnedWindow, options: Option<SpecOptions>) -> Result<Self> {
        let (send, incoming) = channel();
        let driven = options.is_some();
        crate::set_spec_active(driven);
        crate::shader::configure(driven);
        let pump = create_pump()?;
        let title = app_name();
        let display_settings = DisplaySettings::new();
        // The startup pass: the app's registrations run here, before any
        // other Roc code runs, before any effect exists, and before mount. It
        // seals the grant table for the life of the process, and a bad or
        // repeated registration stops startup.
        crate::grants::startup(Engine::register)?;
        let declarations = Declarations::decode(&Engine::declarations()?)?;
        let effects = Effects::new(send, declarations.clone())?;
        let mut app = Self {
            executor: TurnExecutor::default(),
            tree: Tree::new(),
            calendars: BTreeMap::new(),
            surface: SurfaceRegistry::new(window, title, driven, display_settings.read()),
            pump,
            close_requests: VecDeque::new(),
            dialogs: VecDeque::new(),
            dialog_active: false,
            pending_menu: None,
            menu_active: false,
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects,
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            dirty: DirtyGuard::default(),
            pending_post_turns: Vec::new(),
            pending_edits: Vec::new(),
            report_selection: BTreeSet::new(),
            report_actions: VecDeque::new(),
            grid_intents: VecDeque::new(),
            focus_departures: BTreeSet::new(),
            driven,
            display_settings,
            unsynced: false,
            pump_armed: true,
            idle_ticks: 0,
            sentry: sentry_enabled(driven).then(Sentry::default),
            probes: recording::SyncProbes::default(),
            #[cfg(test)]
            script: None,
        };
        set_pump_window(app.pump.0);
        if let Some(options) = options {
            app.effects.configure_spec(options)?;
        }
        let facts = app
            .effects
            .snapshot(true)
            .map_err(|fact| fact.to_string())?;
        let boot =
            declarations.boot(&facts, |session, key| app.effects.boot_value(session, key))?;
        let _tick = recording::tick(crate::observe::TickKind::Deliver);
        let turn = recording::turn(None, false);
        // Mount stays on the window thread, where the startup pass set the
        // registered features' window-thread state (§4.10).
        let output = {
            let _span = crate::work::span(crate::work::Span::Turn);
            crate::work::count(crate::work::Op::RocTurn);
            app.executor.mount(&boot)?
        };
        if let Some(turn) = turn {
            turn.finish(output.len());
        }
        app.apply(&output)?;
        app.drain_private()?;
        if !driven {
            app.executor.promote_to_engine_thread(app.pump.0)?;
        }
        Ok(app)
    }

    fn in_modal(&self) -> bool {
        self.modal_depth > 0 || self.dialog_active || self.menu_active
    }

    pub(super) fn open_batch(&mut self) {
        self.batch.open();
    }

    fn collect_incoming(&mut self) {
        while let Ok(event) = self.incoming.try_recv() {
            self.pending_events.push_back(QueuedEvent::plain(event));
        }
    }

    fn has_queued_events(&self) -> bool {
        !self.private.is_empty()
            || self.opportunity.is_some()
            || !self.pending_events.is_empty()
            || self.input_pending()
    }

    fn pop_next_queued_event(&mut self) -> Option<QueuedEvent> {
        // Private turns always precede incoming events, preserving `drain_private`.
        if let Some(event) = self.private.pop_front() {
            return Some(QueuedEvent::plain(event));
        }
        if let Some(generation) = self.opportunity.take() {
            let mut payload = vec![255];
            payload.extend_from_slice(&generation.to_le_bytes());
            return Some(QueuedEvent::plain(effect_event(payload)));
        }
        self.collect_incoming();
        if let Some(queued) = self.pending_events.pop_front() {
            return Some(queued);
        }
        self.next_surface_input_event().map(QueuedEvent::plain)
    }

    fn enqueue_event(&mut self, queued: QueuedEvent) {
        self.pending_events.push_back(queued);
        self.wake();
    }

    fn enqueue_and_step(&mut self, queued: QueuedEvent) -> Result<()> {
        self.enqueue_event(queued);
        self.step_pump()
    }

    fn deliver(&mut self, event: Event) -> Result<()> {
        self.enqueue_and_step(QueuedEvent::plain(event))
    }

    /// Deliver the private turns, such as raster bindings. Like queued
    /// answers, those that change no structure share one native sync, so
    /// binding R images costs one sync instead of R (effects-4).
    fn drain_private(&mut self) -> Result<()> {
        if self.exited() || self.pump_state != PumpState::Idle || self.private.is_empty() {
            return Ok(());
        }
        self.open_batch();
        self.step_pump()
    }

    /// Advance the asynchronous turn pump from `Idle` (§4.10).
    ///
    /// - Under `TurnExecutor::Inline` (spec runs and deterministic tests), this
    ///   executes and applies every queued turn synchronously inside the loop.
    /// - Under `TurnExecutor::EngineThread` (live apps), this starts at most one
    ///   turn (`Idle -> InFlight`) and returns immediately so the window thread
    ///   keeps pumping; `on_turn_complete` continues the batch on `TURN_COMPLETE`.
    pub(super) fn step_pump(&mut self) -> Result<()> {
        loop {
            if self.pump_state != PumpState::Idle {
                return Ok(());
            }
            if self.exited() {
                self.close_batch_and_flush(false)?;
                return Ok(());
            }
            if self.executor.is_async() && self.batch.expired() {
                self.close_batch_and_flush(true)?;
            }
            if !self.private.is_empty() && !self.batch.is_open() {
                self.batch.open();
            }
            let Some(next) = self.pop_next_queued_event() else {
                self.close_batch_and_flush(true)?;
                self.finish_idle_housekeeping()?;
                if self.pump_state == PumpState::Idle && self.has_queued_events() && !self.exited()
                {
                    continue;
                }
                return Ok(());
            };
            let Some(completion) = self.start_turn(next)? else {
                return Ok(());
            };
            self.finish_turn(completion)?;
        }
    }

    fn start_turn(&mut self, queued: QueuedEvent) -> Result<Option<TurnCompletion>> {
        debug_assert_eq!(self.pump_state, PumpState::Idle);
        let coalesced = self.batch.is_open();
        let is_remote = self.executor.is_async();
        let mut turn_scope = if is_remote {
            recording::turn_remote(Some(&queued.event), coalesced)
        } else {
            recording::turn(Some(&queued.event), coalesced)
        };
        if let Some(turn) = &mut turn_scope
            && let Some(id) = turn.effect_id()
        {
            turn.set_effect_kind(self.effects.kind_of(id));
        }
        let observe_turn_id = turn_scope.as_ref().map_or(0, recording::TurnScope::id);
        let turn_start_focus = self.dirty.focus_counter();
        self.pump_state = PumpState::InFlight;
        self.in_flight = Some(InFlightMeta {
            turn_scope,
            dirty_clear: queued.dirty_clear,
            post_turn: queued.post_turn,
            turn_start_focus,
            is_remote,
        });

        #[cfg(test)]
        if !is_remote && let Some(script) = &mut self.script {
            let output = {
                let _span = crate::work::span(crate::work::Span::Turn);
                script(&queued.event)
            };
            return Ok(Some(TurnCompletion {
                output: Ok(output),
                metrics: turn_executor::TurnMetrics {
                    roc_turns: 1,
                    turn_ticks: 0,
                    turn_calls: 0,
                    alloc: crate::observe::AllocTotals::default(),
                    end_ticks: crate::work::ticks(),
                },
            }));
        }

        match self.executor.begin_turn(queued.event, observe_turn_id) {
            Ok(result) => Ok(result),
            Err(err) => {
                self.in_flight.take();
                self.pump_state = PumpState::Idle;
                Err(err)
            }
        }
    }

    fn finish_turn(&mut self, completion: TurnCompletion) -> Result<()> {
        let _tick = recording::tick(crate::observe::TickKind::Deliver);
        debug_assert_eq!(self.pump_state, PumpState::InFlight);
        self.pump_state = PumpState::Applying;
        let meta = self
            .in_flight
            .take()
            .ok_or("completed turn missing in-flight metadata")?;

        crate::work::add(crate::work::Op::RocTurn, completion.metrics.roc_turns);
        if completion.metrics.turn_calls > 0 || completion.metrics.turn_ticks > 0 {
            crate::work::add_span(
                crate::work::Span::Turn,
                completion.metrics.turn_ticks,
                completion.metrics.turn_calls,
            );
        }

        let command_bytes = completion.output.as_ref().map_or(0, Vec::len);
        if let Some(turn_scope) = meta.turn_scope {
            if meta.is_remote {
                turn_scope.finish_remote(
                    command_bytes,
                    completion.metrics.end_ticks,
                    completion.metrics.alloc,
                );
            } else {
                turn_scope.finish(command_bytes);
            }
        }

        let result = (|| -> Result<()> {
            let bytes = completion.output?;
            if let Some((key, seq)) = meta.dirty_clear {
                self.dirty.clear_if_matching(key, seq);
            }
            if !matches!(meta.post_turn, PostTurn::None) {
                self.pending_post_turns.push(meta.post_turn);
            }
            self.apply_with_focus(&bytes, meta.turn_start_focus)?;
            self.dirty.clear_inflight_untracked();
            if !self.batch.is_open() && !self.pending_post_turns.is_empty() {
                self.run_post_turns()?;
            }
            Ok(())
        })();

        self.pump_state = PumpState::Idle;
        result
    }

    fn on_turn_complete(&mut self) -> Result<()> {
        if self.pump_state != PumpState::InFlight {
            return Ok(());
        }
        let Some(completion) = self.executor.try_take_completion() else {
            return Ok(());
        };
        self.finish_turn(completion)?;
        self.collect_incoming();
        self.step_pump()
    }

    fn close_batch_and_flush(&mut self, allow_flush: bool) -> Result<()> {
        self.batch.close();
        if allow_flush && !self.exited() {
            if self.unsynced {
                self.flush_with_focus(Vec::new(), self.dirty.focus_counter())?;
            } else if !self.pending_post_turns.is_empty() {
                self.run_post_turns()?;
            }
        } else {
            self.unsynced = false;
            self.pending_post_turns.clear();
        }
        Ok(())
    }

    fn run_post_turns(&mut self) -> Result<()> {
        let actions = std::mem::take(&mut self.pending_post_turns);
        for action in actions {
            if self.exited() {
                break;
            }
            match action {
                PostTurn::None => {}
                PostTurn::RestoreTree { key, branch } => {
                    if !self.dirty.is_dirty(key)
                        && self.select_key(key)
                        && let Some(surface) = self.surface.current_mut()
                    {
                        surface.restore_tree_value(key, branch.as_deref())?;
                    }
                }
                PostTurn::RestoreReport(key) => {
                    if !self.dirty.is_dirty(key)
                        && self.select_key(key)
                        && let Some((hwnd, report)) =
                            self.surface.current().and_then(|s| s.report(key))
                    {
                        report.restore(hwnd)?;
                    }
                }
                PostTurn::RestoreCivil { key, handle } => {
                    let handle = handle as HWND;
                    if !self.dirty.is_dirty(key)
                        && self.select_key(key)
                        && let Some(surface) = self.surface.current_mut()
                        && surface.spec_handle(key) == Some(handle)
                    {
                        // The Roc handler may decline the proposed typed value.
                        surface.civil_cancel(handle);
                        surface.relayout_node(&self.tree, key)?;
                        surface.reveal_focus(&self.tree, true)?;
                    }
                }
            }
        }
        Ok(())
    }

    fn finish_idle_housekeeping(&mut self) -> Result<()> {
        if self.pump_state != PumpState::Idle || self.exited() {
            return Ok(());
        }
        let edits = std::mem::take(&mut self.pending_edits);
        for (surface_id, raw_handle) in edits {
            if self.pump_state != PumpState::Idle || self.exited() {
                self.pending_edits.push((surface_id, raw_handle));
                continue;
            }
            let handle = raw_handle as HWND;
            let blocked = self.window_blocked(surface_id);
            if let Some(surface) = self.surface.at_mut(surface_id) {
                surface.settle_edit(handle);
            }
            // SAFETY: Querying this UI thread's focus handle.
            if !blocked
                && unsafe { GetFocus() } != handle
                && !composing(handle)
                && self.select_surface(surface_id).is_ok()
            {
                self.commit_civil(handle)?;
            }
        }
        if self.pump_state != PumpState::Idle || self.exited() {
            return Ok(());
        }
        if !self.close_requests.is_empty() {
            self.drain_closes()?;
        }
        if self.pump_state != PumpState::Idle || self.exited() {
            return Ok(());
        }
        if !self.driven && !self.dialogs.is_empty() && !self.dialog_active {
            // SAFETY: The pump HWND is live for the lifetime of `App`.
            unsafe { PostMessageW(self.pump.0, DIALOG_EVENTS, 0, 0) };
        }
        if !self.driven && self.pending_menu.is_some() && !self.menu_active && !self.dialog_active {
            // SAFETY: The pump HWND is live for the lifetime of `App`.
            unsafe { PostMessageW(self.pump.0, MENU_EVENTS, 0, 0) };
        }
        Ok(())
    }

    fn poll(&mut self) -> Result<()> {
        let _tick = recording::tick(crate::observe::TickKind::Poll);
        let _span = crate::work::span(crate::work::Span::Pump);
        crate::work::count(crate::work::Op::PumpTick);
        crate::accessibility::disconnect_retired();
        if self.exited() {
            return Ok(());
        }
        // Always accept newly arrived worker completions into the event queue,
        // even while a turn is InFlight (§4.10).
        self.collect_incoming();
        if self.pump_state != PumpState::Idle {
            self.surface.poll();
            return Ok(());
        }
        self.drain_input()?;
        if self.exited() || self.pump_state != PumpState::Idle {
            return Ok(());
        }
        if self.display_settings.changed() {
            let settings = self.display_settings.read();
            self.surface.display_preferences(&self.tree, settings)?;
            for calendar in self.calendars.values_mut() {
                calendar.settings_changed(settings)?;
            }
            self.queue_system_facts();
        }
        self.surface.poll();
        self.automation_actions()?;
        if self.exited() || self.pump_state != PumpState::Idle {
            return Ok(());
        }
        for dialog in self.effects.poll() {
            if self.driven {
                if let crate::effects::ModalDialog::SaveError { message, .. } = dialog {
                    eprintln!("spec save failed: {message}");
                }
            } else {
                self.queue_dialog(dialog)?;
            }
        }
        let buffers = self.buffers.poll();
        if !buffers.is_empty() {
            self.publish_buffers(buffers, &BTreeSet::new())?;
        }
        let (images, resized) = self.rasters.poll()?;
        // Arrived rasters share the tick's one flush with its turns.
        if self.publish_rasters(images) {
            self.unsynced = true;
        }
        for update in resized {
            if let Some(owner) = self.surface.for_key(&self.tree, update.key)
                && let Some(surface) = self.surface.at_mut(owner)
            {
                surface.accept_image_resize(update.key, update.source, update.image)?;
            }
        }
        for surface in self.surface.surfaces_mut() {
            surface.reveal_focus(&self.tree, false)?;
            for (key, resize) in surface.image_resizes() {
                self.rasters.resize(key, resize)?;
            }
        }
        self.collect_incoming();
        // Every answer, progress report and timer tick waiting here is its
        // own turn, delivered in order. Turns that change no structure share
        // one native sync at the end of the coalescing batch, so N completions
        // cost one sync.
        if self.has_queued_events() {
            self.open_batch();
            self.step_pump()?;
        }
        if self.pump_state == PumpState::Idle {
            if self.unsynced {
                self.flush(Vec::new())?;
            }
            self.finish_idle_housekeeping()?;
            if self.pump_state == PumpState::Idle {
                self.settle_pump();
            }
        }
        Ok(())
    }

    /// Start the pump's timer if it stopped while idle.
    fn wake(&mut self) {
        self.idle_ticks = 0;
        if !self.pump_armed {
            // SAFETY: The pump HWND lives as long as the app.
            self.pump_armed = unsafe { SetTimer(self.pump.0, PUMP, PUMP_MS, None) } != 0;
        }
    }

    /// Work that only a later pump tick can finish: effect threads and
    /// timers, image and shader workers, queued private/pending turns, held input.
    fn busy(&self) -> bool {
        self.pump_state != PumpState::Idle
            || !self.pending_events.is_empty()
            || !self.private.is_empty()
            || !self.held_input.is_empty()
            || !self.close_requests.is_empty()
            || !self.pending_edits.is_empty()
            || !self.effects.idle()
            || !self.rasters.ready()
            || !self.buffers.ready()
            || !crate::shader::ready()
            || self.opportunity.is_some()
            || self.input_pending()
            || self.unsynced
    }

    /// Stop the timer after a run of idle ticks, so an idle app does not
    /// wake 64 times a second.
    fn settle_pump(&mut self) {
        if self.busy() {
            self.idle_ticks = 0;
            return;
        }
        self.idle_ticks = self.idle_ticks.saturating_add(1);
        if self.pump_armed && self.idle_ticks >= IDLE_TICKS {
            // SAFETY: The pump HWND and its timer id belong to this thread.
            unsafe { KillTimer(self.pump.0, PUMP) };
            self.pump_armed = false;
        }
    }

    fn apply(&mut self, bytes: &[u8]) -> Result<()> {
        let focus = self.dirty.focus_counter();
        self.apply_with_focus(bytes, focus)
    }

    fn apply_with_focus(&mut self, bytes: &[u8], turn_start_focus: u64) -> Result<()> {
        let mut commands = recording::commands();
        if bytes.is_empty() {
            return Ok(());
        }
        let _span = crate::work::span(crate::work::Span::Apply);
        crate::work::add(crate::work::Op::CommandBytes, bytes.len() as u64);
        let mut reader = Reader::new(bytes);
        let flags = reader.u8()?;
        if flags > 1 {
            return Err(format!("unknown command flags {flags}"));
        }
        let mut references = Vec::new();
        // The tree records whether any child list changed, including an
        // element's text replacing its children (opcode 12).
        let structure = self.tree.structure_revision();
        let mut listeners = false;
        while !reader.done() {
            let start = reader.rest();
            let opcode = reader.u8()?;
            if self.tree.command(opcode, &mut reader)? {
                listeners |= opcode == LISTEN;
                let command = &start[..start.len() - reader.rest().len()];
                crate::wire::record_command(command);
                if let Some(commands) = &mut commands {
                    commands.add(opcode, command.len());
                }
                continue;
            }
            match opcode {
                14 => {
                    let id = reader.u32()?;
                    self.effects.cancel(id);
                    self.dialogs.retain(|dialog| dialog.ask_id() != Some(id));
                }
                18 => {
                    let op = reader.u8()?;
                    let id = reader.u32()?;
                    read_reference(op, &mut reader)?;
                    references.push((op, id));
                }
                24 => {
                    for _ in 0..reader.u32()? {
                        reader.str()?;
                    }
                }
                25 => {
                    reader.u8()?; // A browser navigation guard.
                }
                28 => {
                    if reader.u8()? != 0 {
                        return Err("Win32 startup supports fresh mount only".into());
                    }
                    reader.u32()?;
                }
                29 => self.private.push_front(effect_event(vec![254])),
                30 => {}
                31 => {
                    let action = reader.u8()?;
                    let generation = reader.u64()?;
                    match action {
                        0 if self.opportunity == Some(generation) => self.opportunity = None,
                        0 => {}
                        1 => self.opportunity = Some(generation),
                        _ => return Err(format!("unknown opportunity action {action}")),
                    }
                }
                32 => {
                    recording::effect_requested();
                    let id = reader.u32()?;
                    let kind = reader.u16()?;
                    let progress_ms = reader.u32()?;
                    let count = reader.u32()? as usize;
                    let mut handles = Vec::with_capacity(count);
                    for _ in 0..count {
                        handles.push(reader.u64()?);
                    }
                    let len = reader.u32()? as usize;
                    let mut body = Reader::new(reader.raw(len)?);
                    if matches!(kind, 59 | 60) {
                        let owner = self
                            .surface
                            .handle(self.surface.selected())
                            .or_else(|| self.surface.legacy_handle())
                            .unwrap_or(null_mut());
                        if let Some(dialog) = self
                            .effects
                            .prepare_picker(id, kind, owner, &handles, &mut body)?
                        {
                            self.queue_dialog(dialog)?;
                        }
                    } else {
                        self.effects
                            .start(id, kind, progress_ms, &handles, &mut body)?;
                    }
                    if !body.done() {
                        return Err(format!("trailing bytes in service request {kind}"));
                    }
                }
                33 => {
                    let kind = reader.u16()?;
                    let count = reader.u32()? as usize;
                    let mut handles = Vec::with_capacity(count);
                    for _ in 0..count {
                        handles.push(reader.u64()?);
                    }
                    let len = reader.u32()? as usize;
                    let mut body = Reader::new(reader.raw(len)?);
                    match kind {
                        63 => {
                            if handles.len() != 1 {
                                return Err("download command requires one file handle".into());
                            }
                            let start = body.u64()?;
                            let length = body.u64()?;
                            let name = body.string()?.to_owned();
                            let owner = self.surface.legacy_handle().ok_or(
                                "Save As needs an explicit owner in a managed window collection",
                            )?;
                            if let Some(dialog) = self
                                .effects
                                .prepare_save(owner, handles[0], start, length, name)?
                            {
                                self.queue_dialog(dialog)?;
                            }
                        }
                        102 => self.surface.set_legacy_title(body.str()?),
                        103 => {
                            let key = body.string()?;
                            let value = body.str()?;
                            self.effects.storage(1, key, Some(value))?;
                        }
                        104 => {
                            let key = body.string()?;
                            self.effects.storage(2, key, None)?;
                        }
                        105 => {
                            let key = body.string()?;
                            let value = body.str()?;
                            self.effects.storage(3, key, Some(value))?;
                        }
                        106 => {
                            let key = body.string()?;
                            self.effects.storage(4, key, None)?;
                        }
                        120 => self.rasters.defer(Attachment::read(&handles, &mut body)?),
                        121 => {
                            let command = BufferCommand::read(&handles, &mut body)?;
                            self.buffers.defer(command);
                        }
                        _ => return Err(format!("unsupported service command {kind}")),
                    }
                    if !body.done() {
                        return Err(format!("trailing bytes in service command {kind}"));
                    }
                }
                _ => return Err(format!("unsupported command {opcode}")),
            }
            if let Some(commands) = &mut commands {
                commands.add(opcode, start.len() - reader.rest().len());
            }
        }
        if let Some(commands) = commands {
            commands.finish();
        }
        self.wake();
        let structural = self.tree.structure_changed_since(structure) || listeners;
        if self.batch.is_open() && !structural && references.is_empty() {
            self.unsynced = true;
            return Ok(());
        }
        self.flush_with_focus(references, turn_start_focus)
    }

    /// Bring native windows, calendars, input and rasters up to date with
    /// the tree, then run the references the last turn asked for.
    fn flush(&mut self, references: Vec<(u8, u32)>) -> Result<()> {
        let focus = self.dirty.focus_counter();
        self.flush_with_focus(references, focus)
    }

    fn flush_with_focus(
        &mut self,
        references: Vec<(u8, u32)>,
        turn_start_focus: u64,
    ) -> Result<()> {
        let _tick = recording::tick(crate::observe::TickKind::Other);
        let _span = crate::work::span(crate::work::Span::Sync);
        // One probe measures the sync for the budget sentry and the
        // observatory alike.
        let probe = (self.sentry.is_some() || crate::observe::on())
            .then(|| self.probes.begin(self.surface.all().len()));
        self.unsynced = false;
        crate::work::count(crate::work::Op::SurfaceSync);
        self.reconcile_calendars()?;
        // Rasters read only the tree, so their inputs, including the
        // attachments of every turn since the last flush, land before the
        // one native sync instead of forcing a second one after it.
        let (bindings, images) = self.rasters.sync(&self.tree)?;
        self.publish_rasters(images);
        // Buffer commands likewise; their outcomes reach the scenes after
        // the native sync, which creates the layers they attach to.
        let (buffer_bindings, buffers) = self.buffers.sync(&self.tree)?;
        // The changes of every turn since the last flush, so coalesced
        // turns sync once with their union.
        let changes = self.tree.take_changes();
        let sync_changes = (!full_sync()).then_some(&changes);
        self.surface
            .sync_guarded(&self.tree, sync_changes, self.dirty.dirty_map())?;
        self.reconcile_input();
        self.private.extend(bindings);
        self.private.extend(buffer_bindings);
        self.publish_buffers(buffers, &changes.changed)?;
        self.queue_system_facts();
        let focus_changed = self.dirty.focus_changed_since(turn_start_focus);
        for (op, id) in references {
            if let Some(key) = self.tree.reference(id)
                && let Some(owner) = self.surface.for_key(&self.tree, key)
                && !self.window_blocked(owner)
                && let Some(surface) = self.surface.at_mut(owner)
            {
                let key_dirty = self.dirty.is_dirty(key);
                surface.reference_guarded(&self.tree, op, key, focus_changed, key_dirty)?;
            }
        }
        self.run_post_turns()?;
        if let Some(start) = probe {
            let windows = self.surface.all().len();
            let probe = self.probes.finish(start, &self.tree, &changes, windows);
            let findings = probe.findings();
            recording::record_sync(&probe, &findings, &self.tree, &changes);
            self.watch_sync(&probe, &findings);
        }
        self.finish_exit();
        Ok(())
    }

    /// Log a sync whose work is out of proportion to its change. See
    /// docs/contributing.adoc#budget-sentry.
    fn watch_sync(&mut self, probe: &recording::Probe, findings: &[crate::work::sentry::Finding]) {
        use crate::work::{Span, micros, sentry, ticks};
        let Some(watch) = &mut self.sentry else {
            return;
        };
        watch.syncs += 1;
        if findings.is_empty() {
            return;
        }
        let Some(held) = watch.limit.allow(micros(ticks())) else {
            return;
        };
        let changed = &probe.changed;
        let shown: Vec<String> = changed
            .iter()
            .take(6)
            .map(|&key| describe_node(&self.tree, key))
            .collect();
        let more = changed.len() - shown.len();
        let plural = |n: u64| if n == 1 { "" } else { "s" };
        let (turn_count, nodes, us) = (probe.turns, changed.len() as u64, micros(probe.elapsed()));
        let work = probe.work;
        let mut line = format!(
            "roc-native-windows: budget: a sync after {turn_count} turn{} ({} command bytes) changed {nodes} node{} and took {}.{} ms: {}; changed: {}",
            plural(turn_count),
            probe.command_bytes,
            plural(nodes),
            us / 1000,
            us % 1000 / 100,
            sentry::describe(findings, changed.len()),
            if shown.is_empty() {
                "nothing".to_owned()
            } else {
                shown.join(", ")
            },
        );
        if more > 0 {
            line.push_str(&format!(" and {more} more"));
        }
        let ms = |us: u64| format!("{}.{} ms", us / 1000, us % 1000 / 100);
        line.push_str(&format!(
            "; timing: turns {}, sync {} (layout {}, arrange {}, paint {}); work: {work}",
            ms(probe.before.micros(Span::Turn)),
            ms(us),
            ms(probe.inside.micros(Span::Layout)),
            ms(probe.inside.micros(Span::Arrange)),
            ms(probe.inside.micros(Span::Paint)),
        ));
        if held > 0 {
            line.push_str(&format!("; {held} more such syncs were not logged"));
        }
        eprintln!("{line}");
        watch.last = Some(line);
    }

    fn spec_surfaces(&self) -> Vec<SpecSurface> {
        self.surface.all()
    }

    fn select_surface(&mut self, id: Key) -> Result<()> {
        if self.surface.select(id) {
            Ok(())
        } else {
            Err("the selected window is no longer mounted".into())
        }
    }

    fn surface_for_key(&self, key: Key) -> Option<Key> {
        self.tree
            .contains(key)
            .then(|| self.surface.for_key(&self.tree, key))
            .flatten()
    }

    fn window_blocked(&self, id: Key) -> bool {
        self.surface.blocked(id) || self.calendars.contains_key(&id)
    }

    fn select_key(&mut self, key: Key) -> bool {
        self.surface_for_key(key)
            .is_some_and(|id| !self.window_blocked(id) && self.surface.select(id))
    }

    fn select_message(&mut self, handle: HWND) -> bool {
        self.surface
            .for_handle(handle)
            .is_some_and(|id| !self.window_blocked(id) && self.select_surface(id).is_ok())
    }

    fn request_close(&mut self, id: Key) -> Result<()> {
        let Some(hwnd) = self.surface.handle(id).filter(|_| !self.window_blocked(id)) else {
            return Ok(());
        };
        let request = (id, hwnd as usize);
        if !self.close_requests.contains(&request) {
            self.close_requests.push_back(request);
        }
        if self.driven {
            self.drain_closes()
        } else {
            self.queue(CLOSE_EVENTS, "queue window close request")
        }
    }

    fn drain_closes(&mut self) -> Result<()> {
        if self.pump_state != PumpState::Idle {
            return Ok(());
        }
        while self.pump_state == PumpState::Idle
            && let Some((id, address)) = self.close_requests.pop_front()
        {
            if self.exited() {
                self.close_requests.clear();
                break;
            }
            if self.surface.handle(id).map(|hwnd| hwnd as usize) != Some(address)
                || self.window_blocked(id)
                || self.select_surface(id).is_err()
            {
                continue;
            }
            match self.surface.target(id) {
                Some(Some(key)) => {
                    if let Some((node, listener)) = self.tree.mounted_event(key, "close-request") {
                        self.deliver(Event::Turn {
                            node,
                            handler: listener.handler,
                            payload: Vec::new(),
                        })?;
                        self.drain_private()?;
                    }
                }
                Some(None) => {
                    for (_, calendar) in std::mem::take(&mut self.calendars) {
                        calendar.close(false);
                    }
                    self.surface.shutdown();
                    self.finish_exit();
                }
                None => {}
            }
        }
        Ok(())
    }

    fn exited(&self) -> bool {
        self.surface.exited()
    }

    /// Enqueue `"roc-system-facts"` private turns for any live listener whose
    /// owning surface's effective `SystemFacts` string changed since last
    /// delivery, pruning stale listener keys.
    fn queue_system_facts(&mut self) {
        self.delivered_system_facts.retain(|key, _| {
            self.tree.contains(*key) && self.tree.node(*key).listens(SYSTEM_FACTS_EVENT)
        });
        let keys: Vec<Key> = self.tree.listening(SYSTEM_FACTS_EVENT).collect();
        if keys.is_empty() {
            return;
        }
        for key in keys {
            let Some((route, listener)) = self.tree.mounted_event(key, SYSTEM_FACTS_EVENT) else {
                continue;
            };
            let facts = self
                .surface
                .at(key)
                .or_else(|| {
                    self.surface
                        .for_key(&self.tree, key)
                        .and_then(|id| self.surface.at(id))
                })
                .or_else(|| self.surface.current())
                .map_or_else(
                    || self.display_settings.system_facts(96),
                    crate::view::Surface::system_facts,
                );
            let encoded = facts.encode();
            if self
                .delivered_system_facts
                .get(&key)
                .is_some_and(|(h, prev)| *h == listener.handler && prev == &encoded)
            {
                continue;
            }
            self.delivered_system_facts
                .insert(key, (listener.handler, encoded.clone()));
            self.private.push_back(Event::Turn {
                node: route,
                handler: listener.handler,
                payload: encoded.into_bytes(),
            });
        }
    }

    fn sync_system_facts(&mut self) -> Result<()> {
        self.queue_system_facts();
        self.drain_private()
    }

    fn finish_exit(&mut self) {
        if self.exited() {
            self.clear_input();
            self.held_input.clear();
            self.pending_events.clear();
            self.private.clear();
            self.delivered_system_facts.clear();
            self.pending_post_turns.clear();
            self.pending_edits.clear();
            self.dirty.clear();
            self.batch.close();
            self.unsynced = false;
            self.close_requests.clear();
            self.dialogs.clear();
            self.pending_menu = None;
            if !self.quit_posted {
                self.quit_posted = true;
                // SAFETY: The host owns the UI thread queue, and there are no app surfaces.
                unsafe { PostQuitMessage(0) };
            }
        }
    }

    fn queue(&self, event: u32, trace: &str) -> Result<()> {
        // SAFETY: The process-lifetime message HWND belongs to this UI thread.
        if unsafe { PostMessageW(self.pump.0, event, 0, 0) } == 0 {
            return Err(last_error(trace));
        }
        Ok(())
    }

    /// Hand raster inputs to their surfaces. The caller syncs once after,
    /// and reports whether any surface took one.
    fn publish_rasters(&mut self, images: Vec<RasterUpdate>) -> bool {
        let mut changed = false;
        for (key, pixels) in images {
            if let Some(owner) = self.surface.for_key(&self.tree, key)
                && let Some(surface) = self.surface.at_mut(owner)
            {
                surface.set_raster(key, pixels);
                changed = true;
            }
        }
        changed
    }

    /// Hand buffer outcomes to the scene hosts that hold their layers, and
    /// queue a `buffer-error` turn for each refusal. Hosts seen for the
    /// first time, and the layers in `changed`, also get the buffers their
    /// slots already show, so a layer mounted after its buffers arrived
    /// shows them (`scene::buffers`).
    fn publish_buffers(
        &mut self,
        updates: Vec<BufferUpdate>,
        changed: &BTreeSet<Key>,
    ) -> Result<()> {
        self.buffers.record(&updates);
        let mut changes = Vec::new();
        let mut refused = Vec::new();
        for (slot, outcome) in updates {
            match outcome {
                BufferOutcome::Attach(buffer) => changes.push((slot, Some(buffer))),
                BufferOutcome::Clear => changes.push((slot, None)),
                BufferOutcome::Refused(code) => refused.push((slot, code)),
            }
        }
        let rejected = crate::scene::buffers::publish(&changes, self.buffers.attached(), changed);
        for &(slot, _) in &rejected {
            // A layer that refuses a buffer keeps its last one.
            self.buffers.forget(slot);
        }
        for ((key, slot), code) in refused.into_iter().chain(rejected) {
            let event = crate::scene::buffers::refusal(key, slot, code);
            if let Some(turn) = self.control_turn(event.node, event.event, event.payload)? {
                self.private.push_back(turn);
            }
        }
        Ok(())
    }

    /// A spec's `await-work`: nothing left to run until another step. Jobs
    /// parked on a simulated process count as settled
    /// (`Effects::work_settled`).
    fn work_done(&self) -> bool {
        self.pump_state == PumpState::Idle
            && self.pending_events.is_empty()
            && self.private.is_empty()
            && self.effects.work_settled()
            && self.rasters.ready()
            && self.buffers.ready()
            && crate::shader::ready()
    }

    fn command(&mut self, control: HWND, notification: u16) -> Result<()> {
        let selected = self.surface.selected();
        let Some(surface) = self.surface.at(selected) else {
            return Ok(());
        };
        if u32::from(notification) == BN_CLICKED && surface.calendar_origin(control).is_some() {
            return self.open_calendar(control);
        }
        if u32::from(notification) == EN_KILLFOCUS
            && let Some(key) = surface.grid_key(control)
            && surface
                .grid(key)
                .is_some_and(|(_, grid)| grid.editing(control))
        {
            self.dirty.bump_focus();
            self.focus_departures.insert(key);
            return self.queue_grid();
        }
        let Some(key) = surface.key(control) else {
            return Ok(());
        };
        let view_kind = surface.kind(key);
        use crate::view::Control;
        let code = u32::from(notification);
        let focus_notif = match view_kind {
            Control::DatePicker | Control::TimePicker => {
                matches!(code, EN_SETFOCUS | EN_KILLFOCUS)
            }
            kind if kind.is_button_class() => matches!(code, BN_SETFOCUS | BN_KILLFOCUS),
            _ => false,
        };
        if focus_notif {
            self.dirty.bump_focus();
        }
        match (view_kind, code) {
            (Control::MenuButton, BN_CLICKED) => {
                self.open_menu_button(key);
                Ok(())
            }
            (Control::FileButton, BN_CLICKED) => {
                if let Some((node, listener)) = self.tree.event(key, "change") {
                    crate::effects::require_file_operations()?;
                    let multiple = self
                        .tree
                        .node(key)
                        .attr("multiple")
                        .is_some_and(enabled_flag);
                    let filters = self
                        .tree
                        .node(key)
                        .attr("filters")
                        .map(crate::effects::parse_filters)
                        .unwrap_or_default();
                    let Some(owner) = self.surface.handle(selected) else {
                        return Ok(());
                    };
                    self.queue_dialog(crate::effects::ModalDialog::Open {
                        owner,
                        node,
                        handler: listener.handler,
                        multiple,
                        filters,
                    })?;
                }
                Ok(())
            }
            (Control::FolderButton, BN_CLICKED) => {
                if let Some((node, listener)) = self.tree.event(key, "change") {
                    crate::effects::require_file_operations()?;
                    let Some(owner) = self.surface.handle(selected) else {
                        return Ok(());
                    };
                    self.queue_dialog(crate::effects::ModalDialog::Folder {
                        owner,
                        node,
                        handler: listener.handler,
                    })?;
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }

    /// Queue a real modal shell dialog. A driven (spec or scenario) app never
    /// shows one: the step that reached it fails instead of blocking the run
    /// on a picker nobody will answer.
    fn queue_dialog(&mut self, dialog: crate::effects::ModalDialog) -> Result<()> {
        if self.exited() {
            return Ok(());
        }
        if self.driven {
            return Err(format!(
                "a spec step (such as press-enter) reached a native {};                  answer pickers with (files …) or (folder …) instead",
                dialog.describe()
            ));
        }
        self.dialogs.push_back(dialog);
        if !self.dialog_active && self.pump_state == PumpState::Idle {
            // SAFETY: The pump HWND is live for the lifetime of `App`.
            unsafe { PostMessageW(self.pump.0, DIALOG_EVENTS, 0, 0) };
        }
        Ok(())
    }

    fn queue_menu(&mut self, menu: PendingMenu) {
        if self.exited()
            || self.driven
            || self.menu_active
            || self.dialog_active
            || menu.items.is_empty()
        {
            return;
        }
        self.pending_menu = Some(menu);
        if self.pump_state == PumpState::Idle {
            // SAFETY: The pump HWND is live for the lifetime of `App`.
            unsafe { PostMessageW(self.pump.0, MENU_EVENTS, 0, 0) };
        }
    }

    fn open_menu_button(&mut self, key: Key) {
        let selected = self.surface.selected();
        if self.window_blocked(selected) {
            return;
        }
        let Some(owner_hwnd) = self.surface.handle(selected) else {
            return;
        };
        let Some((anchor, align_right)) = self
            .surface
            .at(selected)
            .and_then(|surface| surface.menu_button_anchor(key))
        else {
            return;
        };
        let items = menu::read_menu_items(&self.tree, key);
        if items.is_empty() {
            return;
        }
        self.queue_menu(PendingMenu {
            owner_surface: selected,
            owner_hwnd,
            source_key: key,
            anchor,
            align_right,
            items,
        });
    }

    fn open_context_menu(&mut self, id: Key, target_hwnd: HWND, screen_pt: POINT) -> bool {
        if self.window_blocked(id) {
            return false;
        }
        let Some(owner_hwnd) = self.surface.handle(id) else {
            return false;
        };
        let Some((menu_key, anchor, align_right)) = self
            .surface
            .at(id)
            .and_then(|surface| surface.context_menu_target(&self.tree, target_hwnd, screen_pt))
        else {
            return false;
        };
        let items = menu::read_menu_items(&self.tree, menu_key);
        if items.is_empty() {
            return false;
        }
        self.queue_menu(PendingMenu {
            owner_surface: id,
            owner_hwnd,
            source_key: menu_key,
            anchor,
            align_right,
            items,
        });
        true
    }

    fn reconcile_calendars(&mut self) -> Result<()> {
        if self.calendars.is_empty() {
            return Ok(());
        }
        let retiring = self.surface.retiring_calendars(
            &self.tree,
            self.calendars
                .iter()
                .map(|(&owner, calendar)| (owner, calendar.origin.field)),
        )?;
        for owner in retiring {
            self.calendars.remove(&owner).unwrap().close(true);
        }
        Ok(())
    }

    fn open_calendar(&mut self, button: HWND) -> Result<()> {
        let Some((origin, _, _)) = self
            .surface
            .current()
            .and_then(|s| s.calendar_origin(button))
        else {
            return Ok(());
        };
        let surface = self.surface.selected();
        if self.window_blocked(surface) {
            return Ok(());
        }
        if !composing(origin.edit) {
            self.commit_civil(origin.edit)?;
        }
        if !self.select_key(origin.field) || self.surface.selected() != surface {
            return Ok(());
        }
        let Some((current, label, date)) = self
            .surface
            .at(surface)
            .and_then(|s| s.calendar_origin(button))
        else {
            return Ok(());
        };
        if current.edit != origin.edit || current.field != origin.field {
            return Ok(());
        }
        let title = if label.is_empty() {
            "Choose date".into()
        } else {
            format!("Choose date for {label}")
        };
        // SAFETY: Focus the live opener only when its window is active.
        unsafe {
            if GetActiveWindow() == origin.owner {
                SetFocus(button);
            }
        }
        let calendar = Calendar::open(
            origin,
            &title,
            date,
            self.display_settings.read(),
            Some(window_proc),
        )?;
        self.calendars.insert(surface, calendar);
        self.reconcile_input();
        self.surface.refresh_automation_interaction();
        Ok(())
    }

    fn calendar_owner(&self, handle: HWND) -> Option<Key> {
        // SAFETY: A native message's HWND belongs to the current UI thread.
        let dialog = unsafe { GetAncestor(handle, GA_ROOT) };
        self.calendars
            .iter()
            .find_map(|(&owner, calendar)| (calendar.handle() == dialog).then_some(owner))
    }

    fn calendar_action(&mut self, owner: Key, action: CalendarAction) -> Result<bool> {
        let value = match action {
            CalendarAction::Ignore => return Ok(false),
            CalendarAction::Handled => return Ok(true),
            CalendarAction::Close => None,
            CalendarAction::Choose(value) => Some(value),
        };
        let calendar = self.calendars.remove(&owner).unwrap();
        let origin = calendar.origin;
        calendar.close(true);
        self.surface.refresh_automation_interaction();
        if let Some(value) = value
            && self.select_key(origin.field)
            && self.surface.selected() == owner
            && self
                .surface
                .at_mut(owner)
                .is_some_and(|s| s.propose_calendar_date(origin, value))
        {
            self.commit_civil(origin.edit)?;
        }
        Ok(true)
    }

    fn commit_civil(&mut self, handle: HWND) -> Result<bool> {
        let Some((key, commit)) = self
            .surface
            .current_mut()
            .and_then(|s| s.civil_commit(handle))
        else {
            return Ok(false);
        };
        match commit {
            CivilCommit::Clean => return Ok(false),
            CivilCommit::Edited => {
                if self.select_key(key)
                    && let Some(surface) = self.surface.current_mut()
                    && surface.spec_handle(key) == Some(handle)
                {
                    surface.relayout_node(&self.tree, key)?;
                    surface.reveal_focus(&self.tree, true)?;
                }
            }
            CivilCommit::Changed(value) => {
                let mut dirty_mark = None;
                if self.pump_state != PumpState::Idle {
                    dirty_mark = Some((key, self.dirty.mark_dirty(key)));
                }
                if let Some((node, listener)) = self.tree.event(key, "change") {
                    let payload = match listener.kind {
                        1 => value.to_string().into_bytes(),
                        5 => vec![u8::from(value.to_string() == "true")],
                        10 => vec![modifiers(), 0],
                        kind => return Err(format!("unsupported change listener kind {kind}")),
                    };
                    self.enqueue_and_step(QueuedEvent::with_post(
                        Event::Turn {
                            node,
                            handler: listener.handler,
                            payload,
                        },
                        dirty_mark,
                        PostTurn::RestoreCivil {
                            key,
                            handle: handle as usize,
                        },
                    ))?;
                } else if let Some((key, seq)) = dirty_mark {
                    self.dirty.defer_clear_after_inflight(key, seq);
                } else if self.select_key(key)
                    && let Some(surface) = self.surface.current_mut()
                    && surface.spec_handle(key) == Some(handle)
                {
                    surface.civil_cancel(handle);
                    surface.relayout_node(&self.tree, key)?;
                    surface.reveal_focus(&self.tree, true)?;
                }
            }
        }
        Ok(true)
    }

    fn cancel_civil(&mut self, handle: HWND) -> Result<bool> {
        let Some(surface) = self.surface.current_mut() else {
            return Ok(false);
        };
        let key = surface.key(handle);
        let changed = surface.civil_cancel(handle);
        if changed {
            if let Some(key) = key {
                surface.relayout_node(&self.tree, key)?;
            } else {
                surface.arrange(&self.tree)?;
            }
            surface.reveal_focus(&self.tree, true)?;
        }
        Ok(changed)
    }

    fn tree_event(&mut self, key: crate::wire::Key, intent: TreeIntent) -> Result<()> {
        let branch = match &intent {
            TreeIntent::Expand { key, .. } => Some(key.clone()),
            TreeIntent::Select(_) => None,
        };
        let (event, payload) = intent.event();
        let mut dirty_mark = None;
        if self.pump_state != PumpState::Idle {
            dirty_mark = Some((key, self.dirty.mark_dirty(key)));
        }
        if let Some((node, listener)) = self.tree.event(key, event) {
            let payload = match listener.kind {
                1 => payload.into_bytes(),
                5 => vec![u8::from(payload == "true")],
                10 => vec![modifiers(), 0],
                kind => return Err(format!("unsupported {event} listener kind {kind}")),
            };
            self.enqueue_and_step(QueuedEvent::with_post(
                Event::Turn {
                    node,
                    handler: listener.handler,
                    payload,
                },
                dirty_mark,
                PostTurn::RestoreTree { key, branch },
            ))?;
        } else if let Some((key, seq)) = dirty_mark {
            self.dirty.defer_clear_after_inflight(key, seq);
        } else if self.select_key(key)
            && let Some(surface) = self.surface.current_mut()
        {
            surface.restore_tree_value(key, branch.as_deref())?;
        }
        Ok(())
    }

    fn deliver_control_event(
        &mut self,
        key: crate::wire::Key,
        event_name: &str,
        value: String,
    ) -> Result<()> {
        if let Some(turn) = self.control_turn(key, event_name, value)? {
            self.deliver(turn)?;
            self.drain_private()?;
        }
        Ok(())
    }

    /// The turn for control event `event_name` with `value` on `key`, or
    /// `None` when nothing listens for it.
    fn control_turn(
        &self,
        key: crate::wire::Key,
        event_name: &str,
        value: String,
    ) -> Result<Option<Event>> {
        let Some((node, listener)) = self.tree.event(key, event_name) else {
            return Ok(None);
        };
        let payload = match listener.kind {
            1 => value.into_bytes(),
            5 => vec![u8::from(value == "true")],
            7 => {
                let (w_str, h_str) = value
                    .split_once(',')
                    .ok_or_else(|| format!("malformed size payload: {value}"))?;
                let w: u32 = w_str
                    .parse()
                    .map_err(|_| format!("invalid size width: {w_str}"))?;
                let h: u32 = h_str
                    .parse()
                    .map_err(|_| format!("invalid size height: {h_str}"))?;
                let mut bytes = Vec::with_capacity(8);
                bytes.extend_from_slice(&w.to_le_bytes());
                bytes.extend_from_slice(&h.to_le_bytes());
                bytes
            }
            10 => vec![modifiers(), 0],
            kind => return Err(format!("unsupported {event_name} listener kind {kind}")),
        };
        Ok(Some(Event::Turn {
            node,
            handler: listener.handler,
            payload,
        }))
    }

    fn find_scene_host_copy(
        &self,
        mut key: crate::wire::Key,
    ) -> Option<(crate::wire::Key, String)> {
        loop {
            if !self.tree.contains(key) {
                return None;
            }
            let node = self.tree.node(key);
            if !matches!(&node.kind, crate::wire::Kind::Element(tag) if crate::scene::is_primitive_tag(tag))
            {
                return None;
            }
            if let Some(text) = node.attr("host-copy") {
                return Some((key, text.to_owned()));
            }
            key = self.tree.parent(key)?;
        }
    }

    fn invoke_scene_click(&mut self, key: crate::wire::Key) -> Result<()> {
        if let Some((copy_key, text)) = self.find_scene_host_copy(key) {
            let owner = self
                .surface
                .for_key(&self.tree, copy_key)
                .unwrap_or_else(|| self.surface.selected());
            if self.window_blocked(owner)
                || self
                    .surface
                    .at(owner)
                    .is_some_and(|s| s.spec_disabled(&self.tree, copy_key).unwrap_or(false))
            {
                return Ok(());
            }
            let Some(hwnd) = self.surface.handle(owner) else {
                return Ok(());
            };
            let report = self.effects.copy_from_button(hwnd, &text);
            return self.deliver_control_event(copy_key, "host-copy-result", report.into());
        }
        self.deliver_control_event(key, "click", String::new())
    }

    fn deliver_scene_events(&mut self, events: Vec<crate::scene::SceneWireEvent>) -> Result<()> {
        for ev in events {
            if self.tree.contains(ev.node) {
                if ev.event == "click" {
                    self.invoke_scene_click(ev.node)?;
                } else {
                    self.deliver_control_event(ev.node, ev.event, ev.payload)?;
                }
            }
        }
        Ok(())
    }

    fn take_pending_a11y(&mut self) -> Vec<accesskit_windows::QueuedEvents> {
        let mut out = Vec::new();
        let ids: Vec<_> = self.surface.all().into_iter().map(|s| s.id).collect();
        for id in ids {
            if let Some(surface) = self.surface.at_mut(id) {
                out.extend(surface.take_pending_a11y());
            }
        }
        out
    }

    fn enter(&mut self, focus: HWND, message: Option<&MSG>) -> Result<bool> {
        let Some(target) = self
            .surface
            .current()
            .and_then(|s| s.default_button_target(&self.tree, focus, message))
        else {
            return Ok(false);
        };
        // Suppress auto-repeat; normal key release still goes to the focused control.
        if message.is_none_or(|msg| msg.lParam & (1 << 30) == 0) {
            match target {
                crate::view::DefaultButtonTarget::Native(button) => {
                    self.command(button, BN_CLICKED as u16)?;
                }
                crate::view::DefaultButtonTarget::Scene(button_key) => {
                    let click_key = crate::view::spec_scene_click_target(&self.tree, button_key)
                        .unwrap_or(button_key);
                    self.invoke_scene_click(click_key)?;
                }
            }
        }
        Ok(true)
    }

    /// Win32 sends native notifications synchronously. Read report selection
    /// after the input message finishes, when the selected-state pair settles.
    unsafe fn report_notify(&mut self, address: LPARAM) -> Result<()> {
        // SAFETY: A nonzero WM_NOTIFY lParam points to its originating NMHDR.
        let header = unsafe { &*(address as *const NMHDR) };
        let Some(surface) = self.surface.current() else {
            return Ok(());
        };
        let Some(key) = surface.key(header.hwndFrom) else {
            return Ok(());
        };
        let Some((hwnd, report)) = surface.report(key) else {
            return Ok(());
        };
        if !matches!(
            header.code,
            LVN_ITEMCHANGED | NM_DBLCLK | NM_RETURN | LVN_COLUMNCLICK
        ) {
            return Ok(());
        }
        let was_idle = self.report_selection.is_empty() && self.report_actions.is_empty();
        match header.code {
            LVN_ITEMCHANGED => {
                // SAFETY: This ListView notification provides NMLISTVIEW.
                let details = unsafe { &*(address as *const NMLISTVIEW) };
                if details.uChanged & LVIF_STATE != 0
                    && (details.uNewState ^ details.uOldState) & LVIS_SELECTED != 0
                {
                    if self.pump_state != PumpState::Idle {
                        let seq = self.dirty.mark_dirty(key);
                        self.dirty.defer_clear_after_inflight(key, seq);
                    }
                    self.report_selection.insert(key);
                }
            }
            NM_DBLCLK => {
                // SAFETY: ListView double-click notifications provide NMITEMACTIVATE.
                let details = unsafe { &*(address as *const NMITEMACTIVATE) };
                if let Some(row) = report
                    .row_at(details.iItem)
                    .or_else(|| report.hit_row(hwnd, details.ptAction))
                {
                    self.report_actions.push_back((key, "activate", row.into()));
                }
            }
            NM_RETURN => {
                if let Some(row) = report.focused_or_selected(hwnd) {
                    self.report_actions.push_back((key, "activate", row.into()));
                }
            }
            LVN_COLUMNCLICK => {
                // SAFETY: This ListView notification provides NMLISTVIEW.
                let details = unsafe { &*(address as *const NMLISTVIEW) };
                if let Some(column) = report.column_at(details.iSubItem) {
                    self.report_actions
                        .push_back((key, "column-press", column.into()));
                }
            }
            _ => {}
        }
        if was_idle && !(self.report_selection.is_empty() && self.report_actions.is_empty()) {
            self.queue(REPORT_EVENTS, "queue report input")?;
        }
        Ok(())
    }

    fn drain_reports(&mut self) -> Result<()> {
        for key in std::mem::take(&mut self.report_selection) {
            self.report_selected(key)?;
        }
        while let Some((key, event, value)) = self.report_actions.pop_front() {
            self.report_event(key, event, value)?;
        }
        Ok(())
    }

    pub(crate) fn report_selected(&mut self, key: Key) -> Result<()> {
        if !self.select_key(key) {
            return Ok(());
        }
        let Some((hwnd, report)) = self.surface.current().and_then(|s| s.report(key)) else {
            return Ok(());
        };
        if report.selection_changed(hwnd) {
            let value = report.selection(hwnd).unwrap_or("").to_owned();
            let mut dirty_mark = None;
            if self.pump_state != PumpState::Idle {
                dirty_mark = Some((key, self.dirty.mark_dirty(key)));
            }
            if let Some((node, listener)) = self.tree.event(key, "change") {
                if listener.kind != 1 {
                    return Err("report event change requires a text listener".into());
                }
                self.enqueue_and_step(QueuedEvent::with_post(
                    Event::Turn {
                        node,
                        handler: listener.handler,
                        payload: value.into_bytes(),
                    },
                    dirty_mark,
                    PostTurn::RestoreReport(key),
                ))?;
            } else if let Some((key, seq)) = dirty_mark {
                self.dirty.defer_clear_after_inflight(key, seq);
            } else if self.select_key(key)
                && let Some((hwnd, report)) = self.surface.current().and_then(|s| s.report(key))
            {
                report.restore(hwnd)?;
            }
        }
        Ok(())
    }

    pub(crate) fn report_event(&mut self, key: Key, name: &str, value: String) -> Result<()> {
        if !self.select_key(key) || self.surface.current().and_then(|s| s.report(key)).is_none() {
            return Ok(());
        }
        if let Some((node, listener)) = self.tree.event(key, name) {
            if listener.kind != 1 {
                return Err(format!("report event {name} requires a text listener"));
            }
            self.deliver(Event::Turn {
                node,
                handler: listener.handler,
                payload: value.into_bytes(),
            })?;
            self.drain_private()?;
        }
        Ok(())
    }

    fn queue_grid(&self) -> Result<()> {
        self.queue(GRID_EVENTS, "queue grid input")
    }

    fn drain_grid(&mut self) -> Result<()> {
        for key in std::mem::take(&mut self.focus_departures) {
            if self.select_key(key)
                && let Some(surface) = self.surface.current_mut()
                && let Some((hwnd, grid)) = surface.grid_mut(key)
            {
                // SAFETY: Query the focus of the calling UI thread.
                if !grid.editing(unsafe { GetFocus() }) {
                    grid.cancel(hwnd, false);
                }
            }
        }
        while let Some(intent) = self.grid_intents.pop_front() {
            self.deliver_grid(intent)?;
        }
        Ok(())
    }

    fn automation_actions(&mut self) -> Result<()> {
        // Automation actions are never drained while a turn is InFlight or Applying (§4.10).
        if self.pump_state != PumpState::Idle {
            return Ok(());
        }
        let actions: Vec<_> = self
            .surface
            .surfaces_mut()
            .flat_map(crate::view::Surface::automation_actions)
            .collect();
        let previous = self.surface.selected();
        for (key, action) in actions {
            if !self.select_key(key) {
                continue;
            }
            let intent = match self.surface.current_mut().and_then(|s| s.grid_mut(key)) {
                Some((hwnd, grid)) => grid.automation_action(key, hwnd, action)?,
                None => continue,
            };
            if let Some(intent) = intent {
                self.deliver_grid(intent)?;
            } else if let Some(surface) = self.surface.current_mut() {
                surface.refresh_grid(&self.tree, key)?;
            }
        }
        self.surface.select(previous);
        Ok(())
    }

    fn deliver_grid(&mut self, intent: GridIntent) -> Result<()> {
        if !self.select_key(intent.grid) {
            return Ok(());
        }
        let Some((_, grid)) = self.surface.current().and_then(|s| s.grid(intent.grid)) else {
            return Ok(());
        };
        if let Some((node, listener, draft)) = grid.resolve(intent) {
            if listener.kind != 1 {
                return Err("grid edits require a text listener".into());
            }
            self.deliver(Event::Turn {
                node,
                handler: listener.handler,
                payload: draft.into_bytes(),
            })?;
            self.drain_private()?;
        }
        Ok(())
    }

    fn grid_keyboard(&mut self, handle: HWND, key: u16) -> Result<bool> {
        const V_KEY: u16 = b'V' as u16;
        if !matches!(
            key,
            VK_RETURN | VK_ESCAPE | VK_TAB | VK_F2 | VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | V_KEY
        ) {
            return Ok(false);
        }
        let Some(surface) = self.surface.current_mut() else {
            return Ok(false);
        };
        let Some(grid_key) = surface.grid_key(handle) else {
            return Ok(false);
        };
        let (root, font) = surface.grid_coordinates();
        let (hwnd, grid) = surface.grid_mut(grid_key).unwrap();
        // SAFETY: The key modifiers refer to this UI thread's input queue.
        let shift = unsafe { GetKeyState(VK_SHIFT as i32) < 0 };
        let editing = grid.editing(handle);
        if key == VK_TAB {
            grid.cancel(hwnd, true);
            // SAFETY: The root and grid are live HWNDs on the UI thread.
            unsafe { SetFocus(GetNextDlgTabItem(root, hwnd, i32::from(shift))) };
        } else if editing {
            match key {
                VK_RETURN | VK_ESCAPE if grid.composition() => return Ok(false),
                VK_RETURN => {
                    if let Some(intent) = grid.commit(grid_key, hwnd) {
                        self.grid_intents.push_back(intent);
                        return self.queue_grid().map(|()| true);
                    }
                }
                VK_ESCAPE => grid.cancel(hwnd, true),
                _ => return Ok(false),
            }
        } else {
            match key {
                VK_RETURN | VK_F2 => grid.begin(hwnd, root, font)?,
                VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN => grid.navigate(hwnd, key, shift)?,
                V_KEY if grid.accepts_paste() => {
                    // SAFETY: The modifiers refer to this UI thread's input queue.
                    let paste = unsafe {
                        GetKeyState(VK_CONTROL as i32) < 0 && GetKeyState(VK_MENU as i32) >= 0
                    };
                    if !paste {
                        return Ok(false);
                    }
                    if let Some(intent) = grid.paste_native(grid_key, root) {
                        self.grid_intents.push_back(intent);
                        return self.queue_grid().map(|()| true);
                    }
                }
                _ => return Ok(false),
            }
        }
        surface.refresh_grid(&self.tree, grid_key)?;
        Ok(true)
    }

    unsafe fn grid_notify(&mut self, address: LPARAM) -> Result<()> {
        // SAFETY: A nonzero WM_NOTIFY lParam points to an NMHDR.
        let header = unsafe { &*(address as *const NMHDR) };
        let Some(surface) = self.surface.current_mut() else {
            return Ok(());
        };
        let Some(key) = surface.key(header.hwndFrom) else {
            return Ok(());
        };
        let (root, font) = surface.grid_coordinates();
        let Some((hwnd, grid)) = surface.grid_mut(key) else {
            return Ok(());
        };
        match header.code {
            NM_CLICK | NM_DBLCLK => {
                // SAFETY: These ListView pointer notifications provide NMITEMACTIVATE.
                let details = unsafe { &*(address as *const NMITEMACTIVATE) };
                if grid.click(hwnd, details.ptAction)? && header.code == NM_DBLCLK {
                    grid.begin(hwnd, root, font)?;
                }
            }
            LVN_ENDSCROLL => {
                grid.position_editor(hwnd, root);
                grid.publish_automation(hwnd);
                return Ok(());
            }
            _ => return Ok(()),
        }
        surface.refresh_grid(&self.tree, key)
    }

    fn dropped(&mut self, point: Option<POINT>, paths: Vec<PathBuf>) -> Result<()> {
        let target = point
            .and_then(|point| {
                self.surface
                    .current()
                    .and_then(|s| s.drop_target(&self.tree, point))
            })
            .unwrap_or(self.surface.selected());
        if let Some((node, listener)) = self.tree.event(target, "drop") {
            self.effects.deliver_paths(node, listener.handler, paths)?;
        }
        Ok(())
    }
}

const APPLY_TREE_INTENT: u32 = WM_APP + 5;

fn read_reference(op: u8, reader: &mut Reader<'_>) -> Result<()> {
    match op {
        1..=5 => {}
        6 => {
            reader.raw(3)?;
        }
        7 => {
            for _ in 0..2 {
                if reader.u8()? == 3 {
                    reader.u32()?;
                }
            }
            reader.u8()?;
        }
        _ => return Err(format!("unknown reference operation {op}")),
    }
    Ok(())
}

/// `ROC_WINDOWS_FULL_SYNC=1` syncs every batch with the full reference
/// walk instead of only what changed, to tell an incremental sync bug from
/// an app bug, or to measure what incremental sync saves.
/// What the budget sentry remembers between syncs. It reads each sync
/// from the shared probe (`recording::SyncProbes`).
#[derive(Default)]
struct Sentry {
    limit: crate::work::sentry::RateLimit,
    /// Syncs watched so far.
    syncs: u64,
    /// The last line logged, for tests.
    last: Option<String>,
}

/// The budget sentry watches real apps, never specs, which assert their
/// own budgets. It is on in dev builds (`windows.roc dev`) and off in
/// a shipped app. `ROC_HOST_BUDGET_SENTRY=0` turns it off and `=1` on.
/// Whether this run prints to stderr for a developer to read: a dev
/// build (the sentry, `dbg`), a recording (its path and summary), or a
/// sentry forced on.
fn speaks_on_stderr(mode: ExecutionMode) -> bool {
    mode == ExecutionMode::Development
        || std::env::var_os("ROC_HOST_OBSERVE").is_some_and(|value| !value.is_empty())
        || std::env::var("ROC_HOST_BUDGET_SENTRY").as_deref() == Ok("1")
        || std::env::args_os().any(|arg| {
            arg.to_str()
                .is_some_and(|arg| arg.starts_with("--host-observe"))
        })
}

fn sentry_enabled(driven: bool) -> bool {
    if driven {
        return false;
    }
    match std::env::var("ROC_HOST_BUDGET_SENTRY").as_deref() {
        Ok("1") => true,
        Ok("0") => false,
        _ => execution_mode() == Ok(ExecutionMode::Development),
    }
}

/// A node's tag and child-index path from the root: `ui-text [0, 2, 7]`.
fn describe_node(tree: &Tree, key: Key) -> String {
    let node = tree.node(key);
    let tag = match &node.kind {
        crate::wire::Kind::Element(tag) => tag.as_str(),
        crate::wire::Kind::Text => "#text",
        crate::wire::Kind::Comment => "#comment",
    };
    let mut path = Vec::new();
    let mut at = key;
    while let Some(parent) = tree.parent(at) {
        let index = tree
            .node(parent)
            .children
            .iter()
            .position(|&child| child == at);
        path.push(index.unwrap_or(usize::MAX));
        at = parent;
    }
    path.reverse();
    format!("{tag} {path:?}")
}

fn full_sync() -> bool {
    static FULL: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *FULL
        .get_or_init(|| std::env::var_os("ROC_WINDOWS_FULL_SYNC").is_some_and(|value| value == "1"))
}

/// Whether a view command can add, remove or move nodes or listeners.
/// Those turns sync at once, so raster bindings, exits and window changes
/// keep their per-turn order; text and attribute turns may share a sync.
/// Opcode 11 adds a listener. It changes no child list, but routing and
/// raster binding read listeners, so a turn with one still syncs at once.
const LISTEN: u8 = 11;

fn effect_event(payload: Vec<u8>) -> Event {
    Event::Turn {
        node: EFFECT_NODE,
        handler: 0,
        payload,
    }
}

fn modifiers() -> u8 {
    // SAFETY: These are documented virtual-key constants.
    unsafe {
        u8::from(GetKeyState(i32::from(VK_SHIFT)) < 0)
            | u8::from(GetKeyState(i32::from(VK_CONTROL)) < 0) << 1
            | u8::from(GetKeyState(i32::from(VK_MENU)) < 0) << 2
    }
}

fn app_name() -> String {
    if let Ok(Some(bytes)) = embedded_app_data(APP_NAME, 64)
        && bytes.iter().all(|&byte| (b' '..=b'~').contains(&byte))
        && let Ok(title) = std::str::from_utf8(bytes)
    {
        return title.to_owned();
    }
    std::env::current_exe()
        .ok()
        .and_then(|path| {
            path.file_stem()
                .map(|name| name.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| "Roc application".into())
}

pub(crate) fn report_error(error: &str) {
    eprintln!("roc-native-windows: {error}");
    if execution_mode() == Ok(ExecutionMode::Scenario) || !error_dialogs_allowed() {
        return;
    }
    let text = wide(error);
    // SAFETY: Both strings are terminated and live for the modal call.
    unsafe {
        MessageBoxW(
            null_mut(),
            text.as_ptr(),
            w!("Roc application stopped"),
            MB_ICONERROR | MB_OK,
        )
    };
}

/// Whether a fatal error may stop for a message box. An unattended run
/// (CI, a redirected stdin or stdout, or `ROC_WINDOWS_NO_DIALOGS=1`) prints
/// to stderr only, so nothing waits on a click that will never come. A
/// double-clicked app has no standard handles at all, and keeps its box.
fn error_dialogs_allowed() -> bool {
    use windows_sys::Win32::System::Console::{STD_INPUT_HANDLE, STD_OUTPUT_HANDLE};
    let set = |name: &str| std::env::var_os(name).is_some_and(|value| !value.is_empty());
    !unattended(
        set("CI"),
        std::env::var_os("ROC_WINDOWS_NO_DIALOGS").is_some_and(|value| value == "1"),
        redirected(STD_INPUT_HANDLE) || redirected(STD_OUTPUT_HANDLE),
    )
}

fn unattended(ci: bool, no_dialogs: bool, redirected: bool) -> bool {
    ci || no_dialogs || redirected
}

/// Whether a standard handle was handed a pipe or file by the launcher.
/// A missing handle (a GUI app started from Explorer) or a console is not.
fn redirected(which: windows_sys::Win32::System::Console::STD_HANDLE) -> bool {
    use windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE;
    use windows_sys::Win32::Storage::FileSystem::{FILE_TYPE_DISK, FILE_TYPE_PIPE, GetFileType};
    use windows_sys::Win32::System::Console::GetStdHandle;
    // SAFETY: GetStdHandle takes no pointers; GetFileType accepts any handle
    // value and reports FILE_TYPE_UNKNOWN for one it cannot classify.
    unsafe {
        let handle = GetStdHandle(which);
        !handle.is_null()
            && handle != INVALID_HANDLE_VALUE
            && matches!(GetFileType(handle), FILE_TYPE_DISK | FILE_TYPE_PIPE)
    }
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn SetErrorMode(mode: u32) -> u32;
    fn WerSetFlags(flags: u32) -> i32;
}

/// Keep a scenario run unattended even when it crashes: no critical-error
/// or GP-fault box, and no Windows Error Reporting UI, so a failing test
/// ends with an exit status instead of a dialog nobody will dismiss.
fn suppress_crash_ui() {
    const SEM_FAILCRITICALERRORS: u32 = 0x0001;
    const SEM_NOGPFAULTERRORBOX: u32 = 0x0002;
    const WER_FAULT_REPORTING_NO_UI: u32 = 0x0020;
    const FLAGS: u32 = SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX;
    // SAFETY: Both calls take plain flags and only change this process's
    // error-reporting behavior. SetErrorMode returns the prior mode, which
    // the second call keeps alongside the new flags.
    unsafe {
        let previous = SetErrorMode(FLAGS);
        SetErrorMode(previous | FLAGS);
        // Best effort: without it the process still exits, after the WER UI.
        let _ = WerSetFlags(WER_FAULT_REPORTING_NO_UI);
    }
}

pub(crate) fn create_window(title: &str) -> Result<OwnedWindow> {
    let title = wide(title);
    // SAFETY: The class and caption are valid terminated strings on this UI thread.
    let handle = unsafe {
        CreateWindowExW(
            WS_EX_CONTROLPARENT,
            WINDOW_CLASS,
            title.as_ptr(),
            WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | WS_VSCROLL,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            640,
            520,
            null_mut(),
            null_mut(),
            GetModuleHandleW(null()),
            null::<c_void>(),
        )
    };
    if handle.is_null() {
        Err(last_error("create Roc window"))
    } else {
        Ok(OwnedWindow(handle))
    }
}

fn create_pump() -> Result<OwnedWindow> {
    // SAFETY: The message-only HWND and timer live for the entire app.
    unsafe {
        let pump = CreateWindowExW(
            0,
            WINDOW_CLASS,
            w!(""),
            0,
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            null_mut(),
            GetModuleHandleW(null()),
            null(),
        );
        if pump.is_null() {
            return Err(last_error("create the Roc event pump"));
        }
        let pump = OwnedWindow(pump);
        if SetTimer(pump.0, PUMP, PUMP_MS, None) == 0 {
            return Err(last_error("start the Roc event pump"));
        }
        Ok(pump)
    }
}

/// Register the window class and common controls once, on the UI thread,
/// before any window is created.
fn register_class() -> Result<()> {
    // SAFETY: Initialization copies the control classes it reads.
    unsafe {
        let controls = INITCOMMONCONTROLSEX {
            dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
            dwICC: ICC_STANDARD_CLASSES
                | ICC_LISTVIEW_CLASSES
                | ICC_BAR_CLASSES
                | ICC_TREEVIEW_CLASSES,
        };
        if InitCommonControlsEx(&controls) == 0 {
            return Err(last_error("initialize Windows common controls"));
        }
    }
    register_window_class()
}

fn register_window_class() -> Result<()> {
    // SAFETY: Registration copies the class description.
    unsafe {
        let instance = GetModuleHandleW(null());
        let window_class = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(window_proc),
            hInstance: instance,
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            hbrBackground: (COLOR_WINDOW + 1) as _,
            lpszClassName: WINDOW_CLASS,
            ..WNDCLASSEXW::default()
        };
        if RegisterClassExW(&window_class) == 0 {
            return Err(last_error("register Roc window class"));
        }
        Ok(())
    }
}

/// Register the window class for native tests, which run on many threads.
/// Their activation context loads Common Controls 6, which registers its
/// classes on first use; the test binary's own import is version 5.
#[cfg(test)]
pub(crate) fn register_test_class() {
    crate::test_host::common_controls_v6();
    static REGISTERED: std::sync::Once = std::sync::Once::new();
    REGISTERED.call_once(|| register_window_class().unwrap());
}

fn run() -> Result<i32> {
    let mode = execution_mode()?;
    if mode == ExecutionMode::Scenario {
        suppress_crash_ui();
    }
    if mode != ExecutionMode::Scenario && speaks_on_stderr(mode) {
        crate::win32::console::reach_parent_console();
    }
    crate::observe::name_thread("ui");
    crate::observe::start_from_environment();
    install_panic_hook();
    let _accessibility = crate::accessibility::enter_apartment()?;
    let _ole = crate::win32::com::Apartment::ole().ok();
    register_class()?;
    let title = app_name();
    let window = create_window(&title)?;
    let result = if mode == ExecutionMode::Scenario {
        let path = std::env::var_os("ROC_WINDOWS_SPEC")
            .ok_or("launch scenario executables through windows.roc test or record")?;
        spec_run::run(window, &PathBuf::from(path)).map(|()| 0)
    } else {
        mount(window, None).and_then(|()| run_message_loop(mode))
    };
    clear_app();
    // Every spec ends with a live-resource report of zero: once the page
    // and every job are gone, so is every host-owned handle.
    let result = match result {
        Ok(code) if mode == ExecutionMode::Scenario => {
            let live = crate::effects::handles::exit_report(std::time::Duration::from_secs(5));
            if live.is_empty() {
                Ok(code)
            } else {
                Err(format!(
                    "host resources still live at exit: {}",
                    crate::effects::handles::describe(&live)
                ))
            }
        }
        other => other,
    };
    let result = match FAILURE.with(|failure| failure.borrow_mut().take()) {
        Some(error) => Err(error),
        None => result,
    };
    stop_recording(mode, &result);
    result
}

/// Finish the observatory's capture as `run` ends. A failed spec is a
/// finished run; any other error ends the app like a crash.
fn stop_recording(mode: ExecutionMode, result: &Result<i32>) {
    use crate::observe::{Ending, LogLevel, Record};
    let ending = match result {
        Ok(RELOAD_EXIT) if mode == ExecutionMode::Development => Ending::Reload,
        Ok(_) => Ending::Normal,
        Err(error) => {
            let scenario = mode == ExecutionMode::Scenario;
            if crate::observe::on() {
                crate::observe::emit(Record::Log {
                    at: crate::work::ticks(),
                    level: if scenario {
                        LogLevel::Notice
                    } else {
                        LogLevel::Crash
                    },
                    text: error.clone(),
                });
            }
            if scenario {
                Ending::Normal
            } else {
                Ending::Crashed
            }
        }
    };
    crate::observe::stop(ending);
}

/// Record a host panic and finish the capture before the process ends.
/// Release builds abort on a panic, after this hook runs. A panic that
/// unwinds on a worker thread leaves the app running, so it only logs.
fn install_panic_hook() {
    static INSTALLED: std::sync::Once = std::sync::Once::new();
    INSTALLED.call_once(|| {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            if crate::observe::on() {
                crate::observe::emit(crate::observe::Record::Log {
                    at: crate::work::ticks(),
                    level: crate::observe::LogLevel::Crash,
                    text: format!("host panic: {info}"),
                });
            }
            previous(info);
            if cfg!(panic = "abort") || crate::abi::on_main_thread() {
                crate::observe::stop(crate::observe::Ending::Crashed);
            }
        }));
    });
}

enum ReplayStep {
    None,
    Dispatched,
    Exit(i32),
}

fn run_message_loop(mode: ExecutionMode) -> Result<i32> {
    let mut message = MSG::default();
    // SAFETY: Translate and dispatch messages from this thread's own queue.
    unsafe {
        loop {
            crate::accessibility::disconnect_retired();
            match replay_next_held_input(mode)? {
                ReplayStep::Exit(status) => return Ok(status),
                ReplayStep::Dispatched => continue,
                ReplayStep::None => {}
            }
            match GetMessageW(&mut message, null_mut(), 0, 0) {
                -1 => return Err(last_error("read the Windows message queue")),
                0 if message.wParam == 0 => return Ok(0),
                0 => return Err("Windows event loop terminated with an error".into()),
                _ => {}
            }
            if hold_if_client_input(&message) {
                continue;
            }
            if let Some(status) = dispatch_loop_message(mode, &message)? {
                return Ok(status);
            }
        }
    }
}

/// While a live turn is `InFlight` (or older held input is still waiting to
/// replay), capture client input untranslated and undispatched with the thread's
/// keyboard state snapshot so Win32 never spins on left-behind input (§4.10).
fn hold_if_client_input(message: &MSG) -> bool {
    if !is_client_input(message.message) {
        return false;
    }
    APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return false;
        };
        let Some(app) = state.as_mut() else {
            return false;
        };
        if app.driven {
            return false;
        }
        if app.pump_state == PumpState::Idle && app.held_input.is_empty() {
            return false;
        }
        let mut key_state = [0u8; 256];
        // SAFETY: `key_state` is a writable 256-byte buffer on this UI thread.
        unsafe { GetKeyboardState(key_state.as_mut_ptr()) };
        app.held_input.push(*message, key_state);
        true
    })
}

/// Pop and replay one held client input message when the pump is `Idle` and
/// outside any modal loop (§4.10).
///
/// # Safety
/// Must be called on the UI thread with `APP` not borrowed.
unsafe fn replay_next_held_input(mode: ExecutionMode) -> Result<ReplayStep> {
    let next = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return None;
        };
        let app = state.as_mut()?;
        if app.driven || app.pump_state != PumpState::Idle || app.in_modal() {
            return None;
        }
        app.held_input.pop_front()
    });
    let Some(held) = next else {
        return Ok(ReplayStep::None);
    };
    let mut live_key_state = [0u8; 256];
    // SAFETY: Save and restore this UI thread's keyboard state around replaying
    // the held message with the keyboard state captured when it was removed.
    unsafe {
        let saved = GetKeyboardState(live_key_state.as_mut_ptr()) != 0;
        SetKeyboardState(held.key_state.as_ptr());
        let result = dispatch_loop_message(mode, &held.msg);
        if saved {
            SetKeyboardState(live_key_state.as_ptr());
        }
        match result? {
            Some(status) => Ok(ReplayStep::Exit(status)),
            None => Ok(ReplayStep::Dispatched),
        }
    }
}

/// Route, translate, and dispatch one message from the UI message loop.
///
/// # Safety
/// Call on the UI thread with a message from its queue (or a held replay copy).
unsafe fn dispatch_loop_message(mode: ExecutionMode, message: &MSG) -> Result<Option<i32>> {
    if mode == ExecutionMode::Development && reload_requested(message) {
        return Ok(Some(RELOAD_EXIT));
    }
    // Timers (the pump's own, and caret blinks), paints, and passive
    // cursor/hit-test traffic leave no work for the pump; pointer
    // handlers and turns rearm it directly when work is queued.
    if !matches!(
        message.message,
        WM_TIMER
            | WM_SYSTIMER
            | WM_PAINT
            | WM_MOUSEMOVE
            | WM_NCHITTEST
            | WM_SETCURSOR
            | WM_NCMOUSEMOVE
            | WM_MOUSEHOVER
            | WM_MOUSELEAVE
    ) {
        wake_app();
    }
    let (owner, native, handled) = route_key(message)?;
    if handled {
        return Ok(None);
    }
    // SAFETY: `message` belongs to this UI thread's message queue.
    unsafe {
        if owner.is_null() || native || IsDialogMessageW(owner, message) == 0 {
            recording::input_received(message.message, message.time);
            dispatch(message);
        }
    }
    Ok(None)
}

/// Translate and dispatch one message from the loop, timed as a `message`
/// span; a paint is also its own tick and the end of input latency.
///
/// # Safety
/// Call on the UI thread with a message from its own queue.
unsafe fn dispatch(message: &MSG) {
    let paint = message.message == WM_PAINT;
    let _tick = paint.then(|| recording::tick(crate::observe::TickKind::Paint));
    let full = crate::observe::admits(crate::observe::Detail::Full);
    let start = if full { crate::work::ticks() } else { 0 };
    let before = if full { recording::last_tick() } else { 0 };
    {
        let _message = crate::work::span_with(crate::work::Span::Message, message.message.into());
        let _paint = paint.then(|| {
            (
                crate::work::paint(message.hwnd as usize),
                crate::work::span(crate::work::Span::Paint),
            )
        });
        // SAFETY: The caller passes a message from this thread's queue.
        unsafe {
            TranslateMessage(message);
            DispatchMessageW(message);
        }
    }
    if full {
        // A message that opened a tick (a delivery, a paint) belongs to it.
        let tick = match recording::current_tick() {
            0 => Some(recording::last_tick()).filter(|&tick| tick != before),
            tick => Some(tick),
        };
        crate::observe::emit(crate::observe::Record::Message {
            tick: tick.unwrap_or(0),
            msg: message.message,
            hwnd: message.hwnd as u64,
            start,
            end: crate::work::ticks(),
        });
    }
    if paint {
        recording::painted(crate::work::ticks());
    }
}

/// Any message may leave work for the pump: input to drain, a paced move,
/// a notification. Rearm it unless the app is busy in a nested call.
fn wake_app() {
    APP.with(|state| {
        if let Ok(mut state) = state.try_borrow_mut()
            && let Some(app) = &mut *state
        {
            app.wake();
        }
    });
}

fn reload_requested(message: &MSG) -> bool {
    message.message == WM_KEYDOWN
        && message.wParam == usize::from(b'R')
        && message.lParam & (1 << 30) == 0
        && modifiers() == 2
        && APP.with(|state| {
            state.borrow().as_ref().is_some_and(|app| {
                app.surface.for_handle(message.hwnd).is_some()
                    || app.calendar_owner(message.hwnd).is_some()
            })
        })
}

fn route_key(message: &MSG) -> Result<(HWND, bool, bool)> {
    let unrelated = (null_mut(), false, false);
    if !(WM_KEYFIRST..=WM_KEYLAST).contains(&message.message) {
        return Ok(unrelated);
    }
    APP.with(|state| {
        let mut state = state.borrow_mut();
        let Some(app) = state.as_mut() else {
            return Ok(unrelated);
        };
        if let Some(owner) = app.calendar_owner(message.hwnd) {
            let calendar = app.calendars.get_mut(&owner).unwrap();
            let dialog = calendar.handle();
            let handled = if message.message == WM_KEYDOWN && modifiers() == 0 {
                let action =
                    calendar.key(message.wParam as u16, message.lParam & (1 << 30) != 0)?;
                app.calendar_action(owner, action)?
            } else {
                false
            };
            return Ok((dialog, false, handled));
        }
        let Some(id) = app.surface.for_handle(message.hwnd) else {
            return Ok(unrelated);
        };
        let owner = app.surface.handle(id).expect("native route is mounted");
        if app.window_blocked(id) {
            return Ok((owner, false, true));
        }
        if app.select_surface(id).is_err() {
            return Ok(unrelated);
        }
        // Composited `prim-*` scenes handle Tab, Enter, Space, arrows, and IME
        // directly in `SceneHost` rather than through Win32 `IsDialogMessageW`.
        if app
            .surface
            .at(id)
            .is_some_and(crate::view::Surface::has_scene_host)
            || crate::scene::lookup_host(message.hwnd).is_some()
        {
            return Ok((owner, true, false));
        }
        if message.message == WM_SYSKEYDOWN
            && message.wParam as u16 == VK_F4
            && message.lParam & (1 << 29) != 0
            && app.surface.is_fullscreen(id)
        {
            if message.lParam & (1 << 30) == 0 {
                app.request_close(id)?;
            }
            return Ok((owner, false, true));
        }
        if message.message == WM_SYSKEYDOWN
            && message.wParam as u16 == VK_DOWN
            && message.lParam & (1 << 29) != 0
            && message.lParam & (1 << 30) == 0
        {
            // SAFETY: Query the focus on this UI thread.
            let focus = unsafe { GetFocus() };
            if let Some(key) = app.surface.at(id).and_then(|s| s.key(focus))
                && app
                    .surface
                    .at(id)
                    .is_some_and(|s| s.kind(key) == crate::view::Control::MenuButton)
            {
                app.open_menu_button(key);
                return Ok((owner, false, true));
            }
        }
        if app.surface_key(message)? {
            return Ok((owner, false, true));
        }
        if message.message != WM_KEYDOWN {
            return Ok((owner, false, false));
        }
        let key = message.wParam as u16;
        let modifiers = modifiers();
        let plain = modifiers == 0;
        // SAFETY: Query the focus from this UI thread, before native handlers run.
        let focus = unsafe { GetFocus() };
        if plain
            && matches!(key, VK_RETURN | VK_ESCAPE)
            && (app
                .surface
                .at(id)
                .is_some_and(|s| s.editor_composing(focus))
                || modal::has_open_popup(focus))
        {
            return Ok((owner, true, false));
        }
        if plain
            && message.lParam & (1 << 30) == 0
            && let Some(focused_key) = app.surface.at(id).and_then(|s| s.key(focus))
        {
            use crate::view::Control;
            let focused_kind = app.surface.at(id).map(|s| s.kind(focused_key));
            if let (Some(Control::MenuButton), VK_RETURN | VK_DOWN) = (focused_kind, key) {
                app.open_menu_button(focused_key);
                return Ok((owner, false, true));
            }
        }
        if key == VK_RETURN
            && plain
            && app
                .surface
                .at(id)
                .and_then(|s| s.calendar_origin(focus))
                .is_some()
        {
            if message.lParam & (1 << 30) == 0 {
                app.open_calendar(focus)?;
            }
            return Ok((owner, false, true));
        }
        if app.grid_keyboard(message.hwnd, key)? {
            return Ok((owner, false, true));
        }
        // Commit before the dialog manager chooses the next Tab stop. A date
        // handler can enable a following field or move focus explicitly.
        if key == VK_TAB
            && modifiers <= 1
            && !app
                .surface
                .at(id)
                .is_some_and(|s| s.editor_composing(focus))
            && app.commit_civil(focus)?
            && unsafe { GetFocus() } != focus
        {
            return Ok((owner, false, true));
        }
        if plain && matches!(key, VK_RETURN | VK_ESCAPE) {
            let handled = if key == VK_RETURN {
                app.commit_civil(focus)?
            } else {
                app.cancel_civil(focus)?
            };
            if handled {
                return Ok((owner, false, true));
            }
        }
        if key == VK_ESCAPE && app.surface.is_dialog(id) && plain {
            if modal::takes_escape(focus, message) {
                return Ok((owner, true, false));
            }
            if message.lParam & (1 << 30) == 0 {
                app.request_close(id)?;
            }
            return Ok((owner, false, true));
        }
        let native = app.surface.at(id).is_some_and(|surface| {
            (key == VK_RETURN
                && surface
                    .key(message.hwnd)
                    .is_some_and(|view| surface.report(view).is_some()))
                || (matches!(key, VK_LEFT | VK_UP | VK_RIGHT | VK_DOWN | VK_HOME | VK_END)
                    && surface.is_split_bar(message.hwnd))
        });
        let handled = if !native && key == VK_RETURN && plain {
            app.enter(focus, Some(message))?
        } else {
            false
        };
        Ok((owner, native, handled))
    })
}

fn mount(window: OwnedWindow, options: Option<SpecOptions>) -> Result<()> {
    APP.with(|state| {
        // The borrow suppresses synchronous notifications during mount.
        let mut state = state.borrow_mut();
        *state = Some(App::start(window, options)?);
        Ok(())
    })
}

fn clear_app() {
    clear_pump_window();
    let app = APP.with(|state| state.borrow_mut().take());
    drop(app);
    crate::shader::shutdown();
    crate::accessibility::disconnect_retired();
}

#[cfg(not(test))]
#[unsafe(no_mangle)]
extern "C" fn main(_argc: i32, _argv: *mut *mut u8) -> i32 {
    crate::abi::register_main_thread();
    match run() {
        Ok(status) => status,
        Err(error) => {
            report_error(&error);
            1
        }
    }
}

pub(crate) unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if Taskbar::queue_if_button_created(hwnd, message) {
        return 0;
    }
    if message == WM_GETOBJECT
        && let Some(deferred) = crate::scene::handle_wm_getobject(hwnd, wparam, lparam)
    {
        return deferred.into_lresult();
    }
    if message == crate::scene::SCENE_CHILD_EVENTS {
        let child_hwnd = wparam as HWND;
        let wire_events = crate::scene::lookup_host(child_hwnd)
            .and_then(|host| {
                host.try_borrow_mut()
                    .ok()
                    .map(|mut h| h.drain_wire_events())
            })
            .unwrap_or_default();
        if !wire_events.is_empty() {
            let (result, pending_a11y) = APP.with(|state| {
                let Ok(mut state) = state.try_borrow_mut() else {
                    return (Ok(()), Vec::new());
                };
                let Some(app) = state.as_mut() else {
                    return (Ok(()), Vec::new());
                };
                if app.driven {
                    return (Ok(()), Vec::new());
                }
                let res = app.deliver_scene_events(wire_events);
                let a11y = app.take_pending_a11y();
                (res, a11y)
            });
            for events in pending_a11y {
                events.raise();
            }
            if let Err(error) = result {
                fail_thread(error);
            }
        }
        return 0;
    }
    if let Some(scene_host) = crate::scene::lookup_host(hwnd) {
        match message {
            WM_PAINT => {
                if let Ok(mut host) = scene_host.try_borrow_mut() {
                    let _ = host.handle_wm_paint();
                    return 0;
                }
            }
            WM_ERASEBKGND => {
                return 1;
            }
            WM_SETCURSOR => {
                if (lparam & 0xFFFF) == 1
                    && let Ok(mut host) = scene_host.try_borrow_mut()
                {
                    let (handled, _) = host.handle_message(message, wparam, lparam);
                    if handled {
                        return 1;
                    }
                }
            }
            WM_TIMER if wparam == crate::scene::SCENE_ANIM_TIMER => {
                if let Ok(mut host) = scene_host.try_borrow_mut() {
                    let _ = host.on_animation_tick();
                }
                return 0;
            }
            WM_LBUTTONDOWN
            | WM_LBUTTONDBLCLK
            | WM_LBUTTONUP
            | WM_RBUTTONDOWN
            | WM_RBUTTONDBLCLK
            | WM_RBUTTONUP
            | WM_MBUTTONDOWN
            | WM_MBUTTONDBLCLK
            | WM_MBUTTONUP
            | WM_MOUSEMOVE
            | WM_MOUSELEAVE
            | WM_MOUSEWHEEL
            | WM_MOUSEHWHEEL
            | WM_CAPTURECHANGED
            | WM_KEYDOWN
            | WM_SYSKEYDOWN
            | WM_KEYUP
            | WM_SYSKEYUP
            | WM_CHAR
            | WM_IME_STARTCOMPOSITION
            | WM_IME_COMPOSITION
            | WM_IME_ENDCOMPOSITION
            | WM_SETFOCUS
            | WM_KILLFOCUS
            | WM_ACTIVATE
            | WM_ENTERMENULOOP
            | WM_EXITMENULOOP
            | WM_ENTERSIZEMOVE
            | WM_EXITSIZEMOVE
            | WM_CANCELMODE
            | WM_POINTERDOWN
            | WM_POINTERUPDATE
            | WM_POINTERUP
            | WM_POINTERCAPTURECHANGED
            | DM_POINTERHITTEST
            | SCENE_A11Y_ACTION => {
                let (handled, a11y_events, wire_events, needs_hwnd_focus) =
                    match scene_host.try_borrow_mut() {
                        Ok(mut host) => {
                            let (handled, a11y) = host.handle_message(message, wparam, lparam);
                            let wire = host.drain_wire_events();
                            let focus_req = host.take_pending_hwnd_focus();
                            (handled, a11y, wire, focus_req)
                        }
                        Err(_) => (false, None, Vec::new(), false),
                    };
                if needs_hwnd_focus {
                    // SAFETY: Claim Win32 keyboard focus for this scene HWND outside borrows.
                    unsafe {
                        SetFocus(hwnd);
                    }
                }
                if let Some(events) = a11y_events {
                    events.raise();
                }
                if !wire_events.is_empty() {
                    let (res, pending_a11y) = APP.with(|state| {
                        let Ok(mut state) = state.try_borrow_mut() else {
                            return (Ok(()), Vec::new());
                        };
                        let Some(app) = state.as_mut() else {
                            return (Ok(()), Vec::new());
                        };
                        if app.driven {
                            return (Ok(()), Vec::new());
                        }
                        if let Some(id) = app.surface.for_handle(hwnd) {
                            if app.window_blocked(id) {
                                return (Ok(()), Vec::new());
                            }
                            let _ = app.select_surface(id);
                        }
                        let res = app.deliver_scene_events(wire_events);
                        let a11y = app.take_pending_a11y();
                        (res, a11y)
                    });
                    for events in pending_a11y {
                        events.raise();
                    }
                    if let Err(error) = res {
                        fail_thread(error);
                    }
                }
                if handled {
                    return 0;
                }
            }
            _ => {}
        }
    }
    let _paint = (message == WM_PAINT).then(|| crate::work::paint(hwnd as usize));
    // SAFETY: The OS calls this on its window's UI thread with documented
    // WPARAM/LPARAM payloads. Nested callbacks skip app state if busy.
    unsafe {
        if message == WM_MOUSEACTIVATE
            && APP.with(|state| {
                state.try_borrow().is_ok_and(|app| {
                    app.as_ref()
                        .is_some_and(|app| app.driven && app.surface.for_handle(hwnd).is_some())
                })
            })
        {
            return MA_NOACTIVATEANDEAT as LRESULT;
        }
        if let Some(result) = crate::theme::ctl_color(message, wparam, lparam) {
            return result;
        }
        if message == WM_ERASEBKGND {
            crate::work::touch(crate::work::Op::Erase, hwnd as usize);
            if crate::theme::erase(hwnd, wparam as HDC) {
                return 1;
            }
        }
        if message == WM_NCPAINT {
            crate::work::touch(crate::work::Op::NcPaint, hwnd as usize);
        }
        if message == WM_SETREDRAW && crate::work::current_sync() != 0 {
            // Never allow a sync to toggle WM_SETREDRAW on a top-level HWND:
            // DefWindowProcW(WM_SETREDRAW, FALSE) clears WS_VISIBLE, which
            // drops the taskbar button and flashes the window frame.
            crate::work::touch(crate::work::Op::RedrawBulk, hwnd as usize);
            debug_assert!(false, "WM_SETREDRAW received by top-level HWND during sync");
        }
        let theme_change = matches!(
            message,
            WM_THEMECHANGED | WM_SYSCOLORCHANGE | WM_SETTINGCHANGE | WM_DWMCOLORIZATIONCOLORCHANGED
        );
        if theme_change {
            // Palettes read the system settings again after a broadcast.
            crate::style::native::system_changed();
            crate::theme::motion::system_changed();
        }
        if message == WM_NOTIFY && lparam != 0 {
            let header = &*(lparam as *const NMHDR);
            if header.code == NM_CUSTOMDRAW
                && let Some(result) = crate::theme::custom_draw(lparam)
            {
                return result;
            }
            if header.code == NM_CUSTOMDRAW {
                let drawn = APP.with(|state| {
                    let state = state.try_borrow().ok()?;
                    let app = state.as_ref()?;
                    let id = app.surface.for_handle(hwnd)?;
                    let surface = app.surface.at(id)?;
                    let key = surface.key(header.hwndFrom)?;
                    let (report, grid) = surface.grid(key)?;
                    let details = &*(lparam as *const NMCUSTOMDRAW);
                    Some(grid.draw(report, details))
                });
                if let Some(result) = drawn {
                    return result;
                }
            }
        }
        if message == TURN_COMPLETE {
            handle_turn_complete(hwnd);
            return 0;
        }
        if message == DIALOG_EVENTS {
            run_queued_dialogs(hwnd);
            return 0;
        }
        if message == MENU_EVENTS {
            run_pending_menu(hwnd);
            return 0;
        }
        match message {
            WM_CLOSE
            | WM_COMMAND
            | WM_CONTEXTMENU
            | WM_NOTIFY
            | REPORT_EVENTS
            | GRID_EVENTS
            | CLOSE_EVENTS
            | WAKE_PUMP
            | WM_SIZE
            | WM_TIMER
            | WM_DPICHANGED
            | WM_VSCROLL
            | WM_HSCROLL
            | WM_MOUSEWHEEL
            | WM_MOUSEHWHEEL
            | WM_DROPFILES
            | WM_THEMECHANGED
            | WM_SYSCOLORCHANGE
            | WM_SETTINGCHANGE
            | WM_DWMCOLORIZATIONCOLORCHANGED
            | APPLY_PENDING_EDIT
            | APPLY_TREE_INTENT
            | SPLIT_PANE_CHANGED
            | WM_ACTIVATE
            | WM_SETFOCUS
            | WM_KILLFOCUS
            | WM_ENTERMENULOOP
            | WM_EXITMENULOOP
            | WM_ENTERSIZEMOVE
            | WM_EXITSIZEMOVE
            | WM_CANCELMODE => {
                let paths = (message == WM_DROPFILES)
                    .then(|| crate::effects::take_drop(wparam as HDROP))
                    .flatten();
                let handled = APP.with(|state| {
                    let Ok(mut state) = state.try_borrow_mut() else {
                        return Ok(false);
                    };
                    let Some(app) = &mut *state else {
                        return Ok(false);
                    };
                    if hwnd == app.pump.0 {
                        match message {
                            WM_TIMER if wparam == PUMP => app.poll()?,
                            WAKE_PUMP => app.wake(),
                            REPORT_EVENTS => app.drain_reports()?,
                            GRID_EVENTS => app.drain_grid()?,
                            CLOSE_EVENTS => app.drain_closes()?,
                            APPLY_TREE_INTENT => {
                                if app.select_key(wparam)
                                    && let Some(intent) = app
                                        .surface
                                        .current_mut()
                                        .and_then(|s| s.tree_intent(wparam))
                                {
                                    app.tree_event(wparam, intent)?;
                                }
                            }
                            _ => return Ok(false),
                        }
                        return Ok(true);
                    }
                    if let Some(owner) = app.calendar_owner(hwnd) {
                        let settings = app.display_settings.read();
                        let calendar = app.calendars.get_mut(&owner).unwrap();
                        let action = match message {
                            WM_CLOSE => CalendarAction::Close,
                            WM_COMMAND if (wparam >> 16) as u32 == BN_CLICKED => {
                                calendar.command(lparam as HWND, wparam as u16)?
                            }
                            WM_DPICHANGED | WM_SETTINGCHANGE => {
                                calendar.settings_changed(settings)?;
                                CalendarAction::Ignore
                            }
                            _ => CalendarAction::Ignore,
                        };
                        return app.calendar_action(owner, action);
                    }
                    if theme_change {
                        if message == WM_SETTINGCHANGE {
                            app.surface
                                .display_preferences(&app.tree, app.display_settings.read())?;
                        }
                        if let Some(surface) = app
                            .surface
                            .for_handle(hwnd)
                            .and_then(|id| app.surface.at_mut(id))
                        {
                            surface.theme_changed(&app.tree)?;
                        }
                        app.sync_system_facts()?;
                        // Let standard controls and dialogs refresh their native theme resources.
                        return Ok(false);
                    }
                    let Some(id) = app.surface.for_handle(hwnd) else {
                        return Ok(false);
                    };
                    let blocked = app.window_blocked(id);
                    if blocked
                        && matches!(
                            message,
                            WM_CLOSE
                                | WM_COMMAND
                                | WM_NOTIFY
                                | WM_VSCROLL
                                | WM_HSCROLL
                                | WM_MOUSEWHEEL
                                | WM_DROPFILES
                        )
                    {
                        return Ok(true);
                    }
                    if !blocked && app.select_surface(id).is_err() {
                        return Ok(false);
                    }
                    match message {
                        WM_CLOSE => app.request_close(id)?,
                        WM_COMMAND
                            if lparam == 0
                                && (wparam as u16) == IDCANCEL as u16
                                && app.surface.is_dialog(id)
                                && !app.driven =>
                        {
                            app.request_close(id)?;
                        }
                        WM_COMMAND if lparam != 0 && !app.driven => {
                            let source = lparam as HWND;
                            let notification = (wparam >> 16) as u16;
                            app.command(source, notification)?;
                        }
                        WM_CONTEXTMENU if !app.driven => {
                            let target = wparam as HWND;
                            let screen_pt = POINT {
                                x: (lparam as i16) as i32,
                                y: ((lparam >> 16) as i16) as i32,
                            };
                            if !app.open_context_menu(id, target, screen_pt) {
                                return Ok(false);
                            }
                        }
                        APPLY_PENDING_EDIT => {
                            let handle = lparam as HWND;
                            if app.pump_state != PumpState::Idle {
                                app.pending_edits.push((id, handle as usize));
                            } else {
                                if let Some(surface) = app.surface.at_mut(id) {
                                    surface.settle_edit(handle);
                                }
                                if !blocked && GetFocus() != handle && !composing(handle) {
                                    app.commit_civil(handle)?;
                                }
                            }
                        }
                        WM_NOTIFY if lparam != 0 && !app.driven => {
                            let header = &*(lparam as *const NMHDR);
                            if matches!(header.code, NM_SETFOCUS | NM_KILLFOCUS) {
                                app.dirty.bump_focus();
                                return Ok(false);
                            }
                            match header.code {
                                TVN_SELCHANGEDW | TVN_ITEMEXPANDINGW | TVN_ITEMEXPANDEDW => {
                                    if let Some(surface) = app.surface.at_mut(id)
                                        && let Some(key) = surface.key(header.hwndFrom)
                                        && surface.kind(key) == crate::view::Control::TreeView
                                    {
                                        let native = &*(lparam as *const NMTREEVIEWW);
                                        if surface.tree_notification(
                                            key,
                                            header.code,
                                            native.itemNew.hItem,
                                            native.action,
                                        ) && PostMessageW(app.pump.0, APPLY_TREE_INTENT, key, 0)
                                            == 0
                                        {
                                            return Err(last_error("dispatch native tree intent"));
                                        }
                                    }
                                }
                                _ => {
                                    app.report_notify(lparam)?;
                                    app.grid_notify(lparam)?;
                                }
                            }
                        }
                        WM_SIZE => {
                            if let Some(surface) = app.surface.at_mut(id) {
                                surface.arrange(&app.tree)?;
                                surface.reveal_focus(&app.tree, true)?;
                            }
                        }
                        WM_DPICHANGED => {
                            let rect = &*(lparam as *const RECT);
                            crate::native::set_window_pos(
                                hwnd,
                                null_mut(),
                                rect.left,
                                rect.top,
                                rect.right - rect.left,
                                rect.bottom - rect.top,
                                SWP_NOZORDER | SWP_NOACTIVATE,
                            );
                            if let Some(surface) = app.surface.at_mut(id) {
                                surface.dpi_changed(&app.tree)?;
                            }
                            app.surface.sync_icons(id);
                            app.sync_system_facts()?;
                        }
                        WM_VSCROLL => {
                            if let Some(surface) = app.surface.at_mut(id) {
                                surface.scroll(&app.tree, wparam as u16, None)?;
                            }
                        }
                        WM_MOUSEWHEEL => {
                            if let Some(surface) = app.surface.at_mut(id) {
                                let delta = (wparam >> 16) as i16;
                                let pt = POINT {
                                    x: (lparam & 0xffff) as i16 as i32,
                                    y: ((lparam >> 16) & 0xffff) as i16 as i32,
                                };
                                if !surface.wheel_at(pt, true, delta) {
                                    surface.scroll(&app.tree, 0, Some(delta))?;
                                }
                            }
                        }
                        WM_MOUSEHWHEEL => {
                            if let Some(surface) = app.surface.at_mut(id) {
                                let delta = (wparam >> 16) as i16;
                                let pt = POINT {
                                    x: (lparam & 0xffff) as i16 as i32,
                                    y: ((lparam >> 16) & 0xffff) as i16 as i32,
                                };
                                surface.wheel_at(pt, false, delta);
                            }
                        }
                        SPLIT_PANE_CHANGED => {
                            if let Some(surface) = app.surface.at_mut(id) {
                                surface.split_pane_changed(&app.tree, lparam as HWND)?;
                            }
                        }
                        WM_DROPFILES if !app.driven => {
                            let (point, files) = paths.unwrap_or_default();
                            app.dropped(point, files)?;
                        }
                        WM_ACTIVATE => {
                            app.dirty.bump_focus();
                            if (wparam & 0xffff) as u32 == WA_INACTIVE {
                                app.cancel_surface_drag(id);
                            }
                            return Ok(false);
                        }
                        WM_SETFOCUS | WM_KILLFOCUS => {
                            app.dirty.bump_focus();
                            return Ok(false);
                        }
                        WM_ENTERMENULOOP | WM_ENTERSIZEMOVE => {
                            app.modal_depth = app.modal_depth.saturating_add(1);
                            return Ok(false);
                        }
                        WM_EXITMENULOOP | WM_EXITSIZEMOVE => {
                            app.modal_depth = app.modal_depth.saturating_sub(1);
                            return Ok(false);
                        }
                        WM_CANCELMODE => {
                            app.cancel_surface_drag(id);
                            return Ok(false);
                        }
                        _ => return Ok::<_, String>(false),
                    }
                    Ok(true)
                });
                match handled {
                    Ok(true) => return 0,
                    Ok(false) if message == WM_CLOSE => return 0,
                    Ok(false) => {}
                    Err(error) => {
                        fail_thread(error);
                        return 0;
                    }
                }
            }
            WM_NCDESTROY => {
                crate::theme::clear_props(hwnd);
                let unexpected = APP.with(|state| {
                    state
                        .try_borrow_mut()
                        .ok()
                        .and_then(|mut state| {
                            state.as_mut().map(|app| app.surface.forget_destroyed(hwnd))
                        })
                        .unwrap_or(false)
                });
                if unexpected {
                    fail_thread(
                        "a native window was destroyed outside the mounted lifecycle".into(),
                    );
                }
            }
            _ => {}
        }
        modal::dialog_default(hwnd, message, wparam, lparam)
            .unwrap_or_else(|| DefWindowProcW(hwnd, message, wparam, lparam))
    }
}

fn handle_turn_complete(hwnd: HWND) {
    let (outcome, pending_a11y) = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            // Re-post when APP is mutably borrowed (e.g. inside a synchronous
            // Win32 send or nested callback) so the completion is never lost.
            // SAFETY: `hwnd` is the pump window receiving `TURN_COMPLETE`.
            unsafe { PostMessageW(hwnd, TURN_COMPLETE, 0, 0) };
            return (Ok(()), Vec::new());
        };
        let Some(app) = state.as_mut() else {
            return (Ok(()), Vec::new());
        };
        if app.pump.0 != hwnd {
            return (Ok(()), Vec::new());
        }
        if app.pump_state == PumpState::Applying {
            // Never nest `apply` inside an active apply (e.g. modal loop).
            // SAFETY: `hwnd` is the pump window receiving `TURN_COMPLETE`.
            unsafe { PostMessageW(hwnd, TURN_COMPLETE, 0, 0) };
            return (Ok(()), Vec::new());
        }
        let res = app.on_turn_complete();
        let a11y = app.take_pending_a11y();
        (res, a11y)
    });
    for events in pending_a11y {
        events.raise();
    }
    if let Err(error) = outcome {
        fail_thread(error);
    }
}

fn run_queued_dialogs(hwnd: HWND) {
    enum NextDialog {
        Run(crate::effects::ModalDialog),
        Retry,
        Done,
    }

    let mut entered = false;
    loop {
        let next = APP.with(|state| {
            let Ok(mut state) = state.try_borrow_mut() else {
                return NextDialog::Retry;
            };
            let Some(app) = state.as_mut() else {
                return NextDialog::Done;
            };
            if app.pump.0 != hwnd {
                return NextDialog::Done;
            }
            if !entered && (app.dialog_active || app.pump_state != PumpState::Idle) {
                return NextDialog::Done;
            }
            if app.exited() {
                app.dialogs.clear();
                app.dialog_active = false;
                app.effects.clear_active_modal();
                return NextDialog::Done;
            }
            if let Some(dialog) = app.dialogs.pop_front() {
                app.cancel_drag();
                app.dialog_active = true;
                app.effects.begin_modal(&dialog);
                NextDialog::Run(dialog)
            } else {
                app.dialog_active = false;
                app.effects.clear_active_modal();
                NextDialog::Done
            }
        });
        let dialog = match next {
            NextDialog::Run(dialog) => {
                entered = true;
                dialog
            }
            NextDialog::Retry => {
                // Re-post so a re-entrant DIALOG_EVENTS dispatched while `APP`
                // is mutably borrowed cannot strand queued dialogs.
                // SAFETY: `hwnd` is the pump window receiving `DIALOG_EVENTS`.
                unsafe { PostMessageW(hwnd, DIALOG_EVENTS, 0, 0) };
                break;
            }
            NextDialog::Done => break,
        };
        let result = dialog.run();
        let delivered = APP.with(|state| {
            let Ok(mut state) = state.try_borrow_mut() else {
                return Ok(());
            };
            let Some(app) = state.as_mut() else {
                return Ok(());
            };
            if app.exited() {
                app.effects.clear_active_modal();
                app.dialogs.clear();
                app.dialog_active = false;
                return Ok(());
            }
            match result {
                Ok(outcome) => {
                    app.effects.finish_modal(outcome)?;
                    app.wake();
                    Ok(())
                }
                Err(error) => {
                    app.effects.clear_active_modal();
                    Err(error)
                }
            }
        });
        if let Err(error) = delivered {
            APP.with(|state| {
                if let Ok(mut state) = state.try_borrow_mut()
                    && let Some(app) = state.as_mut()
                {
                    app.dialog_active = false;
                    app.effects.clear_active_modal();
                }
            });
            fail_thread(error);
            break;
        }
    }
}

fn run_pending_menu(hwnd: HWND) {
    let pending = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            // Re-post so a re-entrant MENU_EVENTS never gets lost.
            // SAFETY: `hwnd` is the pump window receiving `MENU_EVENTS`.
            unsafe { PostMessageW(hwnd, MENU_EVENTS, 0, 0) };
            return None;
        };
        let app = state.as_mut()?;
        if app.pump.0 != hwnd
            || app.menu_active
            || app.pump_state != PumpState::Idle
            || app.exited()
        {
            return None;
        }
        let pending = app.pending_menu.take()?;
        app.cancel_drag();
        app.menu_active = true;
        Some(pending)
    });
    let Some(pending) = pending else {
        return;
    };
    let chosen = match PopupMenu::build(&pending.items) {
        Ok(popup) => Ok(popup.track(pending.owner_hwnd, pending.anchor, pending.align_right)),
        Err(error) => Err(error),
    };
    let result = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return Ok(());
        };
        let Some(app) = state.as_mut() else {
            return Ok(());
        };
        app.menu_active = false;
        if app.exited() {
            return Ok(());
        }
        let chosen_id = chosen?;
        if let Some(item_node) =
            menu::validate_choice(&app.tree, pending.source_key, &pending.items, chosen_id)
            && app.select_key(pending.source_key)
            && app.surface.selected() == pending.owner_surface
            && let Some((node, listener)) = app.tree.mounted_event(item_node, "select")
        {
            app.deliver(Event::Turn {
                node,
                handler: listener.handler,
                payload: Vec::new(),
            })?;
            app.drain_private()?;
            app.wake();
        }
        Ok(())
    });
    if let Err(error) = result {
        fail_thread(error);
    }
}

/// Resolve the innermost `FileDropTarget` HWND under `client_pt` and whether
/// `window` accepts a file drop there. Called by the OLE `IDropTarget` on the
/// UI thread during `DragEnter` / `DragOver`.
pub(crate) fn ole_drag_over(window: HWND, client_pt: POINT) -> (Option<HWND>, bool) {
    APP.with(|state| {
        let Ok(state) = state.try_borrow() else {
            return (None, false);
        };
        let Some(app) = state.as_ref() else {
            return (None, false);
        };
        if app.driven {
            return (None, false);
        }
        let Some(id) = app.surface.for_handle(window) else {
            return (None, false);
        };
        if app.window_blocked(id) {
            return (None, false);
        }
        let Some(surface) = app.surface.at(id) else {
            return (None, false);
        };
        if let Some(target) = surface.drop_target(&app.tree, client_pt) {
            let accepts = app.tree.event(target, "drop").is_some();
            let hwnd = accepts.then(|| surface.spec_handle(target)).flatten();
            return (hwnd, accepts);
        }
        let accepts = app.tree.event(id, "drop").is_some();
        (None, accepts)
    })
}

/// Deliver paths dropped via OLE `IDropTarget::Drop` through the same pipeline
/// as `WM_DROPFILES`. Returns whether a handler accepted the drop.
pub(crate) fn ole_drop_files(window: HWND, client_pt: POINT, paths: Vec<PathBuf>) -> bool {
    let result = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return Ok(false);
        };
        let Some(app) = state.as_mut() else {
            return Ok(false);
        };
        if app.driven || !app.select_message(window) {
            return Ok(false);
        }
        let id = app.surface.selected();
        if app.window_blocked(id) {
            return Ok(false);
        }
        app.dropped(Some(client_pt), paths)?;
        Ok::<_, String>(true)
    });
    match result {
        Ok(delivered) => delivered,
        Err(error) => {
            fail_thread(error);
            false
        }
    }
}

fn fail_thread(error: String) {
    FAILURE.with(|failure| {
        let mut failure = failure.borrow_mut();
        if failure.is_none() {
            *failure = Some(error);
        }
    });
    // SAFETY: Quit is posted only on the host's UI thread.
    unsafe { PostQuitMessage(1) };
}

#[cfg(test)]
mod turn_tests {
    use super::*;
    use crate::display_preferences::DisplayPreferences;
    use crate::work::{Op, measure};
    use std::sync::mpsc::Sender;

    const ROWS: u32 = 20;

    /// `window_proc` serves the pump and every top-level window, so two
    /// posted messages sharing an id would run each other's handler: a
    /// split pane once shared `MENU_EVENTS`'s id and never re-laid out.
    #[test]
    fn host_messages_are_distinct() {
        let ids = [
            ("REPORT_EVENTS", REPORT_EVENTS),
            ("GRID_EVENTS", GRID_EVENTS),
            ("APPLY_PENDING_EDIT", crate::win32::APPLY_PENDING_EDIT),
            ("APPLY_TREE_INTENT", APPLY_TREE_INTENT),
            ("CLOSE_EVENTS", CLOSE_EVENTS),
            ("WAKE_PUMP", crate::win32::WAKE_PUMP),
            ("DIALOG_EVENTS", DIALOG_EVENTS),
            ("SPLIT_PANE_CHANGED", crate::win32::SPLIT_PANE_CHANGED),
            ("MENU_EVENTS", MENU_EVENTS),
            ("TURN_COMPLETE", TURN_COMPLETE),
            ("SCENE_A11Y_ACTION", SCENE_A11Y_ACTION),
            ("SCENE_CHILD_EVENTS", crate::scene::SCENE_CHILD_EVENTS),
        ];
        for (i, (name, id)) in ids.iter().enumerate() {
            for (other, other_id) in &ids[i + 1..] {
                assert_ne!(id, other_id, "{name} and {other} share a message id");
            }
        }
    }

    fn element(out: &mut Vec<u8>, id: u32, parent: u32, tag: &str) {
        out.push(8);
        for word in [id, parent, 0] {
            out.extend(word.to_le_bytes());
        }
        out.push(0);
        crate::wire::put_str(out, "");
        crate::wire::put_str(out, tag);
        out.push(0);
    }

    fn text(out: &mut Vec<u8>, op: u8, id: u32, parent: Option<u32>, value: &str) {
        out.push(op);
        out.extend(id.to_le_bytes());
        if let Some(parent) = parent {
            out.extend(parent.to_le_bytes());
            out.extend(0u32.to_le_bytes());
        }
        crate::wire::put_str(out, value);
    }

    /// An app with a column of texts, driven by a script instead of Roc:
    /// a turn for handler `i` sets text `i` to its payload.
    fn scripted_app() -> (App, Sender<Event>) {
        register_test_class();
        let window = create_window("turns").unwrap();
        let pump = create_pump().unwrap();
        let (send, incoming) = channel();
        let mut app = App {
            executor: TurnExecutor::default(),
            tree: Tree::new(),
            calendars: BTreeMap::new(),
            surface: SurfaceRegistry::new(
                window,
                "turns".into(),
                true,
                DisplayPreferences {
                    text_scale: 1.0,
                    animations: false,
                },
            ),
            pump,
            close_requests: VecDeque::new(),
            dialogs: VecDeque::new(),
            dialog_active: false,
            pending_menu: None,
            menu_active: false,
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects: Effects::new(send.clone(), Declarations::default()).unwrap(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            dirty: DirtyGuard::default(),
            pending_post_turns: Vec::new(),
            pending_edits: Vec::new(),
            report_selection: BTreeSet::new(),
            report_actions: VecDeque::new(),
            grid_intents: VecDeque::new(),
            focus_departures: BTreeSet::new(),
            driven: true,
            display_settings: DisplaySettings::new(),
            unsynced: false,
            pump_armed: true,
            idle_ticks: 0,
            sentry: None,
            probes: recording::SyncProbes::default(),
            script: Some(Box::new(|event| {
                let mut out = vec![0];
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    let value = std::str::from_utf8(payload).unwrap();
                    text(&mut out, 12, 200 + handler, None, value);
                }
                out
            })),
        };
        let mut mount = vec![0];
        element(&mut mount, 1, 0, "ui-window");
        element(&mut mount, 2, 1, "ui-window-content");
        element(&mut mount, 3, 2, "ui-vstack");
        for i in 0..ROWS {
            element(&mut mount, 100 + i, 3, "ui-text");
            text(&mut mount, 10, 200 + i, Some(100 + i), "Waiting");
        }
        app.apply(&mount).unwrap();
        (app, send)
    }

    fn completions(send: &Sender<Event>) {
        for i in 0..ROWS {
            send.send(Event::Turn {
                node: EFFECT_NODE,
                handler: i,
                payload: format!("Done {i}").into_bytes(),
            })
            .unwrap();
        }
    }

    fn texts(app: &App) -> Vec<String> {
        let surface = app.surface.active().unwrap();
        (0..ROWS)
            .map(|i| {
                surface
                    .spec_text(&app.tree, app.tree.key(100 + i).unwrap())
                    .unwrap()
            })
            .collect()
    }

    // wire-1 / effects-3: each queued completion was its own turn with its
    // own full sync. Before: 20 completions in one tick cost 20 surface
    // syncs and 20 arranges. Now they share one.
    #[test]
    fn queued_completions_share_one_native_sync() {
        let (mut app, send) = scripted_app();
        completions(&send);
        let ((), work) = measure(|| app.poll().unwrap());
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("work: {work}");
        }
        work.at_most(&[(Op::SurfaceSync, 1), (Op::Arrange, 1)]);
        assert_eq!(work.get(Op::SurfaceSync), 1);

        // The coalesced result equals delivering and syncing each turn.
        let (mut reference, send) = scripted_app();
        completions(&send);
        while let Ok(event) = reference.incoming.try_recv() {
            reference.deliver(event).unwrap();
            reference.drain_private().unwrap();
        }
        assert_eq!(texts(&app), texts(&reference));
        assert_eq!(texts(&app)[ROWS as usize - 1], format!("Done {}", ROWS - 1));
    }

    // A turn that changes structure syncs at once, so later turns in the
    // same tick see its native windows, as before.
    #[test]
    fn structural_turns_still_sync_in_order() {
        let (mut app, send) = scripted_app();
        app.script = Some(Box::new(|event| {
            let mut out = vec![0];
            if let Event::Turn { handler, .. } = event {
                element(&mut out, 300 + handler, 3, "ui-text");
            }
            out
        }));
        for i in 0..3 {
            send.send(Event::Turn {
                node: EFFECT_NODE,
                handler: i,
                payload: Vec::new(),
            })
            .unwrap();
        }
        let ((), work) = measure(|| app.poll().unwrap());
        assert_eq!(work.get(Op::SurfaceSync), 3);
    }

    /// Random turn batches over the scripted column: text and attribute
    /// changes, an element's text replacing its children (opcode 12), and
    /// rows mounted and removed. Each batch starts with the flags byte.
    fn random_batches(rng: &mut crate::oracle::rng::Rng, turns: usize) -> Vec<Vec<u8>> {
        use crate::wire_builder::Commands;
        let mut extra: Vec<u32> = Vec::new();
        let mut next = 300;
        (0..turns)
            .map(|_| {
                let mut batch = Commands::new();
                for _ in 0..rng.index(3) + 1 {
                    let row = rng.index(ROWS as usize) as u32;
                    match rng.index(10) {
                        0..=3 => {
                            batch.set_text(200 + row, &format!("t{}", rng.index(4)));
                        }
                        4 | 5 => {
                            let value = *rng.pick(&[Some("false"), Some("true"), None]);
                            batch.attr(100 + row, "enabled", value);
                        }
                        6 if !extra.is_empty() => {
                            let at = rng.index(extra.len());
                            batch.remove(extra.swap_remove(at));
                        }
                        7 => {
                            next += 1;
                            extra.push(next);
                            batch.element(next, 3, 0, "ui-text").text(
                                next + 10_000,
                                next,
                                0,
                                "New",
                            );
                        }
                        _ if !extra.is_empty() => {
                            // An element's own text replaces its children
                            // once, then changes no structure.
                            batch.set_text(*rng.pick(&extra), "Replaced");
                        }
                        _ => {}
                    }
                }
                let mut bytes = vec![0];
                bytes.extend_from_slice(batch.bytes());
                bytes
            })
            .collect()
    }

    // An app mounted after another was dropped on the same thread crashed
    // in UISettings::new until display settings kept COM loaded (2f9d7c6).
    #[test]
    fn remounting_after_a_dropped_app() {
        drop(scripted_app());
        drop(scripted_app());
    }

    fn batch_script(batches: Vec<Vec<u8>>) -> Script {
        Box::new(move |event| match event {
            Event::Turn { handler, .. } => batches[*handler as usize].clone(),
            _ => vec![0],
        })
    }

    // Coalesced delivery must give the same tree and native windows as
    // syncing after every turn, for random mixes of structural and value
    // turns queued in one tick.
    #[test]
    fn coalesced_turns_match_per_turn_delivery() {
        use crate::native_snapshot::NativeSnapshot;
        use crate::oracle::rng::{self, Rng};
        let seed = rng::seed();
        for case in 0..(rng::iterations(300) / 10).max(3) as u64 {
            let mut rng = Rng::case(seed, case);
            let turns = rng.index(12) + 1;
            let batches = random_batches(&mut rng, turns);
            let events = || {
                (0..turns as u32).map(|handler| Event::Turn {
                    node: EFFECT_NODE,
                    handler,
                    payload: Vec::new(),
                })
            };

            let (mut coalesced, send) = scripted_app();
            coalesced.script = Some(batch_script(batches.clone()));
            for event in events() {
                send.send(event).unwrap();
            }
            coalesced.poll().unwrap();

            let (mut reference, _send) = scripted_app();
            reference.script = Some(batch_script(batches));
            for event in events() {
                reference.deliver(event).unwrap();
                reference.drain_private().unwrap();
            }

            let context = format!("ROC_HOST_SEED={seed:#x} case {case}");
            assert!(!coalesced.unsynced, "{context}: a deferred sync was left");
            assert_eq!(
                coalesced.tree.canonical(),
                reference.tree.canonical(),
                "{context}"
            );
            let snapshot = |app: &App| {
                let surface = app.surface.at(crate::wire::ROOT).unwrap();
                let window = app.surface.handle(crate::wire::ROOT).unwrap();
                NativeSnapshot::take(window, surface, &app.tree)
            };
            let differences =
                snapshot(&coalesced).differences(&snapshot(&reference), &coalesced.tree);
            assert!(differences.is_empty(), "{context}: {differences:#?}");
        }
    }

    fn attach_raster(out: &mut Vec<u8>, binding: &str, rgba: [u8; 4]) {
        let mut body = Vec::new();
        body.extend(binding.parse::<u64>().unwrap().to_le_bytes());
        body.push(1);
        body.extend(2u32.to_le_bytes());
        body.extend(2u32.to_le_bytes());
        body.extend(16u32.to_le_bytes());
        for _ in 0..4 {
            body.extend(rgba);
        }
        out.push(33);
        out.extend(120u16.to_le_bytes());
        out.extend(0u32.to_le_bytes());
        out.extend((body.len() as u32).to_le_bytes());
        out.extend(body);
    }

    fn raster(app: &App) -> Option<std::sync::Arc<crate::raster::Pixels>> {
        let key = app.tree.key(401).unwrap();
        app.surface.at(crate::wire::ROOT).unwrap().raster(key)
    }

    fn poll_until(app: &mut App, done: impl Fn(&App) -> bool) -> crate::work::Work {
        let begin = std::time::Instant::now();
        loop {
            let ((), work) = measure(|| app.poll().unwrap());
            if done(app) {
                return work;
            }
            assert!(begin.elapsed() < std::time::Duration::from_secs(5));
            std::thread::sleep(std::time::Duration::from_millis(2));
        }
    }

    // paint-2: a raw raster update removed the current picture until the
    // worker answered, and the attaching turn synced the whole surface
    // twice. Before: the picture went blank and the turn cost arrange=2.
    #[test]
    fn raster_update_keeps_the_picture_and_syncs_once() {
        let (mut app, _send) = scripted_app();
        let binding = std::rc::Rc::new(std::cell::RefCell::new(String::new()));
        app.script = Some(Box::new({
            let binding = binding.clone();
            move |event| {
                let mut out = vec![0];
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    match handler {
                        900 => {
                            *binding.borrow_mut() = String::from_utf8(payload.clone()).unwrap();
                            attach_raster(&mut out, &binding.borrow(), [255, 0, 0, 255]);
                        }
                        _ => attach_raster(&mut out, &binding.borrow(), [0, 0, 255, 255]),
                    }
                }
                out
            }
        }));
        let mut mount = vec![0];
        element(&mut mount, 400, 3, "ui-image");
        element(&mut mount, 401, 400, "ui-image-raster");
        mount.push(11);
        mount.extend(401u32.to_le_bytes());
        mount.extend(900u32.to_le_bytes());
        crate::wire::put_str(&mut mount, "roc-raster-bind");
        mount.push(0);
        mount.extend(0u32.to_le_bytes());
        app.apply(&mount).unwrap();
        app.drain_private().unwrap();
        poll_until(&mut app, |app| raster(app).is_some());
        let first = raster(&app).unwrap();

        let ((), work) = measure(|| {
            app.deliver(Event::Turn {
                node: EFFECT_NODE,
                handler: 901,
                payload: Vec::new(),
            })
            .unwrap()
        });
        work.at_most(&[(Op::Arrange, 1)]);
        let shown = raster(&app).expect("the picture went blank while its update was pending");
        assert!(std::sync::Arc::ptr_eq(&shown, &first));

        let arrived = poll_until(&mut app, |app| {
            raster(app).is_some_and(|now| !std::sync::Arc::ptr_eq(&now, &first))
        });
        arrived.at_most(&[(Op::Arrange, 1)]);
    }

    /// The raster child of gallery image `i`.
    fn gallery_raster(i: u32) -> u32 {
        10_001 + 2 * i
    }

    /// The scripted column plus `n` raster images. Each image's bind turn
    /// attaches a red raster, and turn 901 attaches a new colour to all of
    /// them at once, as a Roc `update_all` does.
    fn gallery_app(n: u32) -> (App, Sender<Event>) {
        let (mut app, send) = scripted_app();
        // Shown, so an updated image's invalidation reaches Windows: one
        // in a window never shown would paint nothing and is skipped.
        let window = app.surface.handle(crate::wire::ROOT).unwrap();
        // SAFETY: The test window is live on this thread.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::ShowWindow(
                window,
                windows_sys::Win32::UI::WindowsAndMessaging::SW_SHOWNOACTIVATE,
            )
        };
        let bindings = std::rc::Rc::new(std::cell::RefCell::new(Vec::<String>::new()));
        let mut round = 0u8;
        app.script = Some(Box::new(move |event| {
            let mut out = vec![0];
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                if *handler == 900 {
                    let binding = String::from_utf8(payload.clone()).unwrap();
                    attach_raster(&mut out, &binding, [255, 0, 0, 255]);
                    bindings.borrow_mut().push(binding);
                } else {
                    round = round.wrapping_add(1);
                    for binding in bindings.borrow().iter() {
                        attach_raster(&mut out, binding, [0, round, 255, 255]);
                    }
                }
            }
            out
        }));
        let mut mount = vec![0];
        for i in 0..n {
            element(&mut mount, gallery_raster(i) - 1, 3, "ui-image");
            element(
                &mut mount,
                gallery_raster(i),
                gallery_raster(i) - 1,
                "ui-image-raster",
            );
            mount.push(11);
            mount.extend(gallery_raster(i).to_le_bytes());
            mount.extend(900u32.to_le_bytes());
            crate::wire::put_str(&mut mount, crate::wire::RASTER_BIND_EVENT);
            mount.push(0);
            mount.extend(0u32.to_le_bytes());
        }
        app.apply(&mount).unwrap();
        app.drain_private().unwrap();
        (app, send)
    }

    fn gallery_rasters(app: &App, n: u32) -> Vec<Option<std::sync::Arc<crate::raster::Pixels>>> {
        let surface = app.surface.at(crate::wire::ROOT).unwrap();
        (0..n)
            .map(|i| surface.raster(app.tree.key(gallery_raster(i)).unwrap()))
            .collect()
    }

    /// Poll until every gallery image shows a raster other than `before`'s.
    fn poll_gallery(
        app: &mut App,
        n: u32,
        before: &[Option<std::sync::Arc<crate::raster::Pixels>>],
    ) -> crate::work::Work {
        let start = crate::work::Work::now();
        let begin = std::time::Instant::now();
        loop {
            app.poll().unwrap();
            let now = gallery_rasters(app, n);
            if now
                .iter()
                .zip(before)
                .all(|(now, before)| match (now, before) {
                    (Some(now), Some(before)) => !std::sync::Arc::ptr_eq(now, before),
                    (Some(_), None) => true,
                    _ => false,
                })
            {
                assert!(app.rasters.ready());
                return crate::work::Work::since(start);
            }
            assert!(begin.elapsed() < std::time::Duration::from_secs(20));
            std::thread::sleep(std::time::Duration::from_millis(2));
        }
    }

    // effects-4 / wire-5: each image's bind turn synced the window and
    // walked every bound image. Before: mounting R images cost R + 2
    // surface syncs and (R + 2) * R bridge visits (288, 1088 and 4224 at
    // 16, 32 and 64 in the images bench). Now the bind turns share one
    // sync and the bridge visits each image once.
    #[test]
    fn mounting_images_binds_them_in_linear_work_and_constant_syncs() {
        let mut syncs = Vec::new();
        let visits = crate::oracle::scale::assert_scales(
            "bridge visits to mount images",
            16,
            crate::oracle::scale::LINEAR,
            |n| {
                let n = n as u32;
                let start = crate::work::Work::now();
                let (mut app, _send) = gallery_app(n);
                poll_gallery(&mut app, n, &vec![None; n as usize]);
                let total = crate::work::Work::since(start);
                syncs.push((n as usize, total.get(Op::SurfaceSync)));
                total.get(Op::BridgeVisit)
            },
        );
        crate::oracle::scale::check(
            "surface syncs to mount images",
            &syncs,
            crate::oracle::scale::CONSTANT,
        )
        .unwrap();
        // The scripted column, the images, the bind turns' one sync and the
        // images' one publish.
        assert!(syncs.iter().all(|&(_, syncs)| syncs == 4), "{syncs:?}");
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("mount: bridge visits {visits:?}, surface syncs {syncs:?}");
        }
    }

    // A batch that updated more than 64 rasters failed the app with "too
    // much pending image work". Now the queue keeps the latest input of
    // each image, so 1000 images update in one turn, each once, and the
    // finished batch lands in one sync.
    #[test]
    fn a_thousand_images_update_in_one_batch() {
        const N: u32 = 1000;
        let (mut app, _send) = gallery_app(N);
        poll_gallery(&mut app, N, &vec![None; N as usize]);
        let first = gallery_rasters(&app, N);
        let ((), turn) = measure(|| {
            app.deliver(Event::Turn {
                node: EFFECT_NODE,
                handler: 901,
                payload: Vec::new(),
            })
            .unwrap()
        });
        let n = u64::from(N);
        assert_eq!(turn.get(Op::RasterQueued), n, "{turn}");
        assert_eq!(turn.get(Op::RasterDropped), 0, "{turn}");
        assert_eq!(turn.get(Op::RasterBacklog), n - 64, "{turn}");
        let shown = poll_gallery(&mut app, N, &first);
        // Every image updated its same-size DIB in place with one invalidation
        // each and zero GDI bitmap churn.
        assert_eq!(shown.get(Op::DeleteObject), 0, "{shown}");
        assert_eq!(shown.get(Op::Invalidate), n, "{shown}");
        assert_eq!(shown.get(Op::SurfaceSync), 1, "{shown}");
        assert_eq!(turn.get(Op::BridgeVisit) + shown.get(Op::BridgeVisit), 0);

        // Two batches before a poll: the second drops the first's jobs, and
        // each image still publishes once, with the newer input.
        let first = gallery_rasters(&app, N);
        let start = crate::work::Work::now();
        for _ in 0..2 {
            app.deliver(Event::Turn {
                node: EFFECT_NODE,
                handler: 901,
                payload: Vec::new(),
            })
            .unwrap();
        }
        let turns = crate::work::Work::since(start);
        assert_eq!(turns.get(Op::RasterQueued), 2 * n, "{turns}");
        assert_eq!(turns.get(Op::RasterDropped), n, "{turns}");
        let shown = poll_gallery(&mut app, N, &first);
        assert_eq!(shown.get(Op::DeleteObject), 0, "{shown}");
        assert_eq!(shown.get(Op::Invalidate), n, "{shown}");
        assert_eq!(shown.get(Op::SurfaceSync), 1, "{shown}");
    }

    // Raster completions were published by timing, so "Change all" cost
    // one to several syncs and 16 to 32 bridge visits per image from run
    // to run. Now a batch publishes once, so its work is the same every
    // run and constant in syncs.
    #[test]
    fn an_image_batch_publishes_once_whatever_its_size() {
        crate::oracle::scale::assert_scales(
            "surface syncs to update every image",
            16,
            crate::oracle::scale::CONSTANT,
            |n| {
                let n = n as u32;
                let (mut app, _send) = gallery_app(n);
                poll_gallery(&mut app, n, &vec![None; n as usize]);
                let mut syncs = Vec::new();
                for _ in 0..3 {
                    let before = gallery_rasters(&app, n);
                    let start = crate::work::Work::now();
                    app.deliver(Event::Turn {
                        node: EFFECT_NODE,
                        handler: 901,
                        payload: Vec::new(),
                    })
                    .unwrap();
                    poll_gallery(&mut app, n, &before);
                    let total = crate::work::Work::since(start);
                    assert_eq!(total.get(Op::DeleteObject), 0, "{total}");
                    assert_eq!(total.get(Op::Invalidate), u64::from(n), "{total}");
                    syncs.push(total.get(Op::SurfaceSync));
                }
                assert!(syncs.iter().all(|&syncs| syncs == 2), "{syncs:?}");
                syncs.iter().sum()
            },
        );
    }

    // effects-6 / paint-11: the 15 ms pump timer ran forever. Before: an
    // idle app received a pump WM_TIMER about every 15 ms. Now the timer
    // stops after IDLE_TICKS idle ticks and a turn rearms it.
    #[test]
    fn idle_pump_stops_its_timer_until_work_arrives() {
        let (mut app, send) = scripted_app();
        for _ in 0..IDLE_TICKS {
            app.poll().unwrap();
        }
        assert!(!app.pump_armed);
        let mut message = MSG::default();
        let mut ticks = 0;
        let begin = std::time::Instant::now();
        while begin.elapsed() < std::time::Duration::from_millis(200) {
            // SAFETY: Reads this thread's queue into a local record.
            while unsafe { PeekMessageW(&mut message, app.pump.0, WM_TIMER, WM_TIMER, PM_REMOVE) }
                != 0
            {
                ticks += 1;
            }
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(ticks, 0);

        completions(&send);
        app.poll().unwrap();
        assert!(app.pump_armed);
        assert_eq!(texts(&app)[0], "Done 0");
    }

    /// The budget sentry names a turn whose work is out of proportion to
    /// its change, here moving one text to the front of a long column so
    /// every row moves, and stays quiet for a one-text change.
    #[test]
    fn budget_sentry_names_a_disproportionate_turn_only() {
        use crate::wire_builder::Commands;
        const EXTRA: u32 = 400;
        let (mut app, send) = scripted_app();
        let mut rows = Commands::new();
        for i in 0..EXTRA {
            rows.element(1000 + i, 3, 0, "ui-text")
                .text(5000 + i, 1000 + i, 0, "Row");
        }
        let mut bytes = vec![0];
        bytes.extend_from_slice(rows.bytes());
        app.apply(&bytes).unwrap();
        app.sentry = Some(Sentry {
            syncs: 1,
            ..Sentry::default()
        });
        // Those rows stand in for the mount, which the sentry never judges.
        app.probes.syncs = 1;

        // One text changes: proportionate.
        completions_for(&send, &[3]);
        app.poll().unwrap();
        let sentry = app.sentry.as_ref().unwrap();
        assert_eq!(sentry.last, None, "a one-text change was flagged");
        assert_eq!(sentry.syncs, 2);

        // Handler 99 moves the last row to the front.
        app.script = Some(Box::new(|event| {
            let mut out = vec![0];
            if let Event::Turn { handler: 99, .. } = event {
                let mut batch = Commands::new();
                batch.move_before(1000 + EXTRA - 1, 100);
                out.extend_from_slice(batch.bytes());
            }
            out
        }));
        completions_for(&send, &[99]);
        app.poll().unwrap();
        let line = app.sentry.as_ref().unwrap().last.clone();
        let line = line.expect("moving one row to the front was not flagged");
        assert!(
            line.starts_with("roc-native-windows: budget: a sync after 1 turn"),
            "{line}"
        );
        assert!(line.contains("set-window-pos="), "{line}");
        assert!(line.contains("per changed node"), "{line}");
        assert!(line.contains("changed: ui-vstack [0, 0, 0]"), "{line}");
        assert!(line.contains("; timing: turns "), "{line}");
    }

    /// A recorded session: the capture's turns, syncs and their work match
    /// the script and the `Work` the host counted, the sentry's judgement
    /// lands in `findings` though the sentry is off, and `full` detail
    /// names each sync's native calls and each turn's commands.
    #[test]
    fn a_recorded_session_matches_the_script_and_its_work() {
        use crate::observe::sqlite::{self, Db};
        use crate::observe::{Config, Detail, Ending};
        use crate::wire_builder::Commands;
        let _session = crate::observe::tests::session_lock();
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let dir = std::env::temp_dir().join(format!("roc-turns-recorded-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("capture.db");
        crate::observe::start(Config::new(path.clone(), Detail::Full)).unwrap();
        // Other tests may run app code while this one records; its rows
        // are the ones on this thread.
        crate::observe::name_thread("turn-test-recorded");

        let (mut app, send) = scripted_app();
        assert!(app.sentry.is_none());
        completions(&send);
        let ((), coalesced) = measure(|| app.poll().unwrap());

        const EXTRA: u32 = 400;
        let mut rows = Commands::new();
        for i in 0..EXTRA {
            rows.element(1000 + i, 3, 0, "ui-text")
                .text(5000 + i, 1000 + i, 0, "Row");
        }
        let mut bytes = vec![0];
        bytes.extend_from_slice(rows.bytes());
        app.apply(&bytes).unwrap();
        app.script = Some(Box::new(|event| {
            let mut out = vec![0];
            if let Event::Turn { handler: 99, .. } = event {
                let mut batch = Commands::new();
                batch.move_before(1000 + EXTRA - 1, 100);
                out.extend_from_slice(batch.bytes());
            }
            out
        }));
        completions_for(&send, &[99]);
        let ((), moved) = measure(|| app.poll().unwrap());
        drop(app);
        crate::observe::stop(Ending::Normal);

        let db = Db::open(&path, sqlite::OPEN_READWRITE).unwrap();
        let count = |sql: &str| db.query_i64(sql).unwrap().unwrap_or(0);
        let mine = "thread_id = (SELECT id FROM threads WHERE name = 'turn-test-recorded')";
        assert_eq!(
            count("SELECT count(*) FROM threads WHERE name = 'turn-test-recorded'"),
            1
        );

        // Twenty answers in one poll: twenty turns, one tick, one sync.
        let poll = format!("SELECT id FROM ticks WHERE {mine} AND kind = 'poll' ORDER BY start_ns");
        let first_poll = count(&format!("{poll} LIMIT 1"));
        assert_eq!(count(&format!("SELECT count(*) FROM ({poll})")), 2);
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM turns WHERE {mine} AND tick_id = {first_poll} \
                 AND kind = 'effect-answer' AND coalesced = 1 AND effect_id = handler"
            )),
            i64::from(ROWS)
        );
        assert_eq!(
            count(&format!("SELECT turns FROM ticks WHERE id = {first_poll}")),
            coalesced.get(Op::RocTurn) as i64
        );
        assert_eq!(
            count(&format!(
                "SELECT command_bytes FROM ticks WHERE id = {first_poll}"
            )),
            coalesced.get(Op::CommandBytes) as i64
        );
        assert_eq!(
            count(&format!(
                "SELECT sum(command_bytes) FROM turns WHERE tick_id = {first_poll}"
            )),
            coalesced.get(Op::CommandBytes) as i64
        );
        let sync = count(&format!(
            "SELECT id FROM syncs WHERE {mine} AND tick_id = {first_poll}"
        ));
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM syncs WHERE tick_id = {first_poll}"
            )),
            1
        );
        assert_eq!(
            count(&format!("SELECT turns FROM syncs WHERE id = {sync}")),
            i64::from(ROWS)
        );
        assert_eq!(
            count(&format!("SELECT changed FROM syncs WHERE id = {sync}")),
            i64::from(ROWS)
        );
        // The sync's counters are the poll's, less the poll's own.
        let synced = db
            .query_rows(
                &format!("SELECT op, count FROM sync_work WHERE sync_id = {sync}"),
                2,
            )
            .unwrap();
        assert!(!synced.is_empty());
        for row in synced {
            let op = Op::parse(row[0].as_deref().unwrap()).unwrap();
            let n: u64 = row[1].as_deref().unwrap().parse().unwrap();
            assert!(n > 0 && n <= coalesced.get(op), "{op:?} = {n}");
        }
        for op in [Op::SurfaceSync, Op::SetText] {
            assert_eq!(
                count(&format!(
                    "SELECT count FROM sync_work WHERE sync_id = {sync} AND op = '{}'",
                    op.name()
                )),
                coalesced.get(op) as i64,
                "{op:?}"
            );
        }
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM findings WHERE sync_id = {sync} AND kind != 'slow'"
            )),
            0
        );
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM effects WHERE {mine} AND event = 'delivered'"
            )),
            i64::from(ROWS) + 1
        );

        // Moving one row to the front of 420 is judged though the sentry
        // is off.
        let second_poll = count(&format!("{poll} LIMIT 1 OFFSET 1"));
        let moved_sync = count(&format!(
            "SELECT id FROM syncs WHERE {mine} AND tick_id = {second_poll}"
        ));
        assert_eq!(
            count(&format!(
                "SELECT count FROM sync_work WHERE sync_id = {moved_sync} AND op = 'set-window-pos'"
            )),
            moved.get(Op::SetWindowPos) as i64
        );
        assert!(
            count(&format!(
                "SELECT count(*) FROM findings WHERE sync_id = {moved_sync} \
                 AND kind = 'per-node' AND op = 'set-window-pos'"
            )) == 1
        );
        let paths = db
            .query_rows(
                &format!("SELECT changed_paths FROM syncs WHERE id = {moved_sync}"),
                1,
            )
            .unwrap();
        assert!(
            paths[0][0]
                .as_deref()
                .unwrap()
                .contains("ui-vstack [0, 0, 0]"),
            "{paths:?}"
        );
        // The mount's sync is never judged, and the 400-row sync's work is
        // in proportion, however slow an unoptimised build is.
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM findings WHERE sync_id IN \
                 (SELECT id FROM syncs WHERE {mine}) AND sync_id != {moved_sync} \
                 AND kind != 'slow'"
            )),
            0
        );

        // Full detail: native calls name their sync, turns their commands.
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM native_calls WHERE {mine} AND sync_id = {moved_sync} \
                 AND op = 'set-window-pos'"
            )),
            moved.get(Op::SetWindowPos) as i64
        );
        assert_eq!(
            count(&format!(
                "SELECT sum(count) FROM commands WHERE turn_id IN \
                 (SELECT id FROM turns WHERE tick_id = {first_poll}) AND opcode = 12"
            )),
            i64::from(ROWS)
        );
        assert!(
            db.query_rows("PRAGMA foreign_key_check", 4)
                .unwrap()
                .is_empty()
        );
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn completions_for(send: &Sender<Event>, handlers: &[u32]) {
        for &handler in handlers {
            send.send(Event::Turn {
                node: EFFECT_NODE,
                handler,
                payload: b"Done".to_vec(),
            })
            .unwrap();
        }
    }

    #[test]
    fn located_files_and_folder_steps_target_specific_picker_buttons() {
        use crate::spec::plan::Step;
        use crate::wire_builder::Commands;
        use std::rc::Rc;

        crate::effects::register_files_for_tests();
        let (mut app, _send) = scripted_app();
        let received = Rc::new(RefCell::new(Vec::<(u32, usize)>::new()));
        let sink = Rc::clone(&received);
        app.script = Some(Box::new(move |event| {
            if let Event::Files {
                handler, handles, ..
            } = event
            {
                sink.borrow_mut().push((*handler, handles.len()));
            }
            vec![0]
        }));

        let mut cmds = Commands::new();
        cmds.element(401, 3, 0, "ui-file-button")
            .attr(401, "multiple", Some("false"))
            .listen(401, 11, "change")
            .text(402, 401, 0, "Import A")
            .element(403, 3, 0, "ui-file-button")
            .attr(403, "multiple", Some("true"))
            .listen(403, 12, "change")
            .text(404, 403, 0, "Import B")
            .element(405, 3, 0, "ui-folder-button")
            .listen(405, 21, "change")
            .text(406, 405, 0, "Master Folder")
            .element(407, 3, 0, "ui-folder-button")
            .listen(407, 22, "change")
            .text(408, 407, 0, "Output Folder")
            .element(409, 3, 0, "prim-box")
            .attr(409, "spec-kind", Some("button"))
            .attr(409, "a11y-role", Some("button"))
            .attr(409, "a11y-name", Some("Regular"))
            .listen(409, 31, "click")
            .element(410, 409, 0, "prim-text")
            .attr(410, "text", Some("Regular"));
        let mut batch = vec![0];
        batch.extend_from_slice(cmds.bytes());
        app.apply(&batch).unwrap();

        let step = |command: &'static str, args: Vec<&'static str>| Step {
            line: 1,
            column: 1,
            command,
            args,
        };

        // Ambiguous bare steps fail when multiple pickers exist.
        assert!(app.spec_step(&step("files", vec!["Cargo.toml"])).is_err());
        assert!(app.spec_step(&step("folder", vec!["src"])).is_err());

        // Located files-at hits only Import B and supports multiple files.
        app.spec_step(&step(
            "files-at",
            vec!["1", "file-button", "Import B", "Cargo.toml", "Cargo.toml"],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(12, 2)]);

        // Import A is single-file, so multiple files fail.
        assert!(
            app.spec_step(&step(
                "files-at",
                vec!["1", "file-button", "Import A", "Cargo.toml", "Cargo.toml"],
            ))
            .is_err()
        );

        // Located folder-at cancel form succeeds without firing any handler.
        app.spec_step(&step(
            "folder-at",
            vec!["1", "folder-button", "Master Folder"],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(12, 2)]);

        // Located folder-at with directory hits only Master Folder.
        app.spec_step(&step(
            "folder-at",
            vec!["1", "folder-button", "Master Folder", "src"],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(12, 2), (21, 1)]);

        // Wrong control kind is rejected cleanly.
        assert!(
            app.spec_step(&step(
                "files-at",
                vec!["1", "button", "Regular", "Cargo.toml"],
            ))
            .is_err()
        );
        assert!(
            app.spec_step(&step(
                "folder-at",
                vec!["1", "file-button", "Import A", "src"],
            ))
            .is_err()
        );
    }

    #[test]
    fn wave2a_scene_spec_steps_and_ref_focus_match_wire_contract() {
        use crate::spec::plan::Step;
        use crate::wire_builder::Commands;
        use std::rc::Rc;

        let (mut app, _send) = scripted_app();
        let received = Rc::new(RefCell::new(Vec::<(u32, String)>::new()));
        let sink = Rc::clone(&received);
        app.script = Some(Box::new(move |event| {
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                let text = String::from_utf8_lossy(payload).into_owned();
                sink.borrow_mut().push((*handler, text));
            }
            vec![0]
        }));

        let mut cmds = Commands::new();
        cmds
            // Checkbox (checked = mixed)
            .element(500, 3, 0, "prim-box")
            .attr(500, "spec-kind", Some("checkbox"))
            .attr(500, "a11y-role", Some("checkbox"))
            .attr(500, "a11y-name", Some("Select all"))
            .attr(500, "a11y-checked", Some("mixed"))
            .listen(500, 101, "click")
            // Disabled checkbox
            .element(501, 3, 0, "prim-box")
            .attr(501, "spec-kind", Some("checkbox"))
            .attr(501, "a11y-role", Some("checkbox"))
            .attr(501, "a11y-name", Some("Locked"))
            .attr(501, "a11y-checked", Some("false"))
            .attr(501, "a11y-disabled", Some("true"))
            .listen(501, 102, "click")
            // Toggle switch
            .element(510, 3, 0, "prim-box")
            .attr(510, "spec-kind", Some("toggle-switch"))
            .attr(510, "a11y-role", Some("switch"))
            .attr(510, "a11y-name", Some("Auto sync"))
            .attr(510, "a11y-checked", Some("true"))
            .listen(510, 103, "click")
            // Radio group with one enabled and one disabled option
            .element(520, 3, 0, "prim-box")
            .attr(520, "spec-kind", Some("radio-group"))
            .attr(520, "a11y-role", Some("radio-group"))
            .attr(520, "a11y-name", Some("Quality"))
            .attr(520, "spec-selected", Some("low"))
            .element(521, 520, 0, "prim-box")
            .attr(521, "spec-choice-key", Some("low"))
            .attr(521, "a11y-role", Some("radio"))
            .attr(521, "a11y-name", Some("Low"))
            .attr(521, "a11y-checked", Some("true"))
            .listen(521, 104, "click")
            .element(522, 520, 0, "prim-box")
            .attr(522, "spec-choice-key", Some("high"))
            .attr(522, "a11y-role", Some("radio"))
            .attr(522, "a11y-name", Some("High"))
            .attr(522, "a11y-checked", Some("false"))
            .listen(522, 105, "click")
            .element(523, 520, 0, "prim-box")
            .attr(523, "spec-choice-key", Some("ultra"))
            .attr(523, "a11y-role", Some("radio"))
            .attr(523, "a11y-name", Some("Ultra"))
            .attr(523, "a11y-disabled", Some("true"))
            .listen(523, 106, "click")
            // Slider
            .element(530, 3, 0, "prim-box")
            .attr(530, "spec-kind", Some("slider"))
            .attr(530, "a11y-role", Some("slider"))
            .attr(530, "a11y-name", Some("Volume"))
            .attr(530, "a11y-value", Some("42"))
            .attr(530, "focusable", Some("true"))
            .listen(530, 107, "a11y-action")
            .listen(530, 108, "key-down")
            // Search box with descendant prim-text-edit
            .element(540, 3, 0, "prim-box")
            .attr(540, "spec-kind", Some("search-box"))
            .attr(540, "a11y-role", Some("search"))
            .attr(540, "a11y-name", Some("Filter"))
            .element(541, 540, 0, "prim-text-edit")
            .attr(541, "value", Some("init"))
            .listen(541, 109, "input")
            .listen(541, 110, "key-down")
            // Divider
            .element(550, 3, 0, "prim-box")
            .attr(550, "spec-kind", Some("divider"))
            .attr(550, "a11y-role", Some("separator"))
            .attr(550, "height", Some("1"));
        let mut batch = vec![0];
        batch.extend_from_slice(cmds.bytes());
        app.apply(&batch).unwrap();

        let step = |command: &'static str, args: Vec<&'static str>| Step {
            line: 1,
            column: 1,
            command,
            args,
        };

        // Checkbox: expect-checked + toggle + disabled guard
        app.spec_step(&step(
            "expect-checked",
            vec!["1", "checkbox", "Select all", "mixed"],
        ))
        .unwrap();
        app.spec_step(&step("toggle", vec!["1", "checkbox", "Select all"]))
            .unwrap();
        assert!(
            app.spec_step(&step("toggle", vec!["1", "checkbox", "Locked"]))
                .is_err()
        );

        // ToggleSwitch: expect-checked + toggle
        app.spec_step(&step(
            "expect-checked",
            vec!["1", "toggle-switch", "Auto sync", "true"],
        ))
        .unwrap();
        app.spec_step(&step("toggle", vec!["1", "toggle-switch", "Auto sync"]))
            .unwrap();

        // RadioGroup: expect-selection + select enabled + reject disabled
        app.spec_step(&step(
            "expect-selection",
            vec!["1", "radio-group", "Quality", "low"],
        ))
        .unwrap();
        app.spec_step(&step("select", vec!["1", "radio-group", "Quality", "high"]))
            .unwrap();
        assert!(
            app.spec_step(&step(
                "select",
                vec!["1", "radio-group", "Quality", "ultra"],
            ))
            .is_err()
        );

        // Slider: expect-slider + set-slider + key-press
        app.spec_step(&step("expect-slider", vec!["1", "slider", "Volume", "42"]))
            .unwrap();
        app.spec_step(&step("set-slider", vec!["1", "slider", "Volume", "75"]))
            .unwrap();
        app.spec_step(&step(
            "key-press",
            vec!["1", "slider", "Volume", "ArrowRight"],
        ))
        .unwrap();

        // SearchBox: expect-text + fill + press-enter + press-escape
        app.spec_step(&step(
            "expect-text",
            vec!["1", "search-box", "Filter", "init"],
        ))
        .unwrap();
        app.spec_step(&step("fill", vec!["1", "search-box", "Filter", "roc"]))
            .unwrap();
        app.spec_step(&step("press-enter", vec!["1", "search-box", "Filter"]))
            .unwrap();
        app.spec_step(&step("press-escape", vec!["1", "search-box", "Filter"]))
            .unwrap();

        let events = received.borrow();
        assert_eq!(
            events.iter().map(|(h, _)| *h).collect::<Vec<_>>(),
            vec![101, 103, 105, 107, 108, 109, 110, 110]
        );
        assert_eq!(events[3].1, "set-value:75");
        assert_eq!(events[4].1, "ArrowRight|");
        assert_eq!(events[5].1, "roc");
        assert_eq!(events[6].1, "Enter|");
        assert_eq!(events[7].1, "Escape|");

        // Engine.ref Focus command focuses Control::Scene node by reference!
        let slider_key = app.tree.key(530).unwrap();
        app.surface
            .at_mut(0)
            .unwrap()
            .reference_guarded(&app.tree, 1, slider_key, false, false)
            .unwrap();
        let slider_hwnd = app.surface.at(0).unwrap().spec_handle(slider_key).unwrap();
        assert!(!slider_hwnd.is_null());
    }

    #[test]
    fn fatal_errors_skip_the_message_box_in_unattended_runs() {
        assert!(!unattended(false, false, false));
        assert!(unattended(true, false, false));
        assert!(unattended(false, true, false));
        assert!(unattended(false, false, true));
    }

    #[test]
    fn driven_press_enter_on_picker_buttons_fails_instead_of_showing_a_picker() {
        use crate::spec::plan::Step;
        use crate::wire_builder::Commands;

        crate::effects::register_files_for_tests();
        let (mut app, _send) = scripted_app();
        assert!(app.driven);
        let pump = app.pump.0;
        while take_posted_dialog_event(pump) {}

        // A window default makes Enter resolve to the focused picker button,
        // the path that used to queue a real IFileOpenDialog.
        let mut cmds = Commands::new();
        cmds.element(501, 3, 0, "ui-file-button")
            .listen(501, 11, "change")
            .text(502, 501, 0, "Import")
            .element(503, 3, 0, "ui-folder-button")
            .listen(503, 12, "change")
            .text(504, 503, 0, "Choose Folder")
            .element(505, 3, 0, "prim-box")
            .attr(505, "spec-kind", Some("button"))
            .attr(505, "a11y-role", Some("button"))
            .attr(505, "a11y-name", Some("Save"))
            .attr(505, "window-default", Some("true"))
            .listen(505, 13, "click")
            .element(506, 505, 0, "prim-text")
            .attr(506, "text", Some("Save"));
        let mut batch = vec![0];
        batch.extend_from_slice(cmds.bytes());
        app.apply(&batch).unwrap();

        for (role, name, what) in [
            ("file-button", "Import", "file picker"),
            ("folder-button", "Choose Folder", "folder picker"),
        ] {
            let error = app
                .spec_step(&Step {
                    line: 1,
                    column: 1,
                    command: "press-enter",
                    args: vec!["1", role, name],
                })
                .expect_err("press-enter on a picker button must fail in a driven app");
            assert!(error.contains(what), "{error}");
            assert!(error.contains("(files …) or (folder …)"), "{error}");
            assert!(app.dialogs.is_empty());
            assert!(!take_posted_dialog_event(pump));
        }
    }

    #[test]
    fn selected_surface_never_stays_on_modal_blocked_owner() {
        use crate::wire_builder::Commands;
        use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;

        register_test_class();
        let window = create_window("managed").unwrap();
        let pump = create_pump().unwrap();
        let (send, incoming) = channel();
        let mut app = App {
            executor: TurnExecutor::default(),
            tree: Tree::new(),
            calendars: BTreeMap::new(),
            surface: SurfaceRegistry::new(
                window,
                "managed".into(),
                true,
                DisplayPreferences {
                    text_scale: 1.0,
                    animations: false,
                },
            ),
            pump,
            close_requests: VecDeque::new(),
            dialogs: VecDeque::new(),
            dialog_active: false,
            pending_menu: None,
            menu_active: false,
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects: Effects::new(send, Declarations::default()).unwrap(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            dirty: DirtyGuard::default(),
            pending_post_turns: Vec::new(),
            pending_edits: Vec::new(),
            report_selection: BTreeSet::new(),
            report_actions: VecDeque::new(),
            grid_intents: VecDeque::new(),
            focus_departures: BTreeSet::new(),
            driven: true,
            display_settings: DisplaySettings::new(),
            unsynced: false,
            pump_armed: true,
            idle_ticks: 0,
            sentry: None,
            probes: recording::SyncProbes::default(),
            script: Some(Box::new(|_| vec![0])),
        };

        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch).unwrap();
        };

        let mut mount = Commands::new();
        mount
            .element(1, 0, 0, "ui-windows")
            .element(10, 1, 0, "ui-window")
            .listen(10, 10, "close-request")
            .element(11, 10, 0, "ui-window-content")
            .element(12, 11, 0, "ui-vstack")
            .element(20, 1, 0, "ui-window")
            .listen(20, 20, "close-request")
            .element(21, 20, 0, "ui-window-content")
            .element(22, 21, 0, "ui-vstack");
        apply_cmds(&mut app, mount);

        let w1 = app.tree.key(10).unwrap();
        let w2 = app.tree.key(20).unwrap();
        let w1_hwnd = app.surface.handle(w1).unwrap();
        app.select_surface(w1).unwrap();
        assert_eq!(app.surface.selected(), w1);

        // Opening a modal dialog on selected W1 moves selection off blocked W1 onto D1.
        let mut open_modal = Commands::new();
        open_modal
            .element(30, 12, 0, "ui-dialog")
            .attr(30, "dialog-title", Some("Confirm"))
            .listen(30, 30, "close-request")
            .element(31, 30, 0, "ui-dialog-content")
            .element(32, 31, 0, "ui-text");
        apply_cmds(&mut app, open_modal);

        let d1 = app.tree.key(30).unwrap();
        let d1_hwnd = app.surface.handle(d1).unwrap();
        assert_eq!(app.surface.selected(), d1);
        assert!(app.surface.blocked(w1));
        assert_eq!(unsafe { IsWindowEnabled(w1_hwnd) }, 0);
        assert_ne!(unsafe { IsWindowEnabled(d1_hwnd) }, 0);

        // Selecting W2 and then unmounting W2 while W1 is blocked by D1 must select D1, not W1.
        app.select_surface(w2).unwrap();
        assert_eq!(app.surface.selected(), w2);
        let mut close_w2 = Commands::new();
        close_w2.remove(20);
        apply_cmds(&mut app, close_w2);
        assert_eq!(app.surface.selected(), d1);
        assert!(!app.surface.blocked(app.surface.selected()));

        // Remount W2 as another window, keep D1 selected, then close D1:
        // selection returns to D1's restored owner W1 and re-enables W1.
        let mut remount_w2 = Commands::new();
        remount_w2
            .element(40, 1, 0, "ui-window")
            .listen(40, 40, "close-request")
            .element(41, 40, 0, "ui-window-content")
            .element(42, 41, 0, "ui-vstack");
        apply_cmds(&mut app, remount_w2);
        assert_eq!(app.surface.selected(), d1);

        let mut close_d1 = Commands::new();
        close_d1.remove(30);
        apply_cmds(&mut app, close_d1);
        assert_eq!(app.surface.selected(), w1);
        assert!(!app.surface.blocked(w1));
        assert_ne!(unsafe { IsWindowEnabled(w1_hwnd) }, 0);
    }

    #[test]
    fn queued_close_request_is_skipped_while_calendar_is_open() {
        use crate::wire_builder::Commands;
        use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;

        let (mut app, _send) = scripted_app();
        let mut cmds = Commands::new();
        cmds.element(500, 3, 0, "ui-date-picker")
            .attr(500, "value", Some("2026-04-05"))
            .listen(500, 50, "change");
        let mut batch = vec![0];
        batch.extend_from_slice(cmds.bytes());
        app.apply(&batch).unwrap();

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let surface = app.surface.at(root).unwrap();
        let mut button = null_mut();
        // SAFETY: Enumerates child HWNDs owned by this thread's test window.
        let mut child = unsafe { GetWindow(root_hwnd, GW_CHILD) };
        while !child.is_null() {
            if surface.calendar_origin(child).is_some() {
                button = child;
                break;
            }
            child = unsafe { GetWindow(child, GW_HWNDNEXT) };
        }
        assert!(!button.is_null(), "expected date-picker calendar button");

        // Queue a pending WM_CLOSE before the calendar opens on the same window.
        app.close_requests.push_back((root, root_hwnd as usize));
        app.open_calendar(button).unwrap();
        assert!(app.calendars.contains_key(&root));
        assert_eq!(unsafe { IsWindowEnabled(root_hwnd) }, 0);

        // Draining close_requests or requesting close while calendar is open must not
        // shut down the window or orphan the calendar.
        app.drain_closes().unwrap();
        app.request_close(root).unwrap();
        assert!(!app.exited());
        assert!(app.calendars.contains_key(&root));
        assert!(app.close_requests.is_empty());

        // Dismissing the calendar re-enables the owner so a subsequent close exits cleanly.
        assert!(app.calendar_action(root, CalendarAction::Close).unwrap());
        assert!(app.calendars.is_empty());
        assert_ne!(unsafe { IsWindowEnabled(root_hwnd) }, 0);

        app.request_close(root).unwrap();
        assert!(app.exited());
        assert!(app.quit_posted);
        assert!(app.calendars.is_empty());
        assert!(app.close_requests.is_empty());
    }

    struct AppGuard(HWND);

    impl AppGuard {
        fn install(app: App) -> Self {
            let pump = app.pump.0;
            APP.with(|state| {
                *state.borrow_mut() = Some(app);
            });
            Self(pump)
        }
    }

    impl Drop for AppGuard {
        fn drop(&mut self) {
            let app = APP.with(|state| state.borrow_mut().take());
            drop(app);
            FAILURE.with(|failure| failure.borrow_mut().take());
            let mut msg = MSG::default();
            // SAFETY: Drains test-posted messages from this thread's own queue.
            unsafe {
                while PeekMessageW(&mut msg, self.0, DIALOG_EVENTS, DIALOG_EVENTS, PM_REMOVE) != 0 {
                }
                while PeekMessageW(&mut msg, self.0, TURN_COMPLETE, TURN_COMPLETE, PM_REMOVE) != 0 {
                }
                while PeekMessageW(&mut msg, null_mut(), WM_QUIT, WM_QUIT, PM_REMOVE) != 0 {}
            }
        }
    }

    fn take_posted_dialog_event(pump: HWND) -> bool {
        let mut msg = MSG::default();
        // SAFETY: Reads this thread's own message queue for the test pump HWND.
        unsafe { PeekMessageW(&mut msg, pump, DIALOG_EVENTS, DIALOG_EVENTS, PM_REMOVE) != 0 }
    }

    #[test]
    fn queued_modal_dialogs_clear_on_exit_and_never_run_after_exit() {
        let (mut app, _send) = scripted_app();
        // Only an interactive app queues real dialogs; none of them runs here,
        // and the unit-test modal guard would panic if one did.
        app.driven = false;
        let pump = app.pump.0;
        app.queue_dialog(crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 7,
            multiple: false,
            filters: Vec::new(),
        })
        .unwrap();
        assert_eq!(app.dialogs.len(), 1);

        // Exiting clears any queued modal dialogs and blocks queuing new ones.
        app.surface.shutdown();
        app.finish_exit();
        assert!(app.exited());
        assert!(app.quit_posted);
        assert!(app.dialogs.is_empty());

        app.queue_dialog(crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 8,
            multiple: false,
            filters: Vec::new(),
        })
        .unwrap();
        assert!(app.dialogs.is_empty());

        // Even if a stale dialog were present when DIALOG_EVENTS runs after exit,
        // `run_queued_dialogs` discards it without running it.
        app.dialogs.push_back(crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 9,
            multiple: false,
            filters: Vec::new(),
        });
        let _guard = AppGuard::install(app);
        run_queued_dialogs(pump);

        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert!(app.dialogs.is_empty());
            assert!(!app.dialog_active);
        });
        assert!(FAILURE.with(|failure| failure.borrow().is_none()));
    }

    #[test]
    fn cancelling_active_modal_picker_ask_suppresses_delivery_and_releases_handles() {
        crate::effects::register_files_for_tests();
        let (mut app, _send) = scripted_app();

        // Simulate ask 42 currently executing its modal dialog while ask 43 sits queued.
        let active_dialog = crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 42,
            multiple: false,
            filters: Vec::new(),
        };
        app.effects.begin_modal(&active_dialog);
        app.dialogs.push_back(crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 43,
            multiple: false,
            filters: Vec::new(),
        });

        // Opcode 14 cancels both the active ask (42) and the queued ask (43).
        let mut cancel_cmd = vec![0];
        cancel_cmd.push(14);
        cancel_cmd.extend(42u32.to_le_bytes());
        cancel_cmd.push(14);
        cancel_cmd.extend(43u32.to_le_bytes());
        app.apply(&cancel_cmd).unwrap();
        assert!(app.dialogs.is_empty());

        let (outcome, tokens) =
            crate::effects::test_ask_files_outcome(42, PathBuf::from("Cargo.toml"));
        assert_eq!(tokens.len(), 1);
        assert!(crate::effects::file_handle_live(tokens[0]));

        // Finishing the cancelled active ask suppresses delivery and drops its handles.
        app.effects.finish_modal(outcome).unwrap();
        assert!(app.incoming.try_recv().is_err());
        assert!(!crate::effects::file_handle_live(tokens[0]));

        // An uncancelled active ask still delivers its answer and keeps its handles live.
        let live_dialog = crate::effects::ModalDialog::OpenAsk {
            owner: null_mut(),
            id: 44,
            multiple: false,
            filters: Vec::new(),
        };
        app.effects.begin_modal(&live_dialog);
        let (outcome, live_tokens) =
            crate::effects::test_ask_files_outcome(44, PathBuf::from("Cargo.toml"));
        app.effects.finish_modal(outcome).unwrap();
        let event = app
            .incoming
            .try_recv()
            .expect("uncancelled picker ask should deliver");
        assert!(matches!(event, Event::Files { handler: 44, .. }));
        assert!(crate::effects::file_handle_live(live_tokens[0]));
        crate::effects::discard_test_file_handles(live_tokens);
    }

    #[test]
    fn save_errors_defer_from_poll_into_modal_dialog_queue() {
        // Interactive mode queues SaveError as a modal dialog outside `APP.borrow_mut()`.
        let (mut app, _send) = scripted_app();
        app.driven = false;
        let pump = app.pump.0;
        let owner = app.surface.handle(crate::wire::ROOT).unwrap();
        while take_posted_dialog_event(pump) {}

        app.effects
            .queue_save_failure_for_test(owner, "disk full".into());
        app.poll().unwrap();

        assert_eq!(app.dialogs.len(), 1);
        match app.dialogs.pop_front().unwrap() {
            crate::effects::ModalDialog::SaveError {
                owner: queued_owner,
                message,
            } => {
                assert_eq!(queued_owner, owner);
                assert_eq!(message, "disk full");
            }
            _ => panic!("expected deferred SaveError modal dialog"),
        }
        assert!(take_posted_dialog_event(pump));

        // Driven/spec mode skips modal MessageBoxW queuing.
        let (mut driven_app, _send) = scripted_app();
        assert!(driven_app.driven);
        let driven_pump = driven_app.pump.0;
        while take_posted_dialog_event(driven_pump) {}
        driven_app
            .effects
            .queue_save_failure_for_test(null_mut(), "spec disk full".into());
        driven_app.poll().unwrap();
        assert!(driven_app.dialogs.is_empty());
        assert!(!take_posted_dialog_event(driven_pump));
    }

    #[test]
    fn reentrant_dialog_events_reposts_when_app_is_borrowed() {
        let (mut app, _send) = scripted_app();
        let pump = app.pump.0;
        while take_posted_dialog_event(pump) {}
        app.dialogs
            .push_back(crate::effects::ModalDialog::SaveError {
                owner: null_mut(),
                message: "deferred".into(),
            });
        let _guard = AppGuard::install(app);

        // Re-entrant DIALOG_EVENTS while `APP` is mutably borrowed must re-post itself
        // instead of stranding queued dialogs.
        APP.with(|state| {
            let borrowed = state.borrow_mut();
            // SAFETY: Calling `window_proc` directly on this UI thread with `DIALOG_EVENTS`.
            let result = unsafe { window_proc(pump, DIALOG_EVENTS, 0, 0) };
            assert_eq!(result, 0);
            let app = borrowed.as_ref().unwrap();
            assert_eq!(app.dialogs.len(), 1);
            assert!(!app.dialog_active);
        });
        assert!(take_posted_dialog_event(pump));

        // A nested DIALOG_EVENTS while another modal dialog is already active must not
        // pop a second dialog or clear `dialog_active`.
        APP.with(|state| {
            state.borrow_mut().as_mut().unwrap().dialog_active = true;
        });
        run_queued_dialogs(pump);
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.dialogs.len(), 1);
            assert!(app.dialog_active);
        });
    }

    #[test]
    fn capture_cancels_on_disable_calendar_deactivation_and_blocked_capturechanged() {
        use crate::surface_input::{CAPTURE, PACED, Phase};
        use crate::wire_builder::Commands;
        use std::rc::Rc;

        let (mut app, _send) = scripted_app();
        let delivered = Rc::new(RefCell::new(Vec::<(u32, Vec<u8>)>::new()));
        let log = Rc::clone(&delivered);
        app.script = Some(Box::new(move |event| {
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                log.borrow_mut().push((*handler, payload.clone()));
            }
            vec![0]
        }));

        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch).unwrap();
        };

        let mut mount = Commands::new();
        mount
            .element(400, 3, 0, "ui-panel")
            .prop(400, 3, "pad")
            .listen_with(400, 10, "pointerdown", 3, CAPTURE)
            .listen_with(400, 11, "pointermove", 3, PACED)
            .listen_with(400, 12, "pointerup", 3, 0)
            .listen_with(400, 13, "pointercancel", 3, 0)
            .element(401, 3, 0, "ui-date-picker")
            .attr(401, "value", Some("2026-04-05"))
            .listen(401, 20, "change");
        apply_cmds(&mut app, mount);

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let pad_key = app.tree.key(400).unwrap();
        let pad_hwnd = app.surface.at(root).unwrap().spec_handle(pad_key).unwrap();

        // 1. Disabling the captured surface mid-drag cancels capture and queues Cancel.
        app.spec_pointer(pad_key, Phase::Down, Some((1000, 2000)))
            .unwrap();
        app.drain_input().unwrap();
        assert!(app.has_captured_drag());
        delivered.borrow_mut().clear();

        let mut disable = Commands::new();
        disable.attr(400, "enabled", Some("false"));
        apply_cmds(&mut app, disable);
        assert!(!app.has_captured_drag());

        // Subsequent pointer-down while disabled must not capture or enqueue.
        app.spec_pointer(pad_key, Phase::Down, Some((1500, 2500)))
            .unwrap();
        assert!(!app.has_captured_drag());

        app.drain_input().unwrap();
        let handlers: Vec<u32> = delivered.borrow().iter().map(|(h, _)| *h).collect();
        assert_eq!(handlers, vec![13]);
        delivered.borrow_mut().clear();

        // Re-enable panel for calendar and deactivation checks.
        let mut enable = Commands::new();
        enable.attr(400, "enabled", Some("true"));
        apply_cmds(&mut app, enable);

        // 2. Opening a Calendar popup mid-drag cancels capture and delivers Cancel.
        let mut button = null_mut();
        // SAFETY: Enumerates child HWNDs owned by this thread's test window.
        let mut child = unsafe { GetWindow(root_hwnd, GW_CHILD) };
        while !child.is_null() {
            if app
                .surface
                .at(root)
                .unwrap()
                .calendar_origin(child)
                .is_some()
            {
                button = child;
                break;
            }
            child = unsafe { GetWindow(child, GW_HWNDNEXT) };
        }
        assert!(!button.is_null());

        app.spec_pointer(pad_key, Phase::Down, Some((2000, 3000)))
            .unwrap();
        app.drain_input().unwrap();
        assert!(app.has_captured_drag());
        delivered.borrow_mut().clear();

        app.open_calendar(button).unwrap();
        assert!(!app.has_captured_drag());
        app.drain_input().unwrap();
        let handlers: Vec<u32> = delivered.borrow().iter().map(|(h, _)| *h).collect();
        assert_eq!(handlers, vec![13]);
        delivered.borrow_mut().clear();

        assert!(app.calendar_action(root, CalendarAction::Close).unwrap());

        // 3. WM_ACTIVATE(WA_INACTIVE) cancels active drag on that surface, and
        //    WM_CAPTURECHANGED arriving while blocked still cancels idempotently.
        app.spec_pointer(pad_key, Phase::Down, Some((3000, 4000)))
            .unwrap();
        app.drain_input().unwrap();
        assert!(app.has_captured_drag());
        delivered.borrow_mut().clear();

        app.driven = false;
        let _guard = AppGuard::install(app);
        // SAFETY: Dispatching WM_ACTIVATE(WA_INACTIVE) to our thread's test HWND.
        unsafe { window_proc(root_hwnd, WM_ACTIVATE, WA_INACTIVE as usize, 0) };
        // Duplicate WM_CAPTURECHANGED after capture was already released must be a no-op.
        queue_surface_mouse(pad_hwnd, WM_CAPTURECHANGED, 0, 0);

        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            assert!(!app.has_captured_drag());
            app.drain_input().unwrap();
        });
        let handlers: Vec<u32> = delivered.borrow().iter().map(|(h, _)| *h).collect();
        assert_eq!(handlers, vec![13]);
    }

    #[test]
    fn stale_pointer_zone_is_dropped_for_move_and_stripped_for_up() {
        use crate::surface_input::{CAPTURE, PACED, Phase};
        use crate::wire_builder::Commands;
        use std::rc::Rc;

        let (mut app, _send) = scripted_app();
        let delivered = Rc::new(RefCell::new(Vec::<(u32, Vec<u8>)>::new()));
        let log = Rc::clone(&delivered);
        app.script = Some(Box::new(move |event| {
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                log.borrow_mut().push((*handler, payload.clone()));
            }
            vec![0]
        }));

        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch).unwrap();
        };

        let mut mount = Commands::new();
        mount
            .element(410, 3, 0, "ui-panel")
            .prop(410, 3, "zone-a")
            .listen_with(410, 30, "pointerdown", 3, CAPTURE)
            .listen_with(410, 31, "pointermove", 3, PACED)
            .listen_with(410, 32, "pointerup", 3, 0)
            .element(411, 3, 0, "ui-panel")
            .prop(411, 3, "zone-b");
        apply_cmds(&mut app, mount);

        let key_a = app.tree.key(410).unwrap();
        let key_b = app.tree.key(411).unwrap();

        app.pointer_for_test(key_a, Phase::Down, Some((key_a, 1000, 1000)));
        app.pointer_for_test(key_a, Phase::Move, Some((key_b, 4000, 5000)));
        app.pointer_for_test(key_a, Phase::Up, Some((key_b, 4200, 5200)));

        // Rename zone-b before draining so queued samples referencing "zone-b" are stale.
        let mut rename = Commands::new();
        rename.prop(411, 3, "zone-b-renamed");
        apply_cmds(&mut app, rename);

        app.drain_input().unwrap();
        let events = delivered.borrow();
        let handlers: Vec<u32> = events.iter().map(|(h, _)| *h).collect();
        // Down (fresh on zone-a) and Up (preserved, location stripped) deliver; stale Move is dropped.
        assert_eq!(handlers, vec![30, 32]);
        assert_eq!(events[0].1[10], 1, "Down kept fresh zone-a location");
        assert_eq!(
            events[1].1[10], 0,
            "Up stripped stale zone-b coordinates instead of dropping release"
        );
    }

    #[test]
    fn ime_composition_defers_sync_restore_and_apply_value_across_edit_controls() {
        use crate::win32::{set_text, window_text};
        use crate::wire_builder::Commands;

        let (mut app, _send) = scripted_app();
        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch).unwrap();
        };

        let mut mount = Commands::new();
        mount
            .element(420, 3, 0, "ui-time-picker")
            .attr(420, "value", Some("09:30"))
            .element(422, 3, 0, "ui-date-picker")
            .attr(422, "value", Some("2026-04-05"));
        apply_cmds(&mut app, mount);

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let time_key = app.tree.key(420).unwrap();
        let date_key = app.tree.key(422).unwrap();
        let time_hwnd = app.surface.at(root).unwrap().spec_handle(time_key).unwrap();
        let date_hwnd = app.surface.at(root).unwrap().spec_handle(date_key).unwrap();

        let take_apply_pending = |expected: HWND| -> bool {
            let mut msg = MSG::default();
            let mut saw = false;
            // SAFETY: Reads posted APPLY_PENDING_EDIT messages on this test thread.
            unsafe {
                while PeekMessageW(
                    &mut msg,
                    root_hwnd,
                    APPLY_PENDING_EDIT,
                    APPLY_PENDING_EDIT,
                    PM_REMOVE,
                ) != 0
                {
                    if msg.lParam as HWND == expected {
                        saw = true;
                    }
                }
            }
            saw
        };

        // 1. CivilEdit (TimePicker): controlled value sync and restore_controlled_value
        //    must not clobber active IME composition, and must settle on WM_IME_ENDCOMPOSITION.
        // SAFETY: Sending IME composition lifecycle messages to this thread's live child HWND.
        unsafe { SendMessageW(time_hwnd, WM_IME_STARTCOMPOSITION, 0, 0) };
        assert!(composing(time_hwnd));
        set_text(time_hwnd, "composing-time");

        let mut update_time = Commands::new();
        update_time.attr(420, "value", Some("14:45"));
        apply_cmds(&mut app, update_time);
        assert_eq!(window_text(time_hwnd), "composing-time");

        // SAFETY: Ending IME composition on this thread's live child HWND.
        unsafe { SendMessageW(time_hwnd, WM_IME_ENDCOMPOSITION, 0, 0) };
        assert!(!composing(time_hwnd));
        assert!(
            take_apply_pending(time_hwnd),
            "CivilEdit (TimePicker) must post APPLY_PENDING_EDIT when IME composition ends"
        );
        app.surface.at_mut(root).unwrap().settle_edit(time_hwnd);
        assert_ne!(window_text(time_hwnd), "composing-time");
        assert!(
            window_text(time_hwnd).contains("45"),
            "CivilEdit (TimePicker) should reconcile to the deferred controlled time after IME ends"
        );

        // 2. CivilEdit (DatePicker): controlled value sync defers during IME composition.
        // SAFETY: Sending IME composition lifecycle messages to this thread's live child HWND.
        unsafe { SendMessageW(date_hwnd, WM_IME_STARTCOMPOSITION, 0, 0) };
        assert!(composing(date_hwnd));
        set_text(date_hwnd, "2026-04-xx");

        let mut update_date = Commands::new();
        update_date.attr(422, "value", Some("2026-05-01"));
        apply_cmds(&mut app, update_date);
        assert_eq!(window_text(date_hwnd), "2026-04-xx");

        // SAFETY: Ending IME composition on this thread's live child HWND.
        unsafe { SendMessageW(date_hwnd, WM_IME_ENDCOMPOSITION, 0, 0) };
        assert!(!composing(date_hwnd));
        assert!(take_apply_pending(date_hwnd));
        app.surface.at_mut(root).unwrap().settle_edit(date_hwnd);
        assert_ne!(window_text(date_hwnd), "2026-04-xx");
        assert!(
            window_text(date_hwnd).contains("2026"),
            "CivilEdit should reconcile to the deferred controlled date after IME ends"
        );
    }

    #[test]
    fn search_box_menu_button_and_system_facts_dispatch_interactions() {
        use crate::wire_builder::Commands;

        let (mut app, _send) = scripted_app();
        app.driven = false;
        let received = std::rc::Rc::new(std::cell::RefCell::new(Vec::<(u32, Vec<u8>)>::new()));
        app.script = Some(Box::new({
            let received = received.clone();
            move |event| {
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    received.borrow_mut().push((*handler, payload.clone()));
                }
                vec![0]
            }
        }));

        let mut mount = Commands::new();
        mount
            // SystemFacts listener (500)
            .element(500, 3, 0, "prim-box")
            .listen_with(500, 1001, SYSTEM_FACTS_EVENT, 1, 0)
            // Control::Scene SearchBox (530) with descendant prim-text-edit (531)
            .element(530, 3, 0, "prim-box")
            .attr(530, "spec-kind", Some("search-box"))
            .attr(530, "a11y-name", Some("Filter"))
            .listen_with(530, 1006, "key-down", 1, 0)
            .element(531, 530, 0, "prim-text-edit")
            .attr(531, "value", Some("hello"))
            .listen_with(531, 1005, "input", 1, 0)
            // MenuButton (540)
            .element(540, 3, 0, "ui-menu-button")
            .attr(540, "title", Some("More"))
            .element(541, 540, 0, "ui-menu-item")
            .attr(541, "menu-key", Some("rename"))
            .attr(541, "label", Some("Rename"))
            .listen_with(541, 1007, "select", 1, 0)
            // Control::Scene Toolbar with toolbar-button (550)
            .element(550, 3, 0, "prim-box")
            .attr(550, "spec-kind", Some("toolbar"))
            .attr(550, "a11y-role", Some("toolbar"))
            .attr(550, "a11y-name", Some("Main"))
            .element(551, 550, 0, "prim-box")
            .attr(551, "spec-kind", Some("toolbar-button"))
            .attr(551, "a11y-role", Some("button"))
            .attr(551, "a11y-name", Some("Run"))
            .listen_with(551, 1008, "click", 10, 0);
        let mut batch = vec![0];
        batch.extend_from_slice(mount.bytes());
        app.apply(&batch).unwrap();
        app.drain_private().unwrap();

        // 0. Live `roc-system-facts` event delivered once and not re-sent when unchanged.
        let facts_events: Vec<String> = received
            .borrow()
            .iter()
            .filter(|(h, _)| *h == 1001)
            .map(|(_, bytes)| String::from_utf8(bytes.clone()).unwrap())
            .collect();
        assert_eq!(facts_events.len(), 1);
        assert_eq!(facts_events[0].split(';').count(), 6);
        app.sync_system_facts().unwrap();
        assert_eq!(
            received.borrow().iter().filter(|(h, _)| *h == 1001).count(),
            1,
            "unchanged SystemFacts must not re-send"
        );

        let root = crate::wire::ROOT;
        let search_key = app.tree.key(530).unwrap();
        let edit_key = app.tree.key(531).unwrap();
        let menu_hwnd = app
            .surface
            .at(root)
            .unwrap()
            .spec_handle(app.tree.key(540).unwrap())
            .unwrap();
        let tb_btn_key = app.tree.key(551).unwrap();

        // 1. Control::Scene Toolbar button spec introspection & click dispatch.
        assert_eq!(
            app.surface
                .at(root)
                .unwrap()
                .spec_text(&app.tree, tb_btn_key)
                .unwrap(),
            "Run"
        );
        app.invoke_scene_click(tb_btn_key).unwrap();
        assert!(received.borrow().iter().any(|(h, _)| *h == 1008));

        // 2. Control::Scene SearchBox spec introspection: read text, dispatch input & key-down.
        assert_eq!(
            app.surface
                .at(root)
                .unwrap()
                .spec_text(&app.tree, search_key)
                .unwrap(),
            "hello"
        );
        assert_eq!(
            crate::view::spec_scene_text_edit(&app.tree, search_key),
            Some(edit_key)
        );
        app.deliver_control_event(edit_key, "input", "rust".into())
            .unwrap();
        assert_eq!(received.borrow().last(), Some(&(1005, b"rust".to_vec())));
        app.deliver_control_event(edit_key, "key-down", "Enter|".into())
            .unwrap();
        assert_eq!(received.borrow().last(), Some(&(1006, b"Enter|".to_vec())));

        // 3. MenuButton click queues a PendingMenu (without blocking or borrowing).
        app.command(menu_hwnd, BN_CLICKED as u16).unwrap();
        let pending = app
            .pending_menu
            .take()
            .expect("menu button should queue PendingMenu");
        assert_eq!(pending.items.len(), 1);
        assert_eq!(pending.items[0].key, "rename");
        assert_eq!(
            menu::validate_choice(&app.tree, pending.source_key, &pending.items, 1),
            Some(app.tree.key(541).unwrap())
        );
    }

    fn async_app<F>(runner: F) -> (App, Sender<Event>)
    where
        F: FnMut(Event) -> Result<Vec<u8>> + Send + 'static,
    {
        let (mut app, send) = scripted_app();
        app.driven = false;
        app.script = None;
        let engine_thread = turn_executor::EngineThread::from_runner(app.pump.0, runner).unwrap();
        app.executor = TurnExecutor::EngineThread(engine_thread);
        (app, send)
    }

    fn take_turn_complete(pump: HWND) -> bool {
        let mut msg = MSG::default();
        // SAFETY: Peeks `TURN_COMPLETE` from this test thread's own message queue.
        unsafe { PeekMessageW(&mut msg, pump, TURN_COMPLETE, TURN_COMPLETE, PM_REMOVE) != 0 }
    }

    fn wait_turn_complete(pump: HWND) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while std::time::Instant::now() < deadline {
            if take_turn_complete(pump) {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        panic!("timed out waiting for TURN_COMPLETE on pump HWND");
    }

    #[test]
    fn async_engine_thread_pump_transitions_and_merges_metrics() {
        use std::sync::{Arc, Mutex};
        use std::thread::ThreadId;

        let ui_thread = std::thread::current().id();
        let seen_thread: Arc<Mutex<Option<ThreadId>>> = Arc::new(Mutex::new(None));
        let (gate_tx, gate_rx) = channel::<()>();
        let (started_tx, started_rx) = channel::<()>();

        let seen = Arc::clone(&seen_thread);
        let (app, send) = async_app(move |event| {
            *seen.lock().unwrap() = Some(std::thread::current().id());
            let _ = started_tx.send(());
            let _ = gate_rx.recv();
            let mut out = vec![0];
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                let value = std::str::from_utf8(&payload).unwrap();
                text(&mut out, 12, 200 + handler, None, value);
            }
            Ok(out)
        });
        let pump = app.pump.0;
        let _guard = AppGuard::install(app);
        // Bind `gate_tx` after `_guard` so unwinding on panic closes the gate
        // before `AppGuard::drop` joins the engine thread.
        let gate_tx = gate_tx;

        send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: 0,
            payload: b"Async 0".to_vec(),
        })
        .unwrap();
        send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: 1,
            payload: b"Async 1".to_vec(),
        })
        .unwrap();

        let spans_before = crate::work::Spans::now();
        let work_before = crate::work::Work::now();

        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            app.poll().unwrap();
            // Turn 0 is InFlight on the engine thread; Turn 1 stays queued.
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert!(app.batch.is_open());
            assert_eq!(app.pending_events.len(), 1);
            // A second poll while InFlight must NOT start Turn 1 early.
            app.poll().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert_eq!(app.pending_events.len(), 1);
        });

        started_rx
            .recv_timeout(std::time::Duration::from_secs(5))
            .expect("engine thread should start Turn 0");
        assert_ne!(
            *seen_thread.lock().unwrap(),
            Some(ui_thread),
            "turn must run off the UI thread"
        );

        // Release Turn 0; wait for TURN_COMPLETE and dispatch it via window_proc.
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        // SAFETY: Dispatching `TURN_COMPLETE` to our test pump HWND on the UI thread.
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        // Turn 0 applied (deferred sync inside open batch) and Turn 1 started immediately!
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert!(app.unsynced);
            assert!(app.batch.is_open());
            assert!(app.pending_events.is_empty());
        });

        started_rx
            .recv_timeout(std::time::Duration::from_secs(5))
            .expect("engine thread should start Turn 1");
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        // SAFETY: Dispatching `TURN_COMPLETE` to our test pump HWND on the UI thread.
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        let work = crate::work::Work::since(work_before);
        let spans = crate::work::Spans::since(spans_before);
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            assert!(!app.unsynced);
            assert!(!app.batch.is_open());
            assert_eq!(texts(app)[0], "Async 0");
            assert_eq!(texts(app)[1], "Async 1");
        });
        assert_eq!(work.get(Op::RocTurn), 2);
        assert_eq!(work.get(Op::SurfaceSync), 1);
        assert_eq!(spans.calls(crate::work::Span::Turn), 2);
        assert!(spans.ticks(crate::work::Span::Turn) > 0);
    }

    #[test]
    fn async_batch_coalesces_turns_flushes_structural_and_enforces_50ms_timeout() {
        // 1. Structural turn in the middle of an async batch flushes immediately.
        let (app, send) = async_app(|event| {
            let mut out = vec![0];
            if let Event::Turn { handler, .. } = event {
                match handler {
                    0 => text(&mut out, 12, 200, None, "First"),
                    1 => element(&mut out, 600, 3, "ui-text"),
                    2 => text(&mut out, 12, 201, None, "Third"),
                    _ => {}
                }
            }
            Ok(out)
        });
        let pump = app.pump.0;
        let _guard = AppGuard::install(app);

        for handler in 0..3 {
            send.send(Event::Turn {
                node: EFFECT_NODE,
                handler,
                payload: Vec::new(),
            })
            .unwrap();
        }
        let work_start = crate::work::Work::now();
        APP.with(|state| state.borrow_mut().as_mut().unwrap().poll().unwrap());

        // Turn 0 (non-structural): deferred -> 0 syncs so far.
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert_eq!(crate::work::Work::since(work_start).get(Op::SurfaceSync), 0);

        // Turn 1 (structural): flushes immediately -> 1 sync so far.
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert_eq!(crate::work::Work::since(work_start).get(Op::SurfaceSync), 1);

        // Turn 2 (non-structural, last in queue): closes batch and flushes -> 2 syncs total.
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert_eq!(crate::work::Work::since(work_start).get(Op::SurfaceSync), 2);
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            assert!(!app.unsynced);
            assert_eq!(texts(app)[0], "First");
            assert_eq!(texts(app)[1], "Third");
        });
        drop(_guard);

        // 2. A batch running >= 50 ms flushes `unsynced` even while more events are queued.
        let (app, send) = async_app(|event| {
            let mut out = vec![0];
            if let Event::Turn { handler, .. } = event {
                if handler == 0 {
                    std::thread::sleep(std::time::Duration::from_millis(60));
                }
                text(
                    &mut out,
                    12,
                    200 + handler,
                    None,
                    &format!("Slow {handler}"),
                );
            }
            Ok(out)
        });
        let pump = app.pump.0;
        let _guard = AppGuard::install(app);

        for handler in 0..2 {
            send.send(Event::Turn {
                node: EFFECT_NODE,
                handler,
                payload: Vec::new(),
            })
            .unwrap();
        }
        let work_start = crate::work::Work::now();
        APP.with(|state| state.borrow_mut().as_mut().unwrap().poll().unwrap());

        // Turn 0 ran > 50 ms: batch expires and flushes BEFORE Turn 1 starts!
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert_eq!(
            crate::work::Work::since(work_start).get(Op::SurfaceSync),
            1,
            "50 ms batch timeout must flush unsynced state before starting Turn 1"
        );
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(texts(app)[0], "Slow 0");
            assert_eq!(app.pump_state, PumpState::InFlight);
        });

        // Turn 1 finishes and flushes its own update.
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            assert!(!app.unsynced);
            assert_eq!(texts(app)[1], "Slow 1");
        });
    }

    #[test]
    fn held_input_queues_during_inflight_defers_across_modal_and_stops_on_new_turn() {
        use crate::wire_builder::Commands;
        use std::sync::{Arc, Mutex};

        let (gate_tx, gate_rx) = channel::<()>();
        let received: Arc<Mutex<Vec<u32>>> = Arc::new(Mutex::new(Vec::new()));
        let rec = Arc::clone(&received);
        let (mut app, send) = async_app(move |event| {
            let _ = gate_rx.recv();
            if let Event::Turn { handler, .. } = event {
                rec.lock().unwrap().push(handler);
            }
            Ok(vec![0])
        });

        let mut cmds = Commands::new();
        cmds.element(430, 3, 0, "prim-box")
            .attr(430, "spec-kind", Some("button"))
            .attr(430, "a11y-role", Some("button"))
            .attr(430, "a11y-name", Some("Go"))
            .attr(430, "window-default", Some("true"))
            .listen_with(430, 77, "click", 10, 0)
            .element(431, 430, 0, "prim-text")
            .attr(431, "text", Some("Go"));
        let mut batch = vec![0];
        batch.extend_from_slice(cmds.bytes());
        app.apply(&batch).unwrap();

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let btn_hwnd = app
            .surface
            .at(root)
            .unwrap()
            .spec_handle(app.tree.key(430).unwrap())
            .unwrap();
        let pump = app.pump.0;
        let _guard = AppGuard::install(app);
        // Bind `gate_tx` after `_guard` so unwinding on panic closes the gate
        // before `AppGuard::drop` joins the engine thread.
        let gate_tx = gate_tx;

        // Start Turn 1 (blocked on gate_rx).
        send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: 1,
            payload: Vec::new(),
        })
        .unwrap();
        APP.with(|state| state.borrow_mut().as_mut().unwrap().poll().unwrap());

        // While InFlight: non-client and paint messages pass through; client input is held.
        let paint_msg = MSG {
            hwnd: root_hwnd,
            message: WM_PAINT,
            wParam: 0,
            lParam: 0,
            time: 0,
            pt: POINT::default(),
        };
        let nc_msg = MSG {
            hwnd: root_hwnd,
            message: WM_NCLBUTTONDOWN,
            wParam: 0,
            lParam: 0,
            time: 0,
            pt: POINT::default(),
        };
        assert!(!hold_if_client_input(&paint_msg));
        assert!(!hold_if_client_input(&nc_msg));

        // Two WM_MOUSEMOVE on root_hwnd coalesce to one; Enter key starts a turn on replay;
        // a trailing WM_MOUSEMOVE on btn_hwnd stays queued behind it.
        let mv1 = MSG {
            hwnd: root_hwnd,
            message: WM_MOUSEMOVE,
            wParam: 0,
            lParam: 11,
            time: 1,
            pt: POINT::default(),
        };
        let enter = MSG {
            hwnd: root_hwnd,
            message: WM_KEYDOWN,
            wParam: usize::from(VK_RETURN),
            lParam: 0,
            time: 2,
            pt: POINT::default(),
        };
        let mv2 = MSG {
            hwnd: root_hwnd,
            message: WM_MOUSEMOVE,
            wParam: 0,
            lParam: 22,
            time: 3,
            pt: POINT::default(),
        };
        let mv_btn = MSG {
            hwnd: btn_hwnd,
            message: WM_MOUSEMOVE,
            wParam: 0,
            lParam: 33,
            time: 4,
            pt: POINT::default(),
        };
        assert!(hold_if_client_input(&mv1));
        assert!(hold_if_client_input(&enter));
        assert!(hold_if_client_input(&mv2));
        assert!(hold_if_client_input(&mv_btn));

        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(
                app.held_input.len(),
                3,
                "mv1 and mv2 on root_hwnd must coalesce"
            );
        });

        // Enter a modal loop while InFlight; finish Turn 1 inside the modal loop.
        // SAFETY: Dispatching modal loop entry to our test HWND.
        unsafe { window_proc(root_hwnd, WM_ENTERMENULOOP, 0, 0) };
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            assert!(app.in_modal());
        });

        // Held input MUST NOT replay while inside a modal loop.
        // SAFETY: Called on UI thread with `APP` unborrowed.
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::None
        ));
        APP.with(|state| assert_eq!(state.borrow().as_ref().unwrap().held_input.len(), 3));

        // Exit modal loop -> replay resumes!
        unsafe { window_proc(root_hwnd, WM_EXITMENULOOP, 0, 0) };
        // First held item is `enter` (mv1 was replaced by mv2 at the back).
        // Replaying `enter` fires default button click -> starts Turn 2 (`PumpState::InFlight`)!
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::Dispatched
        ));
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert_eq!(app.held_input.len(), 2, "remaining held input stays queued");
        });

        // Replay MUST stop immediately because Turn 2 is InFlight!
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::None
        ));

        // Finish Turn 2 -> replay drains the remaining 2 held mouse moves.
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::Dispatched
        ));
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::Dispatched
        ));
        assert!(matches!(
            unsafe { replay_next_held_input(ExecutionMode::Development) }.unwrap(),
            ReplayStep::None
        ));
        assert_eq!(*received.lock().unwrap(), vec![1, 77]);
    }

    #[test]
    fn native_dirty_guard_skips_stale_writes_and_focus_counter_skips_stale_focus() {
        use crate::win32::set_text;
        use crate::wire_builder::{Commands, HoleSpec, HoleValue, TemplateNode, TemplateSpec};

        let (gate_tx, gate_rx) = channel::<()>();
        let (mut app, send) = async_app(move |event| {
            let _ = gate_rx.recv();
            let mut cmds = Commands::new();
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                match handler {
                    // Turn 1 (stale relative to user's in-flight edit & focus change):
                    // tries to write stale date "2026-01-01" to date picker 440 AND move focus to 441.
                    1 => {
                        cmds.attr(440, "value", Some("2026-01-01"));
                        // Opcode 18: focus reference id=99 (bound to date picker 441).
                        let mut out = vec![0];
                        out.extend_from_slice(cmds.bytes());
                        out.push(18);
                        out.push(1);
                        out.extend(99u32.to_le_bytes());
                        return Ok(out);
                    }
                    // Turn 2 (reporting the user's edit): advances to the confirmed date.
                    20 => {
                        assert_eq!(std::str::from_utf8(&payload).unwrap(), "2026-05-10");
                        cmds.attr(440, "value", Some("2026-07-04"));
                    }
                    _ => {}
                }
            }
            let mut out = vec![0];
            out.extend_from_slice(cmds.bytes());
            Ok(out)
        });

        let other_template = TemplateSpec {
            root: TemplateNode::Element {
                tag: "ui-date-picker".into(),
                attrs: vec![("value".into(), "2026-06-01".into())],
                children: Vec::new(),
            },
            holes: vec![(HoleSpec::Ref, Vec::new())],
        }
        .encode();

        let mut mount = Commands::new();
        mount
            .element(440, 3, 0, "ui-date-picker")
            .attr(440, "value", Some("2026-04-05"))
            .listen_with(440, 20, "change", 1, 0)
            .template(1, &other_template)
            .instantiate(441, 3, 0, 1, &[HoleValue::Ref(99)]);
        let mut batch = vec![0];
        batch.extend_from_slice(mount.bytes());
        app.apply(&batch).unwrap();

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let edit_key = app.tree.key(440).unwrap();
        let other_key = app.tree.key(441).unwrap();
        let edit_hwnd = app.surface.at(root).unwrap().spec_handle(edit_key).unwrap();
        let other_hwnd = app
            .surface
            .at(root)
            .unwrap()
            .spec_handle(other_key)
            .unwrap();
        let pump = app.pump.0;

        // Show & focus edit_hwnd so programmatic focus move would be active if unguarded.
        // SAFETY: Test window and child HWNDs live on this thread.
        unsafe {
            ShowWindow(root_hwnd, SW_SHOW);
            SetFocus(edit_hwnd);
        }

        let _guard = AppGuard::install(app);
        let gate_tx = gate_tx;

        // Kick off Turn 1 (blocks on gate_rx).
        send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: 1,
            payload: Vec::new(),
        })
        .unwrap();
        APP.with(|state| state.borrow_mut().as_mut().unwrap().poll().unwrap());

        // While Turn 1 is InFlight:
        // 1) User commits a typed date on date picker 440, which marks it native-dirty
        //    and queues its reporting event without starting a second turn.
        // 2) Sent focus notification bumps focus_counter.
        set_text(edit_hwnd, "2026-05-10");
        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            assert!(app.commit_civil(edit_hwnd).unwrap());
            assert!(app.dirty.is_dirty(edit_key));
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert_eq!(app.pending_events.len(), 1);
            app.command(edit_hwnd, EN_SETFOCUS as u16).unwrap();
        });

        // Release Turn 1 and apply it via TURN_COMPLETE.
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        // Turn 1's stale write "2026-01-01" MUST be skipped (edit still holds "2026-05-10"),
        // programmatic focus move to other_hwnd MUST be skipped, and Turn 2 is now InFlight!
        assert_ne!(unsafe { GetFocus() }, other_hwnd);
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(
                app.surface
                    .at(root)
                    .unwrap()
                    .spec_text(&app.tree, edit_key)
                    .unwrap(),
                "2026-05-10"
            );
            assert!(app.dirty.is_dirty(edit_key));
            assert_eq!(app.pump_state, PumpState::InFlight);
        });

        // Release Turn 2 (which saw "2026-05-10" and returns "2026-07-04").
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        // Dirty mark is cleared after the reporting turn applies, and "2026-07-04" lands!
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            assert!(!app.dirty.is_dirty(edit_key));
            let actual = app
                .surface
                .at(root)
                .unwrap()
                .spec_text(&app.tree, edit_key)
                .unwrap();
            assert_ne!(actual, "2026-05-10");
            assert!(
                actual.contains("2026") && actual.contains('7') && actual.contains('4'),
                "expected formatted 2026-07-04, got {actual:?}"
            );
        });
    }

    #[test]
    fn automation_actions_are_deferred_while_inflight_and_drained_at_idle() {
        use crate::accessibility::grid::{Action, Operation};
        use crate::wire_builder::Commands;
        use std::sync::{Arc, Mutex};

        crate::controls::grid::enable_for_tests();
        let (gate_tx, gate_rx) = channel::<()>();
        let received: Arc<Mutex<Vec<(u32, String)>>> = Arc::new(Mutex::new(Vec::new()));
        let rec = Arc::clone(&received);
        let (mut app, send) = async_app(move |event| {
            let _ = gate_rx.recv();
            if let Event::Turn {
                handler, payload, ..
            } = event
            {
                rec.lock()
                    .unwrap()
                    .push((handler, String::from_utf8_lossy(&payload).into_owned()));
            }
            Ok(vec![0])
        });

        let mut mount = Commands::new();
        mount
            .element(450, 3, 0, "ui-data-grid")
            .attr(450, "label", Some("Sheet"))
            .element(451, 450, 0, "ui-list-column")
            .attr(451, "list-key", Some("name"))
            .text(454, 451, 0, "Name")
            .element(452, 450, 0, "ui-grid-row")
            .attr(452, "list-key", Some("r1"))
            .element(453, 452, 0, "ui-grid-cell")
            .attr(453, "list-key", Some("name"))
            .text(455, 453, 0, "old")
            .listen_with(453, 55, "grid-commit", 1, 0);
        let mut batch = vec![0];
        batch.extend_from_slice(mount.bytes());
        app.apply(&batch).unwrap();

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        // SAFETY: Show test window without activating so grid automation interaction is enabled.
        unsafe { ShowWindow(root_hwnd, SW_SHOWNOACTIVATE) };
        let grid_key = app.tree.key(450).unwrap();
        let cell_key = app.tree.key(453).unwrap();
        let pump = app.pump.0;
        let _guard = AppGuard::install(app);
        // Bind `gate_tx` after `_guard` so unwinding on panic closes the gate
        // before `AppGuard::drop` joins the engine thread.
        let gate_tx = gate_tx;

        // Start Turn 1 (blocked on gate_rx).
        send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: 1,
            payload: Vec::new(),
        })
        .unwrap();
        APP.with(|state| state.borrow_mut().as_mut().unwrap().poll().unwrap());

        // Queue a UI Automation SetValue action while Turn 1 is InFlight.
        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            let (_, grid) = app.surface.at(root).unwrap().grid(grid_key).unwrap();
            grid.queue_automation_for_test(Action {
                cell: cell_key,
                operation: Operation::SetValue("from-uia".into()),
            });
            // Polling while InFlight MUST NOT drain automation actions!
            app.poll().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
            assert!(app.pending_events.is_empty());
        });

        // Finish Turn 1 -> pump returns to Idle.
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        // Now at Idle, poll() drains the queued UIA action and starts its turn!
        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            assert_eq!(app.pump_state, PumpState::Idle);
            app.poll().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
        });

        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        assert_eq!(
            *received.lock().unwrap(),
            vec![(1, String::new()), (55, "from-uia".into())]
        );
    }

    #[test]
    fn reentrant_turn_complete_reposts_when_borrowed_or_applying() {
        let (app, _send) = async_app(|_| Ok(vec![0]));
        let pump = app.pump.0;
        while take_turn_complete(pump) {}
        let _guard = AppGuard::install(app);

        // 1. Re-entrant TURN_COMPLETE while APP is mutably borrowed must re-post itself.
        APP.with(|state| {
            let _borrowed = state.borrow_mut();
            // SAFETY: Calling `window_proc` directly on this UI thread with `TURN_COMPLETE`.
            let res = unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
            assert_eq!(res, 0);
        });
        assert!(
            take_turn_complete(pump),
            "TURN_COMPLETE must re-post when APP is borrowed"
        );

        // 2. Re-entrant TURN_COMPLETE while pump_state == Applying must re-post itself.
        APP.with(|state| {
            state.borrow_mut().as_mut().unwrap().pump_state = PumpState::Applying;
        });
        // SAFETY: Calling `window_proc` directly on this UI thread with `TURN_COMPLETE`.
        let res = unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };
        assert_eq!(res, 0);
        assert!(
            take_turn_complete(pump),
            "TURN_COMPLETE must re-post when pump_state is Applying"
        );
        APP.with(|state| {
            state.borrow_mut().as_mut().unwrap().pump_state = PumpState::Idle;
        });
    }

    #[test]
    fn wave2b_scene_controls_default_button_host_copy_text_area_height_and_apply_value() {
        use crate::spec::plan::Step;
        use crate::wire_builder::{Commands, HoleSpec, HoleValue, TemplateNode, TemplateSpec};

        crate::effects::register_clipboard_for_tests();
        let (mut app, _send) = scripted_app();
        let spec_dir = std::env::temp_dir().join("roc-wave2b-spec-test");
        app.effects
            .configure_spec(SpecOptions {
                storage: spec_dir.join("storage"),
                output: spec_dir.join("output"),
                local: Vec::new(),
                session: Vec::new(),
                initial_time: 0,
                live_time: false,
                live_http: false,
                live_entropy: false,
                regional: crate::spec::regional::Regional::default(),
                machine_id: None,
                worker_limit: 4,
            })
            .unwrap();
        let received = std::rc::Rc::new(std::cell::RefCell::new(Vec::<(u32, String)>::new()));
        app.script = Some(Box::new({
            let received = received.clone();
            move |event| {
                let mut cmds = Commands::new();
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    let text = String::from_utf8_lossy(payload).into_owned();
                    received.borrow_mut().push((*handler, text.clone()));
                    if *handler == 102 {
                        cmds.attr(711, "edit-value", Some(&text));
                    } else if *handler == 104 {
                        cmds.attr(741, "edit-value", Some(&text));
                    }
                }
                let mut out = vec![0];
                out.extend_from_slice(cmds.bytes());
                out
            }
        }));

        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch)
        };
        let step = |command: &'static str, args: Vec<&'static str>| Step {
            line: 1,
            column: 1,
            command,
            args,
        };

        // Template for a Ref-bound editable text-area (Ref 77) so we can test ApplyValue (op 4).
        let ref_area_template = TemplateSpec {
            root: TemplateNode::Element {
                tag: "prim-box".into(),
                attrs: vec![
                    ("spec-kind".into(), "text-area".into()),
                    ("a11y-role".into(), "multiline-text-input".into()),
                    ("a11y-name".into(), "Ref Notes".into()),
                    ("editable".into(), "true".into()),
                ],
                children: vec![TemplateNode::Element {
                    tag: "prim-text-edit".into(),
                    attrs: vec![
                        ("edit-multiline".into(), "true".into()),
                        ("edit-value".into(), "controlled\nvalue".into()),
                    ],
                    children: Vec::new(),
                }],
            },
            holes: vec![(HoleSpec::Ref, Vec::new())],
        }
        .encode();

        let mut mount = Commands::new();
        mount
            // 1. Default button (Control::Scene)
            .element(700, 3, 0, "prim-box")
            .attr(700, "spec-kind", Some("button"))
            .attr(700, "a11y-role", Some("button"))
            .attr(700, "a11y-name", Some("Submit"))
            .attr(700, "window-default", Some("true"))
            .listen(700, 101, "click")
            .element(701, 700, 0, "prim-text")
            .attr(701, "text", Some("Submit"))
            // 2. Text field (Control::Scene)
            .element(710, 3, 0, "prim-box")
            .attr(710, "spec-kind", Some("text-field"))
            .attr(710, "a11y-role", Some("text-input"))
            .attr(710, "a11y-name", Some("Email"))
            .element(711, 710, 0, "prim-text-edit")
            .attr(711, "edit-value", Some("alice@example.com"))
            .listen(711, 102, "input")
            // 3. Copy button (Control::Scene with host-copy)
            .element(720, 3, 0, "prim-box")
            .attr(720, "spec-kind", Some("button"))
            .attr(720, "a11y-role", Some("button"))
            .attr(720, "a11y-name", Some("Copy Token"))
            .attr(720, "host-copy", Some("tok_12345"))
            .listen(720, 103, "host-copy-result")
            .element(721, 720, 0, "prim-text")
            .attr(721, "text", Some("Copy Token"))
            // 4. Read-only text area (Control::Scene with height="fill")
            .element(730, 3, 0, "prim-box")
            .attr(730, "spec-kind", Some("text-area"))
            .attr(730, "a11y-role", Some("multiline-text-input"))
            .attr(730, "a11y-name", Some("Log"))
            .attr(730, "editable", Some("false"))
            .attr(730, "height", Some("fill"))
            .element(731, 730, 0, "prim-text-edit")
            .attr(731, "edit-multiline", Some("true"))
            .attr(731, "edit-read-only", Some("true"))
            .attr(731, "edit-value", Some("line 1\nline 2"))
            // 5. Editable text area with height="fixed:180"
            .element(740, 3, 0, "prim-box")
            .attr(740, "spec-kind", Some("text-area"))
            .attr(740, "a11y-role", Some("multiline-text-input"))
            .attr(740, "a11y-name", Some("Notes"))
            .attr(740, "editable", Some("true"))
            .attr(740, "height", Some("fixed:180"))
            .element(741, 740, 0, "prim-text-edit")
            .attr(741, "edit-multiline", Some("true"))
            .attr(741, "edit-value", Some("initial\nnotes"))
            .listen(741, 104, "input")
            // 6. Ref-bound text area for ApplyValue (op 4)
            .template(7, &ref_area_template)
            .instantiate(745, 3, 0, 7, &[HoleValue::Ref(77)])
            // 7. Icon (Control::Scene)
            .element(750, 3, 0, "prim-box")
            .attr(750, "spec-kind", Some("icon"))
            .attr(750, "a11y-role", Some("image"))
            .attr(750, "a11y-name", Some("Warning"));
        apply_cmds(&mut app, mount).unwrap();

        // A. Text-field expect-text, fill, and press-enter -> invokes unique window-default button.
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-field", "Email", "alice@example.com"],
        ))
        .unwrap();
        app.spec_step(&step(
            "fill",
            vec!["1", "text-field", "Email", "bob@example.com"],
        ))
        .unwrap();
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-field", "Email", "bob@example.com"],
        ))
        .unwrap();
        app.spec_step(&step("press-enter", vec!["1", "text-field", "Email"]))
            .unwrap();
        assert_eq!(
            *received.borrow(),
            vec![(102, "bob@example.com".to_owned()), (101, String::new()),]
        );
        received.borrow_mut().clear();

        // Disabled window-default button is not invoked by press-enter on text-field.
        let mut disable_default = Commands::new();
        disable_default.attr(700, "a11y-disabled", Some("true"));
        apply_cmds(&mut app, disable_default).unwrap();
        app.spec_step(&step(
            "expect-disabled",
            vec!["1", "button", "Submit", "true"],
        ))
        .unwrap();
        app.spec_step(&step("press-enter", vec!["1", "text-field", "Email"]))
            .unwrap();
        assert!(received.borrow().is_empty());

        // Re-enable default button, then verify a second window-default fails uniqueness check.
        let mut two_defaults = Commands::new();
        two_defaults
            .attr(700, "a11y-disabled", None)
            .attr(720, "window-default", Some("true"));
        let err = apply_cmds(&mut app, two_defaults)
            .expect_err("mounting two window-default Control::Scene buttons must fail");
        assert!(err.contains("default"), "{err}");

        // Restore unique default button.
        let mut one_default = Commands::new();
        one_default.attr(720, "window-default", None);
        apply_cmds(&mut app, one_default).unwrap();

        // B. Copy button (host-copy + host-copy-result): copied, unavailable, invalid, too-large.
        app.spec_step(&step("click", vec!["1", "button", "Copy Token"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(103, "copied".to_owned())]);
        app.spec_step(&step("expect-clipboard", vec!["1", "tok_12345"]))
            .unwrap();
        received.borrow_mut().clear();

        app.spec_step(&step("clipboard-busy", vec![])).unwrap();
        app.spec_step(&step("click", vec!["1", "button", "Copy Token"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(103, "unavailable".to_owned())]);
        received.borrow_mut().clear();

        let mut bad_nul = Commands::new();
        bad_nul.attr(720, "host-copy", Some("bad\0nul"));
        apply_cmds(&mut app, bad_nul).unwrap();
        app.spec_step(&step("click", vec!["1", "button", "Copy Token"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(103, "invalid".to_owned())]);
        received.borrow_mut().clear();

        let huge = "a".repeat(32 * 1024 + 1);
        let mut too_big = Commands::new();
        too_big.attr(720, "host-copy", Some(&huge));
        apply_cmds(&mut app, too_big).unwrap();
        app.spec_step(&step("click", vec!["1", "button", "Copy Token"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(103, "too-large".to_owned())]);
        received.borrow_mut().clear();

        // C. Read-only text area refuses fill and preserves LF newlines in expect-text.
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-area", "Log", "line 1\nline 2"],
        ))
        .unwrap();
        let ro_err = app
            .spec_step(&step("fill", vec!["1", "text-area", "Log", "nope"]))
            .expect_err("fill on read-only text-area must fail");
        assert!(
            ro_err.contains("cannot fill a read-only text area"),
            "{ro_err}"
        );

        // D. Editable text area canonicalizes CRLF -> LF, dispatches input, and supports ApplyValue (op 4).
        app.spec_step(&step(
            "fill",
            vec!["1", "text-area", "Notes", "alpha\r\nbeta"],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(104, "alpha\nbeta".to_owned())]);
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-area", "Notes", "alpha\nbeta"],
        ))
        .unwrap();

        // ApplyValue (opcode 18, op=4, ref=77) restores controlled edit-value ("controlled\nvalue").
        app.spec_step(&step(
            "fill",
            vec!["1", "text-area", "Ref Notes", "draft\ntext"],
        ))
        .unwrap();
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-area", "Ref Notes", "draft\ntext"],
        ))
        .unwrap();
        let mut apply_val_batch = vec![0, 18, 4];
        apply_val_batch.extend_from_slice(&77u32.to_le_bytes());
        app.apply(&apply_val_batch).unwrap();
        app.spec_step(&step(
            "expect-text",
            vec!["1", "text-area", "Ref Notes", "controlled\nvalue"],
        ))
        .unwrap();

        // E. Layout sizing: height="fixed:180" and height="fill" both lay out with positive heights,
        //    and height="fixed:180" matches 180 DIP (scaled by DPI).
        let root = crate::wire::ROOT;
        let fixed_key = app.tree.key(740).unwrap();
        let fill_key = app.tree.key(730).unwrap();
        let fixed_hwnd = app
            .surface
            .at(root)
            .unwrap()
            .spec_handle(fixed_key)
            .unwrap();
        let fill_hwnd = app.surface.at(root).unwrap().spec_handle(fill_key).unwrap();
        let mut fixed_rect = RECT::default();
        let mut fill_rect = RECT::default();
        // SAFETY: Both HWNDs are live child windows on this thread.
        unsafe {
            GetWindowRect(fixed_hwnd, &mut fixed_rect);
            GetWindowRect(fill_hwnd, &mut fill_rect);
        }
        assert!(
            fixed_rect.bottom - fixed_rect.top >= 170,
            "expected fixed:180 height >= 170px, got {}",
            fixed_rect.bottom - fixed_rect.top
        );
        assert!(
            fill_rect.bottom - fill_rect.top > 0,
            "expected fill text-area to have positive height, got {}",
            fill_rect.bottom - fill_rect.top
        );

        // F. Icon is discoverable via spec controls_in / expect-text.
        app.spec_step(&step(
            "expect-text",
            vec!["1", "icon", "Warning", "Warning"],
        ))
        .unwrap();
    }

    /// A service kind 121 command putting `bytes` inline on `slot` of
    /// `binding`.
    fn bind_buffer(out: &mut Vec<u8>, binding: u64, slot: u16, bytes: &[u8]) {
        let mut body = Vec::new();
        body.extend(binding.to_le_bytes());
        body.extend(slot.to_le_bytes());
        body.extend(0u32.to_le_bytes());
        body.push(1);
        body.extend((bytes.len() as u32).to_le_bytes());
        body.extend_from_slice(bytes);
        out.push(33);
        out.extend(121u16.to_le_bytes());
        out.extend(0u32.to_le_bytes());
        out.extend((body.len() as u32).to_le_bytes());
        out.extend(body);
    }

    // Service kind 121 end to end: a `prim-layer` in an embedded scene
    // binds, Roc answers with its geometry and a bad column, the worker
    // prepares both, the scene host's layer takes the geometry and Roc
    // hears `buffer-error` for the column. A later bad geometry is
    // refused and the layer keeps the one it has.
    #[test]
    fn a_buffer_command_attaches_to_the_scene_layer_and_reports_refusals() {
        use crate::buffer_bridge::empty_geometry;
        use crate::wire_builder::Commands;
        use std::cell::RefCell;
        use std::rc::Rc;

        let (mut app, _send) = scripted_app();
        let errors = Rc::new(RefCell::new(Vec::<String>::new()));
        app.script = Some(Box::new({
            let errors = Rc::clone(&errors);
            move |event| {
                let mut out = vec![0];
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    let text = String::from_utf8(payload.clone()).unwrap();
                    if *handler == 950 {
                        let binding = text.parse::<u64>().unwrap();
                        bind_buffer(&mut out, binding, 0, &empty_geometry());
                        bind_buffer(&mut out, binding, 3, &f32::NAN.to_le_bytes());
                    } else if *handler == 951 {
                        errors.borrow_mut().push(text);
                    }
                }
                out
            }
        }));
        let mut mount = Commands::new();
        mount
            .element(600, 3, 0, "prim-canvas")
            .element(601, 600, 0, "prim-layer")
            .listen(601, 950, crate::wire::BUFFER_BIND_EVENT)
            .listen(601, 951, "buffer-error");
        let mut batch = vec![0];
        batch.extend_from_slice(mount.bytes());
        app.apply(&batch).unwrap();
        app.drain_private().unwrap();
        let layer = app.tree.key(601).unwrap();

        let start = crate::work::Work::now();
        poll_until(&mut app, |app| {
            app.buffers.ready() && crate::scene::buffers::layer_geometry(layer).is_some()
        });
        let work = crate::work::Work::since(start);
        assert_eq!(work.get(Op::BufferPrepare), 2);
        assert_eq!(work.get(Op::GeometryPrepare), 1);
        assert!(app.work_done());
        app.drain_private().unwrap();
        assert_eq!(*errors.borrow(), ["3:non-finite"]);
        let geometry = crate::scene::buffers::layer_geometry(layer).unwrap();
        assert_eq!(geometry.feature_count(), 0);

        // Bad geometry is refused, and the layer keeps its geometry.
        let mut update = vec![0];
        bind_buffer(&mut update, layer as u64, 0, b"RGEO");
        bind_buffer(&mut update, layer as u64, 15, &[]);
        app.apply(&update).unwrap();
        app.drain_private().unwrap();
        poll_until(&mut app, |app| app.buffers.ready());
        app.drain_private().unwrap();
        assert_eq!(
            *errors.borrow(),
            ["3:non-finite", "15:unknown-slot", "0:invalid-bytes"]
        );
        let kept = crate::scene::buffers::layer_geometry(layer).unwrap();
        assert!(std::sync::Arc::ptr_eq(&geometry, &kept));
    }
}
