//! `prim-canvas` world spaces and `prim-layer` columnar mark layers.
//!
//! A canvas maps a world rectangle into its content box through one
//! [`CanvasTransform`], which painting, picking, event projection and damage
//! all share, so what is drawn and what is hit can never drift apart. Each
//! layer draws `N` marks of one kind (`shapes`, `rects`, `lines`, `symbols`
//! or `labels`) from columns given as constant attributes, short per-mark
//! attribute lists, or binary buffer slots ([`crate::buffer`]). A column
//! whose length disagrees with the layer is refused (never indexed out of
//! bounds).
//!
//! Marks live in their layer's units (world units, or DIPs from the content
//! box for `layer-space: screen`); [`MarkSpace`] maps them into the canvas's
//! layout space. Some marks are sized in DIPs whatever the zoom: rounded
//! `rects` corners, `symbols` with `layer-size-space: screen` and all
//! `labels`, so their geometry is built in layout space.

use std::collections::BTreeMap;
use std::sync::Arc;

use kurbo::{Affine, BezPath, ParamCurveNearest, Point, Rect, Shape, Stroke, Vec2};
use parley::{FontContext, Layout, LayoutContext};
use peniko::{Color, Fill, ImageQuality, ImageSampler};
use vello_cpu::{Image, ImageSource, PaintType, RenderContext, Resources};

use crate::attrs::{
    DEFAULT_FONT_FAMILY, GradientSpec, TextProps, is_gradient_syntax, parse_color, parse_fill_rule,
    parse_gradient, parse_stroke_cap, parse_stroke_dash, parse_stroke_join, parse_stroke_scaling,
};
use crate::buffer::{BufferErrorCode, MAX_LAYER_SLOT, PreparedBuffer, slot};
use crate::geometry::PreparedGeometry;
use crate::scene::SceneImage;
use crate::types::{ColorBrush, FillRule, StrokeCap, StrokeJoin, StrokeScaling};
use crate::viewport::{Interaction, ViewportFrame};

/// Pick radius around the pointer in DIPs for a mouse.
pub const MOUSE_PICK_RADIUS_DIP: f64 = 3.0;

/// Below this many marks a layer is scanned linearly instead of indexed.
const LINEAR_SCAN_MARKS: usize = 64;

/// How `canvas-world` maps into the content box (`canvas-fit`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CanvasFit {
    /// Uniform scale showing the whole world rect, centred.
    #[default]
    Contain,
    /// Uniform scale filling the box, centred, cropping the world rect.
    Cover,
    /// Independent x and y scales filling the box exactly.
    Fill,
    /// One world unit per DIP from the top-left corner.
    None,
}

/// Direction of world +Y (`canvas-y`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum YAxis {
    /// +Y points down, like the screen.
    #[default]
    Down,
    /// +Y points up, like charts and maps.
    Up,
}

/// Committed viewport relative to the fitted rest view (`canvas-viewport`).
///
/// A world point `p` is drawn where the rest view draws
/// `(p.x * scale_x + tx, p.y * scale_y + ty)`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Viewport {
    pub tx: f64,
    pub ty: f64,
    pub scale_x: f64,
    pub scale_y: f64,
}

impl Viewport {
    /// The rest view.
    pub const REST: Self = Self {
        tx: 0.0,
        ty: 0.0,
        scale_x: 1.0,
        scale_y: 1.0,
    };

    /// Construct an isotropic viewport with equal `scale_x` and `scale_y`.
    #[must_use]
    pub const fn uniform(tx: f64, ty: f64, scale: f64) -> Self {
        Self {
            tx,
            ty,
            scale_x: scale,
            scale_y: scale,
        }
    }
}

impl Default for Viewport {
    fn default() -> Self {
        Self::REST
    }
}

/// Units displayed by the zero-turn cartographic scale bar (`canvas-scale-bar`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ScaleBarUnits {
    #[default]
    Metric,
    Imperial,
    Dual,
}

/// Corner anchor of the zero-turn scale bar (`canvas-scale-bar`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ScaleBarAnchor {
    #[default]
    BottomRight,
    BottomLeft,
}

/// Configuration for the zero-turn `canvas-scale-bar` overlay.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ScaleBarProps {
    pub units: ScaleBarUnits,
    /// Metres per 1.0 world unit (must be finite and `> 0.0`).
    pub meters_per_world_unit: f64,
    pub anchor: ScaleBarAnchor,
    pub margin: Vec2,
    pub max_width_dip: f64,
}

/// Default brush preview style (`@viz.brush.fill;@viz.brush.stroke` light).
pub const BRUSH_STYLE_DEFAULT: (Color, Color) = (
    Color::from_rgba8(0x00, 0x5F, 0xB8, 0x2E),
    Color::from_rgba8(0x00, 0x5F, 0xB8, 0xFF),
);

/// Default scale-bar style (`bg`, `ink`, `border`).
pub const SCALE_BAR_STYLE_DEFAULT: (Color, Color, Color) = (
    Color::from_rgba8(0xFF, 0xFF, 0xFF, 0xCC),
    Color::from_rgba8(0x1E, 0x29, 0x3B, 0xFF),
    Color::from_rgba8(0x00, 0x00, 0x00, 0x22),
);

/// `prim-canvas` attributes.
#[derive(Clone, Debug, PartialEq)]
pub struct CanvasProps {
    pub world: Rect,
    pub fit: CanvasFit,
    pub y_axis: YAxis,
    /// The committed viewport; the drawn one is the scene's live preview.
    pub viewport: Viewport,
    pub interaction: Interaction,
    /// `canvas-cache: auto` (the default) caches the world layers' raster.
    pub cache: bool,
    /// Most `GraphicsSymbol` children exposed per labelled layer.
    pub a11y_threshold: usize,
    /// Focused-mark outline: outer and inner colour (`canvas-focus-ring`,
    /// `<outer>;<inner>`, Fluent `focus_outer` / `focus_inner`).
    pub focus_ring: (Color, Color),
    /// Optional brush/lasso clamping rectangle in DIPs relative to the content
    /// box origin (`canvas-brush-bounds`).
    pub brush_bounds: Option<Rect>,
    /// Selection brush/lasso fill and stroke (`canvas-brush-style`, `<fill>;<stroke>`).
    pub brush_style: (Color, Color),
    /// Optional zero-turn metric/imperial scale bar (`canvas-scale-bar`).
    pub scale_bar: Option<ScaleBarProps>,
    /// Scale bar pill `(bg, ink, border)` colours (`canvas-scale-bar-style`).
    pub scale_bar_style: (Color, Color, Color),
}

/// Default focused-mark outline: Fluent light `focus_outer` / `focus_inner`.
pub const FOCUS_RING_DEFAULT: (Color, Color) = (
    Color::from_rgba8(0x24, 0x24, 0x24, 0xFF),
    Color::from_rgba8(0xFF, 0xFF, 0xFF, 0xFF),
);

/// Default `canvas-a11y-threshold`.
pub const A11Y_THRESHOLD_DEFAULT: usize = 500;

/// Largest `canvas-a11y-threshold`.
pub const A11Y_THRESHOLD_MAX: usize = 2000;

impl Default for CanvasProps {
    fn default() -> Self {
        Self {
            world: Rect::new(0.0, 0.0, 1.0, 1.0),
            fit: CanvasFit::Contain,
            y_axis: YAxis::Down,
            viewport: Viewport::REST,
            interaction: Interaction::NONE,
            cache: true,
            a11y_threshold: A11Y_THRESHOLD_DEFAULT,
            focus_ring: FOCUS_RING_DEFAULT,
            brush_bounds: None,
            brush_style: BRUSH_STYLE_DEFAULT,
            scale_bar: None,
            scale_bar_style: SCALE_BAR_STYLE_DEFAULT,
        }
    }
}

impl CanvasProps {
    /// Brush clamping rectangle in canvas layout space (DIPs).
    #[must_use]
    pub fn brush_bounds_in_layout(&self, content: Rect) -> Rect {
        self.brush_bounds.map_or(content, |r| {
            (r + content.origin().to_vec2()).intersect(content)
        })
    }

    /// Apply one `canvas-*` attribute. Returns `Some(changed)` when `key`
    /// is a canvas attribute; invalid values reset it to its default.
    pub fn set_attr(&mut self, key: &str, value: &str) -> Option<bool> {
        let before = self.clone();
        match key {
            "canvas-world" => {
                self.world = parse_world_rect(value).unwrap_or(Self::default().world);
            }
            "canvas-fit" => {
                self.fit = match value.trim() {
                    "cover" => CanvasFit::Cover,
                    "fill" => CanvasFit::Fill,
                    "none" => CanvasFit::None,
                    _ => CanvasFit::Contain,
                };
            }
            "canvas-y" => {
                self.y_axis = if value.trim() == "up" {
                    YAxis::Up
                } else {
                    YAxis::Down
                };
            }
            "canvas-viewport" => {
                self.viewport = parse_viewport(value).unwrap_or(Viewport::REST);
            }
            "canvas-interaction" => self.interaction = Interaction::parse(value),
            "canvas-cache" => self.cache = value.trim() != "off",
            "canvas-focus-ring" => {
                self.focus_ring = value
                    .split_once(';')
                    .and_then(|(o, i)| Some((parse_color(o.trim())?, parse_color(i.trim())?)))
                    .unwrap_or(FOCUS_RING_DEFAULT);
            }
            "canvas-brush-bounds" => {
                self.brush_bounds = parse_floats::<4>(value)
                    .filter(|[_, _, w, h]| *w >= 0.0 && *h >= 0.0)
                    .map(|[x, y, w, h]| Rect::new(x, y, x + w, y + h));
            }
            "canvas-brush-style" => {
                self.brush_style = value
                    .split_once(';')
                    .and_then(|(f, s)| Some((parse_color(f.trim())?, parse_color(s.trim())?)))
                    .unwrap_or(BRUSH_STYLE_DEFAULT);
            }
            "canvas-scale-bar" => {
                self.scale_bar = parse_scale_bar(value);
            }
            "canvas-scale-bar-style" => {
                let mut parts = value.split(';').map(str::trim);
                let parsed = (|| {
                    let bg = parse_color(parts.next()?)?;
                    let ink = parse_color(parts.next()?)?;
                    let border = parts
                        .next()
                        .and_then(parse_color)
                        .unwrap_or(SCALE_BAR_STYLE_DEFAULT.2);
                    Some((bg, ink, border))
                })();
                self.scale_bar_style = parsed.unwrap_or(SCALE_BAR_STYLE_DEFAULT);
            }
            "canvas-a11y-threshold" => {
                self.a11y_threshold = value
                    .trim()
                    .parse::<usize>()
                    .map_or(A11Y_THRESHOLD_DEFAULT, |n| n.min(A11Y_THRESHOLD_MAX));
            }
            _ => return None,
        }
        Some(*self != before)
    }
}

/// Parse `canvas-scale-bar="units:<metric|imperial|dual>;meters:<f64>;anchor:<bottom-right|bottom-left>;margin:<x>,<y>;max-width:<dip>"`.
#[must_use]
pub fn parse_scale_bar(value: &str) -> Option<ScaleBarProps> {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed == "none" {
        return None;
    }
    let mut units = ScaleBarUnits::Metric;
    let mut meters = None;
    let mut anchor = ScaleBarAnchor::BottomRight;
    let mut margin = Vec2::new(12.0, 12.0);
    let mut max_width_dip = 140.0;
    for token in trimmed.split(';').map(str::trim) {
        if let Some(v) = token.strip_prefix("units:") {
            units = match v.trim() {
                "imperial" => ScaleBarUnits::Imperial,
                "dual" => ScaleBarUnits::Dual,
                _ => ScaleBarUnits::Metric,
            };
        } else if let Some(v) = token.strip_prefix("meters:") {
            meters = v
                .trim()
                .parse::<f64>()
                .ok()
                .filter(|m| m.is_finite() && *m > 0.0);
        } else if let Some(v) = token.strip_prefix("anchor:") {
            anchor = match v.trim() {
                "bottom-left" => ScaleBarAnchor::BottomLeft,
                _ => ScaleBarAnchor::BottomRight,
            };
        } else if let Some(v) = token.strip_prefix("margin:") {
            if let Some([mx, my]) = parse_floats::<2>(v)
                && mx >= 0.0
                && my >= 0.0
            {
                margin = Vec2::new(mx, my);
            }
        } else if let Some(v) = token.strip_prefix("max-width:")
            && let Ok(mw) = v.trim().parse::<f64>()
            && mw.is_finite()
            && mw >= 24.0
        {
            max_width_dip = mw.min(600.0);
        }
    }
    Some(ScaleBarProps {
        units,
        meters_per_world_unit: meters?,
        anchor,
        margin,
        max_width_dip,
    })
}

fn parse_floats<const N: usize>(value: &str) -> Option<[f64; N]> {
    let mut out = [0.0; N];
    let mut parts = value.split(',');
    for slot in &mut out {
        let v: f64 = parts.next()?.trim().parse().ok()?;
        if !v.is_finite() {
            return None;
        }
        *slot = v;
    }
    parts.next().is_none().then_some(out)
}

/// Parse `x,y,w,h` with `w > 0` and `h > 0`.
#[must_use]
pub fn parse_world_rect(value: &str) -> Option<Rect> {
    let [x, y, w, h] = parse_floats::<4>(value)?;
    (w > 0.0 && h > 0.0).then(|| Rect::new(x, y, x + w, y + h))
}

/// Parse `tx,ty,scale_x,scale_y` with `scale_x > 0` and `scale_y > 0`.
#[must_use]
pub fn parse_viewport(value: &str) -> Option<Viewport> {
    let [tx, ty, scale_x, scale_y] = parse_floats::<4>(value)?;
    (scale_x > 0.0 && scale_y > 0.0).then_some(Viewport {
        tx,
        ty,
        scale_x,
        scale_y,
    })
}

