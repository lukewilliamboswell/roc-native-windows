//! The interactive `prim-canvas` viewport: Roc commits `canvas-viewport`, and
//! while a gesture runs the host moves a live preview every frame without
//! waiting for a Roc turn (`models/scene_canvas.qnt`, section 4c).
//!
//! The state machine is pure: it never reads a clock. Callers pass the time
//! of each input and of each animation step, and the canvas geometry as a
//! [`ViewportFrame`].

use kurbo::{Affine, Point, Rect, Vec2};

use crate::canvas::Viewport;
use crate::transition::Easing;

/// Inertia time constant: velocity decays as `v0 * exp(-dt / tau)`.
pub const INERTIA_TAU_MS: f64 = 180.0;

/// A coast stops below this speed, in DIPs per second.
pub const INERTIA_STOP_DIP_PER_S: f64 = 0.5;

/// Wire syncs after `end` / `cancel` without a commit before the preview
/// returns to the committed viewport.
pub const RECONCILE_SYNCS: u8 = 2;

/// Keyboard zoom step (`+` zooms in by it, `-` out by its inverse).
pub const KEY_ZOOM_STEP: f64 = 1.25;

/// Keyboard pan step (`Ctrl`+arrow), in DIPs.
pub const KEY_PAN_DIP: f64 = 64.0;

/// Zoom per wheel notch: `exp(notches * WHEEL_ZOOM_PER_NOTCH)`.
pub const WHEEL_ZOOM_PER_NOTCH: f64 = 0.2;

/// Exponential smoothing time constant for wheel zoom animations (ms).
pub const WHEEL_ZOOM_TAU_MS: f64 = 45.0;

/// Quiet window after the last wheel tick before a converged wheel zoom
/// settles and emits `end` (coalesces rapid wheel and smooth-scroll bursts).
pub const WHEEL_SETTLE_QUIET_MS: u64 = 80;

/// Immediate first-frame step slice on wheel input so visual motion begins
/// without waiting for the first animation timer tick.
const WHEEL_ZOOM_INITIAL_DT_MS: f64 = 16.0;

/// Previews remembered for echo detection while the host owns the preview.
const EMITTED_CAP: usize = 64;

/// Maximum vertices retained in a single freehand lasso polygon.
pub const MAX_LASSO_VERTICES: usize = 2048;

/// Default thinning distance between consecutive lasso vertices, in DIPs.
pub const DEFAULT_LASSO_STEP_DIP: f64 = 4.0;

/// Minimum DIP span for a brush release to emit `end` instead of `cancel`.
pub const MIN_BRUSH_SPAN_DIP: f64 = 3.0;

/// Which axes pan or zoom gestures are allowed to affect (`pan-axis:`, `zoom-axis:`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum AxisLock {
    #[default]
    Both,
    X,
    Y,
}

/// Which axes a brush rectangle spans (`shift-brush:`, `drag:brush-*`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BrushAxis {
    X,
    Y,
    XY,
}

impl BrushAxis {
    /// Wire word (`x`, `y`, `xy`).
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::X => "x",
            Self::Y => "y",
            Self::XY => "xy",
        }
    }
}

/// What primary-button pointer dragging does on a canvas (`drag:`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum DragMode {
    #[default]
    Pan,
    BrushX,
    BrushY,
    BrushXY,
    Lasso,
}

/// Normalized brush selection rectangle in both canvas-local DIPs and world units.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct BrushRect {
    pub axis: Option<BrushAxis>,
    pub dip: Rect,
    pub world: Rect,
}

/// Active axis-aligned brush selection preview on a `prim-canvas`.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct BrushState {
    /// `(axis, anchor_dip, current_dip)` in canvas layout coordinates (DIPs).
    pub active: Option<(BrushAxis, Point, Point)>,
    pub pending_update: bool,
}

impl BrushState {
    /// Compute the normalized [`BrushRect`] clamped to `bounds_dip` (layout DIPs),
    /// with `dip` coordinates relative to `content_origin`.
    #[must_use]
    pub fn rect(
        &self,
        bounds_dip: Rect,
        content_origin: Point,
        dip_to_world: Affine,
    ) -> Option<BrushRect> {
        let (axis, a, b) = self.active?;
        let clamp_pt = |p: Point| {
            Point::new(
                p.x.clamp(bounds_dip.x0, bounds_dip.x1),
                p.y.clamp(bounds_dip.y0, bounds_dip.y1),
            )
        };
        let ca = clamp_pt(a);
        let cb = clamp_pt(b);
        let layout_rect = match axis {
            BrushAxis::X => Rect::new(ca.x.min(cb.x), bounds_dip.y0, ca.x.max(cb.x), bounds_dip.y1),
            BrushAxis::Y => Rect::new(bounds_dip.x0, ca.y.min(cb.y), bounds_dip.x1, ca.y.max(cb.y)),
            BrushAxis::XY => Rect::new(
                ca.x.min(cb.x),
                ca.y.min(cb.y),
                ca.x.max(cb.x),
                ca.y.max(cb.y),
            ),
        };
        let world_raw = dip_to_world.transform_rect_bbox(layout_rect);
        let world = Rect::new(
            world_raw.x0.min(world_raw.x1),
            world_raw.y0.min(world_raw.y1),
            world_raw.x0.max(world_raw.x1),
            world_raw.y0.max(world_raw.y1),
        );
        let origin = content_origin.to_vec2();
        let dip = layout_rect - origin;
        Some(BrushRect {
            axis: Some(axis),
            dip,
            world,
        })
    }

    /// Layout-space DIP rectangle for painting and incremental damage tracking.
    #[must_use]
    pub fn layout_rect(&self, bounds_dip: Rect) -> Option<Rect> {
        let (axis, a, b) = self.active?;
        let clamp_pt = |p: Point| {
            Point::new(
                p.x.clamp(bounds_dip.x0, bounds_dip.x1),
                p.y.clamp(bounds_dip.y0, bounds_dip.y1),
            )
        };
        let ca = clamp_pt(a);
        let cb = clamp_pt(b);
        Some(match axis {
            BrushAxis::X => Rect::new(ca.x.min(cb.x), bounds_dip.y0, ca.x.max(cb.x), bounds_dip.y1),
            BrushAxis::Y => Rect::new(bounds_dip.x0, ca.y.min(cb.y), bounds_dip.x1, ca.y.max(cb.y)),
            BrushAxis::XY => Rect::new(
                ca.x.min(cb.x),
                ca.y.min(cb.y),
                ca.x.max(cb.x),
                ca.y.max(cb.y),
            ),
        })
    }

    /// Whether the dragged span on the constrained axis(es) meets [`MIN_BRUSH_SPAN_DIP`].
    #[must_use]
    pub fn meets_threshold(&self, bounds_dip: Rect) -> bool {
        let Some((axis, a, b)) = self.active else {
            return false;
        };
        let clamp_pt = |p: Point| {
            Point::new(
                p.x.clamp(bounds_dip.x0, bounds_dip.x1),
                p.y.clamp(bounds_dip.y0, bounds_dip.y1),
            )
        };
        let ca = clamp_pt(a);
        let cb = clamp_pt(b);
        let dx = (cb.x - ca.x).abs();
        let dy = (cb.y - ca.y).abs();
        match axis {
            BrushAxis::X => dx >= MIN_BRUSH_SPAN_DIP,
            BrushAxis::Y => dy >= MIN_BRUSH_SPAN_DIP,
            BrushAxis::XY => dx >= MIN_BRUSH_SPAN_DIP || dy >= MIN_BRUSH_SPAN_DIP,
        }
    }
}

