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
    /// Images and shader views.
    Fixed {
        width: i32,
        height: i32,
    },
    /// A container with nothing to contain, such as tabs without a page.
    Container,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Detail {
    None,
    /// A radio group's rows.
    Radio,
    /// A data grid's status line.
    Grid(String),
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
    /// A panel around its first child. `padding` is in DIPs.
    Panel {
        padding: i32,
        fill: bool,
        child: Option<Key>,
    },
    /// A file drop target's frame around its children.
    DropTarget {
        font: Font,
        children: &'a [Key],
    },
    /// A tab strip above its page.
    Tabs {
        font: Font,
        label: Option<Cow<'a, str>>,
        panel: Key,
    },
    Leaf(Leaf<'a>),
    /// A row (`ui-hstack`) or column of children. Numbers are in DIPs;
    /// below `stack_below` a row stacks as a column.
    Stack {
        row: bool,
        padding: i32,
        spacing: i32,
        stack_below: i32,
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

/// Measurements kept across layouts, so a layout after a small change
/// measures only what changed. A measurement depends on its node's item,
/// its subtree's items and the measurer, so the owner must `invalidate` a
/// node whose item changed and every ancestor of it, and `clear` the memo
/// when the font, DPI or anything else every node reads changes. `sweep`
/// drops what the last layout did not use, such as removed nodes.
#[derive(Default)]
pub(crate) struct Memo {
    entries: HashMap<Key, Vec<Measured>>,
    generation: u64,
}

impl Memo {
    pub(crate) fn invalidate(&mut self, key: Key) {
        self.entries.remove(&key);
    }

    pub(crate) fn clear(&mut self) {
        self.entries.clear();
    }

    /// Drop the measurements the last layout did not use.
    pub(crate) fn sweep(&mut self) {
        let generation = self.generation;
        self.entries.retain(|_, entries| {
            entries.retain(|entry| entry.used == generation);
            !entries.is_empty()
        });
    }
}

/// One layout of one tree. Reuse it for several widths of the same tree,
/// as the scrollbar loop in `arrange` does, to share measurements.
pub(crate) struct Layout<'a, S, M> {
    source: &'a S,
    measure: &'a mut M,
    dpi: u32,
    memo: Memo,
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
            #[cfg(test)]
            frames: Vec::new(),
        }
    }

    /// The measurements this layout made and used, for the next one.
    pub(crate) fn into_memo(self) -> Memo {
        self.memo
    }

    /// Place `root` at the origin within `max_width`, appending to `out` in
    /// tab order. Returns the content's size.
    pub(crate) fn place_root(
        &mut self,
        root: Key,
        max_width: i32,
        out: &mut Vec<Placement>,
    ) -> (i32, i32) {
        let size = self.place(root, max_width, 0, 0, out);
        (size.width, size.height)
    }

    /// The size `root` takes within `max_width`, placing nothing.
    pub(crate) fn measure_root(&mut self, root: Key, max_width: i32) -> (i32, i32) {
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
        self.memo.entries.entry(key).or_default().push(entry);
        entry
    }

    fn measured(&mut self, key: Key, max_width: i32) -> Measured {
        if let Some(hit) = self.lookup(key, max_width) {
            return hit;
        }
        let item = self.source.item(key);
        let (size, parts) = self.eval(key, &item, max_width, None);
        self.remember(key, max_width, size, parts)
    }

    fn place(
        &mut self,
        key: Key,
        max_width: i32,
        x: i32,
        y: i32,
        out: &mut Vec<Placement>,
    ) -> Size {
        let item = self.source.item(key);
        if matches!(item, Item::Leaf(_) | Item::Skip) {
            let measured = self.measured(key, max_width);
            if matches!(item, Item::Leaf(_)) {
                let parts = measured.parts;
                out.push(Placement {
                    key,
                    x,
                    y,
                    width: measured.size.width,
                    height: measured.size.height,
                    label_height: parts.label_height,
                    detail_height: parts.detail_height,
                    chooser_width: parts.chooser_width,
                    chooser_height: parts.chooser_height,
                });
            }
            return measured.size;
        }
        let (size, parts) = self.eval(key, &item, max_width, Some((x, y, out)));
        if self.lookup(key, max_width).is_none() {
            self.remember(key, max_width, size, parts);
        }
        size
    }

    /// Size a child, placing it too when `at` is given.
    fn child(
        &mut self,
        key: Key,
        max_width: i32,
        x: i32,
        y: i32,
        out: &mut Option<&mut Vec<Placement>>,
    ) -> Size {
        match out {
            Some(out) => self.place(key, max_width, x, y, out),
            None => self.measured(key, max_width).size,
        }
    }

    /// Lay out one node. With `at`, also place it and its subtree.
    fn eval(
        &mut self,
        key: Key,
        item: &Item<'_>,
        max_width: i32,
        at: Option<(i32, i32, &mut Vec<Placement>)>,
    ) -> (Size, Parts) {
        crate::work::count(crate::work::Op::LayoutVisit);
        let (x, y, mut out) = match at {
            Some((x, y, out)) => (x, y, Some(out)),
            None => (0, 0, None),
        };
        let none = Parts::default();
        match item {
            Item::Skip => (
                Size {
                    width: 0,
                    height: 0,
                    rigid: true,
                },
                none,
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
                    |child| self.child(child, inner, x + padding, y + padding, &mut out),
                );
                let natural = content.width + padding * 2;
                let width = if fill {
                    max_width
                } else {
                    natural.min(max_width)
                };
                let height = content.height + padding * 2;
                let size = Size {
                    width,
                    height,
                    rigid: content.rigid && !fill && natural <= max_width,
                };
                if let Some(out) = out {
                    #[cfg(test)]
                    self.frame(
                        key,
                        x,
                        y,
                        size,
                        max_width,
                        padding,
                        Mode::Single,
                        0,
                        vec![(x + padding, y + padding, content.width, content.height)],
                    );
                    out.push(Placement {
                        key,
                        x,
                        y,
                        width,
                        height,
                        label_height: 0,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    });
                }
                (size, none)
            }
            &Item::DropTarget { font, children } => {
                let inset = self.dip(12);
                let header = self
                    .dip(24)
                    .max(self.measure.line_height(font) + self.dip(6));
                let inner = (max_width - inset * 2).max(1);
                let mut height = header;
                for &child in children {
                    height += self
                        .child(child, inner, x + inset, y + height, &mut out)
                        .height;
                }
                height += inset;
                if let Some(out) = out {
                    out.push(Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height,
                        label_height: 0,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    });
                }
                (
                    Size {
                        width: max_width,
                        height,
                        rigid: false,
                    },
                    none,
                )
            }
            Item::Tabs { font, label, panel } => {
                let (font, panel) = (*font, *panel);
                let (left, top, right) = self.measure.tab_page(key, max_width, self.dip(256));
                let label_height = self.label_height(key, font, label.as_deref(), max_width);
                let header = top.max(self.measure.line_height(font) + self.dip(5));
                let inset = self.dip(8);
                if let Some(out) = out.as_deref_mut() {
                    out.push(Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height: label_height + header,
                        label_height,
                        detail_height: 0,
                        chooser_width: 0,
                        chooser_height: 0,
                    });
                }
                let page_width = (right - left - inset * 2).max(1);
                let page = self.child(
                    panel,
                    page_width,
                    x + left + inset,
                    y + label_height + header + inset,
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
                )
            }
            Item::Leaf(leaf) => self.leaf(key, leaf, max_width),
            &Item::Stack {
                row,
                padding,
                spacing,
                stack_below,
                children,
            } => {
                let padding = self.dip(padding.clamp(0, 4096));
                let spacing = self.dip(spacing.clamp(0, 4096));
                let inner = (max_width - padding * 2).max(1);
                let children: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&child| !matches!(self.source.item(child), Item::Skip))
                    .collect();
                let breakpoint = self.dip(stack_below.clamp(0, 4096));
                if !row || max_width < breakpoint {
                    let size = self.column(
                        key, &children, inner, padding, spacing, x, y, max_width, &mut out,
                    );
                    return (
                        Size {
                            rigid: size.rigid && !row,
                            ..size
                        },
                        none,
                    );
                }
                (
                    self.row(
                        key, &children, inner, padding, spacing, x, y, max_width, breakpoint,
                        &mut out,
                    ),
                    none,
                )
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn row(
        &mut self,
        key: Key,
        children: &[Key],
        inner: i32,
        padding: i32,
        spacing: i32,
        x: i32,
        y: i32,
        max_width: i32,
        breakpoint: i32,
        out: &mut Option<&mut Vec<Placement>>,
    ) -> Size {
        let _ = (key, max_width);
        let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
        let mut room = (inner - spacing.saturating_mul((count - 1).max(0))).max(1);
        // Place fixed-size controls before distributing the leftover
        // width to edit boxes, which benefit from stretching.
        let flex: Vec<bool> = children
            .iter()
            .map(|&child| self.source.flex(child))
            .collect();
        let flex_count = flex.iter().filter(|&&flex| flex).count() as i32;
        let mut rigid = flex_count == 0;
        let preferred: Vec<i32> = children
            .iter()
            .zip(&flex)
            .map(|(&child, &flex)| {
                // A stretched child takes the leftover width, so its own
                // width is never used. The reference measures it anyway;
                // measuring is pure, so skipping it changes nothing.
                if flex {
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
            .zip(&flex)
            .filter(|&(_, &flex)| !flex)
            .map(|(&width, _)| width)
            .fold(0, i32::saturating_add);
        if fixed.saturating_add(flex_count.saturating_mul(self.dip(44))) > room {
            let size = self.column(key, children, inner, padding, spacing, x, y, max_width, out);
            return Size {
                rigid: false,
                ..size
            };
        }
        let flex_width = if flex_count > 0 {
            ((room - fixed) / flex_count).max(self.dip(44))
        } else {
            0
        };
        let mut width = 0;
        let mut height = 0;
        #[cfg(test)]
        let mut rects = Vec::new();
        for ((&child, preferred), flex) in children.iter().zip(preferred).zip(flex) {
            let available = if flex { flex_width } else { preferred }.min(room).max(1);
            let cx = x + padding + width;
            let size = self.child(child, available, cx, y + padding, out);
            #[cfg(test)]
            rects.push((cx, y + padding, size.width, size.height));
            width += size.width + spacing;
            room = (room - size.width).max(1);
            height = i32::max(height, size.height);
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
        children: &[Key],
        inner: i32,
        padding: i32,
        spacing: i32,
        x: i32,
        y: i32,
        max_width: i32,
        out: &mut Option<&mut Vec<Placement>>,
    ) -> Size {
        let _ = (key, max_width);
        let mut width = 0;
        let mut height: i32 = 0;
        let mut rigid = true;
        #[cfg(test)]
        let mut rects = Vec::new();
        for &child in children {
            let cy = y + padding + height;
            let size = self.child(child, inner, x + padding, cy, out);
            #[cfg(test)]
            rects.push((x + padding, cy, size.width, size.height));
            height = height.saturating_add(size.height + spacing);
            width = i32::max(width, size.width);
            rigid &= size.rigid;
        }
        let size = Size {
            width: width + padding * 2,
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
        };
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
            Natural::Fixed { width, height } => (dip(width).max(1), dip(height).max(1), true),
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

/// Measurements kept across layouts, one entry per node text, so an
/// unchanged layout measures nothing. An entry remembers the text and
/// font it measured and answers only while both match, so a caption,
/// label or font change re-measures. Fonts are opaque handles that a new
/// font can reuse, so `begin` drops everything when the font epoch moves.
#[derive(Default)]
pub(crate) struct TextCache {
    texts: HashMap<TextId, TextEntry>,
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
        self.texts.retain(|_, entry| entry.used == generation);
    }

    pub(crate) fn clear(&mut self) {
        self.texts.clear();
        self.lines.clear();
    }

    fn entry(&mut self, id: TextId, font: Font, text: &str) -> &mut TextEntry {
        let generation = self.generation;
        let entry = self.texts.entry(id).or_insert_with(|| TextEntry {
            font,
            text: String::new(),
            width: None,
            wraps: Vec::new(),
            used: generation,
        });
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
        spacing: i32,
        children: Vec<(i32, i32, i32, i32)>,
    ) {
        self.frames.push(Frame {
            key,
            max_width,
            size: (x, y, size.width, size.height),
            padding,
            mode,
            spacing,
            children,
        });
    }
}

#[cfg(test)]
mod reference;
#[cfg(test)]
mod tests;
