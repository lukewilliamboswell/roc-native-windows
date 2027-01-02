//! Text editing state (`parley::PlainEditor` + password masking + IME composing
//! guard + pluggable `WordBreaker`).

use std::borrow::Cow;
use std::ops::Range;

use kurbo::Rect;
use parley::setting::Tag;
use parley::{
    Alignment, AlignmentOptions, BoundingBox, FontContext, FontFamily, FontFeature, FontFeatures,
    Layout, LayoutContext, PlainEditor, StyleProperty,
};
use peniko::Color;

use crate::attrs::{TextEditProps, TextSpan, resolve_font_stack};
use crate::types::{ColorBrush, InputMode, TextAlign};

const TABULAR_NUMS_FEATURES: [FontFeature; 1] = [FontFeature::new(Tag::new(b"tnum"), 1)];

/// Default password masking character (`U+2022 BULLET`).
pub const DEFAULT_PASSWORD_MASK: char = '•';

/// Compute the line-number gutter width in logical DIPs for a `prim-text-edit`.
///
/// Returns `0.0` when `props.line_numbers` is `false`. Reserves at least 2 digits
/// so line counts 1–99 do not shift text width while typing line 10, and widens
/// cleanly at 100+, 1000+, etc. Trailing newlines count toward the extra blank
/// final line.
#[must_use]
pub fn text_edit_gutter_width(props: &TextEditProps, text: &str) -> f32 {
    if !props.line_numbers {
        return 0.0;
    }
    let line_count = text.split('\n').count().max(1);
    let digits = (line_count.ilog10() as usize + 1).max(2);
    let width = digits as f64 * (f64::from(props.font_size.max(1.0)) * 0.62) + 16.0;
    width.ceil() as f32
}

/// Logical `(line_number, baseline)` rows for gutter rendering of `layout`.
///
/// Soft-wrapped continuation rows (`line_start > 0 && text.as_bytes()[line_start - 1] != b'\n'`)
/// are skipped so wrapped lines never bump the logical line number. A trailing
/// `'\n'` always appends an extra blank final line number even when the shaped
/// layout omits a zero-glyph trailing line.
#[must_use]
pub fn text_edit_gutter_rows(
    layout: &Layout<ColorBrush>,
    text: &str,
    font_size: f32,
) -> Vec<(usize, f32)> {
    let text_bytes = text.as_bytes();
    let total_logical = 1 + text_bytes.iter().filter(|&&b| b == b'\n').count();
    let mut rows = Vec::new();
    let mut last_logical = 0usize;
    let mut last_baseline = 0.0_f32;
    let mut last_line_step = (font_size.max(1.0) * 1.2).max(12.0);
    let mut saw_any_line = false;

    for line in layout.lines() {
        let metrics = line.metrics();
        last_baseline = metrics.baseline;
        if metrics.line_height > 1.0 {
            last_line_step = metrics.line_height;
        }
        saw_any_line = true;

        let line_start = line.text_range().start;
        if line_start > 0 && text_bytes.get(line_start - 1) != Some(&b'\n') {
            continue;
        }
        let prefix_end = line_start.min(text_bytes.len());
        let logical_line = 1 + text_bytes[..prefix_end]
            .iter()
            .filter(|&&b| b == b'\n')
            .count();
        rows.push((logical_line, metrics.baseline));
        last_logical = logical_line;
    }

    if !saw_any_line {
        rows.push((1, 0.0));
        last_logical = 1;
    }

    if text_bytes.ends_with(b"\n") && last_logical < total_logical {
        let missing = total_logical - last_logical;
        for step in 1..=missing {
            rows.push((
                last_logical + step,
                last_baseline + last_line_step * step as f32,
            ));
        }
    }

    rows
}

/// Pluggable word-boundary breaker for Ctrl+Left/Right navigation and a11y
/// word-start metadata.
///
/// `host-scene` ships `DefaultWordBreaker` (pure Rust, zero OS dependencies).
/// Phase 2 host code on Windows can implement this trait over system `icu.dll`
/// (`ubrk_open`) without pulling in `parley/complex-scripts` (+2.93 MiB).
pub trait WordBreaker {
    /// Return the UTF-8 byte offset of the previous word boundary strictly before
    /// `byte_index` (or `0` when at the start).
    fn prev_word_boundary(&self, text: &str, byte_index: usize) -> usize;

    /// Return the UTF-8 byte offset of the next word boundary strictly after
    /// `byte_index` (or `text.len()` when at the end).
    fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize;

    /// Return sorted UTF-8 byte offsets of all word starts within `text`.
    fn word_starts(&self, text: &str) -> Vec<usize> {
        let mut starts = Vec::new();
        let mut idx = 0;
        while idx < text.len() {
            let next = self.next_word_boundary(text, idx);
            if next <= idx {
                break;
            }
            let slice = &text[idx..next];
            if let Some((offset, _)) = slice.char_indices().find(|(_, c)| !c.is_whitespace()) {
                starts.push(idx + offset);
            }
            idx = next;
        }
        starts
    }
}

/// Pure-Rust UAX #29-inspired word-boundary breaker.
///
/// Groups Unicode alphabetic/numeric/underscore word runs (handling internal
/// apostrophes like `don't`), treats CJK ideographs/kana individually so
/// navigation stays usable without a 3 MiB segmentation table, groups
/// punctuation runs, and skips whitespace cleanly.
#[derive(Clone, Copy, Debug, Default)]
pub struct DefaultWordBreaker;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CharClass {
    Whitespace,
    Word,
    Cjk,
    Punct,
}

fn classify_char(ch: char) -> CharClass {
    if ch.is_whitespace() {
        CharClass::Whitespace
    } else if is_cjk_char(ch) {
        CharClass::Cjk
    } else if ch.is_alphanumeric() || ch == '_' {
        CharClass::Word
    } else {
        CharClass::Punct
    }
}

