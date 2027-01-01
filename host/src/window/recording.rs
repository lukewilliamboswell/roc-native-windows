//! The UI thread's observatory records: ticks, turns, syncs and input
//! latency. See docs/observatory.adoc.
//!
//! Every entry point checks `observe::on()` (one relaxed load) before it
//! reads a counter, takes a snapshot or allocates, so a host that is not
//! recording pays only that load.

use crate::Event;
use crate::observe::{self, AllocTotals, Detail, FindingKind, Record, TickKind, TurnKind};
use crate::wire::{Changes, EFFECT_NODE, Key, Tree};
use crate::work::{self, Op, Span, Spans, Work, sentry, ticks};
use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, VecDeque};

thread_local! {
    /// The tick running on this thread, 0 outside one.
    static TICK: Cell<u64> = const { Cell::new(0) };
    /// The last tick this thread opened, for messages that open one.
    static LAST_TICK: Cell<u64> = const { Cell::new(0) };
    static EFFECTS_STARTED: Cell<u32> = const { Cell::new(0) };
    static EFFECTS_COMPLETED: Cell<u32> = const { Cell::new(0) };
    /// Timestamp (`ticks()`) of the first `effect_requested()` inside the active UI turn.
    static TURN_FIRST_EFFECT_TICK: Cell<u64> = const { Cell::new(0) };
    /// The turn whose commands the next `App::apply` runs, for the
    /// `commands` rows. Taken by that apply.
    static COMMAND_TURN: Cell<u64> = const { Cell::new(0) };
    /// Input messages waiting for their turn, sync and paint.
    static INPUTS: RefCell<VecDeque<observe::Input>> = const { RefCell::new(VecDeque::new()) };
    /// Allocation deltas merged back from the UI engine thread so ticks
    /// capture turns that executed off the window thread.
    static REMOTE_ALLOC_BYTES: Cell<u64> = const { Cell::new(0) };
    static REMOTE_ALLOC_CALLS: Cell<u64> = const { Cell::new(0) };
    static REMOTE_ALLOC_FREES: Cell<u64> = const { Cell::new(0) };
}

/// The tick running on this thread, 0 outside one.
pub(super) fn current_tick() -> u64 {
    TICK.with(Cell::get)
}

/// The last tick this thread opened.
pub(super) fn last_tick() -> u64 {
    LAST_TICK.with(Cell::get)
}

/// One UI-thread unit of work. Open with `tick`; the row is written when
/// the outermost scope drops.
pub(super) struct TickScope(Option<TickStart>);

struct TickStart {
    id: u64,
    kind: TickKind,
    at: u64,
    work: Work,
    spans: Spans,
    alloc: AllocTotals,
    remote_alloc: (u64, u64, u64),
    started: u32,
    completed: u32,
}

/// Open a tick of `kind`, unless one is already running on this thread
/// (a delivery inside a poll belongs to the poll) or nothing records.
#[inline]
pub(super) fn tick(kind: TickKind) -> TickScope {
    if !observe::on() || current_tick() != 0 {
        return TickScope(None);
    }
    TickScope(Some(open_tick(kind)))
}

#[cold]
fn open_tick(kind: TickKind) -> TickStart {
    let id = observe::next_id();
    TICK.with(|tick| tick.set(id));
    LAST_TICK.with(|tick| tick.set(id));
    TickStart {
        id,
        kind,
        at: ticks(),
        work: Work::now(),
        spans: Spans::now(),
        alloc: AllocTotals::now(),
        remote_alloc: (
            REMOTE_ALLOC_BYTES.with(Cell::get),
            REMOTE_ALLOC_CALLS.with(Cell::get),
            REMOTE_ALLOC_FREES.with(Cell::get),
        ),
        started: EFFECTS_STARTED.with(Cell::get),
        completed: EFFECTS_COMPLETED.with(Cell::get),
    }
}

impl Drop for TickScope {
    fn drop(&mut self) {
        if let Some(start) = self.0.take() {
            close_tick(start);
        }
    }
}