/// Active freehand closed-polygon lasso selection preview on a `prim-canvas`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LassoState {
    /// Vertices in layout DIPs.
    pub points_dip: Vec<Point>,
    /// Matching vertices in world coordinates.
    pub points_world: Vec<Point>,
    pub pending_update: bool,
}

impl LassoState {
    /// Start a new lasso gesture at `pt_dip` (clamped to `bounds_dip`).
    #[must_use]
    pub fn begin(pt_dip: Point, bounds_dip: Rect, dip_to_world: Affine) -> Self {
        let clamped = Point::new(
            pt_dip.x.clamp(bounds_dip.x0, bounds_dip.x1),
            pt_dip.y.clamp(bounds_dip.y0, bounds_dip.y1),
        );
        Self {
            points_dip: vec![clamped],
            points_world: vec![dip_to_world * clamped],
            pending_update: false,
        }
    }

    /// Append a vertex if below [`MAX_LASSO_VERTICES`] and at least `step_dip`
    /// away from the last recorded vertex. Returns `true` when appended.
    pub fn push_if_far(
        &mut self,
        pt_dip: Point,
        bounds_dip: Rect,
        step_dip: f64,
        dip_to_world: Affine,
    ) -> bool {
        if self.points_dip.len() >= MAX_LASSO_VERTICES {
            return false;
        }
        let clamped = Point::new(
            pt_dip.x.clamp(bounds_dip.x0, bounds_dip.x1),
            pt_dip.y.clamp(bounds_dip.y0, bounds_dip.y1),
        );
        let far_enough = self
            .points_dip
            .last()
            .is_none_or(|&last| (clamped - last).hypot() >= step_dip.max(0.5));
        if !far_enough {
            return false;
        }
        self.points_dip.push(clamped);
        self.points_world.push(dip_to_world * clamped);
        self.pending_update = true;
        true
    }

    /// Bounding box in layout DIPs for incremental damage tracking.
    #[must_use]
    pub fn bounds_dip(&self) -> Option<Rect> {
        let &first = self.points_dip.first()?;
        let mut r = Rect::from_origin_size(first, (0.0, 0.0));
        for &p in &self.points_dip[1..] {
            r = r.union_pt(p);
        }
        Some(r)
    }

    /// Whether the polygon has at least 3 vertices and non-zero signed area.
    #[must_use]
    pub fn is_valid_polygon(&self) -> bool {
        let n = self.points_dip.len();
        if n < 3 {
            return false;
        }
        let mut twice_area = 0.0;
        for i in 0..n {
            let a = self.points_dip[i];
            let b = self.points_dip[(i + 1) % n];
            twice_area += a.x * b.y - b.x * a.y;
        }
        twice_area.abs() > 1e-3
    }
}

/// Unified host selection gesture state on a `prim-canvas`: either an
/// axis-aligned brush rectangle or a freehand closed polygon lasso.
#[derive(Clone, Debug, PartialEq)]
pub enum SelectionGesture {
    Brush(BrushState),
    Lasso(LassoState),
}

/// What the wheel does over the canvas (`wheel:` token).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum WheelMode {
    /// The wheel pans.
    Scroll,
    /// The wheel zooms.
    Zoom,
    /// `Ctrl`+wheel zooms; the plain wheel scrolls an enclosing `prim-scroll`.
    #[default]
    CtrlZoom,
}

/// `canvas-interaction` policy: `none`, or `;`-separated tokens:
/// `pan`, `bounds:clamp|unbounded`, `zoom:<min>..<max>`, `zoom-x:<min>..<max>`,
/// `zoom-y:<min>..<max>`, `pan-axis:both|x|y`, `zoom-axis:both|x|y`,
/// `wheel:scroll|zoom|ctrl-zoom`, `inertia`, `drag:pan|brush-x|brush-y|brush-xy|lasso`,
/// `shift-brush:none|x|y|xy`, `alt-lasso:none|poly`, `lasso-step:<dip>`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Interaction {
    pub pan: bool,
    pub clamp: bool,
    pub min_zoom: f64,
    pub max_zoom: f64,
    pub min_zoom_y: Option<f64>,
    pub max_zoom_y: Option<f64>,
    pub pan_axis: AxisLock,
    pub zoom_axis: AxisLock,
    pub wheel: WheelMode,
    pub inertia: bool,
    pub drag: DragMode,
    pub shift_brush: Option<BrushAxis>,
    pub alt_lasso: bool,
    pub lasso_step_dip: f64,
}

impl Interaction {
    /// No interaction (the default).
    pub const NONE: Self = Self {
        pan: false,
        clamp: false,
        min_zoom: 1.0,
        max_zoom: 1.0,
        min_zoom_y: None,
        max_zoom_y: None,
        pan_axis: AxisLock::Both,
        zoom_axis: AxisLock::Both,
        wheel: WheelMode::CtrlZoom,
        inertia: false,
        drag: DragMode::Pan,
        shift_brush: None,
        alt_lasso: false,
        lasso_step_dip: DEFAULT_LASSO_STEP_DIP,
    };

    /// Parse the attribute; unknown or malformed tokens are ignored.
    #[must_use]
    pub fn parse(value: &str) -> Self {
        let mut out = Self::NONE;
        let parse_range = |range: &str| -> Option<(f64, f64)> {
            let (lo, hi) = range.split_once("..")?;
            let lo: f64 = lo.trim().parse().ok()?;
            let hi: f64 = hi.trim().parse().ok()?;
            (lo.is_finite() && hi.is_finite() && lo > 0.0 && hi >= lo).then_some((lo, hi))
        };
        for token in value.split(';').map(str::trim) {
            match token {
                "pan" => out.pan = true,
                "inertia" => out.inertia = true,
                "bounds:clamp" => out.clamp = true,
                "bounds:unbounded" => out.clamp = false,
                "wheel:scroll" => out.wheel = WheelMode::Scroll,
                "wheel:zoom" => out.wheel = WheelMode::Zoom,
                "wheel:ctrl-zoom" => out.wheel = WheelMode::CtrlZoom,
                "pan-axis:both" => out.pan_axis = AxisLock::Both,
                "pan-axis:x" => out.pan_axis = AxisLock::X,
                "pan-axis:y" => out.pan_axis = AxisLock::Y,
                "zoom-axis:both" => out.zoom_axis = AxisLock::Both,
                "zoom-axis:x" => out.zoom_axis = AxisLock::X,
                "zoom-axis:y" => out.zoom_axis = AxisLock::Y,
                "drag:pan" => out.drag = DragMode::Pan,
                "drag:brush-x" => out.drag = DragMode::BrushX,
                "drag:brush-y" => out.drag = DragMode::BrushY,
                "drag:brush-xy" => out.drag = DragMode::BrushXY,
                "drag:lasso" => out.drag = DragMode::Lasso,
                "shift-brush:none" => out.shift_brush = None,
                "shift-brush:x" => out.shift_brush = Some(BrushAxis::X),
                "shift-brush:y" => out.shift_brush = Some(BrushAxis::Y),
                "shift-brush:xy" => out.shift_brush = Some(BrushAxis::XY),
                "alt-lasso:none" => out.alt_lasso = false,
                "alt-lasso:poly" => out.alt_lasso = true,
                _ => {
                    if let Some(range) = token.strip_prefix("zoom:")
                        && let Some((lo, hi)) = parse_range(range)
                    {
                        out.min_zoom = lo;
                        out.max_zoom = hi;
                    } else if let Some(range) = token.strip_prefix("zoom-x:")
                        && let Some((lo, hi)) = parse_range(range)
                    {
                        out.min_zoom = lo;
                        out.max_zoom = hi;
                    } else if let Some(range) = token.strip_prefix("zoom-y:")
                        && let Some((lo, hi)) = parse_range(range)
                    {
                        out.min_zoom_y = Some(lo);
                        out.max_zoom_y = Some(hi);
                    } else if let Some(step) = token.strip_prefix("lasso-step:")
                        && let Ok(v) = step.trim().parse::<f64>()
                        && v.is_finite()
                        && v >= 0.5
                    {
                        out.lasso_step_dip = v.min(64.0);
                    }
                }
            }
        }
        out
    }