/// The single world-to-device mapping shared by paint, pick, events and
/// damage.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CanvasTransform {
    /// World units to the canvas's layout space (DIPs).
    pub world_to_dip: Affine,
    /// Inverse of `world_to_dip` (identity when singular).
    pub dip_to_world: Affine,
    /// World units spanned by one DIP (geometric mean of the two axes).
    pub world_units_per_dip: f64,
    /// World units spanned by one DIP along X and Y independently.
    pub world_units_per_dip_xy: (f64, f64),
}

impl CanvasTransform {
    /// `translate(content.origin) * fit * viewport * y_axis` at the
    /// committed viewport.
    #[must_use]
    pub fn compute(content: Rect, props: &CanvasProps) -> Self {
        Self::compute_at(content, props, props.viewport)
    }

    /// The rest view's mapping into DIPs: `translate(content.origin) * fit`.
    #[must_use]
    pub fn rest_to_dip(content: Rect, props: &CanvasProps) -> Affine {
        let world = props.world;
        let (ww, wh) = (
            world.width().max(f64::EPSILON),
            world.height().max(f64::EPSILON),
        );
        let (cw, ch) = (content.width().max(0.0), content.height().max(0.0));
        let (sx, sy) = match props.fit {
            CanvasFit::Fill => (cw / ww, ch / wh),
            CanvasFit::Contain => {
                let s = (cw / ww).min(ch / wh);
                (s, s)
            }
            CanvasFit::Cover => {
                let s = (cw / ww).max(ch / wh);
                (s, s)
            }
            CanvasFit::None => (1.0, 1.0),
        };
        let offset = if props.fit == CanvasFit::None {
            (0.0, 0.0)
        } else {
            ((cw - ww * sx) / 2.0, (ch - wh * sy) / 2.0)
        };
        Affine::translate((content.x0, content.y0))
            * Affine::translate(offset)
            * Affine::scale_non_uniform(sx, sy)
            * Affine::translate((-world.x0, -world.y0))
    }

    /// Gesture geometry of a canvas.
    #[must_use]
    pub fn frame(content: Rect, props: &CanvasProps) -> ViewportFrame {
        ViewportFrame {
            rest_to_dip: Self::rest_to_dip(content, props),
            world: props.world,
            content,
        }
    }

    /// The mapping at `viewport` (the live preview while a gesture runs).
    #[must_use]
    pub fn compute_at(content: Rect, props: &CanvasProps, viewport: Viewport) -> Self {
        let world = props.world;
        let viewport_xf = Affine::translate((viewport.tx, viewport.ty))
            * Affine::scale_non_uniform(viewport.scale_x, viewport.scale_y);
        let y_axis = match props.y_axis {
            YAxis::Down => Affine::IDENTITY,
            YAxis::Up => Affine::new([1.0, 0.0, 0.0, -1.0, 0.0, world.y0 + world.y1]),
        };
        let world_to_dip = Self::rest_to_dip(content, props) * viewport_xf * y_axis;
        let det = world_to_dip.determinant().abs();
        let (dip_to_world, world_units_per_dip, world_units_per_dip_xy) =
            if det > 1e-24 && det.is_finite() {
                let inv = world_to_dip.inverse();
                let [a, b, c, d, _, _] = inv.as_coeffs();
                (inv, 1.0 / det.sqrt(), (a.hypot(b), c.hypot(d)))
            } else {
                (Affine::IDENTITY, 1.0, (1.0, 1.0))
            };
        Self {
            world_to_dip,
            dip_to_world,
            world_units_per_dip,
            world_units_per_dip_xy,
        }
    }
}

/// Maximum number of active raster quads painted by a `LayerKind::Images` layer.
pub const MAX_IMAGE_QUADS: usize = 128;

/// Sampling filter for `LayerKind::Images` (`layer-image-sampling`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ImageSampling {
    Nearest,
    #[default]
    Linear,
}

/// Mark kind drawn by a layer (`layer-kind`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LayerKind {
    /// One mark per geometry feature (slot 0).
    Shapes,
    /// One rectangle per `x`, `y`, `w`, `h` entry.
    Rects,
    /// One polyline per `runs` entry over the `x`, `y` vertices.
    Lines,
    /// One copy of a symbol feature (slot 0, selected by `symbol_index` or
    /// feature 0) per `x`, `y` entry, scaled by `size` and rotated by
    /// `rotation` radians.
    Symbols,
    /// One text per `x`, `y` entry, laid out in DIPs and centred (by
    /// `layer-label-anchor`) on its point; overlapping labels of lower
    /// `layer-priority` are not drawn unless `layer-label-collide="none"`.
    Labels,
    /// World- or screen-anchored raster quads (`x`, `y`, `w`, `h`, `opacity`,
    /// capped at [`MAX_IMAGE_QUADS`]).
    Images,
}

/// Units of a symbol's `size` (`layer-size-space`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SizeSpace {
    /// DIPs: the symbol keeps its size and shape under zoom.
    #[default]
    Screen,
    /// Layer units: the symbol grows with zoom.
    World,
}

/// Default symbol `size` in DIPs (`layer-size-space: screen`).
pub const SYMBOL_SIZE_SCREEN_DEFAULT: f32 = 8.0;

/// Default symbol `size` in layer units (`layer-size-space: world`).
pub const SYMBOL_SIZE_WORLD_DEFAULT: f32 = 1.0;

/// Default label font size in DIPs (`layer-font-size`).
pub const LABEL_FONT_SIZE_DEFAULT: f32 = 12.0;

/// Which point of a label's box sits on its anchor point
/// (`layer-label-anchor`), as fractions of the box: `(0.5, 0.5)` centres
/// the text on the point, `(0.0, 0.5)` starts it there.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LabelAnchor {
    pub x: f64,
    pub y: f64,
}

impl LabelAnchor {
    /// The box's centre.
    pub const CENTER: Self = Self { x: 0.5, y: 0.5 };

    /// Parse `center` (or `middle`), `start` / `left`, `end` / `right`,
    /// `top`, `bottom`, `top-left`, `top-right`, `bottom-left` or
    /// `bottom-right`.
    #[must_use]
    pub fn parse(value: &str) -> Option<Self> {
        let (x, y) = match value.trim() {
            "center" | "middle" => (0.5, 0.5),
            "start" | "left" => (0.0, 0.5),
            "end" | "right" => (1.0, 0.5),
            "top" => (0.5, 0.0),
            "bottom" => (0.5, 1.0),
            "top-left" => (0.0, 0.0),
            "top-right" => (1.0, 0.0),
            "bottom-left" => (0.0, 1.0),
            "bottom-right" => (1.0, 1.0),
            _ => return None,
        };
        Some(Self { x, y })
    }
}

impl Default for LabelAnchor {
    fn default() -> Self {
        Self::CENTER
    }
}

/// Coordinate space of a layer (`layer-space`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum LayerSpace {
    /// Follows the canvas world transform.
    #[default]
    World,
    /// DIPs from the content box's top-left, ignoring the viewport.
    Screen,
}

/// Which painted parts of a mark take the pointer (`layer-pick`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum LayerPick {
    #[default]
    None,
    Fill,
    Stroke,
    Bounds,
    VisiblePainted,
}

/// A column given as one value for every mark or one value per mark.
#[derive(Clone, Debug, Default, PartialEq)]
pub enum Column<T> {
    #[default]
    Unset,
    Same(T),
    PerMark(Arc<[T]>),
}

impl<T: Copy> Column<T> {
    /// Value for mark `i` if the column is set and long enough.
    fn get(&self, i: usize) -> Option<T> {
        match self {
            Self::Unset => None,
            Self::Same(v) => Some(*v),
            Self::PerMark(values) => values.get(i).copied(),
        }
    }

    fn per_mark_len(&self) -> Option<usize> {
        match self {
            Self::PerMark(values) => Some(values.len()),
            _ => None,
        }
    }
}

/// Visible marks (`layer-visible`, slot 11).
#[derive(Clone, Debug, Default, PartialEq)]
pub enum Visibility {
    #[default]
    All,
    /// Mark ids that stay visible.
    Ids(Arc<[u32]>),
    /// LSB-first bitset by mark index.
    Bits(Arc<[u8]>),
}

/// `prim-layer` state: attribute columns, constant style and buffer slots.
#[derive(Clone, Debug, Default)]
pub struct LayerProps {
    pub key: String,
    pub kind: Option<LayerKind>,
    pub fill: Column<u32>,
    pub stroke: Column<u32>,
    pub x: Column<f32>,
    pub y: Column<f32>,
    pub w: Column<f32>,
    pub h: Column<f32>,
    pub opacity: Column<f32>,
    pub runs: Option<Arc<[u32]>>,
    pub ids: Option<Arc<[u32]>>,
    pub order: Option<Arc<[u32]>>,
    pub visible: Visibility,
    /// Per-mark text: accessible labels, and what a `labels` layer draws
    /// (`layer-a11y-labels` / `layer-text`, slot 14).
    pub labels: Option<Arc<[String]>>,
    /// Gradient laid over each mark's bounds (`layer-fill` given as
    /// `linear(...)` / `radial(...)`); `fill` is then constant.
    pub fill_gradient: Option<Arc<GradientSpec>>,
    /// Symbol size (`layer-size`, slot 8) in `size_space` units.
    pub size: Column<f32>,
    /// Symbol rotation in radians (`layer-rotation`, slot 9).
    pub rotation: Column<f32>,
    pub size_space: SizeSpace,
    /// Label font size in DIPs (`layer-font-size`).
    pub font_size: Column<f32>,
    /// Label font family (`layer-font-family`, default the UI font).
    pub font_family: String,
    /// Label font weight (`layer-font-weight`, `100..=900`, default `400`).
    pub font_weight: u16,
    /// Label OpenType tabular numerals (`layer-text-tabular`).
    pub text_tabular: bool,
    /// Label collision priority, higher wins (`layer-priority`).
    pub priority: Column<f32>,
    pub label_anchor: LabelAnchor,
    /// Label offset from its point in DIPs (`layer-label-offset`, `dx,dy`).
    pub label_offset: Vec2,
    /// Extra collision padding around each label in DIPs (`layer-label-padding`).
    pub label_padding: f64,
    /// Whether greedy label collision runs (`layer-label-collide`, default `true`).
    pub label_collide: bool,
    /// Optional per-layer screen-space clip rectangle in DIPs relative to
    /// the parent canvas content box origin (`layer-clip`).
    pub clip: Option<Rect>,
    /// Per-mark or uniform stroke width (`layer-stroke-width`, slot 15).
    pub stroke_width: Column<f32>,
    pub stroke_scaling: StrokeScaling,
    pub stroke_join: StrokeJoin,
    pub stroke_cap: StrokeCap,
    pub stroke_dash: Vec<f64>,
    pub stroke_dash_offset: f64,
    /// Optional dash palette (`layer-stroke-dash-palette`) indexed by `stroke_dash_index`.
    pub stroke_dash_palette: Vec<(Vec<f64>, f64)>,
    /// Per-mark dash palette index (`layer-stroke-dash-index`, slot 16).
    pub stroke_dash_index: Column<u32>,
    /// Per-mark symbol atlas feature index (`layer-symbol-index`, slot 17).
    pub symbol_index: Column<u32>,
    /// Sampling mode for `LayerKind::Images` (`layer-image-sampling`).
    pub image_sampling: ImageSampling,
    /// Optional explicit raster binding ids for `LayerKind::Images` (`layer-image-ids`).
    pub image_ids: Option<Arc<[u32]>>,
    /// Direct raster attachments keyed by binding id for `LayerKind::Images`.
    pub images: BTreeMap<u32, SceneImage>,
    pub fill_rule: FillRule,
    /// Corner radius of `rects` marks, in DIPs.
    pub rect_radius: f64,
    pub space: LayerSpace,
    pub pick: LayerPick,
    pub hover_fill: Option<u32>,
    pub hover_stroke: Option<u32>,
    /// Keep the layer's own colours under High Contrast
    /// (`layer-hc-preserve-color`), for colour that encodes data.
    pub hc_preserve_color: bool,
    /// Buffer slots (service kind `121`); a slot overrides its attribute.
    pub slots: [Option<Arc<PreparedBuffer>>; MAX_LAYER_SLOT as usize + 1],
}

impl LayerProps {
    /// Fresh layer state with the documented defaults.
    #[must_use]
    pub fn new() -> Self {
        Self {
            stroke_width: Column::Same(1.0),
            stroke_scaling: StrokeScaling::Screen,
            stroke_join: StrokeJoin::Miter,
            stroke_cap: StrokeCap::Butt,
            font_family: DEFAULT_FONT_FAMILY.to_owned(),
            font_weight: 400,
            text_tabular: false,
            label_padding: 0.0,
            label_collide: true,
            ..Self::default()
        }
    }

    /// This layer's screen-space clip rect translated into layout coordinates
    /// and intersected with the parent canvas `content` box.
    #[must_use]
    pub fn clip_in_layout(&self, content: Rect) -> Option<Rect> {
        self.clip.map(|r| {
            let shifted = r + content.origin().to_vec2();
            shifted.intersect(content)
        })
    }