#[cold]
fn close_tick(start: TickStart) {
    TICK.with(|tick| tick.set(0));
    let end = ticks();
    let work = Work::since(start.work);
    let spans = Spans::since(start.spans);
    let alloc = AllocTotals::since(start.alloc);
    let remote_bytes = REMOTE_ALLOC_BYTES
        .with(Cell::get)
        .wrapping_sub(start.remote_alloc.0);
    let remote_calls = REMOTE_ALLOC_CALLS
        .with(Cell::get)
        .wrapping_sub(start.remote_alloc.1);
    let remote_frees = REMOTE_ALLOC_FREES
        .with(Cell::get)
        .wrapping_sub(start.remote_alloc.2);
    observe::emit(Record::Tick(observe::Tick {
        id: start.id,
        kind: Some(start.kind),
        start: start.at,
        end,
        turn: spans.ticks(Span::Turn),
        apply: spans.ticks(Span::Apply),
        sync: spans.ticks(Span::Sync),
        layout: spans.ticks(Span::Layout),
        arrange: spans.ticks(Span::Arrange),
        paint: spans.ticks(Span::Paint),
        turns: work.get(Op::RocTurn) as u32,
        command_bytes: work.get(Op::CommandBytes),
        effects_started: EFFECTS_STARTED.with(Cell::get).wrapping_sub(start.started),
        effects_completed: EFFECTS_COMPLETED
            .with(Cell::get)
            .wrapping_sub(start.completed),
        rasters_queued: work.get(Op::RasterQueued) as u32,
        alloc_bytes: alloc.bytes.wrapping_add(remote_bytes),
        alloc_calls: alloc.calls.wrapping_add(remote_calls),
        free_calls: alloc.frees.wrapping_add(remote_frees),
        live_bytes: alloc.live,
        peak_live_bytes: alloc.peak,
    }));
    expire_inputs(end);
    observe::flush_thread();
}

/// The app asked for an effect (command opcode 32).
#[inline]
pub(super) fn effect_requested() {
    if observe::on() {
        EFFECTS_STARTED.with(|count| count.set(count.get().wrapping_add(1)));
        TURN_FIRST_EFFECT_TICK.with(|slot| {
            if slot.get() == 0 && observe::current_turn() != 0 {
                slot.set(ticks());
            }
        });
    }
}

pub(super) struct BatchedAnswer {
    effect_id: u64,
    effect_kind: u16,
    payload_bytes: u32,
    ends: bool,
}

/// One Roc turn being timed: open it before the engine call, call
/// `begin_apply` when the engine returns to transition into apply/sync,
/// and `finish` once `apply` (including native sync & effects) completes.
pub(super) struct TurnScope {
    id: u64,
    tick: u64,
    kind: TurnKind,
    start: u64,
    node: u32,
    handler: u32,
    effect_id: u64,
    /// The answered effect's kind, when `Effects` still knows it.
    effect_kind: u16,
    payload_bytes: u32,
    /// An effect answer's last message (`service_answer` ends flag).
    ends: bool,
    answers: u32,
    extra_answers: Vec<BatchedAnswer>,
    alloc: AllocTotals,
    remote_alloc: Option<AllocTotals>,
    command_bytes: usize,
    engine_ticks: u64,
    apply_start: u64,
    effects_before: u32,
    coalesced: bool,
    outer_turn: u64,
}

/// Open a turn for `event`, or the mount when it is `None`. `None` when
/// nothing records.
#[inline]
pub(super) fn turn(event: Option<&Event>, coalesced: bool) -> Option<TurnScope> {
    observe::on().then(|| open_turn(event, coalesced, true))
}

/// Open a turn that will execute on the dedicated engine thread. Unlike
/// `turn`, this leaves the window thread's `current_turn` untouched so UI
/// thread work while `InFlight` is not attributed to the Roc turn.
#[inline]
pub(super) fn turn_remote(event: Option<&Event>, coalesced: bool) -> Option<TurnScope> {
    observe::on().then(|| open_turn(event, coalesced, false))
}

