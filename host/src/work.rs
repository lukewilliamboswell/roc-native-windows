//! Thread-local counters of the native work the host does.
//!
//! Every counted Win32 call goes through `crate::native`, and the hot host
//! walks (`sync_node`, `style_node`, `layout`, `arrange`) count their visits.
//! Tests and spec steps read the counters to assert work budgets.
//!
//! Counting stays on in release builds because spec runs execute the app's
//! own release host. An increment is one add to a `const`-initialised
//! thread-local, a few instructions against the microseconds each Win32
//! call costs, and it allocates nothing. Only tracing, which records which
//! HWND each call touched, allocates, and only tests and spec runs turn it
//! on.

use std::cell::{Cell, RefCell};

macro_rules! ops {
    ($($op:ident = $name:literal),* $(,)?) => {
        /// One kind of counted work. The name is what `(expect-work ...)`
        /// spec steps use.
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
        #[repr(u8)]
        pub(crate) enum Op { $($op),* }

        impl Op {
            pub(crate) const ALL: &[Op] = &[$(Op::$op),*];

            pub(crate) fn name(self) -> &'static str {
                match self { $(Op::$op => $name),* }
            }
        }
    };
}

ops! {
    SetWindowPos = "set-window-pos",
    SetWindowPosRedundant = "set-window-pos-redundant",
    FrameChanged = "frame-changed",
    Invalidate = "invalidate",
    InvalidateErase = "invalidate-erase",
    Redraw = "redraw",
    RedrawErase = "redraw-erase",
    RedrawFrame = "redraw-frame",
    RedrawAllChildren = "redraw-all",
    RedrawBulk = "redraw-bulk",
    SetText = "set-text",
    EnableWindow = "enable-window",
    SetTextRedundant = "set-text-redundant",
    RepaintMessage = "repaint-message",
    SetFont = "set-font",
    CreateBrush = "create-brush",
    CreateFont = "create-font",
    DeleteObject = "delete-object",
    DwmSet = "dwm-set",
    DwmSetRedundant = "dwm-set-redundant",
    SetTheme = "set-theme",
    SetProp = "set-prop",
    SetScrollInfo = "set-scroll-info",
    Paint = "paint",
    Erase = "erase",
    NcPaint = "nc-paint",
    MeasureText = "measure-text",
    SyncVisit = "sync-visit",
    StyleVisit = "style-visit",
    LayoutVisit = "layout-visit",
    Arrange = "arrange",
    SurfaceSync = "surface-sync",
    PumpTick = "pump-tick",
    FontVerify = "font-verify",
    IconDecode = "icon-decode",
    ClassName = "class-name",
    SystemQuery = "system-query",
    CollectionScan = "collection-scan",
    ListRead = "list-read",
    ListInsert = "list-insert",
    ListDelete = "list-delete",
    ListSetText = "list-set-text",
    ListMessage = "list-message",
    ChoiceRead = "choice-read",
    ChoiceInsert = "choice-insert",
    ChoiceDelete = "choice-delete",
    ChoiceSet = "choice-set",
    ChoiceMessage = "choice-message",
    SetRedraw = "set-redraw",
    TreeRead = "tree-read",
    TreeQuery = "tree-query",
    TreeEdit = "tree-edit",
    UiaEvent = "uia-event",
    UiaSnapshot = "uia-snapshot",
    UiaLookup = "uia-lookup",
    InvalidateRect = "invalidate-rect",
    ScrollWindow = "scroll-window",
    TreeScan = "tree-scan",
    TreeShift = "tree-shift",
    PlanVisit = "plan-visit",
    BridgeVisit = "bridge-visit",
    RocTurn = "roc-turn",
    CommandBytes = "command-bytes",
    RasterQueued = "raster-queued",
    RasterDropped = "raster-dropped",
    RasterBacklog = "raster-backlog",
    SceneRaster = "scene-raster",
    SceneUpload = "scene-upload",
    BufferPrepare = "buffer-prepare",
    GeometryPrepare = "geometry-prepare",
    LayerCacheHit = "layer-cache-hit",
    LayerCacheMiss = "layer-cache-miss",
    ExposedStripPx = "exposed-strip-px",
    Pick = "pick",
    A11yVirtualNodes = "a11y-virtual-nodes",
    VirtualWindowShift = "virtual-window-shift",
    StickyResolve = "sticky-resolve",
    DndHitTest = "dnd-hit-test",
    RedrawMaterial = "redraw-material",
    ViewCreate = "view-create",
    ViewRemove = "view-remove",
}

const N: usize = Op::ALL.len();

thread_local! {
    static COUNTS: [Cell<u64>; N] = const { [const { Cell::new(0) }; N] };
    static MARK: Cell<[u64; N]> = const { Cell::new([0; N]) };
    static TRACING: Cell<bool> = const { Cell::new(false) };
    static TRACE: RefCell<Vec<(Op, usize)>> = const { RefCell::new(Vec::new()) };
}