    /// Apply one `layer-*` attribute. Returns `Some(changed)` when `key` is a
    /// layer attribute; invalid values reset it to its default.
    pub fn set_attr(&mut self, key: &str, value: &str) -> Option<bool> {
        let defaults = Self::new();
        let v = value.trim();
        macro_rules! set {
            ($field:ident, $value:expr) => {{
                let next = $value;
                let changed = self.$field != next;
                self.$field = next;
                changed
            }};
        }
        let changed = match key {
            "layer-key" => set!(key, v.to_owned()),
            "layer-kind" => set!(
                kind,
                match v {
                    "shapes" => Some(LayerKind::Shapes),
                    "rects" => Some(LayerKind::Rects),
                    "lines" => Some(LayerKind::Lines),
                    "symbols" => Some(LayerKind::Symbols),
                    "labels" => Some(LayerKind::Labels),
                    "images" => Some(LayerKind::Images),
                    _ => None,
                }
            ),
            "layer-clip" => set!(
                clip,
                parse_floats::<4>(v)
                    .filter(|[_, _, w, h]| *w >= 0.0 && *h >= 0.0)
                    .map(|[x, y, w, h]| Rect::new(x, y, x + w, y + h))
            ),
            "layer-fill" if is_gradient_syntax(v) => {
                let gradient = parse_gradient(v).map(Arc::new);
                // A gradient fills every mark; the colour only marks them
                // filled (picking, `visible-painted`).
                let fill = if gradient.is_some() {
                    Column::Same(u32::MAX)
                } else {
                    Column::Unset
                };
                let a = set!(fill_gradient, gradient);
                let b = set!(fill, fill);
                a || b
            }
            "layer-fill" => {
                let a = set!(fill_gradient, None);
                let b = set!(fill, parse_color_column(v));
                a || b
            }
            "layer-stroke" => set!(stroke, parse_color_column(v)),
            // `x` gives the mark (or vertex) count, so one number is a
            // one-element list; `y` may be one constant (a shared baseline).
            "layer-x" => set!(x, as_per_mark(parse_float_column(v))),
            "layer-y" => set!(y, parse_float_column(v)),
            "layer-w" => set!(w, parse_float_column(v)),
            "layer-h" => set!(h, parse_float_column(v)),
            "layer-opacity" => set!(opacity, parse_float_column(v)),
            "layer-size" => set!(size, parse_float_column(v)),
            "layer-rotation" | "layer-label-rotation" => set!(rotation, parse_float_column(v)),
            "layer-size-space" => set!(
                size_space,
                if v == "world" {
                    SizeSpace::World
                } else {
                    SizeSpace::Screen
                }
            ),
            "layer-font-size" => set!(font_size, parse_float_column(v)),
            "layer-font-family" => set!(
                font_family,
                if v.is_empty() {
                    DEFAULT_FONT_FAMILY.to_owned()
                } else {
                    v.to_owned()
                }
            ),
            "layer-font-weight" => set!(
                font_weight,
                v.parse::<u16>()
                    .ok()
                    .map_or(defaults.font_weight, |w| w.clamp(100, 900))
            ),
            "layer-text-tabular" => set!(text_tabular, v == "true"),
            "layer-priority" => set!(priority, parse_float_column(v)),
            "layer-label-anchor" => set!(label_anchor, LabelAnchor::parse(v).unwrap_or_default()),
            "layer-label-offset" => set!(
                label_offset,
                parse_floats::<2>(v).map_or(Vec2::ZERO, |[dx, dy]| Vec2::new(dx, dy))
            ),
            "layer-label-padding" => set!(
                label_padding,
                v.parse::<f64>()
                    .ok()
                    .filter(|p| p.is_finite() && *p >= 0.0)
                    .unwrap_or(0.0)
            ),
            "layer-label-collide" => set!(label_collide, v != "none"),
            "layer-runs" => set!(runs, parse_u32_list(v)),
            "layer-ids" => set!(ids, parse_u32_list(v)),
            "layer-order" => set!(
                order,
                if v.is_empty() || v == "natural" {
                    None
                } else {
                    parse_u32_list(v)
                }
            ),
            "layer-visible" => set!(
                visible,
                if v.is_empty() || v == "all" {
                    Visibility::All
                } else if v == "none" {
                    Visibility::Ids(Arc::from([]))
                } else {
                    parse_u32_list(v).map_or(Visibility::All, Visibility::Ids)
                }
            ),
            "layer-a11y-labels" | "layer-text" => set!(
                labels,
                (!value.is_empty()).then(|| value.split('\n').map(str::to_owned).collect())
            ),
            "layer-stroke-width" => set!(
                stroke_width,
                match parse_non_negative_float_column(v) {
                    Column::Unset => defaults.stroke_width,
                    col => col,
                }
            ),
            "layer-stroke-scaling" => set!(
                stroke_scaling,
                parse_stroke_scaling(v).unwrap_or(defaults.stroke_scaling)
            ),
            "layer-stroke-join" => {
                set!(
                    stroke_join,
                    parse_stroke_join(v).unwrap_or(defaults.stroke_join)
                )
            }
            "layer-stroke-cap" => {
                set!(
                    stroke_cap,
                    parse_stroke_cap(v).unwrap_or(defaults.stroke_cap)
                )
            }
            "layer-stroke-dash" => {
                let (dash, offset) = parse_stroke_dash(v).unwrap_or_default();
                let a = set!(stroke_dash, dash);
                let b = set!(stroke_dash_offset, offset);
                a || b
            }
            "layer-stroke-dash-palette" => {
                set!(stroke_dash_palette, parse_dash_palette(v))
            }
            "layer-stroke-dash-index" => {
                set!(stroke_dash_index, parse_u32_column(v))
            }
            "layer-symbol-index" => {
                set!(symbol_index, parse_u32_column(v))
            }
            "layer-image-sampling" => set!(
                image_sampling,
                if v == "nearest" {
                    ImageSampling::Nearest
                } else {
                    ImageSampling::Linear
                }
            ),
            "layer-image-ids" => set!(image_ids, parse_u32_list(v)),
            "layer-fill-rule" => set!(fill_rule, parse_fill_rule(v).unwrap_or_default()),
            "layer-rect-radius" => set!(
                rect_radius,
                v.parse::<f64>()
                    .ok()
                    .filter(|r| r.is_finite() && *r >= 0.0)
                    .unwrap_or(0.0)
            ),
            "layer-space" => set!(
                space,
                if v == "screen" {
                    LayerSpace::Screen
                } else {
                    LayerSpace::World
                }
            ),
            "layer-pick" => set!(
                pick,
                match v {
                    "fill" => LayerPick::Fill,
                    "stroke" => LayerPick::Stroke,
                    "bounds" => LayerPick::Bounds,
                    "visible-painted" => LayerPick::VisiblePainted,
                    _ => LayerPick::None,
                }
            ),
            "layer-hover-fill" => set!(hover_fill, parse_color(v).map(pack_color)),
            "layer-hover-stroke" => set!(hover_stroke, parse_color(v).map(pack_color)),
            "layer-hc-preserve-color" => set!(hc_preserve_color, v == "true"),
            _ => return None,
        };
        Some(changed)
    }

    /// Attach (`Some`) or clear (`None`) a prepared buffer slot.
    ///
    /// # Errors
    ///
    /// `UnknownSlot` past slot 17 and `InvalidBytes` when the buffer's type
    /// does not belong in `slot`.
    pub fn attach(
        &mut self,
        slot_id: u16,
        buffer: Option<Arc<PreparedBuffer>>,
    ) -> Result<bool, BufferErrorCode> {
        let index = usize::from(slot_id);
        if slot_id > MAX_LAYER_SLOT {
            return Err(BufferErrorCode::UnknownSlot);
        }
        if let Some(b) = buffer.as_deref() {
            let fits = matches!(
                (slot_id, b),
                (slot::GEOMETRY, PreparedBuffer::Geometry(_))
                    | (slot::FILL | slot::STROKE, PreparedBuffer::Colors(_))
                    | (
                        slot::RUNS
                            | slot::ORDER
                            | slot::IDS
                            | slot::STROKE_DASH
                            | slot::SYMBOL_INDEX,
                        PreparedBuffer::Indices(_)
                    )
                    | (slot::VISIBLE, PreparedBuffer::Bits(_))
                    | (slot::LABELS, PreparedBuffer::Strings(_))
                    | (
                        slot::X
                            | slot::Y
                            | slot::W
                            | slot::H
                            | slot::SIZE
                            | slot::ROTATION
                            | slot::OPACITY
                            | slot::STROKE_WIDTH,
                        PreparedBuffer::Floats(_)
                    )
            );
            if !fits {
                return Err(BufferErrorCode::InvalidBytes);
            }
        }
        let changed = match (&self.slots[index], &buffer) {
            (Some(a), Some(b)) => !Arc::ptr_eq(a, b),
            (None, None) => false,
            _ => true,
        };
        self.slots[index] = buffer;
        Ok(changed)
    }

    fn slot(&self, slot_id: u16) -> Option<&PreparedBuffer> {
        self.slots.get(usize::from(slot_id))?.as_deref()
    }

    /// The prepared geometry (slot 0) of a `shapes` layer.
    #[must_use]
    pub fn geometry(&self) -> Option<&Arc<PreparedGeometry>> {
        match self.slot(slot::GEOMETRY)? {
            PreparedBuffer::Geometry(g) => Some(g),
            _ => None,
        }
    }

    fn float_column(&self, slot_id: u16, attr: &Column<f32>) -> Column<f32> {
        match self.slot(slot_id) {
            Some(PreparedBuffer::Floats(v)) => Column::PerMark(Arc::clone(v)),
            _ => attr.clone(),
        }
    }

    fn color_column(&self, slot_id: u16, attr: &Column<u32>) -> Column<u32> {
        match self.slot(slot_id) {
            Some(PreparedBuffer::Colors(v)) => Column::PerMark(Arc::clone(v)),
            _ => attr.clone(),
        }
    }

    fn index_list(&self, slot_id: u16, attr: Option<&Arc<[u32]>>) -> Option<Arc<[u32]>> {
        match self.slot(slot_id) {
            Some(PreparedBuffer::Indices(v)) => Some(Arc::clone(v)),
            _ => attr.cloned(),
        }
    }

    fn index_column(&self, slot_id: u16, attr: &Column<u32>) -> Column<u32> {
        match self.slot(slot_id) {
            Some(PreparedBuffer::Indices(v)) => Column::PerMark(Arc::clone(v)),
            _ => attr.clone(),
        }
    }

    /// Resolve attributes and slots into the columns painting and picking
    /// use, refusing any column whose length disagrees with the mark count.
    #[must_use]
    pub fn resolve(&self) -> ResolvedLayer {
        let mut mismatched = Vec::new();
        let x = self.float_column(slot::X, &self.x);
        let y = self.float_column(slot::Y, &self.y);
        let runs = self.index_list(slot::RUNS, self.runs.as_ref());
        let geometry = self.geometry().cloned();
        let raw_count = match self.kind {
            Some(LayerKind::Shapes) => geometry.as_ref().map_or(0, |g| g.feature_count()),
            Some(LayerKind::Rects | LayerKind::Symbols | LayerKind::Labels | LayerKind::Images) => {
                x.per_mark_len().unwrap_or(0)
            }
            Some(LayerKind::Lines) => runs.as_ref().map_or(0, |r| r.len()),
            None => 0,
        };
        // Columns are checked against the natural count `raw_count`; a missing
        // or mismatched geometric column then hides the whole layer.
        let mut drawable = true;
        match self.kind {
            Some(LayerKind::Rects | LayerKind::Symbols | LayerKind::Labels | LayerKind::Images) => {
                drawable &= check(&mut mismatched, slot::Y, y.per_mark_len(), raw_count)
                    && y != Column::Unset;
            }
            Some(LayerKind::Lines) => {
                let verts = x.per_mark_len().unwrap_or(0);
                let runs_ok = runs.as_ref().is_none_or(|r| {
                    r.windows(2).all(|p| p[0] <= p[1])
                        && r.last().is_none_or(|&e| e as usize <= verts)
                });
                if !runs_ok {
                    mismatched.push(slot::RUNS);
                }
                drawable &= check(&mut mismatched, slot::Y, y.per_mark_len(), verts) && runs_ok;
            }
            _ => {}
        }
        let w = sized(
            &mut mismatched,
            slot::W,
            self.float_column(slot::W, &self.w),
            raw_count,
        );
        let h = sized(
            &mut mismatched,
            slot::H,
            self.float_column(slot::H, &self.h),
            raw_count,
        );
        if matches!(self.kind, Some(LayerKind::Rects | LayerKind::Images)) {
            drawable &= w != Column::Unset && h != Column::Unset;
        }
        let opacity = sized(
            &mut mismatched,
            slot::OPACITY,
            self.float_column(slot::OPACITY, &self.opacity),
            raw_count,
        );
        let fill = sized(
            &mut mismatched,
            slot::FILL,
            self.color_column(slot::FILL, &self.fill),
            raw_count,
        );
        let stroke = sized(
            &mut mismatched,
            slot::STROKE,
            self.color_column(slot::STROKE, &self.stroke),
            raw_count,
        );
        let stroke_width = sized(
            &mut mismatched,
            slot::STROKE_WIDTH,
            self.float_column(slot::STROKE_WIDTH, &self.stroke_width),
            raw_count,
        );
        let max_stroke_width = match &stroke_width {
            Column::Unset => 1.0,
            Column::Same(v) => f64::from(v.max(0.0)),
            Column::PerMark(vs) => vs.iter().copied().fold(0.0f32, |m, v| m.max(v.max(0.0))) as f64,
        };
        let stroke_dash_index = sized(
            &mut mismatched,
            slot::STROKE_DASH,
            self.index_column(slot::STROKE_DASH, &self.stroke_dash_index),
            raw_count,
        );
        let symbol_index = sized(
            &mut mismatched,
            slot::SYMBOL_INDEX,
            self.index_column(slot::SYMBOL_INDEX, &self.symbol_index),
            raw_count,
        );
        let ids = self
            .index_list(slot::IDS, self.ids.as_ref())
            .filter(|ids| check(&mut mismatched, slot::IDS, Some(ids.len()), raw_count));
        let order = self
            .index_list(slot::ORDER, self.order.as_ref())
            .filter(|order| {
                let mut seen = vec![false; raw_count];
                let ok = order.len() <= raw_count
                    && order.iter().all(|&i| {
                        let fresh = seen.get(i as usize).is_some_and(|s| !s);
                        if fresh {
                            seen[i as usize] = true;
                        }
                        fresh
                    });
                if !ok {
                    mismatched.push(slot::ORDER);
                }
                ok
            });
        let visible = match self.slot(slot::VISIBLE) {
            Some(PreparedBuffer::Bits(bits)) => {
                if bits.len() == raw_count.div_ceil(8) {
                    Visibility::Bits(Arc::clone(bits))
                } else {
                    mismatched.push(slot::VISIBLE);
                    Visibility::All
                }
            }
            _ => self.visible.clone(),
        };
        let mut labels = match self.slot(slot::LABELS) {
            Some(PreparedBuffer::Strings(s)) => Some(Arc::clone(s)),
            _ => self.labels.clone(),
        };
        match self.kind {
            Some(LayerKind::Symbols) => {
                drawable &= geometry.as_ref().is_some_and(|g| g.feature_count() > 0);
            }
            Some(LayerKind::Labels) => {
                // The text is what a `labels` layer draws: it must fit.
                if labels.as_ref().is_some_and(|l| l.len() != raw_count) {
                    mismatched.push(slot::LABELS);
                    labels = None;
                }
                drawable &= labels.is_some();
            }
            _ => {}
        }
        let size = sized(
            &mut mismatched,
            slot::SIZE,
            self.float_column(slot::SIZE, &self.size),
            raw_count,
        );
        let rotation = sized(
            &mut mismatched,
            slot::ROTATION,
            self.float_column(slot::ROTATION, &self.rotation),
            raw_count,
        );
        // Attribute-only columns: a misfit is dropped (no slot to report).
        let font_size = fitted(self.font_size.clone(), raw_count);
        let priority = fitted(self.priority.clone(), raw_count);
        let image_ids = self
            .image_ids
            .as_ref()
            .filter(|ids| ids.len() == raw_count)
            .cloned();
        // A fill slot overrides the attribute, gradient included.
        let fill_gradient = match self.slot(slot::FILL) {
            Some(PreparedBuffer::Colors(_)) => None,
            _ => self.fill_gradient.clone(),
        };
        let count = if !drawable {
            0
        } else if self.kind == Some(LayerKind::Images) {
            raw_count.min(MAX_IMAGE_QUADS)
        } else {
            raw_count
        };
        ResolvedLayer {
            kind: self.kind,
            count,
            geometry,
            x,
            y,
            w,
            h,
            runs,
            fill,
            stroke,
            stroke_width,
            max_stroke_width,
            stroke_dash_palette: Arc::from(self.stroke_dash_palette.as_slice()),
            stroke_dash_index,
            symbol_index,
            opacity,
            ids,
            order,
            visible,
            labels,
            fill_gradient,
            size,
            rotation,
            size_space: self.size_space,
            font_size,
            font_weight: self.font_weight,
            text_tabular: self.text_tabular,
            priority,
            label_anchor: self.label_anchor,
            label_offset: self.label_offset,
            label_padding: self.label_padding,
            label_collide: self.label_collide,
            label_layouts: None,
            image_ids,
            mismatched,
        }
    }

