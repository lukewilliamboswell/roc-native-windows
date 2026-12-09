//! Pure-Rust bridge between `parley::PlainEditor` layout/selection and
//! `accesskit` `Role::TextRun` child nodes + bidirectional `TextSelection` mapping.

use std::ops::Range;

use accesskit::{Node, NodeId, Rect, Role, TextDirection, TextPosition, TextSelection};
use host_scene::{ColorBrush, WordBreaker};
use parley::{FontContext, LayoutContext, PlainEditor};

/// AccessKit `word_starts` uses `u8` character indices, so cap runs at 250 chars.
const MAX_CHARS_PER_RUN: usize = 250;

/// Metadata retained for one emitted `Role::TextRun` so `accesskit::TextPosition`
/// can be mapped bidirectionally to/from UTF-8 byte offsets in `PlainEditor`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TextRunSpan {
    pub node_id: NodeId,
    /// UTF-8 byte range in `PlainEditor::raw_text()`.
    pub byte_range: Range<usize>,
    /// Cumulative UTF-8 byte offset (relative to `byte_range.start`) of each
    /// character boundary `0..=character_count` in this run.
    pub char_byte_offsets: Vec<usize>,
}

/// Bridges `parley::PlainEditor` into `accesskit` `Role::TextRun` nodes and
/// bidirectional `TextSelection` translation.
#[derive(Clone, Debug, Default)]
pub struct ParleyAccessBridge {
    runs: Vec<TextRunSpan>,
}

impl ParleyAccessBridge {
    /// Populate `text_input_node` with `Role::TextRun` children and `TextSelection`,
    /// appending every generated `(NodeId, Node)` pair to `out_nodes`.
    ///
    /// Always emits `TextSelection` from `editor.raw_selection()` independent of
    /// cursor blink visibility, and computes `word_starts` through `breaker`.
    ///
    /// `id_for_run` allocates a deterministic, collision-free `accesskit::NodeId`
    /// for the `k`-th generated run (`0, 1, 2, ...`).
    #[allow(clippy::too_many_arguments)]
    pub fn build_text_runs<F>(
        &mut self,
        out_nodes: &mut Vec<(NodeId, Node)>,
        text_input_node: &mut Node,
        editor: &mut PlainEditor<ColorBrush>,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
        padding: (f64, f64),
        breaker: &dyn WordBreaker,
        id_for_run: F,
    ) where
        F: FnMut(u32) -> NodeId,
    {
        let sel = editor.raw_selection();
        let endpoints = (sel.anchor().index(), sel.focus().index());
        self.build_text_runs_with_selection(
            out_nodes,
            text_input_node,
            editor,
            font_cx,
            layout_cx,
            padding,
            breaker,
            Some(endpoints),
            id_for_run,
        );
    }

