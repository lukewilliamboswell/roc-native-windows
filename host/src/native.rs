//! Counted wrappers for the Win32 calls that move, repaint, recolour or
//! allocate. `host/clippy.toml` forbids calling the raw functions anywhere
//! else, so every such call shows up in `crate::work`.
//!
//! While tracing (tests and spec runs), the wrappers also keep a shadow of
//! the last value each one wrote per HWND, to count writes that change
//! nothing.
#![allow(clippy::disallowed_methods)]

use crate::work::{self, Op, Span, count, touch, tracing};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::ptr::null;
use windows_sys::Win32::Foundation::{COLORREF, HANDLE, HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Dwm::DwmSetWindowAttribute;
use windows_sys::Win32::Graphics::Gdi::{
    CreateFontIndirectW, CreateSolidBrush, DT_CALCRECT, DeleteObject, DrawTextW, HBRUSH, HDC,
    HFONT, HGDIOBJ, InvalidateRect, LOGFONTW, RDW_ALLCHILDREN, RDW_ERASE, RDW_FRAME,
    RDW_INVALIDATE, RedrawWindow,
};
use windows_sys::Win32::UI::Controls::SetScrollInfo;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GWL_STYLE, GetParent, GetWindowLongPtrW, SCROLLINFO, SWP_FRAMECHANGED, SendMessageW, SetPropW,
    SetWindowPos, SetWindowTextW, WM_SETFONT, WS_CHILD, WS_VISIBLE,
};
use windows_sys::core::PCWSTR;

#[derive(Default)]
struct Shadow {
    position: Option<(usize, i32, i32, i32, i32, u32)>,
    text: Option<u64>,
    dwm: BTreeMap<u32, u32>,
}