#[cold]
fn open_turn(event: Option<&Event>, coalesced: bool, local: bool) -> TurnScope {
    let (kind, node, handler, effect_id, payload): (TurnKind, u32, u32, u64, &[u8]) = match event {
        None => (TurnKind::Mount, 0, 0, 0, &[]),
        Some(Event::Turn {
            node,
            handler,
            payload,
        }) => {
            let kind = if *node != EFFECT_NODE {
                TurnKind::Event
            } else if payload.first() == Some(&255) {
                TurnKind::Opportunity
            } else if payload.as_slice() == [254] {
                TurnKind::Private
            } else {
                TurnKind::EffectAnswer
            };
            let effect_id = if kind == TurnKind::EffectAnswer {
                u64::from(*handler)
            } else {
                0
            };
            (kind, *node, *handler, effect_id, payload)
        }
        Some(Event::Files {
            node,
            handler,
            record,
            ..
        }) => (TurnKind::Handles, *node, *handler, 0, record),
        Some(Event::Answer { id, record, .. }) => (TurnKind::EffectAnswer, 0, 0, *id, record),
    };
    let answer = kind == TurnKind::EffectAnswer;
    let id = observe::next_id();
    TurnScope {
        id,
        tick: current_tick(),
        kind,
        start: ticks(),
        node,
        handler,
        effect_id,
        effect_kind: 0,
        payload_bytes: payload.len() as u32,
        // A service answer is [32, ends, ...]; anything else answers once.
        ends: answer && (payload.first() != Some(&32) || payload.get(1) == Some(&1)),
        answers: u32::from(answer),
        extra_answers: Vec::new(),
        alloc: AllocTotals::now(),
        remote_alloc: None,
        command_bytes: 0,
        engine_ticks: 0,
        apply_start: 0,
        effects_before: 0,
        coalesced,
        outer_turn: if local {
            observe::set_current_turn(id)
        } else {
            0
        },
    }
}

impl TurnScope {
    /// The observatory turn id, passed to the engine thread so remote
    /// allocations are attributed to this turn.
    pub(super) fn id(&self) -> u64 {
        self.id
    }

    /// The id of the effect this turn answers, if it answers one.
    pub(super) fn effect_id(&self) -> Option<u64> {
        (self.kind == TurnKind::EffectAnswer).then_some(self.effect_id)
    }

    /// Name the answered effect's kind for its `delivered` row.
    pub(super) fn set_effect_kind(&mut self, kind: Option<u16>) {
        self.effect_kind = kind.unwrap_or(0);
    }

    /// Record an additional answer collected into the same settled batch.
    pub(super) fn push_answer(&mut self, effect_id: u64, effect_kind: Option<u16>, payload: &[u8]) {
        let len = payload.len() as u32;
        self.payload_bytes = self.payload_bytes.saturating_add(len);
        self.answers = self.answers.saturating_add(1);
        let ends = payload.first() != Some(&32) || payload.get(1) == Some(&1);
        self.extra_answers.push(BatchedAnswer {
            effect_id,
            effect_kind: effect_kind.unwrap_or(0),
            payload_bytes: len,
            ends,
        });
    }

    /// Transition from engine execution to `App::apply_with_focus`: keeps this
    /// turn active on the UI thread (`observe::current_turn() == self.id`),
    /// captures `engine_ticks` / `alloc`, and arms `COMMAND_TURN` & effect tracking.
    #[cold]
    pub(super) fn begin_apply(
        &mut self,
        command_bytes: usize,
        engine_end: u64,
        remote_engine_ticks: u64,
        remote_alloc: Option<AllocTotals>,
    ) {
        self.command_bytes = command_bytes;
        if let Some(alloc) = remote_alloc {
            REMOTE_ALLOC_BYTES.with(|cell| cell.set(cell.get().wrapping_add(alloc.bytes)));
            REMOTE_ALLOC_CALLS.with(|cell| cell.set(cell.get().wrapping_add(alloc.calls)));
            REMOTE_ALLOC_FREES.with(|cell| cell.set(cell.get().wrapping_add(alloc.frees)));
            self.remote_alloc = Some(alloc);
            self.engine_ticks = remote_engine_ticks;
            self.outer_turn = observe::set_current_turn(self.id);
        } else {
            self.engine_ticks = engine_end.saturating_sub(self.start);
        }
        self.apply_start = ticks();
        self.effects_before = EFFECTS_STARTED.with(Cell::get);
        TURN_FIRST_EFFECT_TICK.with(|slot| slot.set(0));
        COMMAND_TURN.with(|turn| turn.set(self.id));
    }