impl Op {
    pub(crate) fn parse(name: &str) -> Option<Op> {
        Op::ALL.iter().copied().find(|op| op.name() == name)
    }

    pub(crate) fn names() -> String {
        Op::ALL
            .iter()
            .map(|op| op.name())
            .collect::<Vec<_>>()
            .join(" ")
    }
}

#[inline(always)]
pub(crate) fn count(op: Op) {
    add(op, 1);
}

#[inline(always)]
pub(crate) fn add(op: Op, n: u64) {
    COUNTS.with(|counts| {
        let cell = &counts[op as usize];
        cell.set(cell.get().wrapping_add(n));
    });
}

/// Count work on one window, and remember the window while tracing.
#[inline(always)]
pub(crate) fn touch(op: Op, hwnd: usize) {
    count(op);
    if tracing() {
        TRACE.with(|trace| trace.borrow_mut().push((op, hwnd)));
    }
    if crate::observe::admits(crate::observe::Detail::Full) {
        native_call(op, hwnd);
    }
}

thread_local! {
    /// The windows whose `WM_PAINT` is being handled, innermost last.
    static PAINTING: RefCell<Vec<usize>> = const { RefCell::new(Vec::new()) };
}

/// A `WM_PAINT` of one window being handled; see `paint`.
pub(crate) struct PaintScope(Option<usize>);

impl Drop for PaintScope {
    fn drop(&mut self) {
        if let Some(hwnd) = self.0 {
            PAINTING.with(|painting| {
                let mut painting = painting.borrow_mut();
                if let Some(at) = painting.iter().rposition(|&at| at == hwnd) {
                    painting.remove(at);
                }
            });
        }
    }
}

/// Count one `paint` of `hwnd` for the `WM_PAINT` being handled, while the
/// scope lives. Every place a `WM_PAINT` passes through opens one: the
/// message loop that dispatches a queued one, and each window procedure
/// and subclass that handles one, since a paint sent straight to a window
/// (`UpdateWindow`, `RDW_UPDATENOW`, or a control repainting itself inside
/// a message) comes through no message loop. A scope opened for a window
/// already being painted is the same message passed along, and counts
/// nothing, so a sync that paints shows each paint once in its work.
pub(crate) fn paint(hwnd: usize) -> PaintScope {
    let fresh = PAINTING.with(|painting| {
        let mut painting = painting.borrow_mut();
        let fresh = !painting.contains(&hwnd);
        if fresh {
            painting.push(hwnd);
        }
        fresh
    });
    if !fresh {
        return PaintScope(None);
    }
    touch(Op::Paint, hwnd);
    PaintScope(Some(hwnd))
}

#[cold]
fn native_call(op: Op, hwnd: usize) {
    crate::observe::emit(crate::observe::Record::NativeCall {
        sync: current_sync(),
        at: ticks(),
        op,
        hwnd: hwnd as u64,
    });
}

thread_local! {
    static CURRENT_SYNC: Cell<u64> = const { Cell::new(0) };
}

/// The observatory id of the native sync running on this thread, so a
/// `native_calls` row can name it. 0 outside one.
#[inline]
pub(crate) fn current_sync() -> u64 {
    CURRENT_SYNC.with(Cell::get)
}

/// Set the sync running on this thread, returning the previous one.
#[inline]
pub(crate) fn set_current_sync(id: u64) -> u64 {
    CURRENT_SYNC.with(|sync| sync.replace(id))
}

#[inline(always)]
pub(crate) fn tracing() -> bool {
    TRACING.with(Cell::get)
}

/// Start recording which window each counted call touches, and the shadow
/// state `crate::native` keeps to spot redundant writes.
pub(crate) fn begin_tracing() {
    TRACING.with(|on| on.set(true));
}

/// Stop recording traced calls and discard any buffered entries.
#[cfg(test)]
pub(crate) fn end_tracing() {
    TRACING.with(|on| on.set(false));
    TRACE.with(|trace| trace.borrow_mut().clear());
}

/// Take the calls recorded since the last take or mark.
#[cfg(test)]
pub(crate) fn take_trace() -> Vec<(Op, usize)> {
    TRACE.with(|trace| std::mem::take(&mut *trace.borrow_mut()))
}

/// A snapshot or a difference of every counter.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Work(pub(crate) [u64; N]);

impl Default for Work {
    fn default() -> Self {
        Work([0; N])
    }
}

impl Work {
    pub(crate) fn now() -> Self {
        Work(COUNTS.with(|counts| std::array::from_fn(|i| counts[i].get())))
    }

