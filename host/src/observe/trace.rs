//! The producers' side of the `trace` table: one numbered record for each
//! crossing between the app and the host. See docs/observatory.adoc.
//!
//! A producer builds an `Event` and calls `emit` at the point of effect:
//! where the thing the record describes takes place, and inside the lock
//! that orders it where there is one. The summary lane numbers the record
//! as it enters (`buffer`), so numbers given under one lock are in that
//! lock's order.
//!
//! ```ignore
//! if trace::on() {
//!     trace::point("effect.requested").effect(id, kind).bytes(n).emit();
//! }
//! ```
//!
//! Work that takes time is a `begin` and an `end`. The `end` names its
//! `begin` by `seq`; a record made between them on the same thread names
//! the `begin` as its `span` when the producer has entered it with
//! `enter`.
//!
//! Levels: `Boundary` records are kept whenever a session records. `Debug`
//! records (built with `.debug()`) are the host's internal steps, kept
//! only when the session asked for them; check `debug()` before building
//! one.

use super::json::Object;
use super::packet::{Phase, Record, Scope, TraceEvent, TraceLevel};
use std::borrow::Cow;
use std::cell::Cell;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::{Mutex, PoisonError};

static LEVEL: AtomicU8 = AtomicU8::new(TraceLevel::Boundary as u8);

pub(super) fn set_level(level: TraceLevel) {
    LEVEL.store(level as u8, Ordering::Relaxed);
    open_runs().clear();
}

/// The running session's trace level.
pub(crate) fn level() -> TraceLevel {
    if LEVEL.load(Ordering::Relaxed) >= TraceLevel::Debug as u8 {
        TraceLevel::Debug
    } else {
        TraceLevel::Boundary
    }
}

/// Whether boundary records are kept: a session is recording.
#[inline(always)]
pub(crate) fn on() -> bool {
    super::on()
}

/// Whether the host's internal steps are kept too.
#[inline(always)]
pub(crate) fn debug() -> bool {
    super::on() && LEVEL.load(Ordering::Relaxed) >= TraceLevel::Debug as u8
}

thread_local! {
    /// The `seq` of the `begin` this thread is inside, 0 for none.
    static SPAN: Cell<u64> = const { Cell::new(0) };
    /// The id of the turn this thread is inside, 0 for none. It outlasts
    /// `observe::current_turn`, which covers the Roc call alone: the host
    /// applies a turn's results after the call returns.
    static SPAN_TURN: Cell<u64> = const { Cell::new(0) };
}

/// The `begin` this thread is inside.
pub(crate) fn current_span() -> u64 {
    SPAN.try_with(Cell::get).unwrap_or(0)
}

/// Enter the span that `begin` opened, returning the one to restore.
pub(crate) fn enter(begin: u64) -> u64 {
    SPAN.try_with(|span| span.replace(begin)).unwrap_or(0)
}

/// Enter turn `turn`, whose `begin` is `begin`; `(0, 0)` leaves it.
pub(crate) fn enter_turn(begin: u64, turn: u64) {
    let _ = SPAN.try_with(|span| span.set(begin));
    let _ = SPAN_TURN.try_with(|span| span.set(turn));
}

