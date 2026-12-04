//! Interactive Win32 splitter bar for `Ui.split_pane`.
//!
//! Renders a subtle 1px hairline at rest inside a 6-DIP hit target, highlights
//! with an accent pill/line on hover and drag, switches to `IDC_SIZEWE` /
//! `IDC_SIZENS`, supports smooth pointer dragging and keyboard nudging
//! (`WS_TABSTOP`, Left/Right or Up/Down by 16 DIP, Home/End to min/max).

use crate::Result;
use crate::layout::scale;
use crate::native;
use crate::style::native::{Canvas, SplitterColors, buffered};
use crate::win32::{SPLIT_PANE_CHANGED, last_error};
use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::Once;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Controls::WM_MOUSELEAVE;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetFocus, ReleaseCapture, SetCapture, SetFocus, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
    VK_DOWN, VK_END, VK_HOME, VK_LEFT, VK_RIGHT, VK_UP,
};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

const SPLIT_BAR_CLASS: PCWSTR = w!("RocSplitBar");
static REGISTER: Once = Once::new();
const KEYBOARD_STEP_DIP: i32 = 16;

#[derive(Clone, Copy, Debug)]
struct SplitData {
    vertical: bool,
    primary_dip: i32,
    initial_primary: i32,
    user_adjusted: bool,
    min_primary: i32,
    min_secondary: i32,
    total_px: i32,
    dpi: u32,
    colors: SplitterColors,
    hovered: bool,
    dragging: bool,
    drag_start_coord: i32,
    drag_start_primary_px: i32,
}

impl Default for SplitData {
    fn default() -> Self {
        Self {
            vertical: false,
            primary_dip: 260,
            initial_primary: 260,
            user_adjusted: false,
            min_primary: 140,
            min_secondary: 180,
            total_px: 0,
            dpi: 96,
            colors: SplitterColors::default(),
            hovered: false,
            dragging: false,
            drag_start_coord: 0,
            drag_start_primary_px: 0,
        }
    }
}

impl SplitData {
    fn px_to_dip(&self, px: i32) -> i32 {
        let dpi = i64::from(self.dpi.max(96));
        ((i64::from(px) * 96 + dpi / 2) / dpi) as i32
    }

    fn clamp_primary_px(&self, desired_px: i32) -> i32 {
        let total = self.total_px.max(2);
        let min_p = scale(self.dpi, self.min_primary.clamp(0, 4096));
        let min_s = scale(self.dpi, self.min_secondary.clamp(0, 4096));
        if min_p.saturating_add(min_s) <= total {
            desired_px.clamp(min_p, total - min_s)
        } else {
            let denom = min_p.saturating_add(min_s).max(1);
            ((i64::from(total) * i64::from(min_p.max(1))) / i64::from(denom))
                .clamp(1, i64::from((total - 1).max(1))) as i32
        }
    }

    fn bounds_dip(&self) -> (i32, i32) {
        let min_p = self.min_primary.clamp(0, 4096);
        let min_s = self.min_secondary.clamp(0, 4096);
        if self.total_px <= 0 {
            return (min_p, min_p.max(self.primary_dip));
        }
        let total_dip = self.px_to_dip(self.total_px);
        if min_p + min_s <= total_dip {
            (min_p, total_dip - min_s)
        } else {
            let clamped = self.px_to_dip(self.clamp_primary_px(scale(self.dpi, self.primary_dip)));
            (clamped, clamped)
        }
    }
}

thread_local! {
    static SPLIT_BARS: RefCell<HashMap<usize, SplitData>> = RefCell::new(HashMap::new());
}