    pub(crate) fn since(start: Work) -> Self {
        let now = Self::now();
        Work(std::array::from_fn(|i| now.0[i].wrapping_sub(start.0[i])))
    }

    pub(crate) fn get(&self, op: Op) -> u64 {
        self.0[op as usize]
    }

    /// Fail when any counter exceeds its budget.
    #[cfg(test)]
    #[track_caller]
    pub(crate) fn at_most(&self, budget: &[(Op, u64)]) {
        let over: Vec<_> = budget
            .iter()
            .filter(|(op, max)| self.get(*op) > *max)
            .map(|(op, max)| format!("{} = {} (budget {max})", op.name(), self.get(*op)))
            .collect();
        assert!(
            over.is_empty(),
            "work over budget: {}\nall: {self}",
            over.join(", ")
        );
    }
}

impl std::fmt::Display for Work {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let mut first = true;
        for &op in Op::ALL {
            let n = self.get(op);
            if n != 0 {
                if !first {
                    f.write_str(" ")?;
                }
                write!(f, "{}={n}", op.name())?;
                first = false;
            }
        }
        if first {
            f.write_str("none")?;
        }
        Ok(())
    }
}

impl std::fmt::Debug for Work {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        std::fmt::Display::fmt(self, f)
    }
}

/// Run `f` and return the work it did on this thread.
#[cfg(test)]
pub(crate) fn measure<R>(f: impl FnOnce() -> R) -> (R, Work) {
    let start = Work::now();
    let result = f();
    (result, Work::since(start))
}

/// Remember the counters, so `since_mark` reports the work done after now.
pub(crate) fn mark() {
    MARK.with(|mark| mark.set(Work::now().0));
    TRACE.with(|trace| trace.borrow_mut().clear());
}

/// Leave the work done since `start` out of `since_mark`, for checks such
/// as the spec verify mode that must not count against a step's budget.
pub(crate) fn exclude_since(start: Work) {
    let extra = Work::since(start);
    MARK.with(|mark| {
        let mut counts = mark.get();
        for (count, extra) in counts.iter_mut().zip(extra.0) {
            *count = count.wrapping_add(extra);
        }
        mark.set(counts);
    });
}

pub(crate) fn since_mark() -> Work {
    Work::since(Work(MARK.with(Cell::get)))
}

macro_rules! spans {
    ($($span:ident = $name:literal),* $(,)?) => {
        /// One timed phase of the host's work. Spans nest, and each total
        /// is inclusive: `pump` holds the turns, applies and syncs of its
        /// tick, `sync` holds layout and arrange, and `arrange` holds the
        /// layout it runs. A span that re-enters itself is timed once.
        #[derive(Clone, Copy, Debug, PartialEq, Eq)]
        #[repr(u8)]
        pub(crate) enum Span { $($span),* }

        impl Span {
            pub(crate) const ALL: &[Span] = &[$(Span::$span),*];

            pub(crate) fn name(self) -> &'static str {
                match self { $(Span::$span => $name),* }
            }
        }
    };
}

spans! {
    Turn = "turn",
    Apply = "apply",
    Sync = "sync",
    Layout = "layout",
    Arrange = "arrange",
    Paint = "paint",
    Pump = "pump",
    Message = "message",
    RocWork = "roc-work",
    EffectJob = "effect-job",
    RasterDecode = "raster-decode",
    ShaderRender = "shader-render",
    StorageWrite = "storage-write",
    SaveJob = "save-job",
    WindowPos = "window-pos",
    Hide = "hide",
    Prune = "prune",
    ColumnWidth = "column-width",
    SyncView = "sync-view",
    Style = "style",
    Ground = "ground",
    SceneRaster = "scene-raster",
    SceneUpload = "scene-upload",
    BufferPrepare = "buffer-prepare",
    D3d11Init = "d3d11-init",
    FontLoad = "font-load",
    ShaderBake = "shader-bake",
}

const S: usize = Span::ALL.len();

thread_local! {
    static SPAN_TICKS: [Cell<u64>; S] = const { [const { Cell::new(0) }; S] };
    static SPAN_CALLS: [Cell<u64>; S] = const { [const { Cell::new(0) }; S] };
    static SPAN_DEPTH: [Cell<u32>; S] = const { [const { Cell::new(0) }; S] };
    /// How many distinct spans this thread is inside, for the observatory.
    static NEST: Cell<u8> = const { Cell::new(0) };
}