/// An effect run in progress: its effect, the `seq` of its `begin`, and
/// the hosted call its job is inside, as the call's name and `begin`.
struct OpenRun {
    id: u32,
    kind: u16,
    begin: u64,
    call: Option<(&'static str, u64)>,
}

/// The effect runs in progress. Shutdown closes the ones still open, and a
/// run that ends after that is not ended twice. Few runs are open at once
/// (the thread ceiling), so a list is enough.
static OPEN_RUNS: Mutex<Vec<OpenRun>> = Mutex::new(Vec::new());

fn open_runs() -> std::sync::MutexGuard<'static, Vec<OpenRun>> {
    OPEN_RUNS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Record the `begin` of effect `id`'s run. Returns the `seq` its end
/// names, 0 when no session records.
pub(crate) fn run_begin(id: u32, kind: u16) -> u64 {
    if !on() {
        return 0;
    }
    let seq = begin("effect.run").effect(id, kind).emit();
    if seq != 0 {
        open_runs().push(OpenRun {
            id,
            kind,
            begin: seq,
            call: None,
        });
    }
    seq
}

/// End `run`: first the hosted call its job never returned from, if it
/// was stopped inside one, then the run itself.
fn close(run: &OpenRun, bytes: u64, outcome: &'static str) {
    if let Some((name, call)) = run.call {
        end(name, call)
            .effect(run.id, run.kind)
            .outcome("abandoned")
            .emit();
    }
    end("effect.run", run.begin)
        .effect(run.id, run.kind)
        .bytes(bytes)
        .outcome(outcome)
        .emit();
}

/// Record the `end` of the run that `begin` (from `run_begin`) started,
/// unless shutdown already closed it.
pub(crate) fn run_end(begin: u64, _id: u32, _kind: u16, bytes: u64, outcome: &'static str) {
    if begin == 0 || !on() {
        return;
    }
    let open = {
        let mut runs = open_runs();
        let at = runs.iter().position(|run| run.begin == begin);
        at.map(|at| runs.swap_remove(at))
    };
    if let Some(run) = open {
        close(&run, bytes, outcome);
    }
}

/// The host is shutting down: every run still open ends `abandoned`.
/// Returns how many there were.
pub(crate) fn abandon_open_runs() -> usize {
    let mut runs = std::mem::take(&mut *open_runs());
    runs.sort_by_key(|run| run.begin);
    for run in &runs {
        close(run, 0, "abandoned");
    }
    runs.len()
}

/// Record the `begin` of the hosted call `name`, made by the job of
/// effect `run` when there is one. Returns what `call_end` takes: the
/// `seq`, and whether the run now holds the call open.
pub(crate) fn call_begin(run: Option<u32>, kind: u16, name: &'static str) -> (u64, bool) {
    let Some(id) = run else {
        return (begin(name).emit(), false);
    };
    let seq = begin(name).in_run(id, kind).emit();
    let held = seq != 0
        && open_runs()
            .iter_mut()
            .find(|open| open.id == id)
            .map(|open| open.call = Some((name, seq)))
            .is_some();
    (seq, held)
}

/// Record the `end` of a hosted call that returned, unless its run ended
/// first and closed it.
pub(crate) fn call_end(
    run: Option<u32>,
    kind: u16,
    name: &'static str,
    (begin, held): (u64, bool),
) {
    if begin == 0 {
        return;
    }
    let Some(id) = run else {
        end(name, begin).emit();
        return;
    };
    let open = !held
        || open_runs()
            .iter_mut()
            .find(|open| open.id == id && open.call == Some((name, begin)))
            .map(|open| open.call = None)
            .is_some();
    if open {
        end(name, begin).in_run(id, kind).emit();
    }
}

/// A trace record being built.
pub(crate) struct Event {
    event: Box<TraceEvent>,
    span_given: bool,
    turn_given: bool,
}

fn event(phase: Phase, name: Cow<'static, str>) -> Event {
    Event {
        event: Box::new(TraceEvent {
            seq: 0,
            at: 0,
            scope: Scope::Host,
            phase,
            level: TraceLevel::Boundary,
            name,
            span: 0,
            turn: 0,
            effect_id: 0,
            kind: 0,
            bytes: 0,
            outcome: Cow::Borrowed(""),
            payload: String::new(),
        }),
        span_given: false,
        turn_given: false,
    }
}

/// An instant.
pub(crate) fn point(name: &'static str) -> Event {
    event(Phase::Point, Cow::Borrowed(name))
}

/// The start of work that takes time. `emit` returns the `seq` its `end`
/// names.
pub(crate) fn begin(name: &'static str) -> Event {
    event(Phase::Begin, Cow::Borrowed(name))
}

/// The end of the work `begin` (a `seq`) started.
pub(crate) fn end(name: &'static str, begin: u64) -> Event {
    event(Phase::End, Cow::Borrowed(name)).span(begin)
}

/// An instant the app recorded under its own `name`.
pub(crate) fn app_point(name: String) -> Event {
    let mut event = event(Phase::Point, Cow::Owned(name));
    event.event.scope = Scope::App;
    event
}

impl Event {
    /// One of the host's internal steps.
    pub(crate) fn debug(mut self) -> Event {
        self.event.level = TraceLevel::Debug;
        self
    }

    /// The effect the record is about.
    pub(crate) fn effect(mut self, id: u32, kind: u16) -> Event {
        self.event.effect_id = id;
        self.event.kind = kind;
        self
    }

    pub(crate) fn bytes(mut self, bytes: u64) -> Event {
        self.event.bytes = bytes;
        self
    }

    pub(crate) fn outcome(mut self, outcome: &'static str) -> Event {
        self.event.outcome = Cow::Borrowed(outcome);
        self
    }

    pub(crate) fn payload(mut self, payload: Object) -> Event {
        self.event.payload = payload.finish();
        self
    }

    /// The value an app recorded, as the record's whole payload: the
    /// value's own JSON, or what the session's payload setting keeps of
    /// it.
    pub(crate) fn app_value(mut self, json: &str) -> Event {
        self.event.payload = super::json::app_value(json);
        self
    }

    /// About effect `id`, and inside its run when one is open and the
    /// record is not an `end`.
    pub(crate) fn in_run(mut self, id: u32, kind: u16) -> Event {
        self.event.effect_id = id;
        self.event.kind = kind;
        if self.event.phase != Phase::End {
            let run = open_runs()
                .iter()
                .rev()
                .find(|open| open.id == id)
                .map_or(0, |open| open.begin);
            self.event.span = run;
            self.span_given = true;
        }
        self
    }

    /// The `begin` the record belongs to, in place of the thread's own.
    pub(crate) fn span(mut self, begin: u64) -> Event {
        self.event.span = begin;
        self.span_given = true;
        self
    }

