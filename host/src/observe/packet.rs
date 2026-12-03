//! The records producers hand to the observatory, and their binary form.
//!
//! Producers build a `Record` and call `observe::emit`. The buffer encodes
//! it into the thread's current chunk as `u16` length, `u8` tag, then
//! little-endian fields; the writer decodes it into one or more rows (see
//! schema.sql). Timestamps are raw `work::ticks()` performance counter
//! values; the writer converts them to nanoseconds since the session
//! origin. Ids come from `observe::next_id()`, and 0 means "none".

use super::Detail;

/// One kind of record. Each family has its own table and its own
/// `measurement_status` row, and the buffer admits it at `detail()`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum Family {
    Thread,
    Tick,
    Turn,
    Sync,
    SyncWork,
    Finding,
    Log,
    SpecStep,
    Effect,
    Span,
    Input,
    Message,
    NativeCall,
    Command,
    Allocation,
    AllocTotal,
    WorkerJob,
}

impl Family {
    pub(crate) const ALL: &[Family] = &[
        Family::Thread,
        Family::Tick,
        Family::Turn,
        Family::Sync,
        Family::SyncWork,
        Family::Finding,
        Family::Log,
        Family::SpecStep,
        Family::Effect,
        Family::Span,
        Family::Input,
        Family::Message,
        Family::NativeCall,
        Family::Command,
        Family::Allocation,
        Family::AllocTotal,
        Family::WorkerJob,
    ];