    /// Close the turn after `App::apply_with_focus` (and any sync / effect
    /// requests inside it) has finished, emitting the `turns` row and any
    /// `EffectEvent::Delivered` rows.
    #[cold]
    pub(super) fn finish(self) {
        let end = ticks();
        let apply_ticks = if self.apply_start > 0 {
            end.saturating_sub(self.apply_start)
        } else {
            0
        };
        let effects_started = EFFECTS_STARTED
            .with(Cell::get)
            .wrapping_sub(self.effects_before);
        let effects_start = if effects_started > 0 {
            TURN_FIRST_EFFECT_TICK.with(|slot| slot.replace(0))
        } else {
            0
        };
        let engine_ticks = if self.apply_start > 0 {
            self.engine_ticks
        } else {
            end.saturating_sub(self.start)
        };
        let alloc = self
            .remote_alloc
            .unwrap_or_else(|| AllocTotals::since(self.alloc));
        let command_bytes = self.command_bytes;
        observe::set_current_turn(self.outer_turn);
        self.emit_finished(
            command_bytes,
            end,
            engine_ticks,
            apply_ticks,
            effects_started,
            effects_start,
            alloc,
        );
    }

    #[cold]
    #[allow(clippy::too_many_arguments)]
    fn emit_finished(
        self,
        command_bytes: usize,
        end: u64,
        engine_ticks: u64,
        apply_ticks: u64,
        effects_started: u32,
        effects_start: u64,
        alloc: AllocTotals,
    ) {
        observe::emit(Record::Turn(observe::Turn {
            id: self.id,
            tick: self.tick,
            kind: self.kind,
            start: self.start,
            end,
            node: self.node,
            handler: self.handler,
            effect_id: self.effect_id,
            payload_bytes: self.payload_bytes,
            command_bytes: command_bytes as u32,
            alloc_bytes: alloc.bytes,
            alloc_calls: alloc.calls,
            coalesced: self.coalesced,
            engine_ticks,
            apply_ticks,
            answers: self.answers,
            effects_started,
            effects_start,
            readers_tested: 0,
        }));
        match self.kind {
            TurnKind::EffectAnswer => {
                if self.ends {
                    EFFECTS_COMPLETED.with(|count| count.set(count.get().wrapping_add(1)));
                }
                let first_payload = self
                    .payload_bytes
                    .saturating_sub(self.extra_answers.iter().map(|a| a.payload_bytes).sum());
                observe::emit(Record::Effect(observe::Effect {
                    effect_id: self.effect_id,
                    kind: self.effect_kind,
                    event: observe::EffectEvent::Delivered,
                    at: end,
                    bytes: u64::from(first_payload),
                    outcome: "",
                    turn: self.id,
                }));
                observe::emit_transition_step(
                    "effect_records",
                    &self.effect_id.to_string(),
                    "resultDelivered",
                    format!("{} {} 0", self.effect_id, self.effect_kind),
                );
                for extra in self.extra_answers {
                    if extra.ends {
                        EFFECTS_COMPLETED.with(|count| count.set(count.get().wrapping_add(1)));
                    }
                    observe::emit(Record::Effect(observe::Effect {
                        effect_id: extra.effect_id,
                        kind: extra.effect_kind,
                        event: observe::EffectEvent::Delivered,
                        at: end,
                        bytes: u64::from(extra.payload_bytes),
                        outcome: "",
                        turn: self.id,
                    }));
                    observe::emit_transition_step(
                        "effect_records",
                        &extra.effect_id.to_string(),
                        "resultDelivered",
                        format!("{} {} 0", extra.effect_id, extra.effect_kind),
                    );
                }
            }
            TurnKind::Event | TurnKind::Handles => input_turn(self.id, end),
            _ => {}
        }
    }
}

