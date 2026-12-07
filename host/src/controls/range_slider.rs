//! Native Fluent 2 dual-handle range slider (`Ui.range_slider`) with optional
//! inline distribution histogram preview directly above the track.
//!
//! Renders as a plain unlayered child window (`RocRangeSlider`) that paints any
//! baked `ShaderBackdrop` or `ShaderSurface` directly via `ground::backdrop_under`,
//! keeping 100% solid Win32 hit-testing without `WS_EX_LAYERED`.

use crate::Result;

/// Validated integer bounds and step increment for a dual-handle range slider.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct RangeSpec {
    pub(crate) min: i32,
    pub(crate) max: i32,
    pub(crate) step: i32,
}

impl Default for RangeSpec {
    fn default() -> Self {
        Self {
            min: 0,
            max: 100,
            step: 1,
        }
    }
}

impl RangeSpec {
    pub(crate) fn new(min: i32, max: i32, step: i32) -> Result<Self> {
        if min >= max {
            return Err("range slider minimum must be below its maximum".into());
        }
        if step <= 0 {
            return Err("range slider step must be positive".into());
        }
        Ok(Self { min, max, step })
    }

    pub(crate) fn clamp(self, value: i32) -> i32 {
        value.clamp(self.min, self.max)
    }

    /// Clamp `value` into `[min, max]` and snap to the nearest `min + k * step`
    /// (allowing `max` when closer to the upper bound).
    pub(crate) fn snap(self, value: i32) -> i32 {
        let clamped = self.clamp(value);
        if self.step <= 1 {
            return clamped;
        }
        let min = i64::from(self.min);
        let max = i64::from(self.max);
        let step = i64::from(self.step);
        let offset = i64::from(clamped) - min;
        let steps = (offset + step / 2) / step;
        (min + steps * step).min(max) as i32
    }

    /// Clamp a `(low, high)` pair into `[min, max]` preserving `low <= high`.
    pub(crate) fn clamp_pair(self, low: i32, high: i32) -> (i32, i32) {
        let low = self.clamp(low);
        let high = self.clamp(high).max(low);
        (low, high)
    }

    /// Normalized position in `[0.0, 1.0]` for `value`.
    pub(crate) fn value_to_fraction(self, value: i32) -> f32 {
        let span = f64::from(self.max) - f64::from(self.min);
        if span <= 0.0 {
            return 0.0;
        }
        ((f64::from(value) - f64::from(self.min)) / span).clamp(0.0, 1.0) as f32
    }

    /// Convert a normalized fraction in `[0.0, 1.0]` to a snapped value.
    pub(crate) fn fraction_to_value(self, fraction: f32) -> i32 {
        let t = f64::from(fraction).clamp(0.0, 1.0);
        let min = f64::from(self.min);
        let max = f64::from(self.max);
        let raw = (min + t * (max - min)).round() as i64;
        self.snap(raw.clamp(i64::from(self.min), i64::from(self.max)) as i32)
    }

    /// Pan `[start_low, start_high]` by `(current_val - anchor_val)` while strictly
    /// preserving the `(start_high - start_low)` span and staying within `[min, max]`.
    pub(crate) fn pan(
        self,
        start_low: i32,
        start_high: i32,
        anchor_val: i32,
        current_val: i32,
    ) -> (i32, i32) {
        let (start_low, start_high) = self.clamp_pair(start_low, start_high);
        let span = i64::from(start_high) - i64::from(start_low);
        let raw_delta = i64::from(current_val) - i64::from(anchor_val);
        let snapped_delta = if self.step > 1 {
            let s = i64::from(self.step);
            if raw_delta >= 0 {
                ((raw_delta + s / 2) / s) * s
            } else {
                -(((-raw_delta) + s / 2) / s) * s
            }
        } else {
            raw_delta
        };
        let min = i64::from(self.min);
        let max_low = (i64::from(self.max) - span).max(min);
        let next_low = (i64::from(start_low) + snapped_delta).clamp(min, max_low);
        let next_high = (next_low + span).min(i64::from(self.max));
        (next_low as i32, next_high as i32)
    }

    /// Brush-select a fresh `[min(anchor, current), max(anchor, current)]` range.
    pub(crate) fn brush(self, anchor_val: i32, current_val: i32) -> (i32, i32) {
        let a = self.snap(anchor_val);
        let b = self.snap(current_val);
        (a.min(b), a.max(b))
    }

    /// Nudge the active thumb by `delta_steps * step` without crossing the opposite thumb.
    pub(crate) fn nudge(self, low: i32, high: i32, thumb: Thumb, delta_steps: i32) -> (i32, i32) {
        let (low, high) = self.clamp_pair(low, high);
        let delta = i64::from(delta_steps) * i64::from(self.step);
        match thumb {
            Thumb::Low => {
                let raw = (i64::from(low) + delta).clamp(i64::from(self.min), i64::from(high));
                let next = if raw == i64::from(self.min) || raw == i64::from(high) {
                    raw as i32
                } else {
                    self.snap(raw as i32).clamp(self.min, high)
                };
                (next, high)
            }
            Thumb::High => {
                let raw = (i64::from(high) + delta).clamp(i64::from(low), i64::from(self.max));
                let next = if raw == i64::from(low) || raw == i64::from(self.max) {
                    raw as i32
                } else {
                    self.snap(raw as i32).clamp(low, self.max)
                };
                (low, next)
            }
        }
    }

    /// Page-nudge step count (roughly 10% of the range, at least 1 step).
    pub(crate) fn page_steps(self) -> i32 {
        let span = i64::from(self.max) - i64::from(self.min);
        let step = i64::from(self.step).max(1);
        let total_steps = (span / step).max(1);
        (total_steps / 10).clamp(1, i64::from(i32::MAX)) as i32
    }

    pub(crate) fn jump_home(self, low: i32, high: i32, thumb: Thumb) -> (i32, i32) {
        let (low, high) = self.clamp_pair(low, high);
        match thumb {
            Thumb::Low => (self.min, high),
            Thumb::High => (low, low),
        }
    }

    pub(crate) fn jump_end(self, low: i32, high: i32, thumb: Thumb) -> (i32, i32) {
        let (low, high) = self.clamp_pair(low, high);
        match thumb {
            Thumb::Low => (high, high),
            Thumb::High => (low, self.max),
        }
    }
}

