//! Property transition engine with easing curves and deterministic time stepping.

use peniko::Color;

use crate::types::{EdgeWidths, Transform2D};

/// Animatable properties supported by the `transition` wire attribute.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum TransitionProp {
    Fill,
    BorderColor,
    Color,
    Opacity,
    Scale,
    Radius,
    BorderWidth,
    /// The decomposed node `transform` (translate, rotate, scale).
    Transform,
    /// A `prim-canvas` app jump: pan linearly, zoom in log space
    /// ([`crate::viewport`]); never an active property animation.
    Viewport,
}

impl TransitionProp {
    /// Parse a wire property name.
    #[must_use]
    pub fn parse(name: &str) -> Option<Self> {
        match name.trim() {
            "fill" => Some(Self::Fill),
            "border-color" => Some(Self::BorderColor),
            "color" => Some(Self::Color),
            "opacity" => Some(Self::Opacity),
            "scale" => Some(Self::Scale),
            "radius" => Some(Self::Radius),
            "border-width" => Some(Self::BorderWidth),
            "transform" => Some(Self::Transform),
            "viewport" => Some(Self::Viewport),
            _ => None,
        }
    }
}

/// Easing curve for property transitions.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum Easing {
    Linear,
    Ease,
    EaseIn,
    #[default]
    EaseOut,
    EaseInOut,
}

impl Easing {
    /// Parse an easing curve name from a transition spec.
    #[must_use]
    pub fn parse(name: &str) -> Option<Self> {
        match name.trim() {
            "linear" => Some(Self::Linear),
            "ease" => Some(Self::Ease),
            "ease-in" => Some(Self::EaseIn),
            "ease-out" => Some(Self::EaseOut),
            "ease-in-out" => Some(Self::EaseInOut),
            _ => None,
        }
    }

    /// Evaluate the easing curve for `t` in `0.0..=1.0`.
    #[must_use]
    pub fn sample(self, t: f32) -> f32 {
        let t = t.clamp(0.0, 1.0);
        match self {
            Self::Linear => t,
            Self::Ease => cubic_bezier_y(0.25, 0.1, 0.25, 1.0, t),
            Self::EaseIn => t * t * t,
            Self::EaseOut => {
                let inv = 1.0 - t;
                1.0 - inv * inv * inv
            }
            Self::EaseInOut => {
                if t < 0.5 {
                    4.0 * t * t * t
                } else {
                    let f = -2.0 * t + 2.0;
                    1.0 - (f * f * f) * 0.5
                }
            }
        }
    }
}

/// Evaluate cubic-bezier Y for CSS `ease` using Newton-Raphson on X(u) = t.
fn cubic_bezier_y(x1: f32, y1: f32, x2: f32, y2: f32, t: f32) -> f32 {
    let mut u = t;
    for _ in 0..6 {
        let x = sample_cubic(x1, x2, u) - t;
        let dx = sample_cubic_deriv(x1, x2, u);
        if dx.abs() < 1e-6 {
            break;
        }
        u = (u - x / dx).clamp(0.0, 1.0);
    }
    sample_cubic(y1, y2, u).clamp(0.0, 1.0)
}

fn sample_cubic(p1: f32, p2: f32, u: f32) -> f32 {
    let inv = 1.0 - u;
    3.0 * inv * inv * u * p1 + 3.0 * inv * u * u * p2 + u * u * u
}

fn sample_cubic_deriv(p1: f32, p2: f32, u: f32) -> f32 {
    let inv = 1.0 - u;
    3.0 * inv * inv * p1 + 6.0 * inv * u * (p2 - p1) + 3.0 * u * u * (1.0 - p2)
}

/// Parsed transition specification for one property
/// (`<prop>:<ms>:<ease>[:loop]`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TransitionSpec {
    pub prop: TransitionProp,
    pub duration_ms: u32,
    pub easing: Easing,
    /// Repeat forever (`:loop`, `transform` only): the node moves from the
    /// identity transform to its `transform` and starts again, which spins
    /// a `rotate(360)` seamlessly.
    pub looping: bool,
}

/// Interpolatable property value.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum AnimValue {
    Color(Color),
    Scalar(f32),
    Edges(EdgeWidths),
    Transform(Transform2D),
}

impl AnimValue {
    /// Linearly interpolate between `self` and `target` at factor `t` in `0.0..=1.0`.
    #[must_use]
    pub fn lerp(self, target: Self, t: f32) -> Self {
        match (self, target) {
            (Self::Color(a), Self::Color(b)) => Self::Color(lerp_color(a, b, t)),
            (Self::Scalar(a), Self::Scalar(b)) => Self::Scalar(a + (b - a) * t),
            (Self::Edges(a), Self::Edges(b)) => Self::Edges(a.lerp(b, t)),
            (Self::Transform(a), Self::Transform(b)) => Self::Transform(a.lerp(b, t)),
            (_, dst) => dst,
        }
    }
}