    /// Lower X zoom bound.
    #[must_use]
    pub const fn min_zoom_x(&self) -> f64 {
        self.min_zoom
    }

    /// Upper X zoom bound.
    #[must_use]
    pub const fn max_zoom_x(&self) -> f64 {
        self.max_zoom
    }

    /// Lower Y zoom bound (defaults to `min_zoom` when omitted).
    #[must_use]
    pub fn min_zoom_y(&self) -> f64 {
        self.min_zoom_y.unwrap_or(self.min_zoom)
    }

    /// Upper Y zoom bound (defaults to `max_zoom` when omitted).
    #[must_use]
    pub fn max_zoom_y(&self) -> f64 {
        self.max_zoom_y.unwrap_or(self.max_zoom)
    }

    /// Whether zoom gestures affect X.
    #[must_use]
    pub fn zooms_x(&self) -> bool {
        self.zoom_axis != AxisLock::Y && self.max_zoom_x() > self.min_zoom_x()
    }

    /// Whether zoom gestures affect Y.
    #[must_use]
    pub fn zooms_y(&self) -> bool {
        self.zoom_axis != AxisLock::X && self.max_zoom_y() > self.min_zoom_y()
    }

    /// Whether any gesture can change the viewport or start a selection.
    #[must_use]
    pub fn interactive(&self) -> bool {
        self.pan
            || self.zooms()
            || self.drag != DragMode::Pan
            || self.shift_brush.is_some()
            || self.alt_lasso
    }

    /// Whether zoom gestures apply on either axis.
    #[must_use]
    pub fn zooms(&self) -> bool {
        self.zooms_x() || self.zooms_y()
    }
}

impl Default for Interaction {
    fn default() -> Self {
        Self::NONE
    }
}

/// Where a gesture came from (`viewport-change` `<source>`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GestureSource {
    Pointer,
    Wheel,
    Touchpad,
    Touch,
    Keyboard,
    /// An app jump animated by a `viewport` transition, or reconciliation.
    App,
}

impl GestureSource {
    /// Wire word.
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Pointer => "pointer",
            Self::Wheel => "wheel",
            Self::Touchpad => "touchpad",
            Self::Touch => "touch",
            Self::Keyboard => "keyboard",
            Self::App => "app",
        }
    }
}

/// `viewport-change` phase.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ViewportPhase {
    Begin,
    Update,
    End,
    Cancel,
}

impl ViewportPhase {
    /// Wire word.
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Begin => "begin",
            Self::Update => "update",
            Self::End => "end",
            Self::Cancel => "cancel",
        }
    }
}

/// One normalized viewport input.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ViewportGesture {
    /// A continuous gesture step: pan by `delta` DIPs and zoom by
    /// `scale_factor` about `anchor` (DIPs). `momentum` marks steps from an
    /// OS-driven inertia phase, which the host does not extend.
    Continuous {
        phase: ViewportPhase,
        anchor: Point,
        delta: Vec2,
        scale_factor: f64,
        source: GestureSource,
        momentum: bool,
    },
    /// A one-step zoom about `anchor` (wheel notch, keyboard `+` / `-`).
    DiscreteZoom {
        anchor: Point,
        factor: f64,
        source: GestureSource,
    },
    /// A one-step pan by `delta` DIPs (`Ctrl`+arrow, wheel scrolling).
    DiscretePan { delta: Vec2, source: GestureSource },
    /// Back to the rest view (`0`).
    Reset { source: GestureSource },
}

/// One `viewport-change` event.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ViewportChange {
    pub phase: ViewportPhase,
    pub viewport: Viewport,
    pub source: GestureSource,
    pub momentum: bool,
}

/// Canvas geometry for gestures: the rest view's mapping into DIPs, the world
/// rectangle and the content box.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ViewportFrame {
    /// `translate(content.origin) * fit`: rest-view units to DIPs.
    pub rest_to_dip: Affine,
    /// `canvas-world`.
    pub world: Rect,
    /// Content box in DIPs.
    pub content: Rect,
}

impl ViewportFrame {
    /// Whether the canvas has a non-empty content box and an invertible rest
    /// transform (i.e. layout has placed it at a non-zero size).
    #[must_use]
    pub fn has_layout(&self) -> bool {
        self.content.width() > 0.0 && self.content.height() > 0.0 && {
            let det = self.rest_to_dip.determinant();
            det.abs() > 1e-24 && det.is_finite()
        }
    }

    fn dip_to_rest(&self) -> Affine {
        if self.has_layout() {
            self.rest_to_dip.inverse()
        } else {
            Affine::IDENTITY
        }
    }

    /// A DIP displacement in rest-view units.
    fn rest_delta(&self, delta: Vec2) -> Vec2 {
        if !self.has_layout() {
            return Vec2::ZERO;
        }
        let [a, b, c, d, _, _] = self.dip_to_rest().as_coeffs();
        Vec2::new(a * delta.x + c * delta.y, b * delta.x + d * delta.y)
    }

    /// The content box in rest-view units. Falls back to `self.world` before
    /// the first layout pass (empty content box or singular `rest_to_dip`) so
    /// world-origin offsets never shift clamping or convergence checks.
    fn visible_rest(&self) -> Rect {
        if self.has_layout() {
            self.rest_to_dip.inverse().transform_rect_bbox(self.content)
        } else {
            self.world
        }
    }
}

/// Who owns the preview.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum GestureState {
    /// At rest: the preview is the (clamped) committed viewport.
    Idle,
    /// A gesture runs.
    Active { source: GestureSource },
    /// Host inertia after a gesture's `end`: the preview moves by a decaying
    /// velocity (rest-view units per ms) from `origin` since `start_ms`.
    Coasting {
        source: GestureSource,
        origin: Viewport,
        velocity: Vec2,
        start_ms: u64,
    },
    /// Smooth host-driven wheel zoom coalescing rapid ticks toward `target`.
    WheelZooming {
        target: Viewport,
        last_step_ms: u64,
        last_input_ms: u64,
    },
    /// `end` / `cancel` reported; `syncs` wire syncs passed without a commit.
    Settling { syncs: u8 },
    /// Animating to `to` (a `viewport` transition or reconciliation).
    Animating {
        from: Viewport,
        to: Viewport,
        start_ms: u64,
        duration_ms: u32,
        easing: Easing,
    },
}

impl GestureState {
    /// Whether the host owns a moving preview.
    #[must_use]
    pub const fn is_live(&self) -> bool {
        matches!(
            self,
            Self::Active { .. } | Self::Coasting { .. } | Self::WheelZooming { .. }
        )
    }

