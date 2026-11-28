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
    SetText = "set-text",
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

/// Take the calls recorded since the last take or mark.
#[cfg(test)]
pub(crate) fn take_trace() -> Vec<(Op, usize)> {
    TRACE.with(|trace| std::mem::take(&mut *trace.borrow_mut()))
}

/// A snapshot or a difference of every counter.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Work(pub(crate) [u64; N]);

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
}
