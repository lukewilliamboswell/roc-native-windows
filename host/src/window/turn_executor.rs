//! Asynchronous UI turn pump state machine, engine thread executor,
//! coalescing batch tracker, client-input holding queue, and native-dirty guard.
//!
//! Implements §4.10 ("UI turns on an engine thread"):
//! - Mount runs synchronously on the window thread so hosted registration
//!   functions initialize window-thread state.
//! - Live apps transfer the mounted `Engine` to a dedicated OS thread
//!   (`TurnExecutor::EngineThread`) that posts `TURN_COMPLETE` to the pump
//!   window after each turn and returns per-turn counters/spans/alloc deltas.
//! - Spec runs and deterministic unit tests use `TurnExecutor::Inline`, which
//!   executes the turn synchronously inside `begin_turn`.

use super::recording;
use crate::abi::Engine;
use crate::observe::AllocTotals;
use crate::win32::TURN_COMPLETE;
use crate::wire::Key;
use crate::work::{Span, Spans, ticks};
use crate::{Event, Result};
use std::collections::{BTreeMap, VecDeque};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    MSG, PostMessageW, WM_INPUT, WM_KEYFIRST, WM_KEYLAST, WM_MOUSEFIRST, WM_MOUSELAST,
    WM_MOUSEMOVE, WM_TOUCH,
};

/// Maximum duration a coalescing batch may stay open before flushing `unsynced`
/// native changes so live UI state never lags indefinitely under continuous events.
pub(super) const BATCH_LIMIT: Duration = Duration::from_millis(50);

/// Virtual stack reservation for the dedicated `"roc-engine"` UI turn thread.
///
/// Matches the 64 MiB PE `SizeOfStackReserve` of the main UI thread (where
/// `Engine::mount` and `TurnExecutor::Inline` spec turns run). On 64-bit
/// Windows `std::thread::Builder::stack_size` passes
/// `STACK_SIZE_PARAM_IS_A_RESERVATION`, so stack pages are committed lazily on
/// demand rather than upfront. Without an explicit stack size, Rust defaults to
/// 2 MiB on Windows, which overflows (`STATUS_STACK_OVERFLOW` / `0xC00000FD`)
/// on deep unoptimized (`--opt=dev`) Roc UI turns that pass on the main thread.
const ENGINE_STACK_SIZE: usize = 64 << 20;

/// Client pointer message range (`WM_POINTERUPDATE`..=`WM_POINTERROUTEDRELEASED`).
/// Non-client pointer messages (`WM_NCPOINTER*`, `0x0241..=0x0243`) are excluded.
const WM_POINTER_CLIENT_FIRST: u32 = 0x0245;
const WM_POINTER_CLIENT_LAST: u32 = 0x0253;

/// Pump execution state (§4.10).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) enum PumpState {
    #[default]
    Idle,
    /// A turn is running on the engine thread (or synchronously in `Inline`).
    InFlight,
    /// A completed turn's output is being applied to the tree and native controls.
    Applying,
}

/// Coalescing batch spanning one or more asynchronous turns.
#[derive(Clone, Copy, Debug, Default)]
pub(super) struct BatchState {
    open: bool,
    opened_at: Option<Instant>,
    #[cfg(test)]
    pub(super) test_now: Option<Instant>,
}

impl BatchState {
    pub(super) fn open_at(&mut self, now: Instant) {
        if !self.open {
            self.open = true;
            self.opened_at = Some(now);
        }
    }

    fn now(&self) -> Instant {
        #[cfg(test)]
        if let Some(now) = self.test_now {
            return now;
        }
        Instant::now()
    }

    pub(super) fn open(&mut self) {
        self.open_at(self.now());
    }

    pub(super) fn is_open(&self) -> bool {
        self.open
    }

    pub(super) fn expired_at(&self, now: Instant) -> bool {
        self.open
            && self
                .opened_at
                .is_some_and(|started| now.saturating_duration_since(started) >= BATCH_LIMIT)
    }

    pub(super) fn expired(&self) -> bool {
        self.expired_at(self.now())
    }

    pub(super) fn close(&mut self) {
        self.open = false;
        self.opened_at = None;
    }
}

/// An event queued on the host pump waiting for its turn.
pub(super) struct QueuedEvent {
    pub(super) event: Event,
    /// Native-dirty mark `(key, seq)` that this event reports to Roc.
    pub(super) dirty_clear: Option<(Key, u64)>,
    /// Whether this event originated from a direct user gesture (click, key,
    /// pointer-up, a11y action), granting gesture authority while applying its turn.
    pub(super) user_gesture: bool,
}

impl QueuedEvent {
    pub(super) fn plain(event: Event) -> Self {
        Self {
            event,
            dirty_clear: None,
            user_gesture: false,
        }
    }

    pub(super) fn gesture(event: Event) -> Self {
        Self {
            event,
            dirty_clear: None,
            user_gesture: true,
        }
    }
}

/// Native-dirty and focus generation guard for `apply` / `flush` (§4.10).
///
/// Tracks controls whose native state changed while a turn was in flight (via
/// sent Win32 notifications or IME composition) so stale controlled writes from
/// earlier turns are skipped until the reporting event's turn has been applied,
/// and tracks external focus/activation changes so stale programmatic focus
/// moves are skipped.
#[derive(Debug, Default)]
pub(super) struct DirtyGuard {
    #[cfg(test)]
    seq: u64,
    dirty: BTreeMap<Key, u64>,
    /// Dirty marks for controls with no listener: protected for the currently
    /// in-flight turn, then cleared once that turn's output has been applied.
    clear_after_inflight: Vec<(Key, u64)>,
    focus_counter: u64,
}

impl DirtyGuard {
    /// Mark `key` native-dirty and return its unique change sequence number.
    #[cfg(test)]
    pub(super) fn mark_dirty(&mut self, key: Key) -> u64 {
        self.seq = self.seq.wrapping_add(1).max(1);
        let seq = self.seq;
        self.dirty.insert(key, seq);
        seq
    }

    /// Record a dirty mark for a control without a reporting listener so it is
    /// protected against the currently in-flight turn and cleared right after.
    #[cfg(test)]
    pub(super) fn defer_clear_after_inflight(&mut self, key: Key, seq: u64) {
        self.clear_after_inflight.push((key, seq));
    }

    /// Clear `key`'s native-dirty mark if no newer native change superseded `seq`.
    pub(super) fn clear_if_matching(&mut self, key: Key, seq: u64) {
        if self.dirty.get(&key) == Some(&seq) {
            self.dirty.remove(&key);
        }
    }