/// The opcode histogram of one turn's commands, kept at full detail.
pub(super) struct Commands {
    turn: u64,
    opcodes: Vec<(u8, u32, u64)>,
}

/// Start counting the commands `App::apply` runs, at full detail and
/// for a recorded turn only.
#[inline]
pub(super) fn commands() -> Option<Commands> {
    if !observe::on() {
        return None;
    }
    let turn = COMMAND_TURN.with(|turn| turn.replace(0));
    (turn != 0 && observe::admits(Detail::Full)).then(|| Commands {
        turn,
        opcodes: Vec::new(),
    })
}

impl Commands {
    pub(super) fn add(&mut self, opcode: u8, bytes: usize) {
        match self.opcodes.iter_mut().find(|entry| entry.0 == opcode) {
            Some(entry) => {
                entry.1 += 1;
                entry.2 += bytes as u64;
            }
            None => self.opcodes.push((opcode, 1, bytes as u64)),
        }
    }

    pub(super) fn finish(self) {
        for (opcode, count, bytes) in self.opcodes {
            observe::emit(Record::Command {
                turn: self.turn,
                opcode,
                count,
                bytes,
            });
        }
    }
}

/// What the sync probe remembers between syncs.
#[derive(Default)]
pub(super) struct SyncProbes {
    /// The appearance of each window node as of the last sync, by hash.
    appearance: BTreeMap<Key, u64>,
    /// Counters and spans at the end of the last probed sync.
    last: Option<(Work, Spans)>,
    /// Probed syncs so far. The first is the mount's.
    pub(super) syncs: u64,
}

/// A sync being probed.
pub(super) struct ProbeStart {
    id: u64,
    outer_sync: u64,
    at: u64,
    work: Work,
    spans: Spans,
    windows: usize,
}

/// One native sync, measured once for the observatory and the budget
/// sentry alike.
pub(super) struct Probe {
    /// The `syncs` row id; 0 when nothing records.
    pub(super) id: u64,
    pub(super) start: u64,
    pub(super) end: u64,
    /// The sync's own work.
    pub(super) work: Work,
    /// The spans inside the sync: layout, arrange and paint.
    pub(super) inside: Spans,
    /// The spans between the previous sync and this one: its turns.
    pub(super) before: Spans,
    /// Turns and command bytes since the previous sync.
    pub(super) turns: u64,
    pub(super) command_bytes: u64,
    /// Nodes whose value or children changed.
    pub(super) changed: BTreeSet<Key>,
    /// Nodes removed in this sync.
    pub(super) removed: usize,
    /// A window's appearance changed or a window opened or closed.
    pub(super) restyle: bool,
    /// The mount's sync, which builds every window.
    pub(super) mount: bool,
}

impl Probe {
    pub(super) fn elapsed(&self) -> u64 {
        self.end.wrapping_sub(self.start)
    }

    /// The budget sentry's judgement; the mount is expected to be big.
    pub(super) fn findings(&self) -> Vec<sentry::Finding> {
        if self.mount {
            return Vec::new();
        }
        sentry::judge(
            &self.work,
            self.changed.len(),
            self.removed,
            self.elapsed(),
            self.restyle,
        )
    }
}

impl SyncProbes {
    pub(super) fn begin(&self, windows: usize) -> ProbeStart {
        let id = if observe::on() { observe::next_id() } else { 0 };
        ProbeStart {
            id,
            outer_sync: work::set_current_sync(id),
            at: ticks(),
            work: Work::now(),
            spans: Spans::now(),
            windows,
        }
    }