    /// Whether the preview is in motion: a live gesture or an animation.
    /// Raster caches composite approximately only while it is.
    #[must_use]
    pub const fn is_moving(&self) -> bool {
        matches!(
            self,
            Self::Active { .. }
                | Self::Coasting { .. }
                | Self::WheelZooming { .. }
                | Self::Animating { .. }
        )
    }
}

/// Smooth jump settings (`transition` with `viewport`), and whether motion is
/// reduced.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Motion {
    pub transition: Option<(u32, Easing)>,
    pub reduced: bool,
}

/// The viewport of one `prim-canvas`.
#[derive(Clone, Debug, PartialEq)]
pub struct ViewportState {
    /// Last viewport Roc committed (`canvas-viewport`).
    pub committed: Viewport,
    /// Viewport drawn now.
    pub preview: Viewport,
    pub gesture: GestureState,
    /// Previews reported since the host took the preview (echo detection).
    emitted: Vec<Viewport>,
    /// Velocity estimate of the active gesture, rest-view units per ms.
    velocity: Vec2,
    /// Time of the last gesture step.
    last_ms: Option<u64>,
    /// An `update` waits for the next frame (`LatestMove` per 16 ms).
    pending_update: Option<GestureSource>,
}

impl Default for ViewportState {
    fn default() -> Self {
        Self {
            committed: Viewport::REST,
            preview: Viewport::REST,
            gesture: GestureState::Idle,
            emitted: Vec::new(),
            velocity: Vec2::ZERO,
            last_ms: None,
            pending_update: None,
        }
    }
}

/// Clamp `v` to the zoom ranges and, with `bounds:clamp`, keep the world
/// covering the content box (or inside it when smaller) independently per axis.
#[must_use]
pub fn clamp_viewport(v: Viewport, policy: &Interaction, frame: &ViewportFrame) -> Viewport {
    let scale_x = if policy.zooms_x() {
        v.scale_x.clamp(policy.min_zoom_x(), policy.max_zoom_x())
    } else {
        v.scale_x
    };
    let scale_y = if policy.zooms_y() {
        v.scale_y.clamp(policy.min_zoom_y(), policy.max_zoom_y())
    } else {
        v.scale_y
    };
    let mut out = Viewport {
        scale_x,
        scale_y,
        ..v
    };
    if policy.clamp && frame.has_layout() {
        let visible = frame.visible_rest();
        let w = frame.world;
        let clamp_axis = |t: f64, v0: f64, v1: f64, w0: f64, w1: f64, scale: f64| {
            let a = v0 - w0 * scale;
            let b = v1 - w1 * scale;
            t.clamp(a.min(b), a.max(b))
        };
        out.tx = clamp_axis(v.tx, visible.x0, visible.x1, w.x0, w.x1, scale_x);
        out.ty = clamp_axis(v.ty, visible.y0, visible.y1, w.y0, w.y1, scale_y);
    }
    out
}

/// `v` zoomed by `(factor_x, factor_y)` about the DIP point `anchor`, then
/// panned by `delta` DIPs.
#[must_use]
pub fn apply_step(
    v: Viewport,
    frame: &ViewportFrame,
    anchor: Point,
    delta: Vec2,
    factor_x: f64,
    factor_y: f64,
) -> Viewport {
    let fx = if factor_x.is_finite() && factor_x > 0.0 {
        factor_x
    } else {
        1.0
    };
    let fy = if factor_y.is_finite() && factor_y > 0.0 {
        factor_y
    } else {
        1.0
    };
    // A rest-view point `r` is drawn where `(p.x * sx + tx, p.y * sy + ty) == r`;
    // keep the point under `anchor` fixed: `t' = r - (r - t) * f`.
    let r = frame.dip_to_rest() * anchor;
    let d = frame.rest_delta(delta);
    let tx = r.x - (r.x - v.tx) * fx + d.x;
    let ty = r.y - (r.y - v.ty) * fy + d.y;
    Viewport {
        tx,
        ty,
        scale_x: v.scale_x * fx,
        scale_y: v.scale_y * fy,
    }
}

/// Whether `a` and `b` are the same viewport after a text round trip.
#[must_use]
pub fn same_viewport(a: Viewport, b: Viewport) -> bool {
    let close = |x: f64, y: f64| (x - y).abs() <= 1e-6 * x.abs().max(y.abs()).max(1.0);
    close(a.tx, b.tx)
        && close(a.ty, b.ty)
        && close(a.scale_x, b.scale_x)
        && close(a.scale_y, b.scale_y)
}

/// Interpolate `from -> to` at eased progress `t`: pan linearly, scale_x and
/// scale_y independently in log space.
#[must_use]
pub fn interpolate(from: Viewport, to: Viewport, t: f64) -> Viewport {
    let lerp = |a: f64, b: f64| a + (b - a) * t;
    Viewport {
        tx: lerp(from.tx, to.tx),
        ty: lerp(from.ty, to.ty),
        scale_x: lerp(from.scale_x.ln(), to.scale_x.ln()).exp(),
        scale_y: lerp(from.scale_y.ln(), to.scale_y.ln()).exp(),
    }
}

/// Interpolate `from -> to` at progress `t` while keeping a zoom anchor fixed:
/// scale moves exponentially in log space and each axis's translation tracks
/// `(s(t) - s0) / (s1 - s0)` so `(r - t(t)) / s(t)` stays invariant.
#[must_use]
fn interpolate_anchored(from: Viewport, to: Viewport, t: f64) -> Viewport {
    let lerp = |a: f64, b: f64| a + (b - a) * t;
    let axis = |t0: f64, t1: f64, s0: f64, s1: f64| {
        let s = lerp(s0.ln(), s1.ln()).exp();
        let ds = s1 - s0;
        let u = if ds.abs() > 1e-12 { (s - s0) / ds } else { t };
        (t0 + (t1 - t0) * u, s)
    };
    let (tx, scale_x) = axis(from.tx, to.tx, from.scale_x, to.scale_x);
    let (ty, scale_y) = axis(from.ty, to.ty, from.scale_y, to.scale_y);
    Viewport {
        tx,
        ty,
        scale_x,
        scale_y,
    }
}

/// Whether `cur` is visually indistinguishable from `target` during wheel zoom
/// smoothing (within 0.4% scale and 0.5 DIPs at the visible canvas center,
/// invariant to world-coordinate origin offsets such as projected map meters).
fn wheel_zoom_converged(cur: Viewport, target: Viewport, frame: &ViewportFrame) -> bool {
    let sx_close = (cur.scale_x / target.scale_x).ln().abs() < 4e-3;
    let sy_close = (cur.scale_y / target.scale_y).ln().abs() < 4e-3;
    if !sx_close || !sy_close {
        return false;
    }
    let c = frame.visible_rest().center();
    let wx = (c.x - target.tx) / target.scale_x;
    let wy = (c.y - target.ty) / target.scale_y;
    let err_x = (wx * cur.scale_x + cur.tx) - c.x;
    let err_y = (wy * cur.scale_y + cur.ty) - c.y;
    let [a, b, cr, d, _, _] = frame.rest_to_dip.as_coeffs();
    let dip = Vec2::new(a * err_x + cr * err_y, b * err_x + d * err_y);
    dip.hypot() < 0.5
}

fn mask_pan(delta: Vec2, axis: AxisLock) -> Vec2 {
    match axis {
        AxisLock::Both => delta,
        AxisLock::X => Vec2::new(delta.x, 0.0),
        AxisLock::Y => Vec2::new(0.0, delta.y),
    }
}