/// The performance counter, in `frequency()` ticks per second.
///
/// `QueryPerformanceCounter` reads the invariant TSC in user mode on the
/// machines Windows 10 and 11 run on, about 20 ns a call and no syscall,
/// so a span costs two reads and a few thread-local adds. A step does a
/// handful of spans (one per turn, apply, sync, layout and arrange, one
/// per paint message) against the microseconds each Win32 call costs, so
/// timing stays on in release builds like the counters.
/// `spans_cost_little` measures it.
#[inline(always)]
pub(crate) fn ticks() -> u64 {
    #[cfg(windows)]
    {
        let mut now = 0i64;
        // SAFETY: The out pointer is a live local.
        unsafe { windows_sys::Win32::System::Performance::QueryPerformanceCounter(&mut now) };
        now as u64
    }
    #[cfg(not(windows))]
    {
        use std::sync::OnceLock;
        static EPOCH: OnceLock<std::time::Instant> = OnceLock::new();
        EPOCH
            .get_or_init(std::time::Instant::now)
            .elapsed()
            .as_nanos() as u64
    }
}

/// Performance counter ticks per second, fixed at boot.
pub(crate) fn frequency() -> u64 {
    #[cfg(windows)]
    {
        use std::sync::atomic::{AtomicU64, Ordering};
        static FREQUENCY: AtomicU64 = AtomicU64::new(0);
        let cached = FREQUENCY.load(Ordering::Relaxed);
        if cached != 0 {
            return cached;
        }
        let mut frequency = 0i64;
        // SAFETY: The out pointer is a live local.
        unsafe {
            windows_sys::Win32::System::Performance::QueryPerformanceFrequency(&mut frequency)
        };
        let frequency = (frequency as u64).max(1);
        FREQUENCY.store(frequency, Ordering::Relaxed);
        frequency
    }
    #[cfg(not(windows))]
    {
        1_000_000_000
    }
}

/// Microseconds in `ticks` performance counter ticks.
pub(crate) fn micros(ticks: u64) -> u64 {
    (u128::from(ticks) * 1_000_000 / u128::from(frequency())) as u64
}

/// Times one span until dropped. Hold it for the phase:
/// `let _span = work::span(Span::Sync);`.
///
/// While the observatory records at standard detail, each outermost span
/// also becomes a `spans` row; `arg` is the message id or effect id.
#[must_use]
pub(crate) struct SpanGuard {
    span: Span,
    start: u64,
    arg: u64,
    outer: bool,
}

#[inline(always)]
pub(crate) fn span(span: Span) -> SpanGuard {
    span_with(span, 0)
}

/// Merge span ticks and call count measured on another thread (such as the
/// dedicated UI engine thread) into this thread's totals.
#[inline(always)]
pub(crate) fn add_span(span: Span, elapsed_ticks: u64, calls: u64) {
    let i = span as usize;
    SPAN_TICKS.with(|total| total[i].set(total[i].get().wrapping_add(elapsed_ticks)));
    SPAN_CALLS.with(|count| count[i].set(count[i].get().wrapping_add(calls)));
}

/// A span that names what it timed: a message id or an effect id.
#[inline(always)]
pub(crate) fn span_with(span: Span, arg: u64) -> SpanGuard {
    let outer = SPAN_DEPTH.with(|depth| {
        let cell = &depth[span as usize];
        cell.set(cell.get() + 1);
        cell.get() == 1
    });
    if outer {
        NEST.with(|nest| nest.set(nest.get().saturating_add(1)));
    }
    SpanGuard {
        span,
        start: if outer { ticks() } else { 0 },
        arg,
        outer,
    }
}

impl Drop for SpanGuard {
    #[inline(always)]
    fn drop(&mut self) {
        let i = self.span as usize;
        let outer = SPAN_DEPTH.with(|depth| {
            let cell = &depth[i];
            cell.set(cell.get() - 1);
            cell.get() == 0
        });
        if outer {
            let end = ticks();
            let elapsed = end.wrapping_sub(self.start);
            SPAN_TICKS.with(|total| total[i].set(total[i].get().wrapping_add(elapsed)));
            SPAN_CALLS.with(|calls| calls[i].set(calls[i].get().wrapping_add(1)));
        }
        if self.outer {
            let depth = NEST.with(|nest| {
                let depth = nest.get().saturating_sub(1);
                nest.set(depth);
                depth
            });
            if crate::observe::admits(crate::observe::Detail::Standard) {
                span_row(self.span, self.start, depth, self.arg);
            }
        }
    }
}

/// Window messages shorter than this are not `spans` rows: a running app
/// dispatches thousands, and only slow ones explain a slow frame. The
/// `full` level records every message in `messages` instead.
const MESSAGE_SPAN_US: u64 = 1_000;

#[cold]
fn span_row(span: Span, start: u64, depth: u8, arg: u64) {
    let end = ticks();
    if span == Span::Message && micros(end.wrapping_sub(start)) < MESSAGE_SPAN_US {
        return;
    }
    crate::observe::emit(crate::observe::Record::Span(crate::observe::SpanRecord {
        span,
        start,
        end,
        depth,
        arg,
    }));
}

