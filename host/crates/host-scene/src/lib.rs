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
    DEFAULT_FONT_FAMILY, GradientKind, GradientSpec, InputProps, LayoutProps, PaintProps,
    ScrollProps, ShapeProps, TextEditProps, TextProps, parse_a11y_announce, parse_color,
    parse_elevation_border, parse_fill_rule, parse_gradient, parse_max_length, parse_pick,
    parse_selection_range, parse_shadows, parse_stroke_cap, parse_stroke_dash, parse_stroke_join,
    parse_stroke_scaling, parse_transform, parse_wheel_policy, resolve_font_stack,
};
pub use buffer::{BufferErrorCode, MAX_LAYER_SLOT, PreparedBuffer, prepare_layer_buffer};
pub use canvas::{
    CanvasFit, CanvasProps, CanvasTransform, Column, ForcedColors, LabelAnchor, LayerKind,
    LayerPick, LayerProps, LayerSpace, MarkSpace, ResolvedLayer, SizeSpace, Viewport, Visibility,
    YAxis, place_labels,
};
pub use geometry::{GeometryError, PreparedFeature, PreparedGeometry, PreparedLod};
pub use layer_cache::{
    CacheComposite, LAYER_CACHE_MAX_PX, LayerCacheDecision, LayerCacheKey, LayerCacheStats,
};
pub use render::{
    DamageRender, FULL_FRAME_DAMAGE_RATIO, PixelRect, RenderedFrame, SceneRenderer,
    flip_upload_rects,
};
pub use scene::{A11yMark, Scene, SceneNode};
pub use spatial::{PackedRTree, SpatialIndex, UniformGridIndex};
pub use text_edit::{
    DEFAULT_PASSWORD_MASK, DefaultWordBreaker, TextEditState, WordBreaker, char_idx_to_utf8_byte,
    clamp_char_boundary, truncate_scalars, utf8_byte_to_char_idx, utf16_units_to_utf8_byte,
};
pub use transition::{
    ActiveTransition, AnimValue, Easing, NodeTransitions, TransitionProp, TransitionSpec,
};
pub use types::{
    A11yActions, A11yAnnouncement, A11yChecked, A11yLive, A11yProps, A11yRole, A11ySort,
    AnnouncementKind, AnnouncementPoliteness, CapturePolicy, ColorBrush, CursorKind, DamageTracker,
    EdgeWidths, ElevationAnchor, ElevationBorder, ElevationMapping, ElevationStop, FillRule,
    InputMode, Key, LayoutDir, MarkEventKind, Modifiers, NodeId, NodeKind, PickMode, PointerButton,
    PointerKind, SceneEvent, ScrollAxis, ShadowLayer, ShapeBar, ShapeKind, StrokeCap, StrokeJoin,
    StrokeScaling, TextAlign, TextWrap, Transform2D, WheelPolicy,
};
pub use viewport::{
    GestureSource, GestureState, Interaction, ViewportChange, ViewportFrame, ViewportGesture,
    ViewportPhase, ViewportState, WheelMode,
};
