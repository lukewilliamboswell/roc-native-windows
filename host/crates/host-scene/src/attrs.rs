//! Wire attribute parsing and per-primitive property structs.

use kurbo::{Point, Rect};
use peniko::Color;
use taffy::style::{
    AlignItems, AlignSelf, Dimension, Display, FlexDirection, FlexWrap, GridTemplateComponent,
    JustifyContent, LengthPercentage, LengthPercentageAuto, MaxTrackSizingFunction,
    MinTrackSizingFunction, Position, RepetitionCount, Style, TrackSizingFunction,
};
use taffy::style_helpers::{
    auto, fr, length, line, max_content, min_content, minmax, percent, repeat, span,
};

use crate::transition::{Easing, TransitionProp, TransitionSpec};
use crate::types::{
    A11yActions, A11yAnnouncement, A11yChecked, A11yLive, A11yProps, A11yRole, A11ySort,
    AnnouncementKind, AnnouncementPoliteness, CapturePolicy, CursorKind, DragAxis, DragGhost,
    DropAxis, DropModes, EdgeWidths, ElevationAnchor, ElevationBorder, ElevationMapping,
    ElevationStop, FillRule, ImageFit, InputMode, LayoutDir, NodeId, PickMode, ScrollAxis,
    ScrollbarMode, ShadowLayer, ShapeBar, ShapeKind, StickyEdges, StrokeCap, StrokeJoin,
    StrokeScaling, TextAlign, TextWrap, Transform2D, WheelPolicy,
};

/// Maximum number of explicit CSS Grid tracks accepted in `layout-grid-tracks`
/// / `layout-grid-row-tracks`.
pub const MAX_GRID_TRACKS: usize = 128;

/// Maximum exact IEEE-754 `f64` integer row count (`2^53 - 1`) accepted for `virtual-count`.
pub const MAX_VIRTUAL_COUNT: u64 = 9_007_199_254_740_991;

/// Maximum `virtual-overscan` row count.
pub const MAX_VIRTUAL_OVERSCAN: u32 = 64;

/// Default `virtual-overscan` row count.
pub const DEFAULT_VIRTUAL_OVERSCAN: u32 = 6;

/// Maximum number of syntax-highlighting spans accepted in `edit-spans`.
pub const MAX_TEXT_SPANS: usize = 65_536;

/// Default font family matching Windows 11 Fluent 2 (Spike A optical-size finding).
pub const DEFAULT_FONT_FAMILY: &str = "Segoe UI Variable Text";

/// Layout properties parsed from `layout-*` wire attributes.
#[derive(Clone, Debug, PartialEq)]
pub struct LayoutProps {
    pub dir: LayoutDir,
    pub gap: f32,
    pub pad: EdgeWidths,
    pub margin: EdgeWidths,
    pub align: AlignItems,
    pub align_self: Option<AlignSelf>,
    /// Stretch horizontally to 100% when placed inside a `Column` container
    /// (without forcing 100% width inside a `Row` container).
    pub fill_width: bool,
    pub justify: JustifyContent,
    pub grow: f32,
    pub shrink: f32,
    pub width: Dimension,
    pub height: Dimension,
    pub min_width: LengthPercentageAuto,
    pub min_height: LengthPercentageAuto,
    pub max_width: LengthPercentageAuto,
    pub max_height: LengthPercentageAuto,
    pub pos: Position,
    pub inset: [LengthPercentageAuto; 4], // top, right, bottom, left
    /// Flex items wrap onto new lines (`layout-wrap="wrap"`).
    pub wrap: bool,
    /// Responsive breakpoint in DIPs (`layout-stack-below`): a `LayoutDir::Row`
    /// container whose available width is below this lays out as a column.
    /// `0` disables the breakpoint.
    pub stack_below: f32,
    /// Explicit CSS Grid column track list (`layout-grid-tracks`).
    pub grid_tracks: Vec<GridTemplateComponent<String>>,
    /// Explicit CSS Grid row track list (`layout-grid-row-tracks`).
    pub grid_row_tracks: Vec<GridTemplateComponent<String>>,
    /// 1-based CSS Grid column line start (`layout-grid-col-start`, `1..=128`).
    pub grid_col_start: Option<i16>,
    /// CSS Grid column span (`layout-grid-col-span`, `1..=128`).
    pub grid_col_span: Option<u16>,
    /// 1-based CSS Grid row line start (`layout-grid-row-start`, `1..=128`).
    pub grid_row_start: Option<i16>,
    /// CSS Grid row span (`layout-grid-row-span`, `1..=128`).
    pub grid_row_span: Option<u16>,
    /// Sticky positioning axes (`layout-sticky`).
    pub sticky: StickyEdges,
    /// Explicit vertical gap between rows (`layout-row-gap`); falls back to `gap`.
    pub row_gap: Option<f32>,
    /// Explicit horizontal gap between columns (`layout-col-gap`); falls back to `gap`.
    pub col_gap: Option<f32>,
    /// Synchronize intrinsic content-fitting grid columns across descendant grid
    /// rows inside this container (`layout-grid-sync="true"`).
    pub grid_sync: bool,
    /// Treat this scroll container as a viewport-fitting root scroll
    /// (`layout-viewport-fit="true"`), constraining filling subtrees to its
    /// viewport height while allowing non-filling content to overflow and scroll.
    pub viewport_fit: bool,
}

impl Default for LayoutProps {
    fn default() -> Self {
        Self {
            dir: LayoutDir::Column,
            gap: 0.0,
            pad: EdgeWidths::default(),
            margin: EdgeWidths::default(),
            align: AlignItems::default(),
            align_self: None,
            fill_width: false,
            justify: JustifyContent::default(),
            grow: 0.0,
            shrink: 1.0,
            width: auto(),
            height: auto(),
            min_width: auto(),
            min_height: auto(),
            max_width: auto(),
            max_height: auto(),
            pos: Position::Relative,
            inset: [auto(), auto(), auto(), auto()],
            wrap: false,
            stack_below: 0.0,
            grid_tracks: Vec::new(),
            grid_row_tracks: Vec::new(),
            grid_col_start: None,
            grid_col_span: None,
            grid_row_start: None,
            grid_row_span: None,
            sticky: StickyEdges::default(),
            row_gap: None,
            col_gap: None,
            grid_sync: false,
            viewport_fit: false,
        }
    }
}

impl LayoutProps {
    /// True if this node is an explicit CSS Grid container (`layout-grid-tracks`
    /// or `layout-grid-row-tracks` is non-empty).
    #[must_use]
    pub fn is_grid(&self) -> bool {
        !self.grid_tracks.is_empty() || !self.grid_row_tracks.is_empty()
    }

    /// Convert these properties into a `taffy::Style`, given whether this node's
    /// parent is a `LayoutDir::Stack` container and whether this node has borders.
    #[must_use]
    pub fn to_taffy_style(
        &self,
        parent_is_stack: bool,
        border: EdgeWidths,
        clip_overflow: bool,
    ) -> Style {
        let (display, flex_direction) = match self.dir {
            LayoutDir::Row => (Display::Flex, FlexDirection::Row),
            LayoutDir::Column => (Display::Flex, FlexDirection::Column),
            LayoutDir::Stack => (Display::Grid, FlexDirection::Column),
        };

        // Sticky nodes occupy normal-flow geometry in Taffy (Position::Relative
        // with auto Taffy inset); `self.inset` is applied during the post-layout
        // sticky scrollport clamping pass.
        let (taffy_pos, taffy_inset) = if self.sticky.is_sticky() {
            (
                Position::Relative,
                taffy::Rect {
                    top: auto(),
                    right: auto(),
                    bottom: auto(),
                    left: auto(),
                },
            )
        } else {
            (
                self.pos,
                taffy::Rect {
                    top: self.inset[0],
                    right: self.inset[1],
                    bottom: self.inset[2],
                    left: self.inset[3],
                },
            )
        };

        let mut style = Style {
            display,
            flex_direction,
            flex_wrap: if self.wrap {
                FlexWrap::Wrap
            } else {
                FlexWrap::NoWrap
            },
            gap: taffy::Size {
                width: length(self.col_gap.unwrap_or(self.gap)),
                height: length(self.row_gap.unwrap_or(self.gap)),
            },
            padding: taffy::Rect {
                top: LengthPercentage::length(self.pad.top),
                right: LengthPercentage::length(self.pad.right),
                bottom: LengthPercentage::length(self.pad.bottom),
                left: LengthPercentage::length(self.pad.left),
            },
            margin: taffy::Rect {
                top: LengthPercentageAuto::length(self.margin.top),
                right: LengthPercentageAuto::length(self.margin.right),
                bottom: LengthPercentageAuto::length(self.margin.bottom),
                left: LengthPercentageAuto::length(self.margin.left),
            },
            border: taffy::Rect {
                top: LengthPercentage::length(border.top),
                right: LengthPercentage::length(border.right),
                bottom: LengthPercentage::length(border.bottom),
                left: LengthPercentage::length(border.left),
            },
            align_items: self.align,
            align_self: self.align_self,
            justify_content: self.justify,
            flex_grow: self.grow,
            flex_shrink: self.shrink,
            size: taffy::Size {
                width: self.width,
                height: self.height,
            },
            min_size: taffy::Size {
                width: self.min_width,
                height: self.min_height,
            },
            max_size: taffy::Size {
                width: self.max_width,
                height: self.max_height,
            },
            position: taffy_pos,
            inset: taffy_inset,
            ..Default::default()
        };

        if self.is_grid() {
            style.display = Display::Grid;
            style.grid_template_columns = self.grid_tracks.clone();
            style.grid_template_rows = self.grid_row_tracks.clone();
            if style.align_items == AlignItems::default() {
                style.align_items = AlignItems::STRETCH;
            }
        } else if self.dir == LayoutDir::Stack {
            // A `Stack` with a definite width/height must give its single cell
            // track a bounded `minmax(0, 1fr)` size; an implicit `auto` grid
            // track treats child `100%` dimensions as indefinite and lets tall
            // children blow past the stack's bounds.
            let w_tag = self.width.into_raw().tag();
            if w_tag == taffy::CompactLength::LENGTH_TAG
                || w_tag == taffy::CompactLength::PERCENT_TAG
            {
                style.grid_template_columns = vec![minmax(length(0.0), fr(1.0))];
            }
            let h_tag = self.height.into_raw().tag();
            if h_tag == taffy::CompactLength::LENGTH_TAG
                || h_tag == taffy::CompactLength::PERCENT_TAG
            {
                style.grid_template_rows = vec![minmax(length(0.0), fr(1.0))];
            }
            // In a single-cell `minmax(0, 1fr)` CSS Grid stack, `justify_content`
            // has no leftover track space to distribute; horizontal alignment of
            // fixed-size children (e.g., centered dots inside a circular thumb)
            // is governed by `justify_items`.
            if self.justify == JustifyContent::CENTER {
                style.justify_items = AlignItems::CENTER;
            } else if self.justify == JustifyContent::END {
                style.justify_items = AlignItems::END;
            }
        }

        if let Some(col_start) = self.grid_col_start {
            style.grid_column.start = line(col_start);
        }
        if let Some(col_span) = self.grid_col_span {
            style.grid_column.end = span(col_span);
        }
        if let Some(row_start) = self.grid_row_start {
            style.grid_row.start = line(row_start);
        }
        if let Some(row_span) = self.grid_row_span {
            style.grid_row.end = span(row_span);
        }

        if clip_overflow {
            style.overflow = taffy::Point {
                x: taffy::Overflow::Hidden,
                y: taffy::Overflow::Hidden,
            };
        }

        if parent_is_stack && taffy_pos == Position::Relative {
            style.grid_row = taffy::Line {
                start: line(1),
                end: line(2),
            };
            style.grid_column = taffy::Line {
                start: line(1),
                end: line(2),
            };
        }

        style
    }
}

