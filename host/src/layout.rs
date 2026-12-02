//! Pure layout: size and place a window's content.
//!
//! `Source` describes each node (stack, panel, tabs, drop target or a leaf
//! control) and `Measure` answers text and control metrics, so this module
//! needs no window. `view.rs` implements both over the wire tree and an
//! HDC. Tests implement them with a fixed-pitch fake and compare the result
//! with `reference`, a test-only copy of the original naive algorithm.
//!
//! Layout splits into measuring and placing. Measuring a node at a maximum
//! width is memoised for the whole layout, so a row that measures its
//! children before placing them, or falls back to a column, reuses the
//! measurement instead of laying the subtree out again. A measurement is
//! *rigid* when the node would get the same result at any wider maximum,
//! such as a button whose natural width fits. A rigid measurement answers
//! every wider query too, which keeps nested rows linear: each row places
//! its children at their measured widths, narrower than the width they
//! were measured at.

use crate::wire::Key;
use std::borrow::Cow;
use std::collections::HashMap;

pub(crate) fn scale(dpi: u32, value: i32) -> i32 {
    ((i64::from(value) * i64::from(dpi) + 48) / 96) as i32
}

/// An opaque font handle. Measuring uses the font it names.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) struct Font(pub(crate) usize);

/// Which of a node's texts a measurement is for, so a cache can keep one
/// entry per text.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) enum Slot {
    Caption,
    /// One line of a caption, measured on its own for a row.
    Line(u32),
    Label,
    Note,
    Status,
    Chooser,
    ChooserMinimum,
    InfoTitle,
    InfoMessage,
    InfoAction,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) struct TextId {
    pub(crate) key: Key,
    pub(crate) slot: Slot,
}

impl TextId {
    pub(crate) fn new(key: Key, slot: Slot) -> Self {
        Self { key, slot }
    }
}

/// Text and native control metrics.
pub(crate) trait Measure {
    /// The width of one line of `text`.
    fn text_width(&mut self, id: TextId, font: Font, text: &str) -> i32;
    /// The height of `text` word-wrapped to `width`.
    fn wrap_height(&mut self, id: TextId, font: Font, text: &str, width: i32) -> i32;
    /// The font's line height.
    fn line_height(&mut self, font: Font) -> i32;
    /// The page rectangle `(left, top, right)` a tab control of this size
    /// leaves for its page.
    fn tab_page(&mut self, key: Key, width: i32, height: i32) -> (i32, i32, i32);
    /// A list box's row height, if it reports a positive one.
    fn list_row_height(&mut self, key: Key) -> Option<i32>;
    /// A tree view's row height.
    fn tree_row_height(&mut self, key: Key) -> i32;
    fn toolbar_height(&mut self, key: Key, width: i32, dpi: u32) -> i32;
    /// A list or grid report's height showing `rows` rows.
    fn report_height(&mut self, key: Key, rows: i32, dpi: u32) -> i32;
}

/// How a leaf control sizes itself. Numbers are the node's attributes, in
/// device-independent pixels, before clamping.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Natural {
    Text {
        ellipsize: bool,
    },
    /// A push button, with its command icon's width in pixels.
    Button {
        icon: i32,
    },
    /// A dropdown menu button with trailing chevron.
    MenuButton,
    /// A standalone compact pill badge.
    Badge,
    /// An accessible inline hyperlink button.
    Link,
    /// A Fluent inline notification banner.
    InfoBar,
    Checkbox,
    Toggle,
    /// Edits, combo boxes and civil pickers fill the width.
    Field,
    Slider,
    Progress {
        steady: bool,
        height: i32,
    },
    ListBox {
        rows: i32,
    },
    Radio {
        choices: i32,
    },
    TextArea {
        rows: i32,
    },
    Toolbar,
    Report {
        rows: i32,
    },
    Tree {
        rows: i32,
    },
    /// Images and shader views. `width: None` fills the available width.
    Fixed {
        width: Option<i32>,
        height: i32,
    },
    /// A container with nothing to contain, such as tabs without a page.
    Container,
}

/// Cross-axis alignment of children inside a stack.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Align {
    #[default]
    Start,
    Center,
    End,
    Stretch,
}

impl Align {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("center") => Self::Center,
            Some("end") => Self::End,
            Some("stretch") => Self::Stretch,
            _ => Self::Start,
        }
    }
}

/// Cross-axis stretch imposed by a parent stack with `Align::Stretch`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Stretch {
    /// Stretch width to `max_width` (from a column with `Align::Stretch`).
    width: bool,
    /// Stretch panel / drop-target height to at least this height (from a row with `Align::Stretch`).
    min_height: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Detail {
    None,
    /// A radio group's rows.
    Radio,
    /// A data grid's status line.
    Grid(String),
    /// An inline notification banner's body message, optional action button and dismissibility.
    InfoBar {
        message: String,
        has_action: bool,
        action_label: String,
        dismissible: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Civil<'a> {
    pub(crate) help: &'a str,
    pub(crate) chooser: bool,
}

#[derive(Clone, Debug)]
pub(crate) struct Leaf<'a> {
    pub(crate) font: Font,
    pub(crate) natural: Natural,
    pub(crate) caption: &'a str,
    /// The separate label's title, when the control shows one.
    pub(crate) label: Option<Cow<'a, str>>,
    pub(crate) detail: Detail,
    pub(crate) civil: Option<Civil<'a>>,
}

#[derive(Clone, Debug)]
pub(crate) enum Item<'a> {
    /// Text nodes and dialogs take no room.
    Skip,
    /// A transparent flexible spacer that absorbs leftover space along a stack's main axis.
    Spacer,
    /// A panel around its first child. `padding` is in DIPs.
    Panel {
        padding: i32,
        fill: bool,
        child: Option<Key>,
    },
    /// A file drop target's frame around its children.
    DropTarget {
        font: Font,
        borderless: bool,
        show_label: bool,
        children: &'a [Key],
    },
    /// A tab strip above its page.
    Tabs {
        font: Font,
        label: Option<Cow<'a, str>>,
        panel: Key,
    },
    /// A collapsible Fluent settings accordion card.
    Expander {
        font: Font,
        has_subtitle: bool,
        expanded: bool,
        child: Option<Key>,
    },
    Leaf(Leaf<'a>),
    /// A row (`ui-hstack`) or column of children. Numbers are in DIPs;
    /// below `stack_below` a row stacks as a column.
    Stack {
        row: bool,
        padding: i32,
        spacing: i32,
        stack_below: i32,
        align: Align,
        children: &'a [Key],
    },
}

pub(crate) trait Source {
    fn item(&self, key: Key) -> Item<'_>;
    /// Whether a row stretches this child into the leftover width.
    fn flex(&self, key: Key) -> bool;
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Placement {
    pub(crate) key: Key,
    pub(crate) x: i32,
    pub(crate) y: i32,
    pub(crate) width: i32,
    pub(crate) height: i32,
    pub(crate) label_height: i32,
    pub(crate) detail_height: i32,
    pub(crate) chooser_width: i32,
    pub(crate) chooser_height: i32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Size {
    width: i32,
    height: i32,
    /// The same result at any maximum width of at least `width`.
    rigid: bool,
}

/// A leaf's parts, kept with its measurement so placing reuses them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Parts {
    label_height: i32,
    detail_height: i32,
    chooser_width: i32,
    chooser_height: i32,
}

#[derive(Clone, Copy, Debug)]
struct Measured {
    max_width: i32,
    size: Size,
    parts: Parts,
    /// The `Memo` generation that last used this measurement.
    used: u64,
}

/// The most measurements a node keeps, at different widths. A row
/// measures a child at its inner width and places it at its own, and a
/// scrollbar that comes or goes adds a width, so a few suffice.
const WIDTHS: usize = 6;

/// A placement that changed since the last layout, or whose place in tab
/// order did, with the placement just before it in tab order (`None` for
/// the first). Applying a layout's changes in order, each control moved to
/// its rectangle and put right after `after`, leaves the controls exactly
/// as a fresh layout's full placement list would.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Change {
    pub(crate) placement: Placement,
    pub(crate) after: Option<Key>,
}