fn ensure_class() -> Result<()> {
    let mut err: Option<String> = None;
    REGISTER.call_once(|| {
        // SAFETY: RegisterClassExW copies the class description.
        unsafe {
            let instance = GetModuleHandleW(null());
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(split_bar_proc),
                hInstance: instance,
                hCursor: LoadCursorW(null_mut(), IDC_SIZEWE),
                lpszClassName: SPLIT_BAR_CLASS,
                ..WNDCLASSEXW::default()
            };
            if RegisterClassExW(&wc) == 0 {
                let code = std::io::Error::last_os_error();
                if code.raw_os_error() != Some(1410) {
                    err = Some(format!("register split bar class: {code}"));
                }
            }
        }
    });
    match err {
        Some(msg) => Err(msg),
        None => Ok(()),
    }
}

pub(crate) struct SplitPane {
    hwnd: HWND,
}

impl SplitPane {
    pub(crate) fn create(parent: HWND) -> Result<(HWND, Self)> {
        ensure_class()?;
        // SAFETY: `parent` is live on this UI thread and `SPLIT_BAR_CLASS` is registered.
        let hwnd = unsafe {
            CreateWindowExW(
                0,
                SPLIT_BAR_CLASS,
                w!(""),
                WS_CHILD | WS_CLIPSIBLINGS | WS_TABSTOP,
                0,
                0,
                0,
                0,
                parent,
                null_mut(),
                GetModuleHandleW(null()),
                null::<c_void>(),
            )
        };
        if hwnd.is_null() {
            return Err(last_error("create split pane bar"));
        }
        SPLIT_BARS.with(|map| {
            map.borrow_mut().insert(hwnd as usize, SplitData::default());
        });
        Ok((hwnd, Self { hwnd }))
    }

    pub(crate) fn sync(
        &self,
        vertical: bool,
        initial_primary: i32,
        min_primary: i32,
        min_secondary: i32,
        dpi: u32,
    ) {
        SPLIT_BARS.with(|map| {
            let mut map = map.borrow_mut();
            let data = map.entry(self.hwnd as usize).or_default();
            let orient_changed = data.vertical != vertical;
            data.vertical = vertical;
            data.min_primary = min_primary;
            data.min_secondary = min_secondary;
            data.dpi = dpi.max(96);
            if !data.user_adjusted || orient_changed {
                data.primary_dip = initial_primary;
                data.initial_primary = initial_primary;
                if orient_changed {
                    data.user_adjusted = false;
                }
            } else if data.initial_primary != initial_primary {
                data.initial_primary = initial_primary;
            }
        });
    }

    pub(crate) fn set_colors(&self, colors: SplitterColors) {
        let changed = SPLIT_BARS.with(|map| {
            let mut map = map.borrow_mut();
            let data = map.entry(self.hwnd as usize).or_default();
            if data.colors != colors {
                data.colors = colors;
                true
            } else {
                false
            }
        });
        if changed {
            native::invalidate(self.hwnd, false);
        }
    }

    pub(crate) fn set_extent(&self, total_px: i32, dpi: u32) {
        SPLIT_BARS.with(|map| {
            let mut map = map.borrow_mut();
            let data = map.entry(self.hwnd as usize).or_default();
            data.total_px = total_px;
            data.dpi = dpi.max(96);
        });
    }

    pub(crate) fn primary_dip(&self) -> i32 {
        SPLIT_BARS.with(|map| {
            map.borrow()
                .get(&(self.hwnd as usize))
                .map_or(260, |d| d.primary_dip)
        })
    }

    #[cfg(test)]
    pub(crate) fn set_primary_dip(&self, dip: i32) {
        SPLIT_BARS.with(|map| {
            let mut map = map.borrow_mut();
            let data = map.entry(self.hwnd as usize).or_default();
            let (min_d, max_d) = data.bounds_dip();
            data.primary_dip = dip.clamp(min_d, max_d);
            data.user_adjusted = true;
        });
    }
}

impl Drop for SplitPane {
    fn drop(&mut self) {
        SPLIT_BARS.with(|map| {
            map.borrow_mut().remove(&(self.hwnd as usize));
        });
    }
}

fn notify_changed(hwnd: HWND) {
    // SAFETY: `hwnd` is a live splitter bar on this UI thread.
    unsafe {
        let root = GetAncestor(hwnd, GA_ROOT);
        if !root.is_null() {
            PostMessageW(root, SPLIT_PANE_CHANGED, 0, hwnd as LPARAM);
        }
    }
}