    pub(super) fn finish(
        &mut self,
        start: ProbeStart,
        tree: &Tree,
        changes: &Changes,
        windows: usize,
    ) -> Probe {
        let end = ticks();
        work::set_current_sync(start.outer_sync);
        let work = Work::since(start.work);
        // Spans close as they end, so the turns before this sync are in
        // the spans before it, and its layout, arrange and paint since.
        let inside = Spans::since(start.spans);
        let (since, before) = match &self.last {
            Some((work, spans)) => (
                Work(std::array::from_fn(|i| {
                    start.work.0[i].wrapping_sub(work.0[i])
                })),
                start.spans.minus(spans),
            ),
            None => (start.work, start.spans),
        };
        self.last = Some((Work::now(), Spans::now()));
        // A window's appearance changing restyles and redraws it whole.
        let mut restyle = windows != start.windows;
        for &key in &changes.changed {
            if let Some(appearance) = tree.node(key).attr("appearance") {
                use std::hash::{Hash, Hasher};
                let mut hasher = std::collections::hash_map::DefaultHasher::new();
                appearance.hash(&mut hasher);
                let hash = hasher.finish();
                restyle |= self.appearance.insert(key, hash) != Some(hash);
            }
        }
        self.syncs += 1;
        Probe {
            id: start.id,
            start: start.at,
            end,
            work,
            inside,
            before,
            turns: since.get(Op::RocTurn),
            command_bytes: since.get(Op::CommandBytes),
            changed: changes
                .changed
                .iter()
                .chain(&changes.structure)
                .copied()
                .collect(),
            removed: changes.removed.len(),
            restyle,
            mount: self.syncs == 1,
        }
    }
}

/// Record a probed sync: its `syncs` row, its non-zero counters and the
/// sentry's findings.
#[cold]
pub(super) fn record_sync(
    probe: &Probe,
    findings: &[sentry::Finding],
    tree: &Tree,
    changes: &Changes,
) {
    if probe.id == 0 || !observe::on() {
        return;
    }
    let changed_paths = probe
        .changed
        .iter()
        .take(8)
        .map(|&key| super::describe_node(tree, key))
        .collect::<Vec<_>>()
        .join("; ");
    observe::emit(Record::Sync(observe::Sync {
        id: probe.id,
        tick: current_tick(),
        start: probe.start,
        end: probe.end,
        turns: probe.turns as u32,
        command_bytes: probe.command_bytes,
        changed: changes.changed.len() as u32,
        structure: changes.structure.len() as u32,
        removed: changes.removed.len() as u32,
        full: super::full_sync(),
        layout: probe.inside.ticks(Span::Layout),
        arrange: probe.inside.ticks(Span::Arrange),
        paint: probe.inside.ticks(Span::Paint),
        changed_paths,
    }));
    for &op in Op::ALL {
        let count = probe.work.get(op);
        if count != 0 {
            observe::emit(Record::SyncWork {
                sync: probe.id,
                op,
                count,
            });
        }
    }
    let nodes = probe.changed.len().max(1) as u64;
    let remove_nodes = probe.changed.len().saturating_add(probe.removed).max(1) as u64;
    for finding in findings {
        let (kind, op, value, per_node) = match *finding {
            sentry::Finding::PerNode(Op::ViewRemove, n) => (
                FindingKind::PerNode,
                Some(Op::ViewRemove),
                n,
                n / remove_nodes,
            ),
            sentry::Finding::PerNode(op, n) => (FindingKind::PerNode, Some(op), n, n / nodes),
            sentry::Finding::WholeRedraw(n) => {
                (FindingKind::WholeRedraw, Some(Op::RedrawAllChildren), n, 0)
            }
            sentry::Finding::PaintInSync(n) => (FindingKind::PaintInSync, Some(Op::Paint), n, 0),
            sentry::Finding::Slow(us) => (FindingKind::Slow, None, us, 0),
        };
        observe::emit(Record::Finding {
            sync: probe.id,
            kind,
            op,
            value,
            per_node,
        });
    }
    input_sync(probe.id, probe.end);
}