/// Where the last layout placed a node, and what placing it gave.
#[derive(Clone, Copy, Debug)]
struct Record {
    /// The node that placed it, and its index among that node's children.
    parent: Option<Key>,
    index: usize,
    x: i32,
    y: i32,
    max_width: i32,
    stretch: Stretch,
    size: Size,
    /// Its own placement and the one before it, for nodes that have one.
    own: Option<(Placement, Option<Key>)>,
    /// The last placement before its subtree in tab order.
    before: Option<Key>,
    /// The last placement in its subtree, if any.
    last: Option<Key>,
    /// The one child a panel or tab strip placed.
    child: Option<Key>,
}

/// Why a node must be placed again.
#[derive(Clone, Debug)]
enum Dirty {
    /// Its own item changed.
    Whole,
    /// Only these children (or nodes below them) changed.
    Children(std::collections::HashSet<Key>),
}

/// Measurements and placements kept across layouts, so a layout after a
/// small change measures and places only what changed.
///
/// A measurement depends on its node's item, its subtree's items and the
/// measurer, so the owner must `invalidate` a node whose item changed and
/// `invalidate_above` each ancestor of it, and `clear` the memo when the
/// font, DPI or anything else every node reads changes. `retain` drops
/// removed nodes.
///
/// A placement depends on the node's measurement and where its parent put
/// it. A clean node placed at the same point, width and place in tab order
/// keeps its whole subtree's placements, so the layout skips it. A column
/// whose children changed places only those children, and the ones after
/// them only while the changed ones' heights moved them. A changed leaf
/// outside a row that measures as it did at every width its ancestors
/// asked for changes nothing above it, so the layout places only the leaf.
#[derive(Default)]
pub(crate) struct Memo {
    entries: HashMap<Key, Vec<Measured>>,
    placed: HashMap<Key, Record>,
    dirty: HashMap<Key, Dirty>,
    /// The measurements invalidated since the last layout, which a leaf
    /// that measures as before gives back to its ancestors.
    stale: HashMap<Key, Vec<Measured>>,
    /// Nodes that dropped a measurement to keep at most `WIDTHS`, so their
    /// stale measurements may not be every one their ancestors used.
    evicted: std::collections::HashSet<Key>,
    /// Children that a panel or tab strip stopped placing since the owner
    /// last took them.
    gone: Vec<Key>,
    generation: u64,
}

impl Memo {
    /// `key`'s own item changed.
    pub(crate) fn invalidate(&mut self, key: Key) {
        self.stash(key);
        self.dirty.insert(key, Dirty::Whole);
    }

    fn stash(&mut self, key: Key) {
        if let Some(entries) = self.entries.remove(&key) {
            self.stale.entry(key).or_insert(entries);
        }
    }

    /// Something at or below `child`, a child of `key`, changed.
    pub(crate) fn invalidate_above(&mut self, key: Key, child: Key) {
        self.stash(key);
        match self.dirty.get_mut(&key) {
            Some(Dirty::Whole) => {}
            Some(Dirty::Children(children)) => {
                children.insert(child);
            }
            None => {
                let mut set = std::collections::HashSet::with_capacity(1);
                set.insert(child);
                self.dirty.insert(key, Dirty::Children(set));
            }
        }
    }

    pub(crate) fn clear(&mut self) {
        self.entries.clear();
        self.placed.clear();
        self.dirty.clear();
        self.stale.clear();
        self.evicted.clear();
        self.gone.clear();
    }

    /// The children a panel or tab strip stopped placing, whose subtrees
    /// no layout places now.
    pub(crate) fn take_gone(&mut self) -> Vec<Key> {
        std::mem::take(&mut self.gone)
    }

    /// Whether a layout has nothing to reuse.
    pub(crate) fn is_empty(&self) -> bool {
        self.placed.is_empty() && self.entries.is_empty()
    }

    /// Keep only the nodes `keep` names, dropping removed ones.
    pub(crate) fn retain(&mut self, keep: impl Fn(Key) -> bool) {
        self.entries.retain(|&key, _| keep(key));
        self.placed.retain(|&key, _| keep(key));
        self.dirty.retain(|&key, _| keep(key));
        self.stale.retain(|&key, _| keep(key));
        self.evicted.retain(|&key| keep(key));
    }

    /// Drop one removed node in O(1).
    pub(crate) fn remove(&mut self, key: Key) {
        self.entries.remove(&key);
        self.placed.remove(&key);
        self.dirty.remove(&key);
        self.stale.remove(&key);
        self.evicted.remove(&key);
    }

    /// Forget the stale measurements once a layout has measured again
    /// everything they described.
    fn discard_stale(&mut self) {
        for (key, _) in self.stale.drain() {
            self.evicted.remove(&key);
        }
    }

    /// Every placement of the last layout of `root`, in tab order, as a
    /// fresh layout's `place_root` would list them.
    pub(crate) fn placements<S: Source>(&self, source: &S, root: Key) -> Vec<Placement> {
        let mut out = Vec::new();
        self.collect(source, root, &mut out);
        out
    }

    /// The last placement emitted inside `key`'s subtree during the last layout.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn last_placement(&self, key: Key) -> Option<Key> {
        self.placed.get(&key).and_then(|record| record.last)
    }

    fn collect<S: Source>(&self, source: &S, key: Key, out: &mut Vec<Placement>) {
        let own = self
            .placed
            .get(&key)
            .and_then(|record| record.own)
            .map(|own| own.0);
        match source.item(key) {
            Item::Skip | Item::Spacer => {}
            Item::Leaf(_) => out.extend(own),
            Item::Panel { child, .. } => {
                if let Some(child) = child {
                    self.collect(source, child, out);
                }
                out.extend(own);
            }
            Item::DropTarget { children, .. } => {
                for &child in children {
                    self.collect(source, child, out);
                }
                out.extend(own);
            }
            Item::Tabs { panel, .. } => {
                out.extend(own);
                self.collect(source, panel, out);
            }
            Item::Expander {
                expanded, child, ..
            } => {
                out.extend(own);
                if expanded && let Some(child) = child {
                    self.collect(source, child, out);
                }
            }
            Item::Stack { children, .. } => {
                for &child in children {
                    self.collect(source, child, out);
                }
            }
        }
    }
}

/// Where a parent places a child: the parent and the child's index among
/// its children.
#[derive(Clone, Copy)]
struct Link {
    parent: Option<Key>,
    index: usize,
}

#[cfg(test)]
thread_local! {
    /// Layouts that placed only their changed leaves, for test coverage.
    static SETTLED: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

const ROOT: Link = Link {
    parent: None,
    index: 0,
};

/// One layout of one tree. Reuse it for several widths of the same tree,
/// as the scrollbar loop in `arrange` does, to share measurements.
pub(crate) struct Layout<'a, S, M> {
    source: &'a S,
    measure: &'a mut M,
    dpi: u32,
    memo: Memo,
    /// The last placement in tab order so far.
    prev: Option<Key>,
    /// Inside a subtree that moved in tab order, every placement is a change.
    replay: u32,
    #[cfg(test)]
    frames: Vec<Frame>,
}