    /// Clear untracked dirty marks after the turn that was in flight finishes applying.
    pub(super) fn clear_inflight_untracked(&mut self) {
        for (key, seq) in std::mem::take(&mut self.clear_after_inflight) {
            self.clear_if_matching(key, seq);
        }
    }

    pub(super) fn is_dirty(&self, key: Key) -> bool {
        self.dirty.contains_key(&key)
    }

    pub(super) fn dirty_map(&self) -> &BTreeMap<Key, u64> {
        &self.dirty
    }

    pub(super) fn bump_focus(&mut self) {
        self.focus_counter = self.focus_counter.wrapping_add(1);
    }

    pub(super) fn focus_counter(&self) -> u64 {
        self.focus_counter
    }

    pub(super) fn focus_changed_since(&self, turn_start_focus: u64) -> bool {
        self.focus_counter != turn_start_focus
    }

    pub(super) fn clear(&mut self) {
        self.dirty.clear();
        self.clear_after_inflight.clear();
    }
}

/// Whether `message` is client-area input that must be held while `InFlight`
/// (keyboard, client mouse, client pointer, touch, raw input).
///
/// Non-client input (`WM_NC*`), `WM_PAINT`, `WM_TIMER`, `WM_SIZE`, IME
/// composition messages (`0x010D..=0x010F`), and posted `WM_APP` messages are
/// NOT client input and are dispatched normally.
pub(super) fn is_client_input(message: u32) -> bool {
    (WM_KEYFIRST..=WM_KEYLAST).contains(&message)
        || (WM_MOUSEFIRST..=WM_MOUSELAST).contains(&message)
        || (WM_POINTER_CLIENT_FIRST..=WM_POINTER_CLIENT_LAST).contains(&message)
        || message == WM_TOUCH
        || message == WM_INPUT
}

/// An untranslated, undispatched client input message held while `InFlight`,
/// paired with the thread's 256-byte keyboard state snapshot at removal time.
#[derive(Clone, Copy)]
pub(super) struct HeldInput {
    pub(super) msg: MSG,
    pub(super) key_state: [u8; 256],
}

/// FIFO queue of held client input messages with per-HWND `WM_MOUSEMOVE` coalescing.
#[derive(Default)]
pub(super) struct HeldInputQueue {
    queue: VecDeque<HeldInput>,
}

impl HeldInputQueue {
    pub(super) fn push(&mut self, msg: MSG, key_state: [u8; 256]) {
        if msg.message == WM_MOUSEMOVE {
            self.queue
                .retain(|entry| !(entry.msg.message == WM_MOUSEMOVE && entry.msg.hwnd == msg.hwnd));
        }
        self.queue.push_back(HeldInput { msg, key_state });
    }

    pub(super) fn pop_front(&mut self) -> Option<HeldInput> {
        self.queue.pop_front()
    }

    pub(super) fn is_empty(&self) -> bool {
        self.queue.is_empty()
    }

    #[cfg(test)]
    pub(super) fn len(&self) -> usize {
        self.queue.len()
    }

    pub(super) fn clear(&mut self) {
        self.queue.clear();
    }
}

/// Per-turn work/span/allocation metrics collected by the executor and merged
/// into the window thread's counters on completion.
#[derive(Clone, Copy, Debug, Default)]
pub(super) struct TurnMetrics {
    pub(super) roc_turns: u64,
    pub(super) turn_ticks: u64,
    pub(super) turn_calls: u64,
    pub(super) alloc: AllocTotals,
    pub(super) end_ticks: u64,
}

/// Completed turn payload returned by `TurnExecutor`.
pub(super) struct TurnCompletion {
    pub(super) output: Result<Vec<u8>>,
    pub(super) metrics: TurnMetrics,
}

/// Metadata associated with the single turn currently in flight.
pub(super) struct InFlightMeta {
    pub(super) turn_scope: Option<recording::TurnScope>,
    pub(super) dirty_clear: Option<(Key, u64)>,
    pub(super) turn_start_focus: u64,
    pub(super) is_remote: bool,
    pub(super) user_gesture: bool,
    pub(super) answer_batch_len: usize,
    pub(super) turn_started_ticks: u64,
}

/// Adaptive batching policy for consecutive `Event::Answer` completions.
///
/// Consecutive `Event::Answer` events waiting in the queue are fed to
/// `roc_engine_collect` and settled once via `roc_engine_settle`, amortizing
/// view reconciliation and UI notification across bursts while keeping
/// individual batches bounded.
#[derive(Clone, Copy, Debug)]
pub(super) struct AnswerTurns {
    limit: usize,
}

impl Default for AnswerTurns {
    fn default() -> Self {
        Self::new(64)
    }
}

impl AnswerTurns {
    pub(super) const fn new(limit: usize) -> Self {
        Self {
            limit: if limit == 0 { 1 } else { limit },
        }
    }

    pub(super) const fn limit(self) -> usize {
        self.limit
    }

    /// Adapt the batch limit based on the observed turn duration so fast
    /// collectors batch up to 256 answers while heavy settles stay responsive.
    pub(super) fn observe_duration(&mut self, elapsed_ns: u64, batch_len: usize) {
        if batch_len <= 1 {
            return;
        }
        const FAST_NS: u64 = 2_000_000;
        const SLOW_NS: u64 = 12_000_000;
        if elapsed_ns <= FAST_NS && batch_len >= self.limit && self.limit < 256 {
            self.limit = (self.limit * 2).min(256);
        } else if elapsed_ns > SLOW_NS && self.limit > 4 {
            self.limit = (self.limit / 2).max(4);
        }
    }
}

/// Unit of work dispatched to `TurnExecutor`: either one event or a batch of
/// consecutive `Event::Answer`s collected before one `roc_engine_settle`.
pub(super) enum TurnJob {
    Single(Event),
    Answers(Vec<Event>),
}

/// Exclusive ownership wrapper transferring a mounted `Engine` to the single
/// dedicated engine thread.
struct SendEngine(Engine);

impl SendEngine {
    fn run(&mut self, job: TurnJob) -> Result<Vec<u8>> {
        match job {
            TurnJob::Single(event) => self.0.event(event),
            TurnJob::Answers(events) => run_answers(&mut self.0, events),
        }
    }
}