fn split_zoom(factor: f64, policy: &Interaction) -> (f64, f64) {
    let fx = if policy.zooms_x() { factor } else { 1.0 };
    let fy = if policy.zooms_y() { factor } else { 1.0 };
    (fx, fy)
}

impl ViewportState {
    /// Previews reported since the host took the preview.
    #[must_use]
    pub fn emitted(&self) -> &[Viewport] {
        &self.emitted
    }

    /// Whether `step` must run again (coast, wheel zoom, animation or a pending update).
    #[must_use]
    pub fn needs_step(&self) -> bool {
        self.pending_update.is_some()
            || matches!(
                self.gesture,
                GestureState::Coasting { .. }
                    | GestureState::WheelZooming { .. }
                    | GestureState::Animating { .. }
            )
    }

    fn remember(&mut self, v: Viewport) {
        if !self.emitted.iter().any(|e| same_viewport(*e, v)) {
            if self.emitted.len() == EMITTED_CAP {
                self.emitted.remove(0);
            }
            self.emitted.push(v);
        }
    }

    fn report(
        &mut self,
        phase: ViewportPhase,
        source: GestureSource,
        momentum: bool,
        out: &mut Vec<ViewportChange>,
    ) {
        self.remember(self.preview);
        out.push(ViewportChange {
            phase,
            viewport: self.preview,
            source,
            momentum,
        });
    }

    fn go_idle(&mut self) {
        self.gesture = GestureState::Idle;
        self.emitted.clear();
        self.velocity = Vec2::ZERO;
        self.pending_update = None;
    }

    fn flush_update(&mut self, out: &mut Vec<ViewportChange>) {
        if let Some(source) = self.pending_update.take() {
            self.report(ViewportPhase::Update, source, false, out);
        }
    }

    /// Re-clamp after the policy or the frame changed.
    pub fn reclamp(&mut self, policy: &Interaction, frame: &ViewportFrame) {
        let current = match &mut self.gesture {
            GestureState::Idle => self.committed,
            GestureState::WheelZooming { target, .. } => {
                // The next frame (or an immediate reduced-motion settlement)
                // must aim at a reachable viewport.
                *target = clamp_viewport(*target, policy, frame);
                self.preview
            }
            _ => self.preview,
        };
        self.preview = clamp_viewport(current, policy, frame);
    }

    /// Apply one gesture at `now_ms`. Returns whether the preview moved.
    pub fn gesture(
        &mut self,
        gesture: ViewportGesture,
        policy: &Interaction,
        motion: Motion,
        frame: &ViewportFrame,
        now_ms: u64,
        out: &mut Vec<ViewportChange>,
    ) -> bool {
        let before = self.preview;
        match gesture {
            ViewportGesture::Continuous {
                phase,
                anchor,
                delta,
                scale_factor,
                source,
                momentum,
            } => match phase {
                ViewportPhase::Begin => {
                    if matches!(self.gesture, GestureState::Active { .. }) {
                        return false;
                    }
                    self.gesture = GestureState::Active { source };
                    self.velocity = Vec2::ZERO;
                    self.last_ms = Some(now_ms);
                    self.pending_update = None;
                    self.report(ViewportPhase::Begin, source, momentum, out);
                }
                ViewportPhase::Update => {
                    if !matches!(self.gesture, GestureState::Active { .. }) {
                        return false;
                    }
                    let delta = if policy.pan {
                        mask_pan(delta, policy.pan_axis)
                    } else {
                        Vec2::ZERO
                    };
                    let (fx, fy) = split_zoom(scale_factor, policy);
                    let moved = clamp_viewport(
                        apply_step(self.preview, frame, anchor, delta, fx, fy),
                        policy,
                        frame,
                    );
                    // Velocity from the clamped motion, smoothed.
                    let dt = self.last_ms.map_or(0, |t| now_ms.saturating_sub(t));
                    if dt > 0 {
                        let step =
                            Vec2::new(moved.tx - self.preview.tx, moved.ty - self.preview.ty);
                        let v = step / dt as f64;
                        self.velocity = if self.velocity == Vec2::ZERO {
                            v
                        } else {
                            self.velocity * 0.4 + v * 0.6
                        };
                    }
                    self.last_ms = Some(now_ms);
                    self.preview = moved;
                    self.remember(moved);
                    self.pending_update = Some(source);
                }
                ViewportPhase::End => {
                    if !matches!(self.gesture, GestureState::Active { .. }) {
                        return false;
                    }
                    self.flush_update(out);
                    // A pause before release means no fling.
                    let idle = self.last_ms.map_or(u64::MAX, |t| now_ms.saturating_sub(t));
                    let host_inertia =
                        matches!(source, GestureSource::Pointer | GestureSource::Touch)
                            && !momentum;
                    let speed = self.speed_dip_per_s(frame, self.velocity);
                    if policy.inertia
                        && !motion.reduced
                        && host_inertia
                        && idle < 100
                        && speed >= INERTIA_STOP_DIP_PER_S
                    {
                        self.gesture = GestureState::Coasting {
                            source,
                            origin: self.preview,
                            velocity: self.velocity,
                            start_ms: now_ms,
                        };
                    } else {
                        self.velocity = Vec2::ZERO;
                        self.gesture = GestureState::Settling { syncs: 0 };
                        self.report(ViewportPhase::End, source, momentum, out);
                    }
                }
                ViewportPhase::Cancel => {
                    if !self.gesture.is_live() {
                        return false;
                    }
                    self.pending_update = None;
                    self.velocity = Vec2::ZERO;
                    self.gesture = GestureState::Settling { syncs: 0 };
                    self.report(ViewportPhase::Cancel, source, momentum, out);
                }
            },
            ViewportGesture::DiscreteZoom {
                anchor,
                factor,
                source,
            } => {
                if !policy.zooms() {
                    return false;
                }
                let (fx, fy) = split_zoom(factor, policy);
                if source == GestureSource::Wheel
                    && !motion.reduced
                    && !matches!(self.gesture, GestureState::Active { .. })
                {
                    self.wheel_zoom(anchor, fx, fy, policy, frame, now_ms, out);
                } else {
                    self.discrete(
                        |v| apply_step(v, frame, anchor, Vec2::ZERO, fx, fy),
                        source,
                        policy,
                        frame,
                        now_ms,
                        out,
                    );
                }
            }
            ViewportGesture::DiscretePan { delta, source } => {
                if !policy.pan {
                    return false;
                }
                let delta = mask_pan(delta, policy.pan_axis);
                self.discrete(
                    |v| apply_step(v, frame, frame.content.center(), delta, 1.0, 1.0),
                    source,
                    policy,
                    frame,
                    now_ms,
                    out,
                );
            }
            ViewportGesture::Reset { source } => {
                if !policy.interactive() {
                    return false;
                }
                self.discrete(|_| Viewport::REST, source, policy, frame, now_ms, out);
            }
        }
        !same_viewport(before, self.preview)
    }