fn is_cjk_char(ch: char) -> bool {
    matches!(
        ch as u32,
        0x3040..=0x309F // Hiragana
            | 0x30A0..=0x30FF // Katakana
            | 0x3400..=0x4DBF // CJK Unified Ideographs Extension A
            | 0x4E00..=0x9FFF // CJK Unified Ideographs
            | 0xF900..=0xFAFF // CJK Compatibility Ideographs
            | 0x20000..=0x2A6DF // CJK Extension B
    )
}

impl WordBreaker for DefaultWordBreaker {
    fn prev_word_boundary(&self, text: &str, byte_index: usize) -> usize {
        let clamped = clamp_char_boundary(text, byte_index);
        if clamped == 0 {
            return 0;
        }
        let prefix = &text[..clamped];
        let mut iter = prefix.char_indices().rev().peekable();

        // Skip trailing whitespace before the caret.
        while let Some(&(_, ch)) = iter.peek() {
            if classify_char(ch) == CharClass::Whitespace {
                iter.next();
            } else {
                break;
            }
        }

        let Some((mut boundary, first_ch)) = iter.next() else {
            return 0;
        };
        let target_class = classify_char(first_ch);
        if target_class == CharClass::Cjk {
            return boundary;
        }

        while let Some(&(pos, ch)) = iter.peek() {
            let cls = classify_char(ch);
            if cls == target_class {
                boundary = pos;
                iter.next();
            } else if target_class == CharClass::Word && (ch == '\'' || ch == '\u{2019}') {
                // Keep internal apostrophe (`don't`) joined with preceding word chars.
                let before = &prefix[..pos];
                if before
                    .chars()
                    .next_back()
                    .is_some_and(|prev| classify_char(prev) == CharClass::Word)
                {
                    boundary = pos;
                    iter.next();
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        boundary
    }

    fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize {
        let clamped = clamp_char_boundary(text, byte_index);
        if clamped >= text.len() {
            return text.len();
        }
        let suffix = &text[clamped..];
        let mut iter = suffix.char_indices().peekable();

        // Skip leading whitespace from the caret.
        while let Some(&(_, ch)) = iter.peek() {
            if classify_char(ch) == CharClass::Whitespace {
                iter.next();
            } else {
                break;
            }
        }

        let Some((start_rel, first_ch)) = iter.next() else {
            return text.len();
        };
        let mut end_rel = start_rel + first_ch.len_utf8();
        let target_class = classify_char(first_ch);
        if target_class == CharClass::Cjk {
            return clamped + end_rel;
        }

        while let Some(&(pos, ch)) = iter.peek() {
            let cls = classify_char(ch);
            if cls == target_class {
                end_rel = pos + ch.len_utf8();
                iter.next();
            } else if target_class == CharClass::Word && (ch == '\'' || ch == '\u{2019}') {
                let after = &suffix[pos + ch.len_utf8()..];
                if after
                    .chars()
                    .next()
                    .is_some_and(|next| classify_char(next) == CharClass::Word)
                {
                    end_rel = pos + ch.len_utf8();
                    iter.next();
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        clamped + end_rel
    }
}

/// Clamp `idx` down to a valid UTF-8 character boundary within `s`.
#[must_use]
pub fn clamp_char_boundary(s: &str, idx: usize) -> usize {
    let mut i = idx.min(s.len());
    while i > 0 && !s.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// Convert a UTF-16 code-unit offset (e.g. Windows `GCS_CURSORPOS`) into a UTF-8
/// byte offset inside `utf8_str`.
#[must_use]
pub fn utf16_units_to_utf8_byte(utf8_str: &str, utf16_offset: usize) -> usize {
    let mut units = 0usize;
    for (byte_idx, ch) in utf8_str.char_indices() {
        if units >= utf16_offset {
            return byte_idx;
        }
        units += ch.len_utf16();
    }
    utf8_str.len()
}

/// Convert a Unicode scalar (character) index into a UTF-8 byte offset inside `s`,
/// clamping to `s.len()`.
#[must_use]
pub fn char_idx_to_utf8_byte(s: &str, char_idx: usize) -> usize {
    s.char_indices().nth(char_idx).map_or(s.len(), |(b, _)| b)
}

/// Convert a UTF-8 byte offset inside `s` (clamped down to a valid character boundary)
/// into a Unicode scalar (character) index.
#[must_use]
pub fn utf8_byte_to_char_idx(s: &str, byte_idx: usize) -> usize {
    let clamped = clamp_char_boundary(s, byte_idx);
    s[..clamped].chars().count()
}

/// Truncate `s` to at most `max_chars` Unicode scalar values without splitting
/// multi-byte UTF-8 sequences.
#[must_use]
pub fn truncate_scalars(s: &str, max_chars: usize) -> &str {
    match s.char_indices().nth(max_chars) {
        Some((byte_idx, _)) => &s[..byte_idx],
        None => s,
    }
}

/// Retained text-editor state for a `prim-text-edit` node.
///
/// Unifies plain-text editing (`parley::PlainEditor<ColorBrush>`), password
/// masking (`InputMode::Password`), and the IME composition guard
/// (`models/scene_input.qnt`).
pub struct TextEditState {
    editor: PlainEditor<ColorBrush>,
    mode: InputMode,
    multiline: bool,
    read_only: bool,
    enabled: bool,
    mask_char: char,
    /// Real secret text when `mode == InputMode::Password`.
    secret: String,
    /// Character-index `(anchor, focus)` selection mirror for `Password` mode
    /// (ensures password editing stays exact even in zero-font headless tests).
    password_sel: (usize, usize),
    /// Fallback byte selection `(anchor, focus)` for zero-font headless tests
    /// where Parley has no shaped glyphs to anchor cursors against.
    fallback_selection: Option<(usize, usize)>,
    /// Active IME session flag (true from `ime_start_composition` until `ime_end_composition`,
    /// or while `editor.is_composing()`).
    ime_active: bool,
    /// Deferred controlled `value` pushed from Roc while IME composition was active.
    pending_controlled_value: Option<String>,
    /// Deferred controlled `selection-range` pushed from Roc while IME composition was active.
    pending_controlled_selection: Option<(usize, usize)>,
    /// Last emitted Unicode scalar `(anchor, focus)` selection watermark for `SelectionChange`.
    last_reported_selection: (usize, usize),
    /// Observer counters (useful for invariants and diagnostics).
    ime_deferred_count: usize,
    ime_settled_count: usize,
    ime_selection_deferred_count: usize,
    ime_selection_settled_count: usize,
    /// Cached styling and constraints to avoid redundant editor style rebuilds.
    font_family: String,
    font_size: f32,
    color: Color,
    align: TextAlign,
    tabular: bool,
    max_length: Option<u32>,
    width: Option<f32>,
    scale: f32,
}

impl std::fmt::Debug for TextEditState {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TextEditState")
            .field("mode", &self.mode)
            .field("multiline", &self.multiline)
            .field("read_only", &self.read_only)
            .field("enabled", &self.enabled)
            .field("is_composing", &self.is_composing())
            .field(
                "has_pending_controlled_value",
                &self.pending_controlled_value.is_some(),
            )
            .field(
                "has_pending_controlled_selection",
                &self.pending_controlled_selection.is_some(),
            )
            .field("align", &self.align)
            .field("tabular", &self.tabular)
            .field("max_length", &self.max_length)
            .field("committed_len", &self.committed_text().len())
            .finish()
    }
}

impl TextEditState {
    /// Construct a new `TextEditState` from initial `TextEditProps`.
    #[must_use]
    pub fn new(props: &TextEditProps) -> Self {
        let mut editor = PlainEditor::new(props.font_size.max(1.0));
        editor.set_alignment(text_align_to_parley(props.align));
        apply_editor_styles(
            &mut editor,
            &props.font_family,
            props.font_size,
            props.color,
            props.tabular,
        );
        let mut state = Self {
            editor,
            mode: props.input_mode,
            multiline: props.multiline,
            read_only: props.read_only,
            enabled: props.enabled,
            mask_char: DEFAULT_PASSWORD_MASK,
            secret: String::new(),
            password_sel: (0, 0),
            fallback_selection: None,
            ime_active: false,
            pending_controlled_value: None,
            pending_controlled_selection: None,
            last_reported_selection: (0, 0),
            ime_deferred_count: 0,
            ime_settled_count: 0,
            ime_selection_deferred_count: 0,
            ime_selection_settled_count: 0,
            font_family: props.font_family.clone(),
            font_size: props.font_size,
            color: props.color,
            align: props.align,
            tabular: props.tabular,
            max_length: props.max_length,
            width: None,
            scale: 1.0,
        };
        if !props.value.is_empty() {
            state.set_value_immediate(&props.value);
        }
        state.last_reported_selection = state.selection_char_range();
        state
    }

    /// Reconcile style and configuration properties from `TextEditProps`
    /// (excluding controlled `value` and `selection_range`, which go through
    /// `sync_controlled_value` and `sync_controlled_selection`).
    pub fn apply_props(
        &mut self,
        props: &TextEditProps,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.multiline = props.multiline;
        self.read_only = props.read_only;
        self.enabled = props.enabled;
        self.max_length = props.max_length;

        if self.align != props.align {
            self.align = props.align;
            self.editor.set_alignment(text_align_to_parley(self.align));
        }

        let style_changed = self.font_family != props.font_family
            || (self.font_size - props.font_size).abs() > f32::EPSILON
            || self.color != props.color
            || self.tabular != props.tabular;
        if style_changed {
            self.font_family.clone_from(&props.font_family);
            self.font_size = props.font_size;
            self.color = props.color;
            self.tabular = props.tabular;
            apply_editor_styles(
                &mut self.editor,
                &self.font_family,
                self.font_size,
                self.color,
                self.tabular,
            );
        }

        if self.mode != props.input_mode {
            let current_text = self.committed_text();
            self.mode = props.input_mode;
            self.set_value_immediate(&current_text);
        }

        self.editor.refresh_layout(font_cx, layout_cx);
    }

    /// Update layout width and DPI scale on the underlying `PlainEditor`.
    pub fn set_layout_metrics(
        &mut self,
        width: Option<f32>,
        scale: f32,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        let width_changed = self.width != width;
        let scale_changed = (self.scale - scale).abs() > f32::EPSILON;
        if width_changed {
            self.width = width;
            self.editor.set_width(width);
        }
        if scale_changed {
            self.scale = scale;
            self.editor.set_scale(scale);
        }
        if width_changed || scale_changed {
            self.editor.refresh_layout(font_cx, layout_cx);
        }
    }

    /// Current input mode (`Plain` or `Password`).
    #[must_use]
    pub const fn input_mode(&self) -> InputMode {
        self.mode
    }

    /// Whether this editor accepts newlines.
    #[must_use]
    pub const fn is_multiline(&self) -> bool {
        self.multiline
    }

    /// Whether this editor blocks user mutations while allowing focus, selection, and copy.
    #[must_use]
    pub const fn is_read_only(&self) -> bool {
        self.read_only
    }

    /// Whether this editor is currently enabled.
    #[must_use]
    pub const fn is_enabled(&self) -> bool {
        self.enabled
    }

    /// Current horizontal text alignment.
    #[must_use]
    pub const fn align(&self) -> TextAlign {
        self.align
    }

    /// Whether OpenType tabular numerals (`tnum=1`) are active.
    #[must_use]
    pub const fn is_tabular(&self) -> bool {
        self.tabular
    }

    /// Optional Unicode scalar maximum length cap.
    #[must_use]
    pub const fn max_length(&self) -> Option<u32> {
        self.max_length
    }

    /// True if an IME composition session or preedit range is active.
    #[must_use]
    pub fn is_composing(&self) -> bool {
        self.ime_active || self.editor.is_composing()
    }

    /// True if a controlled value sync from Roc is deferred waiting for IME end.
    #[must_use]
    pub fn has_pending_controlled_sync(&self) -> bool {
        self.pending_controlled_value.is_some()
    }

    /// True if a controlled selection sync from Roc is deferred waiting for IME end.
    #[must_use]
    pub fn has_pending_controlled_selection(&self) -> bool {
        self.pending_controlled_selection.is_some()
    }

    /// Number of controlled syncs deferred while IME was composing.
    #[must_use]
    pub const fn ime_deferred_count(&self) -> usize {
        self.ime_deferred_count
    }

    /// Number of deferred controlled syncs settled on IME commit/end.
    #[must_use]
    pub const fn ime_settled_count(&self) -> usize {
        self.ime_settled_count
    }

    /// Number of controlled selection syncs deferred while IME was composing.
    #[must_use]
    pub const fn ime_selection_deferred_count(&self) -> usize {
        self.ime_selection_deferred_count
    }

    /// Number of deferred controlled selection syncs settled on IME commit/end.
    #[must_use]
    pub const fn ime_selection_settled_count(&self) -> usize {
        self.ime_selection_settled_count
    }

    /// Return the committed text (the real secret in `Password` mode; committed
    /// text excluding any active IME preedit in `Plain` mode).
    #[must_use]
    pub fn committed_text(&self) -> String {
        match self.mode {
            InputMode::Plain => self.editor.text().to_string(),
            InputMode::Password => self.secret.clone(),
        }
    }

    /// Return the raw displayed buffer (masked bullets in `Password` mode;
    /// committed + active preedit in `Plain` mode).
    #[must_use]
    pub fn displayed_text(&self) -> &str {
        self.editor.raw_text()
    }

    /// Access the underlying `PlainEditor` (read-only).
    #[must_use]
    pub fn editor(&self) -> &PlainEditor<ColorBrush> {
        &self.editor
    }

    /// Access the underlying `PlainEditor` (mutable, e.g. for `ParleyAccessBridge`).
    pub fn editor_mut(&mut self) -> &mut PlainEditor<ColorBrush> {
        &mut self.editor
    }

    /// Reconcile a controlled `value` attribute from Roc.
    ///
    /// **IME composition invariant (`models/scene_input.qnt`):**
    /// Never overwrites the editor buffer while `is_composing()` is true; instead
    /// records `pending_controlled_value` and applies it cleanly on
    /// `ime_end_composition`.
    ///
    /// Returns `true` if the editor content changed immediately, `false` if
    /// deferred or unchanged.
    pub fn sync_controlled_value(
        &mut self,
        value: &str,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if self.is_composing() {
            self.pending_controlled_value = Some(value.to_owned());
            self.ime_deferred_count += 1;
            return false;
        }
        if self.committed_text() == value {
            return false;
        }
        self.set_value_immediate(value);
        self.editor.refresh_layout(font_cx, layout_cx);
        true
    }

    /// Reconcile a controlled `selection-range` attribute from Roc (Unicode scalar indices).
    ///
    /// **IME composition invariant (`models/scene_input.qnt`):**
    /// Never clobbers active IME composition while `is_composing()` is true; instead
    /// records `pending_controlled_selection` and settles it cleanly on
    /// `ime_end_composition`.
    ///
    /// Returns `true` if the selection changed immediately, `false` if deferred
    /// or unchanged.
    pub fn sync_controlled_selection(
        &mut self,
        range: (usize, usize),
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if self.is_composing() {
            self.pending_controlled_selection = Some(range);
            self.ime_selection_deferred_count += 1;
            return false;
        }
        let max_c = self.committed_char_count();
        let clamped = (range.0.min(max_c), range.1.min(max_c));
        if self.selection_char_range() == clamped {
            self.last_reported_selection = clamped;
            return false;
        }
        self.select_char_range(clamped.0, clamped.1, font_cx, layout_cx);
        self.last_reported_selection = self.selection_char_range();
        true
    }

    /// If not currently in an IME composition session and the Unicode scalar
    /// `(anchor, focus)` selection differs from the last emitted watermark,
    /// advance the watermark and return `Some((anchor, focus))`.
    ///
    /// Returns `None` while `is_composing()` is true so `SelectionChange` events
    /// are deferred until IME composition ends.
    pub fn take_selection_change(&mut self) -> Option<(usize, usize)> {
        if self.is_composing() {
            return None;
        }
        let current = self.selection_char_range();
        if current != self.last_reported_selection {
            self.last_reported_selection = current;
            Some(current)
        } else {
            None
        }
    }

    fn set_value_immediate(&mut self, value: &str) {
        self.fallback_selection = None;
        let sanitized = self.sanitize_input(value);
        match self.mode {
            InputMode::Plain => {
                self.secret.clear();
                self.password_sel = (0, 0);
                self.editor.set_text(&sanitized);
            }
            InputMode::Password => {
                self.secret = sanitized;
                let char_len = self.secret.chars().count();
                self.password_sel = (char_len, char_len);
                let masked: String = std::iter::repeat_n(self.mask_char, char_len).collect();
                self.editor.set_text(&masked);
            }
        }
        self.last_reported_selection = self.selection_char_range();
    }

    fn committed_char_count(&self) -> usize {
        match self.mode {
            InputMode::Plain => self.editor.text().chars().count(),
            InputMode::Password => self.secret.chars().count(),
        }
    }

    fn allowed_insert_chars(&self) -> Option<usize> {
        let cap = self.max_length? as usize;
        let current = self.committed_char_count();
        let selected = self.selected_char_count();
        let remaining = current.saturating_sub(selected);
        Some(cap.saturating_sub(remaining))
    }

    fn replace_selection_with_capped(
        &mut self,
        capped: &str,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        match self.mode {
            InputMode::Plain => {
                if let Some((a, f)) = self.fallback_selection.take() {
                    let mut updated = self.editor.raw_text().to_owned();
                    let start = clamp_char_boundary(&updated, a.min(f).min(updated.len()));
                    let end = clamp_char_boundary(&updated, a.max(f).min(updated.len()));
                    updated.replace_range(start..end, capped);
                    let next_byte = start + capped.len();
                    self.editor.set_text(&updated);
                    self.select_byte_range(next_byte, next_byte, font_cx, layout_cx);
                } else {
                    self.editor
                        .driver(font_cx, layout_cx)
                        .insert_or_replace_selection(capped);
                }
            }
            InputMode::Password => {
                self.fallback_selection = None;
                let sel = self.password_selection_char_range();
                let start_b = self.secret_char_to_byte(sel.start);
                let end_b = self.secret_char_to_byte(sel.end);
                self.secret.replace_range(start_b..end_b, capped);
                let inserted_chars = capped.chars().count();
                let next_pos = sel.start + inserted_chars;
                self.password_sel = (next_pos, next_pos);
                let masked: String =
                    std::iter::repeat_n(self.mask_char, self.secret.chars().count()).collect();
                self.editor.set_text(&masked);
                let byte_pos = next_pos * self.mask_len();
                self.editor
                    .driver(font_cx, layout_cx)
                    .select_byte_range(byte_pos, byte_pos);
            }
        }
    }

    fn sanitize_input(&self, text: &str) -> String {
        if self.multiline {
            text.replace("\r\n", "\n").replace('\r', "\n")
        } else {
            text.chars()
                .filter(|&c| c != '\r' && c != '\n')
                .collect::<String>()
        }
    }

    /// Insert or replace the current selection with user text, enforcing
    /// `max_length` by Unicode scalar count. Returns `true` if text changed.
    pub fn insert_str(
        &mut self,
        text: &str,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if !self.enabled || self.read_only || text.is_empty() {
            return false;
        }
        let sanitized = self.sanitize_input(text);
        if sanitized.is_empty() {
            return false;
        }
        let capped = match self.allowed_insert_chars() {
            Some(0) => return false,
            Some(limit) => truncate_scalars(&sanitized, limit),
            None => sanitized.as_str(),
        };
        if capped.is_empty() {
            return false;
        }
        self.replace_selection_with_capped(capped, font_cx, layout_cx);
        true
    }

    /// Replace the current selection (including with empty text), enforcing
    /// `max_length` by Unicode scalar count. Used by `Action::ReplaceSelectedText`
    /// from accessibility clients and cut operations.
    pub fn replace_selected_text(
        &mut self,
        text: &str,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if !self.enabled || self.read_only {
            return false;
        }
        let sanitized = self.sanitize_input(text);
        let capped = match self.allowed_insert_chars() {
            Some(limit) => truncate_scalars(&sanitized, limit),
            None => sanitized.as_str(),
        };
        if !sanitized.is_empty() && capped.is_empty() && self.selected_char_count() == 0 {
            return false;
        }
        let before = self.committed_text();
        self.replace_selection_with_capped(capped, font_cx, layout_cx);
        self.committed_text() != before
    }

    /// Delete one character (or active selection) backward.
    pub fn backspace(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if !self.enabled || self.read_only {
            return false;
        }
        self.fallback_selection = None;
        let before = self.committed_text();
        match self.mode {
            InputMode::Plain => {
                self.editor.driver(font_cx, layout_cx).backdelete();
            }
            InputMode::Password => {
                let sel = self.password_selection_char_range();
                let next_pos = if sel.is_empty() {
                    if sel.start > 0 {
                        let start_b = self.secret_char_to_byte(sel.start - 1);
                        let end_b = self.secret_char_to_byte(sel.start);
                        self.secret.replace_range(start_b..end_b, "");
                        sel.start - 1
                    } else {
                        0
                    }
                } else {
                    let start_b = self.secret_char_to_byte(sel.start);
                    let end_b = self.secret_char_to_byte(sel.end);
                    self.secret.replace_range(start_b..end_b, "");
                    sel.start
                };
                self.password_sel = (next_pos, next_pos);
                let masked: String =
                    std::iter::repeat_n(self.mask_char, self.secret.chars().count()).collect();
                self.editor.set_text(&masked);
                let byte_pos = next_pos * self.mask_len();
                self.editor
                    .driver(font_cx, layout_cx)
                    .select_byte_range(byte_pos, byte_pos);
            }
        }
        self.committed_text() != before
    }

    /// Delete one character (or active selection) forward.
    pub fn delete(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        if !self.enabled || self.read_only {
            return false;
        }
        self.fallback_selection = None;
        let before = self.committed_text();
        match self.mode {
            InputMode::Plain => {
                self.editor.driver(font_cx, layout_cx).delete();
            }
            InputMode::Password => {
                let sel = self.password_selection_char_range();
                if sel.is_empty() {
                    let total_chars = self.secret.chars().count();
                    if sel.start < total_chars {
                        let start_b = self.secret_char_to_byte(sel.start);
                        let end_b = self.secret_char_to_byte(sel.start + 1);
                        self.secret.replace_range(start_b..end_b, "");
                    }
                } else {
                    let start_b = self.secret_char_to_byte(sel.start);
                    let end_b = self.secret_char_to_byte(sel.end);
                    self.secret.replace_range(start_b..end_b, "");
                }
                self.password_sel = (sel.start, sel.start);
                let masked: String =
                    std::iter::repeat_n(self.mask_char, self.secret.chars().count()).collect();
                self.editor.set_text(&masked);
                let byte_pos = sel.start * self.mask_len();
                self.editor
                    .driver(font_cx, layout_cx)
                    .select_byte_range(byte_pos, byte_pos);
            }
        }
        self.committed_text() != before
    }

    /// Move caret left (or extend selection if `extend`).
    pub fn move_left(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        if self.mode == InputMode::Password {
            let (anchor, focus) = self.password_sel;
            let next_focus = focus.saturating_sub(1);
            self.password_sel = if extend {
                (anchor, next_focus)
            } else {
                (next_focus, next_focus)
            };
        }
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_left();
        } else {
            drv.move_left();
        }
    }

    /// Move caret right (or extend selection if `extend`).
    pub fn move_right(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        if self.mode == InputMode::Password {
            let max_chars = self.secret.chars().count();
            let (anchor, focus) = self.password_sel;
            let next_focus = (focus + 1).min(max_chars);
            self.password_sel = if extend {
                (anchor, next_focus)
            } else {
                (next_focus, next_focus)
            };
        }
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_right();
        } else {
            drv.move_right();
        }
    }

    /// Move caret left by one word using `breaker`.
    ///
    /// In `Password` mode, clamps to the start of the field so word boundaries
    /// in the secret are never leaked.
    pub fn move_word_left(
        &mut self,
        extend: bool,
        breaker: &dyn WordBreaker,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        if self.mode == InputMode::Password {
            let anchor_chars = self.password_sel.0;
            self.password_sel = if extend { (anchor_chars, 0) } else { (0, 0) };
            let anchor_bytes = anchor_chars * self.mask_len();
            let mut drv = self.editor.driver(font_cx, layout_cx);
            if extend {
                drv.select_byte_range(anchor_bytes, 0);
            } else {
                drv.select_byte_range(0, 0);
            }
            return;
        }
        let sel = self.editor.raw_selection();
        let anchor = sel.anchor().index();
        let focus = sel.focus().index();
        let target = breaker.prev_word_boundary(self.editor.raw_text(), focus);
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_byte_range(anchor, target);
        } else {
            drv.select_byte_range(target, target);
        }
    }

    /// Move caret right by one word using `breaker`.
    ///
    /// In `Password` mode, clamps to the end of the field so word boundaries
    /// in the secret are never leaked.
    pub fn move_word_right(
        &mut self,
        extend: bool,
        breaker: &dyn WordBreaker,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        if self.mode == InputMode::Password {
            let max_chars = self.secret.chars().count();
            let anchor_chars = self.password_sel.0;
            self.password_sel = if extend {
                (anchor_chars, max_chars)
            } else {
                (max_chars, max_chars)
            };
            let anchor_bytes = anchor_chars * self.mask_len();
            let end_bytes = max_chars * self.mask_len();
            let mut drv = self.editor.driver(font_cx, layout_cx);
            if extend {
                drv.select_byte_range(anchor_bytes, end_bytes);
            } else {
                drv.select_byte_range(end_bytes, end_bytes);
            }
            return;
        }
        let sel = self.editor.raw_selection();
        let anchor = sel.anchor().index();
        let focus = sel.focus().index();
        let target = breaker.next_word_boundary(self.editor.raw_text(), focus);
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_byte_range(anchor, target);
        } else {
            drv.select_byte_range(target, target);
        }
    }

    /// Move caret up one line (multiline).
    pub fn move_up(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_up();
        } else {
            drv.move_up();
        }
    }

    /// Move caret down one line (multiline).
    pub fn move_down(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_down();
        } else {
            drv.move_down();
        }
    }

