//! The reference model: the original layout algorithm, kept verbatim in
//! shape but over `Source` and `Measure`. A row measures each child with a
//! full recursive layout into a throwaway buffer and then lays it out
//! again, and nothing is memoised, so it is exponential in row nesting.
//! It is the specification the optimised layout must match exactly.

use super::{
    Align, Detail, Font, Item, Leaf, Measure, Natural, Placement, Slot, Source, Stretch, TextId,
};
use super::{info_bar_metrics, scale, switch_width};
use crate::wire::Key;

pub(crate) fn layout<S: Source, M: Measure>(
    source: &S,
    measure: &mut M,
    dpi: u32,
    root: Key,
    max_width: i32,
) -> ((i32, i32), Vec<Placement>) {
    let mut placements = Vec::new();
    let size = Reference {
        source,
        measure,
        dpi,
    }
    .layout(root, max_width, 0, 0, Stretch::default(), &mut placements);
    (size, placements)
}

struct Reference<'a, S, M> {
    source: &'a S,
    measure: &'a mut M,
    dpi: u32,
}

impl<S: Source, M: Measure> Reference<'_, S, M> {
    fn dip(&self, value: i32) -> i32 {
        scale(self.dpi, value)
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

    fn layout(
        &mut self,
        key: Key,
        max_width: i32,
        x: i32,
        y: i32,
        stretch: Stretch,
        placements: &mut Vec<Placement>,
    ) -> (i32, i32) {
        let source = self.source;
        match source.item(key) {
            Item::Skip | Item::Spacer => (0, 0),
            Item::Panel {
                padding,
                fill,
                child,
            } => {
                let padding = self.dip(padding.clamp(0, 4096));
                let inner = (max_width - padding * 2).max(1);
                let (width, height) = child.map_or((0, 0), |child| {
                    self.layout(
                        child,
                        inner,
                        x + padding,
                        y + padding,
                        Stretch::default(),
                        placements,
                    )
                });
                let width = if fill || stretch.width {
                    max_width
                } else {
                    (width + padding * 2).min(max_width)
                };
                let height = (height + padding * 2).max(stretch.min_height);
                placements.push(Placement {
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
                (width, height)
            }
            Item::DropTarget {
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
                for &child in children {
                    height += self
                        .layout(
                            child,
                            inner,
                            x + inset,
                            y + height,
                            Stretch::default(),
                            placements,
                        )
                        .1;
                }
                height = (height + bottom_pad).max(stretch.min_height);
                placements.push(Placement {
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
                (max_width, height)
            }
            Item::Tabs { font, label, panel } => {
                let (left, top, right) = self.measure.tab_page(key, max_width, self.dip(256));
                let label_height = self.label_height(key, font, label.as_deref(), max_width);
                let header = top.max(self.measure.line_height(font) + self.dip(5));
                let inset = self.dip(8);
                placements.push(Placement {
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
                let page_width = (right - left - inset * 2).max(1);
                let (_, page_height) = self.layout(
                    panel,
                    page_width,
                    x + left + inset,
                    y + label_height + header + inset,
                    Stretch::default(),
                    placements,
                );
                (max_width, label_height + header + page_height + inset * 2)
            }
            Item::Expander {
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
                    let content_h = child.map_or(0, |child| {
                        let mut scratch = Vec::new();
                        self.layout(child, inner, 0, 0, Stretch::default(), &mut scratch)
                            .1
                    });
                    1 + pad * 2 + content_h
                } else {
                    0
                };
                placements.push(Placement {
                    key,
                    x,
                    y,
                    width: max_width,
                    height: header_h,
                    label_height: 0,
                    detail_height: body_h,
                    chooser_width: 0,
                    chooser_height: 0,
                });
                if expanded && let Some(child) = child {
                    self.layout(
                        child,
                        inner,
                        x + pad,
                        y + header_h + 1 + pad,
                        Stretch::default(),
                        placements,
                    );
                }
                (max_width, header_h + body_h)
            }
            Item::Leaf(leaf) => {
                let font = leaf.font;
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
                    placements.push(Placement {
                        key,
                        x,
                        y,
                        width: max_width,
                        height,
                        label_height: 0,
                        detail_height: trailing,
                        chooser_width: action_w,
                        chooser_height: 0,
                    });
                    return (max_width, height);
                }
                let label_height = self.label_height(key, font, leaf.label.as_deref(), max_width);
                let detail_height = match &leaf.detail {
                    Detail::None | Detail::InfoBar { .. } => 0,
                    Detail::Radio => self
                        .dip(24)
                        .max(self.measure.line_height(font) + self.dip(6)),
                    Detail::Grid(status) => (self.measure.wrap_height(
                        TextId::new(key, Slot::Status),
                        font,
                        status,
                        max_width,
                    ) + self.dip(4))
                    .max(self.dip(22)),
                };
                let (width, height) = self.natural(key, &leaf, max_width, detail_height);
                let note_height = leaf.civil.map_or(0, |civil| {
                    (self.measure.wrap_height(
                        TextId::new(key, Slot::Note),
                        font,
                        civil.help,
                        width,
                    ) + self.dip(3))
                    .max(self.dip(21))
                });
                let (chooser_width, chooser_height) =
                    if leaf.civil.is_some_and(|civil| civil.chooser) {
                        let button_width = (self.measure.text_width(
                            TextId::new(key, Slot::Chooser),
                            font,
                            "Choose date",
                        ) + self.dip(24))
                        .min(width);
                        let minimum = self.measure.text_width(
                            TextId::new(key, Slot::ChooserMinimum),
                            font,
                            "00/00/0000",
                        ) + self.dip(16);
                        let stack_height = if width - button_width < minimum {
                            height + self.dip(6)
                        } else {
                            0
                        };
                        (button_width, stack_height)
                    } else {
                        (0, 0)
                    };
                let width = if stretch.width { max_width } else { width };
                let height = height + label_height + note_height + chooser_height;
                placements.push(Placement {
                    key,
                    x,
                    y,
                    width,
                    height,
                    label_height,
                    detail_height: detail_height + note_height,
                    chooser_width,
                    chooser_height,
                });
                (width, height)
            }
            Item::Stack {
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
                let children: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&child| !matches!(source.item(child), Item::Skip))
                    .collect();
                let mut width = 0;
                let mut height = 0;
                let breakpoint = self.dip(stack_below.clamp(0, 4096));
                if row && max_width >= breakpoint {
                    #[derive(Clone, Copy)]
                    enum RowKind {
                        Fixed,
                        ControlFlex,
                        Spacer,
                    }
                    let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
                    let raw_room = inner - spacing.saturating_mul((count - 1).max(0));
                    let kinds: Vec<RowKind> = children
                        .iter()
                        .map(|&child| {
                            if matches!(source.item(child), Item::Spacer) {
                                RowKind::Spacer
                            } else if source.flex(child) {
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
                    let preferred = children
                        .iter()
                        .zip(&kinds)
                        .map(|(&child, &kind)| {
                            if !matches!(kind, RowKind::Fixed) {
                                return 0;
                            }
                            if let Item::Leaf(Leaf {
                                natural: Natural::Text { .. },
                                font,
                                caption,
                                ..
                            }) = source.item(child)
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
                                return width.clamp(1, inner);
                            }
                            let mut measured = Vec::new();
                            self.layout(child, inner, 0, 0, Stretch::default(), &mut measured)
                                .0
                        })
                        .collect::<Vec<_>>();
                    let fixed: i32 = preferred
                        .iter()
                        .zip(&kinds)
                        .filter(|&(_, kind)| matches!(kind, RowKind::Fixed))
                        .map(|(&width, _)| width)
                        .fold(0, i32::saturating_add);
                    let min_control = self.dip(44);
                    if raw_room < 0
                        || fixed.saturating_add(control_flex_count.saturating_mul(min_control))
                            > raw_room
                    {
                        return self
                            .column(&children, placements, inner, padding, spacing, align, x, y);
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
                    let mut entries = Vec::with_capacity(children.len());
                    for ((child, preferred), kind) in children.into_iter().zip(preferred).zip(kinds)
                    {
                        let cx = x + padding + width;
                        let (available, used, child_height) = match kind {
                            RowKind::Spacer => (0, spacer_width.min(room), 0),
                            RowKind::ControlFlex | RowKind::Fixed => {
                                let available = if matches!(kind, RowKind::ControlFlex) {
                                    control_flex_width
                                } else {
                                    preferred
                                }
                                .min(room)
                                .max(1);
                                let mut measured = Vec::new();
                                let (used, child_height) = self.layout(
                                    child,
                                    available,
                                    0,
                                    0,
                                    Stretch::default(),
                                    &mut measured,
                                );
                                (available, used, child_height)
                            }
                        };
                        entries.push((child, kind, cx, available, child_height));
                        width += used + spacing;
                        room = (room - used).max(0);
                        height = i32::max(height, child_height);
                    }
                    for (child, kind, cx, available, child_height) in entries {
                        if matches!(kind, RowKind::Spacer) {
                            continue;
                        }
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
                        self.layout(child, available, cx, cy, stretch, placements);
                    }
                    width = (width - spacing).max(0);
                } else {
                    return self
                        .column(&children, placements, inner, padding, spacing, align, x, y);
                }
                (width + padding * 2, height.saturating_add(padding * 2))
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn column(
        &mut self,
        children: &[Key],
        placements: &mut Vec<Placement>,
        inner: i32,
        padding: i32,
        spacing: i32,
        align: Align,
        x: i32,
        y: i32,
    ) -> (i32, i32) {
        let mut width = 0;
        let mut height: i32 = 0;
        for &child in children {
            let stretch = Stretch {
                width: align == Align::Stretch,
                min_height: 0,
            };
            let cx = match align {
                Align::Start | Align::Stretch => x + padding,
                Align::Center => {
                    let mut measured = Vec::new();
                    let child_w = self
                        .layout(child, inner, 0, 0, Stretch::default(), &mut measured)
                        .0;
                    x + padding + (inner - child_w).max(0) / 2
                }
                Align::End => {
                    let mut measured = Vec::new();
                    let child_w = self
                        .layout(child, inner, 0, 0, Stretch::default(), &mut measured)
                        .0;
                    x + padding + (inner - child_w).max(0)
                }
            };
            let (child_width, child_height) =
                self.layout(child, inner, cx, y + padding + height, stretch, placements);
            height = height.saturating_add(child_height + spacing);
            width = i32::max(width, child_width);
        }
        let content_width = if !children.is_empty() && align != Align::Start {
            width.max(inner)
        } else {
            width
        };
        (
            content_width + padding * 2,
            (height - spacing).max(0).saturating_add(padding * 2),
        )
    }

    fn natural(
        &mut self,
        key: Key,
        leaf: &Leaf<'_>,
        max_width: i32,
        detail_height: i32,
    ) -> (i32, i32) {
        let font = leaf.font;
        let dpi = self.dpi;
        let dip = |value| scale(dpi, value);
        let caption = TextId::new(key, Slot::Caption);
        let m = &mut *self.measure;
        let single_line = dip(30).max(m.line_height(font) + dip(10));
        let (width, height) = match leaf.natural {
            Natural::Text { ellipsize: true } => (max_width, m.line_height(font)),
            Natural::Text { ellipsize: false } => (
                max_width,
                m.wrap_height(caption, font, leaf.caption, max_width)
                    .max(dip(20)),
            ),
            Natural::Button { icon } => (
                (m.text_width(caption, font, leaf.caption) + dip(30) + icon).max(dip(80)),
                single_line,
            ),
            Natural::MenuButton => (
                (m.text_width(caption, font, leaf.caption) + dip(46)).max(dip(96)),
                single_line,
            ),
            Natural::Badge => (
                if leaf.caption.is_empty() {
                    dip(20)
                } else {
                    m.text_width(caption, font, leaf.caption) + dip(18)
                },
                dip(22).max(m.line_height(font) + dip(6)),
            ),
            Natural::Link => (
                (m.text_width(caption, font, leaf.caption) + dip(6)).max(dip(24)),
                dip(24).max(m.line_height(font) + dip(6)),
            ),
            Natural::InfoBar => (max_width, dip(44)),
            Natural::Checkbox => (
                m.text_width(caption, font, leaf.caption) + dip(26),
                single_line,
            ),
            Natural::Toggle => (
                switch_width(dpi, m.text_width(caption, font, leaf.caption)),
                single_line,
            ),
            Natural::Field => (max_width, single_line),
            Natural::Slider => (max_width, dip(34)),
            Natural::Progress { steady, height } => {
                (max_width, if steady { 0 } else { dip(height.max(1)) })
            }
            Natural::ListBox { rows } => {
                let row_height = m.list_row_height(key).unwrap_or(dip(20));
                (max_width, rows.clamp(1, 20) * row_height + dip(4))
            }
            Natural::Radio { choices } => (max_width, detail_height * (choices + 1) + dip(8)),
            Natural::TextArea { rows } => {
                (max_width, m.line_height(font) * rows.clamp(1, 100) + dip(8))
            }
            Natural::Toolbar => (max_width, m.toolbar_height(key, max_width, dpi)),
            Natural::Report { rows } => {
                (max_width, m.report_height(key, rows, dpi) + detail_height)
            }
            Natural::Tree { rows } => (
                max_width,
                m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4),
            ),
            Natural::Fixed {
                width: Some(width),
                height,
            } => (dip(width).max(1), dip(height).max(1)),
            Natural::Fixed {
                width: None,
                height,
            } => (max_width, dip(height).max(1)),
            Natural::Container => unreachable!("containers lay out their content separately"),
        };
        (width.min(max_width), height)
    }
}
