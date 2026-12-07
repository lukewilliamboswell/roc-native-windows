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

/// A width wider than any window, for asking whether a row's child fills
/// whatever width it gets.
const FILL_PROBE: i32 = 1 << 20;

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
    /// Width of a vertical scrollbar at `dpi`.
    fn scrollbar_width(&mut self, dpi: u32) -> i32 {
        scale(dpi, 17).max(1)
    }
    /// Height of a horizontal scrollbar at `dpi`.
    fn scrollbar_height(&mut self, dpi: u32) -> i32 {
        scale(dpi, 17).max(1)
    }
}

/// Per-edge padding in device-independent pixels (or scaled pixels after `scale`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) struct Edges {
    pub(crate) top: i32,
    pub(crate) right: i32,
    pub(crate) bottom: i32,
    pub(crate) left: i32,
}

impl Edges {
    pub(crate) const fn uniform(value: i32) -> Self {
        Self {
            top: value,
            right: value,
            bottom: value,
            left: value,
        }
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>, fallback: i32) -> Self {
        let default = Self::uniform(fallback.clamp(0, 4096));
        let Some(text) = value else {
            return default;
        };
        if !text.contains(',') {
            return text
                .parse::<i32>()
                .ok()
                .map(|v| Self::uniform(v.clamp(0, 4096)))
                .unwrap_or(default);
        }
        let parts: Vec<i32> = text
            .split(',')
            .filter_map(|part| part.trim().parse::<i32>().ok())
            .map(|v| v.clamp(0, 4096))
            .collect();
        match parts.as_slice() {
            [v, h] => Self {
                top: *v,
                right: *h,
                bottom: *v,
                left: *h,
            },
            [top, right, bottom, left] => Self {
                top: *top,
                right: *right,
                bottom: *bottom,
                left: *left,
            },
            _ => default,
        }
    }

    pub(crate) fn scale(self, dpi: u32) -> Self {
        Self {
            top: scale(dpi, self.top.clamp(0, 4096)),
            right: scale(dpi, self.right.clamp(0, 4096)),
            bottom: scale(dpi, self.bottom.clamp(0, 4096)),
            left: scale(dpi, self.left.clamp(0, 4096)),
        }
    }

    pub(crate) const fn horizontal(self) -> i32 {
        self.left.saturating_add(self.right)
    }

    pub(crate) const fn vertical(self) -> i32 {
        self.top.saturating_add(self.bottom)
    }
}

/// Container sizing along one axis.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) enum SizeSpec {
    #[default]
    Natural,
    Fixed(i32),
    Fill,
}

impl SizeSpec {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>, fallback: Self) -> Self {
        match value {
            Some("natural") => Self::Natural,
            Some("fill") => Self::Fill,
            Some(text) => text
                .parse::<i32>()
                .ok()
                .map(|v| Self::Fixed(v.clamp(0, 4096)))
                .unwrap_or(fallback),
            None => fallback,
        }
    }
}

/// Height mode for scrollable controls (`ListView`, `DataGrid`, `TreeView`, `TextArea`, `ListBox`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) enum HeightSpec {
    #[default]
    Auto,
    Fixed(i32),
    Fill,
}

impl HeightSpec {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("fill") => Self::Fill,
            Some("auto") | None => Self::Auto,
            Some(text) => text
                .parse::<i32>()
                .ok()
                .map(|v| Self::Fixed(v.clamp(0, 4096)))
                .unwrap_or(Self::Auto),
        }
    }
}

/// Main-axis distribution of leftover space inside a stack.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) enum Justify {
    #[default]
    Start,
    Center,
    End,
    SpaceBetween,
}

impl Justify {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("center") => Self::Center,
            Some("end") => Self::End,
            Some("space-between") => Self::SpaceBetween,
            _ => Self::Start,
        }
    }
}

/// Scrollable axis or axes of a `Ui.scroll_view`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) enum ScrollAxis {
    #[default]
    Vertical,
    Horizontal,
    Both,
}

impl ScrollAxis {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("horizontal") => Self::Horizontal,
            Some("both") => Self::Both,
            _ => Self::Vertical,
        }
    }
}

/// Column track configuration for `Ui.grid`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum GridColumns {
    Fixed(u32),
    AutoFill { min_width: i32 },
}

impl Default for GridColumns {
    fn default() -> Self {
        Self::Fixed(2)
    }
}

impl GridColumns {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn parse(value: Option<&str>) -> Self {
        let Some(text) = value else {
            return Self::default();
        };
        if let Some(rest) = text.strip_prefix("fixed:") {
            let count = rest.parse::<u32>().unwrap_or(2).clamp(1, 64);
            Self::Fixed(count)
        } else if let Some(rest) = text.strip_prefix("auto-fill:") {
            let min_width = rest.parse::<i32>().unwrap_or(180).clamp(1, 4096);
            Self::AutoFill { min_width }
        } else {
            Self::default()
        }
    }
}

/// How a leaf control sizes itself. Numbers are the node's attributes, in
/// device-independent pixels, before clamping.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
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
    RangeSlider {
        has_bins: bool,
    },
    Progress {
        steady: bool,
        height: i32,
    },
    ListBox {
        rows: i32,
        height: HeightSpec,
    },
    Radio {
        choices: i32,
    },
    TextArea {
        rows: i32,
        height: HeightSpec,
    },
    Toolbar,
    Report {
        rows: i32,
        height: HeightSpec,
    },
    Tree {
        rows: i32,
        height: HeightSpec,
    },
    /// Images and shader views. `width: None` fills the available width.
    Fixed {
        width: Option<i32>,
        height: i32,
    },
    /// A subtle 1px hairline separator.
    Divider {
        vertical: bool,
    },
    /// A container with nothing to contain, such as tabs without a page.
    Container,
}

impl Natural {
    pub(crate) const fn is_height_fill(self) -> bool {
        matches!(
            self,
            Self::ListBox {
                height: HeightSpec::Fill,
                ..
            } | Self::TextArea {
                height: HeightSpec::Fill,
                ..
            } | Self::Report {
                height: HeightSpec::Fill,
                ..
            } | Self::Tree {
                height: HeightSpec::Fill,
                ..
            }
        )
    }
}

/// Cross-axis alignment of children inside a stack.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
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
    /// Stretch width to `max_width` (from a column with `Align::Stretch` or a grid/split/flex cell).
    width: bool,
    /// Stretch panel / drop-target / vertical-divider height to at least this height.
    min_height: i32,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) struct Civil<'a> {
    pub(crate) help: &'a str,
    pub(crate) chooser: bool,
}

#[derive(Clone, Debug, Hash)]
pub(crate) struct Leaf<'a> {
    pub(crate) font: Font,
    pub(crate) natural: Natural,
    pub(crate) caption: &'a str,
    /// The separate label's title, when the control shows one.
    pub(crate) label: Option<Cow<'a, str>>,
    pub(crate) detail: Detail,
    pub(crate) civil: Option<Civil<'a>>,
}

#[derive(Clone, Debug, Hash)]
pub(crate) enum Item<'a> {
    /// Text nodes and dialogs take no room.
    Skip,
    /// A transparent flexible spacer that absorbs leftover space along a stack's main axis.
    Spacer,
    /// A weighted flex wrapper that claims proportional space along its parent stack's main axis.
    Flex {
        weight: u32,
        child: Option<Key>,
    },
    /// A panel around its first child. Numbers are in DIPs.
    Panel {
        padding: Edges,
        width: SizeSpec,
        min_width: i32,
        max_width: i32,
        height: SizeSpec,
        min_height: i32,
        child: Option<Key>,
    },
    /// An independent scroll container whose child lives in local coordinates inside its HWND.
    ScrollView {
        axis: ScrollAxis,
        width: SizeSpec,
        height: SizeSpec,
        padding: Edges,
        child: Option<Key>,
    },
    /// Flow-wrapping row container. Numbers are in DIPs.
    Wrap {
        padding: Edges,
        spacing_x: i32,
        spacing_y: i32,
        children: &'a [Key],
    },
    /// Equal-column responsive grid container. Numbers are in DIPs.
    Grid {
        columns: GridColumns,
        column_gap: i32,
        row_gap: i32,
        padding: Edges,
        children: &'a [Key],
    },
    /// Resizable two-pane split container separated by an interactive splitter bar.
    SplitPane {
        vertical: bool,
        primary_dip: i32,
        min_primary: i32,
        min_secondary: i32,
        height: SizeSpec,
        primary: Option<Key>,
        secondary: Option<Key>,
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
        padding: Edges,
        spacing: i32,
        stack_below: i32,
        align: Align,
        justify: Justify,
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
    /// For `ScrollView`, its inner scrollable content dimensions.
    /// For `SplitPane`, its total usable split extent (width for Horizontal, height for Vertical).
    pub(crate) content_width: i32,
    pub(crate) content_height: i32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Size {
    width: i32,
    height: i32,
    /// The same result at any maximum width of at least `width`.
    rigid: bool,
    /// The same result at any available viewport height.
    height_rigid: bool,
}

/// A leaf's parts, kept with its measurement so placing reuses them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Parts {
    label_height: i32,
    detail_height: i32,
    chooser_width: i32,
    chooser_height: i32,
    content_width: i32,
    content_height: i32,
}

