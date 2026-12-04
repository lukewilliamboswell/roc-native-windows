//! Control-local micro-transitions backed by `WM_TIMER` (~16ms tick, 120ms cubic
//! ease-out). Strictly gated on `SPI_GETCLIENTAREAANIMATION`, `!crate::spec_active()`,
//! and `!high_contrast`, and auto-cleaned on completion and `WM_NCDESTROY`.

use crate::style::native::mix_color;
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::System::SystemInformation::GetTickCount64;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    KillTimer, SPI_GETCLIENTAREAANIMATION, SetTimer, SystemParametersInfoW, WM_NCDESTROY, WM_TIMER,
};

const MOTION_SUBCLASS_ID: usize = 0x4D4F_544E;
pub(crate) const MOTION_TIMER_ID: usize = 0x524D_4F54;
const TICK_MS: u32 = 16;
pub(crate) const DURATION_MS: u64 = 120;

#[derive(Clone, Copy, PartialEq)]
enum Value {
    Scalar(f32),
    Span(f32, f32),
    Color(COLORREF),
}

#[derive(Clone, Copy)]
struct Track {
    from: Value,
    to: Value,
    start_ms: u64,
    active: bool,
}

impl Track {
    fn settled(value: Value) -> Self {
        Self {
            from: value,
            to: value,
            start_ms: 0,
            active: false,
        }
    }

    fn current(&self, now: u64) -> (Value, bool) {
        if !self.active {
            return (self.to, false);
        }
        let elapsed = now.saturating_sub(self.start_ms);
        if elapsed >= DURATION_MS {
            return (self.to, false);
        }
        let progress = ease_out_cubic(elapsed as f32 / DURATION_MS as f32);
        let value = match (self.from, self.to) {
            (Value::Scalar(a), Value::Scalar(b)) => Value::Scalar(a + (b - a) * progress),
            (Value::Span(al, ar), Value::Span(bl, br)) => {
                Value::Span(al + (bl - al) * progress, ar + (br - ar) * progress)
            }
            (Value::Color(a), Value::Color(b)) => Value::Color(mix_color(a, b, progress)),
            (_, target) => target,
        };
        (value, true)
    }
}

thread_local! {
    static TRACKS: RefCell<HashMap<usize, Track>> = RefCell::new(HashMap::new());
    static CACHED_SPI: Cell<Option<bool>> = const { Cell::new(None) };
    #[cfg(test)]
    static TEST_ENABLED: Cell<Option<bool>> = const { Cell::new(None) };
    #[cfg(test)]
    static TEST_CLOCK: Cell<Option<u64>> = const { Cell::new(None) };
}

/// Cubic ease-out curve (`1 - (1 - t)^3`), clamped to `0.0..=1.0`.
pub(crate) fn ease_out_cubic(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    let inv = 1.0 - t;
    1.0 - inv * inv * inv
}

/// Forget the cached `SPI_GETCLIENTAREAANIMATION` setting after `WM_SETTINGCHANGE`.
pub(crate) fn system_changed() {
    CACHED_SPI.set(None);
}

fn now_ms() -> u64 {
    #[cfg(test)]
    if let Some(clock) = TEST_CLOCK.get() {
        return clock;
    }
    // SAFETY: GetTickCount64 has no preconditions.
    unsafe { GetTickCount64() }
}

/// Whether micro-transitions are allowed right now (`SPI_GETCLIENTAREAANIMATION`,
/// not in spec mode, and caller is outside High Contrast).
pub(crate) fn enabled(high_contrast: bool) -> bool {
    if high_contrast || crate::spec_active() {
        return false;
    }
    #[cfg(test)]
    if let Some(override_enabled) = TEST_ENABLED.get() {
        return override_enabled;
    }
    if let Some(cached) = CACHED_SPI.get() {
        return cached;
    }
    let mut allowed = 1i32;
    // SAFETY: SPI_GETCLIENTAREAANIMATION writes one Win32 BOOL.
    let ok = unsafe {
        SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            (&mut allowed as *mut i32).cast(),
            0,
        )
    };
    let result = ok == 0 || allowed != 0;
    CACHED_SPI.set(Some(result));
    result
}

/// Animate a scalar (`0.0..=1.0`, e.g., toggle switch progress).
pub(crate) fn scalar(hwnd: HWND, target: f32, high_contrast: bool) -> f32 {
    match step(hwnd, Value::Scalar(target), high_contrast) {
        Value::Scalar(value) => value,
        _ => target,
    }
}

/// Animate a horizontal span `(left, right)` (e.g., underline tab indicator).
pub(crate) fn span(hwnd: HWND, left: f32, right: f32, high_contrast: bool) -> (f32, f32) {
    match step(hwnd, Value::Span(left, right), high_contrast) {
        Value::Span(l, r) => (l, r),
        _ => (left, right),
    }
}

