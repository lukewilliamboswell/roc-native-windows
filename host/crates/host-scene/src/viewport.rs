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

/// Previews remembered for echo detection while the host owns the preview.
const EMITTED_CAP: usize = 64;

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

/// `canvas-interaction` policy: `none`, or `;`-separated `pan`,
/// `bounds:clamp|unbounded`, `zoom:<min>..<max>`, `wheel:scroll|zoom|ctrl-zoom`
/// and `inertia`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Interaction {
    pub pan: bool,
    pub clamp: bool,
    pub min_zoom: f64,
    pub max_zoom: f64,
    pub wheel: WheelMode,
    pub inertia: bool,
}

impl Interaction {
    /// No interaction (the default).
    pub const NONE: Self = Self {
        pan: false,
        clamp: false,
        min_zoom: 1.0,
        max_zoom: 1.0,
        wheel: WheelMode::CtrlZoom,
        inertia: false,
    };

    /// Parse the attribute; unknown or malformed tokens are ignored.
    #[must_use]
    pub fn parse(value: &str) -> Self {
        let mut out = Self::NONE;
        for token in value.split(';').map(str::trim) {
            match token {
                "pan" => out.pan = true,
                "inertia" => out.inertia = true,
                "bounds:clamp" => out.clamp = true,
                "bounds:unbounded" => out.clamp = false,
                "wheel:scroll" => out.wheel = WheelMode::Scroll,
                "wheel:zoom" => out.wheel = WheelMode::Zoom,
                "wheel:ctrl-zoom" => out.wheel = WheelMode::CtrlZoom,
                _ => {
                    if let Some(range) = token.strip_prefix("zoom:")
                        && let Some((lo, hi)) = range.split_once("..")
                        && let (Ok(lo), Ok(hi)) =
                            (lo.trim().parse::<f64>(), hi.trim().parse::<f64>())
                        && lo.is_finite()
                        && hi.is_finite()
                        && lo > 0.0
                        && hi >= lo
                    {
                        out.min_zoom = lo;
                        out.max_zoom = hi;
                    }
                }
            }
        }
        out
    }

    /// Whether any gesture can change the viewport.
    #[must_use]
    pub fn interactive(&self) -> bool {
        self.pan || self.zooms()
    }