    fn stroke_style_with(&self, width: f64, dash: &[f64], offset: f64) -> Stroke {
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
        let stroke = Stroke::new(width).with_join(join).with_caps(cap);
        if dash.is_empty() {
            stroke
        } else {
            stroke.with_dashes(offset, dash.iter().copied())
        }
    }
}

/// Whether a per-mark column of length `len` fits `want` marks; records
/// `slot` as mismatched when it does not.
fn check(mismatched: &mut Vec<u16>, slot: u16, len: Option<usize>, want: usize) -> bool {
    let ok = len.is_none_or(|l| l == want);
    if !ok {
        mismatched.push(slot);
    }
    ok
}

/// `col` when it fits `count` marks, else `Unset` (recorded as mismatched).
fn sized<T: Copy>(mismatched: &mut Vec<u16>, slot: u16, col: Column<T>, count: usize) -> Column<T> {
    if check(mismatched, slot, col.per_mark_len(), count) {
        col
    } else {
        Column::Unset
    }
}

/// `col` when it fits `count` marks, else `Unset`.
fn fitted<T: Copy>(col: Column<T>, count: usize) -> Column<T> {
    if col.per_mark_len().is_none_or(|l| l == count) {
        col
    } else {
        Column::Unset
    }
}

/// Columns of one layer resolved for a paint or pick pass.
#[derive(Clone, Debug)]
pub struct ResolvedLayer {
    pub kind: Option<LayerKind>,
    /// Mark count `N` (0 when a required column is missing or mismatched).
    pub count: usize,
    pub geometry: Option<Arc<PreparedGeometry>>,
    pub x: Column<f32>,
    pub y: Column<f32>,
    pub w: Column<f32>,
    pub h: Column<f32>,
    pub runs: Option<Arc<[u32]>>,
    pub fill: Column<u32>,
    pub stroke: Column<u32>,
    pub stroke_width: Column<f32>,
    /// Maximum stroke width across marks, for culling and broad-phase picking.
    pub max_stroke_width: f64,
    pub stroke_dash_palette: Arc<[(Vec<f64>, f64)]>,
    pub stroke_dash_index: Column<u32>,
    pub symbol_index: Column<u32>,
    pub opacity: Column<f32>,
    pub ids: Option<Arc<[u32]>>,
    pub order: Option<Arc<[u32]>>,
    pub visible: Visibility,
    pub labels: Option<Arc<[String]>>,
    pub fill_gradient: Option<Arc<GradientSpec>>,
    pub size: Column<f32>,
    pub rotation: Column<f32>,
    pub size_space: SizeSpace,
    pub font_size: Column<f32>,
    pub font_weight: u16,
    pub text_tabular: bool,
    pub priority: Column<f32>,
    pub label_anchor: LabelAnchor,
    pub label_offset: Vec2,
    pub label_padding: f64,
    pub label_collide: bool,
    /// Laid-out label text of a `labels` layer (built by the scene, which
    /// owns the fonts); without it label sizes are estimated.
    pub label_layouts: Option<Arc<LabelLayouts>>,
    /// Explicit raster binding ids for `LayerKind::Images`.
    pub image_ids: Option<Arc<[u32]>>,
    /// Slots refused because their length disagrees with `count`.
    pub mismatched: Vec<u16>,
}

impl ResolvedLayer {
    /// Stable id of mark `i`: the `ids` column, else the feature id, else `i`.
    #[must_use]
    pub fn mark_id(&self, i: usize) -> u32 {
        if let Some(id) = self.ids.as_ref().and_then(|ids| ids.get(i)) {
            return *id;
        }
        if let Some(f) = self.geometry.as_ref().and_then(|g| g.features().get(i)) {
            return f.id;
        }
        u32::try_from(i).unwrap_or(u32::MAX)
    }

    /// Index of the mark with `id`.
    #[must_use]
    pub fn index_of(&self, id: u32) -> Option<usize> {
        (0..self.count).find(|&i| self.mark_id(i) == id)
    }

    /// Whether mark `i` is shown.
    #[must_use]
    pub fn is_visible(&self, i: usize) -> bool {
        match &self.visible {
            Visibility::All => true,
            Visibility::Ids(ids) => ids.contains(&self.mark_id(i)),
            Visibility::Bits(bits) => bits.get(i / 8).is_some_and(|b| b & (1 << (i % 8)) != 0),
        }
    }

    /// Mark indices in draw order (back to front), visible marks only.
    #[must_use]
    pub fn draw_order(&self) -> Vec<usize> {
        let indices: Vec<usize> = match &self.order {
            Some(order) => order.iter().map(|&i| i as usize).collect(),
            None => (0..self.count).collect(),
        };
        indices
            .into_iter()
            .filter(|&i| self.is_visible(i))
            .collect()
    }

    /// Stroke width of mark `i` (defaults to 1.0 when unset).
    #[must_use]
    pub fn mark_stroke_width(&self, i: usize) -> f64 {
        f64::from(self.stroke_width.get(i).unwrap_or(1.0).max(0.0))
    }

    /// Dash pattern and offset for mark `i`: palette entry when
    /// `stroke_dash_palette` is non-empty, else the layer's scalar dash.
    #[must_use]
    pub fn dash_for<'a>(&'a self, props: &'a LayerProps, i: usize) -> (&'a [f64], f64) {
        if !self.stroke_dash_palette.is_empty() {
            let idx = self.stroke_dash_index.get(i).unwrap_or(0) as usize;
            let entry = self
                .stroke_dash_palette
                .get(idx)
                .or_else(|| self.stroke_dash_palette.first());
            if let Some((pattern, offset)) = entry {
                return (pattern.as_slice(), *offset);
            }
        }
        (props.stroke_dash.as_slice(), props.stroke_dash_offset)
    }

    /// Outline of mark `i` in layer units (`None` for empty or invalid
    /// marks, and for `symbols`, `labels`, and `images`).
    #[must_use]
    pub fn mark_path(&self, i: usize) -> Option<BezPath> {
        match self.kind? {
            LayerKind::Shapes => Some(self.geometry.as_ref()?.features().get(i)?.path.clone()),
            LayerKind::Rects => {
                // Rounded corners are in DIPs and applied when painting.
                Some(self.mark_rect(i)?.to_path(0.1))
            }
            LayerKind::Lines => {
                let runs = self.runs.as_ref()?;
                let end = *runs.get(i)? as usize;
                let start = if i == 0 {
                    0
                } else {
                    *runs.get(i - 1)? as usize
                };
                let mut path = BezPath::new();
                for v in start..end {
                    let p = Point::new(f64::from(self.x.get(v)?), f64::from(self.y.get(v)?));
                    if v == start {
                        path.move_to(p);
                    } else {
                        path.line_to(p);
                    }
                }
                (end > start).then_some(path)
            }
            LayerKind::Symbols | LayerKind::Labels | LayerKind::Images => None,
        }
    }

    /// World rectangle of a `rects` or `images` mark (negative sizes are empty).
    fn mark_rect(&self, i: usize) -> Option<Rect> {
        let x = f64::from(self.x.get(i)?);
        let y = f64::from(self.y.get(i)?);
        let w = f64::from(self.w.get(i)?.max(0.0));
        let h = f64::from(self.h.get(i)?.max(0.0));
        Some(Rect::new(x, y, x + w, y + h))
    }

    /// Bounds of mark `i` in layer units, for culling and `bounds` picking.
    #[must_use]
    pub fn mark_bounds(&self, i: usize, space: &MarkSpace) -> Option<Rect> {
        match self.kind? {
            LayerKind::Shapes => Some(self.geometry.as_ref()?.features().get(i)?.bbox),
            LayerKind::Rects | LayerKind::Images => self.mark_rect(i),
            LayerKind::Lines => self.mark_path(i).map(|p| p.bounding_box()),
            LayerKind::Symbols => {
                let (m, in_layout) = self.symbol_affine(i, space)?;
                let b = m.transform_rect_bbox(self.symbol_for(i)?.1);
                Some(if in_layout {
                    space.from_layout.transform_rect_bbox(b)
                } else {
                    b
                })
            }
            LayerKind::Labels => Some(
                space
                    .from_layout
                    .transform_rect_bbox(self.label_box(i, space)?),
            ),
        }
    }

    /// Bounds of mark `i` in the canvas's layout space (DIPs): what
    /// accessibility, the focus ring and keyboard events use.
    #[must_use]
    pub fn mark_layout_bounds(&self, i: usize, space: &MarkSpace) -> Option<Rect> {
        match self.kind? {
            LayerKind::Symbols => {
                let (m, in_layout) = self.symbol_affine(i, space)?;
                let b = m.transform_rect_bbox(self.symbol_for(i)?.1);
                Some(if in_layout {
                    b
                } else {
                    space.to_layout.transform_rect_bbox(b)
                })
            }
            LayerKind::Labels => self.label_box(i, space),
            _ => Some(
                space
                    .to_layout
                    .transform_rect_bbox(self.mark_bounds(i, space)?),
            ),
        }
    }

    /// The symbol of a `symbols` layer: slot 0's first feature and its bounds.
    #[must_use]
    pub fn symbol(&self) -> Option<(&BezPath, Rect)> {
        let f = self.geometry.as_ref()?.features().first()?;
        Some((&f.path, f.bbox))
    }

    /// Symbol feature for mark `i` from slot 0's feature atlas (falls back to
    /// feature `0` when `symbol_index` is unset; returns `None` when out of
    /// range).
    #[must_use]
    pub fn symbol_for(&self, i: usize) -> Option<(&BezPath, Rect)> {
        match &self.symbol_index {
            Column::Unset => self.symbol(),
            col => {
                let idx = col.get(i)? as usize;
                let f = self.geometry.as_ref()?.features().get(idx)?;
                Some((&f.path, f.bbox))
            }
        }
    }

    /// Size of symbol `i` in its size space (default 8 DIPs or 1 unit).
    fn symbol_size(&self, i: usize) -> f64 {
        let default = match self.size_space {
            SizeSpace::Screen => SYMBOL_SIZE_SCREEN_DEFAULT,
            SizeSpace::World => SYMBOL_SIZE_WORLD_DEFAULT,
        };
        f64::from(self.size.get(i).unwrap_or(default).max(0.0))
    }

    /// Symbol-units-to-mark mapping of symbol `i`:
    /// `translate(x, y) * rotate(rotation) * scale(size)`, and whether it maps
    /// into layout space (`size-space: screen`: size in DIPs and rotation on
    /// screen) rather than layer units. `None` for a zero size.
    #[must_use]
    pub fn symbol_affine(&self, i: usize, space: &MarkSpace) -> Option<(Affine, bool)> {
        let p = Point::new(f64::from(self.x.get(i)?), f64::from(self.y.get(i)?));
        let size = self.symbol_size(i);
        if size <= 0.0 {
            return None;
        }
        let rotation = f64::from(self.rotation.get(i).unwrap_or(0.0));
        let in_layout = self.size_space == SizeSpace::Screen;
        let at = if in_layout { space.to_layout * p } else { p };
        Some((
            Affine::translate(at.to_vec2()) * Affine::rotate(rotation) * Affine::scale(size),
            in_layout,
        ))
    }

    /// Font size of label `i` in DIPs.
    #[must_use]
    pub fn label_font_size(&self, i: usize) -> f32 {
        self.font_size
            .get(i)
            .filter(|s| *s > 0.0)
            .unwrap_or(LABEL_FONT_SIZE_DEFAULT)
    }

    /// Size of label `i`'s text in DIPs: its layout, else an estimate from
    /// the font size (`0.55 em` per character, `1.25 em` high) when no font
    /// laid it out. `None` for a missing or empty text.
    #[must_use]
    pub fn label_size(&self, i: usize) -> Option<Vec2> {
        let text = self.labels.as_ref()?.get(i)?;
        if text.is_empty() {
            return None;
        }
        if let Some(Some(l)) = self.label_layouts.as_ref().and_then(|l| l.items.get(i))
            && l.size.x > 0.0
        {
            return Some(l.size);
        }
        let em = f64::from(self.label_font_size(i));
        Some(Vec2::new(
            0.55 * em * text.chars().count() as f64,
            1.25 * em,
        ))
    }

    /// Layout-space affine transform and unrotated text size of label `i`:
    /// translates to the anchor point plus offset, rotates by `rotation`
    /// radians clockwise, then shifts by `-size * label_anchor`.
    #[must_use]
    pub fn label_transform(&self, i: usize, space: &MarkSpace) -> Option<(Affine, Vec2)> {
        let p = Point::new(f64::from(self.x.get(i)?), f64::from(self.y.get(i)?));
        let size = self.label_size(i)?;
        let at = space.to_layout * p + self.label_offset;
        let angle = f64::from(self.rotation.get(i).unwrap_or(0.0));
        let anchor_shift = Vec2::new(-size.x * self.label_anchor.x, -size.y * self.label_anchor.y);
        let xf = if angle == 0.0 {
            Affine::translate(at.to_vec2() + anchor_shift)
        } else {
            Affine::translate(at.to_vec2())
                * Affine::rotate(angle)
                * Affine::translate(anchor_shift)
        };
        Some((xf, size))
    }

    /// Layout-space axis-aligned bounding box of label `i`.
    #[must_use]
    pub fn label_box(&self, i: usize, space: &MarkSpace) -> Option<Rect> {
        let angle = f64::from(self.rotation.get(i).unwrap_or(0.0));
        if angle == 0.0 {
            let p = Point::new(f64::from(self.x.get(i)?), f64::from(self.y.get(i)?));
            let size = self.label_size(i)?;
            let at = space.to_layout * p + self.label_offset;
            let origin = Point::new(
                size.x.mul_add(-self.label_anchor.x, at.x),
                size.y.mul_add(-self.label_anchor.y, at.y),
            );
            return Some(Rect::from_origin_size(origin, size.to_size()));
        }
        let (xf, size) = self.label_transform(i, space)?;
        Some(xf.transform_rect_bbox(Rect::from_origin_size(Point::ZERO, size.to_size())))
    }

    /// Which labels are drawn (by mark index): shown labels in decreasing
    /// `priority` (ties in draw order), each skipped when its box (or oriented
    /// box when rotated, inflated by `label_padding`) overlaps one already
    /// placed. When `label_collide` is `false`, every visible non-empty label
    /// is placed unconditionally.
    #[must_use]
    pub fn label_placement(&self, space: &MarkSpace) -> Vec<bool> {
        if !self.label_collide {
            return (0..self.count)
                .map(|i| {
                    self.is_visible(i)
                        && self
                            .label_box(i, space)
                            .is_some_and(|b| b.is_finite() && b.width() > 0.0 && b.height() > 0.0)
                })
                .collect();
        }
        let order = self.draw_order();
        let has_rotation = match &self.rotation {
            Column::Unset => false,
            Column::Same(a) => *a != 0.0,
            Column::PerMark(angles) => angles.iter().any(|&a| a != 0.0),
        };
        if !has_rotation {
            let pad = self.label_padding;
            let boxes: Vec<Option<Rect>> = (0..self.count)
                .map(|i| {
                    self.label_box(i, space)
                        .map(|b| if pad > 0.0 { b.inflate(pad, pad) } else { b })
                })
                .collect();
            return place_labels(&boxes, &order, |i| self.priority.get(i).unwrap_or(0.0));
        }
        let pad = self.label_padding;
        let obbs: Vec<Option<LabelObb>> = (0..self.count)
            .map(|i| {
                let (xf, size) = self.label_transform(i, space)?;
                if !size.x.is_finite() || !size.y.is_finite() || size.x <= 0.0 || size.y <= 0.0 {
                    return None;
                }
                Some(LabelObb::from_transform(xf, size, pad))
            })
            .collect();
        place_labels_obb(&obbs, &order, |i| self.priority.get(i).unwrap_or(0.0))
    }

    fn color(col: &Column<u32>, i: usize) -> Option<Color> {
        col.get(i).filter(|&c| c != 0).map(unpack_color)
    }
}