#[derive(Clone, Copy, Debug)]
struct Measured {
    max_width: i32,
    avail_height: Option<i32>,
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
    avail_height: Option<i32>,
    stretch: Stretch,
    size: Size,
    /// Its own placement and the one before it, for nodes that have one.
    own: Option<(Placement, Option<Key>)>,
    /// The last placement before its subtree in tab order.
    before: Option<Key>,
    /// The last placement in its subtree, if any.
    last: Option<Key>,
    /// The child(ren) a single- or two-child container placed.
    children: [Option<Key>; 2],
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
            Item::Flex { child, .. } => {
                if let Some(child) = child {
                    self.collect(source, child, out);
                }
            }
            Item::Leaf(_) => out.extend(own),
            Item::Panel { child, .. } => {
                if let Some(child) = child {
                    self.collect(source, child, out);
                }
                out.extend(own);
            }
            Item::ScrollView { child, .. } => {
                out.extend(own);
                if let Some(child) = child {
                    self.collect(source, child, out);
                }
            }
            Item::SplitPane {
                primary, secondary, ..
            } => {
                if let Some(primary) = primary {
                    self.collect(source, primary, out);
                }
                out.extend(own);
                if let Some(secondary) = secondary {
                    self.collect(source, secondary, out);
                }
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
            Item::Stack { children, .. }
            | Item::Wrap { children, .. }
            | Item::Grid { children, .. } => {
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
        self.place_root_in(root, max_width, None, out)
    }

    /// Place `root` at the origin within `(max_width, avail_height)`,
    /// appending every placement to `out` in tab order.
    #[cfg(test)]
    pub(crate) fn place_root_in(
        &mut self,
        root: Key,
        max_width: i32,
        avail_height: Option<i32>,
        out: &mut Vec<Placement>,
    ) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        let size = self.place_changes_in(root, max_width, avail_height, &mut Vec::new());
        out.extend(self.memo.placements(self.source, root));
        size
    }