    /// Smooth, coalesced wheel zoom: accumulates rapid ticks into a live
    /// exponential zoom toward `target` and settles once converged and quiet.
    #[allow(clippy::too_many_arguments)]
    fn wheel_zoom(
        &mut self,
        anchor: Point,
        fx: f64,
        fy: f64,
        policy: &Interaction,
        frame: &ViewportFrame,
        now_ms: u64,
        out: &mut Vec<ViewportChange>,
    ) {
        let new_target = if let GestureState::WheelZooming { target, .. } = self.gesture {
            let from_target = clamp_viewport(
                apply_step(target, frame, anchor, Vec2::ZERO, fx, fy),
                policy,
                frame,
            );
            // Accumulate onto `target` when it moves in the requested zoom
            // direction (preserving exact +N/-N symmetry for short reversals),
            // and pivot from `preview` when reversing against a large backlog.
            let axis_ok = |zooms: bool, f: f64, cand: f64, cur: f64| {
                !zooms
                    || (f > 1.0 && cand > cur)
                    || (f < 1.0 && cand < cur)
                    || (f - 1.0).abs() <= 1e-12
            };
            if axis_ok(
                policy.zooms_x(),
                fx,
                from_target.scale_x,
                self.preview.scale_x,
            ) && axis_ok(
                policy.zooms_y(),
                fy,
                from_target.scale_y,
                self.preview.scale_y,
            ) {
                from_target
            } else {
                clamp_viewport(
                    apply_step(self.preview, frame, anchor, Vec2::ZERO, fx, fy),
                    policy,
                    frame,
                )
            }
        } else {
            let cand = clamp_viewport(
                apply_step(self.preview, frame, anchor, Vec2::ZERO, fx, fy),
                policy,
                frame,
            );
            if same_viewport(self.preview, cand) {
                return;
            }
            if !self.gesture.is_live() {
                self.report(ViewportPhase::Begin, GestureSource::Wheel, false, out);
            }
            cand
        };

        let alpha = 1.0 - (-WHEEL_ZOOM_INITIAL_DT_MS / WHEEL_ZOOM_TAU_MS).exp();
        let next = clamp_viewport(
            interpolate_anchored(self.preview, new_target, alpha),
            policy,
            frame,
        );
        self.preview = if wheel_zoom_converged(next, new_target, frame) {
            new_target
        } else {
            next
        };
        self.remember(self.preview);
        self.velocity = Vec2::ZERO;
        self.last_ms = Some(now_ms);
        self.pending_update = None;
        self.gesture = GestureState::WheelZooming {
            target: new_target,
            last_step_ms: now_ms,
            last_input_ms: now_ms,
        };
    }

    /// A one-step gesture: `begin`, move, `end`.
    fn discrete(
        &mut self,
        step: impl FnOnce(Viewport) -> Viewport,
        source: GestureSource,
        policy: &Interaction,
        frame: &ViewportFrame,
        now_ms: u64,
        out: &mut Vec<ViewportChange>,
    ) {
        if matches!(self.gesture, GestureState::Active { .. }) {
            // Fold into the running gesture.
            self.preview = clamp_viewport(step(self.preview), policy, frame);
            self.remember(self.preview);
            self.pending_update = Some(source);
            return;
        }
        if !self.gesture.is_live() {
            self.report(ViewportPhase::Begin, source, false, out);
        }
        self.preview = clamp_viewport(step(self.preview), policy, frame);
        self.velocity = Vec2::ZERO;
        self.last_ms = Some(now_ms);
        self.pending_update = None;
        self.gesture = GestureState::Settling { syncs: 0 };
        self.report(ViewportPhase::End, source, false, out);
    }

    fn speed_dip_per_s(&self, frame: &ViewportFrame, v: Vec2) -> f64 {
        let [a, b, c, d, _, _] = frame.rest_to_dip.as_coeffs();
        let dip = Vec2::new(a * v.x + c * v.y, b * v.x + d * v.y);
        dip.hypot() * 1000.0
    }

    /// Advance the coast, the animation and pending updates to `now_ms`.
    /// Returns whether the preview moved.
    pub fn step(
        &mut self,
        policy: &Interaction,
        motion: Motion,
        frame: &ViewportFrame,
        now_ms: u64,
        out: &mut Vec<ViewportChange>,
    ) -> bool {
        let before = self.preview;
        match self.gesture {
            GestureState::Coasting {
                source,
                origin,
                velocity,
                start_ms,
            } => {
                if motion.reduced {
                    self.velocity = Vec2::ZERO;
                    self.gesture = GestureState::Settling { syncs: 0 };
                    self.report(ViewportPhase::End, source, true, out);
                } else {
                    let t = now_ms.saturating_sub(start_ms) as f64;
                    let decay = (-t / INERTIA_TAU_MS).exp();
                    let travelled = velocity * (INERTIA_TAU_MS * (1.0 - decay));
                    let target = Viewport {
                        tx: origin.tx + travelled.x,
                        ty: origin.ty + travelled.y,
                        scale_x: origin.scale_x,
                        scale_y: origin.scale_y,
                    };
                    let moved = clamp_viewport(target, policy, frame);
                    // Hitting a bound stops the coast on that axis.
                    let blocked = !same_viewport(moved, target);
                    self.preview = moved;
                    self.velocity = velocity * decay;
                    let speed = self.speed_dip_per_s(frame, self.velocity);
                    if blocked || speed < INERTIA_STOP_DIP_PER_S {
                        self.velocity = Vec2::ZERO;
                        self.gesture = GestureState::Settling { syncs: 0 };
                        self.report(ViewportPhase::End, source, true, out);
                    } else {
                        self.report(ViewportPhase::Update, source, true, out);
                    }
                }
            }
            GestureState::WheelZooming {
                target,
                last_step_ms,
                last_input_ms,
            } => {
                let target = clamp_viewport(target, policy, frame);
                if motion.reduced {
                    self.preview = target;
                    self.velocity = Vec2::ZERO;
                    self.gesture = GestureState::Settling { syncs: 0 };
                    self.report(ViewportPhase::End, GestureSource::Wheel, false, out);
                } else {
                    let dt = now_ms.saturating_sub(last_step_ms) as f64;
                    if dt > 0.0 && !same_viewport(self.preview, target) {
                        let alpha = 1.0 - (-dt / WHEEL_ZOOM_TAU_MS).exp();
                        let next = clamp_viewport(
                            interpolate_anchored(self.preview, target, alpha),
                            policy,
                            frame,
                        );
                        self.preview = if wheel_zoom_converged(next, target, frame) {
                            target
                        } else {
                            next
                        };
                    }
                    let converged = same_viewport(self.preview, target)
                        || wheel_zoom_converged(self.preview, target, frame);
                    let quiet = now_ms.saturating_sub(last_input_ms) >= WHEEL_SETTLE_QUIET_MS;
                    if converged && quiet {
                        self.preview = target;
                        self.velocity = Vec2::ZERO;
                        self.gesture = GestureState::Settling { syncs: 0 };
                        self.report(ViewportPhase::End, GestureSource::Wheel, false, out);
                    } else {
                        self.gesture = GestureState::WheelZooming {
                            target,
                            last_step_ms: now_ms,
                            last_input_ms,
                        };
                        if !same_viewport(before, self.preview) {
                            self.report(ViewportPhase::Update, GestureSource::Wheel, false, out);
                        }
                    }
                }
            }
            GestureState::Animating {
                from,
                to,
                start_ms,
                duration_ms,
                easing,
            } => {
                let t = if motion.reduced || duration_ms == 0 {
                    1.0
                } else {
                    (now_ms.saturating_sub(start_ms) as f64 / f64::from(duration_ms)).min(1.0)
                };
                if t >= 1.0 {
                    self.preview = to;
                    self.go_idle();
                } else {
                    self.preview = interpolate(from, to, f64::from(easing.sample(t as f32)));
                }
            }
            GestureState::Active { .. } => self.flush_update(out),
            GestureState::Idle | GestureState::Settling { .. } => {}
        }
        !same_viewport(before, self.preview)
    }

