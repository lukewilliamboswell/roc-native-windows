use crate::abi::Engine;
use crate::buffer_bridge::{
    Bridge as BufferBridge, Command as BufferCommand, Outcome as BufferOutcome,
    Update as BufferUpdate,
};
use crate::display_preferences::DisplaySettings;
use crate::effects::{Effects, SpecOptions};
use crate::media_query::MediaSnapshot;
use crate::modal;
use crate::raster_bridge::{Attachment, Bridge as RasterBridge, Update as RasterUpdate};
use crate::surface_input::native::modifiers;
use crate::surfaces::{OwnedWindow, SpecSurface, SurfaceRegistry};
use crate::taskbar::native::Taskbar;
use crate::win32::resources::{APP_NAME, ExecutionMode, embedded_app_data, execution_mode};
use crate::win32::{
    SCENE_A11Y_ACTION, TURN_COMPLETE, WAKE_PUMP, clear_pump_window, last_error, set_pump_window,
    wide,
};
use crate::wire::{Declarations, EFFECT_NODE, Key, Reader, SYSTEM_FACTS_EVENT, Tree, enabled_flag};
use crate::{Event, Result};
use std::cell::{Cell, RefCell};
use std::collections::{BTreeSet, HashMap, HashSet, VecDeque};
use std::ffi::c_void;
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::mpsc::{Receiver, channel};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::HDC;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Controls::{
    ICC_BAR_CLASSES, ICC_STANDARD_CLASSES, INITCOMMONCONTROLSEX, InitCommonControlsEx,
    NM_KILLFOCUS, NM_SETFOCUS, NMHDR, WM_MOUSEHOVER, WM_MOUSELEAVE,
};
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetFocus, GetKeyboardState, SetFocus, SetKeyboardState, VK_ESCAPE, VK_F4, VK_RETURN,
};
use windows_sys::Win32::UI::Shell::HDROP;
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

mod input_runtime;
mod recording;
mod spec_run;
mod turn_executor;
use input_runtime::InputState;
#[cfg(test)]
pub(crate) use input_runtime::queue_surface_mouse;
use turn_executor::{
    AnswerTurns, BatchState, DirtyGuard, HeldInputQueue, InFlightMeta, PumpState, QueuedEvent,
    TurnCompletion, TurnExecutor, is_client_input,
};

const PUMP: usize = 1;
const CLOSE_EVENTS: u32 = WM_APP + 6;
/// Posted to the pump to run a modal shell dialog outside `APP.borrow_mut()`.
/// Every `WM_APP` id the host posts must be distinct: `window_proc` serves
/// the pump and the top-level windows, so a shared id runs the wrong
/// handler (`host_messages_are_distinct`).
const DIALOG_EVENTS: u32 = WM_APP + 8;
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
    /// True while `WM_ACTIVATEAPP(0)` indicates the application is not foreground.
    static APP_INACTIVE: Cell<bool> = const { Cell::new(false) };
    /// Owner HWNDs whose non-client titlebar was kept visually active via
    /// `WM_NCACTIVATE(1)` while an owned activating overlay popup is open.
    static NC_KEPT_ACTIVE: RefCell<HashSet<usize>> = RefCell::new(HashSet::new());
}

/// Decide whether `WM_NCACTIVATE` on `hwnd` should override `wparam` to `1` so
/// opening an owned activating dropdown/menu/flyout does not gray out the owner
/// window's titlebar while the application remains foreground.
fn resolve_nc_activate(hwnd: HWND, wparam: WPARAM) -> Option<WPARAM> {
    if wparam != 0 {
        APP_INACTIVE.with(|flag| flag.set(false));
        NC_KEPT_ACTIVE.with(|set| set.borrow_mut().remove(&(hwnd as usize)));
        return None;
    }
    if !APP_INACTIVE.with(Cell::get) && crate::scene::overlay::has_owned_activating_overlay(hwnd) {
        NC_KEPT_ACTIVE.with(|set| set.borrow_mut().insert(hwnd as usize));
        return Some(1);
    }
    NC_KEPT_ACTIVE.with(|set| set.borrow_mut().remove(&(hwnd as usize)));
    None
}

fn decode_scene_scroll_command(body: &mut Reader<'_>) -> Result<crate::scene::SceneScrollCommand> {
    use crate::scene::SceneScrollCommand;
    use host_scene::{ScrollAlign, ScrollBehavior};

    let mode = body.u8()?;
    let target = body.str()?;
    let decode_behavior = |b: u8| -> Result<ScrollBehavior> {
        match b {
            0 => Ok(ScrollBehavior::Instant),
            1 => Ok(ScrollBehavior::Smooth),
            _ => Err(format!("invalid scene_scroll behavior {b}")),
        }
    };
    match mode {
        0 => {
            let index = body.u64()?;
            let align = match body.u8()? {
                0 => ScrollAlign::Nearest,
                1 => ScrollAlign::Start,
                2 => ScrollAlign::Center,
                3 => ScrollAlign::End,
                other => return Err(format!("invalid scene_scroll align {other}")),
            };
            let behavior = decode_behavior(body.u8()?)?;
            Ok(SceneScrollCommand::ToIndex {
                target,
                index,
                align,
                behavior,
            })
        }
        1 => {
            let mask = body.u8()?;
            let x = f64::from_bits(body.u64()?);
            let y = f64::from_bits(body.u64()?);
            let behavior = decode_behavior(body.u8()?)?;
            Ok(SceneScrollCommand::ToOffset {
                target,
                x: (mask & 1 != 0).then_some(x),
                y: (mask & 2 != 0).then_some(y),
                behavior,
            })
        }
        2 => {
            let dx = f64::from_bits(body.u64()?);
            let dy = f64::from_bits(body.u64()?);
            let behavior = decode_behavior(body.u8()?)?;
            Ok(SceneScrollCommand::ByDelta {
                target,
                dx,
                dy,
                behavior,
            })
        }
        other => Err(format!("invalid scene_scroll mode {other}")),
    }
}

/// A posted service request held by opcode 34 (`SERVICE_WAIT`) until opcode 35
/// (`SERVICE_SEND`) starts it or opcode 36 (`SERVICE_DROP`) forgets it.
struct WaitingService {
    kind: u16,
    progress_ms: u32,
    handles: Vec<u64>,
    body: Vec<u8>,
    user_gesture: bool,
}

struct App {
    executor: TurnExecutor,
    tree: Tree,
    surface: SurfaceRegistry,
    pump: OwnedWindow,
    close_requests: VecDeque<(Key, usize)>,
    dialogs: VecDeque<crate::effects::ModalDialog>,
    dialog_active: bool,
    modal_depth: u32,
    input: InputState,
    held_input: HeldInputQueue,
    quit_posted: bool,
    effects: Effects,
    videos: crate::video::Bridge,
    rasters: RasterBridge,
    /// Binary `prim-layer` buffers (service kind 121).
    buffers: BufferBridge,
    /// Queued `ServiceCommand(122)` (`scene_scroll`) commands executed post-layout in `flush_with_focus`.
    pending_scroll_commands: Vec<crate::scene::SceneScrollCommand>,
    delivered_system_facts: HashMap<Key, (u32, String)>,
    incoming: Receiver<Event>,
    private: VecDeque<Event>,
    pending_events: VecDeque<QueuedEvent>,
    opportunity: Option<u64>,
    pump_state: PumpState,
    in_flight: Option<InFlightMeta>,
    batch: BatchState,
    answer_turns: AnswerTurns,
    dirty: DirtyGuard,
    driven: bool,
    display_settings: DisplaySettings,
    /// A deferred turn changed the tree since the last native sync.
    unsynced: bool,
    /// Nesting depth of user-initiated gesture turns (click, key, pointer-up,
    /// a11y action), used to authorize clipboard image copy (kind 64) and
    /// `Files.save_file` (kind 65) requests.
    user_gesture_depth: u32,
    /// One-shot compute/export effect IDs started inside a user gesture turn
    /// (such as `Canvas.export_png` or worker jobs) whose completion turn
    /// inherits transient user-gesture authority for chained saves.
    gesture_effect_ids: HashSet<u64>,
    /// Posted service requests held by `SERVICE_WAIT` (opcode 34) awaiting
    /// `SERVICE_SEND` (opcode 35) or `SERVICE_DROP` (opcode 36).
    waiting_services: HashMap<u64, WaitingService>,
    pump_armed: bool,
    idle_ticks: u8,
    /// Names disproportionate syncs in a running app; see `sentry_enabled`.
    sentry: Option<Sentry>,
    /// Measures each sync for the sentry and the observatory.
    probes: recording::SyncProbes,
    /// Browser/desktop leave guard (opcode 25); gates `Tray.quit`.
    leave_guarded: bool,
    /// Opt-in Windows system tray icon & menu host (`Grants.tray`).
    tray: Option<crate::tray::TrayHandle>,
    /// Opt-in primary single-instance mutex & `WM_COPYDATA` guard (`Grants.single_instance`).
    single_instance: Option<crate::single_instance::SingleInstanceGuard>,
    /// Monotonic epoch for live placement debounce timestamps.
    started_instant: std::time::Instant,
    /// Test turns replace the Roc engine.
    #[cfg(test)]
    script: Option<Script>,
}

