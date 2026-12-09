//! Shell input normalization for the primitive scene: wheel and touchpad
//! deltas become whole-device-pixel DIP scrolls with no lost sub-notch
//! motion, `Shift` turns a vertical wheel into horizontal scrolling, mouse
//! messages promoted from pen and touch report their device, and two touch
//! contacts become one pinch-and-pan gesture.

use host_scene::{PointerKind, ViewportPhase};

/// One wheel notch (`WHEEL_DELTA`).
pub(crate) const WHEEL_DELTA: f64 = 120.0;

/// DIPs scrolled per notch, matching the Fluent list and scroll viewer.
pub(crate) const DIPS_PER_NOTCH: f64 = 48.0;

/// Which scroll axis a wheel message drives.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WheelAxis {
    X,
    Y,
}

/// Map a raw wheel message to the axis it scrolls and a signed amount in
/// 120ths along that axis (positive scrolls right or down).
///
/// `WM_MOUSEWHEEL` reports away-from-the-user as positive, which scrolls
/// up; `WM_MOUSEHWHEEL` reports tilting right as positive, which scrolls
/// right. `Shift` with a vertical wheel scrolls horizontally.
pub(crate) fn wheel_axis(horizontal: bool, delta: i16, shift: bool) -> (WheelAxis, i32) {
    let delta = i32::from(delta);
    if horizontal {
        (WheelAxis::X, delta)
    } else if shift {
        (WheelAxis::X, -delta)
    } else {
        (WheelAxis::Y, -delta)
    }
}

/// Accumulates high-resolution wheel and precision-touchpad deltas per axis.
///
/// Scrolls are emitted in whole device pixels so text stays on the pixel
/// grid, and the fractional remainder carries to the next message, so many
/// small deltas add up to exactly the same distance as one large one.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct WheelAccumulator {
    x: AxisRun,
    y: AxisRun,
}

/// One axis's run of same-direction motion: exact integer 120ths so long
/// runs never drift, and the device pixels already emitted for them.
#[derive(Clone, Copy, Debug, Default)]
struct AxisRun {
    units: i64,
    emitted_px: i64,
    scale_bits: u32,
}

impl WheelAccumulator {
    /// Add `amount` (120ths, positive right/down) at DPI `scale` and return
    /// the DIPs to scroll now (a whole number of device pixels).
    pub(crate) fn push(&mut self, axis: WheelAxis, amount: i32, scale: f32) -> f32 {
        let scale = scale.max(0.25);
        let run = match axis {
            WheelAxis::X => &mut self.x,
            WheelAxis::Y => &mut self.y,
        };
        let amount = i64::from(amount);
        // Reversing direction or changing DPI starts a new run, dropping the
        // remainder of the old one.
        if run.scale_bits != scale.to_bits() || run.units.signum() * amount.signum() < 0 {
            *run = AxisRun {
                scale_bits: scale.to_bits(),
                ..AxisRun::default()
            };
        }
        run.units += amount;
        let px_per_unit = DIPS_PER_NOTCH * f64::from(scale) / WHEEL_DELTA;
        // `units` is exact; the epsilon absorbs rounding in the product.
        let target = run.units as f64 * px_per_unit;
        let target_px = (target + target.signum() * 1e-9).trunc() as i64;
        let step_px = target_px - run.emitted_px;
        run.emitted_px = target_px;
        (step_px as f64 / f64::from(scale)) as f32
    }

    /// Forget any partial scroll (focus or capture moved elsewhere).
    pub(crate) fn reset(&mut self) {
        *self = Self::default();
    }
}

/// `GetMessageExtraInfo` signature of mouse messages promoted from pen or
/// touch input (`MI_WP_SIGNATURE`), under `SIGNATURE_MASK`.
const MI_WP_SIGNATURE: usize = 0xFF51_5700;
const SIGNATURE_MASK: usize = 0xFFFF_FF00;
/// Set in a promoted message's extra info when the source was touch.
const TOUCH_FLAG: usize = 0x80;