    /// The turn or job the record belongs to, in place of the thread's.
    pub(crate) fn turn(mut self, turn: u64) -> Event {
        self.event.turn = turn;
        self.turn_given = true;
        self
    }

    /// When it happened (`work::ticks()`), in place of now.
    pub(crate) fn at(mut self, ticks: u64) -> Event {
        self.event.at = ticks;
        self
    }

    /// Record it. Returns its `seq`, or 0 when it was not recorded
    /// because no session keeps records of its level.
    pub(crate) fn emit(self) -> u64 {
        let Event {
            mut event,
            span_given,
            turn_given,
        } = self;
        let kept = match event.level {
            TraceLevel::Boundary => on(),
            TraceLevel::Debug => debug(),
        };
        if !kept {
            return 0;
        }
        if event.at == 0 {
            event.at = crate::work::ticks();
        }
        if !span_given {
            event.span = current_span();
        }
        if !turn_given {
            event.turn = match super::current_turn() {
                0 => SPAN_TURN.try_with(Cell::get).unwrap_or(0),
                turn => turn,
            };
        }
        super::buffer::emit(&Record::Trace(event))
    }

    /// Record it as the trace's last record.
    pub(super) fn emit_last(self) -> u64 {
        let mut event = self.event;
        event.at = crate::work::ticks();
        super::buffer::emit_end(&Record::Trace(event))
    }
}

/// The stable name of an effect kind, the `kind` a service request
/// carries. An unknown kind is `kind-N`, so a capture from a newer app
/// still says which it was.
pub(crate) fn kind_name(kind: u16) -> Cow<'static, str> {
    Cow::Borrowed(match kind {
        0 => return Cow::Borrowed(""),
        1 => "http",
        2 | 17 => "storage-get",
        3 => "timer",
        4 => "interval",
        8 => "worker",
        11 | 13 | 14 => "file",
        16 => "media",
        19 => "clipboard-read",
        21 => "random",
        22 => "environment",
        23 => "worker-capacity",
        40 | 47 => "folder-list",
        41 => "image-decode",
        42 => "clock",
        43 => "regional",
        44 => "timestamp-format",
        45 | 46 => "folder-write",
        48 => "file-path",
        49 => "bookmark",
        50 => "open-bookmark",
        51 => "open-folder",
        52 => "open-file",
        59 | 60 => "file-picker",
        61 => "machine-id",
        62 => "locale-info",
        64 => "canvas-copy-image",
        65 => "save-file",
        123 => "canvas-export-png",
        184 => "stream",
        208 => "notification-send",
        209 => "notification-dismiss",
        210 => "notification-clear",
        211 => "notification-events",
        212 => "notification-status",
        216 | 217 => "print",
        218 | 219 => "print-preview",
        224 => "activations",
        262 => "clipboard-watch",
        263 => "clipboard-read-text",
        264 => "clipboard-read-image",
        300 => "telemetry-system",
        301 => "telemetry-watch",
        302 => "telemetry-processes",
        320 => "serial-watch",
        321 => "hid-watch",
        340 => "audio-open",
        341 => "audio-watch",
        342 => "audio-devices",
        other => return Cow::Owned(format!("kind-{other}")),
    })
}

/// The stable name of a service command's kind. Commands number their
/// kinds apart from requests: 63 is a save here and nothing there.
pub(crate) fn command_name(kind: u16) -> Cow<'static, str> {
    Cow::Borrowed(match kind {
        63 => "save-as",
        102 => "window-title",
        103 => "storage-set",
        104 => "storage-remove",
        105 => "session-set",
        106 => "session-remove",
        120 => "raster-bind",
        121 => "buffer",
        122 => "scene-scroll",
        232 => "tray-quit",
        233 => "tray-force-quit",
        343 => "audio",
        360 => "video-bind",
        APP_EVENT_KIND => "trace-event",
        other => return Cow::Owned(format!("command-{other}")),
    })
}

/// The service command an app's `Trace.event` sends.
pub(crate) const APP_EVENT_KIND: u16 = 400;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_recorded_without_a_session() {
        let _session = crate::observe::tests::session_lock();
        assert_eq!(point("turn").emit(), 0);
        assert_eq!(begin("turn").debug().emit(), 0);
        assert_eq!(run_begin(7, 1), 0);
        run_end(0, 7, 1, 0, "ok");
        assert_eq!(abandon_open_runs(), 0);
        assert_eq!(enter(5), 0);
        assert_eq!(current_span(), 5);
        assert_eq!(enter(0), 5);
    }

    #[test]
    fn kinds_have_names() {
        assert_eq!(kind_name(1), "http");
        assert_eq!(kind_name(0), "");
        assert_eq!(kind_name(999), "kind-999");
        assert_eq!(kind_name(224), "activations");
        // Commands and requests number their kinds apart.
        assert_eq!(command_name(63), "save-as");
        assert_eq!(kind_name(63), "kind-63");
        assert_eq!(command_name(APP_EVENT_KIND), "trace-event");
        assert_eq!(command_name(999), "command-999");
    }
}