    /// The `measurement_status.family` and `gaps.family` name.
    pub(crate) fn name(self) -> &'static str {
        match self {
            Family::Thread => "threads",
            Family::Tick => "ticks",
            Family::Turn => "turns",
            Family::Sync => "syncs",
            Family::SyncWork => "sync_work",
            Family::Finding => "findings",
            Family::Log => "logs",
            Family::SpecStep => "spec_steps",
            Family::Effect => "effects",
            Family::Span => "spans",
            Family::Input => "input",
            Family::Message => "messages",
            Family::NativeCall => "native_calls",
            Family::Command => "commands",
            Family::Allocation => "allocations",
            Family::AllocTotal => "alloc_totals",
            Family::WorkerJob => "worker_jobs",
        }
    }

    /// The least detail level that records this family. Summary families
    /// may use the buffer's reserve; the rest are shed first.
    pub(crate) fn detail(self) -> Detail {
        match self {
            Family::Thread
            | Family::Tick
            | Family::Turn
            | Family::Sync
            | Family::SyncWork
            | Family::Finding
            | Family::Log
            | Family::SpecStep
            | Family::AllocTotal
            | Family::WorkerJob => Detail::Summary,
            Family::Effect | Family::Span | Family::Input => Detail::Standard,
            Family::Message | Family::NativeCall | Family::Command | Family::Allocation => {
                Detail::Full
            }
        }
    }

    /// Whether the family goes to the summary lane, which detail floods
    /// cannot fill. Every summary family does, and so do effects: a few
    /// rows per effect, and the only record of which job a worker thread's
    /// time and allocation went to.
    pub(crate) fn lossless(self) -> bool {
        self.detail() == Detail::Summary || self == Family::Effect
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum TickKind {
    Poll,
    Deliver,
    Paint,
    Other,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum TurnKind {
    Mount,
    Event,
    Files,
    EffectAnswer,
    Opportunity,
    Private,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum FindingKind {
    PerNode,
    WholeRedraw,
    PaintInSync,
    Slow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum EffectEvent {
    Requested,
    Queued,
    Started,
    Progress,
    Completed,
    Delivered,
    Cancelled,
    TimedOut,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum LogLevel {
    Dbg,
    Expect,
    Crash,
    Notice,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum AllocKind {
    Alloc,
    Realloc,
    Free,
}

/// Size classes of `AllocTotal::classes`, by their largest size.
pub(crate) const ALLOC_CLASSES: [u64; 5] = [64, 1024, 64 * 1024, 1024 * 1024, u64::MAX];

/// One thread's Roc allocator calls within one turn or worker job (or
/// outside one, between two of the thread's flushes). Every call counts,
/// at every detail level, whether or not its allocation row is sampled.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct AllocTotal {
    /// The turn or job id, 0 outside one.
    pub(crate) turn: u64,
    /// `work::ticks()` of the first call and of the flush.
    pub(crate) start: u64,
    pub(crate) end: u64,
    pub(crate) allocs: u64,
    pub(crate) reallocs: u64,
    pub(crate) frees: u64,
    /// Bytes of allocs and of reallocs' new blocks.
    pub(crate) allocated_bytes: u64,
    /// Bytes of frees and of reallocs' old blocks.
    pub(crate) released_bytes: u64,
    /// Allocs and reallocs by the new block's size class.
    pub(crate) classes: [u64; 5],
}

impl AllocTotal {
    pub(crate) const ZERO: AllocTotal = AllocTotal {
        turn: 0,
        start: 0,
        end: 0,
        allocs: 0,
        reallocs: 0,
        frees: 0,
        allocated_bytes: 0,
        released_bytes: 0,
        classes: [0; 5],
    };

    pub(crate) fn calls(&self) -> u64 {
        self.allocs + self.reallocs + self.frees
    }
}

/// One UI-thread unit of work. Phase fields are span ticks.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Tick {
    pub(crate) id: u64,
    pub(crate) kind: Option<TickKind>,
    pub(crate) start: u64,
    pub(crate) end: u64,
    pub(crate) turn: u64,
    pub(crate) apply: u64,
    pub(crate) sync: u64,
    pub(crate) layout: u64,
    pub(crate) arrange: u64,
    pub(crate) paint: u64,
    pub(crate) turns: u32,
    pub(crate) command_bytes: u64,
    pub(crate) effects_started: u32,
    pub(crate) effects_completed: u32,
    pub(crate) rasters_queued: u32,
    pub(crate) alloc_bytes: u64,
    pub(crate) alloc_calls: u64,
    pub(crate) free_calls: u64,
    pub(crate) live_bytes: u64,
    pub(crate) peak_live_bytes: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Turn {
    pub(crate) id: u64,
    pub(crate) tick: u64,
    pub(crate) kind: TurnKind,
    pub(crate) start: u64,
    pub(crate) end: u64,
    pub(crate) node: u32,
    pub(crate) handler: u32,
    pub(crate) effect_id: u32,
    pub(crate) payload_bytes: u32,
    pub(crate) command_bytes: u32,
    pub(crate) alloc_bytes: u64,
    pub(crate) alloc_calls: u64,
    pub(crate) coalesced: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Sync {
    pub(crate) id: u64,
    pub(crate) tick: u64,
    pub(crate) start: u64,
    pub(crate) end: u64,
    pub(crate) turns: u32,
    pub(crate) command_bytes: u64,
    pub(crate) changed: u32,
    pub(crate) structure: u32,
    pub(crate) removed: u32,
    pub(crate) full: bool,
    pub(crate) layout: u64,
    pub(crate) arrange: u64,
    pub(crate) paint: u64,
    /// Up to eight changed nodes as `tag [path]`, joined with "; ".
    pub(crate) changed_paths: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Effect {
    pub(crate) effect_id: u32,
    pub(crate) kind: u16,
    pub(crate) event: EffectEvent,
    pub(crate) at: u64,
    pub(crate) bytes: u64,
    /// `ok`, `error`, `cancelled`, ... for `Completed`; empty otherwise.
    pub(crate) outcome: &'static str,
    pub(crate) turn: u64,
}

/// Why a worker job waited in the queue before it started.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum WaitReason {
    /// It started when it was requested.
    None,
    /// Every admission slot or worker thread was taken.
    Cpu,
    /// It did not fit the worker memory budget.
    Memory,
}

/// One Roc worker job, written when its call returns: how long it waited
/// and why, and how much Roc heap it held.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct WorkerJob {
    pub(crate) effect_id: u32,
    /// The task's name, which identifies the worker function.
    pub(crate) task: String,
    pub(crate) queued: u64,
    pub(crate) started: u64,
    pub(crate) ended: u64,
    /// The last reason it waited, `None` when it did not.
    pub(crate) wait: WaitReason,
    /// Heap bytes the request declared, 0 when it left that to the host.
    pub(crate) declared: u64,
    /// The heap bytes it was admitted with: its declaration or the host's
    /// estimate from earlier jobs of the task.
    pub(crate) reserved: u64,
    /// The most live Roc heap the job held at once.
    pub(crate) peak: u64,
    /// Live Roc heap its allocations still held when it returned, such as
    /// an answer the page has not released yet.
    pub(crate) retained: u64,
    /// Its request was cancelled before the call returned.
    pub(crate) cancelled: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SpanRecord {
    pub(crate) span: crate::work::Span,
    pub(crate) start: u64,
    pub(crate) end: u64,
    pub(crate) depth: u8,
    pub(crate) arg: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Input {
    pub(crate) id: u64,
    pub(crate) msg: u32,
    pub(crate) os_time_ms: u32,
    pub(crate) received: u64,
    pub(crate) turn: u64,
    pub(crate) turn_end: Option<u64>,
    pub(crate) sync: u64,
    pub(crate) sync_end: Option<u64>,
    pub(crate) painted: Option<u64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SpecStep {
    pub(crate) spec: String,
    pub(crate) test: String,
    pub(crate) step: String,
    pub(crate) args: Vec<String>,
    pub(crate) line: u32,
    pub(crate) column: u32,
    pub(crate) start: u64,
    pub(crate) end: u64,
    /// Non-zero counters.
    pub(crate) work: Vec<(crate::work::Op, u64)>,
    /// Spans that ran: (span, total ticks, calls).
    pub(crate) spans: Vec<(crate::work::Span, u64, u64)>,
    pub(crate) gdi_before: u32,
    pub(crate) gdi_after: u32,
    pub(crate) user_before: u32,
    pub(crate) user_after: u32,
    pub(crate) peak_working_set: u64,
    /// The `(expect-work ...)` triples, space separated.
    pub(crate) expectation: String,
    pub(crate) passed: bool,
}

/// Everything a producer can record.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Record {
    /// Written by the buffer before a thread's first record.
    Thread {
        id: u32,
        os_tid: u32,
        name: String,
        first: u64,
    },
    Tick(Tick),
    Turn(Turn),
    Sync(Sync),
    SyncWork {
        sync: u64,
        op: crate::work::Op,
        count: u64,
    },
    Finding {
        sync: u64,
        kind: FindingKind,
        op: Option<crate::work::Op>,
        value: u64,
        per_node: u64,
    },
    Log {
        at: u64,
        level: LogLevel,
        text: String,
    },
    SpecStep(Box<SpecStep>),
    Effect(Effect),
    Span(SpanRecord),
    Input(Input),
    Message {
        tick: u64,
        msg: u32,
        hwnd: u64,
        start: u64,
        end: u64,
    },
    NativeCall {
        sync: u64,
        at: u64,
        op: crate::work::Op,
        hwnd: u64,
    },
    Command {
        turn: u64,
        opcode: u8,
        count: u32,
        bytes: u64,
    },
    /// A sampled allocator call. `weight` is how many calls the new
    /// block (`address`, `bytes`) stands for, `prior_weight` the same for
    /// the block it ends (a free's `address`, a realloc's
    /// `prior_address`); 0 means that side was not sampled.
    Allocation {
        at: u64,
        kind: AllocKind,
        address: u64,
        prior_address: u64,
        bytes: u64,
        prior_bytes: u64,
        turn: u64,
        weight: u32,
        prior_weight: u32,
    },
    AllocTotal(AllocTotal),
    WorkerJob(Box<WorkerJob>),
}

impl Record {
    pub(crate) fn family(&self) -> Family {
        match self {
            Record::Thread { .. } => Family::Thread,
            Record::Tick(_) => Family::Tick,
            Record::Turn(_) => Family::Turn,
            Record::Sync(_) => Family::Sync,
            Record::SyncWork { .. } => Family::SyncWork,
            Record::Finding { .. } => Family::Finding,
            Record::Log { .. } => Family::Log,
            Record::SpecStep(_) => Family::SpecStep,
            Record::Effect(_) => Family::Effect,
            Record::Span(_) => Family::Span,
            Record::Input(_) => Family::Input,
            Record::Message { .. } => Family::Message,
            Record::NativeCall { .. } => Family::NativeCall,
            Record::Command { .. } => Family::Command,
            Record::Allocation { .. } => Family::Allocation,
            Record::AllocTotal(_) => Family::AllocTotal,
            Record::WorkerJob(_) => Family::WorkerJob,
        }
    }
}

/// Small enums travel as one byte and land in the schema as text.
macro_rules! codes {
    ($ty:ident { $($variant:ident = $name:literal),* $(,)? }) => {
        impl $ty {
            const ALL: &[$ty] = &[$($ty::$variant),*];

            /// The value schema.sql's `CHECK` constraint allows.
            pub(crate) fn name(self) -> &'static str {
                match self { $($ty::$variant => $name),* }
            }

            fn from_code(code: u8) -> Option<$ty> {
                Self::ALL.get(usize::from(code)).copied()
            }
        }
    };
}

codes!(TickKind { Poll = "poll", Deliver = "deliver", Paint = "paint", Other = "other" });
codes!(TurnKind {
    Mount = "mount",
    Event = "event",
    Files = "files",
    EffectAnswer = "effect-answer",
    Opportunity = "opportunity",
    Private = "private",
});
codes!(FindingKind {
    PerNode = "per-node",
    WholeRedraw = "whole-redraw",
    PaintInSync = "paint-in-sync",
    Slow = "slow"
});
codes!(EffectEvent {
    Requested = "requested",
    Queued = "queued",
    Started = "started",
    Progress = "progress",
    Completed = "completed",
    Delivered = "delivered",
    Cancelled = "cancelled",
    TimedOut = "timed-out",
});
codes!(LogLevel { Dbg = "dbg", Expect = "expect", Crash = "crash", Notice = "notice" });
codes!(AllocKind { Alloc = "alloc", Realloc = "realloc", Free = "free" });
codes!(WaitReason { None = "none", Cpu = "cpu", Memory = "memory" });

/// The header: `u16` total length, then the `u8` family tag.
const HEADER: usize = 3;

/// The longest log text kept. `roc_dbg` can print anything; a capture
/// keeps the start of it rather than dropping the record.
pub(crate) const LOG_TEXT_LIMIT: usize = 16 * 1024;

/// Encode `record` at the start of `out`, returning its length, or `None`
/// when it does not fit `out` or the `u16` length prefix.
pub(crate) fn encode_into(record: &Record, out: &mut [u8]) -> Option<usize> {
    let mut w = Encoder {
        out,
        pos: HEADER,
        fits: true,
    };
    match record {
        Record::Thread {
            id,
            os_tid,
            name,
            first,
        } => {
            w.u32(*id);
            w.u32(*os_tid);
            w.str(name);
            w.u64(*first);
        }
        Record::Tick(tick) => {
            w.u64(tick.id);
            w.u8(tick.kind.map_or(u8::MAX, |kind| kind as u8));
            for value in [
                tick.start,
                tick.end,
                tick.turn,
                tick.apply,
                tick.sync,
                tick.layout,
                tick.arrange,
                tick.paint,
            ] {
                w.u64(value);
            }
            w.u32(tick.turns);
            w.u64(tick.command_bytes);
            w.u32(tick.effects_started);
            w.u32(tick.effects_completed);
            w.u32(tick.rasters_queued);
            for value in [
                tick.alloc_bytes,
                tick.alloc_calls,
                tick.free_calls,
                tick.live_bytes,
                tick.peak_live_bytes,
            ] {
                w.u64(value);
            }
        }
        Record::Turn(turn) => {
            w.u64(turn.id);
            w.u64(turn.tick);
            w.u8(turn.kind as u8);
            w.u64(turn.start);
            w.u64(turn.end);
            w.u32(turn.node);
            w.u32(turn.handler);
            w.u32(turn.effect_id);
            w.u32(turn.payload_bytes);
            w.u32(turn.command_bytes);
            w.u64(turn.alloc_bytes);
            w.u64(turn.alloc_calls);
            w.bool(turn.coalesced);
        }
        Record::Sync(sync) => {
            w.u64(sync.id);
            w.u64(sync.tick);
            w.u64(sync.start);
            w.u64(sync.end);
            w.u32(sync.turns);
            w.u64(sync.command_bytes);
            w.u32(sync.changed);
            w.u32(sync.structure);
            w.u32(sync.removed);
            w.bool(sync.full);
            w.u64(sync.layout);
            w.u64(sync.arrange);
            w.u64(sync.paint);
            w.str(&sync.changed_paths);
        }
        Record::SyncWork { sync, op, count } => {
            w.u64(*sync);
            w.u8(*op as u8);
            w.u64(*count);
        }
        Record::Finding {
            sync,
            kind,
            op,
            value,
            per_node,
        } => {
            w.u64(*sync);
            w.u8(*kind as u8);
            w.u8(op.map_or(u8::MAX, |op| op as u8));
            w.u64(*value);
            w.u64(*per_node);
        }
        Record::Log { at, level, text } => {
            w.u64(*at);
            w.u8(*level as u8);
            w.str(truncated(text, LOG_TEXT_LIMIT));
        }
        Record::SpecStep(step) => {
            w.str(&step.spec);
            w.str(&step.test);
            w.str(&step.step);
            w.len(step.args.len());
            for arg in &step.args {
                w.str(arg);
            }
            w.u32(step.line);
            w.u32(step.column);
            w.u64(step.start);
            w.u64(step.end);
            w.len(step.work.len());
            for &(op, count) in &step.work {
                w.u8(op as u8);
                w.u64(count);
            }
            w.len(step.spans.len());
            for &(span, total, calls) in &step.spans {
                w.u8(span as u8);
                w.u64(total);
                w.u64(calls);
            }
            w.u32(step.gdi_before);
            w.u32(step.gdi_after);
            w.u32(step.user_before);
            w.u32(step.user_after);
            w.u64(step.peak_working_set);
            w.str(&step.expectation);
            w.bool(step.passed);
        }
        Record::Effect(effect) => {
            w.u32(effect.effect_id);
            w.u16(effect.kind);
            w.u8(effect.event as u8);
            w.u64(effect.at);
            w.u64(effect.bytes);
            w.str(effect.outcome);
            w.u64(effect.turn);
        }
        Record::Span(span) => {
            w.u8(span.span as u8);
            w.u64(span.start);
            w.u64(span.end);
            w.u8(span.depth);
            w.u64(span.arg);
        }
        Record::Input(input) => {
            w.u64(input.id);
            w.u32(input.msg);
            w.u32(input.os_time_ms);
            w.u64(input.received);
            w.u64(input.turn);
            w.opt(input.turn_end);
            w.u64(input.sync);
            w.opt(input.sync_end);
            w.opt(input.painted);
        }
        Record::Message {
            tick,
            msg,
            hwnd,
            start,
            end,
        } => {
            w.u64(*tick);
            w.u32(*msg);
            w.u64(*hwnd);
            w.u64(*start);
            w.u64(*end);
        }
        Record::NativeCall { sync, at, op, hwnd } => {
            w.u64(*sync);
            w.u64(*at);
            w.u8(*op as u8);
            w.u64(*hwnd);
        }
        Record::Command {
            turn,
            opcode,
            count,
            bytes,
        } => {
            w.u64(*turn);
            w.u8(*opcode);
            w.u32(*count);
            w.u64(*bytes);
        }
        Record::Allocation {
            at,
            kind,
            address,
            prior_address,
            bytes,
            prior_bytes,
            turn,
            weight,
            prior_weight,
        } => {
            w.u64(*at);
            w.u8(*kind as u8);
            w.u64(*address);
            w.u64(*prior_address);
            w.u64(*bytes);
            w.u64(*prior_bytes);
            w.u64(*turn);
            w.u32(*weight);
            w.u32(*prior_weight);
        }
        Record::AllocTotal(total) => {
            for value in [
                total.turn,
                total.start,
                total.end,
                total.allocs,
                total.reallocs,
                total.frees,
                total.allocated_bytes,
                total.released_bytes,
            ] {
                w.u64(value);
            }
            for class in total.classes {
                w.u64(class);
            }
        }
        Record::WorkerJob(job) => {
            w.u32(job.effect_id);
            w.str(&job.task);
            w.u64(job.queued);
            w.u64(job.started);
            w.u64(job.ended);
            w.u8(job.wait as u8);
            w.u64(job.declared);
            w.u64(job.reserved);
            w.u64(job.peak);
            w.u64(job.retained);
            w.bool(job.cancelled);
        }
    }
    let len = w.pos;
    if !w.fits || len > usize::from(u16::MAX) {
        return None;
    }
    w.out[..2].copy_from_slice(&(len as u16).to_le_bytes());
    w.out[2] = record.family() as u8;
    Some(len)
}

/// Decode the record at the start of `bytes`, returning it and its
/// length, or `None` when the bytes are not one whole record.
pub(crate) fn decode(bytes: &[u8]) -> Option<(Record, usize)> {
    let len = usize::from(u16::from_le_bytes([*bytes.first()?, *bytes.get(1)?]));
    if len < HEADER || len > bytes.len() {
        return None;
    }
    let family = *Family::ALL.get(usize::from(bytes[2]))?;
    let mut r = Decoder {
        bytes: &bytes[HEADER..len],
    };
    let record = match family {
        Family::Thread => Record::Thread {
            id: r.u32()?,
            os_tid: r.u32()?,
            name: r.string()?,
            first: r.u64()?,
        },
        Family::Tick => Record::Tick(Tick {
            id: r.u64()?,
            kind: match r.u8()? {
                u8::MAX => None,
                code => Some(TickKind::from_code(code)?),
            },
            start: r.u64()?,
            end: r.u64()?,
            turn: r.u64()?,
            apply: r.u64()?,
            sync: r.u64()?,
            layout: r.u64()?,
            arrange: r.u64()?,
            paint: r.u64()?,
            turns: r.u32()?,
            command_bytes: r.u64()?,
            effects_started: r.u32()?,
            effects_completed: r.u32()?,
            rasters_queued: r.u32()?,
            alloc_bytes: r.u64()?,
            alloc_calls: r.u64()?,
            free_calls: r.u64()?,
            live_bytes: r.u64()?,
            peak_live_bytes: r.u64()?,
        }),
        Family::Turn => Record::Turn(Turn {
            id: r.u64()?,
            tick: r.u64()?,
            kind: TurnKind::from_code(r.u8()?)?,
            start: r.u64()?,
            end: r.u64()?,
            node: r.u32()?,
            handler: r.u32()?,
            effect_id: r.u32()?,
            payload_bytes: r.u32()?,
            command_bytes: r.u32()?,
            alloc_bytes: r.u64()?,
            alloc_calls: r.u64()?,
            coalesced: r.bool()?,
        }),
        Family::Sync => Record::Sync(Sync {
            id: r.u64()?,
            tick: r.u64()?,
            start: r.u64()?,
            end: r.u64()?,
            turns: r.u32()?,
            command_bytes: r.u64()?,
            changed: r.u32()?,
            structure: r.u32()?,
            removed: r.u32()?,
            full: r.bool()?,
            layout: r.u64()?,
            arrange: r.u64()?,
            paint: r.u64()?,
            changed_paths: r.string()?,
        }),
        Family::SyncWork => Record::SyncWork {
            sync: r.u64()?,
            op: r.op()?,
            count: r.u64()?,
        },
        Family::Finding => Record::Finding {
            sync: r.u64()?,
            kind: FindingKind::from_code(r.u8()?)?,
            op: match r.u8()? {
                u8::MAX => None,
                code => Some(*crate::work::Op::ALL.get(usize::from(code))?),
            },
            value: r.u64()?,
            per_node: r.u64()?,
        },
        Family::Log => Record::Log {
            at: r.u64()?,
            level: LogLevel::from_code(r.u8()?)?,
            text: r.string()?,
        },
        Family::SpecStep => {
            let spec = r.string()?;
            let test = r.string()?;
            let step = r.string()?;
            let args = (0..r.u32()?)
                .map(|_| r.string())
                .collect::<Option<Vec<_>>>()?;
            let line = r.u32()?;
            let column = r.u32()?;
            let start = r.u64()?;
            let end = r.u64()?;
            let work = (0..r.u32()?)
                .map(|_| Some((r.op()?, r.u64()?)))
                .collect::<Option<Vec<_>>>()?;
            let spans = (0..r.u32()?)
                .map(|_| Some((r.span()?, r.u64()?, r.u64()?)))
                .collect::<Option<Vec<_>>>()?;
            Record::SpecStep(Box::new(SpecStep {
                spec,
                test,
                step,
                args,
                line,
                column,
                start,
                end,
                work,
                spans,
                gdi_before: r.u32()?,
                gdi_after: r.u32()?,
                user_before: r.u32()?,
                user_after: r.u32()?,
                peak_working_set: r.u64()?,
                expectation: r.string()?,
                passed: r.bool()?,
            }))
        }
        Family::Effect => Record::Effect(Effect {
            effect_id: r.u32()?,
            kind: r.u16()?,
            event: EffectEvent::from_code(r.u8()?)?,
            at: r.u64()?,
            bytes: r.u64()?,
            outcome: intern(r.str()?),
            turn: r.u64()?,
        }),
        Family::Span => Record::Span(SpanRecord {
            span: r.span()?,
            start: r.u64()?,
            end: r.u64()?,
            depth: r.u8()?,
            arg: r.u64()?,
        }),
        Family::Input => Record::Input(Input {
            id: r.u64()?,
            msg: r.u32()?,
            os_time_ms: r.u32()?,
            received: r.u64()?,
            turn: r.u64()?,
            turn_end: r.opt()?,
            sync: r.u64()?,
            sync_end: r.opt()?,
            painted: r.opt()?,
        }),
        Family::Message => Record::Message {
            tick: r.u64()?,
            msg: r.u32()?,
            hwnd: r.u64()?,
            start: r.u64()?,
            end: r.u64()?,
        },
        Family::NativeCall => Record::NativeCall {
            sync: r.u64()?,
            at: r.u64()?,
            op: r.op()?,
            hwnd: r.u64()?,
        },
        Family::Command => Record::Command {
            turn: r.u64()?,
            opcode: r.u8()?,
            count: r.u32()?,
            bytes: r.u64()?,
        },
        Family::Allocation => Record::Allocation {
            at: r.u64()?,
            kind: AllocKind::from_code(r.u8()?)?,
            address: r.u64()?,
            prior_address: r.u64()?,
            bytes: r.u64()?,
            prior_bytes: r.u64()?,
            turn: r.u64()?,
            weight: r.u32()?,
            prior_weight: r.u32()?,
        },
        Family::AllocTotal => Record::AllocTotal(AllocTotal {
            turn: r.u64()?,
            start: r.u64()?,
            end: r.u64()?,
            allocs: r.u64()?,
            reallocs: r.u64()?,
            frees: r.u64()?,
            allocated_bytes: r.u64()?,
            released_bytes: r.u64()?,
            classes: [r.u64()?, r.u64()?, r.u64()?, r.u64()?, r.u64()?],
        }),
        Family::WorkerJob => Record::WorkerJob(Box::new(WorkerJob {
            effect_id: r.u32()?,
            task: r.string()?,
            queued: r.u64()?,
            started: r.u64()?,
            ended: r.u64()?,
            wait: WaitReason::from_code(r.u8()?)?,
            declared: r.u64()?,
            reserved: r.u64()?,
            peak: r.u64()?,
            retained: r.u64()?,
            cancelled: r.bool()?,
        })),
    };
    r.bytes.is_empty().then_some((record, len))
}

/// The longest prefix of `text` within `limit` bytes that ends on a
/// character boundary.
fn truncated(text: &str, limit: usize) -> &str {
    if text.len() <= limit {
        return text;
    }
    let mut end = limit;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// Effect outcomes are `&'static str` literals at the producer. The
/// writer gets them back as the same few strings, leaking each distinct
/// one once; past a small bound, unknown text becomes "other".
fn intern(text: &str) -> &'static str {
    use std::sync::{Mutex, PoisonError};
    const KNOWN: &[&str] = &["", "ok", "error", "cancelled", "timed-out", "other"];
    const LIMIT: usize = 64;
    static SEEN: Mutex<Vec<&'static str>> = Mutex::new(Vec::new());
    if let Some(&known) = KNOWN.iter().find(|&&known| known == text) {
        return known;
    }
    let mut seen = SEEN.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(&found) = seen.iter().find(|&&found| found == text) {
        return found;
    }
    if seen.len() >= LIMIT {
        return "other";
    }
    let leaked: &'static str = Box::leak(text.to_owned().into_boxed_str());
    seen.push(leaked);
    leaked
}

struct Encoder<'a> {
    out: &'a mut [u8],
    pos: usize,
    fits: bool,
}

impl Encoder<'_> {
    fn bytes(&mut self, bytes: &[u8]) {
        let end = self.pos + bytes.len();
        if self.fits && end <= self.out.len() {
            self.out[self.pos..end].copy_from_slice(bytes);
            self.pos = end;
        } else {
            self.fits = false;
        }
    }

    fn u8(&mut self, value: u8) {
        self.bytes(&[value]);
    }

    fn bool(&mut self, value: bool) {
        self.u8(u8::from(value));
    }

    fn u16(&mut self, value: u16) {
        self.bytes(&value.to_le_bytes());
    }

    fn u32(&mut self, value: u32) {
        self.bytes(&value.to_le_bytes());
    }

    fn u64(&mut self, value: u64) {
        self.bytes(&value.to_le_bytes());
    }

    fn len(&mut self, len: usize) {
        match u32::try_from(len) {
            Ok(len) => self.u32(len),
            Err(_) => self.fits = false,
        }
    }

    fn opt(&mut self, value: Option<u64>) {
        match value {
            Some(value) => {
                self.u8(1);
                self.u64(value);
            }
            None => self.u8(0),
        }
    }

    fn str(&mut self, text: &str) {
        self.len(text.len());
        self.bytes(text.as_bytes());
    }
}

struct Decoder<'a> {
    bytes: &'a [u8],
}

impl<'a> Decoder<'a> {
    fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
        let (head, rest) = self.bytes.split_first_chunk::<N>()?;
        self.bytes = rest;
        Some(*head)
    }

    fn u8(&mut self) -> Option<u8> {
        Some(self.take::<1>()?[0])
    }

    fn bool(&mut self) -> Option<bool> {
        match self.u8()? {
            0 => Some(false),
            1 => Some(true),
            _ => None,
        }
    }

    fn u16(&mut self) -> Option<u16> {
        Some(u16::from_le_bytes(self.take()?))
    }

    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes(self.take()?))
    }

    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.take()?))
    }

    fn opt(&mut self) -> Option<Option<u64>> {
        match self.u8()? {
            0 => Some(None),
            1 => Some(Some(self.u64()?)),
            _ => None,
        }
    }

    fn str(&mut self) -> Option<&'a str> {
        let len = usize::try_from(self.u32()?).ok()?;
        if len > self.bytes.len() {
            return None;
        }
        let (text, rest) = self.bytes.split_at(len);
        self.bytes = rest;
        std::str::from_utf8(text).ok()
    }

    fn string(&mut self) -> Option<String> {
        self.str().map(str::to_owned)
    }

    fn op(&mut self) -> Option<crate::work::Op> {
        crate::work::Op::ALL.get(usize::from(self.u8()?)).copied()
    }

    fn span(&mut self) -> Option<crate::work::Span> {
        crate::work::Span::ALL.get(usize::from(self.u8()?)).copied()
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::work::{Op, Span};

    /// One record of every variant, with every field set to something
    /// other than its default so a swapped field shows.
    pub(crate) fn every_record() -> Vec<Record> {
        vec![
            Record::Thread {
                id: 7,
                os_tid: 4242,
                name: "roc-effect".into(),
                first: 99,
            },
            Record::Tick(Tick {
                id: 1,
                kind: Some(TickKind::Deliver),
                start: 2,
                end: 3,
                turn: 4,
                apply: 5,
                sync: 6,
                layout: 7,
                arrange: 8,
                paint: 9,
                turns: 10,
                command_bytes: 11,
                effects_started: 12,
                effects_completed: 13,
                rasters_queued: 14,
                alloc_bytes: 15,
                alloc_calls: 16,
                free_calls: 17,
                live_bytes: 18,
                peak_live_bytes: u64::MAX,
            }),
            Record::Tick(Tick::default()),
            Record::Turn(Turn {
                id: 20,
                tick: 1,
                kind: TurnKind::EffectAnswer,
                start: 21,
                end: 22,
                node: 23,
                handler: 24,
                effect_id: 25,
                payload_bytes: 26,
                command_bytes: 27,
                alloc_bytes: 28,
                alloc_calls: 29,
                coalesced: true,
            }),
            Record::Sync(Sync {
                id: 30,
                tick: 1,
                start: 31,
                end: 32,
                turns: 33,
                command_bytes: 34,
                changed: 35,
                structure: 36,
                removed: 37,
                full: true,
                layout: 38,
                arrange: 39,
                paint: 40,
                changed_paths: "button [0 2]; label [1] \u{e9}".into(),
            }),
            Record::SyncWork {
                sync: 30,
                op: Op::ALL[Op::ALL.len() - 1],
                count: 41,
            },
            Record::Finding {
                sync: 30,
                kind: FindingKind::WholeRedraw,
                op: Some(Op::Invalidate),
                value: 42,
                per_node: 43,
            },
            Record::Finding {
                sync: 30,
                kind: FindingKind::Slow,
                op: None,
                value: 44,
                per_node: 0,
            },
            Record::Log {
                at: 45,
                level: LogLevel::Expect,
                text: "expect failed: 1 == 2".into(),
            },
            Record::SpecStep(Box::new(SpecStep {
                spec: "todos".into(),
                test: "adds".into(),
                step: "click".into(),
                args: vec!["add".into(), "\"quoted\"".into()],
                line: 46,
                column: 47,
                start: 48,
                end: 49,
                work: vec![(Op::SetText, 50), (Op::Paint, 51)],
                spans: vec![(Span::ALL[Span::ALL.len() - 1], 52, 53)],
                gdi_before: 54,
                gdi_after: 55,
                user_before: 56,
                user_after: 57,
                peak_working_set: 58,
                expectation: "set-text 1 2".into(),
                passed: true,
            })),
            Record::Effect(Effect {
                effect_id: 59,
                kind: 60,
                event: EffectEvent::TimedOut,
                at: 61,
                bytes: 62,
                outcome: "ok",
                turn: 63,
            }),
            Record::Effect(Effect {
                effect_id: 59,
                kind: 60,
                event: EffectEvent::Completed,
                at: 61,
                bytes: 62,
                outcome: "partial-read",
                turn: 0,
            }),
            Record::Span(SpanRecord {
                span: Span::Sync,
                start: 64,
                end: 65,
                depth: 66,
                arg: 67,
            }),
            Record::Input(Input {
                id: 68,
                msg: 0x0201,
                os_time_ms: 69,
                received: 70,
                turn: 71,
                turn_end: Some(72),
                sync: 73,
                sync_end: None,
                painted: Some(0),
            }),
            Record::Message {
                tick: 1,
                msg: 0x000F,
                hwnd: 0xdead_beef,
                start: 74,
                end: 75,
            },
            Record::NativeCall {
                sync: 30,
                at: 76,
                op: Op::SetWindowPos,
                hwnd: 77,
            },
            Record::Command {
                turn: 20,
                opcode: 32,
                count: 78,
                bytes: 79,
            },
            Record::Allocation {
                at: 80,
                kind: AllocKind::Realloc,
                address: 81,
                prior_address: 82,
                bytes: 83,
                prior_bytes: 84,
                turn: 20,
                weight: 85,
                prior_weight: 0,
            },
            Record::AllocTotal(AllocTotal {
                turn: 20,
                start: 86,
                end: 87,
                allocs: 88,
                reallocs: 89,
                frees: 90,
                allocated_bytes: 91,
                released_bytes: 92,
                classes: [93, 94, 95, 96, 97],
            }),
            Record::WorkerJob(Box::new(WorkerJob {
                effect_id: 85,
                task: "example.org/words/count".into(),
                queued: 86,
                started: 87,
                ended: 88,
                wait: WaitReason::Memory,
                declared: 89,
                reserved: 90,
                peak: 91,
                retained: 92,
                cancelled: true,
            })),
        ]
    }

    #[test]
    fn every_record_round_trips() {
        let records = every_record();
        let families: std::collections::BTreeSet<_> = records.iter().map(Record::family).collect();
        assert_eq!(families.len(), Family::ALL.len(), "a family has no case");

        let mut buffer = vec![0u8; 4096];
        let mut pos = 0;
        for record in &records {
            pos += encode_into(record, &mut buffer[pos..]).expect("fits");
        }
        let mut read = 0;
        for record in &records {
            let (decoded, len) = decode(&buffer[read..pos]).expect("decodes");
            assert_eq!(&decoded, record);
            read += len;
        }
        assert_eq!(read, pos);
    }

    #[test]
    fn short_or_damaged_bytes_do_not_decode() {
        let record = &every_record()[1];
        let mut buffer = [0u8; 512];
        let len = encode_into(record, &mut buffer).unwrap();
        for cut in 0..len {
            assert!(encode_into(record, &mut buffer[..cut]).is_none());
            assert!(decode(&buffer[..cut]).is_none());
        }
        buffer[2] = 200;
        assert!(decode(&buffer[..len]).is_none());
    }

    #[test]
    fn long_log_text_is_cut_at_a_character_boundary() {
        let text = "\u{e9}".repeat(LOG_TEXT_LIMIT);
        let record = Record::Log {
            at: 1,
            level: LogLevel::Dbg,
            text,
        };
        let mut buffer = vec![0u8; 64 * 1024];
        let len = encode_into(&record, &mut buffer).unwrap();
        let Record::Log { text, .. } = decode(&buffer[..len]).unwrap().0 else {
            unreachable!()
        };
        assert_eq!(text.len(), LOG_TEXT_LIMIT);
    }

    #[test]
    fn records_past_the_length_prefix_do_not_encode() {
        let record = Record::Sync(Sync {
            changed_paths: "x".repeat(70_000),
            ..Sync::default()
        });
        let mut buffer = vec![0u8; 128 * 1024];
        assert!(encode_into(&record, &mut buffer).is_none());
    }
}