/// The device behind a mouse message, from its `GetMessageExtraInfo`.
///
/// Windows promotes unhandled pen and touch pointer messages to mouse
/// messages and marks them; anything unmarked came from a mouse.
pub(crate) const fn promoted_pointer_kind(extra_info: isize) -> PointerKind {
    let extra = extra_info as usize;
    if extra & SIGNATURE_MASK != MI_WP_SIGNATURE {
        PointerKind::Mouse
    } else if extra & TOUCH_FLAG != 0 {
        PointerKind::Touch
    } else {
        PointerKind::Pen
    }
}

/// Contacts closer than this (DIPs) give no usable pinch ratio.
pub(crate) const MIN_PINCH_SPAN_DIP: f64 = 1.0;

/// One normalized step of a two-contact touch gesture: zoom by
/// `scale_factor` about `anchor`, then pan by `delta` (DIPs), as
/// `ViewportGesture::Continuous` applies it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct PinchStep {
    pub(crate) phase: ViewportPhase,
    pub(crate) anchor: (f64, f64),
    pub(crate) delta: (f64, f64),
    pub(crate) scale_factor: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Pinch {
    centroid: (f64, f64),
    span: f64,
}

/// Tracks up to two touch contacts and turns their motion into a pinch.
///
/// The pinch begins when a second contact lands on a canvas, and each move
/// then zooms about the previous centroid by the ratio of the contacts'
/// distances and pans by the centroid's motion, so the content under the
/// fingers stays under them. Lifting either contact ends it; a third
/// contact is ignored. Once a pinch began the tracker owns touch input
/// until every contact has lifted, so a remaining finger does not turn
/// into a mouse drag.
#[derive(Clone, Debug, Default)]
pub(crate) struct TouchTracker {
    contacts: Vec<(u32, (f64, f64))>,
    pinch: Option<Pinch>,
    owned: bool,
}

impl TouchTracker {
    /// Contact `id` landed at `at` (DIPs); `on_canvas` says whether a
    /// pinchable canvas is under it. Returns `Begin` when it is the second
    /// contact and lands on a canvas.
    pub(crate) fn down(&mut self, id: u32, at: (f64, f64), on_canvas: bool) -> Option<PinchStep> {
        if self.contacts.len() >= 2 || self.contacts.iter().any(|&(c, _)| c == id) {
            return None;
        }
        self.contacts.push((id, at));
        if self.contacts.len() < 2 || !on_canvas || self.pinch.is_some() {
            return None;
        }
        let (centroid, span) = self.geometry();
        if span < MIN_PINCH_SPAN_DIP {
            return None;
        }
        self.pinch = Some(Pinch { centroid, span });
        self.owned = true;
        Some(PinchStep {
            phase: ViewportPhase::Begin,
            anchor: centroid,
            delta: (0.0, 0.0),
            scale_factor: 1.0,
        })
    }

    /// Tracked contacts moved. Returns an `Update` while pinching and the
    /// contacts' centroid or distance changed.
    pub(crate) fn update(&mut self, moved: &[(u32, (f64, f64))]) -> Option<PinchStep> {
        for &(id, at) in moved {
            if let Some(contact) = self.contacts.iter_mut().find(|(c, _)| *c == id) {
                contact.1 = at;
            }
        }
        let (centroid, span) = self.geometry();
        let pinch = self.pinch.as_mut()?;
        // A collapsed span keeps the last usable distance.
        let scale_factor = if span >= MIN_PINCH_SPAN_DIP {
            span / pinch.span
        } else {
            1.0
        };
        let delta = (centroid.0 - pinch.centroid.0, centroid.1 - pinch.centroid.1);
        if delta == (0.0, 0.0) && scale_factor == 1.0 {
            return None;
        }
        let anchor = pinch.centroid;
        pinch.centroid = centroid;
        if span >= MIN_PINCH_SPAN_DIP {
            pinch.span = span;
        }
        Some(PinchStep {
            phase: ViewportPhase::Update,
            anchor,
            delta,
            scale_factor,
        })
    }

    /// Contact `id` lifted. Returns `End` if it was part of a pinch.
    pub(crate) fn up(&mut self, id: u32) -> Option<PinchStep> {
        let before = self.contacts.len();
        self.contacts.retain(|&(c, _)| c != id);
        let removed = self.contacts.len() != before;
        if self.contacts.is_empty() {
            self.owned = false;
        }
        let pinch = if removed {
            self.pinch.take()?
        } else {
            return None;
        };
        Some(PinchStep {
            phase: ViewportPhase::End,
            anchor: pinch.centroid,
            delta: (0.0, 0.0),
            scale_factor: 1.0,
        })
    }