/// Oriented bounding box of a rotated label in layout DIPs for 2D SAT tests.
#[derive(Clone, Copy, Debug)]
struct LabelObb {
    center: Point,
    axes: [Vec2; 2],
    half: [f64; 2],
    aabb: Rect,
}

impl LabelObb {
    fn from_transform(xf: Affine, size: Vec2, pad: f64) -> Self {
        let local_rect = Rect::from_origin_size(Point::ZERO, size.to_size()).inflate(pad, pad);
        let center = xf * local_rect.center();
        let [a, b, c, d, _, _] = xf.as_coeffs();
        let ux = Vec2::new(a, b);
        let uy = Vec2::new(c, d);
        let len_x = ux.hypot();
        let len_y = uy.hypot();
        let ax0 = if len_x > 1e-12 {
            ux / len_x
        } else {
            Vec2::new(1.0, 0.0)
        };
        let ax1 = if len_y > 1e-12 {
            uy / len_y
        } else {
            Vec2::new(0.0, 1.0)
        };
        let hx = local_rect.width() * 0.5 * len_x;
        let hy = local_rect.height() * 0.5 * len_y;
        let aabb = xf.transform_rect_bbox(local_rect);
        Self {
            center,
            axes: [ax0, ax1],
            half: [hx, hy],
            aabb,
        }
    }

    /// Strict 2D Separating Axis Theorem overlap (touching edges do not overlap).
    fn overlaps(&self, other: &Self) -> bool {
        if !(self.aabb.x0 < other.aabb.x1
            && other.aabb.x0 < self.aabb.x1
            && self.aabb.y0 < other.aabb.y1
            && other.aabb.y0 < self.aabb.y1)
        {
            return false;
        }
        let d = other.center - self.center;
        for axis in [self.axes[0], self.axes[1], other.axes[0], other.axes[1]] {
            let proj_d = d.dot(axis).abs();
            let proj_a = self.half[0] * self.axes[0].dot(axis).abs()
                + self.half[1] * self.axes[1].dot(axis).abs();
            let proj_b = other.half[0] * other.axes[0].dot(axis).abs()
                + other.half[1] * other.axes[1].dot(axis).abs();
            if proj_d >= proj_a + proj_b - 1e-9 {
                return false;
            }
        }
        true
    }
}

fn place_labels_obb(
    obbs: &[Option<LabelObb>],
    order: &[usize],
    priority: impl Fn(usize) -> f32,
) -> Vec<bool> {
    let mut ranked: Vec<(usize, usize)> = order.iter().copied().enumerate().collect();
    ranked.sort_by(|a, b| priority(b.1).total_cmp(&priority(a.1)).then(a.0.cmp(&b.0)));
    let mut placed = vec![false; obbs.len()];
    let mut grid: std::collections::HashMap<(i64, i64), Vec<LabelObb>> =
        std::collections::HashMap::new();
    let mut wide: Vec<LabelObb> = Vec::new();
    let cells = |r: &Rect| {
        let c = |v: f64| (v / LABEL_CELL_DIP).floor() as i64;
        (c(r.x0), c(r.y0), c(r.x1), c(r.y1))
    };
    for (_, i) in ranked {
        let Some(Some(obb)) = obbs.get(i) else {
            continue;
        };
        if !obb.aabb.is_finite() || obb.aabb.width() <= 0.0 || obb.aabb.height() <= 0.0 {
            continue;
        }
        let (cx0, cy0, cx1, cy1) = cells(&obb.aabb);
        let many = (cx1 - cx0 + 1).saturating_mul(cy1 - cy0 + 1) > 64;
        let hits_wide = wide.iter().any(|o| obb.overlaps(o));
        let hits = hits_wide
            || if many {
                grid.values().flatten().any(|o| obb.overlaps(o))
            } else {
                (cx0..=cx1).any(|x| {
                    (cy0..=cy1).any(|y| {
                        grid.get(&(x, y))
                            .is_some_and(|v| v.iter().any(|o| obb.overlaps(o)))
                    })
                })
            };
        if hits {
            continue;
        }
        placed[i] = true;
        if many {
            wide.push(*obb);
        } else {
            for x in cx0..=cx1 {
                for y in cy0..=cy1 {
                    grid.entry((x, y)).or_default().push(*obb);
                }
            }
        }
    }
    placed
}

/// How a layer's units map into its canvas's layout space (DIPs).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MarkSpace {
    /// Layer units to layout DIPs.
    pub to_layout: Affine,
    /// Layout DIPs to layer units.
    pub from_layout: Affine,
    /// Layer units spanned by one DIP (geometric mean).
    pub units_per_dip: f64,
    /// Layer units spanned by one DIP along X and Y independently.
    pub units_per_dip_xy: (f64, f64),
}

impl MarkSpace {
    /// The space of a layer in `space` on a canvas with `transform` and
    /// content box `content`.
    #[must_use]
    pub fn new(space: LayerSpace, transform: &CanvasTransform, content: Rect) -> Self {
        match space {
            LayerSpace::World => Self {
                to_layout: transform.world_to_dip,
                from_layout: transform.dip_to_world,
                units_per_dip: transform.world_units_per_dip,
                units_per_dip_xy: transform.world_units_per_dip_xy,
            },
            LayerSpace::Screen => {
                let origin = content.origin().to_vec2();
                Self {
                    to_layout: Affine::translate(origin),
                    from_layout: Affine::translate(-origin),
                    units_per_dip: 1.0,
                    units_per_dip_xy: (1.0, 1.0),
                }
            }
        }
    }
}

/// Grid cell used to find overlapping label boxes, in DIPs.
const LABEL_CELL_DIP: f64 = 64.0;

/// Greedy label collision: visit `order` (mark indices in draw order) by
/// decreasing `priority`, ties keeping draw order, and place each label
/// whose box (`boxes[i]`, layout DIPs) overlaps no placed box. Returns the
/// placed flags by mark index; empty or missing boxes are never placed.
/// Boxes that only touch do not overlap.
#[must_use]
pub fn place_labels(
    boxes: &[Option<Rect>],
    order: &[usize],
    priority: impl Fn(usize) -> f32,
) -> Vec<bool> {
    let mut ranked: Vec<(usize, usize)> = order.iter().copied().enumerate().collect();
    ranked.sort_by(|a, b| priority(b.1).total_cmp(&priority(a.1)).then(a.0.cmp(&b.0)));
    let mut placed = vec![false; boxes.len()];
    let mut grid: std::collections::HashMap<(i64, i64), Vec<Rect>> =
        std::collections::HashMap::new();
    // Boxes spanning many cells are checked against every box instead.
    let mut wide: Vec<Rect> = Vec::new();
    let overlap = |a: &Rect, b: &Rect| a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1;
    let cells = |r: &Rect| {
        let c = |v: f64| (v / LABEL_CELL_DIP).floor() as i64;
        (c(r.x0), c(r.y0), c(r.x1), c(r.y1))
    };
    for (_, i) in ranked {
        let Some(Some(b)) = boxes.get(i) else {
            continue;
        };
        if !b.is_finite() || b.width() <= 0.0 || b.height() <= 0.0 {
            continue;
        }
        let (cx0, cy0, cx1, cy1) = cells(b);
        let many = (cx1 - cx0 + 1).saturating_mul(cy1 - cy0 + 1) > 64;
        let hits_wide = wide.iter().any(|o| overlap(b, o));
        let hits = hits_wide
            || if many {
                grid.values().flatten().any(|o| overlap(b, o))
            } else {
                (cx0..=cx1).any(|x| {
                    (cy0..=cy1).any(|y| {
                        grid.get(&(x, y))
                            .is_some_and(|v| v.iter().any(|o| overlap(b, o)))
                    })
                })
            };
        if hits {
            continue;
        }
        placed[i] = true;
        if many {
            wide.push(*b);
        } else {
            for x in cx0..=cx1 {
                for y in cy0..=cy1 {
                    grid.entry((x, y)).or_default().push(*b);
                }
            }
        }
    }
    placed
}

/// One label's laid-out text and its size in DIPs.
pub struct LabelLayout {
    pub layout: Layout<ColorBrush>,
    pub size: Vec2,
}

/// Laid-out texts of a `labels` layer, by mark index (`None` for empty
/// texts).
#[derive(Default)]
pub struct LabelLayouts {
    pub items: Vec<Option<LabelLayout>>,
}

impl std::fmt::Debug for LabelLayouts {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_list()
            .entries(self.items.iter().map(|l| l.as_ref().map(|l| l.size)))
            .finish()
    }
}

/// Lay out every label of `resolved` in `family` at its font size, on one
/// line each.
pub(crate) fn build_label_layouts(
    font_cx: &mut FontContext,
    layout_cx: &mut LayoutContext<ColorBrush>,
    resolved: &ResolvedLayer,
    family: &str,
) -> LabelLayouts {
    let Some(labels) = resolved.labels.as_ref() else {
        return LabelLayouts::default();
    };
    let items = (0..resolved.count)
        .map(|i| {
            let text = labels.get(i).filter(|t| !t.is_empty())?;
            let props = TextProps {
                font_family: family.to_owned(),
                font_size: resolved.label_font_size(i),
                font_weight: resolved.font_weight,
                tabular: resolved.text_tabular,
                ..TextProps::default()
            };
            let layout = crate::scene::build_parley_text_layout(
                font_cx,
                layout_cx,
                text,
                &props,
                Color::BLACK,
                None,
                1.0,
            );
            let size = Vec2::new(
                f64::from(layout.full_width().max(layout.width())),
                f64::from(layout.height()),
            );
            Some(LabelLayout { layout, size })
        })
        .collect();
    LabelLayouts { items }
}