/// A snapshot or a difference of every span's total ticks and entries.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub(crate) struct Spans {
    ticks: [u64; S],
    calls: [u64; S],
}

impl Spans {
    pub(crate) fn now() -> Self {
        Spans {
            ticks: SPAN_TICKS.with(|t| std::array::from_fn(|i| t[i].get())),
            calls: SPAN_CALLS.with(|c| std::array::from_fn(|i| c[i].get())),
        }
    }

    pub(crate) fn since(start: Spans) -> Self {
        let now = Self::now();
        Spans {
            ticks: std::array::from_fn(|i| now.ticks[i].wrapping_sub(start.ticks[i])),
            calls: std::array::from_fn(|i| now.calls[i].wrapping_sub(start.calls[i])),
        }
    }

    pub(crate) fn plus(&self, other: &Spans) -> Self {
        Spans {
            ticks: std::array::from_fn(|i| self.ticks[i].wrapping_add(other.ticks[i])),
            calls: std::array::from_fn(|i| self.calls[i].wrapping_add(other.calls[i])),
        }
    }

    /// Leave `other` out, as the spec verify mode leaves its work out.
    pub(crate) fn minus(&self, other: &Spans) -> Self {
        Spans {
            ticks: std::array::from_fn(|i| self.ticks[i].saturating_sub(other.ticks[i])),
            calls: std::array::from_fn(|i| self.calls[i].saturating_sub(other.calls[i])),
        }
    }

    pub(crate) fn micros(&self, span: Span) -> u64 {
        micros(self.ticks[span as usize])
    }

    /// The span's total in performance counter ticks.
    pub(crate) fn ticks(&self, span: Span) -> u64 {
        self.ticks[span as usize]
    }

    pub(crate) fn calls(&self, span: Span) -> u64 {
        self.calls[span as usize]
    }
}

impl std::fmt::Display for Spans {
    /// `turn 1.2 ms (3), sync 0.4 ms`, skipping spans that did not run.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let mut first = true;
        for &span in Span::ALL {
            let calls = self.calls(span);
            if calls == 0 {
                continue;
            }
            if !first {
                f.write_str(", ")?;
            }
            first = false;
            let us = self.micros(span);
            write!(f, "{} {}.{} ms", span.name(), us / 1000, us % 1000 / 100)?;
            if calls > 1 {
                write!(f, " ({calls})")?;
            }
        }
        if first {
            f.write_str("none")?;
        }
        Ok(())
    }
}

/// Watches the native work of each sync in a running app, and names the
/// turns whose work is out of proportion to their change. See
/// docs/contributing.adoc#budget-sentry.
pub(crate) mod sentry {
    use super::{Op, Work, micros};

    /// A counter may do this much work per changed node...
    pub(crate) const PER_NODE: u64 = 16;
    /// ...beyond this much for the whole sync, before it is named.
    pub(crate) const FLOOR: u64 = 256;
    /// A sync slower than one 60 Hz frame drops a frame.
    pub(crate) const FRAME_US: u64 = 16_000;
    /// At most one line per this many microseconds; the next line says how
    /// many turns it held back.
    pub(crate) const QUIET_US: u64 = 1_000_000;

    /// Counters that are not native work a change causes: polls, reads
    /// of system state, the Roc side of a turn, paints owed to an earlier
    /// turn, and image and buffer jobs.
    fn judged(op: Op) -> bool {
        !matches!(
            op,
            Op::PumpTick
                | Op::ClassName
                | Op::SystemQuery
                | Op::RocTurn
                | Op::CommandBytes
                | Op::RasterQueued
                | Op::RasterDropped
                | Op::RasterBacklog
                | Op::SceneRaster
                | Op::SceneUpload
                | Op::BufferPrepare
                | Op::GeometryPrepare
                | Op::LayerCacheHit
                | Op::LayerCacheMiss
                | Op::ExposedStripPx
                | Op::Pick
                | Op::A11yVirtualNodes
                | Op::Paint
                | Op::Erase
                | Op::NcPaint
                | Op::SurfaceSync
        )
    }

    /// What made a sync disproportionate.
    #[derive(Debug, PartialEq, Eq)]
    pub(crate) enum Finding {
        /// A counter above `PER_NODE` per changed node and `FLOOR`.
        PerNode(Op, u64),
        /// `RedrawWindow` with `RDW_ALLCHILDREN` on a turn that changed no
        /// appearance and opened no window.
        WholeRedraw(u64),
        /// WM_PAINTs handled inside the sync, on a turn that changed no
        /// appearance: a control painting itself synchronously, where the
        /// sync means to leave painting to WM_PAINT after it.
        PaintInSync(u64),
        /// The sync took longer than a frame, in microseconds.
        Slow(u64),
    }

