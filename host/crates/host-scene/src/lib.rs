//! Pure retained scene engine for composable UI primitives (`prim-box`,
//! `prim-text`, `prim-shape`, `prim-scroll`, `prim-text-edit`).
//!
//! Zero `windows` or `windows-sys` dependencies: runs identically on every host OS.

pub mod attrs;
pub mod buffer;
pub mod canvas;
pub mod geometry;
pub mod layer_cache;
pub mod render;
pub mod scene;
pub mod spatial;
pub mod text_edit;
pub mod transition;
pub mod types;
pub mod viewport;

pub use attrs::{
    DEFAULT_FONT_FAMILY, DEFAULT_VIRTUAL_OVERSCAN, DragProps, DropProps, GradientKind,
    GradientSpec, InputProps, LayoutProps, MAX_GRID_TRACKS, MAX_TEXT_SPANS, MAX_VIRTUAL_COUNT,
    MAX_VIRTUAL_OVERSCAN, PaintProps, ScrollProps, ShapeProps, TextEditProps, TextProps, TextSpan,
    parse_a11y_announce, parse_color, parse_drag_axis, parse_drag_ghost, parse_drop_accepts,
    parse_drop_axis, parse_drop_modes, parse_elevation_border, parse_fill_rule, parse_gradient,
    parse_grid_line, parse_grid_span, parse_grid_tracks, parse_max_length, parse_pick,
    parse_scrollbar_mode, parse_selection_range, parse_shadows, parse_sticky, parse_stroke_cap,
    parse_stroke_dash, parse_stroke_join, parse_stroke_scaling, parse_text_spans, parse_transform,
    parse_virtual_count, parse_virtual_overscan, parse_virtual_row_height, parse_wheel_policy,
    resolve_font_stack,
};
pub use buffer::{BufferErrorCode, MAX_LAYER_SLOT, PreparedBuffer, prepare_layer_buffer};
pub use canvas::{
    BRUSH_STYLE_DEFAULT, CanvasFit, CanvasProps, CanvasTransform, Column, ForcedColors,
    ImageSampling, LabelAnchor, LayerKind, LayerPick, LayerProps, LayerSpace, MAX_IMAGE_QUADS,
    MarkSpace, ResolvedLayer, SCALE_BAR_STYLE_DEFAULT, ScaleBarAnchor, ScaleBarProps,
    ScaleBarUnits, SizeSpace, Viewport, Visibility, YAxis, parse_scale_bar, place_labels,
};
pub use geometry::{GeometryError, PreparedFeature, PreparedGeometry, PreparedLod};
pub use layer_cache::{
    CacheComposite, LAYER_CACHE_MAX_PX, LayerCacheDecision, LayerCacheKey, LayerCacheStats,
};
pub use render::{
    DamageRender, ExportError, FULL_FRAME_DAMAGE_RATIO, MAX_EXPORT_DIM, MAX_EXPORT_PIXELS,
    PixelRect, RenderedFrame, ScaleBarEntry, ScaleBarLayout, SceneRenderer, compute_scale_bar,
    flip_upload_rects, nice_125,
};
pub use scene::{A11yMark, ActiveDropTarget, DragState, Scene, SceneNode, VirtualScrollState};
pub use spatial::{PackedRTree, SpatialIndex, UniformGridIndex};
pub use text_edit::{
    DEFAULT_PASSWORD_MASK, DefaultWordBreaker, TextEditState, WordBreaker, char_idx_to_utf8_byte,
    clamp_char_boundary, text_edit_gutter_rows, text_edit_gutter_width, truncate_scalars,
    utf8_byte_to_char_idx, utf16_units_to_utf8_byte,
};
pub use transition::{
    ActiveTransition, AnimValue, Easing, NodeTransitions, TransitionProp, TransitionSpec,
};
pub use types::{
    A11yActions, A11yAnnouncement, A11yChecked, A11yLive, A11yProps, A11yRole, A11ySort,
    AnnouncementKind, AnnouncementPoliteness, CapturePolicy, ColorBrush, CursorKind, DamageTracker,
    DragAxis, DragGhost, DropAxis, DropModes, DropPlacement, EdgeWidths, ElevationAnchor,
    ElevationBorder, ElevationMapping, ElevationStop, FillRule, InputMode, Key, LayoutDir,
    MarkEventKind, Modifiers, NodeId, NodeKind, PickMode, PointerButton, PointerKind,
    SceneChromeColors, SceneEvent, ScrollAlign, ScrollAxis, ScrollBehavior, ScrollbarMode,
    ShadowLayer, ShapeBar, ShapeKind, StickyEdges, StrokeCap, StrokeJoin, StrokeScaling, TextAlign,
    TextWrap, Transform2D, WheelPolicy,
};
pub use viewport::{
    AxisLock, BrushAxis, BrushRect, BrushState, DEFAULT_LASSO_STEP_DIP, DragMode, GestureSource,
    GestureState, Interaction, LassoState, MAX_LASSO_VERTICES, MIN_BRUSH_SPAN_DIP,
    SelectionGesture, ViewportChange, ViewportFrame, ViewportGesture, ViewportPhase, ViewportState,
    WheelMode,
};
