//! Retained scene tree, `taffy` + `parley` layout, `kurbo` hit-testing,
//! focus & Tab traversal, pointer capture & move coalescing, transitions,
//! IME routing, and damage tracking.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use kurbo::{Affine, BezPath, Point, Rect, RoundedRect, Shape, Vec2};
use parley::setting::Tag;
use parley::{
    Alignment, AlignmentOptions, FontContext, FontFamily, FontFeature, FontFeatures, FontStyle,
    FontWeight, Layout, LayoutContext, LineHeight, StyleProperty,
};
use peniko::{Color, ImageAlphaType};
use taffy::prelude::{AvailableSpace, Size, TaffyTree};
use vello_cpu::{PixelMetadata, Pixmap};

use crate::attrs::{
    DragProps, DropProps, InputProps, LayoutProps, PaintProps, ScrollProps, ShapeProps,
    StateInherit, TextEditProps, TextProps, apply_a11y_attr, parse_a11y_announce, parse_align,
    parse_align_self, parse_bool, parse_color, parse_dimension, parse_drag_axis, parse_drag_ghost,
    parse_drop_accepts, parse_drop_axis, parse_drop_modes, parse_edges, parse_elevation_border,
    parse_f32, parse_fill_rule, parse_gradient, parse_grid_line, parse_grid_span,
    parse_grid_tracks, parse_image_fit, parse_inset, parse_justify, parse_length_pct_auto,
    parse_max_length, parse_pick, parse_scrollbar_mode, parse_selection_range, parse_shadows,
    parse_shape_bars, parse_signed_edges, parse_state_inherit, parse_sticky, parse_stroke_cap,
    parse_stroke_dash, parse_stroke_join, parse_stroke_scaling, parse_text_spans, parse_transform,
    parse_transitions, parse_virtual_count, parse_virtual_overscan, parse_virtual_row_height,
    parse_wheel_policy, resolve_font_stack,
};
use crate::buffer::{BufferErrorCode, PreparedBuffer};
use crate::canvas::{
    CanvasProps, CanvasTransform, ForcedColors, LayerKind, LayerProps, MOUSE_PICK_RADIUS_DIP,
    MarkHit, MarkSpace, ResolvedLayer, build_label_layouts, pick_layer_counted,
};
use crate::text_edit::{DefaultWordBreaker, TextEditState, WordBreaker, text_edit_gutter_width};
use crate::transition::{AnimValue, NodeTransitions, TransitionProp};
use crate::types::{
    A11yAnnouncement, A11yChecked, A11yProps, A11yRole, CapturePolicy, ColorBrush, CursorKind,
    DamageTracker, DragAxis, DragGhost, DropAxis, DropPlacement, EdgeWidths, FillRule, ImageFit,
    InputMode, Key, LayoutDir, MarkEventKind, Modifiers, NodeId, NodeKind, PickMode, PointerButton,
    PointerKind, SceneChromeColors, SceneEvent, ScrollAlign, ScrollAxis, ScrollBehavior,
    ScrollbarMode, ShapeKind, TextAlign, TextWrap, Transform2D, WheelPolicy,
};
use crate::viewport::{
    BrushAxis, BrushState, DragMode, GestureSource, KEY_PAN_DIP, KEY_ZOOM_STEP, LassoState, Motion,
    SelectionGesture, ViewportChange, ViewportFrame, ViewportGesture, ViewportPhase, ViewportState,
    WHEEL_ZOOM_PER_NOTCH, WheelMode,
};

/// Context inherited from a parent container while building the Taffy layout tree.
#[derive(Clone, Copy)]
struct ParentLayoutContext {
    dir: Option<LayoutDir>,
    is_grid: bool,
    is_stack: bool,
    is_scroll: bool,
    is_root_scroll: bool,
    constrains_height: bool,
    stretches_cross: bool,
}

impl ParentLayoutContext {
    const fn root() -> Self {
        Self {
            dir: None,
            is_grid: false,
            is_stack: false,
            is_scroll: false,
            is_root_scroll: false,
            constrains_height: false,
            stretches_cross: true,
        }
    }
}

/// Premultiplied RGBA8 raster payload attached to a `NodeKind::Image` or `NodeKind::Box` node.
#[derive(Clone, Debug)]
pub struct SceneImage {
    pub width: u32,
    pub height: u32,
    pub pixmap: Arc<Pixmap>,
}

/// Cache key for `SceneNode::cached_text_layout`.
#[derive(Clone, Copy, Debug, PartialEq)]
struct TextLayoutCacheKey {
    avail_w_bits: u32,
    color: Color,
    wrap: TextWrap,
    font_rev: u64,
}

/// Built-in Fluent 2 scrollbar gutter/hit-zone width in logical DIPs.
pub(crate) const SCROLLBAR_GUTTER_DIP: f64 = 12.0;
/// Built-in Fluent 2 scrollbar resting thumb thickness in logical DIPs.
pub(crate) const SCROLLBAR_THUMB_REST_DIP: f64 = 6.0;
/// Built-in Fluent 2 scrollbar hovered/pressed thumb thickness in logical DIPs.
pub(crate) const SCROLLBAR_THUMB_HOVER_DIP: f64 = 10.0;
/// Built-in Fluent 2 scrollbar minimum thumb length in logical DIPs.
pub(crate) const SCROLLBAR_MIN_THUMB_DIP: f64 = 24.0;
/// Duration of smooth programmatic scroll animations in milliseconds.
const SMOOTH_SCROLL_DURATION_MS: u64 = 180;
/// Edge auto-scroll margin in DIPs during active in-scene drag-and-drop.
const DND_AUTO_SCROLL_MARGIN_DIP: f64 = 36.0;
/// Peak edge auto-scroll speed in DIPs per second.
const DND_AUTO_SCROLL_MAX_SPEED_DIP_S: f64 = 600.0;

/// Live virtual viewport window tracking state stored on a virtual `prim-scroll`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct VirtualScrollState {
    pub total_rows: u64,
    pub row_height: f64,
    pub mounted_start: u64,
    pub overscan: u32,
    pub top_chrome_h: f64,
    pub bottom_chrome_h: f64,
    pub body_view_h: f64,
    pub emitted_start: u64,
    pub emitted_count: u64,
    pub emitted_total: u64,
    pub has_emitted: bool,
}

/// Which scrollbar axis is hovered or dragged.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum ScrollbarAxis {
    Vertical,
    Horizontal,
}

/// Computed `f64` scrollbar geometry for a `NodeKind::Scroll` node.
#[derive(Clone, Copy, Debug)]
pub(crate) struct ScrollbarGeom {
    pub track_rect: Rect,
    pub thumb_rect: Rect,
    pub track_travel: f64,
    pub max_scroll: f64,
    pub page_size: f64,
}

/// Active scrollbar thumb drag capture state.
#[derive(Clone, Copy, Debug)]
struct ScrollbarDrag {
    node: NodeId,
    axis: ScrollbarAxis,
    start_pointer: f64,
    start_scroll: f64,
    track_travel: f64,
    max_scroll: f64,
}

/// Smooth programmatic scroll animation (180 ms cubic ease-out).
#[derive(Clone, Copy, Debug)]
struct SmoothScrollAnim {
    node: NodeId,
    start_x: f64,
    start_y: f64,
    target_x: f64,
    target_y: f64,
    start_ms: u64,
    duration_ms: u64,
}

/// Validated active drop target hovered during an in-scene drag.
#[derive(Clone, Debug, PartialEq)]
pub struct ActiveDropTarget {
    pub node: NodeId,
    pub target_key: String,
    pub placement: DropPlacement,
    pub horizontal: bool,
}

/// In-scene drag-and-drop state machine (`Idle -> Pending -> Dragging`).
#[derive(Clone, Debug, Default, PartialEq)]
pub enum DragState {
    #[default]
    Idle,
    Pending {
        source_node: NodeId,
        source_key: String,
        channel: String,
        threshold: f32,
        axis: DragAxis,
        ghost: DragGhost,
        start_pt: Point,
        grab_offset: Vec2,
    },
    Dragging {
        source_node: NodeId,
        source_key: String,
        channel: String,
        axis: DragAxis,
        ghost: DragGhost,
        start_pt: Point,
        pointer_pt: Point,
        grab_offset: Vec2,
        last_over: Option<ActiveDropTarget>,
        last_auto_scroll_ms: Option<u64>,
    },
}

/// One retained node in a `Scene`.
pub struct SceneNode {
    pub id: NodeId,
    pub kind: NodeKind,
    pub parent: Option<NodeId>,
    pub children: Vec<NodeId>,
    pub layout_props: LayoutProps,
    pub paint_props: PaintProps,
    pub text_props: TextProps,
    pub text_content: String,
    pub shape_props: ShapeProps,
    pub scroll_props: ScrollProps,
    pub drag_props: DragProps,
    pub drop_props: DropProps,
    pub text_edit_props: TextEditProps,
    pub input_props: InputProps,
    pub a11y: A11yProps,
    pub transitions: NodeTransitions,
    pub text_edit: Option<TextEditState>,
    /// Current scroll offset in logical DIPs (exact `f64` for >10^13 rows).
    pub scroll_x: f64,
    pub scroll_y: f64,
    /// Measured or virtualized content dimensions in logical DIPs.
    pub content_w: f64,
    pub content_h: f64,
    /// Virtual viewport state and hysteresis tracking (`prim-scroll`).
    pub virtual_scroll: Option<Box<VirtualScrollState>>,
    /// Combined height in DIPs of direct `layout-sticky="top"` children (`prim-scroll`).
    pub(crate) sticky_top_chrome_h: f64,
    /// Combined height in DIPs of direct `layout-sticky="bottom"` children (`prim-scroll`).
    pub(crate) sticky_bottom_chrome_h: f64,
    /// Descendants with `layout-sticky != None` cached per layout for O(sticky) scroll updates.
    pub sticky_descendants: Vec<NodeId>,
    /// Layout rect relative to parent in logical DIPs.
    pub local_rect: Rect,
    /// Scrolled position in viewport logical DIPs before sticky clamping.
    pub base_abs_rect: Rect,
    /// Resolved absolute rect in viewport logical DIPs (including scroll & sticky offsets).
    pub abs_rect: Rect,
    /// Active sticky offset applied relative to `base_abs_rect` (and ancestor sticky shifts).
    pub sticky_offset: (f64, f64),
    /// Width of the synchronized cells pinned between this cell and its edge.
    /// Used only for an automatic horizontal inset.
    grid_pin_inset: f64,
    /// Whether this sticky node is currently clamped against each edge.
    pub is_stuck_top: bool,
    pub is_stuck_bottom: bool,
    pub is_stuck_left: bool,
    pub is_stuck_right: bool,
    /// Cached flag: true if any direct child has `layout-sticky != None`.
    pub has_sticky_children: bool,
    /// Cached Parley layout for `NodeKind::Text`.
    pub(crate) cached_text_layout: Option<Layout<ColorBrush>>,
    /// Cache key for `cached_text_layout` (width, colour, wrap mode, font rev).
    cached_text_layout_key: Option<TextLayoutCacheKey>,
    /// Display string actually laid out when `TextWrap::Ellipsis` truncated
    /// `text_content` (`None` when `text_content` fits untruncated).
    cached_display_text: Option<String>,
    /// `shape-path` parsed once when the attribute changes (never per paint).
    /// `None` when the path is empty or not valid SVG path data.
    pub shape_path: Option<BezPath>,
    /// Bumped whenever the node's visual content changes (paint, shape,
    /// text, style) without regard to where it is drawn.
    pub content_rev: u64,
    /// Bumped whenever the node's placement changes (layout rect or
    /// transform) without changing its content.
    pub transform_rev: u64,
    /// Combined transform of all ancestors (identity unless an ancestor has
    /// a `transform` or `scale`), mapping this node's layout space to the
    /// viewport in DIPs.
    pub parent_affine: Affine,
    /// World space of a `prim-canvas`.
    pub canvas_props: CanvasProps,
    /// Columns, style and buffer slots of a `prim-layer`.
    pub layer_props: Option<Box<LayerProps>>,
    /// `layer_props` resolved for painting and picking, rebuilt on change.
    pub(crate) layer_resolved: Option<Arc<ResolvedLayer>>,
    /// Layer slots already reported as mismatched (`buffer-error`).
    reported_mismatch: Vec<u16>,
    /// Committed and live viewport of a `prim-canvas`.
    pub(crate) viewport: Option<Box<ViewportState>>,
    /// Active brush or lasso selection preview of a `prim-canvas`.
    pub(crate) selection_gesture: Option<SelectionGesture>,
    /// Whether this node emits `SceneEvent::Size` when its laid-out DIP size changes.
    pub observes_size: bool,
    /// Last `(width, height)` in rounded DIPs emitted via `SceneEvent::Size`.
    last_reported_size: Option<(u32, u32)>,
    /// Bitmap scaling mode for `NodeKind::Image` (`image-fit` wire attr).
    pub image_fit: ImageFit,
    /// Premultiplied RGBA8 bitmap attached to a `NodeKind::Image` node.
    pub image: Option<SceneImage>,
    /// Premultiplied RGBA8 backdrop bitmap attached to a `NodeKind::Box` node
    /// (painted across the full border-box clipped to `radius`).
    pub bg_image: Option<SceneImage>,
    /// Whether the pointer is currently hovering this node (or inherited from parent).
    pub is_hovered: bool,
    /// Whether a primary press is currently active on this node (or inherited from parent).
    pub is_pressed: bool,
    /// Whether keyboard focus is currently on this node (or inherited from parent).
    pub is_focused: bool,
    /// Whether an ancestor's disabled state is inherited by this node.
    pub is_disabled_inherited: bool,
    /// Start timestamp in milliseconds for the host-side indeterminate progress sweep.
    pub progress_sweep_start_ms: Option<u64>,
    /// Whether this node carries `spec-kind="radio-group"` for roving tabindex.
    pub is_radio_group: bool,
}

impl SceneNode {
    fn new(id: NodeId, kind: NodeKind) -> Self {
        let text_edit_props = TextEditProps::default();
        let text_edit = (kind == NodeKind::TextEdit).then(|| TextEditState::new(&text_edit_props));
        Self {
            id,
            kind,
            parent: None,
            children: Vec::new(),
            layout_props: LayoutProps::default(),
            paint_props: PaintProps::default(),
            text_props: TextProps::default(),
            text_content: String::new(),
            shape_props: ShapeProps::default(),
            scroll_props: ScrollProps::default(),
            drag_props: DragProps::default(),
            drop_props: DropProps::default(),
            text_edit_props,
            input_props: InputProps::default(),
            a11y: A11yProps::default(),
            transitions: NodeTransitions::default(),
            text_edit,
            scroll_x: 0.0,
            scroll_y: 0.0,
            content_w: 0.0,
            content_h: 0.0,
            virtual_scroll: None,
            sticky_top_chrome_h: 0.0,
            sticky_bottom_chrome_h: 0.0,
            sticky_descendants: Vec::new(),
            local_rect: Rect::ZERO,
            base_abs_rect: Rect::ZERO,
            abs_rect: Rect::ZERO,
            sticky_offset: (0.0, 0.0),
            grid_pin_inset: 0.0,
            is_stuck_top: false,
            is_stuck_bottom: false,
            is_stuck_left: false,
            is_stuck_right: false,
            has_sticky_children: false,
            cached_text_layout: None,
            cached_text_layout_key: None,
            cached_display_text: None,
            shape_path: None,
            content_rev: 0,
            transform_rev: 0,
            parent_affine: Affine::IDENTITY,
            canvas_props: CanvasProps::default(),
            layer_props: (kind == NodeKind::Layer).then(|| Box::new(LayerProps::new())),
            layer_resolved: None,
            reported_mismatch: Vec::new(),
            viewport: (kind == NodeKind::Canvas).then(Box::default),
            selection_gesture: None,
            observes_size: false,
            last_reported_size: None,
            image_fit: ImageFit::default(),
            image: None,
            bg_image: None,
            is_hovered: false,
            is_pressed: false,
            is_focused: false,
            is_disabled_inherited: false,
            progress_sweep_start_ms: None,
            is_radio_group: false,
        }
    }

    /// Width in logical DIPs of the cached Parley layout for `NodeKind::Text`,
    /// if laid out.
    #[must_use]
    pub fn cached_text_layout_width(&self) -> Option<f32> {
        self.cached_text_layout.as_ref().map(Layout::width)
    }

    /// Display text currently laid out for a `NodeKind::Text` node.
    ///
    /// Returns the `"…"`-truncated string when `TextWrap::Ellipsis` clipped
    /// overflowing content, and `&self.text_content` otherwise. `text_content`
    /// itself is never mutated so accessibility keeps the full caption.
    #[must_use]
    pub fn display_text(&self) -> &str {
        self.cached_display_text
            .as_deref()
            .unwrap_or(&self.text_content)
    }

    fn invalidate_text_layout(&mut self) {
        self.cached_text_layout = None;
        self.cached_text_layout_key = None;
        self.cached_display_text = None;
    }

    /// Content box of a box-like node: the layout rect inside border and
    /// padding.
    #[must_use]
    pub fn content_rect(&self) -> Rect {
        let pad = self.layout_props.pad;
        let border = self.paint_props.border_width;
        let r = self.abs_rect;
        let x0 = r.x0 + f64::from(pad.left + border.left);
        let y0 = r.y0 + f64::from(pad.top + border.top);
        let x1 = (r.x1 - f64::from(pad.right + border.right)).max(x0);
        let y1 = (r.y1 - f64::from(pad.bottom + border.bottom)).max(y0);
        Rect::new(x0, y0, x1, y1)
    }

    /// Visible child bounds, after the frame, padding and reserved scrollbars.
    pub(crate) fn scrollport_rect(&self) -> Rect {
        let mut v = self.content_rect();
        if self.scroll_props.scrollbar_mode == ScrollbarMode::Gutter {
            if matches!(self.scroll_props.axis, ScrollAxis::Y | ScrollAxis::Both) {
                v.x1 = (v.x1 - SCROLLBAR_GUTTER_DIP).max(v.x0);
            }
            if matches!(self.scroll_props.axis, ScrollAxis::X | ScrollAxis::Both) {
                v.y1 = (v.y1 - SCROLLBAR_GUTTER_DIP).max(v.y0);
            }
        }
        v
    }

    pub(crate) fn scrollport_clip(&self) -> RoundedRect {
        let v = self.scrollport_rect();
        let r = self.abs_rect;
        let corner = |x: f64, y: f64| (f64::from(self.effective_radius()) - x.max(y)).max(0.0);
        let (l, t, right, b) = (v.x0 - r.x0, v.y0 - r.y0, r.x1 - v.x1, r.y1 - v.y1);
        RoundedRect::from_rect(
            v,
            (
                corner(l, t),
                corner(right, t),
                corner(right, b),
                corner(l, b),
            ),
        )
    }

    /// Virtual lists reserve space for the header and footer. Exclude that
    /// space even when a row is overscanned behind translucent chrome.
    pub(crate) fn virtual_body_rect(&self) -> Option<Rect> {
        let vs = self.virtual_scroll.as_ref()?;
        if vs.top_chrome_h == 0.0 && vs.bottom_chrome_h == 0.0 {
            return None;
        }
        let v = self.scrollport_rect();
        let y = v.y0 + vs.top_chrome_h;
        Some(Rect::new(v.x0, y, v.x1, y + vs.body_view_h))
    }

    /// World mapping of a `prim-canvas` (layout space, DIPs).
    #[must_use]
    pub fn canvas_transform(&self) -> CanvasTransform {
        CanvasTransform::compute_at(
            self.content_rect(),
            &self.canvas_props,
            self.live_viewport(),
        )
    }

    /// World-to-DIP mapping at the unzoomed rest viewport (`Viewport::REST`).
    #[must_use]
    pub fn rest_canvas_transform(&self) -> CanvasTransform {
        CanvasTransform::compute_at(
            self.content_rect(),
            &self.canvas_props,
            crate::canvas::Viewport::REST,
        )
    }

    /// Viewport drawn now: the live preview of a `prim-canvas`.
    #[must_use]
    pub fn live_viewport(&self) -> crate::canvas::Viewport {
        self.viewport
            .as_ref()
            .map_or(self.canvas_props.viewport, |v| v.preview)
    }

    /// Gesture geometry of a `prim-canvas`.
    #[must_use]
    pub fn viewport_frame(&self) -> ViewportFrame {
        CanvasTransform::frame(self.content_rect(), &self.canvas_props)
    }

    /// The viewport state machine of a `prim-canvas`.
    #[must_use]
    pub fn viewport_state(&self) -> Option<&ViewportState> {
        self.viewport.as_deref()
    }

    /// Active brush or lasso selection preview on a `prim-canvas`.
    #[must_use]
    pub fn selection_gesture(&self) -> Option<&SelectionGesture> {
        self.selection_gesture.as_ref()
    }

    /// Whether this node is disabled either directly or via inherited parent state.
    #[must_use]
    pub fn is_effectively_disabled(&self) -> bool {
        !self.is_enabled() || self.is_disabled_inherited
    }

    /// Whether this node owns interactive state that auto-inheriting child
    /// `prim-text` nodes should follow.
    #[must_use]
    pub(crate) const fn is_interactive_state_owner(&self) -> bool {
        self.paint_props.has_state_overrides()
            || matches!(self.paint_props.state_inherit, StateInherit::Parent)
            || self.input_props.focusable
            || !matches!(self.input_props.capture_pointer, CapturePolicy::None)
            || matches!(self.kind, NodeKind::TextEdit)
    }

    /// Active interactive state fill override (`disabled > pressed > hovered > focused`).
    #[must_use]
    pub fn state_fill_override(&self) -> Option<Color> {
        if self.is_effectively_disabled()
            && let Some(c) = self.paint_props.disabled_fill
        {
            return Some(c);
        }
        if self.is_pressed
            && let Some(c) = self.paint_props.pressed_fill
        {
            return Some(c);
        }
        if self.is_hovered
            && let Some(c) = self.paint_props.hover_fill
        {
            return Some(c);
        }
        if self.is_focused
            && let Some(c) = self.paint_props.focus_fill
        {
            return Some(c);
        }
        None
    }

    /// Target fill color before transitions (state override, else base `fill`).
    #[must_use]
    pub fn target_fill(&self) -> Option<Color> {
        self.state_fill_override().or(self.paint_props.fill)
    }

    /// Effective fill color (including active `fill` transition and state overrides).
    #[must_use]
    pub fn effective_fill(&self) -> Option<Color> {
        if let Some(AnimValue::Color(c)) = self.transitions.current_value(TransitionProp::Fill) {
            return Some(c);
        }
        self.target_fill()
    }

    /// Active interactive state border-color override (`disabled > pressed > hovered > focused`).
    #[must_use]
    pub fn state_border_color_override(&self) -> Option<Color> {
        if self.is_effectively_disabled()
            && let Some(c) = self.paint_props.disabled_border_color
        {
            return Some(c);
        }
        if self.is_pressed
            && let Some(c) = self.paint_props.pressed_border_color
        {
            return Some(c);
        }
        if self.is_hovered
            && let Some(c) = self.paint_props.hover_border_color
        {
            return Some(c);
        }
        if self.is_focused
            && let Some(c) = self.paint_props.focus_border_color
        {
            return Some(c);
        }
        None
    }

    /// Target border color before transitions (state override, else base `border_color`).
    #[must_use]
    pub fn target_border_color(&self) -> Option<Color> {
        self.state_border_color_override()
            .or(self.paint_props.border_color)
    }

    /// Effective border color (including active `border-color` transition and state overrides).
    #[must_use]
    pub fn effective_border_color(&self) -> Option<Color> {
        if let Some(AnimValue::Color(c)) =
            self.transitions.current_value(TransitionProp::BorderColor)
        {
            return Some(c);
        }
        self.target_border_color()
    }

    /// Active interactive state text-color override (`disabled > pressed > hovered > focused`).
    #[must_use]
    pub fn state_text_color_override(&self) -> Option<Color> {
        if self.is_effectively_disabled()
            && let Some(c) = self.text_props.disabled_color
        {
            return Some(c);
        }
        if self.is_pressed
            && let Some(c) = self.text_props.pressed_color
        {
            return Some(c);
        }
        if self.is_hovered
            && let Some(c) = self.text_props.hover_color
        {
            return Some(c);
        }
        if self.is_focused
            && let Some(c) = self.text_props.focus_color
        {
            return Some(c);
        }
        None
    }

    /// Target text color before transitions (state override, else base `text_props.color`).
    #[must_use]
    pub fn target_text_color(&self) -> Color {
        self.state_text_color_override()
            .unwrap_or(self.text_props.color)
    }

    /// Effective text color (including active `color` transition and state overrides).
    #[must_use]
    pub fn effective_text_color(&self) -> Color {
        if let Some(AnimValue::Color(c)) = self.transitions.current_value(TransitionProp::Color) {
            return c;
        }
        self.target_text_color()
    }

    /// Effective opacity clamped to `0.0..=1.0` (including active transition).
    #[must_use]
    pub fn effective_opacity(&self) -> f32 {
        if let Some(AnimValue::Scalar(v)) = self.transitions.current_value(TransitionProp::Opacity)
        {
            return v.clamp(0.0, 1.0);
        }
        self.paint_props.opacity.clamp(0.0, 1.0)
    }

    /// Effective scale factor (including active transition).
    #[must_use]
    pub fn effective_scale(&self) -> f32 {
        if let Some(AnimValue::Scalar(v)) = self.transitions.current_value(TransitionProp::Scale) {
            return v.max(0.001);
        }
        self.paint_props.scale.max(0.001)
    }

    /// Effective corner radius (including active transition).
    #[must_use]
    pub fn effective_radius(&self) -> f32 {
        if let Some(AnimValue::Scalar(v)) = self.transitions.current_value(TransitionProp::Radius) {
            return v.max(0.0);
        }
        self.paint_props.radius.max(0.0)
    }

    /// Effective border widths (including active transition).
    #[must_use]
    pub fn effective_border_width(&self) -> EdgeWidths {
        if let Some(AnimValue::Edges(e)) =
            self.transitions.current_value(TransitionProp::BorderWidth)
        {
            return e;
        }
        self.paint_props.border_width
    }

    /// Whether this node is enabled for interactive input.
    #[must_use]
    pub fn is_enabled(&self) -> bool {
        if self.a11y.disabled {
            return false;
        }
        if self.kind == NodeKind::TextEdit && !self.text_edit_props.enabled {
            return false;
        }
        true
    }

    /// Whether this node is read-only (blocks text mutation while allowing focus,
    /// selection, and clipboard copy).
    #[must_use]
    pub fn is_read_only(&self) -> bool {
        self.a11y.read_only || (self.kind == NodeKind::TextEdit && self.text_edit_props.read_only)
    }

    /// Whether this node can currently hold keyboard focus.
    #[must_use]
    pub fn is_focus_eligible(&self) -> bool {
        if !self.is_enabled() {
            return false;
        }
        self.input_props.focusable || self.kind == NodeKind::TextEdit
    }

    /// Effective decomposed transform (including an active transition).
    #[must_use]
    pub fn effective_transform(&self) -> Transform2D {
        if let Some(AnimValue::Transform(t)) =
            self.transitions.current_value(TransitionProp::Transform)
        {
            return t;
        }
        self.paint_props.transform
    }

    /// This node's own paint transform in viewport DIPs: its `transform`
    /// followed by its legacy centre `scale`. Children inherit it.
    #[must_use]
    pub fn local_affine(&self) -> Affine {
        let rect = self.abs_rect;
        let transform = self.effective_transform().to_affine(rect);
        let scale = self.effective_scale();
        if (scale - 1.0).abs() > f32::EPSILON {
            let cx = (rect.x0 + rect.x1) * 0.5;
            let cy = (rect.y0 + rect.y1) * 0.5;
            transform
                * Affine::translate((cx, cy))
                * Affine::scale(f64::from(scale))
                * Affine::translate((-cx, -cy))
        } else {
            transform
        }
    }

    /// The full transform from this node's layout space to the viewport.
    #[must_use]
    pub fn world_affine(&self) -> Affine {
        self.parent_affine * self.local_affine()
    }

    /// Compute the visual damage bounds of this node in viewport DIPs
    /// (inflated for stroke/border and shadows, through every transform).
    #[must_use]
    pub fn damage_bounds(&self) -> Rect {
        let r = self.abs_rect;
        let pad = f64::from(
            self.effective_border_width()
                .max_side()
                .max(self.shape_props.stroke_width),
        ) + 2.0;
        let mut paint_rect = r;
        // Path data and unwrapped text may paint outside the layout box.
        if self.kind == NodeKind::Shape
            && self.shape_props.kind == ShapeKind::Path
            && let Some(path) = self.shape_path.as_ref()
        {
            let path_box = path.bounding_box() + Vec2::new(r.x0, r.y0);
            if path_box.is_finite() {
                paint_rect = paint_rect.union(path_box);
            }
        }
        if self.kind == NodeKind::Text
            && let Some(layout) = self.cached_text_layout.as_ref()
        {
            let pad_box = self.layout_props.pad;
            let text_box = Rect::new(
                r.x0,
                r.y0,
                r.x0 + f64::from(pad_box.left + layout.full_width().max(layout.width())),
                r.y0 + f64::from(pad_box.top + layout.height()),
            );
            paint_rect = paint_rect.union(text_box);
        }
        let mut bounds = paint_rect.inflate(pad, pad);
        // Drop shadows paint outside the node.
        for layer in &self.paint_props.shadows {
            let extent = f64::from(layer.extent()) + 2.0;
            let shadow = r + Vec2::new(f64::from(layer.offset_x), f64::from(layer.offset_y));
            bounds = bounds.union(shadow.inflate(extent, extent));
        }
        let affine = self.world_affine();
        if affine == Affine::IDENTITY {
            bounds
        } else {
            affine.transform_rect_bbox(bounds).inflate(1.0, 1.0)
        }
    }
}

/// Pending coalesced `PointerMove` packet (`LatestMove` policy).
#[derive(Clone, Debug)]
struct PendingMove {
    node: NodeId,
    x_frac: f32,
    y_frac: f32,
    x_dip: f32,
    y_dip: f32,
    button: PointerButton,
}

impl MarkRef {
    fn same_mark(&self, other: &Self) -> bool {
        self.canvas == other.canvas && self.layer == other.layer && self.id == other.id
    }
}

/// Pure retained UI scene graph with layout, hit-testing, input routing,
/// transitions, text editing, and CPU rasterization.
pub struct Scene {
    pub(crate) nodes: HashMap<NodeId, SceneNode>,
    pub(crate) root: Option<NodeId>,
    pub(crate) font_cx: FontContext,
    pub(crate) layout_cx: LayoutContext<ColorBrush>,
    font_rev: u64,
    word_breaker: Box<dyn WordBreaker>,
    focused: Option<NodeId>,
    hovered: Option<NodeId>,
    captured: Option<NodeId>,
    pressed: Option<NodeId>,
    ime_node: Option<NodeId>,
    window_active: bool,
    window_focused: bool,
    modal_blocked: bool,
    events: Vec<SceneEvent>,
    pending_move: Option<PendingMove>,
    layout_dirty: bool,
    viewport_w: f32,
    viewport_h: f32,
    scale: f32,
    now_ms: u64,
    damage: DamageTracker,
    /// Scroll nodes whose offset `scroll_to` set while layout was stale; their
    /// `SceneEvent::Scroll` is emitted once the next `layout` clamps them.
    pending_scroll_events: Vec<NodeId>,
    /// The one hovered canvas mark (`mark-enter` .. `mark-leave`).
    mark_hover: Option<MarkRef>,
    /// The mark under the last press, matched again on release.
    mark_press: Option<(MarkRef, PointerButton)>,
    /// Modifiers held during the current pointer input.
    input_mods: Modifiers,
    /// Device of the current pointer input.
    pointer_kind: PointerKind,
    /// OS reduced motion: no inertia, no animated viewport jumps.
    reduced_motion: bool,
    /// High Contrast system colours forced on canvas layers.
    forced_colors: Option<ForcedColors>,
    /// A pointer drag panning a canvas, with the last pointer point.
    pan_drag: Option<(NodeId, Point)>,
    /// Canvas currently running a brush or lasso selection drag.
    selection_drag: Option<NodeId>,
    /// Canvases whose `canvas-viewport` changed in the current wire sync.
    viewport_commits: Vec<NodeId>,
    /// The keyboard-focused mark of the focused canvas.
    mark_focus: Option<FocusedMark>,
    /// Candidate marks tested by `pick_mark` since the last drain (`Op::Pick`).
    pick_candidates: u64,
    /// Queued imperative accessibility announcements (`a11y-announce`) waiting
    /// to be drained by `A11yTree::diff_with_sidecar`.
    pending_announcements: Vec<A11yAnnouncement>,
    /// Already-enqueued `(node, seq)` pairs so unchanged frame re-syncs never
    /// double-announce.
    seen_announcement_seqs: HashSet<(NodeId, u64)>,
    /// Theme chrome colors for built-in scrollbars, sticky edge shadows, and DnD overlays.
    chrome_colors: SceneChromeColors,
    /// Active scrollbar thumb drag state.
    scrollbar_drag: Option<ScrollbarDrag>,
    /// Currently hovered built-in scrollbar `(scroll_node, axis)`.
    scrollbar_hover: Option<(NodeId, ScrollbarAxis)>,
    /// Active smooth programmatic scroll animations.
    smooth_scrolls: Vec<SmoothScrollAnim>,
    /// Active in-scene drag-and-drop state machine.
    drag_state: DragState,
    /// Monotonic column-width watermarks for `layout-grid-sync="true"` scopes.
    synced_grids: HashMap<NodeId, SyncedGridState>,
    /// Counters drained into `host/src/work.rs`.
    virtual_window_shifts: u64,
    sticky_resolves: u64,
    dnd_hit_tests: u64,
    view_creates: u64,
    view_removes: u64,
}

/// Monotonic intrinsic column-width state for one `layout-grid-sync="true"` scope
/// so virtual scrolling stays stable without horizontal column jitter.
#[derive(Clone, Debug, Default)]
struct SyncedGridState {
    spec_hash: u64,
    watermarks: Vec<f32>,
}

/// A keyboard- or UIA-focused mark, with its place in navigation order so
/// focus can move to a neighbour when it disappears.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FocusedMark {
    canvas: NodeId,
    layer: NodeId,
    id: u32,
    /// `(layer position, draw position)`.
    pos: (usize, usize),
}

/// A labelled mark exposed to accessibility (`GraphicsSymbol`).
#[derive(Clone, Debug, PartialEq)]
pub struct A11yMark {
    pub id: u32,
    pub label: String,
    /// Bounds in the canvas's layout space (DIPs), clipped to its content.
    pub bounds: Option<Rect>,
    /// 1-based position among the layer's labelled shown marks.
    pub position: usize,
}

/// One entry of a canvas's mark navigation order.
#[derive(Clone, Copy, Debug)]
struct NavMark {
    layer: NodeId,
    id: u32,
    pos: (usize, usize),
}

/// A mark of one layer of one canvas, as reported in mark events.
#[derive(Clone, Debug, PartialEq)]
struct MarkRef {
    canvas: NodeId,
    layer: NodeId,
    layer_key: String,
    id: u32,
    world: Point,
    dip: (f32, f32),
}

impl Default for Scene {
    fn default() -> Self {
        Self::new()
    }
}

impl Scene {
    /// Create a new empty `Scene` with an empty `FontContext` and `DefaultWordBreaker`.
    #[must_use]
    pub fn new() -> Self {
        Self::with_font_context(FontContext::new())
    }

    /// Create a new empty `Scene` using a caller-supplied `FontContext`
    /// (e.g. a system-populated DirectWrite collection from Phase 2 host code).
    #[must_use]
    pub fn with_font_context(font_cx: FontContext) -> Self {
        Self {
            nodes: HashMap::new(),
            root: None,
            font_cx,
            layout_cx: LayoutContext::new(),
            font_rev: 0,
            word_breaker: Box::new(DefaultWordBreaker),
            focused: None,
            hovered: None,
            captured: None,
            pressed: None,
            ime_node: None,
            window_active: true,
            window_focused: true,
            modal_blocked: false,
            events: Vec::new(),
            pending_move: None,
            layout_dirty: true,
            viewport_w: 0.0,
            viewport_h: 0.0,
            scale: 1.0,
            now_ms: 0,
            damage: DamageTracker::default(),
            pending_scroll_events: Vec::new(),
            mark_hover: None,
            mark_press: None,
            input_mods: Modifiers::default(),
            pointer_kind: PointerKind::Mouse,
            reduced_motion: false,
            forced_colors: None,
            pan_drag: None,
            selection_drag: None,
            viewport_commits: Vec::new(),
            mark_focus: None,
            pick_candidates: 0,
            pending_announcements: Vec::new(),
            seen_announcement_seqs: HashSet::new(),
            chrome_colors: SceneChromeColors::default(),
            scrollbar_drag: None,
            scrollbar_hover: None,
            smooth_scrolls: Vec::new(),
            drag_state: DragState::Idle,
            synced_grids: HashMap::new(),
            virtual_window_shifts: 0,
            sticky_resolves: 0,
            dnd_hit_tests: 0,
            view_creates: 0,
            view_removes: 0,
        }
    }

    /// Update theme chrome colors for built-in scrollbars, sticky edge shadows,
    /// and drag-and-drop overlays (0 Roc turns on theme switch).
    pub fn set_chrome_colors(&mut self, colors: SceneChromeColors) {
        if self.chrome_colors != colors {
            self.chrome_colors = colors;
            self.damage.mark_full();
        }
    }

    /// Active theme chrome colors.
    #[must_use]
    pub const fn chrome_colors(&self) -> SceneChromeColors {
        self.chrome_colors
    }

    /// Active in-scene drag-and-drop state (for renderer & tests).
    #[must_use]
    pub const fn drag_state(&self) -> &DragState {
        &self.drag_state
    }

    /// Currently hovered built-in scrollbar `(node, axis)`, if any.
    #[must_use]
    pub(crate) const fn scrollbar_hover(&self) -> Option<(NodeId, ScrollbarAxis)> {
        self.scrollbar_hover
    }

    /// Currently pressed/dragged built-in scrollbar `(node, axis)`, if any.
    #[must_use]
    pub(crate) fn scrollbar_pressed(&self) -> Option<(NodeId, ScrollbarAxis)> {
        self.scrollbar_drag.map(|d| (d.node, d.axis))
    }

    /// Drain the `virtual-window-shift` counter since the last drain.
    pub fn take_virtual_window_shifts(&mut self) -> u64 {
        std::mem::take(&mut self.virtual_window_shifts)
    }

    /// Drain the `sticky-resolve` counter since the last drain.
    pub fn take_sticky_resolves(&mut self) -> u64 {
        std::mem::take(&mut self.sticky_resolves)
    }

    /// Drain the `dnd-hit-test` counter since the last drain.
    pub fn take_dnd_hit_tests(&mut self) -> u64 {
        std::mem::take(&mut self.dnd_hit_tests)
    }

    /// Drain the `view-create` counter since the last drain.
    pub fn take_view_creates(&mut self) -> u64 {
        std::mem::take(&mut self.view_creates)
    }

    /// Drain the `view-remove` counter since the last drain.
    pub fn take_view_removes(&mut self) -> u64 {
        std::mem::take(&mut self.view_removes)
    }

    /// Clear hover tracking on `id` without emitting a `HoverChange` event (used on `UNLISTEN`).
    pub fn clear_hover_for_node(&mut self, id: NodeId) {
        if self.hovered == Some(id) {
            self.hovered = None;
        }
        if self.scrollbar_hover.is_some_and(|(n, _)| n == id) {
            self.scrollbar_hover = None;
        }
        if let Some(node) = self.nodes.get_mut(&id) {
            node.is_hovered = false;
        }
        self.damage.mark_full();
    }

    /// Clear pointer press/capture tracking on `id` without emitting a `PointerCancel` event (used on `UNLISTEN`).
    pub fn clear_pointer_for_node(&mut self, id: NodeId) {
        if self.captured == Some(id) {
            self.captured = None;
            self.pending_move = None;
        }
        if self.pressed == Some(id) {
            self.pressed = None;
        }
        if self.pan_drag.is_some_and(|(canvas, _)| canvas == id) {
            self.pan_drag = None;
        }
        if self.scrollbar_drag.is_some_and(|d| d.node == id) {
            self.scrollbar_drag = None;
        }
        if self.selection_drag == Some(id) {
            self.selection_drag = None;
        }
        if let Some(node) = self.nodes.get_mut(&id) {
            node.is_pressed = false;
        }
        self.damage.mark_full();
    }

    /// Register raw TTF/OTF font bytes into the scene's `FontContext`.
    pub fn register_font_data(&mut self, data: Vec<u8>) {
        self.register_font_arc(Arc::new(data));
    }

    /// Register shared TTF/OTF/TTC font bytes into the scene's `FontContext`
    /// without copying the underlying buffer.
    pub fn register_font_arc(&mut self, data: Arc<Vec<u8>>) {
        self.font_cx
            .collection
            .register_fonts(parley::fontique::Blob::new(data), None);
        self.font_rev += 1;
        self.layout_dirty = true;
        self.damage.mark_full();
    }

    /// Measure one single-line Canvas label in DIPs. Reuse the scene's
    /// shaping contexts across the entire batch, including fallback fonts.
    pub fn label_width(&mut self, family: &str, text: &str, size: f32) -> f32 {
        let props = TextProps {
            font_family: family.to_owned(),
            font_size: size,
            tabular: true,
            ..TextProps::default()
        };
        let layout = build_parley_text_layout(
            &mut self.font_cx,
            &mut self.layout_cx,
            text,
            &props,
            Color::BLACK,
            None,
            1.0,
        );
        layout.full_width().max(layout.width())
    }

    /// Access the scene's `FontContext` mutably (for font registration or `host-a11y`).
    pub fn font_context_mut(&mut self) -> &mut FontContext {
        self.font_rev += 1;
        &mut self.font_cx
    }

    /// Access both `FontContext` and `LayoutContext` together (used by `host-a11y`).
    pub fn text_contexts_mut(&mut self) -> (&mut FontContext, &mut LayoutContext<ColorBrush>) {
        (&mut self.font_cx, &mut self.layout_cx)
    }

    /// Install a custom `WordBreaker` (e.g. Windows `icu.dll` in Phase 2).
    pub fn set_word_breaker(&mut self, breaker: Box<dyn WordBreaker>) {
        self.word_breaker = breaker;
    }

    /// Update the scene clock in milliseconds (used as start timestamp for transitions).
    pub fn set_now_ms(&mut self, now_ms: u64) {
        self.now_ms = now_ms;
    }

    /// Return the current scene timestamp in milliseconds.
    #[must_use]
    pub const fn now_ms(&self) -> u64 {
        self.now_ms
    }

    /// Return the current root `NodeId`, if any.
    #[must_use]
    pub const fn root(&self) -> Option<NodeId> {
        self.root
    }

    /// Look up a retained node by `NodeId`.
    #[must_use]
    pub fn node(&self, id: NodeId) -> Option<&SceneNode> {
        self.nodes.get(&id)
    }

    /// Look up a retained node mutably by `NodeId`.
    pub fn node_mut(&mut self, id: NodeId) -> Option<&mut SceneNode> {
        self.nodes.get_mut(&id)
    }

    /// Number of retained nodes currently in the scene.
    #[must_use]
    pub fn node_count(&self) -> usize {
        self.nodes.len()
    }

    /// Current viewport size `(width, height)` in logical DIPs.
    #[must_use]
    pub const fn viewport(&self) -> (f32, f32) {
        (self.viewport_w, self.viewport_h)
    }

    /// Current DPI scale factor.
    #[must_use]
    pub const fn scale(&self) -> f32 {
        self.scale
    }

    /// Currently focused node, if any.
    #[must_use]
    pub const fn focused(&self) -> Option<NodeId> {
        self.focused
    }

    /// Currently hovered node, if any.
    #[must_use]
    pub const fn hovered(&self) -> Option<NodeId> {
        self.hovered
    }

    /// Node currently holding pointer capture, if any.
    #[must_use]
    pub const fn captured(&self) -> Option<NodeId> {
        self.captured
    }

    /// Cursor icon hint for the currently captured or hovered node.
    #[must_use]
    pub fn cursor(&self) -> CursorKind {
        let mut cursor_node = self.captured.or(self.hovered);
        while let Some(id) = cursor_node {
            let Some(node) = self.nodes.get(&id) else {
                break;
            };
            if node.paint_props.cursor != CursorKind::Default {
                return node.paint_props.cursor;
            }
            if node.kind == NodeKind::TextEdit && node.is_enabled() {
                return CursorKind::Text;
            }
            cursor_node = node.parent;
        }
        CursorKind::Default
    }

    /// Access the current damage tracker.
    #[must_use]
    pub const fn damage(&self) -> &DamageTracker {
        &self.damage
    }

    /// Clear recorded damage after presenting a frame.
    pub fn clear_damage(&mut self) {
        self.damage.clear();
    }

    /// Whether canvas gestures still owe the app a viewport update or end.
    /// Unrelated visual transitions need not delay a spec assertion.
    #[must_use]
    pub fn has_pending_viewports(&self) -> bool {
        self.nodes
            .values()
            .any(|n| n.viewport.as_ref().is_some_and(|v| v.needs_step()))
    }

    /// True if any node currently has an active property transition, smooth scroll, or drag auto-scroll.
    #[must_use]
    pub fn has_active_transitions(&self) -> bool {
        !self.smooth_scrolls.is_empty()
            || matches!(self.drag_state, DragState::Dragging { .. })
            || self.nodes.values().any(|n| {
                n.transitions.has_active()
                    || (!self.reduced_motion && n.paint_props.progress_sweep)
                    || n.viewport.as_ref().is_some_and(|v| v.needs_step())
                    || n.selection_gesture.as_ref().is_some_and(|g| match g {
                        SelectionGesture::Brush(b) => b.pending_update,
                        SelectionGesture::Lasso(l) => l.pending_update,
                    })
            })
    }

    /// Set whether the host top-level window is active.
    /// Deactivation cancels any active pointer capture (`models/scene_input.qnt`).
    pub fn set_window_active(&mut self, active: bool) {
        self.window_active = active;
        if !active {
            self.cancel_capture();
        }
    }

    /// True if the host Win32 window currently holds keyboard focus (`WM_SETFOCUS` / `WM_KILLFOCUS`).
    /// Defaults to `true` so headless and screenshot tests render focus visuals normally.
    #[must_use]
    pub const fn has_window_focus(&self) -> bool {
        self.window_focused
    }

    /// Update whether the host Win32 window holds keyboard focus.
    /// When `false`, logical `focused` is preserved while focus rings and text
    /// carets are suppressed until focus returns.
    pub fn set_window_focused(&mut self, focused: bool) {
        if self.window_focused == focused {
            return;
        }
        self.window_focused = focused;
        if let Some(id) = self.focused {
            if let Some(node) = self.nodes.get(&id) {
                self.damage.mark_rect(node.damage_bounds());
            }
            self.sync_interactive_states(None, None, Some(id));
        }
        if let Some(mark) = self.mark_focus {
            self.touch_focus_ring(mark.canvas);
        }
    }

    /// Set whether a modal dialog currently blocks input to this scene.
    /// Opening a modal cancels any active pointer capture (`models/scene_input.qnt`).
    pub fn set_modal_blocked(&mut self, blocked: bool) {
        self.modal_blocked = blocked;
        if blocked {
            self.cancel_capture();
        }
    }

    /// True if the scene currently accepts pointer/key input.
    #[must_use]
    pub const fn input_open(&self) -> bool {
        self.window_active && !self.modal_blocked
    }

    // -------------------------------------------------------------------------
    // Retained Tree Mutations
    // -------------------------------------------------------------------------

    /// Create (or replace) a node with the given `NodeId` and `NodeKind`.
    pub fn create_node(&mut self, id: NodeId, kind: NodeKind) {
        if self.nodes.contains_key(&id) {
            self.remove_node(id);
        }
        self.nodes.insert(id, SceneNode::new(id, kind));
        self.view_creates += 1;
        if self.root.is_none() {
            self.root = Some(id);
        }
        self.layout_dirty = true;
        self.damage.mark_full();
    }

    /// Set the root node of the scene tree.
    pub fn set_root(&mut self, root: Option<NodeId>) {
        let root = root.filter(|id| self.nodes.contains_key(id));
        if root == self.root {
            return;
        }
        self.root = root;
        self.reconcile_input_state();
        if let Some(root_id) = self.root {
            self.sync_interactive_states_subtree(root_id);
        }
        self.layout_dirty = true;
        self.damage.mark_full();
    }

    /// Enable or disable `SceneEvent::Size` reporting for `id`.
    ///
    /// Transitioning from `false` to `true` clears the cached size and marks
    /// layout dirty so the next `layout` pass reports the node's initial size.
    pub fn set_observes_size(&mut self, id: NodeId, observes: bool) {
        let Some(node) = self.nodes.get_mut(&id) else {
            return;
        };
        if node.observes_size == observes {
            return;
        }
        node.observes_size = observes;
        if observes {
            node.last_reported_size = None;
            self.layout_dirty = true;
        }
    }

    /// Remove a node (and detach it from its parent/children).
    ///
    /// Automatically cancels pointer capture, clears hover/focus/IME state if
    /// affected, and marks damaged regions.
    pub fn remove_node(&mut self, id: NodeId) {
        let Some(removed) = self.nodes.remove(&id) else {
            return;
        };
        self.view_removes += 1;
        self.synced_grids.remove(&id);
        self.damage.mark_rect(removed.damage_bounds());

        // Detach from parent.
        if let Some(parent_id) = removed.parent
            && let Some(parent) = self.nodes.get_mut(&parent_id)
        {
            parent.children.retain(|&c| c != id);
        }
        // Orphan children cleanly.
        for child_id in removed.children {
            if let Some(child) = self.nodes.get_mut(&child_id)
                && child.parent == Some(id)
            {
                child.parent = None;
            }
        }
        if self.root == Some(id) {
            self.root = None;
        }
        if self.pan_drag.is_some_and(|(canvas, _)| canvas == id) {
            self.pan_drag = None;
        }
        if self.scrollbar_drag.is_some_and(|d| d.node == id) {
            self.scrollbar_drag = None;
        }
        if self.scrollbar_hover.is_some_and(|(n, _)| n == id) {
            self.scrollbar_hover = None;
        }
        self.smooth_scrolls.retain(|a| a.node != id);
        self.handle_drag_node_removed(id);
        if self.selection_drag == Some(id) {
            self.selection_drag = None;
        }
        self.viewport_commits.retain(|&c| c != id);
        if self.captured == Some(id) {
            self.flush_pending_move();
            self.captured = None;
            self.pressed = None;
            self.events.push(SceneEvent::PointerCancel { node: id });
        }
        if self.pressed == Some(id) {
            self.pressed = None;
        }
        if self.hovered == Some(id) {
            self.hovered = None;
            self.events.push(SceneEvent::HoverChange {
                node: id,
                hovered: false,
            });
        }
        if self.focused == Some(id) {
            self.focused = None;
            self.events.push(SceneEvent::FocusChange {
                node: id,
                focused: false,
            });
        }
        if self.ime_node == Some(id) {
            self.ime_node = None;
        }
        if self.pending_move.as_ref().is_some_and(|m| m.node == id) {
            self.pending_move = None;
        }
        // Release dedup state for recycled node IDs while preserving any
        // already-queued announcements (e.g. a transient toast unmounting in
        // the same frame must still be announced).
        self.seen_announcement_seqs.retain(|&(nid, _)| nid != id);
        self.sync_interactive_states(None, None, None);
        self.validate_marks();
        self.layout_dirty = true;
        self.damage.mark_full();
    }

    /// Replace the ordered child list of `parent`.
    pub fn set_children(&mut self, parent: NodeId, children: &[NodeId]) {
        if !self.nodes.contains_key(&parent) {
            return;
        }
        // Deduplicate, skip missing nodes and cycles.
        let mut seen = HashSet::with_capacity(children.len());
        let new_children: Vec<NodeId> = children
            .iter()
            .copied()
            .filter(|&child_id| {
                child_id != parent
                    && self.nodes.contains_key(&child_id)
                    && seen.insert(child_id)
                    && !self.is_ancestor_of(child_id, parent)
            })
            .collect();
        let old_children = self
            .nodes
            .get(&parent)
            .map(|n| n.children.clone())
            .unwrap_or_default();
        // An unchanged child list is the common case on every wire sync: it
        // must not dirty layout or damage the whole frame.
        if new_children == old_children
            && new_children
                .iter()
                .all(|c| self.nodes.get(c).is_some_and(|n| n.parent == Some(parent)))
        {
            return;
        }

        for old_child in old_children {
            if let Some(child) = self.nodes.get_mut(&old_child)
                && child.parent == Some(parent)
            {
                child.parent = None;
            }
        }
        for &child_id in &new_children {
            // Detach from any previous parent.
            if let Some(prev_parent) = self.nodes.get(&child_id).and_then(|c| c.parent)
                && prev_parent != parent
                && let Some(pp) = self.nodes.get_mut(&prev_parent)
            {
                pp.children.retain(|&c| c != child_id);
            }
            if let Some(child) = self.nodes.get_mut(&child_id) {
                child.parent = Some(parent);
            }
        }

        if let Some(p) = self.nodes.get_mut(&parent) {
            p.children = new_children;
        }
        self.reconcile_input_state();
        self.sync_interactive_states_subtree(parent);
        self.layout_dirty = true;
        self.damage.mark_full();
    }

    /// Set text content on a `prim-text` node, or sync controlled value on a
    /// `prim-text-edit` node (respecting the IME composing guard).
    pub fn set_text(&mut self, id: NodeId, text: &str) {
        let Some(node) = self.nodes.get_mut(&id) else {
            return;
        };
        match node.kind {
            NodeKind::Text => {
                if node.text_content != text {
                    // The old glyphs may overflow the box: damage them
                    // before their layout goes. Layout damages the new ones.
                    let bounds = node.damage_bounds();
                    node.text_content = text.to_owned();
                    node.invalidate_text_layout();
                    node.content_rev += 1;
                    self.layout_dirty = true;
                    self.damage.mark_rect(bounds);
                }
            }
            NodeKind::TextEdit => {
                let prev_gutter = node_gutter_width(node);
                node.text_edit_props.value = text.to_owned();
                let controlled_sel = node.text_edit_props.selection_range;
                if let Some(edit) = node.text_edit.as_mut()
                    && edit.sync_controlled_value(text, &mut self.font_cx, &mut self.layout_cx)
                {
                    if let Some(range) = controlled_sel {
                        let _ = edit.sync_controlled_selection(
                            range,
                            &mut self.font_cx,
                            &mut self.layout_cx,
                        );
                    }
                    if update_text_edit_width_for_gutter(
                        node,
                        prev_gutter,
                        &mut self.font_cx,
                        &mut self.layout_cx,
                    ) {
                        self.layout_dirty = true;
                    }
                    node.content_rev += 1;
                    let bounds = node.damage_bounds();
                    self.damage.mark_rect(bounds);
                }
            }
            _ => {
                node.text_content = text.to_owned();
            }
        }
    }

    /// Attach a premultiplied RGBA8 bitmap to a `NodeKind::Image` node.
    ///
    /// Validates `width > 0`, `height > 0`, `u16` pixmap bounds, and
    /// `pixels.len() == width * height * 4`. Marks node damage and dirties
    /// layout whenever the natural size changes.
    pub fn set_image_premul_rgba(
        &mut self,
        id: NodeId,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        if width == 0 || height == 0 {
            return false;
        }
        let (Ok(w16), Ok(h16)) = (u16::try_from(width), u16::try_from(height)) else {
            return false;
        };
        let Some(expected_len) = (width as usize)
            .checked_mul(height as usize)
            .and_then(|px| px.checked_mul(4))
        else {
            return false;
        };
        if pixels.len() != expected_len {
            return false;
        }
        let Some(node) = self.nodes.get_mut(&id) else {
            return false;
        };
        if node.kind != NodeKind::Image {
            return false;
        }
        let pixmap = make_premul_pixmap(w16, h16, pixels);
        let old_size = node.image.as_ref().map(|img| (img.width, img.height));
        let bounds = node.damage_bounds();
        let parent = node.parent;
        node.image = Some(SceneImage {
            width,
            height,
            pixmap: Arc::new(pixmap),
        });
        node.content_rev += 1;
        if old_size != Some((width, height)) {
            self.layout_dirty = true;
        }
        self.damage.mark_rect(bounds);
        // When a `prim-image` is a child of a `prim-layer` (`LayerKind::Images`),
        // bump the layer and its parent canvas so `LayerCaches` re-rasterizes.
        if let Some(layer_id) = parent
            && let Some(layer_node) = self.nodes.get_mut(&layer_id)
            && layer_node.kind == NodeKind::Layer
        {
            layer_node.content_rev += 1;
            let canvas_parent = layer_node.parent;
            self.touch_canvas(canvas_parent);
        }
        true
    }

    /// Attach a premultiplied RGBA8 bitmap to a `LayerKind::Images` layer by
    /// `image_id`.
    pub fn set_layer_image_premul_rgba(
        &mut self,
        layer: NodeId,
        image_id: u32,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        if width == 0 || height == 0 {
            return false;
        }
        let (Ok(w16), Ok(h16)) = (u16::try_from(width), u16::try_from(height)) else {
            return false;
        };
        let Some(expected_len) = (width as usize)
            .checked_mul(height as usize)
            .and_then(|px| px.checked_mul(4))
        else {
            return false;
        };
        if pixels.len() != expected_len {
            return false;
        }
        let Some(node) = self.nodes.get_mut(&layer) else {
            return false;
        };
        let Some(props) = node.layer_props.as_mut() else {
            return false;
        };
        let pixmap = make_premul_pixmap(w16, h16, pixels);
        props.images.insert(
            image_id,
            SceneImage {
                width,
                height,
                pixmap: Arc::new(pixmap),
            },
        );
        node.content_rev += 1;
        let parent = node.parent;
        let bounds = node.damage_bounds();
        self.damage.mark_rect(bounds);
        self.touch_canvas(parent);
        true
    }

    /// Remove a raster attachment `image_id` from a `LayerKind::Images` layer.
    pub fn clear_layer_image(&mut self, layer: NodeId, image_id: u32) {
        let Some(node) = self.nodes.get_mut(&layer) else {
            return;
        };
        let Some(props) = node.layer_props.as_mut() else {
            return;
        };
        if props.images.remove(&image_id).is_some() {
            node.content_rev += 1;
            let parent = node.parent;
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            self.touch_canvas(parent);
        }
    }

    /// Attach a premultiplied RGBA8 backdrop bitmap to a `NodeKind::Box` node.
    ///
    /// Painted across the box's full border-box (never shifted by padding) and
    /// clipped to the box's corner `radius` before borders and children paint.
    pub fn set_bg_image_premul_rgba(
        &mut self,
        id: NodeId,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        if width == 0 || height == 0 {
            return false;
        }
        let (Ok(w16), Ok(h16)) = (u16::try_from(width), u16::try_from(height)) else {
            return false;
        };
        let Some(expected_len) = (width as usize)
            .checked_mul(height as usize)
            .and_then(|px| px.checked_mul(4))
        else {
            return false;
        };
        if pixels.len() != expected_len {
            return false;
        }
        let Some(node) = self.nodes.get_mut(&id) else {
            return false;
        };
        if node.kind != NodeKind::Box {
            return false;
        }
        let pixmap = make_premul_pixmap(w16, h16, pixels);
        let bounds = node.damage_bounds();
        node.bg_image = Some(SceneImage {
            width,
            height,
            pixmap: Arc::new(pixmap),
        });
        node.content_rev += 1;
        self.damage.mark_rect(bounds);
        true
    }

    /// Remove any bitmap attached to node `id`, marking node damage and layout
    /// dirty if an image was present on an `Image` node.
    pub fn clear_image(&mut self, id: NodeId) {
        let Some(node) = self.nodes.get_mut(&id) else {
            return;
        };
        if node.image.take().is_some() {
            let bounds = node.damage_bounds();
            let parent = node.parent;
            node.content_rev += 1;
            self.layout_dirty = true;
            self.damage.mark_rect(bounds);
            if let Some(layer_id) = parent
                && let Some(layer_node) = self.nodes.get_mut(&layer_id)
                && layer_node.kind == NodeKind::Layer
            {
                layer_node.content_rev += 1;
                let canvas_parent = layer_node.parent;
                self.touch_canvas(canvas_parent);
            }
        }
    }

    /// Remove any backdrop bitmap attached to a `NodeKind::Box` node `id`.
    pub fn clear_bg_image(&mut self, id: NodeId) {
        let Some(node) = self.nodes.get_mut(&id) else {
            return;
        };
        if node.bg_image.take().is_some() {
            let bounds = node.damage_bounds();
            node.content_rev += 1;
            self.damage.mark_rect(bounds);
        }
    }

    /// Return the natural pixel dimensions `(width, height)` of the backdrop
    /// bitmap currently attached to a `NodeKind::Box` node `id`, if any.
    #[must_use]
    pub fn bg_image_natural_size(&self, id: NodeId) -> Option<(u32, u32)> {
        let node = self.nodes.get(&id)?;
        node.bg_image.as_ref().map(|img| (img.width, img.height))
    }

    /// Return the natural pixel dimensions `(width, height)` of the bitmap
    /// currently attached to `id`, if any.
    #[must_use]
    pub fn image_natural_size(&self, id: NodeId) -> Option<(u32, u32)> {
        let node = self.nodes.get(&id)?;
        node.image.as_ref().map(|img| (img.width, img.height))
    }

    /// Set a wire attribute on node `id`.
    ///
    /// Handles all layout, paint, text, shape, scroll, text-edit, input,
    /// transition, and `a11y-*` attributes from the shared wire contract.
    pub fn set_attr(&mut self, id: NodeId, key: &str, value: &str) {
        if key == "a11y-announce" {
            if self.nodes.contains_key(&id)
                && let Some(ann) = parse_a11y_announce(id, value)
                && self.seen_announcement_seqs.insert((id, ann.seq))
            {
                self.pending_announcements.push(ann);
            }
            return;
        }
        let now_ms = self.now_ms;
        // A transform moves the whole subtree, so damage covers all of it.
        let old_subtree_bounds = matches!(key, "transform" | "scale" | "transition")
            .then(|| self.subtree_damage_bounds(id));
        let Some(node) = self.nodes.get_mut(&id) else {
            return;
        };
        let old_bounds = node.damage_bounds();
        let had_text_layout = node.cached_text_layout.is_some();
        let mut layout_changed = false;
        let mut visual_changed = false;
        let mut affine_changed = false;
        let mut input_policy_changed = false;
        let mut state_inherit_changed = false;

        let prev_a11y_disabled = node.a11y.disabled;
        if apply_a11y_attr(&mut node.a11y, key, value) {
            if key == "a11y-disabled" && node.a11y.disabled != prev_a11y_disabled {
                input_policy_changed = true;
                if node.paint_props.disabled_fill.is_some()
                    || node.paint_props.disabled_border_color.is_some()
                    || node.text_props.disabled_color.is_some()
                {
                    node.content_rev += 1;
                    let bounds = node.damage_bounds();
                    self.damage.mark_rect(bounds);
                }
            }
            if key == "a11y-read-only" && node.kind == NodeKind::TextEdit {
                apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
            }
            // A11y metadata does not alter geometry, only semantic tree
            // (and disabled state paint overrides).
            if input_policy_changed {
                self.reconcile_input_state();
                self.sync_interactive_states_subtree(id);
            }
            return;
        }

        if node.kind == NodeKind::Canvas
            && let Some(changed) = node.canvas_props.set_attr(key, value)
        {
            if changed {
                if key == "canvas-viewport" {
                    self.viewport_commits.push(id);
                    let v = node.canvas_props.viewport;
                    self.with_viewport(id, |state, policy, motion, frame, now, out| {
                        state.commit(v, policy, motion, frame, now, out)
                    });
                } else {
                    node.content_rev += 1;
                    self.damage.mark_rect(old_bounds);
                    self.with_viewport(id, |state, policy, _, frame, _, _| {
                        let before = state.preview;
                        state.reclamp(policy, frame);
                        before != state.preview
                    });
                }
                self.validate_marks();
            }
            return;
        }
        if let Some(layer) = node.layer_props.as_mut()
            && let Some(changed) = layer.set_attr(key, value)
        {
            if changed {
                node.layer_resolved = None;
                node.content_rev += 1;
                let parent = node.parent;
                self.damage.mark_rect(old_bounds);
                self.touch_canvas(parent);
                self.validate_marks();
            }
            return;
        }

        match key {
            // --- Layout attrs ---
            "layout-dir" => {
                let dir = match value.trim() {
                    "row" => LayoutDir::Row,
                    "stack" => LayoutDir::Stack,
                    _ => LayoutDir::Column,
                };
                if node.layout_props.dir != dir {
                    node.layout_props.dir = dir;
                    layout_changed = true;
                }
            }
            "layout-gap" => {
                if let Some(gap) = parse_f32(value) {
                    let gap = gap.max(0.0);
                    if (node.layout_props.gap - gap).abs() > f32::EPSILON {
                        node.layout_props.gap = gap;
                        layout_changed = true;
                    }
                }
            }
            "layout-pad" => {
                if let Some(pad) = parse_edges(value)
                    && node.layout_props.pad != pad
                {
                    node.layout_props.pad = pad;
                    layout_changed = true;
                }
            }
            "layout-margin" => {
                if let Some(margin) = parse_signed_edges(value)
                    && node.layout_props.margin != margin
                {
                    node.layout_props.margin = margin;
                    layout_changed = true;
                }
            }
            "layout-align" => {
                let align = parse_align(value);
                if node.layout_props.align != align {
                    node.layout_props.align = align;
                    layout_changed = true;
                }
            }
            "layout-align-self" => {
                let align_self = parse_align_self(value);
                if node.layout_props.align_self != align_self {
                    node.layout_props.align_self = align_self;
                    layout_changed = true;
                }
            }
            "layout-fill-w" => {
                let fill_width = parse_bool(value).unwrap_or(false);
                if node.layout_props.fill_width != fill_width {
                    node.layout_props.fill_width = fill_width;
                    layout_changed = true;
                }
            }
            "layout-justify" => {
                let justify = parse_justify(value);
                if node.layout_props.justify != justify {
                    node.layout_props.justify = justify;
                    layout_changed = true;
                }
            }
            "layout-grow" => {
                if let Some(grow) = parse_f32(value) {
                    let grow = grow.max(0.0);
                    if (node.layout_props.grow - grow).abs() > f32::EPSILON {
                        node.layout_props.grow = grow;
                        layout_changed = true;
                    }
                }
            }
            "layout-shrink" => {
                if let Some(shrink) = parse_f32(value) {
                    let shrink = shrink.max(0.0);
                    if (node.layout_props.shrink - shrink).abs() > f32::EPSILON {
                        node.layout_props.shrink = shrink;
                        layout_changed = true;
                    }
                }
            }
            "layout-w" => {
                if let Some(dim) = parse_dimension(value)
                    && node.layout_props.width != dim
                {
                    node.layout_props.width = dim;
                    layout_changed = true;
                }
            }
            "layout-h" => {
                if let Some(dim) = parse_dimension(value)
                    && node.layout_props.height != dim
                {
                    node.layout_props.height = dim;
                    layout_changed = true;
                }
            }
            "layout-min-w" => {
                if let Some(dim) = parse_length_pct_auto(value)
                    && node.layout_props.min_width != dim
                {
                    node.layout_props.min_width = dim;
                    layout_changed = true;
                }
            }
            "layout-min-h" => {
                if let Some(dim) = parse_length_pct_auto(value)
                    && node.layout_props.min_height != dim
                {
                    node.layout_props.min_height = dim;
                    layout_changed = true;
                }
            }
            "layout-max-w" => {
                if let Some(dim) = parse_length_pct_auto(value)
                    && node.layout_props.max_width != dim
                {
                    node.layout_props.max_width = dim;
                    layout_changed = true;
                }
            }
            "layout-max-h" => {
                if let Some(dim) = parse_length_pct_auto(value)
                    && node.layout_props.max_height != dim
                {
                    node.layout_props.max_height = dim;
                    layout_changed = true;
                }
            }
            "layout-pos" => {
                let pos = match value.trim() {
                    "absolute" => taffy::style::Position::Absolute,
                    _ => taffy::style::Position::Relative,
                };
                if node.layout_props.pos != pos {
                    node.layout_props.pos = pos;
                    layout_changed = true;
                }
            }
            "layout-inset" => {
                if let Some(inset) = parse_inset(value)
                    && node.layout_props.inset != inset
                {
                    node.layout_props.inset = inset;
                    layout_changed = true;
                }
            }
            "layout-wrap" => {
                let wrap = value.trim() == "wrap";
                if node.layout_props.wrap != wrap {
                    node.layout_props.wrap = wrap;
                    layout_changed = true;
                }
            }
            "layout-stack-below" => {
                let stack_below = parse_f32(value).unwrap_or(0.0).max(0.0);
                if (node.layout_props.stack_below - stack_below).abs() > f32::EPSILON {
                    node.layout_props.stack_below = stack_below;
                    layout_changed = true;
                }
            }
            "layout-grid-tracks" => {
                let tracks = parse_grid_tracks(value);
                if node.layout_props.grid_tracks != tracks {
                    node.layout_props.grid_tracks = tracks;
                    layout_changed = true;
                }
            }
            "layout-grid-row-tracks" => {
                let tracks = parse_grid_tracks(value);
                if node.layout_props.grid_row_tracks != tracks {
                    node.layout_props.grid_row_tracks = tracks;
                    layout_changed = true;
                }
            }
            "layout-grid-sync" => {
                let sync = parse_bool(value).unwrap_or(false);
                if node.layout_props.grid_sync != sync {
                    node.layout_props.grid_sync = sync;
                    layout_changed = true;
                }
            }
            "layout-viewport-fit" => {
                let vf = parse_bool(value).unwrap_or(false);
                if node.layout_props.viewport_fit != vf {
                    node.layout_props.viewport_fit = vf;
                    layout_changed = true;
                }
            }
            "layout-grid-col-start" => {
                let start = parse_grid_line(value);
                if node.layout_props.grid_col_start != start {
                    node.layout_props.grid_col_start = start;
                    layout_changed = true;
                }
            }
            "layout-grid-col-span" => {
                let span_val = parse_grid_span(value);
                if node.layout_props.grid_col_span != span_val {
                    node.layout_props.grid_col_span = span_val;
                    layout_changed = true;
                }
            }
            "layout-grid-row-start" => {
                let start = parse_grid_line(value);
                if node.layout_props.grid_row_start != start {
                    node.layout_props.grid_row_start = start;
                    layout_changed = true;
                }
            }
            "layout-grid-row-span" => {
                let span_val = parse_grid_span(value);
                if node.layout_props.grid_row_span != span_val {
                    node.layout_props.grid_row_span = span_val;
                    layout_changed = true;
                }
            }
            "layout-sticky" => {
                let sticky = parse_sticky(value);
                if node.layout_props.sticky != sticky {
                    node.layout_props.sticky = sticky;
                    layout_changed = true;
                }
            }
            "layout-row-gap" => {
                let row_gap = parse_f32(value).filter(|&v| v >= 0.0);
                let changed = match (node.layout_props.row_gap, row_gap) {
                    (Some(a), Some(b)) => (a - b).abs() > f32::EPSILON,
                    (None, None) => false,
                    _ => true,
                };
                if changed {
                    node.layout_props.row_gap = row_gap;
                    layout_changed = true;
                }
            }
            "layout-col-gap" => {
                let col_gap = parse_f32(value).filter(|&v| v >= 0.0);
                let changed = match (node.layout_props.col_gap, col_gap) {
                    (Some(a), Some(b)) => (a - b).abs() > f32::EPSILON,
                    (None, None) => false,
                    _ => true,
                };
                if changed {
                    node.layout_props.col_gap = col_gap;
                    layout_changed = true;
                }
            }

            // --- Paint attrs ---
            "fill" => {
                // A gradient replaces the colour; fill transitions stay
                // colour-only, so a gradient change never animates.
                let gradient = parse_gradient(value);
                let next = if gradient.is_some() {
                    None
                } else {
                    parse_color(value)
                };
                let was_gradient = node.paint_props.fill_gradient.is_some();
                if node.paint_props.fill_gradient != gradient {
                    node.paint_props.fill_gradient = gradient;
                    visual_changed = true;
                }
                if node.paint_props.fill != next {
                    let prev_target = node.target_fill();
                    let prev = node.effective_fill().unwrap_or(Color::TRANSPARENT);
                    node.paint_props.fill = next;
                    let next_target = node.target_fill();
                    if prev_target != next_target {
                        if let Some(target) = next_target
                            && !was_gradient
                        {
                            node.transitions.start_or_retarget(
                                TransitionProp::Fill,
                                AnimValue::Color(prev),
                                AnimValue::Color(target),
                                now_ms,
                            );
                        } else {
                            node.transitions
                                .active
                                .retain(|a| a.prop != TransitionProp::Fill);
                        }
                        visual_changed = true;
                    }
                }
            }
            "hover-fill" | "pressed-fill" | "disabled-fill" | "focus-fill" => {
                let next = parse_color(value);
                let slot = match key {
                    "hover-fill" => &mut node.paint_props.hover_fill,
                    "pressed-fill" => &mut node.paint_props.pressed_fill,
                    "disabled-fill" => &mut node.paint_props.disabled_fill,
                    _ => &mut node.paint_props.focus_fill,
                };
                if *slot != next {
                    let prev_target = node.target_fill();
                    let prev = node.effective_fill().unwrap_or(Color::TRANSPARENT);
                    let slot = match key {
                        "hover-fill" => &mut node.paint_props.hover_fill,
                        "pressed-fill" => &mut node.paint_props.pressed_fill,
                        "disabled-fill" => &mut node.paint_props.disabled_fill,
                        _ => &mut node.paint_props.focus_fill,
                    };
                    *slot = next;
                    let next_target = node.target_fill();
                    if prev_target != next_target {
                        if let Some(target) = next_target {
                            node.transitions.start_or_retarget(
                                TransitionProp::Fill,
                                AnimValue::Color(prev),
                                AnimValue::Color(target),
                                now_ms,
                            );
                        } else {
                            node.transitions
                                .active
                                .retain(|a| a.prop != TransitionProp::Fill);
                        }
                        visual_changed = true;
                    }
                    state_inherit_changed = true;
                }
            }
            "border-color" => {
                let next = parse_color(value);
                if node.paint_props.border_color != next {
                    let prev_target = node.target_border_color();
                    let prev = node.effective_border_color().unwrap_or(Color::TRANSPARENT);
                    node.paint_props.border_color = next;
                    let next_target = node.target_border_color();
                    if prev_target != next_target {
                        if let Some(target) = next_target {
                            node.transitions.start_or_retarget(
                                TransitionProp::BorderColor,
                                AnimValue::Color(prev),
                                AnimValue::Color(target),
                                now_ms,
                            );
                        } else {
                            node.transitions
                                .active
                                .retain(|a| a.prop != TransitionProp::BorderColor);
                        }
                        visual_changed = true;
                    }
                }
            }
            "hover-border-color"
            | "pressed-border-color"
            | "disabled-border-color"
            | "focus-border-color" => {
                let next = parse_color(value);
                let current = match key {
                    "hover-border-color" => node.paint_props.hover_border_color,
                    "pressed-border-color" => node.paint_props.pressed_border_color,
                    "disabled-border-color" => node.paint_props.disabled_border_color,
                    _ => node.paint_props.focus_border_color,
                };
                if current != next {
                    let prev_target = node.target_border_color();
                    let prev = node.effective_border_color().unwrap_or(Color::TRANSPARENT);
                    let slot = match key {
                        "hover-border-color" => &mut node.paint_props.hover_border_color,
                        "pressed-border-color" => &mut node.paint_props.pressed_border_color,
                        "disabled-border-color" => &mut node.paint_props.disabled_border_color,
                        _ => &mut node.paint_props.focus_border_color,
                    };
                    *slot = next;
                    let next_target = node.target_border_color();
                    if prev_target != next_target {
                        if let Some(target) = next_target {
                            node.transitions.start_or_retarget(
                                TransitionProp::BorderColor,
                                AnimValue::Color(prev),
                                AnimValue::Color(target),
                                now_ms,
                            );
                        } else {
                            node.transitions
                                .active
                                .retain(|a| a.prop != TransitionProp::BorderColor);
                        }
                        visual_changed = true;
                    }
                    state_inherit_changed = true;
                }
            }
            "state-inherit" => {
                let next = parse_state_inherit(value);
                if node.paint_props.state_inherit != next {
                    node.paint_props.state_inherit = next;
                    state_inherit_changed = true;
                }
            }
            "border-width" => {
                if let Some(bw) = parse_edges(value)
                    && node.paint_props.border_width != bw
                {
                    let prev = node.effective_border_width();
                    node.paint_props.border_width = bw;
                    node.transitions.start_or_retarget(
                        TransitionProp::BorderWidth,
                        AnimValue::Edges(prev),
                        AnimValue::Edges(bw),
                        now_ms,
                    );
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "radius" => {
                if let Some(r) = parse_f32(value) {
                    let r = r.max(0.0);
                    if (node.paint_props.radius - r).abs() > f32::EPSILON {
                        let prev = node.effective_radius();
                        node.paint_props.radius = r;
                        node.transitions.start_or_retarget(
                            TransitionProp::Radius,
                            AnimValue::Scalar(prev),
                            AnimValue::Scalar(r),
                            now_ms,
                        );
                        visual_changed = true;
                    }
                }
            }
            "opacity" => {
                if let Some(op) = parse_f32(value) {
                    let op = op.clamp(0.0, 1.0);
                    if (node.paint_props.opacity - op).abs() > f32::EPSILON {
                        let prev = node.effective_opacity();
                        node.paint_props.opacity = op;
                        node.transitions.start_or_retarget(
                            TransitionProp::Opacity,
                            AnimValue::Scalar(prev),
                            AnimValue::Scalar(op),
                            now_ms,
                        );
                        visual_changed = true;
                    }
                }
            }
            "scale" => {
                if let Some(sc) = parse_f32(value) {
                    let sc = sc.max(0.001);
                    if (node.paint_props.scale - sc).abs() > f32::EPSILON {
                        let prev = node.effective_scale();
                        node.paint_props.scale = sc;
                        node.transitions.start_or_retarget(
                            TransitionProp::Scale,
                            AnimValue::Scalar(prev),
                            AnimValue::Scalar(sc),
                            now_ms,
                        );
                        affine_changed = true;
                    }
                }
            }
            "transform" => {
                let transform = parse_transform(value).unwrap_or(Transform2D::IDENTITY);
                if node.paint_props.transform != transform {
                    let looping = node
                        .transitions
                        .spec_for(TransitionProp::Transform)
                        .is_some_and(|s| s.looping);
                    // A loop always restarts from the identity transform.
                    let prev = if looping {
                        loop_origin(transform)
                    } else {
                        node.effective_transform()
                    };
                    node.paint_props.transform = transform;
                    node.transitions.start_or_retarget(
                        TransitionProp::Transform,
                        AnimValue::Transform(prev),
                        AnimValue::Transform(transform),
                        now_ms,
                    );
                    affine_changed = true;
                }
            }
            "clip" => {
                if let Some(clip) = parse_bool(value)
                    && node.paint_props.clip != clip
                {
                    node.paint_props.clip = clip;
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "progress-sweep" => {
                let active = matches!(value.trim(), "indeterminate" | "true");
                if node.paint_props.progress_sweep != active {
                    node.paint_props.progress_sweep = active;
                    node.progress_sweep_start_ms = active.then_some(now_ms);
                    visual_changed = true;
                }
            }
            "overflow" => {
                let clip = match value.trim() {
                    "clip" | "hidden" => Some(true),
                    "visible" => Some(false),
                    _ => None,
                };
                if let Some(clip) = clip
                    && node.paint_props.clip != clip
                {
                    node.paint_props.clip = clip;
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "paint-elevation-border" => {
                let elevation = parse_elevation_border(value);
                if node.paint_props.elevation_border != elevation {
                    node.paint_props.elevation_border = elevation;
                    visual_changed = true;
                }
            }
            "paint-shadow" => {
                let shadows = parse_shadows(value);
                if node.paint_props.shadows != shadows {
                    node.paint_props.shadows = shadows;
                    visual_changed = true;
                }
            }
            "cursor" => {
                node.paint_props.cursor = match value.trim() {
                    "pointer" => CursorKind::Pointer,
                    "text" => CursorKind::Text,
                    "ew-resize" => CursorKind::EwResize,
                    "ns-resize" => CursorKind::NsResize,
                    _ => CursorKind::Default,
                };
            }
            "transition" => {
                node.transitions.set_specs(parse_transitions(value));
                // A transform loop runs whenever its spec and a non-identity
                // transform are both present, in whichever order they arrive.
                if node
                    .transitions
                    .spec_for(TransitionProp::Transform)
                    .is_some_and(|s| s.looping)
                    && node
                        .transitions
                        .current_value(TransitionProp::Transform)
                        .is_none()
                    && !node.paint_props.transform.is_identity()
                {
                    let target = node.paint_props.transform;
                    node.transitions.start_or_retarget(
                        TransitionProp::Transform,
                        AnimValue::Transform(loop_origin(target)),
                        AnimValue::Transform(target),
                        now_ms,
                    );
                    affine_changed = true;
                }
            }

            // --- Text & shared text-edit font/color attrs ---
            "font-family" => {
                let family = if value.trim().is_empty() {
                    crate::attrs::DEFAULT_FONT_FAMILY.to_owned()
                } else {
                    value.trim().to_owned()
                };
                if node.text_props.font_family != family {
                    node.text_props.font_family.clone_from(&family);
                    node.invalidate_text_layout();
                    layout_changed = true;
                }
                if node.text_edit_props.font_family != family {
                    node.text_edit_props.font_family = family;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    layout_changed = true;
                }
            }
            "font-size" => {
                if let Some(sz) = parse_f32(value) {
                    let sz = sz.max(1.0);
                    if (node.text_props.font_size - sz).abs() > f32::EPSILON {
                        node.text_props.font_size = sz;
                        node.invalidate_text_layout();
                        layout_changed = true;
                    }
                    if (node.text_edit_props.font_size - sz).abs() > f32::EPSILON {
                        node.text_edit_props.font_size = sz;
                        apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                        layout_changed = true;
                    }
                }
            }
            "font-weight" => {
                if let Ok(w) = value.trim().parse::<u16>() {
                    let w = w.clamp(1, 1000);
                    if node.text_props.font_weight != w {
                        node.text_props.font_weight = w;
                        node.invalidate_text_layout();
                        layout_changed = true;
                    }
                }
            }
            "color" => {
                if let Some(c) = parse_color(value) {
                    if node.text_props.color != c {
                        let prev_target = node.target_text_color();
                        let prev = node.effective_text_color();
                        node.text_props.color = c;
                        let next_target = node.target_text_color();
                        if prev_target != next_target {
                            node.transitions.start_or_retarget(
                                TransitionProp::Color,
                                AnimValue::Color(prev),
                                AnimValue::Color(next_target),
                                now_ms,
                            );
                            node.invalidate_text_layout();
                            visual_changed = true;
                        }
                    }
                    if node.text_edit_props.color != c {
                        node.text_edit_props.color = c;
                        apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                        visual_changed = true;
                    }
                }
            }
            "hover-color" | "pressed-color" | "disabled-color" | "focus-color" => {
                let next = parse_color(value);
                let current = match key {
                    "hover-color" => node.text_props.hover_color,
                    "pressed-color" => node.text_props.pressed_color,
                    "disabled-color" => node.text_props.disabled_color,
                    _ => node.text_props.focus_color,
                };
                if current != next {
                    let prev_target = node.target_text_color();
                    let prev = node.effective_text_color();
                    let slot = match key {
                        "hover-color" => &mut node.text_props.hover_color,
                        "pressed-color" => &mut node.text_props.pressed_color,
                        "disabled-color" => &mut node.text_props.disabled_color,
                        _ => &mut node.text_props.focus_color,
                    };
                    *slot = next;
                    let next_target = node.target_text_color();
                    if prev_target != next_target {
                        node.transitions.start_or_retarget(
                            TransitionProp::Color,
                            AnimValue::Color(prev),
                            AnimValue::Color(next_target),
                            now_ms,
                        );
                        visual_changed = true;
                    }
                    state_inherit_changed = true;
                }
            }
            "text-align" => {
                let align = match value.trim() {
                    "center" => TextAlign::Center,
                    "end" => TextAlign::End,
                    _ => TextAlign::Start,
                };
                if node.text_props.align != align {
                    node.text_props.align = align;
                    node.invalidate_text_layout();
                    visual_changed = true;
                }
                if node.text_edit_props.align != align {
                    node.text_edit_props.align = align;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    visual_changed = true;
                }
            }
            "text-wrap" => {
                let wrap = match value.trim() {
                    "nowrap" => TextWrap::Nowrap,
                    "ellipsis" => TextWrap::Ellipsis,
                    _ => TextWrap::Wrap,
                };
                if node.text_props.wrap != wrap {
                    node.text_props.wrap = wrap;
                    node.invalidate_text_layout();
                    layout_changed = true;
                }
            }
            "text-line-height" => {
                let line_height = parse_f32(value).filter(|&v| v > 0.0);
                let changed = match (node.text_props.line_height, line_height) {
                    (Some(a), Some(b)) => (a - b).abs() > f32::EPSILON,
                    (None, None) => false,
                    _ => true,
                };
                if changed {
                    node.text_props.line_height = line_height;
                    node.invalidate_text_layout();
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "text-italic" => {
                let italic = value.trim() == "true";
                if node.text_props.italic != italic {
                    node.text_props.italic = italic;
                    node.invalidate_text_layout();
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "text-tabular" => {
                let tabular = parse_bool(value).unwrap_or(false);
                if node.text_props.tabular != tabular {
                    node.text_props.tabular = tabular;
                    node.invalidate_text_layout();
                    layout_changed = true;
                    visual_changed = true;
                }
                if node.text_edit_props.tabular != tabular {
                    node.text_edit_props.tabular = tabular;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    visual_changed = true;
                }
            }

            // --- Shape attrs ---
            "shape-kind" => {
                let kind = match value.trim() {
                    "bars" => ShapeKind::Bars,
                    "circle" => ShapeKind::Circle,
                    _ => ShapeKind::Path,
                };
                if node.shape_props.kind != kind {
                    node.shape_props.kind = kind;
                    visual_changed = true;
                }
            }
            "shape-path" => {
                if node.shape_props.path != value {
                    node.shape_props.path = value.to_owned();
                    node.shape_path = parse_shape_path(value);
                    visual_changed = true;
                }
            }
            "shape-bars" => {
                let bars = parse_shape_bars(value);
                if node.shape_props.bars != bars {
                    node.shape_props.bars = bars;
                    visual_changed = true;
                }
            }
            "stroke-color" => {
                let next = parse_color(value);
                if node.shape_props.stroke_color != next {
                    node.shape_props.stroke_color = next;
                    visual_changed = true;
                }
            }
            "stroke-width" => {
                if let Some(sw) = parse_f32(value) {
                    let sw = sw.max(0.0);
                    if (node.shape_props.stroke_width - sw).abs() > f32::EPSILON {
                        node.shape_props.stroke_width = sw;
                        visual_changed = true;
                    }
                }
            }
            "stroke-join" => {
                let join = parse_stroke_join(value).unwrap_or_default();
                if node.shape_props.stroke_join != join {
                    node.shape_props.stroke_join = join;
                    visual_changed = true;
                }
            }
            "stroke-cap" => {
                let cap = parse_stroke_cap(value).unwrap_or_default();
                if node.shape_props.stroke_cap != cap {
                    node.shape_props.stroke_cap = cap;
                    visual_changed = true;
                }
            }
            "stroke-dash" => {
                let (pattern, offset) = parse_stroke_dash(value).unwrap_or_default();
                if node.shape_props.stroke_dash != pattern
                    || node.shape_props.stroke_dash_offset != offset
                {
                    node.shape_props.stroke_dash = pattern;
                    node.shape_props.stroke_dash_offset = offset;
                    visual_changed = true;
                }
            }
            "fill-rule" => {
                let rule = parse_fill_rule(value).unwrap_or_default();
                if node.shape_props.fill_rule != rule {
                    node.shape_props.fill_rule = rule;
                    visual_changed = true;
                }
            }
            "stroke-scaling" => {
                let scaling = parse_stroke_scaling(value).unwrap_or_default();
                if node.shape_props.stroke_scaling != scaling {
                    node.shape_props.stroke_scaling = scaling;
                    visual_changed = true;
                }
            }

            // --- Scroll attrs ---
            "scroll-axis" => {
                let axis = match value.trim() {
                    "x" => ScrollAxis::X,
                    "both" => ScrollAxis::Both,
                    _ => ScrollAxis::Y,
                };
                if node.scroll_props.axis != axis {
                    node.scroll_props.axis = axis;
                    layout_changed = true;
                }
            }
            "scrollbar-mode" => {
                let mode = parse_scrollbar_mode(value);
                if node.scroll_props.scrollbar_mode != mode {
                    node.scroll_props.scrollbar_mode = mode;
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "virtual-count" => {
                let count = parse_virtual_count(value);
                if node.scroll_props.virtual_count != count {
                    node.scroll_props.virtual_count = count;
                    layout_changed = true;
                }
            }
            "virtual-row-height" => {
                let row_h = parse_virtual_row_height(value);
                let changed = match (node.scroll_props.virtual_row_height, row_h) {
                    (Some(a), Some(b)) => (a - b).abs() > f64::EPSILON,
                    (None, None) => false,
                    _ => true,
                };
                if changed {
                    node.scroll_props.virtual_row_height = row_h;
                    layout_changed = true;
                }
            }
            "virtual-window-start" => {
                let start = parse_virtual_count(value).unwrap_or(0);
                if node.scroll_props.virtual_window_start != start {
                    node.scroll_props.virtual_window_start = start;
                    layout_changed = true;
                }
            }
            "virtual-overscan" => {
                let overscan =
                    parse_virtual_overscan(value).unwrap_or(crate::attrs::DEFAULT_VIRTUAL_OVERSCAN);
                if node.scroll_props.virtual_overscan != overscan {
                    node.scroll_props.virtual_overscan = overscan;
                    layout_changed = true;
                }
            }
            "scroll-target" => {
                let trimmed = value.trim();
                let target =
                    (!trimmed.is_empty() && trimmed.len() <= 128).then(|| trimmed.to_owned());
                if node.scroll_props.scroll_target != target {
                    node.scroll_props.scroll_target = target;
                }
            }

            // --- In-scene Drag-and-Drop attrs ---
            "drag-source" => {
                let source = (!value.is_empty() && value.len() <= 512).then(|| value.to_owned());
                if node.drag_props.source != source {
                    node.drag_props.source = source;
                }
            }
            "drag-channel" => {
                let trimmed = value.trim();
                let channel = if trimmed.is_empty() || trimmed.len() > 64 {
                    "default".to_owned()
                } else {
                    trimmed.to_owned()
                };
                if node.drag_props.channel != channel {
                    node.drag_props.channel = channel;
                }
            }
            "drag-threshold" => {
                let threshold = parse_f32(value).map_or(4.0, |v| v.max(0.0));
                if (node.drag_props.threshold - threshold).abs() > f32::EPSILON {
                    node.drag_props.threshold = threshold;
                }
            }
            "drag-axis" => {
                let axis = parse_drag_axis(value);
                if node.drag_props.axis != axis {
                    node.drag_props.axis = axis;
                }
            }
            "drag-ghost" => {
                let ghost = parse_drag_ghost(value);
                if node.drag_props.ghost != ghost {
                    node.drag_props.ghost = ghost;
                }
            }
            "drop-zone" => {
                let zone = (!value.is_empty() && value.len() <= 512).then(|| value.to_owned());
                if node.drop_props.zone != zone {
                    node.drop_props.zone = zone;
                }
            }
            "drop-accepts" => {
                let accepts = parse_drop_accepts(value);
                if node.drop_props.accepts != accepts {
                    node.drop_props.accepts = accepts;
                }
            }
            "drop-modes" => {
                let modes = parse_drop_modes(value);
                if node.drop_props.modes != modes {
                    node.drop_props.modes = modes;
                }
            }
            "drop-axis" => {
                let axis = parse_drop_axis(value);
                if node.drop_props.axis != axis {
                    node.drop_props.axis = axis;
                }
            }

            // --- Image attrs ---
            "image-fit" => {
                let fit = parse_image_fit(value);
                if node.image_fit != fit {
                    node.image_fit = fit;
                    visual_changed = true;
                }
            }

            // --- Text-edit attrs ---
            "value" | "edit-value" => {
                let prev_gutter = node_gutter_width(node);
                node.text_edit_props.value = value.to_owned();
                let controlled_sel = node.text_edit_props.selection_range;
                if let Some(edit) = node.text_edit.as_mut()
                    && edit.sync_controlled_value(value, &mut self.font_cx, &mut self.layout_cx)
                {
                    if let Some(range) = controlled_sel {
                        let _ = edit.sync_controlled_selection(
                            range,
                            &mut self.font_cx,
                            &mut self.layout_cx,
                        );
                    }
                    if update_text_edit_width_for_gutter(
                        node,
                        prev_gutter,
                        &mut self.font_cx,
                        &mut self.layout_cx,
                    ) {
                        layout_changed = true;
                    }
                    visual_changed = true;
                }
            }
            "max-length" => {
                let cap = parse_max_length(value);
                if node.text_edit_props.max_length != cap {
                    node.text_edit_props.max_length = cap;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                }
            }
            "selection-range" => {
                let range = parse_selection_range(value);
                node.text_edit_props.selection_range = range;
                if let (Some(edit), Some(r)) = (node.text_edit.as_mut(), range)
                    && edit.sync_controlled_selection(r, &mut self.font_cx, &mut self.layout_cx)
                {
                    visual_changed = true;
                }
            }
            "placeholder" | "edit-placeholder" => {
                if node.text_edit_props.placeholder != value {
                    node.text_edit_props.placeholder = value.to_owned();
                    visual_changed = true;
                }
            }
            "input-mode" | "edit-input-mode" => {
                let mode = match value.trim() {
                    "password" => InputMode::Password,
                    _ => InputMode::Plain,
                };
                if node.text_edit_props.input_mode != mode {
                    node.text_edit_props.input_mode = mode;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    visual_changed = true;
                }
            }
            "multiline" | "edit-multiline" => {
                if let Some(m) = parse_bool(value)
                    && node.text_edit_props.multiline != m
                {
                    node.text_edit_props.multiline = m;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    layout_changed = true;
                }
            }
            "read-only" | "edit-read-only" => {
                if let Some(ro) = parse_bool(value)
                    && node.text_edit_props.read_only != ro
                {
                    node.text_edit_props.read_only = ro;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    visual_changed = true;
                }
            }
            "enabled" | "edit-enabled" => {
                if let Some(e) = parse_bool(value)
                    && node.text_edit_props.enabled != e
                {
                    node.text_edit_props.enabled = e;
                    apply_node_text_edit_props(node, &mut self.font_cx, &mut self.layout_cx);
                    input_policy_changed = true;
                    visual_changed = true;
                }
            }
            "placeholder-color" | "text-edit-placeholder-color" => {
                if let Some(c) = parse_color(value) {
                    node.text_edit_props.placeholder_color = c;
                    visual_changed = true;
                }
            }
            "selection-color" | "text-edit-selection" => {
                if let Some(c) = parse_color(value) {
                    node.text_edit_props.selection_color = c;
                    visual_changed = true;
                }
            }
            "caret-color" | "text-edit-caret" => {
                if let Some(c) = parse_color(value) {
                    node.text_edit_props.caret_color = c;
                    visual_changed = true;
                }
            }
            "edit-spans" => {
                let spans = parse_text_spans(value);
                if node.text_edit_props.spans != spans {
                    node.text_edit_props.spans = spans;
                    visual_changed = true;
                }
            }
            "line-numbers" | "edit-line-numbers" => {
                if let Some(enabled) = parse_bool(value)
                    && node.text_edit_props.line_numbers != enabled
                {
                    node.text_edit_props.line_numbers = enabled;
                    layout_changed = true;
                    visual_changed = true;
                }
            }
            "line-number-color" | "text-edit-line-number-color" => {
                if let Some(c) = parse_color(value)
                    && node.text_edit_props.line_number_color != c
                {
                    node.text_edit_props.line_number_color = c;
                    visual_changed = true;
                }
            }

            // --- Input attrs ---
            "focusable" => {
                if let Some(f) = parse_bool(value)
                    && node.input_props.focusable != f
                {
                    node.input_props.focusable = f;
                    input_policy_changed = true;
                }
            }
            "capture-pointer" => {
                let policy = match value.trim() {
                    "on-press" => CapturePolicy::OnPress,
                    _ => CapturePolicy::None,
                };
                if node.input_props.capture_pointer != policy {
                    node.input_props.capture_pointer = policy;
                    input_policy_changed = true;
                }
            }
            "pick" => {
                // Takes effect on the next hit test; nothing repaints.
                node.input_props.pick = parse_pick(value).unwrap_or_default();
            }
            "wheel-policy" => {
                node.input_props.wheel_policy = parse_wheel_policy(value);
            }
            "spec-kind" => {
                node.is_radio_group = value.trim() == "radio-group";
            }

            _ => {}
        }

        if visual_changed {
            node.content_rev += 1;
        }
        if affine_changed {
            node.transform_rev += 1;
        }
        // A paint-only text change (colour, alignment) keeps the node's
        // geometry, so no layout pass will rebuild the text it dropped.
        let new_bounds = if had_text_layout && !layout_changed && node.cached_text_layout.is_none()
        {
            self.refresh_text_caches(id);
            self.nodes
                .get(&id)
                .map_or(old_bounds, SceneNode::damage_bounds)
        } else {
            node.damage_bounds()
        };
        if layout_changed {
            self.layout_dirty = true;
            self.damage.mark_full();
        } else if visual_changed {
            self.damage.mark_rect(old_bounds);
            self.damage.mark_rect(new_bounds);
        }
        if affine_changed {
            self.refresh_affines_below(id);
            if let Some(old) = old_subtree_bounds {
                self.damage.mark_rect(old);
            }
            let new = self.subtree_damage_bounds(id);
            self.damage.mark_rect(new);
        }
        if input_policy_changed {
            self.reconcile_input_state();
            self.sync_interactive_states_subtree(id);
        } else if state_inherit_changed {
            self.sync_interactive_states_subtree(id);
        }
    }

    /// Union of the damage bounds of `id` and all of its descendants.
    #[must_use]
    pub fn subtree_damage_bounds(&self, id: NodeId) -> Rect {
        let Some(node) = self.nodes.get(&id) else {
            return Rect::ZERO;
        };
        let mut bounds = node.damage_bounds();
        if node.kind != NodeKind::Text && node.kind != NodeKind::TextEdit {
            for &child in &node.children {
                let child_bounds = self.subtree_damage_bounds(child);
                if child_bounds.area() > 0.0 {
                    bounds = bounds.union(child_bounds);
                }
            }
        }
        bounds
    }

    /// Recompute `parent_affine` for every descendant of `id` from `id`'s
    /// current world transform.
    fn refresh_affines_below(&mut self, id: NodeId) {
        let Some((world, children)) = self
            .nodes
            .get(&id)
            .map(|n| (n.world_affine(), n.children.clone()))
        else {
            return;
        };
        for child in children {
            if let Some(node) = self.nodes.get_mut(&child)
                && node.parent_affine != world
            {
                node.parent_affine = world;
                node.transform_rev += 1;
            }
            self.refresh_affines_below(child);
        }
    }

    // -------------------------------------------------------------------------
    // Layout Engine (`taffy` + `parley`)
    // -------------------------------------------------------------------------

    /// Compute `taffy` layout and update `local_rect` / `abs_rect` for all
    /// reachable nodes under `root`.
    pub fn layout(&mut self, viewport_w: f32, viewport_h: f32, scale: f32) {
        let scale = scale.max(0.25);
        let viewport_changed = (self.viewport_w - viewport_w).abs() > f32::EPSILON
            || (self.viewport_h - viewport_h).abs() > f32::EPSILON
            || (self.scale - scale).abs() > f32::EPSILON;

        if !self.layout_dirty && !viewport_changed {
            return;
        }
        self.viewport_w = viewport_w;
        self.viewport_h = viewport_h;
        self.scale = scale;
        self.layout_dirty = false;
        if viewport_changed {
            self.damage.mark_full();
        }

        let Some(root_id) = self.root else {
            return;
        };
        if !self.nodes.contains_key(&root_id) {
            return;
        }

        let mut taffy: TaffyTree<Option<NodeId>> = TaffyTree::new();
        let mut id_map: HashMap<NodeId, taffy::NodeId> = HashMap::new();
        let root_taffy = self.build_taffy_subtree(
            &mut taffy,
            &mut id_map,
            root_id,
            ParentLayoutContext::root(),
        );
        if let Ok(mut root_style) = taffy.style(root_taffy).cloned() {
            use taffy::MaybeResolve;
            let mut changed = false;
            if let Some(w) = root_style
                .size
                .width
                .maybe_resolve(Some(viewport_w.max(0.0)), |_, _| 0.0)
            {
                root_style.size.width = taffy::style_helpers::length(w);
                changed = true;
            }
            if let Some(h) = root_style
                .size
                .height
                .maybe_resolve(Some(viewport_h.max(0.0)), |_, _| 0.0)
            {
                root_style.size.height = taffy::style_helpers::length(h);
                changed = true;
            }
            if changed {
                let _ = taffy.set_style(root_taffy, root_style);
            }
        }

        // Ensure root fills viewport when its width/height are auto.
        let has_fonts = self.font_cx.collection.family_names().next().is_some();
        let font_cx = &mut self.font_cx;
        let layout_cx = &mut self.layout_cx;
        let nodes = &self.nodes;
        let available = Size {
            width: AvailableSpace::Definite(viewport_w.max(0.0)),
            height: AvailableSpace::Definite(viewport_h.max(0.0)),
        };

        // Responsive `layout-stack-below` rows: lay out, flip every row whose
        // available width is below its breakpoint to a column, and repeat until
        // no new row flips. Flips are monotonic, so this ends after at most
        // one pass per breakpoint row.
        let mut breakpoint_rows: Vec<(NodeId, f32)> = id_map
            .keys()
            .filter_map(|id| {
                let n = nodes.get(id)?;
                (n.layout_props.dir == LayoutDir::Row
                    && !n.layout_props.is_grid()
                    && n.layout_props.stack_below > 0.0
                    && !n.children.is_empty())
                .then_some((*id, n.layout_props.stack_below))
            })
            .collect();
        breakpoint_rows.sort_by_key(|(id, _)| *id);
        loop {
            let _ = taffy.compute_layout_with_measure(
                root_taffy,
                available,
                |inputs, _taffy_id, node_ctx, style| {
                    measure_scene_node(
                        nodes, has_fonts, font_cx, layout_cx, &inputs, node_ctx, style,
                    )
                },
            );
            let mut flipped = false;
            breakpoint_rows.retain(|&(id, stack_below)| {
                if available_width(&taffy, &id_map, nodes, id, viewport_w) >= stack_below {
                    return true;
                }
                if let Some(&tid) = id_map.get(&id)
                    && let Ok(mut style) = taffy.style(tid).cloned()
                {
                    use taffy::style::{AlignItems, AlignSelf, Display, JustifyContent, Position};
                    use taffy::style_helpers::{auto, length, percent};

                    style.flex_direction = taffy::FlexDirection::Column;
                    if style.align_items == AlignItems::CENTER {
                        style.align_items = AlignItems::START;
                    }
                    if style.justify_content == JustifyContent::SPACE_BETWEEN
                        || style.justify_content == JustifyContent::SPACE_AROUND
                        || style.justify_content == JustifyContent::SPACE_EVENLY
                    {
                        style.justify_content = JustifyContent::START;
                    }
                    let _ = taffy.set_style(tid, style);

                    if let Some(row_node) = nodes.get(&id) {
                        for &cid in &row_node.children {
                            let Some(child) = nodes.get(&cid) else {
                                continue;
                            };
                            if child.layout_props.pos != Position::Relative {
                                continue;
                            }
                            let Some(&ctid) = id_map.get(&cid) else {
                                continue;
                            };
                            let Ok(mut cstyle) = taffy.style(ctid).cloned() else {
                                continue;
                            };

                            let is_horizontal_spacer = child.kind == NodeKind::Box
                                && child.children.is_empty()
                                && child.layout_props.grow > 0.0
                                && child.layout_props.height == auto()
                                && child.layout_props.min_height == auto()
                                && child.effective_fill().is_none()
                                && child.paint_props.fill_gradient.is_none()
                                && child.bg_image.is_none()
                                && child.paint_props.border_width == EdgeWidths::default();

                            if is_horizontal_spacer {
                                cstyle.display = Display::None;
                                cstyle.flex_grow = 0.0;
                                cstyle.size.height = length(0.0);
                                cstyle.min_size.height = length(0.0);
                            } else {
                                let width_is_pct_100 = child.layout_props.width == percent(1.0);
                                let wants_col_stretch = child.layout_props.fill_width
                                    || width_is_pct_100
                                    || child.layout_props.grow > 0.0
                                    || (child.kind == NodeKind::Scroll
                                        && child.layout_props.width == auto());
                                if wants_col_stretch {
                                    if child.layout_props.align_self.is_none() {
                                        cstyle.align_self = Some(AlignSelf::STRETCH);
                                    }
                                    if cstyle.min_size.width == auto()
                                        && (child.layout_props.width == auto() || width_is_pct_100)
                                    {
                                        cstyle.min_size.width = length(0.0);
                                    }
                                }
                                if child.kind == NodeKind::Text
                                    && (child.layout_props.fill_width || width_is_pct_100)
                                {
                                    // Undo `build_taffy_subtree`'s Row-specific text flex transform.
                                    cstyle.size.width = child.layout_props.width;
                                    cstyle.flex_grow = 0.0;
                                } else if child.layout_props.grow > 0.0
                                    && child.layout_props.height == auto()
                                {
                                    // Horizontal `grow` in a Row must not stretch vertically in Column.
                                    cstyle.flex_grow = 0.0;
                                }
                                if child.kind == NodeKind::Text
                                    && child.text_props.wrap == TextWrap::Ellipsis
                                    && child.layout_props.width == auto()
                                {
                                    if cstyle.min_size.width == auto() {
                                        cstyle.min_size.width = length(0.0);
                                    }
                                    if cstyle.max_size.width == auto() {
                                        cstyle.max_size.width = percent(1.0);
                                    }
                                }
                            }
                            let _ = taffy.set_style(ctid, cstyle);
                        }
                    }
                    flipped = true;
                }
                false
            });
            if !flipped {
                break;
            }
        }

        // Row-synchronized content-fitting column tracks (`layout-grid-sync="true"`):
        // measure intrinsic max-content widths across header + mounted rows and
        // apply identical resolved pixel tracks so independent grid rows align.
        let synced_changed = resolve_synced_grid_columns(
            &mut taffy,
            &id_map,
            nodes,
            has_fonts,
            font_cx,
            layout_cx,
            &mut self.synced_grids,
            self.scale,
            self.font_rev,
        );
        if synced_changed {
            let _ = taffy.compute_layout_with_measure(
                root_taffy,
                available,
                |inputs, _taffy_id, node_ctx, style| {
                    measure_scene_node(
                        nodes, has_fonts, font_cx, layout_cx, &inputs, node_ctx, style,
                    )
                },
            );
        }

        self.apply_taffy_layout(&taffy, &id_map, root_id, 0.0, 0.0, Affine::IDENTITY);
        self.reclamp_canvas_viewports(&id_map);
        self.collect_and_resolve_sticky(root_id);
        self.refresh_text_caches(root_id);
        self.flush_pending_scroll_events();
        self.emit_size_events(&taffy, &id_map);
    }

    /// A new content rect can move the pan bounds even during a wheel zoom.
    fn reclamp_canvas_viewports(&mut self, id_map: &HashMap<NodeId, taffy::NodeId>) {
        let mut canvases: Vec<NodeId> = id_map
            .keys()
            .copied()
            .filter(|id| {
                self.nodes
                    .get(id)
                    .is_some_and(|n| n.kind == NodeKind::Canvas && n.canvas_props.interaction.clamp)
            })
            .collect();
        canvases.sort_unstable();
        for id in canvases {
            self.with_viewport(id, |state, policy, _, frame, _, _| {
                if !frame.has_layout() {
                    return false;
                }
                let before = state.preview;
                state.reclamp(policy, frame);
                before != state.preview
            });
        }
    }

    fn emit_size_events(
        &mut self,
        taffy: &TaffyTree<Option<NodeId>>,
        id_map: &HashMap<NodeId, taffy::NodeId>,
    ) {
        let mut observed: Vec<(NodeId, u32, u32)> = Vec::new();
        for (&id, &tid) in id_map {
            let Some(node) = self.nodes.get(&id) else {
                continue;
            };
            if !node.observes_size {
                continue;
            }
            let Ok(l) = taffy.layout(tid) else {
                continue;
            };
            let w = l.size.width.round().max(0.0) as u32;
            let h = l.size.height.round().max(0.0) as u32;
            if node.last_reported_size != Some((w, h)) {
                observed.push((id, w, h));
            }
        }
        observed.sort_by_key(|(id, _, _)| *id);
        for (id, width, height) in observed {
            if let Some(node) = self.nodes.get_mut(&id) {
                node.last_reported_size = Some((width, height));
            }
            self.events.push(SceneEvent::Size {
                node: id,
                width,
                height,
            });
        }
    }

    /// Whether `node_id`'s subtree contains a non-fixed-height inner scrollable
    /// viewport (`NodeKind::Scroll`) or canvas (`NodeKind::Canvas`), including
    /// inside horizontal `SplitPane` rows. Only subtrees with such an inner
    /// viewport should pin the root child strictly to `height: 100%`; plain
    /// form/card pages with `Ui.flex`/`Ui.spacer` instead use `min-height: 100%`
    /// so they fill tall windows yet grow and scroll via the root `prim-scroll`
    /// on compact viewports without overflowing behind footers or status bars.
    fn subtree_has_filling_scroll_or_canvas(&self, node_id: NodeId) -> bool {
        let Some(node) = self.nodes.get(&node_id) else {
            return false;
        };
        if node.layout_props.pos == taffy::style::Position::Absolute {
            return false;
        }
        let has_fixed_height =
            node.layout_props.height.into_raw().tag() == taffy::CompactLength::LENGTH_TAG;
        if has_fixed_height {
            return false;
        }
        if matches!(node.kind, NodeKind::Scroll | NodeKind::Canvas) {
            return true;
        }
        if node.kind != NodeKind::Box {
            return false;
        }
        if node.layout_props.is_grid() {
            return false;
        }
        node.children
            .iter()
            .any(|&cid| self.subtree_has_filling_scroll_or_canvas(cid))
    }

    /// Whether `node_id`'s vertical layout tree contains a filling child along a
    /// `Column` axis (e.g. `Ui.flex`, `SplitPane(height: Fill)`, `ScrollView(height: Fill)`,
    /// `ListView/TreeView/DataGrid(height: Fill)`), stopping at fixed-height boxes
    /// and horizontal `Row` containers (whose `grow` is horizontal, not vertical).
    fn subtree_has_vertical_fill(&self, node_id: NodeId) -> bool {
        let Some(node) = self.nodes.get(&node_id) else {
            return false;
        };
        if node.layout_props.pos == taffy::style::Position::Absolute {
            return false;
        }
        let has_fixed_height =
            node.layout_props.height.into_raw().tag() == taffy::CompactLength::LENGTH_TAG;
        if has_fixed_height {
            return false;
        }
        if matches!(node.kind, NodeKind::Scroll | NodeKind::Canvas) {
            return true;
        }
        if node.kind != NodeKind::Box {
            return false;
        }
        if node.layout_props.is_grid() {
            return false;
        }
        match node.layout_props.dir {
            LayoutDir::Row => false,
            LayoutDir::Stack => node
                .children
                .iter()
                .any(|&cid| self.subtree_has_vertical_fill(cid)),
            LayoutDir::Column => node.children.iter().any(|&cid| {
                let Some(child) = self.nodes.get(&cid) else {
                    return false;
                };
                if child.layout_props.pos == taffy::style::Position::Absolute {
                    return false;
                }
                child.layout_props.grow > 0.0
                    || child.layout_props.height == taffy::style_helpers::percent(1.0)
                    || self.subtree_has_vertical_fill(cid)
            }),
        }
    }

    fn build_taffy_subtree(
        &self,
        taffy: &mut TaffyTree<Option<NodeId>>,
        id_map: &mut HashMap<NodeId, taffy::NodeId>,
        node_id: NodeId,
        parent: ParentLayoutContext,
    ) -> taffy::NodeId {
        use taffy::style::{AlignItems, AlignSelf, Position};
        use taffy::style_helpers::{auto, length, percent};

        let Some(node) = self.nodes.get(&node_id) else {
            return taffy
                .new_leaf_with_context(taffy::Style::default(), None)
                .expect("taffy leaf");
        };
        let is_stack = node.layout_props.dir == LayoutDir::Stack && !node.layout_props.is_grid();
        let is_scroll = node.kind == NodeKind::Scroll;
        let is_root_scroll =
            is_scroll && (self.root == Some(node_id) || node.layout_props.viewport_fit);
        let clip_overflow = node.paint_props.clip || is_scroll;
        let mut style = node.layout_props.to_taffy_style(
            parent.is_stack,
            node.paint_props.border_width,
            clip_overflow,
        );

        let is_relative = node.layout_props.pos == Position::Relative;
        let width_is_pct_100 = node.layout_props.width == percent(1.0);
        let height_is_pct_100 = node.layout_props.height == percent(1.0);
        let has_fixed_height =
            node.layout_props.height.into_raw().tag() == taffy::CompactLength::LENGTH_TAG;

        // Defect 1: Inside a `Column` (`Ui.vstack`), containers and filling
        // controls stretch horizontally to 100% even when the column uses
        // `align: Start`, while leaf controls (buttons, badges, natural text)
        // keep their intrinsic width. Using `align_self = Stretch` only in
        // `Column` parents avoids bloating widths inside `Row` (`Ui.hstack`).
        if is_relative && parent.dir == Some(LayoutDir::Column) && !parent.is_stack {
            let wants_col_stretch = node.layout_props.fill_width
                || width_is_pct_100
                || (is_scroll && node.layout_props.width == auto());
            if wants_col_stretch && node.layout_props.align_self.is_none() {
                style.align_self = Some(AlignSelf::STRETCH);
                if style.min_size.width == auto()
                    && (node.layout_props.width == auto() || width_is_pct_100)
                {
                    style.min_size.width = length(0.0);
                }
            }
        }

        // CSS Grid children default to `min-width: auto`, which lets wide
        // intrinsic content blow out `minmax(0, 1fr)` tracks. Clamp to
        // `min-width: 0` unless an explicit `layout-min-w` was set.
        if is_relative && parent.is_grid && style.min_size.width == auto() {
            style.min_size.width = length(0.0);
        }

        // Ellipsized text inside a `Column` or `Grid` keeps its natural width
        // when it fits, but must never exceed its container's track/column width.
        if is_relative
            && (parent.dir == Some(LayoutDir::Column) || parent.is_grid)
            && !parent.is_stack
            && node.kind == NodeKind::Text
            && node.text_props.wrap == TextWrap::Ellipsis
            && node.layout_props.width == auto()
        {
            if style.min_size.width == auto() {
                style.min_size.width = length(0.0);
            }
            if style.max_size.width == auto() {
                style.max_size.width = percent(1.0);
            }
        }

        // Defect 2: Inside a `Row` (`Ui.hstack`), `Fill`-width text (`width: Fill`)
        // must take remaining horizontal space (`flex: 1 1 auto; min-width: 0`)
        // instead of claiming a 100% flex basis that squeezes sibling buttons.
        if is_relative
            && parent.dir == Some(LayoutDir::Row)
            && !parent.is_stack
            && node.kind == NodeKind::Text
            && (node.layout_props.fill_width || width_is_pct_100)
        {
            style.size.width = auto();
            style.flex_grow = style.flex_grow.max(1.0);
            style.flex_shrink = 1.0;
            if style.min_size.width == auto() {
                style.min_size.width = length(0.0);
            }
        }

        // Ellipsized or growing text inside a `Row` defaults to `min-width: auto`,
        // which keeps its intrinsic single-line width and pushes sibling chevrons
        // or badges off-screen instead of shrinking and truncating with `…`.
        if is_relative
            && parent.dir == Some(LayoutDir::Row)
            && !parent.is_stack
            && node.kind == NodeKind::Text
            && (node.text_props.wrap == TextWrap::Ellipsis || node.layout_props.grow > 0.0)
            && style.min_size.width == auto()
        {
            style.min_size.width = length(0.0);
        }

        // Growing or shrinking `TextEdit` inside a flex `Row` or `Column` should
        // shrink below its 180 DIP MaxContent width (e.g. alongside inline stepper
        // buttons) unless an explicit `layout-min-w` was set.
        if is_relative
            && matches!(parent.dir, Some(LayoutDir::Row | LayoutDir::Column))
            && !parent.is_stack
            && node.kind == NodeKind::TextEdit
            && (node.layout_props.grow > 0.0
                || node.layout_props.fill_width
                || width_is_pct_100
                || node.layout_props.shrink > 0.0)
            && style.min_size.width == auto()
        {
            style.min_size.width = length(0.0);
        }

        // Defect 4: Direct children of a scroll container keep their natural
        // size along the scroll axis so tall non-Fill pages overflow and scroll.
        // For the window's top-level root scroll:
        // - When the subtree contains a filling inner `Scroll` or `Canvas`
        //   (`ScrollView`, `ListView`/`TreeView`/`DataGrid(height: Fill)`,
        //   or a `SplitPane` hosting them), constrain the root child strictly
        //   to `height: 100%` so inner viewports scroll while footers and
        //   status bars stay pinned on-screen.
        // - When the subtree only uses `Ui.flex` / `Ui.spacer` for vertical
        //   distribution without an inner scroll (e.g. Setup form/cards pages),
        //   use `min-height: 100%` with natural `height: auto` so tall windows
        //   still pin footers at the bottom while compact windows expand and
        //   scroll via the root `prim-scroll` instead of overflowing behind
        //   sibling footers or status strips.
        let mut node_constrains_height = has_fixed_height
            || (self.root == Some(node_id)
                && (height_is_pct_100 || node.layout_props.height == auto()));
        if parent.is_root_scroll && matches!(node.kind, NodeKind::Box | NodeKind::Scroll) {
            let has_inner_scroll = is_scroll || self.subtree_has_filling_scroll_or_canvas(node_id);
            let has_fill = has_inner_scroll
                || node.layout_props.grow > 0.0
                || height_is_pct_100
                || self.subtree_has_vertical_fill(node_id);
            if has_inner_scroll {
                style.size.height = percent(1.0);
                style.flex_grow = style.flex_grow.max(1.0);
                style.flex_shrink = 1.0;
                if style.min_size.height == auto() {
                    style.min_size.height = length(0.0);
                }
                node_constrains_height = true;
            } else if has_fill {
                if style.min_size.height == auto() {
                    style.min_size.height = percent(1.0);
                }
                style.flex_grow = style.flex_grow.max(1.0);
                style.flex_shrink = 0.0;
                node_constrains_height = true;
            } else {
                style.flex_grow = style.flex_grow.max(1.0);
                if node.kind != NodeKind::Scroll && node.layout_props.grow == 0.0 {
                    style.flex_shrink = 0.0;
                }
            }
        } else if parent.is_scroll {
            style.flex_shrink = 0.0;
        } else if is_relative && parent.dir == Some(LayoutDir::Column) && !parent.is_stack {
            if parent.constrains_height
                && node.kind == NodeKind::Box
                && node.layout_props.dir == LayoutDir::Column
                && !node.layout_props.is_grid()
                && node.layout_props.height == auto()
                && node.layout_props.grow == 0.0
                && self.subtree_has_vertical_fill(node_id)
            {
                style.flex_grow = 1.0;
            }
            if (style.flex_grow > 0.0 || height_is_pct_100) && node.kind != NodeKind::Text {
                if style.min_size.height == auto() {
                    style.min_size.height = length(0.0);
                }
                node_constrains_height = true;
            }
        } else if is_relative && parent.dir == Some(LayoutDir::Row) && !parent.is_stack {
            if parent.constrains_height
                && (height_is_pct_100
                    || (parent.stretches_cross && node.layout_props.height == auto()))
                && node.kind != NodeKind::Text
            {
                if style.min_size.height == auto() {
                    style.min_size.height = length(0.0);
                }
                node_constrains_height = true;
            }
        } else if is_relative && parent.is_stack && parent.constrains_height {
            node_constrains_height = true;
        }

        if is_scroll {
            // Scroll viewports always constrain their own height if filling, but
            // their direct children should overflow and scroll rather than shrink.
            node_constrains_height = false;
            style.overflow = match node.scroll_props.axis {
                ScrollAxis::Y => taffy::Point {
                    x: taffy::Overflow::Hidden,
                    y: taffy::Overflow::Scroll,
                },
                ScrollAxis::X => taffy::Point {
                    x: taffy::Overflow::Scroll,
                    y: taffy::Overflow::Hidden,
                },
                ScrollAxis::Both => taffy::Point {
                    x: taffy::Overflow::Scroll,
                    y: taffy::Overflow::Scroll,
                },
            };
            if node.scroll_props.scrollbar_mode == ScrollbarMode::Gutter {
                let gutter = SCROLLBAR_GUTTER_DIP as f32;
                if matches!(node.scroll_props.axis, ScrollAxis::Y | ScrollAxis::Both) {
                    style.padding.right = taffy::style::LengthPercentage::length(
                        node.layout_props.pad.right + gutter,
                    );
                }
                if matches!(node.scroll_props.axis, ScrollAxis::X | ScrollAxis::Both) {
                    style.padding.bottom = taffy::style::LengthPercentage::length(
                        node.layout_props.pad.bottom + gutter,
                    );
                }
            }
        }

        if node.children.is_empty()
            || matches!(
                node.kind,
                NodeKind::Text
                    | NodeKind::TextEdit
                    | NodeKind::Shape
                    | NodeKind::Canvas
                    | NodeKind::Image
            )
        {
            let tid = taffy
                .new_leaf_with_context(style, Some(node_id))
                .expect("taffy leaf");
            id_map.insert(node_id, tid);
            tid
        } else {
            let is_grid = node.layout_props.is_grid();
            let child_parent = ParentLayoutContext {
                dir: if is_grid {
                    None
                } else {
                    Some(node.layout_props.dir)
                },
                is_grid,
                is_stack,
                is_scroll,
                is_root_scroll,
                constrains_height: node_constrains_height,
                stretches_cross: node.layout_props.align == AlignItems::STRETCH
                    || node.layout_props.align == AlignItems::default(),
            };
            let child_tids: Vec<taffy::NodeId> = node
                .children
                .iter()
                .map(|&cid| self.build_taffy_subtree(taffy, id_map, cid, child_parent))
                .collect();
            let tid = taffy
                .new_with_children(style, &child_tids)
                .expect("taffy container");
            id_map.insert(node_id, tid);
            tid
        }
    }

    fn apply_taffy_layout(
        &mut self,
        taffy: &TaffyTree<Option<NodeId>>,
        id_map: &HashMap<NodeId, taffy::NodeId>,
        node_id: NodeId,
        origin_x: f64,
        origin_y: f64,
        parent_affine: Affine,
    ) {
        let Some(&tid) = id_map.get(&node_id) else {
            return;
        };
        let Ok(l) = taffy.layout(tid) else {
            return;
        };

        let local = Rect::new(
            f64::from(l.location.x),
            f64::from(l.location.y),
            f64::from(l.location.x + l.size.width),
            f64::from(l.location.y + l.size.height),
        );
        let abs = Rect::new(
            origin_x + local.x0,
            origin_y + local.y0,
            origin_x + local.x1,
            origin_y + local.y1,
        );

        let (kind, children, scroll_x, scroll_y, world) = {
            let Some(node) = self.nodes.get_mut(&node_id) else {
                return;
            };
            node.local_rect = local;
            node.base_abs_rect = abs;
            node.grid_pin_inset = 0.0;
            node.sticky_offset = (0.0, 0.0);
            node.is_stuck_top = false;
            node.is_stuck_bottom = false;
            node.is_stuck_left = false;
            node.is_stuck_right = false;
            if node.abs_rect != abs || node.parent_affine != parent_affine {
                // A node moved or resized by layout repaints where it was
                // and where it is now (damage-clipped rendering relies on it).
                let old_bounds = node.damage_bounds();
                node.abs_rect = abs;
                node.parent_affine = parent_affine;
                node.transform_rev += 1;
                self.damage.mark_rect(old_bounds);
                self.damage.mark_rect(node.damage_bounds());
            }
            (
                node.kind,
                node.children.clone(),
                node.scroll_x,
                node.scroll_y,
                node.world_affine(),
            )
        };
        let has_sticky_children = children.iter().any(|cid| {
            self.nodes
                .get(cid)
                .is_some_and(|c| c.layout_props.sticky.is_sticky())
        });
        if let Some(node) = self.nodes.get_mut(&node_id) {
            node.has_sticky_children = has_sticky_children;
        }

        if kind == NodeKind::Canvas {
            // Layers are not laid out: they share the canvas's box and space.
            for cid in children {
                if let Some(layer) = self.nodes.get_mut(&cid)
                    && (layer.abs_rect != abs || layer.parent_affine != world)
                {
                    layer.local_rect = Rect::from_origin_size(Point::ZERO, abs.size());
                    layer.base_abs_rect = abs;
                    layer.abs_rect = abs;
                    layer.parent_affine = world;
                    layer.transform_rev += 1;
                }
            }
        } else if kind == NodeKind::Scroll {
            // Measure natural content bounds from immediate children before clamping scroll.
            let mut max_right = 0.0_f64;
            let mut max_bottom = 0.0_f64;
            let mut h_top = 0.0_f64;
            let mut h_bot = 0.0_f64;
            let is_virtual = self
                .nodes
                .get(&node_id)
                .is_some_and(|n| n.scroll_props.is_virtual());
            for &cid in &children {
                if let Some(&ctid) = id_map.get(&cid)
                    && let Ok(cl) = taffy.layout(ctid)
                {
                    max_right = max_right.max(f64::from(cl.location.x) + f64::from(cl.size.width));
                    max_bottom =
                        max_bottom.max(f64::from(cl.location.y) + f64::from(cl.size.height));
                    if let Some(cn) = self.nodes.get(&cid) {
                        if cn.layout_props.sticky.top {
                            h_top += f64::from(cl.size.height);
                        } else if cn.layout_props.sticky.bottom {
                            h_bot += f64::from(cl.size.height);
                        }
                    }
                }
            }

            let view = self.nodes[&node_id].scrollport_rect();
            let eff_view_w = view.width();
            let eff_view_h = view.height();
            // Taffy child offsets are relative to the outer box.
            max_right -= view.x0 - abs.x0;
            max_bottom -= view.y0 - abs.y0;

            if is_virtual {
                let (clamped_x, clamped_y, body_dy, virtual_body_h) = {
                    let node = self.nodes.get_mut(&node_id).expect("scroll node exists");
                    let count = node.scroll_props.virtual_count.unwrap_or(0);
                    let row_h = node
                        .scroll_props
                        .virtual_row_height
                        .unwrap_or(32.0)
                        .max(1.0);
                    let mounted_start = node.scroll_props.virtual_window_start.min(count);
                    let overscan = node.scroll_props.virtual_overscan;
                    let body_view_h = (eff_view_h - h_top - h_bot).max(0.0);
                    let virtual_body_h = (count as f64) * row_h;
                    let virtual_content_h = h_top + virtual_body_h + h_bot;
                    let content_w = max_right.max(eff_view_w);
                    node.content_w = content_w;
                    node.content_h = virtual_content_h.max(eff_view_h);
                    node.sticky_top_chrome_h = h_top;
                    node.sticky_bottom_chrome_h = h_bot;
                    let max_x = (content_w - eff_view_w).max(0.0);
                    let max_y = (virtual_body_h - body_view_h).max(0.0);
                    node.scroll_x = scroll_x.clamp(0.0, max_x);
                    node.scroll_y = scroll_y.clamp(0.0, max_y);
                    let vs = node
                        .virtual_scroll
                        .get_or_insert_with(|| Box::new(VirtualScrollState::default()));
                    vs.total_rows = count;
                    vs.row_height = row_h;
                    vs.mounted_start = mounted_start;
                    vs.overscan = overscan;
                    vs.top_chrome_h = h_top;
                    vs.bottom_chrome_h = h_bot;
                    vs.body_view_h = body_view_h;
                    let body_dy = (mounted_start as f64) * row_h - node.scroll_y;
                    (node.scroll_x, node.scroll_y, body_dy, virtual_body_h)
                };

                let child_ox = abs.x0 - clamped_x;
                let mut bottom_cursor = view.y0 + h_top + virtual_body_h - clamped_y;
                for cid in children {
                    let (is_top, is_bot) = self.nodes.get(&cid).map_or((false, false), |c| {
                        (
                            c.layout_props.sticky.top,
                            !c.layout_props.sticky.top && c.layout_props.sticky.bottom,
                        )
                    });
                    if is_top {
                        self.apply_taffy_layout(
                            taffy,
                            id_map,
                            cid,
                            child_ox,
                            abs.y0 - clamped_y,
                            world,
                        );
                    } else if is_bot {
                        let local_y = id_map
                            .get(&cid)
                            .and_then(|&tid| taffy.layout(tid).ok())
                            .map_or(0.0, |l| f64::from(l.location.y));
                        let height = id_map
                            .get(&cid)
                            .and_then(|&tid| taffy.layout(tid).ok())
                            .map_or(0.0, |l| f64::from(l.size.height));
                        self.apply_taffy_layout(
                            taffy,
                            id_map,
                            cid,
                            child_ox,
                            bottom_cursor - local_y,
                            world,
                        );
                        bottom_cursor += height;
                    } else {
                        self.apply_taffy_layout(
                            taffy,
                            id_map,
                            cid,
                            child_ox,
                            abs.y0 + body_dy,
                            world,
                        );
                    }
                }
                self.maybe_emit_viewport_window(node_id);
            } else {
                let content_w = max_right.max(eff_view_w);
                let content_h = max_bottom.max(eff_view_h);
                let (clamped_x, clamped_y) = {
                    let node = self.nodes.get_mut(&node_id).expect("scroll node exists");
                    node.virtual_scroll = None;
                    node.sticky_top_chrome_h = h_top;
                    node.sticky_bottom_chrome_h = h_bot;
                    node.content_w = content_w;
                    node.content_h = content_h;
                    let max_x = (content_w - eff_view_w).max(0.0);
                    let max_y = (content_h - eff_view_h).max(0.0);
                    node.scroll_x = scroll_x.clamp(0.0, max_x);
                    node.scroll_y = scroll_y.clamp(0.0, max_y);
                    (node.scroll_x, node.scroll_y)
                };

                let child_ox = abs.x0 - clamped_x;
                let child_oy = abs.y0 - clamped_y;
                for cid in children {
                    self.apply_taffy_layout(taffy, id_map, cid, child_ox, child_oy, world);
                }
            }
        } else {
            for cid in children {
                self.apply_taffy_layout(taffy, id_map, cid, abs.x0, abs.y0, world);
            }
        }
    }

    /// Evaluate virtual viewport hysteresis for `scroll_node` and emit
    /// `SceneEvent::ViewportWindow` iff a window shift is required.
    fn maybe_emit_viewport_window(&mut self, scroll_node: NodeId) {
        let Some(node) = self.nodes.get_mut(&scroll_node) else {
            return;
        };
        let scroll_y = node.scroll_y;
        let Some(vs) = node.virtual_scroll.as_mut() else {
            return;
        };
        let count = vs.total_rows;
        let row_h = vs.row_height.max(1.0);
        let body_view_h = vs.body_view_h.max(0.0);
        let overscan = u64::from(vs.overscan);
        let trigger_margin = overscan / 2;

        let first_in_view: u64 = if count == 0 {
            0
        } else {
            ((scroll_y / row_h).floor().max(0.0) as u64).min(count - 1)
        };
        let visible_rows: u64 = if count == 0 || body_view_h <= 0.0 {
            0
        } else {
            (((scroll_y + body_view_h) / row_h).ceil().max(0.0) as u64)
                .saturating_sub(first_in_view)
                .max(1)
                .min(count - first_in_view)
        };
        let desired_start = first_in_view.saturating_sub(overscan);
        let desired_end = first_in_view
            .saturating_add(visible_rows)
            .saturating_add(overscan)
            .min(count);
        let desired_count = desired_end.saturating_sub(desired_start);

        let emitted_end = vs.emitted_start.saturating_add(vs.emitted_count);
        let cond_hydration = (!vs.has_emitted && count > 0)
            || (vs.emitted_total == 0 && count > 0)
            || (count == 0 && vs.emitted_count > 0);
        let cond_shrank = emitted_end > count;
        let cond_resized = visible_rows > vs.emitted_count
            || (i128::from(desired_count) - i128::from(vs.emitted_count)).abs()
                > i128::from(overscan);
        let cond_hysteresis_up =
            vs.emitted_start > 0 && first_in_view < vs.emitted_start.saturating_add(trigger_margin);
        let cond_hysteresis_down = emitted_end < count
            && first_in_view
                .saturating_add(visible_rows)
                .saturating_add(trigger_margin)
                > emitted_end;

        if cond_hydration
            || cond_shrank
            || cond_resized
            || cond_hysteresis_up
            || cond_hysteresis_down
        {
            vs.emitted_start = desired_start;
            vs.emitted_count = desired_count;
            vs.emitted_total = count;
            vs.has_emitted = true;
            self.virtual_window_shifts += 1;
            self.events.push(SceneEvent::ViewportWindow {
                node: scroll_node,
                start: desired_start,
                count: desired_count,
                total: count,
                scroll_y,
                view_height: body_view_h,
            });
        }
    }

    /// Collect sticky descendants under each enclosing `prim-scroll` (pre-order)
    /// and resolve their scrollport-clamped rects.
    fn collect_and_resolve_sticky(&mut self, root_id: NodeId) {
        let mut scroll_nodes = Vec::new();
        self.collect_sticky_dfs(root_id, None, &mut scroll_nodes);
        for scroll_id in scroll_nodes {
            self.resolve_sticky_for_scroll(scroll_id);
        }
    }

    fn collect_sticky_dfs(
        &mut self,
        node_id: NodeId,
        enclosing_scroll: Option<NodeId>,
        scroll_nodes: &mut Vec<NodeId>,
    ) {
        let Some((kind, is_sticky, children)) = self.nodes.get_mut(&node_id).map(|n| {
            if n.kind == NodeKind::Scroll {
                n.sticky_descendants.clear();
            }
            (
                n.kind,
                n.layout_props.sticky.is_sticky(),
                n.children.clone(),
            )
        }) else {
            return;
        };

        if is_sticky
            && let Some(scroll_id) = enclosing_scroll
            && let Some(scroll) = self.nodes.get_mut(&scroll_id)
        {
            scroll.sticky_descendants.push(node_id);
        }

        let next_scroll = if kind == NodeKind::Scroll {
            scroll_nodes.push(node_id);
            Some(node_id)
        } else {
            enclosing_scroll
        };

        // The final layout includes intrinsic sizes, resize overrides and flex
        // distribution. Cache the two prefix sums here so scrolling remains
        // linear in sticky descendants, even with many pinned columns.
        if self.nodes[&node_id].has_sticky_children
            && self.nodes[&node_id].layout_props.is_grid()
            && enclosing_scroll.is_some_and(|id| self.nodes[&id].layout_props.grid_sync)
        {
            let mut left = 0.0;
            let mut right = 0.0;
            for id in &children {
                if let Some(cell) = self.nodes.get_mut(id)
                    && cell.layout_props.sticky.left
                {
                    cell.grid_pin_inset = left;
                    left += cell.local_rect.width();
                }
            }
            for id in children.iter().rev() {
                if let Some(cell) = self.nodes.get_mut(id)
                    && cell.layout_props.sticky.right
                {
                    cell.grid_pin_inset = right;
                    right += cell.local_rect.width();
                }
            }
        }
        for cid in children {
            self.collect_sticky_dfs(cid, next_scroll, scroll_nodes);
        }
    }

    /// Fast O(sticky) clamping pass for all sticky descendants of `scroll_id`.
    /// Called both after full layout and on fast-path `scroll_to`.
    fn resolve_sticky_for_scroll(&mut self, scroll_id: NodeId) {
        let Some((sticky_ids, scroll_v, scroll_cb)) = self.nodes.get(&scroll_id).map(|s| {
            let v = s.scrollport_rect();
            let cb_x0 = v.x0 - s.scroll_x;
            let cb_y0 = v.y0 - s.scroll_y;
            let cb = Rect::new(
                cb_x0,
                cb_y0,
                cb_x0 + s.content_w.max(v.width()),
                cb_y0 + s.content_h.max(v.height()),
            );
            (s.sticky_descendants.clone(), v, cb)
        }) else {
            return;
        };

        if sticky_ids.is_empty() {
            return;
        }

        // 1. Undo any previously applied sticky offsets so every node in this
        // scrollport starts from its exact scrolled `base_abs_rect`.
        let mut prev_offsets: Vec<(NodeId, (f64, f64))> = Vec::with_capacity(sticky_ids.len());
        for &sid in &sticky_ids {
            let old = self.nodes.get(&sid).map_or((0.0, 0.0), |n| n.sticky_offset);
            prev_offsets.push((sid, old));
            if old.0 != 0.0 || old.1 != 0.0 {
                self.offset_subtree_abs_only(sid, -old.0, -old.1);
                if let Some(n) = self.nodes.get_mut(&sid) {
                    n.sticky_offset = (0.0, 0.0);
                    n.is_stuck_top = false;
                    n.is_stuck_bottom = false;
                    n.is_stuck_left = false;
                    n.is_stuck_right = false;
                }
            }
        }

        // 2. Clamp in pre-order (ancestors like sticky-top header resolve before
        // sticky-left cells inside them).
        for (sid, old_off) in prev_offsets {
            let Some((sticky, inset, base, parent_id, pin_inset)) = self.nodes.get(&sid).map(|n| {
                (
                    n.layout_props.sticky,
                    n.layout_props.inset,
                    n.abs_rect,
                    n.parent,
                    n.grid_pin_inset,
                )
            }) else {
                continue;
            };
            if !sticky.is_sticky() {
                continue;
            }
            let cb = match parent_id {
                Some(pid) if pid == scroll_id => scroll_cb,
                Some(pid) => self
                    .nodes
                    .get(&pid)
                    .map_or(scroll_cb, SceneNode::content_rect),
                None => scroll_cb,
            };

            let resolve_inset =
                |lpa: taffy::style::LengthPercentageAuto, ref_len: f64, auto: f64| {
                    use taffy::MaybeResolve;
                    lpa.maybe_resolve(Some(ref_len as f32), |_, _| 0.0)
                        .map_or(auto, f64::from)
                };
            let inset_top = resolve_inset(inset[0], scroll_v.height(), 0.0);
            let inset_right = resolve_inset(inset[1], scroll_v.width(), pin_inset);
            let inset_bottom = resolve_inset(inset[2], scroll_v.height(), 0.0);
            let inset_left = resolve_inset(inset[3], scroll_v.width(), pin_inset);

            let mut sticky_dy = 0.0_f64;
            if sticky.top {
                let min_y = scroll_v.y0 + inset_top;
                let max_y = (cb.y1 - base.height()).max(base.y0);
                let target_y0 = base.y0.max(min_y).min(max_y);
                sticky_dy = target_y0 - base.y0;
            } else if sticky.bottom {
                let max_y1 = scroll_v.y1 - inset_bottom;
                let min_y1 = (cb.y0 + base.height()).min(base.y1);
                let target_y1 = base.y1.min(max_y1).max(min_y1);
                sticky_dy = target_y1 - base.y1;
            }

            let mut sticky_dx = 0.0_f64;
            if sticky.left {
                let min_x = scroll_v.x0 + inset_left;
                let max_x = (cb.x1 - base.width()).max(base.x0);
                let target_x0 = base.x0.max(min_x).min(max_x);
                sticky_dx = target_x0 - base.x0;
            } else if sticky.right {
                let max_x1 = scroll_v.x1 - inset_right;
                let min_x1 = (cb.x0 + base.width()).min(base.x1);
                let target_x1 = base.x1.min(max_x1).max(min_x1);
                sticky_dx = target_x1 - base.x1;
            }

            if sticky_dx != 0.0 || sticky_dy != 0.0 {
                self.offset_subtree_abs_only(sid, sticky_dx, sticky_dy);
            }
            if let Some(n) = self.nodes.get_mut(&sid) {
                n.sticky_offset = (sticky_dx, sticky_dy);
                n.is_stuck_top = sticky.top && sticky_dy > 0.5;
                n.is_stuck_bottom = sticky.bottom && sticky_dy < -0.5;
                n.is_stuck_left = sticky.left && sticky_dx > 0.5;
                n.is_stuck_right = sticky.right && sticky_dx < -0.5;
            }
            if (sticky_dx - old_off.0).abs() > 1e-6 || (sticky_dy - old_off.1).abs() > 1e-6 {
                self.refresh_affines_below(sid);
            }
            self.sticky_resolves += 1;
        }
    }

    fn refresh_text_caches(&mut self, node_id: NodeId) {
        let Some((kind, children, width, pad_h, text_props, text_content)) =
            self.nodes.get(&node_id).map(|n| {
                (
                    n.kind,
                    n.children.clone(),
                    n.abs_rect.width() as f32,
                    n.layout_props.pad.left + n.layout_props.pad.right,
                    n.text_props.clone(),
                    n.text_content.clone(),
                )
            })
        else {
            return;
        };

        match kind {
            NodeKind::Text => {
                let color = self
                    .nodes
                    .get(&node_id)
                    .map_or(text_props.color, SceneNode::effective_text_color);
                let avail_w = match text_props.wrap {
                    TextWrap::Wrap => width.max(0.0),
                    TextWrap::Ellipsis => (width - pad_h).max(0.0),
                    TextWrap::Nowrap => 0.0,
                };
                let cache_key = TextLayoutCacheKey {
                    avail_w_bits: avail_w.to_bits(),
                    color,
                    wrap: text_props.wrap,
                    font_rev: self.font_rev,
                };
                let cache_hit = self.nodes.get(&node_id).is_some_and(|n| {
                    n.cached_text_layout.is_some() && n.cached_text_layout_key == Some(cache_key)
                });
                if !cache_hit {
                    let (layout, display_text) = match text_props.wrap {
                        TextWrap::Ellipsis => build_ellipsis_text_layout(
                            &mut self.font_cx,
                            &mut self.layout_cx,
                            &text_content,
                            &text_props,
                            color,
                            avail_w,
                            1.0,
                        ),
                        TextWrap::Wrap => (
                            build_parley_text_layout(
                                &mut self.font_cx,
                                &mut self.layout_cx,
                                &text_content,
                                &text_props,
                                color,
                                (width > 0.0).then_some(width),
                                1.0,
                            ),
                            None,
                        ),
                        TextWrap::Nowrap => (
                            build_parley_text_layout(
                                &mut self.font_cx,
                                &mut self.layout_cx,
                                &text_content,
                                &text_props,
                                color,
                                None,
                                1.0,
                            ),
                            None,
                        ),
                    };
                    if let Some(node) = self.nodes.get_mut(&node_id) {
                        // Glyphs that overflow the box widen its damage bounds.
                        let before = node.damage_bounds();
                        node.cached_text_layout = Some(layout);
                        node.cached_text_layout_key = Some(cache_key);
                        node.cached_display_text = display_text;
                        let after = node.damage_bounds();
                        if after != before {
                            self.damage.mark_rect(before);
                            self.damage.mark_rect(after);
                        }
                    }
                }
                if text_props.wrap == TextWrap::Ellipsis
                    && let Some(rendered_w) = self.nodes.get(&node_id).and_then(|n| {
                        n.cached_display_text.as_ref()?;
                        let l = n.cached_text_layout.as_ref()?;
                        Some(l.full_width().max(l.width()).ceil())
                    })
                {
                    self.tighten_ellipsized_pill_parent(node_id, rendered_w);
                }
            }
            NodeKind::TextEdit => {
                let inner_w = self
                    .nodes
                    .get(&node_id)
                    .map_or(width, |n| {
                        let pad_h = n.layout_props.pad.left + n.layout_props.pad.right;
                        let gutter_w = node_gutter_width(n);
                        width - pad_h - gutter_w
                    })
                    .max(1.0);
                if let Some(node) = self.nodes.get_mut(&node_id)
                    && let Some(edit) = node.text_edit.as_mut()
                {
                    edit.set_layout_metrics(
                        Some(inner_w),
                        1.0,
                        &mut self.font_cx,
                        &mut self.layout_cx,
                    );
                }
            }
            _ => {}
        }

        for cid in children {
            self.refresh_text_caches(cid);
        }
    }

    /// When an ellipsized `prim-text` truncates inside an auto-width pill/badge
    /// `prim-box`, tighten the pill's horizontal box to hug the actual truncated
    /// text width (preserving symmetric pill padding and grandparent alignment).
    fn tighten_ellipsized_pill_parent(&mut self, text_id: NodeId, rendered_w: f32) {
        use taffy::style::JustifyContent;

        let Some((parent_id, text_pad_h, text_old_w)) = self.nodes.get(&text_id).and_then(|n| {
            let pid = n.parent?;
            Some((
                pid,
                n.layout_props.pad.left + n.layout_props.pad.right,
                n.abs_rect.width() as f32,
            ))
        }) else {
            return;
        };
        let Some((gp_id, p_pad_h, p_border_h, p_min_w, p_old_w)) =
            self.nodes.get(&parent_id).and_then(|p| {
                let is_auto_w =
                    p.layout_props.width.into_raw().tag() == taffy::CompactLength::AUTO_TAG;
                let has_pill_chrome = p.effective_fill().is_some()
                    || p.paint_props.border_width.left > 0.0
                    || p.paint_props.border_width.right > 0.0
                    || p.paint_props.radius > 0.0;
                if p.kind != NodeKind::Box
                    || p.children.len() != 1
                    || !is_auto_w
                    || p.layout_props.grow > 0.0
                    || p.layout_props.fill_width
                    || !has_pill_chrome
                {
                    return None;
                }
                let min_w = if p.layout_props.min_width.into_raw().tag()
                    == taffy::CompactLength::LENGTH_TAG
                {
                    p.layout_props.min_width.into_raw().value()
                } else {
                    0.0
                };
                Some((
                    p.parent,
                    p.layout_props.pad.left + p.layout_props.pad.right,
                    p.paint_props.border_width.left + p.paint_props.border_width.right,
                    min_w,
                    p.abs_rect.width() as f32,
                ))
            })
        else {
            return;
        };

        let tight_text_w = (rendered_w + text_pad_h).min(text_old_w);
        let tight_p_w = (tight_text_w + p_pad_h + p_border_h).max(p_min_w);
        if tight_p_w + 1.0 >= p_old_w {
            return;
        }
        let shrink = f64::from(p_old_w - tight_p_w);
        let gp_justify = gp_id
            .and_then(|id| self.nodes.get(&id))
            .map_or(JustifyContent::START, |gp| gp.layout_props.justify);
        let dx = match gp_justify {
            JustifyContent::CENTER => shrink * 0.5,
            JustifyContent::END | JustifyContent::FLEX_END => shrink,
            _ => 0.0,
        };

        if let Some(p) = self.nodes.get_mut(&parent_id) {
            let before = p.damage_bounds();
            p.local_rect = Rect::new(
                p.local_rect.x0 + dx,
                p.local_rect.y0,
                p.local_rect.x0 + dx + f64::from(tight_p_w),
                p.local_rect.y1,
            );
            p.abs_rect = Rect::new(
                p.abs_rect.x0 + dx,
                p.abs_rect.y0,
                p.abs_rect.x0 + dx + f64::from(tight_p_w),
                p.abs_rect.y1,
            );
            p.base_abs_rect = p.abs_rect;
            let after = p.damage_bounds();
            self.damage.mark_rect(before);
            self.damage.mark_rect(after);
        }
        if let Some(t) = self.nodes.get_mut(&text_id) {
            let before = t.damage_bounds();
            t.local_rect = Rect::new(
                t.local_rect.x0,
                t.local_rect.y0,
                t.local_rect.x0 + f64::from(tight_text_w),
                t.local_rect.y1,
            );
            t.abs_rect = Rect::new(
                t.abs_rect.x0 + dx,
                t.abs_rect.y0,
                t.abs_rect.x0 + dx + f64::from(tight_text_w),
                t.abs_rect.y1,
            );
            t.base_abs_rect = t.abs_rect;
            let after = t.damage_bounds();
            self.damage.mark_rect(before);
            self.damage.mark_rect(after);
        }
    }

    // -------------------------------------------------------------------------
    // Programmatic Scrolling (virtualized lists, trees, and grids)
    // -------------------------------------------------------------------------

    /// Current vertical viewport of a `prim-scroll` node as
    /// `(scroll_y, viewport_height)` in DIPs, or `None` if `scroll_node` is not
    /// a scroll container in this scene.
    #[must_use]
    pub fn visible_scroll_range(&self, scroll_node: NodeId) -> Option<(f64, f64)> {
        let node = self.nodes.get(&scroll_node)?;
        (node.kind == NodeKind::Scroll).then(|| (node.scroll_y, node.scrollport_rect().height()))
    }

    /// Current virtual viewport window `(emitted_start, emitted_count, total_rows)`
    /// for a virtual `prim-scroll` node, or `None` if not in virtual mode.
    #[must_use]
    pub fn virtual_window(&self, scroll_node: NodeId) -> Option<(u64, u64, u64)> {
        let node = self.nodes.get(&scroll_node)?;
        let vs = node.virtual_scroll.as_deref()?;
        Some((vs.emitted_start, vs.emitted_count, vs.total_rows))
    }

    /// Compute `(max_scroll_x, max_scroll_y)` in exact `f64` DIPs for a scroll node.
    #[must_use]
    pub(crate) fn scroll_max_offsets(node: &SceneNode) -> (f64, f64) {
        let view = node.scrollport_rect();
        let eff_view_w = view.width();
        let eff_view_h = view.height();
        let max_x = (node.content_w - eff_view_w).max(0.0);
        let max_y = if let Some(vs) = node.virtual_scroll.as_deref() {
            let virtual_body_h = (vs.total_rows as f64) * vs.row_height.max(1.0);
            (virtual_body_h - vs.body_view_h).max(0.0)
        } else {
            (node.content_h - eff_view_h).max(0.0)
        };
        (max_x, max_y)
    }

    /// Compute built-in Fluent 2 scrollbar geometry for `node` along `axis`.
    #[must_use]
    pub(crate) fn scrollbar_geom(node: &SceneNode, axis: ScrollbarAxis) -> Option<ScrollbarGeom> {
        if node.kind != NodeKind::Scroll
            || node.scroll_props.scrollbar_mode == ScrollbarMode::Hidden
        {
            return None;
        }
        let (max_x, max_y) = Self::scroll_max_offsets(node);
        let has_v =
            matches!(node.scroll_props.axis, ScrollAxis::Y | ScrollAxis::Both) && max_y > 0.5;
        let has_h =
            matches!(node.scroll_props.axis, ScrollAxis::X | ScrollAxis::Both) && max_x > 0.5;
        let corner = if has_v && has_h {
            SCROLLBAR_GUTTER_DIP
        } else {
            0.0
        };
        let r = node.content_rect();
        match axis {
            ScrollbarAxis::Vertical => {
                if !has_v || r.height() <= 0.0 || r.width() <= 0.0 {
                    return None;
                }
                let (top_chrome_h, bottom_chrome_h) = node.virtual_scroll.as_deref().map_or(
                    (node.sticky_top_chrome_h, node.sticky_bottom_chrome_h),
                    |vs| (vs.top_chrome_h, vs.bottom_chrome_h),
                );
                let track_y0 = r.y0 + top_chrome_h;
                let track_len = (r.height() - corner - top_chrome_h - bottom_chrome_h).max(0.0);
                if track_len <= 0.0 {
                    return None;
                }
                let view_len = node
                    .virtual_scroll
                    .as_deref()
                    .map_or((r.height() - top_chrome_h - bottom_chrome_h).max(1.0), |vs| {
                        vs.body_view_h.max(1.0)
                    });
                let content_len = node
                    .virtual_scroll
                    .as_deref()
                    .map_or((node.content_h - top_chrome_h - bottom_chrome_h).max(view_len), |vs| {
                        (vs.total_rows as f64) * vs.row_height.max(1.0)
                    })
                    .max(view_len);
                let thumb_len = ((view_len / content_len) * track_len)
                    .clamp(SCROLLBAR_MIN_THUMB_DIP.min(track_len), track_len);
                let travel = (track_len - thumb_len).max(0.0);
                let frac = if max_y > 0.0 {
                    (node.scroll_y / max_y).clamp(0.0, 1.0)
                } else {
                    0.0
                };
                let thumb_pos = frac * travel;
                let x0 = (r.x1 - SCROLLBAR_GUTTER_DIP).max(r.x0);
                let track_rect = Rect::new(x0, track_y0, r.x1, track_y0 + track_len);
                let thumb_rect = Rect::new(
                    x0,
                    track_y0 + thumb_pos,
                    r.x1,
                    track_y0 + thumb_pos + thumb_len,
                );
                Some(ScrollbarGeom {
                    track_rect,
                    thumb_rect,
                    track_travel: travel,
                    max_scroll: max_y,
                    page_size: view_len,
                })
            }
            ScrollbarAxis::Horizontal => {
                if !has_h || r.height() <= 0.0 || r.width() <= 0.0 {
                    return None;
                }
                let track_len = (r.width() - corner).max(0.0);
                if track_len <= 0.0 {
                    return None;
                }
                let view_len = r.width();
                let content_len = node.content_w.max(view_len);
                let thumb_len = ((view_len / content_len) * track_len)
                    .clamp(SCROLLBAR_MIN_THUMB_DIP.min(track_len), track_len);
                let travel = (track_len - thumb_len).max(0.0);
                let frac = if max_x > 0.0 {
                    (node.scroll_x / max_x).clamp(0.0, 1.0)
                } else {
                    0.0
                };
                let thumb_pos = frac * travel;
                let y0 = (r.y1 - SCROLLBAR_GUTTER_DIP).max(r.y0);
                let track_rect = Rect::new(r.x0, y0, r.x0 + track_len, r.y1);
                let thumb_rect =
                    Rect::new(r.x0 + thumb_pos, y0, r.x0 + thumb_pos + thumb_len, r.y1);
                Some(ScrollbarGeom {
                    track_rect,
                    thumb_rect,
                    track_travel: travel,
                    max_scroll: max_x,
                    page_size: view_len,
                })
            }
        }
    }

    /// Scroll a `prim-scroll` node to exact `f64` offset `(x, y)` DIPs, clamped to
    /// `0..=content - viewport` along each axis its `scroll-axis` allows (the
    /// other axis keeps its offset). Emits `SceneEvent::Scroll` when the offset
    /// changes (and `SceneEvent::ViewportWindow` for virtual viewports iff
    /// hysteresis triggers). Called before the next `layout`, the request is
    /// clamped and reported once that layout has measured the content.
    pub fn scroll_to(&mut self, scroll_node: NodeId, x: f64, y: f64) {
        let layout_stale = self.layout_dirty;
        let Some(node) = self.nodes.get_mut(&scroll_node) else {
            return;
        };
        if node.kind != NodeKind::Scroll || !x.is_finite() || !y.is_finite() {
            return;
        }
        let (allow_x, allow_y) = match node.scroll_props.axis {
            ScrollAxis::Y => (false, true),
            ScrollAxis::X => (true, false),
            ScrollAxis::Both => (true, true),
        };
        let (max_x, max_y) = if layout_stale {
            (f64::INFINITY, f64::INFINITY)
        } else {
            Self::scroll_max_offsets(node)
        };
        let next_x = if allow_x {
            x.clamp(0.0, max_x)
        } else {
            node.scroll_x
        };
        let next_y = if allow_y {
            y.clamp(0.0, max_y)
        } else {
            node.scroll_y
        };
        if (next_x - node.scroll_x).abs() <= 1e-9 && (next_y - node.scroll_y).abs() <= 1e-9 {
            return;
        }
        let dx = next_x - node.scroll_x;
        let dy = next_y - node.scroll_y;
        let is_virtual = node.virtual_scroll.is_some();
        node.scroll_x = next_x;
        node.scroll_y = next_y;
        if layout_stale {
            // `layout` clamps the offset and positions the children.
            if !self.pending_scroll_events.contains(&scroll_node) {
                self.pending_scroll_events.push(scroll_node);
            }
            self.damage.mark_full();
            return;
        }
        let bounds = node.damage_bounds();
        let children = node.children.clone();
        for cid in children {
            self.offset_subtree_rects(cid, -dx, -dy);
            self.refresh_affines_below(cid);
        }
        self.resolve_sticky_for_scroll(scroll_node);
        self.damage.mark_rect(bounds);
        if is_virtual {
            self.maybe_emit_viewport_window(scroll_node);
        } else {
            self.push_scroll_event(scroll_node);
        }
    }

    /// Programmatically scroll a virtual `prim-scroll` to logical row `index`.
    pub fn scroll_to_index(
        &mut self,
        scroll_node: NodeId,
        index: u64,
        align: ScrollAlign,
        behavior: ScrollBehavior,
    ) {
        let Some((cur_x, cur_y, target_y)) = self.nodes.get(&scroll_node).and_then(|n| {
            if n.kind != NodeKind::Scroll {
                return None;
            }
            let vs = n.virtual_scroll.as_deref()?;
            if vs.total_rows == 0 {
                return Some((n.scroll_x, n.scroll_y, 0.0));
            }
            let row_h = vs.row_height.max(1.0);
            let clamped_idx = index.min(vs.total_rows - 1);
            let row_top = (clamped_idx as f64) * row_h;
            let row_bot = row_top + row_h;
            let body_view_h = vs.body_view_h;
            let raw_y = match align {
                ScrollAlign::Start => row_top,
                ScrollAlign::Center => row_top - (body_view_h - row_h) * 0.5,
                ScrollAlign::End => row_bot - body_view_h,
                ScrollAlign::Nearest => {
                    if row_top < n.scroll_y {
                        row_top
                    } else if row_bot > n.scroll_y + body_view_h {
                        row_bot - body_view_h
                    } else {
                        n.scroll_y
                    }
                }
            };
            let (_, max_y) = Self::scroll_max_offsets(n);
            Some((n.scroll_x, n.scroll_y, raw_y.clamp(0.0, max_y)))
        }) else {
            return;
        };

        self.start_or_jump_scroll(scroll_node, cur_x, target_y, behavior, (cur_x, cur_y));
    }

    /// Programmatically scroll a `prim-scroll` to exact `f64` offsets.
    pub fn scroll_to_offset(
        &mut self,
        scroll_node: NodeId,
        x: Option<f64>,
        y: Option<f64>,
        behavior: ScrollBehavior,
    ) {
        let Some((cur_x, cur_y, target_x, target_y)) = self.nodes.get(&scroll_node).and_then(|n| {
            if n.kind != NodeKind::Scroll {
                return None;
            }
            let (max_x, max_y) = Self::scroll_max_offsets(n);
            let tx = x
                .filter(|v| v.is_finite())
                .map_or(n.scroll_x, |v| v.clamp(0.0, max_x));
            let ty = y
                .filter(|v| v.is_finite())
                .map_or(n.scroll_y, |v| v.clamp(0.0, max_y));
            Some((n.scroll_x, n.scroll_y, tx, ty))
        }) else {
            return;
        };
        self.start_or_jump_scroll(scroll_node, target_x, target_y, behavior, (cur_x, cur_y));
    }

    /// Programmatically scroll a `prim-scroll` by `(dx, dy)` DIPs.
    pub fn scroll_by_delta(
        &mut self,
        scroll_node: NodeId,
        dx: f64,
        dy: f64,
        behavior: ScrollBehavior,
    ) {
        if !dx.is_finite() || !dy.is_finite() {
            return;
        }
        let Some((cur_x, cur_y, max_x, max_y)) = self.nodes.get(&scroll_node).and_then(|n| {
            if n.kind != NodeKind::Scroll {
                return None;
            }
            let (mx, my) = Self::scroll_max_offsets(n);
            Some((n.scroll_x, n.scroll_y, mx, my))
        }) else {
            return;
        };
        let target_x = (cur_x + dx).clamp(0.0, max_x);
        let target_y = (cur_y + dy).clamp(0.0, max_y);
        self.start_or_jump_scroll(scroll_node, target_x, target_y, behavior, (cur_x, cur_y));
    }

    fn start_or_jump_scroll(
        &mut self,
        scroll_node: NodeId,
        target_x: f64,
        target_y: f64,
        behavior: ScrollBehavior,
        current: (f64, f64),
    ) {
        self.smooth_scrolls.retain(|a| a.node != scroll_node);
        if behavior == ScrollBehavior::Instant || self.reduced_motion || self.layout_dirty {
            self.scroll_to(scroll_node, target_x, target_y);
        } else if (target_x - current.0).abs() > 1e-6 || (target_y - current.1).abs() > 1e-6 {
            self.smooth_scrolls.push(SmoothScrollAnim {
                node: scroll_node,
                start_x: current.0,
                start_y: current.1,
                target_x,
                target_y,
                start_ms: self.now_ms,
                duration_ms: SMOOTH_SCROLL_DURATION_MS,
            });
        }
    }

    fn step_smooth_scrolls(&mut self, now_ms: u64) -> bool {
        if self.smooth_scrolls.is_empty() {
            return false;
        }
        let anims = std::mem::take(&mut self.smooth_scrolls);
        let mut remaining = Vec::new();
        for anim in anims {
            if !self.is_live_in_tree(anim.node) {
                continue;
            }
            let elapsed = now_ms.saturating_sub(anim.start_ms);
            if elapsed >= anim.duration_ms || anim.duration_ms == 0 {
                self.scroll_to(anim.node, anim.target_x, anim.target_y);
            } else {
                let u = (elapsed as f64) / (anim.duration_ms as f64);
                let eased = 1.0 - (1.0 - u).powi(3);
                let x = anim.start_x + (anim.target_x - anim.start_x) * eased;
                let y = anim.start_y + (anim.target_y - anim.start_y) * eased;
                self.scroll_to(anim.node, x, y);
                remaining.push(anim);
            }
        }
        self.smooth_scrolls = remaining;
        !self.smooth_scrolls.is_empty()
    }

    fn flush_pending_scroll_events(&mut self) {
        for id in std::mem::take(&mut self.pending_scroll_events) {
            let is_virtual = self
                .nodes
                .get(&id)
                .is_some_and(|n| n.virtual_scroll.is_some());
            if is_virtual {
                self.maybe_emit_viewport_window(id);
            } else {
                self.push_scroll_event(id);
            }
        }
    }

    fn push_scroll_event(&mut self, scroll_node: NodeId) {
        let Some(node) = self.nodes.get(&scroll_node) else {
            return;
        };
        if node.kind != NodeKind::Scroll {
            return;
        }
        self.events.push(SceneEvent::Scroll {
            node: scroll_node,
            x: node.scroll_x,
            y: node.scroll_y,
            view_w: node.abs_rect.width(),
            view_h: node.abs_rect.height(),
            content_w: node.content_w,
            content_h: node.content_h,
        });
    }

    // -------------------------------------------------------------------------
    // Hit Testing (`kurbo`)
    // -------------------------------------------------------------------------

    /// Hit-test a logical DIP point `(x_dip, y_dip)` against the committed tree.
    ///
    /// Returns the front-most (deepest, highest sticky rank, last-child) node
    /// containing the point, respecting `clip`, `prim-scroll` viewport clipping,
    /// `scale`, `radius`, `layout-sticky` stacking rank (`3 -> 2 -> 1 -> 0`),
    /// and `ShapeKind::Circle`.
    #[must_use]
    pub fn hit_test(&self, x_dip: f32, y_dip: f32) -> Option<NodeId> {
        let root = self.root?;
        let pt = Point::new(f64::from(x_dip), f64::from(y_dip));
        self.hit_test_node(root, pt)
    }

    fn hit_test_node(&self, node_id: NodeId, pt: Point) -> Option<NodeId> {
        let node = self.nodes.get(&node_id)?;
        let local_pt = untransform_point(pt, node.local_affine())?;
        let inside_box = point_in_node_bounds(node, local_pt);
        let clips = node.paint_props.clip || node.kind == NodeKind::Scroll;
        if clips && !inside_box {
            return None;
        }
        if node.kind == NodeKind::Canvas {
            // Marks are picked separately (`pick_mark`); the canvas itself is
            // the hit node.
            return (inside_box && node.input_props.pick != PickMode::None).then_some(node_id);
        }
        if let Some(hit) =
            self.hit_test_children(node, local_pt, |id| self.hit_test_node(id, local_pt))
        {
            return Some(hit);
        }
        point_hits_node(node, local_pt, inside_box).then_some(node_id)
    }

    // Follow paint_subtree in reverse for both pointer and drop targets.
    fn hit_test_children(
        &self,
        node: &SceneNode,
        pt: Point,
        mut hit: impl FnMut(NodeId) -> Option<NodeId>,
    ) -> Option<NodeId> {
        if node.kind == NodeKind::Scroll && node.scrollport_clip().winding(pt) == 0 {
            return None;
        }
        if !node.has_sticky_children {
            return node.children.iter().rev().copied().find_map(hit);
        }
        let first_rank = if node.virtual_body_rect().is_some_and(|r| !r.contains(pt)) {
            2
        } else {
            0
        };
        for rank in (first_rank..=3u8).rev() {
            for &id in node.children.iter().rev() {
                let child_rank = self
                    .nodes
                    .get(&id)
                    .map_or(0, |c| c.layout_props.sticky.paint_rank());
                if child_rank == rank
                    && let Some(target) = hit(id)
                {
                    return Some(target);
                }
            }
        }
        None
    }

    // -------------------------------------------------------------------------
    // Focus & Tab Traversal
    // -------------------------------------------------------------------------

    /// Set keyboard focus to `target` (or clear focus if `None`).
    ///
    /// Returns `true` if focus was accepted (or cleared). Rejects non-live or
    /// non-focus-eligible targets.
    pub fn set_focus(&mut self, target: Option<NodeId>) -> bool {
        if let Some(id) = target {
            let eligible = self.is_live_in_tree(id)
                && self
                    .nodes
                    .get(&id)
                    .is_some_and(SceneNode::is_focus_eligible);
            if !eligible {
                return false;
            }
        }
        if self.focused == target {
            return true;
        }
        if self.mark_focus.is_some_and(|m| Some(m.canvas) != target) {
            self.set_mark_focus(None);
        }
        let old_focused = self.focused;
        if let Some(old) = old_focused {
            if let Some(old_node) = self.nodes.get(&old) {
                self.damage.mark_rect(old_node.damage_bounds());
            }
            self.events.push(SceneEvent::FocusChange {
                node: old,
                focused: false,
            });
        }
        self.focused = target;
        if let Some(new) = target {
            if let Some(new_node) = self.nodes.get(&new) {
                self.damage.mark_rect(new_node.damage_bounds());
            }
            self.events.push(SceneEvent::FocusChange {
                node: new,
                focused: true,
            });
        }
        self.sync_interactive_states(None, None, old_focused);
        true
    }

    /// Collect all live focus-eligible nodes in pre-order DFS traversal order.
    #[must_use]
    pub fn focusable_order(&self) -> Vec<NodeId> {
        let mut out = Vec::new();
        if let Some(root) = self.root {
            self.collect_focusable(root, &mut out);
        }
        out
    }

    fn collect_focusable(&self, node_id: NodeId, out: &mut Vec<NodeId>) {
        let Some(node) = self.nodes.get(&node_id) else {
            return;
        };
        if node.is_radio_group || node.a11y.role == Some(A11yRole::RadioGroup) {
            if !node.is_enabled() {
                return;
            }
            if node.is_focus_eligible() {
                out.push(node_id);
            }
            let mut radios = Vec::new();
            let mut other = Vec::new();
            for &cid in &node.children {
                self.collect_radio_group_members(cid, &mut radios, &mut other);
            }
            // Roving tabindex: a radio group contributes a single Tab stop:
            // the currently focused radio (if inside this group so Tab/Shift+Tab
            // cleanly exits), else the checked/selected enabled radio, else the
            // first enabled radio.
            if let Some(tab_stop) = self
                .focused
                .filter(|f| radios.contains(f))
                .or_else(|| {
                    radios.iter().copied().find(|&r| {
                        self.nodes.get(&r).is_some_and(|n| {
                            n.a11y.checked == Some(A11yChecked::True)
                                || n.a11y.selected == Some(true)
                        })
                    })
                })
                .or_else(|| radios.first().copied())
            {
                out.push(tab_stop);
            }
            out.extend(other);
            return;
        }
        if node.is_focus_eligible() {
            out.push(node_id);
        }
        for &cid in &node.children {
            self.collect_focusable(cid, out);
        }
    }

    fn collect_radio_group_members(
        &self,
        node_id: NodeId,
        radios: &mut Vec<NodeId>,
        other: &mut Vec<NodeId>,
    ) {
        let Some(node) = self.nodes.get(&node_id) else {
            return;
        };
        if !node.is_enabled() {
            return;
        }
        if node.a11y.role == Some(A11yRole::Radio) {
            if node.is_focus_eligible() {
                radios.push(node_id);
            }
            return;
        }
        if node.is_focus_eligible() {
            other.push(node_id);
        }
        for &cid in &node.children {
            self.collect_radio_group_members(cid, radios, other);
        }
    }

    /// Advance focus to the next focusable node (`Tab`).
    pub fn focus_next(&mut self) -> Option<NodeId> {
        let order = self.focusable_order();
        if order.is_empty() {
            self.set_focus(None);
            return None;
        }
        let next = match self
            .focused
            .and_then(|f| order.iter().position(|&id| id == f))
        {
            Some(idx) => order[(idx + 1) % order.len()],
            None => order[0],
        };
        self.set_focus(Some(next));
        Some(next)
    }

    /// Move focus to the previous focusable node (`Shift+Tab`).
    pub fn focus_prev(&mut self) -> Option<NodeId> {
        let order = self.focusable_order();
        if order.is_empty() {
            self.set_focus(None);
            return None;
        }
        let prev = match self
            .focused
            .and_then(|f| order.iter().position(|&id| id == f))
        {
            Some(idx) => order[(idx + order.len() - 1) % order.len()],
            None => order[order.len() - 1],
        };
        self.set_focus(Some(prev));
        Some(prev)
    }

    // -------------------------------------------------------------------------
    // Pointer Input, Capture & LatestMove Coalescing
    // -------------------------------------------------------------------------

    /// Dispatch a pointer press at logical DIP coordinates `(x_dip, y_dip)`.
    pub fn pointer_down(&mut self, x_dip: f32, y_dip: f32, button: PointerButton) {
        if !self.input_open() {
            return;
        }
        // Gesture boundary: flush any pending coalesced move first.
        self.flush_pending_move();
        // Cancel any prior active capture cleanly before starting a new press.
        if self.captured.is_some() || !matches!(self.drag_state, DragState::Idle) {
            self.cancel_capture();
        }
        self.scrollbar_drag = None;

        let Some(hit) = self.hit_test(x_dip, y_dip) else {
            let old_pressed = self.pressed.take();
            if old_pressed.is_some() {
                self.sync_interactive_states(None, old_pressed, None);
            }
            return;
        };

        // Built-in Fluent 2 scrollbar thumb drag & track paging take priority
        // over inner content when clicking inside the 12 DIP scrollbar lane of
        // the nearest scrollable ancestor.
        if button == PointerButton::Primary
            && self.try_scrollbar_pointer_down(hit, Point::new(f64::from(x_dip), f64::from(y_dip)))
        {
            return;
        }

        // Focus nearest focus-eligible ancestor on primary press.
        if button == PointerButton::Primary
            && let Some(focus_target) = self.find_ancestor(hit, SceneNode::is_focus_eligible)
        {
            self.set_focus(Some(focus_target));
            if let Some(node) = self.nodes.get_mut(&focus_target)
                && node.kind == NodeKind::TextEdit
            {
                let gutter_w = node_gutter_width(node);
                let local_x =
                    x_dip - node.abs_rect.x0 as f32 - node.layout_props.pad.left - gutter_w;
                let local_y = y_dip - node.abs_rect.y0 as f32 - node.layout_props.pad.top;
                if let Some(edit) = node.text_edit.as_mut() {
                    edit.move_to_point(
                        local_x,
                        local_y,
                        false,
                        &mut self.font_cx,
                        &mut self.layout_cx,
                    );
                    if let Some((anchor, focus)) = edit.take_selection_change() {
                        self.events.push(SceneEvent::SelectionChange {
                            node: focus_target,
                            anchor,
                            focus,
                        });
                    }
                }
                let bounds = node.damage_bounds();
                self.damage.mark_rect(bounds);
            }
        }

        // Acquire capture on nearest enabled ancestor with `CapturePolicy::OnPress`.
        let capture_target = if button == PointerButton::Primary {
            self.find_ancestor(hit, |n| {
                n.is_enabled() && n.input_props.capture_pointer == CapturePolicy::OnPress
            })
        } else {
            None
        };

        // Arm pending in-scene drag if an enabled ancestor declares `drag-source`
        // and no closer descendant owns `CapturePolicy::OnPress` (e.g. column resize gripper).
        if button == PointerButton::Primary
            && let Some(drag_source) = self.find_ancestor(hit, |n| {
                !n.is_effectively_disabled() && n.drag_props.source.is_some()
            })
        {
            let shadowed_by_capture = capture_target
                .is_some_and(|cap| cap != drag_source && self.is_ancestor_of(drag_source, cap));
            if !shadowed_by_capture
                && let Some(src) = self.nodes.get(&drag_source)
                && let Some(source_key) = src.drag_props.source.clone()
            {
                let start_pt = Point::new(f64::from(x_dip), f64::from(y_dip));
                self.drag_state = DragState::Pending {
                    source_node: drag_source,
                    source_key,
                    channel: src.drag_props.channel.clone(),
                    threshold: src.drag_props.threshold,
                    axis: src.drag_props.axis,
                    ghost: src.drag_props.ghost.clone(),
                    start_pt,
                    grab_offset: start_pt - src.abs_rect.origin(),
                };
            }
        }

        let target = capture_target.unwrap_or(hit);
        if !self.nodes.get(&target).is_some_and(SceneNode::is_enabled) {
            let old_pressed = self.pressed.take();
            if old_pressed.is_some() {
                self.sync_interactive_states(None, old_pressed, None);
            }
            return;
        }

        if let Some(cap) = capture_target {
            self.captured = Some(cap);
        }
        if button == PointerButton::Primary {
            let old_pressed = self.pressed.replace(target);
            if old_pressed != self.pressed {
                self.sync_interactive_states(None, old_pressed, None);
            }
        }

        let (x_frac, y_frac) = self.normalized_coords(target, x_dip, y_dip);
        self.events.push(SceneEvent::PointerDown {
            node: target,
            x_frac,
            y_frac,
            x_dip,
            y_dip,
            button,
        });
        // Check whether this primary press initiates a canvas brush or lasso
        // selection gesture (`Alt+drag` lasso, `Shift+drag` brush, or explicit
        // `drag:brush-*` / `drag:lasso`) before normal mark-press / pan.
        let mut started_selection = false;
        if button == PointerButton::Primary
            && let Some(canvas) = self.find_ancestor(hit, |n| n.kind == NodeKind::Canvas)
        {
            started_selection = self.try_begin_selection_drag(canvas, x_dip, y_dip);
        }

        if !started_selection {
            // Re-picked at the press itself, never taken from hover state.
            self.mark_press = self.pick_mark(hit, x_dip, y_dip).map(|mark| {
                self.events
                    .push(self.mark_event(MarkEventKind::Press, &mark, button));
                (mark, button)
            });
            // A primary press on a pannable canvas's background (or on a mark
            // that does not pick) starts a drag pan when `drag == DragMode::Pan`.
            if button == PointerButton::Primary
                && self.mark_press.is_none()
                && let Some(canvas) = self.find_ancestor(hit, |n| n.kind == NodeKind::Canvas)
                && self.nodes.get(&canvas).is_some_and(|n| {
                    n.is_enabled()
                        && n.canvas_props.interaction.pan
                        && n.canvas_props.interaction.drag == DragMode::Pan
                })
            {
                if self.captured.is_none() {
                    self.captured = Some(canvas);
                }
                self.pan_drag = Some((canvas, Point::new(f64::from(x_dip), f64::from(y_dip))));
                self.pan_drag_step(ViewportPhase::Begin, x_dip, y_dip);
            }
        }
    }

    /// Dispatch a pointer move at logical DIP coordinates `(x_dip, y_dip)`.
    ///
    /// Consecutive moves for the same target coalesce via `LatestMove` until
    /// `drain_events` or a non-move gesture boundary flushes them.
    pub fn pointer_move(&mut self, x_dip: f32, y_dip: f32, button: PointerButton) {
        if !self.input_open() {
            return;
        }
        let pt = Point::new(f64::from(x_dip), f64::from(y_dip));
        if let Some(drag) = self.scrollbar_drag {
            if !self.is_live_in_tree(drag.node) {
                self.scrollbar_drag = None;
            } else {
                let cur_ptr = match drag.axis {
                    ScrollbarAxis::Vertical => pt.y,
                    ScrollbarAxis::Horizontal => pt.x,
                };
                let d_px = cur_ptr - drag.start_pointer;
                let next_offset = if drag.track_travel > 0.0 {
                    (drag.start_scroll + (d_px / drag.track_travel) * drag.max_scroll)
                        .clamp(0.0, drag.max_scroll)
                } else {
                    drag.start_scroll
                };
                if let Some((cur_x, cur_y)) =
                    self.nodes.get(&drag.node).map(|n| (n.scroll_x, n.scroll_y))
                {
                    match drag.axis {
                        ScrollbarAxis::Vertical => self.scroll_to(drag.node, cur_x, next_offset),
                        ScrollbarAxis::Horizontal => self.scroll_to(drag.node, next_offset, cur_y),
                    }
                }
                return;
            }
        }

        if self.handle_drag_pointer_move(pt) {
            return;
        }

        if self.selection_drag.is_some() {
            self.selection_drag_move(x_dip, y_dip);
            return;
        }
        if self.pan_drag.is_some() {
            self.pan_drag_step(ViewportPhase::Update, x_dip, y_dip);
        }
        let hit = self.hit_test(x_dip, y_dip);
        self.update_scrollbar_hover(hit, pt);
        self.update_hover(hit);
        let mark = hit.and_then(|h| self.pick_mark(h, x_dip, y_dip));
        self.set_mark_hover(mark);

        let target = if let Some(cap) = self.captured {
            if self.is_capture_eligible(cap) {
                Some(cap)
            } else {
                self.cancel_capture();
                hit
            }
        } else {
            hit
        };

        let Some(target) = target else {
            return;
        };
        if !self.nodes.get(&target).is_some_and(SceneNode::is_enabled) {
            return;
        }

        // Drag-select inside a focused text-edit while primary button is down.
        if button == PointerButton::Primary
            && self.focused == Some(target)
            && let Some(node) = self.nodes.get_mut(&target)
            && node.kind == NodeKind::TextEdit
        {
            let gutter_w = node_gutter_width(node);
            let local_x = x_dip - node.abs_rect.x0 as f32 - node.layout_props.pad.left - gutter_w;
            let local_y = y_dip - node.abs_rect.y0 as f32 - node.layout_props.pad.top;
            if let Some(edit) = node.text_edit.as_mut() {
                edit.move_to_point(
                    local_x,
                    local_y,
                    true,
                    &mut self.font_cx,
                    &mut self.layout_cx,
                );
                if let Some((anchor, focus)) = edit.take_selection_change() {
                    self.events.push(SceneEvent::SelectionChange {
                        node: target,
                        anchor,
                        focus,
                    });
                }
            }
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
        }

        let (x_frac, y_frac) = self.normalized_coords(target, x_dip, y_dip);
        if let Some(existing) = self.pending_move.as_ref()
            && existing.node != target
        {
            self.flush_pending_move();
        }
        self.pending_move = Some(PendingMove {
            node: target,
            x_frac,
            y_frac,
            x_dip,
            y_dip,
            button,
        });
    }

    /// Dispatch a pointer release at logical DIP coordinates `(x_dip, y_dip)`.
    pub fn pointer_up(&mut self, x_dip: f32, y_dip: f32, button: PointerButton) {
        if !self.input_open() {
            return;
        }
        if let Some(drag) = self.scrollbar_drag.take() {
            if let Some(node) = self.nodes.get(&drag.node) {
                self.damage.mark_rect(node.damage_bounds());
            }
            return;
        }
        let pt = Point::new(f64::from(x_dip), f64::from(y_dip));
        if self.handle_drag_pointer_up(pt, button) {
            return;
        }
        // Flush any coalesced move BEFORE terminal PointerUp so order is strictly preserved.
        self.flush_pending_move();
        if button == PointerButton::Primary && self.selection_drag.is_some() {
            self.selection_drag_finish(x_dip, y_dip, false);
        }
        if button == PointerButton::Primary && self.pan_drag.is_some() {
            self.pan_drag_step(ViewportPhase::End, x_dip, y_dip);
        }

        let hit = self.hit_test(x_dip, y_dip);
        let was_captured = self.captured.take();
        let was_pressed = self.pressed.take();
        if was_pressed.is_some() {
            self.sync_interactive_states(None, was_pressed, None);
        }
        let pressed_mark = self.mark_press.take();
        let released_mark = hit.and_then(|h| self.pick_mark(h, x_dip, y_dip));

        let target = was_captured.or(hit);
        if let Some(target) = target
            && self.is_live_in_tree(target)
            && self.nodes.get(&target).is_some_and(SceneNode::is_enabled)
        {
            let (x_frac, y_frac) = self.normalized_coords(target, x_dip, y_dip);
            self.events.push(SceneEvent::PointerUp {
                node: target,
                x_frac,
                y_frac,
                x_dip,
                y_dip,
                button,
            });

            if button == PointerButton::Primary
                && let (Some(pressed_id), Some(hit_id)) = (was_pressed, hit)
            {
                let same_or_child = pressed_id == hit_id || self.is_ancestor_of(pressed_id, hit_id);
                if same_or_child
                    && self.is_live_in_tree(pressed_id)
                    && self
                        .nodes
                        .get(&pressed_id)
                        .is_some_and(SceneNode::is_enabled)
                {
                    self.events.push(SceneEvent::Click { node: pressed_id });
                }
            }
        }
        // A mark is clicked when the release lands on the pressed mark.
        if let (Some((pressed, pressed_button)), Some(released)) = (pressed_mark, released_mark)
            && pressed_button == button
            && pressed.same_mark(&released)
        {
            let kind = match button {
                PointerButton::Primary => Some(MarkEventKind::Click),
                PointerButton::Secondary => Some(MarkEventKind::Context),
                PointerButton::Middle | PointerButton::None => None,
            };
            if let Some(kind) = kind {
                self.events.push(self.mark_event(kind, &released, button));
            }
        }
    }

    /// Cancel any active pointer capture (e.g. `WM_CAPTURECHANGED`, deactivation,
    /// modal open, or node removal/disable).
    ///
    /// Emits `SceneEvent::PointerCancel` at most once per captured press.
    pub fn cancel_capture(&mut self) {
        self.flush_pending_move();
        if let Some(drag) = self.scrollbar_drag.take()
            && let Some(node) = self.nodes.get(&drag.node)
        {
            self.damage.mark_rect(node.damage_bounds());
        }
        self.cancel_drag();
        if self.selection_drag.is_some() {
            self.selection_drag_finish(0.0, 0.0, true);
        }
        if let Some((_, last)) = self.pan_drag {
            self.pan_drag_step(ViewportPhase::Cancel, last.x as f32, last.y as f32);
        }
        let old_pressed = self.pressed.take();
        if old_pressed.is_some() {
            self.sync_interactive_states(None, old_pressed, None);
        }
        if let Some(cap) = self.captured.take() {
            self.events.push(SceneEvent::PointerCancel { node: cap });
        }
    }

    /// Clear hover when the pointer leaves the window client area.
    pub fn pointer_leave(&mut self) {
        if let Some((sid, _)) = self.scrollbar_hover.take()
            && let Some(node) = self.nodes.get(&sid)
        {
            self.damage.mark_rect(node.damage_bounds());
        }
        self.update_hover(None);
        self.set_mark_hover(None);
    }

    // -------------------------------------------------------------------------
    // Built-In Scrollbar Interaction & In-Scene Drag-and-Drop Helpers
    // -------------------------------------------------------------------------

    fn find_scrollbar_hit(
        &self,
        hit: NodeId,
        pt: Point,
    ) -> Option<(NodeId, ScrollbarAxis, ScrollbarGeom)> {
        let mut cur = Some(hit);
        let mut depth = 0usize;
        while let Some(nid) = cur {
            let node = self.nodes.get(&nid)?;
            if node.kind == NodeKind::Scroll && node.is_enabled() {
                if let Some(geom) = Self::scrollbar_geom(node, ScrollbarAxis::Vertical)
                    && geom.track_rect.contains(pt)
                {
                    return Some((nid, ScrollbarAxis::Vertical, geom));
                }
                if let Some(geom) = Self::scrollbar_geom(node, ScrollbarAxis::Horizontal)
                    && geom.track_rect.contains(pt)
                {
                    return Some((nid, ScrollbarAxis::Horizontal, geom));
                }
            }
            depth += 1;
            if depth > self.nodes.len() {
                break;
            }
            cur = node.parent;
        }
        None
    }

    fn try_scrollbar_pointer_down(&mut self, hit: NodeId, pt: Point) -> bool {
        let Some((scroll_id, axis, geom)) = self.find_scrollbar_hit(hit, pt) else {
            return false;
        };
        let Some((cur_x, cur_y, bounds)) = self
            .nodes
            .get(&scroll_id)
            .map(|n| (n.scroll_x, n.scroll_y, n.damage_bounds()))
        else {
            return false;
        };
        if geom.thumb_rect.contains(pt) {
            let (start_pointer, start_scroll) = match axis {
                ScrollbarAxis::Vertical => (pt.y, cur_y),
                ScrollbarAxis::Horizontal => (pt.x, cur_x),
            };
            self.scrollbar_drag = Some(ScrollbarDrag {
                node: scroll_id,
                axis,
                start_pointer,
                start_scroll,
                track_travel: geom.track_travel,
                max_scroll: geom.max_scroll,
            });
            self.damage.mark_rect(bounds);
        } else {
            // Track click outside thumb: page by +/- page_size.
            match axis {
                ScrollbarAxis::Vertical => {
                    let dir = if pt.y < geom.thumb_rect.y0 { -1.0 } else { 1.0 };
                    self.scroll_to(scroll_id, cur_x, cur_y + dir * geom.page_size);
                }
                ScrollbarAxis::Horizontal => {
                    let dir = if pt.x < geom.thumb_rect.x0 { -1.0 } else { 1.0 };
                    self.scroll_to(scroll_id, cur_x + dir * geom.page_size, cur_y);
                }
            }
        }
        true
    }

    fn update_scrollbar_hover(&mut self, hit: Option<NodeId>, pt: Point) {
        let next = hit
            .and_then(|h| self.find_scrollbar_hit(h, pt))
            .map(|(nid, axis, _)| (nid, axis));
        if self.scrollbar_hover != next {
            if let Some((old, _)) = self.scrollbar_hover
                && let Some(n) = self.nodes.get(&old)
            {
                self.damage.mark_rect(n.damage_bounds());
            }
            self.scrollbar_hover = next;
            if let Some((new_id, _)) = next
                && let Some(n) = self.nodes.get(&new_id)
            {
                self.damage.mark_rect(n.damage_bounds());
            }
        }
    }

    fn is_drag_source_captured(&self, id: NodeId) -> bool {
        matches!(self.drag_state, DragState::Dragging { source_node, .. } if source_node == id)
    }

    fn handle_drag_pointer_move(&mut self, pt: Point) -> bool {
        match &self.drag_state {
            DragState::Idle => false,
            DragState::Pending {
                source_node,
                threshold,
                start_pt,
                ..
            } => {
                let source_node = *source_node;
                let threshold = *threshold;
                let start_pt = *start_pt;
                if !self.is_live_in_tree(source_node)
                    || self
                        .nodes
                        .get(&source_node)
                        .is_none_or(SceneNode::is_effectively_disabled)
                {
                    self.drag_state = DragState::Idle;
                    return false;
                }
                if (pt - start_pt).hypot() < f64::from(threshold) {
                    return false;
                }
                let DragState::Pending {
                    source_node,
                    source_key,
                    channel,
                    axis,
                    ghost,
                    start_pt,
                    grab_offset,
                    ..
                } = std::mem::replace(&mut self.drag_state, DragState::Idle)
                else {
                    return false;
                };
                self.flush_pending_move();
                let old_pressed = self.pressed.take();
                if old_pressed.is_some() {
                    self.sync_interactive_states(None, old_pressed, None);
                }
                self.captured = Some(source_node);
                self.events.push(SceneEvent::DragStart {
                    node: source_node,
                    source_key: source_key.clone(),
                    channel: channel.clone(),
                });
                self.drag_state = DragState::Dragging {
                    source_node,
                    source_key,
                    channel,
                    axis,
                    ghost,
                    start_pt,
                    pointer_pt: pt,
                    grab_offset,
                    last_over: None,
                    last_auto_scroll_ms: Some(self.now_ms),
                };
                self.update_drag_over(pt);
                self.damage.mark_full();
                true
            }
            DragState::Dragging { source_node, .. } => {
                let source_node = *source_node;
                if !self.is_live_in_tree(source_node)
                    || self
                        .nodes
                        .get(&source_node)
                        .is_none_or(SceneNode::is_effectively_disabled)
                {
                    self.cancel_drag();
                    return true;
                }
                if let DragState::Dragging { pointer_pt, .. } = &mut self.drag_state {
                    *pointer_pt = pt;
                }
                self.update_drag_over(pt);
                self.damage.mark_full();
                true
            }
        }
    }

    fn handle_drag_pointer_up(&mut self, pt: Point, button: PointerButton) -> bool {
        match &self.drag_state {
            DragState::Idle => false,
            DragState::Pending { .. } => {
                self.drag_state = DragState::Idle;
                false
            }
            DragState::Dragging { .. } => {
                self.flush_pending_move();
                let DragState::Dragging {
                    source_node,
                    source_key,
                    channel,
                    ..
                } = std::mem::replace(&mut self.drag_state, DragState::Idle)
                else {
                    return false;
                };
                if self.captured == Some(source_node) {
                    self.captured = None;
                }
                let old_pressed = self.pressed.take();
                if old_pressed.is_some() {
                    self.sync_interactive_states(None, old_pressed, None);
                }
                let valid_target =
                    if button == PointerButton::Primary && self.is_live_in_tree(source_node) {
                        self.hit_test_drop_zone(pt, source_node, &channel)
                    } else {
                        None
                    };
                let accepted = if let Some(target) = valid_target {
                    self.events.push(SceneEvent::Drop {
                        node: target.node,
                        source_key: source_key.clone(),
                        target_key: target.target_key,
                        channel: channel.clone(),
                        placement: target.placement,
                    });
                    true
                } else {
                    false
                };
                self.events.push(SceneEvent::DragEnd {
                    node: source_node,
                    source_key,
                    channel,
                    accepted,
                });
                self.damage.mark_full();
                true
            }
        }
    }

    /// Cancel an active in-scene drag (if any), emitting `DragEnd(accepted=false)`
    /// paired 1:1 with `DragStart` and releasing capture.
    pub fn cancel_drag(&mut self) -> bool {
        match std::mem::replace(&mut self.drag_state, DragState::Idle) {
            DragState::Idle | DragState::Pending { .. } => false,
            DragState::Dragging {
                source_node,
                source_key,
                channel,
                ..
            } => {
                if self.captured == Some(source_node) {
                    self.captured = None;
                }
                let old_pressed = self.pressed.take();
                if old_pressed.is_some() {
                    self.sync_interactive_states(None, old_pressed, None);
                }
                self.events.push(SceneEvent::DragEnd {
                    node: source_node,
                    source_key,
                    channel,
                    accepted: false,
                });
                self.damage.mark_full();
                true
            }
        }
    }

    fn handle_drag_node_removed(&mut self, removed_id: NodeId) {
        let should_cancel = match &self.drag_state {
            DragState::Idle => false,
            DragState::Pending { source_node, .. } => {
                *source_node == removed_id || !self.is_live_in_tree(*source_node)
            }
            DragState::Dragging { source_node, .. } => {
                *source_node == removed_id || !self.is_live_in_tree(*source_node)
            }
        };
        if should_cancel {
            self.cancel_drag();
            return;
        }
        let clear_over = match &self.drag_state {
            DragState::Dragging {
                last_over: Some(t), ..
            } => t.node == removed_id || !self.is_live_in_tree(t.node),
            _ => false,
        };
        if clear_over && let DragState::Dragging { last_over, .. } = &mut self.drag_state {
            *last_over = None;
        }
    }

    fn update_drag_over(&mut self, pt: Point) {
        let (source_node, source_key, channel, prev_over) = match &self.drag_state {
            DragState::Dragging {
                source_node,
                source_key,
                channel,
                last_over,
                ..
            } => (
                *source_node,
                source_key.clone(),
                channel.clone(),
                last_over.clone(),
            ),
            _ => return,
        };
        let next_over = self.hit_test_drop_zone(pt, source_node, &channel);
        let changed = match (&prev_over, &next_over) {
            (None, None) => false,
            (Some(a), Some(b)) => {
                a.node != b.node || a.target_key != b.target_key || a.placement != b.placement
            }
            _ => true,
        };
        if let DragState::Dragging { last_over, .. } = &mut self.drag_state {
            *last_over = next_over.clone();
        }
        if changed && let Some(target) = next_over {
            self.events.push(SceneEvent::DragOver {
                node: target.node,
                source_key,
                target_key: target.target_key,
                channel,
                placement: target.placement,
            });
        }
    }

    fn hit_test_drop_zone(
        &mut self,
        pt: Point,
        source_node: NodeId,
        channel: &str,
    ) -> Option<ActiveDropTarget> {
        self.dnd_hit_tests += 1;
        let root = self.root?;
        let target_id = self.hit_test_drop_zone_node(root, pt, source_node, channel)?;
        let node = self.nodes.get(&target_id)?;
        let target_key = node.drop_props.zone.clone()?;
        let horizontal = match node.drop_props.axis {
            DropAxis::Horizontal => true,
            DropAxis::Vertical => false,
            DropAxis::Auto => node
                .parent
                .and_then(|pid| self.nodes.get(&pid))
                .is_some_and(|p| {
                    p.layout_props.dir == LayoutDir::Row
                        || (p.layout_props.is_grid()
                            && !p.layout_props.grid_tracks.is_empty()
                            && p.layout_props.grid_row_tracks.len() <= 1)
                }),
        };
        let r = node.abs_rect;
        let t = if horizontal {
            if r.width() > 0.0 {
                (pt.x - r.x0) / r.width()
            } else {
                0.5
            }
        } else if r.height() > 0.0 {
            (pt.y - r.y0) / r.height()
        } else {
            0.5
        };
        let placement = node.drop_props.modes.resolve(t)?;
        Some(ActiveDropTarget {
            node: target_id,
            target_key,
            placement,
            horizontal,
        })
    }

    fn hit_test_drop_zone_node(
        &self,
        node_id: NodeId,
        pt: Point,
        source_node: NodeId,
        channel: &str,
    ) -> Option<NodeId> {
        if node_id == source_node {
            // Never target the drag source or any node in its subtree.
            return None;
        }
        let node = self.nodes.get(&node_id)?;
        let local_pt = untransform_point(pt, node.local_affine())?;
        let inside_box = point_in_node_bounds(node, local_pt);
        let clips = node.paint_props.clip || node.kind == NodeKind::Scroll;
        if clips && !inside_box {
            return None;
        }
        if let Some(hit) = self.hit_test_children(node, local_pt, |id| {
            self.hit_test_drop_zone_node(id, local_pt, source_node, channel)
        }) {
            return Some(hit);
        }
        if inside_box
            && !node.is_effectively_disabled()
            && node.drop_props.accepts_channel(channel)
            && !self.is_ancestor_of(source_node, node_id)
        {
            Some(node_id)
        } else {
            None
        }
    }

    fn step_drag_auto_scroll(&mut self, now_ms: u64) -> bool {
        let (pt, prev_ms) = match &self.drag_state {
            DragState::Dragging {
                pointer_pt,
                last_auto_scroll_ms,
                ..
            } => (*pointer_pt, *last_auto_scroll_ms),
            _ => return false,
        };
        if let DragState::Dragging {
            last_auto_scroll_ms,
            ..
        } = &mut self.drag_state
        {
            *last_auto_scroll_ms = Some(now_ms);
        }
        let dt_sec = prev_ms.map_or(1.0 / 60.0, |p| {
            (now_ms.saturating_sub(p) as f64 / 1000.0).clamp(0.0, 0.1)
        });
        if dt_sec <= 0.0 {
            return true;
        }

        // Find innermost live `prim-scroll` under `pt` that can scroll near an edge.
        let hit = self.hit_test(pt.x as f32, pt.y as f32);
        let scroll_id = hit.and_then(|h| {
            self.find_ancestor(h, |n| n.kind == NodeKind::Scroll && n.abs_rect.contains(pt))
        });
        let Some(scroll_id) = scroll_id else {
            return true;
        };
        let Some((rect, axis, cur_x, cur_y, max_x, max_y)) = self.nodes.get(&scroll_id).map(|n| {
            let (mx, my) = Self::scroll_max_offsets(n);
            (
                n.abs_rect,
                n.scroll_props.axis,
                n.scroll_x,
                n.scroll_y,
                mx,
                my,
            )
        }) else {
            return true;
        };

        let edge_vel = |dist: f64| -> f64 {
            let f = ((DND_AUTO_SCROLL_MARGIN_DIP - dist.max(0.0)) / DND_AUTO_SCROLL_MARGIN_DIP)
                .clamp(0.0, 1.0);
            DND_AUTO_SCROLL_MAX_SPEED_DIP_S * f * f
        };

        let mut vx = 0.0_f64;
        let mut vy = 0.0_f64;
        if matches!(axis, ScrollAxis::Y | ScrollAxis::Both) {
            if pt.y - rect.y0 < DND_AUTO_SCROLL_MARGIN_DIP && cur_y > 0.0 {
                vy = -edge_vel(pt.y - rect.y0);
            } else if rect.y1 - pt.y < DND_AUTO_SCROLL_MARGIN_DIP && cur_y < max_y {
                vy = edge_vel(rect.y1 - pt.y);
            }
        }
        if matches!(axis, ScrollAxis::X | ScrollAxis::Both) {
            if pt.x - rect.x0 < DND_AUTO_SCROLL_MARGIN_DIP && cur_x > 0.0 {
                vx = -edge_vel(pt.x - rect.x0);
            } else if rect.x1 - pt.x < DND_AUTO_SCROLL_MARGIN_DIP && cur_x < max_x {
                vx = edge_vel(rect.x1 - pt.x);
            }
        }

        if vx != 0.0 || vy != 0.0 {
            self.scroll_to(scroll_id, cur_x + vx * dt_sec, cur_y + vy * dt_sec);
            self.update_drag_over(pt);
        }
        true
    }

    // -------------------------------------------------------------------------
    // Canvas Marks & Buffers
    // -------------------------------------------------------------------------

    /// Modifiers held during the pointer input that follows (reported in
    /// mark events).
    pub fn set_input_modifiers(&mut self, mods: Modifiers) {
        self.input_mods = mods;
    }

    /// Device of the pointer input that follows (sets the pick radius).
    pub fn set_pointer_kind(&mut self, kind: PointerKind) {
        self.pointer_kind = kind;
    }

    /// Attach (`Some`) or clear (`None`) a prepared buffer on a layer slot.
    ///
    /// # Errors
    ///
    /// `Unsupported` when `layer` is not a `prim-layer`, otherwise the
    /// slot's error (see [`LayerProps::attach`]). Unknown nodes are ignored.
    pub fn attach_buffer(
        &mut self,
        layer: NodeId,
        slot: u16,
        buffer: Option<Arc<PreparedBuffer>>,
    ) -> Result<(), BufferErrorCode> {
        let Some(node) = self.nodes.get_mut(&layer) else {
            return Ok(());
        };
        let Some(props) = node.layer_props.as_mut() else {
            return Err(BufferErrorCode::Unsupported);
        };
        if props.attach(slot, buffer)? {
            node.layer_resolved = None;
            node.content_rev += 1;
            let parent = node.parent;
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            self.touch_canvas(parent);
            self.validate_marks();
        }
        Ok(())
    }

    /// Resolved columns of `layer`, cached until its attributes or buffers
    /// change. Newly refused columns are reported once as `BufferError`.
    pub fn resolved_layer(&mut self, layer: NodeId) -> Option<Arc<ResolvedLayer>> {
        let node = self.nodes.get_mut(&layer)?;
        if let Some(resolved) = &node.layer_resolved {
            return Some(Arc::clone(resolved));
        }
        let props = node.layer_props.as_ref()?;
        let mut resolved = props.resolve();
        if resolved.kind == Some(LayerKind::Labels) {
            resolved.label_layouts = Some(Arc::new(build_label_layouts(
                &mut self.font_cx,
                &mut self.layout_cx,
                &resolved,
                &props.font_family,
            )));
        }
        let resolved = Arc::new(resolved);
        for &slot in &resolved.mismatched {
            if !node.reported_mismatch.contains(&slot) {
                self.events.push(SceneEvent::BufferError {
                    node: layer,
                    slot,
                    code: BufferErrorCode::InvalidBytes,
                });
            }
        }
        node.reported_mismatch.clone_from(&resolved.mismatched);
        node.layer_resolved = Some(Arc::clone(&resolved));
        Some(resolved)
    }

    /// Id of the hovered mark of `layer`, if any.
    #[must_use]
    pub fn hovered_mark(&self, layer: NodeId) -> Option<u32> {
        self.mark_hover
            .as_ref()
            .filter(|m| m.layer == layer)
            .map(|m| m.id)
    }

    /// Bump the canvas `parent`'s content and repaint it.
    fn touch_canvas(&mut self, parent: Option<NodeId>) {
        if let Some(canvas) = parent.and_then(|p| self.nodes.get_mut(&p))
            && canvas.kind == NodeKind::Canvas
        {
            canvas.content_rev += 1;
            let bounds = canvas.damage_bounds();
            self.damage.mark_rect(bounds);
        }
    }

    // -------------------------------------------------------------------------
    // Canvas Viewports
    // -------------------------------------------------------------------------

    /// Whether the OS asks for reduced motion.
    #[must_use]
    pub fn reduced_motion(&self) -> bool {
        self.reduced_motion
    }

    /// Set the OS reduced-motion preference: it disables inertia and
    /// animated viewport jumps, and ends any coast at once.
    pub fn set_reduced_motion(&mut self, on: bool) {
        let changed = self.reduced_motion != on;
        self.reduced_motion = on;
        let canvases: Vec<NodeId> = self
            .nodes
            .values()
            .filter(|n| n.viewport.is_some())
            .map(|n| n.id)
            .collect();
        for id in canvases {
            self.with_viewport(id, |state, _, _, _, _, out| {
                let before = state.preview;
                state.set_reduced_motion(on, out);
                before != state.preview
            });
        }
        if changed {
            let mut sweep_rects = Vec::new();
            for node in self.nodes.values_mut() {
                if node.paint_props.progress_sweep {
                    node.content_rev += 1;
                    sweep_rects.push(node.damage_bounds());
                }
            }
            for rect in sweep_rects {
                self.damage.mark_rect(rect);
            }
        }
    }

    /// Set the High Contrast system colours canvas layers paint with
    /// (`None` outside High Contrast). Layers with
    /// `layer-hc-preserve-color` keep their own colours.
    pub fn set_forced_colors(&mut self, forced: Option<ForcedColors>) {
        if self.forced_colors != forced {
            self.forced_colors = forced;
            if self.nodes.values().any(|n| n.kind == NodeKind::Canvas) {
                self.damage.mark_full();
            }
        }
    }

    /// High Contrast system colours forced on canvas layers.
    #[must_use]
    pub const fn forced_colors(&self) -> Option<ForcedColors> {
        self.forced_colors
    }

    /// The `prim-canvas` under `(x_dip, y_dip)`, if any.
    #[must_use]
    pub fn canvas_at(&self, x_dip: f32, y_dip: f32) -> Option<NodeId> {
        let hit = self.hit_test(x_dip, y_dip)?;
        self.find_ancestor(hit, |n| n.kind == NodeKind::Canvas)
    }

    /// Feed one normalized gesture to canvas `node`'s viewport. Returns
    /// whether its live preview moved.
    pub fn viewport_gesture(&mut self, node: NodeId, gesture: ViewportGesture) -> bool {
        if !self.input_open()
            || !self.is_live_in_tree(node)
            || !self.nodes.get(&node).is_some_and(SceneNode::is_enabled)
        {
            return false;
        }
        self.with_viewport(node, |state, policy, motion, frame, now, out| {
            state.gesture(gesture, policy, motion, frame, now, out)
        })
    }

    /// A wire sync finished: canvases left waiting for a commit after
    /// `end` / `cancel` count it and reconcile after two.
    pub fn sync_completed(&mut self) {
        let committed = std::mem::take(&mut self.viewport_commits);
        let canvases: Vec<NodeId> = self
            .nodes
            .values()
            .filter(|n| n.viewport.is_some() && !committed.contains(&n.id))
            .map(|n| n.id)
            .collect();
        for id in canvases {
            self.with_viewport(id, |state, policy, motion, frame, now, _| {
                state.sync(policy, motion, frame, now)
            });
        }
    }

    /// Run `f` on canvas `id`'s viewport, then report its changes and, when
    /// the preview moved, repaint the canvas.
    fn with_viewport(
        &mut self,
        id: NodeId,
        f: impl FnOnce(
            &mut ViewportState,
            &crate::viewport::Interaction,
            Motion,
            &ViewportFrame,
            u64,
            &mut Vec<ViewportChange>,
        ) -> bool,
    ) -> bool {
        let now = self.now_ms;
        let reduced = self.reduced_motion;
        let Some(node) = self.nodes.get_mut(&id) else {
            return false;
        };
        let frame = node.viewport_frame();
        let policy = node.canvas_props.interaction;
        let motion = Motion {
            transition: node
                .transitions
                .spec_for(TransitionProp::Viewport)
                .map(|s| (s.duration_ms, s.easing)),
            reduced,
        };
        let Some(state) = node.viewport.as_mut() else {
            return false;
        };
        let mut out = Vec::new();
        let was_moving = state.gesture.is_moving();
        let moved = f(state, &policy, motion, &frame, now, &mut out);
        let settled = was_moving && !state.gesture.is_moving();
        if moved {
            node.transform_rev += 1;
        }
        // Coming to rest repaints too: cached rasters go crisp again.
        if moved || settled {
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
        }
        for change in out {
            self.events
                .push(SceneEvent::ViewportChange { node: id, change });
        }
        moved
    }

    /// Gesture source of the current pointer device.
    const fn pointer_source(&self) -> GestureSource {
        match self.pointer_kind {
            PointerKind::Touch => GestureSource::Touch,
            PointerKind::Mouse | PointerKind::Pen => GestureSource::Pointer,
        }
    }

    fn pan_drag_step(&mut self, phase: ViewportPhase, x_dip: f32, y_dip: f32) {
        let Some((canvas, last)) = self.pan_drag else {
            return;
        };
        let at = Point::new(f64::from(x_dip), f64::from(y_dip));
        self.pan_drag =
            matches!(phase, ViewportPhase::Begin | ViewportPhase::Update).then_some((canvas, at));
        let source = self.pointer_source();
        self.viewport_gesture(
            canvas,
            ViewportGesture::Continuous {
                phase,
                anchor: at,
                delta: at - last,
                scale_factor: 1.0,
                source,
                momentum: false,
            },
        );
    }

    /// Map a viewport DIP point into `canvas`'s layout space (DIPs).
    fn canvas_layout_point(&self, canvas: NodeId, x_dip: f32, y_dip: f32) -> Option<Point> {
        let node = self.nodes.get(&canvas)?;
        let world_affine = node.world_affine();
        let det = world_affine.determinant().abs();
        let pt = Point::new(f64::from(x_dip), f64::from(y_dip));
        if det > 1e-12 && det.is_finite() {
            Some(world_affine.inverse() * pt)
        } else {
            Some(pt)
        }
    }

    /// Mark an incremental canvas-local DIP rectangle damaged without touching
    /// `content_rev` (so `LayerCaches` stays 100% hot during brush/lasso drags).
    fn mark_canvas_preview_damage(&mut self, canvas: NodeId, local_rect: Rect) {
        let Some(node) = self.nodes.get(&canvas) else {
            return;
        };
        let inflated = local_rect.inflate(4.0, 4.0);
        let vp_rect = node.world_affine().transform_rect_bbox(inflated);
        self.damage.mark_rect(vp_rect);
    }

    fn try_begin_selection_drag(&mut self, canvas: NodeId, x_dip: f32, y_dip: f32) -> bool {
        let Some((policy, content, bounds_dip, dip_to_world)) =
            self.nodes.get(&canvas).and_then(|n| {
                if !n.is_enabled() {
                    return None;
                }
                let content = n.content_rect();
                let bounds_dip = n.canvas_props.brush_bounds_in_layout(content);
                let transform = n.canvas_transform();
                Some((
                    n.canvas_props.interaction,
                    content,
                    bounds_dip,
                    transform.dip_to_world,
                ))
            })
        else {
            return false;
        };

        let mode = if self.input_mods.alt && policy.alt_lasso {
            Some(DragMode::Lasso)
        } else if self.input_mods.shift
            && let Some(axis) = policy.shift_brush
        {
            Some(match axis {
                BrushAxis::X => DragMode::BrushX,
                BrushAxis::Y => DragMode::BrushY,
                BrushAxis::XY => DragMode::BrushXY,
            })
        } else {
            match policy.drag {
                DragMode::Pan => None,
                other => Some(other),
            }
        };
        let Some(mode) = mode else {
            return false;
        };
        let Some(pt_layout) = self.canvas_layout_point(canvas, x_dip, y_dip) else {
            return false;
        };
        if bounds_dip.width() <= 0.0
            || bounds_dip.height() <= 0.0
            || !bounds_dip.contains(pt_layout)
        {
            return false;
        }

        if self.captured.is_none() {
            self.captured = Some(canvas);
        }
        self.selection_drag = Some(canvas);
        self.set_mark_hover(None);
        let mods = self.input_mods;

        match mode {
            DragMode::BrushX | DragMode::BrushY | DragMode::BrushXY => {
                let axis = match mode {
                    DragMode::BrushX => BrushAxis::X,
                    DragMode::BrushY => BrushAxis::Y,
                    _ => BrushAxis::XY,
                };
                let state = BrushState {
                    active: Some((axis, pt_layout, pt_layout)),
                    pending_update: false,
                };
                let rect = state.rect(bounds_dip, content.origin(), dip_to_world);
                let layout_rect = state.layout_rect(bounds_dip);
                if let Some(node) = self.nodes.get_mut(&canvas) {
                    node.selection_gesture = Some(SelectionGesture::Brush(state));
                }
                if let Some(r) = layout_rect {
                    self.mark_canvas_preview_damage(canvas, r);
                }
                if let Some(rect) = rect {
                    self.events.push(SceneEvent::BrushChange {
                        node: canvas,
                        phase: ViewportPhase::Begin,
                        rect,
                        mods,
                    });
                }
            }
            DragMode::Lasso => {
                let state = LassoState::begin(pt_layout, bounds_dip, dip_to_world);
                let origin = content.origin().to_vec2();
                let world_points = state.points_world.clone();
                let dip_points: Vec<Point> = state.points_dip.iter().map(|&p| p - origin).collect();
                let b = state.bounds_dip();
                if let Some(node) = self.nodes.get_mut(&canvas) {
                    node.selection_gesture = Some(SelectionGesture::Lasso(state));
                }
                if let Some(r) = b {
                    self.mark_canvas_preview_damage(canvas, r);
                }
                self.events.push(SceneEvent::LassoChange {
                    node: canvas,
                    phase: ViewportPhase::Begin,
                    world_points,
                    dip_points,
                    mods,
                });
            }
            DragMode::Pan => return false,
        }
        true
    }

    fn selection_drag_move(&mut self, x_dip: f32, y_dip: f32) {
        let Some(canvas) = self.selection_drag else {
            return;
        };
        let Some(pt_layout) = self.canvas_layout_point(canvas, x_dip, y_dip) else {
            return;
        };
        let Some((bounds_dip, step_dip, dip_to_world)) = self.nodes.get(&canvas).map(|n| {
            let content = n.content_rect();
            (
                n.canvas_props.brush_bounds_in_layout(content),
                n.canvas_props.interaction.lasso_step_dip,
                n.canvas_transform().dip_to_world,
            )
        }) else {
            return;
        };

        let mut damage_rect: Option<Rect> = None;
        if let Some(node) = self.nodes.get_mut(&canvas)
            && let Some(gesture) = node.selection_gesture.as_mut()
        {
            match gesture {
                SelectionGesture::Brush(brush) => {
                    let old_r = brush.layout_rect(bounds_dip);
                    if let Some((_, _, cur)) = brush.active.as_mut() {
                        *cur = pt_layout;
                        brush.pending_update = true;
                    }
                    let new_r = brush.layout_rect(bounds_dip);
                    damage_rect = match (old_r, new_r) {
                        (Some(a), Some(b)) => Some(a.union(b)),
                        (Some(a), None) | (None, Some(a)) => Some(a),
                        (None, None) => None,
                    };
                }
                SelectionGesture::Lasso(lasso) => {
                    let old_b = lasso.bounds_dip();
                    if lasso.push_if_far(pt_layout, bounds_dip, step_dip, dip_to_world) {
                        let new_b = lasso.bounds_dip();
                        damage_rect = match (old_b, new_b) {
                            (Some(a), Some(b)) => Some(a.union(b)),
                            (Some(a), None) | (None, Some(a)) => Some(a),
                            (None, None) => None,
                        };
                    }
                }
            }
        }
        if let Some(r) = damage_rect {
            self.mark_canvas_preview_damage(canvas, r);
        }
    }

    fn selection_drag_finish(&mut self, x_dip: f32, y_dip: f32, force_cancel: bool) {
        let Some(canvas) = self.selection_drag.take() else {
            return;
        };
        let pt_layout = (!force_cancel)
            .then(|| self.canvas_layout_point(canvas, x_dip, y_dip))
            .flatten();
        let Some((content, bounds_dip, step_dip, dip_to_world)) =
            self.nodes.get(&canvas).map(|n| {
                let content = n.content_rect();
                (
                    content,
                    n.canvas_props.brush_bounds_in_layout(content),
                    n.canvas_props.interaction.lasso_step_dip,
                    n.canvas_transform().dip_to_world,
                )
            })
        else {
            return;
        };
        let gesture = self
            .nodes
            .get_mut(&canvas)
            .and_then(|n| n.selection_gesture.take());
        let Some(gesture) = gesture else {
            return;
        };
        let mods = self.input_mods;
        match gesture {
            SelectionGesture::Brush(mut brush) => {
                let old_r = brush.layout_rect(bounds_dip);
                if let (Some(pt), Some((_, _, cur))) = (pt_layout, brush.active.as_mut()) {
                    *cur = pt;
                }
                let new_r = brush.layout_rect(bounds_dip);
                if let Some(r) = match (old_r, new_r) {
                    (Some(a), Some(b)) => Some(a.union(b)),
                    (Some(a), None) | (None, Some(a)) => Some(a),
                    (None, None) => None,
                } {
                    self.mark_canvas_preview_damage(canvas, r);
                }
                let phase = if !force_cancel && brush.meets_threshold(bounds_dip) {
                    ViewportPhase::End
                } else {
                    ViewportPhase::Cancel
                };
                if let Some(rect) = brush.rect(bounds_dip, content.origin(), dip_to_world) {
                    self.events.push(SceneEvent::BrushChange {
                        node: canvas,
                        phase,
                        rect,
                        mods,
                    });
                }
            }
            SelectionGesture::Lasso(mut lasso) => {
                let old_b = lasso.bounds_dip();
                if let Some(pt) = pt_layout {
                    lasso.push_if_far(pt, bounds_dip, step_dip, dip_to_world);
                }
                let new_b = lasso.bounds_dip();
                if let Some(r) = match (old_b, new_b) {
                    (Some(a), Some(b)) => Some(a.union(b)),
                    (Some(a), None) | (None, Some(a)) => Some(a),
                    (None, None) => None,
                } {
                    self.mark_canvas_preview_damage(canvas, r);
                }
                let phase = if !force_cancel && lasso.is_valid_polygon() {
                    ViewportPhase::End
                } else {
                    ViewportPhase::Cancel
                };
                let origin = content.origin().to_vec2();
                let dip_points: Vec<Point> = lasso.points_dip.iter().map(|&p| p - origin).collect();
                self.events.push(SceneEvent::LassoChange {
                    node: canvas,
                    phase,
                    world_points: lasso.points_world,
                    dip_points,
                    mods,
                });
            }
        }
    }

    fn flush_selection_updates(&mut self) {
        let Some(canvas) = self.selection_drag else {
            return;
        };
        let Some((content, bounds_dip, dip_to_world)) = self.nodes.get(&canvas).map(|n| {
            let content = n.content_rect();
            (
                content,
                n.canvas_props.brush_bounds_in_layout(content),
                n.canvas_transform().dip_to_world,
            )
        }) else {
            return;
        };
        let mods = self.input_mods;
        let event = self
            .nodes
            .get_mut(&canvas)
            .and_then(|n| n.selection_gesture.as_mut())
            .and_then(|g| match g {
                SelectionGesture::Brush(brush) if brush.pending_update => {
                    brush.pending_update = false;
                    brush
                        .rect(bounds_dip, content.origin(), dip_to_world)
                        .map(|rect| SceneEvent::BrushChange {
                            node: canvas,
                            phase: ViewportPhase::Update,
                            rect,
                            mods,
                        })
                }
                SelectionGesture::Lasso(lasso) if lasso.pending_update => {
                    lasso.pending_update = false;
                    let origin = content.origin().to_vec2();
                    // Keep throttled updates compact when > 256 vertices.
                    let dip_points = if lasso.points_dip.len() > 256 {
                        Vec::new()
                    } else {
                        lasso.points_dip.iter().map(|&p| p - origin).collect()
                    };
                    Some(SceneEvent::LassoChange {
                        node: canvas,
                        phase: ViewportPhase::Update,
                        world_points: lasso.points_world.clone(),
                        dip_points,
                        mods,
                    })
                }
                _ => None,
            });
        if let Some(ev) = event {
            self.events.push(ev);
        }
    }

    /// Projected viewport DIP centre of mark `mark_id` on layer `layer_key`
    /// inside `canvas` (used by `(click-mark ...)` in the spec runner).
    pub fn canvas_mark_center_dip(
        &mut self,
        canvas: NodeId,
        layer_key: &str,
        mark_id: u32,
    ) -> Option<Point> {
        let layer_id = self.find_canvas_layer(canvas, layer_key)?;
        let _ = self.resolved_layer(layer_id)?;
        let bounds = self.mark_dip_bounds(layer_id, mark_id)?;
        Some(bounds.center())
    }

    /// Visible mark count on layer `layer_key` inside `canvas` (used by
    /// `(expect-mark-count ...)` in the spec runner).
    pub fn canvas_layer_visible_mark_count(
        &mut self,
        canvas: NodeId,
        layer_key: &str,
    ) -> Option<usize> {
        let layer_id = self.find_canvas_layer(canvas, layer_key)?;
        let resolved = self.resolved_layer(layer_id)?;
        Some(resolved.draw_order().len())
    }

    /// Accessible label of mark `mark_id` on layer `layer_key` inside `canvas`
    /// (used by `(expect-a11y-label ...)` in the spec runner).
    pub fn canvas_mark_a11y_label(
        &mut self,
        canvas: NodeId,
        layer_key: &str,
        mark_id: u32,
    ) -> Option<String> {
        let layer_id = self.find_canvas_layer(canvas, layer_key)?;
        let resolved = self.resolved_layer(layer_id)?;
        let idx = resolved.index_of(mark_id)?;
        resolved.labels.as_ref()?.get(idx).cloned()
    }

    fn find_canvas_layer(&self, canvas: NodeId, layer_key: &str) -> Option<NodeId> {
        let c = self.nodes.get(&canvas)?;
        if c.kind != NodeKind::Canvas {
            return None;
        }
        c.children.iter().copied().find(|cid| {
            self.nodes
                .get(cid)
                .and_then(|n| n.layer_props.as_deref())
                .is_some_and(|p| p.key == layer_key)
        })
    }

    /// The wheel over a canvas zooms or pans it when its policy says so.
    fn canvas_wheel(&mut self, x_dip: f32, y_dip: f32, dx: f32, dy: f32, mods: Modifiers) -> bool {
        let Some(canvas) = self.canvas_at(x_dip, y_dip) else {
            return false;
        };
        let Some(policy) = self.nodes.get(&canvas).map(|n| n.canvas_props.interaction) else {
            return false;
        };
        let zoom = match policy.wheel {
            WheelMode::Zoom => true,
            WheelMode::CtrlZoom => mods.ctrl,
            WheelMode::Scroll => false,
        };
        let gesture = if zoom && policy.zooms() {
            // A notch scrolls 48 DIPs; away from the user (negative) zooms in.
            let notches = -f64::from(dy) / 48.0;
            ViewportGesture::DiscreteZoom {
                anchor: Point::new(f64::from(x_dip), f64::from(y_dip)),
                factor: (notches * WHEEL_ZOOM_PER_NOTCH).exp(),
                source: GestureSource::Wheel,
            }
        } else if policy.wheel == WheelMode::Scroll && policy.pan {
            ViewportGesture::DiscretePan {
                delta: Vec2::new(-f64::from(dx), -f64::from(dy)),
                source: GestureSource::Wheel,
            }
        } else {
            return false;
        };
        self.viewport_gesture(canvas, gesture);
        true
    }

    /// Keyboard zoom and pan on a focused interactive canvas.
    fn canvas_key(&mut self, canvas: NodeId, key: &Key, mods: Modifiers) -> bool {
        let Some(node) = self.nodes.get(&canvas) else {
            return false;
        };
        if node.kind != NodeKind::Canvas || !node.canvas_props.interaction.interactive() {
            return false;
        }
        let center = node.content_rect().center();
        let source = GestureSource::Keyboard;
        let gesture = match key {
            Key::Character(c) if c == "+" || c == "=" => ViewportGesture::DiscreteZoom {
                anchor: center,
                factor: KEY_ZOOM_STEP,
                source,
            },
            Key::Character(c) if c == "-" => ViewportGesture::DiscreteZoom {
                anchor: center,
                factor: 1.0 / KEY_ZOOM_STEP,
                source,
            },
            Key::Character(c) if c == "0" => ViewportGesture::Reset { source },
            Key::ArrowLeft | Key::ArrowRight | Key::ArrowUp | Key::ArrowDown if mods.ctrl => {
                let d = match key {
                    Key::ArrowLeft => Vec2::new(KEY_PAN_DIP, 0.0),
                    Key::ArrowRight => Vec2::new(-KEY_PAN_DIP, 0.0),
                    Key::ArrowUp => Vec2::new(0.0, KEY_PAN_DIP),
                    _ => Vec2::new(0.0, -KEY_PAN_DIP),
                };
                ViewportGesture::DiscretePan { delta: d, source }
            }
            _ => return false,
        };
        self.viewport_gesture(canvas, gesture);
        true
    }

    /// Step coasts, animations and pending updates of every canvas viewport.
    fn step_viewports(&mut self) -> bool {
        self.flush_selection_updates();
        let canvases: Vec<NodeId> = self
            .nodes
            .values()
            .filter(|n| n.viewport.as_ref().is_some_and(|v| v.needs_step()))
            .map(|n| n.id)
            .collect();
        let mut active = false;
        for id in canvases {
            self.with_viewport(id, |state, policy, motion, frame, now, out| {
                state.step(policy, motion, frame, now, out)
            });
            active |= self
                .nodes
                .get(&id)
                .and_then(|n| n.viewport.as_ref())
                .is_some_and(|v| v.needs_step());
        }
        active
    }

    /// Drain the count of candidate marks tested by canvas picking since the
    /// last call (`Op::Pick`).
    pub fn take_pick_candidates(&mut self) -> u64 {
        std::mem::take(&mut self.pick_candidates)
    }

    /// Front-most pickable mark of canvas `node` under the pointer.
    fn pick_mark(&mut self, node: NodeId, x_dip: f32, y_dip: f32) -> Option<MarkRef> {
        let canvas = self.nodes.get(&node)?;
        if canvas.kind != NodeKind::Canvas || !canvas.is_enabled() {
            return None;
        }
        let pt = untransform_point(
            Point::new(f64::from(x_dip), f64::from(y_dip)),
            canvas.world_affine(),
        )?;
        let content = canvas.content_rect();
        if !content.contains(pt) {
            return None;
        }
        let transform = canvas.canvas_transform();
        let layers = canvas.children.clone();
        let radius = match self.pointer_kind {
            PointerKind::Mouse => MOUSE_PICK_RADIUS_DIP,
            PointerKind::Pen => 6.0,
            PointerKind::Touch => 20.0,
        };
        for layer in layers.into_iter().rev() {
            let Some(resolved) = self.resolved_layer(layer) else {
                continue;
            };
            let Some(props) = self.nodes.get(&layer).and_then(|n| n.layer_props.as_ref()) else {
                continue;
            };
            let (hit, tested) =
                pick_layer_counted(props, &resolved, &transform, content, pt, radius);
            self.pick_candidates = self.pick_candidates.saturating_add(tested);
            if let Some(MarkHit { id, world, .. }) = hit {
                return Some(MarkRef {
                    canvas: node,
                    layer,
                    layer_key: props.key.clone(),
                    id,
                    world,
                    dip: (x_dip, y_dip),
                });
            }
        }
        None
    }

    fn mark_event(&self, kind: MarkEventKind, mark: &MarkRef, button: PointerButton) -> SceneEvent {
        SceneEvent::Mark {
            node: mark.canvas,
            kind,
            layer_key: mark.layer_key.clone(),
            mark_id: mark.id,
            world_x: mark.world.x,
            world_y: mark.world.y,
            x_dip: mark.dip.0,
            y_dip: mark.dip.1,
            button,
            mods: self.input_mods,
            pointer: self.pointer_kind,
        }
    }

    /// Move mark hover, keeping `mark-enter` / `mark-leave` strictly paired.
    fn set_mark_hover(&mut self, next: Option<MarkRef>) {
        let same = match (&self.mark_hover, &next) {
            (Some(a), Some(b)) => a.same_mark(b),
            (None, None) => true,
            _ => false,
        };
        if same {
            if next.is_some() {
                self.mark_hover = next;
            }
            return;
        }
        if let Some(old) = self.mark_hover.take() {
            self.events
                .push(self.mark_event(MarkEventKind::Leave, &old, PointerButton::None));
            self.repaint_hover_style(&old);
        }
        if let Some(new) = next {
            self.events
                .push(self.mark_event(MarkEventKind::Enter, &new, PointerButton::None));
            self.repaint_hover_style(&new);
            self.mark_hover = Some(new);
        }
    }

    fn repaint_hover_style(&mut self, mark: &MarkRef) {
        let styled = self
            .nodes
            .get(&mark.layer)
            .and_then(|n| n.layer_props.as_ref())
            .is_some_and(|p| p.hover_fill.is_some() || p.hover_stroke.is_some());
        if styled {
            self.touch_canvas(Some(mark.canvas));
        }
    }

    /// Labelled marks of `layer` for accessibility: at most the canvas's
    /// `canvas-a11y-threshold`, in a window around the focused mark (or from
    /// the first). Returns the window and the number of labelled shown marks.
    pub fn layer_a11y_marks(&mut self, layer: NodeId) -> (Vec<A11yMark>, usize) {
        let Some(canvas_id) = self.nodes.get(&layer).and_then(|n| n.parent) else {
            return (Vec::new(), 0);
        };
        let Some(resolved) = self.resolved_layer(layer) else {
            return (Vec::new(), 0);
        };
        let Some(labels) = resolved.labels.clone() else {
            return (Vec::new(), 0);
        };
        let (Some(canvas), Some(props)) = (
            self.nodes.get(&canvas_id),
            self.nodes
                .get(&layer)
                .and_then(|n| n.layer_props.as_deref()),
        ) else {
            return (Vec::new(), 0);
        };
        let content = canvas.content_rect();
        let space = MarkSpace::new(props.space, &canvas.canvas_transform(), content);
        let labelled: Vec<usize> = resolved
            .draw_order()
            .into_iter()
            .filter(|&i| labels.get(i).is_some_and(|l| !l.is_empty()))
            .collect();
        let total = labelled.len();
        let cap = canvas.canvas_props.a11y_threshold;
        let focused = self
            .mark_focus
            .filter(|m| m.layer == layer)
            .and_then(|m| resolved.index_of(m.id))
            .and_then(|i| labelled.iter().position(|&j| j == i));
        let start = focused.map_or(0, |f| {
            f.saturating_sub(cap / 2).min(total.saturating_sub(cap))
        });
        let marks = labelled
            .iter()
            .enumerate()
            .skip(start)
            .take(cap)
            .map(|(pos, &i)| A11yMark {
                id: resolved.mark_id(i),
                label: labels[i].clone(),
                bounds: resolved
                    .mark_layout_bounds(i, &space)
                    .map(|b| b.intersect(content)),
                position: pos + 1,
            })
            .collect();
        (marks, total)
    }

    /// Hover and focus follow marks that disappear.
    fn validate_marks(&mut self) {
        self.validate_mark_hover();
        self.validate_mark_focus();
    }

    // -------------------------------------------------------------------------
    // Mark Focus & Keyboard Navigation
    // -------------------------------------------------------------------------

    /// The focused mark as `(layer, mark id)`.
    #[must_use]
    pub fn focused_mark(&self) -> Option<(NodeId, u32)> {
        self.mark_focus.map(|m| (m.layer, m.id))
    }

    /// Marks of canvas `canvas` that keyboard navigation visits: shown marks
    /// of pickable or labelled layers, by layer then draw order.
    fn nav_marks(&mut self, canvas: NodeId) -> Vec<NavMark> {
        let layers = self
            .nodes
            .get(&canvas)
            .filter(|n| n.kind == NodeKind::Canvas)
            .map(|n| n.children.clone())
            .unwrap_or_default();
        let mut out = Vec::new();
        for (li, layer) in layers.into_iter().enumerate() {
            let navigable = self
                .nodes
                .get(&layer)
                .and_then(|n| n.layer_props.as_deref())
                .is_some_and(|p| p.pick != crate::canvas::LayerPick::None || p.labels.is_some());
            if !navigable {
                continue;
            }
            let Some(resolved) = self.resolved_layer(layer) else {
                continue;
            };
            for (di, i) in resolved.draw_order().into_iter().enumerate() {
                out.push(NavMark {
                    layer,
                    id: resolved.mark_id(i),
                    pos: (li, di),
                });
            }
        }
        out
    }

    /// Focus mark `id` of `layer` (UIA `Focus` on a `GraphicsSymbol`), and its
    /// canvas. Returns whether the mark is shown and took focus.
    pub fn focus_mark(&mut self, layer: NodeId, id: u32) -> bool {
        let Some(canvas) = self.nodes.get(&layer).and_then(|n| n.parent) else {
            return false;
        };
        let Some(target) = self
            .nav_marks(canvas)
            .into_iter()
            .find(|m| m.layer == layer && m.id == id)
        else {
            return false;
        };
        if !self.set_focus(Some(canvas)) {
            return false;
        }
        self.set_mark_focus(Some(FocusedMark {
            canvas,
            layer,
            id,
            pos: target.pos,
        }));
        true
    }

    /// Move mark focus of the focused `canvas` to the next (`dir > 0`) or
    /// previous shown mark, without wrapping; from the canvas itself, to the
    /// first or last. Returns whether a mark is focused.
    pub fn key_nav(&mut self, canvas: NodeId, dir: i32) -> bool {
        let order = self.nav_marks(canvas);
        if order.is_empty() {
            return false;
        }
        let cur = self
            .mark_focus
            .filter(|m| m.canvas == canvas)
            .and_then(|m| {
                order
                    .iter()
                    .position(|n| n.layer == m.layer && n.id == m.id)
            });
        let next = match (cur, dir > 0) {
            (None, true) => 0,
            (None, false) => order.len() - 1,
            (Some(i), true) => (i + 1).min(order.len() - 1),
            (Some(i), false) => i.saturating_sub(1),
        };
        let n = order[next];
        self.set_mark_focus(Some(FocusedMark {
            canvas,
            layer: n.layer,
            id: n.id,
            pos: n.pos,
        }));
        true
    }

    /// Jump to the first mark of the next (`dir > 0`) or previous layer.
    fn layer_nav(&mut self, canvas: NodeId, dir: i32) -> bool {
        let order = self.nav_marks(canvas);
        let cur_layer = self.mark_focus.map_or(usize::MAX, |m| m.pos.0);
        let target = if dir > 0 {
            order
                .iter()
                .find(|n| cur_layer == usize::MAX || n.pos.0 > cur_layer)
        } else {
            let before: Vec<&NavMark> = order
                .iter()
                .filter(|n| cur_layer != usize::MAX && n.pos.0 < cur_layer)
                .collect();
            let layer = before.last().map(|n| n.pos.0);
            before.into_iter().find(|n| Some(n.pos.0) == layer)
        };
        let Some(&n) = target else {
            return false;
        };
        self.set_mark_focus(Some(FocusedMark {
            canvas,
            layer: n.layer,
            id: n.id,
            pos: n.pos,
        }));
        true
    }

    /// Arrows move mark focus, `Ctrl`+`Up` / `Down` switch layers, `Enter` /
    /// `Space` click the focused mark, `Shift`+`F10` / the context-menu key
    /// open its context, and `Escape` returns focus to the canvas.
    fn mark_key(&mut self, canvas: NodeId, key: &Key, mods: Modifiers) -> bool {
        if self
            .nodes
            .get(&canvas)
            .is_none_or(|n| n.kind != NodeKind::Canvas)
        {
            return false;
        }
        let focused = self.mark_focus.filter(|m| m.canvas == canvas);
        match key {
            Key::ArrowUp | Key::ArrowDown if mods.ctrl => {
                self.layer_nav(canvas, if *key == Key::ArrowDown { 1 } else { -1 })
            }
            Key::ArrowRight | Key::ArrowDown => self.key_nav(canvas, 1),
            Key::ArrowLeft | Key::ArrowUp => self.key_nav(canvas, -1),
            Key::Home | Key::End => {
                let order = self.nav_marks(canvas);
                let end = if *key == Key::Home {
                    order.first()
                } else {
                    order.last()
                };
                let Some(&n) = end else {
                    return false;
                };
                self.set_mark_focus(Some(FocusedMark {
                    canvas,
                    layer: n.layer,
                    id: n.id,
                    pos: n.pos,
                }));
                true
            }
            Key::Escape if focused.is_some() => {
                self.set_mark_focus(None);
                true
            }
            Key::Enter | Key::Space => focused.is_some_and(|m| {
                self.emit_mark_key_event(m, MarkEventKind::Click, PointerButton::Primary);
                true
            }),
            Key::Named(name) if (name == "F10" && mods.shift) || name == "ContextMenu" => focused
                .is_some_and(|m| {
                    self.emit_mark_key_event(m, MarkEventKind::Context, PointerButton::Secondary);
                    true
                }),
            _ => false,
        }
    }

    /// World centre of mark `id` of `layer` and where it is drawn, in DIPs.
    fn mark_centre(&mut self, canvas: NodeId, layer: NodeId, id: u32) -> Option<(Point, Point)> {
        let resolved = self.resolved_layer(layer)?;
        let i = resolved.index_of(id)?;
        let node = self.nodes.get(&canvas)?;
        let layer_space = self
            .nodes
            .get(&layer)
            .and_then(|n| n.layer_props.as_deref())
            .map(|p| p.space)?;
        let space = MarkSpace::new(layer_space, &node.canvas_transform(), node.content_rect());
        let local = resolved.mark_layout_bounds(i, &space)?.center();
        Some((space.from_layout * local, node.world_affine() * local))
    }

    /// Window-space bounds of mark `id` of `layer`, in DIPs.
    #[must_use]
    pub fn mark_dip_bounds(&self, layer: NodeId, id: u32) -> Option<Rect> {
        let node = self.nodes.get(&layer)?;
        let canvas = self.nodes.get(&node.parent?)?;
        let resolved = node.layer_resolved.as_ref()?;
        let space = MarkSpace::new(
            node.layer_props.as_deref()?.space,
            &canvas.canvas_transform(),
            canvas.content_rect(),
        );
        let local = resolved.mark_layout_bounds(resolved.index_of(id)?, &space)?;
        Some(canvas.world_affine().transform_rect_bbox(local))
    }

    fn mark_ref(&mut self, m: FocusedMark) -> Option<MarkRef> {
        let (world, dip) = self.mark_centre(m.canvas, m.layer, m.id)?;
        let layer_key = self
            .nodes
            .get(&m.layer)
            .and_then(|n| n.layer_props.as_deref())
            .map(|p| p.key.clone())?;
        Some(MarkRef {
            canvas: m.canvas,
            layer: m.layer,
            layer_key,
            id: m.id,
            world,
            dip: (dip.x as f32, dip.y as f32),
        })
    }

    fn emit_mark_key_event(&mut self, m: FocusedMark, kind: MarkEventKind, button: PointerButton) {
        if let Some(mark) = self.mark_ref(m) {
            let event = self.mark_event(kind, &mark, button);
            self.events.push(event);
        }
    }

    /// Click mark `id` of `layer` (UIA `Click` on a `GraphicsSymbol`),
    /// focusing it when its canvas takes focus.
    pub fn click_mark(&mut self, layer: NodeId, id: u32) -> bool {
        let Some(canvas) = self.nodes.get(&layer).and_then(|n| n.parent) else {
            return false;
        };
        if !self.is_live_in_tree(canvas)
            || !self.nodes.get(&canvas).is_some_and(SceneNode::is_enabled)
        {
            return false;
        }
        let Some(n) = self
            .nav_marks(canvas)
            .into_iter()
            .find(|m| m.layer == layer && m.id == id)
        else {
            return false;
        };
        self.focus_mark(layer, id);
        let mark = FocusedMark {
            canvas,
            layer,
            id,
            pos: n.pos,
        };
        self.emit_mark_key_event(mark, MarkEventKind::Click, PointerButton::Primary);
        true
    }

    fn set_mark_focus(&mut self, next: Option<FocusedMark>) {
        let same = match (self.mark_focus, next) {
            (Some(a), Some(b)) => a.canvas == b.canvas && a.layer == b.layer && a.id == b.id,
            (None, None) => true,
            _ => false,
        };
        if same {
            self.mark_focus = next;
            return;
        }
        if let Some(old) = self.mark_focus.take() {
            self.touch_focus_ring(old.canvas);
        }
        if let Some(new) = next {
            self.mark_focus = Some(new);
            self.touch_focus_ring(new.canvas);
            self.emit_mark_key_event(new, MarkEventKind::Focus, PointerButton::None);
        }
    }

    fn touch_focus_ring(&mut self, canvas: NodeId) {
        if let Some(node) = self.nodes.get(&canvas) {
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
        }
    }

    /// Move focus off a mark that is gone or hidden: to the next shown mark
    /// after it, else the one before, else the canvas itself.
    fn validate_mark_focus(&mut self) {
        let Some(m) = self.mark_focus else {
            return;
        };
        if self.focused != Some(m.canvas) || !self.is_live_in_tree(m.canvas) {
            self.set_mark_focus(None);
            return;
        }
        let order = self.nav_marks(m.canvas);
        if let Some(n) = order.iter().find(|n| n.layer == m.layer && n.id == m.id) {
            // Still shown; its position may have moved.
            self.mark_focus = Some(FocusedMark { pos: n.pos, ..m });
            return;
        }
        // Marks after it moved up into its (now stale) position.
        let next = order
            .iter()
            .find(|n| n.pos >= m.pos)
            .or_else(|| order.iter().rev().find(|n| n.pos < m.pos))
            .copied();
        self.set_mark_focus(next.map(|n| FocusedMark {
            canvas: m.canvas,
            layer: n.layer,
            id: n.id,
            pos: n.pos,
        }));
    }

    /// Leave the hovered mark when its canvas, layer or mark is gone or
    /// hidden, so a `mark-enter` is always followed by a `mark-leave`.
    fn validate_mark_hover(&mut self) {
        let Some(mark) = self.mark_hover.clone() else {
            return;
        };
        let attached = self.is_live_in_tree(mark.canvas)
            && self
                .nodes
                .get(&mark.layer)
                .is_some_and(|l| l.parent == Some(mark.canvas))
            && self
                .nodes
                .get(&mark.canvas)
                .is_some_and(|c| c.kind == NodeKind::Canvas && c.children.contains(&mark.layer));
        let shown = attached
            && self
                .resolved_layer(mark.layer)
                .is_some_and(|r| r.index_of(mark.id).is_some_and(|i| r.is_visible(i)));
        if !shown {
            self.set_mark_hover(None);
        }
    }

    // -------------------------------------------------------------------------
    // Keyboard, Text, IME & Scroll Input
    // -------------------------------------------------------------------------

    /// Dispatch a key press.
    pub fn key_down(&mut self, key: Key, mods: Modifiers) {
        if !self.input_open() {
            return;
        }
        if key == Key::Escape && self.cancel_drag() {
            return;
        }
        if key == Key::Escape && self.selection_drag.is_some() {
            self.selection_drag_finish(0.0, 0.0, true);
            self.captured = None;
            return;
        }
        if key == Key::Tab && !mods.ctrl && !mods.alt {
            if mods.shift {
                self.focus_prev();
            } else {
                self.focus_next();
            }
            return;
        }

        let Some(focused) = self.focused else {
            return;
        };
        if !self.is_live_in_tree(focused)
            || !self
                .nodes
                .get(&focused)
                .is_some_and(SceneNode::is_focus_eligible)
        {
            self.reconcile_input_state();
            return;
        }
        if self.canvas_key(focused, &key, mods) || self.mark_key(focused, &key, mods) {
            return;
        }

        let mut text_changed: Option<String> = None;
        let mut selection_changed: Option<(usize, usize)> = None;
        let mut gutter_changed = false;
        if let Some(node) = self.nodes.get_mut(&focused)
            && node.kind == NodeKind::TextEdit
        {
            let prev_gutter = node_gutter_width(node);
            let bounds = node.damage_bounds();
            let mut touched = false;
            if let Some(edit) = node.text_edit.as_mut() {
                match &key {
                    Key::Backspace => {
                        if edit.backspace(&mut self.font_cx, &mut self.layout_cx) {
                            text_changed = Some(edit.committed_text());
                            touched = true;
                        }
                    }
                    Key::Delete => {
                        if edit.delete(&mut self.font_cx, &mut self.layout_cx) {
                            text_changed = Some(edit.committed_text());
                            touched = true;
                        }
                    }
                    Key::ArrowLeft => {
                        if mods.ctrl {
                            edit.move_word_left(
                                mods.shift,
                                self.word_breaker.as_ref(),
                                &mut self.font_cx,
                                &mut self.layout_cx,
                            );
                        } else {
                            edit.move_left(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        }
                        touched = true;
                    }
                    Key::ArrowRight => {
                        if mods.ctrl {
                            edit.move_word_right(
                                mods.shift,
                                self.word_breaker.as_ref(),
                                &mut self.font_cx,
                                &mut self.layout_cx,
                            );
                        } else {
                            edit.move_right(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        }
                        touched = true;
                    }
                    Key::ArrowUp => {
                        edit.move_up(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        touched = true;
                    }
                    Key::ArrowDown => {
                        edit.move_down(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        touched = true;
                    }
                    Key::Home => {
                        edit.move_home(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        touched = true;
                    }
                    Key::End => {
                        edit.move_end(mods.shift, &mut self.font_cx, &mut self.layout_cx);
                        touched = true;
                    }
                    Key::Enter if edit.is_multiline() => {
                        if edit.insert_str("\n", &mut self.font_cx, &mut self.layout_cx) {
                            text_changed = Some(edit.committed_text());
                            touched = true;
                        }
                    }
                    Key::Character(ch) if mods.ctrl && ch.eq_ignore_ascii_case("a") => {
                        edit.select_all(&mut self.font_cx, &mut self.layout_cx);
                        touched = true;
                    }
                    _ => {}
                }
                if touched {
                    selection_changed = edit.take_selection_change();
                }
            }
            if touched {
                if text_changed.is_some()
                    && update_text_edit_width_for_gutter(
                        node,
                        prev_gutter,
                        &mut self.font_cx,
                        &mut self.layout_cx,
                    )
                {
                    gutter_changed = true;
                }
                self.damage.mark_rect(bounds);
            }
        }
        if gutter_changed {
            self.layout_dirty = true;
        }

        if let Some(text) = text_changed {
            self.events.push(SceneEvent::TextInput {
                node: focused,
                text,
            });
        }
        if let Some((anchor, focus)) = selection_changed {
            self.events.push(SceneEvent::SelectionChange {
                node: focused,
                anchor,
                focus,
            });
        }
        self.events.push(SceneEvent::KeyDown {
            node: focused,
            key,
            mods,
        });
    }

    /// Dispatch a key release to the focused node (`key-up`). Releases have
    /// no built-in behaviour; they let apps end key-held interactions.
    pub fn key_up(&mut self, key: Key, mods: Modifiers) {
        if !self.input_open() {
            return;
        }
        let Some(focused) = self.focused else {
            return;
        };
        if !self.is_live_in_tree(focused)
            || !self
                .nodes
                .get(&focused)
                .is_some_and(SceneNode::is_focus_eligible)
        {
            self.reconcile_input_state();
            return;
        }
        self.events.push(SceneEvent::KeyUp {
            node: focused,
            key,
            mods,
        });
    }

    /// Dispatch committed character/text input (e.g. `WM_CHAR`) to the focused text edit.
    pub fn text_input(&mut self, text: &str) {
        if !self.input_open() || text.is_empty() {
            return;
        }
        let Some(focused) = self.focused else {
            return;
        };
        let Some(node) = self.nodes.get_mut(&focused) else {
            return;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return;
        }
        let prev_gutter = node_gutter_width(node);
        let mut gutter_changed = false;
        if let Some(edit) = node.text_edit.as_mut()
            && edit.insert_str(text, &mut self.font_cx, &mut self.layout_cx)
        {
            let committed = edit.committed_text();
            let selection_changed = edit.take_selection_change();
            gutter_changed = update_text_edit_width_for_gutter(
                node,
                prev_gutter,
                &mut self.font_cx,
                &mut self.layout_cx,
            );
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            self.events.push(SceneEvent::TextInput {
                node: focused,
                text: committed,
            });
            if let Some((anchor, focus)) = selection_changed {
                self.events.push(SceneEvent::SelectionChange {
                    node: focused,
                    anchor,
                    focus,
                });
            }
        }
        if gutter_changed {
            self.layout_dirty = true;
        }
    }

    /// Return the currently selected plain text of the focused `prim-text-edit`
    /// for clipboard copy (allowed on read-only editors, blocked on password fields).
    #[must_use]
    pub fn copy_selected_text(&self) -> Option<String> {
        let focused = self.focused?;
        let node = self.nodes.get(&focused)?;
        if node.kind != NodeKind::TextEdit || !node.is_enabled() {
            return None;
        }
        let selected = node.text_edit.as_ref()?.selected_text();
        (!selected.is_empty()).then_some(selected)
    }

    /// Cut the currently selected plain text of the focused `prim-text-edit`
    /// (blocked on read-only and password editors). Emits `SceneEvent::TextInput`.
    pub fn cut_selected_text(&mut self) -> Option<String> {
        if !self.input_open() {
            return None;
        }
        let focused = self.focused?;
        let node = self.nodes.get_mut(&focused)?;
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return None;
        }
        let prev_gutter = node_gutter_width(node);
        let edit = node.text_edit.as_mut()?;
        let cut = edit.cut_selected_text(&mut self.font_cx, &mut self.layout_cx)?;
        let committed = edit.committed_text();
        let selection_changed = edit.take_selection_change();
        let gutter_changed = update_text_edit_width_for_gutter(
            node,
            prev_gutter,
            &mut self.font_cx,
            &mut self.layout_cx,
        );
        let bounds = node.damage_bounds();
        self.damage.mark_rect(bounds);
        if gutter_changed {
            self.layout_dirty = true;
        }
        self.events.push(SceneEvent::TextInput {
            node: focused,
            text: committed,
        });
        if let Some((anchor, focus)) = selection_changed {
            self.events.push(SceneEvent::SelectionChange {
                node: focused,
                anchor,
                focus,
            });
        }
        Some(cut)
    }

    /// Paste `text` into the focused `prim-text-edit` (blocked on read-only editors).
    /// Emits `SceneEvent::TextInput` and returns `true` if modified.
    pub fn paste_text(&mut self, text: &str) -> bool {
        if !self.input_open() || text.is_empty() {
            return false;
        }
        let Some(focused) = self.focused else {
            return false;
        };
        let Some(node) = self.nodes.get_mut(&focused) else {
            return false;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return false;
        }
        let prev_gutter = node_gutter_width(node);
        if let Some(edit) = node.text_edit.as_mut()
            && edit.insert_str(text, &mut self.font_cx, &mut self.layout_cx)
        {
            let committed = edit.committed_text();
            let selection_changed = edit.take_selection_change();
            let gutter_changed = update_text_edit_width_for_gutter(
                node,
                prev_gutter,
                &mut self.font_cx,
                &mut self.layout_cx,
            );
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            if gutter_changed {
                self.layout_dirty = true;
            }
            self.events.push(SceneEvent::TextInput {
                node: focused,
                text: committed,
            });
            if let Some((anchor, focus)) = selection_changed {
                self.events.push(SceneEvent::SelectionChange {
                    node: focused,
                    anchor,
                    focus,
                });
            }
            return true;
        }
        false
    }

    /// Select all text in `id` if it is an enabled `prim-text-edit`.
    pub fn select_all_text(&mut self, id: NodeId) -> bool {
        let Some(node) = self.nodes.get_mut(&id) else {
            return false;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() {
            return false;
        }
        if let Some(edit) = node.text_edit.as_mut() {
            edit.select_all(&mut self.font_cx, &mut self.layout_cx);
            let selection_changed = edit.take_selection_change();
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            if let Some((anchor, focus)) = selection_changed {
                self.events.push(SceneEvent::SelectionChange {
                    node: id,
                    anchor,
                    focus,
                });
            }
            return true;
        }
        false
    }

    /// Begin an IME composition session on the currently focused `prim-text-edit`.
    pub fn ime_start_composition(&mut self) {
        let Some(focused) = self.focused else {
            return;
        };
        let Some(node) = self.nodes.get_mut(&focused) else {
            return;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return;
        }
        if let Some(edit) = node.text_edit.as_mut() {
            edit.ime_start_composition();
            if edit.is_composing() {
                self.ime_node = Some(focused);
            }
        }
    }

    /// Update IME preedit text (`GCS_COMPSTR`) on the active IME `prim-text-edit`.
    pub fn ime_preedit(&mut self, preedit: &str, cursor_bytes: Option<(usize, usize)>) {
        let Some(target) = self.ime_node.or(self.focused) else {
            return;
        };
        let Some(node) = self.nodes.get_mut(&target) else {
            return;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return;
        }
        if let Some(edit) = node.text_edit.as_mut() {
            edit.ime_preedit(
                preedit,
                cursor_bytes,
                &mut self.font_cx,
                &mut self.layout_cx,
            );
            self.ime_node = Some(target);
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
        }
    }

    /// Commit IME result text (`GCS_RESULTSTR`) on the active IME `prim-text-edit`.
    pub fn ime_commit(&mut self, result: &str) {
        let Some(target) = self.ime_node.or(self.focused) else {
            return;
        };
        let Some(node) = self.nodes.get_mut(&target) else {
            return;
        };
        if node.kind != NodeKind::TextEdit || !node.is_enabled() || node.is_read_only() {
            return;
        }
        if let Some(edit) = node.text_edit.as_mut() {
            let committed = edit.ime_commit(result, &mut self.font_cx, &mut self.layout_cx);
            let bounds = node.damage_bounds();
            self.damage.mark_rect(bounds);
            self.events.push(SceneEvent::TextInput {
                node: target,
                text: committed,
            });
        }
    }

    /// End the IME composition session (`WM_IME_ENDCOMPOSITION`) and settle any
    /// deferred controlled `value` sync.
    pub fn ime_end_composition(&mut self) {
        let Some(target) = self.ime_node.take().or(self.focused) else {
            return;
        };
        let Some(node) = self.nodes.get_mut(&target) else {
            return;
        };
        if let Some(edit) = node.text_edit.as_mut() {
            let changed = edit.ime_end_composition(&mut self.font_cx, &mut self.layout_cx);
            let selection_changed = edit.take_selection_change();
            if changed {
                let bounds = node.damage_bounds();
                self.damage.mark_rect(bounds);
            }
            if let Some((anchor, focus)) = selection_changed {
                self.events.push(SceneEvent::SelectionChange {
                    node: target,
                    anchor,
                    focus,
                });
            }
        }
    }

    /// True if any `prim-text-edit` node currently has an active IME composition session.
    #[must_use]
    pub fn is_ime_composing(&self) -> bool {
        let target = self.ime_node.or(self.focused);
        target
            .and_then(|id| self.nodes.get(&id))
            .and_then(|n| n.text_edit.as_ref())
            .is_some_and(TextEditState::is_composing)
    }

    /// Return the viewport-relative logical DIP rectangle `(x0, y0, x1, y1)` of
    /// the active IME / focused `prim-text-edit` caret or composition area.
    pub fn ime_caret_rect_dip(&mut self) -> Option<(f32, f32, f32, f32)> {
        let target = self.ime_node.or(self.focused)?;
        let (abs_rect, pad, font_size, gutter_w) = {
            let node = self.nodes.get(&target)?;
            if node.kind != NodeKind::TextEdit {
                return None;
            }
            (
                node.abs_rect,
                node.layout_props.pad,
                node.text_edit_props.font_size,
                node_gutter_width(node),
            )
        };
        let origin_x = abs_rect.x0 as f32 + pad.left + gutter_w;
        let origin_y = abs_rect.y0 as f32 + pad.top;
        let mut edit_opt = self.nodes.get_mut(&target).and_then(|n| n.text_edit.take());
        let local_rect = if let Some(mut edit) = edit_opt.take() {
            let bb = if edit.is_composing() {
                let area = edit.ime_cursor_area(&mut self.font_cx, &mut self.layout_cx);
                if area.width() > 0.0 || area.height() > 0.0 {
                    Some(area)
                } else {
                    edit.cursor_geometry(1.5, &mut self.font_cx, &mut self.layout_cx)
                }
            } else {
                edit.cursor_geometry(1.5, &mut self.font_cx, &mut self.layout_cx)
            };
            if let Some(node) = self.nodes.get_mut(&target) {
                node.text_edit = Some(edit);
            }
            bb.map(|b| (b.x0 as f32, b.y0 as f32, b.x1 as f32, b.y1 as f32))
        } else {
            None
        };
        let (lx0, ly0, lx1, ly1) =
            local_rect.unwrap_or((0.0, 0.0, 2.0, (font_size * 1.25).max(12.0)));
        Some((
            origin_x + lx0,
            origin_y + ly0,
            origin_x + lx1.max(lx0 + 1.5),
            origin_y + ly1.max(ly0 + (font_size * 1.2).max(12.0)),
        ))
    }

    /// Dispatch a normalized wheel / touchpad scroll of `(dx_dip, dy_dip)` at
    /// logical DIP point `(x_dip, y_dip)`. The shell has already applied
    /// `Shift` to swap axes.
    /// Over an interactive `prim-canvas` the wheel zooms (`wheel:zoom`, or
    /// `Ctrl` with `wheel:ctrl-zoom`) or pans (`wheel:scroll`) it instead.
    /// When the focused node (or an ancestor) opts into
    /// `wheel-policy="capture-when-focused"` and the pointer hits inside its
    /// subtree, emits `SceneEvent::Wheel` and consumes the wheel before scroll
    /// container fallthrough.
    pub fn wheel(&mut self, x_dip: f32, y_dip: f32, dx_dip: f32, dy_dip: f32, mods: Modifiers) {
        if !self.input_open() {
            return;
        }
        if self.canvas_wheel(x_dip, y_dip, dx_dip, dy_dip, mods) {
            return;
        }
        if self.focused_wheel(x_dip, y_dip, dx_dip, dy_dip, mods) {
            return;
        }
        self.scroll(x_dip, y_dip, dx_dip, dy_dip);
    }

    fn focused_wheel(
        &mut self,
        x_dip: f32,
        y_dip: f32,
        dx_dip: f32,
        dy_dip: f32,
        mods: Modifiers,
    ) -> bool {
        let Some(focused) = self.focused else {
            return false;
        };
        if !self.is_live_in_tree(focused)
            || !self
                .nodes
                .get(&focused)
                .is_some_and(SceneNode::is_focus_eligible)
        {
            return false;
        }
        let Some(capture_node) = self.find_ancestor(focused, |n| {
            n.is_enabled() && n.input_props.wheel_policy == WheelPolicy::CaptureWhenFocused
        }) else {
            return false;
        };
        let Some(hit) = self.hit_test(x_dip, y_dip) else {
            return false;
        };
        if self.find_ancestor(hit, |n| n.id == capture_node).is_none() {
            return false;
        }
        self.events.push(SceneEvent::Wheel {
            node: capture_node,
            dx: dx_dip,
            dy: dy_dip,
            mods,
        });
        true
    }

    /// Scroll `prim-scroll` ancestors of the node under the pointer by
    /// `(delta_x, delta_y)` DIPs, chaining any unconsumed remainder to outer
    /// scroll containers along axes they support.
    pub fn scroll(&mut self, x_dip: f32, y_dip: f32, delta_x: f32, delta_y: f32) {
        if !self.input_open() {
            return;
        }
        let Some(hit) = self.hit_test(x_dip, y_dip) else {
            return;
        };
        let mut scroll_ancestors = Vec::new();
        let mut cursor = Some(hit);
        while let Some(id) = cursor {
            let Some(node) = self.nodes.get(&id) else {
                break;
            };
            if node.kind == NodeKind::Scroll {
                scroll_ancestors.push(id);
            }
            cursor = node.parent;
        }
        let mut rem_x = f64::from(delta_x);
        let mut rem_y = f64::from(delta_y);
        for scroll_id in scroll_ancestors {
            if rem_x.abs() < 1e-6 && rem_y.abs() < 1e-6 {
                break;
            }
            let Some((cur_x, cur_y, axis)) = self
                .nodes
                .get(&scroll_id)
                .map(|n| (n.scroll_x, n.scroll_y, n.scroll_props.axis))
            else {
                continue;
            };
            let (allow_x, allow_y) = match axis {
                ScrollAxis::Y => (false, true),
                ScrollAxis::X => (true, false),
                ScrollAxis::Both => (true, true),
            };
            let apply_x = if allow_x { rem_x } else { 0.0 };
            let apply_y = if allow_y { rem_y } else { 0.0 };
            if apply_x.abs() < 1e-6 && apply_y.abs() < 1e-6 {
                continue;
            }
            self.set_scroll_offset(scroll_id, cur_x + apply_x, cur_y + apply_y);
            if let Some((after_x, after_y)) =
                self.nodes.get(&scroll_id).map(|n| (n.scroll_x, n.scroll_y))
            {
                if allow_x {
                    rem_x -= after_x - cur_x;
                }
                if allow_y {
                    rem_y -= after_y - cur_y;
                }
            }
        }
    }

    /// Set the scroll offset of a `NodeKind::Scroll` node, clamping to its content bounds.
    pub fn set_scroll_offset(&mut self, scroll_id: NodeId, target_x: f64, target_y: f64) {
        self.scroll_to(scroll_id, target_x, target_y);
    }

    /// Enqueue an accessibility action event (called after `host-a11y` translates
    /// an `accesskit::ActionRequest`).
    pub fn push_a11y_action(&mut self, node: NodeId, payload: String) {
        if self.is_live_in_tree(node) {
            self.events.push(SceneEvent::A11yAction { node, payload });
        }
    }

    /// Push a `SceneEvent` directly (e.g. synthetic click from accessibility action).
    pub fn push_event(&mut self, event: SceneEvent) {
        self.events.push(event);
    }

    /// Drain all emitted events in order (flushing any coalesced `LatestMove`).
    pub fn drain_events(&mut self) -> Vec<SceneEvent> {
        self.flush_pending_move();
        std::mem::take(&mut self.events)
    }

    /// Drain all queued imperative accessibility announcements (`a11y-announce`)
    /// in FIFO order.
    pub fn drain_announcements(&mut self) -> Vec<A11yAnnouncement> {
        std::mem::take(&mut self.pending_announcements)
    }

    // -------------------------------------------------------------------------
    // Property Transitions
    // -------------------------------------------------------------------------

    /// Advance all active property transitions to `now_ms`.
    ///
    /// Marks every changed node's bounds in the damage tracker. Returns `true`
    /// while at least one transition remains in flight (signaling the host to
    /// schedule another animation tick).
    pub fn step_transitions(&mut self, now_ms: u64) -> bool {
        self.now_ms = now_ms;
        let mut any_active = self.step_viewports();
        if self.step_smooth_scrolls(now_ms) {
            any_active = true;
        }
        if self.step_drag_auto_scroll(now_ms) {
            any_active = true;
        }
        let mut damaged_rects = Vec::new();
        let mut refresh_text_ids = Vec::new();
        // Animated transforms move whole subtrees: damage before and after.
        let affine_ids: Vec<NodeId> =
            self.nodes
                .values()
                .filter(|n| {
                    n.transitions.active.iter().any(|a| {
                        matches!(a.prop, TransitionProp::Transform | TransitionProp::Scale)
                    })
                })
                .map(|n| n.id)
                .collect();
        for &id in &affine_ids {
            damaged_rects.push(self.subtree_damage_bounds(id));
        }

        for node in self.nodes.values_mut() {
            if !self.reduced_motion && node.paint_props.progress_sweep {
                any_active = true;
                node.content_rev += 1;
                damaged_rects.push(node.damage_bounds());
            }
            if !node.transitions.has_active() {
                continue;
            }
            let prev_bounds = node.damage_bounds();
            let had_color = node
                .transitions
                .current_value(TransitionProp::Color)
                .is_some();
            let (changed, still_active) = node.transitions.step(now_ms);
            if still_active {
                any_active = true;
            }
            if changed {
                node.content_rev += 1;
                damaged_rects.push(prev_bounds);
                damaged_rects.push(node.damage_bounds());
                if had_color && node.kind == NodeKind::Text {
                    refresh_text_ids.push(node.id);
                }
            }
        }

        for &id in &affine_ids {
            if let Some(node) = self.nodes.get_mut(&id) {
                node.transform_rev += 1;
            }
            self.refresh_affines_below(id);
            damaged_rects.push(self.subtree_damage_bounds(id));
        }
        for r in damaged_rects {
            self.damage.mark_rect(r);
        }
        for id in refresh_text_ids {
            self.refresh_text_caches(id);
        }
        any_active
    }

    // -------------------------------------------------------------------------
    // Internal Helpers
    // -------------------------------------------------------------------------

    fn flush_pending_move(&mut self) {
        if let Some(m) = self.pending_move.take()
            && self.is_live_in_tree(m.node)
            && self.nodes.get(&m.node).is_some_and(SceneNode::is_enabled)
        {
            self.events.push(SceneEvent::PointerMove {
                node: m.node,
                x_frac: m.x_frac,
                y_frac: m.y_frac,
                x_dip: m.x_dip,
                y_dip: m.y_dip,
                button: m.button,
            });
        }
    }

    fn update_hover(&mut self, next: Option<NodeId>) {
        if self.hovered == next {
            return;
        }
        let old_hovered = self.hovered;
        if let Some(old) = old_hovered {
            self.events.push(SceneEvent::HoverChange {
                node: old,
                hovered: false,
            });
        }
        self.hovered = next;
        if let Some(new) = next {
            self.events.push(SceneEvent::HoverChange {
                node: new,
                hovered: true,
            });
        }
        self.sync_interactive_states(old_hovered, None, None);
    }

    fn reconcile_input_state(&mut self) {
        self.validate_marks();
        if let Some(cap) = self.captured
            && !self.is_capture_eligible(cap)
        {
            self.cancel_capture();
        }
        let mut old_focused = None;
        if let Some(f) = self.focused {
            let valid = self.is_live_in_tree(f)
                && self.nodes.get(&f).is_some_and(SceneNode::is_focus_eligible);
            if !valid {
                old_focused = self.focused.take();
                self.events.push(SceneEvent::FocusChange {
                    node: f,
                    focused: false,
                });
            }
        }
        let mut old_hovered = None;
        if let Some(h) = self.hovered
            && !self.is_live_in_tree(h)
        {
            old_hovered = self.hovered.take();
            self.events.push(SceneEvent::HoverChange {
                node: h,
                hovered: false,
            });
        }
        let mut old_pressed = None;
        if let Some(p) = self.pressed
            && (!self.is_live_in_tree(p) || !self.nodes.get(&p).is_some_and(SceneNode::is_enabled))
        {
            old_pressed = self.pressed.take();
        }
        if old_hovered.is_some() || old_pressed.is_some() || old_focused.is_some() {
            self.sync_interactive_states(old_hovered, old_pressed, old_focused);
        }
        if let Some(ime) = self.ime_node {
            let valid = self.is_live_in_tree(ime)
                && self
                    .nodes
                    .get(&ime)
                    .is_some_and(|n| n.kind == NodeKind::TextEdit && n.is_enabled());
            if !valid {
                self.ime_node = None;
            }
        }
    }

    /// Collect `start` and all of its ancestors up to the scene root.
    fn ancestor_chain(&self, start: Option<NodeId>) -> Vec<NodeId> {
        let mut out = Vec::new();
        let mut cur = start;
        let max_depth = self.nodes.len();
        while let Some(id) = cur {
            if out.len() > max_depth || out.contains(&id) {
                break;
            }
            out.push(id);
            cur = self.nodes.get(&id).and_then(|n| n.parent);
        }
        out
    }

    /// Synchronize `is_hovered`, `is_pressed`, `is_focused`, and
    /// `is_disabled_inherited` on affected branches in O(depth) when pointer
    /// hover, press, or focus changes, starting any configured state-paint
    /// transitions and marking exact node damage.
    fn sync_interactive_states(
        &mut self,
        old_hovered: Option<NodeId>,
        old_pressed: Option<NodeId>,
        old_focused: Option<NodeId>,
    ) {
        let Some(root_id) = self.root else {
            return;
        };
        let hovered_chain = self.ancestor_chain(self.hovered);
        let pressed_chain = self.ancestor_chain(self.pressed);
        let mut dirty_branches: Vec<NodeId> = Vec::new();
        for seed in [
            old_hovered,
            self.hovered,
            old_pressed,
            self.pressed,
            old_focused,
            self.focused,
        ] {
            for id in self.ancestor_chain(seed) {
                if !dirty_branches.contains(&id) {
                    dirty_branches.push(id);
                }
            }
        }
        self.sync_interactive_node(
            root_id,
            None,
            &hovered_chain,
            &pressed_chain,
            Some(&dirty_branches),
            false,
        );
    }

    /// Synchronize interactive & inherited disabled state for the entire
    /// subtree rooted at `start_id` (used after `set_children`, `a11y-disabled`,
    /// or `state-inherit` changes).
    fn sync_interactive_states_subtree(&mut self, start_id: NodeId) {
        if !self.nodes.contains_key(&start_id) {
            return;
        }
        let hovered_chain = self.ancestor_chain(self.hovered);
        let pressed_chain = self.ancestor_chain(self.pressed);
        let parent_id = self.nodes.get(&start_id).and_then(|n| n.parent);
        self.sync_interactive_node(
            start_id,
            parent_id,
            &hovered_chain,
            &pressed_chain,
            None,
            true,
        );
    }

    fn sync_interactive_node(
        &mut self,
        node_id: NodeId,
        parent_id: Option<NodeId>,
        hovered_chain: &[NodeId],
        pressed_chain: &[NodeId],
        dirty_branches: Option<&[NodeId]>,
        force_descend: bool,
    ) {
        let parent_info = parent_id.and_then(|pid| {
            self.nodes.get(&pid).map(|p| {
                (
                    pid,
                    p.is_hovered,
                    p.is_pressed,
                    p.is_focused,
                    p.is_effectively_disabled(),
                    p.is_interactive_state_owner(),
                )
            })
        });

        let own_hovered = hovered_chain.contains(&node_id);
        let own_pressed = pressed_chain.contains(&node_id);
        let own_focused = self.window_focused && self.focused == Some(node_id);

        let now_ms = self.now_ms;
        let (children, state_changed, was_active, now_active) = {
            let Some(node) = self.nodes.get_mut(&node_id) else {
                return;
            };
            let (inh_hovered, inh_pressed, inh_focused, inh_disabled) =
                match (node.paint_props.state_inherit, parent_info) {
                    (StateInherit::Parent, Some((_, ph, pp, pf, pd, _))) => (ph, pp, pf, pd),
                    (StateInherit::Auto, Some((pid, ph, pp, pf, pd, p_owner)))
                        if node.kind == NodeKind::Text && node.text_props.has_state_overrides() =>
                    {
                        let h = self.hovered == Some(pid) || (p_owner && ph);
                        let p = self.pressed == Some(pid) || (p_owner && pp);
                        let f =
                            (self.window_focused && self.focused == Some(pid)) || (p_owner && pf);
                        (h, p, f, pd)
                    }
                    _ => (false, false, false, false),
                };

            let next_hovered = own_hovered || inh_hovered;
            let next_pressed = own_pressed || inh_pressed;
            let next_focused = own_focused || inh_focused;
            let next_disabled_inh = inh_disabled;

            let was_active =
                node.is_hovered || node.is_pressed || node.is_focused || node.is_disabled_inherited;
            let now_active = next_hovered || next_pressed || next_focused || next_disabled_inh;
            let state_changed = node.is_hovered != next_hovered
                || node.is_pressed != next_pressed
                || node.is_focused != next_focused
                || node.is_disabled_inherited != next_disabled_inh;

            if state_changed {
                let prev_target_fill = node.target_fill();
                let prev_eff_fill = node.effective_fill().unwrap_or(Color::TRANSPARENT);
                let prev_target_border = node.target_border_color();
                let prev_eff_border = node.effective_border_color().unwrap_or(Color::TRANSPARENT);
                let prev_target_text = node.target_text_color();
                let prev_eff_text = node.effective_text_color();

                node.is_hovered = next_hovered;
                node.is_pressed = next_pressed;
                node.is_focused = next_focused;
                node.is_disabled_inherited = next_disabled_inh;

                let next_target_fill = node.target_fill();
                let next_target_border = node.target_border_color();
                let next_target_text = node.target_text_color();
                let mut visual_changed = false;

                if prev_target_fill != next_target_fill {
                    if let Some(target) = next_target_fill {
                        node.transitions.start_or_retarget(
                            TransitionProp::Fill,
                            AnimValue::Color(prev_eff_fill),
                            AnimValue::Color(target),
                            now_ms,
                        );
                    } else {
                        node.transitions
                            .active
                            .retain(|a| a.prop != TransitionProp::Fill);
                    }
                    visual_changed = true;
                }
                if prev_target_border != next_target_border {
                    if let Some(target) = next_target_border {
                        node.transitions.start_or_retarget(
                            TransitionProp::BorderColor,
                            AnimValue::Color(prev_eff_border),
                            AnimValue::Color(target),
                            now_ms,
                        );
                    } else {
                        node.transitions
                            .active
                            .retain(|a| a.prop != TransitionProp::BorderColor);
                    }
                    visual_changed = true;
                }
                if prev_target_text != next_target_text {
                    node.transitions.start_or_retarget(
                        TransitionProp::Color,
                        AnimValue::Color(prev_eff_text),
                        AnimValue::Color(next_target_text),
                        now_ms,
                    );
                    visual_changed = true;
                }
                if visual_changed {
                    node.content_rev += 1;
                    let bounds = node.damage_bounds();
                    self.damage.mark_rect(bounds);
                }
            }
            (node.children.clone(), state_changed, was_active, now_active)
        };

        for cid in children {
            let should_visit = force_descend
                || state_changed
                || dirty_branches.is_none_or(|b| b.contains(&cid))
                || (was_active || now_active)
                    && self.nodes.get(&cid).is_some_and(|c| {
                        c.is_hovered
                            || c.is_pressed
                            || c.is_focused
                            || c.paint_props.state_inherit == StateInherit::Parent
                            || (c.kind == NodeKind::Text && c.text_props.has_state_overrides())
                    });
            if should_visit {
                self.sync_interactive_node(
                    cid,
                    Some(node_id),
                    hovered_chain,
                    pressed_chain,
                    dirty_branches,
                    force_descend,
                );
            }
        }
    }

    fn is_capture_eligible(&self, id: NodeId) -> bool {
        self.input_open()
            && self.is_live_in_tree(id)
            && self.nodes.get(&id).is_some_and(|n| {
                n.is_enabled()
                    && (n.input_props.capture_pointer == CapturePolicy::OnPress
                        || self.pan_drag.is_some_and(|(canvas, _)| canvas == id)
                        || self.is_drag_source_captured(id))
            })
    }

    /// True if `id` is reachable from `self.root` (or IS `self.root`).
    #[must_use]
    pub fn is_live_in_tree(&self, id: NodeId) -> bool {
        let Some(root) = self.root else {
            return false;
        };
        let mut cur = Some(id);
        let mut depth = 0usize;
        while let Some(nid) = cur {
            if nid == root {
                return self.nodes.contains_key(&root);
            }
            depth += 1;
            if depth > self.nodes.len() {
                return false;
            }
            cur = self.nodes.get(&nid).and_then(|n| n.parent);
        }
        false
    }

    fn is_ancestor_of(&self, ancestor: NodeId, node: NodeId) -> bool {
        let mut cur = self.nodes.get(&node).and_then(|n| n.parent);
        let mut depth = 0usize;
        while let Some(nid) = cur {
            if nid == ancestor {
                return true;
            }
            depth += 1;
            if depth > self.nodes.len() {
                return false;
            }
            cur = self.nodes.get(&nid).and_then(|n| n.parent);
        }
        false
    }

    fn find_ancestor(&self, start: NodeId, pred: impl Fn(&SceneNode) -> bool) -> Option<NodeId> {
        let mut cur = Some(start);
        let mut depth = 0usize;
        while let Some(nid) = cur {
            let node = self.nodes.get(&nid)?;
            if pred(node) {
                return Some(nid);
            }
            depth += 1;
            if depth > self.nodes.len() {
                return None;
            }
            cur = node.parent;
        }
        None
    }

    fn normalized_coords(&self, node_id: NodeId, x_dip: f32, y_dip: f32) -> (f32, f32) {
        let Some(node) = self.nodes.get(&node_id) else {
            return (0.0, 0.0);
        };
        // Fractions are in the node's own (untransformed) layout box.
        let local = untransform_point(
            Point::new(f64::from(x_dip), f64::from(y_dip)),
            node.world_affine(),
        )
        .unwrap_or(Point::new(f64::from(x_dip), f64::from(y_dip)));
        let w = node.abs_rect.width() as f32;
        let h = node.abs_rect.height() as f32;
        let xf = if w > 0.0 {
            ((local.x as f32 - node.abs_rect.x0 as f32) / w).clamp(0.0, 1.0)
        } else {
            0.0
        };
        let yf = if h > 0.0 {
            ((local.y as f32 - node.abs_rect.y0 as f32) / h).clamp(0.0, 1.0)
        } else {
            0.0
        };
        (xf, yf)
    }

    fn offset_subtree_rects(&mut self, node_id: NodeId, dx: f64, dy: f64) {
        let children = {
            let Some(node) = self.nodes.get_mut(&node_id) else {
                return;
            };
            node.base_abs_rect = Rect::new(
                node.base_abs_rect.x0 + dx,
                node.base_abs_rect.y0 + dy,
                node.base_abs_rect.x1 + dx,
                node.base_abs_rect.y1 + dy,
            );
            node.abs_rect = Rect::new(
                node.abs_rect.x0 + dx,
                node.abs_rect.y0 + dy,
                node.abs_rect.x1 + dx,
                node.abs_rect.y1 + dy,
            );
            node.transform_rev += 1;
            node.children.clone()
        };
        for cid in children {
            self.offset_subtree_rects(cid, dx, dy);
        }
    }

    fn offset_subtree_abs_only(&mut self, node_id: NodeId, dx: f64, dy: f64) {
        let children = {
            let Some(node) = self.nodes.get_mut(&node_id) else {
                return;
            };
            node.abs_rect = Rect::new(
                node.abs_rect.x0 + dx,
                node.abs_rect.y0 + dy,
                node.abs_rect.x1 + dx,
                node.abs_rect.y1 + dy,
            );
            node.transform_rev += 1;
            node.children.clone()
        };
        for cid in children {
            self.offset_subtree_abs_only(cid, dx, dy);
        }
    }
}

/// Width available to `id` from its parent: the parent's content box (or the
/// viewport for the root) minus `id`'s own horizontal margins.
fn available_width(
    taffy: &TaffyTree<Option<NodeId>>,
    id_map: &HashMap<NodeId, taffy::NodeId>,
    nodes: &HashMap<NodeId, SceneNode>,
    id: NodeId,
    viewport_w: f32,
) -> f32 {
    let parent_inner = nodes
        .get(&id)
        .and_then(|n| n.parent)
        .and_then(|p| id_map.get(&p))
        .and_then(|&ptid| taffy.layout(ptid).ok())
        .map_or(viewport_w.max(0.0), taffy::Layout::content_box_width);
    let margins = id_map
        .get(&id)
        .and_then(|&tid| taffy.layout(tid).ok())
        .map_or(0.0, |l| l.margin.left + l.margin.right);
    (parent_inner - margins).max(0.0)
}

#[derive(Clone, Copy, Debug)]
enum SyncColTrack {
    Fixed(f32),
    FitContent { min_px: f32, max_px: Option<f32> },
    Flex { min_px: f32, fr: f32 },
}

fn expand_grid_tracks(
    tracks: &[taffy::style::GridTemplateComponent<String>],
) -> Vec<taffy::style::TrackSizingFunction> {
    let mut out = Vec::with_capacity(tracks.len());
    for comp in tracks {
        match comp {
            taffy::style::GridTemplateComponent::Single(t) => out.push(*t),
            taffy::style::GridTemplateComponent::Repeat(rep) => {
                if let taffy::style::RepetitionCount::Count(n) = rep.count {
                    for _ in 0..n {
                        for t in &rep.tracks {
                            if out.len() >= crate::attrs::MAX_GRID_TRACKS {
                                return out;
                            }
                            out.push(*t);
                        }
                    }
                }
            }
        }
    }
    out
}

fn classify_sync_track(track: taffy::style::TrackSizingFunction, avail_w: f32) -> SyncColTrack {
    let min_raw = track.min.into_raw();
    let min_px = match min_raw.tag() {
        taffy::CompactLength::LENGTH_TAG => min_raw.value().max(0.0),
        taffy::CompactLength::PERCENT_TAG => (min_raw.value() * avail_w).max(0.0),
        _ => 0.0,
    };
    let max_raw = track.max.into_raw();
    match max_raw.tag() {
        taffy::CompactLength::LENGTH_TAG => SyncColTrack::Fixed(max_raw.value().max(min_px)),
        taffy::CompactLength::PERCENT_TAG => {
            SyncColTrack::Fixed((max_raw.value() * avail_w).max(min_px))
        }
        taffy::CompactLength::FR_TAG => SyncColTrack::Flex {
            min_px,
            fr: max_raw.value().max(0.001),
        },
        taffy::CompactLength::FIT_CONTENT_PX_TAG => SyncColTrack::FitContent {
            min_px,
            max_px: Some(max_raw.value().max(min_px)),
        },
        taffy::CompactLength::FIT_CONTENT_PERCENT_TAG => SyncColTrack::FitContent {
            min_px,
            max_px: Some((max_raw.value() * avail_w).max(min_px)),
        },
        // `max-content`, `min-content`, or non-fr `auto` all size to content.
        _ => SyncColTrack::FitContent {
            min_px,
            max_px: None,
        },
    }
}

fn hash_sync_spec(tracks: &[taffy::style::TrackSizingFunction], scale: f32, font_rev: u64) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    tracks.len().hash(&mut h);
    for t in tracks {
        t.min.into_raw().tag().hash(&mut h);
        t.min.into_raw().value().to_bits().hash(&mut h);
        t.max.into_raw().tag().hash(&mut h);
        t.max.into_raw().value().to_bits().hash(&mut h);
    }
    scale.to_bits().hash(&mut h);
    font_rev.hash(&mut h);
    h.finish()
}

fn collect_synced_grid_rows(
    nodes: &HashMap<NodeId, SceneNode>,
    id_map: &HashMap<NodeId, taffy::NodeId>,
    node_id: NodeId,
    is_root: bool,
    out: &mut Vec<NodeId>,
) {
    let Some(node) = nodes.get(&node_id) else {
        return;
    };
    if !is_root && node.layout_props.grid_sync {
        // Nested sync scope owns its own descendants.
        return;
    }
    if !is_root && node.layout_props.is_grid() && !node.layout_props.grid_tracks.is_empty() {
        if id_map.contains_key(&node_id) {
            out.push(node_id);
        }
        return;
    }
    for &cid in &node.children {
        collect_synced_grid_rows(nodes, id_map, cid, false, out);
    }
}

/// Intrinsic max-content width (in DIPs) of a cell subtree, using real Parley
/// text measurement plus box padding, borders, gaps, and explicit dimensions.
fn measure_subtree_max_content_width(
    nodes: &HashMap<NodeId, SceneNode>,
    node_id: NodeId,
    has_fonts: bool,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
) -> f32 {
    let Some(node) = nodes.get(&node_id) else {
        return 0.0;
    };
    if node.layout_props.pos == taffy::style::Position::Absolute {
        return 0.0;
    }
    let margin_h = node.layout_props.margin.left + node.layout_props.margin.right;
    let pad_h = node.layout_props.pad.left + node.layout_props.pad.right;
    let border_h = node.paint_props.border_width.left + node.paint_props.border_width.right;
    let explicit_w = if node.layout_props.width.into_raw().tag() == taffy::CompactLength::LENGTH_TAG
    {
        Some(node.layout_props.width.into_raw().value().max(0.0))
    } else {
        None
    };
    if let Some(w) = explicit_w {
        return w + margin_h;
    }
    let min_w = if node.layout_props.min_width.into_raw().tag() == taffy::CompactLength::LENGTH_TAG
    {
        node.layout_props.min_width.into_raw().value().max(0.0)
    } else {
        0.0
    };
    let max_w = if node.layout_props.max_width.into_raw().tag() == taffy::CompactLength::LENGTH_TAG
    {
        Some(node.layout_props.max_width.into_raw().value().max(0.0))
    } else {
        None
    };

    let inner_w = match node.kind {
        NodeKind::Text => {
            let sz = measure_text_node(
                node,
                Size::NONE,
                Size {
                    width: AvailableSpace::MaxContent,
                    height: AvailableSpace::MaxContent,
                },
                has_fonts,
                font_cx,
                layout_cx,
            );
            sz.width
        }
        NodeKind::TextEdit => {
            let sz = measure_text_edit_node(
                node,
                Size::NONE,
                Size {
                    width: AvailableSpace::MaxContent,
                    height: AvailableSpace::MaxContent,
                },
            );
            sz.width
        }
        NodeKind::Image => node.image.as_ref().map_or(0.0, |img| img.width as f32),
        NodeKind::Box | NodeKind::Scroll => {
            let mut acc = 0.0f32;
            let mut rel_count = 0usize;
            let is_row = node.layout_props.dir == LayoutDir::Row && !node.layout_props.is_grid();
            let gap = node.layout_props.col_gap.unwrap_or(node.layout_props.gap);
            for &cid in &node.children {
                if nodes
                    .get(&cid)
                    .is_none_or(|c| c.layout_props.pos == taffy::style::Position::Absolute)
                {
                    continue;
                }
                let cw =
                    measure_subtree_max_content_width(nodes, cid, has_fonts, font_cx, layout_cx);
                if is_row {
                    if rel_count > 0 {
                        acc += gap;
                    }
                    acc += cw;
                    rel_count += 1;
                } else {
                    acc = acc.max(cw);
                }
            }
            acc
        }
        NodeKind::Shape | NodeKind::Canvas | NodeKind::Layer => 0.0,
    };

    let mut total = (inner_w + pad_h + border_h).max(min_w);
    if let Some(m) = max_w {
        total = total.min(m);
    }
    total + margin_h
}

/// Resolve synchronized pixel track widths from column kinds, watermarks, and
/// available inner width `avail_w`. When `scrolls_x` is `true`, `FitContent`
/// columns keep their measured width (clamped by `max_px`) so the container
/// scrolls horizontally instead of truncating them to fit `avail_w`.
fn distribute_synced_columns(
    kinds: &[SyncColTrack],
    watermarks: &[f32],
    avail_w: f32,
    scrolls_x: bool,
) -> Vec<f32> {
    let n = kinds.len();
    let mut widths = vec![0.0f32; n];
    let mut sum_fixed_and_fit = 0.0f32;
    let mut sum_flex_min = 0.0f32;
    let mut flex_indices = Vec::new();

    for (j, &kind) in kinds.iter().enumerate() {
        match kind {
            SyncColTrack::Fixed(px) => {
                widths[j] = px;
                sum_fixed_and_fit += px;
            }
            SyncColTrack::FitContent { min_px, max_px } => {
                let mut desired = watermarks.get(j).copied().unwrap_or(0.0).ceil().max(min_px);
                if let Some(m) = max_px {
                    desired = desired.min(m.max(min_px));
                }
                widths[j] = desired;
                sum_fixed_and_fit += desired;
            }
            SyncColTrack::Flex { min_px, .. } => {
                widths[j] = min_px;
                sum_flex_min += min_px;
                flex_indices.push(j);
            }
        }
    }

    if sum_fixed_and_fit + sum_flex_min <= avail_w {
        if !flex_indices.is_empty() {
            // Water-filling: distribute remaining width by `fr` while honoring
            // every flex column's `min_px`.
            let mut remaining = (avail_w - sum_fixed_and_fit).max(0.0);
            let mut active = flex_indices;
            loop {
                let total_fr: f32 = active
                    .iter()
                    .map(|&j| match kinds[j] {
                        SyncColTrack::Flex { fr, .. } => fr,
                        _ => 0.0,
                    })
                    .sum();
                if total_fr <= 0.0 || active.is_empty() {
                    break;
                }
                // All shares in one pass use the same budget and total weight.
                // Deducting a minimum early would bias the later columns.
                let budget = remaining;
                let mut locked_any = false;
                active.retain(|&j| {
                    if let SyncColTrack::Flex { min_px, fr } = kinds[j] {
                        let share = budget * (fr / total_fr);
                        if share < min_px {
                            widths[j] = min_px;
                            remaining = (remaining - min_px).max(0.0);
                            locked_any = true;
                            return false;
                        }
                    }
                    true
                });
                if !locked_any {
                    for &j in &active {
                        if let SyncColTrack::Flex { min_px, fr } = kinds[j] {
                            widths[j] = (remaining * (fr / total_fr)).max(min_px);
                        }
                    }
                    break;
                }
            }
        }
    } else if !scrolls_x {
        // Narrow non-scrolling container: lock flex columns at `min_px` and
        // shrink only the slack above `min_px` on `FitContent` columns proportionally.
        let excess = (sum_fixed_and_fit + sum_flex_min) - avail_w;
        let shrinkable: f32 = kinds
            .iter()
            .enumerate()
            .filter_map(|(j, k)| match *k {
                SyncColTrack::FitContent { min_px, .. } => Some((widths[j] - min_px).max(0.0)),
                _ => None,
            })
            .sum();
        if shrinkable > 0.0 {
            let keep_ratio = (1.0 - (excess / shrinkable).min(1.0)).max(0.0);
            for (j, k) in kinds.iter().enumerate() {
                if let SyncColTrack::FitContent { min_px, .. } = *k {
                    let slack = (widths[j] - min_px).max(0.0);
                    widths[j] = (min_px + slack * keep_ratio).floor().max(min_px);
                }
            }
        }
    }
    widths
}

/// Synchronize content-fitting grid columns across header + mounted rows inside
/// every `layout-grid-sync="true"` container. Returns `true` if any grid's
/// tracks were rewritten and a second Taffy pass is needed.
#[allow(clippy::too_many_arguments)]
fn resolve_synced_grid_columns(
    taffy: &mut TaffyTree<Option<NodeId>>,
    id_map: &HashMap<NodeId, taffy::NodeId>,
    nodes: &HashMap<NodeId, SceneNode>,
    has_fonts: bool,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
    synced_grids: &mut HashMap<NodeId, SyncedGridState>,
    scale: f32,
    font_rev: u64,
) -> bool {
    synced_grids.retain(|id, _| nodes.contains_key(id));
    let mut scopes: Vec<NodeId> = id_map
        .keys()
        .copied()
        .filter(|id| nodes.get(id).is_some_and(|n| n.layout_props.grid_sync))
        .collect();
    if scopes.is_empty() {
        return false;
    }
    scopes.sort_unstable();

    let mut any_changed = false;
    for scope_id in scopes {
        let Some(&scope_tid) = id_map.get(&scope_id) else {
            continue;
        };
        let Ok(scope_layout) = taffy.layout(scope_tid) else {
            continue;
        };
        let avail_w = scope_layout.content_box_width().max(0.0);
        if avail_w <= 0.0 {
            continue;
        }

        let mut grid_rows = Vec::new();
        collect_synced_grid_rows(nodes, id_map, scope_id, true, &mut grid_rows);
        if grid_rows.is_empty() {
            continue;
        }

        let ref_template = &nodes[&grid_rows[0]].layout_props.grid_tracks;
        let flat_tracks = expand_grid_tracks(ref_template);
        if flat_tracks.is_empty() {
            continue;
        }
        let kinds: Vec<SyncColTrack> = flat_tracks
            .iter()
            .map(|&t| classify_sync_track(t, avail_w))
            .collect();
        let scrolls_x = matches!(
            nodes[&scope_id].scroll_props.axis,
            ScrollAxis::X | ScrollAxis::Both
        );
        let has_fit = kinds
            .iter()
            .any(|k| matches!(k, SyncColTrack::FitContent { .. }));
        if !has_fit {
            let min_required: f32 = kinds
                .iter()
                .map(|k| match *k {
                    SyncColTrack::Fixed(px) => px,
                    SyncColTrack::FitContent { min_px, .. } | SyncColTrack::Flex { min_px, .. } => {
                        min_px
                    }
                })
                .sum();
            if !scrolls_x || min_required <= avail_w {
                continue;
            }
        }

        let matching_rows: Vec<NodeId> = grid_rows
            .into_iter()
            .filter(|id| {
                nodes
                    .get(id)
                    .is_some_and(|n| &n.layout_props.grid_tracks == ref_template)
            })
            .collect();
        if matching_rows.is_empty() {
            continue;
        }

        let num_cols = kinds.len();
        let mut measured = vec![0.0f32; num_cols];
        for &row_id in &matching_rows {
            let Some(row_node) = nodes.get(&row_id) else {
                continue;
            };
            for (j, &cell_id) in row_node.children.iter().take(num_cols).enumerate() {
                if matches!(kinds[j], SyncColTrack::FitContent { .. }) {
                    let w = measure_subtree_max_content_width(
                        nodes, cell_id, has_fonts, font_cx, layout_cx,
                    );
                    measured[j] = measured[j].max(w);
                }
            }
        }

        let spec_hash = hash_sync_spec(&flat_tracks, scale, font_rev);
        let state = synced_grids.entry(scope_id).or_default();
        if state.spec_hash != spec_hash || state.watermarks.len() != num_cols {
            state.spec_hash = spec_hash;
            state.watermarks = vec![0.0; num_cols];
        }
        for j in 0..num_cols {
            if matches!(kinds[j], SyncColTrack::FitContent { .. }) {
                state.watermarks[j] = state.watermarks[j].max(measured[j]);
            }
        }

        let resolved = distribute_synced_columns(&kinds, &state.watermarks, avail_w, scrolls_x);
        let sum: f32 = resolved.iter().sum();
        let overflows_x = sum > avail_w + 0.5;
        let locked_tracks: Vec<taffy::style::GridTemplateComponent<String>> = resolved
            .iter()
            .enumerate()
            .map(|(j, &w)| {
                if !overflows_x && matches!(kinds[j], SyncColTrack::Flex { .. }) {
                    taffy::style::GridTemplateComponent::Single(flat_tracks[j])
                } else {
                    taffy::style_helpers::length(w)
                }
            })
            .collect();

        for row_id in matching_rows {
            if let Some(&tid) = id_map.get(&row_id)
                && let Ok(mut style) = taffy.style(tid).cloned()
            {
                style.grid_template_columns = locked_tracks.clone();
                // Scroll extent comes from the row box, not its overflowing
                // children. Only lock `min_size.width` on true horizontal overflow
                // so fitting tables stay responsive across pass 2 without bloating.
                if scrolls_x && overflows_x {
                    style.min_size.width = taffy::style_helpers::length(sum);
                }
                let _ = taffy.set_style(tid, style);
                any_changed = true;
            }
        }
    }
    any_changed
}

/// `taffy` measure function for scene leaves (text, text-edit, and fixed boxes).
fn measure_scene_node(
    nodes: &HashMap<NodeId, SceneNode>,
    has_fonts: bool,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
    inputs: &taffy::LayoutInput,
    node_ctx: Option<&mut Option<NodeId>>,
    style: &taffy::Style,
) -> taffy::LayoutOutput {
    let Some(scene_id) = node_ctx.and_then(|opt| *opt) else {
        return taffy::LayoutOutput::from_outer_size(Size::ZERO);
    };
    let Some(node) = nodes.get(&scene_id) else {
        return taffy::LayoutOutput::from_outer_size(Size::ZERO);
    };
    let size = match node.kind {
        NodeKind::Text => measure_text_node(
            node,
            inputs.known_dimensions,
            inputs.available_space,
            has_fonts,
            font_cx,
            layout_cx,
        ),
        NodeKind::TextEdit => {
            measure_text_edit_node(node, inputs.known_dimensions, inputs.available_space)
        }
        NodeKind::Image => {
            measure_image_node(node, inputs.known_dimensions, inputs.available_space, style)
        }
        _ => {
            use taffy::MaybeResolve;
            let avail_w = match inputs.available_space.width {
                AvailableSpace::Definite(w) => Some(w),
                _ => None,
            };
            let avail_h = match inputs.available_space.height {
                AvailableSpace::Definite(h) => Some(h),
                _ => None,
            };
            Size {
                width: inputs
                    .known_dimensions
                    .width
                    .or_else(|| style.size.width.maybe_resolve(avail_w, |_, _| 0.0))
                    .unwrap_or(0.0),
                height: inputs
                    .known_dimensions
                    .height
                    .or_else(|| style.size.height.maybe_resolve(avail_h, |_, _| 0.0))
                    .unwrap_or(0.0),
            }
        }
    };
    taffy::LayoutOutput::from_outer_size(size)
}

/// Start of a transform loop: the identity, about the target's origin.
fn loop_origin(target: Transform2D) -> Transform2D {
    Transform2D {
        origin_x_frac: target.origin_x_frac,
        origin_y_frac: target.origin_y_frac,
        ..Transform2D::IDENTITY
    }
}

/// Parse `shape-path` SVG path data once; empty or invalid data draws nothing.
fn parse_shape_path(value: &str) -> Option<BezPath> {
    if value.trim().is_empty() {
        return None;
    }
    BezPath::from_svg(value).ok()
}

/// Map a point through the inverse of `affine`; `None` when the transform is
/// degenerate (zero scale collapses the node, so nothing can hit it).
fn untransform_point(pt: Point, affine: Affine) -> Option<Point> {
    if affine == Affine::IDENTITY {
        return Some(pt);
    }
    let det = affine.determinant();
    if !det.is_finite() || det.abs() < 1e-12 {
        return None;
    }
    Some(affine.inverse() * pt)
}

/// Whether `pt` (in the node's untransformed layout space) hits the node
/// itself under its `pick` policy. `inside_box` is the layout-box test.
fn point_hits_node(node: &SceneNode, pt: Point, inside_box: bool) -> bool {
    let path = (node.kind == NodeKind::Shape && node.shape_props.kind == ShapeKind::Path)
        .then_some(node.shape_path.as_ref())
        .flatten();
    let hits_fill = || match path {
        Some(path) => path_fill_contains(path, node, pt),
        None => inside_box,
    };
    let hits_stroke = || match path {
        Some(path) => path_stroke_contains(path, node, pt),
        None => inside_box,
    };
    match node.input_props.pick {
        PickMode::None => false,
        PickMode::Bounds => inside_box,
        PickMode::Fill => hits_fill(),
        PickMode::Stroke => hits_stroke(),
        PickMode::Auto | PickMode::VisiblePainted => match path {
            Some(_) => {
                let filled =
                    node.effective_fill().is_some() || node.paint_props.fill_gradient.is_some();
                let stroked =
                    node.shape_props.stroke_color.is_some() && node.shape_props.stroke_width > 0.0;
                (filled && hits_fill()) || (stroked && hits_stroke())
            }
            None if node.kind == NodeKind::Shape && node.shape_props.kind == ShapeKind::Path => {
                false
            }
            None => inside_box,
        },
    }
}

/// Exact fill test of a `shape-path` (drawn relative to the node origin).
fn path_fill_contains(path: &BezPath, node: &SceneNode, pt: Point) -> bool {
    let local = Point::new(pt.x - node.abs_rect.x0, pt.y - node.abs_rect.y0);
    let winding = path.winding(local);
    match node.shape_props.fill_rule {
        FillRule::NonZero => winding != 0,
        FillRule::EvenOdd => winding % 2 != 0,
    }
}

/// Whether `pt` lies within half the stroke width of a `shape-path` outline.
fn path_stroke_contains(path: &BezPath, node: &SceneNode, pt: Point) -> bool {
    use kurbo::ParamCurveNearest;
    let half = f64::from(node.shape_props.stroke_width) * 0.5;
    if half <= 0.0 {
        return false;
    }
    let local = Point::new(pt.x - node.abs_rect.x0, pt.y - node.abs_rect.y0);
    let limit = half * half;
    path.segments()
        .any(|seg| seg.nearest(local, 1e-3).distance_sq <= limit)
}

fn point_in_node_bounds(node: &SceneNode, pt: Point) -> bool {
    let rect = node.abs_rect;
    if rect.width() <= 0.0 || rect.height() <= 0.0 {
        return false;
    }
    if node.kind == NodeKind::Shape && node.shape_props.kind == ShapeKind::Circle {
        let cx = (rect.x0 + rect.x1) * 0.5;
        let cy = (rect.y0 + rect.y1) * 0.5;
        let r = rect.width().min(rect.height()) * 0.5;
        let dx = pt.x - cx;
        let dy = pt.y - cy;
        return dx * dx + dy * dy <= r * r;
    }
    let radius = f64::from(node.effective_radius());
    if radius > 0.0 {
        let max_r = (rect.width().min(rect.height()) * 0.5).max(0.0);
        let rr = RoundedRect::from_rect(rect, radius.min(max_r));
        rr.winding(pt) != 0
    } else {
        rect.contains(pt)
    }
}

fn make_premul_pixmap(w16: u16, h16: u16, pixels: Vec<u8>) -> Pixmap {
    if pixels.capacity().is_multiple_of(4) {
        Pixmap::from_parts(
            pixels,
            w16,
            h16,
            PixelMetadata::new(ImageAlphaType::AlphaPremultiplied, true),
        )
    } else {
        let mut pm = Pixmap::new(w16, h16);
        pm.data_as_u8_slice_mut().copy_from_slice(&pixels);
        pm.set_may_have_transparency(true);
        pm
    }
}

fn measure_text_node(
    node: &SceneNode,
    known_dims: Size<Option<f32>>,
    avail_space: Size<AvailableSpace>,
    has_fonts: bool,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
) -> Size<f32> {
    let max_advance = match node.text_props.wrap {
        TextWrap::Wrap => known_dims.width.or(match avail_space.width {
            AvailableSpace::Definite(w) => Some(w.max(0.0)),
            AvailableSpace::MinContent => Some(0.0),
            AvailableSpace::MaxContent => None,
        }),
        TextWrap::Nowrap | TextWrap::Ellipsis => None,
    };

    let layout = build_parley_text_layout(
        font_cx,
        layout_cx,
        &node.text_content,
        &node.text_props,
        node.effective_text_color(),
        max_advance,
        1.0,
    );

    let mut w = layout.full_width().max(layout.width()).ceil();
    if has_fonts
        && !node.text_content.is_empty()
        && matches!(node.text_props.wrap, TextWrap::Nowrap | TextWrap::Ellipsis)
    {
        // Reserve 1 DIP headroom so DirectWrite/Parley subpixel rounding at
        // fractional DPI scales never triggers ellipsis truncation on intrinsic labels.
        w += 1.0;
    }
    let mut h = layout.height().ceil();

    // Deterministic fallback when no fonts are registered in `FontContext`
    // (e.g. headless pure-crate tests without OS font discovery).
    if !has_fonts && !node.text_content.is_empty() && (w <= 0.0 || h <= 0.0) {
        let chars = node.text_content.chars().count() as f32;
        let est_w = (chars * node.text_props.font_size * 0.55).ceil();
        let line_h = node
            .text_props
            .line_height
            .unwrap_or(node.text_props.font_size * 1.3)
            .ceil();
        match max_advance {
            Some(max_w) if max_w > 0.0 && est_w > max_w => {
                let lines = (est_w / max_w).ceil().max(1.0);
                w = max_w;
                h = lines * line_h;
            }
            _ => {
                w = est_w;
                h = line_h;
            }
        }
    }

    let min_h = node
        .text_props
        .line_height
        .unwrap_or(node.text_props.font_size);

    Size {
        width: known_dims.width.unwrap_or(w),
        height: known_dims.height.unwrap_or(h.max(min_h)),
    }
}

fn measure_text_edit_node(
    node: &SceneNode,
    known_dims: Size<Option<f32>>,
    avail_space: Size<AvailableSpace>,
) -> Size<f32> {
    let gutter_w = node_gutter_width(node);
    let default_w = match avail_space.width {
        AvailableSpace::Definite(w) => w.max(0.0),
        AvailableSpace::MinContent => 0.0,
        AvailableSpace::MaxContent => 180.0 + gutter_w,
    };
    let line_h = (node.text_edit_props.font_size * 1.4).ceil();
    let pad_v = node.layout_props.pad.top + node.layout_props.pad.bottom;
    let default_h = if node.text_edit_props.multiline {
        (line_h * 3.0) + pad_v
    } else {
        line_h + pad_v
    };
    Size {
        width: known_dims.width.unwrap_or(default_w),
        height: known_dims.height.unwrap_or(default_h),
    }
}

fn measure_image_node(
    node: &SceneNode,
    known_dims: Size<Option<f32>>,
    avail_space: Size<AvailableSpace>,
    style: &taffy::Style,
) -> Size<f32> {
    use taffy::MaybeResolve;
    let avail_w = match avail_space.width {
        AvailableSpace::Definite(w) => Some(w),
        _ => None,
    };
    let avail_h = match avail_space.height {
        AvailableSpace::Definite(h) => Some(h),
        _ => None,
    };
    let width = known_dims
        .width
        .or_else(|| style.size.width.maybe_resolve(avail_w, |_, _| 0.0));
    let height = known_dims
        .height
        .or_else(|| style.size.height.maybe_resolve(avail_h, |_, _| 0.0));

    let Some(img) = node.image.as_ref() else {
        return Size {
            width: width.unwrap_or(0.0).max(0.0),
            height: height.unwrap_or(0.0).max(0.0),
        };
    };

    let nat_w = img.width as f32;
    let nat_h = img.height as f32;
    let pad_h = node.layout_props.pad.left
        + node.layout_props.pad.right
        + node.paint_props.border_width.left
        + node.paint_props.border_width.right;
    let pad_v = node.layout_props.pad.top
        + node.layout_props.pad.bottom
        + node.paint_props.border_width.top
        + node.paint_props.border_width.bottom;

    match (width, height) {
        (Some(w), Some(h)) => Size {
            width: w.max(0.0),
            height: h.max(0.0),
        },
        (Some(w), None) => {
            let w = w.max(0.0);
            let inner_w = (w - pad_h).max(0.0);
            let inner_h = if nat_w > 0.0 {
                inner_w * (nat_h / nat_w)
            } else {
                0.0
            };
            Size {
                width: w,
                height: inner_h + pad_v,
            }
        }
        (None, Some(h)) => {
            let h = h.max(0.0);
            let inner_h = (h - pad_v).max(0.0);
            let inner_w = if nat_h > 0.0 {
                inner_h * (nat_w / nat_h)
            } else {
                0.0
            };
            Size {
                width: inner_w + pad_h,
                height: h,
            }
        }
        (None, None) => Size {
            width: nat_w + pad_h,
            height: nat_h + pad_v,
        },
    }
}

const TABULAR_NUMS_FEATURES: [FontFeature; 1] = [FontFeature::new(Tag::new(b"tnum"), 1)];
const ELLIPSIS: &str = "\u{2026}";
const ELLIPSIS_EPSILON: f32 = 0.5;

/// Build a single-line Parley layout for `TextWrap::Ellipsis`.
///
/// Lays out the full text first with `max_advance = None`. When `avail_w > 0.0`
/// and the full layout exceeds `avail_w + 0.5`, binary-searches valid UTF-8
/// `char` boundaries (trimming trailing whitespace before `"…"`) for the
/// longest prefix + `"…"` that fits within `avail_w + 0.5`. Falls back to
/// `"…"` if it fits, or `""` otherwise.
///
/// Returns `(layout, truncated_text)` where `truncated_text` is `Some(s)` only
/// when truncation occurred.
#[allow(clippy::too_many_arguments)]
fn build_ellipsis_text_layout(
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
    text: &str,
    props: &TextProps,
    color: Color,
    avail_w: f32,
    scale: f32,
) -> (Layout<ColorBrush>, Option<String>) {
    let full_layout = build_parley_text_layout(font_cx, layout_cx, text, props, color, None, scale);
    let max_w = avail_w + ELLIPSIS_EPSILON;
    if avail_w <= 0.0 || full_layout.width() <= max_w {
        return (full_layout, None);
    }

    let char_ends: Vec<usize> = text
        .char_indices()
        .map(|(idx, ch)| idx + ch.len_utf8())
        .collect();
    if char_ends.is_empty() {
        return (full_layout, None);
    }

    // Binary search over k in 0..char_ends.len() for the longest prefix such
    // that `format!("{prefix}…")` fits within `max_w`. k = 0 tests bare `"…"`.
    let mut lo: usize = 0;
    let mut hi: usize = char_ends.len();
    let mut best: Option<(Layout<ColorBrush>, String)> = None;
    let mut candidate = String::with_capacity(text.len() + ELLIPSIS.len());

    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        candidate.clear();
        if mid > 0 {
            let prefix = text[..char_ends[mid - 1]].trim_end();
            candidate.push_str(prefix);
        }
        candidate.push_str(ELLIPSIS);

        let layout =
            build_parley_text_layout(font_cx, layout_cx, &candidate, props, color, None, scale);
        if layout.width() <= max_w {
            best = Some((layout, candidate.clone()));
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    if let Some((layout, truncated)) = best {
        (layout, Some(truncated))
    } else {
        let empty = build_parley_text_layout(font_cx, layout_cx, "", props, color, None, scale);
        (empty, Some(String::new()))
    }
}

pub(crate) fn build_parley_text_layout(
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
    text: &str,
    props: &TextProps,
    color: Color,
    max_advance: Option<f32>,
    scale: f32,
) -> Layout<ColorBrush> {
    let stack = resolve_font_stack(&props.font_family, props.font_size);
    let mut builder = layout_cx.ranged_builder(font_cx, text, scale, true);
    builder.push_default(StyleProperty::FontFamily(FontFamily::from(stack.as_str())));
    builder.push_default(StyleProperty::FontSize(props.font_size.max(1.0)));
    builder.push_default(StyleProperty::FontWeight(FontWeight::new(f32::from(
        props.font_weight,
    ))));
    if let Some(lh) = props.line_height {
        builder.push_default(StyleProperty::LineHeight(LineHeight::Absolute(lh)));
    }
    if props.italic {
        builder.push_default(StyleProperty::FontStyle(FontStyle::Italic));
    }
    if props.tabular {
        builder.push_default(StyleProperty::FontFeatures(FontFeatures::from(
            &TABULAR_NUMS_FEATURES,
        )));
    }
    builder.push_default(StyleProperty::Brush(ColorBrush(color)));
    let mut layout = builder.build(text);
    let alignment = match props.align {
        TextAlign::Start => Alignment::Start,
        TextAlign::Center => Alignment::Center,
        TextAlign::End => Alignment::End,
    };
    layout.set_alignment(alignment, AlignmentOptions::default());
    layout.break_all_lines(max_advance);
    layout
}

fn node_gutter_width(node: &SceneNode) -> f32 {
    let text = node.text_edit.as_ref().map_or(
        node.text_edit_props.value.as_str(),
        TextEditState::displayed_text,
    );
    text_edit_gutter_width(&node.text_edit_props, text)
}

fn update_text_edit_width_for_gutter(
    node: &mut SceneNode,
    prev_gutter: f32,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
) -> bool {
    let next_gutter = node_gutter_width(node);
    if (next_gutter - prev_gutter).abs() <= f32::EPSILON {
        return false;
    }
    let width = node.abs_rect.width() as f32;
    if width > 0.0
        && let Some(edit) = node.text_edit.as_mut()
    {
        let pad_h = node.layout_props.pad.left + node.layout_props.pad.right;
        let inner_w = (width - pad_h - next_gutter).max(1.0);
        edit.set_layout_metrics(Some(inner_w), 1.0, font_cx, layout_cx);
    }
    true
}

fn apply_node_text_edit_props(
    node: &mut SceneNode,
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
) {
    if let Some(edit) = node.text_edit.as_mut() {
        let mut effective = node.text_edit_props.clone();
        effective.read_only = effective.read_only || node.a11y.read_only;
        edit.apply_props(&effective, font_cx, layout_cx);
    }
}

#[cfg(test)]
mod state_paint_tests {
    use super::*;

    fn rgba_at(frame: &crate::render::RenderedFrame, x: u32, y: u32) -> [u8; 4] {
        let idx = ((y * frame.width + x) * 4) as usize;
        [
            frame.pixels[idx],
            frame.pixels[idx + 1],
            frame.pixels[idx + 2],
            frame.pixels[idx + 3],
        ]
    }

    #[test]
    fn state_paint_precedence_disabled_pressed_hovered_focused_base() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        scene.create_node(root, NodeKind::Box);
        scene.set_root(Some(root));
        scene.set_attr(root, "layout-w", "100");
        scene.set_attr(root, "layout-h", "40");
        scene.set_attr(root, "focusable", "true");
        scene.set_attr(root, "capture-pointer", "on-press");
        scene.set_attr(root, "fill", "#102030FF");
        scene.set_attr(root, "focus-fill", "#405060FF");
        scene.set_attr(root, "hover-fill", "#20AA20FF");
        scene.set_attr(root, "pressed-fill", "#CC3311FF");
        scene.set_attr(root, "disabled-fill", "#777777FF");
        scene.set_attr(root, "border-width", "2");
        scene.set_attr(root, "border-color", "#010203FF");
        scene.set_attr(root, "focus-border-color", "#040506FF");
        scene.set_attr(root, "hover-border-color", "#070809FF");
        scene.set_attr(root, "pressed-border-color", "#0A0B0CFF");
        scene.set_attr(root, "disabled-border-color", "#0D0E0FFF");
        scene.layout(100.0, 40.0, 1.0);
        scene.clear_damage();

        // Base state
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#102030FF")
        );
        assert_eq!(
            scene.node(root).unwrap().effective_border_color(),
            parse_color("#010203FF")
        );
        let base_frame = scene.render_rgba(100, 40);
        assert_eq!(rgba_at(&base_frame, 50, 20), [0x10, 0x20, 0x30, 0xFF]);

        // Focused > Base
        assert!(scene.set_focus(Some(root)));
        assert!(scene.node(root).unwrap().is_focused);
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#405060FF")
        );
        assert_eq!(
            scene.node(root).unwrap().effective_border_color(),
            parse_color("#040506FF")
        );

        // Hovered > Focused
        scene.clear_damage();
        scene.pointer_move(50.0, 20.0, PointerButton::None);
        assert!(scene.damage().is_dirty());
        assert!(scene.node(root).unwrap().is_hovered);
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#20AA20FF")
        );
        assert_eq!(
            scene.node(root).unwrap().effective_border_color(),
            parse_color("#070809FF")
        );
        let hover_frame = scene.render_rgba(100, 40);
        assert_eq!(rgba_at(&hover_frame, 50, 20), [0x20, 0xAA, 0x20, 0xFF]);

        // Pressed > Hovered
        scene.clear_damage();
        scene.pointer_down(50.0, 20.0, PointerButton::Primary);
        assert!(scene.damage().is_dirty());
        assert!(scene.node(root).unwrap().is_pressed);
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#CC3311FF")
        );
        assert_eq!(
            scene.node(root).unwrap().effective_border_color(),
            parse_color("#0A0B0CFF")
        );
        let pressed_frame = scene.render_rgba(100, 40);
        assert_eq!(rgba_at(&pressed_frame, 50, 20), [0xCC, 0x33, 0x11, 0xFF]);

        // Disabled > Pressed > Hovered > Focused
        scene.clear_damage();
        scene.set_attr(root, "a11y-disabled", "true");
        assert!(scene.damage().is_dirty());
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#777777FF")
        );
        assert_eq!(
            scene.node(root).unwrap().effective_border_color(),
            parse_color("#0D0E0FFF")
        );
        let disabled_frame = scene.render_rgba(100, 40);
        assert_eq!(rgba_at(&disabled_frame, 50, 20), [0x77, 0x77, 0x77, 0xFF]);

        // Re-enabling returns to hovered (since pointer is still over it, press was cancelled)
        scene.set_attr(root, "a11y-disabled", "false");
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#20AA20FF")
        );

        // Pointer leave returns to base
        scene.pointer_leave();
        assert_eq!(
            scene.node(root).unwrap().effective_fill(),
            parse_color("#102030FF")
        );
    }

    #[test]
    fn parent_state_inherits_to_child_text_and_explicit_inherit_without_sibling_leak() {
        let mut scene = Scene::new();
        let container = NodeId(1);
        let btn_a = NodeId(2);
        let label_a = NodeId(3);
        let badge_a = NodeId(4);
        let opt_out_text = NodeId(5);
        let sibling_text = NodeId(6);

        for (id, kind) in [
            (container, NodeKind::Box),
            (btn_a, NodeKind::Box),
            (label_a, NodeKind::Text),
            (badge_a, NodeKind::Box),
            (opt_out_text, NodeKind::Text),
            (sibling_text, NodeKind::Text),
        ] {
            scene.create_node(id, kind);
        }
        scene.set_root(Some(container));
        scene.set_attr(container, "layout-dir", "column");
        scene.set_attr(container, "layout-w", "200");
        scene.set_attr(container, "layout-h", "120");

        scene.set_attr(btn_a, "layout-dir", "row");
        scene.set_attr(btn_a, "layout-w", "200");
        scene.set_attr(btn_a, "layout-h", "50");
        scene.set_attr(btn_a, "layout-pad", "10");
        scene.set_attr(btn_a, "capture-pointer", "on-press");
        scene.set_attr(btn_a, "focusable", "true");
        scene.set_attr(btn_a, "fill", "#111111FF");
        scene.set_attr(btn_a, "hover-fill", "#222222FF");
        scene.set_attr(btn_a, "pressed-fill", "#333333FF");
        scene.set_attr(btn_a, "disabled-fill", "#444444FF");

        // Auto-inheriting child `prim-text` (has state color overrides)
        scene.set_attr(label_a, "color", "#FFFFFFFF");
        scene.set_attr(label_a, "hover-color", "#00FF00FF");
        scene.set_attr(label_a, "pressed-color", "#FF0000FF");
        scene.set_attr(label_a, "disabled-color", "#888888FF");
        scene.set_attr(label_a, "focus-color", "#0000FFFF");
        scene.set_text(label_a, "Save");

        // Explicit `state-inherit="parent"` box inside button
        scene.set_attr(badge_a, "layout-w", "20");
        scene.set_attr(badge_a, "layout-h", "20");
        scene.set_attr(badge_a, "state-inherit", "parent");
        scene.set_attr(badge_a, "fill", "#AAAAAAFF");
        scene.set_attr(badge_a, "hover-fill", "#BBBBBBFF");
        scene.set_attr(badge_a, "pressed-fill", "#CCCCCCFF");

        // Explicit `state-inherit="none"` child `prim-text`
        scene.set_attr(opt_out_text, "state-inherit", "none");
        scene.set_attr(opt_out_text, "color", "#FFFFFFFF");
        scene.set_attr(opt_out_text, "hover-color", "#00FF00FF");
        scene.set_text(opt_out_text, "Static");

        // Sibling `prim-text` under non-interactive `container`
        scene.set_attr(sibling_text, "layout-h", "40");
        scene.set_attr(sibling_text, "color", "#EEEEEEFF");
        scene.set_attr(sibling_text, "hover-color", "#FF00FFFF");
        scene.set_text(sibling_text, "Other");

        scene.set_children(btn_a, &[label_a, badge_a, opt_out_text]);
        scene.set_children(container, &[btn_a, sibling_text]);
        scene.layout(200.0, 120.0, 1.0);

        // Hover over btn_a padding (x=5, y=5): btn_a is directly hovered.
        scene.pointer_move(5.0, 5.0, PointerButton::None);
        assert_eq!(
            scene.node(btn_a).unwrap().effective_fill(),
            parse_color("#222222FF")
        );
        assert_eq!(
            scene.node(label_a).unwrap().effective_text_color(),
            parse_color("#00FF00FF").unwrap()
        );
        assert_eq!(
            scene.node(badge_a).unwrap().effective_fill(),
            parse_color("#BBBBBBFF")
        );
        // Opt-out child does not inherit parent hover.
        assert_eq!(
            scene.node(opt_out_text).unwrap().effective_text_color(),
            parse_color("#FFFFFFFF").unwrap()
        );
        // Sibling text under container must NOT falsely hover!
        assert_eq!(
            scene.node(sibling_text).unwrap().effective_text_color(),
            parse_color("#EEEEEEFF").unwrap()
        );

        // Press btn_a: both label_a and badge_a inherit pressed state.
        scene.pointer_down(5.0, 5.0, PointerButton::Primary);
        assert_eq!(
            scene.node(btn_a).unwrap().effective_fill(),
            parse_color("#333333FF")
        );
        assert_eq!(
            scene.node(label_a).unwrap().effective_text_color(),
            parse_color("#FF0000FF").unwrap()
        );
        assert_eq!(
            scene.node(badge_a).unwrap().effective_fill(),
            parse_color("#CCCCCCFF")
        );

        // Release and disable btn_a: disabled cascades to label_a.
        scene.pointer_up(5.0, 5.0, PointerButton::Primary);
        scene.set_attr(btn_a, "a11y-disabled", "true");
        assert_eq!(
            scene.node(btn_a).unwrap().effective_fill(),
            parse_color("#444444FF")
        );
        assert_eq!(
            scene.node(label_a).unwrap().effective_text_color(),
            parse_color("#888888FF").unwrap()
        );
        assert!(scene.node(label_a).unwrap().is_effectively_disabled());
        assert!(!scene.node(sibling_text).unwrap().is_effectively_disabled());
    }

    #[test]
    fn root_scroll_supports_tall_overflow_fill_children_and_nested_scroll_view() {
        // Case 1: Tall overflowing vstack inside root prim-scroll scrolls vertically.
        let mut tall = Scene::new();
        let root = NodeId(1);
        let col = NodeId(2);
        let item = NodeId(3);
        tall.create_node(root, NodeKind::Scroll);
        tall.set_attr(root, "layout-w", "100%");
        tall.set_attr(root, "layout-h", "100%");
        tall.create_node(col, NodeKind::Box);
        tall.create_node(item, NodeKind::Box);
        tall.set_attr(item, "layout-h", "1400");
        tall.set_children(col, &[item]);
        tall.set_children(root, &[col]);
        tall.set_root(Some(root));
        tall.layout(800.0, 600.0, 1.0);
        assert_eq!(tall.node(root).unwrap().abs_rect.height(), 600.0);
        assert_eq!(tall.node(root).unwrap().content_h, 1400.0);
        assert_eq!(tall.node(col).unwrap().abs_rect.height(), 1400.0);

        // Case 2: Short vstack with a Fill-height child fills 100% of viewport with 0 overflow.
        let mut fill = Scene::new();
        let root = NodeId(10);
        let col = NodeId(11);
        let header = NodeId(12);
        let body = NodeId(13);
        fill.create_node(root, NodeKind::Scroll);
        fill.set_attr(root, "layout-w", "100%");
        fill.set_attr(root, "layout-h", "100%");
        fill.create_node(col, NodeKind::Box);
        fill.create_node(header, NodeKind::Box);
        fill.set_attr(header, "layout-h", "40");
        fill.create_node(body, NodeKind::Box);
        fill.set_attr(body, "layout-grow", "1");
        fill.set_attr(body, "layout-min-h", "0");
        fill.set_children(col, &[header, body]);
        fill.set_children(root, &[col]);
        fill.set_root(Some(root));
        fill.layout(800.0, 600.0, 1.0);
        assert_eq!(fill.node(root).unwrap().content_h, 600.0);
        assert_eq!(fill.node(col).unwrap().abs_rect.height(), 600.0);
        assert_eq!(fill.node(body).unwrap().abs_rect.height(), 560.0);

        // Case 3: Direct Fill-height nested prim-scroll (`Ui.scroll_view`) keeps exact viewport height.
        let mut nested = Scene::new();
        let root = NodeId(20);
        let inner_scroll = NodeId(21);
        let inner_tall = NodeId(22);
        nested.create_node(root, NodeKind::Scroll);
        nested.set_attr(root, "layout-w", "100%");
        nested.set_attr(root, "layout-h", "100%");
        nested.create_node(inner_scroll, NodeKind::Scroll);
        nested.set_attr(inner_scroll, "layout-w", "100%");
        nested.set_attr(inner_scroll, "layout-grow", "1");
        nested.set_attr(inner_scroll, "layout-min-h", "0");
        nested.create_node(inner_tall, NodeKind::Box);
        nested.set_attr(inner_tall, "layout-h", "1400");
        nested.set_children(inner_scroll, &[inner_tall]);
        nested.set_children(root, &[inner_scroll]);
        nested.set_root(Some(root));
        nested.layout(800.0, 600.0, 1.0);
        assert_eq!(nested.node(root).unwrap().content_h, 600.0);
        assert_eq!(nested.node(inner_scroll).unwrap().abs_rect.height(), 600.0);
        assert_eq!(nested.node(inner_scroll).unwrap().content_h, 1400.0);
    }

    #[test]
    fn column_align_start_stretches_containers_while_keeping_buttons_intrinsic() {
        let mut scene = Scene::new();
        let root = NodeId(100);
        let header_row = NodeId(101);
        let title = NodeId(102);
        let spacer = NodeId(103);
        let right_btn = NodeId(104);
        let leaf_btn = NodeId(105);
        let nested_row_holder = NodeId(106);
        let nested_row = NodeId(107);
        let nested_chip = NodeId(108);

        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-dir", "column");
        scene.set_attr(root, "layout-align", "start");
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");

        scene.create_node(header_row, NodeKind::Box);
        scene.set_attr(header_row, "layout-dir", "row");
        scene.set_attr(header_row, "layout-align", "center");
        scene.set_attr(header_row, "layout-fill-w", "true");

        scene.create_node(title, NodeKind::Box);
        scene.set_attr(title, "layout-w", "160");
        scene.set_attr(title, "layout-h", "32");
        scene.set_attr(title, "layout-shrink", "0");

        scene.create_node(spacer, NodeKind::Box);
        scene.set_attr(spacer, "layout-grow", "1");

        scene.create_node(right_btn, NodeKind::Box);
        scene.set_attr(right_btn, "layout-w", "120");
        scene.set_attr(right_btn, "layout-h", "32");
        scene.set_attr(right_btn, "layout-shrink", "0");
        scene.set_children(header_row, &[title, spacer, right_btn]);

        // Leaf button without `layout-fill-w` keeps intrinsic width and left-aligns.
        scene.create_node(leaf_btn, NodeKind::Box);
        scene.set_attr(leaf_btn, "layout-dir", "row");
        scene.set_attr(leaf_btn, "layout-w", "140");
        scene.set_attr(leaf_btn, "layout-h", "32");
        scene.set_attr(leaf_btn, "layout-shrink", "0");

        // Nested `layout-fill-w` row inside a `Row` must NOT bloat to 100% width
        // and must keep vertical centering (`align: center`).
        scene.create_node(nested_row_holder, NodeKind::Box);
        scene.set_attr(nested_row_holder, "layout-dir", "row");
        scene.set_attr(nested_row_holder, "layout-align", "center");
        scene.set_attr(nested_row_holder, "layout-fill-w", "true");
        scene.set_attr(nested_row_holder, "layout-h", "60");

        scene.create_node(nested_row, NodeKind::Box);
        scene.set_attr(nested_row, "layout-dir", "row");
        scene.set_attr(nested_row, "layout-fill-w", "true");
        scene.create_node(nested_chip, NodeKind::Box);
        scene.set_attr(nested_chip, "layout-w", "80");
        scene.set_attr(nested_chip, "layout-h", "20");
        scene.set_children(nested_row, &[nested_chip]);
        scene.set_children(nested_row_holder, &[nested_row]);

        scene.set_children(root, &[header_row, leaf_btn, nested_row_holder]);
        scene.set_root(Some(root));
        scene.layout(1120.0, 700.0, 1.0);

        assert_eq!(scene.node(header_row).unwrap().abs_rect.width(), 1120.0);
        assert_eq!(scene.node(right_btn).unwrap().abs_rect.x0, 1000.0);
        assert_eq!(scene.node(right_btn).unwrap().abs_rect.x1, 1120.0);
        assert_eq!(scene.node(leaf_btn).unwrap().abs_rect.width(), 140.0);
        assert_eq!(scene.node(leaf_btn).unwrap().abs_rect.x0, 0.0);
        assert_eq!(scene.node(nested_row).unwrap().abs_rect.width(), 80.0);
        assert_eq!(scene.node(nested_row).unwrap().abs_rect.height(), 20.0);
    }

    #[test]
    fn row_buttons_with_shrink_zero_and_fill_text_never_clip() {
        let mut scene = Scene::new();
        let row = NodeId(200);
        let back_btn = NodeId(201);
        let back_lbl = NodeId(202);
        let note = NodeId(203);
        let next_btn = NodeId(204);
        let next_lbl = NodeId(205);

        scene.create_node(row, NodeKind::Box);
        scene.set_attr(row, "layout-dir", "row");
        scene.set_attr(row, "layout-align", "center");
        scene.set_attr(row, "layout-gap", "8");
        scene.set_attr(row, "layout-w", "420");
        scene.set_attr(row, "layout-h", "40");

        scene.create_node(back_btn, NodeKind::Box);
        scene.set_attr(back_btn, "layout-dir", "row");
        scene.set_attr(back_btn, "layout-pad", "5,11,6,11");
        scene.set_attr(back_btn, "layout-shrink", "0");
        scene.create_node(back_lbl, NodeKind::Text);
        scene.set_attr(back_lbl, "layout-shrink", "0");
        scene.set_attr(back_lbl, "text-wrap", "ellipsis");
        scene.set_text(back_lbl, "Back: Setup");
        scene.set_children(back_btn, &[back_lbl]);

        // Fill-width ellipsis text between buttons must absorb only leftover width.
        scene.create_node(note, NodeKind::Text);
        scene.set_attr(note, "layout-w", "100%");
        scene.set_attr(note, "text-wrap", "ellipsis");
        scene.set_text(
            note,
            "Long status summary that should ellipsize without squeezing sibling buttons",
        );

        scene.create_node(next_btn, NodeKind::Box);
        scene.set_attr(next_btn, "layout-dir", "row");
        scene.set_attr(next_btn, "layout-pad", "5,11,6,11");
        scene.set_attr(next_btn, "layout-shrink", "0");
        scene.create_node(next_lbl, NodeKind::Text);
        scene.set_attr(next_lbl, "layout-shrink", "0");
        scene.set_attr(next_lbl, "text-wrap", "ellipsis");
        scene.set_text(next_lbl, "Next: Profile");
        scene.set_children(next_btn, &[next_lbl]);

        scene.set_children(row, &[back_btn, note, next_btn]);
        scene.set_root(Some(row));
        scene.layout(420.0, 40.0, 1.0);

        let back_rect = scene.node(back_btn).unwrap().abs_rect;
        let note_rect = scene.node(note).unwrap().abs_rect;
        let next_rect = scene.node(next_btn).unwrap().abs_rect;
        assert_eq!(scene.node(back_lbl).unwrap().display_text(), "Back: Setup");
        assert_eq!(
            scene.node(next_lbl).unwrap().display_text(),
            "Next: Profile"
        );
        assert!(back_rect.width() > 60.0);
        assert!(next_rect.width() > 60.0);
        assert!(note_rect.width() > 20.0);
        assert!((next_rect.x1 - 420.0).abs() <= 1.0);
    }

    #[test]
    fn box_bg_image_fills_border_box_ignoring_padding_and_clips_to_radius() {
        let mut scene = Scene::new();
        let root = NodeId(300);
        let card = NodeId(301);
        let inner = NodeId(302);

        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-dir", "column");
        scene.set_attr(root, "layout-align", "start");
        scene.set_attr(root, "layout-w", "240");
        scene.set_attr(root, "layout-h", "140");

        scene.create_node(card, NodeKind::Box);
        scene.set_attr(card, "layout-w", "200");
        scene.set_attr(card, "layout-h", "100");
        scene.set_attr(card, "layout-pad", "16,20,16,20");
        scene.set_attr(card, "radius", "12");

        scene.create_node(inner, NodeKind::Box);
        scene.set_attr(inner, "layout-w", "40");
        scene.set_attr(inner, "layout-h", "20");
        scene.set_children(card, &[inner]);
        scene.set_children(root, &[card]);
        scene.set_root(Some(root));

        // Solid opaque green 4x4 premultiplied RGBA bitmap as card shader backdrop.
        let mut green = Vec::with_capacity(4 * 4 * 4);
        for _ in 0..16 {
            green.extend_from_slice(&[0, 255, 0, 255]);
        }
        assert!(scene.set_bg_image_premul_rgba(card, 4, 4, green));
        assert_eq!(scene.bg_image_natural_size(card), Some((4, 4)));

        scene.layout(240.0, 140.0, 1.0);
        let frame = scene.render_rgba(240, 140);
        let pixel_at = |x: u32, y: u32| -> [u8; 4] {
            let idx = ((y * frame.width + x) * 4) as usize;
            [
                frame.pixels[idx],
                frame.pixels[idx + 1],
                frame.pixels[idx + 2],
                frame.pixels[idx + 3],
            ]
        };

        // Inside the top-left padding band (x=14 < pad_left=20, y=6 < pad_top=16),
        // well past the 12px corner arc -> must be green (not shifted by padding).
        assert_eq!(pixel_at(14, 6), [0, 255, 0, 255]);
        // Inside bottom-right edge of the card -> green.
        assert_eq!(pixel_at(186, 94), [0, 255, 0, 255]);
        // Outside the 12px rounded corner at (0, 0) -> transparent (clipped).
        assert_eq!(pixel_at(0, 0), [0, 0, 0, 0]);
        // Outside right and bottom edges of the 200x100 card -> zero overhang.
        assert_eq!(pixel_at(205, 50), [0, 0, 0, 0]);
        assert_eq!(pixel_at(100, 105), [0, 0, 0, 0]);

        // Also confirm 1-value and 2-value `parse_inset` forms work.
        assert!(parse_inset("0").is_some());
        assert!(parse_inset("4,8").is_some());
    }

    #[test]
    fn root_scroll_fill_workspace_fits_1120x700_without_footer_clipping() {
        let mut scene = Scene::new();
        let root = NodeId(400);
        let page = NodeId(401);
        let header = NodeId(402);
        let outer_flex = NodeId(403);
        let workspace = NodeId(404);
        let tabs = NodeId(405);
        let tab_strip = NodeId(406);
        let step_vstack = NodeId(407);
        let split = NodeId(408);
        let left_pane = NodeId(409);
        let left_scroll = NodeId(410);
        let left_tall = NodeId(411);
        let right_pane = NodeId(412);
        let right_scroll = NodeId(413);
        let right_tall = NodeId(414);
        let step_footer = NodeId(415);
        let status_strip = NodeId(416);

        scene.create_node(root, NodeKind::Scroll);
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");

        scene.create_node(page, NodeKind::Box);
        scene.set_attr(page, "layout-dir", "column");
        scene.set_attr(page, "layout-align", "start");
        scene.set_attr(page, "layout-gap", "10");
        scene.set_attr(page, "layout-pad", "12,16,12,16");
        scene.set_attr(page, "layout-fill-w", "true");

        scene.create_node(header, NodeKind::Box);
        scene.set_attr(header, "layout-dir", "row");
        scene.set_attr(header, "layout-fill-w", "true");
        scene.set_attr(header, "layout-h", "40");

        scene.create_node(outer_flex, NodeKind::Box);
        scene.set_attr(outer_flex, "layout-dir", "column");
        scene.set_attr(outer_flex, "layout-align", "stretch");
        scene.set_attr(outer_flex, "layout-fill-w", "true");
        scene.set_attr(outer_flex, "layout-grow", "1");
        scene.set_attr(outer_flex, "layout-min-w", "0");
        scene.set_attr(outer_flex, "layout-min-h", "0");

        scene.create_node(workspace, NodeKind::Box);
        scene.set_attr(workspace, "layout-dir", "column");
        scene.set_attr(workspace, "layout-align", "start");
        scene.set_attr(workspace, "layout-gap", "8");
        scene.set_attr(workspace, "layout-fill-w", "true");

        scene.create_node(tabs, NodeKind::Box);
        scene.set_attr(tabs, "layout-dir", "column");
        scene.set_attr(tabs, "layout-align", "stretch");
        scene.set_attr(tabs, "layout-w", "100%");
        scene.set_attr(tabs, "layout-min-w", "0");
        scene.set_attr(tabs, "layout-min-h", "0");

        scene.create_node(tab_strip, NodeKind::Box);
        scene.set_attr(tab_strip, "layout-h", "40");
        scene.set_attr(tab_strip, "layout-shrink", "0");

        scene.create_node(step_vstack, NodeKind::Box);
        scene.set_attr(step_vstack, "layout-dir", "column");
        scene.set_attr(step_vstack, "layout-align", "start");
        scene.set_attr(step_vstack, "layout-gap", "8");
        scene.set_attr(step_vstack, "layout-fill-w", "true");

        scene.create_node(split, NodeKind::Box);
        scene.set_attr(split, "layout-dir", "row");
        scene.set_attr(split, "layout-align", "stretch");
        scene.set_attr(split, "layout-fill-w", "true");
        scene.set_attr(split, "layout-grow", "1");
        scene.set_attr(split, "layout-min-w", "0");
        scene.set_attr(split, "layout-min-h", "0");

        scene.create_node(left_pane, NodeKind::Box);
        scene.set_attr(left_pane, "layout-dir", "column");
        scene.set_attr(left_pane, "layout-align", "stretch");
        scene.set_attr(left_pane, "layout-w", "280");
        scene.set_attr(left_pane, "layout-shrink", "0");
        scene.create_node(left_scroll, NodeKind::Scroll);
        scene.set_attr(left_scroll, "layout-w", "100%");
        scene.set_attr(left_scroll, "layout-grow", "1");
        scene.set_attr(left_scroll, "layout-min-h", "0");
        scene.create_node(left_tall, NodeKind::Box);
        scene.set_attr(left_tall, "layout-h", "1800");
        scene.set_children(left_scroll, &[left_tall]);
        scene.set_children(left_pane, &[left_scroll]);

        scene.create_node(right_pane, NodeKind::Box);
        scene.set_attr(right_pane, "layout-dir", "column");
        scene.set_attr(right_pane, "layout-align", "stretch");
        scene.set_attr(right_pane, "layout-grow", "1");
        scene.set_attr(right_pane, "layout-min-w", "0");
        scene.create_node(right_scroll, NodeKind::Scroll);
        scene.set_attr(right_scroll, "layout-w", "100%");
        scene.set_attr(right_scroll, "layout-grow", "1");
        scene.set_attr(right_scroll, "layout-min-h", "0");
        scene.create_node(right_tall, NodeKind::Box);
        scene.set_attr(right_tall, "layout-h", "2200");
        scene.set_children(right_scroll, &[right_tall]);
        scene.set_children(right_pane, &[right_scroll]);

        scene.set_children(split, &[left_pane, right_pane]);

        scene.create_node(step_footer, NodeKind::Box);
        scene.set_attr(step_footer, "layout-dir", "row");
        scene.set_attr(step_footer, "layout-fill-w", "true");
        scene.set_attr(step_footer, "layout-h", "36");
        scene.set_attr(step_footer, "layout-shrink", "0");

        scene.set_children(step_vstack, &[split, step_footer]);
        scene.set_children(tabs, &[tab_strip, step_vstack]);
        scene.set_children(workspace, &[tabs]);
        scene.set_children(outer_flex, &[workspace]);

        scene.create_node(status_strip, NodeKind::Box);
        scene.set_attr(status_strip, "layout-dir", "row");
        scene.set_attr(status_strip, "layout-fill-w", "true");
        scene.set_attr(status_strip, "layout-h", "28");
        scene.set_attr(status_strip, "layout-shrink", "0");

        scene.set_children(page, &[header, outer_flex, status_strip]);
        scene.set_children(root, &[page]);
        scene.set_root(Some(root));

        scene.layout(1120.0, 700.0, 1.0);

        assert_eq!(scene.node(root).unwrap().content_h, 700.0);
        assert_eq!(scene.node(page).unwrap().abs_rect.height(), 700.0);
        assert_eq!(scene.node(header).unwrap().abs_rect.width(), 1088.0);
        let footer_rect = scene.node(step_footer).unwrap().abs_rect;
        let status_rect = scene.node(status_strip).unwrap().abs_rect;
        assert!(
            status_rect.y1 <= 700.0,
            "status bar clipped: {status_rect:?}"
        );
        assert!(
            footer_rect.y1 <= status_rect.y0,
            "footer overlapped status bar: footer={footer_rect:?} status={status_rect:?}"
        );
        assert!(scene.node(left_scroll).unwrap().abs_rect.height() > 200.0);
        assert_eq!(scene.node(left_scroll).unwrap().content_h, 1800.0);
        assert!(scene.node(right_scroll).unwrap().abs_rect.height() > 200.0);
        assert_eq!(scene.node(right_scroll).unwrap().content_h, 2200.0);
    }

    #[test]
    fn root_scroll_setup_form_scrolls_above_status_bar_on_compact_and_pins_on_tall() {
        // Reproduce Step 1 (Setup) layout: root prim-scroll -> page vstack ->
        // [outer_flex(grow:1) -> workspace(header + tabs(tab_strip + setup_vstack([cards (580px), spacer, next_btn (36px)]))),
        //  status_strip (28px)] with NO inner Scroll/Canvas.
        let mut scene = Scene::new();
        let root = NodeId(500);
        let page = NodeId(501);
        let outer_flex = NodeId(502);
        let workspace = NodeId(503);
        let header = NodeId(504);
        let tabs_flex = NodeId(505);
        let tabs = NodeId(506);
        let tab_strip = NodeId(507);
        let setup_vstack = NodeId(508);
        let cards = NodeId(509);
        let spacer = NodeId(510);
        let next_btn = NodeId(511);
        let status_strip = NodeId(512);

        scene.create_node(root, NodeKind::Scroll);
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");

        scene.create_node(page, NodeKind::Box);
        scene.set_attr(page, "layout-dir", "column");
        scene.set_attr(page, "layout-align", "start");
        scene.set_attr(page, "layout-gap", "10");
        scene.set_attr(page, "layout-pad", "12,16,12,16");
        scene.set_attr(page, "layout-fill-w", "true");

        scene.create_node(outer_flex, NodeKind::Box);
        scene.set_attr(outer_flex, "layout-dir", "column");
        scene.set_attr(outer_flex, "layout-align", "stretch");
        scene.set_attr(outer_flex, "layout-fill-w", "true");
        scene.set_attr(outer_flex, "layout-grow", "1");
        scene.set_attr(outer_flex, "layout-min-w", "0");
        scene.set_attr(outer_flex, "layout-min-h", "0");

        scene.create_node(workspace, NodeKind::Box);
        scene.set_attr(workspace, "layout-dir", "column");
        scene.set_attr(workspace, "layout-align", "start");
        scene.set_attr(workspace, "layout-gap", "6");
        scene.set_attr(workspace, "layout-fill-w", "true");

        scene.create_node(header, NodeKind::Box);
        scene.set_attr(header, "layout-fill-w", "true");
        scene.set_attr(header, "layout-h", "40");
        scene.set_attr(header, "layout-shrink", "0");

        scene.create_node(tabs_flex, NodeKind::Box);
        scene.set_attr(tabs_flex, "layout-dir", "column");
        scene.set_attr(tabs_flex, "layout-align", "stretch");
        scene.set_attr(tabs_flex, "layout-fill-w", "true");
        scene.set_attr(tabs_flex, "layout-grow", "1");
        scene.set_attr(tabs_flex, "layout-min-w", "0");
        scene.set_attr(tabs_flex, "layout-min-h", "0");

        scene.create_node(tabs, NodeKind::Box);
        scene.set_attr(tabs, "layout-dir", "column");
        scene.set_attr(tabs, "layout-align", "stretch");
        scene.set_attr(tabs, "layout-w", "100%");
        scene.set_attr(tabs, "layout-min-w", "0");
        scene.set_attr(tabs, "layout-min-h", "0");

        scene.create_node(tab_strip, NodeKind::Box);
        scene.set_attr(tab_strip, "layout-h", "40");
        scene.set_attr(tab_strip, "layout-shrink", "0");

        scene.create_node(setup_vstack, NodeKind::Box);
        scene.set_attr(setup_vstack, "layout-dir", "column");
        scene.set_attr(setup_vstack, "layout-align", "start");
        scene.set_attr(setup_vstack, "layout-gap", "8");
        scene.set_attr(setup_vstack, "layout-fill-w", "true");

        scene.create_node(cards, NodeKind::Box);
        scene.set_attr(cards, "layout-fill-w", "true");
        scene.set_attr(cards, "layout-h", "580");
        scene.set_attr(cards, "layout-shrink", "0");

        scene.create_node(spacer, NodeKind::Box);
        scene.set_attr(spacer, "layout-grow", "1");

        scene.create_node(next_btn, NodeKind::Box);
        scene.set_attr(next_btn, "layout-fill-w", "true");
        scene.set_attr(next_btn, "layout-h", "36");
        scene.set_attr(next_btn, "layout-shrink", "0");

        scene.set_children(setup_vstack, &[cards, spacer, next_btn]);
        scene.set_children(tabs, &[tab_strip, setup_vstack]);
        scene.set_children(tabs_flex, &[tabs]);
        scene.set_children(workspace, &[header, tabs_flex]);
        scene.set_children(outer_flex, &[workspace]);

        scene.create_node(status_strip, NodeKind::Box);
        scene.set_attr(status_strip, "layout-fill-w", "true");
        scene.set_attr(status_strip, "layout-h", "28");
        scene.set_attr(status_strip, "layout-shrink", "0");

        scene.set_children(page, &[outer_flex, status_strip]);
        scene.set_children(root, &[page]);
        scene.set_root(Some(root));

        // Compact 1120x676 viewport (700 minus 24px native status bar):
        // Cards must NEVER paint behind the status strip; root prim-scroll enables vertical scroll!
        scene.layout(1120.0, 676.0, 1.0);
        let cards_rect = scene.node(cards).unwrap().abs_rect;
        let next_rect = scene.node(next_btn).unwrap().abs_rect;
        let status_rect = scene.node(status_strip).unwrap().abs_rect;
        assert_eq!(scene.node(root).unwrap().abs_rect.height(), 676.0);
        assert!(
            scene.node(root).unwrap().content_h > 676.0,
            "compact Setup page must scroll via root prim-scroll: content_h={}",
            scene.node(root).unwrap().content_h
        );
        assert!(
            cards_rect.y1 <= next_rect.y0,
            "Setup cards overlapped footer: cards={cards_rect:?} next={next_rect:?}"
        );
        assert!(
            next_rect.y1 <= status_rect.y0,
            "Setup footer overlapped status strip: next={next_rect:?} status={status_rect:?}"
        );

        // Tall 1120x900 viewport: page expands to exact viewport height, status strip pinned to bottom.
        scene.layout(1120.0, 900.0, 1.0);
        let tall_page = scene.node(page).unwrap().abs_rect;
        let tall_next = scene.node(next_btn).unwrap().abs_rect;
        let tall_status = scene.node(status_strip).unwrap().abs_rect;
        assert_eq!(scene.node(root).unwrap().content_h, 900.0);
        assert_eq!(tall_page.height(), 900.0);
        assert!((tall_status.y1 - (900.0 - 12.0)).abs() <= 1.0);
        assert!(tall_next.y1 <= tall_status.y0);
    }

    #[test]
    fn row_ellipsized_growing_text_shrinks_and_keeps_chevron_visible() {
        let mut scene = Scene::new();
        let row = NodeId(1);
        let text = NodeId(2);
        let chevron = NodeId(3);

        scene.create_node(row, NodeKind::Box);
        scene.set_attr(row, "layout-dir", "row");
        scene.set_attr(row, "layout-w", "120");
        scene.set_attr(row, "layout-h", "32");
        scene.set_attr(row, "layout-pad", "0,8");
        scene.set_attr(row, "layout-gap", "6");

        scene.create_node(text, NodeKind::Text);
        scene.set_attr(text, "layout-grow", "1");
        scene.set_attr(text, "text-wrap", "ellipsis");
        scene.set_text(
            text,
            "An extraordinarily long combo box option label that must truncate",
        );

        scene.create_node(chevron, NodeKind::Box);
        scene.set_attr(chevron, "layout-w", "16");
        scene.set_attr(chevron, "layout-h", "16");
        scene.set_attr(chevron, "layout-shrink", "0");

        scene.set_children(row, &[text, chevron]);
        scene.set_root(Some(row));
        scene.layout(200.0, 100.0, 1.0);

        let row_rect = scene.node(row).unwrap().abs_rect;
        let text_rect = scene.node(text).unwrap().abs_rect;
        let chevron_rect = scene.node(chevron).unwrap().abs_rect;
        assert!(
            chevron_rect.x1 <= row_rect.x1 - 7.5,
            "chevron must remain inside row bounds: row={row_rect:?} chevron={chevron_rect:?}"
        );
        assert!(
            text_rect.x1 <= chevron_rect.x0,
            "ellipsized text must shrink before chevron: text={text_rect:?} chevron={chevron_rect:?}"
        );
    }

    #[test]
    fn text_edit_min_content_shrinks_inside_narrow_row_with_steppers() {
        let mut scene = Scene::new();
        let row = NodeId(1);
        let edit = NodeId(2);
        let stepper = NodeId(3);

        scene.create_node(row, NodeKind::Box);
        scene.set_attr(row, "layout-dir", "row");
        scene.set_attr(row, "layout-w", "110");
        scene.set_attr(row, "layout-h", "32");

        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(edit, "layout-grow", "1");
        scene.set_attr(edit, "layout-pad", "4,8");

        scene.create_node(stepper, NodeKind::Box);
        scene.set_attr(stepper, "layout-w", "32");
        scene.set_attr(stepper, "layout-h", "32");
        scene.set_attr(stepper, "layout-shrink", "0");

        scene.set_children(row, &[edit, stepper]);
        scene.set_root(Some(row));
        scene.layout(300.0, 100.0, 1.0);

        let edit_rect = scene.node(edit).unwrap().abs_rect;
        let stepper_rect = scene.node(stepper).unwrap().abs_rect;
        assert!(
            (edit_rect.width() - 78.0).abs() <= 1.0,
            "TextEdit must shrink to remaining 78 DIP instead of 180 DIP: {edit_rect:?}"
        );
        assert!(
            (stepper_rect.x1 - 110.0).abs() <= 1.0,
            "stepper must stay inside 110 DIP row: {stepper_rect:?}"
        );
    }

    #[test]
    fn radio_group_roving_tabindex_single_tab_stop_and_arrow_focusable() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        let before = NodeId(2);
        let group = NodeId(3);
        let r1 = NodeId(4);
        let r2 = NodeId(5);
        let r3 = NodeId(6);
        let after = NodeId(7);

        scene.create_node(root, NodeKind::Box);
        for id in [before, after] {
            scene.create_node(id, NodeKind::Box);
            scene.set_attr(id, "focusable", "true");
            scene.set_attr(id, "a11y-role", "button");
        }
        scene.create_node(group, NodeKind::Box);
        scene.set_attr(group, "spec-kind", "radio-group");
        scene.set_attr(group, "a11y-role", "group");

        for id in [r1, r2, r3] {
            scene.create_node(id, NodeKind::Box);
            scene.set_attr(id, "focusable", "true");
            scene.set_attr(id, "a11y-role", "radio");
        }
        scene.set_attr(r2, "a11y-checked", "true");

        scene.set_children(group, &[r1, r2, r3]);
        scene.set_children(root, &[before, group, after]);
        scene.set_root(Some(root));

        // Checked radio r2 is the group's single Tab stop.
        assert_eq!(scene.focusable_order(), vec![before, r2, after]);
        assert_eq!(scene.focus_next(), Some(before));
        assert_eq!(scene.focus_next(), Some(r2));
        assert_eq!(scene.focus_next(), Some(after));
        assert_eq!(scene.focus_prev(), Some(r2));
        assert_eq!(scene.focus_prev(), Some(before));

        // Direct set_focus (arrow keys / clicks) still focuses any enabled radio.
        assert!(scene.set_focus(Some(r3)));
        assert_eq!(scene.focused(), Some(r3));
        // Tab from r3 exits the group cleanly to `after`.
        assert_eq!(scene.focus_next(), Some(after));

        // When no radio is checked, Tab lands on the first enabled radio (skipping disabled r1).
        scene.set_attr(r2, "a11y-checked", "false");
        scene.set_attr(r1, "a11y-disabled", "true");
        assert!(scene.set_focus(Some(before)));
        assert_eq!(scene.focusable_order(), vec![before, r2, after]);
        assert_eq!(scene.focus_next(), Some(r2));
    }

    #[test]
    fn nested_scroll_chaining_no_overflow_at_boundary_and_mid_scroll() {
        let mut scene = Scene::new();
        let outer = NodeId(1);
        let outer_content = NodeId(2);
        let inner = NodeId(3);
        let inner_content = NodeId(4);
        let spacer = NodeId(5);

        scene.create_node(outer, NodeKind::Scroll);
        scene.set_attr(outer, "scroll-axis", "y");
        scene.set_attr(outer, "layout-w", "200");
        scene.set_attr(outer, "layout-h", "200");

        scene.create_node(outer_content, NodeKind::Box);
        scene.set_attr(outer_content, "layout-dir", "column");
        scene.set_attr(outer_content, "layout-w", "200");

        scene.create_node(inner, NodeKind::Scroll);
        scene.set_attr(inner, "scroll-axis", "y");
        scene.set_attr(inner, "layout-w", "200");
        scene.set_attr(inner, "layout-h", "100");
        scene.set_attr(inner, "layout-shrink", "0");

        scene.create_node(inner_content, NodeKind::Box);
        scene.set_attr(inner_content, "layout-w", "200");
        scene.set_attr(inner_content, "layout-h", "80"); // no overflow initially

        scene.create_node(spacer, NodeKind::Box);
        scene.set_attr(spacer, "layout-w", "200");
        scene.set_attr(spacer, "layout-h", "500");
        scene.set_attr(spacer, "layout-shrink", "0");

        scene.set_children(inner, &[inner_content]);
        scene.set_children(outer_content, &[inner, spacer]);
        scene.set_children(outer, &[outer_content]);
        scene.set_root(Some(outer));
        scene.layout(200.0, 200.0, 1.0);

        // 1. Inner scroll has no overflow: wheel over inner chains immediately to outer.
        scene.scroll(50.0, 50.0, 0.0, 40.0);
        assert_eq!(scene.node(inner).unwrap().scroll_y, 0.0);
        assert_eq!(scene.node(outer).unwrap().scroll_y, 40.0);

        // Reset outer and give inner 100 DIP of overflow (200 content inside 100 viewport).
        scene.set_scroll_offset(outer, 0.0, 0.0);
        scene.set_attr(inner_content, "layout-h", "200");
        scene.layout(200.0, 200.0, 1.0);

        // 2. Mid-scroll: inner consumes full delta, outer stays at 0.
        scene.scroll(50.0, 50.0, 0.0, 60.0);
        assert_eq!(scene.node(inner).unwrap().scroll_y, 60.0);
        assert_eq!(scene.node(outer).unwrap().scroll_y, 0.0);

        // 3. Crossing boundary: inner consumes remaining 40 DIP, outer receives 30 DIP.
        scene.scroll(50.0, 50.0, 0.0, 70.0);
        assert_eq!(scene.node(inner).unwrap().scroll_y, 100.0);
        assert_eq!(scene.node(outer).unwrap().scroll_y, 30.0);

        // 4. Already at bottom boundary: inner consumes 0, outer receives full 25 DIP.
        scene.scroll(50.0, 50.0, 0.0, 25.0);
        assert_eq!(scene.node(inner).unwrap().scroll_y, 100.0);
        assert_eq!(scene.node(outer).unwrap().scroll_y, 55.0);
    }

    #[test]
    fn window_focus_loss_suppresses_focus_ring_without_clearing_logical_focus() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        let btn = NodeId(2);
        scene.create_node(root, NodeKind::Box);
        scene.create_node(btn, NodeKind::Box);
        scene.set_attr(btn, "focusable", "true");
        scene.set_attr(btn, "border-color", "#000000FF");
        scene.set_attr(btn, "focus-border", "#005FB8FF");
        scene.set_children(root, &[btn]);
        scene.set_root(Some(root));
        scene.layout(100.0, 40.0, 1.0);

        assert!(scene.has_window_focus());
        assert!(scene.set_focus(Some(btn)));
        assert!(scene.node(btn).unwrap().is_focused);

        // WM_KILLFOCUS hides focus ring while preserving logical focus.
        scene.set_window_focused(false);
        assert!(!scene.has_window_focus());
        assert_eq!(scene.focused(), Some(btn));
        assert!(!scene.node(btn).unwrap().is_focused);

        // WM_SETFOCUS restores focus ring on the same node.
        scene.set_window_focused(true);
        assert!(scene.has_window_focus());
        assert_eq!(scene.focused(), Some(btn));
        assert!(scene.node(btn).unwrap().is_focused);
    }

    #[test]
    fn overflow_attr_clip_hidden_and_visible_alias_clip() {
        let mut scene = Scene::new();
        let id = NodeId(1);
        scene.create_node(id, NodeKind::Box);
        assert!(!scene.node(id).unwrap().paint_props.clip);

        scene.set_attr(id, "overflow", "clip");
        assert!(scene.node(id).unwrap().paint_props.clip);

        scene.set_attr(id, "overflow", "visible");
        assert!(!scene.node(id).unwrap().paint_props.clip);

        scene.set_attr(id, "overflow", "hidden");
        assert!(scene.node(id).unwrap().paint_props.clip);
    }

    #[test]
    fn synced_grid_flex_minimum_does_not_bias_later_columns() {
        let fit = SyncColTrack::FitContent {
            min_px: 20.0,
            max_px: None,
        };
        let fill = |min_px| SyncColTrack::Flex { min_px, fr: 1.0 };
        for wide in 1..=3 {
            let mut tracks = [fit, fill(80.0), fill(80.0), fill(80.0)];
            tracks[wide] = fill(180.0);
            let mut expected = [100.0, 90.0, 90.0, 90.0];
            expected[wide] = 180.0;
            assert_eq!(
                distribute_synced_columns(&tracks, &[100.0], 460.0, false),
                expected
            );
        }
    }

    #[test]
    fn synced_grid_pins_stack_at_measured_widths_across_header_body_and_summary() {
        let mut scene = Scene::new();
        let viewport = NodeId(1);
        scene.create_node(viewport, NodeKind::Scroll);
        scene.set_attr(viewport, "scroll-axis", "both");
        scene.set_attr(viewport, "scrollbar-mode", "hidden");
        scene.set_attr(viewport, "layout-grid-sync", "true");
        scene.set_attr(viewport, "layout-dir", "column");
        scene.set_attr(viewport, "layout-w", "350");
        scene.set_attr(viewport, "layout-h", "140");
        let rows = [NodeId(10), NodeId(20), NodeId(30)];
        for row in rows {
            scene.create_node(row, NodeKind::Box);
            scene.set_attr(row, "layout-display", "grid");
            scene.set_attr(
                row,
                "layout-grid-tracks",
                "minmax(83px,max-content) 40px 400px 54px 72px",
            );
            scene.set_attr(row, "layout-w", "100%");
            scene.set_attr(row, "layout-h", "32");
            let cells = [1, 2, 3, 4, 5].map(|i| NodeId(row.0 + i));
            for (cell, pin) in cells
                .into_iter()
                .zip(["left", "left", "", "right", "right"])
            {
                scene.create_node(cell, NodeKind::Box);
                scene.set_attr(cell, "layout-sticky", pin);
            }
            scene.set_children(row, &cells);
        }
        scene.set_attr(rows[0], "layout-sticky", "top");
        scene.set_attr(rows[2], "layout-sticky", "bottom");
        scene.set_children(viewport, &rows);
        scene.set_root(Some(viewport));
        scene.layout(350.0, 140.0, 1.0);
        scene.scroll_to(viewport, 150.0, 0.0);
        assert_eq!(
            scene.node(viewport).unwrap().scroll_x,
            150.0,
            "viewport {:?}, content {}, row {:?}",
            scene.node(viewport).unwrap().abs_rect,
            scene.node(viewport).unwrap().content_w,
            scene.node(rows[0]).unwrap().abs_rect
        );
        for row in rows {
            let x = |i| scene.node(NodeId(row.0 + i)).unwrap().abs_rect.x0;
            assert_eq!([x(1), x(2), x(4), x(5)], [0.0, 83.0, 224.0, 278.0]);
        }
    }

    #[test]
    fn synced_grid_columns_fit_pills_align_header_and_rows_and_clamp_narrow() {
        let mut scene = Scene::new();
        let viewport = NodeId(1);
        let header = NodeId(2);
        let h0 = NodeId(3);
        let h0_t = NodeId(4);
        let h1 = NodeId(5);
        let h1_t = NodeId(6);
        let h2 = NodeId(7);
        let h2_t = NodeId(8);

        let row0 = NodeId(10);
        let r0_c0 = NodeId(11);
        let r0_c0_t = NodeId(12);
        let r0_c1 = NodeId(13);
        let r0_c1_pill = NodeId(14);
        let r0_c1_t = NodeId(15);
        let r0_c2 = NodeId(16);
        let r0_c2_t = NodeId(17);

        let row1 = NodeId(20);
        let r1_c0 = NodeId(21);
        let r1_c0_t = NodeId(22);
        let r1_c1 = NodeId(23);
        let r1_c1_pill = NodeId(24);
        let r1_c1_t = NodeId(25);
        let r1_c2 = NodeId(26);
        let r1_c2_t = NodeId(27);

        let tracks = "minmax(80px,1fr) minmax(40px,max-content) minmax(40px,max-content)";
        scene.create_node(viewport, NodeKind::Scroll);
        scene.set_attr(viewport, "scroll-axis", "y");
        scene.set_attr(viewport, "scrollbar-mode", "hidden");
        scene.set_attr(viewport, "layout-dir", "column");
        scene.set_attr(viewport, "layout-w", "100%");
        scene.set_attr(viewport, "layout-h", "100%");
        scene.set_attr(viewport, "layout-grid-sync", "true");

        for &grid_row in &[header, row0, row1] {
            scene.create_node(grid_row, NodeKind::Box);
            scene.set_attr(grid_row, "layout-display", "grid");
            scene.set_attr(grid_row, "layout-grid-tracks", tracks);
            scene.set_attr(grid_row, "layout-w", "100%");
            scene.set_attr(grid_row, "layout-h", "32");
        }

        let make_text = |s: &mut Scene, id: NodeId, txt: &str| {
            s.create_node(id, NodeKind::Text);
            s.set_attr(id, "font-size", "14");
            s.set_attr(id, "text-wrap", "ellipsis");
            s.set_text(id, txt);
        };
        let make_cell = |s: &mut Scene, cell: NodeId, pad: &str| {
            s.create_node(cell, NodeKind::Box);
            s.set_attr(cell, "layout-dir", "row");
            s.set_attr(cell, "layout-pad", pad);
            s.set_attr(cell, "layout-min-w", "0");
        };

        make_cell(&mut scene, h0, "0,8");
        make_text(&mut scene, h0_t, "File");
        scene.set_children(h0, &[h0_t]);
        make_cell(&mut scene, h1, "0,4");
        make_text(&mut scene, h1_t, "Type");
        scene.set_children(h1, &[h1_t]);
        make_cell(&mut scene, h2, "0,4");
        make_text(&mut scene, h2_t, "Rows");
        scene.set_children(h2, &[h2_t]);
        scene.set_children(header, &[h0, h1, h2]);

        // Row 0 has a wide pill ("Shipments Manifest") that must fit untruncated.
        make_cell(&mut scene, r0_c0, "0,8");
        make_text(&mut scene, r0_c0_t, "orders_2026.csv");
        scene.set_children(r0_c0, &[r0_c0_t]);
        make_cell(&mut scene, r0_c1, "0,4");
        scene.create_node(r0_c1_pill, NodeKind::Box);
        scene.set_attr(r0_c1_pill, "layout-pad", "2,8");
        scene.set_attr(r0_c1_pill, "fill", "#DFF6DDFF");
        scene.set_attr(r0_c1_pill, "radius", "10");
        make_text(&mut scene, r0_c1_t, "Shipments Manifest");
        scene.set_children(r0_c1_pill, &[r0_c1_t]);
        scene.set_children(r0_c1, &[r0_c1_pill]);
        make_cell(&mut scene, r0_c2, "0,4");
        make_text(&mut scene, r0_c2_t, "12,500");
        scene.set_children(r0_c2, &[r0_c2_t]);
        scene.set_children(row0, &[r0_c0, r0_c1, r0_c2]);

        // Row 1 has a shorter pill ("Rates"); its column must stay aligned with row 0 + header.
        make_cell(&mut scene, r1_c0, "0,8");
        make_text(&mut scene, r1_c0_t, "rates.csv");
        scene.set_children(r1_c0, &[r1_c0_t]);
        make_cell(&mut scene, r1_c1, "0,4");
        scene.create_node(r1_c1_pill, NodeKind::Box);
        scene.set_attr(r1_c1_pill, "layout-pad", "2,8");
        scene.set_attr(r1_c1_pill, "fill", "#DFF6DDFF");
        scene.set_attr(r1_c1_pill, "radius", "10");
        make_text(&mut scene, r1_c1_t, "Rates");
        scene.set_children(r1_c1_pill, &[r1_c1_t]);
        scene.set_children(r1_c1, &[r1_c1_pill]);
        make_cell(&mut scene, r1_c2, "0,4");
        make_text(&mut scene, r1_c2_t, "64");
        scene.set_children(r1_c2, &[r1_c2_t]);
        scene.set_children(row1, &[r1_c0, r1_c1, r1_c2]);

        scene.set_children(viewport, &[header, row0, row1]);
        scene.set_root(Some(viewport));
        scene.layout(600.0, 200.0, 1.0);

        // Header and both rows share bit-identical column origins and widths.
        let h1_rect = scene.node(h1).unwrap().abs_rect;
        let r0_c1_rect = scene.node(r0_c1).unwrap().abs_rect;
        let r1_c1_rect = scene.node(r1_c1).unwrap().abs_rect;
        assert!((h1_rect.x0 - r0_c1_rect.x0).abs() < 0.01);
        assert!((h1_rect.width() - r0_c1_rect.width()).abs() < 0.01);
        assert!((r0_c1_rect.x0 - r1_c1_rect.x0).abs() < 0.01);
        assert!((r0_c1_rect.width() - r1_c1_rect.width()).abs() < 0.01);

        // Col 1 expanded to fit the wide pill without truncation.
        let pill_w = scene.node(r0_c1_pill).unwrap().abs_rect.width();
        assert!(r0_c1_rect.width() >= pill_w + 8.0 - 0.5);
        assert!(scene.node(r0_c1_t).unwrap().cached_display_text.is_none());

        // Virtual scroll stability: removing row 0 keeps col 1 width via watermark.
        let wide_col1_w = r0_c1_rect.width();
        scene.set_children(viewport, &[header, row1]);
        scene.layout(600.0, 200.0, 1.0);
        assert!((scene.node(h1).unwrap().abs_rect.width() - wide_col1_w).abs() < 0.01);

        // Narrow viewport clamps fit-content columns cleanly without exceeding 200 DIP.
        scene.layout(200.0, 200.0, 1.0);
        let h2_narrow = scene.node(h2).unwrap().abs_rect;
        assert!(
            h2_narrow.x1 <= 200.5,
            "narrow table stays within viewport: {h2_narrow:?}"
        );
    }

    #[test]
    fn ellipsized_pill_tightens_to_hug_truncated_text_without_right_gap() {
        let mut scene = Scene::new();
        let row = NodeId(1);
        let pill = NodeId(2);
        let text = NodeId(3);

        scene.create_node(row, NodeKind::Box);
        scene.set_attr(row, "layout-dir", "row");
        scene.set_attr(row, "layout-w", "88");
        scene.set_attr(row, "layout-h", "32");
        scene.set_attr(row, "layout-justify", "start");

        scene.create_node(pill, NodeKind::Box);
        scene.set_attr(pill, "layout-pad", "2,8");
        scene.set_attr(pill, "fill", "#DFF6DDFF");
        scene.set_attr(pill, "radius", "10");
        scene.set_attr(pill, "layout-min-w", "0");

        scene.create_node(text, NodeKind::Text);
        scene.set_attr(text, "font-size", "14");
        scene.set_attr(text, "text-wrap", "ellipsis");
        scene.set_attr(text, "layout-min-w", "0");
        scene.set_text(text, "WWWWWWWWWWWWWWWWWWWW");

        scene.set_children(pill, &[text]);
        scene.set_children(row, &[pill]);
        scene.set_root(Some(row));
        scene.layout(88.0, 32.0, 1.0);

        let t_node = scene.node(text).unwrap();
        let p_node = scene.node(pill).unwrap();
        if t_node.cached_display_text.is_some() {
            let rendered_w = t_node
                .cached_text_layout
                .as_ref()
                .map_or(0.0, |l| l.full_width().max(l.width()).ceil());
            // Pill hugs truncated text with exact 8px left + 8px right padding.
            assert!(
                (p_node.abs_rect.width() - f64::from(rendered_w + 16.0)).abs() <= 1.0,
                "pill width {} should hug truncated text {} + 16",
                p_node.abs_rect.width(),
                rendered_w
            );
        }
    }

    #[test]
    fn viewport_fit_scroll_inside_window_frame_constrains_canvas_and_scrolls_forms() {
        let mut scene = Scene::new();
        let frame = NodeId(1);
        let main_col = NodeId(2);
        let scroll = NodeId(3);
        let status = NodeId(4);
        let app_root = NodeId(5);
        let tabs = NodeId(6);
        let tab_panel = NodeId(7);
        let split = NodeId(8);
        let left_pane = NodeId(9);
        let canvas = NodeId(10);
        let footer = NodeId(11);
        let right_pane = NodeId(12);
        let list_scroll = NodeId(13);
        let list_tall_child = NodeId(14);

        scene.create_node(frame, NodeKind::Box);
        scene.set_attr(frame, "layout-dir", "stack");
        scene.set_attr(frame, "layout-w", "100%");
        scene.set_attr(frame, "layout-h", "100%");

        scene.create_node(main_col, NodeKind::Box);
        scene.set_attr(main_col, "layout-dir", "column");
        scene.set_attr(main_col, "layout-w", "100%");
        scene.set_attr(main_col, "layout-h", "100%");

        scene.create_node(scroll, NodeKind::Scroll);
        scene.set_attr(scroll, "scroll-axis", "y");
        scene.set_attr(scroll, "layout-dir", "column");
        scene.set_attr(scroll, "layout-w", "100%");
        scene.set_attr(scroll, "layout-grow", "1");
        scene.set_attr(scroll, "layout-min-h", "0");
        scene.set_attr(scroll, "layout-viewport-fit", "true");

        scene.create_node(status, NodeKind::Box);
        scene.set_attr(status, "layout-w", "100%");
        scene.set_attr(status, "layout-h", "24");
        scene.set_attr(status, "layout-shrink", "0");

        scene.create_node(app_root, NodeKind::Box);
        scene.set_attr(app_root, "layout-dir", "column");
        scene.set_attr(app_root, "layout-w", "100%");

        scene.create_node(tabs, NodeKind::Box);
        scene.set_attr(tabs, "layout-dir", "column");
        scene.set_attr(tabs, "layout-w", "100%");

        scene.create_node(tab_panel, NodeKind::Box);
        scene.set_attr(tab_panel, "layout-dir", "column");
        scene.set_attr(tab_panel, "layout-w", "100%");

        scene.create_node(split, NodeKind::Box);
        scene.set_attr(split, "layout-dir", "row");
        scene.set_attr(split, "layout-align", "stretch");
        scene.set_attr(split, "layout-w", "100%");
        scene.set_attr(split, "layout-grow", "1");
        scene.set_attr(split, "layout-min-h", "0");

        scene.create_node(left_pane, NodeKind::Box);
        scene.set_attr(left_pane, "layout-dir", "column");
        scene.set_attr(left_pane, "layout-grow", "1");
        scene.set_attr(left_pane, "layout-min-h", "0");

        scene.create_node(canvas, NodeKind::Canvas);
        scene.set_attr(canvas, "layout-w", "100%");
        scene.set_attr(canvas, "layout-grow", "1");
        scene.set_attr(canvas, "layout-min-h", "0");

        scene.create_node(footer, NodeKind::Box);
        scene.set_attr(footer, "layout-w", "100%");
        scene.set_attr(footer, "layout-h", "22");
        scene.set_attr(footer, "layout-shrink", "0");

        scene.create_node(right_pane, NodeKind::Box);
        scene.set_attr(right_pane, "layout-dir", "column");
        scene.set_attr(right_pane, "layout-w", "300");
        scene.set_attr(right_pane, "layout-min-h", "0");

        scene.create_node(list_scroll, NodeKind::Scroll);
        scene.set_attr(list_scroll, "scroll-axis", "y");
        scene.set_attr(list_scroll, "layout-w", "100%");
        scene.set_attr(list_scroll, "layout-grow", "1");
        scene.set_attr(list_scroll, "layout-min-h", "0");

        // 2000 DIP tall inner list content must stay inside `list_scroll`, NOT blow out `scroll` or `canvas`.
        scene.create_node(list_tall_child, NodeKind::Box);
        scene.set_attr(list_tall_child, "layout-w", "100%");
        scene.set_attr(list_tall_child, "layout-h", "2000");

        scene.set_children(list_scroll, &[list_tall_child]);
        scene.set_children(right_pane, &[list_scroll]);
        scene.set_children(left_pane, &[canvas, footer]);
        scene.set_children(split, &[left_pane, right_pane]);
        scene.set_children(tab_panel, &[split]);
        scene.set_children(tabs, &[tab_panel]);
        scene.set_children(app_root, &[tabs]);
        scene.set_children(scroll, &[app_root]);
        scene.set_children(main_col, &[scroll, status]);
        scene.set_children(frame, &[main_col]);
        scene.set_root(Some(frame));
        scene.layout(1280.0, 720.0, 1.0);

        // Outer window scroll has 696 DIP (720 - 24 status bar) and ZERO vertical overflow.
        let scroll_rect = scene.node(scroll).unwrap().abs_rect;
        assert!((scroll_rect.height() - 696.0).abs() < 0.5);
        assert_eq!(
            Scene::scroll_max_offsets(scene.node(scroll).unwrap()).1,
            0.0
        );

        // Canvas and micro-footer fit completely inside the visible 696 DIP workspace.
        let canvas_rect = scene.node(canvas).unwrap().abs_rect;
        let footer_rect = scene.node(footer).unwrap().abs_rect;
        assert!((canvas_rect.height() - 674.0).abs() < 0.5);
        assert!((footer_rect.y1 - 696.0).abs() < 0.5);

        // Inner list scrolls the 2000 DIP content independently.
        assert!(Scene::scroll_max_offsets(scene.node(list_scroll).unwrap()).1 > 1000.0);

        // Switching to a tall non-filling form page inside the same window-frame still scrolls via `scroll`.
        let form = NodeId(20);
        let card = NodeId(21);
        scene.create_node(form, NodeKind::Box);
        scene.set_attr(form, "layout-dir", "column");
        scene.set_attr(form, "layout-w", "100%");
        scene.create_node(card, NodeKind::Box);
        scene.set_attr(card, "layout-w", "100%");
        scene.set_attr(card, "layout-h", "1400");
        scene.set_children(form, &[card]);
        scene.set_children(scroll, &[form]);
        scene.layout(1280.0, 720.0, 1.0);
        assert!(
            Scene::scroll_max_offsets(scene.node(scroll).unwrap()).1 > 600.0,
            "non-filling tall form must still scroll via window-scroll"
        );
    }

    #[test]
    fn stack_justify_center_horizontally_centers_fixed_child() {
        let mut scene = Scene::new();
        let thumb = NodeId(1);
        let dot = NodeId(2);
        scene.create_node(thumb, NodeKind::Box);
        scene.set_attr(thumb, "layout-dir", "stack");
        scene.set_attr(thumb, "layout-align", "center");
        scene.set_attr(thumb, "layout-justify", "center");
        scene.set_attr(thumb, "layout-w", "22");
        scene.set_attr(thumb, "layout-h", "22");
        scene.set_attr(thumb, "border-width", "1");

        scene.create_node(dot, NodeKind::Shape);
        scene.set_attr(dot, "layout-w", "12");
        scene.set_attr(dot, "layout-h", "12");

        scene.set_children(thumb, &[dot]);
        scene.set_root(Some(thumb));
        scene.layout(100.0, 100.0, 1.0);

        let thumb_rect = scene.node(thumb).unwrap().abs_rect;
        let dot_rect = scene.node(dot).unwrap().abs_rect;
        assert!((thumb_rect.width() - 22.0).abs() < 0.01);
        assert!((thumb_rect.height() - 22.0).abs() < 0.01);
        assert!(
            (dot_rect.center().x - thumb_rect.center().x).abs() < 0.01,
            "dot center x ({}) must equal thumb center x ({})",
            dot_rect.center().x,
            thumb_rect.center().x
        );
        assert!(
            (dot_rect.center().y - thumb_rect.center().y).abs() < 0.01,
            "dot center y ({}) must equal thumb center y ({})",
            dot_rect.center().y,
            thumb_rect.center().y
        );
    }

    #[test]
    fn list_view_dual_axis_scroll_wide_narrow_and_fit_content() {
        let build_list_scene =
            |tracks: &str, total_min_w: f64, viewport_w: f64, col1_text: &str| {
                let mut scene = Scene::new();
                let vp = NodeId(1);
                let header = NodeId(2);
                let h0 = NodeId(3);
                let h0_t = NodeId(4);
                let h1 = NodeId(5);
                let h1_t = NodeId(6);
                let wrap = NodeId(10);
                let row = NodeId(11);
                let r0 = NodeId(12);
                let r0_t = NodeId(13);
                let r1 = NodeId(14);
                let r1_t = NodeId(15);

                scene.create_node(vp, NodeKind::Scroll);
                scene.set_attr(vp, "scroll-axis", "both");
                scene.set_attr(vp, "scrollbar-mode", "gutter");
                scene.set_attr(vp, "layout-grid-sync", "true");
                scene.set_attr(vp, "layout-dir", "column");
                scene.set_attr(vp, "layout-w", &viewport_w.to_string());
                scene.set_attr(vp, "layout-h", "140");

                for grid_row in [header, row] {
                    scene.create_node(grid_row, NodeKind::Box);
                    scene.set_attr(grid_row, "layout-display", "grid");
                    scene.set_attr(grid_row, "layout-grid-tracks", tracks);
                    scene.set_attr(grid_row, "layout-w", "100%");
                    scene.set_attr(grid_row, "layout-min-w", &total_min_w.to_string());
                    scene.set_attr(grid_row, "layout-h", "32");
                }

                scene.create_node(wrap, NodeKind::Box);
                scene.set_attr(wrap, "layout-dir", "column");
                scene.set_attr(wrap, "layout-w", "100%");
                scene.set_attr(wrap, "layout-min-w", &total_min_w.to_string());
                scene.set_attr(wrap, "layout-h", "32");

                for (cell, text_id, label) in [
                    (h0, h0_t, "Name"),
                    (h1, h1_t, "Notes"),
                    (r0, r0_t, "Row 1"),
                    (r1, r1_t, col1_text),
                ] {
                    scene.create_node(cell, NodeKind::Box);
                    scene.set_attr(cell, "layout-dir", "row");
                    scene.set_attr(cell, "layout-min-w", "0");
                    scene.create_node(text_id, NodeKind::Text);
                    scene.set_attr(text_id, "font-size", "14");
                    scene.set_text(text_id, label);
                    scene.set_children(cell, &[text_id]);
                }

                scene.set_children(header, &[h0, h1]);
                scene.set_children(row, &[r0, r1]);
                scene.set_children(wrap, &[row]);
                scene.set_children(vp, &[header, wrap]);
                scene.set_root(Some(vp));
                scene.layout(viewport_w as f32, 140.0, 1.0);
                (scene, vp, h1, r1)
            };

        // 1. Wide viewport: columns fit inside viewport -> no horizontal scrollbar.
        let (wide, vp_w, _, _) = build_list_scene("minmax(100px,1fr) 120px", 220.0, 400.0, "Short");
        let (max_x_wide, _) = Scene::scroll_max_offsets(wide.node(vp_w).unwrap());
        assert!(
            max_x_wide <= 0.5,
            "expected no horizontal overflow when columns fit, got max_x={max_x_wide}"
        );
        assert!(
            Scene::scrollbar_geom(wide.node(vp_w).unwrap(), ScrollbarAxis::Horizontal).is_none(),
            "wide viewport must not emit a horizontal scrollbar"
        );

        // 2. Narrow viewport: total_min_w > viewport_w -> scrolls header and row in lockstep.
        let (mut narrow, vp_n, h1_n, r1_n) =
            build_list_scene("220px 260px", 480.0, 300.0, "Detail");
        let (max_x_narrow, _) = Scene::scroll_max_offsets(narrow.node(vp_n).unwrap());
        assert!(
            max_x_narrow > 180.0,
            "expected horizontal overflow when total_min_w > viewport_w, got max_x={max_x_narrow}"
        );
        assert!(
            Scene::scrollbar_geom(narrow.node(vp_n).unwrap(), ScrollbarAxis::Horizontal).is_some(),
            "narrow viewport must emit a horizontal scrollbar"
        );
        let h1_before = narrow.node(h1_n).unwrap().abs_rect.x0;
        let r1_before = narrow.node(r1_n).unwrap().abs_rect.x0;
        assert!((h1_before - r1_before).abs() < 0.01);
        narrow.scroll_to(vp_n, 120.0, 0.0);
        assert!((narrow.node(vp_n).unwrap().scroll_x - 120.0).abs() < 0.01);
        let h1_after = narrow.node(h1_n).unwrap().abs_rect.x0;
        let r1_after = narrow.node(r1_n).unwrap().abs_rect.x0;
        assert!(
            (h1_after - (h1_before - 120.0)).abs() < 0.01
                && (r1_after - (r1_before - 120.0)).abs() < 0.01,
            "header and row cell must scroll in lockstep: h1={h1_before}->{h1_after}, r1={r1_before}->{r1_after}"
        );

        // 3. FitContent/MaxContent column wider than viewport (with row wrapper like list_view).
        let (mut fit, vp_f, h1_f, r1_f) = build_list_scene(
            "minmax(120px,1fr) minmax(60px,max-content)",
            180.0,
            300.0,
            "A very long single-line note that pushes max-content wider than the viewport width",
        );
        let (max_x_fit, _) = Scene::scroll_max_offsets(fit.node(vp_f).unwrap());
        assert!(
            max_x_fit > 0.5,
            "FitContent content exceeding viewport must overflow horizontally, got max_x={max_x_fit}"
        );
        let hf_before = fit.node(h1_f).unwrap().abs_rect.x0;
        let rf_before = fit.node(r1_f).unwrap().abs_rect.x0;
        assert!((hf_before - rf_before).abs() < 0.01);
        fit.scroll_to(vp_f, max_x_fit, 0.0);
        assert!(
            (fit.node(h1_f).unwrap().abs_rect.x0 - fit.node(r1_f).unwrap().abs_rect.x0).abs()
                < 0.01
        );
    }

    #[test]
    fn edit_spans_attr_parses_skips_malformed_and_clears() {
        let mut scene = Scene::new();
        let edit = NodeId(1);
        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(
            edit,
            "edit-spans",
            "0,3,#FF0000;bad;4,0,#00FF00;5,2,#0000FF80;9,2,#ZZZZZZ;1,2,3,4;",
        );
        let spans = &scene.node(edit).unwrap().text_edit_props.spans;
        assert_eq!(spans.len(), 2);
        assert_eq!(spans[0].start, 0);
        assert_eq!(spans[0].len, 3);
        assert_eq!(spans[0].color, Color::from_rgba8(0xFF, 0x00, 0x00, 0xFF));
        assert_eq!(spans[1].start, 5);
        assert_eq!(spans[1].len, 2);
        assert_eq!(spans[1].color, Color::from_rgba8(0x00, 0x00, 0xFF, 0x80));

        scene.set_attr(edit, "edit-spans", "");
        assert!(scene.node(edit).unwrap().text_edit_props.spans.is_empty());
    }

    #[test]
    fn line_numbers_gutter_width_zero_disabled_and_widens_at_100_lines() {
        let mut props = TextEditProps {
            font_size: 14.0,
            ..TextEditProps::default()
        };
        assert_eq!(text_edit_gutter_width(&props, "a\nb\nc"), 0.0);

        props.line_numbers = true;
        let w_1 = text_edit_gutter_width(&props, "");
        let w_9 = text_edit_gutter_width(&props, &"x\n".repeat(8));
        let w_10 = text_edit_gutter_width(&props, &"x\n".repeat(9));
        let w_99 = text_edit_gutter_width(&props, &"x\n".repeat(98));
        let w_100 = text_edit_gutter_width(&props, &"x\n".repeat(99));
        let w_1000 = text_edit_gutter_width(&props, &"x\n".repeat(999));

        assert!(w_1 > 0.0);
        // 1..99 lines all reserve 2 digits so typing line 10 does not shift width.
        assert_eq!(w_1, w_9);
        assert_eq!(w_9, w_10);
        assert_eq!(w_10, w_99);
        assert!(w_100 > w_99);
        assert!(w_1000 > w_100);
        // Trailing newline counts toward the extra blank final line (99 '\n' => 100 lines).
        assert_eq!(
            w_100,
            text_edit_gutter_width(&props, &format!("{}x", "x\n".repeat(99)))
        );
    }

    #[test]
    fn line_numbers_hit_test_and_ime_caret_shift_by_gutter_width() {
        let mut scene = Scene::new();
        let font_path = r"C:\Windows\Fonts\consola.ttf";
        if let Ok(bytes) = std::fs::read(font_path) {
            scene.register_font_arc(Arc::new(bytes));
        } else {
            return;
        }
        let edit = NodeId(1);
        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(edit, "layout-w", "260");
        scene.set_attr(edit, "layout-h", "60");
        scene.set_attr(edit, "layout-pad", "4,4,4,6");
        scene.set_attr(edit, "font-family", "Consolas, monospace");
        scene.set_attr(edit, "font-size", "16");
        scene.set_attr(edit, "edit-multiline", "true");
        scene.set_attr(edit, "edit-value", "abcdef");
        scene.set_attr(edit, "line-numbers", "true");
        scene.set_root(Some(edit));
        scene.layout(260.0, 60.0, 1.0);

        let gutter_w = node_gutter_width(scene.node(edit).unwrap());
        assert!(gutter_w > 0.0);

        // Clicking just inside the start of text (gutter_w + pad.left + 1) places caret at index 0.
        scene.pointer_down(gutter_w + 6.0 + 1.0, 10.0, PointerButton::Primary);
        let sel_start = scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .selection_char_range();
        assert_eq!(sel_start, (0, 0));

        // Clicking inside the gutter also clamps to index 0 (never shifts right).
        scene.pointer_down(4.0, 10.0, PointerButton::Primary);
        let sel_gutter = scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .selection_char_range();
        assert_eq!(sel_gutter, (0, 0));

        // IME caret X is shifted by gutter_w + pad.left.
        let caret = scene.ime_caret_rect_dip().unwrap();
        assert!(
            caret.0 >= gutter_w + 6.0 - 0.5,
            "expected IME caret x >= {}, got {}",
            gutter_w + 6.0,
            caret.0
        );
    }

    #[test]
    fn stack_below_resets_row_alignment_stretches_fill_children_and_collapses_spacer() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        let row = NodeId(2);
        let label = NodeId(3);
        let spacer = NodeId(4);
        let slider = NodeId(5);

        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-dir", "column");
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");

        scene.create_node(row, NodeKind::Box);
        scene.set_attr(row, "layout-dir", "row");
        scene.set_attr(row, "layout-w", "100%");
        scene.set_attr(row, "layout-align", "center");
        scene.set_attr(row, "layout-justify", "between");
        scene.set_attr(row, "layout-gap", "8");
        scene.set_attr(row, "layout-stack-below", "400");

        scene.create_node(label, NodeKind::Box);
        scene.set_attr(label, "layout-w", "80");
        scene.set_attr(label, "layout-h", "20");

        // Horizontal-only Ui.spacer()
        scene.create_node(spacer, NodeKind::Box);
        scene.set_attr(spacer, "layout-grow", "1");

        // Filling control (like Ui.slider / Ui.flex)
        scene.create_node(slider, NodeKind::Box);
        scene.set_attr(slider, "layout-fill-w", "true");
        scene.set_attr(slider, "layout-grow", "1");
        scene.set_attr(slider, "layout-h", "24");

        scene.set_children(row, &[label, spacer, slider]);
        scene.set_children(root, &[row]);
        scene.set_root(Some(root));

        // Narrow: flips to column, left-aligns label, collapses spacer, stretches slider full width.
        scene.layout(300.0, 200.0, 1.0);
        let label_r = scene.node(label).unwrap().abs_rect;
        let spacer_r = scene.node(spacer).unwrap().abs_rect;
        let slider_r = scene.node(slider).unwrap().abs_rect;
        assert!(
            label_r.x0.abs() < 0.5,
            "stacked label must left-align, got {label_r:?}"
        );
        assert!(
            spacer_r.height().abs() < 0.5,
            "horizontal spacer must collapse vertically, got {spacer_r:?}"
        );
        assert!(
            (slider_r.width() - 300.0).abs() < 0.5,
            "fill-w child must stretch to full column width, got {slider_r:?}"
        );
        assert!(
            (slider_r.y0 - (label_r.y1 + 8.0)).abs() < 0.5,
            "collapsed spacer must not insert an extra gap: label={label_r:?}, slider={slider_r:?}"
        );
    }

    #[test]
    fn synced_grid_fitting_flex_tracks_stay_responsive_without_bloating() {
        let mut scene = Scene::new();
        let vp = NodeId(1);
        let header = NodeId(2);
        let h0 = NodeId(3);
        let h1 = NodeId(4);
        let row = NodeId(5);
        let r0 = NodeId(6);
        let r1 = NodeId(7);

        scene.create_node(vp, NodeKind::Scroll);
        scene.set_attr(vp, "scroll-axis", "both");
        scene.set_attr(vp, "scrollbar-mode", "hidden");
        scene.set_attr(vp, "layout-grid-sync", "true");
        scene.set_attr(vp, "layout-dir", "column");
        scene.set_attr(vp, "layout-w", "100%");
        scene.set_attr(vp, "layout-h", "140");

        for grid_row in [header, row] {
            scene.create_node(grid_row, NodeKind::Box);
            scene.set_attr(grid_row, "layout-display", "grid");
            scene.set_attr(grid_row, "layout-grid-tracks", "minmax(80px,1fr) 120px");
            scene.set_attr(grid_row, "layout-w", "100%");
            scene.set_attr(grid_row, "layout-h", "32");
        }
        for cell in [h0, h1, r0, r1] {
            scene.create_node(cell, NodeKind::Box);
        }
        scene.set_children(header, &[h0, h1]);
        scene.set_children(row, &[r0, r1]);
        scene.set_children(vp, &[header, row]);
        scene.set_root(Some(vp));

        scene.layout(500.0, 140.0, 1.0);
        assert!((scene.node(r1).unwrap().abs_rect.x1 - 500.0).abs() < 0.5);
        assert!(Scene::scroll_max_offsets(scene.node(vp).unwrap()).0 <= 0.5);

        // Resizing narrower (still above min_required 200px) must keep filling exact width with 0 overflow.
        scene.layout(320.0, 140.0, 1.0);
        assert!((scene.node(r1).unwrap().abs_rect.x1 - 320.0).abs() < 0.5);
        assert!(Scene::scroll_max_offsets(scene.node(vp).unwrap()).0 <= 0.5);
    }

    #[test]
    fn vertical_scrollbar_sits_between_sticky_header_and_footer() {
        let mut scene = Scene::new();
        let scroll = NodeId(1);
        let header = NodeId(2);
        let body = NodeId(3);
        let footer = NodeId(4);

        scene.create_node(scroll, NodeKind::Scroll);
        scene.set_attr(scroll, "scroll-axis", "y");
        scene.set_attr(scroll, "scrollbar-mode", "gutter");
        scene.set_attr(scroll, "layout-dir", "column");
        scene.set_attr(scroll, "layout-w", "300");
        scene.set_attr(scroll, "layout-h", "200");

        scene.create_node(header, NodeKind::Box);
        scene.set_attr(header, "layout-w", "100%");
        scene.set_attr(header, "layout-h", "36");
        scene.set_attr(header, "layout-sticky", "top");

        scene.create_node(body, NodeKind::Box);
        scene.set_attr(body, "layout-w", "100%");
        scene.set_attr(body, "layout-h", "600");

        scene.create_node(footer, NodeKind::Box);
        scene.set_attr(footer, "layout-w", "100%");
        scene.set_attr(footer, "layout-h", "28");
        scene.set_attr(footer, "layout-sticky", "bottom");

        scene.set_children(scroll, &[header, body, footer]);
        scene.set_root(Some(scroll));
        scene.layout(300.0, 200.0, 1.0);

        let geom = Scene::scrollbar_geom(scene.node(scroll).unwrap(), ScrollbarAxis::Vertical)
            .expect("vertical scrollbar present");
        assert!(
            (geom.track_rect.y0 - 36.0).abs() < 0.01,
            "vertical scrollbar must start below sticky header: {:?}",
            geom.track_rect
        );
        assert!(
            (geom.track_rect.y1 - (200.0 - 28.0)).abs() < 0.01,
            "vertical scrollbar must end above sticky footer: {:?}",
            geom.track_rect
        );
    }
}