    /// Judge one sync: its work, the number of nodes it changed and removed,
    /// its elapsed performance counter ticks, and whether it changed a
    /// window's appearance or the set of windows.
    pub(crate) fn judge(
        work: &Work,
        changed: usize,
        removed: usize,
        ticks: u64,
        restyle: bool,
    ) -> Vec<Finding> {
        let base_allowed = PER_NODE.saturating_mul(changed.max(1) as u64).max(FLOOR);
        let remove_allowed = PER_NODE
            .saturating_mul(changed.saturating_add(removed).max(1) as u64)
            .max(FLOOR);
        let mut findings: Vec<Finding> = Op::ALL
            .iter()
            .filter(|&&op| judged(op) && !matches!(op, Op::RedrawAllChildren | Op::RedrawBulk))
            .filter(|&&op| {
                let allowed = if op == Op::ViewRemove {
                    remove_allowed
                } else {
                    base_allowed
                };
                work.get(op) > allowed
            })
            .map(|&op| Finding::PerNode(op, work.get(op)))
            .collect();
        // A backdrop material switch redraws the frame independently of
        // the window's appearance attribute. Discount only that call, so
        // extra redraws and synchronous paints still produce findings.
        let redraws = work
            .get(Op::RedrawAllChildren)
            .saturating_sub(work.get(Op::RedrawMaterial))
            + work.get(Op::RedrawBulk);
        if redraws > 0 && !restyle {
            findings.push(Finding::WholeRedraw(redraws));
        }
        let paints = work.get(Op::Paint);
        if paints > 0 && !restyle {
            findings.push(Finding::PaintInSync(paints));
        }
        let us = micros(ticks);
        if us > FRAME_US {
            findings.push(Finding::Slow(us));
        }
        findings
    }

    /// Lets one line through per `QUIET_US`.
    #[derive(Default)]
    pub(crate) struct RateLimit {
        last: Option<u64>,
        held: u64,
    }

    impl RateLimit {
        /// At `now` microseconds, say whether to log, and how many lines
        /// were held back since the last one.
        pub(crate) fn allow(&mut self, now: u64) -> Option<u64> {
            match self.last {
                Some(last) if now.saturating_sub(last) < QUIET_US => {
                    self.held += 1;
                    None
                }
                _ => {
                    self.last = Some(now);
                    Some(std::mem::take(&mut self.held))
                }
            }
        }
    }

    pub(crate) fn describe(findings: &[Finding], changed: usize) -> String {
        findings
            .iter()
            .map(|finding| match *finding {
                Finding::PerNode(op, n) => format!(
                    "{}={n} ({} per changed node)",
                    op.name(),
                    n / changed.max(1) as u64
                ),
                Finding::WholeRedraw(n) => {
                    format!("redraw-all={n} on a turn that changed no appearance")
                }
                Finding::PaintInSync(n) => format!("paint={n} inside the sync"),
                Finding::Slow(us) => format!(
                    "sync took {}.{} ms (frame budget {} ms)",
                    us / 1000,
                    us % 1000 / 100,
                    FRAME_US / 1000
                ),
            })
            .collect::<Vec<_>>()
            .join(", ")
    }
}

/// A comparison in an `(expect-work ...)` step or a budget test.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Bound {
    AtMost,
    Exactly,
    AtLeast,
}

impl Bound {
    pub(crate) fn parse(text: &str) -> Option<Self> {
        match text {
            "<=" => Some(Self::AtMost),
            "=" => Some(Self::Exactly),
            ">=" => Some(Self::AtLeast),
            _ => None,
        }
    }

    pub(crate) fn holds(self, actual: u64, limit: u64) -> bool {
        match self {
            Self::AtMost => actual <= limit,
            Self::Exactly => actual == limit,
            Self::AtLeast => actual >= limit,
        }
    }

    pub(crate) fn symbol(self) -> &'static str {
        match self {
            Self::AtMost => "<=",
            Self::Exactly => "=",
            Self::AtLeast => ">=",
        }
    }
}