/// Parse a comma-separated list of unsigned histogram bin counts (`"12,45,89"`).
pub(crate) fn parse_bins(text: &str) -> Vec<u32> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    trimmed
        .split(',')
        .filter_map(|part| part.trim().parse::<u32>().ok())
        .collect()
}

/// Which handle currently owns keyboard focus or active interaction.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Thumb {
    #[default]
    Low,
    High,
}

impl Thumb {
    pub(crate) fn toggle(self) -> Self {
        match self {
            Self::Low => Self::High,
            Self::High => Self::Low,
        }
    }
}

/// Active pointer drag session.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum DragMode {
    #[default]
    None,
    Low,
    High,
    /// Started on overlapping thumbs (`low == high`): first directional movement
    /// picks `Low` (toward min) or `High` (toward max).
    Undecided {
        anchor_x: i32,
        origin_val: i32,
    },
    /// Dragging the active track between `low` and `high` to pan the whole window.
    Pan {
        start_low: i32,
        start_high: i32,
        anchor_val: i32,
    },
    /// Brush-selecting a fresh range across the histogram preview.
    Brush {
        anchor_val: i32,
    },
}

/// Visual hover target under the pointer when not dragging.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum HoverPart {
    #[default]
    None,
    ThumbLow,
    ThumbHigh,
    ActiveTrack,
    Histogram,
}

/// Logical hit-test result for a client-coordinate pointer location.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum HitPart {
    ThumbLow,
    ThumbHigh,
    OverlappingThumbs,
    ActiveTrack,
    InactiveLowSide,
    InactiveHighSide,
    Histogram,
}

/// Computed pixel layout of the range slider within its client rectangle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Geometry {
    pub(crate) dpi: u32,
    pub(crate) width: i32,
    pub(crate) height: i32,
    pub(crate) rtl: bool,
    pub(crate) has_bins: bool,
    pub(crate) hist_top: i32,
    pub(crate) hist_bottom: i32,
    pub(crate) track_zone_top: i32,
    pub(crate) track_left: i32,
    pub(crate) track_right: i32,
    pub(crate) track_mid_y: i32,
    pub(crate) track_height: i32,
    pub(crate) thumb_size: i32,
    pub(crate) low_x: i32,
    pub(crate) high_x: i32,
}

impl Geometry {
    pub(crate) fn compute(
        width: i32,
        height: i32,
        dpi: u32,
        has_bins: bool,
        rtl: bool,
        spec: RangeSpec,
        value: (i32, i32),
    ) -> Self {
        let (low, high) = value;
        let dpi = dpi.max(96);
        let dip = |v: i32| crate::layout::scale(dpi, v);
        let (hist_top, hist_bottom, track_zone_top) = if has_bins {
            let ht = dip(2);
            let hb = dip(32).min((height - dip(20)).max(ht + 4));
            let gap = dip(4);
            (ht, hb, (hb + gap).min(height))
        } else {
            (0, 0, 0)
        };
        let track_zone_h = (height - track_zone_top).max(1);
        let track_mid_y = track_zone_top + track_zone_h / 2;
        let thumb_size = dip(18).min(track_zone_h.saturating_sub(dip(4))).max(10);
        let track_height = dip(4).max(3);
        let pad_x = (thumb_size / 2 + dip(3)).min((width / 4).max(1));
        let track_left = pad_x.min(width);
        let track_right = (width - pad_x).max(track_left + 1);

        let value_x = |value: i32| -> i32 {
            let frac = spec.value_to_fraction(value);
            let visual = if rtl { 1.0 - frac } else { frac };
            track_left + (visual * (track_right - track_left) as f32).round() as i32
        };

        Self {
            dpi,
            width,
            height,
            rtl,
            has_bins,
            hist_top,
            hist_bottom,
            track_zone_top,
            track_left,
            track_right,
            track_mid_y,
            track_height,
            thumb_size,
            low_x: value_x(low),
            high_x: value_x(high),
        }
    }

    pub(crate) fn x_to_value(self, x: i32, spec: RangeSpec) -> i32 {
        let span = (self.track_right - self.track_left).max(1) as f32;
        let visual = ((x - self.track_left) as f32 / span).clamp(0.0, 1.0);
        let frac = if self.rtl { 1.0 - visual } else { visual };
        spec.fraction_to_value(frac)
    }

    pub(crate) fn hit_test(self, x: i32, y: i32, low: i32, high: i32) -> HitPart {
        let dip = |v: i32| crate::layout::scale(self.dpi, v);
        let hit_r = (self.thumb_size / 2 + dip(4)).max(dip(13));
        let dy = (y - self.track_mid_y).abs();
        let dx_low = (x - self.low_x).abs();
        let dx_high = (x - self.high_x).abs();
        let in_low = dy <= hit_r && dx_low <= hit_r;
        let in_high = dy <= hit_r && dx_high <= hit_r;

        if in_low && in_high {
            if low == high {
                return HitPart::OverlappingThumbs;
            }
            if dx_low < dx_high {
                return HitPart::ThumbLow;
            }
            if dx_high < dx_low {
                return HitPart::ThumbHigh;
            }
            let mid = (self.low_x + self.high_x) / 2;
            let toward_low = if self.rtl { x >= mid } else { x <= mid };
            return if toward_low {
                HitPart::ThumbLow
            } else {
                HitPart::ThumbHigh
            };
        }
        if in_low {
            return HitPart::ThumbLow;
        }
        if in_high {
            return HitPart::ThumbHigh;
        }

        if self.has_bins && y < self.track_zone_top {
            return HitPart::Histogram;
        }

        let active_left = self.low_x.min(self.high_x);
        let active_right = self.low_x.max(self.high_x);
        if low < high && x > active_left && x < active_right {
            return HitPart::ActiveTrack;
        }

        let on_low_side = if self.rtl {
            x >= self.low_x
        } else {
            x <= self.low_x
        };
        if on_low_side {
            HitPart::InactiveLowSide
        } else {
            HitPart::InactiveHighSide
        }
    }
}