/// Whether a node inherits interactive state (`disabled`, `pressed`, `hovered`,
/// `focused`) from its parent (`state-inherit` wire attribute).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum StateInherit {
    /// `NodeKind::Text` nodes with state color overrides automatically inherit
    /// interactive state from an interactive/directly-targeted parent; other
    /// nodes use their own state only.
    #[default]
    Auto,
    /// Always inherit interactive state from the parent node (OR'd with own state).
    Parent,
    /// Never inherit interactive state from the parent node.
    None,
}

/// Parse `state-inherit` (`parent` | `none` | `auto` / empty).
#[must_use]
pub fn parse_state_inherit(value: &str) -> StateInherit {
    match value.trim() {
        "parent" => StateInherit::Parent,
        "none" => StateInherit::None,
        _ => StateInherit::Auto,
    }
}

/// Visual paint properties (`prim-box`, `prim-shape`, and containers).
#[derive(Clone, Debug, PartialEq)]
pub struct PaintProps {
    pub fill: Option<Color>,
    /// Gradient fill (`fill` given as `linear(...)` / `radial(...)`) over the
    /// border box; `fill` is `None` while it is set.
    pub fill_gradient: Option<GradientSpec>,
    pub border_color: Option<Color>,
    /// Interactive state fill overrides (`disabled > pressed > hovered > focused > fill`).
    pub hover_fill: Option<Color>,
    pub pressed_fill: Option<Color>,
    pub disabled_fill: Option<Color>,
    pub focus_fill: Option<Color>,
    /// Interactive state border-color overrides (`disabled > pressed > hovered > focused > border-color`).
    pub hover_border_color: Option<Color>,
    pub pressed_border_color: Option<Color>,
    pub disabled_border_color: Option<Color>,
    pub focus_border_color: Option<Color>,
    /// Parent interactive state inheritance policy (`state-inherit`).
    pub state_inherit: StateInherit,
    pub border_width: EdgeWidths,
    pub radius: f32,
    pub opacity: f32,
    pub scale: f32,
    pub clip: bool,
    /// Host-side looping Fluent 2 indeterminate progress sweep (`progress-sweep`).
    pub progress_sweep: bool,
    pub cursor: CursorKind,
    /// Fluent 2 gradient border painted instead of `border_color`
    /// (`paint-elevation-border`).
    pub elevation_border: Option<ElevationBorder>,
    /// Drop-shadow layers painted behind the node, bottom-most first
    /// (`paint-shadow`).
    pub shadows: Vec<ShadowLayer>,
    /// Post-layout node transform (`transform`).
    pub transform: Transform2D,
}

impl PaintProps {
    /// Returns `true` if any interactive state fill or border override is configured.
    #[must_use]
    pub const fn has_state_overrides(&self) -> bool {
        self.hover_fill.is_some()
            || self.pressed_fill.is_some()
            || self.disabled_fill.is_some()
            || self.focus_fill.is_some()
            || self.hover_border_color.is_some()
            || self.pressed_border_color.is_some()
            || self.disabled_border_color.is_some()
            || self.focus_border_color.is_some()
    }
}

impl Default for PaintProps {
    fn default() -> Self {
        Self {
            fill: None,
            fill_gradient: None,
            border_color: None,
            hover_fill: None,
            pressed_fill: None,
            disabled_fill: None,
            focus_fill: None,
            hover_border_color: None,
            pressed_border_color: None,
            disabled_border_color: None,
            focus_border_color: None,
            state_inherit: StateInherit::Auto,
            border_width: EdgeWidths::default(),
            radius: 0.0,
            opacity: 1.0,
            scale: 1.0,
            clip: false,
            progress_sweep: false,
            cursor: CursorKind::Default,
            elevation_border: None,
            shadows: Vec::new(),
            transform: Transform2D::IDENTITY,
        }
    }
}

/// Text styling properties (`prim-text`).
#[derive(Clone, Debug, PartialEq)]
pub struct TextProps {
    pub font_family: String,
    pub font_size: f32,
    pub font_weight: u16,
    pub color: Color,
    /// Interactive state text color overrides (`disabled > pressed > hovered > focused > color`).
    pub hover_color: Option<Color>,
    pub pressed_color: Option<Color>,
    pub disabled_color: Option<Color>,
    pub focus_color: Option<Color>,
    pub align: TextAlign,
    pub wrap: TextWrap,
    /// Explicit absolute line height in DIPs (`text-line-height`), or `None`
    /// to use the font's natural line metrics.
    pub line_height: Option<f32>,
    /// Italic font style (`text-italic`).
    pub italic: bool,
    /// OpenType tabular numerals (`tnum`, `text-tabular`).
    pub tabular: bool,
}

impl TextProps {
    /// Returns `true` if any interactive state text color override is configured.
    #[must_use]
    pub const fn has_state_overrides(&self) -> bool {
        self.hover_color.is_some()
            || self.pressed_color.is_some()
            || self.disabled_color.is_some()
            || self.focus_color.is_some()
    }
}

impl Default for TextProps {
    fn default() -> Self {
        Self {
            font_family: DEFAULT_FONT_FAMILY.to_owned(),
            font_size: 14.0,
            font_weight: 400,
            color: Color::from_rgba8(255, 255, 255, 255),
            hover_color: None,
            pressed_color: None,
            disabled_color: None,
            focus_color: None,
            align: TextAlign::Start,
            wrap: TextWrap::Wrap,
            line_height: None,
            italic: false,
            tabular: false,
        }
    }
}

/// Vector shape properties (`prim-shape`).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ShapeProps {
    pub kind: ShapeKind,
    pub path: String,
    pub bars: Vec<ShapeBar>,
    pub stroke_color: Option<Color>,
    pub stroke_width: f32,
    pub stroke_join: StrokeJoin,
    pub stroke_cap: StrokeCap,
    /// Dash lengths in stroke units (empty for a solid stroke).
    pub stroke_dash: Vec<f64>,
    pub stroke_dash_offset: f64,
    pub fill_rule: FillRule,
    pub stroke_scaling: StrokeScaling,
}

impl ShapeProps {
    /// The `kurbo` stroke style for a line of `width` units.
    #[must_use]
    pub fn stroke_style(&self, width: f64) -> kurbo::Stroke {
        let join = match self.stroke_join {
            StrokeJoin::Miter => kurbo::Join::Miter,
            StrokeJoin::Round => kurbo::Join::Round,
            StrokeJoin::Bevel => kurbo::Join::Bevel,
        };
        let cap = match self.stroke_cap {
            StrokeCap::Butt => kurbo::Cap::Butt,
            StrokeCap::Round => kurbo::Cap::Round,
            StrokeCap::Square => kurbo::Cap::Square,
        };
        let stroke = kurbo::Stroke::new(width).with_join(join).with_caps(cap);
        if self.stroke_dash.is_empty() {
            stroke
        } else {
            stroke.with_dashes(self.stroke_dash_offset, self.stroke_dash.iter().copied())
        }
    }
}