/// Pack a colour as `0xRRGGBBAA`.
#[must_use]
pub fn pack_color(color: Color) -> u32 {
    let [r, g, b, a] = color.to_rgba8().to_u8_array();
    u32::from_be_bytes([r, g, b, a])
}

/// Unpack `0xRRGGBBAA`.
#[must_use]
pub fn unpack_color(packed: u32) -> Color {
    let [r, g, b, a] = packed.to_be_bytes();
    Color::from_rgba8(r, g, b, a)
}

fn parse_color_column(value: &str) -> Column<u32> {
    if value.is_empty() {
        return Column::Unset;
    }
    if value.contains(';') {
        // An unparsable entry is "no colour" for that mark.
        Column::PerMark(
            value
                .split(';')
                .map(|c| parse_color(c).map_or(0, pack_color))
                .collect(),
        )
    } else {
        parse_color(value).map_or(Column::Unset, |c| Column::Same(pack_color(c)))
    }
}

fn parse_float_column(value: &str) -> Column<f32> {
    if value.is_empty() {
        return Column::Unset;
    }
    let parsed: Option<Vec<f32>> = value
        .split(',')
        .map(|v| v.trim().parse::<f32>().ok().filter(|f| f.is_finite()))
        .collect();
    match parsed {
        Some(values) if values.len() == 1 && !value.contains(',') => Column::Same(values[0]),
        Some(values) => Column::PerMark(values.into()),
        None => Column::Unset,
    }
}

fn as_per_mark<T: Copy>(column: Column<T>) -> Column<T> {
    match column {
        Column::Same(v) => Column::PerMark(Arc::from([v])),
        other => other,
    }
}

fn parse_non_negative_float_column(value: &str) -> Column<f32> {
    if value.is_empty() {
        return Column::Unset;
    }
    let parsed: Option<Vec<f32>> = value
        .split(',')
        .map(|v| {
            v.trim()
                .parse::<f32>()
                .ok()
                .filter(|f| f.is_finite() && *f >= 0.0)
        })
        .collect();
    match parsed {
        Some(values) if values.len() == 1 && !value.contains(',') => Column::Same(values[0]),
        Some(values) => Column::PerMark(values.into()),
        None => Column::Unset,
    }
}

fn parse_u32_column(value: &str) -> Column<u32> {
    if value.is_empty() {
        return Column::Unset;
    }
    let parsed: Option<Vec<u32>> = value
        .split(',')
        .map(|v| v.trim().parse::<u32>().ok())
        .collect();
    match parsed {
        Some(values) if values.len() == 1 && !value.contains(',') => Column::Same(values[0]),
        Some(values) => Column::PerMark(values.into()),
        None => Column::Unset,
    }
}

fn parse_dash_palette(value: &str) -> Vec<(Vec<f64>, f64)> {
    if value.is_empty() {
        return Vec::new();
    }
    value
        .split('|')
        .map(|entry| {
            let trimmed = entry.trim();
            if trimmed.is_empty() || trimmed == "solid" {
                (Vec::new(), 0.0)
            } else {
                parse_stroke_dash(trimmed).unwrap_or_default()
            }
        })
        .collect()
}

fn parse_u32_list(value: &str) -> Option<Arc<[u32]>> {
    if value.is_empty() {
        return Some(Arc::from([]));
    }
    value
        .split(',')
        .map(|v| v.trim().parse::<u32>().ok())
        .collect::<Option<Vec<u32>>>()
        .map(Into::into)
}

/// System colours a High Contrast theme forces on canvas layers.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ForcedColors {
    /// `COLOR_WINDOW`: the surface, and the outline between filled marks.
    pub window: Color,
    /// `COLOR_WINDOWTEXT`: mark fills, lines and label text.
    pub text: Color,
    /// `COLOR_HIGHLIGHT`: the hovered mark.
    pub highlight: Color,
}

impl ForcedColors {
    /// Opaque system colours from `[r, g, b]` triples.
    #[must_use]
    pub fn from_rgb(window: [u8; 3], text: [u8; 3], highlight: [u8; 3]) -> Self {
        let c = |[r, g, b]: [u8; 3]| Color::from_rgba8(r, g, b, 255);
        Self {
            window: c(window),
            text: c(text),
            highlight: c(highlight),
        }
    }

    /// A mark's fill: a hover-styled mark under the pointer takes the
    /// highlight, every other
    /// painted fill the text colour, and gradients are dropped.
    fn fill(self, hovered: bool) -> Color {
        if hovered { self.highlight } else { self.text }
    }

    /// A mark's stroke: the highlight when hover-styled and hovered, the
    /// window colour
    /// around a filled mark (so neighbouring fills stay apart), else the
    /// text colour (lines and outlines).
    fn stroke(self, hovered: bool, filled: bool) -> Color {
        if hovered {
            self.highlight
        } else if filled {
            self.window
        } else {
            self.text
        }
    }
}

/// A layer as painted: its props, resolved columns and hovered mark.
pub struct LayerPaint<'a> {
    pub props: &'a LayerProps,
    pub resolved: &'a ResolvedLayer,
    pub hovered: Option<usize>,
    /// Paint only this mark (the hover overlay over a cached raster).
    pub only: Option<usize>,
    /// True when painting only the hover delta over a cached plain raster.
    /// When `props.hover_fill` is `None` and `props.hover_stroke` is `Some`,
    /// the unchanged fill is skipped so it cannot cover overlying layers.
    pub hover_only: bool,
    /// High Contrast system colours, unless the layer preserves its own.
    pub forced: Option<ForcedColors>,
    /// Optional positional quad images collected from child `prim-image` nodes
    /// of a `LayerKind::Images` layer.
    pub quad_images: &'a [Option<SceneImage>],
}

/// Where a layer paints.
#[derive(Clone, Copy, Debug)]
pub struct LayerTarget<'a> {
    /// The canvas mapping.
    pub transform: &'a CanvasTransform,
    /// The canvas's content box in its layout space.
    pub content: Rect,
    /// The canvas's layout space (DIPs) to device pixels.
    pub canvas_to_device: Affine,
    /// The part of the content box this pass can touch, in layout space.
    pub cull_dip: Rect,
    /// DPI scale, for screen-sized strokes.
    pub dpi: f64,
}

/// One mark's outline ready to paint: `path` mapped by `local` into layer
/// units, or into layout DIPs when `in_layout`; `scale` is how many layer
/// (or layout) units one path unit spans.
struct MarkGeometry<'a> {
    path: std::borrow::Cow<'a, BezPath>,
    local: Affine,
    in_layout: bool,
    scale: f64,
}

fn mark_geometry<'a>(
    resolved: &'a ResolvedLayer,
    props: &LayerProps,
    i: usize,
    space: &MarkSpace,
) -> Option<MarkGeometry<'a>> {
    use std::borrow::Cow;
    match resolved.kind? {
        // `layer-rect-radius` is in DIPs: round the bar in the canvas's
        // layout space (the world maps into it without rotation), so corners
        // stay round however the world is stretched.
        LayerKind::Rects if props.rect_radius > 0.0 => Some(MarkGeometry {
            path: Cow::Owned(
                space
                    .to_layout
                    .transform_rect_bbox(resolved.mark_rect(i)?)
                    .to_rounded_rect(props.rect_radius)
                    .to_path(0.1),
            ),
            local: Affine::IDENTITY,
            in_layout: true,
            scale: 1.0,
        }),
        LayerKind::Symbols => {
            let (local, in_layout) = resolved.symbol_affine(i, space)?;
            Some(MarkGeometry {
                path: Cow::Borrowed(resolved.symbol_for(i)?.0),
                local,
                in_layout,
                scale: resolved.symbol_size(i),
            })
        }
        _ => Some(MarkGeometry {
            path: Cow::Owned(resolved.mark_path(i)?),
            local: Affine::IDENTITY,
            in_layout: false,
            scale: 1.0,
        }),
    }
}

/// Fill of mark `i` at `opacity`: the hover colour, else the layer gradient
/// over `bounds` (in the path's units), else its colour.
fn mark_fill(
    layer: &LayerPaint<'_>,
    i: usize,
    opacity: f32,
    bounds: impl FnOnce() -> Rect,
) -> Option<PaintType> {
    if layer.hover_only && layer.props.hover_fill.is_none() && layer.props.hover_stroke.is_some() {
        return None;
    }
    if let Some(forced) = layer.forced {
        let hovered = layer.hovered == Some(i) && layer.props.hover_fill.is_some();
        ResolvedLayer::color(&layer.resolved.fill, i)
            .or_else(|| hovered.then_some(forced.highlight))?;
        return Some(forced.fill(hovered).multiply_alpha(opacity).into());
    }
    if layer.hovered == Some(i)
        && let Some(h) = layer.props.hover_fill
    {
        return Some(unpack_color(h).multiply_alpha(opacity).into());
    }
    let color = ResolvedLayer::color(&layer.resolved.fill, i)?;
    Some(match layer.resolved.fill_gradient.as_deref() {
        Some(g) => g.to_gradient(bounds(), opacity).into(),
        None => color.multiply_alpha(opacity).into(),
    })
}

/// Paint one layer (or, with `layer.only`, one of its marks).
pub fn paint_layer(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    layer: &LayerPaint<'_>,
    target: &LayerTarget<'_>,
) {
    let props = layer.props;
    let resolved = layer.resolved;
    if resolved.count == 0 {
        return;
    }
    let space = MarkSpace::new(props.space, target.transform, target.content);
    if resolved.kind == Some(LayerKind::Labels) {
        paint_labels(ctx, resources, layer, target, &space);
        return;
    }
    if resolved.kind == Some(LayerKind::Images) {
        paint_images(ctx, layer, target, &space);
        return;
    }
    let to_device = target.canvas_to_device * space.to_layout;
    let cull_layer = space.from_layout.transform_rect_bbox(target.cull_dip);
    let candidates: Vec<usize> = match (layer.only, &resolved.geometry, resolved.kind) {
        (Some(i), _, _) => (i < resolved.count && resolved.is_visible(i))
            .then_some(i)
            .into_iter()
            .collect(),
        (None, Some(g), Some(LayerKind::Shapes))
            if resolved.order.is_none() && resolved.count > LINEAR_SCAN_MARKS =>
        {
            let mut hits = Vec::new();
            g.query(cull_layer, &mut hits);
            hits.into_iter()
                .map(|i| i as usize)
                .filter(|&i| resolved.is_visible(i))
                .collect()
        }
        _ => resolved.draw_order(),
    };
    // Strokes reach past the outline; pad generously per axis before culling.
    let pad_x = resolved.max_stroke_width * space.units_per_dip_xy.0.max(1.0) + 1.0;
    let pad_y = resolved.max_stroke_width * space.units_per_dip_xy.1.max(1.0) + 1.0;
    // Fast-path uniform Stroke when width and dash do not vary per mark.
    let uniform_width = match &resolved.stroke_width {
        Column::Unset => Some(1.0),
        Column::Same(w) => Some(f64::from(w.max(0.0))),
        Column::PerMark(_) => None,
    };
    let uniform_dash = resolved.stroke_dash_palette.is_empty();
    let uniform_screen_stroke = match (uniform_width, uniform_dash, props.stroke_scaling) {
        (Some(w), true, StrokeScaling::Screen) if w > 0.0 => Some(props.stroke_style_with(
            w * target.dpi,
            &props.stroke_dash,
            props.stroke_dash_offset,
        )),
        _ => None,
    };
    for i in candidates {
        let Some(bounds) = resolved.mark_bounds(i, &space) else {
            continue;
        };
        if !bounds.inflate(pad_x, pad_y).overlaps(cull_layer) {
            continue;
        }
        let Some(geom) = mark_geometry(resolved, props, i, &space) else {
            continue;
        };
        let base = if geom.in_layout {
            target.canvas_to_device
        } else {
            to_device
        };
        let xf = base * geom.local;
        let opacity = resolved.opacity.get(i).map_or(1.0, |o| o.clamp(0.0, 1.0));
        if opacity <= 0.0 {
            continue;
        }
        let hovered = layer.hovered == Some(i);
        let fill = if resolved.kind == Some(LayerKind::Lines) {
            None
        } else {
            mark_fill(layer, i, opacity, || geom.path.bounding_box())
        };
        let has_base_fill =
            fill.is_some() || ResolvedLayer::color(&resolved.fill, i).is_some();
        let stroke = hovered
            .then_some(props.hover_stroke)
            .flatten()
            .map(unpack_color)
            .or_else(|| ResolvedLayer::color(&resolved.stroke, i))
            .map(|c| match layer.forced {
                Some(forced) => {
                    forced.stroke(hovered && props.hover_stroke.is_some(), has_base_fill)
                }
                None => c,
            })
            .map(|c| c.multiply_alpha(opacity));
        if let Some(fill) = fill {
            ctx.set_transform(xf);
            ctx.set_paint(fill);
            if props.fill_rule == FillRule::EvenOdd {
                ctx.set_fill_rule(Fill::EvenOdd);
            }
            ctx.fill_path(&geom.path);
            ctx.set_fill_rule(Fill::NonZero);
        }
        let stroke_w = resolved.mark_stroke_width(i);
        if let Some(c) = stroke
            && stroke_w > 0.0
        {
            ctx.set_paint(c);
            if props.stroke_scaling == StrokeScaling::World && !geom.in_layout {
                // Width in layer units, through the mark's own scale.
                let (dash, offset) = resolved.dash_for(props, i);
                ctx.set_transform(xf);
                ctx.set_stroke(props.stroke_style_with(stroke_w / geom.scale, dash, offset));
                ctx.stroke_path(&geom.path);
            } else {
                // Stroke the device outline so the width stays in DIPs
                // (a world width on a DIP-sized symbol converts to DIPs).
                ctx.set_transform(Affine::IDENTITY);
                if let Some(ref s) = uniform_screen_stroke {
                    ctx.set_stroke(s.clone());
                } else {
                    let width_dip = if props.stroke_scaling == StrokeScaling::World
                        && resolved.kind == Some(LayerKind::Symbols)
                    {
                        stroke_w / space.units_per_dip
                    } else {
                        stroke_w
                    };
                    let (dash, offset) = resolved.dash_for(props, i);
                    ctx.set_stroke(props.stroke_style_with(width_dip * target.dpi, dash, offset));
                }
                ctx.stroke_path(&(xf * geom.path.into_owned()));
            }
        }
    }
}