/// Apply one pointer-move step to `(low, high)` under `drag`, updating `drag`
/// (resolving `Undecided`) and returning `(next_low, next_high, active_thumb)`.
pub(crate) fn apply_drag_move(
    spec: RangeSpec,
    geom: Geometry,
    x: i32,
    low: i32,
    high: i32,
    drag: &mut DragMode,
    active_thumb: &mut Thumb,
) -> (i32, i32) {
    let value = geom.x_to_value(x, spec);
    match *drag {
        DragMode::None => (low, high),
        DragMode::Low => {
            *active_thumb = Thumb::Low;
            (value.clamp(spec.min, high), high)
        }
        DragMode::High => {
            *active_thumb = Thumb::High;
            (low, value.clamp(low, spec.max))
        }
        DragMode::Undecided {
            anchor_x,
            origin_val,
        } => {
            let moved_toward_low = if geom.rtl {
                x > anchor_x || value < origin_val
            } else {
                x < anchor_x || value < origin_val
            };
            let moved_toward_high = if geom.rtl {
                x < anchor_x || value > origin_val
            } else {
                x > anchor_x || value > origin_val
            };
            if moved_toward_low && origin_val > spec.min {
                *drag = DragMode::Low;
                *active_thumb = Thumb::Low;
                (value.clamp(spec.min, high), high)
            } else if moved_toward_high && origin_val < spec.max {
                *drag = DragMode::High;
                *active_thumb = Thumb::High;
                (low, value.clamp(low, spec.max))
            } else {
                (low, high)
            }
        }
        DragMode::Pan {
            start_low,
            start_high,
            anchor_val,
        } => spec.pan(start_low, start_high, anchor_val, value),
        DragMode::Brush { anchor_val } => {
            let (next_low, next_high) = spec.brush(anchor_val, value);
            *active_thumb = if value >= anchor_val {
                Thumb::High
            } else {
                Thumb::Low
            };
            (next_low, next_high)
        }
    }
}

#[cfg(windows)]
pub(crate) mod native {
    use super::*;
    use crate::Result;
    use crate::layout::scale;
    use crate::native;
    use crate::style::native::{Canvas, RangeSliderColors, blit_canvas, buffered};
    use crate::win32::{RANGE_SLIDER_CHANGED, last_error};
    use crate::wire::Node;
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::ptr::{null, null_mut};
    use std::sync::Once;
    use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows_sys::Win32::Graphics::Gdi::{BeginPaint, EndPaint, HDC, PAINTSTRUCT};
    use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows_sys::Win32::UI::Controls::WM_MOUSELEAVE;
    use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
        GetFocus, IsWindowEnabled, ReleaseCapture, SetCapture, SetFocus, TME_LEAVE,
        TRACKMOUSEEVENT, TrackMouseEvent, VK_DOWN, VK_END, VK_HOME, VK_LEFT, VK_NEXT, VK_PRIOR,
        VK_RIGHT, VK_SPACE, VK_TAB, VK_UP,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    use windows_sys::core::{PCWSTR, w};

    const RANGE_SLIDER_CLASS: PCWSTR = w!("RocRangeSlider");
    static REGISTER: Once = Once::new();

    #[derive(Clone, Debug)]
    struct SliderState {
        spec: RangeSpec,
        desired: (i32, i32),
        actual: (i32, i32),
        bins: Vec<u32>,
        colors: RangeSliderColors,
        dpi: u32,
        active_thumb: Thumb,
        drag: DragMode,
        hover: HoverPart,
        tracking_leave: bool,
    }

    impl Default for SliderState {
        fn default() -> Self {
            Self {
                spec: RangeSpec::default(),
                desired: (0, 100),
                actual: (0, 100),
                bins: Vec::new(),
                colors: RangeSliderColors::default(),
                dpi: 96,
                active_thumb: Thumb::Low,
                drag: DragMode::None,
                hover: HoverPart::None,
                tracking_leave: false,
            }
        }
    }

    thread_local! {
        static RANGE_SLIDERS: RefCell<HashMap<usize, SliderState>> = RefCell::new(HashMap::new());
    }

