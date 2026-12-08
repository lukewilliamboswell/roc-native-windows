//! Shell input normalization for the primitive scene: wheel and touchpad
//! deltas become whole-device-pixel DIP scrolls with no lost sub-notch
//! motion, and `Shift` turns a vertical wheel into horizontal scrolling.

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
}