    /// Populate `text_input_node` with `Role::TextRun` children and an optional
    /// explicit UTF-8 byte `selection` `(anchor_byte, focus_byte)`.
    ///
    /// Used by `A11yTree` so password fields use byte-mapped `password_sel`
    /// endpoints and selection emission is decoupled from visual cursor blink.
    #[allow(clippy::too_many_arguments)]
    pub fn build_text_runs_with_selection<F>(
        &mut self,
        out_nodes: &mut Vec<(NodeId, Node)>,
        text_input_node: &mut Node,
        editor: &mut PlainEditor<ColorBrush>,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
        padding: (f64, f64),
        breaker: &dyn WordBreaker,
        selection: Option<(usize, usize)>,
        mut id_for_run: F,
    ) where
        F: FnMut(u32) -> NodeId,
    {
        self.runs.clear();
        editor.refresh_layout(font_cx, layout_cx);
        let text = editor.raw_text().to_owned();
        let font_size = editor.get_font_size();
        let layout = editor.layout(font_cx, layout_cx);

        let mut run_index: u32 = 0;
        let mut child_ids = Vec::new();
        let has_shaped_runs = layout.lines().any(|line| line.runs().next().is_some());

        for line in layout.lines() {
            if !has_shaped_runs {
                break;
            }
            let metrics = line.metrics();
            let line_y0 = padding.1 + f64::from(metrics.block_min_coord);
            let line_y1 = (padding.1 + f64::from(metrics.block_max_coord))
                .max(line_y0 + f64::from(font_size));
            let mut cursor_x = padding.0 + f64::from(metrics.offset + metrics.inline_min_coord);
            let line_range = line.text_range();
            let mut line_covered_end = line_range.start;
            let mut prev_run_id: Option<NodeId> = None;

            for run in line.runs() {
                let is_rtl = run.is_rtl();
                let clusters: Vec<_> = run.clusters().collect();
                if clusters.is_empty() {
                    continue;
                }

                for chunk in clusters.chunks(MAX_CHARS_PER_RUN) {
                    let run_start_x = cursor_x;
                    let mut run_value = String::new();
                    let mut char_lengths: Vec<u8> = Vec::with_capacity(chunk.len());
                    let mut char_positions: Vec<f32> = Vec::with_capacity(chunk.len());
                    let mut char_widths: Vec<f32> = Vec::with_capacity(chunk.len());
                    let mut char_byte_offsets: Vec<usize> = Vec::with_capacity(chunk.len() + 1);
                    char_byte_offsets.push(0);

                    let first_byte = chunk.first().map_or(0, |c| c.text_range().start);
                    let last_byte = chunk.last().map_or(0, |c| c.text_range().end);
                    let mut local_x = 0.0_f32;

                    for cluster in chunk {
                        let range = cluster.text_range();
                        let slice = &text[range.clone()];
                        let advance = cluster.advance();

                        if slice.len() <= usize::from(u8::MAX) {
                            run_value.push_str(slice);
                            char_lengths.push(slice.len() as u8);
                            char_positions.push(local_x);
                            char_widths.push(advance);
                            char_byte_offsets.push(run_value.len());
                            local_x += advance;
                        } else {
                            let per_char_adv = advance / slice.chars().count().max(1) as f32;
                            for ch in slice.chars() {
                                let len = ch.len_utf8() as u8;
                                run_value.push(ch);
                                char_lengths.push(len);
                                char_positions.push(local_x);
                                char_widths.push(per_char_adv);
                                char_byte_offsets.push(run_value.len());
                                local_x += per_char_adv;
                            }
                        }
                    }

                    let word_starts = compute_word_starts(breaker, &run_value, &char_byte_offsets);

                    cursor_x += f64::from(local_x);
                    let node_id = id_for_run(run_index);
                    run_index = run_index.saturating_add(1);

                    let mut run_node = Node::new(Role::TextRun);
                    run_node.set_bounds(Rect {
                        x0: run_start_x,
                        y0: line_y0,
                        x1: cursor_x.max(run_start_x),
                        y1: line_y1,
                    });
                    run_node.set_value(run_value);
                    run_node.set_character_lengths(char_lengths);
                    run_node.set_character_positions(char_positions);
                    run_node.set_character_widths(char_widths);
                    if !word_starts.is_empty() {
                        run_node.set_word_starts(word_starts);
                    }
                    run_node.set_text_direction(if is_rtl {
                        TextDirection::RightToLeft
                    } else {
                        TextDirection::LeftToRight
                    });
                    if let Some(prev) = prev_run_id {
                        run_node.set_previous_on_line(prev);
                        if let Some((_, prev_node)) =
                            out_nodes.iter_mut().rev().find(|(id, _)| *id == prev)
                        {
                            prev_node.set_next_on_line(node_id);
                        }
                    }
                    prev_run_id = Some(node_id);
                    line_covered_end = line_covered_end.max(last_byte);

                    out_nodes.push((node_id, run_node));
                    child_ids.push(node_id);
                    self.runs.push(TextRunSpan {
                        node_id,
                        byte_range: first_byte..last_byte,
                        char_byte_offsets,
                    });
                }
            }

            // Preserve hard `\n` line break bytes that Parley omits from
            // `line.runs()` so `DocumentRange.GetText(-1)` round-trips exact
            // multiline text and each line boundary stays distinct.
            if line_covered_end < line_range.end {
                let tail = &text[line_covered_end..line_range.end];
                if !tail.is_empty() {
                    let appended = if let Some(last_id) = prev_run_id
                        && let Some(last_span) = self.runs.last_mut()
                        && last_span.node_id == last_id
                        && last_span.byte_range.end == line_covered_end
                        && last_span.char_byte_offsets.len().saturating_sub(1)
                            + tail.chars().count()
                            <= MAX_CHARS_PER_RUN
                        && let Some((_, last_node)) =
                            out_nodes.iter_mut().rev().find(|(id, _)| *id == last_id)
                    {
                        append_tail_to_run(last_node, last_span, tail, line_range.end, breaker);
                        true
                    } else {
                        false
                    };
                    if !appended {
                        let node_id = id_for_run(run_index);
                        run_index = run_index.saturating_add(1);
                        let (mut tail_node, tail_offsets) =
                            build_break_run(tail, cursor_x, line_y0, line_y1, breaker);
                        if let Some(prev) = prev_run_id {
                            tail_node.set_previous_on_line(prev);
                            if let Some((_, prev_node)) =
                                out_nodes.iter_mut().rev().find(|(id, _)| *id == prev)
                            {
                                prev_node.set_next_on_line(node_id);
                            }
                        }
                        out_nodes.push((node_id, tail_node));
                        child_ids.push(node_id);
                        self.runs.push(TextRunSpan {
                            node_id,
                            byte_range: line_covered_end..line_range.end,
                            char_byte_offsets: tail_offsets,
                        });
                    }
                }
            } else if prev_run_id.is_none()
                && line_range.start == line_range.end
                && !child_ids.is_empty()
            {
                // Empty trailing line after a hard `\n`: emit an empty run so
                // a caret at the end of `"line1\n"` sits on the new line.
                let node_id = id_for_run(run_index);
                run_index = run_index.saturating_add(1);
                let empty_run = build_empty_run(cursor_x, line_y0, line_y1);
                out_nodes.push((node_id, empty_run));
                child_ids.push(node_id);
                self.runs.push(TextRunSpan {
                    node_id,
                    byte_range: line_range.start..line_range.end,
                    char_byte_offsets: vec![0],
                });
            }
        }

        // Headless fallback: if no fonts are loaded in `FontContext` and text is
        // non-empty, synthesize deterministic runs directly from `text` so
        // accessibility trees and selection round-trips still function cleanly.
        if child_ids.is_empty() && !text.is_empty() {
            self.build_fallback_text_runs(
                out_nodes,
                &mut child_ids,
                &text,
                font_size,
                padding,
                breaker,
                &mut run_index,
                &mut id_for_run,
            );
        }

        // AccessKit requires at least one empty `Role::TextRun` child for an empty
        // `TextInput` so UIA `ITextProvider` stays active.
        if child_ids.is_empty() {
            let node_id = id_for_run(run_index);
            let empty_run = build_empty_run(
                padding.0,
                padding.1,
                padding.1 + f64::from(font_size * 1.25),
            );
            out_nodes.push((node_id, empty_run));
            child_ids.push(node_id);
            self.runs.push(TextRunSpan {
                node_id,
                byte_range: 0..0,
                char_byte_offsets: vec![0],
            });
        }

        text_input_node.set_children(child_ids);

        if let Some((anchor_byte, focus_byte)) = selection {
            self.set_selection_from_bytes(text_input_node, anchor_byte, focus_byte);
        }
    }