    /// Touch capture was lost: forget every contact. Returns `Cancel` if a
    /// pinch was running.
    pub(crate) fn cancel(&mut self) -> Option<PinchStep> {
        self.contacts.clear();
        self.owned = false;
        let pinch = self.pinch.take()?;
        Some(PinchStep {
            phase: ViewportPhase::Cancel,
            anchor: pinch.centroid,
            delta: (0.0, 0.0),
            scale_factor: 1.0,
        })
    }

    /// Whether touch input belongs to a pinch (running, or ended with
    /// contacts still down) rather than to mouse promotion.
    pub(crate) const fn owns_input(&self) -> bool {
        self.owned
    }

    /// Centroid and distance of the first two contacts.
    fn geometry(&self) -> ((f64, f64), f64) {
        match self.contacts.as_slice() {
            [(_, a), (_, b), ..] => (
                ((a.0 + b.0) * 0.5, (a.1 + b.1) * 0.5),
                (b.0 - a.0).hypot(b.1 - a.1),
            ),
            [(_, a)] => (*a, 0.0),
            [] => ((0.0, 0.0), 0.0),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whole_notches_scroll_forty_eight_dips() {
        let mut wheel = WheelAccumulator::default();
        let (axis, amount) = wheel_axis(false, -120, false);
        assert_eq!((axis, amount), (WheelAxis::Y, 120));
        assert_eq!(wheel.push(axis, amount, 1.0), 48.0);
        let (axis, amount) = wheel_axis(false, 120, false);
        assert_eq!(wheel.push(axis, amount, 1.5), -48.0);
    }

    #[test]
    fn sub_notch_deltas_add_up_without_loss() {
        // Compare in device pixels: the DIP steps are whole pixels / 1.25.
        let px = |dip: f32| (dip * 1.25).round() as i32;
        let mut fine = WheelAccumulator::default();
        let total: i32 = (0..40).map(|_| px(fine.push(WheelAxis::Y, 3, 1.25))).sum();
        let mut coarse = WheelAccumulator::default();
        assert_eq!(total, px(coarse.push(WheelAxis::Y, 120, 1.25)));
        assert_eq!(total, 60);
        // Every emitted step is a whole number of device pixels.
        let mut wheel = WheelAccumulator::default();
        for _ in 0..10 {
            let dip = wheel.push(WheelAxis::Y, 7, 1.5);
            assert_eq!((dip * 1.5).fract(), 0.0);
        }
    }

    #[test]
    fn shift_and_tilt_scroll_horizontally_and_reversal_drops_remainder() {
        assert_eq!(wheel_axis(false, -120, true), (WheelAxis::X, 120));
        assert_eq!(wheel_axis(true, 120, false), (WheelAxis::X, 120));
        let mut wheel = WheelAccumulator::default();
        assert_eq!(wheel.push(WheelAxis::X, 2, 1.0), 0.0);
        assert_eq!(wheel.push(WheelAxis::X, -2, 1.0), 0.0);
        // The +0.8 px remainder was dropped, so -0.8 px is still pending.
        assert_eq!(wheel.push(WheelAxis::X, -1, 1.0), -1.0);
        wheel.reset();
        assert_eq!(wheel.push(WheelAxis::X, 1, 1.0), 0.0);
    }

    #[test]
    fn promoted_mouse_messages_report_pen_and_touch() {
        assert_eq!(promoted_pointer_kind(0), PointerKind::Mouse);
        assert_eq!(
            promoted_pointer_kind(0xFF51_5700_u32 as i32 as isize),
            PointerKind::Pen
        );
        assert_eq!(
            promoted_pointer_kind(0xFF51_5780_u32 as i32 as isize),
            PointerKind::Touch
        );
        assert_eq!(
            promoted_pointer_kind(0xFF51_5880_u32 as i32 as isize),
            PointerKind::Mouse
        );
    }

    /// Apply steps the way `apply_step` does: zoom about the anchor, then
    /// pan, and return where `point` ends up.
    fn follow(point: (f64, f64), steps: &[PinchStep]) -> (f64, f64) {
        steps.iter().fold(point, |p, s| {
            (
                s.anchor.0 + (p.0 - s.anchor.0) * s.scale_factor + s.delta.0,
                s.anchor.1 + (p.1 - s.anchor.1) * s.scale_factor + s.delta.1,
            )
        })
    }

    #[test]
    fn second_contact_on_a_canvas_begins_a_pinch_that_keeps_content_under_the_fingers() {
        let mut touch = TouchTracker::default();
        assert_eq!(touch.down(7, (100.0, 100.0), true), None);
        assert!(!touch.owns_input());
        let begin = touch.down(9, (140.0, 100.0), true).unwrap();
        assert_eq!(begin.phase, ViewportPhase::Begin);
        assert_eq!(begin.anchor, (120.0, 100.0));
        assert!(touch.owns_input());
        // A third finger is ignored.
        assert_eq!(touch.down(11, (0.0, 0.0), true), None);
        assert_eq!(touch.update(&[(11, (5.0, 5.0))]), None);

        // Spread to twice the distance while moving the centroid right.
        let mut steps = Vec::new();
        steps.extend(touch.update(&[(7, (90.0, 100.0))]));
        steps.extend(touch.update(&[(9, (170.0, 110.0))]));
        assert!(steps.iter().all(|s| s.phase == ViewportPhase::Update));
        // The content under the first centroid is under the last one, and
        // the zoom is the ratio of the spans.
        let moved = follow((120.0, 100.0), &steps);
        assert!((moved.0 - 130.0).abs() < 1e-9 && (moved.1 - 105.0).abs() < 1e-9);
        let zoom: f64 = steps.iter().map(|s| s.scale_factor).product();
        assert!((zoom - 80.0_f64.hypot(10.0) / 40.0).abs() < 1e-12);
        // Moving both contacts in one frame is one step.
        let both = touch
            .update(&[(7, (80.0, 100.0)), (9, (180.0, 110.0))])
            .unwrap();
        assert_eq!(both.anchor, (130.0, 105.0));
        assert_eq!(both.delta, (0.0, 0.0));
        assert!((both.scale_factor - 100.0_f64.hypot(10.0) / 80.0_f64.hypot(10.0)).abs() < 1e-12);
        // No motion, no step.
        assert_eq!(touch.update(&[(9, (180.0, 110.0))]), None);

        let end = touch.up(7).unwrap();
        assert_eq!(end.phase, ViewportPhase::End);
        assert_eq!(end.anchor, (130.0, 105.0));
        // The remaining finger stays owned, without steps, until it lifts.
        assert!(touch.owns_input());
        assert_eq!(touch.update(&[(9, (200.0, 110.0))]), None);
        assert_eq!(touch.up(9), None);
        assert!(!touch.owns_input());
    }

    #[test]
    fn contacts_off_canvas_or_on_top_of_each_other_never_pinch() {
        let mut touch = TouchTracker::default();
        touch.down(1, (10.0, 10.0), true);
        assert_eq!(touch.down(2, (60.0, 10.0), false), None);
        assert_eq!(touch.update(&[(2, (90.0, 10.0))]), None);
        assert!(!touch.owns_input());
        assert_eq!(touch.up(2), None);
        assert_eq!(touch.down(3, (10.5, 10.0), true), None);
        assert_eq!(touch.up(1), None);
        assert_eq!(touch.up(3), None);
        // Unknown contacts lifting change nothing.
        assert_eq!(touch.up(42), None);
    }

    #[test]
    fn capture_loss_cancels_a_running_pinch() {
        let mut touch = TouchTracker::default();
        touch.down(1, (0.0, 0.0), true);
        touch.down(2, (10.0, 0.0), true);
        // A collapsed span pans without a bogus zoom.
        let step = touch.update(&[(1, (10.0, 0.5))]).unwrap();
        assert_eq!(step.scale_factor, 1.0);
        let cancel = touch.cancel().unwrap();
        assert_eq!(cancel.phase, ViewportPhase::Cancel);
        assert!(!touch.owns_input());
        assert_eq!(touch.cancel(), None);
        assert_eq!(touch.update(&[(2, (20.0, 0.0))]), None);
    }
}