impl<'a, S: Source, M: Measure> Layout<'a, S, M> {
    pub(crate) fn new(source: &'a S, measure: &'a mut M, dpi: u32) -> Self {
        Self::resume(source, measure, dpi, Memo::default())
    }

    /// A layout that starts from the measurements a previous layout of
    /// the same tree kept. Take them back with `into_memo`.
    pub(crate) fn resume(source: &'a S, measure: &'a mut M, dpi: u32, mut memo: Memo) -> Self {
        memo.generation += 1;
        Self {
            source,
            measure,
            dpi,
            memo,
            prev: None,
            replay: 0,
            #[cfg(test)]
            frames: Vec::new(),
        }
    }

    /// The measurements and placements this layout kept, for the next one.
    pub(crate) fn into_memo(self) -> Memo {
        self.memo
    }

    /// Place `root` at the origin within `max_width`, appending every
    /// placement to `out` in tab order. Returns the content's size.
    #[cfg(test)]
    pub(crate) fn place_root(
        &mut self,
        root: Key,
        max_width: i32,
        out: &mut Vec<Placement>,
    ) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        let size = self.place_changes(root, max_width, &mut Vec::new());
        out.extend(self.memo.placements(self.source, root));
        size
    }

    /// Place `root` at the origin within `max_width`, appending to `out`
    /// only the placements that differ from the last layout's, in tab
    /// order. A fresh layout lists every placement. Returns the content's
    /// size.
    pub(crate) fn place_changes(
        &mut self,
        root: Key,
        max_width: i32,
        out: &mut Vec<Change>,
    ) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        self.prev = None;
        self.replay = 0;
        if let Some(size) = self.settle(root, max_width, out) {
            return (size.width, size.height);
        }
        let size = self.place(root, ROOT, max_width, 0, 0, Stretch::default(), out);
        self.memo.discard_stale();
        (size.width, size.height)
    }

    /// Place only the changed leaves when none of them changes anything
    /// above it: each sits outside a row, which reads a text's lines and a
    /// child's stretch directly, and measures as before at every width its
    /// ancestors measured it at and at its own place. Then every ancestor
    /// keeps its measurements and placement, and the content keeps its
    /// size. `None` when the change is anything else.
    fn settle(&mut self, root: Key, max_width: i32, out: &mut Vec<Change>) -> Option<Size> {
        let top = *self.memo.placed.get(&root)?;
        if top.parent.is_some() || top.max_width != max_width || (top.x, top.y) != (0, 0) {
            return None;
        }
        let leaves: Vec<Key> = self
            .memo
            .dirty
            .iter()
            .filter(|(_, dirty)| matches!(dirty, Dirty::Whole))
            .map(|(&key, _)| key)
            .collect();
        if leaves.is_empty() || leaves.len() > 8 {
            return None;
        }
        // Every mark must be one of the leaves or on a leaf's path to the
        // root through the nodes that placed it.
        let mut above = std::collections::HashSet::new();
        for &leaf in &leaves {
            let record = self.memo.placed.get(&leaf)?;
            if record.own.is_none()
                || record.stretch != Stretch::default()
                || !matches!(self.source.item(leaf), Item::Leaf(_))
                || self.memo.evicted.contains(&leaf)
            {
                return None;
            }
            if let Some(parent) = record.parent
                && matches!(self.source.item(parent), Item::Stack { row: true, .. })
            {
                return None;
            }
            let (mut child, mut at) = (leaf, record.parent);
            while let Some(parent) = at {
                match self.memo.dirty.get(&parent) {
                    Some(Dirty::Children(children)) if children.contains(&child) => {}
                    _ => return None,
                }
                above.insert(parent);
                child = parent;
                at = self.memo.placed.get(&parent)?.parent;
            }
            if child != root {
                return None;
            }
        }
        let marked = |key: &Key| leaves.contains(key) || above.contains(key);
        if !self.memo.dirty.iter().all(|(key, dirty)| {
            marked(key)
                && match dirty {
                    Dirty::Whole => true,
                    Dirty::Children(children) => children.iter().all(marked),
                }
        }) {
            return None;
        }
        for &leaf in &leaves {
            let record = self.memo.placed[&leaf];
            let widths: Vec<(i32, Size)> = self
                .memo
                .stale
                .get(&leaf)?
                .iter()
                .map(|entry| (entry.max_width, entry.size))
                .chain([(record.max_width, record.size)])
                .collect();
            for (width, size) in widths {
                if self.measured(leaf, width).size != size {
                    return None;
                }
            }
        }
        for &leaf in &leaves {
            let record = self.memo.placed[&leaf];
            self.prev = record.before;
            let link = Link {
                parent: record.parent,
                index: record.index,
            };
            self.place(
                leaf,
                link,
                record.max_width,
                record.x,
                record.y,
                record.stretch,
                out,
            );
        }
        for key in above {
            self.memo.dirty.remove(&key);
            if let Some(entries) = self.memo.stale.remove(&key) {
                self.memo.entries.insert(key, entries);
            }
        }
        self.memo.discard_stale();
        #[cfg(test)]
        SETTLED.with(|settled| settled.set(settled.get() + 1));
        Some(top.size)
    }

    /// The size `root` takes within `max_width`, placing nothing.
    pub(crate) fn measure_root(&mut self, root: Key, max_width: i32) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        let size = self.measured(root, max_width).size;
        (size.width, size.height)
    }

    fn dip(&self, value: i32) -> i32 {
        scale(self.dpi, value)
    }

    fn lookup(&mut self, key: Key, max_width: i32) -> Option<Measured> {
        let generation = self.memo.generation;
        let entry = self.memo.entries.get_mut(&key)?.iter_mut().find(|entry| {
            entry.max_width == max_width || (entry.size.rigid && entry.size.width <= max_width)
        })?;
        entry.used = generation;
        Some(*entry)
    }

    fn remember(&mut self, key: Key, max_width: i32, size: Size, parts: Parts) -> Measured {
        let entry = Measured {
            max_width,
            size,
            parts,
            used: self.memo.generation,
        };
        let entries = self.memo.entries.entry(key).or_default();
        if entries.len() >= WIDTHS
            && let Some(oldest) = (0..entries.len()).min_by_key(|&index| entries[index].used)
        {
            entries.swap_remove(oldest);
            self.memo.evicted.insert(key);
        }
        entries.push(entry);
        entry
    }

    fn measured(&mut self, key: Key, max_width: i32) -> Measured {
        if let Some(hit) = self.lookup(key, max_width) {
            return hit;
        }
        let item = self.source.item(key);
        let (size, parts, _) = self.eval(key, &item, max_width, Stretch::default(), None);
        self.remember(key, max_width, size, parts)
    }

    /// Place `key` at `(x, y)` within `max_width`, appending the placements
    /// in its subtree that changed. A clean node at its last point, width
    /// and place in tab order keeps its subtree as it is.
    #[allow(clippy::too_many_arguments)]
    fn place(
        &mut self,
        key: Key,
        link: Link,
        max_width: i32,
        x: i32,
        y: i32,
        stretch: Stretch,
        out: &mut Vec<Change>,
    ) -> Size {
        let before = self.prev;
        let dirty = self.memo.dirty.remove(&key);
        let record = self.memo.placed.get(&key).copied();
        let in_order =
            record.is_some_and(|record| record.parent == link.parent && record.before == before);
        let old = record.filter(|record| {
            record.parent == link.parent
                && record.max_width == max_width
                && record.stretch == stretch
        });
        let at_rest = old.is_some_and(|record| (record.x, record.y) == (x, y));
        if let Some(record) = old
            && dirty.is_none()
            && at_rest
            && in_order
            && self.replay == 0
        {
            if let Some(record) = self.memo.placed.get_mut(&key) {
                record.index = link.index;
            }
            self.prev = record.last.or(before);
            return record.size;
        }
        // A subtree that moved in tab order lists every placement in it,
        // so the caller relinks all of its controls, not just the first.
        let replay = !in_order;
        self.replay += u32::from(replay);
        let whole = matches!(dirty, Some(Dirty::Whole)) || old.is_none();
        let item = self.source.item(key);
        let (size, own) = match &item {
            Item::Leaf(_) | Item::Skip | Item::Spacer => {
                let measured = self.measured(key, max_width);
                let (size, own) = if matches!(item, Item::Leaf(_)) {
                    let parts = measured.parts;
                    let width = if stretch.width {
                        max_width
                    } else {
                        measured.size.width
                    };
                    let size = Size {
                        width,
                        height: measured.size.height,
                        rigid: measured.size.rigid && !stretch.width,
                    };
                    let placement = Placement {
                        key,
                        x,
                        y,
                        width: size.width,
                        height: size.height,
                        label_height: parts.label_height,
                        detail_height: parts.detail_height,
                        chooser_width: parts.chooser_width,
                        chooser_height: parts.chooser_height,
                    };
                    (size, Some(self.emit(key, placement, dirty.is_some(), out)))
                } else {
                    (measured.size, None)
                };
                (size, own)
            }
            &Item::Stack {
                row,
                padding,
                align,
                children,
                ..
            } if !row
                && align == Align::Start
                && stretch == Stretch::default()
                && at_rest
                && in_order
                && self.replay == 0 =>
            {
                let sparse = match dirty {
                    Some(Dirty::Children(changed)) => old
                        .and_then(|old| self.sparse(key, changed, children, old, padding, x, out)),
                    _ => None,
                };
                match sparse {
                    Some(size) => (size, None),
                    None => {
                        let (size, _, own) =
                            self.eval(key, &item, max_width, stretch, Some((x, y, out, whole)));
                        (size, own)
                    }
                }
            }
            _ => {
                let (size, _, own) =
                    self.eval(key, &item, max_width, stretch, Some((x, y, out, whole)));
                (size, own)
            }
        };
        self.replay -= u32::from(replay);
        if !matches!(item, Item::Leaf(_) | Item::Skip | Item::Spacer)
            && stretch == Stretch::default()
            && self.lookup(key, max_width).is_none()
        {
            self.remember(key, max_width, size, Parts::default());
        }
        let last = if self.prev == before { None } else { self.prev };
        let child = match &item {
            Item::Panel { child, .. } => *child,
            Item::Tabs { panel, .. } => Some(*panel),
            Item::Expander {
                expanded, child, ..
            } => expanded.then_some(*child).flatten(),
            _ => None,
        };
        // A child a panel or tab strip no longer places keeps its windows
        // where they were, so forget its place: placed again, it lists its
        // whole subtree.
        if let Some(gone) = record.and_then(|record| record.child)
            && child != Some(gone)
        {
            self.memo.placed.remove(&gone);
            self.memo.gone.push(gone);
        }
        self.memo.placed.insert(
            key,
            Record {
                parent: link.parent,
                index: link.index,
                x,
                y,
                max_width,
                stretch,
                size,
                own,
                before,
                last,
                child,
            },
        );
        size
    }

    /// List `key`'s own placement if it changed, or if `force`, and make it
    /// the last placement so far.
    fn emit(
        &mut self,
        key: Key,
        placement: Placement,
        force: bool,
        out: &mut Vec<Change>,
    ) -> (Placement, Option<Key>) {
        let after = self.prev;
        let own = (placement, after);
        let old = self.memo.placed.get(&key).and_then(|record| record.own);
        if force || self.replay > 0 || old != Some(own) {
            out.push(Change { placement, after });
        }
        self.prev = Some(key);
        own
    }

    /// The last placement before `children[index]` in tab order, from the
    /// records of the siblings before it, or `before` the column.
    fn last_before(
        &self,
        key: Key,
        children: &[Key],
        index: usize,
        before: Option<Key>,
    ) -> Option<Key> {
        children[..index]
            .iter()
            .rev()
            .find_map(|child| {
                self.memo
                    .placed
                    .get(child)
                    .filter(|record| record.parent == Some(key))
                    .and_then(|record| record.last)
            })
            .or(before)
    }

    /// Place again only the changed children of a column that is itself in
    /// place, and the children after them while the changed ones' heights
    /// move them. `None` when the records do not describe the column as it
    /// is, which the full placement then handles.
    #[allow(clippy::too_many_arguments)]
    fn sparse(
        &mut self,
        key: Key,
        changed: std::collections::HashSet<Key>,
        children: &[Key],
        old: Record,
        padding: i32,
        x: i32,
        out: &mut Vec<Change>,
    ) -> Option<Size> {
        let padding = self.dip(padding.clamp(0, 4096));
        let inner = (old.max_width - padding * 2).max(1);
        let mut marks = Vec::with_capacity(changed.len());
        for child in changed {
            let record = self.memo.placed.get(&child)?;
            if record.parent != Some(key) || children.get(record.index) != Some(&child) {
                return None;
            }
            marks.push(record.index);
        }
        marks.sort_unstable();
        marks.dedup();
        // Every child must have its record before anything is placed, so
        // a column that cannot be placed sparsely is left untouched.
        crate::work::count(crate::work::Op::LayoutVisit);
        let content = old.size.width - padding * 2;
        let (mut widest, mut narrowed, mut rigid, mut rescan) = (0, false, old.size.rigid, false);
        // While the children placed so far moved the next one, by height
        // or by a new last placement before it, place it too.
        let (mut delta, mut relink) = (0, false);
        let mut next = 0;
        let mut index = marks[0];
        self.prev = self.last_before(key, children, index, old.before);
        while index < children.len() {
            let calm = delta == 0 && !relink;
            if calm && next < marks.len() && index < marks[next] {
                index = marks[next];
                self.prev = self.last_before(key, children, index, old.before);
            } else if calm && next >= marks.len() {
                break;
            }
            if next < marks.len() && marks[next] == index {
                next += 1;
            }
            let child = children[index];
            let Some(record) = self
                .memo
                .placed
                .get(&child)
                .copied()
                .filter(|record| record.parent == Some(key))
            else {
                // Only nodes that take no room have no record here.
                debug_assert!(matches!(self.source.item(child), Item::Skip));
                index += 1;
                continue;
            };
            let link = Link {
                parent: Some(key),
                index,
            };
            let size = self.place(
                child,
                link,
                inner,
                x + padding,
                record.y + delta,
                Stretch::default(),
                out,
            );
            delta += size.height - record.size.height;
            relink = self.prev != record.last.or(record.before);
            widest = widest.max(size.width);
            narrowed |= record.size.width == content && size.width < content;
            if size.rigid != record.size.rigid {
                rigid &= size.rigid;
                rescan |= size.rigid;
            }
            index += 1;
        }
        let mut width = if widest >= content || !narrowed {
            widest.max(content)
        } else {
            rescan = true;
            content
        };
        if rescan {
            // A child that narrowed from the widest, or became rigid, needs
            // every sibling's size.
            (width, rigid) = (0, true);
            for child in children {
                if let Some(record) = self
                    .memo
                    .placed
                    .get(child)
                    .filter(|record| record.parent == Some(key))
                {
                    width = width.max(record.size.width);
                    rigid &= record.size.rigid;
                }
            }
        }
        self.prev = self.last_before(key, children, children.len(), old.before);
        Some(Size {
            width: width + padding * 2,
            height: old.size.height + delta,
            rigid,
        })
    }

    /// Size a child, placing it too when `at` is given.
    #[allow(clippy::too_many_arguments)]
    fn child(
        &mut self,
        key: Key,
        link: Link,
        max_width: i32,
        x: i32,
        y: i32,
        stretch: Stretch,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        match out {
            Some(out) => self.place(key, link, max_width, x, y, stretch, out),
            None => self.measured(key, max_width).size,
        }
    }

    /// Lay out one node. With `at`, also place it and its subtree, listing
    /// its own placement when it changed or when `at` forces it, and return
    /// that placement.
    fn eval(
        &mut self,
        key: Key,
        item: &Item<'_>,
        max_width: i32,
        stretch: Stretch,
        at: Option<(i32, i32, &mut Vec<Change>, bool)>,
    ) -> (Size, Parts, Option<(Placement, Option<Key>)>) {
        crate::work::count(crate::work::Op::LayoutVisit);
        let (x, y, mut out, force) = match at {
            Some((x, y, out, force)) => (x, y, Some(out), force),
            None => (0, 0, None, false),
        };
        let none = Parts::default();
        match item {
            Item::Skip | Item::Spacer => (
                Size {
                    width: 0,
                    height: 0,
                    rigid: true,
                },
                none,
                None,
            ),
            &Item::Panel {
                padding,
                fill,
                child,
            } => {
                let padding = self.dip(padding.clamp(0, 4096));
                let inner = (max_width - padding * 2).max(1);
                let content = child.map_or(
                    Size {
                        width: 0,
                        height: 0,
                        rigid: true,
                    },
                    |child| {
                        let link = Link {
                            parent: Some(key),
                            index: 0,
                        };
                        self.child(
                            child,
                            link,
                            inner,
                            x + padding,
                            y + padding,
                            Stretch::default(),
                            &mut out,
                        )
                    },
                );
                let natural = content.width + padding * 2;
                let width = if fill || stretch.width {
                    max_width
                } else {
                    natural.min(max_width)
                };
                let height = (content.height + padding * 2).max(stretch.min_height);
                let size = Size {
                    width,
                    height,
                    rigid: content.rigid && !fill && !stretch.width && natural <= max_width,
                };
                let own = out.map(|out| {
                    #[cfg(test)]
                    self.frame(
                        key,
                        x,
                        y,
                        size,
                        max_width,
                        padding,
                        Mode::Single,
                        Align::Start,
                        0,
                        vec![(x + padding, y + padding, content.width, content.height)],
                    );
                    let placement = Placement {
                        key,
                        x,
                        y,
                        width,
                        height,
                        label_height: 0,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                (size, none, own)
            }
            &Item::DropTarget {
                font,
                borderless,
                show_label,
                children,
            } => {
                let (inset, header, bottom_pad) = if borderless {
                    (0, 0, 0)
                } else {
                    let inset = self.dip(12);
                    let header = if show_label {
                        self.dip(24)
                            .max(self.measure.line_height(font) + self.dip(6))
                    } else {
                        inset
                    };
                    (inset, header, inset)
                };
                let inner = (max_width - inset * 2).max(1);
                let mut height = header;
                for (index, &child) in children.iter().enumerate() {
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    height += self
                        .child(
                            child,
                            link,
                            inner,
                            x + inset,
                            y + height,
                            Stretch::default(),
                            &mut out,
                        )
                        .height;
                }
                height = (height + bottom_pad).max(stretch.min_height);
                let own = out.map(|out| {
                    let placement = Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height,
                        label_height: 0,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                (
                    Size {
                        width: max_width,
                        height,
                        rigid: false,
                    },
                    none,
                    own,
                )
            }
            Item::Tabs { font, label, panel } => {
                let (font, panel) = (*font, *panel);
                let (left, top, right) = self.measure.tab_page(key, max_width, self.dip(256));
                let label_height = self.label_height(key, font, label.as_deref(), max_width);
                let header = top.max(self.measure.line_height(font) + self.dip(5));
                let inset = self.dip(8);
                let own = out.as_deref_mut().map(|out| {
                    let placement = Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height: label_height + header,
                        label_height,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                let page_width = (right - left - inset * 2).max(1);
                let link = Link {
                    parent: Some(key),
                    index: 0,
                };
                let page = self.child(
                    panel,
                    link,
                    page_width,
                    x + left + inset,
                    y + label_height + header + inset,
                    Stretch::default(),
                    &mut out,
                );
                (
                    Size {
                        width: max_width,
                        height: label_height + header + page.height + inset * 2,
                        rigid: false,
                    },
                    Parts {
                        label_height,
                        ..none
                    },
                    own,
                )
            }
            &Item::Expander {
                font,
                has_subtitle,
                expanded,
                child,
            } => {
                let line = self.measure.line_height(font);
                let header_h = if has_subtitle {
                    self.dip(60).max(line * 2 + self.dip(24))
                } else {
                    self.dip(46).max(line + self.dip(22))
                };
                let pad = self.dip(14);
                let inner = (max_width - pad * 2).max(1);
                let body_h = if expanded {
                    let content_h =
                        child.map_or(0, |child| self.measured(child, inner).size.height);
                    1 + pad * 2 + content_h
                } else {
                    0
                };
                let own = out.as_deref_mut().map(|out| {
                    let placement = Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height: header_h,
                        label_height: 0,
                        detail_height: body_h,
                        chooser_width: 0,
                        chooser_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                if expanded && let Some(child) = child {
                    let link = Link {
                        parent: Some(key),
                        index: 0,
                    };
                    self.child(
                        child,
                        link,
                        inner,
                        x + pad,
                        y + header_h + 1 + pad,
                        Stretch::default(),
                        &mut out,
                    );
                }
                (
                    Size {
                        width: max_width,
                        height: header_h + body_h,
                        rigid: false,
                    },
                    Parts {
                        detail_height: body_h,
                        ..none
                    },
                    own,
                )
            }
            Item::Leaf(leaf) => {
                let (size, parts) = self.leaf(key, leaf, max_width);
                (size, parts, None)
            }
            &Item::Stack {
                row,
                padding,
                spacing,
                stack_below,
                align,
                children,
            } => {
                let padding = self.dip(padding.clamp(0, 4096));
                let spacing = self.dip(spacing.clamp(0, 4096));
                let inner = (max_width - padding * 2).max(1);
                let children: Vec<(usize, Key)> = children
                    .iter()
                    .copied()
                    .enumerate()
                    .filter(|&(_, child)| !matches!(self.source.item(child), Item::Skip))
                    .collect();
                let breakpoint = self.dip(stack_below.clamp(0, 4096));
                if !row || max_width < breakpoint {
                    let size = self.column(
                        key, &children, inner, padding, spacing, align, x, y, max_width, &mut out,
                    );
                    return (
                        Size {
                            rigid: size.rigid && !row,
                            ..size
                        },
                        none,
                        None,
                    );
                }
                (
                    self.row(
                        key, &children, inner, padding, spacing, align, x, y, max_width,
                        breakpoint, &mut out,
                    ),
                    none,
                    None,
                )
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn row(
        &mut self,
        key: Key,
        children: &[(usize, Key)],
        inner: i32,
        padding: i32,
        spacing: i32,
        align: Align,
        x: i32,
        y: i32,
        max_width: i32,
        breakpoint: i32,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        #[derive(Clone, Copy)]
        enum RowKind {
            Fixed,
            ControlFlex,
            Spacer,
        }

        let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
        let raw_room = inner - spacing.saturating_mul((count - 1).max(0));
        // Place fixed-size controls before distributing the leftover
        // width to flex controls and flexible spacers.
        let kinds: Vec<RowKind> = children
            .iter()
            .map(|&(_, child)| {
                if matches!(self.source.item(child), Item::Spacer) {
                    RowKind::Spacer
                } else if self.source.flex(child) {
                    RowKind::ControlFlex
                } else {
                    RowKind::Fixed
                }
            })
            .collect();
        let spacer_count = kinds
            .iter()
            .filter(|kind| matches!(kind, RowKind::Spacer))
            .count() as i32;
        let control_flex_count = kinds
            .iter()
            .filter(|kind| matches!(kind, RowKind::ControlFlex))
            .count() as i32;
        let total_flex_count = spacer_count + control_flex_count;
        let mut rigid = total_flex_count == 0;
        let preferred: Vec<i32> = children
            .iter()
            .zip(&kinds)
            .map(|(&(_, child), &kind)| {
                // Stretched controls and spacers take leftover width, so
                // their own preferred width is never used.
                if !matches!(kind, RowKind::Fixed) {
                    return 0;
                }
                if let Item::Leaf(Leaf {
                    natural: Natural::Text { .. },
                    font,
                    caption,
                    ..
                }) = self.source.item(child)
                {
                    let width = caption
                        .lines()
                        .enumerate()
                        .map(|(line, text)| {
                            self.measure.text_width(
                                TextId::new(child, Slot::Line(line as u32)),
                                font,
                                text,
                            )
                        })
                        .max()
                        .unwrap_or(1);
                    rigid &= width <= inner;
                    return width.clamp(1, inner);
                }
                let size = self.measured(child, inner).size;
                rigid &= size.rigid;
                size.width
            })
            .collect();
        let fixed: i32 = preferred
            .iter()
            .zip(&kinds)
            .filter(|&(_, kind)| matches!(kind, RowKind::Fixed))
            .map(|(&width, _)| width)
            .fold(0, i32::saturating_add);
        let min_control = self.dip(44);
        if raw_room < 0
            || fixed.saturating_add(control_flex_count.saturating_mul(min_control)) > raw_room
        {
            let size = self.column(
                key, children, inner, padding, spacing, align, x, y, max_width, out,
            );
            return Size {
                rigid: false,
                ..size
            };
        }
        let leftover = (raw_room - fixed).max(0);
        let (control_flex_width, spacer_width) = if total_flex_count == 0 {
            (0, 0)
        } else if spacer_count == 0 {
            ((leftover / control_flex_count).max(min_control), 0)
        } else if control_flex_count == 0 {
            (0, leftover / spacer_count)
        } else {
            let equal = leftover / total_flex_count;
            if equal >= min_control {
                (equal, equal)
            } else {
                (
                    min_control,
                    (leftover - control_flex_count * min_control).max(0) / spacer_count,
                )
            }
        };
        let mut room = raw_room;
        let mut width = 0;
        let mut height = 0;
        #[cfg(test)]
        let mut rects = Vec::new();
        if align == Align::Start {
            for ((&(index, child), preferred), kind) in children.iter().zip(preferred).zip(kinds) {
                let cx = x + padding + width;
                let link = Link {
                    parent: Some(key),
                    index,
                };
                let (used, child_height) = match kind {
                    RowKind::Spacer => {
                        let used = spacer_width.min(room);
                        if let Some(out) = out.as_deref_mut() {
                            self.place(child, link, 0, cx, y + padding, Stretch::default(), out);
                        }
                        (used, 0)
                    }
                    RowKind::ControlFlex | RowKind::Fixed => {
                        let available = if matches!(kind, RowKind::ControlFlex) {
                            control_flex_width
                        } else {
                            preferred
                        }
                        .min(room)
                        .max(1);
                        let size = self.child(
                            child,
                            link,
                            available,
                            cx,
                            y + padding,
                            Stretch::default(),
                            out,
                        );
                        (size.width, size.height)
                    }
                };
                #[cfg(test)]
                rects.push((cx, y + padding, used, child_height));
                width += used + spacing;
                room = (room - used).max(0);
                height = i32::max(height, child_height);
            }
        } else {
            let mut entries = Vec::with_capacity(children.len());
            for ((&(index, child), preferred), kind) in children.iter().zip(preferred).zip(kinds) {
                let cx = x + padding + width;
                let (available, used, child_height) = match kind {
                    RowKind::Spacer => {
                        let used = spacer_width.min(room);
                        (0, used, 0)
                    }
                    RowKind::ControlFlex | RowKind::Fixed => {
                        let available = if matches!(kind, RowKind::ControlFlex) {
                            control_flex_width
                        } else {
                            preferred
                        }
                        .min(room)
                        .max(1);
                        let size = self.measured(child, available).size;
                        (available, size.width, size.height)
                    }
                };
                entries.push((index, child, kind, cx, available, used, child_height));
                width += used + spacing;
                room = (room - used).max(0);
                height = i32::max(height, child_height);
            }
            if let Some(out) = out.as_deref_mut() {
                for (index, child, kind, cx, available, used, child_height) in entries {
                    let cy = match align {
                        Align::Start | Align::Stretch => y + padding,
                        Align::Center => y + padding + (height - child_height).max(0) / 2,
                        Align::End => y + padding + (height - child_height).max(0),
                    };
                    let stretch = if align == Align::Stretch {
                        Stretch {
                            width: false,
                            min_height: height,
                        }
                    } else {
                        Stretch::default()
                    };
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    let placed_height = match kind {
                        RowKind::Spacer => {
                            self.place(child, link, 0, cx, cy, Stretch::default(), out);
                            0
                        }
                        RowKind::ControlFlex | RowKind::Fixed => {
                            self.place(child, link, available, cx, cy, stretch, out)
                                .height
                        }
                    };
                    #[cfg(test)]
                    rects.push((cx, cy, used, placed_height));
                    let _ = (used, placed_height);
                }
            }
        }
        width = (width - spacing).max(0);
        let size = Size {
            width: width + padding * 2,
            height: height.saturating_add(padding * 2),
            rigid: rigid && width + padding * 2 >= breakpoint,
        };
        #[cfg(test)]
        if out.is_some() {
            self.frame(
                key,
                x,
                y,
                size,
                max_width,
                padding,
                Mode::Row,
                align,
                spacing,
                rects,
            );
        }
        size
    }

    #[allow(clippy::too_many_arguments)]
    fn column(
        &mut self,
        key: Key,
        children: &[(usize, Key)],
        inner: i32,
        padding: i32,
        spacing: i32,
        align: Align,
        x: i32,
        y: i32,
        max_width: i32,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        let _ = (key, max_width);
        let mut width = 0;
        let mut height: i32 = 0;
        let mut rigid = align == Align::Start || children.is_empty();
        #[cfg(test)]
        let mut rects = Vec::new();
        for &(index, child) in children {
            let cy = y + padding + height;
            let link = Link {
                parent: Some(key),
                index,
            };
            let stretch = Stretch {
                width: align == Align::Stretch,
                min_height: 0,
            };
            let cx = match align {
                Align::Start | Align::Stretch => x + padding,
                Align::Center => {
                    let child_w = self.measured(child, inner).size.width;
                    x + padding + (inner - child_w).max(0) / 2
                }
                Align::End => {
                    let child_w = self.measured(child, inner).size.width;
                    x + padding + (inner - child_w).max(0)
                }
            };
            let size = self.child(child, link, inner, cx, cy, stretch, out);
            #[cfg(test)]
            rects.push((cx, cy, size.width, size.height));
            height = height.saturating_add(size.height + spacing);
            width = i32::max(width, size.width);
            rigid &= size.rigid;
        }
        let content_width = if !children.is_empty() && align != Align::Start {
            width.max(inner)
        } else {
            width
        };
        let size = Size {
            width: content_width + padding * 2,
            height: (height - spacing).max(0).saturating_add(padding * 2),
            rigid,
        };
        #[cfg(test)]
        if out.is_some() {
            self.frame(
                key,
                x,
                y,
                size,
                max_width,
                padding,
                Mode::Column,
                align,
                spacing,
                rects,
            );
        }
        size
    }

    fn label_height(&mut self, key: Key, font: Font, label: Option<&str>, width: i32) -> i32 {
        label.map_or(0, |title| {
            (self
                .measure
                .wrap_height(TextId::new(key, Slot::Label), font, title, width)
                + self.dip(3))
            .max(self.dip(21))
        })
    }

    fn leaf(&mut self, key: Key, leaf: &Leaf<'_>, max_width: i32) -> (Size, Parts) {
        let font = leaf.font;
        let label_height = self.label_height(key, font, leaf.label.as_deref(), max_width);
        let detail_height = match &leaf.detail {
            Detail::None => 0,
            Detail::Radio => self
                .dip(24)
                .max(self.measure.line_height(font) + self.dip(6)),
            Detail::Grid(status) => grid_status_height(
                self.measure,
                TextId::new(key, Slot::Status),
                font,
                status,
                max_width,
                self.dpi,
            ),
            Detail::InfoBar { .. } => 0,
        };
        if let (
            Natural::InfoBar,
            Detail::InfoBar {
                message,
                has_action,
                action_label,
                dismissible,
            },
        ) = (leaf.natural, &leaf.detail)
        {
            let (height, action_w, trailing) = info_bar_metrics(
                self.measure,
                key,
                font,
                leaf.caption,
                message,
                *has_action,
                action_label,
                *dismissible,
                max_width,
                self.dpi,
            );
            return (
                Size {
                    width: max_width,
                    height,
                    rigid: false,
                },
                Parts {
                    label_height: 0,
                    detail_height: trailing,
                    chooser_width: action_w,
                    chooser_height: 0,
                },
            );
        }
        let (width, height, fixed) = self.natural(key, leaf, max_width, detail_height);
        let note_height = leaf.civil.map_or(0, |civil| {
            (self
                .measure
                .wrap_height(TextId::new(key, Slot::Note), font, civil.help, width)
                + self.dip(3))
            .max(self.dip(21))
        });
        let (chooser_width, chooser_height) = if leaf.civil.is_some_and(|civil| civil.chooser) {
            let button_width =
                (self
                    .measure
                    .text_width(TextId::new(key, Slot::Chooser), font, "Choose date")
                    + self.dip(24))
                .min(width);
            let minimum =
                self.measure
                    .text_width(TextId::new(key, Slot::ChooserMinimum), font, "00/00/0000")
                    + self.dip(16);
            let stack_height = if width - button_width < minimum {
                height + self.dip(6)
            } else {
                0
            };
            (button_width, stack_height)
        } else {
            (0, 0)
        };
        let rigid =
            fixed && leaf.label.is_none() && leaf.civil.is_none() && leaf.detail == Detail::None;
        (
            Size {
                width,
                height: height + label_height + note_height + chooser_height,
                rigid,
            },
            Parts {
                label_height,
                detail_height: detail_height + note_height,
                chooser_width,
                chooser_height,
            },
        )
    }

    /// The control's own size, and whether its width is its natural width
    /// rather than the maximum.
    fn natural(
        &mut self,
        key: Key,
        leaf: &Leaf<'_>,
        max_width: i32,
        detail_height: i32,
    ) -> (i32, i32, bool) {
        let font = leaf.font;
        let dpi = self.dpi;
        let dip = |value| scale(dpi, value);
        let caption = TextId::new(key, Slot::Caption);
        let single_line = |measure: &mut M| dip(30).max(measure.line_height(font) + dip(10));
        let m = &mut *self.measure;
        let (width, height, fixed) = match leaf.natural {
            Natural::Text { ellipsize: true } => (max_width, m.line_height(font), false),
            Natural::Text { ellipsize: false } => (
                max_width,
                m.wrap_height(caption, font, leaf.caption, max_width)
                    .max(dip(20)),
                false,
            ),
            Natural::Button { icon } => (
                (m.text_width(caption, font, leaf.caption) + dip(30) + icon).max(dip(80)),
                single_line(m),
                true,
            ),
            Natural::MenuButton => (
                (m.text_width(caption, font, leaf.caption) + dip(46)).max(dip(96)),
                single_line(m),
                true,
            ),
            Natural::Badge => (
                if leaf.caption.is_empty() {
                    dip(20)
                } else {
                    m.text_width(caption, font, leaf.caption) + dip(18)
                },
                dip(22).max(m.line_height(font) + dip(6)),
                true,
            ),
            Natural::Link => (
                (m.text_width(caption, font, leaf.caption) + dip(6)).max(dip(24)),
                dip(24).max(m.line_height(font) + dip(6)),
                true,
            ),
            Natural::InfoBar => (max_width, dip(44), false),
            Natural::Checkbox => (
                m.text_width(caption, font, leaf.caption) + dip(26),
                single_line(m),
                true,
            ),
            Natural::Toggle => (
                switch_width(dpi, m.text_width(caption, font, leaf.caption)),
                single_line(m),
                true,
            ),
            Natural::Field => (max_width, single_line(m), false),
            Natural::Slider => (max_width, dip(34), false),
            Natural::Progress { steady, height } => (
                max_width,
                if steady { 0 } else { dip(height.max(1)) },
                false,
            ),
            Natural::ListBox { rows } => {
                let row_height = m.list_row_height(key).unwrap_or(dip(20));
                (max_width, rows.clamp(1, 20) * row_height + dip(4), false)
            }
            Natural::Radio { choices } => {
                (max_width, detail_height * (choices + 1) + dip(8), false)
            }
            Natural::TextArea { rows } => (
                max_width,
                m.line_height(font) * rows.clamp(1, 100) + dip(8),
                false,
            ),
            Natural::Toolbar => (max_width, m.toolbar_height(key, max_width, dpi), false),
            Natural::Report { rows } => (
                max_width,
                m.report_height(key, rows, dpi) + detail_height,
                false,
            ),
            Natural::Tree { rows } => (
                max_width,
                m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4),
                false,
            ),
            Natural::Fixed {
                width: Some(width),
                height,
            } => (dip(width).max(1), dip(height).max(1), true),
            Natural::Fixed {
                width: None,
                height,
            } => (max_width, dip(height).max(1), false),
            Natural::Container => unreachable!("containers lay out their content separately"),
        };
        (width.min(max_width), height, fixed && width <= max_width)
    }
}

/// The height of a data grid's status line, wrapped to `width`.
pub(crate) fn grid_status_height<M: Measure>(
    measure: &mut M,
    id: TextId,
    font: Font,
    status: &str,
    width: i32,
    dpi: u32,
) -> i32 {
    (measure.wrap_height(id, font, status, width) + scale(dpi, 4)).max(scale(dpi, 22))
}

/// The natural width of a toggle switch whose label measures `text`
/// pixels, with room for the focus rectangle past the label.
pub(crate) fn switch_width(dpi: u32, text: i32) -> i32 {
    let dip = |value| scale(dpi, value);
    dip(40) + if text > 0 { dip(8) + text + dip(2) } else { 0 }
}

/// Measure a Fluent `Ui.info_bar`'s height, action button width, and trailing reserve.
#[allow(clippy::too_many_arguments)]
pub(crate) fn info_bar_metrics<M: Measure>(
    measure: &mut M,
    key: Key,
    font: Font,
    title: &str,
    message: &str,
    has_action: bool,
    action_label: &str,
    dismissible: bool,
    max_width: i32,
    dpi: u32,
) -> (i32, i32, i32) {
    let dip = |value| scale(dpi, value);
    let pad_x = dip(14);
    let pad_y = dip(12);
    let icon_col = dip(18) + dip(10);
    let action_w = if has_action {
        (measure.text_width(TextId::new(key, Slot::InfoAction), font, action_label) + dip(24))
            .max(dip(64))
            .min((max_width / 2).max(dip(64)))
    } else {
        0
    };
    let dismiss_w = if dismissible { dip(28) } else { 0 };
    let gap = dip(8);
    let trailing = (if action_w > 0 { action_w + gap } else { 0 })
        + (if dismiss_w > 0 { dismiss_w + gap } else { 0 });
    let text_w = (max_width - pad_x * 2 - icon_col - trailing).max(dip(60));
    let title_h = if title.is_empty() {
        0
    } else {
        measure.wrap_height(TextId::new(key, Slot::InfoTitle), font, title, text_w)
    };
    let msg_h = if message.is_empty() {
        0
    } else {
        measure.wrap_height(TextId::new(key, Slot::InfoMessage), font, message, text_w)
    };
    let text_h = if title_h > 0 && msg_h > 0 {
        title_h + dip(3) + msg_h
    } else {
        title_h + msg_h
    };
    let min_h = dip(44).max(measure.line_height(font) + dip(22));
    let height = (text_h + pad_y * 2).max(min_h);
    (height, action_w, trailing)
}

/// Measurements kept across layouts, one entry per node text, so an
/// unchanged layout measures nothing. An entry remembers the text and
/// font it measured and answers only while both match, so a caption,
/// label or font change re-measures. Fonts are opaque handles that a new
/// font can reuse, so `begin` drops everything when the font epoch moves.
#[derive(Default)]
pub(crate) struct TextCache {
    texts: HashMap<Key, Vec<(Slot, TextEntry)>>,
    lines: HashMap<Font, i32>,
    epoch: u64,
    generation: u64,
}

struct TextEntry {
    font: Font,
    text: String,
    width: Option<i32>,
    /// `(width, height, generation)` wraps, oldest first. A layout can wrap
    /// one text at several widths, so wraps the current layout used are
    /// never evicted, and older ones go once there are `WRAPS`.
    wraps: Vec<(i32, i32, u64)>,
    used: u64,
}

const WRAPS: usize = 4;

impl TextCache {
    /// Start a layout. `epoch` changes whenever a font is created.
    pub(crate) fn begin(&mut self, epoch: u64) {
        if epoch != self.epoch {
            self.clear();
            self.epoch = epoch;
        }
        self.generation += 1;
    }

    /// Drop the entries the last layout did not use, such as removed
    /// nodes' texts.
    pub(crate) fn sweep(&mut self) {
        let generation = self.generation;
        self.texts.retain(|_, slots| {
            slots.retain(|(_, entry)| entry.used == generation);
            !slots.is_empty()
        });
    }

    /// Keep only the texts of nodes `keep` names. A layout that skips
    /// unchanged nodes reads only some texts, so after one the owner drops
    /// removed nodes' texts this way instead of with `sweep`.
    pub(crate) fn retain(&mut self, keep: impl Fn(Key) -> bool) {
        self.texts.retain(|&key, _| keep(key));
    }

    /// Drop one removed node's cached text measurements in O(1).
    pub(crate) fn remove(&mut self, key: Key) {
        self.texts.remove(&key);
    }

    pub(crate) fn clear(&mut self) {
        self.texts.clear();
        self.lines.clear();
    }

    fn entry(&mut self, id: TextId, font: Font, text: &str) -> &mut TextEntry {
        let generation = self.generation;
        let slots = self.texts.entry(id.key).or_default();
        let index = match slots.iter().position(|(slot, _)| *slot == id.slot) {
            Some(index) => index,
            None => {
                slots.push((
                    id.slot,
                    TextEntry {
                        font,
                        text: String::new(),
                        width: None,
                        wraps: Vec::new(),
                        used: generation,
                    },
                ));
                slots.len() - 1
            }
        };
        let entry = &mut slots[index].1;
        if entry.font != font || entry.text != text {
            entry.font = font;
            entry.text.clear();
            entry.text.push_str(text);
            entry.width = None;
            entry.wraps.clear();
        }
        entry.used = generation;
        entry
    }
}

/// A `Measure` that answers text metrics from a `TextCache` and asks
/// `inner` only on a miss. Control metrics always go to `inner`.
pub(crate) struct Cached<'c, M> {
    pub(crate) inner: M,
    pub(crate) cache: &'c mut TextCache,
}

impl<M: Measure> Measure for Cached<'_, M> {
    fn text_width(&mut self, id: TextId, font: Font, text: &str) -> i32 {
        let entry = self.cache.entry(id, font, text);
        if let Some(width) = entry.width {
            return width;
        }
        let width = self.inner.text_width(id, font, text);
        self.cache.entry(id, font, text).width = Some(width);
        width
    }

    fn wrap_height(&mut self, id: TextId, font: Font, text: &str, width: i32) -> i32 {
        let generation = self.cache.generation;
        let entry = self.cache.entry(id, font, text);
        if let Some(wrap) = entry.wraps.iter_mut().find(|wrap| wrap.0 == width) {
            wrap.2 = generation;
            return wrap.1;
        }
        let height = self.inner.wrap_height(id, font, text, width);
        let wraps = &mut self.cache.entry(id, font, text).wraps;
        while wraps.len() >= WRAPS {
            let Some(stale) = wraps.iter().position(|wrap| wrap.2 != generation) else {
                break;
            };
            wraps.remove(stale);
        }
        wraps.push((width, height, generation));
        height
    }

    fn line_height(&mut self, font: Font) -> i32 {
        if let Some(&height) = self.cache.lines.get(&font) {
            return height;
        }
        let height = self.inner.line_height(font);
        self.cache.lines.insert(font, height);
        height
    }

    fn tab_page(&mut self, key: Key, width: i32, height: i32) -> (i32, i32, i32) {
        self.inner.tab_page(key, width, height)
    }

    fn list_row_height(&mut self, key: Key) -> Option<i32> {
        self.inner.list_row_height(key)
    }

    fn tree_row_height(&mut self, key: Key) -> i32 {
        self.inner.tree_row_height(key)
    }

    fn toolbar_height(&mut self, key: Key, width: i32, dpi: u32) -> i32 {
        self.inner.toolbar_height(key, width, dpi)
    }

    fn report_height(&mut self, key: Key, rows: i32, dpi: u32) -> i32 {
        self.inner.report_height(key, rows, dpi)
    }
}

/// How a container placed its children, recorded in tests to check the
/// layout invariants.
#[cfg(test)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mode {
    Single,
    Row,
    Column,
}

#[cfg(test)]
#[derive(Clone, Debug)]
struct Frame {
    key: Key,
    max_width: i32,
    size: (i32, i32, i32, i32),
    padding: i32,
    mode: Mode,
    align: Align,
    spacing: i32,
    children: Vec<(i32, i32, i32, i32)>,
}

#[cfg(test)]
impl<S: Source, M: Measure> Layout<'_, S, M> {
    #[allow(clippy::too_many_arguments)]
    fn frame(
        &mut self,
        key: Key,
        x: i32,
        y: i32,
        size: Size,
        max_width: i32,
        padding: i32,
        mode: Mode,
        align: Align,
        spacing: i32,
        children: Vec<(i32, i32, i32, i32)>,
    ) {
        self.frames.push(Frame {
            key,
            max_width,
            size: (x, y, size.width, size.height),
            padding,
            mode,
            align,
            spacing,
            children,
        });
    }
}

#[cfg(test)]
mod reference;
#[cfg(test)]
mod tests;