    /// Place `root` at the origin within `max_width`, appending to `out`
    /// only the placements that differ from the last layout's, in tab
    /// order. A fresh layout lists every placement. Returns the content's
    /// size.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn place_changes(
        &mut self,
        root: Key,
        max_width: i32,
        out: &mut Vec<Change>,
    ) -> (i32, i32) {
        self.place_changes_in(root, max_width, None, out)
    }

    /// Place `root` at the origin within `max_width` and optional viewport
    /// height `avail_height`, appending changed placements to `out`.
    pub(crate) fn place_changes_in(
        &mut self,
        root: Key,
        max_width: i32,
        avail_height: Option<i32>,
        out: &mut Vec<Change>,
    ) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        self.prev = None;
        self.replay = 0;
        if let Some(size) = self.settle(root, max_width, avail_height, out) {
            return (size.width, size.height);
        }
        let size = self.place(
            root,
            ROOT,
            max_width,
            0,
            0,
            Stretch::default(),
            avail_height,
            out,
        );
        self.memo.discard_stale();
        (size.width, size.height)
    }

    /// Place only the changed leaves when none of them changes anything
    /// above it: each sits outside a row, which reads a text's lines and a
    /// child's stretch directly, and measures as before at every width its
    /// ancestors measured it at and at its own place. Then every ancestor
    /// keeps its measurements and placement, and the content keeps its
    /// size. `None` when the change is anything else.
    fn settle(
        &mut self,
        root: Key,
        max_width: i32,
        avail_height: Option<i32>,
        out: &mut Vec<Change>,
    ) -> Option<Size> {
        let top = *self.memo.placed.get(&root)?;
        if top.parent.is_some()
            || top.max_width != max_width
            || top.avail_height != avail_height
            || (top.x, top.y) != (0, 0)
        {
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
                && matches!(
                    self.source.item(parent),
                    Item::Stack { row: true, .. }
                        | Item::Stack {
                            justify: Justify::Center | Justify::End | Justify::SpaceBetween,
                            ..
                        }
                        | Item::Wrap { .. }
                        | Item::Grid { .. }
                        | Item::SplitPane { .. }
                        | Item::ScrollView { .. }
                        | Item::Flex { .. }
                )
            {
                return None;
            }
            let (mut child, mut at) = (leaf, record.parent);
            while let Some(parent) = at {
                match self.memo.dirty.get(&parent) {
                    Some(Dirty::Children(children)) if children.contains(&child) => {}
                    _ => return None,
                }
                if matches!(
                    self.source.item(parent),
                    Item::ScrollView { .. } | Item::SplitPane { .. }
                ) {
                    return None;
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
            let queries: Vec<(i32, Option<i32>, Size)> = self
                .memo
                .stale
                .get(&leaf)?
                .iter()
                .map(|entry| (entry.max_width, entry.avail_height, entry.size))
                .chain([(record.max_width, record.avail_height, record.size)])
                .collect();
            for (width, ah, size) in queries {
                if self.measured(leaf, width, ah).size != size {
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
                record.avail_height,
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
        self.measure_root_in(root, max_width, None)
    }

    /// The size `root` takes within `(max_width, avail_height)`, placing nothing.
    pub(crate) fn measure_root_in(
        &mut self,
        root: Key,
        max_width: i32,
        avail_height: Option<i32>,
    ) -> (i32, i32) {
        let _span = crate::work::span(crate::work::Span::Layout);
        let size = self.measured(root, max_width, avail_height).size;
        (size.width, size.height)
    }

    fn dip(&self, value: i32) -> i32 {
        scale(self.dpi, value)
    }

    fn hflex_weight(&self, key: Key) -> u32 {
        match self.source.item(key) {
            Item::Skip => 0,
            Item::Spacer => 1,
            Item::Flex { weight, .. } => weight.max(1),
            Item::Panel {
                width: SizeSpec::Fill,
                ..
            } => 1,
            Item::Panel { .. } => 0,
            Item::ScrollView {
                width: SizeSpec::Fill,
                ..
            } => 1,
            Item::ScrollView { .. } => 0,
            Item::SplitPane { .. } => 1,
            _ => u32::from(self.source.flex(key)),
        }
    }

    fn vflex_weight(&self, key: Key) -> u32 {
        match self.source.item(key) {
            Item::Skip | Item::Wrap { .. } | Item::Grid { .. } | Item::Expander { .. } => 0,
            Item::Spacer => 1,
            Item::Flex { weight, .. } => weight.max(1),
            Item::Panel {
                height: SizeSpec::Fill,
                ..
            } => 1,
            Item::Panel {
                height: SizeSpec::Fixed(_),
                ..
            } => 0,
            Item::Panel {
                height: SizeSpec::Natural,
                child,
                ..
            } => child.map_or(0, |c| u32::from(self.vflex_weight(c) > 0)),
            Item::ScrollView {
                height: SizeSpec::Fill,
                ..
            } => 1,
            Item::ScrollView { .. } => 0,
            Item::SplitPane {
                height: SizeSpec::Fill,
                ..
            } => 1,
            Item::SplitPane { .. } => 0,
            Item::Leaf(leaf) => u32::from(leaf.natural.is_height_fill()),
            Item::Tabs { panel, .. } => u32::from(self.vflex_weight(panel) > 0),
            Item::DropTarget { children, .. } => {
                u32::from(children.iter().any(|&c| self.vflex_weight(c) > 0))
            }
            Item::Stack {
                row: false,
                children,
                ..
            } => u32::from(children.iter().any(|&c| self.vflex_weight(c) > 0)),
            Item::Stack {
                row: true,
                children,
                ..
            } => u32::from(children.iter().any(|&c| self.wants_vfill_in_row(c))),
        }
    }

    fn wants_vfill_in_row(&self, key: Key) -> bool {
        match self.source.item(key) {
            Item::Spacer | Item::Skip | Item::Wrap { .. } | Item::Grid { .. } => false,
            Item::Flex { child, .. } => child.is_some_and(|c| self.vflex_weight(c) > 0),
            _ => self.vflex_weight(key) > 0,
        }
    }

    fn lookup(&mut self, key: Key, max_width: i32, avail_height: Option<i32>) -> Option<Measured> {
        let generation = self.memo.generation;
        let entry = self.memo.entries.get_mut(&key)?.iter_mut().find(|entry| {
            let width_ok =
                entry.max_width == max_width || (entry.size.rigid && entry.size.width <= max_width);
            // A measurement without an available height cannot say how a
            // fill-height descendant would grow given one, so only one
            // taken with an available height answers for another.
            let height_ok = entry.avail_height == avail_height
                || (entry.size.height_rigid
                    && entry.avail_height.is_some() == avail_height.is_some());
            width_ok && height_ok
        })?;
        entry.used = generation;
        Some(*entry)
    }

    fn remember(
        &mut self,
        key: Key,
        max_width: i32,
        avail_height: Option<i32>,
        size: Size,
        parts: Parts,
    ) -> Measured {
        let entry = Measured {
            max_width,
            avail_height,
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

    fn measured(&mut self, key: Key, max_width: i32, avail_height: Option<i32>) -> Measured {
        if let Some(hit) = self.lookup(key, max_width, avail_height) {
            return hit;
        }
        let item = self.source.item(key);
        let (size, parts, _) = self.eval(
            key,
            &item,
            max_width,
            Stretch::default(),
            avail_height,
            None,
        );
        self.remember(key, max_width, avail_height, size, parts)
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
        avail_height: Option<i32>,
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
                && record.avail_height == avail_height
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
                let measured = self.measured(key, max_width, avail_height);
                let (size, own) = if let Item::Leaf(leaf) = &item {
                    let parts = measured.parts;
                    let width = if stretch.width {
                        max_width
                    } else {
                        measured.size.width
                    };
                    let height = if matches!(leaf.natural, Natural::Divider { vertical: true }) {
                        measured.size.height.max(stretch.min_height)
                    } else {
                        measured.size.height
                    };
                    let size = Size {
                        width,
                        height,
                        rigid: measured.size.rigid && !stretch.width,
                        height_rigid: measured.size.height_rigid
                            && !(matches!(leaf.natural, Natural::Divider { vertical: true })
                                && stretch.min_height > measured.size.height),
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
                        content_width: parts.content_width,
                        content_height: parts.content_height,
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
                justify,
                children,
                ..
            } if !row
                && align == Align::Start
                && justify == Justify::Start
                && avail_height.is_none()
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
                        let (size, _, own) = self.eval(
                            key,
                            &item,
                            max_width,
                            stretch,
                            avail_height,
                            Some((x, y, out, whole)),
                        );
                        (size, own)
                    }
                }
            }
            _ => {
                let (size, _, own) = self.eval(
                    key,
                    &item,
                    max_width,
                    stretch,
                    avail_height,
                    Some((x, y, out, whole)),
                );
                (size, own)
            }
        };
        self.replay -= u32::from(replay);
        if !matches!(item, Item::Leaf(_) | Item::Skip | Item::Spacer)
            && stretch == Stretch::default()
            && self.lookup(key, max_width, avail_height).is_none()
        {
            self.remember(key, max_width, avail_height, size, Parts::default());
        }
        let last = if self.prev == before { None } else { self.prev };
        let children = match &item {
            Item::Panel { child, .. }
            | Item::ScrollView { child, .. }
            | Item::Flex { child, .. } => [*child, None],
            Item::Tabs { panel, .. } => [Some(*panel), None],
            Item::Expander {
                expanded, child, ..
            } => [expanded.then_some(*child).flatten(), None],
            Item::SplitPane {
                primary, secondary, ..
            } => [*primary, *secondary],
            _ => [None, None],
        };
        // A child a container no longer places keeps its windows where they
        // were, so forget its place: placed again, it lists its whole subtree.
        if let Some(prev_children) = record.map(|record| record.children) {
            for gone in prev_children.into_iter().flatten() {
                if !children.contains(&Some(gone)) {
                    self.memo.placed.remove(&gone);
                    self.memo.gone.push(gone);
                }
            }
        }
        self.memo.placed.insert(
            key,
            Record {
                parent: link.parent,
                index: link.index,
                x,
                y,
                max_width,
                avail_height,
                stretch,
                size,
                own,
                before,
                last,
                children,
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
        padding: Edges,
        x: i32,
        out: &mut Vec<Change>,
    ) -> Option<Size> {
        let padding = padding.scale(self.dpi);
        let inner = (old.max_width - padding.horizontal()).max(1);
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
        let content = old.size.width - padding.horizontal();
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
                x + padding.left,
                record.y + delta,
                Stretch::default(),
                None,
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
            width: width + padding.horizontal(),
            height: old.size.height + delta,
            rigid,
            height_rigid: true,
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
        avail_height: Option<i32>,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        match out {
            Some(out) => self.place(key, link, max_width, x, y, stretch, avail_height, out),
            None => self.measured(key, max_width, avail_height).size,
        }
    }

    /// Lay out one node. With `at`, also place it and its subtree, listing
    /// its own placement when it changed or when `at` forces it, and return
    /// that placement.
    #[allow(clippy::too_many_arguments)]
    fn eval(
        &mut self,
        key: Key,
        item: &Item<'_>,
        max_width: i32,
        stretch: Stretch,
        avail_height: Option<i32>,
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
                    height_rigid: true,
                },
                none,
                None,
            ),
            &Item::Flex { child, .. } => {
                let child_stretch = Stretch {
                    width: stretch.width,
                    min_height: stretch.min_height,
                };
                let content = child.map_or(
                    Size {
                        width: 0,
                        height: 0,
                        rigid: true,
                        height_rigid: true,
                    },
                    |child| {
                        let link = Link {
                            parent: Some(key),
                            index: 0,
                        };
                        self.child(
                            child,
                            link,
                            max_width,
                            x,
                            y,
                            child_stretch,
                            avail_height,
                            &mut out,
                        )
                    },
                );
                // Stretching widens the wrapper to its slot but never
                // narrows it below a child that overflows the slot, so the
                // overflow reaches the ancestors as it does unstretched.
                let width = if stretch.width {
                    max_width.max(content.width)
                } else {
                    content.width
                };
                let height = avail_height
                    .map_or(content.height, |ah| content.height.max(ah))
                    .max(stretch.min_height);
                (
                    Size {
                        width,
                        height,
                        rigid: content.rigid && !stretch.width,
                        height_rigid: content.height_rigid && avail_height.is_none(),
                    },
                    none,
                    None,
                )
            }
            &Item::Panel {
                padding,
                width: width_spec,
                min_width,
                max_width: panel_max_dip,
                height: height_spec,
                min_height,
                child,
            } => {
                let padding = padding.scale(self.dpi);
                let min_w = self.dip(min_width.clamp(0, 4096));
                let max_w_cap = if panel_max_dip > 0 {
                    Some(self.dip(panel_max_dip.clamp(0, 4096)).max(1))
                } else {
                    None
                };
                let panel_max_w = match width_spec {
                    SizeSpec::Fixed(w) => {
                        let mut fixed_w = self.dip(w.clamp(0, 4096)).max(1).max(min_w);
                        if let Some(cap) = max_w_cap {
                            fixed_w = fixed_w.min(cap);
                        }
                        fixed_w.min(max_width)
                    }
                    SizeSpec::Natural | SizeSpec::Fill => {
                        max_w_cap.map_or(max_width, |cap| max_width.min(cap))
                    }
                };
                let inner = (panel_max_w - padding.horizontal()).max(1);
                let min_h = self.dip(min_height.clamp(0, 4096)).max(stretch.min_height);
                let child_avail_h = match height_spec {
                    SizeSpec::Fixed(h) => {
                        let fixed_h = self.dip(h.clamp(0, 4096)).max(min_h).max(1);
                        Some((fixed_h - padding.vertical()).max(0))
                    }
                    SizeSpec::Fill => {
                        avail_height.map(|ah| (ah.max(min_h) - padding.vertical()).max(0))
                    }
                    SizeSpec::Natural => {
                        if child.is_some_and(|c| self.vflex_weight(c) > 0) {
                            avail_height.map(|ah| (ah.max(min_h) - padding.vertical()).max(0))
                        } else {
                            None
                        }
                    }
                };
                let content = child.map_or(
                    Size {
                        width: 0,
                        height: 0,
                        rigid: true,
                        height_rigid: true,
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
                            x + padding.left,
                            y + padding.top,
                            Stretch::default(),
                            child_avail_h,
                            &mut out,
                        )
                    },
                );
                let natural_w = (content.width + padding.horizontal()).max(min_w);
                let width = match width_spec {
                    SizeSpec::Fixed(_) => panel_max_w,
                    SizeSpec::Fill => panel_max_w,
                    SizeSpec::Natural if stretch.width => panel_max_w,
                    SizeSpec::Natural => natural_w.min(panel_max_w),
                };
                let natural_h = content.height + padding.vertical();
                let height = match height_spec {
                    SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(min_h).max(1),
                    SizeSpec::Fill => avail_height
                        .map_or(natural_h, |ah| ah.max(natural_h))
                        .max(min_h),
                    SizeSpec::Natural => natural_h.max(min_h),
                };
                let width_rigid = match width_spec {
                    SizeSpec::Fill => false,
                    SizeSpec::Fixed(w) => {
                        let mut fixed_w = self.dip(w.clamp(0, 4096)).max(1).max(min_w);
                        if let Some(cap) = max_w_cap {
                            fixed_w = fixed_w.min(cap);
                        }
                        fixed_w <= max_width
                    }
                    SizeSpec::Natural => {
                        content.rigid
                            && !stretch.width
                            && natural_w <= panel_max_w
                            && max_w_cap.is_none_or(|cap| cap <= max_width)
                    }
                };
                let height_rigid = match height_spec {
                    SizeSpec::Fill => false,
                    SizeSpec::Fixed(_) => true,
                    SizeSpec::Natural => content.height_rigid && child_avail_h.is_none(),
                };
                let size = Size {
                    width,
                    height,
                    rigid: width_rigid,
                    height_rigid,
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
                        Justify::Start,
                        0,
                        vec![(
                            x + padding.left,
                            y + padding.top,
                            content.width,
                            content.height,
                        )],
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
                        content_width: 0,
                        content_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                (size, none, own)
            }
            &Item::ScrollView {
                axis,
                width: width_spec,
                height: height_spec,
                padding,
                child,
            } => self.scroll_view(
                key,
                axis,
                width_spec,
                height_spec,
                padding,
                child,
                max_width,
                stretch,
                avail_height,
                x,
                y,
                force,
                &mut out,
            ),
            &Item::Wrap {
                padding,
                spacing_x,
                spacing_y,
                children,
            } => (
                self.wrap(
                    key, padding, spacing_x, spacing_y, children, max_width, x, y, &mut out,
                ),
                none,
                None,
            ),
            &Item::Grid {
                columns,
                column_gap,
                row_gap,
                padding,
                children,
            } => (
                self.grid(
                    key, columns, column_gap, row_gap, padding, children, max_width, x, y, &mut out,
                ),
                none,
                None,
            ),
            &Item::SplitPane {
                vertical,
                primary_dip,
                min_primary,
                min_secondary,
                height: height_spec,
                primary,
                secondary,
            } => self.split_pane(
                key,
                vertical,
                primary_dip,
                min_primary,
                min_secondary,
                height_spec,
                primary,
                secondary,
                max_width,
                avail_height,
                x,
                y,
                force,
                &mut out,
            ),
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
                let child_avail_h = if children.len() == 1 && self.vflex_weight(children[0]) > 0 {
                    avail_height.map(|ah| (ah - header - bottom_pad).max(0))
                } else {
                    None
                };
                let mut height = header;
                let mut height_rigid = child_avail_h.is_none();
                for (index, &child) in children.iter().enumerate() {
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    let size = self.child(
                        child,
                        link,
                        inner,
                        x + inset,
                        y + height,
                        Stretch::default(),
                        child_avail_h,
                        &mut out,
                    );
                    height += size.height;
                    height_rigid &= size.height_rigid;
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
                        content_width: 0,
                        content_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                (
                    Size {
                        width: max_width,
                        height,
                        rigid: false,
                        height_rigid,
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
                        content_width: 0,
                        content_height: 0,
                    };
                    self.emit(key, placement, force, out)
                });
                let page_width = (right - left - inset * 2).max(1);
                let page_avail_h = if self.vflex_weight(panel) > 0 {
                    avail_height.map(|ah| (ah - label_height - header - inset * 2).max(0))
                } else {
                    None
                };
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
                    page_avail_h,
                    &mut out,
                );
                (
                    Size {
                        width: max_width,
                        height: label_height + header + page.height + inset * 2,
                        rigid: false,
                        height_rigid: page.height_rigid && page_avail_h.is_none(),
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
                        child.map_or(0, |child| self.measured(child, inner, None).size.height);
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
                        content_width: 0,
                        content_height: 0,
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
                        None,
                        &mut out,
                    );
                }
                (
                    Size {
                        width: max_width,
                        height: header_h + body_h,
                        rigid: false,
                        height_rigid: true,
                    },
                    Parts {
                        detail_height: body_h,
                        ..none
                    },
                    own,
                )
            }
            Item::Leaf(leaf) => {
                let (size, parts) = self.leaf(key, leaf, max_width, avail_height);
                (size, parts, None)
            }
            &Item::Stack {
                row,
                padding,
                spacing,
                stack_below,
                align,
                justify,
                children,
            } => {
                let padding = padding.scale(self.dpi);
                let spacing = self.dip(spacing.clamp(0, 4096));
                let inner = (max_width - padding.horizontal()).max(1);
                let children: Vec<(usize, Key)> = children
                    .iter()
                    .copied()
                    .enumerate()
                    .filter(|&(_, child)| !matches!(self.source.item(child), Item::Skip))
                    .collect();
                let breakpoint = self.dip(stack_below.clamp(0, 4096));
                if !row || max_width < breakpoint {
                    let size = self.column(
                        key,
                        &children,
                        inner,
                        padding,
                        spacing,
                        align,
                        justify,
                        x,
                        y,
                        max_width,
                        avail_height,
                        &mut out,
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
                        key,
                        &children,
                        inner,
                        padding,
                        spacing,
                        align,
                        justify,
                        x,
                        y,
                        max_width,
                        breakpoint,
                        avail_height,
                        &mut out,
                    ),
                    none,
                    None,
                )
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn scroll_view(
        &mut self,
        key: Key,
        axis: ScrollAxis,
        width_spec: SizeSpec,
        height_spec: SizeSpec,
        padding: Edges,
        child: Option<Key>,
        max_width: i32,
        stretch: Stretch,
        avail_height: Option<i32>,
        x: i32,
        y: i32,
        force: bool,
        out: &mut Option<&mut Vec<Change>>,
    ) -> (Size, Parts, Option<(Placement, Option<Key>)>) {
        let padding = padding.scale(self.dpi);
        let vw = match width_spec {
            SizeSpec::Fixed(w) => self.dip(w.clamp(0, 4096)).max(1).min(max_width),
            SizeSpec::Fill | SizeSpec::Natural => max_width,
        };
        let min_vh = self.dip(32).max(stretch.min_height);
        let initial_vh = match height_spec {
            SizeSpec::Fixed(h) => Some(self.dip(h.clamp(0, 4096)).max(1).max(stretch.min_height)),
            SizeSpec::Fill => avail_height.map(|ah| ah.max(min_vh)),
            SizeSpec::Natural => None,
        };
        let child_avail_h = match axis {
            ScrollAxis::Horizontal => initial_vh.map(|vh| (vh - padding.vertical()).max(0)),
            ScrollAxis::Vertical | ScrollAxis::Both => None,
        };
        let vscroll_w = self.measure.scrollbar_width(self.dpi);
        let hscroll_h = self.measure.scrollbar_height(self.dpi);
        let unbounded_w = self.dip(4096).max((vw - padding.horizontal()).max(1));
        let base_inner_w = match axis {
            ScrollAxis::Vertical => (vw - padding.horizontal()).max(1),
            ScrollAxis::Horizontal | ScrollAxis::Both => unbounded_w,
        };

        let first = child.map_or(
            Size {
                width: 0,
                height: 0,
                rigid: true,
                height_rigid: true,
            },
            |c| self.measured(c, base_inner_w, child_avail_h).size,
        );
        let viewport_w = match width_spec {
            SizeSpec::Natural if !stretch.width => {
                (first.width + padding.horizontal()).min(max_width).max(1)
            }
            _ => vw,
        };
        let mut content_w = first.width + padding.horizontal();
        let mut content_h = first.height + padding.vertical();
        let viewport_h = initial_vh.unwrap_or_else(|| content_h.max(stretch.min_height).max(1));

        let needs_hscroll =
            matches!(axis, ScrollAxis::Horizontal | ScrollAxis::Both) && content_w > viewport_w;
        let effective_vh = if needs_hscroll {
            (viewport_h - hscroll_h).max(1)
        } else {
            viewport_h
        };
        let needs_vscroll =
            matches!(axis, ScrollAxis::Vertical | ScrollAxis::Both) && content_h > effective_vh;
        let final_inner_w = match axis {
            ScrollAxis::Vertical if needs_vscroll => {
                (viewport_w - vscroll_w - padding.horizontal()).max(1)
            }
            ScrollAxis::Vertical => (viewport_w - padding.horizontal()).max(1),
            ScrollAxis::Horizontal | ScrollAxis::Both => base_inner_w,
        };
        if final_inner_w != base_inner_w
            && let Some(c) = child
        {
            let re = self.measured(c, final_inner_w, child_avail_h).size;
            content_w = re.width + padding.horizontal();
            content_h = re.height + padding.vertical();
        }
        let own = out.as_deref_mut().map(|out| {
            let placement = Placement {
                key,
                x,
                y,
                width: viewport_w,
                height: viewport_h,
                label_height: 0,
                detail_height: 0,
                chooser_width: 0,
                chooser_height: 0,
                content_width: content_w,
                content_height: content_h,
            };
            self.emit(key, placement, force, out)
        });
        if let (Some(c), Some(out)) = (child, out.as_deref_mut()) {
            let outer_prev = self.prev;
            self.prev = None;
            let link = Link {
                parent: Some(key),
                index: 0,
            };
            self.place(
                c,
                link,
                final_inner_w,
                padding.left,
                padding.top,
                Stretch::default(),
                child_avail_h,
                out,
            );
            self.prev = outer_prev;
        }
        let width_rigid = match width_spec {
            SizeSpec::Fill => false,
            SizeSpec::Fixed(w) => self.dip(w.clamp(0, 4096)).max(1) <= max_width,
            SizeSpec::Natural => {
                !stretch.width && first.rigid && first.width + padding.horizontal() <= max_width
            }
        };
        let height_rigid = match height_spec {
            SizeSpec::Fill => false,
            SizeSpec::Fixed(_) => true,
            SizeSpec::Natural => first.height_rigid,
        };
        (
            Size {
                width: viewport_w,
                height: viewport_h,
                rigid: width_rigid,
                height_rigid,
            },
            Parts {
                content_width: content_w,
                content_height: content_h,
                ..Parts::default()
            },
            own,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn wrap(
        &mut self,
        key: Key,
        padding: Edges,
        spacing_x: i32,
        spacing_y: i32,
        children: &[Key],
        max_width: i32,
        x: i32,
        y: i32,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        let padding = padding.scale(self.dpi);
        let sx = self.dip(spacing_x.clamp(0, 4096));
        let sy = self.dip(spacing_y.clamp(0, 4096));
        let inner = (max_width - padding.horizontal()).max(1);
        let items: Vec<(usize, Key)> = children
            .iter()
            .copied()
            .enumerate()
            .filter(|&(_, child)| !matches!(self.source.item(child), Item::Skip))
            .collect();
        if items.is_empty() {
            let size = Size {
                width: padding.horizontal(),
                height: padding.vertical(),
                rigid: true,
                height_rigid: true,
            };
            #[cfg(test)]
            if out.is_some() {
                let floor = padding.horizontal();
                self.flow_frame(key, x, y, size, max_width, padding, Vec::new(), floor);
            }
            return size;
        }
        let mut all_rigid = true;
        let mut lines: Vec<Vec<(usize, Key, i32, i32)>> = Vec::new();
        let mut line_widths: Vec<i32> = Vec::new();
        let mut line_heights: Vec<i32> = Vec::new();
        let mut cur_line: Vec<(usize, Key, i32, i32)> = Vec::new();
        let mut cur_w = 0;
        let mut cur_h = 0;
        for &(index, child) in &items {
            let (pref_w, child_rigid) = if let Item::Leaf(Leaf {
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
                (width.clamp(1, inner), width <= inner)
            } else {
                let measured = self.measured(child, inner, None).size;
                (measured.width.clamp(1, inner), measured.rigid)
            };
            all_rigid &= child_rigid;
            let measured = self.measured(child, pref_w, None).size;
            let cw = measured.width;
            let ch = measured.height;
            if !cur_line.is_empty() && cur_w + sx + cw > inner {
                lines.push(std::mem::take(&mut cur_line));
                line_widths.push(cur_w);
                line_heights.push(cur_h);
                cur_w = 0;
                cur_h = 0;
            }
            if !cur_line.is_empty() {
                cur_w += sx;
            }
            cur_line.push((index, child, pref_w, cw));
            cur_w += cw;
            cur_h = cur_h.max(ch);
        }
        if !cur_line.is_empty() {
            lines.push(cur_line);
            line_widths.push(cur_w);
            line_heights.push(cur_h);
        }
        let mut cursor_y = 0;
        #[cfg(test)]
        let mut rects = Vec::new();
        if let Some(out) = out.as_deref_mut() {
            for (line_idx, line) in lines.iter().enumerate() {
                let mut cursor_x = 0;
                let cy = y + padding.top + cursor_y;
                for &(index, child, pref_w, cw) in line {
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    let cx = x + padding.left + cursor_x;
                    let _size =
                        self.place(child, link, pref_w, cx, cy, Stretch::default(), None, out);
                    #[cfg(test)]
                    rects.push((cx, cy, _size.width, _size.height));
                    cursor_x += cw + sx;
                }
                cursor_y += line_heights[line_idx] + sy;
            }
        } else {
            for &lh in &line_heights {
                cursor_y += lh + sy;
            }
        }
        let max_line_w = line_widths.into_iter().max().unwrap_or(0);
        let total_h = (cursor_y - sy).max(0);
        let size = Size {
            width: max_line_w + padding.horizontal(),
            height: total_h + padding.vertical(),
            rigid: lines.len() <= 1 && all_rigid && max_line_w <= inner,
            height_rigid: true,
        };
        #[cfg(test)]
        if out.is_some() {
            let floor = padding.horizontal() + 1;
            self.flow_frame(key, x, y, size, max_width, padding, rects, floor);
        }
        size
    }

    #[allow(clippy::too_many_arguments)]
    fn grid(
        &mut self,
        key: Key,
        columns: GridColumns,
        column_gap: i32,
        row_gap: i32,
        padding: Edges,
        children: &[Key],
        max_width: i32,
        x: i32,
        y: i32,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        let padding = padding.scale(self.dpi);
        let cg = self.dip(column_gap.clamp(0, 4096));
        let rg = self.dip(row_gap.clamp(0, 4096));
        let inner = (max_width - padding.horizontal()).max(1);
        let items: Vec<(usize, Key)> = children
            .iter()
            .copied()
            .enumerate()
            .filter(|&(_, child)| !matches!(self.source.item(child), Item::Skip))
            .collect();
        if items.is_empty() {
            let size = Size {
                width: padding.horizontal(),
                height: padding.vertical(),
                rigid: true,
                height_rigid: true,
            };
            #[cfg(test)]
            if out.is_some() {
                let floor = padding.horizontal();
                self.flow_frame(key, x, y, size, max_width, padding, Vec::new(), floor);
            }
            return size;
        }
        let cols = match columns {
            GridColumns::Fixed(count) => count.clamp(1, 64) as usize,
            GridColumns::AutoFill { min_width } => {
                let min_w = self.dip(min_width.clamp(1, 4096)).max(1);
                ((inner + cg) / (min_w + cg)).clamp(1, 64) as usize
            }
        };
        let total_gaps = cg.saturating_mul((cols as i32 - 1).max(0));
        let avail_tracks = (inner - total_gaps).max(cols as i32);
        let base_w = (avail_tracks / cols as i32).max(1);
        let rem = (avail_tracks - base_w * cols as i32).max(0);
        let mut col_w = Vec::with_capacity(cols);
        let mut col_x = Vec::with_capacity(cols);
        let mut cx = x + padding.left;
        for c in 0..cols {
            let w = base_w + i32::from((c as i32) < rem);
            col_x.push(cx);
            col_w.push(w);
            cx += w + cg;
        }
        let mut cursor_y = 0;
        #[cfg(test)]
        let mut rects = Vec::new();
        for row_items in items.chunks(cols) {
            let mut row_h = 0;
            for (c, &(_, child)) in row_items.iter().enumerate() {
                let h = self.measured(child, col_w[c], None).size.height;
                row_h = row_h.max(h);
            }
            if let Some(out) = out.as_deref_mut() {
                let cy = y + padding.top + cursor_y;
                for (c, &(index, child)) in row_items.iter().enumerate() {
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    let stretch = Stretch {
                        width: true,
                        min_height: row_h,
                    };
                    let _size = self.place(child, link, col_w[c], col_x[c], cy, stretch, None, out);
                    #[cfg(test)]
                    rects.push((col_x[c], cy, _size.width, _size.height));
                }
            }
            cursor_y += row_h + rg;
        }
        let total_h = (cursor_y - rg).max(0);
        let used_w = avail_tracks + total_gaps;
        let size = Size {
            width: used_w + padding.horizontal(),
            height: total_h + padding.vertical(),
            rigid: false,
            height_rigid: true,
        };
        #[cfg(test)]
        if out.is_some() {
            let floor = padding.horizontal() + total_gaps + cols as i32;
            self.flow_frame(key, x, y, size, max_width, padding, rects, floor);
        }
        size
    }

    #[allow(clippy::too_many_arguments)]
    fn split_pane(
        &mut self,
        key: Key,
        vertical: bool,
        primary_dip: i32,
        min_primary: i32,
        min_secondary: i32,
        height_spec: SizeSpec,
        primary: Option<Key>,
        secondary: Option<Key>,
        max_width: i32,
        avail_height: Option<i32>,
        x: i32,
        y: i32,
        force: bool,
        out: &mut Option<&mut Vec<Change>>,
    ) -> (Size, Parts, Option<(Placement, Option<Key>)>) {
        let bar = self.dip(6).max(4);
        let min_p = self.dip(min_primary.clamp(0, 4096));
        let min_s = self.dip(min_secondary.clamp(0, 4096));
        let clamp_primary = |desired: i32, total: i32| -> i32 {
            if min_p.saturating_add(min_s) <= total {
                desired.clamp(min_p, total - min_s)
            } else {
                let denom = (min_p.saturating_add(min_s)).max(1);
                ((i64::from(total) * i64::from(min_p.max(1))) / i64::from(denom))
                    .clamp(1, i64::from((total - 1).max(1))) as i32
            }
        };
        if !vertical {
            let total_w = (max_width - bar).max(2);
            let primary_w = clamp_primary(self.dip(primary_dip.clamp(0, 4096)), total_w);
            let secondary_w = (total_w - primary_w).max(1);
            let pane_avail_h = match height_spec {
                SizeSpec::Fixed(h) => Some(self.dip(h.clamp(0, 4096)).max(1)),
                SizeSpec::Fill => avail_height.map(|ah| ah.max(self.dip(48))),
                SizeSpec::Natural => None,
            };
            let p_size = primary.map_or(
                Size {
                    width: primary_w,
                    height: 0,
                    rigid: false,
                    height_rigid: true,
                },
                |c| self.measured(c, primary_w, pane_avail_h).size,
            );
            let s_size = secondary.map_or(
                Size {
                    width: secondary_w,
                    height: 0,
                    rigid: false,
                    height_rigid: true,
                },
                |c| self.measured(c, secondary_w, pane_avail_h).size,
            );
            let natural_h = p_size.height.max(s_size.height);
            let total_h = match height_spec {
                SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(1),
                SizeSpec::Fill => pane_avail_h.map_or(natural_h, |ah| ah.max(natural_h)),
                SizeSpec::Natural => natural_h,
            }
            .max(1);
            let pane_stretch = Stretch {
                width: true,
                min_height: 0,
            };
            if let (Some(c), Some(out)) = (primary, out.as_deref_mut()) {
                let link = Link {
                    parent: Some(key),
                    index: 0,
                };
                self.place(c, link, primary_w, x, y, pane_stretch, Some(total_h), out);
            }
            let own = out.as_deref_mut().map(|out| {
                let placement = Placement {
                    key,
                    x: x + primary_w,
                    y,
                    width: bar,
                    height: total_h,
                    label_height: 0,
                    detail_height: 0,
                    chooser_width: 0,
                    chooser_height: 0,
                    content_width: total_w,
                    content_height: total_h,
                };
                self.emit(key, placement, force, out)
            });
            if let (Some(c), Some(out)) = (secondary, out.as_deref_mut()) {
                let link = Link {
                    parent: Some(key),
                    index: 1,
                };
                self.place(
                    c,
                    link,
                    secondary_w,
                    x + primary_w + bar,
                    y,
                    pane_stretch,
                    Some(total_h),
                    out,
                );
            }
            let height_rigid = match height_spec {
                SizeSpec::Fill => false,
                SizeSpec::Fixed(_) => true,
                SizeSpec::Natural => p_size.height_rigid && s_size.height_rigid,
            };
            (
                Size {
                    width: max_width,
                    height: total_h,
                    rigid: false,
                    height_rigid,
                },
                Parts {
                    content_width: total_w,
                    content_height: total_h,
                    ..Parts::default()
                },
                own,
            )
        } else {
            let desired_p = self.dip(primary_dip.clamp(0, 4096));
            let pane_total_h = match height_spec {
                SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(bar + 2),
                SizeSpec::Fill => avail_height
                    .map(|ah| ah.max(bar + self.dip(48)))
                    .unwrap_or_else(|| desired_p.max(min_p) + bar + min_s.max(self.dip(120))),
                SizeSpec::Natural => {
                    let s_nat =
                        secondary.map_or(min_s, |c| self.measured(c, max_width, None).size.height);
                    desired_p.max(min_p) + bar + s_nat.max(min_s)
                }
            };
            let total_h = (pane_total_h - bar).max(2);
            let primary_h = clamp_primary(desired_p, total_h);
            let secondary_h = (total_h - primary_h).max(1);
            let pane_stretch = Stretch {
                width: true,
                min_height: 0,
            };
            if let (Some(c), Some(out)) = (primary, out.as_deref_mut()) {
                let link = Link {
                    parent: Some(key),
                    index: 0,
                };
                self.place(c, link, max_width, x, y, pane_stretch, Some(primary_h), out);
            }
            let own = out.as_deref_mut().map(|out| {
                let placement = Placement {
                    key,
                    x,
                    y: y + primary_h,
                    width: max_width,
                    height: bar,
                    label_height: 0,
                    detail_height: 0,
                    chooser_width: 0,
                    chooser_height: 0,
                    content_width: max_width,
                    content_height: total_h,
                };
                self.emit(key, placement, force, out)
            });
            if let (Some(c), Some(out)) = (secondary, out.as_deref_mut()) {
                let link = Link {
                    parent: Some(key),
                    index: 1,
                };
                self.place(
                    c,
                    link,
                    max_width,
                    x,
                    y + primary_h + bar,
                    pane_stretch,
                    Some(secondary_h),
                    out,
                );
            }
            (
                Size {
                    width: max_width,
                    height: total_h + bar,
                    rigid: false,
                    height_rigid: !matches!(height_spec, SizeSpec::Fill),
                },
                Parts {
                    content_width: max_width,
                    content_height: total_h,
                    ..Parts::default()
                },
                own,
            )
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn row(
        &mut self,
        key: Key,
        children: &[(usize, Key)],
        inner: i32,
        padding: Edges,
        spacing: i32,
        align: Align,
        justify: Justify,
        x: i32,
        y: i32,
        max_width: i32,
        breakpoint: i32,
        avail_height: Option<i32>,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        #[derive(Clone, Copy)]
        enum RowKind {
            Fixed,
            ControlFlex { weight: u32, wrapper: bool },
            Spacer,
        }

        let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
        let raw_room = inner - spacing.saturating_mul((count - 1).max(0));
        // Place fixed-size controls before distributing the leftover
        // width to flex controls and flexible spacers.
        let mut has_vdivider = false;
        let mut has_vfill = false;
        let mut kinds: Vec<RowKind> = children
            .iter()
            .map(|&(_, child)| {
                let item = self.source.item(child);
                if matches!(
                    item,
                    Item::Leaf(Leaf {
                        natural: Natural::Divider { vertical: true },
                        ..
                    })
                ) {
                    has_vdivider = true;
                }
                if avail_height.is_some() && self.wants_vfill_in_row(child) {
                    has_vfill = true;
                }
                if matches!(item, Item::Spacer) {
                    RowKind::Spacer
                } else {
                    let weight = self.hflex_weight(child);
                    if weight > 0 {
                        RowKind::ControlFlex {
                            weight,
                            wrapper: matches!(item, Item::Flex { .. }),
                        }
                    } else {
                        RowKind::Fixed
                    }
                }
            })
            .collect();
        let row_avail_h = if has_vfill {
            avail_height.map(|ah| (ah - padding.vertical()).max(0))
        } else {
            None
        };
        let mut rigid = justify == Justify::Start || children.is_empty();
        let mut height_rigid = row_avail_h.is_none();
        let mut preferred = Vec::with_capacity(children.len());
        for (&(_, child), kind) in children.iter().zip(kinds.iter_mut()) {
            // Stretched controls and spacers take leftover width, so
            // their own preferred width is never used.
            if !matches!(kind, RowKind::Fixed) {
                preferred.push(0);
                continue;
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
                preferred.push(width.clamp(1, inner));
                continue;
            }
            let child_ah = if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                row_avail_h
            } else {
                None
            };
            let size = self.measured(child, inner, child_ah).size;
            rigid &= size.rigid;
            // A container that takes every width it is given, such as a
            // column of texts or a row around a stretched field, has no
            // width of its own to reserve. Reserving the whole row for it
            // stacked the row whenever it had a sibling, so it shares the
            // leftover width like a flex control instead. Fill-width leaf
            // controls keep needing ill to share a row.
            if !size.rigid
                && size.width >= inner
                && !matches!(self.source.item(child), Item::Leaf(_))
                && self.fills(child, child_ah)
            {
                *kind = RowKind::ControlFlex {
                    weight: 1,
                    wrapper: false,
                };
                preferred.push(0);
                continue;
            }
            preferred.push(size.width);
        }
        let spacer_count = kinds
            .iter()
            .filter(|kind| matches!(kind, RowKind::Spacer))
            .count() as i32;
        let control_flex_count = kinds
            .iter()
            .filter(|kind| matches!(kind, RowKind::ControlFlex { .. }))
            .count() as i32;
        let total_flex_count = spacer_count + control_flex_count;
        rigid &= total_flex_count == 0;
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
                key,
                children,
                inner,
                padding,
                spacing,
                align,
                justify,
                x,
                y,
                max_width,
                avail_height,
                out,
            );
            return Size {
                rigid: false,
                ..size
            };
        }
        let leftover = (raw_room - fixed).max(0);
        let flex_widths = distribute_flex_widths(&kinds, leftover, min_control, |k| match k {
            RowKind::Fixed => None,
            RowKind::ControlFlex { weight, .. } => Some((weight, true)),
            RowKind::Spacer => Some((1, false)),
        });
        let mut room = raw_room;
        let mut width = 0;
        let mut height = 0;
        #[cfg(test)]
        let mut rects = Vec::new();
        let fast_single_pass = align == Align::Start
            && (justify == Justify::Start || total_flex_count > 0 || children.is_empty())
            && !has_vdivider;
        if fast_single_pass {
            for (((&(index, child), preferred), kind), flex_w) in
                children.iter().zip(preferred).zip(kinds).zip(flex_widths)
            {
                let cx = x + padding.left + width;
                let link = Link {
                    parent: Some(key),
                    index,
                };
                let (used, child_height) = match kind {
                    RowKind::Spacer => {
                        let used = flex_w.min(room);
                        if let Some(out) = out.as_deref_mut() {
                            self.place(
                                child,
                                link,
                                0,
                                cx,
                                y + padding.top,
                                Stretch::default(),
                                None,
                                out,
                            );
                        }
                        (used, 0)
                    }
                    RowKind::ControlFlex { .. } | RowKind::Fixed => {
                        let available = if matches!(kind, RowKind::ControlFlex { .. }) {
                            flex_w
                        } else {
                            preferred
                        }
                        .min(room)
                        .max(1);
                        let child_stretch = Stretch {
                            width: matches!(kind, RowKind::ControlFlex { wrapper: true, .. }),
                            min_height: 0,
                        };
                        let child_ah = if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                            row_avail_h
                        } else {
                            None
                        };
                        let size = self.child(
                            child,
                            link,
                            available,
                            cx,
                            y + padding.top,
                            child_stretch,
                            child_ah,
                            out,
                        );
                        height_rigid &= size.height_rigid;
                        let used = if matches!(kind, RowKind::ControlFlex { wrapper: true, .. }) {
                            available
                        } else {
                            size.width
                        };
                        (used, size.height)
                    }
                };
                #[cfg(test)]
                rects.push((cx, y + padding.top, used, child_height));
                width += used + spacing;
                room = (room - used).max(0);
                height = i32::max(height, child_height);
            }
            width = (width - spacing).max(0);
        } else {
            let mut entries = Vec::with_capacity(children.len());
            for (((&(index, child), preferred), kind), flex_w) in
                children.iter().zip(preferred).zip(kinds).zip(flex_widths)
            {
                let (available, used, child_height, child_ah) = match kind {
                    RowKind::Spacer => {
                        let used = flex_w.min(room);
                        (0, used, 0, None)
                    }
                    RowKind::ControlFlex { wrapper, .. } => {
                        let available = flex_w.min(room).max(1);
                        let child_ah = if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                            row_avail_h
                        } else {
                            None
                        };
                        let size = self.measured(child, available, child_ah).size;
                        height_rigid &= size.height_rigid;
                        let used = if wrapper { available } else { size.width };
                        (available, used, size.height, child_ah)
                    }
                    RowKind::Fixed => {
                        let available = preferred.min(room).max(1);
                        let child_ah = if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                            row_avail_h
                        } else {
                            None
                        };
                        let size = self.measured(child, available, child_ah).size;
                        height_rigid &= size.height_rigid;
                        (available, size.width, size.height, child_ah)
                    }
                };
                entries.push((index, child, kind, available, used, child_height, child_ah));
                width += used + spacing;
                room = (room - used).max(0);
                height = i32::max(height, child_height);
            }
            let used_total = (width - spacing).max(0);
            let apply_justify = total_flex_count == 0 && !entries.is_empty();
            let extra = if apply_justify {
                (inner - used_total).max(0)
            } else {
                0
            };
            let (start_off, gap, gap_rem) = if apply_justify {
                justify_offsets(justify, entries.len(), spacing, extra)
            } else {
                (0, spacing, 0)
            };
            let mut cursor_x = start_off;
            if let Some(out) = out.as_deref_mut() {
                for (pos, (index, child, kind, available, used, child_height, child_ah)) in
                    entries.into_iter().enumerate()
                {
                    let cx = x + padding.left + cursor_x;
                    let is_vdiv = matches!(
                        self.source.item(child),
                        Item::Leaf(Leaf {
                            natural: Natural::Divider { vertical: true },
                            ..
                        })
                    );
                    let cy = if is_vdiv {
                        y + padding.top
                    } else {
                        match align {
                            Align::Start | Align::Stretch => y + padding.top,
                            Align::Center => y + padding.top + (height - child_height).max(0) / 2,
                            Align::End => y + padding.top + (height - child_height).max(0),
                        }
                    };
                    let stretch = Stretch {
                        width: matches!(kind, RowKind::ControlFlex { wrapper: true, .. }),
                        min_height: if align == Align::Stretch || is_vdiv {
                            height
                        } else {
                            0
                        },
                    };
                    let link = Link {
                        parent: Some(key),
                        index,
                    };
                    let placed_height = match kind {
                        RowKind::Spacer => {
                            self.place(child, link, 0, cx, cy, Stretch::default(), None, out);
                            0
                        }
                        RowKind::ControlFlex { .. } | RowKind::Fixed => {
                            self.place(child, link, available, cx, cy, stretch, child_ah, out)
                                .height
                        }
                    };
                    #[cfg(test)]
                    rects.push((cx, cy, used, placed_height));
                    let _ = placed_height;
                    cursor_x += used + gap + i32::from((pos as i32) < gap_rem);
                }
            }
            width = if apply_justify && justify != Justify::Start {
                used_total.max(inner)
            } else {
                used_total
            };
        }
        let size = Size {
            width: width + padding.horizontal(),
            height: height.saturating_add(padding.vertical()),
            rigid: rigid && width + padding.horizontal() >= breakpoint,
            height_rigid,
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
                justify,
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
        padding: Edges,
        spacing: i32,
        align: Align,
        justify: Justify,
        x: i32,
        y: i32,
        max_width: i32,
        avail_height: Option<i32>,
        out: &mut Option<&mut Vec<Change>>,
    ) -> Size {
        let _ = (key, max_width);
        let mut width = 0;
        let mut height: i32 = 0;
        let mut rigid = align == Align::Start || children.is_empty();
        #[cfg(test)]
        let mut rects = Vec::new();

        let inner_h = avail_height.map(|ah| (ah - padding.vertical()).max(0));
        let vweights: Vec<u32> = if inner_h.is_some() {
            children
                .iter()
                .map(|&(_, child)| self.vflex_weight(child))
                .collect()
        } else {
            Vec::new()
        };
        let total_vweight: u32 = vweights.iter().copied().sum();

        if let Some(inner_h) = inner_h
            && total_vweight > 0
        {
            let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
            let gaps = spacing.saturating_mul((count - 1).max(0));
            let mut fixed_h: i32 = 0;
            for (&(_, child), &w) in children.iter().zip(&vweights) {
                if w == 0 {
                    let measured = self.measured(child, inner, None).size;
                    fixed_h = fixed_h.saturating_add(measured.height);
                }
            }
            let leftover_h = (inner_h - fixed_h - gaps).max(0);
            let spacers: Vec<bool> = children
                .iter()
                .map(|&(_, child)| matches!(self.source.item(child), Item::Spacer))
                .collect();
            let shares = share_heights(leftover_h, &vweights, &spacers, |index, share| {
                self.measured(children[index].1, inner, Some(share))
                    .size
                    .height
            });
            for (position, (&(index, child), &w)) in children.iter().zip(&vweights).enumerate() {
                let cy = y + padding.top + height;
                let link = Link {
                    parent: Some(key),
                    index,
                };
                if spacers[position] {
                    let sh = shares[position];
                    if let Some(out) = out.as_deref_mut() {
                        self.place(
                            child,
                            link,
                            0,
                            x + padding.left,
                            cy,
                            Stretch::default(),
                            None,
                            out,
                        );
                    }
                    #[cfg(test)]
                    rects.push((x + padding.left, cy, 0, sh));
                    height = height.saturating_add(sh + spacing);
                    continue;
                }
                let child_ah = (w > 0).then_some(shares[position]);
                let stretch = Stretch {
                    width: align == Align::Stretch,
                    min_height: 0,
                };
                let cx = match align {
                    Align::Start | Align::Stretch => x + padding.left,
                    Align::Center => {
                        let child_w = self.measured(child, inner, child_ah).size.width;
                        x + padding.left + (inner - child_w).max(0) / 2
                    }
                    Align::End => {
                        let child_w = self.measured(child, inner, child_ah).size.width;
                        x + padding.left + (inner - child_w).max(0)
                    }
                };
                let size = self.child(child, link, inner, cx, cy, stretch, child_ah, out);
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
                width: content_width + padding.horizontal(),
                height: (height - spacing).max(0).saturating_add(padding.vertical()),
                rigid,
                height_rigid: false,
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
                    justify,
                    spacing,
                    rects,
                );
            }
            return size;
        }

        if let Some(inner_h) = inner_h
            && justify != Justify::Start
            && !children.is_empty()
        {
            let mut entries = Vec::with_capacity(children.len());
            let mut used_h: i32 = 0;
            for &(index, child) in children {
                let measured = self.measured(child, inner, None).size;
                entries.push((index, child, measured));
                used_h = used_h.saturating_add(measured.height + spacing);
                width = i32::max(width, measured.width);
                rigid &= measured.rigid;
            }
            used_h = (used_h - spacing).max(0);
            let extra = (inner_h - used_h).max(0);
            let (start_off, gap, gap_rem) = justify_offsets(justify, entries.len(), spacing, extra);
            let mut cursor_y = start_off;
            for (pos, (index, child, measured)) in entries.into_iter().enumerate() {
                let cy = y + padding.top + cursor_y;
                let link = Link {
                    parent: Some(key),
                    index,
                };
                let stretch = Stretch {
                    width: align == Align::Stretch,
                    min_height: 0,
                };
                let cx = match align {
                    Align::Start | Align::Stretch => x + padding.left,
                    Align::Center => x + padding.left + (inner - measured.width).max(0) / 2,
                    Align::End => x + padding.left + (inner - measured.width).max(0),
                };
                let size = self.child(child, link, inner, cx, cy, stretch, None, out);
                #[cfg(test)]
                rects.push((cx, cy, size.width, size.height));
                cursor_y += size.height + gap + i32::from((pos as i32) < gap_rem);
            }
            let content_width = if align != Align::Start {
                width.max(inner)
            } else {
                width
            };
            let size = Size {
                width: content_width + padding.horizontal(),
                height: used_h.max(inner_h).saturating_add(padding.vertical()),
                rigid,
                height_rigid: false,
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
                    justify,
                    spacing,
                    rects,
                );
            }
            return size;
        }

        let mut height_rigid = true;
        for &(index, child) in children {
            let cy = y + padding.top + height;
            let link = Link {
                parent: Some(key),
                index,
            };
            let stretch = Stretch {
                width: align == Align::Stretch,
                min_height: 0,
            };
            let cx = match align {
                Align::Start | Align::Stretch => x + padding.left,
                Align::Center => {
                    let child_w = self.measured(child, inner, None).size.width;
                    x + padding.left + (inner - child_w).max(0) / 2
                }
                Align::End => {
                    let child_w = self.measured(child, inner, None).size.width;
                    x + padding.left + (inner - child_w).max(0)
                }
            };
            let size = self.child(child, link, inner, cx, cy, stretch, None, out);
            #[cfg(test)]
            rects.push((cx, cy, size.width, size.height));
            height = height.saturating_add(size.height + spacing);
            width = i32::max(width, size.width);
            rigid &= size.rigid;
            height_rigid &= size.height_rigid;
        }
        let content_width = if !children.is_empty() && align != Align::Start {
            width.max(inner)
        } else {
            width
        };
        let size = Size {
            width: content_width + padding.horizontal(),
            height: (height - spacing).max(0).saturating_add(padding.vertical()),
            rigid,
            height_rigid,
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
                justify,
                spacing,
                rects,
            );
        }
        size
    }

    /// Whether `key` takes every width it is given: laid out at a width
    /// wider than any window, it is that wide. A control clamped to a
    /// narrow row is not; it stays at its natural width there.
    fn fills(&mut self, key: Key, avail_height: Option<i32>) -> bool {
        self.measured(key, FILL_PROBE, avail_height).size.width >= FILL_PROBE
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

    fn leaf(
        &mut self,
        key: Key,
        leaf: &Leaf<'_>,
        max_width: i32,
        avail_height: Option<i32>,
    ) -> (Size, Parts) {
        let font = leaf.font;
        let label = leaf.label.as_deref();
        // A fill-height control shares the available height with its
        // label, so it needs the label's height before its own. Only
        // controls as wide as `max_width` fill a height, so this label
        // height at `max_width` is also its final one.
        let fill_label_height =
            avail_height.map(|_| self.label_height(key, font, label, max_width));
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
                    height_rigid: true,
                },
                Parts {
                    label_height: 0,
                    detail_height: trailing,
                    chooser_width: action_w,
                    chooser_height: 0,
                    content_width: 0,
                    content_height: 0,
                },
            );
        }
        let control_avail_h = avail_height.map(|ah| (ah - fill_label_height.unwrap_or(0)).max(0));
        let (width, height, fixed, height_rigid) =
            self.natural(key, leaf, max_width, detail_height, control_avail_h);
        // The label sits above the control at the control's width, so it
        // wraps there. Wrapped at a wider `max_width`, a label over a
        // narrower control got too few lines and was clipped.
        let label_height = match fill_label_height {
            Some(height) if width == max_width => height,
            _ => self.label_height(key, font, label, width),
        };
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
                height_rigid,
            },
            Parts {
                label_height,
                detail_height: detail_height + note_height,
                chooser_width,
                chooser_height,
                content_width: 0,
                content_height: 0,
            },
        )
    }

    /// The control's own size, whether its width is its natural width
    /// rather than the maximum, and whether its height is independent of `avail_height`.
    fn natural(
        &mut self,
        key: Key,
        leaf: &Leaf<'_>,
        max_width: i32,
        detail_height: i32,
        avail_height: Option<i32>,
    ) -> (i32, i32, bool, bool) {
        let font = leaf.font;
        let dpi = self.dpi;
        let dip = |value| scale(dpi, value);
        let caption = TextId::new(key, Slot::Caption);
        let single_line = |measure: &mut M| dip(30).max(measure.line_height(font) + dip(10));
        let m = &mut *self.measure;
        let mut height_rigid = true;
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
            Natural::RangeSlider { has_bins } => {
                (max_width, dip(if has_bins { 64 } else { 32 }), false)
            }
            Natural::Progress { steady, height } => (
                max_width,
                if steady { 0 } else { dip(height.max(1)) },
                false,
            ),
            Natural::ListBox { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => {
                        let row_height = m.list_row_height(key).unwrap_or(dip(20));
                        rows.clamp(1, 20) * row_height + dip(4)
                    }
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => {
                        height_rigid = false;
                        match avail_height {
                            Some(ah) => ah.max(dip(44)),
                            None => {
                                let row_height = m.list_row_height(key).unwrap_or(dip(20));
                                rows.clamp(1, 20) * row_height + dip(4)
                            }
                        }
                    }
                };
                (max_width, h, false)
            }
            Natural::Radio { choices } => {
                (max_width, detail_height * (choices + 1) + dip(8), false)
            }
            Natural::TextArea { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => m.line_height(font) * rows.clamp(1, 100) + dip(8),
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => {
                        height_rigid = false;
                        match avail_height {
                            Some(ah) => ah.max(dip(44)),
                            None => m.line_height(font) * rows.clamp(1, 100) + dip(8),
                        }
                    }
                };
                (max_width, h, false)
            }
            Natural::Toolbar => (max_width, m.toolbar_height(key, max_width, dpi), false),
            Natural::Report { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => m.report_height(key, rows, dpi) + detail_height,
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1) + detail_height,
                    HeightSpec::Fill => {
                        height_rigid = false;
                        match avail_height {
                            Some(ah) => ah.max(dip(48) + detail_height),
                            None => m.report_height(key, rows, dpi) + detail_height,
                        }
                    }
                };
                (max_width, h, false)
            }
            Natural::Tree { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => {
                        m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4)
                    }
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => {
                        height_rigid = false;
                        match avail_height {
                            Some(ah) => ah.max(dip(44)),
                            None => {
                                m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4)
                            }
                        }
                    }
                };
                (max_width, h, false)
            }
            Natural::Fixed {
                width: Some(width),
                height,
            } => (dip(width).max(1), dip(height).max(1), true),
            Natural::Fixed {
                width: None,
                height,
            } => (max_width, dip(height).max(1), false),
            Natural::Divider { vertical: false } => (max_width, 1, false),
            Natural::Divider { vertical: true } => (1, dip(16).max(1), true),
            Natural::Container => unreachable!("containers lay out their content separately"),
        };
        (
            width.min(max_width),
            height,
            fixed && width <= max_width,
            height_rigid,
        )
    }
}