thread_local! {
    static SHADOW: RefCell<BTreeMap<usize, Shadow>> = const { RefCell::new(BTreeMap::new()) };
    static FONT_EPOCH: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    static COVERED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Run `f` with whole-window invalidations skipped when `covered`: the
/// caller has redrawn, or is about to redraw, the window and every child,
/// and no paint can run before that redraw does.
pub(crate) fn covered<R>(covered: bool, f: impl FnOnce() -> R) -> R {
    let outer = COVERED.with(|cell| cell.replace(covered));
    let result = f();
    COVERED.with(|cell| cell.set(outer));
    result
}

fn shadow(hwnd: HWND, update: impl FnOnce(&mut Shadow)) {
    if tracing() {
        SHADOW.with(|shadow| update(shadow.borrow_mut().entry(hwnd as usize).or_default()));
    }
}

/// Reset thread-local tracing shadow state between native unit tests.
#[cfg(test)]
pub(crate) fn clear_test_state() {
    SHADOW.with(|shadow| shadow.borrow_mut().clear());
}

fn record_window_pos(hwnd: HWND, after: HWND, x: i32, y: i32, width: i32, height: i32, flags: u32) {
    touch(Op::SetWindowPos, hwnd as usize);
    if flags & SWP_FRAMECHANGED != 0 {
        count(Op::FrameChanged);
    }
    shadow(hwnd, |shadow| {
        let next = Some((after as usize, x, y, width, height, flags));
        if shadow.position == next {
            count(Op::SetWindowPosRedundant);
        }
        shadow.position = next;
    });
}

pub(crate) fn set_window_pos(
    hwnd: HWND,
    after: HWND,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    flags: u32,
) -> bool {
    let _span = work::span(Span::WindowPos);
    record_window_pos(hwnd, after, x, y, width, height, flags);
    // SAFETY: The caller passes live HWNDs owned by this thread.
    unsafe { SetWindowPos(hwnd, after, x, y, width, height, flags) != 0 }
}

/// Count every `WM_PAINT` that reaches `hwnd`'s own window procedure as a
/// `paint` (`work::paint`), however it was sent.
pub(crate) fn count_paints(hwnd: HWND) {
    use windows_sys::Win32::UI::Shell::SetWindowSubclass;
    // SAFETY: The callback is static and the window belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(paint_counter), 0x5043, 0) };
}

unsafe extern "system" fn paint_counter(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_NCDESTROY, WM_PAINT};
    let _paint = (message == WM_PAINT).then(|| work::paint(hwnd as usize));
    // SAFETY: Windows calls this on the window's thread with its payloads.
    unsafe {
        if message == WM_NCDESTROY {
            RemoveWindowSubclass(hwnd, Some(paint_counter), id);
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

/// Top-level windows whose visibility the app and Windows disagree on.
#[derive(Default)]
struct TopLevels {
    /// Shown as far as the app knows, but kept hidden by whatever drives it.
    driven: Vec<usize>,
}

thread_local! {
    static TOP_LEVELS: RefCell<TopLevels> = RefCell::new(TopLevels::default());
}

/// Record that the app shows top-level `hwnd`, or no longer has it, while
/// a driver keeps it hidden.
pub(crate) fn shown_by_app(hwnd: HWND, shown: bool) {
    TOP_LEVELS.with(|top| {
        let mut top = top.borrow_mut();
        top.driven.retain(|&at| at != hwnd as usize);
        if shown {
            top.driven.push(hwnd as usize);
        }
    });
}

fn style_visible(hwnd: HWND) -> bool {
    // SAFETY: A live window on this thread; a destroyed one reads 0.
    unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VISIBLE != 0 }
}

fn top_level_shown(hwnd: HWND) -> bool {
    style_visible(hwnd) || TOP_LEVELS.with(|top| top.borrow().driven.contains(&(hwnd as usize)))
}

fn on_screen(hwnd: HWND) -> bool {
    let mut at = hwnd;
    while !at.is_null() {
        // SAFETY: A live window on this thread; a destroyed one reads 0.
        if unsafe { GetWindowLongPtrW(at, GWL_STYLE) } as u32 & WS_CHILD == 0 {
            return top_level_shown(at);
        }
        if !style_visible(at) {
            return false;
        }
        // SAFETY: As above; a child's parent is a live window or null.
        at = unsafe { GetParent(at) };
    }
    true
}

struct Deferred {
    hwnd: HWND,
    erase: bool,
    frame: bool,
}

thread_local! {
    static DEFERRED: RefCell<Vec<Deferred>> = const { RefCell::new(Vec::new()) };
}

const DEFER_PAINTS: usize = 0x4446;

unsafe extern "system" fn deferring(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_ERASEBKGND, WM_NCDESTROY, WM_NCPAINT, WM_PAINT,
    };
    let mark = |erase: bool| {
        DEFERRED.with(|deferred| {
            if let Some(at) = deferred.borrow_mut().iter_mut().find(|at| at.hwnd == hwnd) {
                if erase {
                    at.erase = true;
                } else {
                    at.frame = true;
                }
            }
        });
    };
    match message {
        WM_PAINT => return 0,
        WM_ERASEBKGND => {
            mark(true);
            return 0;
        }
        WM_NCPAINT => {
            mark(false);
            return 0;
        }
        WM_NCDESTROY => {
            DEFERRED.with(|deferred| deferred.borrow_mut().retain(|at| at.hwnd != hwnd));
            // SAFETY: Removing this subclass from the window it is on.
            unsafe { RemoveWindowSubclass(hwnd, Some(deferring), id) };
        }
        _ => {}
    }
    // SAFETY: Windows calls this on the window's thread with its payloads.
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

/// Defer synchronous `WM_PAINT`, `WM_ERASEBKGND`, and `WM_NCPAINT` sent to
/// `hwnd` while `f` runs (for example `SB_SETTEXTW` / `SB_SETPARTS` on a
/// status bar, which call `UpdateWindow` synchronously).
pub(crate) fn defer_paints_during<R>(hwnd: HWND, f: impl FnOnce() -> R) -> R {
    use windows_sys::Win32::UI::Shell::{RemoveWindowSubclass, SetWindowSubclass};
    if hwnd.is_null() || !on_screen(hwnd) {
        return f();
    }
    let installed = DEFERRED.with(|deferred| {
        let mut deferred = deferred.borrow_mut();
        if deferred.iter().any(|at| at.hwnd == hwnd) {
            false
        } else {
            deferred.push(Deferred {
                hwnd,
                erase: false,
                frame: false,
            });
            true
        }
    });
    if !installed {
        return f();
    }
    struct Guard(HWND);
    impl Drop for Guard {
        fn drop(&mut self) {
            let entry = DEFERRED.with(|deferred| {
                let mut deferred = deferred.borrow_mut();
                deferred
                    .iter()
                    .position(|at| at.hwnd == self.0)
                    .map(|index| deferred.swap_remove(index))
            });
            if let Some(at) = entry {
                // SAFETY: The subclass was installed on this thread and the window is still live.
                unsafe { RemoveWindowSubclass(at.hwnd, Some(deferring), DEFER_PAINTS) };
                let flags =
                    (if at.erase { RDW_ERASE } else { 0 }) | if at.frame { RDW_FRAME } else { 0 };
                if flags != 0 && on_screen(at.hwnd) && !COVERED.with(std::cell::Cell::get) {
                    redraw(at.hwnd, RDW_INVALIDATE | flags);
                }
            }
        }
    }
    // SAFETY: Static callback installed on a live window owned by this thread.
    unsafe { SetWindowSubclass(hwnd, Some(deferring), DEFER_PAINTS, 0) };
    let _guard = Guard(hwnd);
    f()
}

/// Invalidate the whole client area, erasing first when `erase` is set.
pub(crate) fn invalidate(hwnd: HWND, erase: bool) -> bool {
    if COVERED.with(std::cell::Cell::get) || !on_screen(hwnd) {
        return true;
    }
    touch(
        if erase {
            Op::InvalidateErase
        } else {
            Op::Invalidate
        },
        hwnd as usize,
    );
    // SAFETY: A null rectangle names the whole client area.
    unsafe { InvalidateRect(hwnd, null(), i32::from(erase)) != 0 }
}

/// `RedrawWindow` over the whole window.
pub(crate) fn redraw(hwnd: HWND, flags: u32) -> bool {
    touch(Op::Redraw, hwnd as usize);
    if flags & RDW_ERASE != 0 {
        count(Op::RedrawErase);
    }
    if flags & RDW_FRAME != 0 {
        count(Op::RedrawFrame);
    }
    if flags & RDW_ALLCHILDREN != 0 {
        count(Op::RedrawAllChildren);
    }
    // SAFETY: Null update region names the whole window.
    unsafe { RedrawWindow(hwnd, null(), std::ptr::null_mut(), flags) != 0 }
}

/// Set a window's text from a NUL-terminated UTF-16 string.
pub(crate) fn set_text(hwnd: HWND, text: &[u16]) -> bool {
    debug_assert_eq!(text.last(), Some(&0));
    touch(Op::SetText, hwnd as usize);
    shadow(hwnd, |shadow| {
        use std::hash::{Hash, Hasher};
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        text.hash(&mut hasher);
        let next = Some(hasher.finish());
        if shadow.text == next {
            count(Op::SetTextRedundant);
        }
        shadow.text = next;
    });
    // SAFETY: The string is terminated and read before the call returns.
    unsafe { SetWindowTextW(hwnd, text.as_ptr()) != 0 }
}

pub(crate) fn dwm_set_dword(hwnd: HWND, attribute: u32, value: u32) -> bool {
    touch(Op::DwmSet, hwnd as usize);
    shadow(hwnd, |shadow| {
        if shadow.dwm.insert(attribute, value) == Some(value) {
            count(Op::DwmSetRedundant);
        }
    });
    // SAFETY: DWM copies the four-byte value before returning.
    unsafe {
        DwmSetWindowAttribute(hwnd, attribute, (&value as *const u32).cast::<c_void>(), 4) >= 0
    }
}

/// `WM_SETFONT`, which remeasures and, with `redraw`, repaints a control.
pub(crate) fn set_font(hwnd: HWND, font: HFONT, redraw: bool) {
    touch(Op::SetFont, hwnd as usize);
    // SAFETY: The font outlives the control's use of it.
    unsafe { SendMessageW(hwnd, WM_SETFONT, font as usize, isize::from(redraw)) };
}

pub(crate) fn create_solid_brush(color: COLORREF) -> HBRUSH {
    count(Op::CreateBrush);
    // SAFETY: CreateSolidBrush has no pointer arguments.
    unsafe { CreateSolidBrush(color) }
}

pub(crate) fn create_font(metrics: &LOGFONTW) -> HFONT {
    count(Op::CreateFont);
    FONT_EPOCH.with(|epoch| epoch.set(epoch.get() + 1));
    // SAFETY: The metrics are read before the call returns.
    unsafe { CreateFontIndirectW(metrics) }
}

pub(crate) fn font_epoch() -> u64 {
    FONT_EPOCH.with(std::cell::Cell::get)
}

pub(crate) fn restore_font_epoch(epoch: u64) {
    FONT_EPOCH.with(|current| current.set(epoch));
}

pub(crate) fn delete_object(object: HGDIOBJ) -> bool {
    count(Op::DeleteObject);
    // SAFETY: The caller owns the object and no DC still selects it.
    unsafe { DeleteObject(object) != 0 }
}

pub(crate) fn set_scroll_info(hwnd: HWND, bar: i32, info: &SCROLLINFO, redraw: bool) -> i32 {
    touch(Op::SetScrollInfo, hwnd as usize);
    // SAFETY: The info is fully initialised and read before returning.
    unsafe { SetScrollInfo(hwnd, bar, info, i32::from(redraw)) }
}

pub(crate) fn set_prop(hwnd: HWND, name: PCWSTR, value: HANDLE) -> bool {
    touch(Op::SetProp, hwnd as usize);
    // SAFETY: The name is a static terminated string.
    unsafe { SetPropW(hwnd, name, value) != 0 }
}

/// `DrawTextW` with a terminated string or an explicit length. Measuring
/// (`DT_CALCRECT`) is counted; painting is not.
///
/// # Safety
/// `text` must point to `length` UTF-16 units, or be terminated when
/// `length` is -1, and `dc` must be a live device context.
pub(crate) unsafe fn draw_text(
    dc: HDC,
    text: PCWSTR,
    length: i32,
    rect: &mut RECT,
    format: u32,
) -> i32 {
    if format & DT_CALCRECT != 0 {
        count(Op::MeasureText);
    }
    // SAFETY: Upheld by the caller.
    unsafe { DrawTextW(dc, text, length, rect, format) }
}

/// The GDI and USER objects this process holds, from `GetGuiResources`.
pub(crate) fn gui_handles() -> (u32, u32) {
    use windows_sys::Win32::System::Threading::{
        GR_GDIOBJECTS, GR_USEROBJECTS, GetCurrentProcess, GetGuiResources,
    };
    // SAFETY: The pseudo-handle names this process and needs no closing.
    unsafe {
        let process = GetCurrentProcess();
        (
            GetGuiResources(process, GR_GDIOBJECTS),
            GetGuiResources(process, GR_USEROBJECTS),
        )
    }
}

/// The process's peak working set in bytes, or 0 when Windows will not say.
pub(crate) fn peak_working_set() -> u64 {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut counters = PROCESS_MEMORY_COUNTERS {
        cb: size_of::<PROCESS_MEMORY_COUNTERS>() as u32,
        ..Default::default()
    };
    // SAFETY: The record is writable and its size is passed with it.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, counters.cb) };
    if ok != 0 {
        counters.PeakWorkingSetSize as u64
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::win32::wide;
    use crate::work::measure;
    use windows_sys::Win32::UI::WindowsAndMessaging::{SWP_NOACTIVATE, SWP_NOZORDER};

    #[test]
    fn shadow_counts_redundant_writes_and_forgets_on_reset() {
        crate::window::register_test_class();
        crate::work::begin_tracing();
        clear_test_state();
        let window = crate::window::create_window("shadow-test").unwrap();
        let hwnd = window.0;
        let text = wide("Shadowed");

        let (_, first) = measure(|| {
            set_text(hwnd, &text);
            set_window_pos(
                hwnd,
                std::ptr::null_mut(),
                4,
                6,
                100,
                40,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
            dwm_set_dword(hwnd, 20, 1);
        });
        assert_eq!(first.get(Op::SetTextRedundant), 0);
        assert_eq!(first.get(Op::SetWindowPosRedundant), 0);
        assert_eq!(first.get(Op::DwmSetRedundant), 0);

        let (_, second) = measure(|| {
            set_text(hwnd, &text);
            set_window_pos(
                hwnd,
                std::ptr::null_mut(),
                4,
                6,
                100,
                40,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
            dwm_set_dword(hwnd, 20, 1);
        });
        assert_eq!(second.get(Op::SetTextRedundant), 1);
        assert_eq!(second.get(Op::SetWindowPosRedundant), 1);
        assert_eq!(second.get(Op::DwmSetRedundant), 1);

        clear_test_state();
        let (_, reset) = measure(|| {
            set_text(hwnd, &text);
            dwm_set_dword(hwnd, 20, 1);
        });
        assert_eq!(reset.get(Op::SetTextRedundant), 0);
        assert_eq!(reset.get(Op::DwmSetRedundant), 0);
    }

    #[test]
    fn covered_skips_whole_window_invalidations() {
        crate::window::register_test_class();
        let window = crate::window::create_window("covered-test").unwrap();
        shown_by_app(window.0, true);
        let (_, uncovered) = measure(|| {
            invalidate(window.0, false);
        });
        assert_eq!(uncovered.get(Op::Invalidate), 1);
        let (_, skipped) = measure(|| {
            covered(true, || invalidate(window.0, false));
        });
        assert_eq!(skipped.get(Op::Invalidate), 0);
        shown_by_app(window.0, false);
    }
}