/// Scroll container properties (`prim-scroll`).
#[derive(Clone, Debug, PartialEq)]
pub struct ScrollProps {
    pub axis: ScrollAxis,
    pub scrollbar_mode: ScrollbarMode,
    /// Total logical rows in virtual viewport mode (`virtual-count`).
    pub virtual_count: Option<u64>,
    /// Fixed row height in logical DIPs (`virtual-row-height`, `>= 1.0`).
    pub virtual_row_height: Option<f64>,
    /// First mounted row index matching `Engine.Window.start` (`virtual-window-start`).
    pub virtual_window_start: u64,
    /// Rows materialized above and below the visible band (`virtual-overscan`, `0..=64`).
    pub virtual_overscan: u32,
    /// Optional target name for `ServiceCommand(122)` (`scroll-target`).
    pub scroll_target: Option<String>,
}

impl Default for ScrollProps {
    fn default() -> Self {
        Self {
            axis: ScrollAxis::Y,
            scrollbar_mode: ScrollbarMode::Overlay,
            virtual_count: None,
            virtual_row_height: None,
            virtual_window_start: 0,
            virtual_overscan: DEFAULT_VIRTUAL_OVERSCAN,
            scroll_target: None,
        }
    }
}

impl ScrollProps {
    /// True when this `prim-scroll` is operating in Virtual Viewport Mode
    /// (`virtual-row-height >= 1.0` and `virtual-count` is set).
    #[must_use]
    pub fn is_virtual(&self) -> bool {
        self.virtual_row_height.is_some_and(|h| h >= 1.0) && self.virtual_count.is_some()
    }
}

/// In-scene drag source properties (`drag-*` wire attributes).
#[derive(Clone, Debug, PartialEq)]
pub struct DragProps {
    /// Non-empty item key (`drag-source`, `<= 512` bytes); `None` disables dragging.
    pub source: Option<String>,
    /// Drag channel token (`drag-channel`, default `"default"`).
    pub channel: String,
    /// Pointer movement threshold in DIPs before drag begins (`drag-threshold`, default `4.0`).
    pub threshold: f32,
    /// Floating ghost movement axis constraint (`drag-axis`).
    pub axis: DragAxis,
    /// Visual representation drawn by `host-scene` while dragging (`drag-ghost`).
    pub ghost: DragGhost,
}

impl Default for DragProps {
    fn default() -> Self {
        Self {
            source: None,
            channel: "default".to_owned(),
            threshold: 4.0,
            axis: DragAxis::Both,
            ghost: DragGhost::Clone,
        }
    }
}

/// In-scene drop zone properties (`drop-*` wire attributes).
#[derive(Clone, Debug, PartialEq)]
pub struct DropProps {
    /// Non-empty target key (`drop-zone`, `<= 512` bytes); `None` disables drop targeting.
    pub zone: Option<String>,
    /// Accepted drag channels (`drop-accepts`); `"*"` accepts any channel.
    pub accepts: Vec<String>,
    /// Allowed discrete drop placements (`drop-modes`).
    pub modes: DropModes,
    /// Axis used to split the drop box into `Before` / `Inside` / `After` (`drop-axis`).
    pub axis: DropAxis,
}

impl Default for DropProps {
    fn default() -> Self {
        Self {
            zone: None,
            accepts: Vec::new(),
            modes: DropModes::default(),
            axis: DropAxis::Auto,
        }
    }
}

impl DropProps {
    /// True if this drop zone accepts `channel` (`"*"` or exact match) and has a non-empty key and mode.
    #[must_use]
    pub fn accepts_channel(&self, channel: &str) -> bool {
        self.zone.is_some()
            && !self.modes.is_empty()
            && self.accepts.iter().any(|c| c == "*" || c == channel)
    }
}

/// Byte-range foreground color span for syntax highlighting in `prim-text-edit` (`edit-spans`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TextSpan {
    /// UTF-8 byte offset from the start of the text.
    pub start: usize,
    /// UTF-8 byte length of the span.
    pub len: usize,
    /// Foreground brush color for glyphs inside `start..start+len`.
    pub color: Color,
}

/// Text-edit primitive properties (`prim-text-edit`).
#[derive(Clone, Debug, PartialEq)]
pub struct TextEditProps {
    pub value: String,
    pub placeholder: String,
    pub input_mode: InputMode,
    pub multiline: bool,
    pub read_only: bool,
    pub enabled: bool,
    pub font_family: String,
    pub font_size: f32,
    pub color: Color,
    pub placeholder_color: Color,
    pub selection_color: Color,
    pub caret_color: Color,
    /// Horizontal alignment (`text-align="start|center|end"`).
    pub align: TextAlign,
    /// OpenType tabular numerals (`tnum=1`, `text-tabular="true|false"`).
    pub tabular: bool,
    /// Optional Unicode scalar cap (`max-length="<u32>"`).
    pub max_length: Option<u32>,
    /// Optional controlled Unicode scalar selection (`selection-range="<anchor>,<focus>"`).
    pub selection_range: Option<(usize, usize)>,
    /// Optional per-range syntax-highlighting color spans (`edit-spans="start,len,#RRGGBB;..."`).
    pub spans: Vec<TextSpan>,
    /// Whether to render a built-in logical line-number gutter (`line-numbers="true|false"`).
    pub line_numbers: bool,
    /// Foreground color for logical line numbers and divider (`line-number-color`).
    pub line_number_color: Color,
}

impl Default for TextEditProps {
    fn default() -> Self {
        Self {
            value: String::new(),
            placeholder: String::new(),
            input_mode: InputMode::Plain,
            multiline: false,
            read_only: false,
            enabled: true,
            font_family: DEFAULT_FONT_FAMILY.to_owned(),
            font_size: 14.0,
            color: Color::from_rgba8(255, 255, 255, 255),
            placeholder_color: Color::from_rgba8(255, 255, 255, 138),
            selection_color: Color::from_rgba8(96, 205, 255, 110),
            caret_color: Color::from_rgba8(255, 255, 255, 255),
            align: TextAlign::Start,
            tabular: false,
            max_length: None,
            selection_range: None,
            spans: Vec::new(),
            line_numbers: false,
            line_number_color: Color::from_rgba8(160, 160, 160, 200),
        }
    }
}

/// Parse `edit-spans` (`"start,len,#RRGGBB;..."` or `#RRGGBBAA`).
///
/// Malformed entries and zero-length spans are skipped safely without panicking.
/// Input is capped at [`MAX_TEXT_SPANS`].
#[must_use]
pub fn parse_text_spans(value: &str) -> Vec<TextSpan> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let mut spans = Vec::new();
    for entry in trimmed.split(';') {
        if spans.len() >= MAX_TEXT_SPANS {
            break;
        }
        let item = entry.trim();
        if item.is_empty() {
            continue;
        }
        let mut parts = item.split(',');
        let (Some(start_s), Some(len_s), Some(color_s), None) =
            (parts.next(), parts.next(), parts.next(), parts.next())
        else {
            continue;
        };
        let (Ok(start), Ok(len), Some(color)) = (
            start_s.trim().parse::<usize>(),
            len_s.trim().parse::<usize>(),
            parse_color(color_s),
        ) else {
            continue;
        };
        if len == 0 {
            continue;
        }
        spans.push(TextSpan { start, len, color });
    }
    spans
}

/// Input routing properties (`focusable`, `capture-pointer`, `pick`, `wheel-policy`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct InputProps {
    pub focusable: bool,
    pub capture_pointer: CapturePolicy,
    pub pick: PickMode,
    pub wheel_policy: WheelPolicy,
}

/// Resolve the requested font family to an optical-size Segoe UI Variable stack
/// matching Windows 11 DirectWrite family names (`Segoe UI Variable Small` /
/// `Text` / `Display`), with clean fallbacks.
#[must_use]
pub fn resolve_font_stack(requested: &str, font_size: f32) -> String {
    let trimmed = requested.trim();
    if trimmed.is_empty()
        || trimmed.eq_ignore_ascii_case("Segoe UI Variable")
        || trimmed.eq_ignore_ascii_case("Segoe UI Variable Text")
    {
        let optical = if font_size < 12.0 {
            "Segoe UI Variable Small"
        } else if font_size >= 20.0 {
            "Segoe UI Variable Display"
        } else {
            "Segoe UI Variable Text"
        };
        if optical == "Segoe UI Variable Text" {
            return "Segoe UI Variable Text, Segoe UI, sans-serif".to_owned();
        }
        return format!("{optical}, Segoe UI Variable Text, Segoe UI, sans-serif");
    }
    format!("{trimmed}, Segoe UI Variable Text, Segoe UI, sans-serif")
}

/// Parse `#RRGGBBAA` or `#RRGGBB` hex colors.
#[must_use]
pub fn parse_color(value: &str) -> Option<Color> {
    let s = value.trim();
    let hex = s.strip_prefix('#')?;
    match hex.len() {
        6 => {
            let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
            let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
            let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
            Some(Color::from_rgba8(r, g, b, 255))
        }
        8 => {
            let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
            let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
            let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
            let a = u8::from_str_radix(&hex[6..8], 16).ok()?;
            Some(Color::from_rgba8(r, g, b, a))
        }
        _ => None,
    }
}