/// Paint world- or screen-anchored raster quads of an `images` layer (capped at
/// [`MAX_IMAGE_QUADS`]).
fn paint_images(
    ctx: &mut RenderContext,
    layer: &LayerPaint<'_>,
    target: &LayerTarget<'_>,
    space: &MarkSpace,
) {
    let props = layer.props;
    let resolved = layer.resolved;
    let quality = match props.image_sampling {
        ImageSampling::Nearest => ImageQuality::Low,
        ImageSampling::Linear => ImageQuality::Medium,
    };
    let order: Vec<usize> = match layer.only {
        Some(i) => (i < resolved.count && resolved.is_visible(i))
            .then_some(i)
            .into_iter()
            .collect(),
        None => resolved.draw_order(),
    };
    for i in order.into_iter().take(MAX_IMAGE_QUADS) {
        let Some(rect_world) = resolved.mark_rect(i) else {
            continue;
        };
        if rect_world.width() <= 0.0 || rect_world.height() <= 0.0 {
            continue;
        }
        // `transform_rect_bbox` normalizes YUp so `(x, y)` is bottom-left in
        // world space and top-left in DIPs — keeping images upright.
        let dst = space.to_layout.transform_rect_bbox(rect_world);
        if dst.width() <= 0.0 || dst.height() <= 0.0 || !dst.overlaps(target.cull_dip) {
            continue;
        }
        let img_id = resolved
            .image_ids
            .as_ref()
            .and_then(|ids| ids.get(i).copied())
            .unwrap_or(i as u32);
        let img = props
            .images
            .get(&img_id)
            .or_else(|| layer.quad_images.get(i).and_then(Option::as_ref));
        let Some(img) = img else {
            continue;
        };
        if img.width == 0 || img.height == 0 {
            continue;
        }
        let opacity = resolved.opacity.get(i).map_or(1.0, |o| o.clamp(0.0, 1.0));
        if opacity <= 0.0 {
            continue;
        }
        let img_w = f64::from(img.width);
        let img_h = f64::from(img.height);
        let sx = dst.width() / img_w;
        let sy = dst.height() / img_h;
        let pushed_opacity = opacity < 1.0;
        if pushed_opacity {
            ctx.push_opacity_layer(opacity);
        }
        let img_xf = target.canvas_to_device
            * Affine::translate((dst.x0, dst.y0))
            * Affine::scale_non_uniform(sx, sy);
        ctx.set_transform(img_xf);
        ctx.set_paint(PaintType::Image(Image {
            image: ImageSource::Pixmap(Arc::clone(&img.pixmap)),
            sampler: ImageSampler {
                quality,
                ..ImageSampler::default()
            },
        }));
        ctx.fill_rect(&Rect::new(0.0, 0.0, img_w, img_h));
        if pushed_opacity {
            ctx.pop_layer();
        }
    }
}

/// Paint the placed labels of a `labels` layer in draw order. Text colour
/// is the fill column (black when unset, nothing for `#00000000`).
fn paint_labels(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    layer: &LayerPaint<'_>,
    target: &LayerTarget<'_>,
    space: &MarkSpace,
) {
    let resolved = layer.resolved;
    let Some(layouts) = resolved.label_layouts.as_ref() else {
        return;
    };
    let placed = resolved.label_placement(space);
    let order: Vec<usize> = match layer.only {
        Some(i) => (i < resolved.count && resolved.is_visible(i))
            .then_some(i)
            .into_iter()
            .collect(),
        None => resolved.draw_order(),
    };
    for i in order {
        if !placed.get(i).copied().unwrap_or(false) {
            continue;
        }
        let (Some((xf, size)), Some(Some(label))) =
            (resolved.label_transform(i, space), layouts.items.get(i))
        else {
            continue;
        };
        let local_rect = Rect::from_origin_size(Point::ZERO, size.to_size());
        let bbox = xf.transform_rect_bbox(local_rect);
        if !bbox.overlaps(target.cull_dip) {
            continue;
        }
        let opacity = resolved.opacity.get(i).map_or(1.0, |o| o.clamp(0.0, 1.0));
        if opacity <= 0.0 {
            continue;
        }
        let paint: PaintType = if let Some(forced) = layer.forced {
            if resolved.fill.get(i) == Some(0) {
                continue;
            }
            forced
                .fill(layer.hovered == Some(i) && layer.props.hover_fill.is_some())
                .multiply_alpha(opacity)
                .into()
        } else if layer.hovered == Some(i)
            && let Some(h) = layer.props.hover_fill
        {
            unpack_color(h).multiply_alpha(opacity).into()
        } else {
            match resolved.fill.get(i) {
                Some(0) => continue,
                None => Color::BLACK.multiply_alpha(opacity).into(),
                Some(packed) => match resolved.fill_gradient.as_deref() {
                    Some(g) => g.to_gradient(local_rect, opacity).into(),
                    None => unpack_color(packed).multiply_alpha(opacity).into(),
                },
            }
        };
        crate::render::draw_layout_with_paint(
            ctx,
            resources,
            &label.layout,
            target.canvas_to_device * xf,
            &paint,
        );
    }
}

/// A picked mark.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MarkHit {
    /// Mark index in the layer.
    pub index: usize,
    /// Stable mark id.
    pub id: u32,
    /// Pointer in world units (or layer DIPs for screen layers).
    pub world: Point,
}

/// Pick the front-most mark of `layer` under `pt_dip` (canvas layout space),
/// within `radius_dip`. Returns `None` for unpickable layers.
#[must_use]
pub fn pick_layer(
    props: &LayerProps,
    resolved: &ResolvedLayer,
    transform: &CanvasTransform,
    content: Rect,
    pt_dip: Point,
    radius_dip: f64,
) -> Option<MarkHit> {
    pick_layer_counted(props, resolved, transform, content, pt_dip, radius_dip).0
}

/// Like [`pick_layer`], also returning how many candidate marks were tested
/// after broad-phase spatial culling (`Op::Pick`).
#[must_use]
pub fn pick_layer_counted(
    props: &LayerProps,
    resolved: &ResolvedLayer,
    transform: &CanvasTransform,
    content: Rect,
    pt_dip: Point,
    radius_dip: f64,
) -> (Option<MarkHit>, u64) {
    if props.pick == LayerPick::None || resolved.count == 0 {
        return (None, 0);
    }
    if let Some(clip) = props.clip_in_layout(content)
        && (clip.width() <= 0.0 || clip.height() <= 0.0 || !clip.contains(pt_dip))
    {
        return (None, 0);
    }
    let space = MarkSpace::new(props.space, transform, content);
    let pt = space.from_layout * pt_dip;
    match resolved.kind {
        Some(LayerKind::Labels) => {
            let placed = resolved.label_placement(&space);
            let mut tested = 0u64;
            for i in resolved.draw_order().into_iter().rev() {
                tested += 1;
                if placed.get(i).copied().unwrap_or(false)
                    && let Some((xf, size)) = resolved.label_transform(i, &space)
                {
                    let local_pt = xf.inverse() * pt_dip;
                    let hit = Rect::from_origin_size(Point::ZERO, size.to_size())
                        .inflate(radius_dip, radius_dip)
                        .contains(local_pt);
                    if hit {
                        return (
                            Some(MarkHit {
                                index: i,
                                id: resolved.mark_id(i),
                                world: pt,
                            }),
                            tested,
                        );
                    }
                }
            }
            return (None, tested);
        }
        Some(LayerKind::Symbols) => {
            return pick_symbol(props, resolved, &space, pt_dip, radius_dip);
        }
        _ => {}
    }
    let (ux, uy) = space.units_per_dip_xy;
    let radius_x = radius_dip * ux;
    let radius_y = radius_dip * uy;
    let radius = radius_dip * space.units_per_dip;
    let max_half_stroke_x = match props.stroke_scaling {
        StrokeScaling::World => resolved.max_stroke_width / 2.0,
        StrokeScaling::Screen => resolved.max_stroke_width / 2.0 * ux,
    };
    let max_half_stroke_y = match props.stroke_scaling {
        StrokeScaling::World => resolved.max_stroke_width / 2.0,
        StrokeScaling::Screen => resolved.max_stroke_width / 2.0 * uy,
    };
    let probe = Rect::from_center_size(pt, (2.0 * radius_x, 2.0 * radius_y));
    let order = resolved.draw_order();
    let candidates: Vec<usize> = match (&resolved.geometry, resolved.kind) {
        (Some(g), Some(LayerKind::Shapes)) if resolved.count > LINEAR_SCAN_MARKS => {
            let mut hits = Vec::new();
            g.query(
                probe.inflate(max_half_stroke_x, max_half_stroke_y),
                &mut hits,
            );
            // Front-most first: reverse draw order restricted to hits.
            let set: std::collections::HashSet<usize> =
                hits.into_iter().map(|i| i as usize).collect();
            order
                .into_iter()
                .rev()
                .filter(|i| set.contains(i))
                .collect()
        }
        _ => order.into_iter().rev().collect(),
    };
    let mut tested = 0u64;
    for i in candidates {
        tested += 1;
        let Some(bounds) = resolved.mark_bounds(i, &space) else {
            continue;
        };
        let stroke_w = resolved.mark_stroke_width(i);
        let half_stroke = match props.stroke_scaling {
            StrokeScaling::World => stroke_w / 2.0,
            StrokeScaling::Screen => stroke_w / 2.0 * space.units_per_dip,
        };
        let half_stroke_x = match props.stroke_scaling {
            StrokeScaling::World => stroke_w / 2.0,
            StrokeScaling::Screen => stroke_w / 2.0 * ux,
        };
        let half_stroke_y = match props.stroke_scaling {
            StrokeScaling::World => stroke_w / 2.0,
            StrokeScaling::Screen => stroke_w / 2.0 * uy,
        };
        let reach_x = radius_x.max(half_stroke_x);
        let reach_y = radius_y.max(half_stroke_y);
        if !bounds.inflate(reach_x, reach_y).contains(pt) {
            continue;
        }
        let has_fill = match resolved.kind {
            Some(LayerKind::Images) => true,
            Some(LayerKind::Lines) => false,
            _ => ResolvedLayer::color(&resolved.fill, i).is_some(),
        };
        let has_stroke = ResolvedLayer::color(&resolved.stroke, i).is_some()
            && stroke_w > 0.0
            && resolved.kind != Some(LayerKind::Images);
        let hit = match props.pick {
            LayerPick::None => false,
            LayerPick::Bounds => true,
            LayerPick::Fill => fill_contains(resolved, props, i, pt, radius),
            LayerPick::Stroke => stroke_near(resolved, i, pt, radius.max(half_stroke)),
            LayerPick::VisiblePainted => {
                (has_fill && fill_contains(resolved, props, i, pt, radius))
                    || (has_stroke && stroke_near(resolved, i, pt, radius.max(half_stroke)))
            }
        };
        if hit {
            return (
                Some(MarkHit {
                    index: i,
                    id: resolved.mark_id(i),
                    world: pt,
                }),
                tested,
            );
        }
    }
    (None, tested)
}

/// Pick a symbol: each candidate is tested in its own symbol units (the
/// pointer mapped back through its size and rotation) and the nearest
/// symbol within the pick radius wins, the front-most on a tie (a symbol
/// under the pointer is at distance 0).
fn pick_symbol(
    props: &LayerProps,
    resolved: &ResolvedLayer,
    space: &MarkSpace,
    pt_dip: Point,
    radius_dip: f64,
) -> (Option<MarkHit>, u64) {
    let pt = space.from_layout * pt_dip;
    // Work where the symbols are placed: layout DIPs or layer units.
    let in_layout = resolved.size_space == SizeSpace::Screen;
    let (p, radius) = if in_layout {
        (pt_dip, radius_dip)
    } else {
        (pt, radius_dip * space.units_per_dip)
    };
    let mut best: Option<(f64, usize)> = None;
    let mut tested = 0u64;
    for i in resolved.draw_order().into_iter().rev() {
        tested += 1;
        let Some((symbol, sym_box)) = resolved.symbol_for(i) else {
            continue;
        };
        let Some((m, _)) = resolved.symbol_affine(i, space) else {
            continue;
        };
        let stroke_w = resolved.mark_stroke_width(i);
        let half = stroke_w / 2.0;
        let half_stroke = if in_layout {
            match props.stroke_scaling {
                StrokeScaling::Screen => half,
                StrokeScaling::World => half / space.units_per_dip,
            }
        } else {
            match props.stroke_scaling {
                StrokeScaling::World => half,
                StrokeScaling::Screen => half * space.units_per_dip,
            }
        };
        let painted_stroke = stroke_w > 0.0;
        let size = resolved.symbol_size(i);
        let local = m.inverse() * p;
        let reach = radius.max(half_stroke) / size;
        if !sym_box.inflate(reach, reach).contains(local) {
            continue;
        }
        let outline = || {
            symbol
                .segments()
                .map(|seg| seg.nearest(local, 1e-6).distance_sq)
                .fold(f64::INFINITY, f64::min)
                .sqrt()
        };
        let inside = || {
            let w = symbol.winding(local);
            match props.fill_rule {
                FillRule::NonZero => w != 0,
                FillRule::EvenOdd => w % 2 != 0,
            }
        };
        let fill_d = || if inside() { 0.0 } else { outline() };
        let stroke_d = || (outline() - half_stroke / size).max(0.0);
        let d = match props.pick {
            LayerPick::None => continue,
            LayerPick::Bounds => rect_distance(sym_box, local),
            LayerPick::Fill => fill_d(),
            LayerPick::Stroke => stroke_d(),
            LayerPick::VisiblePainted => {
                let fill = ResolvedLayer::color(&resolved.fill, i).map(|_| fill_d());
                let stroke = (painted_stroke
                    && ResolvedLayer::color(&resolved.stroke, i).is_some())
                .then(stroke_d);
                match (fill, stroke) {
                    (Some(a), Some(b)) => a.min(b),
                    (Some(a), None) | (None, Some(a)) => a,
                    (None, None) => continue,
                }
            }
        } * size;
        if d <= radius && best.is_none_or(|(b, _)| d < b) {
            best = Some((d, i));
        }
    }
    (
        best.map(|(_, i)| MarkHit {
            index: i,
            id: resolved.mark_id(i),
            world: pt,
        }),
        tested,
    )
}