/// Input messages whose latency is recorded.
fn is_input(message: u32) -> bool {
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    matches!(
        message,
        WM_KEYDOWN
            | WM_KEYUP
            | WM_SYSKEYDOWN
            | WM_SYSKEYUP
            | WM_CHAR
            | WM_LBUTTONDOWN
            | WM_LBUTTONUP
            | WM_LBUTTONDBLCLK
            | WM_RBUTTONDOWN
            | WM_RBUTTONUP
            | WM_MBUTTONDOWN
            | WM_MBUTTONUP
            | WM_XBUTTONDOWN
            | WM_XBUTTONUP
            | WM_MOUSEWHEEL
            | WM_MOUSEHWHEEL
    )
}

/// Inputs waiting this long are written without a paint.
const INPUT_TIMEOUT_US: u64 = 1_000_000;
/// At most this many inputs wait; a new one writes out the oldest.
const INPUT_LIMIT: usize = 64;

/// An input message arrived on the message loop. Its latency row waits
/// for the next turn an input causes, the sync that applies it and the
/// paint after that.
#[inline]
pub(super) fn input_received(message: u32, os_time_ms: u32) {
    if observe::admits(Detail::Standard) && is_input(message) {
        queue_input(message, os_time_ms);
    }
}

#[cold]
fn queue_input(msg: u32, os_time_ms: u32) {
    let received = ticks();
    expire_inputs(received);
    INPUTS.with(|inputs| {
        let mut inputs = inputs.borrow_mut();
        if inputs.len() >= INPUT_LIMIT
            && let Some(oldest) = inputs.pop_front()
        {
            observe::emit(Record::Input(oldest));
        }
        inputs.push_back(observe::Input {
            id: observe::next_id(),
            msg,
            os_time_ms,
            received,
            turn: 0,
            turn_end: None,
            sync: 0,
            sync_end: None,
            painted: None,
        });
    });
}

/// Wheel scrolls are handled natively (`ScrollWindowEx`) and never trigger a
/// Roc turn, so they finish on the next `WM_PAINT` instead of waiting for an
/// unrelated click or key turn up to `INPUT_TIMEOUT_US` later.
fn is_wheel(message: u32) -> bool {
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_MOUSEHWHEEL, WM_MOUSEWHEEL};
    matches!(message, WM_MOUSEWHEEL | WM_MOUSEHWHEEL)
}

fn input_turn(turn: u64, end: u64) {
    INPUTS.with(|inputs| {
        for input in inputs
            .borrow_mut()
            .iter_mut()
            .filter(|input| input.turn == 0 && !is_wheel(input.msg))
        {
            input.turn = turn;
            input.turn_end = Some(end);
        }
    });
}

fn input_sync(sync: u64, end: u64) {
    INPUTS.with(|inputs| {
        for input in inputs
            .borrow_mut()
            .iter_mut()
            .filter(|input| input.turn != 0 && input.sync == 0)
        {
            input.sync = sync;
            input.sync_end = Some(end);
        }
    });
}

/// A `WM_PAINT` dispatched from the message loop ended at `end`: inputs
/// whose sync ran are now on screen.
#[inline]
pub(super) fn painted(end: u64) {
    if observe::on() && INPUTS.with(|inputs| !inputs.borrow().is_empty()) {
        finish_painted(end);
    }
}

#[cold]
fn finish_painted(end: u64) {
    INPUTS.with(|inputs| {
        inputs.borrow_mut().retain_mut(|input| {
            if input.sync == 0 && !is_wheel(input.msg) {
                return true;
            }
            input.painted = Some(end);
            observe::emit(Record::Input(input.clone()));
            false
        });
    });
    expire_inputs(end);
}

fn expire_inputs(now: u64) {
    INPUTS.with(|inputs| {
        let Ok(mut inputs) = inputs.try_borrow_mut() else {
            return;
        };
        while let Some(oldest) = inputs.front()
            && work::micros(now.saturating_sub(oldest.received)) >= INPUT_TIMEOUT_US
        {
            let oldest = inputs.pop_front().unwrap();
            observe::emit(Record::Input(oldest));
        }
    });
}