/// Where a gradient runs, in fractions of the painted bounds.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum GradientKind {
    /// Through the bounds' centre at `angle_deg` (`0` left to right, `90` top
    /// to bottom), spanning the bounds along that line (CSS
    /// `linear-gradient` length, so the corners reach the first and last
    /// stops).
    Linear { angle_deg: f32 },
    /// Centred at (`cx`, `cy`) (fractions of the width and height) with
    /// radius `r` (a fraction of the larger side).
    Radial { cx: f32, cy: f32, r: f32 },
}

/// A gradient fill (`linear(...)` / `radial(...)`) laid over the painted
/// bounds: a node's border box or each layer mark's bounds.
#[derive(Clone, Debug, PartialEq)]
pub struct GradientSpec {
    pub kind: GradientKind,
    /// `(offset, colour)` stops, offsets in `0..=1` and non-decreasing.
    pub stops: Vec<(f32, Color)>,
}

impl GradientSpec {
    /// The `peniko` gradient over `bounds`, every stop's alpha multiplied by
    /// `alpha`.
    #[must_use]
    pub fn to_gradient(&self, bounds: Rect, alpha: f32) -> peniko::Gradient {
        let (w, h) = (bounds.width(), bounds.height());
        let gradient = match self.kind {
            GradientKind::Linear { angle_deg } => {
                let (sin, cos) = f64::from(angle_deg).to_radians().sin_cos();
                let half = (w * cos).abs().mul_add(0.5, (h * sin).abs() * 0.5);
                let c = bounds.center();
                let d = kurbo::Vec2::new(cos * half, sin * half);
                peniko::Gradient::new_linear(c - d, c + d)
            }
            GradientKind::Radial { cx, cy, r } => {
                let centre = Point::new(
                    f64::from(cx).mul_add(w, bounds.x0),
                    f64::from(cy).mul_add(h, bounds.y0),
                );
                let radius = (f64::from(r) * w.max(h)).max(f64::EPSILON) as f32;
                peniko::Gradient::new_radial(centre, radius)
            }
        };
        let stops: Vec<(f32, Color)> = self
            .stops
            .iter()
            .map(|&(o, c)| (o, c.multiply_alpha(alpha)))
            .collect();
        gradient.with_stops(stops.as_slice())
    }
}

/// Whether `value` is gradient syntax (`linear(` / `radial(`), valid or not.
#[must_use]
pub fn is_gradient_syntax(value: &str) -> bool {
    let v = value.trim_start();
    v.starts_with("linear(") || v.starts_with("radial(")
}

/// Parse `linear(<angle_deg>,<#RRGGBBAA>@<stop>,...)` or
/// `radial(<cx>,<cy>,<r>,<#RRGGBBAA>@<stop>,...)`. Offsets are clamped to
/// `0..=1` and to at least the previous stop; at least one stop is needed.
#[must_use]
pub fn parse_gradient(value: &str) -> Option<GradientSpec> {
    let v = value.trim();
    let (name, rest) = v.split_once('(')?;
    let body = rest.strip_suffix(')')?;
    let mut parts = body.split(',').map(str::trim);
    let mut number = || -> Option<f32> {
        parts
            .next()
            .and_then(|p| p.parse::<f32>().ok())
            .filter(|f| f.is_finite())
    };
    let kind = match name.trim() {
        "linear" => GradientKind::Linear {
            angle_deg: number()?,
        },
        "radial" => {
            let (cx, cy, r) = (number()?, number()?, number()?);
            if r < 0.0 {
                return None;
            }
            GradientKind::Radial { cx, cy, r }
        }
        _ => return None,
    };
    let skip = match kind {
        GradientKind::Linear { .. } => 1,
        GradientKind::Radial { .. } => 3,
    };
    let mut stops: Vec<(f32, Color)> = Vec::new();
    for part in body.split(',').map(str::trim).skip(skip) {
        let (color, offset) = part.split_once('@')?;
        let offset = offset
            .trim()
            .parse::<f32>()
            .ok()
            .filter(|f| f.is_finite())?;
        let floor = stops.last().map_or(0.0, |s| s.0);
        stops.push((offset.clamp(0.0, 1.0).max(floor), parse_color(color)?));
    }
    (!stops.is_empty()).then_some(GradientSpec { kind, stops })
}

/// Parse a boolean wire attribute (`true` | `false`).
#[must_use]
pub fn parse_bool(value: &str) -> Option<bool> {
    match value.trim() {
        "true" | "1" => Some(true),
        "false" | "0" => Some(false),
        _ => None,
    }
}

/// Parse a finite `f32`.
#[must_use]
pub fn parse_f32(value: &str) -> Option<f32> {
    value.trim().parse::<f32>().ok().filter(|v| v.is_finite())
}

/// Parse a finite `f64`.
#[must_use]
pub fn parse_f64(value: &str) -> Option<f64> {
    value.trim().parse::<f64>().ok().filter(|v| v.is_finite())
}

/// Parse a layout dimension (`auto` | `<px>` | `<pct>%`).
#[must_use]
pub fn parse_dimension(value: &str) -> Option<Dimension> {
    let s = value.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("auto") {
        return Some(auto());
    }
    if let Some(pct) = s.strip_suffix('%') {
        let p = parse_f32(pct)?;
        return Some(percent(p / 100.0));
    }
    let px = s.strip_suffix("px").unwrap_or(s);
    Some(length(parse_f32(px)?))
}

/// Parse a length-percentage-auto inset component (`""` / `auto` / `<px>` / `<pct>%`).
#[must_use]
pub fn parse_length_pct_auto(value: &str) -> Option<LengthPercentageAuto> {
    let s = value.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("auto") {
        return Some(auto());
    }
    if let Some(pct) = s.strip_suffix('%') {
        let p = parse_f32(pct)?;
        return Some(percent(p / 100.0));
    }
    let px = s.strip_suffix("px").unwrap_or(s);
    Some(length(parse_f32(px)?))
}

/// Parse `t,r,b,l` (or uniform `a`, or `v,h`) into `EdgeWidths`.
#[must_use]
pub fn parse_edges(value: &str) -> Option<EdgeWidths> {
    let parts: Vec<&str> = value.split(',').map(str::trim).collect();
    match parts.as_slice() {
        [a] => {
            let v = parse_f32(a)?.max(0.0);
            Some(EdgeWidths::uniform(v))
        }
        [v, h] => {
            let vert = parse_f32(v)?.max(0.0);
            let horiz = parse_f32(h)?.max(0.0);
            Some(EdgeWidths {
                top: vert,
                right: horiz,
                bottom: vert,
                left: horiz,
            })
        }
        [t, r, b, l] => Some(EdgeWidths {
            top: parse_f32(t)?.max(0.0),
            right: parse_f32(r)?.max(0.0),
            bottom: parse_f32(b)?.max(0.0),
            left: parse_f32(l)?.max(0.0),
        }),
        _ => None,
    }
}

/// Parse signed `t,r,b,l` (or uniform `a`, or `v,h`) into `EdgeWidths`
/// without clamping negative values (used for `layout-margin`).
#[must_use]
pub fn parse_signed_edges(value: &str) -> Option<EdgeWidths> {
    let parts: Vec<&str> = value.split(',').map(str::trim).collect();
    match parts.as_slice() {
        [a] => Some(EdgeWidths::uniform(parse_f32(a)?)),
        [v, h] => {
            let vert = parse_f32(v)?;
            let horiz = parse_f32(h)?;
            Some(EdgeWidths {
                top: vert,
                right: horiz,
                bottom: vert,
                left: horiz,
            })
        }
        [t, r, b, l] => Some(EdgeWidths {
            top: parse_f32(t)?,
            right: parse_f32(r)?,
            bottom: parse_f32(b)?,
            left: parse_f32(l)?,
        }),
        _ => None,
    }
}

/// Parse `layout-inset` (`all`, `v,h`, or `t,r,b,l`; empty = auto).
#[must_use]
pub fn parse_inset(value: &str) -> Option<[LengthPercentageAuto; 4]> {
    let parts: Vec<&str> = value.split(',').collect();
    match parts.as_slice() {
        [all] => {
            let v = parse_length_pct_auto(all)?;
            Some([v, v, v, v])
        }
        [vert, horiz] => {
            let v = parse_length_pct_auto(vert)?;
            let h = parse_length_pct_auto(horiz)?;
            Some([v, h, v, h])
        }
        [t, r, b, l] => Some([
            parse_length_pct_auto(t)?,
            parse_length_pct_auto(r)?,
            parse_length_pct_auto(b)?,
            parse_length_pct_auto(l)?,
        ]),
        _ => None,
    }
}

/// Parse `scrollbar-mode` (`overlay` | `gutter` | `hidden`).
#[must_use]
pub fn parse_scrollbar_mode(value: &str) -> ScrollbarMode {
    match value.trim() {
        "gutter" => ScrollbarMode::Gutter,
        "hidden" => ScrollbarMode::Hidden,
        _ => ScrollbarMode::Overlay,
    }
}