/// Distance from `p` to rectangle `r` (0 inside).
fn rect_distance(r: Rect, p: Point) -> f64 {
    let dx = (r.x0 - p.x).max(p.x - r.x1).max(0.0);
    let dy = (r.y0 - p.y).max(p.y - r.y1).max(0.0);
    dx.hypot(dy)
}

fn fill_contains(
    resolved: &ResolvedLayer,
    props: &LayerProps,
    i: usize,
    pt: Point,
    radius: f64,
) -> bool {
    if matches!(resolved.kind, Some(LayerKind::Rects | LayerKind::Images)) {
        // Analytic: expanded by the pick radius so thin bars stay hittable.
        return resolved
            .mark_rect(i)
            .is_some_and(|r| r.inflate(radius, radius).contains(pt));
    }
    if resolved.kind == Some(LayerKind::Lines) {
        return stroke_near(resolved, i, pt, radius);
    }
    let Some(path) = resolved.mark_path(i) else {
        return false;
    };
    let winding = path.winding(pt);
    match props.fill_rule {
        FillRule::NonZero => winding != 0,
        FillRule::EvenOdd => winding % 2 != 0,
    }
}

fn stroke_near(resolved: &ResolvedLayer, i: usize, pt: Point, reach: f64) -> bool {
    let Some(path) = resolved.mark_path(i) else {
        return false;
    };
    let reach_sq = reach * reach;
    path.segments()
        .any(|seg| seg.nearest(pt, 1e-6).distance_sq <= reach_sq)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rects(x: &str, y: &str, w: &str, h: &str) -> LayerProps {
        let mut layer = LayerProps::new();
        for (k, v) in [
            ("layer-kind", "rects"),
            ("layer-x", x),
            ("layer-y", y),
            ("layer-w", w),
            ("layer-h", h),
            ("layer-fill", "#FF0000FF"),
            ("layer-pick", "fill"),
        ] {
            layer.set_attr(k, v);
        }
        layer
    }

    #[test]
    fn contain_fit_centres_the_world_and_up_flips_y() {
        let props = CanvasProps {
            world: Rect::new(0.0, 0.0, 10.0, 10.0),
            y_axis: YAxis::Up,
            ..CanvasProps::default()
        };
        let t = CanvasTransform::compute(Rect::new(100.0, 50.0, 300.0, 150.0), &props);
        // 100 DIPs high: 10 DIPs per unit, centred horizontally (50 DIP margin).
        let origin = t.world_to_dip * Point::new(0.0, 0.0);
        assert!(
            (origin - Point::new(150.0, 150.0)).hypot() < 1e-9,
            "{origin:?}"
        );
        let top_right = t.world_to_dip * Point::new(10.0, 10.0);
        assert!((top_right - Point::new(250.0, 50.0)).hypot() < 1e-9);
        assert!((t.world_units_per_dip - 0.1).abs() < 1e-12);
        let back = t.dip_to_world * top_right;
        assert!((back - Point::new(10.0, 10.0)).hypot() < 1e-9);
    }

    #[test]
    fn viewport_scales_and_translates_the_rest_view() {
        let props = CanvasProps {
            world: Rect::new(0.0, 0.0, 100.0, 100.0),
            fit: CanvasFit::Fill,
            viewport: Viewport::uniform(5.0, 0.0, 2.0),
            ..CanvasProps::default()
        };
        let t = CanvasTransform::compute(Rect::new(0.0, 0.0, 100.0, 100.0), &props);
        assert!((t.world_to_dip * Point::new(10.0, 10.0) - Point::new(25.0, 20.0)).hypot() < 1e-9);
        assert!((t.world_units_per_dip - 0.5).abs() < 1e-12);
    }

    #[test]
    fn mismatched_columns_are_refused_not_indexed() {
        let layer = rects("0,10,20", "0,0", "5", "5");
        let r = layer.resolve();
        assert_eq!(r.count, 0, "y has 2 entries for 3 marks");
        assert_eq!(r.mismatched, vec![slot::Y]);

        let mut layer = rects("0,10", "0,0", "5", "5");
        layer.set_attr("layer-fill", "#FF0000FF;#00FF00FF;#0000FFFF");
        let r = layer.resolve();
        assert_eq!(r.count, 2);
        assert_eq!(r.fill, Column::Unset);
        assert_eq!(r.mismatched, vec![slot::FILL]);
    }

    #[test]
    fn buffer_slots_override_attributes_and_check_types() {
        let mut layer = rects("0", "0", "1", "1");
        let xs = Arc::new(PreparedBuffer::Floats(Arc::from([0.0f32, 2.0])));
        assert_eq!(layer.attach(slot::X, Some(Arc::clone(&xs))), Ok(true));
        assert_eq!(layer.attach(slot::X, Some(xs)), Ok(false));
        layer.set_attr("layer-y", "0,0");
        assert_eq!(layer.resolve().count, 2);
        let colors = Arc::new(PreparedBuffer::Colors(Arc::from([1u32])));
        assert_eq!(
            layer.attach(slot::X, Some(colors)),
            Err(BufferErrorCode::InvalidBytes)
        );
        assert_eq!(layer.attach(18, None), Err(BufferErrorCode::UnknownSlot));
        // Detaching falls back to the one-element `layer-x`, which the
        // two-element `layer-y` no longer matches.
        assert_eq!(layer.attach(slot::X, None), Ok(true));
        let resolved = layer.resolve();
        assert_eq!(resolved.mismatched, [slot::Y]);
        layer.set_attr("layer-y", "0");
        assert_eq!(layer.resolve().count, 1);
    }

    #[test]
    fn rects_take_a_constant_baseline_but_count_marks_by_x() {
        assert_eq!(rects("0,5", "0", "1", "1").resolve().count, 2);
        let one = rects("3", "0", "1", "1").resolve();
        assert_eq!((one.count, one.mismatched.len()), (1, 0));
    }

    #[test]
    fn picking_walks_front_to_back_and_honours_order_and_visibility() {
        let mut layer = rects("0,5", "0,0", "10", "10");
        layer.set_attr("layer-ids", "70,71");
        let props = CanvasProps {
            world: Rect::new(0.0, 0.0, 20.0, 20.0),
            fit: CanvasFit::Fill,
            ..CanvasProps::default()
        };
        let content = Rect::new(0.0, 0.0, 20.0, 20.0);
        let t = CanvasTransform::compute(content, &props);
        let pick = |layer: &LayerProps, x: f64| {
            pick_layer(
                layer,
                &layer.resolve(),
                &t,
                content,
                Point::new(x, 5.0),
                0.0,
            )
            .map(|h| h.id)
        };
        assert_eq!(pick(&layer, 7.0), Some(71), "the later mark is on top");
        layer.set_attr("layer-order", "1,0");
        assert_eq!(pick(&layer, 7.0), Some(70), "order puts mark 0 on top");
        layer.set_attr("layer-visible", "71");
        assert_eq!(pick(&layer, 7.0), Some(71));
        assert_eq!(pick(&layer, 2.0), None, "hidden marks are not picked");
        layer.set_attr("layer-visible", "none");
        assert_eq!(pick(&layer, 7.0), None, "`none` hides every mark");
        layer.set_attr("layer-visible", "all");
        layer.set_attr("layer-pick", "none");
        assert_eq!(pick(&layer, 7.0), None);
    }

    #[test]
    fn symbol_and_label_attributes_parse_with_defaults() {
        let mut layer = LayerProps::new();
        assert_eq!(layer.set_attr("layer-kind", "symbols"), Some(true));
        assert_eq!(layer.kind, Some(LayerKind::Symbols));
        layer.set_attr("layer-size", "4,6");
        layer.set_attr("layer-rotation", "0.5");
        assert_eq!(layer.size, Column::PerMark(Arc::from([4.0, 6.0])));
        assert_eq!(layer.rotation, Column::Same(0.5));
        assert_eq!(layer.size_space, SizeSpace::Screen);
        layer.set_attr("layer-size-space", "world");
        assert_eq!(layer.size_space, SizeSpace::World);
        layer.set_attr("layer-size-space", "bogus");
        assert_eq!(layer.size_space, SizeSpace::Screen);

        layer.set_attr("layer-kind", "labels");
        assert_eq!(layer.kind, Some(LayerKind::Labels));
        assert_eq!(layer.label_anchor, LabelAnchor::CENTER);
        for (value, (x, y)) in [
            ("start", (0.0, 0.5)),
            ("left", (0.0, 0.5)),
            ("end", (1.0, 0.5)),
            ("middle", (0.5, 0.5)),
            ("top", (0.5, 0.0)),
            ("bottom-right", (1.0, 1.0)),
            ("nonsense", (0.5, 0.5)),
        ] {
            layer.set_attr("layer-label-anchor", value);
            assert_eq!(layer.label_anchor, LabelAnchor { x, y }, "{value}");
        }
        layer.set_attr("layer-label-offset", "2,-3");
        assert_eq!(layer.label_offset, Vec2::new(2.0, -3.0));
        layer.set_attr("layer-label-offset", "2");
        assert_eq!(layer.label_offset, Vec2::ZERO);
        layer.set_attr("layer-priority", "1,0.5");
        assert_eq!(layer.priority, Column::PerMark(Arc::from([1.0, 0.5])));
        assert_eq!(layer.font_family, DEFAULT_FONT_FAMILY);
        layer.set_attr("layer-font-family", "Cascadia Code");
        assert_eq!(layer.font_family, "Cascadia Code");

        // A gradient fill marks every mark filled; a colour replaces it.
        layer.set_attr("layer-fill", "linear(0,#FF0000FF@0,#0000FFFF@1)");
        assert!(layer.fill_gradient.is_some());
        assert_eq!(layer.fill, Column::Same(u32::MAX));
        layer.set_attr("layer-fill", "linear(0)");
        assert_eq!(
            (layer.fill_gradient.is_some(), &layer.fill),
            (false, &Column::Unset)
        );
        layer.set_attr("layer-fill", "#00FF00FF");
        assert_eq!(layer.fill, Column::Same(0x00FF_00FF));
    }

    #[test]
    fn labels_need_text_for_every_mark_and_estimate_their_size() {
        let mut layer = LayerProps::new();
        for (k, v) in [
            ("layer-kind", "labels"),
            ("layer-x", "10,20"),
            ("layer-y", "5"),
            ("layer-font-size", "10,20"),
        ] {
            layer.set_attr(k, v);
        }
        assert_eq!(layer.resolve().count, 0, "no text");
        layer.set_attr("layer-text", "only one");
        let r = layer.resolve();
        assert_eq!(r.count, 0);
        assert_eq!(r.mismatched, [slot::LABELS]);
        layer.set_attr("layer-text", "ab\ncdef");
        let r = layer.resolve();
        assert_eq!(r.count, 2);
        // Without laid-out text the size is estimated from the font size.
        assert_eq!(
            r.label_size(0),
            Some(Vec2::new(0.55 * 10.0 * 2.0, 1.25 * 10.0))
        );
        assert_eq!(
            r.label_size(1),
            Some(Vec2::new(0.55 * 20.0 * 4.0, 1.25 * 20.0))
        );
        let space = MarkSpace {
            to_layout: Affine::IDENTITY,
            from_layout: Affine::IDENTITY,
            units_per_dip: 1.0,
            units_per_dip_xy: (1.0, 1.0),
        };
        let b = r.label_box(0, &space).expect("box");
        assert!((b.center() - Point::new(10.0, 5.0)).hypot() < 1e-12);
        assert_eq!(r.mark_bounds(1, &space), r.label_box(1, &space));
    }

    #[test]
    fn lines_pick_near_their_stroke() {
        let mut layer = LayerProps::new();
        for (k, v) in [
            ("layer-kind", "lines"),
            ("layer-x", "0,10,10"),
            ("layer-y", "0,0,10"),
            ("layer-runs", "3"),
            ("layer-stroke", "#000000FF"),
            ("layer-stroke-width", "2"),
            ("layer-pick", "stroke"),
        ] {
            layer.set_attr(k, v);
        }
        let props = CanvasProps {
            world: Rect::new(0.0, 0.0, 10.0, 10.0),
            fit: CanvasFit::Fill,
            ..CanvasProps::default()
        };
        let content = Rect::new(0.0, 0.0, 10.0, 10.0);
        let t = CanvasTransform::compute(content, &props);
        let r = layer.resolve();
        assert_eq!(r.count, 1);
        let at = |x, y| pick_layer(&layer, &r, &t, content, Point::new(x, y), 0.0).is_some();
        assert!(at(5.0, 0.9));
        assert!(!at(5.0, 1.5));
        assert!(at(9.5, 5.0));
        // Runs that overrun the vertices are refused.
        layer.set_attr("layer-runs", "4");
        assert_eq!(layer.resolve().count, 0);
    }
}