fn run_answers(engine: &mut Engine, events: Vec<Event>) -> Result<Vec<u8>> {
    if events.iter().any(|ev| !matches!(ev, Event::Answer { .. })) {
        return Err("TurnJob::Answers must contain only Event::Answer items".into());
    }
    let mut collected = false;
    for event in events {
        if let Event::Answer {
            id,
            record,
            handles,
        } = event
        {
            let tokens = handles.take();
            engine.collect(id, &record, &tokens)?;
            collected = true;
        }
    }
    if collected {
        engine.settle()
    } else {
        Ok(Vec::new())
    }
}

// SAFETY: After `Engine::mount` finishes on the window thread (where hosted
// registration functions initialize window-thread state), `Engine` and its
// opaque Roc state/buffers move into `SendEngine` and are owned exclusively
// by the single dedicated engine thread until teardown (`Engine::drop` runs on
// that same thread). Roc's allocator (`roc_alloc`/`roc_dealloc`) and handle
// table are thread-safe, and no other thread touches `Engine` or its `Step`.
unsafe impl Send for SendEngine {}

struct TurnRequest {
    job: TurnJob,
    observe_turn_id: u64,
}

/// Dedicated OS thread executing Roc UI turns off the window thread.
pub(super) struct EngineThread {
    tx: Option<Sender<TurnRequest>>,
    rx: Receiver<TurnCompletion>,
    handle: Option<JoinHandle<()>>,
}

impl EngineThread {
    /// Transfer a mounted `Engine` to a dedicated `"roc-engine"` OS thread.
    pub(super) fn new(engine: Engine, pump: HWND) -> Result<Self> {
        let mut engine = SendEngine(engine);
        Self::spawn_with(pump, move |job| engine.run(job))
    }

    /// Spawn a real `"roc-engine"` OS thread running a test closure instead of Roc.
    #[cfg(test)]
    pub(super) fn from_runner<F>(pump: HWND, mut runner: F) -> Result<Self>
    where
        F: FnMut(Event) -> Result<Vec<u8>> + Send + 'static,
    {
        Self::spawn_with(pump, move |job| match job {
            TurnJob::Single(event) => runner(event),
            TurnJob::Answers(events) => {
                let mut last = Vec::new();
                for event in events {
                    last = runner(event)?;
                }
                Ok(last)
            }
        })
    }

    fn spawn_with<F>(pump: HWND, mut run_turn: F) -> Result<Self>
    where
        F: FnMut(TurnJob) -> Result<Vec<u8>> + Send + 'static,
    {
        let (req_tx, req_rx) = channel::<TurnRequest>();
        let (done_tx, done_rx) = channel::<TurnCompletion>();
        let pump_addr = pump as usize;
        let handle = std::thread::Builder::new()
            .name("roc-engine".into())
            .stack_size(ENGINE_STACK_SIZE)
            .spawn(move || {
                crate::observe::name_thread("engine");
                crate::abi::register_thread_role(crate::abi::ThreadRole::Engine);
                while let Ok(req) = req_rx.recv() {
                    let outer_turn = if req.observe_turn_id != 0 {
                        crate::observe::set_current_turn(req.observe_turn_id)
                    } else {
                        0
                    };
                    let alloc_start = AllocTotals::now();
                    let span_start = Spans::now();
                    let output = {
                        let _span = crate::work::span(Span::Turn);
                        run_turn(req.job)
                    };
                    let spans = Spans::since(span_start);
                    let end_ticks = ticks();
                    if req.observe_turn_id != 0 {
                        crate::observe::set_current_turn(outer_turn);
                    }
                    let alloc = AllocTotals::since(alloc_start);
                    let completion = TurnCompletion {
                        output,
                        metrics: TurnMetrics {
                            roc_turns: 1,
                            turn_ticks: spans.ticks(Span::Turn),
                            turn_calls: spans.calls(Span::Turn),
                            alloc,
                            end_ticks,
                        },
                    };
                    if done_tx.send(completion).is_err() {
                        break;
                    }
                    // SAFETY: `PostMessageW` safely returns 0 if the pump HWND
                    // has already been destroyed during shutdown.
                    unsafe {
                        PostMessageW(pump_addr as HWND, TURN_COMPLETE, 0, 0);
                    }
                }
                crate::observe::flush_thread();
                drop(run_turn);
            })
            .map_err(|err| format!("cannot start UI engine thread: {err}"))?;
        Ok(Self {
            tx: Some(req_tx),
            rx: done_rx,
            handle: Some(handle),
        })
    }

    fn send(&self, request: TurnRequest) -> Result<()> {
        self.tx
            .as_ref()
            .ok_or_else(|| "UI engine thread has stopped".to_owned())?
            .send(request)
            .map_err(|_| "UI engine thread disconnected".to_owned())
    }

    fn try_recv(&self) -> Option<TurnCompletion> {
        self.rx.try_recv().ok()
    }
}

impl Drop for EngineThread {
    fn drop(&mut self) {
        // Close the request channel first so the engine thread finishes any
        // in-flight turn, exits its loop, and drops `Engine` on its own thread.
        self.tx.take();
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}

/// Strategy for executing UI turns: synchronous inline (spec runs and
/// deterministic unit tests) or asynchronous on a dedicated engine thread (live).
pub(super) enum TurnExecutor {
    Inline(Engine),
    EngineThread(EngineThread),
}

impl Default for TurnExecutor {
    fn default() -> Self {
        Self::Inline(Engine::default())
    }
}

impl TurnExecutor {
    pub(super) fn is_async(&self) -> bool {
        matches!(self, Self::EngineThread(_))
    }

    /// Mount Roc on the window thread before any engine thread starts.
    pub(super) fn mount(&mut self, boot: &[u8], launch_handles: &[u64]) -> Result<Vec<u8>> {
        match self {
            Self::Inline(engine) => Ok(engine.mount(boot, launch_handles)),
            Self::EngineThread(_) => {
                Err("Roc mount must run before engine thread promotion".into())
            }
        }
    }

    /// Move the mounted `Engine` to a dedicated OS thread for live execution.
    pub(super) fn promote_to_engine_thread(&mut self, pump: HWND) -> Result<()> {
        let placeholder = Self::Inline(Engine::default());
        match std::mem::replace(self, placeholder) {
            Self::Inline(engine) => {
                *self = Self::EngineThread(EngineThread::new(engine, pump)?);
                Ok(())
            }
            already @ Self::EngineThread(_) => {
                *self = already;
                Ok(())
            }
        }
    }