/// Parse `virtual-count` (decimal `u64`, clamped to `MAX_VIRTUAL_COUNT`).
#[must_use]
pub fn parse_virtual_count(value: &str) -> Option<u64> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return None;
    }
    trimmed
        .parse::<u64>()
        .ok()
        .map(|n| n.min(MAX_VIRTUAL_COUNT))
}

/// Parse `virtual-row-height` (finite `f64 >= 1.0`).
#[must_use]
pub fn parse_virtual_row_height(value: &str) -> Option<f64> {
    parse_f64(value).filter(|&h| h >= 1.0)
}

/// Parse `virtual-overscan` (`0..=64`).
#[must_use]
pub fn parse_virtual_overscan(value: &str) -> Option<u32> {
    value
        .trim()
        .parse::<u32>()
        .ok()
        .map(|n| n.min(MAX_VIRTUAL_OVERSCAN))
}

/// Parse `layout-sticky` (`none` | `top` | `bottom` | `left` | `right` |
/// `top-left` | `top-right` | `bottom-left` | `bottom-right`).
#[must_use]
pub fn parse_sticky(value: &str) -> StickyEdges {
    match value.trim() {
        "top" => StickyEdges {
            top: true,
            ..StickyEdges::default()
        },
        "bottom" => StickyEdges {
            bottom: true,
            ..StickyEdges::default()
        },
        "left" => StickyEdges {
            left: true,
            ..StickyEdges::default()
        },
        "right" => StickyEdges {
            right: true,
            ..StickyEdges::default()
        },
        "top-left" => StickyEdges {
            top: true,
            left: true,
            ..StickyEdges::default()
        },
        "top-right" => StickyEdges {
            top: true,
            right: true,
            ..StickyEdges::default()
        },
        "bottom-left" => StickyEdges {
            bottom: true,
            left: true,
            ..StickyEdges::default()
        },
        "bottom-right" => StickyEdges {
            bottom: true,
            right: true,
            ..StickyEdges::default()
        },
        _ => StickyEdges::default(),
    }
}

/// Parse `layout-grid-col-start` / `layout-grid-row-start` (`1..=128`).
#[must_use]
pub fn parse_grid_line(value: &str) -> Option<i16> {
    let n = value.trim().parse::<i16>().ok()?;
    (1..=MAX_GRID_TRACKS as i16).contains(&n).then_some(n)
}

/// Parse `layout-grid-col-span` / `layout-grid-row-span` (`1..=128`).
#[must_use]
pub fn parse_grid_span(value: &str) -> Option<u16> {
    let n = value.trim().parse::<u16>().ok()?;
    (1..=MAX_GRID_TRACKS as u16).contains(&n).then_some(n)
}

/// Split space-separated CSS Grid track tokens while keeping parenthesized
/// expressions (`minmax(...)`, `repeat(...)`) intact even when they contain spaces.
fn split_grid_track_tokens(input: &str) -> Vec<&str> {
    let mut tokens = Vec::new();
    let mut depth = 0usize;
    let mut start: Option<usize> = None;
    for (i, ch) in input.char_indices() {
        match ch {
            '(' => {
                if start.is_none() {
                    start = Some(i);
                }
                depth += 1;
            }
            ')' => {
                depth = depth.saturating_sub(1);
            }
            c if c.is_whitespace() && depth == 0 => {
                if let Some(s) = start.take() {
                    tokens.push(&input[s..i]);
                }
            }
            _ => {
                if start.is_none() {
                    start = Some(i);
                }
            }
        }
    }
    if let Some(s) = start {
        tokens.push(&input[s..]);
    }
    tokens
}

/// Split comma-separated arguments at parenthesis depth 0.
fn split_top_level_comma(input: &str) -> Option<(&str, &str)> {
    let mut depth = 0usize;
    for (i, ch) in input.char_indices() {
        match ch {
            '(' => depth += 1,
            ')' => depth = depth.saturating_sub(1),
            ',' if depth == 0 => {
                return Some((input[..i].trim(), input[i + 1..].trim()));
            }
            _ => {}
        }
    }
    None
}

fn parse_min_track_fn(token: &str) -> Option<MinTrackSizingFunction> {
    let s = token.trim();
    if s.eq_ignore_ascii_case("auto") {
        return Some(auto());
    }
    if s.eq_ignore_ascii_case("min-content") {
        return Some(min_content());
    }
    if s.eq_ignore_ascii_case("max-content") {
        return Some(max_content());
    }
    if let Some(pct) = s.strip_suffix('%') {
        let p = parse_f32(pct)?;
        return (p >= 0.0).then(|| percent(p / 100.0));
    }
    let px = s.strip_suffix("px").unwrap_or(s);
    let v = parse_f32(px)?;
    (v >= 0.0).then(|| length(v))
}

fn parse_max_track_fn(token: &str) -> Option<MaxTrackSizingFunction> {
    let s = token.trim();
    if s.eq_ignore_ascii_case("auto") {
        return Some(auto());
    }
    if s.eq_ignore_ascii_case("min-content") {
        return Some(min_content());
    }
    if s.eq_ignore_ascii_case("max-content") {
        return Some(max_content());
    }
    if let Some(inner) = s
        .strip_prefix("fit-content(")
        .and_then(|r| r.strip_suffix(')'))
    {
        let inner = inner.trim();
        let px = inner.strip_suffix("px").unwrap_or(inner);
        let v = parse_f32(px)?;
        return (v >= 0.0).then(|| MaxTrackSizingFunction::fit_content_px(v));
    }
    if let Some(fr_str) = s.strip_suffix("fr") {
        let v = parse_f32(fr_str)?;
        return (v >= 0.0).then(|| fr(v));
    }
    if let Some(pct) = s.strip_suffix('%') {
        let p = parse_f32(pct)?;
        return (p >= 0.0).then(|| percent(p / 100.0));
    }
    let px = s.strip_suffix("px").unwrap_or(s);
    let v = parse_f32(px)?;
    (v >= 0.0).then(|| length(v))
}

fn parse_simple_track(token: &str) -> Option<TrackSizingFunction> {
    let s = token.trim();
    if let Some(inner) = s.strip_prefix("minmax(").and_then(|r| r.strip_suffix(')')) {
        let (min_tok, max_tok) = split_top_level_comma(inner)?;
        return Some(minmax(
            parse_min_track_fn(min_tok)?,
            parse_max_track_fn(max_tok)?,
        ));
    }
    if s.eq_ignore_ascii_case("auto") {
        return Some(minmax(auto(), auto()));
    }
    if s.eq_ignore_ascii_case("min-content") {
        return Some(minmax(min_content(), min_content()));
    }
    if s.eq_ignore_ascii_case("max-content") {
        return Some(minmax(max_content(), max_content()));
    }
    if let Some(inner) = s
        .strip_prefix("fit-content(")
        .and_then(|r| r.strip_suffix(')'))
    {
        let inner = inner.trim();
        let px = inner.strip_suffix("px").unwrap_or(inner);
        let v = parse_f32(px)?;
        return (v >= 0.0).then(|| minmax(auto(), MaxTrackSizingFunction::fit_content_px(v)));
    }
    if let Some(fr_str) = s.strip_suffix("fr") {
        let v = parse_f32(fr_str)?;
        return (v >= 0.0).then(|| minmax(auto(), fr(v)));
    }
    if let Some(pct) = s.strip_suffix('%') {
        let p = parse_f32(pct)?;
        return (p >= 0.0).then(|| minmax(percent(p / 100.0), percent(p / 100.0)));
    }
    let px = s.strip_suffix("px").unwrap_or(s);
    let v = parse_f32(px)?;
    (v >= 0.0).then(|| minmax(length(v), length(v)))
}

/// Parse `layout-grid-tracks` / `layout-grid-row-tracks`: space-separated CSS
/// Grid track functions (`px`, `%`, `fr`, `auto`, `min-content`, `max-content`,
/// `minmax(min,max)`, `repeat(N|auto-fill|auto-fit,track)`), capped at 128 tracks.
/// Malformed tokens are skipped cleanly without panicking.
#[must_use]
pub fn parse_grid_tracks(value: &str) -> Vec<GridTemplateComponent<String>> {
    let mut tracks = Vec::new();
    for tok in split_grid_track_tokens(value) {
        if tracks.len() >= MAX_GRID_TRACKS {
            break;
        }
        if let Some(inner) = tok
            .strip_prefix("repeat(")
            .and_then(|r| r.strip_suffix(')'))
        {
            let Some((count_tok, track_tok)) = split_top_level_comma(inner) else {
                continue;
            };
            let Some(track) = parse_simple_track(track_tok) else {
                continue;
            };
            let rep = if count_tok.eq_ignore_ascii_case("auto-fill") {
                RepetitionCount::AutoFill
            } else if count_tok.eq_ignore_ascii_case("auto-fit") {
                RepetitionCount::AutoFit
            } else if let Ok(n) = count_tok.parse::<u16>()
                && n >= 1
            {
                RepetitionCount::Count(n.min(MAX_GRID_TRACKS as u16))
            } else {
                continue;
            };
            tracks.push(repeat(rep, vec![track]));
        } else if let Some(track) = parse_simple_track(tok) {
            tracks.push(GridTemplateComponent::Single(track));
        }
    }
    tracks
}