/// The screen point of a mouse message to the bar. Its client coordinates
/// are relative to where the bar was when the message was read, which is
/// where it still is while the message is handled.
fn screen_point(hwnd: HWND, lparam: LPARAM) -> POINT {
    let mut pt = POINT {
        x: i32::from((lparam & 0xffff) as u16 as i16),
        y: i32::from(((lparam >> 16) & 0xffff) as u16 as i16),
    };
    // SAFETY: `hwnd` is a live splitter bar on this UI thread.
    unsafe { ClientToScreen(hwnd, &mut pt) };
    pt
}

unsafe fn paint_bar(hwnd: HWND, dc: HDC) {
    let Some(data) = SPLIT_BARS.with(|map| map.borrow().get(&(hwnd as usize)).copied()) else {
        return;
    };
    let mut rect = RECT::default();
    // SAFETY: `hwnd` and `dc` are live for this paint cycle.
    unsafe { GetClientRect(hwnd, &mut rect) };
    let width = rect.right - rect.left;
    let height = rect.bottom - rect.top;
    if width <= 0 || height <= 0 {
        return;
    }
    let focused = unsafe { GetFocus() == hwnd };
    let active = data.hovered || data.dragging;
    let colors = data.colors;

    let bg = native::create_solid_brush(colors.background);
    // SAFETY: `dc` is live and `bg` is deleted immediately after use.
    unsafe { FillRect(dc, &rect, bg) };
    native::delete_object(bg);

    let line_color = if active {
        colors.accent
    } else {
        colors.hairline
    };
    let line_rect = if !data.vertical {
        let cx = rect.left + width / 2;
        RECT {
            left: cx,
            top: rect.top,
            right: (cx + if active { 2 } else { 1 }).min(rect.right),
            bottom: rect.bottom,
        }
    } else {
        let cy = rect.top + height / 2;
        RECT {
            left: rect.left,
            top: cy,
            right: rect.right,
            bottom: (cy + if active { 2 } else { 1 }).min(rect.bottom),
        }
    };
    let line_brush = native::create_solid_brush(line_color);
    // SAFETY: `dc` is live and `line_brush` is deleted immediately after use.
    unsafe { FillRect(dc, &line_rect, line_brush) };
    native::delete_object(line_brush);

    if active && !colors.high_contrast {
        let pill_len = scale(data.dpi, 32);
        let pill_thick = scale(data.dpi, 4).max(3);
        let pill = if !data.vertical {
            let len = pill_len.min((height - 4).max(4));
            let thick = pill_thick.min(width);
            let left = rect.left + (width - thick) / 2;
            let top = rect.top + (height - len) / 2;
            RECT {
                left,
                top,
                right: left + thick,
                bottom: top + len,
            }
        } else {
            let len = pill_len.min((width - 4).max(4));
            let thick = pill_thick.min(height);
            let left = rect.left + (width - len) / 2;
            let top = rect.top + (height - thick) / 2;
            RECT {
                left,
                top,
                right: left + len,
                bottom: top + thick,
            }
        };
        let mut canvas = Canvas::new(pill, colors.background);
        let radius = ((pill.right - pill.left).min(pill.bottom - pill.top) as f32) / 2.0;
        canvas.fill(pill, radius, colors.accent);
        let pw = pill.right - pill.left;
        let ph = pill.bottom - pill.top;
        if pw > 0 && ph > 0 {
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: pw,
                    biHeight: -ph,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    ..BITMAPINFOHEADER::default()
                },
                ..BITMAPINFO::default()
            };
            canvas.with_bgr(|pixels| {
                // SAFETY: `pixels` holds `pw * ph` 32-bit BGR pixels matching `info`.
                unsafe {
                    StretchDIBits(
                        dc,
                        pill.left,
                        pill.top,
                        pw,
                        ph,
                        0,
                        0,
                        pw,
                        ph,
                        pixels.as_ptr().cast(),
                        &info,
                        DIB_RGB_COLORS,
                        SRCCOPY,
                    );
                }
            });
        }
    }

    if focused {
        let mut focus_rect = rect;
        if width > 2 {
            focus_rect.left += 1;
            focus_rect.right -= 1;
        }
        if height > 2 {
            focus_rect.top += 1;
            focus_rect.bottom -= 1;
        }
        // SAFETY: `dc` and `focus_rect` are valid.
        unsafe { DrawFocusRect(dc, &focus_rect) };
    }
}