    /// Start one turn.
    /// - `Inline` executes synchronously and returns `Ok(Some(completion))`.
    /// - `EngineThread` sends the event to the engine thread and returns `Ok(None)`;
    ///   completion arrives later via `TURN_COMPLETE` + `try_take_completion`.
    pub(super) fn begin_turn(
        &mut self,
        event: Event,
        observe_turn_id: u64,
    ) -> Result<Option<TurnCompletion>> {
        self.begin_job(TurnJob::Single(event), observe_turn_id)
    }

    /// Start one settled turn over a batch of `Event::Answer` events.
    pub(super) fn begin_answers(
        &mut self,
        events: Vec<Event>,
        observe_turn_id: u64,
    ) -> Result<Option<TurnCompletion>> {
        if events.len() == 1 {
            let only = events.into_iter().next().expect("single answer");
            return self.begin_turn(only, observe_turn_id);
        }
        self.begin_job(TurnJob::Answers(events), observe_turn_id)
    }

    fn begin_job(&mut self, job: TurnJob, observe_turn_id: u64) -> Result<Option<TurnCompletion>> {
        match self {
            Self::Inline(engine) => {
                let output = {
                    let _span = crate::work::span(Span::Turn);
                    match job {
                        TurnJob::Single(event) => engine.event(event),
                        TurnJob::Answers(events) => run_answers(engine, events),
                    }
                };
                Ok(Some(TurnCompletion {
                    output,
                    metrics: TurnMetrics {
                        roc_turns: 1,
                        // Inline already recorded `Span::Turn` directly on the window thread.
                        turn_ticks: 0,
                        turn_calls: 0,
                        alloc: AllocTotals::default(),
                        end_ticks: ticks(),
                    },
                }))
            }
            Self::EngineThread(thread) => {
                thread.send(TurnRequest {
                    job,
                    observe_turn_id,
                })?;
                Ok(None)
            }
        }
    }