/// Parse `drag-axis` (`both` | `x` | `y`).
#[must_use]
pub fn parse_drag_axis(value: &str) -> DragAxis {
    match value.trim() {
        "x" => DragAxis::Horizontal,
        "y" => DragAxis::Vertical,
        _ => DragAxis::Both,
    }
}

/// Parse `drag-ghost` (`clone` | `pill:<label>` | `none`).
#[must_use]
pub fn parse_drag_ghost(value: &str) -> DragGhost {
    let trimmed = value.trim();
    if trimmed == "none" {
        return DragGhost::None;
    }
    if let Some(label) = trimmed.strip_prefix("pill:") {
        return DragGhost::Pill(label.to_owned());
    }
    DragGhost::Clone
}

/// Parse `drop-accepts` (comma-separated channel tokens or `"*"`).
#[must_use]
pub fn parse_drop_accepts(value: &str) -> Vec<String> {
    value
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

/// Parse `drop-modes` (comma-separated subset of `before,after,inside`; empty -> default `before,after`).
#[must_use]
pub fn parse_drop_modes(value: &str) -> DropModes {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return DropModes::default();
    }
    let mut modes = DropModes {
        before: false,
        after: false,
        inside: false,
    };
    for part in trimmed.split(',') {
        match part.trim() {
            "before" => modes.before = true,
            "after" => modes.after = true,
            "inside" => modes.inside = true,
            _ => {}
        }
    }
    if modes.is_empty() {
        DropModes::default()
    } else {
        modes
    }
}

/// Parse `drop-axis` (`auto` | `x` | `y`).
#[must_use]
pub fn parse_drop_axis(value: &str) -> DropAxis {
    match value.trim() {
        "x" => DropAxis::Horizontal,
        "y" => DropAxis::Vertical,
        _ => DropAxis::Auto,
    }
}

/// Parse `layout-align` (`start` | `center` | `end` | `stretch`).
#[must_use]
pub fn parse_align(value: &str) -> AlignItems {
    match value.trim() {
        "start" => AlignItems::START,
        "center" => AlignItems::CENTER,
        "end" => AlignItems::END,
        "stretch" => AlignItems::STRETCH,
        _ => AlignItems::default(),
    }
}

/// Parse `layout-align-self` (`auto` | `start` | `center` | `end` | `stretch`).
#[must_use]
pub fn parse_align_self(value: &str) -> Option<AlignSelf> {
    match value.trim() {
        "start" => Some(AlignSelf::START),
        "center" => Some(AlignSelf::CENTER),
        "end" => Some(AlignSelf::END),
        "stretch" => Some(AlignSelf::STRETCH),
        _ => None,
    }
}

/// Parse `layout-justify` (`start` | `center` | `end` | `between`).
#[must_use]
pub fn parse_justify(value: &str) -> JustifyContent {
    match value.trim() {
        "start" => JustifyContent::START,
        "center" => JustifyContent::CENTER,
        "end" => JustifyContent::END,
        "between" => JustifyContent::SPACE_BETWEEN,
        _ => JustifyContent::default(),
    }
}

/// Parse `transition` (`<prop>:<ms>:<ease>,...`).
#[must_use]
pub fn parse_transitions(value: &str) -> Vec<TransitionSpec> {
    let mut specs = Vec::new();
    for entry in value.split(',') {
        let trimmed = entry.trim();
        if trimmed.is_empty() {
            continue;
        }
        let mut parts = trimmed.split(':');
        let Some(prop_str) = parts.next() else {
            continue;
        };
        let Some(ms_str) = parts.next() else {
            continue;
        };
        let ease_str = parts.next().unwrap_or("ease-out");
        let (Some(prop), Ok(duration_ms), Some(easing)) = (
            TransitionProp::parse(prop_str),
            ms_str.trim().parse::<u32>(),
            Easing::parse(ease_str),
        ) else {
            continue;
        };
        let looping = match parts.next().map(str::trim) {
            None | Some("") => false,
            Some("loop") if prop == TransitionProp::Transform => true,
            Some(_) => continue,
        };
        if let Some(existing) = specs
            .iter_mut()
            .find(|s: &&mut TransitionSpec| s.prop == prop)
        {
            existing.duration_ms = duration_ms;
            existing.easing = easing;
            existing.looping = looping;
        } else {
            specs.push(TransitionSpec {
                prop,
                duration_ms,
                easing,
                looping,
            });
        }
    }
    specs
}

/// Parse `shape-bars` (semicolon-separated `x,y,w,h,r,#RRGGBBAA`).
#[must_use]
pub fn parse_shape_bars(value: &str) -> Vec<ShapeBar> {
    let mut bars = Vec::new();
    for entry in value.split(';') {
        let trimmed = entry.trim();
        if trimmed.is_empty() {
            continue;
        }
        let parts: Vec<&str> = trimmed.split(',').map(str::trim).collect();
        if parts.len() != 6 {
            continue;
        }
        if let (Some(x), Some(y), Some(w), Some(h), Some(r), Some(color)) = (
            parse_f32(parts[0]),
            parse_f32(parts[1]),
            parse_f32(parts[2]),
            parse_f32(parts[3]),
            parse_f32(parts[4]),
            parse_color(parts[5]),
        ) {
            bars.push(ShapeBar {
                x,
                y,
                w: w.max(0.0),
                h: h.max(0.0),
                r: r.max(0.0),
                color,
            });
        }
    }
    bars
}

const fn elevation(mapping: ElevationMapping, stops: [(u32, f32); 2]) -> ElevationBorder {
    ElevationBorder {
        mapping,
        stops: [
            ElevationStop {
                position: stops[0].1,
                color: rgba_hex(stops[0].0),
            },
            ElevationStop {
                position: stops[1].1,
                color: rgba_hex(stops[1].0),
            },
        ],
    }
}

const fn rgba_hex(rgba: u32) -> Color {
    let [r, g, b, a] = rgba.to_be_bytes();
    Color::from_rgba8(r, g, b, a)
}

const BOTTOM: ElevationMapping = ElevationMapping::Absolute(ElevationAnchor::Bottom);
const TOP: ElevationMapping = ElevationMapping::Absolute(ElevationAnchor::Top);

/// Parse `paint-elevation-border`.
///
/// Fluent 2 elevation-border presets:
/// `control-light` / `control-dark`, `accent-light` / `accent-dark`,
/// `text-light` / `text-dark`, `circle-light` / `circle-dark`, plus
/// `text-focused:<#accent>,<#base>` (2 DIP hard-edge bottom band in `accent`,
/// `base` elsewhere). `none` or empty clears the border.
#[must_use]
pub fn parse_elevation_border(value: &str) -> Option<ElevationBorder> {
    let value = value.trim();
    let preset = match value {
        "control-light" => elevation(BOTTOM, [(0x0000_0029, 0.99), (0x0000_000F, 3.0)]),
        "control-dark" => elevation(TOP, [(0xFFFF_FF18, 0.99), (0xFFFF_FF12, 3.0)]),
        "accent-light" => elevation(BOTTOM, [(0x0000_0066, 0.99), (0xFFFF_FF14, 3.0)]),
        "accent-dark" => elevation(BOTTOM, [(0x0000_0023, 0.99), (0xFFFF_FF14, 3.0)]),
        "text-light" => elevation(BOTTOM, [(0x0000_0072, 1.0), (0x0000_000F, 2.0)]),
        "text-dark" => elevation(BOTTOM, [(0xFFFF_FF8B, 1.0), (0xFFFF_FF12, 2.0)]),
        "circle-light" => elevation(
            ElevationMapping::Relative,
            [(0x0000_000F, 0.5), (0x0000_0029, 0.7)],
        ),
        "circle-dark" => elevation(
            ElevationMapping::Relative,
            [(0xFFFF_FF12, 0.5), (0xFFFF_FF18, 0.7)],
        ),
        _ => {
            let args = value.strip_prefix("text-focused:")?;
            let (accent, base) = args.split_once(',')?;
            return Some(ElevationBorder {
                mapping: BOTTOM,
                stops: [
                    ElevationStop {
                        position: 2.0,
                        color: parse_color(accent)?,
                    },
                    ElevationStop {
                        position: 2.0,
                        color: parse_color(base)?,
                    },
                ],
            });
        }
    };
    Some(preset)
}

const fn shadow(offset_y: f32, blur: f32, rgba: u32) -> ShadowLayer {
    ShadowLayer {
        offset_x: 0.0,
        offset_y,
        blur,
        color: rgba_hex(rgba),
    }
}