unsafe extern "system" fn split_bar_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    // SAFETY: Standard Win32 window procedure on the UI thread.
    unsafe {
        match message {
            WM_ERASEBKGND => return 1,
            WM_SETCURSOR => {
                let vertical = SPLIT_BARS.with(|map| {
                    map.borrow()
                        .get(&(hwnd as usize))
                        .is_some_and(|d| d.vertical)
                });
                let cursor = if vertical { IDC_SIZENS } else { IDC_SIZEWE };
                SetCursor(LoadCursorW(null_mut(), cursor));
                return 1;
            }
            WM_MOUSEMOVE => {
                let mut need_track = false;
                let mut need_invalidate = false;
                let mut changed = false;
                let pt = screen_point(hwnd, lparam);
                SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    let Some(data) = map.get_mut(&(hwnd as usize)) else {
                        return;
                    };
                    if !data.hovered {
                        data.hovered = true;
                        need_track = true;
                        need_invalidate = true;
                    }
                    if data.dragging {
                        let coord = if data.vertical { pt.y } else { pt.x };
                        let delta = coord - data.drag_start_coord;
                        let clamped_px = data.clamp_primary_px(data.drag_start_primary_px + delta);
                        let new_dip = data.px_to_dip(clamped_px);
                        if new_dip != data.primary_dip {
                            data.primary_dip = new_dip;
                            data.user_adjusted = true;
                            changed = true;
                        }
                    }
                });
                if need_track {
                    let mut tme = TRACKMOUSEEVENT {
                        cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                        dwFlags: TME_LEAVE,
                        hwndTrack: hwnd,
                        dwHoverTime: 0,
                    };
                    TrackMouseEvent(&mut tme);
                }
                if need_invalidate {
                    native::invalidate(hwnd, false);
                }
                if changed {
                    notify_changed(hwnd);
                }
                return 0;
            }
            WM_MOUSELEAVE => {
                let changed = SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    map.get_mut(&(hwnd as usize)).is_some_and(|data| {
                        let was = data.hovered;
                        data.hovered = false;
                        was
                    })
                });
                if changed {
                    native::invalidate(hwnd, false);
                }
                return 0;
            }
            WM_LBUTTONDOWN => {
                SetFocus(hwnd);
                SetCapture(hwnd);
                let pt = screen_point(hwnd, lparam);
                SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    if let Some(data) = map.get_mut(&(hwnd as usize)) {
                        data.dragging = true;
                        data.drag_start_coord = if data.vertical { pt.y } else { pt.x };
                        data.drag_start_primary_px =
                            data.clamp_primary_px(scale(data.dpi, data.primary_dip));
                    }
                });
                native::invalidate(hwnd, false);
                return 0;
            }
            WM_LBUTTONUP => {
                let was = SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    map.get_mut(&(hwnd as usize)).is_some_and(|data| {
                        let was = data.dragging;
                        data.dragging = false;
                        was
                    })
                });
                if was {
                    ReleaseCapture();
                    native::invalidate(hwnd, false);
                }
                return 0;
            }
            WM_CAPTURECHANGED | WM_CANCELMODE => {
                let was = SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    map.get_mut(&(hwnd as usize)).is_some_and(|data| {
                        let was = data.dragging;
                        data.dragging = false;
                        was
                    })
                });
                if was {
                    native::invalidate(hwnd, false);
                }
                return 0;
            }
            WM_SETFOCUS | WM_KILLFOCUS => {
                native::invalidate(hwnd, false);
                return 0;
            }
            WM_GETDLGCODE => return DLGC_WANTARROWS as LRESULT,
            WM_KEYDOWN => {
                let key = wparam as u16;
                let changed = SPLIT_BARS.with(|map| {
                    let mut map = map.borrow_mut();
                    let Some(data) = map.get_mut(&(hwnd as usize)) else {
                        return false;
                    };
                    let (min_d, max_d) = data.bounds_dip();
                    let next = match (data.vertical, key) {
                        (false, VK_LEFT) | (true, VK_UP) => {
                            (data.primary_dip - KEYBOARD_STEP_DIP).clamp(min_d, max_d)
                        }
                        (false, VK_RIGHT) | (true, VK_DOWN) => {
                            (data.primary_dip + KEYBOARD_STEP_DIP).clamp(min_d, max_d)
                        }
                        (_, VK_HOME) => min_d,
                        (_, VK_END) => max_d,
                        _ => return false,
                    };
                    if next != data.primary_dip {
                        data.primary_dip = next;
                        data.user_adjusted = true;
                        true
                    } else {
                        false
                    }
                });
                if changed {
                    notify_changed(hwnd);
                    return 0;
                }
            }
            WM_PAINT => {
                let _paint = crate::work::paint(hwnd as usize);
                let mut ps = PAINTSTRUCT::default();
                let dc = BeginPaint(hwnd, &mut ps);
                buffered(hwnd, dc, |target| paint_bar(hwnd, target));
                EndPaint(hwnd, &ps);
                return 0;
            }
            WM_PRINTCLIENT => {
                paint_bar(hwnd, wparam as HDC);
                return 0;
            }
            WM_NCDESTROY => {
                SPLIT_BARS.with(|map| {
                    map.borrow_mut().remove(&(hwnd as usize));
                });
                crate::theme::clear_props(hwnd);
            }
            _ => {}
        }
        DefWindowProcW(hwnd, message, wparam, lparam)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_snapshot::NativeSnapshot;
    use crate::style::{Appearance, native::Palette};
    use crate::test_host::{CONTENT, TestHost};
    use crate::work::{Op, measure};

    const LIGHT: &str = "light;0,120,215;system;system";

    #[test]
    fn split_bar_keyboard_nudges_clamps_paints_without_gdi_leaks_and_cleans_up() {
        crate::window::register_test_class();
        let window = crate::window::create_window("split-unit").unwrap();
        let (hwnd, split) = SplitPane::create(window.0).unwrap();
        split.sync(false, 260, 140, 180, 96);
        split.set_extent(600, 96);
        let appearance = Appearance::parse("dark;0,120,215;system;system").unwrap();
        let palette = Palette::new(&appearance, window.0);
        split.set_colors(palette.splitter(palette.background()));
        native::set_window_pos(
            hwnd,
            null_mut(),
            260,
            0,
            6,
            300,
            SWP_SHOWWINDOW | SWP_NOZORDER,
        );

        // Keyboard right nudges by +16 DIP; Home snaps to min_primary; End snaps to 600 - 180 = 420.
        // SAFETY: Live splitter HWND on this UI thread.
        unsafe {
            SendMessageW(hwnd, WM_KEYDOWN, usize::from(VK_RIGHT), 0);
            assert_eq!(split.primary_dip(), 276);
            SendMessageW(hwnd, WM_KEYDOWN, usize::from(VK_LEFT), 0);
            assert_eq!(split.primary_dip(), 260);
            SendMessageW(hwnd, WM_KEYDOWN, usize::from(VK_HOME), 0);
            assert_eq!(split.primary_dip(), 140);
            SendMessageW(hwnd, WM_KEYDOWN, usize::from(VK_END), 0);
            assert_eq!(split.primary_dip(), 420);
        }

        // Paint via WM_PRINTCLIENT both at rest and hovered: zero GDI brush leaks.
        // SAFETY: Memory DC and bitmap are cleaned up before returning.
        let ((), work) = measure(|| unsafe {
            let screen = GetDC(null_mut());
            let dc = CreateCompatibleDC(screen);
            let bmp = CreateCompatibleBitmap(screen, 6, 300);
            let prev = SelectObject(dc, bmp);
            SendMessageW(hwnd, WM_PRINTCLIENT, dc as WPARAM, 0);
            SPLIT_BARS.with(|m| {
                if let Some(d) = m.borrow_mut().get_mut(&(hwnd as usize)) {
                    d.hovered = true;
                }
            });
            SendMessageW(hwnd, WM_PRINTCLIENT, dc as WPARAM, 0);
            SelectObject(dc, prev);
            native::delete_object(bmp);
            DeleteDC(dc);
            ReleaseDC(null_mut(), screen);
        });
        // Every brush created inside paint_bar is deleted (+1 for our test bitmap delete).
        assert_eq!(
            work.get(Op::CreateBrush) + 1,
            work.get(Op::DeleteObject),
            "{work}"
        );

        drop(split);
        // SAFETY: Live HWND owned by this test.
        unsafe { DestroyWindow(hwnd) };
        assert!(SPLIT_BARS.with(|m| !m.borrow().contains_key(&(hwnd as usize))));
    }

    #[test]
    fn split_pane_and_divider_workspace_relayouts_on_nudge_and_matches_fresh_snapshot() {
        let build = |c: &mut crate::wire_builder::Commands| {
            c.element(3, CONTENT, 0, "ui-split-pane")
                .attr(3, "orientation", Some("horizontal"))
                .attr(3, "initial-primary", Some("220"))
                .attr(3, "min-primary", Some("120"))
                .attr(3, "min-secondary", Some("160"))
                .attr(3, "height", Some("fill"))
                .element(10, 3, 0, "ui-vstack")
                .element(11, 10, 0, "ui-button")
                .text(12, 11, 0, "Primary")
                .element(13, 10, 0, "ui-divider")
                .attr(13, "orientation", Some("horizontal"))
                .element(20, 3, 0, "ui-grid")
                .attr(20, "columns", Some("fixed:2"))
                .element(21, 20, 0, "ui-panel")
                .element(22, 21, 0, "ui-text")
                .text(23, 22, 0, "Cell A")
                .element(24, 20, 0, "ui-panel")
                .element(25, 24, 0, "ui-text")
                .text(26, 25, 0, "Cell B");
        };
        let mut host = TestHost::mount(LIGHT, build);
        host.resync();
        let fresh = TestHost::mount(LIGHT, build);
        let inc_snap = NativeSnapshot::take(host.window(), host.surface(), &host.tree);
        let fresh_snap = NativeSnapshot::take(fresh.window(), fresh.surface(), &fresh.tree);
        assert_eq!(
            inc_snap.differences(&fresh_snap, &host.tree),
            Vec::<String>::new()
        );
        // Splitter sits between primary and secondary; nudging moves bar and secondary right.
        let bar_key = host.tree.key(3).unwrap();
        let bar_hwnd = host.surface().spec_handle(bar_key).unwrap();
        let before_bar = host.rect(3);
        let before_cell_a = host.rect(21);
        // SAFETY: `bar_hwnd` is live on this UI thread.
        unsafe { SendMessageW(bar_hwnd, WM_KEYDOWN, usize::from(VK_RIGHT), 0) };
        host.arrange();
        let after_bar = host.rect(3);
        let after_cell_a = host.rect(21);
        assert!(after_bar.0 > before_bar.0);
        assert!(after_cell_a.0 > before_cell_a.0);
        // Horizontal divider has 1px height.
        let divider = host.rect(13);
        assert_eq!(divider.3, 1);
    }

    /// Handle the `SPLIT_PANE_CHANGED` notices the bar posted, as the app
    /// window's procedure does, without dispatching anything else: a
    /// captured drag keeps input queued, so `WM_PAINT` never comes between
    /// steps. Returns how many it handled.
    fn handle_split_changes(host: &mut TestHost, bar: HWND) -> usize {
        let mut handled = 0;
        let mut message = MSG::default();
        // SAFETY: Remove only this thread's own posted split notices.
        while unsafe {
            PeekMessageW(
                &mut message,
                null_mut(),
                SPLIT_PANE_CHANGED,
                SPLIT_PANE_CHANGED,
                PM_REMOVE,
            )
        } != 0
        {
            assert_eq!(message.lParam, bar as LPARAM);
            let tree = std::mem::replace(&mut host.tree, crate::wire::Tree::new());
            host.surface_mut().split_pane_changed(&tree, bar).unwrap();
            host.tree = tree;
            handled += 1;
        }
        handled
    }

    /// The screen as it is now, without letting any queued paint run,
    /// against a repaint from scratch: the pixels that differ and their
    /// bounds.
    fn stale_pixels(host: &TestHost) -> (usize, (usize, usize, usize, usize)) {
        // SAFETY: Wait for the compositor to present what was drawn.
        unsafe { windows_sys::Win32::Graphics::Dwm::DwmFlush() };
        let now = host.screen();
        host.repaint();
        let fresh = host.screen();
        let width = fresh.0 as usize;
        let differing: Vec<(usize, usize)> = now
            .2
            .iter()
            .zip(&fresh.2)
            .enumerate()
            .filter(|(_, (a, b))| a != b)
            .map(|(i, _)| (i % width, i / width))
            .collect();
        let bounds = differing.iter().fold(
            (usize::MAX, usize::MAX, 0, 0),
            |(x0, y0, x1, y1), &(x, y)| (x0.min(x), y0.min(y), x1.max(x), y1.max(y)),
        );
        (differing.len(), bounds)
    }

    fn drag_host() -> TestHost {
        let mut host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-split-pane")
                .attr(3, "orientation", Some("horizontal"))
                .attr(3, "initial-primary", Some("220"))
                .attr(3, "min-primary", Some("120"))
                .attr(3, "min-secondary", Some("160"))
                .attr(3, "height", Some("fill"))
                .element(10, 3, 0, "ui-vstack")
                .element(11, 10, 0, "ui-button")
                .text(12, 11, 0, "Primary action")
                .element(14, 10, 0, "ui-text")
                .text(
                    15,
                    14,
                    0,
                    "Primary pane text that wraps across the pane width",
                )
                .element(20, 3, 0, "ui-vstack")
                .element(21, 20, 0, "ui-button")
                .text(22, 21, 0, "Secondary action")
                .element(24, 20, 0, "ui-checkbox")
                .text(25, 24, 0, "Secondary option");
        });
        host.resync();
        host
    }

    /// Send the bar a mouse message at screen point `(x, y)`, as Windows
    /// reads one from the queue: in the bar's client coordinates.
    fn mouse(bar: HWND, message: u32, x: i32, y: i32) {
        let mut pt = POINT { x, y };
        // SAFETY: The bar is live on this thread.
        unsafe {
            ScreenToClient(bar, &mut pt);
            let lparam = ((pt.y as u16 as u32) << 16 | pt.x as u16 as u32) as LPARAM;
            SendMessageW(bar, message, 0x0001, lparam);
        }
    }

    /// Drag the bar right in six steps, then nudge it left with the
    /// keyboard three times, handling each change as the app window does
    /// and calling `check` after each without letting the queue idle.
    /// Returns what `check` reported, by step.
    fn drag_and_nudge(
        host: &mut TestHost,
        mut check: impl FnMut(&TestHost) -> Option<String>,
    ) -> Vec<String> {
        let bar = host.handle(3);
        let mut rect = RECT::default();
        let mut found = Vec::new();
        // SAFETY: The bar is live on this thread.
        unsafe { GetWindowRect(bar, &mut rect) };
        let (x, y) = ((rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2);
        mouse(bar, WM_LBUTTONDOWN, x, y);
        for step in 1..=6 {
            let before = host.rect(3).0;
            mouse(bar, WM_MOUSEMOVE, x + step * 24, y);
            assert_eq!(handle_split_changes(host, bar), 1, "drag step {step}");
            assert_eq!(
                host.rect(3).0,
                before + 24,
                "drag step {step} moves the bar"
            );
            if let Some(report) = check(host) {
                found.push(format!("drag step {step}: {report}"));
            }
        }
        mouse(bar, WM_LBUTTONUP, x + 6 * 24, y);
        for step in 1..=3 {
            let before = host.rect(3).0;
            // SAFETY: The bar is live on this thread.
            unsafe { SendMessageW(bar, WM_KEYDOWN, usize::from(VK_LEFT), 0) };
            assert_eq!(handle_split_changes(host, bar), 1, "key step {step}");
            assert!(host.rect(3).0 < before, "key step {step} moves the bar");
            if let Some(report) = check(host) {
                found.push(format!("key step {step}: {report}"));
            }
        }
        found
    }

    /// The window and every descendant that still waits for `WM_PAINT`.
    fn pending_paints(host: &TestHost) -> Option<String> {
        unsafe extern "system" fn collect(hwnd: HWND, list: LPARAM) -> i32 {
            // SAFETY: `list` is the Vec passed to EnumChildWindows below.
            unsafe { (*(list as *mut Vec<HWND>)).push(hwnd) };
            1
        }
        let mut windows = vec![host.window()];
        // SAFETY: Enumerate this thread's live windows into a local Vec.
        unsafe {
            EnumChildWindows(
                host.window(),
                Some(collect),
                &mut windows as *mut Vec<HWND> as LPARAM,
            )
        };
        let pending: Vec<String> = windows
            .into_iter()
            .filter_map(|hwnd| {
                let mut rect = RECT::default();
                // SAFETY: Query a live window's update region.
                (unsafe { GetUpdateRect(hwnd, &mut rect, 0) } != 0).then(|| {
                    let mut class = [0u16; 64];
                    // SAFETY: The buffer's length is passed.
                    let len = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), 64) };
                    format!(
                        "{} {:?}",
                        String::from_utf16_lossy(&class[..len.max(0) as usize]),
                        (rect.left, rect.top, rect.right, rect.bottom)
                    )
                })
            })
            .collect();
        (!pending.is_empty()).then(|| pending.join(", "))
    }

    // Dragging the bar re-lays out the panes on every step. The moves
    // defer erasing and painting to WM_PAINT, which Windows only makes
    // when the queue is empty, and a captured drag keeps mouse input
    // queued: the old bar and the panes' uncovered strips stayed on
    // screen beside the new bar until the drag paused. Each step must
    // leave nothing waiting to paint. Measured before painting each step:
    // the root window (the old bar's strip) and the moved panes' controls
    // still had update regions after every step.
    #[test]
    fn dragging_the_bar_leaves_nothing_waiting_to_paint() {
        let mut host = drag_host();
        host.show();
        host.pump();
        assert_eq!(pending_paints(&host), None, "settled before the drag");
        let pending = drag_and_nudge(&mut host, pending_paints);
        assert!(
            pending.is_empty(),
            "{}",
            pending.join(
                "
"
            )
        );
    }

    // The screen after each step, before the queue idles, equals a
    // repaint from scratch: no second bar, no stale pane strips.
    #[test]
    #[ignore = "reads screen pixels: needs a visible, foreground, unobscured window on an interactive desktop"]
    fn dragging_the_bar_paints_each_step_completely() {
        let mut host = drag_host();
        host.show_in_front();
        host.repaint();
        let stale = drag_and_nudge(&mut host, |host| {
            let (count, bounds) = stale_pixels(host);
            (count > 0).then(|| format!("{count} pixels differ within {bounds:?}"))
        });
        host.pump();
        assert!(
            stale.is_empty(),
            "frames left stale until the queue idled:
{}",
            stale.join(
                "
"
            )
        );
    }
}