    pub(super) fn try_take_completion(&self) -> Option<TurnCompletion> {
        match self {
            Self::Inline(_) => None,
            Self::EngineThread(thread) => thread.try_recv(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::oracle::rng::{self, Rng};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_CHAR, WM_KEYDOWN, WM_KEYUP, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_NCLBUTTONDOWN,
        WM_NCMOUSEMOVE, WM_PAINT, WM_SIZE, WM_TIMER,
    };

    #[test]
    fn client_input_classification_holds_client_input_and_allows_chrome_and_ime() {
        // Client input must be held during InFlight.
        for msg in [
            WM_KEYDOWN,
            WM_KEYUP,
            WM_CHAR,
            WM_MOUSEMOVE,
            WM_LBUTTONDOWN,
            WM_LBUTTONUP,
            WM_POINTER_CLIENT_FIRST,
            WM_POINTER_CLIENT_LAST,
            WM_TOUCH,
            WM_INPUT,
        ] {
            assert!(is_client_input(msg), "expected client input for {msg:#x}");
        }
        // Non-client input, paint, timers, sizing, IME composition, and WM_APP must pass through.
        for msg in [
            WM_PAINT,
            WM_TIMER,
            WM_SIZE,
            WM_NCLBUTTONDOWN,
            WM_NCMOUSEMOVE,
            0x010D, // WM_IME_STARTCOMPOSITION
            0x010E, // WM_IME_ENDCOMPOSITION
            0x010F, // WM_IME_COMPOSITION
            0x0241, // WM_NCPOINTERUPDATE
            TURN_COMPLETE,
            crate::win32::WAKE_PUMP,
        ] {
            assert!(
                !is_client_input(msg),
                "expected non-client/passthrough for {msg:#x}"
            );
        }
    }

    #[test]
    fn held_input_coalesces_mouse_moves_per_hwnd_and_preserves_keyboard_state() {
        let mut held = HeldInputQueue::default();
        let hwnd_a = 0x100usize as HWND;
        let hwnd_b = 0x200usize as HWND;

        let mut ks1 = [0u8; 256];
        ks1[0x10] = 0x80; // Shift down
        let mut ks2 = [0u8; 256];
        ks2[0x11] = 0x80; // Ctrl down
        let ks3 = [0u8; 256];

        let make = |hwnd: HWND, message: u32, lparam: isize| MSG {
            hwnd,
            message,
            wParam: 0,
            lParam: lparam,
            time: 0,
            pt: Default::default(),
        };

        held.push(make(hwnd_a, WM_MOUSEMOVE, 1), ks1);
        held.push(make(hwnd_b, WM_MOUSEMOVE, 10), ks1);
        held.push(make(hwnd_a, WM_KEYDOWN, 2), ks1);
        held.push(make(hwnd_a, WM_MOUSEMOVE, 3), ks2);
        held.push(make(hwnd_b, WM_MOUSEMOVE, 20), ks3);

        // Only latest WM_MOUSEMOVE per HWND survives, plus the WM_KEYDOWN.
        assert_eq!(held.len(), 3);

        let first = held.pop_front().unwrap();
        assert_eq!(first.msg.message, WM_KEYDOWN);
        assert_eq!(first.msg.hwnd, hwnd_a);
        assert_eq!(first.key_state[0x10], 0x80);

        let second = held.pop_front().unwrap();
        assert_eq!(second.msg.message, WM_MOUSEMOVE);
        assert_eq!(second.msg.hwnd, hwnd_a);
        assert_eq!(second.msg.lParam, 3);
        assert_eq!(second.key_state[0x11], 0x80);

        let third = held.pop_front().unwrap();
        assert_eq!(third.msg.message, WM_MOUSEMOVE);
        assert_eq!(third.msg.hwnd, hwnd_b);
        assert_eq!(third.msg.lParam, 20);
        assert_eq!(third.key_state[0x11], 0);

        assert!(held.is_empty());
    }

    #[test]
    fn dirty_guard_protects_until_matching_seq_and_tracks_focus_counter() {
        let mut guard = DirtyGuard::default();
        let k1 = 10usize;
        let k2 = 20usize;

        let seq1 = guard.mark_dirty(k1);
        assert!(guard.is_dirty(k1));
        assert!(!guard.is_dirty(k2));

        // A second native change supersedes seq1.
        let seq2 = guard.mark_dirty(k1);
        assert_ne!(seq1, seq2);

        // Clearing the older seq1 must NOT clear k1 because seq2 is still pending.
        guard.clear_if_matching(k1, seq1);
        assert!(guard.is_dirty(k1));

        // Clearing seq2 reconciles k1.
        guard.clear_if_matching(k1, seq2);
        assert!(!guard.is_dirty(k1));

        // Untracked native change (no listener) clears after the in-flight turn applies.
        let seq_u = guard.mark_dirty(k2);
        guard.defer_clear_after_inflight(k2, seq_u);
        assert!(guard.is_dirty(k2));
        guard.clear_inflight_untracked();
        assert!(!guard.is_dirty(k2));

        // Focus counter detects external focus changes since turn start.
        let start_focus = guard.focus_counter();
        assert!(!guard.focus_changed_since(start_focus));
        guard.bump_focus();
        assert!(guard.focus_changed_since(start_focus));
    }

    #[test]
    fn batch_state_expires_after_50ms_and_resets_on_close() {
        let mut batch = BatchState::default();
        let t0 = Instant::now();
        assert!(!batch.is_open());
        assert!(!batch.expired_at(t0));

        batch.open_at(t0);
        assert!(batch.is_open());
        assert!(!batch.expired_at(t0 + Duration::from_millis(49)));
        assert!(batch.expired_at(t0 + Duration::from_millis(50)));

        // Re-opening while already open preserves the original start instant.
        batch.open_at(t0 + Duration::from_millis(40));
        assert!(batch.expired_at(t0 + Duration::from_millis(50)));

        batch.close();
        assert!(!batch.is_open());
        assert!(!batch.expired_at(t0 + Duration::from_secs(1)));
    }

    /// Model harness driving the production `PumpState`, `BatchState`,
    /// `DirtyGuard`, and `HeldInputQueue` across randomized async interleavings
    /// and checking every clause of Invariant 13 after every single step.
    struct InterleavingHarness {
        pump_state: PumpState,
        batch: BatchState,
        dirty: DirtyGuard,
        held: HeldInputQueue,
        private: VecDeque<ModelEvent>,
        pending: VecDeque<ModelEvent>,
        automation_queued: VecDeque<Key>,
        in_flight: Option<ModelInFlight>,
        completed: Option<ModelOutput>,
        unsynced: bool,
        modal_depth: u32,
        now: Instant,
        tree_version: u64,
        /// Per-control native value and tree value to detect stale clobbering.
        native_values: BTreeMap<Key, u64>,
        tree_values: BTreeMap<Key, u64>,
        native_focus: Key,
        /// Ghost counters for Invariant 13 assertions.
        turns_running: u32,
        apply_depth: u32,
        replayed_while_not_idle: u64,
        replayed_in_modal: u64,
        controlled_write_on_dirty: u64,
        stale_focus_move: u64,
        automation_while_not_idle: u64,
        tree_mutated_outside_apply: u64,
        applied_outputs: BTreeMap<u64, u32>,
        next_output_id: u64,
        next_native_val: u64,
    }

    struct ModelEvent {
        control: Option<Key>,
        reported_value: Option<u64>,
        dirty_clear: Option<(Key, u64)>,
        structural: bool,
        want_focus: Option<Key>,
        spawns_private: bool,
    }

    struct ModelInFlight {
        event: ModelEvent,
        turn_start_focus: u64,
        output_id: u64,
    }

    struct ModelOutput {
        output_id: u64,
        control: Option<Key>,
        new_value: u64,
        dirty_clear: Option<(Key, u64)>,
        structural: bool,
        want_focus: Option<Key>,
        turn_start_focus: u64,
        spawns_private: bool,
    }

    impl InterleavingHarness {
        fn new() -> Self {
            let mut native_values = BTreeMap::new();
            let mut tree_values = BTreeMap::new();
            for key in 1..=4usize {
                native_values.insert(key, 0);
                tree_values.insert(key, 0);
            }
            Self {
                pump_state: PumpState::Idle,
                batch: BatchState::default(),
                dirty: DirtyGuard::default(),
                held: HeldInputQueue::default(),
                private: VecDeque::new(),
                pending: VecDeque::new(),
                automation_queued: VecDeque::new(),
                in_flight: None,
                completed: None,
                unsynced: false,
                modal_depth: 0,
                now: Instant::now(),
                tree_version: 0,
                native_values,
                tree_values,
                native_focus: 1,
                turns_running: 0,
                apply_depth: 0,
                replayed_while_not_idle: 0,
                replayed_in_modal: 0,
                controlled_write_on_dirty: 0,
                stale_focus_move: 0,
                automation_while_not_idle: 0,
                tree_mutated_outside_apply: 0,
                applied_outputs: BTreeMap::new(),
                next_output_id: 1,
                next_native_val: 1,
            }
        }

        fn has_queued(&self) -> bool {
            !self.private.is_empty() || !self.pending.is_empty()
        }

        fn pop_next_event(&mut self) -> Option<ModelEvent> {
            self.private
                .pop_front()
                .or_else(|| self.pending.pop_front())
        }

        fn begin_turn_if_idle(&mut self, coalescing: bool) {
            if self.pump_state != PumpState::Idle {
                return;
            }
            let Some(event) = self.pop_next_event() else {
                if self.unsynced {
                    self.flush_sync(None);
                }
                self.batch.close();
                return;
            };
            if coalescing {
                self.batch.open_at(self.now);
            }
            let output_id = self.next_output_id;
            self.next_output_id += 1;
            self.pump_state = PumpState::InFlight;
            self.turns_running += 1;
            self.in_flight = Some(ModelInFlight {
                event,
                turn_start_focus: self.dirty.focus_counter(),
                output_id,
            });
        }

        fn engine_finishes_turn(&mut self) {
            if self.pump_state != PumpState::InFlight || self.completed.is_some() {
                return;
            }
            let Some(running) = self.in_flight.take() else {
                return;
            };
            self.turns_running -= 1;
            let new_value = running
                .event
                .reported_value
                .unwrap_or_else(|| running.output_id * 10);
            self.completed = Some(ModelOutput {
                output_id: running.output_id,
                control: running.event.control,
                new_value,
                dirty_clear: running.event.dirty_clear,
                structural: running.event.structural,
                want_focus: running.event.want_focus,
                turn_start_focus: running.turn_start_focus,
                spawns_private: running.event.spawns_private,
            });
        }

        fn handle_turn_complete(&mut self) {
            // Re-entrant guard during Applying (e.g. inside modal loop): re-post / ignore.
            if self.pump_state == PumpState::Applying {
                return;
            }
            let Some(output) = self.completed.take() else {
                return;
            };
            assert_eq!(self.pump_state, PumpState::InFlight);
            self.pump_state = PumpState::Applying;
            self.apply_depth += 1;
            assert_eq!(self.apply_depth, 1, "nested apply violated Invariant 13");

            // Track that each output is applied once.
            *self.applied_outputs.entry(output.output_id).or_insert(0) += 1;

            // Only `apply` mutates tree_version.
            if self.pump_state != PumpState::Applying {
                self.tree_mutated_outside_apply += 1;
            }
            self.tree_version += 1;
            if let Some(key) = output.control {
                self.tree_values.insert(key, output.new_value);
            }
            if output.spawns_private {
                self.private.push_front(ModelEvent {
                    control: None,
                    reported_value: None,
                    dirty_clear: None,
                    structural: false,
                    want_focus: None,
                    spawns_private: false,
                });
            }

            // Clear dirty mark if this turn was the reporting turn and no newer native
            // change superseded it.
            if let Some((key, seq)) = output.dirty_clear {
                self.dirty.clear_if_matching(key, seq);
            }

            let want_focus = output.want_focus.map(|k| (k, output.turn_start_focus));
            if self.batch.is_open() && !output.structural && want_focus.is_none() {
                self.unsynced = true;
            } else {
                self.flush_sync(want_focus);
            }

            // Clear any untracked native-dirty marks from while this turn ran.
            self.dirty.clear_inflight_untracked();

            self.apply_depth -= 1;
            self.pump_state = PumpState::Idle;

            // Batch timeout check (50 ms).
            if self.batch.expired_at(self.now) {
                if self.unsynced {
                    self.flush_sync(None);
                }
                self.batch.close();
            }

            if self.has_queued() {
                // Continue inside the existing batch (or open a fresh one if closed).
                let keep_batch = self.batch.is_open();
                self.begin_turn_if_idle(keep_batch);
            } else {
                if self.unsynced {
                    self.flush_sync(None);
                }
                self.batch.close();
            }
        }

        fn flush_sync(&mut self, want_focus: Option<(Key, u64)>) {
            self.unsynced = false;
            let before_native = self.native_values.clone();
            let before_focus = self.native_focus;
            for (&key, &tree_val) in &self.tree_values {
                if self.dirty.is_dirty(key) {
                    // Dirty guard skips controlled write!
                    continue;
                }
                self.native_values.insert(key, tree_val);
            }
            // Verify no dirty control was overwritten during flush.
            for &key in self.dirty.dirty_map().keys() {
                if self.native_values.get(&key) != before_native.get(&key) {
                    self.controlled_write_on_dirty += 1;
                }
            }
            if let Some((target, start_focus)) = want_focus {
                let focus_changed = self.dirty.focus_changed_since(start_focus);
                if !focus_changed {
                    self.native_focus = target;
                } else if self.native_focus != before_focus {
                    self.stale_focus_move += 1;
                }
            }
        }

        fn remove_message(&mut self, is_client: bool, hwnd: HWND, message: u32, key_byte: u8) {
            let mut ks = [0u8; 256];
            ks[0x10] = key_byte;
            let msg = MSG {
                hwnd,
                message,
                wParam: 0,
                lParam: 0,
                time: 0,
                pt: Default::default(),
            };
            if is_client && (self.pump_state != PumpState::Idle || !self.held.is_empty()) {
                self.held.push(msg, ks);
            } else if is_client {
                // Dispatched at Idle: may start a turn.
                self.pending.push_back(ModelEvent {
                    control: Some(1),
                    reported_value: None,
                    dirty_clear: None,
                    structural: false,
                    want_focus: None,
                    spawns_private: false,
                });
                self.begin_turn_if_idle(false);
            }
            // Non-client / paint / timer messages dispatch without touching tree or Roc.
        }

        fn sent_native_change(&mut self, key: Key, has_listener: bool, structural: bool) {
            self.next_native_val += 1;
            let val = self.next_native_val;
            self.native_values.insert(key, val);
            if self.pump_state != PumpState::Idle {
                let seq = self.dirty.mark_dirty(key);
                if has_listener {
                    self.pending.push_back(ModelEvent {
                        control: Some(key),
                        reported_value: Some(val),
                        dirty_clear: Some((key, seq)),
                        structural,
                        want_focus: None,
                        spawns_private: false,
                    });
                } else {
                    self.dirty.defer_clear_after_inflight(key, seq);
                }
            } else if has_listener {
                self.pending.push_back(ModelEvent {
                    control: Some(key),
                    reported_value: Some(val),
                    dirty_clear: None,
                    structural,
                    want_focus: None,
                    spawns_private: false,
                });
                self.begin_turn_if_idle(false);
            }
        }

        fn sent_focus_change(&mut self, key: Key) {
            self.native_focus = key;
            self.dirty.bump_focus();
        }

        fn queue_automation(&mut self, key: Key) {
            self.automation_queued.push_back(key);
        }

        fn poll_tick(&mut self) {
            if self.pump_state != PumpState::Idle {
                // Automation actions and turns must NOT run while InFlight/Applying.
                return;
            }
            if let Some(key) = self.automation_queued.pop_front() {
                if self.pump_state != PumpState::Idle {
                    self.automation_while_not_idle += 1;
                }
                self.pending.push_back(ModelEvent {
                    control: Some(key),
                    reported_value: None,
                    dirty_clear: None,
                    structural: false,
                    want_focus: None,
                    spawns_private: false,
                });
            }
            if self.has_queued() {
                self.begin_turn_if_idle(true);
            } else if self.unsynced {
                self.flush_sync(None);
                self.batch.close();
            }
        }

        fn replay_held_one(&mut self) {
            if self.pump_state != PumpState::Idle || self.modal_depth > 0 {
                return;
            }
            let Some(_held) = self.held.pop_front() else {
                return;
            };
            if self.pump_state != PumpState::Idle {
                self.replayed_while_not_idle += 1;
            }
            if self.modal_depth > 0 {
                self.replayed_in_modal += 1;
            }
            // Replaying a held message may start a new turn, stopping further replay.
            self.pending.push_back(ModelEvent {
                control: Some(2),
                reported_value: None,
                dirty_clear: None,
                structural: false,
                want_focus: None,
                spawns_private: false,
            });
            self.begin_turn_if_idle(false);
        }

        /// Assert EVERY clause of Invariant 13.
        fn assert_invariant_13(&self, context: &str) {
            // Clause 1: No event is delivered while a turn is in flight (at most 1 turn active).
            assert!(
                self.turns_running <= 1,
                "{context}: concurrent turns running = {}",
                self.turns_running
            );
            assert_eq!(
                self.in_flight.is_some(),
                self.turns_running == 1,
                "{context}: in_flight mismatch"
            );
            if self.pump_state == PumpState::Idle {
                assert_eq!(
                    self.turns_running, 0,
                    "{context}: turn running while pump is Idle"
                );
                assert!(
                    self.completed.is_none(),
                    "{context}: unapplied completion while Idle"
                );
            }

            // Clause 2: No held input reaches a control until Idle (and never inside modal loop).
            assert_eq!(
                self.replayed_while_not_idle, 0,
                "{context}: held input replayed while not Idle"
            );
            assert_eq!(
                self.replayed_in_modal, 0,
                "{context}: held input replayed inside modal loop"
            );

            // Clause 3: Each output is applied once, never nested, before the next delivery.
            assert_eq!(self.apply_depth, 0, "{context}: nested apply left open");
            for (&id, &count) in &self.applied_outputs {
                assert_eq!(
                    count, 1,
                    "{context}: output {id} applied {count} times (expected 1)"
                );
            }

            // Clause 4: A controlled write never lands on a native-dirty control,
            // and automation actions never drain while not Idle.
            assert_eq!(
                self.controlled_write_on_dirty, 0,
                "{context}: controlled write landed on native-dirty control"
            );
            assert_eq!(
                self.stale_focus_move, 0,
                "{context}: stale programmatic focus move landed"
            );
            assert_eq!(
                self.automation_while_not_idle, 0,
                "{context}: automation action drained while not Idle"
            );

            // Clause 5: Tree version changes only in `apply`.
            assert_eq!(
                self.tree_mutated_outside_apply, 0,
                "{context}: tree mutated outside apply"
            );

            // Clause 6: When pump is Idle with an empty queue, nothing is unsynced.
            if self.pump_state == PumpState::Idle && !self.has_queued() {
                assert!(
                    !self.unsynced,
                    "{context}: pump is Idle with empty queue but unsynced=true"
                );
                assert!(
                    !self.batch.is_open(),
                    "{context}: pump is Idle with empty queue but batch is still open"
                );
            }
        }
    }

    /// Randomized pump interleaving test covering hundreds of traces across
    /// Idle/InFlight/Applying, incoming/private events, held client input,
    /// sent native changes, focus shifts, automation actions, modal loops,
    /// structural/non-structural outputs, and 50 ms batch timeouts.
    #[test]
    fn randomized_pump_interleavings_preserve_invariant_13() {
        let seed = rng::seed();
        let traces = rng::iterations(300).max(250) as u64;
        for trace in 0..traces {
            let mut rng = Rng::case(seed, trace);
            let mut h = InterleavingHarness::new();
            let context = format!("ROC_HOST_SEED={seed:#x} trace {trace}");
            let steps = 80 + rng.index(80);
            for step in 0..steps {
                let step_ctx = format!("{context} step {step}");
                match rng.index(14) {
                    // Incoming worker completion arrives.
                    0 | 1 => {
                        let control = if rng.index(2) == 0 {
                            Some(rng.index(4) + 1)
                        } else {
                            None
                        };
                        let want_focus = if rng.index(5) == 0 {
                            Some(rng.index(4) + 1)
                        } else {
                            None
                        };
                        h.pending.push_back(ModelEvent {
                            control,
                            reported_value: None,
                            dirty_clear: None,
                            structural: rng.index(4) == 0,
                            want_focus,
                            spawns_private: rng.index(6) == 0,
                        });
                    }
                    // Pump timer tick (`poll`).
                    2 | 3 => h.poll_tick(),
                    // Engine thread finishes the in-flight turn.
                    4 | 5 => h.engine_finishes_turn(),
                    // `TURN_COMPLETE` arrives on pump window (even inside modal loop).
                    6 | 7 => h.handle_turn_complete(),
                    // Window thread removes a message from Win32 queue.
                    8 => {
                        let is_client = rng.index(3) != 0;
                        let hwnd = ((rng.index(2) + 1) * 0x100) as HWND;
                        let msg = if is_client {
                            *rng.pick(&[WM_MOUSEMOVE, WM_KEYDOWN, WM_LBUTTONDOWN])
                        } else {
                            *rng.pick(&[WM_PAINT, WM_NCLBUTTONDOWN, WM_TIMER])
                        };
                        let key_byte = if rng.index(2) == 0 { 0x80 } else { 0 };
                        h.remove_message(is_client, hwnd, msg, key_byte);
                    }
                    // Sent native control notification (e.g. EN_CHANGE / IME / check).
                    9 => {
                        let key = rng.index(4) + 1;
                        let has_listener = rng.index(4) != 0;
                        let structural = rng.index(5) == 0;
                        h.sent_native_change(key, has_listener, structural);
                    }
                    // Sent native focus/activation change.
                    10 => {
                        let key = rng.index(4) + 1;
                        h.sent_focus_change(key);
                    }
                    // UI Automation action queued.
                    11 => {
                        let key = rng.index(4) + 1;
                        h.queue_automation(key);
                    }
                    // Modal loop enter / exit.
                    12 => {
                        if h.modal_depth == 0 || rng.index(3) == 0 {
                            h.modal_depth += 1;
                        } else {
                            h.modal_depth -= 1;
                        }
                    }
                    // Advance clock and/or replay held input.
                    _ => {
                        let advance_ms = *rng.pick(&[1u64, 10, 25, 55]);
                        h.now += Duration::from_millis(advance_ms);
                        h.replay_held_one();
                    }
                }
                h.assert_invariant_13(&step_ctx);
            }

            // Progress check: exit modal loops, drain all queued turns, automation,
            // and held input; everything must settle cleanly to Idle with no
            // stranded dirty marks, outputs, or unsynced state.
            h.modal_depth = 0;
            let mut drain_guard = 0usize;
            while h.pump_state != PumpState::Idle
                || h.has_queued()
                || !h.held.is_empty()
                || !h.automation_queued.is_empty()
            {
                drain_guard += 1;
                assert!(
                    drain_guard < 5_000,
                    "{context}: pump failed to make progress"
                );
                if h.in_flight.is_some() {
                    h.engine_finishes_turn();
                }
                if h.completed.is_some() {
                    h.handle_turn_complete();
                }
                if h.pump_state == PumpState::Idle {
                    if !h.held.is_empty() {
                        h.replay_held_one();
                    } else {
                        h.poll_tick();
                    }
                }
                h.assert_invariant_13(&format!("{context} drain {drain_guard}"));
            }

            assert_eq!(h.pump_state, PumpState::Idle, "{context}");
            assert!(!h.unsynced, "{context}");
            assert!(!h.batch.is_open(), "{context}");
            assert!(h.held.is_empty(), "{context}");
            assert!(
                h.dirty.dirty_map().is_empty(),
                "{context}: leaked dirty marks"
            );
            assert_eq!(
                h.native_values, h.tree_values,
                "{context}: final reconciliation mismatch"
            );
        }
    }

    /// Verify a real background `EngineThread` executes on a distinct OS thread,
    /// posts `TURN_COMPLETE` to a real message-only pump HWND, returns `Op::RocTurn`
    /// and `Span::Turn` metrics, and joins cleanly on drop.
    #[test]
    fn engine_thread_executes_off_ui_thread_and_posts_turn_complete() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, Ordering};
        use windows_sys::Win32::UI::WindowsAndMessaging::{PM_REMOVE, PeekMessageW};

        crate::window::register_test_class();
        let pump = crate::window::create_pump().unwrap();
        let ui_thread = std::thread::current().id();
        let ran_on_different_thread = Arc::new(AtomicBool::new(false));
        let dropped_on_engine_thread = Arc::new(AtomicBool::new(false));

        struct DropProbe {
            ui_thread: std::thread::ThreadId,
            dropped_on_engine: Arc<AtomicBool>,
        }
        impl Drop for DropProbe {
            fn drop(&mut self) {
                if std::thread::current().id() != self.ui_thread {
                    self.dropped_on_engine.store(true, Ordering::Release);
                }
            }
        }

        let probe = DropProbe {
            ui_thread,
            dropped_on_engine: Arc::clone(&dropped_on_engine_thread),
        };
        let ran_flag = Arc::clone(&ran_on_different_thread);
        let thread = EngineThread::from_runner(pump.0, move |event| {
            let _keep = &probe;
            if std::thread::current().id() != ui_thread {
                ran_flag.store(true, Ordering::Release);
            }
            let Event::Turn { handler, .. } = event else {
                return Ok(vec![0]);
            };
            std::thread::sleep(Duration::from_millis(2));
            Ok(vec![0, handler as u8])
        })
        .unwrap();

        let mut executor = TurnExecutor::EngineThread(thread);
        assert!(executor.is_async());
        let immediate = executor
            .begin_turn(
                Event::Turn {
                    node: 1,
                    handler: 7,
                    payload: Vec::new(),
                },
                0,
            )
            .unwrap();
        assert!(immediate.is_none(), "EngineThread must be asynchronous");

        // Wait for TURN_COMPLETE to land on the pump HWND.
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut msg = MSG::default();
        let mut saw_turn_complete = false;
        while Instant::now() < deadline {
            // SAFETY: Peeks messages for our test thread's pump HWND.
            if unsafe { PeekMessageW(&mut msg, pump.0, TURN_COMPLETE, TURN_COMPLETE, PM_REMOVE) }
                != 0
            {
                saw_turn_complete = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        assert!(
            saw_turn_complete,
            "expected TURN_COMPLETE posted to pump HWND"
        );
        assert!(ran_on_different_thread.load(Ordering::Acquire));

        let completion = executor
            .try_take_completion()
            .expect("completion must be ready when TURN_COMPLETE arrives");
        assert_eq!(completion.output.unwrap(), vec![0, 7]);
        assert_eq!(completion.metrics.roc_turns, 1);
        assert_eq!(completion.metrics.turn_calls, 1);
        assert!(completion.metrics.turn_ticks > 0);

        // Dropping the executor must join the engine thread and drop its state there.
        drop(executor);
        assert!(dropped_on_engine_thread.load(Ordering::Acquire));
    }

    /// Verify `EngineThread` reserves enough stack space for deep Roc UI turns
    /// (> 4 MiB of live stack frames, which overflows Windows Rust's 2 MiB
    /// default thread stack).
    #[test]
    fn engine_thread_handles_deep_stack_usage_beyond_default_2_mib() {
        use windows_sys::Win32::UI::WindowsAndMessaging::{PM_REMOVE, PeekMessageW};

        const PAGES_PER_FRAME: usize = 16; // 16 * 4 KiB = 64 KiB per frame
        const FRAME_BYTES: usize = PAGES_PER_FRAME * 4096;
        // 65 frames * 64 KiB = 4,160 KiB (> 4 MiB) of live stack.
        const DEPTH: usize = 64;
        const SEED: u8 = 0x5A;

        #[inline(never)]
        fn touch_stack_frames(depth: usize, seed: u8) -> u8 {
            let mut buf = [0u8; FRAME_BYTES];
            for (i, slot) in buf.iter_mut().step_by(4096).enumerate() {
                *slot = seed.wrapping_add(i as u8).wrapping_add(depth as u8);
            }
            std::hint::black_box(&buf);
            if depth == 0 {
                buf[(PAGES_PER_FRAME - 1) * 4096]
            } else {
                let child = touch_stack_frames(depth - 1, seed.wrapping_add(1));
                std::hint::black_box(buf[(PAGES_PER_FRAME - 1) * 4096]).wrapping_add(child)
            }
        }

        let expected: u8 = (0..=DEPTH).fold(0u8, |acc, step| {
            let depth = DEPTH - step;
            let seed = SEED.wrapping_add(step as u8);
            let page_val = seed
                .wrapping_add((PAGES_PER_FRAME - 1) as u8)
                .wrapping_add(depth as u8);
            acc.wrapping_add(page_val)
        });

        crate::window::register_test_class();
        let pump = crate::window::create_pump().unwrap();
        let thread = EngineThread::from_runner(pump.0, move |_event| {
            let checksum = touch_stack_frames(DEPTH, SEED);
            Ok(vec![0, checksum])
        })
        .unwrap();

        let mut executor = TurnExecutor::EngineThread(thread);
        executor
            .begin_turn(
                Event::Turn {
                    node: 1,
                    handler: 1,
                    payload: Vec::new(),
                },
                0,
            )
            .unwrap();

        let deadline = Instant::now() + Duration::from_secs(5);
        let mut msg = MSG::default();
        let mut saw_turn_complete = false;
        while Instant::now() < deadline {
            // SAFETY: Peeks messages for our test thread's pump HWND.
            if unsafe { PeekMessageW(&mut msg, pump.0, TURN_COMPLETE, TURN_COMPLETE, PM_REMOVE) }
                != 0
            {
                saw_turn_complete = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        assert!(
            saw_turn_complete,
            "expected TURN_COMPLETE posted to pump HWND"
        );

        let completion = executor
            .try_take_completion()
            .expect("completion must be ready when TURN_COMPLETE arrives");
        assert_eq!(completion.output.unwrap(), vec![0, expected]);
    }
}