/// Fluent 2 shadow presets.
fn shadow_preset(name: &str) -> Option<&'static [ShadowLayer]> {
    const CARD_REST_LIGHT: [ShadowLayer; 1] = [shadow(2.0, 4.0, 0x0000_000A)];
    const CARD_HOVER_LIGHT: [ShadowLayer; 1] = [shadow(2.0, 4.0, 0x0000_001A)];
    const TOOLTIP_LIGHT: [ShadowLayer; 1] = [shadow(4.0, 8.0, 0x0000_0024)];
    const FLYOUT_LIGHT: [ShadowLayer; 1] = [shadow(8.0, 16.0, 0x0000_0024)];
    const DIALOG_LIGHT: [ShadowLayer; 2] = [
        shadow(2.0, 21.0, 0x0000_0026),
        shadow(32.0, 64.0, 0x0000_0030),
    ];
    const CARD_REST_DARK: [ShadowLayer; 1] = [shadow(2.0, 4.0, 0x0000_0021)];
    const CARD_HOVER_DARK: [ShadowLayer; 1] = [shadow(2.0, 4.0, 0x0000_0042)];
    const TOOLTIP_DARK: [ShadowLayer; 1] = [shadow(4.0, 8.0, 0x0000_0042)];
    const FLYOUT_DARK: [ShadowLayer; 1] = [shadow(8.0, 16.0, 0x0000_0042)];
    const DIALOG_DARK: [ShadowLayer; 2] = [
        shadow(2.0, 21.0, 0x0000_005E),
        shadow(32.0, 64.0, 0x0000_005E),
    ];
    let layers: &'static [ShadowLayer] = match name {
        "card-rest-light" => &CARD_REST_LIGHT,
        "card-hover-light" => &CARD_HOVER_LIGHT,
        "tooltip-light" => &TOOLTIP_LIGHT,
        "flyout-light" => &FLYOUT_LIGHT,
        "dialog-light" => &DIALOG_LIGHT,
        "card-rest-dark" => &CARD_REST_DARK,
        "card-hover-dark" => &CARD_HOVER_DARK,
        "tooltip-dark" => &TOOLTIP_DARK,
        "flyout-dark" => &FLYOUT_DARK,
        "dialog-dark" => &DIALOG_DARK,
        _ => return None,
    };
    Some(layers)
}

/// Parse `paint-shadow`: semicolon-separated entries, each either a Fluent 2
/// preset name (`card-rest-light`, `card-hover-light`, `tooltip-light`,
/// `flyout-light`, `dialog-light`, or the `-dark` variants) or an explicit
/// `x,y,blur,#RRGGBBAA` layer. Malformed entries are skipped; `none` or empty
/// yields no shadow.
#[must_use]
pub fn parse_shadows(value: &str) -> Vec<ShadowLayer> {
    let mut layers = Vec::new();
    for entry in value.split(';') {
        let entry = entry.trim();
        if entry.is_empty() || entry == "none" {
            continue;
        }
        if let Some(preset) = shadow_preset(entry) {
            layers.extend_from_slice(preset);
            continue;
        }
        let parts: Vec<&str> = entry.split(',').map(str::trim).collect();
        if let [x, y, blur, color] = parts.as_slice()
            && let (Some(offset_x), Some(offset_y), Some(blur), Some(color)) = (
                parse_f32(x),
                parse_f32(y),
                parse_f32(blur),
                parse_color(color),
            )
        {
            layers.push(ShadowLayer {
                offset_x,
                offset_y,
                blur: blur.max(0.0),
                color,
            });
        }
    }
    layers
}

/// Parse a `transform` attribute: space-separated `translate(tx,ty)`,
/// `rotate(deg)`, `scale(s)` or `scale(sx,sy)` and `origin(ox%,oy%)`
/// functions in any order. Empty text is the identity; any malformed
/// function or non-finite number rejects the whole value.
#[must_use]
pub fn parse_transform(value: &str) -> Option<Transform2D> {
    let mut transform = Transform2D::IDENTITY;
    let mut rest = value.trim();
    while !rest.is_empty() {
        let open = rest.find('(')?;
        let close = rest.find(')')?;
        if close < open {
            return None;
        }
        let name = rest[..open].trim();
        let args: Vec<f32> = rest[open + 1..close]
            .split(',')
            .map(|arg| {
                let arg = arg.trim();
                let arg = arg.strip_suffix('%').unwrap_or(arg);
                arg.parse::<f32>().ok().filter(|v| v.is_finite())
            })
            .collect::<Option<Vec<f32>>>()?;
        match (name, args.as_slice()) {
            ("translate", [x, y]) => {
                transform.tx = *x;
                transform.ty = *y;
            }
            ("rotate", [deg]) => transform.rotate_rad = deg.to_radians(),
            ("scale", [s]) => {
                transform.sx = *s;
                transform.sy = *s;
            }
            ("scale", [sx, sy]) => {
                transform.sx = *sx;
                transform.sy = *sy;
            }
            ("origin", [ox, oy]) => {
                transform.origin_x_frac = ox / 100.0;
                transform.origin_y_frac = oy / 100.0;
            }
            _ => return None,
        }
        rest = rest[close + 1..].trim_start();
    }
    Some(transform)
}

/// Parse `stroke-join` (`miter` | `round` | `bevel`).
#[must_use]
pub fn parse_stroke_join(value: &str) -> Option<StrokeJoin> {
    match value.trim() {
        "miter" => Some(StrokeJoin::Miter),
        "round" => Some(StrokeJoin::Round),
        "bevel" => Some(StrokeJoin::Bevel),
        _ => None,
    }
}

/// Parse `stroke-cap` (`butt` | `round` | `square`).
#[must_use]
pub fn parse_stroke_cap(value: &str) -> Option<StrokeCap> {
    match value.trim() {
        "butt" => Some(StrokeCap::Butt),
        "round" => Some(StrokeCap::Round),
        "square" => Some(StrokeCap::Square),
        _ => None,
    }
}

/// Parse `fill-rule` (`nonzero` | `evenodd`).
#[must_use]
pub fn parse_fill_rule(value: &str) -> Option<FillRule> {
    match value.trim() {
        "nonzero" => Some(FillRule::NonZero),
        "evenodd" => Some(FillRule::EvenOdd),
        _ => None,
    }
}

/// Parse `stroke-scaling` (`world` | `screen`).
#[must_use]
pub fn parse_stroke_scaling(value: &str) -> Option<StrokeScaling> {
    match value.trim() {
        "world" => Some(StrokeScaling::World),
        "screen" => Some(StrokeScaling::Screen),
        _ => None,
    }
}

/// Parse `image-fit` (`contain` | `cover` | `fill`).
#[must_use]
pub fn parse_image_fit(value: &str) -> ImageFit {
    match value.trim() {
        "cover" => ImageFit::Cover,
        "fill" => ImageFit::Fill,
        _ => ImageFit::Contain,
    }
}

/// Parse `pick` (`auto` | `none` | `fill` | `stroke` | `bounds` |
/// `visible-painted`).
#[must_use]
pub fn parse_pick(value: &str) -> Option<PickMode> {
    match value.trim() {
        "" | "auto" => Some(PickMode::Auto),
        "none" => Some(PickMode::None),
        "fill" => Some(PickMode::Fill),
        "stroke" => Some(PickMode::Stroke),
        "bounds" => Some(PickMode::Bounds),
        "visible-painted" => Some(PickMode::VisiblePainted),
        _ => None,
    }
}

/// Parse a `stroke-dash` value `a,b,...[@offset]` into `(pattern, offset)`.
///
/// Empty text is a solid stroke. Lengths must be finite and non-negative
/// with a positive sum; otherwise the whole value is rejected.
#[must_use]
pub fn parse_stroke_dash(value: &str) -> Option<(Vec<f64>, f64)> {
    let value = value.trim();
    if value.is_empty() {
        return Some((Vec::new(), 0.0));
    }
    let (pattern, offset) = match value.split_once('@') {
        Some((pattern, offset)) => (pattern, offset.trim().parse::<f64>().ok()?),
        None => (value, 0.0),
    };
    let lengths = pattern
        .split(',')
        .map(|len| len.trim().parse::<f64>().ok())
        .collect::<Option<Vec<f64>>>()?;
    let valid = offset.is_finite()
        && lengths.iter().all(|len| len.is_finite() && *len >= 0.0)
        && lengths.iter().sum::<f64>() > 0.0;
    valid.then_some((lengths, offset))
}

/// Parse a non-negative integer attribute (`a11y-row-index`, `a11y-level`, ...).
#[must_use]
pub fn parse_usize(value: &str) -> Option<usize> {
    value.trim().parse::<usize>().ok()
}

/// Parse `max-length` (`<u32>` Unicode scalar cap; empty or invalid = unlimited).
#[must_use]
pub fn parse_max_length(value: &str) -> Option<u32> {
    value.trim().parse::<u32>().ok()
}

/// Parse `selection-range` (`<anchor>,<focus>` Unicode scalar indices).
#[must_use]
pub fn parse_selection_range(value: &str) -> Option<(usize, usize)> {
    let trimmed = value.trim();
    let (a, f) = trimmed.split_once(',')?;
    let anchor = a.trim().parse::<usize>().ok()?;
    let focus = f.trim().parse::<usize>().ok()?;
    Some((anchor, focus))
}

/// Parse `wheel-policy` (`capture-when-focused` | `default` / empty).
#[must_use]
pub fn parse_wheel_policy(value: &str) -> WheelPolicy {
    match value.trim() {
        "capture-when-focused" => WheelPolicy::CaptureWhenFocused,
        _ => WheelPolicy::Default,
    }
}

/// Parse `a11y-sort` (`ascending` | `descending`; anything else clears it).
#[must_use]
pub fn parse_a11y_sort(value: &str) -> Option<A11ySort> {
    match value.trim() {
        "ascending" => Some(A11ySort::Ascending),
        "descending" => Some(A11ySort::Descending),
        _ => None,
    }
}