/// Linearly interpolate two sRGBA `peniko::Color` values component-wise.
#[must_use]
pub fn lerp_color(a: Color, b: Color, t: f32) -> Color {
    let t = t.clamp(0.0, 1.0);
    let ac = a.components;
    let bc = b.components;
    Color::new([
        ac[0] + (bc[0] - ac[0]) * t,
        ac[1] + (bc[1] - ac[1]) * t,
        ac[2] + (bc[2] - ac[2]) * t,
        ac[3] + (bc[3] - ac[3]) * t,
    ])
}

/// An in-flight transition for a single property on a single node.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ActiveTransition {
    pub prop: TransitionProp,
    pub from: AnimValue,
    pub to: AnimValue,
    pub current: AnimValue,
    pub start_ms: u64,
    pub duration_ms: u32,
    pub easing: Easing,
    pub looping: bool,
}

impl ActiveTransition {
    /// Advance this transition to `now_ms`. Returns `true` if finished.
    /// A looping transition never finishes: it wraps back to `from`.
    pub fn advance(&mut self, now_ms: u64) -> bool {
        if self.looping && self.duration_ms > 0 {
            let dur = u64::from(self.duration_ms);
            let elapsed = now_ms.saturating_sub(self.start_ms);
            // Keep the phase on the original timeline so frames never drift.
            self.start_ms += elapsed / dur * dur;
            let raw_t = (now_ms.saturating_sub(self.start_ms) as f32) / (dur as f32);
            self.current = self.from.lerp(self.to, self.easing.sample(raw_t));
            return false;
        }
        if self.duration_ms == 0 || now_ms <= self.start_ms {
            if self.duration_ms == 0 {
                self.current = self.to;
                return true;
            }
            self.current = self.from;
            return false;
        }
        let elapsed = now_ms.saturating_sub(self.start_ms);
        let dur = u64::from(self.duration_ms);
        if elapsed >= dur {
            self.current = self.to;
            true
        } else {
            let raw_t = (elapsed as f32) / (dur as f32);
            let eased = self.easing.sample(raw_t);
            self.current = self.from.lerp(self.to, eased);
            false
        }
    }
}

/// Per-node transition configuration and active animations.
#[derive(Clone, Debug, Default)]
pub struct NodeTransitions {
    pub specs: Vec<TransitionSpec>,
    pub active: Vec<ActiveTransition>,
}

impl NodeTransitions {
    /// Look up the transition spec for `prop`.
    #[must_use]
    pub fn spec_for(&self, prop: TransitionProp) -> Option<TransitionSpec> {
        self.specs.iter().copied().find(|s| s.prop == prop)
    }

    /// Start or retarget a transition for `prop` from its current effective value
    /// to `target` at timestamp `now_ms`. Returns `true` if an animation started.
    pub fn start_or_retarget(
        &mut self,
        prop: TransitionProp,
        current_value: AnimValue,
        target: AnimValue,
        now_ms: u64,
    ) -> bool {
        let Some(spec) = self.spec_for(prop) else {
            self.active.retain(|a| a.prop != prop);
            return false;
        };
        if spec.duration_ms == 0 || current_value == target {
            self.active.retain(|a| a.prop != prop);
            return false;
        }
        if let Some(existing) = self.active.iter_mut().find(|a| a.prop == prop) {
            existing.from = if spec.looping {
                current_value
            } else {
                existing.current
            };
            existing.to = target;
            existing.start_ms = now_ms;
            existing.duration_ms = spec.duration_ms;
            existing.easing = spec.easing;
            existing.looping = spec.looping;
        } else {
            self.active.push(ActiveTransition {
                prop,
                from: current_value,
                to: target,
                current: current_value,
                start_ms: now_ms,
                duration_ms: spec.duration_ms,
                easing: spec.easing,
                looping: spec.looping,
            });
        }
        true
    }

    /// Replace the transition specs, cancelling animations whose spec was
    /// removed or whose looping changed (a loop must not outlive `:loop`).
    pub fn set_specs(&mut self, specs: Vec<TransitionSpec>) {
        self.active.retain(|anim| {
            specs
                .iter()
                .any(|s| s.prop == anim.prop && s.looping == anim.looping)
        });
        self.specs = specs;
    }

    /// Return the currently interpolated value for `prop`, if an animation is active.
    #[must_use]
    pub fn current_value(&self, prop: TransitionProp) -> Option<AnimValue> {
        self.active
            .iter()
            .find(|a| a.prop == prop)
            .map(|a| a.current)
    }

    /// Step all active transitions to `now_ms`.
    /// Returns `(changed, still_active)`.
    pub fn step(&mut self, now_ms: u64) -> (bool, bool) {
        if self.active.is_empty() {
            return (false, false);
        }
        let mut changed = false;
        self.active.retain_mut(|anim| {
            let prev = anim.current;
            let done = anim.advance(now_ms);
            if anim.current != prev || done {
                changed = true;
            }
            !done
        });
        (changed, !self.active.is_empty())
    }

    /// True if any transition is currently in flight.
    #[must_use]
    pub fn has_active(&self) -> bool {
        !self.active.is_empty()
    }
}