    /// Apply a UTF-8 byte selection `(anchor_byte, focus_byte)` onto
    /// `text_input_node` using the spans generated by the last `build_text_runs`.
    pub fn set_selection_from_bytes(
        &self,
        text_input_node: &mut Node,
        anchor_byte: usize,
        focus_byte: usize,
    ) {
        let anchor = self.byte_to_text_position(anchor_byte);
        let focus = self.byte_to_text_position(focus_byte);
        if let (Some(anchor), Some(focus)) = (anchor, focus) {
            text_input_node.set_text_selection(TextSelection { anchor, focus });
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn build_fallback_text_runs<F>(
        &mut self,
        out_nodes: &mut Vec<(NodeId, Node)>,
        child_ids: &mut Vec<NodeId>,
        text: &str,
        font_size: f32,
        padding: (f64, f64),
        breaker: &dyn WordBreaker,
        run_index: &mut u32,
        id_for_run: &mut F,
    ) where
        F: FnMut(u32) -> NodeId,
    {
        let char_adv = (font_size * 0.55).max(1.0);
        let line_h = f64::from((font_size * 1.3).max(1.0));
        let mut line_y = padding.1;
        let mut byte_cursor = 0usize;

        for segment in text.split_inclusive('\n') {
            let seg_start = byte_cursor;
            byte_cursor += segment.len();
            let chars: Vec<(usize, char)> = segment.char_indices().collect();
            let mut cursor_x = padding.0;
            let mut prev_run_id: Option<NodeId> = None;

            for chunk in chars.chunks(MAX_CHARS_PER_RUN) {
                let first_byte = seg_start + chunk[0].0;
                let (last_rel, last_ch) = chunk[chunk.len() - 1];
                let last_byte = seg_start + last_rel + last_ch.len_utf8();
                let run_slice = &text[first_byte..last_byte];
                let run_start_x = cursor_x;

                let mut char_lengths = Vec::with_capacity(chunk.len());
                let mut char_positions = Vec::with_capacity(chunk.len());
                let mut char_widths = Vec::with_capacity(chunk.len());
                let mut char_byte_offsets = Vec::with_capacity(chunk.len() + 1);
                char_byte_offsets.push(0);

                let mut local_x = 0.0_f32;
                let mut rel_bytes = 0usize;
                for &(_, ch) in chunk {
                    let len = ch.len_utf8();
                    let adv = if ch == '\n' || ch == '\r' {
                        0.0
                    } else {
                        char_adv
                    };
                    rel_bytes += len;
                    char_lengths.push(len as u8);
                    char_positions.push(local_x);
                    char_widths.push(adv);
                    char_byte_offsets.push(rel_bytes);
                    local_x += adv;
                }

                let word_starts = compute_word_starts(breaker, run_slice, &char_byte_offsets);

                cursor_x += f64::from(local_x);
                let node_id = id_for_run(*run_index);
                *run_index = run_index.saturating_add(1);

                let mut run_node = Node::new(Role::TextRun);
                run_node.set_bounds(Rect {
                    x0: run_start_x,
                    y0: line_y,
                    x1: cursor_x.max(run_start_x),
                    y1: line_y + line_h,
                });
                run_node.set_value(run_slice);
                run_node.set_character_lengths(char_lengths);
                run_node.set_character_positions(char_positions);
                run_node.set_character_widths(char_widths);
                if !word_starts.is_empty() {
                    run_node.set_word_starts(word_starts);
                }
                run_node.set_text_direction(TextDirection::LeftToRight);
                if let Some(prev) = prev_run_id {
                    run_node.set_previous_on_line(prev);
                    if let Some((_, prev_node)) =
                        out_nodes.iter_mut().rev().find(|(id, _)| *id == prev)
                    {
                        prev_node.set_next_on_line(node_id);
                    }
                }
                prev_run_id = Some(node_id);

                out_nodes.push((node_id, run_node));
                child_ids.push(node_id);
                self.runs.push(TextRunSpan {
                    node_id,
                    byte_range: first_byte..last_byte,
                    char_byte_offsets,
                });
            }
            line_y += line_h;
        }

        if text.ends_with('\n') {
            let node_id = id_for_run(*run_index);
            *run_index = run_index.saturating_add(1);
            let empty_run = build_empty_run(padding.0, line_y, line_y + line_h);
            out_nodes.push((node_id, empty_run));
            child_ids.push(node_id);
            self.runs.push(TextRunSpan {
                node_id,
                byte_range: text.len()..text.len(),
                char_byte_offsets: vec![0],
            });
        }
    }

    /// Map a UTF-8 byte index in `PlainEditor::raw_text()` to an `accesskit::TextPosition`.
    #[must_use]
    pub fn byte_to_text_position(&self, byte_index: usize) -> Option<TextPosition> {
        let last = self.runs.last()?;
        for span in &self.runs {
            if byte_index < span.byte_range.end {
                let rel = byte_index.saturating_sub(span.byte_range.start);
                let char_idx = span
                    .char_byte_offsets
                    .binary_search(&rel)
                    .unwrap_or_else(|ins| ins.min(span.char_byte_offsets.len().saturating_sub(1)));
                return Some(TextPosition {
                    node: span.node_id,
                    character_index: char_idx,
                });
            }
        }
        Some(TextPosition {
            node: last.node_id,
            character_index: last.char_byte_offsets.len().saturating_sub(1),
        })
    }

    /// Map an `accesskit::TextSelection` (from `Action::SetTextSelection`) back to
    /// `(anchor_byte, focus_byte)` in `PlainEditor::raw_text()`.
    #[must_use]
    pub fn text_selection_to_bytes(&self, selection: &TextSelection) -> Option<(usize, usize)> {
        let anchor = self.text_position_to_byte(selection.anchor)?;
        let focus = self.text_position_to_byte(selection.focus)?;
        Some((anchor, focus))
    }

    /// Map an `accesskit::TextPosition` to a UTF-8 byte index in `PlainEditor::raw_text()`.
    #[must_use]
    pub fn text_position_to_byte(&self, pos: TextPosition) -> Option<usize> {
        let span = self.runs.iter().find(|r| r.node_id == pos.node)?;
        let clamped_idx = pos
            .character_index
            .min(span.char_byte_offsets.len().saturating_sub(1));
        Some(span.byte_range.start + span.char_byte_offsets[clamped_idx])
    }

    /// Inspect all currently mapped `TextRunSpan`s.
    #[must_use]
    pub fn runs(&self) -> &[TextRunSpan] {
        &self.runs
    }
}

fn compute_word_starts(
    breaker: &dyn WordBreaker,
    run_value: &str,
    char_byte_offsets: &[usize],
) -> Vec<u8> {
    breaker
        .word_starts(run_value)
        .into_iter()
        .filter_map(|b| {
            char_byte_offsets
                .binary_search(&b)
                .ok()
                .and_then(|idx| u8::try_from(idx).ok())
        })
        .collect()
}

fn build_empty_run(x: f64, y0: f64, y1: f64) -> Node {
    let mut empty_run = Node::new(Role::TextRun);
    empty_run.set_bounds(Rect {
        x0: x,
        y0,
        x1: x,
        y1,
    });
    empty_run.set_value("");
    empty_run.set_character_lengths([]);
    empty_run.set_character_positions([]);
    empty_run.set_character_widths([]);
    empty_run.set_text_direction(TextDirection::LeftToRight);
    empty_run
}

fn build_break_run(
    tail: &str,
    x: f64,
    y0: f64,
    y1: f64,
    breaker: &dyn WordBreaker,
) -> (Node, Vec<usize>) {
    let mut char_lengths = Vec::with_capacity(tail.chars().count());
    let mut char_positions = Vec::with_capacity(tail.chars().count());
    let mut char_widths = Vec::with_capacity(tail.chars().count());
    let mut char_byte_offsets = Vec::with_capacity(tail.chars().count() + 1);
    char_byte_offsets.push(0);

    let mut rel_bytes = 0usize;
    for ch in tail.chars() {
        let len = ch.len_utf8();
        rel_bytes += len;
        char_lengths.push(len as u8);
        char_positions.push(0.0);
        char_widths.push(0.0);
        char_byte_offsets.push(rel_bytes);
    }

    let word_starts = compute_word_starts(breaker, tail, &char_byte_offsets);
    let mut run_node = Node::new(Role::TextRun);
    run_node.set_bounds(Rect {
        x0: x,
        y0,
        x1: x,
        y1,
    });
    run_node.set_value(tail);
    run_node.set_character_lengths(char_lengths);
    run_node.set_character_positions(char_positions);
    run_node.set_character_widths(char_widths);
    if !word_starts.is_empty() {
        run_node.set_word_starts(word_starts);
    }
    run_node.set_text_direction(TextDirection::LeftToRight);
    (run_node, char_byte_offsets)
}

fn append_tail_to_run(
    node: &mut Node,
    span: &mut TextRunSpan,
    tail: &str,
    new_end: usize,
    breaker: &dyn WordBreaker,
) {
    let mut value = node.value().unwrap_or("").to_owned();
    let mut char_lengths = node.character_lengths().to_vec();
    let mut char_positions = node.character_positions().unwrap_or_default().to_vec();
    let mut char_widths = node.character_widths().unwrap_or_default().to_vec();
    let end_x = char_positions
        .last()
        .copied()
        .zip(char_widths.last().copied())
        .map_or(0.0, |(p, w)| p + w);

    for ch in tail.chars() {
        let len = ch.len_utf8();
        value.push(ch);
        char_lengths.push(len as u8);
        char_positions.push(end_x);
        char_widths.push(0.0);
        span.char_byte_offsets.push(value.len());
    }

    span.byte_range.end = new_end;
    let word_starts = compute_word_starts(breaker, &value, &span.char_byte_offsets);
    node.set_value(value);
    node.set_character_lengths(char_lengths);
    node.set_character_positions(char_positions);
    node.set_character_widths(char_widths);
    if !word_starts.is_empty() {
        node.set_word_starts(word_starts);
    }
}