    fn ensure_class() -> Result<()> {
        let mut err: Option<String> = None;
        REGISTER.call_once(|| {
            // SAFETY: RegisterClassExW copies the class description on this UI thread.
            unsafe {
                let instance = GetModuleHandleW(null());
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    lpfnWndProc: Some(range_slider_proc),
                    hInstance: instance,
                    hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                    lpszClassName: RANGE_SLIDER_CLASS,
                    ..WNDCLASSEXW::default()
                };
                if RegisterClassExW(&wc) == 0 {
                    let code = std::io::Error::last_os_error();
                    if code.raw_os_error() != Some(1410) {
                        err = Some(format!("register range slider class: {code}"));
                    }
                }
            }
        });
        match err {
            Some(msg) => Err(msg),
            None => Ok(()),
        }
    }

    pub(crate) struct RangeSlider {
        hwnd: HWND,
    }

    impl RangeSlider {
        pub(crate) fn create(parent: HWND) -> Result<(HWND, Self)> {
            ensure_class()?;
            let hwnd = crate::win32::create_child_window(
                parent,
                0,
                RANGE_SLIDER_CLASS,
                WS_CHILD | WS_CLIPSIBLINGS | WS_TABSTOP,
            )
            .map_err(|_| last_error("create range slider"))?;
            RANGE_SLIDERS.with(|map| {
                map.borrow_mut()
                    .insert(hwnd as usize, SliderState::default());
            });
            Ok((hwnd, Self { hwnd }))
        }

        pub(crate) fn sync(&self, node: &Node, dpi: u32) -> Result<()> {
            let read = |name, default| {
                node.attr(name)
                    .unwrap_or(default)
                    .parse::<i32>()
                    .map_err(|_| format!("invalid range slider {name}"))
            };
            let spec = RangeSpec::new(
                read("range-min", "0")?,
                read("range-max", "100")?,
                read("step", "1")?,
            )?;
            let desired = spec.clamp_pair(
                read("low", &spec.min.to_string())?,
                read("high", &spec.max.to_string())?,
            );
            let bins = parse_bins(node.attr("bins").unwrap_or(""));
            let changed = RANGE_SLIDERS.with(|map| {
                let mut map = map.borrow_mut();
                let state = map.entry(self.hwnd as usize).or_default();
                let changed = state.spec != spec
                    || state.desired != desired
                    || state.actual != desired
                    || state.bins != bins
                    || state.dpi != dpi.max(96);
                state.spec = spec;
                state.desired = desired;
                state.actual = desired;
                state.bins = bins;
                state.dpi = dpi.max(96);
                changed
            });
            if changed {
                native::invalidate(self.hwnd, false);
            }
            Ok(())
        }

        pub(crate) fn set_colors(&self, colors: RangeSliderColors) {
            let changed = RANGE_SLIDERS.with(|map| {
                let mut map = map.borrow_mut();
                let state = map.entry(self.hwnd as usize).or_default();
                if state.colors != colors {
                    state.colors = colors;
                    true
                } else {
                    false
                }
            });
            if changed {
                native::invalidate(self.hwnd, false);
            }
        }

        pub(crate) fn has_bins(&self) -> bool {
            RANGE_SLIDERS.with(|map| {
                map.borrow()
                    .get(&(self.hwnd as usize))
                    .is_some_and(|state| !state.bins.is_empty())
            })
        }

        pub(crate) fn restore(&self) {
            let changed = RANGE_SLIDERS.with(|map| {
                let mut map = map.borrow_mut();
                let Some(state) = map.get_mut(&(self.hwnd as usize)) else {
                    return false;
                };
                if state.actual != state.desired {
                    state.actual = state.desired;
                    true
                } else {
                    false
                }
            });
            if changed {
                native::invalidate(self.hwnd, false);
            }
        }

        pub(crate) fn change(&self) -> Option<(i32, i32)> {
            RANGE_SLIDERS.with(|map| {
                let map = map.borrow();
                let state = map.get(&(self.hwnd as usize))?;
                (state.actual != state.desired).then_some(state.actual)
            })
        }

        pub(crate) fn actual(hwnd: HWND) -> (i32, i32) {
            RANGE_SLIDERS.with(|map| {
                map.borrow()
                    .get(&(hwnd as usize))
                    .map_or((0, 100), |state| state.actual)
            })
        }

        pub(crate) fn propose(hwnd: HWND, low: i32, high: i32) {
            let changed = RANGE_SLIDERS.with(|map| {
                let mut map = map.borrow_mut();
                let Some(state) = map.get_mut(&(hwnd as usize)) else {
                    return false;
                };
                let next = state.spec.clamp_pair(low, high);
                if state.actual != next {
                    state.actual = next;
                    true
                } else {
                    false
                }
            });
            if changed {
                native::invalidate(hwnd, false);
            }
        }

        #[cfg(test)]
        pub(crate) fn active_thumb(hwnd: HWND) -> Thumb {
            RANGE_SLIDERS.with(|map| {
                map.borrow()
                    .get(&(hwnd as usize))
                    .map_or(Thumb::Low, |state| state.active_thumb)
            })
        }
    }

    impl Drop for RangeSlider {
        fn drop(&mut self) {
            RANGE_SLIDERS.with(|map| {
                map.borrow_mut().remove(&(self.hwnd as usize));
            });
        }
    }

    fn notify_changed(hwnd: HWND) {
        // SAFETY: `hwnd` is a live range slider on this UI thread, and no
        // `RANGE_SLIDERS` borrow is held while sending `RANGE_SLIDER_CHANGED`.
        unsafe {
            let root = GetAncestor(hwnd, GA_ROOT);
            if !root.is_null() {
                SendMessageW(root, RANGE_SLIDER_CHANGED, 0, hwnd as LPARAM);
            }
        }
    }

    fn client_geometry(hwnd: HWND, state: &SliderState) -> Option<Geometry> {
        let mut client = RECT::default();
        // SAFETY: `hwnd` is live on this UI thread.
        unsafe { GetClientRect(hwnd, &mut client) };
        let width = client.right - client.left;
        let height = client.bottom - client.top;
        if width <= 0 || height <= 0 {
            return None;
        }
        // SAFETY: `hwnd` is live on this UI thread.
        let dpi = unsafe { GetDpiForWindow(hwnd) }.max(state.dpi).max(96);
        Some(Geometry::compute(
            width,
            height,
            dpi,
            !state.bins.is_empty(),
            state.colors.rtl,
            state.spec,
            state.actual,
        ))
    }

    fn pointer_xy(lparam: LPARAM) -> (i32, i32) {
        (
            i32::from((lparam & 0xffff) as u16 as i16),
            i32::from(((lparam >> 16) & 0xffff) as u16 as i16),
        )
    }

    fn hover_for_hit(hit: HitPart) -> HoverPart {
        match hit {
            HitPart::ThumbLow | HitPart::OverlappingThumbs => HoverPart::ThumbLow,
            HitPart::ThumbHigh => HoverPart::ThumbHigh,
            HitPart::ActiveTrack => HoverPart::ActiveTrack,
            HitPart::Histogram => HoverPart::Histogram,
            HitPart::InactiveLowSide | HitPart::InactiveHighSide => HoverPart::None,
        }
    }

    unsafe fn paint_range_slider(hwnd: HWND, dc: HDC) {
        if dc.is_null() {
            return;
        }
        let Some(state) = RANGE_SLIDERS.with(|map| map.borrow().get(&(hwnd as usize)).cloned())
        else {
            return;
        };
        let mut client = RECT::default();
        // SAFETY: `hwnd` and `dc` are live for this paint cycle.
        unsafe { GetClientRect(hwnd, &mut client) };
        let width = client.right - client.left;
        let height = client.bottom - client.top;
        if width <= 0 || height <= 0 {
            return;
        }
        // SAFETY: `hwnd` is live on this UI thread.
        let dpi = unsafe { GetDpiForWindow(hwnd) }.max(state.dpi).max(96);
        let dip = |v: i32| scale(dpi, v);
        let enabled = unsafe { IsWindowEnabled(hwnd) != 0 };
        let focused = enabled && unsafe { GetFocus() == hwnd };
        let colors = state.colors;
        let geom = Geometry::compute(
            width,
            height,
            dpi,
            !state.bins.is_empty(),
            colors.rtl,
            state.spec,
            state.actual,
        );

        let mut canvas = Canvas::new(client, colors.background);
        let has_shader = if let Some(under) =
            crate::theme::ground::backdrop_under(hwnd, client, colors.background)
        {
            canvas.seed(&under);
            true
        } else {
            false
        };

        let fill_color = if enabled {
            colors.fill
        } else {
            colors.disabled_fill
        };
        let track_color = if enabled {
            colors.track
        } else {
            colors.disabled_track
        };
        let low_frac = state.spec.value_to_fraction(state.actual.0);
        let high_frac = state.spec.value_to_fraction(state.actual.1);

        // 1. Optional distribution histogram preview directly above the track.
        if !state.bins.is_empty() && geom.hist_bottom > geom.hist_top {
            let band_left = geom.low_x.min(geom.high_x);
            let band_right = geom.low_x.max(geom.high_x);
            if band_right > band_left && !colors.high_contrast {
                let band_rect = RECT {
                    left: band_left,
                    top: geom.hist_top,
                    right: band_right,
                    bottom: geom.hist_bottom,
                };
                let band_alpha = if !enabled {
                    0.06
                } else if colors.dark {
                    0.16
                } else {
                    0.11
                };
                let band_radius = if colors.square { 0.0 } else { dip(3) as f32 };
                canvas.fill_alpha(band_rect, band_radius, fill_color, band_alpha);
            }

            let max_bin = state.bins.iter().copied().max().unwrap_or(0);
            let n = state.bins.len();
            let total_w = (geom.track_right - geom.track_left).max(1) as f32;
            let slot_w = total_w / n as f32;
            let gap = if n <= 1 {
                0.0
            } else if slot_w >= 4.0 {
                dip(2).max(1) as f32
            } else if slot_w >= 2.0 {
                1.0
            } else {
                0.0
            };
            let bar_w = (slot_w - gap).max(1.0);
            let max_bar_h = (geom.hist_bottom - geom.hist_top).max(2) as f32;

            for (i, &count) in state.bins.iter().enumerate() {
                if count == 0 || max_bin == 0 {
                    continue;
                }
                let center_frac = (i as f32 + 0.5) / n as f32;
                let in_range = center_frac >= low_frac - 1e-6 && center_frac <= high_frac + 1e-6;
                let bar_h = ((count as f32 / max_bin as f32) * max_bar_h)
                    .round()
                    .max(2.0) as i32;
                let visual_slot = if colors.rtl { n - 1 - i } else { i };
                let bar_left =
                    geom.track_left + (visual_slot as f32 * slot_w + gap * 0.5).round() as i32;
                let bar_right = (bar_left + bar_w.round().max(1.0) as i32).min(geom.track_right);
                if bar_right <= bar_left {
                    continue;
                }
                let bar_top = (geom.hist_bottom - bar_h).max(geom.hist_top);
                let bar_rect = RECT {
                    left: bar_left,
                    top: bar_top,
                    right: bar_right,
                    bottom: geom.hist_bottom,
                };
                let bar_radius = if colors.square {
                    0.0
                } else {
                    (dip(2) as f32)
                        .min((bar_right - bar_left) as f32 * 0.5)
                        .min((bar_rect.bottom - bar_rect.top) as f32 * 0.5)
                };

                if colors.high_contrast {
                    let bar_color = if in_range {
                        if enabled {
                            colors.hist_active
                        } else {
                            colors.disabled_fill
                        }
                    } else {
                        colors.hist_inactive
                    };
                    canvas.fill(bar_rect, bar_radius, bar_color);
                } else if has_shader {
                    if in_range {
                        canvas.fill_alpha(
                            bar_rect,
                            bar_radius,
                            fill_color,
                            if enabled { 0.82 } else { 0.36 },
                        );
                    } else {
                        canvas.fill_alpha(
                            bar_rect,
                            bar_radius,
                            colors.focus,
                            if enabled { 0.22 } else { 0.12 },
                        );
                    }
                } else {
                    let bar_color = if in_range {
                        if enabled {
                            colors.hist_active
                        } else {
                            colors.disabled_fill
                        }
                    } else {
                        colors.hist_inactive
                    };
                    canvas.fill(bar_rect, bar_radius, bar_color);
                }
            }
        }

        // 2. Dual-thumb Fluent 2 track (4 DIP rounded inactive + accent active segment).
        let track_top = geom.track_mid_y - geom.track_height / 2;
        let track_rect = RECT {
            left: geom.track_left,
            top: track_top,
            right: geom.track_right,
            bottom: track_top + geom.track_height,
        };
        let track_radius = if colors.square {
            0.0
        } else {
            geom.track_height as f32 / 2.0
        };
        canvas.fill(track_rect, track_radius, track_color);

        let active_left = geom
            .low_x
            .min(geom.high_x)
            .clamp(geom.track_left, geom.track_right);
        let active_right = geom
            .low_x
            .max(geom.high_x)
            .clamp(geom.track_left, geom.track_right);
        if active_right > active_left {
            let active_rect = RECT {
                left: active_left,
                top: track_top,
                right: active_right,
                bottom: track_top + geom.track_height,
            };
            canvas.fill(active_rect, track_radius, fill_color);
        }

        // 3. Two 18 DIP circular Fluent thumbs (draw active/hovered/dragged thumb on top).
        let top_thumb = match state.drag {
            DragMode::Low => Thumb::Low,
            DragMode::High => Thumb::High,
            _ => match state.hover {
                HoverPart::ThumbLow => Thumb::Low,
                HoverPart::ThumbHigh => Thumb::High,
                _ => state.active_thumb,
            },
        };
        let order = match top_thumb {
            Thumb::Low => [Thumb::High, Thumb::Low],
            Thumb::High => [Thumb::Low, Thumb::High],
        };
        let stroke = dip(1).max(1) as f32;
        let thumb_radius = geom.thumb_size as f32 / 2.0;

        for thumb in order {
            let cx = match thumb {
                Thumb::Low => geom.low_x,
                Thumb::High => geom.high_x,
            };
            let pressed = enabled
                && matches!(
                    (thumb, state.drag),
                    (Thumb::Low, DragMode::Low)
                        | (Thumb::High, DragMode::High)
                        | (_, DragMode::Undecided { .. } | DragMode::Pan { .. })
                );
            let hovered = enabled
                && !pressed
                && matches!(
                    (thumb, state.hover),
                    (Thumb::Low, HoverPart::ThumbLow) | (Thumb::High, HoverPart::ThumbHigh)
                );
            let thumb_fill = if enabled {
                colors.thumb
            } else {
                colors.background
            };
            let thumb_border = if enabled {
                colors.thumb_border
            } else {
                colors.disabled_track
            };

            if colors.square {
                let thumb_w = dip(10).max(8);
                let thumb_h = geom.thumb_size;
                let knob = RECT {
                    left: cx - thumb_w / 2,
                    top: geom.track_mid_y - thumb_h / 2,
                    right: cx - thumb_w / 2 + thumb_w,
                    bottom: geom.track_mid_y - thumb_h / 2 + thumb_h,
                };
                let knob_radius = dip(1).max(1) as f32;
                if focused && thumb == state.active_thumb {
                    let pad = dip(2).max(2);
                    let focus_rect = RECT {
                        left: knob.left - pad,
                        top: knob.top - pad,
                        right: knob.right + pad,
                        bottom: knob.bottom + pad,
                    };
                    canvas.ring(focus_rect, knob_radius, stroke, colors.focus);
                }
                canvas.fill(knob, knob_radius, thumb_fill);
                canvas.ring(knob, knob_radius, stroke, thumb_border);

                let bar_w = dip(if pressed {
                    2
                } else if hovered {
                    4
                } else {
                    3
                })
                .max(2)
                .min(thumb_w - dip(4));
                let bar_h = dip(if pressed {
                    8
                } else if hovered {
                    12
                } else {
                    10
                })
                .max(4)
                .min(thumb_h - dip(4));
                let inner = RECT {
                    left: cx - bar_w / 2,
                    top: geom.track_mid_y - bar_h / 2,
                    right: cx - bar_w / 2 + bar_w,
                    bottom: geom.track_mid_y - bar_h / 2 + bar_h,
                };
                canvas.fill(inner, 0.0, fill_color);
            } else {
                let knob = RECT {
                    left: cx - geom.thumb_size / 2,
                    top: geom.track_mid_y - geom.thumb_size / 2,
                    right: cx - geom.thumb_size / 2 + geom.thumb_size,
                    bottom: geom.track_mid_y - geom.thumb_size / 2 + geom.thumb_size,
                };
                if focused && thumb == state.active_thumb {
                    let pad = dip(2).max(2);
                    let focus_rect = RECT {
                        left: knob.left - pad,
                        top: knob.top - pad,
                        right: knob.right + pad,
                        bottom: knob.bottom + pad,
                    };
                    canvas.ring(focus_rect, thumb_radius + pad as f32, stroke, colors.focus);
                }
                canvas.fill(knob, thumb_radius, thumb_fill);
                canvas.ring(knob, thumb_radius, stroke, thumb_border);

                let dot = dip(if pressed {
                    7
                } else if hovered {
                    11
                } else {
                    9
                })
                .min(geom.thumb_size - dip(4))
                .max(4);
                let inner = RECT {
                    left: cx - dot / 2,
                    top: geom.track_mid_y - dot / 2,
                    right: cx - dot / 2 + dot,
                    bottom: geom.track_mid_y - dot / 2 + dot,
                };
                canvas.fill(inner, dot as f32 / 2.0, fill_color);
            }
        }

        // SAFETY: `dc` is live for this paint cycle.
        unsafe { blit_canvas(dc, &canvas) };
    }

    unsafe extern "system" fn range_slider_proc(
        hwnd: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        // SAFETY: Win32 dispatches messages on this UI thread for a live `RocRangeSlider`.
        unsafe {
            match message {
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let _paint = crate::work::paint(hwnd as usize);
                    let mut ps = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut ps);
                    buffered(hwnd, dc, |target| paint_range_slider(hwnd, target));
                    EndPaint(hwnd, &ps);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_range_slider(hwnd, wparam as HDC);
                    return 0;
                }
                WM_SETCURSOR => {
                    if (lparam & 0xffff) as u32 == HTCLIENT && IsWindowEnabled(hwnd) != 0 {
                        let cursor_id = RANGE_SLIDERS.with(|map| {
                            let map = map.borrow();
                            let Some(state) = map.get(&(hwnd as usize)) else {
                                return IDC_ARROW;
                            };
                            match state.drag {
                                DragMode::Low | DragMode::High | DragMode::Undecided { .. } => {
                                    IDC_HAND
                                }
                                DragMode::Pan { .. } => IDC_SIZEWE,
                                DragMode::Brush { .. } => IDC_CROSS,
                                DragMode::None => match state.hover {
                                    HoverPart::ThumbLow | HoverPart::ThumbHigh => IDC_HAND,
                                    HoverPart::ActiveTrack => IDC_SIZEWE,
                                    HoverPart::Histogram => IDC_CROSS,
                                    HoverPart::None => IDC_ARROW,
                                },
                            }
                        });
                        SetCursor(LoadCursorW(null_mut(), cursor_id));
                        return 1;
                    }
                }
                WM_LBUTTONDOWN => {
                    if IsWindowEnabled(hwnd) == 0 {
                        return 0;
                    }
                    SetFocus(hwnd);
                    SetCapture(hwnd);
                    let (x, y) = pointer_xy(lparam);
                    let (changed, needs_paint) = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return (false, false);
                        };
                        let Some(geom) = client_geometry(hwnd, state) else {
                            return (false, false);
                        };
                        let before = state.actual;
                        let hit = geom.hit_test(x, y, state.actual.0, state.actual.1);
                        let val = geom.x_to_value(x, state.spec);
                        match hit {
                            HitPart::ThumbLow => {
                                state.drag = DragMode::Low;
                                state.active_thumb = Thumb::Low;
                            }
                            HitPart::ThumbHigh => {
                                state.drag = DragMode::High;
                                state.active_thumb = Thumb::High;
                            }
                            HitPart::OverlappingThumbs => {
                                state.drag = DragMode::Undecided {
                                    anchor_x: x,
                                    origin_val: state.actual.0,
                                };
                            }
                            HitPart::ActiveTrack => {
                                state.drag = DragMode::Pan {
                                    start_low: state.actual.0,
                                    start_high: state.actual.1,
                                    anchor_val: val,
                                };
                            }
                            HitPart::InactiveLowSide => {
                                state.drag = DragMode::Low;
                                state.active_thumb = Thumb::Low;
                                state.actual.0 = val.clamp(state.spec.min, state.actual.1);
                            }
                            HitPart::InactiveHighSide => {
                                state.drag = DragMode::High;
                                state.active_thumb = Thumb::High;
                                state.actual.1 = val.clamp(state.actual.0, state.spec.max);
                            }
                            HitPart::Histogram => {
                                let snapped = state.spec.snap(val);
                                state.drag = DragMode::Brush {
                                    anchor_val: snapped,
                                };
                                state.active_thumb = Thumb::High;
                                state.actual = (snapped, snapped);
                            }
                        }
                        state.hover = hover_for_hit(hit);
                        (state.actual != before, true)
                    });
                    if needs_paint {
                        native::invalidate(hwnd, false);
                    }
                    if changed {
                        notify_changed(hwnd);
                    }
                    return 0;
                }
                WM_MOUSEMOVE => {
                    if IsWindowEnabled(hwnd) == 0 {
                        return 0;
                    }
                    let (x, y) = pointer_xy(lparam);
                    let (changed, needs_paint, arm_leave) = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return (false, false, false);
                        };
                        let Some(geom) = client_geometry(hwnd, state) else {
                            return (false, false, false);
                        };
                        if state.drag != DragMode::None {
                            let before = state.actual;
                            let mut drag = state.drag;
                            let mut active_thumb = state.active_thumb;
                            let next = apply_drag_move(
                                state.spec,
                                geom,
                                x,
                                state.actual.0,
                                state.actual.1,
                                &mut drag,
                                &mut active_thumb,
                            );
                            let drag_changed =
                                drag != state.drag || active_thumb != state.active_thumb;
                            state.drag = drag;
                            state.active_thumb = active_thumb;
                            state.actual = next;
                            let value_changed = state.actual != before;
                            return (value_changed, value_changed || drag_changed, false);
                        }
                        let next_hover =
                            hover_for_hit(geom.hit_test(x, y, state.actual.0, state.actual.1));
                        let hover_changed = next_hover != state.hover;
                        state.hover = next_hover;
                        let arm = !state.tracking_leave;
                        if arm {
                            state.tracking_leave = true;
                        }
                        (false, hover_changed, arm)
                    });
                    if arm_leave {
                        let mut track = TRACKMOUSEEVENT {
                            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                            dwFlags: TME_LEAVE,
                            hwndTrack: hwnd,
                            dwHoverTime: 0,
                        };
                        TrackMouseEvent(&mut track);
                    }
                    if needs_paint {
                        native::invalidate(hwnd, false);
                    }
                    if changed {
                        notify_changed(hwnd);
                    }
                    return 0;
                }
                WM_LBUTTONUP => {
                    let was_dragging = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return false;
                        };
                        let dragging = state.drag != DragMode::None;
                        state.drag = DragMode::None;
                        if let Some(geom) = client_geometry(hwnd, state) {
                            let (x, y) = pointer_xy(lparam);
                            let in_bounds = x >= 0 && x < geom.width && y >= 0 && y < geom.height;
                            state.hover = if in_bounds {
                                hover_for_hit(geom.hit_test(x, y, state.actual.0, state.actual.1))
                            } else {
                                HoverPart::None
                            };
                        }
                        dragging
                    });
                    if was_dragging {
                        ReleaseCapture();
                        native::invalidate(hwnd, false);
                    }
                    return 0;
                }
                WM_CAPTURECHANGED => {
                    let was_dragging = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return false;
                        };
                        let dragging = state.drag != DragMode::None;
                        state.drag = DragMode::None;
                        dragging
                    });
                    if was_dragging {
                        native::invalidate(hwnd, false);
                    }
                    return 0;
                }
                WM_MOUSELEAVE => {
                    let changed = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return false;
                        };
                        state.tracking_leave = false;
                        if state.hover != HoverPart::None {
                            state.hover = HoverPart::None;
                            true
                        } else {
                            false
                        }
                    });
                    if changed {
                        native::invalidate(hwnd, false);
                    }
                    return 0;
                }
                WM_GETDLGCODE => return DLGC_WANTARROWS as LRESULT,
                WM_KEYDOWN => {
                    if IsWindowEnabled(hwnd) == 0 {
                        return 0;
                    }
                    let key = wparam as u16;
                    let (handled, value_changed, focus_changed) = RANGE_SLIDERS.with(|map| {
                        let mut map = map.borrow_mut();
                        let Some(state) = map.get_mut(&(hwnd as usize)) else {
                            return (false, false, false);
                        };
                        let before = state.actual;
                        let rtl = state.colors.rtl;
                        match key {
                            VK_SPACE | VK_TAB => {
                                state.active_thumb = state.active_thumb.toggle();
                                return (true, false, true);
                            }
                            VK_LEFT => {
                                let dir = if rtl { 1 } else { -1 };
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    dir,
                                );
                            }
                            VK_RIGHT => {
                                let dir = if rtl { -1 } else { 1 };
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    dir,
                                );
                            }
                            VK_DOWN => {
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    -1,
                                );
                            }
                            VK_UP => {
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    1,
                                );
                            }
                            VK_NEXT => {
                                let steps = state.spec.page_steps();
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    -steps,
                                );
                            }
                            VK_PRIOR => {
                                let steps = state.spec.page_steps();
                                state.actual = state.spec.nudge(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                    steps,
                                );
                            }
                            VK_HOME => {
                                state.actual = state.spec.jump_home(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                );
                            }
                            VK_END => {
                                state.actual = state.spec.jump_end(
                                    state.actual.0,
                                    state.actual.1,
                                    state.active_thumb,
                                );
                            }
                            _ => return (false, false, false),
                        }
                        (true, state.actual != before, false)
                    });
                    if value_changed || focus_changed {
                        native::invalidate(hwnd, false);
                    }
                    if value_changed {
                        notify_changed(hwnd);
                    }
                    if handled {
                        return 0;
                    }
                }
                WM_SETFOCUS | WM_KILLFOCUS | WM_ENABLE | WM_SIZE => {
                    if message == WM_ENABLE && wparam == 0 {
                        let was_dragging = RANGE_SLIDERS.with(|map| {
                            let mut map = map.borrow_mut();
                            let Some(state) = map.get_mut(&(hwnd as usize)) else {
                                return false;
                            };
                            let dragging = state.drag != DragMode::None;
                            state.drag = DragMode::None;
                            state.hover = HoverPart::None;
                            dragging
                        });
                        if was_dragging {
                            ReleaseCapture();
                        }
                    }
                    native::invalidate(hwnd, false);
                }
                WM_NCDESTROY => {
                    RANGE_SLIDERS.with(|map| {
                        map.borrow_mut().remove(&(hwnd as usize));
                    });
                }
                _ => {}
            }
            DefWindowProcW(hwnd, message, wparam, lparam)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_bounds_clamps_and_snaps_signed_ranges() {
        assert!(RangeSpec::new(10, 10, 1).is_err());
        assert!(RangeSpec::new(10, 5, 1).is_err());
        assert!(RangeSpec::new(0, 100, 0).is_err());
        assert!(RangeSpec::new(0, 100, -5).is_err());

        let spec = RangeSpec::new(-50, 50, 10).unwrap();
        assert_eq!(spec.snap(-100), -50);
        assert_eq!(spec.snap(-46), -50);
        assert_eq!(spec.snap(-45), -40);
        assert_eq!(spec.snap(4), 0);
        assert_eq!(spec.snap(5), 10);
        assert_eq!(spec.snap(99), 50);
        assert_eq!(spec.clamp_pair(30, 10), (30, 30));
        assert_eq!(spec.clamp_pair(-100, 100), (-50, 50));

        // Uneven step still allows reaching max.
        let uneven = RangeSpec::new(0, 10, 4).unwrap();
        assert_eq!(uneven.snap(0), 0);
        assert_eq!(uneven.snap(3), 4);
        assert_eq!(uneven.snap(7), 8);
        assert_eq!(uneven.snap(10), 10);
    }

    #[test]
    fn pans_window_preserving_span_and_snapping_to_step() {
        let spec = RangeSpec::new(0, 100, 5).unwrap();
        // Shift right by +14 -> snaps delta to +15 => (35, 65), span stays 30.
        assert_eq!(spec.pan(20, 50, 35, 49), (35, 65));
        // Shift far right clamps at upper bound while keeping span = 30.
        assert_eq!(spec.pan(20, 50, 35, 100), (70, 100));
        // Shift far left clamps at lower bound while keeping span = 30.
        assert_eq!(spec.pan(20, 50, 35, 0), (0, 30));
        // Zero-width span pans cleanly too.
        assert_eq!(spec.pan(40, 40, 40, 55), (55, 55));
    }

    #[test]
    fn brushes_fresh_range_in_either_direction() {
        let spec = RangeSpec::new(0, 100, 5).unwrap();
        assert_eq!(spec.brush(30, 72), (30, 70));
        assert_eq!(spec.brush(72, 29), (30, 70));
        assert_eq!(spec.brush(50, 50), (50, 50));
    }

    #[test]
    fn nudges_thumbs_without_crossing_and_handles_home_end() {
        let spec = RangeSpec::new(0, 100, 10).unwrap();
        assert_eq!(spec.nudge(20, 40, Thumb::Low, 1), (30, 40));
        assert_eq!(spec.nudge(20, 40, Thumb::Low, 5), (40, 40));
        assert_eq!(spec.nudge(20, 40, Thumb::High, -1), (20, 30));
        assert_eq!(spec.nudge(20, 40, Thumb::High, -5), (20, 20));
        assert_eq!(spec.jump_home(20, 40, Thumb::Low), (0, 40));
        assert_eq!(spec.jump_end(20, 40, Thumb::Low), (40, 40));
        assert_eq!(spec.jump_home(20, 40, Thumb::High), (20, 20));
        assert_eq!(spec.jump_end(20, 40, Thumb::High), (20, 100));
    }

    #[test]
    fn parses_histogram_bins_cleanly() {
        assert_eq!(parse_bins(""), Vec::<u32>::new());
        assert_eq!(parse_bins("   "), Vec::<u32>::new());
        assert_eq!(parse_bins("12,45,89"), vec![12, 45, 89]);
        assert_eq!(parse_bins(" 0, 5 , 10 "), vec![0, 5, 10]);
        assert_eq!(parse_bins("4,bad,9"), vec![4, 9]);
    }

    #[test]
    fn hit_testing_and_overlapping_thumb_resolution() {
        let spec = RangeSpec::new(0, 100, 1).unwrap();
        let geom = Geometry::compute(224, 64, 96, true, false, spec, (25, 75));
        assert_eq!(
            geom.hit_test(geom.low_x, geom.track_mid_y, 25, 75),
            HitPart::ThumbLow
        );
        assert_eq!(
            geom.hit_test(geom.high_x, geom.track_mid_y, 25, 75),
            HitPart::ThumbHigh
        );
        assert_eq!(
            geom.hit_test((geom.low_x + geom.high_x) / 2, geom.track_mid_y, 25, 75),
            HitPart::ActiveTrack
        );
        assert_eq!(
            geom.hit_test(geom.track_left + 1, geom.track_mid_y, 25, 75),
            HitPart::InactiveLowSide
        );
        assert_eq!(
            geom.hit_test(geom.track_right - 1, geom.track_mid_y, 25, 75),
            HitPart::InactiveHighSide
        );
        assert_eq!(
            geom.hit_test((geom.low_x + geom.high_x) / 2, geom.hist_top + 8, 25, 75),
            HitPart::Histogram
        );

        // Overlapping thumbs resolve left -> Low, right -> High.
        let overlap = Geometry::compute(224, 32, 96, false, false, spec, (50, 50));
        assert_eq!(
            overlap.hit_test(overlap.low_x, overlap.track_mid_y, 50, 50),
            HitPart::OverlappingThumbs
        );

        let mut drag = DragMode::Undecided {
            anchor_x: overlap.low_x,
            origin_val: 50,
        };
        let mut active = Thumb::High;
        let left_move = apply_drag_move(
            spec,
            overlap,
            overlap.low_x - 20,
            50,
            50,
            &mut drag,
            &mut active,
        );
        assert_eq!(drag, DragMode::Low);
        assert_eq!(active, Thumb::Low);
        assert!(left_move.0 < 50 && left_move.1 == 50);

        let mut drag_r = DragMode::Undecided {
            anchor_x: overlap.low_x,
            origin_val: 50,
        };
        let mut active_r = Thumb::Low;
        let right_move = apply_drag_move(
            spec,
            overlap,
            overlap.low_x + 20,
            50,
            50,
            &mut drag_r,
            &mut active_r,
        );
        assert_eq!(drag_r, DragMode::High);
        assert_eq!(active_r, Thumb::High);
        assert!(right_move.0 == 50 && right_move.1 > 50);
    }
}