    /// Turning reduced motion on ends a coast or wheel zoom at once.
    pub fn set_reduced_motion(&mut self, on: bool, out: &mut Vec<ViewportChange>) {
        if !on {
            return;
        }
        match self.gesture {
            GestureState::Coasting { source, .. } => {
                self.velocity = Vec2::ZERO;
                self.gesture = GestureState::Settling { syncs: 0 };
                self.report(ViewportPhase::End, source, true, out);
            }
            GestureState::WheelZooming { target, .. } => {
                self.preview = target;
                self.velocity = Vec2::ZERO;
                self.gesture = GestureState::Settling { syncs: 0 };
                self.report(ViewportPhase::End, GestureSource::Wheel, false, out);
            }
            _ => {}
        }
    }

    fn move_to(&mut self, target: Viewport, motion: Motion, now_ms: u64) {
        match motion.transition {
            Some((duration_ms, easing))
                if !motion.reduced && duration_ms > 0 && !same_viewport(self.preview, target) =>
            {
                self.emitted.clear();
                self.velocity = Vec2::ZERO;
                self.pending_update = None;
                self.gesture = GestureState::Animating {
                    from: self.preview,
                    to: target,
                    start_ms: now_ms,
                    duration_ms,
                    easing,
                };
            }
            _ => {
                self.preview = target;
                self.go_idle();
            }
        }
    }

    /// Roc set `canvas-viewport` to `v`. While the host owns the preview, a
    /// commit echoing a reported preview only updates the committed value;
    /// any other commit is an app jump. Returns whether the preview moved.
    pub fn commit(
        &mut self,
        v: Viewport,
        policy: &Interaction,
        motion: Motion,
        frame: &ViewportFrame,
        now_ms: u64,
        out: &mut Vec<ViewportChange>,
    ) -> bool {
        let before = self.preview;
        let echo = self.emitted.iter().any(|e| same_viewport(*e, v));
        self.committed = v;
        let target = clamp_viewport(v, policy, frame);
        let clamped = !same_viewport(v, target);
        let mut reported_target = false;
        match self.gesture {
            GestureState::Active { .. } => {
                if !echo {
                    self.preview = target;
                    self.emitted.clear();
                    self.velocity = Vec2::ZERO;
                }
            }
            GestureState::Coasting { source, .. } => {
                if !echo {
                    self.preview = target;
                    self.velocity = Vec2::ZERO;
                    self.gesture = GestureState::Settling { syncs: 0 };
                    self.report(ViewportPhase::End, source, true, out);
                    reported_target = true;
                    self.go_idle();
                }
            }
            GestureState::WheelZooming { .. } => {
                if !echo {
                    self.preview = target;
                    self.velocity = Vec2::ZERO;
                    self.gesture = GestureState::Settling { syncs: 0 };
                    self.report(ViewportPhase::End, GestureSource::Wheel, false, out);
                    reported_target = true;
                    self.go_idle();
                }
            }
            GestureState::Idle | GestureState::Animating { .. } => {
                self.move_to(target, motion, now_ms);
            }
            GestureState::Settling { .. } => {
                if echo {
                    self.preview = target;
                    self.go_idle();
                } else {
                    self.move_to(target, motion, now_ms);
                }
            }
        }
        if clamped && !echo && !reported_target {
            self.committed = target;
            if !matches!(self.gesture, GestureState::Idle) {
                self.remember(target);
            }
            out.push(ViewportChange {
                phase: ViewportPhase::End,
                viewport: target,
                source: GestureSource::App,
                momentum: false,
            });
        }
        !same_viewport(before, self.preview)
    }