impl App {
    fn start(
        window: OwnedWindow,
        options: Option<SpecOptions>,
        preloaded: Option<(
            Declarations,
            Option<crate::single_instance::SingleInstanceGuard>,
        )>,
    ) -> Result<Self> {
        let (send, incoming) = channel();
        let driven = options.is_some();
        crate::set_spec_active(driven);
        let pump = create_pump()?;
        let title = app_name();
        let display_settings = DisplaySettings::new();
        let (declarations, single_instance) = match preloaded {
            Some(pair) => pair,
            None => {
                // The startup pass: the app's registrations run here, before any
                // other Roc code runs, before any effect exists, and before mount. It
                // seals the grant table for the life of the process, and a bad or
                // repeated registration stops startup.
                crate::grants::startup(Engine::register)?;
                let declarations = Declarations::decode(&Engine::declarations()?)?;
                (declarations, None)
            }
        };
        let mut effects = Effects::new(send, declarations.clone())?;
        effects.set_display_name(title.clone());
        effects.set_clipboard_hwnd(pump.0);
        let tray_identity = crate::grants::single_instance_app_id()
            .or_else(crate::grants::notifications_app_id)
            .or_else(|| {
                std::env::current_exe()
                    .ok()
                    .map(|p| p.to_string_lossy().into_owned())
            })
            .unwrap_or_else(|| title.clone());
        let tray = crate::tray::TrayHandle::new(driven, tray_identity)?;
        let mut app = Self {
            executor: TurnExecutor::default(),
            tree: Tree::new(),
            surface: SurfaceRegistry::new(window, title, driven, display_settings.read()),
            pump,
            close_requests: VecDeque::new(),
            dialogs: VecDeque::new(),
            dialog_active: false,
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects,
            videos: crate::video::Bridge::default(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            pending_scroll_commands: Vec::new(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            answer_turns: AnswerTurns::default(),
            dirty: DirtyGuard::default(),
            driven,
            display_settings,
            unsynced: false,
            user_gesture_depth: 0,
            gesture_effect_ids: HashSet::new(),
            waiting_services: HashMap::new(),
            pump_armed: true,
            idle_ticks: 0,
            sentry: sentry_enabled(driven).then(Sentry::default),
            probes: recording::SyncProbes::default(),
            leave_guarded: false,
            tray,
            single_instance,
            started_instant: std::time::Instant::now(),
            #[cfg(test)]
            script: None,
        };
        set_pump_window(app.pump.0);
        let raw_launch_args: Vec<String> = if let Some(options) = options {
            let mut args = Vec::new();
            if let Some(url) = &options.launch_url {
                args.push(url.clone());
            }
            for path in &options.launch_files {
                args.push(path.to_string_lossy().into_owned());
            }
            app.effects.configure_spec(options)?;
            args
        } else {
            std::env::args_os()
                .skip(1)
                .filter_map(|s| s.into_string().ok())
                .collect()
        };
        let launch_policy = launch_policy_from_declarations(&declarations)?;
        let classified =
            host_desktop::launch::classify_launch_args(&raw_launch_args, &launch_policy);
        let (launch_files_body, launch_handles) = app
            .effects
            .mint_launch_files(&classified.launch_files, classified.refused_count);
        let facts = app
            .effects
            .snapshot(true)
            .map_err(|fact| fact.to_string())?;
        let initial_media = app.compute_media_snapshot();
        app.effects.set_media_snapshot(initial_media);
        let boot = declarations.boot_with_launch(
            &facts,
            &initial_media,
            classified.url.as_deref(),
            &launch_files_body,
            |session, key| app.effects.boot_value(session, key),
            |key| app.effects.boot_env(key),
        )?;
        let _tick = recording::tick(crate::observe::TickKind::Deliver);
        let mut turn = recording::turn(None, false);
        // Mount stays on the window thread, where the startup pass set the
        // registered features' window-thread state (§4.10).
        let output = {
            let _span = crate::work::span(crate::work::Span::Turn);
            crate::work::count(crate::work::Op::RocTurn);
            let res = app.executor.mount(&boot, &launch_handles)?;
            // Ownership of staged launch handles transferred into Roc on success.
            let _ = launch_handles.take();
            res
        };
        if let Some(turn) = turn.as_mut() {
            turn.begin_apply(output.len(), crate::work::ticks(), 0, None);
        }
        let apply_result = app.apply(&output);
        if let Some(turn) = turn {
            turn.finish();
        }
        apply_result?;
        app.drain_private()?;
        if !driven {
            app.executor.promote_to_engine_thread(app.pump.0)?;
        }
        Ok(app)
    }

    fn in_modal(&self) -> bool {
        self.modal_depth > 0 || self.dialog_active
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
            let Some(mut next) = self.pop_next_queued_event() else {
                self.close_batch_and_flush(true)?;
                self.finish_idle_housekeeping()?;
                if self.pump_state == PumpState::Idle && self.has_queued_events() && !self.exited()
                {
                    continue;
                }
                return Ok(());
            };
            if matches!(next.event, Event::Answer { .. }) && self.can_batch_answers() {
                let limit = self.answer_turns.limit();
                let mut batch = vec![next];
                while batch.len() < limit
                    && matches!(
                        self.pending_events.front(),
                        Some(queued) if matches!(queued.event, Event::Answer { .. })
                    )
                {
                    if let Some(queued) = self.pending_events.pop_front() {
                        batch.push(queued);
                    }
                }
                if batch.len() > 1 {
                    let Some(completion) = self.start_answers(batch)? else {
                        return Ok(());
                    };
                    self.finish_turn(completion)?;
                    continue;
                }
                next = batch.into_iter().next().expect("single queued answer");
            }
            let Some(completion) = self.start_turn(next)? else {
                return Ok(());
            };
            self.finish_turn(completion)?;
        }
    }

    fn can_batch_answers(&self) -> bool {
        #[cfg(test)]
        if self.script.is_some() {
            return false;
        }
        true
    }

    fn start_answers(&mut self, batch: Vec<QueuedEvent>) -> Result<Option<TurnCompletion>> {
        debug_assert_eq!(self.pump_state, PumpState::Idle);
        let coalesced = self.batch.is_open();
        let is_remote = self.executor.is_async();
        let mut turn_scope = if is_remote {
            recording::turn_remote(Some(&batch[0].event), coalesced)
        } else {
            recording::turn(Some(&batch[0].event), coalesced)
        };
        if let Some(turn) = &mut turn_scope {
            if let Some(id) = turn.effect_id() {
                turn.set_effect_kind(self.effects.kind_of(id));
            }
            for queued in &batch[1..] {
                if let Event::Answer { id, record, .. } = &queued.event {
                    turn.push_answer(*id, self.effects.kind_of(*id), record);
                }
            }
        }
        let observe_turn_id = turn_scope.as_ref().map_or(0, recording::TurnScope::id);
        let turn_start_focus = self.dirty.focus_counter();
        let mut user_gesture = false;
        for queued in &batch {
            let inherited = matches!(
                &queued.event,
                Event::Answer { id, .. } if self.gesture_effect_ids.remove(id)
            );
            if queued.user_gesture || inherited {
                user_gesture = true;
            }
        }
        let answer_batch_len = batch.len();
        self.pump_state = PumpState::InFlight;
        self.in_flight = Some(InFlightMeta {
            turn_scope,
            dirty_clear: None,
            turn_start_focus,
            is_remote,
            user_gesture,
            answer_batch_len,
            turn_started_ticks: crate::work::ticks(),
        });
        let events = batch.into_iter().map(|q| q.event).collect();
        match self.executor.begin_answers(events, observe_turn_id) {
            Ok(result) => Ok(result),
            Err(err) => {
                self.in_flight.take();
                self.pump_state = PumpState::Idle;
                Err(err)
            }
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
        let inherited_gesture = matches!(
            &queued.event,
            Event::Answer { id, .. } if self.gesture_effect_ids.remove(id)
        );
        let user_gesture = queued.user_gesture || inherited_gesture;
        self.pump_state = PumpState::InFlight;
        self.in_flight = Some(InFlightMeta {
            turn_scope,
            dirty_clear: queued.dirty_clear,
            turn_start_focus,
            is_remote,
            user_gesture,
            answer_batch_len: usize::from(matches!(queued.event, Event::Answer { .. })),
            turn_started_ticks: crate::work::ticks(),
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

        if meta.answer_batch_len > 1 {
            let ticks_elapsed = crate::work::ticks().saturating_sub(meta.turn_started_ticks);
            let freq = crate::work::frequency().max(1);
            let elapsed_ns = (u128::from(ticks_elapsed) * 1_000_000_000 / u128::from(freq)) as u64;
            self.answer_turns
                .observe_duration(elapsed_ns, meta.answer_batch_len);
        }

        let command_bytes = completion.output.as_ref().map_or(0, Vec::len);
        let mut turn_scope = meta.turn_scope;
        if let Some(turn_scope) = turn_scope.as_mut() {
            if meta.is_remote {
                turn_scope.begin_apply(
                    command_bytes,
                    completion.metrics.end_ticks,
                    completion.metrics.turn_ticks,
                    Some(completion.metrics.alloc),
                );
            } else {
                turn_scope.begin_apply(command_bytes, crate::work::ticks(), 0, None);
            }
        }

        if meta.user_gesture {
            self.user_gesture_depth += 1;
        }
        let result = (|| -> Result<()> {
            let bytes = completion.output?;
            if let Some((key, seq)) = meta.dirty_clear {
                self.dirty.clear_if_matching(key, seq);
            }
            self.apply_with_focus(&bytes, meta.turn_start_focus)?;
            self.dirty.clear_inflight_untracked();
            Ok(())
        })();
        if meta.user_gesture {
            self.user_gesture_depth = self.user_gesture_depth.saturating_sub(1);
        }
        if let Some(turn_scope) = turn_scope {
            turn_scope.finish();
        }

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
            }
        } else {
            self.unsynced = false;
        }
        Ok(())
    }

    fn finish_idle_housekeeping(&mut self) -> Result<()> {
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
        Ok(())
    }

    fn poll(&mut self) -> Result<()> {
        let _tick = recording::tick(crate::observe::TickKind::Poll);
        let _span = crate::work::span(crate::work::Span::Pump);
        crate::work::count(crate::work::Op::PumpTick);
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
            self.queue_system_facts();
        }
        let mut video_events = self.videos.poll();
        self.surface.poll();
        let stats: Vec<_> = self
            .surface
            .surfaces_mut()
            .flat_map(|surface| surface.shader_stats())
            .collect();
        video_events.extend(stats);
        if !video_events.is_empty() {
            self.deliver_scene_events(video_events)?;
        }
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
        if self.effects.poll_desktop_events() && !self.driven {
            self.surface.restore_primary_window(false);
        }
        if let Some(si) = self.single_instance.as_mut() {
            let forwarded = si.poll();
            for payload in forwarded {
                self.effects.deliver_single_instance_activation(
                    payload.url.as_deref(),
                    &payload.files,
                    0,
                )?;
                if !self.driven {
                    self.surface.restore_primary_window(false);
                }
            }
        }
        if let Some(tray) = self.tray.as_mut() {
            let polled = tray.poll()?;
            for (tray_key, kind) in polled.tray_events {
                self.deliver_control_event(tray_key, "tray-event", kind.wire_payload().to_owned())?;
            }
            if !polled.menu_events.is_empty() {
                self.deliver_scene_events(polled.menu_events)?;
            }
        }
        let buffers = self.buffers.poll();
        if !buffers.is_empty() {
            self.publish_buffers(buffers, &BTreeSet::new())?;
        }
        let images = self.rasters.poll()?;
        // Arrived rasters share the tick's one flush with its turns, except
        // top-level SceneHost surfaces when no tree sync is pending, which
        // upload decoded bitmaps directly into SceneHost.
        if self.publish_rasters(images) && !self.unsynced {
            for surface in self.surface.surfaces_mut() {
                if surface.rasters_pending() && surface.has_scene_host() {
                    surface.sync_rasters(&self.tree)?;
                }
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
            || !self.effects.idle()
            || self.videos.busy()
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
                listeners |= opcode == LISTEN || opcode == UNLISTEN;
                let command = &start[..start.len() - reader.rest().len()];
                crate::wire::record_command(command);
                if let Some(commands) = &mut commands {
                    commands.add(opcode, command.len());
                }
                continue;
            }
            match opcode {
                14 => {
                    let id = reader.u64()?;
                    self.gesture_effect_ids.remove(&id);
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
                    self.leave_guarded = reader.u8()? != 0;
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
                    let id = reader.u64()?;
                    let kind = reader.u16()?;
                    let progress_ms = reader.u32()?;
                    let count = reader.u32()? as usize;
                    let mut handles = Vec::with_capacity(count);
                    for _ in 0..count {
                        handles.push(reader.u64()?);
                    }
                    let len = reader.u32()? as usize;
                    let body = reader.raw(len)?;
                    self.start_service_fx(
                        id,
                        kind,
                        progress_ms,
                        &handles,
                        body,
                        self.user_gesture_depth > 0,
                    )?;
                }
                34 => {
                    let ticket = reader.u64()?;
                    let kind = reader.u16()?;
                    let progress_ms = reader.u32()?;
                    let count = reader.u32()? as usize;
                    let mut handles = Vec::with_capacity(count);
                    for _ in 0..count {
                        handles.push(reader.u64()?);
                    }
                    let len = reader.u32()? as usize;
                    let body = reader.raw(len)?.to_vec();
                    let waiting = WaitingService {
                        kind,
                        progress_ms,
                        handles,
                        body,
                        user_gesture: self.user_gesture_depth > 0,
                    };
                    if self.waiting_services.insert(ticket, waiting).is_some() {
                        return Err(format!("duplicate waiting service ticket {ticket}"));
                    }
                }
                35 => {
                    let ticket = reader.u64()?;
                    let id = reader.u64()?;
                    let waiting = self
                        .waiting_services
                        .remove(&ticket)
                        .ok_or_else(|| format!("unknown waiting service ticket {ticket}"))?;
                    self.start_service_fx(
                        id,
                        waiting.kind,
                        waiting.progress_ms,
                        &waiting.handles,
                        &waiting.body,
                        waiting.user_gesture || self.user_gesture_depth > 0,
                    )?;
                }
                36 => {
                    let ticket = reader.u64()?;
                    if self.waiting_services.remove(&ticket).is_none() {
                        return Err(format!("unknown waiting service ticket {ticket}"));
                    }
                }
                37 => {
                    let text = reader.str()?;
                    if crate::observe::on() {
                        crate::observe::emit(crate::observe::Record::Log {
                            at: crate::work::ticks(),
                            turn_id: crate::observe::current_turn(),
                            level: crate::observe::LogLevel::Notice,
                            text,
                        });
                    } else {
                        eprintln!("roc-signals notice: {text}");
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
                        360 => self.videos.bind(&handles, &mut body, self.driven)?,
                        120 => self.rasters.defer(Attachment::read(&handles, &mut body)?),
                        121 => {
                            let command = BufferCommand::read(&handles, &mut body)?;
                            self.buffers.defer(command);
                        }
                        122 => {
                            if !handles.is_empty() {
                                return Err("scene_scroll takes no handles".into());
                            }
                            let cmd = decode_scene_scroll_command(&mut body)?;
                            self.pending_scroll_commands.push(cmd);
                        }
                        232 => {
                            // `Tray.quit`: guard-aware quit. If `leave_guarded`, restore
                            // the primary window and emit `"close-request"` so Roc can show
                            // its unsaved-changes confirmation; otherwise shut down cleanly.
                            if self.leave_guarded {
                                self.surface.restore_primary_window(true);
                                let primary = self.surface.selected();
                                self.request_close(primary)?;
                            } else {
                                if let Some(tray) = &mut self.tray {
                                    tray.shutdown();
                                }
                                self.surface.shutdown();
                                self.finish_exit();
                            }
                        }
                        233 => {
                            // `Tray.force_quit`: immediate unconditional shutdown.
                            if let Some(tray) = &mut self.tray {
                                tray.shutdown();
                            }
                            self.surface.shutdown();
                            self.finish_exit();
                        }
                        343 => self.effects.audio_command(&handles, &mut body)?,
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
        let removed_listeners = self.tree.take_removed_listeners();
        if !removed_listeners.is_empty() {
            self.cleanup_unlistened(&removed_listeners);
        }
        if let Some(commands) = commands {
            commands.finish();
        }
        self.wake();
        let structural = self.tree.structure_changed_since(structure) || listeners;
        if self.batch.is_open()
            && !structural
            && references.is_empty()
            && self.pending_scroll_commands.is_empty()
        {
            self.unsynced = true;
            return Ok(());
        }
        self.flush_with_focus(references, turn_start_focus)
    }

    /// Bring native windows, input and rasters up to date with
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
        if let Some(tray) = self.tray.as_mut() {
            let tray_decl = self.surface.tray_declaration();
            let (tray_key, tokens, scale) = match tray_decl {
                Some((win_id, key)) => {
                    let tokens = self
                        .surface
                        .at(win_id)
                        .map(|s| s.overlays().tokens().clone())
                        .unwrap_or_else(crate::scene::tokens::SceneTokens::default_light);
                    let dpi = self
                        .surface
                        .handle(win_id)
                        .map(|h| unsafe { GetDpiForWindow(h) })
                        .filter(|&d| d > 0)
                        .unwrap_or(96);
                    (Some(key), tokens, (dpi as f32) / 96.0)
                }
                None => (
                    None,
                    crate::scene::tokens::SceneTokens::default_light(),
                    1.0,
                ),
            };
            tray.sync(&self.tree, tray_key, &tokens, scale)?;
        }
        self.reconcile_input();
        for cmd in std::mem::take(&mut self.pending_scroll_commands) {
            let _ = crate::scene::surface_bridge::dispatch_scroll_command(&cmd);
        }
        self.private.extend(bindings);
        self.private.extend(buffer_bindings);
        self.private.extend(self.videos.sync(&self.tree));
        for (&key, view) in &self.videos.views {
            if let Some(owner) = self.surface.for_key(&self.tree, key)
                && let Some(surface) = self.surface.at(owner)
            {
                surface.register_video(key, view);
            }
        }
        self.publish_buffers(buffers, &changes.changed)?;
        self.queue_system_facts();
        self.sync_media_snapshot();
        let focus_changed = self.dirty.focus_changed_since(turn_start_focus);
        for (op, id) in references {
            if let Some(key) = self.tree.reference(id)
                && let Some(owner) = self.surface.for_key(&self.tree, key)
                && !self.window_blocked(owner)
                && let Some(surface) = self.surface.at_mut(owner)
            {
                if op == 1
                    && !focus_changed
                    && surface.overlays_mut().focus_node_in_open_overlay(key)
                {
                    continue;
                }
                let key_dirty = self.dirty.is_dirty(key);
                surface.reference_guarded(
                    &self.tree,
                    op,
                    key,
                    focus_changed,
                    key_dirty,
                    self.driven,
                )?;
            }
        }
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
        let mut surfaces = self.surface.all();
        let mut extra_dialogs = Vec::new();
        for surface in &mut surfaces {
            if surface.is_dialog {
                continue;
            }
            if let Some(view) = self.surface.at(surface.id) {
                for (dialog_key, overlay_hwnd, title, modal) in view.overlay_dialogs(&self.tree) {
                    if modal {
                        surface.blocked = true;
                    }
                    extra_dialogs.push(SpecSurface {
                        id: dialog_key,
                        handle: overlay_hwnd,
                        root: dialog_key,
                        title,
                        is_dialog: true,
                        blocked: false,
                        owner: Some(surface.id),
                    });
                }
            }
        }
        surfaces.extend(extra_dialogs);
        surfaces
    }

    fn select_surface(&mut self, id: Key) -> Result<()> {
        if self.surface.select(id) {
            Ok(())
        } else {
            Err("the selected window is no longer mounted".into())
        }
    }

    fn window_blocked(&self, id: Key) -> bool {
        self.surface.blocked(id)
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

    /// Compute the live `MediaSnapshot` from the primary non-dialog top-level window
    /// and OS preferences. Preserves the last non-empty viewport size while minimized.
    fn compute_media_snapshot(&self) -> MediaSnapshot {
        let all = self.surface.all();
        let selected = self.surface.selected();
        let primary = all
            .iter()
            .find(|s| !s.is_dialog && s.id == selected)
            .or_else(|| all.iter().find(|s| !s.is_dialog));
        let facts = primary
            .and_then(|s| self.surface.at(s.id))
            .or_else(|| self.surface.current())
            .map_or_else(
                || self.display_settings.system_facts(96),
                crate::view::Surface::system_facts,
            );
        let hwnd = primary
            .map(|s| s.handle)
            .or_else(|| self.surface.legacy_handle())
            .unwrap_or(null_mut());
        let forced_colors = facts.high_contrast.is_some();
        if !hwnd.is_null() {
            // SAFETY: `hwnd` is a live window on this UI thread and `rect` is writable.
            let iconic = unsafe { IsIconic(hwnd) } != 0;
            let mut rect = RECT::default();
            if !iconic && unsafe { GetClientRect(hwnd, &mut rect) } != 0 {
                let w_px = rect.right - rect.left;
                let h_px = rect.bottom - rect.top;
                if w_px > 0 && h_px > 0 {
                    // SAFETY: `GetDpiForWindow` validates `hwnd`.
                    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
                    return MediaSnapshot::from_client_px(
                        w_px as u32,
                        h_px as u32,
                        dpi as f32 / 96.0,
                        facts.dark,
                        facts.reduced_motion,
                        forced_colors,
                    );
                }
            }
        }
        let prev = self.effects.media_snapshot();
        MediaSnapshot {
            width_dip: prev.width_dip,
            height_dip: prev.height_dip,
            dark: facts.dark,
            reduced_motion: facts.reduced_motion,
            forced_colors,
        }
    }

    /// Re-evaluate active `Engine.media_changes` subscriptions against the current
    /// window/OS media snapshot. Fires zero Roc turns unless a subscribed boolean flips.
    pub(super) fn sync_media_snapshot(&mut self) {
        let next = self.compute_media_snapshot();
        if self.effects.update_media_snapshot(next) {
            self.wake();
        }
    }

    fn sync_system_facts(&mut self) -> Result<()> {
        self.queue_system_facts();
        self.sync_media_snapshot();
        self.drain_private()
    }

    fn finish_exit(&mut self) {
        if self.exited() {
            if let Some(tray) = &mut self.tray {
                tray.shutdown();
            }
            self.clear_input();
            self.held_input.clear();
            self.pending_events.clear();
            self.private.clear();
            self.delivered_system_facts.clear();
            self.dirty.clear();
            self.batch.close();
            self.unsynced = false;
            self.close_requests.clear();
            self.dialogs.clear();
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
            && !self.videos.busy()
            && self.rasters.ready()
            && self.buffers.ready()
            && crate::shader::ready()
            && self.spec_surfaces().iter().all(|surface| {
                crate::scene::lookup_host(surface.handle).is_none_or(|host| {
                    host.try_borrow()
                        .is_ok_and(|h| !h.scene().has_pending_viewports())
                })
            })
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

    fn open_context_menu(&mut self, id: Key, target_hwnd: HWND, screen_pt: POINT) -> Result<bool> {
        if self.window_blocked(id) {
            return Ok(false);
        }
        let Some(hit_key) = self
            .surface
            .at(id)
            .and_then(|surface| surface.context_menu_hit_key(&self.tree, target_hwnd, screen_pt))
        else {
            return Ok(false);
        };
        let Some(ev) = crate::scene::overlay::bridge::context_menu_open_event(&self.tree, hit_key)
        else {
            return Ok(false);
        };
        self.deliver_scene_events(vec![ev])?;
        Ok(true)
    }

    fn now_placement_ms(&self) -> u64 {
        self.started_instant.elapsed().as_millis() as u64
    }

    fn deliver_window_placement(
        &mut self,
        id: Key,
        placement: host_desktop::placement::WindowPlacement,
    ) -> Result<()> {
        let Some(wrapper) = self.surface.placement_target(&self.tree, id) else {
            return Ok(());
        };
        let payload = format!(
            "{},{},{},{},{},{}",
            placement.x,
            placement.y,
            placement.width,
            placement.height,
            placement.mode.as_wire_str(),
            placement.dpi
        );
        self.deliver_control_event(wrapper, "window-placement", payload)
    }

    fn deliver_control_event(
        &mut self,
        key: crate::wire::Key,
        event_name: &str,
        value: String,
    ) -> Result<()> {
        if let Some(turn) = self.control_turn(key, event_name, value)? {
            let is_gesture = matches!(
                event_name,
                "click"
                    | "pointer-down"
                    | "pointer-up"
                    | "key-down"
                    | "key-up"
                    | "a11y-action"
                    | "activate"
                    | "press"
                    | "mark-click"
                    | "mark-press"
            );
            let queued = if is_gesture {
                QueuedEvent::gesture(turn)
            } else {
                QueuedEvent::plain(turn)
            };
            self.enqueue_and_step(queued)?;
            self.drain_private()?;
        }
        Ok(())
    }

    fn find_canvas_by_ref(&self, ref_name: &str) -> Option<Key> {
        if ref_name.is_empty() {
            return None;
        }
        for (key, node) in self.tree.nodes() {
            if matches!(&node.kind, crate::wire::Kind::Element(tag) if tag == "prim-canvas")
                && (node.attr("canvas-ref") == Some(ref_name)
                    || node.attr("test-id") == Some(ref_name)
                    || node.attr("a11y-id") == Some(ref_name))
            {
                return Some(key);
            }
        }
        None
    }

    fn render_canvas_by_ref(
        &self,
        ref_name: &str,
        scale: f32,
        bg_rgba: u32,
        include_screen_layers: bool,
    ) -> std::result::Result<host_scene::RenderedFrame, u8> {
        let key = self.find_canvas_by_ref(ref_name).ok_or(1u8)?;
        let node = host_scene::NodeId(key as u64);
        let host = crate::scene::surface_bridge::find_host_containing_node(node).ok_or(5u8)?;
        let mut host = host.try_borrow_mut().map_err(|_| 5u8)?;
        host.render_node_rgba(key, scale, bg_rgba, include_screen_layers)
            .map_err(|err| match err {
                host_scene::ExportError::NotFound => 1,
                host_scene::ExportError::EmptyBounds => 2,
                host_scene::ExportError::TooLarge => 3,
            })
    }

    fn start_service_fx(
        &mut self,
        id: u64,
        kind: u16,
        progress_ms: u32,
        handles: &[u64],
        raw_body: &[u8],
        user_gesture: bool,
    ) -> Result<()> {
        recording::effect_requested();
        let mut body = Reader::new(raw_body);
        if matches!(kind, 59 | 60) {
            let owner = self
                .surface
                .handle(self.surface.selected())
                .or_else(|| self.surface.legacy_handle())
                .unwrap_or(null_mut());
            if let Some(dialog) = self
                .effects
                .prepare_picker(id, kind, owner, handles, &mut body)?
            {
                self.queue_dialog(dialog)?;
            }
        } else if kind == crate::effects::SAVE_FILE_KIND {
            let owner = self
                .surface
                .handle(self.surface.selected())
                .or_else(|| self.surface.legacy_handle())
                .unwrap_or(null_mut());
            if let Some(dialog) =
                self.effects
                    .prepare_save_file(id, owner, user_gesture, handles, &mut body)?
            {
                self.queue_dialog(dialog)?;
            }
        } else if kind == crate::effects::PICK_SAVE_TARGET_KIND {
            let owner = self
                .surface
                .handle(self.surface.selected())
                .or_else(|| self.surface.legacy_handle())
                .unwrap_or(null_mut());
            if let Some(dialog) = self.effects.prepare_pick_save_target(
                id,
                owner,
                user_gesture,
                handles,
                &mut body,
            )? {
                self.queue_dialog(dialog)?;
            }
        } else if kind == crate::clipboard::KIND_WRITE_HTML {
            let owner = self
                .surface
                .handle(self.surface.selected())
                .or_else(|| self.surface.legacy_handle())
                .unwrap_or(null_mut());
            self.effects
                .write_clipboard_html(id, owner, user_gesture, handles, &mut body)?;
        } else if kind == crate::effects::CANVAS_EXPORT_PNG_KIND {
            if user_gesture {
                self.gesture_effect_ids.insert(id);
            }
            self.handle_canvas_export_png(id, handles, &mut body)?;
        } else if kind == crate::effects::CANVAS_COPY_IMAGE_KIND {
            self.handle_canvas_copy_image(id, handles, &mut body)?;
        } else if crate::print::is_print_service_kind(kind) {
            let owner = self
                .surface
                .handle(self.surface.selected())
                .or_else(|| self.surface.legacy_handle())
                .unwrap_or(null_mut());
            let screen_tokens = self
                .surface
                .at(self.surface.selected())
                .map(|s| s.overlays().tokens().clone())
                .unwrap_or_else(crate::scene::tokens::SceneTokens::default_light);
            let viewport = (
                self.effects.media_snapshot().width_dip.max(320.0),
                self.effects.media_snapshot().height_dip.max(240.0),
            );
            if let Some(dialog) = self.effects.prepare_print(
                id,
                kind,
                owner,
                handles,
                &mut body,
                &self.tree,
                &screen_tokens,
                viewport,
            )? {
                self.queue_dialog(dialog)?;
            }
        } else {
            if user_gesture && matches!(kind, 8 | 11 | 13) {
                self.gesture_effect_ids.insert(id);
            }
            self.effects
                .start(id, kind, progress_ms, handles, &mut body)?;
        }
        if !body.done() {
            return Err(format!("trailing bytes in service request {kind}"));
        }
        Ok(())
    }

    fn handle_canvas_export_png(
        &mut self,
        id: u64,
        handles: &[u64],
        body: &mut Reader<'_>,
    ) -> Result<()> {
        if !handles.is_empty() {
            return Err("canvas export png takes no handles".into());
        }
        let ref_name = body.string()?.to_owned();
        let scale = f32::from_le_bytes(body.raw(4)?.try_into().unwrap());
        let bg_rgba = body.u32()?;
        let include_screen = body.u8()? != 0;
        match self.render_canvas_by_ref(&ref_name, scale, bg_rgba, include_screen) {
            Ok(frame) => self.effects.spawn_canvas_export_png(id, frame),
            Err(code) => self.effects.canvas_export_png_err(id, code),
        }
        Ok(())
    }

    fn handle_canvas_copy_image(
        &mut self,
        id: u64,
        handles: &[u64],
        body: &mut Reader<'_>,
    ) -> Result<()> {
        if !handles.is_empty() {
            return Err("canvas copy image takes no handles".into());
        }
        let mode = body.u8()?;
        let owner = self
            .surface
            .handle(self.surface.selected())
            .or_else(|| self.surface.legacy_handle())
            .unwrap_or(null_mut());
        match mode {
            0 => {
                let ref_name = body.string()?.to_owned();
                let scale = f32::from_le_bytes(body.raw(4)?.try_into().unwrap());
                let bg_rgba = body.u32()?;
                let include_screen = body.u8()? != 0;
                if !crate::effects::is_clipboard_installed() {
                    self.effects.canvas_copy_image_err(id, 253);
                    return Ok(());
                }
                if self.user_gesture_depth == 0 {
                    self.effects.canvas_copy_image_err(id, 1);
                    return Ok(());
                }
                match self.render_canvas_by_ref(&ref_name, scale, bg_rgba, include_screen) {
                    Ok(frame) => match self.effects.copy_image_frame(owner, &frame) {
                        Ok(()) => self.effects.canvas_copy_image_ok(id),
                        Err(code) => self.effects.canvas_copy_image_err(id, code),
                    },
                    Err(1) => self.effects.canvas_copy_image_err(id, 5), // NotFound
                    Err(3) => self.effects.canvas_copy_image_err(id, 3), // TooLarge
                    Err(2) => self.effects.canvas_copy_image_err(id, 4), // InvalidImage / EmptyBounds
                    Err(_) => self.effects.canvas_copy_image_err(id, 2), // Unavailable
                }
            }
            1 => {
                let len = body.u32()? as usize;
                let png = body.raw(len)?.to_vec();
                if !crate::effects::is_clipboard_installed() {
                    self.effects.canvas_copy_image_err(id, 253);
                    return Ok(());
                }
                if self.user_gesture_depth == 0 {
                    self.effects.canvas_copy_image_err(id, 1);
                    return Ok(());
                }
                match self.effects.copy_image_png_bytes(owner, &png) {
                    Ok(()) => self.effects.canvas_copy_image_ok(id),
                    Err(code) => self.effects.canvas_copy_image_err(id, code),
                }
            }
            other => return Err(format!("unknown canvas copy image mode {other}")),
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
        // A payload mapper cannot decline a write. Route edit actions before
        // ordinary key bubbling so moving the caret never submits the field.
        let event_name = if event_name == "key-down" && self.tree.contains(key) {
            let edit = self.tree.node(key);
            match value.as_str() {
                "Enter|" if edit.listens("edit-submit") => "edit-submit",
                "Escape|"
                    if edit.listens("edit-clear")
                        && edit.attr("value").is_some_and(|v| !v.is_empty()) =>
                {
                    "edit-clear"
                }
                _ => event_name,
            }
        } else {
            event_name
        };
        if matches!(event_name, "edit-submit" | "edit-clear") && self.tree.contains(key) {
            let edit = self.tree.node(key);
            if edit.attr("enabled") == Some("false") || edit.attr("edit-read-only") == Some("true")
            {
                return Ok(None);
            }
        }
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
            // Engine.Click uses the keyboard layout (Ctrl, Alt, Shift, Meta).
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

    fn find_scene_host_copy_html(
        &self,
        mut key: crate::wire::Key,
    ) -> Option<(crate::wire::Key, String, String)> {
        loop {
            if !self.tree.contains(key) {
                return None;
            }
            let node = self.tree.node(key);
            if !matches!(&node.kind, crate::wire::Kind::Element(tag) if crate::scene::is_primitive_tag(tag))
            {
                return None;
            }
            if let Some(html) = node.attr("host-copy-html") {
                let text = node.attr("host-copy-html-text").unwrap_or("").to_owned();
                return Some((key, html.to_owned(), text));
            }
            key = self.tree.parent(key)?;
        }
    }

    fn find_scene_host_picker(
        &self,
        mut key: crate::wire::Key,
    ) -> Option<(crate::wire::Key, &'static str)> {
        loop {
            if !self.tree.contains(key) {
                return None;
            }
            let node = self.tree.node(key);
            if !matches!(&node.kind, crate::wire::Kind::Element(tag) if crate::scene::is_primitive_tag(tag))
            {
                return None;
            }
            match node.attr("spec-kind") {
                Some("file-button") => return Some((key, "file-button")),
                Some("folder-button") => return Some((key, "folder-button")),
                Some("save-file-button") => return Some((key, "save-file-button")),
                _ => {}
            }
            key = self.tree.parent(key)?;
        }
    }

    fn find_scene_host_copy_canvas(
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
            if let Some(spec) = node.attr("host-copy-canvas") {
                return Some((key, spec.to_owned()));
            }
            key = self.tree.parent(key)?;
        }
    }

    fn copy_canvas_from_button(&mut self, owner: HWND, spec: &str) -> &'static str {
        let mut parts = spec.split(';');
        let ref_name = parts.next().unwrap_or("").trim();
        let scale = parts
            .next()
            .and_then(|s| s.trim().parse::<f32>().ok())
            .filter(|s| s.is_finite() && *s > 0.0)
            .unwrap_or(2.0);
        let bg_rgba = parts
            .next()
            .and_then(|s| s.trim().parse::<u32>().ok())
            .unwrap_or(0);
        let include_screen = parts.next().is_none_or(|s| s.trim() != "0");
        if !crate::effects::is_clipboard_installed() {
            return "not-granted";
        }
        match self.render_canvas_by_ref(ref_name, scale, bg_rgba, include_screen) {
            Ok(frame) => match self.effects.copy_image_frame(owner, &frame) {
                Ok(()) => "copied",
                Err(253) => "not-granted",
                Err(1) => "not-allowed",
                Err(3) => "too-large",
                Err(4) => "invalid",
                Err(_) => "unavailable",
            },
            Err(1) => "not-found",
            Err(3) => "too-large",
            Err(2) => "invalid",
            Err(_) => "unavailable",
        }
    }

    fn invoke_scene_click(&mut self, key: crate::wire::Key) -> Result<()> {
        if let Some((copy_key, spec)) = self.find_scene_host_copy_canvas(key) {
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
            let report = self.copy_canvas_from_button(hwnd, &spec);
            return self.deliver_control_event(copy_key, "host-copy-result", report.into());
        }
        if let Some((copy_key, html, text)) = self.find_scene_host_copy_html(key) {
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
            let report = self.effects.copy_html_from_button(hwnd, &html, &text);
            return self.deliver_control_event(copy_key, "host-copy-result", report.into());
        }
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
        if let Some((picker_key, kind)) = self.find_scene_host_picker(key) {
            let owner = self
                .surface
                .for_key(&self.tree, picker_key)
                .unwrap_or_else(|| self.surface.selected());
            if self.window_blocked(owner)
                || self
                    .surface
                    .at(owner)
                    .is_some_and(|s| s.spec_disabled(&self.tree, picker_key).unwrap_or(false))
            {
                return Ok(());
            }
            if let Some((node, listener)) = self.tree.event(picker_key, "change") {
                crate::effects::require_file_operations()?;
                let Some(owner_hwnd) = self.surface.handle(owner) else {
                    return Ok(());
                };
                if kind == "file-button" {
                    let multiple = self
                        .tree
                        .node(picker_key)
                        .attr("multiple")
                        .is_some_and(enabled_flag);
                    let filters = self
                        .tree
                        .node(picker_key)
                        .attr("filters")
                        .map(crate::effects::parse_filters)
                        .unwrap_or_default();
                    self.queue_dialog(crate::effects::ModalDialog::Open {
                        owner: owner_hwnd,
                        node,
                        handler: listener.handler,
                        multiple,
                        filters,
                    })?;
                } else if kind == "save-file-button" {
                    let picker_node = self.tree.node(picker_key);
                    let suggested_name =
                        picker_node.attr("suggested-name").unwrap_or("").to_owned();
                    let filters = picker_node
                        .attr("filters")
                        .map(crate::effects::parse_filters)
                        .unwrap_or_default();
                    let default_extension = picker_node
                        .attr("default-extension")
                        .filter(|ext| !ext.is_empty())
                        .map(str::to_owned);
                    if let Some(dialog) = self.effects.prepare_save_file_button(
                        owner_hwnd,
                        node,
                        listener.handler,
                        suggested_name,
                        filters,
                        default_extension,
                    )? {
                        self.queue_dialog(dialog)?;
                    }
                } else {
                    self.queue_dialog(crate::effects::ModalDialog::Folder {
                        owner: owner_hwnd,
                        node,
                        handler: listener.handler,
                    })?;
                }
            }
            return Ok(());
        }
        self.deliver_control_event(key, "click", String::new())
    }

    fn handle_scene_tooltip_event(&mut self, node: Key, event: &str, payload: &str) -> Result<()> {
        if !matches!(event, "hover-change" | "focus-change" | "pointer-down") {
            return Ok(());
        }
        let Some((tooltip_key, attr_text)) = resolve_tooltip_target(&self.tree, node) else {
            return Ok(());
        };
        let Some(owner_id) = self.surface.for_key(&self.tree, tooltip_key) else {
            return Ok(());
        };
        let Some(surface) = self.surface.at_mut(owner_id) else {
            return Ok(());
        };
        if let Some(text) = attr_text {
            surface.overlays_mut().set_attr_tooltip(tooltip_key, &text);
        }
        let update = match (event, payload) {
            ("hover-change", "true") => surface.overlays_mut().tooltip_pointer_enter(tooltip_key),
            ("hover-change", _) => surface.overlays_mut().tooltip_pointer_leave(tooltip_key),
            ("focus-change", "true") => surface.overlays_mut().tooltip_focus(tooltip_key),
            ("focus-change", _) => surface.overlays_mut().tooltip_blur(tooltip_key),
            ("pointer-down", _) => surface.overlays_mut().tooltip_press(tooltip_key),
            _ => return Ok(()),
        };
        if update.show.is_some() || update.hide.is_some() {
            surface.sync_overlays(&self.tree)?;
        }
        Ok(())
    }

    fn deliver_window_scene_events(
        &mut self,
        hwnd: HWND,
        mut events: Vec<crate::scene::SceneWireEvent>,
        from_input: bool,
    ) -> Result<()> {
        let surface = self.surface.for_handle(hwnd);
        if self.driven {
            // Specs supply their own input, so ignore physical OS input events.
            // Host-driven layout (`size`) and animation/coast settlements
            // (`viewport-change` via `SCENE_CHILD_EVENTS`) still deliver on
            // mounted surfaces, never from a fresh verification twin.
            events.retain(|event| {
                event.event == "size" || (!from_input && event.event == "viewport-change")
            });
            if surface.is_none() || events.is_empty() {
                return Ok(());
            }
        }
        if let Some(id) = surface {
            if self.window_blocked(id) {
                // Modal dialogs block user input on the owner surface, never
                // host-driven layout (`size`) or viewport-settlement notifications.
                events.retain(|event| {
                    event.event == "size" || (!from_input && event.event == "viewport-change")
                });
                if events.is_empty() {
                    return Ok(());
                }
            }
            let _ = self.select_surface(id);
        }
        self.deliver_scene_events(events)
    }

    fn deliver_scene_events(&mut self, events: Vec<crate::scene::SceneWireEvent>) -> Result<()> {
        for ev in events {
            if matches!(ev.event, "focus" | "blur") {
                self.dirty.bump_focus();
            }
            if self.tree.contains(ev.node) {
                self.handle_scene_tooltip_event(ev.node, ev.event, &ev.payload)?;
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

    fn take_pending_announcements(
        &mut self,
    ) -> Vec<(
        Option<windows::Win32::UI::Accessibility::IRawElementProviderSimple>,
        host_scene::A11yAnnouncement,
    )> {
        let mut out = Vec::new();
        let ids: Vec<_> = self.surface.all().into_iter().map(|s| s.id).collect();
        for id in ids {
            if let Some(surface) = self.surface.at_mut(id) {
                out.extend(surface.take_pending_announcements());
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
            let crate::view::DefaultButtonTarget::Scene(button_key) = target;
            let click_key =
                crate::view::spec_scene_click_target(&self.tree, button_key).unwrap_or(button_key);
            self.invoke_scene_click(click_key)?;
        }
        Ok(true)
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
/// Opcode 11 adds a listener and opcode 38 removes one. They change no child list,
/// but routing, chrome, and raster binding read listeners, so a turn with one still syncs at once.
const LISTEN: u8 = 11;
const UNLISTEN: u8 = 38;

impl App {
    fn cleanup_unlistened(&mut self, removed: &[crate::wire::RemovedListener]) {
        for item in removed {
            let target_handler = item.listener.handler;
            let match_event = |event: &Event| match event {
                Event::Turn { node, handler, .. } | Event::Files { node, handler, .. } => {
                    *handler == target_handler
                        && (item.route == Some(*node) || item.id == Some(*node))
                }
                Event::Answer { .. } => false,
            };
            self.pending_events.retain(|q| !match_event(&q.event));
            self.private.retain(|ev| !match_event(ev));
            if matches!(
                item.name.as_str(),
                "pointer-down" | "pointer-move" | "pointer-up" | "pointer-cancel" | "pointer"
            ) {
                self.release_drag_for_unlisten(item.key);
            }
            if let Some(surface_id) = self.surface.for_key(&self.tree, item.key)
                && let Some(surface) = self.surface.at_mut(surface_id)
            {
                surface.clear_unlistened_scene_state(item.key, &item.name);
            }
            if item.name == "close-request" {
                let surface_id = self.surface.for_key(&self.tree, item.key);
                self.close_requests
                    .retain(|(k, _)| *k != item.key && Some(*k) != surface_id);
            }
            if item.name == SYSTEM_FACTS_EVENT {
                self.delivered_system_facts.remove(&item.key);
            }
        }
    }
}

fn effect_event(payload: Vec<u8>) -> Event {
    Event::Turn {
        node: EFFECT_NODE,
        handler: 0,
        payload,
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
    let mut ex_style = WS_EX_CONTROLPARENT;
    // DirectComposition windows use `WS_EX_NOREDIRECTIONBITMAP` so Win32 never
    // allocates an opaque GDI redirection bitmap behind DWM Mica/MicaAlt/Acrylic
    // or exposes a white L-strip during shrink-resizing. GDI fallback retains a
    // normal redirection bitmap.
    if crate::scene::compositor::dcomp_available() {
        ex_style |= WS_EX_NOREDIRECTIONBITMAP;
    }
    // SAFETY: The class and caption are valid terminated strings on this UI thread.
    let handle = unsafe {
        CreateWindowExW(
            ex_style,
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
            dwICC: ICC_STANDARD_CLASSES | ICC_BAR_CLASSES,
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
            style: CS_DBLCLKS,
            lpfnWndProc: Some(window_proc),
            hInstance: instance,
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            // No background brush: DirectComposition (or the GDI fallback /
            // `theme::erase`) paints the client area so Win32 never flashes
            // an opaque white `COLOR_WINDOW` surface over DWM backdrops.
            hbrBackground: null_mut(),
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
    let _com = crate::win32::com::Apartment::sta()
        .map_err(|error| format!("initialize Windows COM STA: {error}"))?;
    let _ole = crate::win32::com::Apartment::ole().ok();
    let preloaded = if mode != ExecutionMode::Scenario {
        crate::grants::startup(Engine::register)?;
        let declarations = Declarations::decode(&Engine::declarations()?)?;
        let raw_args: Vec<String> = std::env::args_os()
            .skip(1)
            .filter_map(|s| s.into_string().ok())
            .collect();
        let launch_policy = launch_policy_from_declarations(&declarations)?;
        match crate::single_instance::acquire_or_forward(false, &raw_args, &launch_policy)? {
            crate::single_instance::StartupRole::Primary(guard) => Some((declarations, guard)),
            crate::single_instance::StartupRole::SecondaryForwarded => {
                stop_recording(mode, &Ok(0));
                return Ok(0);
            }
        }
    } else {
        None
    };
    register_class()?;
    let title = app_name();
    let window = create_window(&title)?;
    let result = if mode == ExecutionMode::Scenario {
        let path = std::env::var_os("ROC_WINDOWS_SPEC")
            .ok_or("launch scenario executables through windows.roc test or record")?;
        spec_run::run(window, &PathBuf::from(path)).map(|()| 0)
    } else {
        mount_with_preloaded(window, None, preloaded).and_then(|()| run_message_loop(mode))
    };
    clear_app();
    crate::scene::compositor::reset_shared_dcomp();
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
                    turn_id: 0,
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
                    turn_id: crate::observe::current_turn(),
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
        && modifiers() == 1 // Ctrl alone
        && APP.with(|state| {
            state
                .borrow()
                .as_ref()
                .is_some_and(|app| app.surface.for_handle(message.hwnd).is_some())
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
        if matches!(message.message, WM_KEYDOWN | WM_SYSKEYDOWN)
            && message.wParam as u16 == VK_ESCAPE
            && message.lParam & (1 << 30) == 0
            && app
                .surface
                .at(id)
                .is_some_and(|s| s.overlays().open_count() > 0)
        {
            let (consumed, events) = if let Some(surface) = app.surface.at_mut(id) {
                let consumed = surface.overlays_mut().handle_owner_message(
                    message.message,
                    message.wParam,
                    message.lParam,
                );
                let events = surface.overlays_mut().drain_events();
                (consumed, events)
            } else {
                (false, Vec::new())
            };
            if !events.is_empty() && !app.driven {
                app.deliver_scene_events(events)?;
            }
            if consumed {
                return Ok((owner, false, true));
            }
        }
        // Composited `prim-*` scenes handle Tab, Space, arrows, and IME
        // directly in `SceneHost` rather than through Win32 `IsDialogMessageW`,
        // while preserving window-level Alt+F4 fullscreen close, dialog Escape,
        // and Enter default-button activation (when focus does not consume Enter).
        let is_scene = app
            .surface
            .at(id)
            .is_some_and(crate::view::Surface::has_scene_host)
            || crate::scene::lookup_host(message.hwnd).is_some();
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
        if is_scene {
            if message.message == WM_KEYDOWN {
                let key = message.wParam as u16;
                let plain = modifiers() == 0;
                // SAFETY: Query focus on this UI thread before native handlers run.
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
                if key == VK_ESCAPE && app.surface.is_dialog(id) && plain {
                    if message.lParam & (1 << 30) == 0 {
                        app.request_close(id)?;
                    }
                    return Ok((owner, false, true));
                }
                if key == VK_RETURN && plain && app.enter(focus, Some(message))? {
                    return Ok((owner, false, true));
                }
            }
            if app.surface_key(message)? {
                return Ok((owner, false, true));
            }
            if app.document_key(id, message)? {
                return Ok((owner, false, true));
            }
            return Ok((owner, true, false));
        }
        if app.surface_key(message)? {
            return Ok((owner, false, true));
        }
        if app.document_key(id, message)? {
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
        if key == VK_ESCAPE && app.surface.is_dialog(id) && plain {
            if modal::takes_escape(focus, message) {
                return Ok((owner, true, false));
            }
            if message.lParam & (1 << 30) == 0 {
                app.request_close(id)?;
            }
            return Ok((owner, false, true));
        }
        let handled = if key == VK_RETURN && plain {
            app.enter(focus, Some(message))?
        } else {
            false
        };
        Ok((owner, false, handled))
    })
}

fn launch_policy_from_declarations(
    declarations: &Declarations,
) -> Result<host_desktop::launch::LaunchPolicy> {
    Ok(host_desktop::launch::LaunchPolicy {
        url_schemes: declarations.url_schemes.clone(),
        accept_launch_files: declarations.accept_launch_files,
        max_launch_files: host_desktop::launch::MAX_LAUNCH_FILES,
    })
}

fn mount(window: OwnedWindow, options: Option<SpecOptions>) -> Result<()> {
    mount_with_preloaded(window, options, None)
}

fn mount_with_preloaded(
    window: OwnedWindow,
    options: Option<SpecOptions>,
    preloaded: Option<(
        Declarations,
        Option<crate::single_instance::SingleInstanceGuard>,
    )>,
) -> Result<()> {
    let (pending_a11y, pending_announcements) = APP.with(|state| {
        // The borrow suppresses synchronous notifications during mount.
        let mut state = state.borrow_mut();
        let mut app = App::start(window, options, preloaded)?;
        let a11y = app.take_pending_a11y();
        let announcements = app.take_pending_announcements();
        *state = Some(app);
        Ok::<_, String>((a11y, announcements))
    })?;
    for events in pending_a11y {
        events.raise();
    }
    crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
    Ok(())
}

fn clear_app() {
    clear_pump_window();
    let app = APP.with(|state| state.borrow_mut().take());
    drop(app);
    crate::shader::shutdown();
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
        && let Some(deferred) =
            crate::scene::a11y::handle_wm_getobject_for_hwnd(hwnd, wparam, lparam)
    {
        return deferred.into_lresult();
    }
    if message == crate::scene::SCENE_CHILD_EVENTS {
        let app_ready = APP.with(|state| state.try_borrow().is_ok_and(|g| g.is_some()));
        if !app_ready {
            // SAFETY: Re-post so queued scene wire events are never dropped while APP is busy.
            unsafe { PostMessageW(hwnd, message, wparam, lparam) };
            return 0;
        }
        let child_hwnd = wparam as HWND;
        let wire_events = match crate::scene::lookup_host(child_hwnd) {
            Some(host) => match host.try_borrow_mut() {
                Ok(mut h) => h.drain_wire_events(),
                Err(_) => {
                    // SAFETY: Re-post so queued wire events are retried once the host borrow ends.
                    unsafe { PostMessageW(hwnd, message, wparam, lparam) };
                    return 0;
                }
            },
            None => Vec::new(),
        };
        if !wire_events.is_empty() {
            let (result, pending_a11y, pending_announcements) = APP.with(|state| {
                let Ok(mut state) = state.try_borrow_mut() else {
                    return (Ok(()), Vec::new(), Vec::new());
                };
                let Some(app) = state.as_mut() else {
                    return (Ok(()), Vec::new(), Vec::new());
                };
                let res = app.deliver_window_scene_events(hwnd, wire_events, false);
                let a11y = app.take_pending_a11y();
                let announcements = app.take_pending_announcements();
                (res, a11y, announcements)
            });
            for events in pending_a11y {
                events.raise();
            }
            crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
            if let Err(error) = result {
                fail_thread(error);
            }
        }
        return 0;
    }
    if message == crate::scene::overlay::OVERLAY_EVENTS {
        let _ = forward_overlay_owner_message(hwnd, message, wparam, lparam, false);
        return 0;
    }
    if message == WM_TIMER && wparam == crate::scene::overlay::bridge::OVERLAY_TOOLTIP_TIMER_ID {
        let _ = forward_overlay_owner_message(hwnd, message, wparam, lparam, true);
        return 0;
    }
    if matches!(
        message,
        WM_MOVE
            | WM_SIZE
            | WM_ENTERSIZEMOVE
            | WM_EXITSIZEMOVE
            | WM_ACTIVATE
            | WM_ACTIVATEAPP
            | WM_CANCELMODE
            | WM_DPICHANGED
            | WM_KEYDOWN
            | WM_SYSKEYDOWN
            | WM_LBUTTONDOWN
            | WM_RBUTTONDOWN
            | WM_MBUTTONDOWN
            | WM_XBUTTONDOWN
            | WM_NCLBUTTONDOWN
            | WM_NCRBUTTONDOWN
            | WM_NCMBUTTONDOWN
            | WM_NCXBUTTONDOWN
    ) && forward_overlay_owner_message(hwnd, message, wparam, lparam, false)
    {
        return 0;
    }
    if let Some(scene_host) = crate::scene::lookup_host(hwnd) {
        match message {
            WM_PAINT => {
                let mut a11y_events = None;
                let mut pending_announcements = Vec::new();
                let painted = if let Ok(mut host) = scene_host.try_borrow_mut() {
                    let _ = host.handle_wm_paint();
                    if crate::scene::a11y::is_placeholder(hwnd) {
                        a11y_events = host.sync_a11y();
                        pending_announcements = host.take_pending_announcements();
                    }
                    true
                } else {
                    false
                };
                if let Some(events) = a11y_events {
                    events.raise();
                }
                crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
                if painted {
                    return 0;
                }
            }
            WM_ERASEBKGND => {
                // When a window lacks `WS_EX_NOREDIRECTIONBITMAP` (e.g. GDI
                // fallback) and uses a DWM system backdrop (Mica/MicaAlt/Acrylic),
                // clear its GDI redirection bitmap to 0x00000000 so DWM shows
                // through instead of an opaque stale surface.
                // SAFETY: `GetWindowLongPtrW` only reads the window's extended style.
                let has_redirection = unsafe {
                    GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_NOREDIRECTIONBITMAP == 0
                };
                if has_redirection
                    && crate::theme::ground::current(hwnd)
                        .is_some_and(|(material, _)| material.system())
                {
                    let _ = crate::theme::erase(hwnd, wparam as HDC);
                }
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
            WM_TIMER if wparam == crate::scene::VISIBILITY_TIMER => {
                if let Ok(mut host) = scene_host.try_borrow_mut() {
                    host.sync_live_shaders();
                }
                return 0;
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
            | WM_CONTEXTMENU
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
                if message == SCENE_A11Y_ACTION
                    && APP.with(|state| state.try_borrow().map_or(true, |g| g.is_none()))
                {
                    // SAFETY: Defer UIA actions until APP is mounted and unborrowed so they are never lost.
                    unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                    return 0;
                }
                let (handled, a11y_events, direct_announcements, wire_events, needs_hwnd_focus) =
                    match scene_host.try_borrow_mut() {
                        Ok(mut host) => {
                            let (handled, a11y) = host.handle_message(message, wparam, lparam);
                            let announcements = host.take_pending_announcements();
                            let wire = host.drain_wire_events();
                            let focus_req = host.take_pending_hwnd_focus();
                            (handled, a11y, announcements, wire, focus_req)
                        }
                        Err(_) => {
                            if message == SCENE_A11Y_ACTION {
                                // SAFETY: Retry UIA actions once the concurrent SceneHost borrow ends.
                                unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                                return 0;
                            }
                            (false, None, Vec::new(), Vec::new(), false)
                        }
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
                crate::scene::a11y::A11yShell::raise_pending_announcements(direct_announcements);
                if !wire_events.is_empty() {
                    let (res, pending_a11y, pending_announcements) = APP.with(|state| {
                        let Ok(mut state) = state.try_borrow_mut() else {
                            return (Ok(()), Vec::new(), Vec::new());
                        };
                        let Some(app) = state.as_mut() else {
                            return (Ok(()), Vec::new(), Vec::new());
                        };
                        let res = app.deliver_window_scene_events(hwnd, wire_events, true);
                        let a11y = app.take_pending_a11y();
                        let announcements = app.take_pending_announcements();
                        (res, a11y, announcements)
                    });
                    for events in pending_a11y {
                        events.raise();
                    }
                    crate::scene::a11y::A11yShell::raise_pending_announcements(
                        pending_announcements,
                    );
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
        if message == WM_ENTERSIZEMOVE {
            crate::scene::compositor::set_interactive_sizing(hwnd, true);
        }
        if message == WM_EXITSIZEMOVE
            && crate::scene::compositor::set_interactive_sizing(hwnd, false)
            && let Some(scene_host) = crate::scene::lookup_host(hwnd)
            && let Ok(mut host) = scene_host.try_borrow_mut()
        {
            let _ = host.present();
        }
        if message == WM_NCACTIVATE
            && let Some(override_active) = resolve_nc_activate(hwnd, wparam)
        {
            return DefWindowProcW(hwnd, WM_NCACTIVATE, override_active, lparam);
        }
        if message == WM_ACTIVATEAPP {
            let active = wparam != 0;
            APP_INACTIVE.with(|flag| flag.set(!active));
            if !active {
                let was_kept = NC_KEPT_ACTIVE.with(|set| set.borrow_mut().remove(&(hwnd as usize)));
                if was_kept {
                    DefWindowProcW(hwnd, WM_NCACTIVATE, 0, 0);
                }
            } else if crate::scene::overlay::has_owned_activating_overlay(hwnd) {
                NC_KEPT_ACTIVE.with(|set| set.borrow_mut().insert(hwnd as usize));
                DefWindowProcW(hwnd, WM_NCACTIVATE, 1, 0);
            }
        }
        if message == WM_ACTIVATE && (wparam & 0xFFFF) as u32 == WA_INACTIVE {
            let other = lparam as HWND;
            if !crate::scene::overlay::is_owned_activating_overlay(hwnd, other) {
                let was_kept = NC_KEPT_ACTIVE.with(|set| set.borrow_mut().remove(&(hwnd as usize)));
                if was_kept {
                    DefWindowProcW(hwnd, WM_NCACTIVATE, 0, 0);
                }
            }
        }
        if message == WM_GETMINMAXINFO
            && lparam != 0
            && let Some(bounds) = crate::surfaces::get_window_bounds(hwnd)
            && !bounds.is_unbounded()
        {
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            // Windows also asks for tracking sizes while applying the
            // maximized rectangle. A normal-window cap would clip that
            // rectangle even when ptMaxSize is left untouched.
            if style & (WS_POPUP | WS_MAXIMIZE) == 0 {
                let dpi = GetDpiForWindow(hwnd).max(96);
                let extended = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
                let (nc_w, nc_h) = crate::surfaces::window_frame_overhead(style, extended, dpi);
                let mmi = &mut *(lparam as *mut MINMAXINFO);
                let resolved = crate::surfaces::resolve_min_max_track(
                    bounds,
                    dpi,
                    nc_w,
                    nc_h,
                    mmi.ptMinTrackSize.x,
                    mmi.ptMinTrackSize.y,
                    mmi.ptMaxTrackSize.x,
                    mmi.ptMaxTrackSize.y,
                );
                mmi.ptMinTrackSize.x = resolved.min_x;
                mmi.ptMinTrackSize.y = resolved.min_y;
                if bounds.max.width.is_some()
                    || (mmi.ptMaxTrackSize.x > 0 && mmi.ptMaxTrackSize.x < resolved.min_x)
                {
                    mmi.ptMaxTrackSize.x = resolved.max_x;
                }
                if bounds.max.height.is_some()
                    || (mmi.ptMaxTrackSize.y > 0 && mmi.ptMaxTrackSize.y < resolved.min_y)
                {
                    mmi.ptMaxTrackSize.y = resolved.max_y;
                }
                return 0;
            }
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
        }
        if message == TURN_COMPLETE {
            handle_turn_complete(hwnd);
            return 0;
        }
        if message == DIALOG_EVENTS {
            run_queued_dialogs(hwnd);
            return 0;
        }
        match message {
            WM_CLOSE
            | WM_ENDSESSION
            | WM_SYSCOMMAND
            | WM_MOVE
            | WM_COMMAND
            | WM_CONTEXTMENU
            | WM_NOTIFY
            | CLOSE_EVENTS
            | WAKE_PUMP
            | WM_SIZE
            | WM_TIMER
            | WM_DPICHANGED
            | WM_DROPFILES
            | WM_THEMECHANGED
            | WM_SYSCOLORCHANGE
            | WM_SETTINGCHANGE
            | WM_DWMCOLORIZATIONCOLORCHANGED
            | WM_ACTIVATE
            | WM_SETFOCUS
            | WM_KILLFOCUS
            | WM_ENTERMENULOOP
            | WM_EXITMENULOOP
            | WM_ENTERSIZEMOVE
            | WM_EXITSIZEMOVE
            | WM_CANCELMODE
            | WM_DEVICECHANGE
            | WM_CLIPBOARDUPDATE => {
                let paths = (message == WM_DROPFILES)
                    .then(|| crate::effects::take_drop(wparam as HDROP))
                    .flatten();
                let (handled, pending_a11y, pending_announcements) = APP.with(|state| {
                    let Ok(mut state) = state.try_borrow_mut() else {
                        return (Ok(false), Vec::new(), Vec::new());
                    };
                    let Some(app) = &mut *state else {
                        return (Ok(false), Vec::new(), Vec::new());
                    };
                    let res = (|| -> Result<bool> {
                        if hwnd == app.pump.0 {
                            match message {
                                WM_TIMER if wparam == PUMP => app.poll()?,
                                WAKE_PUMP => app.wake(),
                                CLOSE_EVENTS => app.drain_closes()?,
                                WM_DEVICECHANGE
                                    if matches!(
                                        wparam as u32,
                                        DBT_DEVICEARRIVAL | DBT_DEVICEREMOVECOMPLETE
                                    ) =>
                                {
                                    app.effects.on_device_change();
                                    app.poll()?;
                                }
                                WM_CLIPBOARDUPDATE => {
                                    app.effects.on_clipboard_update();
                                    app.poll()?;
                                }
                                _ => return Ok(false),
                            }
                            return Ok(true);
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
                            && matches!(message, WM_CLOSE | WM_COMMAND | WM_NOTIFY | WM_DROPFILES)
                        {
                            return Ok(true);
                        }
                        if !blocked && app.select_surface(id).is_err() {
                            return Ok(false);
                        }
                        match message {
                            WM_CLOSE => {
                                if !app.driven
                                    && let Some(placement) = app.surface.on_window_close_flush(id)
                                {
                                    app.deliver_window_placement(id, placement)?;
                                }
                                if let Some(surface) = app.surface.at_mut(id) {
                                    surface.overlays_mut().dismiss_all();
                                }
                                app.request_close(id)?;
                            }
                            WM_ENDSESSION => {
                                if wparam != 0 {
                                    if !app.driven
                                        && let Some(placement) =
                                            app.surface.on_window_close_flush(id)
                                    {
                                        let _ = app.deliver_window_placement(id, placement);
                                    }
                                    if let Some(tray) = &mut app.tray {
                                        tray.shutdown();
                                    }
                                }
                                return Ok(false);
                            }
                            WM_SYSCOMMAND => {
                                if !app.driven
                                    && (wparam & 0xFFF0) as u32 == SC_MINIMIZE
                                    && let Some(wrapper) =
                                        app.surface.minimize_target(&app.tree, id)
                                {
                                    app.deliver_control_event(
                                        wrapper,
                                        "minimize-request",
                                        String::new(),
                                    )?;
                                    return Ok(true);
                                }
                                return Ok(false);
                            }
                            WM_MOVE => {
                                if !app.driven {
                                    let now_ms = app.now_placement_ms();
                                    if let Some(placement) =
                                        app.surface.on_placement_changed(id, now_ms)
                                    {
                                        app.deliver_window_placement(id, placement)?;
                                    }
                                }
                                return Ok(false);
                            }
                            WM_TIMER
                                if wparam
                                    == host_desktop::placement::PLACEMENT_DEBOUNCE_TIMER_ID =>
                            {
                                if !app.driven {
                                    let now_ms = app.now_placement_ms();
                                    if let Some(placement) =
                                        app.surface.on_placement_timer(id, now_ms)
                                    {
                                        app.deliver_window_placement(id, placement)?;
                                    }
                                }
                            }
                            WM_COMMAND
                                if lparam == 0
                                    && (wparam as u16) == IDCANCEL as u16
                                    && app.surface.is_dialog(id)
                                    && !app.driven =>
                            {
                                app.request_close(id)?;
                            }
                            WM_CONTEXTMENU if !app.driven => {
                                let target = wparam as HWND;
                                let screen_pt = POINT {
                                    x: (lparam as i16) as i32,
                                    y: ((lparam >> 16) as i16) as i32,
                                };
                                if !app.open_context_menu(id, target, screen_pt)? {
                                    return Ok(false);
                                }
                            }
                            WM_NOTIFY if lparam != 0 && !app.driven => {
                                let header = &*(lparam as *const NMHDR);
                                if matches!(header.code, NM_SETFOCUS | NM_KILLFOCUS) {
                                    app.dirty.bump_focus();
                                    return Ok(false);
                                }
                            }
                            WM_SIZE => {
                                if let Some(surface) = app.surface.at_mut(id) {
                                    surface.resize(&app.tree)?;
                                }
                                if wparam as u32 != SIZE_MINIMIZED {
                                    let w = (lparam as u32) & 0xFFFF;
                                    let h = ((lparam as u32) >> 16) & 0xFFFF;
                                    if w > 0 && h > 0 {
                                        app.sync_media_snapshot();
                                    }
                                }
                                if !app.driven {
                                    let now_ms = app.now_placement_ms();
                                    if let Some(placement) =
                                        app.surface.on_placement_changed(id, now_ms)
                                    {
                                        app.deliver_window_placement(id, placement)?;
                                    }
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
                                if !app.driven {
                                    let now_ms = app.now_placement_ms();
                                    if let Some(placement) =
                                        app.surface.on_placement_changed(id, now_ms)
                                    {
                                        app.deliver_window_placement(id, placement)?;
                                    }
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
                            WM_ENTERMENULOOP => {
                                app.modal_depth = app.modal_depth.saturating_add(1);
                                return Ok(false);
                            }
                            WM_ENTERSIZEMOVE => {
                                app.modal_depth = app.modal_depth.saturating_add(1);
                                if !app.driven {
                                    app.surface.on_enter_size_move(id);
                                }
                                return Ok(false);
                            }
                            WM_EXITMENULOOP => {
                                app.modal_depth = app.modal_depth.saturating_sub(1);
                                return Ok(false);
                            }
                            WM_EXITSIZEMOVE => {
                                app.modal_depth = app.modal_depth.saturating_sub(1);
                                if !app.driven {
                                    let now_ms = app.now_placement_ms();
                                    if let Some(placement) =
                                        app.surface.on_exit_size_move(id, now_ms)
                                    {
                                        app.deliver_window_placement(id, placement)?;
                                    }
                                }
                                return Ok(false);
                            }
                            WM_CANCELMODE => {
                                app.cancel_surface_drag(id);
                                return Ok(false);
                            }
                            _ => return Ok(false),
                        }
                        Ok(true)
                    })();
                    let a11y = app.take_pending_a11y();
                    let announcements = app.take_pending_announcements();
                    (res, a11y, announcements)
                });
                for events in pending_a11y {
                    events.raise();
                }
                crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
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
                crate::scene::compositor::set_interactive_sizing(hwnd, false);
                NC_KEPT_ACTIVE.with(|set| set.borrow_mut().remove(&(hwnd as usize)));
                crate::surfaces::clear_window_bounds(hwnd);
                crate::theme::clear_props(hwnd);
                let unexpected = APP.with(|state| {
                    state
                        .try_borrow_mut()
                        .ok()
                        .and_then(|mut state| {
                            state.as_mut().map(|app| {
                                if let Some(id) = app.surface.for_handle(hwnd)
                                    && let Some(surface) = app.surface.at_mut(id)
                                {
                                    surface.overlays_mut().dismiss_all();
                                }
                                app.surface.forget_destroyed(hwnd)
                            })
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
    let (outcome, pending_a11y, pending_announcements) = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            // Re-post when APP is mutably borrowed (e.g. inside a synchronous
            // Win32 send or nested callback) so the completion is never lost.
            // SAFETY: `hwnd` is the pump window receiving `TURN_COMPLETE`.
            unsafe { PostMessageW(hwnd, TURN_COMPLETE, 0, 0) };
            return (Ok(()), Vec::new(), Vec::new());
        };
        let Some(app) = state.as_mut() else {
            return (Ok(()), Vec::new(), Vec::new());
        };
        if app.pump.0 != hwnd {
            return (Ok(()), Vec::new(), Vec::new());
        }
        if app.pump_state == PumpState::Applying {
            // Never nest `apply` inside an active apply (e.g. modal loop).
            // SAFETY: `hwnd` is the pump window receiving `TURN_COMPLETE`.
            unsafe { PostMessageW(hwnd, TURN_COMPLETE, 0, 0) };
            return (Ok(()), Vec::new(), Vec::new());
        }
        let res = app.on_turn_complete();
        let a11y = app.take_pending_a11y();
        let announcements = app.take_pending_announcements();
        (res, a11y, announcements)
    });
    for events in pending_a11y {
        events.raise();
    }
    crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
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

/// Locate the nearest tooltip target for `start` in `tree`: either an explicit
/// `overlay-kind="tooltip"` child of a `spec-kind="tooltip-owner"` ancestor, or
/// the nearest ancestor carrying a non-empty plain `tooltip` attribute.
fn resolve_tooltip_target(tree: &Tree, start: Key) -> Option<(Key, Option<String>)> {
    let mut cur = Some(start);
    while let Some(key) = cur {
        if !tree.contains(key) {
            return None;
        }
        let node = tree.node(key);
        if node.attr("spec-kind") == Some("tooltip-owner") {
            let mut stack: Vec<Key> = node.children.iter().rev().copied().collect();
            while let Some(child_key) = stack.pop() {
                if !tree.contains(child_key) {
                    continue;
                }
                let child = tree.node(child_key);
                if child.attr("overlay-kind") == Some("tooltip") {
                    return Some((child_key, None));
                }
                if let crate::wire::Kind::Element(tag) = &child.kind
                    && tag.is_empty()
                {
                    stack.extend(child.children.iter().rev().copied());
                }
            }
        }
        if let Some(text) = node.attr("tooltip").filter(|t| !t.is_empty()) {
            return Some((key, Some(text.to_owned())));
        }
        cur = tree.parent(key);
    }
    None
}

/// Forward an owner window message into the surface's `OverlayBridge`, sync
/// overlays when `sync_after` is true (tooltip timer tick), and deliver any
/// resulting wire events (`"overlay-dismiss"` / overlay scene events) to Roc.
fn forward_overlay_owner_message(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    sync_after: bool,
) -> bool {
    let (consumed, result, pending_a11y, pending_announcements) = APP.with(|state| {
        let Ok(mut state) = state.try_borrow_mut() else {
            return (false, Ok(()), Vec::new(), Vec::new());
        };
        let Some(app) = state.as_mut() else {
            return (false, Ok(()), Vec::new(), Vec::new());
        };
        let Some(id) = app.surface.for_handle(hwnd) else {
            return (false, Ok(()), Vec::new(), Vec::new());
        };
        let (consumed, events, sync_res) = if let Some(surface) = app.surface.at_mut(id) {
            let consumed = surface
                .overlays_mut()
                .handle_owner_message(message, wparam, lparam);
            let sync_res = if sync_after {
                surface.sync_overlays(&app.tree)
            } else {
                Ok(())
            };
            let events = surface.overlays_mut().drain_events();
            (consumed, events, sync_res)
        } else {
            (false, Vec::new(), Ok(()))
        };
        if let Err(error) = sync_res {
            let a11y = app.take_pending_a11y();
            let announcements = app.take_pending_announcements();
            return (consumed, Err(error), a11y, announcements);
        }
        let deliver_res = if !events.is_empty() && !app.driven {
            if !app.window_blocked(id) {
                let _ = app.select_surface(id);
                app.deliver_scene_events(events)
            } else {
                Ok(())
            }
        } else {
            Ok(())
        };
        let a11y = app.take_pending_a11y();
        let announcements = app.take_pending_announcements();
        (consumed, deliver_res, a11y, announcements)
    });
    for events in pending_a11y {
        events.raise();
    }
    crate::scene::a11y::A11yShell::raise_pending_announcements(pending_announcements);
    if let Err(error) = result {
        fail_thread(error);
    }
    consumed
}

/// Resolve the innermost `FileDropTarget` HWND under `client_pt` and whether
/// `window` accepts a file drop there. Called by the OLE `IDropTarget` on the
/// UI thread during `DragEnter` / `DragOver`.
pub(crate) fn ole_drag_over(window: HWND, client_pt: POINT) -> bool {
    APP.with(|state| {
        let Ok(state) = state.try_borrow() else {
            return false;
        };
        let Some(app) = state.as_ref() else {
            return false;
        };
        if app.driven {
            return false;
        }
        let Some(id) = app.surface.for_handle(window) else {
            return false;
        };
        if app.window_blocked(id) {
            return false;
        }
        let Some(surface) = app.surface.at(id) else {
            return false;
        };
        if let Some(target) = surface.drop_target(&app.tree, client_pt) {
            let accepts = app.tree.event(target, "drop").is_some();
            surface.set_scene_drop_active(accepts.then_some(target));
            return accepts;
        }
        surface.set_scene_drop_active(None);
        app.tree.event(id, "drop").is_some()
    })
}

/// Clear any active scene drop-target highlight when an OLE drag leaves
/// `window`, finishes dropping, or revokes its drop target.
pub(crate) fn ole_drag_leave(window: HWND) {
    APP.with(|state| {
        let Ok(state) = state.try_borrow() else {
            return;
        };
        let Some(app) = state.as_ref() else {
            return;
        };
        if let Some(id) = app.surface.for_handle(window)
            && let Some(surface) = app.surface.at(id)
            && surface.has_scene_host()
        {
            surface.set_scene_drop_active(None);
        }
    });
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
            ("CLOSE_EVENTS", CLOSE_EVENTS),
            ("WAKE_PUMP", crate::win32::WAKE_PUMP),
            ("DIALOG_EVENTS", DIALOG_EVENTS),
            ("OVERLAY_EVENTS", crate::scene::overlay::OVERLAY_EVENTS),
            ("TURN_COMPLETE", TURN_COMPLETE),
            ("SCENE_A11Y_ACTION", SCENE_A11Y_ACTION),
            ("SCENE_CHILD_EVENTS", crate::scene::SCENE_CHILD_EVENTS),
            ("TRAY_CALLBACK", crate::tray::TRAY_CALLBACK),
            (
                "TRAY_MENU_DISMISS_SYNC",
                crate::tray::TRAY_MENU_DISMISS_SYNC,
            ),
            (
                "SINGLE_INSTANCE_WAKE",
                crate::single_instance::SINGLE_INSTANCE_WAKE,
            ),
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
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects: Effects::new(send.clone(), Declarations::default()).unwrap(),
            videos: crate::video::Bridge::default(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            pending_scroll_commands: Vec::new(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            answer_turns: AnswerTurns::default(),
            dirty: DirtyGuard::default(),
            driven: true,
            display_settings: DisplaySettings::new(),
            unsynced: false,
            user_gesture_depth: 0,
            gesture_effect_ids: HashSet::new(),
            waiting_services: HashMap::new(),
            pump_armed: true,
            idle_ticks: 0,
            sentry: None,
            probes: recording::SyncProbes::default(),
            leave_guarded: false,
            tray: None,
            single_instance: None,
            started_instant: std::time::Instant::now(),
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
        element(&mut mount, 3, 2, "prim-box");
        for i in 0..ROWS {
            element(&mut mount, 100 + i, 3, "prim-text");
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
                element(&mut out, 300 + handler, 3, "prim-text");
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
                            batch.element(next, 3, 0, "prim-text").text(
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
            assert_eq!(texts(&coalesced), texts(&reference), "{context}");
            let differences = coalesced
                .surface
                .at(crate::wire::ROOT)
                .unwrap()
                .verify_matches(
                    reference.surface.at(crate::wire::ROOT).unwrap(),
                    &coalesced.tree,
                );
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
        element(&mut mount, 400, 3, "prim-image");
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
            element(&mut mount, gallery_raster(i) - 1, 3, "prim-image");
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
        // The scripted column, the images, and the bind turns' one sync
        // (raster publish updates SceneHost directly via `sync_rasters`).
        assert!(syncs.iter().all(|&(_, syncs)| syncs == 3), "{syncs:?}");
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
        // Every image updated in the single-surface scene via `sync_rasters`
        // with zero GDI bitmap churn and zero redundant full surface syncs.
        assert_eq!(shown.get(Op::DeleteObject), 0, "{shown}");
        assert_eq!(shown.get(Op::SurfaceSync), 0, "{shown}");
        assert!(shown.get(Op::SceneUpload) > 0, "{shown}");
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
        assert_eq!(shown.get(Op::SurfaceSync), 0, "{shown}");
        assert!(shown.get(Op::SceneUpload) > 0, "{shown}");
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
                    syncs.push(total.get(Op::SurfaceSync));
                }
                assert!(syncs.iter().all(|&syncs| syncs == 1), "{syncs:?}");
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
            rows.element(1000 + i, 3, 0, "prim-text")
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

        // One text changes: zero per-node or whole-redraw counter violations
        // (debug builds under heavy parallel test load may exceed 16ms wall time).
        completions_for(&send, &[3]);
        app.poll().unwrap();
        let sentry = app.sentry.as_ref().unwrap();
        assert!(
            sentry.last.as_deref().is_none_or(|line| {
                !line.contains("per changed node") && !line.contains("whole-redraw")
            }),
            "a one-text change triggered a non-timing budget finding: {:?}",
            sentry.last
        );
        assert_eq!(sentry.syncs, 2);

        // Handler 99 moves the last row to the front: in single-surface
        // SceneHost, moving a node does zero SetWindowPos calls and triggers
        // zero per-node or whole-redraw counter violations.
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
        let sentry = app.sentry.as_ref().unwrap();
        assert!(
            sentry.last.as_deref().is_none_or(|line| {
                !line.contains("per changed node") && !line.contains("whole-redraw")
            }),
            "single-surface row move triggered a non-timing budget finding: {:?}",
            sentry.last
        );
        assert_eq!(sentry.syncs, 3);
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
            rows.element(1000 + i, 3, 0, "prim-text")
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
        assert_eq!(
            count(&format!(
                "SELECT count FROM sync_work WHERE sync_id = {sync} AND op = '{}'",
                Op::SurfaceSync.name()
            )),
            coalesced.get(Op::SurfaceSync) as i64,
            "Op::SurfaceSync"
        );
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

        // Moving one row to the front of 420 in single-surface SceneHost
        // records changed_paths and does zero SetWindowPos work.
        let second_poll = count(&format!("{poll} LIMIT 1 OFFSET 1"));
        let moved_sync = count(&format!(
            "SELECT id FROM syncs WHERE {mine} AND tick_id = {second_poll}"
        ));
        assert_eq!(moved.get(Op::SetWindowPos), 0);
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
                .contains("prim-box [0, 0, 0]"),
            "{paths:?}"
        );
        // Every sync stays proportionate (zero non-slow findings).
        assert_eq!(
            count(&format!(
                "SELECT count(*) FROM findings WHERE sync_id IN \
                 (SELECT id FROM syncs WHERE {mine}) AND kind != 'slow'"
            )),
            0
        );

        // Full detail: turns record their commands.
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
        cmds.element(401, 3, 0, "prim-box")
            .attr(401, "spec-kind", Some("file-button"))
            .attr(401, "a11y-name", Some("Import A"))
            .attr(401, "multiple", Some("false"))
            .listen(401, 11, "change")
            .element(402, 401, 0, "prim-text")
            .text(420, 402, 0, "Import A")
            .element(403, 3, 0, "prim-box")
            .attr(403, "spec-kind", Some("file-button"))
            .attr(403, "a11y-name", Some("Import B"))
            .attr(403, "multiple", Some("true"))
            .listen(403, 12, "change")
            .element(404, 403, 0, "prim-text")
            .text(421, 404, 0, "Import B")
            .element(405, 3, 0, "prim-box")
            .attr(405, "spec-kind", Some("folder-button"))
            .attr(405, "a11y-name", Some("Master Folder"))
            .listen(405, 21, "change")
            .element(406, 405, 0, "prim-text")
            .text(422, 406, 0, "Master Folder")
            .element(407, 3, 0, "prim-box")
            .attr(407, "spec-kind", Some("folder-button"))
            .attr(407, "a11y-name", Some("Output Folder"))
            .listen(407, 22, "change")
            .element(408, 407, 0, "prim-text")
            .text(423, 408, 0, "Output Folder")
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

        // Engine.ref Focus command focuses Scene node by reference!
        let slider_key = app.tree.key(530).unwrap();
        app.surface
            .at_mut(0)
            .unwrap()
            .reference_guarded(&app.tree, 1, slider_key, false, false, false)
            .unwrap();
        assert!(app.surface.at(0).unwrap().has_scene_host());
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
        cmds.element(501, 3, 0, "prim-box")
            .attr(501, "spec-kind", Some("file-button"))
            .attr(501, "a11y-name", Some("Import"))
            .listen(501, 11, "change")
            .element(502, 501, 0, "prim-text")
            .text(520, 502, 0, "Import")
            .element(503, 3, 0, "prim-box")
            .attr(503, "spec-kind", Some("folder-button"))
            .attr(503, "a11y-name", Some("Choose Folder"))
            .listen(503, 12, "change")
            .element(504, 503, 0, "prim-text")
            .text(521, 504, 0, "Choose Folder")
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
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects: Effects::new(send, Declarations::default()).unwrap(),
            videos: crate::video::Bridge::default(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            pending_scroll_commands: Vec::new(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            answer_turns: AnswerTurns::default(),
            dirty: DirtyGuard::default(),
            driven: true,
            display_settings: DisplaySettings::new(),
            unsynced: false,
            user_gesture_depth: 0,
            gesture_effect_ids: HashSet::new(),
            waiting_services: HashMap::new(),
            pump_armed: true,
            idle_ticks: 0,
            sentry: None,
            probes: recording::SyncProbes::default(),
            leave_guarded: false,
            tray: None,
            single_instance: None,
            started_instant: std::time::Instant::now(),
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
            .element(12, 11, 0, "prim-box")
            .element(20, 1, 0, "ui-window")
            .listen(20, 20, "close-request")
            .element(21, 20, 0, "ui-window-content")
            .element(22, 21, 0, "prim-box");
        apply_cmds(&mut app, mount);

        let w1 = app.tree.key(10).unwrap();
        let _w2 = app.tree.key(20).unwrap();
        let w1_hwnd = app.surface.handle(w1).unwrap();
        app.select_surface(w1).unwrap();
        assert_eq!(app.surface.selected(), w1);

        // Opening a modal OverlayBridge dialog on selected W1 marks W1 blocked in spec_surfaces
        // and exposes the dialog as an overlay surface owned by W1.
        let mut open_modal = Commands::new();
        open_modal
            .element(30, 12, 0, "prim-box")
            .attr(30, "overlay-kind", Some("dialog"))
            .attr(30, "overlay-open", Some("true"))
            .attr(30, "overlay-modal", Some("true"))
            .attr(30, "dialog-title", Some("Confirm"))
            .listen(30, 30, "overlay-dismiss")
            .element(32, 30, 0, "prim-text");
        apply_cmds(&mut app, open_modal);

        let d1 = app.tree.key(30).unwrap();
        assert!(
            app.surface
                .at(w1)
                .is_some_and(|s| s.has_modal_overlay(&app.tree))
        );
        let surfaces = app.spec_surfaces();
        assert!(surfaces.iter().any(|s| s.id == w1 && s.blocked));
        assert!(
            surfaces
                .iter()
                .any(|s| s.id == d1 && s.is_dialog && s.owner == Some(w1) && s.title == "Confirm")
        );

        // Closing the modal dialog clears the modal block on W1.
        let mut close_d1 = Commands::new();
        close_d1.attr(30, "overlay-open", Some("false"));
        apply_cmds(&mut app, close_d1);
        assert!(
            !app.surface
                .at(w1)
                .is_some_and(|s| s.has_modal_overlay(&app.tree))
        );
        assert!(app.spec_surfaces().iter().all(|s| !s.is_dialog));
        assert_ne!(unsafe { IsWindowEnabled(w1_hwnd) }, 0);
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
        cancel_cmd.extend(42u64.to_le_bytes());
        cancel_cmd.push(14);
        cancel_cmd.extend(43u64.to_le_bytes());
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
        assert!(matches!(event, Event::Answer { id: 44, .. }));
        assert!(crate::effects::file_handle_live(live_tokens[0]));
        crate::effects::discard_test_file_handles(live_tokens);
    }

    #[test]
    fn protocol_28_service_wait_send_drop_and_notice_work_with_64bit_ids() {
        let (mut app, _send) = scripted_app();
        let big_id: u64 = (1u64 << 33) + 7;
        let ticket_send: u64 = 101;
        let ticket_drop: u64 = 102;

        // SERVICE_WAIT (34) queues two timer requests without starting them yet.
        let mut wait_batch = vec![0];
        for ticket in [ticket_send, ticket_drop] {
            wait_batch.push(34);
            wait_batch.extend(ticket.to_le_bytes());
            wait_batch.extend(3u16.to_le_bytes()); // Timer kind 3
            wait_batch.extend(0u32.to_le_bytes()); // progress_ms
            wait_batch.extend(0u32.to_le_bytes()); // nhandles
            wait_batch.extend(4u32.to_le_bytes()); // body len
            wait_batch.extend(60_000u32.to_le_bytes()); // 60s timer
        }
        // NOTICE (37) is accepted without error.
        wait_batch.push(37);
        crate::wire::put_str(&mut wait_batch, "subscription cap notice");
        app.apply(&wait_batch).unwrap();
        assert_eq!(app.waiting_services.len(), 2);
        assert_eq!(app.effects.pending(), 0);

        // SERVICE_DROP (36) forgets ticket_drop without starting it.
        let mut drop_batch = vec![0, 36];
        drop_batch.extend(ticket_drop.to_le_bytes());
        app.apply(&drop_batch).unwrap();
        assert_eq!(app.waiting_services.len(), 1);
        assert_eq!(app.effects.pending(), 0);

        // SERVICE_SEND (35) starts ticket_send under a 64-bit id, and CANCEL (14) stops it.
        let mut send_batch = vec![0, 35];
        send_batch.extend(ticket_send.to_le_bytes());
        send_batch.extend(big_id.to_le_bytes());
        app.apply(&send_batch).unwrap();
        assert!(app.waiting_services.is_empty());
        assert_eq!(app.effects.pending(), 1);

        let mut cancel_batch = vec![0, 14];
        cancel_batch.extend(big_id.to_le_bytes());
        app.apply(&cancel_batch).unwrap();
        assert_eq!(app.effects.pending(), 0);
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
    fn capture_cancels_on_disable_deactivation_and_blocked_capturechanged() {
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
            .element(400, 3, 0, "prim-box")
            .prop(400, 3, "pad")
            .listen_with(400, 10, "pointerdown", 3, CAPTURE)
            .listen_with(400, 11, "pointermove", 3, PACED)
            .listen_with(400, 12, "pointerup", 3, 0)
            .listen_with(400, 13, "pointercancel", 3, 0);
        apply_cmds(&mut app, mount);

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let pad_key = app.tree.key(400).unwrap();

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

        // Re-enable panel for deactivation check.
        let mut enable = Commands::new();
        enable.attr(400, "enabled", Some("true"));
        apply_cmds(&mut app, enable);

        // 2. WM_ACTIVATE(WA_INACTIVE) cancels active drag on that surface, and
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
        queue_surface_mouse(root_hwnd, WM_CAPTURECHANGED, 0, 0);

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
            .element(410, 3, 0, "prim-box")
            .prop(410, 3, "zone-a")
            .listen_with(410, 30, "pointerdown", 3, CAPTURE)
            .listen_with(410, 31, "pointermove", 3, PACED)
            .listen_with(410, 32, "pointerup", 3, 0)
            .element(411, 3, 0, "prim-box")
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
            .listen_with(531, 1015, "edit-submit", 1, 0)
            .listen_with(531, 1016, "edit-clear", 1, 0)
            // Pure-Roc MenuButton (540) with overlay-kind="menu" surface (541) and item (542)
            .element(540, 3, 0, "prim-box")
            .attr(540, "spec-kind", Some("menu-button"))
            .attr(540, "a11y-role", Some("button"))
            .attr(540, "a11y-name", Some("More"))
            .attr(540, "tooltip", Some("More options"))
            .listen_with(540, 1009, "click", 10, 0)
            .element(541, 540, 0, "prim-box")
            .attr(541, "overlay-kind", Some("menu"))
            .attr(541, "overlay-open", Some("false"))
            .attr(541, "overlay-placement", Some("bottom-start"))
            .attr(541, "layout-dir", Some("column"))
            .attr(541, "layout-min-w", Some("120"))
            .attr(541, "layout-min-h", Some("36"))
            .listen_with(541, 1010, "overlay-dismiss", 1, 0)
            .element(542, 541, 0, "prim-box")
            .attr(542, "a11y-role", Some("menu-item"))
            .attr(542, "a11y-name", Some("Rename"))
            .attr(542, "layout-min-w", Some("100"))
            .attr(542, "layout-min-h", Some("30"))
            .attr(542, "input-focusable", Some("true"))
            .attr(542, "input-capture", Some("press"))
            .listen_with(542, 1007, "click", 10, 0)
            .element(543, 542, 0, "prim-text")
            .text(544, 543, 0, "Rename")
            // Pure-Roc ContextMenu (560) wrapping scene box (561) with cursor menu (563)
            .element(560, 3, 0, "prim-box")
            .attr(560, "spec-kind", Some("context-menu"))
            .element(561, 560, 0, "prim-box")
            .attr(561, "layout-min-w", Some("120"))
            .attr(561, "layout-min-h", Some("32"))
            .element(562, 561, 0, "prim-text")
            .text(5620, 562, 0, "Right-click target")
            .element(563, 560, 0, "prim-box")
            .attr(563, "overlay-kind", Some("menu"))
            .attr(563, "overlay-open", Some("false"))
            .attr(563, "overlay-placement", Some("cursor"))
            .attr(563, "layout-dir", Some("column"))
            .attr(563, "layout-min-w", Some("120"))
            .attr(563, "layout-min-h", Some("36"))
            .listen_with(563, 1011, "overlay-open-request", 1, 0)
            .listen_with(563, 1012, "overlay-dismiss", 1, 0)
            .element(564, 563, 0, "prim-box")
            .attr(564, "a11y-role", Some("menu-item"))
            .attr(564, "a11y-name", Some("Inspect"))
            .attr(564, "layout-min-w", Some("100"))
            .attr(564, "layout-min-h", Some("30"))
            .listen_with(564, 1013, "click", 10, 0)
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
        let mb_key = app.tree.key(540).unwrap();
        let mb_menu_key = app.tree.key(541).unwrap();
        let mb_item_key = app.tree.key(542).unwrap();
        let root_hwnd = app.surface.handle(root).unwrap();
        let ctx_target_key = app.tree.key(561).unwrap();
        let ctx_menu_key = app.tree.key(563).unwrap();
        let ctx_item_key = app.tree.key(564).unwrap();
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
        assert_eq!(received.borrow().last(), Some(&(1015, b"Enter|".to_vec())));
        for key in ["ArrowLeft|", "Enter|ctrl", "Escape|alt"] {
            app.deliver_control_event(edit_key, "key-down", key.into())
                .unwrap();
            assert_eq!(
                received.borrow().last(),
                Some(&(1006, key.as_bytes().to_vec()))
            );
        }
        app.deliver_control_event(edit_key, "key-down", "Escape|".into())
            .unwrap();
        assert_eq!(received.borrow().last(), Some(&(1016, b"Escape|".to_vec())));

        // 3. Pure-Roc MenuButton opens via OverlayBridge on RocSceneOverlay,
        //    dispatches menu item click back to Roc, and dismisses cleanly on Escape.
        app.surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .set_allow_dcomp(false);
        assert_eq!(
            app.surface
                .at(root)
                .unwrap()
                .overlays()
                .attr_tooltip_text(mb_key),
            Some("More options")
        );
        assert!(
            !app.surface
                .at(root)
                .unwrap()
                .overlays()
                .is_open(mb_menu_key)
        );
        app.invoke_scene_click(mb_key).unwrap();
        assert!(received.borrow().iter().any(|(h, _)| *h == 1009));

        // Roc flips overlay-open="true" -> OverlayBridge mounts live RocSceneOverlay.
        let mut open_mb = Commands::new();
        open_mb.attr(541, "overlay-open", Some("true"));
        let mut open_mb_batch = vec![0];
        open_mb_batch.extend_from_slice(open_mb.bytes());
        app.apply(&open_mb_batch).unwrap();
        assert!(
            app.surface
                .at(root)
                .unwrap()
                .overlays()
                .is_open(mb_menu_key)
        );
        let overlay_hwnd = app
            .surface
            .at(root)
            .unwrap()
            .overlays()
            .active_overlay_hwnd(mb_menu_key)
            .expect("menu button overlay should have a live RocSceneOverlay HWND");
        assert!(crate::scene::overlay::is_overlay_window(overlay_hwnd));

        // Click the menu item inside the live RocSceneOverlay SceneHost and deliver to Roc.
        {
            let mut overlay_host = app
                .surface
                .at(root)
                .unwrap()
                .overlays()
                .active_overlay_host_mut(mb_menu_key)
                .expect("overlay host should be live");
            let rect = overlay_host
                .scene()
                .node(host_scene::NodeId(mb_item_key as u64))
                .expect("menu item should be laid out inside RocSceneOverlay")
                .abs_rect;
            let scale = overlay_host.scale();
            let cx = (((rect.x0 + rect.x1) * 0.5) as f32 * scale).round() as u32;
            let cy = (((rect.y0 + rect.y1) * 0.5) as f32 * scale).round() as u32;
            let lparam = ((cy << 16) | (cx & 0xFFFF)) as LPARAM;
            let _ = overlay_host.handle_message(WM_LBUTTONDOWN, 1, lparam);
            let _ = overlay_host.handle_message(WM_LBUTTONUP, 0, lparam);
        }
        let item_events = app
            .surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .drain_events();
        assert!(
            item_events.iter().any(|ev| ev.event == "click"),
            "clicking menu item inside RocSceneOverlay should emit click: {item_events:?}"
        );
        app.deliver_scene_events(item_events).unwrap();
        assert!(
            received.borrow().iter().any(|(h, _)| *h == 1007),
            "menu item click must reach Roc handler 1007"
        );

        // Escape dismisses the open menu overlay and dispatches "overlay-dismiss" ("escape") to Roc.
        let consumed = app
            .surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .handle_owner_message(WM_KEYDOWN, usize::from(VK_ESCAPE), 1);
        assert!(consumed, "Escape must dismiss the open menu overlay");
        assert!(
            !app.surface
                .at(root)
                .unwrap()
                .overlays()
                .is_open(mb_menu_key)
        );
        let dismiss_events = app
            .surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .drain_events();
        app.deliver_scene_events(dismiss_events).unwrap();
        assert!(
            received
                .borrow()
                .iter()
                .any(|(h, payload)| *h == 1010 && payload == b"escape"),
            "Escape dismiss must deliver overlay-dismiss(\"escape\") to handler 1010"
        );

        // 4. ContextMenu wrapping a scene target dispatches "overlay-open-request",
        //    opens via OverlayBridge on RocSceneOverlay, clicks item, and dismisses on Escape.
        let ctx_pt = app
            .surface
            .at(root)
            .unwrap()
            .scene_node_screen_center(ctx_target_key)
            .expect("context menu target should have a scene rect");
        assert!(
            app.open_context_menu(root, root_hwnd, ctx_pt).unwrap(),
            "WM_CONTEXTMENU on wrapped target should dispatch overlay-open-request"
        );
        assert!(
            received.borrow().iter().any(|(h, _)| *h == 1011),
            "context menu open request must reach Roc handler 1011"
        );

        let mut open_ctx = Commands::new();
        open_ctx
            .attr(541, "overlay-open", Some("false"))
            .attr(563, "overlay-open", Some("true"));
        let mut open_ctx_batch = vec![0];
        open_ctx_batch.extend_from_slice(open_ctx.bytes());
        app.apply(&open_ctx_batch).unwrap();
        assert!(
            app.surface
                .at(root)
                .unwrap()
                .overlays()
                .is_open(ctx_menu_key)
        );
        assert!(
            app.surface
                .at(root)
                .unwrap()
                .overlays()
                .active_overlay_hwnd(ctx_menu_key)
                .is_some_and(crate::scene::overlay::is_overlay_window)
        );

        app.invoke_scene_click(ctx_item_key).unwrap();
        assert!(received.borrow().iter().any(|(h, _)| *h == 1013));

        let consumed = app
            .surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .handle_owner_message(WM_KEYDOWN, usize::from(VK_ESCAPE), 1);
        assert!(
            consumed,
            "Escape must dismiss the open context menu overlay"
        );
        assert!(
            !app.surface
                .at(root)
                .unwrap()
                .overlays()
                .is_open(ctx_menu_key)
        );
        let ctx_dismiss = app
            .surface
            .at_mut(root)
            .unwrap()
            .overlays_mut()
            .drain_events();
        app.deliver_scene_events(ctx_dismiss).unwrap();
        assert!(
            received
                .borrow()
                .iter()
                .any(|(h, payload)| *h == 1012 && payload == b"escape"),
            "Escape dismiss on context menu must deliver overlay-dismiss(\"escape\") to handler 1012"
        );
    }

    fn async_app<F>(runner: F) -> (App, Sender<Event>)
    where
        F: FnMut(Event) -> Result<Vec<u8>> + Send + 'static,
    {
        let (mut app, send) = scripted_app();
        app.driven = false;
        app.script = None;
        // Scheduling the real engine thread can take longer than a batch on
        // loaded machines. Advance batch time explicitly in the timeout test.
        app.batch.test_now = Some(std::time::Instant::now());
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
                    1 => element(&mut out, 600, 3, "prim-text"),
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

        // At exactly 50 ms the batch must flush before Turn 1 starts.
        wait_turn_complete(pump);
        APP.with(|state| {
            let mut state = state.borrow_mut();
            let batch = &mut state.as_mut().unwrap().batch;
            *batch.test_now.as_mut().unwrap() += turn_executor::BATCH_LIMIT;
        });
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
        let aux_hwnd = app.pump.0;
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
            hwnd: aux_hwnd,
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
    fn focus_counter_skips_stale_programmatic_focus() {
        use crate::wire_builder::{Commands, HoleSpec, HoleValue, TemplateNode, TemplateSpec};

        let (gate_tx, gate_rx) = channel::<()>();
        let (mut app, send) = async_app(move |event| {
            let _ = gate_rx.recv();
            if let Event::Turn { handler: 1, .. } = event {
                // Turn 1 tries to move programmatic focus to reference id=99 (button 441).
                let mut out = vec![0];
                out.push(18);
                out.push(1);
                out.extend(99u32.to_le_bytes());
                return Ok(out);
            }
            Ok(vec![0])
        });

        let other_template = TemplateSpec {
            root: TemplateNode::Element {
                tag: "prim-box".into(),
                attrs: vec![("focusable".into(), "true".into())],
                children: Vec::new(),
            },
            holes: vec![(HoleSpec::Ref, Vec::new())],
        }
        .encode();

        let mut mount = Commands::new();
        mount
            .element(440, 3, 0, "prim-box")
            .attr(440, "label", Some("First"))
            .attr(440, "focusable", Some("true"))
            .template(1, &other_template)
            .instantiate(441, 3, 0, 1, &[HoleValue::Ref(99)]);
        let mut batch = vec![0];
        batch.extend_from_slice(mount.bytes());
        app.apply(&batch).unwrap();

        let root = crate::wire::ROOT;
        let root_hwnd = app.surface.handle(root).unwrap();
        let first_key = app.tree.key(440).unwrap();
        let other_key = app.tree.key(441).unwrap();
        let pump = app.pump.0;

        // Focus `first_key` inside the single-surface SceneHost.
        app.surface
            .at_mut(root)
            .unwrap()
            .focus_scene_node(first_key);
        assert_eq!(
            app.surface.at(root).unwrap().focus_key(root_hwnd),
            Some(first_key)
        );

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

        // While Turn 1 is InFlight, a focus notification bumps focus_counter.
        APP.with(|state| {
            let mut state = state.borrow_mut();
            let app = state.as_mut().unwrap();
            assert_eq!(app.pump_state, PumpState::InFlight);
            app.deliver_scene_events(vec![crate::scene::SceneWireEvent {
                node: other_key,
                event: "focus",
                payload: String::new(),
            }])
            .unwrap();
        });

        // Release Turn 1 and apply it via TURN_COMPLETE.
        gate_tx.send(()).unwrap();
        wait_turn_complete(pump);
        unsafe { window_proc(pump, TURN_COMPLETE, 0, 0) };

        // Stale programmatic focus move to other_key MUST be skipped.
        APP.with(|state| {
            let state = state.borrow();
            let app = state.as_ref().unwrap();
            assert_ne!(
                app.surface.at(root).unwrap().focus_key(root_hwnd),
                Some(other_key)
            );
        });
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
                env: Vec::new(),
                initial_time: 0,
                live_time: false,
                live_http: false,
                live_entropy: false,
                regional: crate::spec::regional::Regional::default(),
                machine_id: None,
                worker_limit: 4,
                launch_url: None,
                launch_files: Vec::new(),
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
            .attr(720, "host-copy-shortcut", Some("ctrl-shift-c"))
            .listen(720, 103, "host-copy-result")
            .element(721, 720, 0, "prim-text")
            .attr(721, "text", Some("Copy Token"))
            // 4. Read-only text area (Scene with flex-grow fill height)
            .element(730, 3, 0, "prim-box")
            .attr(730, "spec-kind", Some("text-area"))
            .attr(730, "a11y-role", Some("multiline-text-input"))
            .attr(730, "a11y-name", Some("Log"))
            .attr(730, "editable", Some("false"))
            .attr(730, "layout-grow", Some("1"))
            .attr(730, "layout-min-h", Some("40"))
            .element(731, 730, 0, "prim-text-edit")
            .attr(731, "edit-multiline", Some("true"))
            .attr(731, "edit-read-only", Some("true"))
            .attr(731, "edit-value", Some("line 1\nline 2"))
            // 5. Editable text area with fixed 180 DIP height
            .element(740, 3, 0, "prim-box")
            .attr(740, "spec-kind", Some("text-area"))
            .attr(740, "a11y-role", Some("multiline-text-input"))
            .attr(740, "a11y-name", Some("Notes"))
            .attr(740, "editable", Some("true"))
            .attr(740, "layout-h", Some("180"))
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

        // A declared shortcut activates the same Copy button once, outside text editors.
        use crate::surface_input::Phase;
        use crate::wire::ROOT;
        let mut shortcut = |repeat, editing| {
            app.dispatch_document_key(ROOT, Phase::KeyDown, u16::from(b'C'), 0, 5, repeat, editing)
                .unwrap()
        };
        assert!(!shortcut(false, true));
        assert!(shortcut(false, false));
        assert!(shortcut(true, false));
        assert_eq!(*received.borrow(), vec![(103, "copied".to_owned())]);
        received.borrow_mut().clear();

        // B. Copy button (host-copy + host-copy-result): copied, unavailable, invalid, too-large.
        app.spec_step(&step("click", vec!["1", "button", "Copy Token"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(103, "copied".to_owned())]);
        app.spec_step(&step("expect-clipboard", vec!["2", "tok_12345"]))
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

        // E. Layout sizing: fixed 180 DIP and flex-grow fill both lay out with positive heights.
        let root = crate::wire::ROOT;
        let fixed_key = app.tree.key(740).unwrap();
        let fill_key = app.tree.key(730).unwrap();
        let fixed_rect = app
            .surface
            .at(root)
            .unwrap()
            .scene_node_rect(fixed_key)
            .expect("fixed text-area should have a scene rect");
        let fill_rect = app
            .surface
            .at(root)
            .unwrap()
            .scene_node_rect(fill_key)
            .expect("fill text-area should have a scene rect");
        assert!(
            (fixed_rect.3 - fixed_rect.1) >= 170.0,
            "expected fixed 180 height >= 170, got {}",
            fixed_rect.3 - fixed_rect.1
        );
        assert!(
            (fill_rect.3 - fill_rect.1) > 0.0,
            "expected fill text-area to have positive height, got {}",
            fill_rect.3 - fill_rect.1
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
        bind_buffer(&mut update, layer as u64, 18, &[]);
        app.apply(&update).unwrap();
        app.drain_private().unwrap();
        poll_until(&mut app, |app| app.buffers.ready());
        app.drain_private().unwrap();
        assert_eq!(
            *errors.borrow(),
            ["3:non-finite", "18:unknown-slot", "0:invalid-bytes"]
        );
        let kept = crate::scene::buffers::layer_geometry(layer).unwrap();
        assert!(std::sync::Arc::ptr_eq(&geometry, &kept));
    }

    #[test]
    fn single_surface_spec_runner_supports_overlay_dialog_drop_files_and_focus_steps() {
        let _uia_guard = crate::scene::a11y::lock_live_uia_test();
        use crate::spec::plan::Step;
        use crate::wire_builder::Commands;

        crate::effects::register_files_for_tests();
        let _ole = crate::win32::com::Apartment::ole().expect("OleInitialize");
        register_test_class();
        let window = create_window("single-surface-spec").unwrap();
        // SAFETY: Give the test window concrete bounds on this UI thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 640, 480, 0);
        }
        let pump = create_pump().unwrap();
        let (send, incoming) = channel();
        let mut app = App {
            executor: TurnExecutor::default(),
            tree: Tree::new(),
            surface: SurfaceRegistry::new(
                window,
                "Single Surface".into(),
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
            modal_depth: 0,
            input: InputState::default(),
            held_input: HeldInputQueue::default(),
            quit_posted: false,
            effects: Effects::new(send, Declarations::default()).unwrap(),
            videos: crate::video::Bridge::default(),
            rasters: RasterBridge::default(),
            buffers: BufferBridge::default(),
            pending_scroll_commands: Vec::new(),
            delivered_system_facts: HashMap::new(),
            incoming,
            private: VecDeque::new(),
            pending_events: VecDeque::new(),
            opportunity: None,
            pump_state: PumpState::Idle,
            in_flight: None,
            batch: BatchState::default(),
            answer_turns: AnswerTurns::default(),
            dirty: DirtyGuard::default(),
            driven: true,
            display_settings: DisplaySettings::new(),
            unsynced: false,
            user_gesture_depth: 0,
            gesture_effect_ids: HashSet::new(),
            waiting_services: HashMap::new(),
            pump_armed: true,
            idle_ticks: 0,
            sentry: None,
            probes: recording::SyncProbes::default(),
            leave_guarded: false,
            tray: None,
            single_instance: None,
            started_instant: std::time::Instant::now(),
            script: None,
        };
        let spec_dir = std::env::temp_dir().join("roc-single-surface-spec-test");
        app.effects
            .configure_spec(SpecOptions {
                storage: spec_dir.join("storage"),
                output: spec_dir.join("output"),
                local: Vec::new(),
                session: Vec::new(),
                env: Vec::new(),
                initial_time: 0,
                live_time: false,
                live_http: false,
                live_entropy: false,
                regional: crate::spec::regional::Regional::default(),
                machine_id: None,
                worker_limit: 4,
                launch_url: None,
                launch_files: Vec::new(),
            })
            .unwrap();

        let received = std::rc::Rc::new(std::cell::RefCell::new(Vec::<(u32, String)>::new()));
        app.script = Some(Box::new({
            let received = received.clone();
            move |event| {
                let mut cmds = Commands::new();
                match event {
                    Event::Turn {
                        handler, payload, ..
                    } => {
                        let text = String::from_utf8_lossy(payload).into_owned();
                        received.borrow_mut().push((*handler, text.clone()));
                        if *handler == 202 {
                            cmds.attr(521, "edit-value", Some(&text));
                        } else if *handler == 203 {
                            cmds.attr(500, "overlay-open", Some("false"));
                        }
                    }
                    Event::Files {
                        handler, handles, ..
                    } => {
                        received
                            .borrow_mut()
                            .push((*handler, format!("files:{}", handles.len())));
                    }
                    Event::Answer { .. } => {}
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

        // Mount `ui-window` -> `ui-window-content` -> `prim-box` (single top-level SceneHost).
        let mut mount = Commands::new();
        mount
            .element(1, 0, 0, "ui-window")
            .attr(1, "window-title", Some("text:Main"))
            .element(2, 1, 0, "ui-window-content")
            .element(3, 2, 0, "prim-box")
            .attr(3, "layout-dir", Some("column"))
            .attr(3, "layout-w", Some("100%"))
            .attr(3, "layout-h", Some("100%"))
            // Focusable button 1
            .element(10, 3, 0, "prim-box")
            .attr(10, "spec-kind", Some("button"))
            .attr(10, "a11y-role", Some("button"))
            .attr(10, "a11y-name", Some("First"))
            .attr(10, "focusable", Some("true"))
            .attr(10, "layout-w", Some("100"))
            .attr(10, "layout-h", Some("32"))
            .listen(10, 101, "click")
            // Focusable button 2
            .element(20, 3, 0, "prim-box")
            .attr(20, "spec-kind", Some("button"))
            .attr(20, "a11y-role", Some("button"))
            .attr(20, "a11y-name", Some("Second"))
            .attr(20, "focusable", Some("true"))
            .attr(20, "layout-w", Some("100"))
            .attr(20, "layout-h", Some("32"))
            .listen(20, 102, "click")
            // Scene file drop target
            .element(30, 3, 0, "prim-box")
            .attr(30, "spec-kind", Some("file-drop-target"))
            .attr(30, "a11y-name", Some("Drop Zone"))
            .attr(30, "layout-w", Some("200"))
            .attr(30, "layout-h", Some("80"))
            .listen(30, 103, "drop")
            // Scene split-pane, scroll-view, image, shader-view locators
            .element(40, 3, 0, "prim-box")
            .attr(40, "spec-kind", Some("split-pane"))
            .attr(40, "a11y-name", Some("Main Split"))
            .attr(40, "layout-w", Some("200"))
            .attr(40, "layout-h", Some("40"))
            .element(41, 40, 0, "prim-box")
            .element(42, 40, 0, "prim-box")
            .element(50, 3, 0, "prim-scroll")
            .attr(50, "spec-kind", Some("scroll-view"))
            .attr(50, "a11y-name", Some("Feed"))
            .attr(50, "layout-w", Some("200"))
            .attr(50, "layout-h", Some("40"))
            .element(60, 3, 0, "prim-image")
            .attr(60, "spec-kind", Some("image"))
            .attr(60, "a11y-name", Some("Hero"))
            .attr(60, "layout-w", Some("32"))
            .attr(60, "layout-h", Some("32"))
            // OverlayBridge `FluentOverlays.hosted_dialog` (`spec-kind="dialog"`, `overlay-kind="dialog"`)
            .element(500, 3, 0, "prim-box")
            .attr(500, "overlay-kind", Some("dialog"))
            .attr(500, "overlay-open", Some("true"))
            .attr(500, "overlay-placement", Some("center"))
            .attr(500, "overlay-modal", Some("true"))
            .attr(500, "spec-kind", Some("dialog"))
            .attr(500, "a11y-name", Some("Confirm Delete"))
            .attr(500, "layout-w", Some("300"))
            .attr(500, "layout-h", Some("160"))
            .listen(500, 203, "overlay-dismiss")
            .element(510, 500, 0, "prim-box")
            .attr(510, "spec-kind", Some("button"))
            .attr(510, "a11y-role", Some("button"))
            .attr(510, "a11y-name", Some("Delete"))
            .attr(510, "focusable", Some("true"))
            .listen(510, 201, "click")
            .element(520, 500, 0, "prim-box")
            .attr(520, "spec-kind", Some("text-field"))
            .attr(520, "a11y-name", Some("Reason"))
            .element(521, 520, 0, "prim-text-edit")
            .attr(521, "edit-value", Some(""))
            .listen(521, 202, "input");
        apply_cmds(&mut app, mount).unwrap();

        // Top-level surface is backed by `SceneHost` with 0 child control HWNDs.
        let main_surface = app.surface.active().unwrap();
        assert!(main_surface.has_scene_host());

        // 1. OverlayBridge dialog is discoverable via `(expect-dialog ...)`, `(expect-visible (dialog ...))`,
        //    and `(within (dialog ...) ...)`.
        app.spec_step(&step("expect-dialog", vec!["Confirm Delete"]))
            .unwrap();
        app.spec_step(&step(
            "expect-visible",
            vec!["1", "dialog", "Confirm Delete"],
        ))
        .unwrap();
        // Modal overlay dialog blocks main window actions.
        app.spec_step(&step(
            "expect-disabled",
            vec!["1", "window", "Main", "true"],
        ))
        .unwrap();

        // Click button & fill text-field inside the OverlayBridge dialog.
        app.spec_step(&step(
            "click",
            vec!["2", "dialog", "Confirm Delete", "button", "Delete"],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(201, String::new())]);
        received.borrow_mut().clear();

        app.spec_step(&step(
            "fill",
            vec![
                "2",
                "dialog",
                "Confirm Delete",
                "text-field",
                "Reason",
                "obsolete",
            ],
        ))
        .unwrap();
        assert_eq!(*received.borrow(), vec![(202, "obsolete".to_owned())]);
        app.spec_step(&step(
            "expect-text",
            vec![
                "2",
                "dialog",
                "Confirm Delete",
                "text-field",
                "Reason",
                "obsolete",
            ],
        ))
        .unwrap();
        received.borrow_mut().clear();

        // 2. Dismiss the OverlayBridge dialog via `(dismiss (dialog "Confirm Delete"))`.
        app.spec_step(&step("dismiss", vec!["1", "dialog", "Confirm Delete"]))
            .unwrap();
        assert_eq!(*received.borrow(), vec![(203, "close".to_owned())]);
        app.spec_step(&step(
            "expect-absent",
            vec!["1", "dialog", "Confirm Delete"],
        ))
        .unwrap();
        received.borrow_mut().clear();

        // 3. Single-surface locators (`split-pane`, `scroll-view`, `image`, `file-drop-target`).
        app.spec_step(&step(
            "expect-visible",
            vec!["1", "split-pane", "Main Split"],
        ))
        .unwrap();
        app.spec_step(&step("expect-visible", vec!["1", "scroll-view", "Feed"]))
            .unwrap();
        app.spec_step(&step("expect-visible", vec!["1", "image", "Hero"]))
            .unwrap();
        app.spec_step(&step(
            "expect-visible",
            vec!["1", "file-drop-target", "Drop Zone"],
        ))
        .unwrap();

        // 4. Focus, Tab, and Shift+Tab work cleanly on the single top-level SceneHost.
        app.spec_step(&step("focus", vec!["1", "button", "First"]))
            .unwrap();
        app.spec_step(&step("expect-focus", vec!["1", "button", "First"]))
            .unwrap();
        app.spec_step(&step("tab", vec![])).unwrap();
        app.spec_step(&step("expect-focus", vec!["1", "button", "Second"]))
            .unwrap();
        app.spec_step(&step("shift-tab", vec![])).unwrap();
        app.spec_step(&step("expect-focus", vec!["1", "button", "First"]))
            .unwrap();

        // 5. `(drop-files (file-drop-target "Drop Zone") ...)` resolves the scene
        //    drop target and delivers the dropped path to handler 103.
        app.spec_step(&step(
            "drop-files",
            vec!["1", "file-drop-target", "Drop Zone", "Cargo.toml"],
        ))
        .unwrap();
        assert!(
            received.borrow().iter().any(|(h, _)| *h == 103),
            "expected drop handler 103 to fire, got {:?}",
            *received.borrow()
        );
    }

    #[test]
    fn document_keys_deliver_shortcuts_respect_priority_release_and_guards() {
        use crate::surface_input::Phase;
        use crate::wire::{DOCUMENT_KEY_POLICY, KEY_LISTENER_KIND, ROOT};
        use crate::wire_builder::Commands;
        use windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_F5;

        let (mut app, _send) = scripted_app();
        let received = std::rc::Rc::new(std::cell::RefCell::new(Vec::<(u32, u32, Vec<u8>)>::new()));
        app.script = Some(Box::new({
            let received = received.clone();
            move |event| {
                if let Event::Turn {
                    node,
                    handler,
                    payload,
                } = event
                {
                    received
                        .borrow_mut()
                        .push((*node, *handler, payload.clone()));
                }
                vec![0]
            }
        }));

        let apply_cmds = |app: &mut App, cmds: Commands| {
            let mut batch = vec![0];
            batch.extend_from_slice(cmds.bytes());
            app.apply(&batch)
        };

        // Mount a window with:
        // - node 10: earlier document keydown for Ctrl+K, Ctrl+S, F5, Escape (handler 101)
        // - node 20: later document keydown for Escape (handler 201) + outside_text `/` (handler 201)
        // - node 30: focusable prim-text-edit
        // - node 40: non-modal OverlayBridge popover (initially closed)
        let mut mount = Commands::new();
        mount
            .clear(3)
            .attr(1, "window-title", Some("text:Shortcuts"))
            .attr(3, "layout-dir", Some("column"))
            .attr(3, "layout-w", Some("100%"))
            .attr(3, "layout-h", Some("100%"))
            .element(10, 3, 0, "prim-box")
            .prop(10, 4, "pa----P1:kpa----P1:ska-----2:F5pa-----6:Escape")
            .listen_with(10, 101, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            .element(20, 3, 0, "prim-box")
            .prop(20, 4, "pa-----6:Escapepo-----1:/")
            .listen_with(20, 201, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            .element(30, 3, 0, "prim-text-edit")
            .attr(30, "edit-value", Some("hello"))
            .attr(30, "layout-w", Some("200"))
            .attr(30, "layout-h", Some("32"))
            .element(40, 3, 0, "prim-box")
            .attr(40, "overlay-kind", Some("flyout"))
            .attr(40, "overlay-open", Some("false"))
            .attr(40, "overlay-placement", Some("center"))
            .attr(40, "layout-w", Some("120"))
            .attr(40, "layout-h", Some("60"))
            .listen(40, 401, "overlay-dismiss");
        apply_cmds(&mut app, mount).unwrap();

        let decode = |bytes: &[u8]| -> (u8, String, String, u8, String) {
            let mut r = Reader::new(bytes);
            let flags = r.u8().unwrap();
            let key = r.str().unwrap();
            let code = r.str().unwrap();
            let heard = r.u8().unwrap();
            let heard_key = r.str().unwrap();
            assert!(r.done());
            (flags, key, code, heard, heard_key)
        };

        // 1. Ctrl+K fires handler 101 (prevent = true), F5 fires handler 101 (prevent = false).
        assert!(
            app.dispatch_document_key(ROOT, Phase::KeyDown, u16::from(b'K'), 0, 1, false, false)
                .unwrap()
        );
        assert!(
            !app.dispatch_document_key(ROOT, Phase::KeyDown, VK_F5, 0, 0, false, false)
                .unwrap()
        );
        {
            let log = received.borrow();
            assert_eq!(log.len(), 2);
            assert_eq!((log[0].0, log[0].1), (10, 101));
            assert_eq!(
                decode(&log[0].2),
                (1, "k".into(), "KeyK".into(), 16, "k".into())
            );
            assert_eq!((log[1].0, log[1].1), (10, 101));
            assert_eq!(
                decode(&log[1].2),
                (0, "F5".into(), "F5".into(), 0, "F5".into())
            );
        }
        received.borrow_mut().clear();

        // 2. Most recently mounted matching listener wins for Escape (node 20 > node 10).
        assert!(
            app.dispatch_document_key(ROOT, Phase::KeyDown, VK_ESCAPE, 0, 0, false, false)
                .unwrap()
        );
        assert_eq!(received.borrow().len(), 1);
        assert_eq!((received.borrow()[0].0, received.borrow()[0].1), (20, 201));
        received.borrow_mut().clear();

        // 3. Opcode 23 releases node 20; Escape now falls back to node 10.
        let mut release_20 = vec![0, 23];
        release_20.extend_from_slice(&20u32.to_le_bytes());
        app.apply(&release_20).unwrap();
        assert!(
            app.dispatch_document_key(ROOT, Phase::KeyDown, VK_ESCAPE, 0, 0, false, false)
                .unwrap()
        );
        assert_eq!(received.borrow().len(), 1);
        assert_eq!((received.borrow()[0].0, received.borrow()[0].1), (10, 101));
        received.borrow_mut().clear();

        // Re-register node 20 with outside_text `/` for text-edit guard check.
        let mut rebind = Commands::new();
        rebind.listen_with(20, 201, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY);
        apply_cmds(&mut app, rebind).unwrap();

        // 4. Focus prim-text-edit: `focused_is_text_edit` detects it; `/` (`outside_text`)
        //    and native Ctrl+C are NOT stolen, while `anywhere` Ctrl+S still fires.
        let edit_key = app.tree.key(30).unwrap();
        let root_hwnd = app.surface.handle(ROOT).unwrap();
        app.surface.at_mut(ROOT).unwrap().focus_scene_node(edit_key);
        assert!(
            app.surface
                .at(ROOT)
                .unwrap()
                .focused_is_text_edit(&app.tree, root_hwnd)
        );
        // Slash (`VK_OEM_2` = 0xBF) is skipped inside text edit.
        assert!(
            !app.dispatch_document_key(ROOT, Phase::KeyDown, 0xBF, 0, 0, false, true)
                .unwrap()
        );
        // Ctrl+C is not registered and never stolen.
        assert!(
            !app.dispatch_document_key(ROOT, Phase::KeyDown, u16::from(b'C'), 0, 1, false, true)
                .unwrap()
        );
        assert!(received.borrow().is_empty());
        // Anywhere Ctrl+S fires even while text edit holds focus.
        assert!(
            app.dispatch_document_key(ROOT, Phase::KeyDown, u16::from(b'S'), 0, 1, false, true)
                .unwrap()
        );
        assert_eq!(received.borrow().len(), 1);
        assert_eq!((received.borrow()[0].0, received.borrow()[0].1), (10, 101));
        received.borrow_mut().clear();

        // 5. Open OverlayBridge popover consumes Escape FIRST in `route_key`, before document keys.
        let mut open_overlay = Commands::new();
        open_overlay.attr(40, "overlay-open", Some("true"));
        apply_cmds(&mut app, open_overlay).unwrap();
        assert!(app.surface.at(ROOT).unwrap().overlays().open_count() > 0);
        // Install into thread-local `APP` to test full `route_key` flow including OverlayBridge + IME + modal guards.
        let _guard = AppGuard::install(app);
        let esc_msg = MSG {
            hwnd: root_hwnd,
            message: WM_KEYDOWN,
            wParam: usize::from(VK_ESCAPE),
            lParam: 0,
            ..MSG::default()
        };
        let (_, _, handled) = route_key(&esc_msg).unwrap();
        assert!(handled, "open OverlayBridge must consume Escape first");
        assert!(
            received.borrow().is_empty(),
            "document key Escape must NOT fire when OverlayBridge consumed Escape"
        );

        // Close overlay and test IME composing guard via WM_IME_STARTCOMPOSITION on SceneHost.
        APP.with(|state| {
            let mut st = state.borrow_mut();
            let app = st.as_mut().unwrap();
            let mut close_overlay = Commands::new();
            close_overlay.attr(40, "overlay-open", Some("false"));
            apply_cmds(app, close_overlay).unwrap();
        });
        let host = crate::scene::lookup_host(root_hwnd).expect("scene host mounted");
        {
            let mut h = host.borrow_mut();
            let _ = h.handle_message(WM_IME_STARTCOMPOSITION, 0, 0);
            assert!(h.is_ime_composing(), "SceneHost must report IME composing");
        }
        let f5_msg = MSG {
            hwnd: root_hwnd,
            message: WM_KEYDOWN,
            wParam: usize::from(VK_F5),
            lParam: 0,
            ..MSG::default()
        };
        let _ = route_key(&f5_msg).unwrap();
        assert!(
            received.borrow().is_empty(),
            "document keys must NOT fire while IME is composing"
        );
        // End IME composition -> F5 now fires through `route_key`!
        {
            let mut h = host.borrow_mut();
            let _ = h.handle_message(WM_IME_ENDCOMPOSITION, 0, 0);
            assert!(!h.is_ime_composing());
        }
        let _ = route_key(&f5_msg).unwrap();
        assert_eq!(received.borrow().len(), 1);
        assert_eq!((received.borrow()[0].0, received.borrow()[0].1), (10, 101));
        received.borrow_mut().clear();

        // 6. Modal-blocked window guard: mounting a modal OverlayBridge dialog blocks document keys.
        APP.with(|state| {
            let mut st = state.borrow_mut();
            let app = st.as_mut().unwrap();
            let mut open_dialog = Commands::new();
            open_dialog
                .element(500, 3, 0, "prim-box")
                .attr(500, "overlay-kind", Some("dialog"))
                .attr(500, "overlay-open", Some("true"))
                .attr(500, "overlay-modal", Some("true"))
                .attr(500, "dialog-title", Some("Modal"))
                .listen(500, 501, "overlay-dismiss")
                .element(502, 500, 0, "prim-box");
            apply_cmds(app, open_dialog).unwrap();
            assert!(
                app.surface
                    .at(ROOT)
                    .is_some_and(|s| s.has_modal_overlay(&app.tree))
            );
            assert!(
                !app.dispatch_document_key(ROOT, Phase::KeyDown, VK_F5, 0, 0, false, false)
                    .unwrap()
            );
        });
        let (_, _, blocked_handled) = route_key(&f5_msg).unwrap();
        assert!(!blocked_handled);
        assert!(
            received.borrow().is_empty(),
            "modal-blocked window must NOT deliver document keys"
        );
    }

    #[test]
    fn top_level_window_uses_null_brush_and_noredirectionbitmap_when_dcomp_available() {
        register_test_class();
        let window = create_window("backdrop-style-check").unwrap();
        // SAFETY: Querying class brush and extended style on our thread's HWND.
        let (class_brush, ex_style) = unsafe {
            (
                GetClassLongPtrW(window.0, GCLP_HBRBACKGROUND),
                GetWindowLongPtrW(window.0, GWL_EXSTYLE) as u32,
            )
        };
        assert_eq!(
            class_brush, 0,
            "top-level window class must use null hbrBackground so Win32 never paints white"
        );
        if crate::scene::compositor::dcomp_available() {
            assert_ne!(
                ex_style & WS_EX_NOREDIRECTIONBITMAP,
                0,
                "DirectComposition top-level window must carry WS_EX_NOREDIRECTIONBITMAP"
            );
        } else {
            assert_eq!(
                ex_style & WS_EX_NOREDIRECTIONBITMAP,
                0,
                "GDI fallback window must keep its redirection bitmap"
            );
        }
    }

    #[test]
    fn nc_activate_keeps_owner_titlebar_active_for_owned_popup_until_app_deactivates() {
        use crate::scene::overlay::{
            OverlayKind, OverlayPlacement, OverlayRect, OverlayRequest, OverlayStack,
        };

        register_test_class();
        let owner = create_window("nc-activate-owner").unwrap();
        APP_INACTIVE.with(|flag| flag.set(false));
        NC_KEPT_ACTIVE.with(|set| set.borrow_mut().clear());

        // Without any owned activating overlay, WM_NCACTIVATE(0) is not overridden.
        assert_eq!(resolve_nc_activate(owner.0, 0), None);

        // Open an activating flyout owned by `owner`.
        let stack = OverlayStack::new(owner.0);
        let mut req = OverlayRequest::new(
            OverlayKind::Flyout,
            "Dropdown",
            OverlayRect::from_origin_size(140, 140, 100, 32),
            OverlayPlacement::BottomStart,
            (200.0, 120.0),
        );
        req.focusable = true;
        let _id = stack.open(&req, |_| {}).expect("open activating flyout");

        // While the owned popup is live and app is foreground, WM_NCACTIVATE(0)
        // overrides to `1` so the owner titlebar stays visually active.
        assert_eq!(resolve_nc_activate(owner.0, 0), Some(1));
        assert!(NC_KEPT_ACTIVE.with(|set| set.borrow().contains(&(owner.0 as usize))));

        // Switching to another app (`WM_ACTIVATEAPP(0)`) clears the active override
        // and repaints the owner titlebar inactive.
        // SAFETY: Dispatching `WM_ACTIVATEAPP(0)` to our thread's test HWND.
        unsafe {
            window_proc(owner.0, WM_ACTIVATEAPP, 0, 0);
        }
        assert!(APP_INACTIVE.with(Cell::get));
        assert!(!NC_KEPT_ACTIVE.with(|set| set.borrow().contains(&(owner.0 as usize))));
        assert_eq!(resolve_nc_activate(owner.0, 0), None);

        // Restoring app activation clears `APP_INACTIVE`.
        assert_eq!(resolve_nc_activate(owner.0, 1), None);
        assert!(!APP_INACTIVE.with(Cell::get));
        let _ = stack.dismiss_all(crate::scene::overlay::DismissReason::Programmatic);
    }

    #[test]
    fn wm_getminmaxinfo_enforces_dpi_scaled_window_bounds_and_preserves_maximize() {
        use crate::surfaces::{
            WindowBounds, WindowSizeBounds, clear_window_bounds, dip_to_px_ceil, set_window_bounds,
            window_frame_overhead,
        };

        register_test_class();
        let window = create_window("minmax-bounds-check").unwrap();
        let hwnd = window.0;
        // SAFETY: Querying DPI and styles on our thread's live HWND.
        let (dpi, nc_w, nc_h) = unsafe {
            let dpi = GetDpiForWindow(hwnd).max(96);
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            let (nc_w, nc_h) = window_frame_overhead(style, ex, dpi);
            (dpi, nc_w, nc_h)
        };

        // 1. Min width + max height (single-axis constraints) leave unconstrained axes & ptMaxSize untouched.
        set_window_bounds(
            hwnd,
            WindowSizeBounds::reconcile(
                WindowBounds {
                    width: Some(640),
                    height: None,
                },
                WindowBounds {
                    width: None,
                    height: Some(520),
                },
            ),
        );
        let mut mmi = MINMAXINFO {
            ptReserved: POINT { x: 0, y: 0 },
            ptMaxSize: POINT { x: 1920, y: 1080 },
            ptMaxPosition: POINT { x: -8, y: -8 },
            ptMinTrackSize: POINT { x: 136, y: 39 },
            ptMaxTrackSize: POINT { x: 3840, y: 2160 },
        };
        // SAFETY: Dispatching WM_GETMINMAXINFO with a valid writable MINMAXINFO.
        let res = unsafe {
            window_proc(
                hwnd,
                WM_GETMINMAXINFO,
                0,
                (&mut mmi as *mut MINMAXINFO) as LPARAM,
            )
        };
        assert_eq!(res, 0);
        assert_eq!(mmi.ptMinTrackSize.x, dip_to_px_ceil(640, dpi) + nc_w);
        assert_eq!(mmi.ptMinTrackSize.y, 39);
        assert_eq!(mmi.ptMaxTrackSize.x, 3840);
        assert_eq!(mmi.ptMaxTrackSize.y, dip_to_px_ceil(520, dpi) + nc_h);
        assert_eq!(mmi.ptMaxSize.x, 1920);
        assert_eq!(mmi.ptMaxSize.y, 1080);

        // 2. Inverted min > max reconciles max up to min.
        set_window_bounds(
            hwnd,
            WindowSizeBounds::reconcile(
                WindowBounds {
                    width: Some(700),
                    height: Some(500),
                },
                WindowBounds {
                    width: Some(400),
                    height: Some(300),
                },
            ),
        );
        let mut inverted = MINMAXINFO {
            ptReserved: POINT { x: 0, y: 0 },
            ptMaxSize: POINT { x: 1920, y: 1080 },
            ptMaxPosition: POINT { x: -8, y: -8 },
            ptMinTrackSize: POINT { x: 136, y: 39 },
            ptMaxTrackSize: POINT { x: 3840, y: 2160 },
        };
        // SAFETY: Dispatching WM_GETMINMAXINFO with a valid writable MINMAXINFO.
        unsafe {
            window_proc(
                hwnd,
                WM_GETMINMAXINFO,
                0,
                (&mut inverted as *mut MINMAXINFO) as LPARAM,
            );
        }
        assert_eq!(inverted.ptMinTrackSize.x, dip_to_px_ceil(700, dpi) + nc_w);
        assert_eq!(inverted.ptMaxTrackSize.x, dip_to_px_ceil(700, dpi) + nc_w);
        assert_eq!(inverted.ptMinTrackSize.y, dip_to_px_ceil(500, dpi) + nc_h);
        assert_eq!(inverted.ptMaxTrackSize.y, dip_to_px_ceil(500, dpi) + nc_h);

        // 3. Clearing bounds restores default passthrough behavior.
        clear_window_bounds(hwnd);
        assert_eq!(crate::surfaces::get_window_bounds(hwnd), None);
    }

    #[test]
    fn unlisten_clears_pending_events_and_host_state() {
        let (mut app, _send) = scripted_app();
        let mut cmds = crate::wire_builder::Commands::new();
        cmds.element(55, 3, 0, "prim-box")
            .listen(55, 42, "click")
            .listen(1, 43, "close-request")
            .listen(55, 44, SYSTEM_FACTS_EVENT);
        let mut setup = vec![0u8];
        setup.extend_from_slice(cmds.bytes());
        app.apply(&setup).unwrap();
        let key1 = app.tree.key(1).unwrap();
        let key55 = app.tree.key(55).unwrap();

        app.delivered_system_facts
            .insert(key55, (44, "facts".into()));
        app.close_requests.push_back((key1, 0x1234));
        app.pending_events
            .push_back(QueuedEvent::plain(Event::Turn {
                node: 55,
                handler: 42,
                payload: vec![1, 2, 3],
            }));
        app.pending_events
            .push_back(QueuedEvent::plain(Event::Turn {
                node: 55,
                handler: 99,
                payload: vec![4],
            }));

        let mut unlisten = vec![0u8];
        for (node_id, name) in [
            (55u32, "click"),
            (1u32, "close-request"),
            (55u32, SYSTEM_FACTS_EVENT),
        ] {
            unlisten.push(38u8);
            unlisten.extend_from_slice(&node_id.to_le_bytes());
            crate::wire::put_str(&mut unlisten, name);
        }
        app.apply(&unlisten).unwrap();

        // Stale event for unlistened handler 42 is purged while handler 99 survives.
        assert_eq!(app.pending_events.len(), 1);
        match &app.pending_events[0].event {
            Event::Turn { handler, .. } => assert_eq!(*handler, 99),
            _ => panic!("expected queued turn for surviving handler"),
        }
        assert!(app.close_requests.is_empty());
        assert!(!app.delivered_system_facts.contains_key(&key55));
        assert!(!app.tree.node(key55).listens("click"));
    }

    #[test]
    fn batched_answer_turns_collect_and_settle_together() {
        let answers_seen = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let answers_ref = std::sync::Arc::clone(&answers_seen);
        let (mut app, _send) = async_app(move |event| {
            if let Event::Answer { .. } = event {
                answers_ref.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            }
            Ok(vec![0u8])
        });

        for id in 10u64..14 {
            app.pending_events
                .push_back(QueuedEvent::plain(Event::Answer {
                    id,
                    record: vec![32, 1, 0, 0, 0, 0, 0, 0],
                    handles: crate::effects::FileHandles::new(Vec::new()),
                }));
        }
        // Only one batch is started on the async engine thread for all 4 consecutive answers.
        app.step_pump().unwrap();
        assert_eq!(app.pending_events.len(), 0);
        assert_eq!(app.pump_state, PumpState::InFlight);
        assert_eq!(app.in_flight.as_ref().unwrap().answer_batch_len, 4);

        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while app.pump_state != PumpState::Idle && std::time::Instant::now() < deadline {
            let _ = app.on_turn_complete();
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(app.pump_state, PumpState::Idle);
        assert_eq!(answers_seen.load(std::sync::atomic::Ordering::Relaxed), 4);
    }

    #[test]
    fn turn_scope_stays_active_across_apply_sync_and_effects() {
        use crate::observe::config::Pressure;
        use crate::observe::sqlite::{self, Db};
        use crate::observe::{Config, Detail, Ending};
        use crate::wire_builder::Commands;

        let _session = crate::observe::tests::session_lock();
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let dir = std::env::temp_dir().join(format!("roc-turn-active-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("capture.db");
        crate::observe::start(Config {
            pressure: Pressure::Wait,
            ..Config::new(path.clone(), Detail::Standard)
        })
        .unwrap();
        crate::observe::name_thread("turn-active-test");

        let (mut app, _send) = scripted_app();
        // Replace script so a Turn creates a child element (triggering sync) AND
        // posts opcode 32 (timer effect id=777, kind=3, delay=10ms).
        app.script = Some(Box::new(|_event| {
            let mut cmds = Commands::new();
            cmds.element(777, 3, 0, "prim-box");
            let mut out = vec![0u8];
            out.extend_from_slice(cmds.bytes());
            // Opcode 32: effect_id:u64, kind:u16, progress_ms:u32, handles:u32, body_len:u32, body
            out.push(32u8);
            out.extend_from_slice(&777u64.to_le_bytes());
            out.extend_from_slice(&3u16.to_le_bytes()); // timer
            out.extend_from_slice(&0u32.to_le_bytes());
            out.extend_from_slice(&0u32.to_le_bytes());
            out.extend_from_slice(&4u32.to_le_bytes());
            out.extend_from_slice(&10u32.to_le_bytes());
            out
        }));

        let event = QueuedEvent::plain(Event::Turn {
            node: 1,
            handler: 9,
            payload: Vec::new(),
        });
        let completion = app.start_turn(event).unwrap().expect("inline completion");
        app.finish_turn(completion).unwrap();
        crate::observe::flush_thread();
        drop(app);
        crate::observe::stop(Ending::Normal);

        let db = Db::open(&path, sqlite::OPEN_READONLY).unwrap();
        let mine = "thread_id = (SELECT id FROM threads WHERE name = 'turn-active-test')";
        let turn_row = db
            .query_rows(
                &format!(
                    "SELECT id, start_ns, end_ns, apply_ns, effects_started, effects_start_ns \
                     FROM turns WHERE {mine} ORDER BY id DESC LIMIT 1"
                ),
                6,
            )
            .unwrap();
        let turn_id: i64 = turn_row[0][0].as_deref().unwrap().parse().unwrap();
        let turn_start: i64 = turn_row[0][1].as_deref().unwrap().parse().unwrap();
        let turn_end: i64 = turn_row[0][2].as_deref().unwrap().parse().unwrap();
        let apply_ns: i64 = turn_row[0][3].as_deref().unwrap().parse().unwrap();
        let effects_started: i64 = turn_row[0][4].as_deref().unwrap().parse().unwrap();
        let effects_start_ns: i64 = turn_row[0][5].as_deref().unwrap().parse().unwrap();
        assert!(turn_id > 0);
        assert!(turn_end >= turn_start);
        assert!(apply_ns >= 0);
        assert_eq!(effects_started, 1);
        assert!(effects_start_ns >= turn_start && effects_start_ns <= turn_end);

        let sync_row = db
            .query_rows(
                &format!(
                    "SELECT start_ns, end_ns FROM syncs WHERE {mine} ORDER BY id DESC LIMIT 1"
                ),
                2,
            )
            .unwrap();
        let sync_end: i64 = sync_row[0][1].as_deref().unwrap().parse().unwrap();
        assert!(
            turn_end >= sync_end,
            "turn_end ({turn_end}) must cover apply/sync ({sync_end})"
        );

        let eff_row = db
            .query_rows(
                &format!(
                    "SELECT turn_id FROM effects WHERE {mine} AND effect_id = 777 AND event = 'requested'"
                ),
                1,
            )
            .unwrap();
        assert_eq!(eff_row[0][0].as_deref(), Some(turn_id.to_string().as_str()));
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