/// Animate a `COLORREF` fill blend (e.g., Fluent push button hover/pressed).
pub(crate) fn color(hwnd: HWND, target: COLORREF, high_contrast: bool) -> COLORREF {
    match step(hwnd, Value::Color(target), high_contrast) {
        Value::Color(c) => c,
        _ => target,
    }
}

fn step(hwnd: HWND, target: Value, high_contrast: bool) -> Value {
    if hwnd.is_null() {
        return target;
    }
    if !enabled(high_contrast) {
        cleanup(hwnd);
        return target;
    }
    let now = now_ms();
    let key = hwnd as usize;
    let mut start_timer = false;
    let mut stop_timer = false;
    let current = TRACKS.with(|tracks| {
        let mut tracks = tracks.borrow_mut();
        let Some(track) = tracks.get_mut(&key) else {
            tracks.insert(key, Track::settled(target));
            return target;
        };
        let (value, still_running) = track.current(now);
        if track.active && !still_running {
            track.active = false;
            track.from = track.to;
            stop_timer = true;
        }
        if track.to != target {
            if value == target {
                *track = Track::settled(target);
                if track.active {
                    stop_timer = true;
                }
            } else {
                track.from = value;
                track.to = target;
                track.start_ms = now;
                let was_active = track.active;
                track.active = true;
                if !was_active {
                    start_timer = true;
                }
                stop_timer = false;
            }
        }
        value
    });
    if start_timer {
        arm_timer(hwnd);
    } else if stop_timer {
        // SAFETY: `hwnd` is a live control on this UI thread.
        unsafe { KillTimer(hwnd, MOTION_TIMER_ID) };
    }
    current
}

fn arm_timer(hwnd: HWND) {
    // SAFETY: `hwnd` belongs to this UI thread; SetWindowSubclass is idempotent
    // for a given (proc, id) pair, and SetTimer replaces any prior timer of the same id.
    unsafe {
        SetWindowSubclass(hwnd, Some(motion_proc), MOTION_SUBCLASS_ID, 0);
        SetTimer(hwnd, MOTION_TIMER_ID, TICK_MS, None);
    }
}

/// Kill any active motion timer and remove tracked state for `hwnd`.
pub(crate) fn cleanup(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    let was_active = TRACKS.with(|tracks| {
        tracks
            .borrow_mut()
            .remove(&(hwnd as usize))
            .is_some_and(|track| track.active)
    });
    if was_active {
        // SAFETY: KillTimer tolerates a window whose timer was already stopped.
        unsafe { KillTimer(hwnd, MOTION_TIMER_ID) };
    }
}

fn on_timer(hwnd: HWND) {
    let now = now_ms();
    let key = hwnd as usize;
    let kill = TRACKS.with(|tracks| {
        let mut tracks = tracks.borrow_mut();
        let Some(track) = tracks.get_mut(&key) else {
            return true;
        };
        if !track.active {
            return true;
        }
        if now.saturating_sub(track.start_ms) >= DURATION_MS {
            track.active = false;
            track.from = track.to;
            return true;
        }
        false
    });
    if kill {
        // SAFETY: `hwnd` is a live control on this UI thread.
        unsafe { KillTimer(hwnd, MOTION_TIMER_ID) };
    }
    crate::native::invalidate(hwnd, false);
}

unsafe extern "system" fn motion_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Windows invokes this on the UI thread with valid payloads.
    unsafe {
        if message == WM_NCDESTROY {
            cleanup(hwnd);
            RemoveWindowSubclass(hwnd, Some(motion_proc), id);
        } else if message == WM_TIMER && wparam == MOTION_TIMER_ID {
            on_timer(hwnd);
            return 0;
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

#[cfg(test)]
pub(crate) fn set_enabled_for_test(override_enabled: Option<bool>) {
    TEST_ENABLED.set(override_enabled);
}

#[cfg(test)]
pub(crate) fn set_clock_for_test(now: Option<u64>) {
    TEST_CLOCK.set(now);
}

#[cfg(test)]
pub(crate) fn is_animating(hwnd: HWND) -> bool {
    TRACKS.with(|tracks| {
        tracks
            .borrow()
            .get(&(hwnd as usize))
            .is_some_and(|track| track.active)
    })
}

/// Whether any control on this thread is still mid-transition.
#[cfg(test)]
pub(crate) fn any_animating() -> bool {
    TRACKS.with(|tracks| tracks.borrow().values().any(|track| track.active))
}

#[cfg(test)]
pub(crate) fn has_entry(hwnd: HWND) -> bool {
    TRACKS.with(|tracks| tracks.borrow().contains_key(&(hwnd as usize)))
}
