//! Pure-Rust bridge between `parley::PlainEditor` layout/selection and
//! `accesskit` `Role::TextRun` child nodes + bidirectional `TextSelection` mapping.

use std::ops::Range;

use accesskit::{Node, NodeId, Rect, Role, TextDirection, TextPosition, TextSelection};
use host_scene::{ColorBrush, DefaultWordBreaker, WordBreaker};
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
        let mut prev_run_id: Option<NodeId> = None;

        for line in layout.lines() {
            let metrics = line.metrics();
            let line_y0 = padding.1 + f64::from(metrics.block_min_coord);
            let line_y1 = padding.1 + f64::from(metrics.block_max_coord);
            let mut cursor_x = padding.0 + f64::from(metrics.offset + metrics.inline_min_coord);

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
                    let mut word_starts: Vec<u8> = Vec::new();
                    let mut char_byte_offsets: Vec<usize> = Vec::with_capacity(chunk.len() + 1);
                    char_byte_offsets.push(0);

                    let first_byte = chunk.first().map_or(0, |c| c.text_range().start);
                    let last_byte = chunk.last().map_or(0, |c| c.text_range().end);
                    let mut local_x = 0.0_f32;
                    let mut prev_was_ws_or_start = true;

                    for cluster in chunk {
                        let range = cluster.text_range();
                        let slice = &text[range.clone()];
                        let advance = cluster.advance();

                        if slice.len() <= usize::from(u8::MAX) {
                            let char_idx = char_lengths.len();
                            let is_ws = slice.chars().all(char::is_whitespace);
                            let starts_word =
                                (cluster.is_word_boundary() || prev_was_ws_or_start) && !is_ws;
                            if starts_word && char_idx <= usize::from(u8::MAX) {
                                word_starts.push(char_idx as u8);
                            }
                            prev_was_ws_or_start = is_ws;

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
                            prev_was_ws_or_start = slice.chars().all(char::is_whitespace);
                        }
                    }

                    cursor_x += f64::from(local_x);
                    let node_id = id_for_run(run_index);
                    run_index = run_index.saturating_add(1);

                    let mut run_node = Node::new(Role::TextRun);
                    run_node.set_bounds(Rect {
                        x0: run_start_x,
                        y0: line_y0,
                        x1: cursor_x.max(run_start_x),
                        y1: line_y1.max(line_y0 + f64::from(font_size)),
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

                    out_nodes.push((node_id, run_node));
                    child_ids.push(node_id);
                    self.runs.push(TextRunSpan {
                        node_id,
                        byte_range: first_byte..last_byte,
                        char_byte_offsets,
                    });
                }
            }
            prev_run_id = None;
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
                &mut run_index,
                &mut id_for_run,
            );
        }

        // AccessKit requires at least one empty `Role::TextRun` child for an empty
        // `TextInput` so UIA `ITextProvider` stays active.
        if child_ids.is_empty() {
            let node_id = id_for_run(run_index);
            let mut empty_run = Node::new(Role::TextRun);
            empty_run.set_bounds(Rect {
                x0: padding.0,
                y0: padding.1,
                x1: padding.0,
                y1: padding.1 + f64::from(font_size * 1.25),
            });
            empty_run.set_value("");
            empty_run.set_character_lengths([]);
            empty_run.set_character_positions([]);
            empty_run.set_character_widths([]);
            empty_run.set_text_direction(TextDirection::LeftToRight);
            out_nodes.push((node_id, empty_run));
            child_ids.push(node_id);
            self.runs.push(TextRunSpan {
                node_id,
                byte_range: 0..0,
                char_byte_offsets: vec![0],
            });
        }

        text_input_node.set_children(child_ids);

        if editor.is_cursor_visible() {
            let sel = editor.raw_selection();
            let anchor = self.byte_to_text_position(sel.anchor().index());
            let focus = self.byte_to_text_position(sel.focus().index());
            if let (Some(anchor), Some(focus)) = (anchor, focus) {
                text_input_node.set_text_selection(TextSelection { anchor, focus });
            }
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
        run_index: &mut u32,
        id_for_run: &mut F,
    ) where
        F: FnMut(u32) -> NodeId,
    {
        let char_adv = (font_size * 0.55).max(1.0);
        let line_h = f64::from((font_size * 1.3).max(1.0));
        let mut line_y = padding.1;
        let mut byte_cursor = 0usize;
        let breaker = DefaultWordBreaker;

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
                    rel_bytes += len;
                    char_lengths.push(len as u8);
                    char_positions.push(local_x);
                    char_widths.push(char_adv);
                    char_byte_offsets.push(rel_bytes);
                    local_x += char_adv;
                }

                let word_byte_starts = breaker.word_starts(run_slice);
                let word_starts: Vec<u8> = word_byte_starts
                    .into_iter()
                    .filter_map(|b| {
                        char_byte_offsets
                            .binary_search(&b)
                            .ok()
                            .and_then(|idx| u8::try_from(idx).ok())
                    })
                    .collect();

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
    }

    /// Map a UTF-8 byte index in `PlainEditor::raw_text()` to an `accesskit::TextPosition`.
    #[must_use]
    pub fn byte_to_text_position(&self, byte_index: usize) -> Option<TextPosition> {
        let last = self.runs.last()?;
        for span in &self.runs {
            if byte_index <= span.byte_range.end {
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