fn justify_offsets(justify: Justify, count: usize, spacing: i32, leftover: i32) -> (i32, i32, i32) {
    match justify {
        Justify::Start => (0, spacing, 0),
        Justify::Center => (leftover / 2, spacing, 0),
        Justify::End => (leftover, spacing, 0),
        Justify::SpaceBetween => {
            if count <= 1 {
                (0, spacing, 0)
            } else {
                let gaps = (count - 1) as i32;
                (0, spacing + leftover / gaps, leftover % gaps)
            }
        }
    }
}

/// Share a column's `leftover` height among its children by `weights`.
/// A child that is taller at its share than the share, because its
/// content cannot shrink that far, keeps its own height, and the rest is
/// shared again among the others. So the shares add up to `leftover`
/// whenever the children fit in it, and a column given a height takes
/// exactly that height rather than overflowing it while room is left.
/// Spacers have no height of their own and always take their share.
/// When nothing overflows, each share is `leftover * weight / total`.
pub(crate) fn share_heights(
    leftover: i32,
    weights: &[u32],
    spacers: &[bool],
    mut height_at: impl FnMut(usize, i32) -> i32,
) -> Vec<i32> {
    let mut shares = vec![0; weights.len()];
    let mut frozen = vec![false; weights.len()];
    loop {
        let free: Vec<usize> = (0..weights.len())
            .filter(|&index| weights[index] > 0 && !frozen[index])
            .collect();
        let weight: i64 = free.iter().map(|&index| i64::from(weights[index])).sum();
        if weight == 0 {
            return shares;
        }
        let taken: i32 = (0..weights.len())
            .filter(|&index| frozen[index])
            .map(|index| shares[index])
            .fold(0, i32::saturating_add);
        let room = i64::from((leftover - taken).max(0));
        let mut froze = false;
        for &index in &free {
            shares[index] = (room * i64::from(weights[index]) / weight) as i32;
            if !spacers[index] {
                let height = height_at(index, shares[index]);
                if height > shares[index] {
                    shares[index] = height;
                    frozen[index] = true;
                    froze = true;
                }
            }
        }
        if !froze {
            return shares;
        }
    }
}