/// Parse `a11y-role`.
#[must_use]
pub fn parse_a11y_role(value: &str) -> Option<A11yRole> {
    match value.trim() {
        "table" => Some(A11yRole::Table),
        "grid" | "data-grid" => Some(A11yRole::Grid),
        "tree-grid" | "treegrid" => Some(A11yRole::TreeGrid),
        "header" => Some(A11yRole::Header),
        "row" => Some(A11yRole::Row),
        "cell" => Some(A11yRole::Cell),
        "column-header" => Some(A11yRole::ColumnHeader),
        "row-header" | "rowheader" => Some(A11yRole::RowHeader),
        "row-group" | "rowgroup" => Some(A11yRole::RowGroup),
        "tree" => Some(A11yRole::Tree),
        "tree-item" => Some(A11yRole::TreeItem),
        "menu-bar" | "menubar" => Some(A11yRole::MenuBar),
        "menu" => Some(A11yRole::Menu),
        "menu-item" => Some(A11yRole::MenuItem),
        "dialog" => Some(A11yRole::Dialog),
        "tooltip" => Some(A11yRole::Tooltip),
        "splitter" => Some(A11yRole::Splitter),
        "status" => Some(A11yRole::Status),
        "alert" => Some(A11yRole::Alert),
        "navigation" => Some(A11yRole::Navigation),
        "button" => Some(A11yRole::Button),
        "link" => Some(A11yRole::Link),
        "checkbox" | "check-box" => Some(A11yRole::CheckBox),
        "switch" => Some(A11yRole::Switch),
        "radio" | "radio-button" => Some(A11yRole::Radio),
        "radio-group" | "radiogroup" => Some(A11yRole::RadioGroup),
        "slider" => Some(A11yRole::Slider),
        "spin-button" | "spinbutton" => Some(A11yRole::SpinButton),
        "text-input" => Some(A11yRole::TextInput),
        "multiline-text-input" | "text-area" => Some(A11yRole::MultilineTextInput),
        "search" => Some(A11yRole::Search),
        "group" => Some(A11yRole::Group),
        "region" => Some(A11yRole::Region),
        "heading" => Some(A11yRole::Heading),
        "progress" => Some(A11yRole::Progress),
        "disclosure" => Some(A11yRole::Disclosure),
        "separator" => Some(A11yRole::Separator),
        "image" => Some(A11yRole::Image),
        "label" => Some(A11yRole::Label),
        "tab-list" | "tablist" => Some(A11yRole::TabList),
        "tab" => Some(A11yRole::Tab),
        "tab-panel" | "tabpanel" => Some(A11yRole::TabPanel),
        "combo-box" | "combobox" => Some(A11yRole::ComboBox),
        "list-box" | "listbox" => Some(A11yRole::ListBox),
        "list-box-option" | "option" => Some(A11yRole::ListBoxOption),
        "toolbar" => Some(A11yRole::Toolbar),
        "graphics-document" => Some(A11yRole::GraphicsDocument),
        "graphics-object" => Some(A11yRole::GraphicsObject),
        "graphics-symbol" => Some(A11yRole::GraphicsSymbol),
        "figure" => Some(A11yRole::Figure),
        "list" => Some(A11yRole::List),
        "list-item" | "listitem" => Some(A11yRole::ListItem),
        "generic" => Some(A11yRole::Generic),
        _ => None,
    }
}

/// Parse `a11y-live`.
#[must_use]
pub fn parse_a11y_live(value: &str) -> Option<A11yLive> {
    match value.trim() {
        "off" => Some(A11yLive::Off),
        "polite" => Some(A11yLive::Polite),
        "assertive" => Some(A11yLive::Assertive),
        _ => None,
    }
}

/// Parse `a11y-checked`.
#[must_use]
pub fn parse_a11y_checked(value: &str) -> Option<A11yChecked> {
    match value.trim() {
        "true" => Some(A11yChecked::True),
        "false" => Some(A11yChecked::False),
        "mixed" => Some(A11yChecked::Mixed),
        _ => None,
    }
}

/// Parse `a11y-actions` (comma-separated action keywords).
#[must_use]
pub fn parse_a11y_actions(value: &str) -> A11yActions {
    let mut actions = A11yActions::default();
    for item in value.split(',') {
        match item.trim() {
            "click" => actions.click = true,
            "focus" => actions.focus = true,
            "set-value" => actions.set_value = true,
            "increment" => actions.increment = true,
            "decrement" => actions.decrement = true,
            "expand" => actions.expand = true,
            "collapse" => actions.collapse = true,
            "select" => actions.select = true,
            "add-to-selection" => actions.add_to_selection = true,
            "remove-from-selection" => actions.remove_from_selection = true,
            _ => {}
        }
    }
    actions
}

/// Parse `a11y-announce` (`<seq>|<politeness>|<kind>|<activity_id>|<display_text>`).
///
/// The `display_text` field is everything after the fourth `|` so embedded pipes
/// in localized messages are preserved intact. Empty `display_text` or malformed
/// metadata returns `None`.
#[must_use]
pub fn parse_a11y_announce(node: NodeId, value: &str) -> Option<A11yAnnouncement> {
    let mut parts = value.splitn(5, '|');
    let seq = parts.next()?.trim().parse::<u64>().ok()?;
    let politeness = match parts.next()?.trim() {
        "polite" => AnnouncementPoliteness::Polite,
        "assertive" => AnnouncementPoliteness::Assertive,
        _ => return None,
    };
    let kind = match parts.next()?.trim() {
        "action-completed" => AnnouncementKind::ActionCompleted,
        "action-aborted" => AnnouncementKind::ActionAborted,
        "item-added" => AnnouncementKind::ItemAdded,
        "item-removed" => AnnouncementKind::ItemRemoved,
        "other" => AnnouncementKind::Other,
        _ => return None,
    };
    let activity_id = parts.next()?.trim().to_owned();
    let text = parts.next()?;
    if text.is_empty() {
        return None;
    }
    Some(A11yAnnouncement {
        node,
        seq,
        politeness,
        kind,
        activity_id,
        text: text.to_owned(),
    })
}

/// Apply an `a11y-*` attribute to `A11yProps`. Returns `true` if `key` was an `a11y-*` attr.
pub fn apply_a11y_attr(a11y: &mut A11yProps, key: &str, value: &str) -> bool {
    let opt_str = |v: &str| (!v.is_empty()).then(|| v.to_owned());
    match key {
        "a11y-id" => a11y.id = opt_str(value),
        "a11y-role" => a11y.role = parse_a11y_role(value),
        "a11y-name" => a11y.name = opt_str(value),
        "a11y-description" => a11y.description = opt_str(value),
        "a11y-live" => a11y.live = parse_a11y_live(value).unwrap_or_default(),
        "a11y-disabled" => a11y.disabled = parse_bool(value).unwrap_or(false),
        "a11y-read-only" => a11y.read_only = parse_bool(value).unwrap_or(false),
        "a11y-expanded" => a11y.expanded = parse_bool(value),
        "a11y-checked" => a11y.checked = parse_a11y_checked(value),
        "a11y-selected" => a11y.selected = parse_bool(value),
        "a11y-invalid" => a11y.invalid = parse_bool(value).unwrap_or(false),
        "a11y-value-now" | "a11y-value" => a11y.value_now = parse_f64(value),
        "a11y-value-min" | "a11y-min" => a11y.value_min = parse_f64(value),
        "a11y-value-max" | "a11y-max" => a11y.value_max = parse_f64(value),
        "a11y-value-step" => a11y.value_step = parse_f64(value),
        "a11y-value-text" => a11y.value_text = opt_str(value),
        "a11y-labelled-by" => a11y.labelled_by = opt_str(value),
        "a11y-described-by" => a11y.described_by = opt_str(value),
        "a11y-controls" => a11y.controls = opt_str(value),
        "a11y-active-descendant" => a11y.active_descendant = opt_str(value),
        "a11y-actions" => a11y.actions = parse_a11y_actions(value),
        "a11y-row-index" => a11y.row_index = parse_usize(value),
        "a11y-col-index" => a11y.col_index = parse_usize(value),
        "a11y-row-count" => a11y.row_count = parse_usize(value),
        "a11y-col-count" => a11y.col_count = parse_usize(value),
        "a11y-row-span" => a11y.row_span = parse_usize(value).filter(|&n| n > 0),
        "a11y-col-span" => a11y.col_span = parse_usize(value).filter(|&n| n > 0),
        "a11y-pos-in-set" => a11y.pos_in_set = parse_usize(value).filter(|&n| n > 0),
        "a11y-set-size" => a11y.set_size = parse_usize(value).filter(|&n| n > 0),
        "a11y-level" => a11y.level = parse_usize(value).filter(|&l| l > 0),
        "a11y-landmark" => a11y.landmark = parse_bool(value).unwrap_or(false),
        "a11y-required" => a11y.required = parse_bool(value).unwrap_or(false),
        "a11y-modal" => a11y.modal = parse_bool(value).unwrap_or(false),
        "a11y-multiselectable" => a11y.multiselectable = parse_bool(value).unwrap_or(false),
        "a11y-stable-key" => a11y.stable_key = opt_str(value),
        "a11y-sort" => a11y.sort = parse_a11y_sort(value),
        "a11y-hidden" => a11y.hidden = parse_bool(value).unwrap_or(false),
        "a11y-role-description" => a11y.role_description = opt_str(value),
        _ => return false,
    }
    true
}
