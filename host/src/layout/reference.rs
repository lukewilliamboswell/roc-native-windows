//! The reference model: the original layout algorithm, kept verbatim in
//! shape but over `Source` and `Measure`. A row measures each child with a
//! full recursive layout into a throwaway buffer and then lays it out
//! again, and nothing is memoised, so it is exponential in row nesting.
//! It is the specification the optimised layout must match exactly.

use super::{
    Align, Detail, Edges, FILL_PROBE, Font, GridColumns, HeightSpec, Item, Justify, Leaf, Measure,
    Natural, Placement, ScrollAxis, SizeSpec, Slot, Source, Stretch, TextId,
    distribute_flex_widths, info_bar_metrics, justify_offsets, scale, share_heights, switch_width,
};
use crate::wire::Key;

pub(crate) fn layout<S: Source, M: Measure>(
    source: &S,
    measure: &mut M,
    dpi: u32,
    root: Key,
    max_width: i32,
) -> ((i32, i32), Vec<Placement>) {
    layout_in(source, measure, dpi, root, max_width, None)
}

pub(crate) fn layout_in<S: Source, M: Measure>(
    source: &S,
    measure: &mut M,
    dpi: u32,
    root: Key,
    max_width: i32,
    avail_height: Option<i32>,
) -> ((i32, i32), Vec<Placement>) {
    let mut placements = Vec::new();
    let size = Reference {
        source,
        measure,
        dpi,
    }
    .layout(
        root,
        max_width,
        0,
        0,
        Stretch::default(),
        avail_height,
        &mut placements,
    );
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

    fn label_height(&mut self, key: Key, font: Font, label: Option<&str>, width: i32) -> i32 {
        label.map_or(0, |title| {
            (self
                .measure
                .wrap_height(TextId::new(key, Slot::Label), font, title, width)
                + self.dip(3))
            .max(self.dip(21))
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn layout(
        &mut self,
        key: Key,
        max_width: i32,
        x: i32,
        y: i32,
        stretch: Stretch,
        avail_height: Option<i32>,
        placements: &mut Vec<Placement>,
    ) -> (i32, i32) {
        let source = self.source;
        match source.item(key) {
            Item::Skip | Item::Spacer => (0, 0),
            Item::Flex { child, .. } => {
                let (cw, ch) = child.map_or((0, 0), |child| {
                    self.layout(child, max_width, x, y, stretch, avail_height, placements)
                });
                let width = if stretch.width { max_width.max(cw) } else { cw };
                let height = avail_height
                    .map_or(ch, |ah| ch.max(ah))
                    .max(stretch.min_height);
                (width, height)
            }
            Item::Panel {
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
                let (cw, ch) = child.map_or((0, 0), |child| {
                    self.layout(
                        child,
                        inner,
                        x + padding.left,
                        y + padding.top,
                        Stretch::default(),
                        child_avail_h,
                        placements,
                    )
                });
                let natural_w = (cw + padding.horizontal()).max(min_w);
                let width = match width_spec {
                    SizeSpec::Fixed(_) | SizeSpec::Fill => panel_max_w,
                    SizeSpec::Natural if stretch.width => panel_max_w,
                    SizeSpec::Natural => natural_w.min(panel_max_w),
                };
                let natural_h = ch + padding.vertical();
                let height = match height_spec {
                    SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(min_h).max(1),
                    SizeSpec::Fill => avail_height
                        .map_or(natural_h, |ah| ah.max(natural_h))
                        .max(min_h),
                    SizeSpec::Natural => natural_h.max(min_h),
                };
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
                    content_width: 0,
                    content_height: 0,
                });
                (width, height)
            }
            Item::ScrollView {
                axis,
                width: width_spec,
                height: height_spec,
                padding,
                child,
            } => {
                let padding = padding.scale(self.dpi);
                let vw = match width_spec {
                    SizeSpec::Fixed(w) => self.dip(w.clamp(0, 4096)).max(1).min(max_width),
                    _ => max_width,
                };
                let min_vh = self.dip(32).max(stretch.min_height);
                let initial_vh = match height_spec {
                    SizeSpec::Fixed(h) => {
                        Some(self.dip(h.clamp(0, 4096)).max(1).max(stretch.min_height))
                    }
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
                let first = child.map_or((0, 0), |c| {
                    let mut scratch = Vec::new();
                    self.layout(
                        c,
                        base_inner_w,
                        0,
                        0,
                        Stretch::default(),
                        child_avail_h,
                        &mut scratch,
                    )
                });
                let viewport_w = match width_spec {
                    SizeSpec::Natural if !stretch.width => {
                        (first.0 + padding.horizontal()).min(max_width).max(1)
                    }
                    _ => vw,
                };
                let mut content_w = first.0 + padding.horizontal();
                let mut content_h = first.1 + padding.vertical();
                let viewport_h =
                    initial_vh.unwrap_or_else(|| content_h.max(stretch.min_height).max(1));
                let needs_hscroll = matches!(axis, ScrollAxis::Horizontal | ScrollAxis::Both)
                    && content_w > viewport_w;
                let effective_vh = if needs_hscroll {
                    (viewport_h - hscroll_h).max(1)
                } else {
                    viewport_h
                };
                let needs_vscroll = matches!(axis, ScrollAxis::Vertical | ScrollAxis::Both)
                    && content_h > effective_vh;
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
                    let mut scratch = Vec::new();
                    let re = self.layout(
                        c,
                        final_inner_w,
                        0,
                        0,
                        Stretch::default(),
                        child_avail_h,
                        &mut scratch,
                    );
                    content_w = re.0 + padding.horizontal();
                    content_h = re.1 + padding.vertical();
                }
                placements.push(Placement {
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
                });
                if let Some(c) = child {
                    self.layout(
                        c,
                        final_inner_w,
                        padding.left,
                        padding.top,
                        Stretch::default(),
                        child_avail_h,
                        placements,
                    );
                }
                (viewport_w, viewport_h)
            }
            Item::Wrap {
                padding,
                spacing_x,
                spacing_y,
                children,
            } => {
                let padding = padding.scale(self.dpi);
                let sx = self.dip(spacing_x.clamp(0, 4096));
                let sy = self.dip(spacing_y.clamp(0, 4096));
                let inner = (max_width - padding.horizontal()).max(1);
                let items: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&child| !matches!(source.item(child), Item::Skip))
                    .collect();
                if items.is_empty() {
                    return (padding.horizontal(), padding.vertical());
                }
                let mut lines: Vec<Vec<(Key, i32, i32)>> = Vec::new();
                let mut line_widths: Vec<i32> = Vec::new();
                let mut line_heights: Vec<i32> = Vec::new();
                let mut cur_line: Vec<(Key, i32, i32)> = Vec::new();
                let mut cur_w = 0;
                let mut cur_h = 0;
                for &child in &items {
                    let pref_w = if let Item::Leaf(Leaf {
                        natural: Natural::Text { .. },
                        font,
                        caption,
                        ..
                    }) = source.item(child)
                    {
                        caption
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
                            .unwrap_or(1)
                            .clamp(1, inner)
                    } else {
                        let mut scratch = Vec::new();
                        self.layout(child, inner, 0, 0, Stretch::default(), None, &mut scratch)
                            .0
                            .clamp(1, inner)
                    };
                    let mut scratch = Vec::new();
                    let (cw, ch) =
                        self.layout(child, pref_w, 0, 0, Stretch::default(), None, &mut scratch);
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
                    cur_line.push((child, pref_w, cw));
                    cur_w += cw;
                    cur_h = cur_h.max(ch);
                }
                if !cur_line.is_empty() {
                    lines.push(cur_line);
                    line_widths.push(cur_w);
                    line_heights.push(cur_h);
                }
                let mut cursor_y = 0;
                for (line_idx, line) in lines.iter().enumerate() {
                    let mut cursor_x = 0;
                    let cy = y + padding.top + cursor_y;
                    for &(child, pref_w, cw) in line {
                        self.layout(
                            child,
                            pref_w,
                            x + padding.left + cursor_x,
                            cy,
                            Stretch::default(),
                            None,
                            placements,
                        );
                        cursor_x += cw + sx;
                    }
                    cursor_y += line_heights[line_idx] + sy;
                }
                let max_line_w = line_widths.into_iter().max().unwrap_or(0);
                let total_h = (cursor_y - sy).max(0);
                (
                    max_line_w + padding.horizontal(),
                    total_h + padding.vertical(),
                )
            }
            Item::Grid {
                columns,
                column_gap,
                row_gap,
                padding,
                children,
            } => {
                let padding = padding.scale(self.dpi);
                let cg = self.dip(column_gap.clamp(0, 4096));
                let rg = self.dip(row_gap.clamp(0, 4096));
                let inner = (max_width - padding.horizontal()).max(1);
                let items: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&child| !matches!(source.item(child), Item::Skip))
                    .collect();
                if items.is_empty() {
                    return (padding.horizontal(), padding.vertical());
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
                for row_items in items.chunks(cols) {
                    let mut row_h = 0;
                    for (c, &child) in row_items.iter().enumerate() {
                        let mut scratch = Vec::new();
                        let h = self
                            .layout(
                                child,
                                col_w[c],
                                0,
                                0,
                                Stretch::default(),
                                None,
                                &mut scratch,
                            )
                            .1;
                        row_h = row_h.max(h);
                    }
                    let cy = y + padding.top + cursor_y;
                    for (c, &child) in row_items.iter().enumerate() {
                        self.layout(
                            child,
                            col_w[c],
                            col_x[c],
                            cy,
                            Stretch {
                                width: true,
                                min_height: row_h,
                            },
                            None,
                            placements,
                        );
                    }
                    cursor_y += row_h + rg;
                }
                let total_h = (cursor_y - rg).max(0);
                (
                    avail_tracks + total_gaps + padding.horizontal(),
                    total_h + padding.vertical(),
                )
            }
            Item::SplitPane {
                vertical,
                primary_dip,
                min_primary,
                min_secondary,
                height: height_spec,
                primary,
                secondary,
            } => {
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
                let pane_stretch = Stretch {
                    width: true,
                    min_height: 0,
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
                    let p_h = primary.map_or(0, |c| {
                        let mut scratch = Vec::new();
                        self.layout(
                            c,
                            primary_w,
                            0,
                            0,
                            Stretch::default(),
                            pane_avail_h,
                            &mut scratch,
                        )
                        .1
                    });
                    let s_h = secondary.map_or(0, |c| {
                        let mut scratch = Vec::new();
                        self.layout(
                            c,
                            secondary_w,
                            0,
                            0,
                            Stretch::default(),
                            pane_avail_h,
                            &mut scratch,
                        )
                        .1
                    });
                    let natural_h = p_h.max(s_h);
                    let total_h = match height_spec {
                        SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(1),
                        SizeSpec::Fill => pane_avail_h.map_or(natural_h, |ah| ah.max(natural_h)),
                        SizeSpec::Natural => natural_h,
                    }
                    .max(1);
                    if let Some(c) = primary {
                        self.layout(c, primary_w, x, y, pane_stretch, Some(total_h), placements);
                    }
                    placements.push(Placement {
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
                    });
                    if let Some(c) = secondary {
                        self.layout(
                            c,
                            secondary_w,
                            x + primary_w + bar,
                            y,
                            pane_stretch,
                            Some(total_h),
                            placements,
                        );
                    }
                    (max_width, total_h)
                } else {
                    let desired_p = self.dip(primary_dip.clamp(0, 4096));
                    let pane_total_h = match height_spec {
                        SizeSpec::Fixed(h) => self.dip(h.clamp(0, 4096)).max(bar + 2),
                        SizeSpec::Fill => avail_height
                            .map(|ah| ah.max(bar + self.dip(48)))
                            .unwrap_or_else(|| {
                                desired_p.max(min_p) + bar + min_s.max(self.dip(120))
                            }),
                        SizeSpec::Natural => {
                            let s_nat = secondary.map_or(min_s, |c| {
                                let mut scratch = Vec::new();
                                self.layout(
                                    c,
                                    max_width,
                                    0,
                                    0,
                                    Stretch::default(),
                                    None,
                                    &mut scratch,
                                )
                                .1
                            });
                            desired_p.max(min_p) + bar + s_nat.max(min_s)
                        }
                    };
                    let total_h = (pane_total_h - bar).max(2);
                    let primary_h = clamp_primary(desired_p, total_h);
                    let secondary_h = (total_h - primary_h).max(1);
                    if let Some(c) = primary {
                        self.layout(
                            c,
                            max_width,
                            x,
                            y,
                            pane_stretch,
                            Some(primary_h),
                            placements,
                        );
                    }
                    placements.push(Placement {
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
                    });
                    if let Some(c) = secondary {
                        self.layout(
                            c,
                            max_width,
                            x,
                            y + primary_h + bar,
                            pane_stretch,
                            Some(secondary_h),
                            placements,
                        );
                    }
                    (max_width, total_h + bar)
                }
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
                let child_avail_h = if children.len() == 1 && self.vflex_weight(children[0]) > 0 {
                    avail_height.map(|ah| (ah - header - bottom_pad).max(0))
                } else {
                    None
                };
                let mut height = header;
                for &child in children {
                    height += self
                        .layout(
                            child,
                            inner,
                            x + inset,
                            y + height,
                            Stretch::default(),
                            child_avail_h,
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
                    content_width: 0,
                    content_height: 0,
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
                    content_width: 0,
                    content_height: 0,
                });
                let page_width = (right - left - inset * 2).max(1);
                let page_avail_h = if self.vflex_weight(panel) > 0 {
                    avail_height.map(|ah| (ah - label_height - header - inset * 2).max(0))
                } else {
                    None
                };
                let (_, page_height) = self.layout(
                    panel,
                    page_width,
                    x + left + inset,
                    y + label_height + header + inset,
                    Stretch::default(),
                    page_avail_h,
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
                        self.layout(child, inner, 0, 0, Stretch::default(), None, &mut scratch)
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
                    content_width: 0,
                    content_height: 0,
                });
                if expanded && let Some(child) = child {
                    self.layout(
                        child,
                        inner,
                        x + pad,
                        y + header_h + 1 + pad,
                        Stretch::default(),
                        None,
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
                        content_width: 0,
                        content_height: 0,
                    });
                    return (max_width, height);
                }
                let fill_label_height = avail_height
                    .map(|_| self.label_height(key, font, leaf.label.as_deref(), max_width));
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
                let control_avail_h =
                    avail_height.map(|ah| (ah - fill_label_height.unwrap_or(0)).max(0));
                let (width, height) =
                    self.natural(key, &leaf, max_width, detail_height, control_avail_h);
                // A label wraps at the width of the control it sits above.
                let label_height = match fill_label_height {
                    Some(height) if width == max_width => height,
                    _ => self.label_height(key, font, leaf.label.as_deref(), width),
                };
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
                let height = if matches!(leaf.natural, Natural::Divider { vertical: true }) {
                    (height + label_height + note_height + chooser_height).max(stretch.min_height)
                } else {
                    height + label_height + note_height + chooser_height
                };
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
                    content_width: 0,
                    content_height: 0,
                });
                (width, height)
            }
            Item::Stack {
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
                let children: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&child| !matches!(source.item(child), Item::Skip))
                    .collect();
                let breakpoint = self.dip(stack_below.clamp(0, 4096));
                if row && max_width >= breakpoint {
                    #[derive(Clone, Copy)]
                    enum RowKind {
                        Fixed,
                        ControlFlex { weight: u32, wrapper: bool },
                        Spacer,
                    }
                    let count = i32::try_from(children.len()).unwrap_or(i32::MAX);
                    let raw_room = inner - spacing.saturating_mul((count - 1).max(0));
                    let mut has_vfill = false;
                    let mut kinds: Vec<RowKind> = children
                        .iter()
                        .map(|&child| {
                            let item = source.item(child);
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
                    let preferred = children
                        .iter()
                        .zip(kinds.iter_mut())
                        .map(|(&child, kind)| {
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
                            let child_ah =
                                if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                                    row_avail_h
                                } else {
                                    None
                                };
                            let mut measured = Vec::new();
                            let width = self
                                .layout(
                                    child,
                                    inner,
                                    0,
                                    0,
                                    Stretch::default(),
                                    child_ah,
                                    &mut measured,
                                )
                                .0;
                            // A container that takes every width it is
                            // given shares the leftover like a flex control.
                            if width >= inner
                                && !matches!(source.item(child), Item::Leaf(_))
                                && self
                                    .layout(
                                        child,
                                        FILL_PROBE,
                                        0,
                                        0,
                                        Stretch::default(),
                                        child_ah,
                                        &mut measured,
                                    )
                                    .0
                                    >= FILL_PROBE
                            {
                                *kind = RowKind::ControlFlex {
                                    weight: 1,
                                    wrapper: false,
                                };
                                return 0;
                            }
                            width
                        })
                        .collect::<Vec<_>>();
                    let spacer_count = kinds
                        .iter()
                        .filter(|kind| matches!(kind, RowKind::Spacer))
                        .count() as i32;
                    let control_flex_count = kinds
                        .iter()
                        .filter(|kind| matches!(kind, RowKind::ControlFlex { .. }))
                        .count() as i32;
                    let total_flex_count = spacer_count + control_flex_count;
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
                        return self.column(
                            &children,
                            placements,
                            inner,
                            padding,
                            spacing,
                            align,
                            justify,
                            x,
                            y,
                            avail_height,
                        );
                    }
                    let leftover = (raw_room - fixed).max(0);
                    let flex_widths =
                        distribute_flex_widths(&kinds, leftover, min_control, |k| match k {
                            RowKind::Fixed => None,
                            RowKind::ControlFlex { weight, .. } => Some((weight, true)),
                            RowKind::Spacer => Some((1, false)),
                        });
                    let mut room = raw_room;
                    let mut width = 0;
                    let mut height = 0;
                    let mut entries = Vec::with_capacity(children.len());
                    for (((child, preferred), kind), flex_w) in children
                        .into_iter()
                        .zip(preferred)
                        .zip(kinds)
                        .zip(flex_widths)
                    {
                        let (available, used, child_height, child_ah) = match kind {
                            RowKind::Spacer => (0, flex_w.min(room), 0, None),
                            RowKind::ControlFlex { wrapper, .. } => {
                                let available = flex_w.min(room).max(1);
                                let child_ah =
                                    if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                                        row_avail_h
                                    } else {
                                        None
                                    };
                                let mut measured = Vec::new();
                                let (mw, mh) = self.layout(
                                    child,
                                    available,
                                    0,
                                    0,
                                    Stretch {
                                        width: wrapper,
                                        min_height: 0,
                                    },
                                    child_ah,
                                    &mut measured,
                                );
                                (
                                    available,
                                    if wrapper { available } else { mw },
                                    mh,
                                    child_ah,
                                )
                            }
                            RowKind::Fixed => {
                                let available = preferred.min(room).max(1);
                                let child_ah =
                                    if row_avail_h.is_some() && self.wants_vfill_in_row(child) {
                                        row_avail_h
                                    } else {
                                        None
                                    };
                                let mut measured = Vec::new();
                                let (mw, mh) = self.layout(
                                    child,
                                    available,
                                    0,
                                    0,
                                    Stretch::default(),
                                    child_ah,
                                    &mut measured,
                                );
                                (available, mw, mh, child_ah)
                            }
                        };
                        entries.push((child, kind, available, used, child_height, child_ah));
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
                    for (pos, (child, kind, available, used, child_height, child_ah)) in
                        entries.into_iter().enumerate()
                    {
                        let cx = x + padding.left + cursor_x;
                        if !matches!(kind, RowKind::Spacer) {
                            let is_vdiv = matches!(
                                source.item(child),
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
                                    Align::Center => {
                                        y + padding.top + (height - child_height).max(0) / 2
                                    }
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
                            self.layout(child, available, cx, cy, stretch, child_ah, placements);
                        }
                        cursor_x += used + gap + i32::from((pos as i32) < gap_rem);
                    }
                    let final_w = if apply_justify && justify != Justify::Start {
                        used_total.max(inner)
                    } else {
                        used_total
                    };
                    (
                        final_w + padding.horizontal(),
                        height.saturating_add(padding.vertical()),
                    )
                } else {
                    self.column(
                        &children,
                        placements,
                        inner,
                        padding,
                        spacing,
                        align,
                        justify,
                        x,
                        y,
                        avail_height,
                    )
                }
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn column(
        &mut self,
        children: &[Key],
        placements: &mut Vec<Placement>,
        inner: i32,
        padding: Edges,
        spacing: i32,
        align: Align,
        justify: Justify,
        x: i32,
        y: i32,
        avail_height: Option<i32>,
    ) -> (i32, i32) {
        let mut width = 0;
        let mut height: i32 = 0;
        let inner_h = avail_height.map(|ah| (ah - padding.vertical()).max(0));
        let vweights: Vec<u32> = if inner_h.is_some() {
            children
                .iter()
                .map(|&child| self.vflex_weight(child))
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
            for (&child, &w) in children.iter().zip(&vweights) {
                if w == 0 {
                    let mut scratch = Vec::new();
                    fixed_h = fixed_h.saturating_add(
                        self.layout(child, inner, 0, 0, Stretch::default(), None, &mut scratch)
                            .1,
                    );
                }
            }
            let leftover_h = (inner_h - fixed_h - gaps).max(0);
            let spacers: Vec<bool> = children
                .iter()
                .map(|&child| matches!(self.source.item(child), Item::Spacer))
                .collect();
            let shares = share_heights(leftover_h, &vweights, &spacers, |index, share| {
                let mut scratch = Vec::new();
                self.layout(
                    children[index],
                    inner,
                    0,
                    0,
                    Stretch::default(),
                    Some(share),
                    &mut scratch,
                )
                .1
            });
            for (position, (&child, &w)) in children.iter().zip(&vweights).enumerate() {
                if spacers[position] {
                    height = height.saturating_add(shares[position] + spacing);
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
                        let mut scratch = Vec::new();
                        let child_w = self
                            .layout(
                                child,
                                inner,
                                0,
                                0,
                                Stretch::default(),
                                child_ah,
                                &mut scratch,
                            )
                            .0;
                        x + padding.left + (inner - child_w).max(0) / 2
                    }
                    Align::End => {
                        let mut scratch = Vec::new();
                        let child_w = self
                            .layout(
                                child,
                                inner,
                                0,
                                0,
                                Stretch::default(),
                                child_ah,
                                &mut scratch,
                            )
                            .0;
                        x + padding.left + (inner - child_w).max(0)
                    }
                };
                let (cw, ch) = self.layout(
                    child,
                    inner,
                    cx,
                    y + padding.top + height,
                    stretch,
                    child_ah,
                    placements,
                );
                height = height.saturating_add(ch + spacing);
                width = i32::max(width, cw);
            }
            let content_width = if !children.is_empty() && align != Align::Start {
                width.max(inner)
            } else {
                width
            };
            return (
                content_width + padding.horizontal(),
                (height - spacing).max(0).saturating_add(padding.vertical()),
            );
        }

        if let Some(inner_h) = inner_h
            && justify != Justify::Start
            && !children.is_empty()
        {
            let mut entries = Vec::with_capacity(children.len());
            let mut used_h: i32 = 0;
            for &child in children {
                let mut scratch = Vec::new();
                let (cw, ch) =
                    self.layout(child, inner, 0, 0, Stretch::default(), None, &mut scratch);
                entries.push((child, cw, ch));
                used_h = used_h.saturating_add(ch + spacing);
                width = i32::max(width, cw);
            }
            used_h = (used_h - spacing).max(0);
            let extra = (inner_h - used_h).max(0);
            let (start_off, gap, gap_rem) = justify_offsets(justify, entries.len(), spacing, extra);
            let mut cursor_y = start_off;
            for (pos, (child, cw, _)) in entries.into_iter().enumerate() {
                let stretch = Stretch {
                    width: align == Align::Stretch,
                    min_height: 0,
                };
                let cx = match align {
                    Align::Start | Align::Stretch => x + padding.left,
                    Align::Center => x + padding.left + (inner - cw).max(0) / 2,
                    Align::End => x + padding.left + (inner - cw).max(0),
                };
                let (_, ch) = self.layout(
                    child,
                    inner,
                    cx,
                    y + padding.top + cursor_y,
                    stretch,
                    None,
                    placements,
                );
                cursor_y += ch + gap + i32::from((pos as i32) < gap_rem);
            }
            let content_width = if align != Align::Start {
                width.max(inner)
            } else {
                width
            };
            return (
                content_width + padding.horizontal(),
                used_h.max(inner_h).saturating_add(padding.vertical()),
            );
        }

        for &child in children {
            let stretch = Stretch {
                width: align == Align::Stretch,
                min_height: 0,
            };
            let cx = match align {
                Align::Start | Align::Stretch => x + padding.left,
                Align::Center => {
                    let mut measured = Vec::new();
                    let child_w = self
                        .layout(child, inner, 0, 0, Stretch::default(), None, &mut measured)
                        .0;
                    x + padding.left + (inner - child_w).max(0) / 2
                }
                Align::End => {
                    let mut measured = Vec::new();
                    let child_w = self
                        .layout(child, inner, 0, 0, Stretch::default(), None, &mut measured)
                        .0;
                    x + padding.left + (inner - child_w).max(0)
                }
            };
            let (child_width, child_height) = self.layout(
                child,
                inner,
                cx,
                y + padding.top + height,
                stretch,
                None,
                placements,
            );
            height = height.saturating_add(child_height + spacing);
            width = i32::max(width, child_width);
        }
        let content_width = if !children.is_empty() && align != Align::Start {
            width.max(inner)
        } else {
            width
        };
        (
            content_width + padding.horizontal(),
            (height - spacing).max(0).saturating_add(padding.vertical()),
        )
    }

    fn natural(
        &mut self,
        key: Key,
        leaf: &Leaf<'_>,
        max_width: i32,
        detail_height: i32,
        avail_height: Option<i32>,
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
            Natural::RangeSlider { has_bins } => (max_width, dip(if has_bins { 64 } else { 32 })),
            Natural::Progress { steady, height } => {
                (max_width, if steady { 0 } else { dip(height.max(1)) })
            }
            Natural::ListBox { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => {
                        let row_height = m.list_row_height(key).unwrap_or(dip(20));
                        rows.clamp(1, 20) * row_height + dip(4)
                    }
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => match avail_height {
                        Some(ah) => ah.max(dip(44)),
                        None => {
                            let row_height = m.list_row_height(key).unwrap_or(dip(20));
                            rows.clamp(1, 20) * row_height + dip(4)
                        }
                    },
                };
                (max_width, h)
            }
            Natural::Radio { choices } => (max_width, detail_height * (choices + 1) + dip(8)),
            Natural::TextArea { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => m.line_height(font) * rows.clamp(1, 100) + dip(8),
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => match avail_height {
                        Some(ah) => ah.max(dip(44)),
                        None => m.line_height(font) * rows.clamp(1, 100) + dip(8),
                    },
                };
                (max_width, h)
            }
            Natural::Toolbar => (max_width, m.toolbar_height(key, max_width, dpi)),
            Natural::Report { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => m.report_height(key, rows, dpi) + detail_height,
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1) + detail_height,
                    HeightSpec::Fill => match avail_height {
                        Some(ah) => ah.max(dip(48) + detail_height),
                        None => m.report_height(key, rows, dpi) + detail_height,
                    },
                };
                (max_width, h)
            }
            Natural::Tree { rows, height } => {
                let h = match height {
                    HeightSpec::Auto => {
                        m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4)
                    }
                    HeightSpec::Fixed(h) => dip(h.clamp(0, 4096)).max(1),
                    HeightSpec::Fill => match avail_height {
                        Some(ah) => ah.max(dip(44)),
                        None => m.tree_row_height(key).max(dip(16)) * rows.clamp(1, 100) + dip(4),
                    },
                };
                (max_width, h)
            }
            Natural::Fixed {
                width: Some(width),
                height,
            } => (dip(width).max(1), dip(height).max(1)),
            Natural::Fixed {
                width: None,
                height,
            } => (max_width, dip(height).max(1)),
            Natural::Divider { vertical: false } => (max_width, 1),
            Natural::Divider { vertical: true } => (1, dip(16).max(1)),
            Natural::Container => unreachable!("containers lay out their content separately"),
        };
        (width.min(max_width), height)
    }
}