/// Distribute `leftover` width across row flex controls and spacers, preserving
/// exact equal division when all weights are 1 and honoring `min_control` for
/// weighted flex controls.
fn distribute_flex_widths<K: Copy>(
    kinds: &[K],
    leftover: i32,
    min_control: i32,
    classify: impl Fn(K) -> Option<(u32, bool)>,
) -> Vec<i32> {
    let mut result = vec![0; kinds.len()];
    let mut spacer_count = 0i32;
    let mut control_count = 0i32;
    let mut uniform_weights = true;
    for &k in kinds {
        if let Some((w, is_control)) = classify(k) {
            if w != 1 {
                uniform_weights = false;
            }
            if is_control {
                control_count += 1;
            } else {
                spacer_count += 1;
            }
        }
    }
    let total_flex_count = spacer_count + control_count;
    if total_flex_count == 0 {
        return result;
    }
    if uniform_weights {
        let (control_w, spacer_w) = if spacer_count == 0 {
            ((leftover / control_count).max(min_control), 0)
        } else if control_count == 0 {
            (0, leftover / spacer_count)
        } else {
            let equal = leftover / total_flex_count;
            if equal >= min_control {
                (equal, equal)
            } else {
                (
                    min_control,
                    (leftover - control_count * min_control).max(0) / spacer_count,
                )
            }
        };
        for (slot, &k) in result.iter_mut().zip(kinds) {
            if let Some((_, is_control)) = classify(k) {
                *slot = if is_control { control_w } else { spacer_w };
            }
        }
        return result;
    }
    let mut locked = vec![false; kinds.len()];
    let mut remaining = leftover;
    loop {
        let mut weight_sum = 0u64;
        for (i, &k) in kinds.iter().enumerate() {
            if !locked[i]
                && let Some((w, _)) = classify(k)
            {
                weight_sum += u64::from(w.max(1));
            }
        }
        if weight_sum == 0 {
            break;
        }
        let mut clamped_any = false;
        for (i, &k) in kinds.iter().enumerate() {
            if !locked[i]
                && let Some((w, true)) = classify(k)
            {
                let share = (i64::from(remaining) * i64::from(w.max(1)) / weight_sum as i64) as i32;
                if share < min_control {
                    result[i] = min_control;
                    locked[i] = true;
                    remaining = (remaining - min_control).max(0);
                    clamped_any = true;
                }
            }
        }
        if !clamped_any {
            for (i, &k) in kinds.iter().enumerate() {
                if !locked[i]
                    && let Some((w, _)) = classify(k)
                {
                    result[i] =
                        (i64::from(remaining) * i64::from(w.max(1)) / weight_sum as i64) as i32;
                }
            }
            break;
        }
    }
    result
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

    fn scrollbar_width(&mut self, dpi: u32) -> i32 {
        self.inner.scrollbar_width(dpi)
    }

    fn scrollbar_height(&mut self, dpi: u32) -> i32 {
        self.inner.scrollbar_height(dpi)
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
    padding: Edges,
    mode: Mode,
    align: Align,
    justify: Justify,
    spacing: i32,
    children: Vec<(i32, i32, i32, i32)>,
    /// The least width the container takes whatever its content: its
    /// padding and a pixel for content, and a grid's gaps and a pixel per
    /// track. Given less, it overflows its maximum.
    floor: i32,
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
        padding: Edges,
        mode: Mode,
        align: Align,
        justify: Justify,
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
            justify,
            spacing,
            children,
            floor: padding.horizontal() + 1,
        });
    }

    /// A wrap's or grid's frame: its children sit in its content box,
    /// spaced by lines or tracks rather than one spacing, and it takes at
    /// least `floor` whatever its content.
    #[allow(clippy::too_many_arguments)]
    fn flow_frame(
        &mut self,
        key: Key,
        x: i32,
        y: i32,
        size: Size,
        max_width: i32,
        padding: Edges,
        children: Vec<(i32, i32, i32, i32)>,
        floor: i32,
    ) {
        self.frame(
            key,
            x,
            y,
            size,
            max_width,
            padding,
            Mode::Single,
            Align::Start,
            Justify::Start,
            0,
            children,
        );
        if let Some(frame) = self.frames.last_mut() {
            frame.floor = floor;
        }
    }
}

#[cfg(test)]
mod reference;
#[cfg(test)]
mod tests;