    /// A wire sync finished without changing `canvas-viewport`. Returns
    /// whether the preview moved.
    pub fn sync(
        &mut self,
        policy: &Interaction,
        motion: Motion,
        frame: &ViewportFrame,
        now_ms: u64,
    ) -> bool {
        let before = self.preview;
        if let GestureState::Settling { syncs } = self.gesture {
            if syncs + 1 >= RECONCILE_SYNCS {
                let target = clamp_viewport(self.committed, policy, frame);
                self.move_to(target, motion, now_ms);
            } else {
                self.gesture = GestureState::Settling { syncs: syncs + 1 };
            }
        }
        !same_viewport(before, self.preview)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> ViewportFrame {
        // World 0..100 x 0..100 drawn 1:1 into a 100x100 DIP box at the origin.
        ViewportFrame {
            rest_to_dip: Affine::IDENTITY,
            world: Rect::new(0.0, 0.0, 100.0, 100.0),
            content: Rect::new(0.0, 0.0, 100.0, 100.0),
        }
    }

    fn pan_zoom() -> Interaction {
        Interaction::parse("pan;zoom:0.5..4;bounds:clamp;inertia")
    }

    fn cont(phase: ViewportPhase, dx: f64, factor: f64) -> ViewportGesture {
        ViewportGesture::Continuous {
            phase,
            anchor: Point::new(50.0, 50.0),
            delta: Vec2::new(dx, 0.0),
            scale_factor: factor,
            source: GestureSource::Pointer,
            momentum: false,
        }
    }

    #[test]
    fn parses_interaction_tokens() {
        let p = Interaction::parse("pan; zoom:0.25..8 ;bounds:clamp;wheel:zoom;inertia;bogus");
        assert!(p.pan && p.clamp && p.inertia);
        assert_eq!((p.min_zoom, p.max_zoom), (0.25, 8.0));
        assert_eq!(p.wheel, WheelMode::Zoom);
        assert_eq!(Interaction::parse("none"), Interaction::NONE);
        assert!(!Interaction::parse("zoom:2..1").zooms());
    }

    #[test]
    fn zoom_keeps_the_anchor_fixed_and_clamps() {
        let f = frame();
        let v = apply_step(
            Viewport::REST,
            &f,
            Point::new(20.0, 30.0),
            Vec2::ZERO,
            2.0,
            2.0,
        );
        // The rest point (20, 30) stays at (20, 30): 20 * 2 + tx == 20.
        assert_eq!((v.tx, v.ty, v.scale_x, v.scale_y), (-20.0, -30.0, 2.0, 2.0));
        let c = clamp_viewport(Viewport::uniform(10.0, -500.0, 9.0), &pan_zoom(), &f);
        // Scale clamps to 4; the 400-wide world must cover 0..100.
        assert_eq!((c.scale_x, c.scale_y), (4.0, 4.0));
        assert_eq!((c.tx, c.ty), (0.0, -300.0));
    }

    #[test]
    fn drag_emits_begin_coalesced_updates_and_end() {
        let f = frame();
        let p = Interaction::parse("pan");
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        let m = Motion::default();
        s.gesture(cont(ViewportPhase::Begin, 0.0, 1.0), &p, m, &f, 0, &mut out);
        s.gesture(
            cont(ViewportPhase::Update, -5.0, 1.0),
            &p,
            m,
            &f,
            8,
            &mut out,
        );
        s.gesture(
            cont(ViewportPhase::Update, -5.0, 1.0),
            &p,
            m,
            &f,
            12,
            &mut out,
        );
        assert_eq!(out.len(), 1, "updates wait for the frame");
        assert!(!s.step(&p, m, &f, 16, &mut out));
        assert_eq!(out[1].phase, ViewportPhase::Update);
        assert_eq!(out[1].viewport.tx, -10.0);
        s.gesture(cont(ViewportPhase::End, 0.0, 1.0), &p, m, &f, 400, &mut out);
        assert_eq!(out[2].phase, ViewportPhase::End);
        assert_eq!(s.gesture, GestureState::Settling { syncs: 0 });
        // Roc echoes the end: the preview stays and the host goes idle.
        s.commit(out[2].viewport, &p, m, &f, 410, &mut out);
        assert_eq!(s.gesture, GestureState::Idle);
        assert_eq!(s.preview.tx, -10.0);
    }

    #[test]
    fn a_fling_coasts_decays_and_ends() {
        let f = frame();
        let p = Interaction::parse("pan;inertia");
        let m = Motion::default();
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        s.gesture(cont(ViewportPhase::Begin, 0.0, 1.0), &p, m, &f, 0, &mut out);
        for t in 1..=5 {
            s.gesture(
                cont(ViewportPhase::Update, 2.0, 1.0),
                &p,
                m,
                &f,
                t * 10,
                &mut out,
            );
        }
        s.gesture(cont(ViewportPhase::End, 0.0, 1.0), &p, m, &f, 55, &mut out);
        assert!(matches!(s.gesture, GestureState::Coasting { .. }));
        let start = s.preview.tx;
        let mut now = 55;
        while s.needs_step() {
            now += 16;
            s.step(&p, m, &f, now, &mut out);
            assert!(now < 10_000, "the coast settles");
        }
        let end = out.last().unwrap();
        assert_eq!(end.phase, ViewportPhase::End);
        assert!(end.momentum);
        // 0.2 DIP/ms * tau 180 ms travels about 36 DIPs.
        assert!(
            (s.preview.tx - start - 36.0).abs() < 1.0,
            "{}",
            s.preview.tx - start
        );
    }

    #[test]
    fn reduced_motion_disables_inertia_and_stops_a_coast() {
        let f = frame();
        let p = Interaction::parse("pan;inertia");
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        let m = Motion::default();
        s.gesture(cont(ViewportPhase::Begin, 0.0, 1.0), &p, m, &f, 0, &mut out);
        s.gesture(
            cont(ViewportPhase::Update, 5.0, 1.0),
            &p,
            m,
            &f,
            10,
            &mut out,
        );
        let reduced = Motion { reduced: true, ..m };
        s.gesture(
            cont(ViewportPhase::End, 0.0, 1.0),
            &p,
            reduced,
            &f,
            20,
            &mut out,
        );
        assert_eq!(s.gesture, GestureState::Settling { syncs: 0 });

        let mut s = ViewportState::default();
        s.gesture(cont(ViewportPhase::Begin, 0.0, 1.0), &p, m, &f, 0, &mut out);
        s.gesture(
            cont(ViewportPhase::Update, 5.0, 1.0),
            &p,
            m,
            &f,
            10,
            &mut out,
        );
        s.gesture(cont(ViewportPhase::End, 0.0, 1.0), &p, m, &f, 20, &mut out);
        assert!(matches!(s.gesture, GestureState::Coasting { .. }));
        s.set_reduced_motion(true, &mut out);
        assert_eq!(s.gesture, GestureState::Settling { syncs: 0 });
        assert_eq!(out.last().unwrap().phase, ViewportPhase::End);
    }

    #[test]
    fn an_unanswered_end_reconciles_after_two_syncs() {
        let f = frame();
        let p = Interaction::parse("pan");
        let m = Motion::default();
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        s.gesture(
            ViewportGesture::DiscretePan {
                delta: Vec2::new(10.0, 0.0),
                source: GestureSource::Keyboard,
            },
            &p,
            m,
            &f,
            0,
            &mut out,
        );
        assert_eq!(
            out.iter().map(|c| c.phase).collect::<Vec<_>>(),
            [ViewportPhase::Begin, ViewportPhase::End]
        );
        assert_eq!(s.preview.tx, 10.0);
        assert!(!s.sync(&p, m, &f, 1));
        assert!(s.sync(&p, m, &f, 2));
        assert_eq!(s.preview, Viewport::REST);
        assert_eq!(s.gesture, GestureState::Idle);
    }

    #[test]
    fn an_echo_mid_gesture_never_jumps_but_an_app_jump_does() {
        let f = frame();
        let p = Interaction::parse("pan");
        let m = Motion::default();
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        s.gesture(cont(ViewportPhase::Begin, 0.0, 1.0), &p, m, &f, 0, &mut out);
        s.gesture(
            cont(ViewportPhase::Update, 4.0, 1.0),
            &p,
            m,
            &f,
            16,
            &mut out,
        );
        let echoed = s.preview;
        s.gesture(
            cont(ViewportPhase::Update, 4.0, 1.0),
            &p,
            m,
            &f,
            32,
            &mut out,
        );
        assert!(!s.commit(echoed, &p, m, &f, 33, &mut out));
        assert_eq!(s.preview.tx, 8.0);
        let jump = Viewport::uniform(30.0, 0.0, 1.0);
        assert!(s.commit(jump, &p, m, &f, 34, &mut out));
        assert_eq!(s.preview, jump);
    }

    #[test]
    fn app_jumps_animate_in_log_space_when_a_transition_is_set() {
        let f = frame();
        let p = Interaction::parse("zoom:0.5..8");
        let m = Motion {
            transition: Some((100, Easing::Linear)),
            reduced: false,
        };
        let mut s = ViewportState::default();
        let mut out = Vec::new();
        let to = Viewport::uniform(0.0, 0.0, 4.0);
        assert!(!s.commit(to, &p, m, &f, 0, &mut out));
        assert!(s.needs_step());
        s.step(&p, m, &f, 50, &mut out);
        assert!(
            (s.preview.scale_x - 2.0).abs() < 1e-9 && (s.preview.scale_y - 2.0).abs() < 1e-9,
            "geometric midpoint"
        );
        s.step(&p, m, &f, 100, &mut out);
        assert_eq!(s.preview, to);
        assert_eq!(s.gesture, GestureState::Idle);
        assert!(out.is_empty(), "app jumps are not reported back");
    }

    #[test]
    fn clamped_app_commit_emits_reconciled_viewport_change() {
        let f = frame();
        let p = pan_zoom(); // zoom:0.5..4; bounds:clamp
        let m = Motion::default();
        let mut s = ViewportState::default();
        let mut out = Vec::new();

        // Commit out-of-bounds zoom + translation.
        let unclamped = Viewport::uniform(50.0, -500.0, 9.0);
        let expected = clamp_viewport(unclamped, &p, &f);
        assert!(!same_viewport(unclamped, expected));

        assert!(s.commit(unclamped, &p, m, &f, 10, &mut out));
        assert_eq!(s.preview, expected);
        assert_eq!(s.committed, expected);
        assert_eq!(out.len(), 1, "clamped commit must reconcile back to Roc");
        assert_eq!(out[0].phase, ViewportPhase::End);
        assert_eq!(out[0].source, GestureSource::App);
        assert!(!out[0].momentum);
        assert_eq!(out[0].viewport, expected);

        // Echoing the reconciled clamped viewport emits nothing further.
        out.clear();
        assert!(!s.commit(expected, &p, m, &f, 20, &mut out));
        assert!(out.is_empty(), "already-clamped echo must not re-emit");
    }
}