    /// Move caret to line start (`Home`).
    pub fn move_home(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_to_line_start();
        } else {
            drv.move_to_line_start();
        }
    }

    /// Move caret to line end (`End`).
    pub fn move_end(
        &mut self,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.select_to_line_end();
        } else {
            drv.move_to_line_end();
        }
    }

    /// Select all text in the editor.
    pub fn select_all(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        if self.mode == InputMode::Password {
            self.password_sel = (0, self.secret.chars().count());
        }
        self.editor.driver(font_cx, layout_cx).select_all();
        let len = self.editor.raw_text().len();
        self.fallback_selection =
            (self.editor.raw_selection().text_range().is_empty() && len > 0).then_some((0, len));
    }

    /// Select a Unicode scalar (character) range inside `committed_text()`,
    /// clamping both `anchor` and `focus` safely to valid UTF-8 boundaries.
    pub fn select_char_range(
        &mut self,
        anchor: usize,
        focus: usize,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        match self.mode {
            InputMode::Password => {
                let max_c = self.secret.chars().count();
                let a = anchor.min(max_c);
                let f = focus.min(max_c);
                let mask_len = self.mask_len();
                self.select_byte_range(a * mask_len, f * mask_len, font_cx, layout_cx);
            }
            InputMode::Plain => {
                let text = self.editor.raw_text();
                let a_byte = char_idx_to_utf8_byte(text, anchor);
                let f_byte = char_idx_to_utf8_byte(text, focus);
                self.select_byte_range(a_byte, f_byte, font_cx, layout_cx);
            }
        }
    }

    /// Select a UTF-8 byte range inside `displayed_text()`.
    pub fn select_byte_range(
        &mut self,
        anchor: usize,
        focus: usize,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let text_len = self.editor.raw_text().len();
        let a = clamp_char_boundary(self.editor.raw_text(), anchor.min(text_len));
        let f = clamp_char_boundary(self.editor.raw_text(), focus.min(text_len));
        if self.mode == InputMode::Password {
            let max_c = self.secret.chars().count();
            self.password_sel = (
                self.masked_byte_to_char_idx(a).min(max_c),
                self.masked_byte_to_char_idx(f).min(max_c),
            );
        }
        self.editor
            .driver(font_cx, layout_cx)
            .select_byte_range(a, f);
        let sel = self.editor.raw_selection();
        if sel.anchor().index() != a || sel.focus().index() != f {
            self.fallback_selection = Some((a, f));
        }
    }

    /// Move caret to a local point inside the editor.
    pub fn move_to_point(
        &mut self,
        x: f32,
        y: f32,
        extend: bool,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        self.fallback_selection = None;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if extend {
            drv.extend_selection_to_point(x, y);
        } else {
            drv.move_to_point(x, y);
        }
    }

    /// Handle `WM_IME_STARTCOMPOSITION`.
    pub fn ime_start_composition(&mut self) {
        if self.mode == InputMode::Password || !self.enabled || self.read_only {
            return;
        }
        self.ime_active = true;
    }

    /// Handle `GCS_COMPSTR` + `GCS_CURSORPOS` during IME composition.
    ///
    /// Routes empty preedit strings to `clear_compose()` so `PlainEditorDriver::set_compose`'s
    /// non-empty assertion is never tripped.
    pub fn ime_preedit(
        &mut self,
        preedit: &str,
        cursor_bytes: Option<(usize, usize)>,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) {
        if self.mode == InputMode::Password || !self.enabled || self.read_only {
            return;
        }
        self.ime_active = true;
        let mut drv = self.editor.driver(font_cx, layout_cx);
        if preedit.is_empty() {
            drv.clear_compose();
        } else {
            let clamped = cursor_bytes.map(|(a, b)| {
                let a = clamp_char_boundary(preedit, a);
                let b = clamp_char_boundary(preedit, b);
                (a.min(b), a.max(b))
            });
            drv.set_compose(preedit, clamped);
        }
    }

    /// Handle `GCS_RESULTSTR` during IME composition.
    ///
    /// Clears any preedit range, inserts the committed text (enforcing
    /// `max_length` on the committed text without truncating preedit), and drops
    /// any stale pre-commit deferred controlled value/selection (since user input
    /// supersedes them).
    pub fn ime_commit(
        &mut self,
        result: &str,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> String {
        if self.mode == InputMode::Password || !self.enabled || self.read_only {
            return self.committed_text();
        }
        self.fallback_selection = None;
        let sanitized = self.sanitize_input(result);
        self.editor.driver(font_cx, layout_cx).clear_compose();
        let capped = match self.allowed_insert_chars() {
            Some(limit) => truncate_scalars(&sanitized, limit),
            None => sanitized.as_str(),
        };
        if !capped.is_empty() {
            self.editor
                .driver(font_cx, layout_cx)
                .insert_or_replace_selection(capped);
        }
        if self.pending_controlled_value.take().is_some() {
            self.ime_settled_count += 1;
        }
        if self.pending_controlled_selection.take().is_some() {
            self.ime_selection_settled_count += 1;
        }
        self.committed_text()
    }

    /// Handle `WM_IME_ENDCOMPOSITION` (composition finished or cancelled).
    ///
    /// Clears any lingering preedit and settles any deferred controlled value and
    /// deferred controlled selection so deferred Roc updates are never lost
    /// (`!imeDroppedPending`).
    pub fn ime_end_composition(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> bool {
        self.ime_active = false;
        let mut changed = false;
        if self.editor.is_composing() {
            self.editor.driver(font_cx, layout_cx).clear_compose();
            changed = true;
        }
        if let Some(pending) = self.pending_controlled_value.take() {
            self.ime_settled_count += 1;
            if self.committed_text() != pending {
                self.set_value_immediate(&pending);
                self.editor.refresh_layout(font_cx, layout_cx);
                changed = true;
            }
        }
        if let Some(pending_sel) = self.pending_controlled_selection.take() {
            self.ime_selection_settled_count += 1;
            let max_c = self.committed_char_count();
            let clamped = (pending_sel.0.min(max_c), pending_sel.1.min(max_c));
            if self.selection_char_range() != clamped {
                self.select_char_range(clamped.0, clamped.1, font_cx, layout_cx);
                changed = true;
            }
            self.last_reported_selection = self.selection_char_range();
        }
        changed
    }

    /// Return the current caret geometry in editor-local coordinates.
    pub fn cursor_geometry(
        &mut self,
        width_px: f32,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> Option<BoundingBox> {
        self.editor.refresh_layout(font_cx, layout_cx);
        self.editor.cursor_geometry(width_px)
    }

    /// Return the IME exclusion rectangle in editor-local coordinates.
    pub fn ime_cursor_area(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> BoundingBox {
        self.editor.refresh_layout(font_cx, layout_cx);
        self.editor.ime_cursor_area()
    }

    /// Return selection highlight rectangles in editor-local coordinates.
    pub fn selection_rects(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> Vec<Rect> {
        self.editor.refresh_layout(font_cx, layout_cx);
        self.editor
            .selection_geometry()
            .into_iter()
            .map(|(bb, _)| Rect::new(bb.x0, bb.y0, bb.x1, bb.y1))
            .collect()
    }

    /// Return the active IME preedit highlight rectangles, if composing.
    pub fn compose_rects(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> Vec<Rect> {
        self.editor.refresh_layout(font_cx, layout_cx);
        if !self.editor.is_composing() {
            return Vec::new();
        }
        let bb = self.editor.ime_cursor_area();
        if bb.width() > 0.0 && bb.height() > 0.0 {
            vec![Rect::new(bb.x0, bb.y0, bb.x1, bb.y1)]
        } else {
            Vec::new()
        }
    }

    /// Return the refreshed `parley::Layout` for painting or accessibility.
    pub fn layout<'a>(
        &'a mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> &'a Layout<ColorBrush> {
        self.editor.layout(font_cx, layout_cx)
    }

    /// Build a syntax-highlighted `parley::Layout` matching the editor's font,
    /// size, alignment, tabular numerals, scale, and line-breaking width, with
    /// per-range foreground colors from `spans`.
    ///
    /// Out-of-bounds or mid-UTF-8-codepoint byte offsets are clamped or skipped
    /// safely so transient mismatches between text and spans never panic.
    pub fn build_highlighted_layout(
        &self,
        spans: &[TextSpan],
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> Layout<ColorBrush> {
        let text = self.displayed_text();
        let stack = resolve_font_stack(&self.font_family, self.font_size);
        let mut builder = layout_cx.ranged_builder(font_cx, text, self.scale, true);
        builder.push_default(StyleProperty::FontFamily(FontFamily::from(stack.as_str())));
        builder.push_default(StyleProperty::FontSize(self.font_size.max(1.0)));
        builder.push_default(StyleProperty::Brush(ColorBrush(self.color)));
        if self.tabular {
            builder.push_default(StyleProperty::FontFeatures(FontFeatures::List(
                Cow::Borrowed(&TABULAR_NUMS_FEATURES),
            )));
        }
        let len = text.len();
        for span in spans {
            if span.start >= len || span.len == 0 {
                continue;
            }
            let raw_end = span.start.saturating_add(span.len).min(len);
            let start = clamp_char_boundary(text, span.start);
            let end = clamp_char_boundary(text, raw_end);
            if end > start {
                builder.push(StyleProperty::Brush(ColorBrush(span.color)), start..end);
            }
        }
        let mut layout = builder.build(text);
        layout.set_alignment(
            text_align_to_parley(self.align),
            AlignmentOptions::default(),
        );
        layout.break_all_lines(self.width);
        layout
    }

    /// Return the current UTF-8 byte range of the active selection in `displayed_text()`.
    #[must_use]
    pub fn selection_byte_range(&self) -> Range<usize> {
        if let Some((a, f)) = self.fallback_selection {
            let text = self.editor.raw_text();
            let start = clamp_char_boundary(text, a.min(f).min(text.len()));
            let end = clamp_char_boundary(text, a.max(f).min(text.len()));
            start..end
        } else {
            self.editor.raw_selection().text_range()
        }
    }

    /// Return the directional `(anchor, focus)` UTF-8 byte offsets of the active
    /// selection in `displayed_text()`.
    ///
    /// In `Password` mode this maps the character-indexed `password_sel` into
    /// byte offsets of the masked bullet string; in `Plain` mode it reads the
    /// underlying editor's directional `raw_selection()` (preserving zero-font
    /// headless fallback selections).
    #[must_use]
    pub fn selection_endpoints(&self) -> (usize, usize) {
        match self.mode {
            InputMode::Password => {
                let max_c = self.secret.chars().count();
                let mask_len = self.mask_len();
                let anchor = self.password_sel.0.min(max_c) * mask_len;
                let focus = self.password_sel.1.min(max_c) * mask_len;
                (anchor, focus)
            }
            InputMode::Plain => {
                if let Some((a, f)) = self.fallback_selection {
                    let text = self.editor.raw_text();
                    (
                        clamp_char_boundary(text, a.min(text.len())),
                        clamp_char_boundary(text, f.min(text.len())),
                    )
                } else {
                    let sel = self.editor.raw_selection();
                    (sel.anchor().index(), sel.focus().index())
                }
            }
        }
    }

    /// Return the directional `(anchor, focus)` Unicode scalar (character) indices
    /// of the active selection.
    #[must_use]
    pub fn selection_char_range(&self) -> (usize, usize) {
        match self.mode {
            InputMode::Password => {
                let max_c = self.secret.chars().count();
                (
                    self.password_sel.0.min(max_c),
                    self.password_sel.1.min(max_c),
                )
            }
            InputMode::Plain => {
                let (anchor_b, focus_b) = self.selection_endpoints();
                let text = self.editor.raw_text();
                (
                    utf8_byte_to_char_idx(text, anchor_b),
                    utf8_byte_to_char_idx(text, focus_b),
                )
            }
        }
    }

    /// Return the currently selected plain text (empty in `Password` mode so
    /// secrets are never copied to the clipboard).
    #[must_use]
    pub fn selected_text(&self) -> String {
        if self.mode == InputMode::Password {
            return String::new();
        }
        let range = self.selection_byte_range();
        self.editor.raw_text().get(range).unwrap_or("").to_owned()
    }

    /// Cut the currently selected plain text, returning `Some(cut)` if the
    /// editor is enabled, writable, non-password, and had a non-empty selection.
    pub fn cut_selected_text(
        &mut self,
        font_cx: &mut FontContext,
        layout_cx: &mut LayoutContext<ColorBrush>,
    ) -> Option<String> {
        if !self.enabled || self.read_only || self.mode == InputMode::Password {
            return None;
        }
        let selected = self.selected_text();
        if selected.is_empty() {
            return None;
        }
        self.replace_selected_text("", font_cx, layout_cx);
        Some(selected)
    }

    /// Return the count of selected Unicode scalar values.
    #[must_use]
    pub fn selected_char_count(&self) -> usize {
        match self.mode {
            InputMode::Password => {
                let r = self.password_selection_char_range();
                r.end - r.start
            }
            InputMode::Plain => {
                let r = self.selection_byte_range();
                self.editor
                    .raw_text()
                    .get(r)
                    .map_or(0, |s| s.chars().count())
            }
        }
    }

    fn mask_len(&self) -> usize {
        self.mask_char.len_utf8()
    }

    fn masked_byte_to_char_idx(&self, masked_byte: usize) -> usize {
        masked_byte / self.mask_len()
    }

    fn secret_char_to_byte(&self, char_idx: usize) -> usize {
        self.secret
            .char_indices()
            .nth(char_idx)
            .map_or(self.secret.len(), |(b, _)| b)
    }

    fn password_selection_char_range(&self) -> Range<usize> {
        let max_c = self.secret.chars().count();
        let (a, f) = self.password_sel;
        a.min(f).min(max_c)..a.max(f).min(max_c)
    }
}

fn text_align_to_parley(align: TextAlign) -> Alignment {
    match align {
        TextAlign::Start => Alignment::Start,
        TextAlign::Center => Alignment::Center,
        TextAlign::End => Alignment::End,
    }
}

fn apply_editor_styles(
    editor: &mut PlainEditor<ColorBrush>,
    font_family: &str,
    font_size: f32,
    color: Color,
    tabular: bool,
) {
    let stack = resolve_font_stack(font_family, font_size);
    let styles = editor.edit_styles();
    styles.insert(StyleProperty::FontFamily(
        FontFamily::from(stack.as_str()).into_owned(),
    ));
    styles.insert(StyleProperty::FontSize(font_size.max(1.0)));
    styles.insert(StyleProperty::Brush(ColorBrush(color)));
    if tabular {
        styles.insert(StyleProperty::FontFeatures(FontFeatures::List(
            Cow::Borrowed(&TABULAR_NUMS_FEATURES),
        )));
    } else {
        styles.insert(StyleProperty::FontFeatures(FontFeatures::List(
            Cow::Borrowed(&[]),
        )));
    }
}