/// Check `(counter bound limit)` triples against `work`, naming every
/// failure and the whole step's work.
pub(crate) fn check(work: &Work, triples: &[&str]) -> crate::Result<()> {
    let (triples, rest) = triples.as_chunks::<3>();
    if triples.is_empty() || !rest.is_empty() {
        return Err("expect-work needs one or more (counter bound limit) triples".into());
    }
    let mut failures = Vec::new();
    for [name, bound, limit] in triples {
        let op = Op::parse(name)
            .ok_or_else(|| format!("unknown work counter {name:?}; known: {}", Op::names()))?;
        let bound = Bound::parse(bound)
            .ok_or_else(|| format!("unknown bound {bound:?}; use <=, = or >="))?;
        let limit: u64 = limit
            .parse()
            .map_err(|_| format!("invalid work limit {limit:?}"))?;
        let actual = work.get(op);
        if !bound.holds(actual, limit) {
            failures.push(format!(
                "{} = {actual}, expected {} {limit}",
                op.name(),
                bound.symbol()
            ));
        }
    }
    if failures.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "{} (the previous step did: {work})",
            failures.join(", ")
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_round_trip_and_are_unique() {
        for &op in Op::ALL {
            assert_eq!(Op::parse(op.name()), Some(op));
        }
        let mut names: Vec<_> = Op::ALL.iter().map(|op| op.name()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), Op::ALL.len());
    }

    #[test]
    fn counts_are_per_thread_and_differences_are_exact() {
        let start = Work::now();
        count(Op::Invalidate);
        add(Op::LayoutVisit, 3);
        let work = Work::since(start);
        assert_eq!(work.get(Op::Invalidate), 1);
        assert_eq!(work.get(Op::LayoutVisit), 3);
        assert_eq!(work.to_string(), "invalidate=1 layout-visit=3");
        std::thread::spawn(|| assert_eq!(Work::now().get(Op::Invalidate), 0))
            .join()
            .unwrap();
    }

    #[test]
    fn spans_nest_inclusively_and_time_reentry_once() {
        let start = Spans::now();
        {
            let _sync = span(Span::Sync);
            let _layout = span(Span::Layout);
            {
                let _again = span(Span::Layout);
                std::thread::sleep(std::time::Duration::from_millis(2));
            }
        }
        let spans = Spans::since(start);
        assert_eq!(spans.calls(Span::Sync), 1);
        assert_eq!(spans.calls(Span::Layout), 1);
        assert_eq!(spans.calls(Span::Paint), 0);
        assert!(spans.micros(Span::Layout) >= 1_500, "{spans}");
        assert!(spans.micros(Span::Sync) >= spans.micros(Span::Layout));
        assert!(spans.to_string().starts_with("sync "), "{spans}");
        std::thread::spawn(|| assert_eq!(Spans::now().calls(Span::Sync), 0))
            .join()
            .unwrap();
    }

    /// A span is two performance counter reads and a few thread-local
    /// adds. Release builds measure about 20-40 ns a span; the bound here
    /// holds for unoptimised test builds on a loaded CI runner too.
    #[test]
    fn spans_cost_little() {
        const N: u64 = 200_000;
        let begin = ticks();
        for _ in 0..N {
            let _span = span(Span::Apply);
        }
        let per_span_ns = micros(ticks() - begin) * 1000 / N;
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("one span costs {per_span_ns} ns");
        }
        assert!(per_span_ns < 2_000, "a span cost {per_span_ns} ns");
    }

    fn work(pairs: &[(Op, u64)]) -> Work {
        let mut work = Work([0; N]);
        for &(op, n) in pairs {
            work.0[op as usize] = n;
        }
        work
    }

    #[test]
    fn sentry_names_disproportionate_syncs_only() {
        use sentry::{Finding, judge};
        let frame = frequency() * sentry::FRAME_US / 1_000_000;
        // A one-node change that lays out a thousand nodes.
        let bad = work(&[(Op::LayoutVisit, 1_000), (Op::SetText, 1)]);
        assert_eq!(
            judge(&bad, 1, 0, 0, false),
            [Finding::PerNode(Op::LayoutVisit, 1_000)]
        );
        // Changing every row of a thousand costs that much and is fine.
        assert!(judge(&bad, 1_000, 0, 0, false).is_empty());
        // A normal one-leaf change.
        let normal = work(&[(Op::SyncVisit, 1), (Op::SetText, 1), (Op::LayoutVisit, 4)]);
        assert!(judge(&normal, 1, 0, frame / 4, false).is_empty());
        // A whole-window redraw is fine only when the appearance changed.
        let redraw = work(&[(Op::RedrawAllChildren, 1)]);
        assert_eq!(judge(&redraw, 1, 0, 0, false), [Finding::WholeRedraw(1)]);
        assert!(judge(&redraw, 1, 0, 0, true).is_empty());
        let material = work(&[(Op::RedrawAllChildren, 1), (Op::RedrawMaterial, 1)]);
        assert!(judge(&material, 1, 0, 0, false).is_empty());
        let extra = work(&[
            (Op::RedrawAllChildren, 2),
            (Op::RedrawMaterial, 1),
            (Op::RedrawBulk, 1),
            (Op::Paint, 1),
        ]);
        assert_eq!(
            judge(&extra, 1, 0, 0, false),
            [Finding::WholeRedraw(2), Finding::PaintInSync(1)]
        );
        // Top-level bulk redraws are also flagged as WholeRedraw so nothing
        // can bypass the sentry by suspending/redrawing a top-level HWND.
        let bulk = work(&[(Op::SetRedraw, 2), (Op::RedrawBulk, 1)]);
        assert_eq!(judge(&bulk, 1, 0, 0, false), [Finding::WholeRedraw(1)]);
        // Polls and canvas/a11y work counters never trip per-node sync alarms.
        assert!(judge(&work(&[(Op::PumpTick, 9_999)]), 1, 0, 0, false).is_empty());
        assert!(
            judge(
                &work(&[
                    (Op::ExposedStripPx, 50_000),
                    (Op::Pick, 1_000),
                    (Op::A11yVirtualNodes, 500),
                ]),
                1,
                0,
                0,
                false
            )
            .is_empty()
        );
        // ViewRemove scales with (changed + removed).max(1), while all other ops use changed.max(1).
        let view_remove = work(&[(Op::ViewRemove, 640)]);
        assert!(judge(&view_remove, 0, 960, 0, false).is_empty());
        assert_eq!(
            judge(&view_remove, 0, 0, 0, false),
            [Finding::PerNode(Op::ViewRemove, 640)]
        );
        // A paint inside the sync is named however few, unless the
        // appearance changed.
        let paint = work(&[(Op::Paint, 1)]);
        assert_eq!(judge(&paint, 100, 0, 0, false), [Finding::PaintInSync(1)]);
        assert!(judge(&paint, 100, 0, 0, true).is_empty());
        assert_eq!(
            sentry::describe(&[Finding::PaintInSync(2)], 1),
            "paint=2 inside the sync"
        );
        assert!(matches!(
            judge(&normal, 1, 0, frame * 2, false).as_slice(),
            [Finding::Slow(_)]
        ));
        let line = sentry::describe(&judge(&bad, 2, 0, 0, false), 2);
        assert_eq!(line, "layout-visit=1000 (500 per changed node)");
    }

    #[test]
    fn sentry_rate_limit_holds_lines_back_and_counts_them() {
        let mut limit = sentry::RateLimit::default();
        assert_eq!(limit.allow(10), Some(0));
        assert_eq!(limit.allow(20), None);
        assert_eq!(limit.allow(999_999), None);
        assert_eq!(limit.allow(1_000_010), Some(2));
        assert_eq!(limit.allow(1_000_011), None);
    }

    #[test]
    fn checks_spec_triples() {
        mark();
        add(Op::SetWindowPos, 2);
        let work = since_mark();
        assert!(
            check(
                &work,
                &["set-window-pos", "<=", "2", "redraw-all", "=", "0"]
            )
            .is_ok()
        );
        assert!(check(&work, &["set-window-pos", ">=", "1"]).is_ok());
        let error = check(&work, &["set-window-pos", "=", "0"]).unwrap_err();
        assert!(
            error.contains("set-window-pos = 2, expected = 0"),
            "{error}"
        );
        assert!(check(&work, &["set-windowpos", "<=", "0"]).is_err());
        assert!(check(&work, &["set-window-pos", "<", "0"]).is_err());
        assert!(check(&work, &["set-window-pos", "<="]).is_err());
        assert!(check(&work, &[]).is_err());
    }

    #[test]
    fn host_init_spans_have_unique_expected_names_and_time() {
        assert_eq!(Span::D3d11Init.name(), "d3d11-init");
        assert_eq!(Span::FontLoad.name(), "font-load");
        assert_eq!(Span::ShaderBake.name(), "shader-bake");

        let mut names: Vec<_> = Span::ALL.iter().map(|s| s.name()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), Span::ALL.len());

        let start = Spans::now();
        {
            let _d3d = span(Span::D3d11Init);
            let _fonts = span(Span::FontLoad);
            let _shader = span(Span::ShaderBake);
        }
        let spans = Spans::since(start);
        assert_eq!(spans.calls(Span::D3d11Init), 1);
        assert_eq!(spans.calls(Span::FontLoad), 1);
        assert_eq!(spans.calls(Span::ShaderBake), 1);
    }

    #[test]
    fn view_create_and_view_remove_round_trip() {
        assert_eq!(Op::parse("view-create"), Some(Op::ViewCreate));
        assert_eq!(Op::parse("view-remove"), Some(Op::ViewRemove));
        assert!(Op::names().contains("view-create"));
        assert!(Op::names().contains("view-remove"));

        let mut scene = host_scene::Scene::new();
        scene.create_node(host_scene::NodeId(1), host_scene::NodeKind::Box);
        scene.create_node(host_scene::NodeId(2), host_scene::NodeKind::Text);
        scene.remove_node(host_scene::NodeId(2));
        assert_eq!(scene.take_view_creates(), 2);
        assert_eq!(scene.take_view_removes(), 1);
        assert_eq!(scene.take_view_creates(), 0);
        assert_eq!(scene.take_view_removes(), 0);
    }
}