    /// Whether zoom gestures apply.
    #[must_use]
    pub fn zooms(&self) -> bool {
        self.max_zoom > self.min_zoom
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
    fn dip_to_rest(&self) -> Affine {
        let det = self.rest_to_dip.determinant();
        if det.abs() > 1e-24 && det.is_finite() {
            self.rest_to_dip.inverse()
        } else {
            Affine::IDENTITY
        }
    }

    /// A DIP displacement in rest-view units.
    fn rest_delta(&self, delta: Vec2) -> Vec2 {
        let [a, b, c, d, _, _] = self.dip_to_rest().as_coeffs();
        Vec2::new(a * delta.x + c * delta.y, b * delta.x + d * delta.y)
    }

    /// The content box in rest-view units.
    fn visible_rest(&self) -> Rect {
        self.dip_to_rest().transform_rect_bbox(self.content)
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
        matches!(self, Self::Active { .. } | Self::Coasting { .. })
    }

    /// Whether the preview is in motion: a live gesture or an animation.
    /// Raster caches composite approximately only while it is.
    #[must_use]
    pub const fn is_moving(&self) -> bool {
        matches!(
            self,
            Self::Active { .. } | Self::Coasting { .. } | Self::Animating { .. }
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

/// Clamp `v` to the zoom range and, with `bounds:clamp`, keep the world
/// covering the content box (or inside it when smaller).
#[must_use]
pub fn clamp_viewport(v: Viewport, policy: &Interaction, frame: &ViewportFrame) -> Viewport {
    let scale = if policy.zooms() {
        v.scale.clamp(policy.min_zoom, policy.max_zoom)
    } else {
        v.scale
    };
    let mut out = Viewport { scale, ..v };
    if policy.clamp {
        let visible = frame.visible_rest();
        let w = frame.world;
        let clamp_axis = |t: f64, v0: f64, v1: f64, w0: f64, w1: f64| {
            let a = v0 - w0 * scale;
            let b = v1 - w1 * scale;
            t.clamp(a.min(b), a.max(b))
        };
        out.tx = clamp_axis(v.tx, visible.x0, visible.x1, w.x0, w.x1);
        out.ty = clamp_axis(v.ty, visible.y0, visible.y1, w.y0, w.y1);
    }
    out
}

/// `v` zoomed by `factor` about the DIP point `anchor`, then panned by
/// `delta` DIPs.
#[must_use]
pub fn apply_step(
    v: Viewport,
    frame: &ViewportFrame,
    anchor: Point,
    delta: Vec2,
    factor: f64,
) -> Viewport {
    let factor = if factor.is_finite() && factor > 0.0 {
        factor
    } else {
        1.0
    };
    // A rest-view point `r` is drawn where `p * s + t == r`; keep the point
    // under `anchor` fixed: `t' = r - (r - t) * factor`.
    let r = frame.dip_to_rest() * anchor;
    let mut tx = r.x - (r.x - v.tx) * factor;
    let mut ty = r.y - (r.y - v.ty) * factor;
    let d = frame.rest_delta(delta);
    tx += d.x;
    ty += d.y;
    Viewport {
        tx,
        ty,
        scale: v.scale * factor,
    }
}

/// Whether `a` and `b` are the same viewport after a text round trip.
#[must_use]
pub fn same_viewport(a: Viewport, b: Viewport) -> bool {
    let close = |x: f64, y: f64| (x - y).abs() <= 1e-6 * x.abs().max(y.abs()).max(1.0);
    close(a.tx, b.tx) && close(a.ty, b.ty) && close(a.scale, b.scale)
}

/// Interpolate `from -> to` at eased progress `t`: pan linearly, scale in
/// log space.
#[must_use]
pub fn interpolate(from: Viewport, to: Viewport, t: f64) -> Viewport {
    let lerp = |a: f64, b: f64| a + (b - a) * t;
    Viewport {
        tx: lerp(from.tx, to.tx),
        ty: lerp(from.ty, to.ty),
        scale: lerp(from.scale.ln(), to.scale.ln()).exp(),
    }
}

impl ViewportState {
    /// Previews reported since the host took the preview.
    #[must_use]
    pub fn emitted(&self) -> &[Viewport] {
        &self.emitted
    }

    /// Whether `step` must run again (coast, animation or a pending update).
    #[must_use]
    pub fn needs_step(&self) -> bool {
        self.pending_update.is_some()
            || matches!(
                self.gesture,
                GestureState::Coasting { .. } | GestureState::Animating { .. }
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
        self.preview = clamp_viewport(self.preview, policy, frame);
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
                    let delta = if policy.pan { delta } else { Vec2::ZERO };
                    let factor = if policy.zooms() { scale_factor } else { 1.0 };
                    let moved = clamp_viewport(
                        apply_step(self.preview, frame, anchor, delta, factor),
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
                self.discrete(
                    |v| apply_step(v, frame, anchor, Vec2::ZERO, factor),
                    source,
                    policy,
                    frame,
                    now_ms,
                    out,
                );
            }
            ViewportGesture::DiscretePan { delta, source } => {
                if !policy.pan {
                    return false;
                }
                self.discrete(
                    |v| apply_step(v, frame, frame.content.center(), delta, 1.0),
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
                        scale: origin.scale,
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

    /// Turning reduced motion on ends a coast at once.
    pub fn set_reduced_motion(&mut self, on: bool, out: &mut Vec<ViewportChange>) {
        if on && let GestureState::Coasting { source, .. } = self.gesture {
            self.velocity = Vec2::ZERO;
            self.gesture = GestureState::Settling { syncs: 0 };
            self.report(ViewportPhase::End, source, true, out);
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
        let v = apply_step(Viewport::REST, &f, Point::new(20.0, 30.0), Vec2::ZERO, 2.0);
        // The rest point (20, 30) stays at (20, 30): 20 * 2 + tx == 20.
        assert_eq!((v.tx, v.ty, v.scale), (-20.0, -30.0, 2.0));
        let c = clamp_viewport(
            Viewport {
                tx: 10.0,
                ty: -500.0,
                scale: 9.0,
            },
            &pan_zoom(),
            &f,
        );
        // Scale clamps to 4; the 400-wide world must cover 0..100.
        assert_eq!(c.scale, 4.0);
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
        let jump = Viewport {
            tx: 30.0,
            ty: 0.0,
            scale: 1.0,
        };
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
        let to = Viewport {
            tx: 0.0,
            ty: 0.0,
            scale: 4.0,
        };
        assert!(!s.commit(to, &p, m, &f, 0, &mut out));
        assert!(s.needs_step());
        s.step(&p, m, &f, 50, &mut out);
        assert!((s.preview.scale - 2.0).abs() < 1e-9, "geometric midpoint");
        s.step(&p, m, &f, 100, &mut out);
        assert_eq!(s.preview, to);
        assert_eq!(s.gesture, GestureState::Idle);
        assert!(out.is_empty(), "app jumps are not reported back");
    }
}
