//! Dedicated native Win32 child scroll container for `Ui.scroll_view`.
//!
//! Children inside a `Ui.scroll_view` are mounted as child HWNDs of this
//! container (`WS_CHILD | WS_CLIPCHILDREN | WS_EX_CONTROLPARENT`), so Win32
//! clips them cleanly to the viewport while `SetScrollInfo` + `ScrollWindowEx`
//! scroll them independently of the top-level window and sibling panes.

use crate::Result;
use crate::layout::{ScrollAxis, scale};
use crate::native;
use crate::win32::{APPLY_PENDING_EDIT, last_error};
use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::Once;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::HDC;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Controls::{NM_CUSTOMDRAW, NMHDR};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

const SCROLL_VIEW_CLASS: PCWSTR = w!("RocScrollView");
static REGISTER: Once = Once::new();

#[derive(Clone, Copy, Debug)]
struct ScrollData {
    axis: ScrollAxis,
    dpi: u32,
    scroll_x: i32,
    scroll_y: i32,
    extent_x: i32,
    extent_y: i32,
    page_w: i32,
    page_h: i32,
    wheel_v: i32,
    wheel_h: i32,
}

impl Default for ScrollData {
    fn default() -> Self {
        Self {
            axis: ScrollAxis::Vertical,
            dpi: 96,
            scroll_x: 0,
            scroll_y: 0,
            extent_x: 0,
            extent_y: 0,
            page_w: 0,
            page_h: 0,
            wheel_v: 0,
            wheel_h: 0,
        }
    }
}

thread_local! {
    static SCROLL_VIEWS: RefCell<HashMap<usize, ScrollData>> = RefCell::new(HashMap::new());
}

fn ensure_class() -> Result<()> {
    let mut err: Option<String> = None;
    REGISTER.call_once(|| {
        // SAFETY: RegisterClassExW copies the class struct on this process.
        unsafe {
            let instance = GetModuleHandleW(null());
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(scroll_view_proc),
                hInstance: instance,
                hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                lpszClassName: SCROLL_VIEW_CLASS,
                ..WNDCLASSEXW::default()
            };
            if RegisterClassExW(&wc) == 0 {
                let code = std::io::Error::last_os_error();
                // ERROR_CLASS_ALREADY_EXISTS (1410) is benign across tests.
                if code.raw_os_error() != Some(1410) {
                    err = Some(format!("register scroll view class: {code}"));
                }
            }
        }
    });
    match err {
        Some(msg) => Err(msg),
        None => Ok(()),
    }
}

pub(crate) struct ScrollView {
    hwnd: HWND,
}

impl ScrollView {
    /// Create a native child scroll container HWND under `parent`.
    pub(crate) fn create(parent: HWND) -> Result<(HWND, Self)> {
        ensure_class()?;
        // SAFETY: `parent` is a live HWND on this UI thread and `SCROLL_VIEW_CLASS` is registered.
        let hwnd = unsafe {
            CreateWindowExW(
                WS_EX_CONTROLPARENT,
                SCROLL_VIEW_CLASS,
                w!(""),
                WS_CHILD | WS_CLIPSIBLINGS | WS_CLIPCHILDREN,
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
            return Err(last_error("create scroll view"));
        }
        SCROLL_VIEWS.with(|map| {
            map.borrow_mut()
                .insert(hwnd as usize, ScrollData::default());
        });
        Ok((hwnd, Self { hwnd }))
    }

    /// Update scrollbar ranges, pages and clamped offsets for the arranged viewport and content.
    /// Returns `(scroll_x, scroll_y, offset_changed)`.
    pub(crate) fn configure(
        &self,
        viewport_w: i32,
        viewport_h: i32,
        content_w: i32,
        content_h: i32,
        axis: ScrollAxis,
        dpi: u32,
    ) -> (i32, i32, bool) {
        let allow_v = matches!(axis, ScrollAxis::Vertical | ScrollAxis::Both);
        let allow_h = matches!(axis, ScrollAxis::Horizontal | ScrollAxis::Both);
        let mut client = RECT::default();
        // SAFETY: `self.hwnd` is a live scroll view on this UI thread.
        unsafe { GetClientRect(self.hwnd, &mut client) };
        let page_w = if client.right > 0 {
            client.right
        } else {
            viewport_w.max(1)
        };
        let page_h = if client.bottom > 0 {
            client.bottom
        } else {
            viewport_h.max(1)
        };
        let extent_x = if allow_h {
            (content_w - page_w).max(0)
        } else {
            0
        };
        let extent_y = if allow_v {
            (content_h - page_h).max(0)
        } else {
            0
        };
        let (scroll_x, scroll_y, dx, dy) = SCROLL_VIEWS.with(|map| {
            let mut map = map.borrow_mut();
            let data = map.entry(self.hwnd as usize).or_default();
            let old = (data.scroll_x, data.scroll_y);
            data.axis = axis;
            data.dpi = dpi.max(96);
            data.page_w = page_w;
            data.page_h = page_h;
            data.extent_x = extent_x;
            data.extent_y = extent_y;
            data.scroll_x = data.scroll_x.clamp(0, extent_x);
            data.scroll_y = data.scroll_y.clamp(0, extent_y);
            (
                data.scroll_x,
                data.scroll_y,
                old.0 - data.scroll_x,
                old.1 - data.scroll_y,
            )
        });
        let mut total_dx = dx;
        let mut total_dy = dy;
        apply_bar(
            self.hwnd,
            SB_VERT,
            allow_v,
            content_h.max(1),
            page_h,
            scroll_y,
        );
        apply_bar(
            self.hwnd,
            SB_HORZ,
            allow_h,
            content_w.max(1),
            page_w,
            scroll_x,
        );
        // Re-read client rect in case showing/hiding scrollbars changed page size.
        // SAFETY: `self.hwnd` is live.
        unsafe { GetClientRect(self.hwnd, &mut client) };
        let actual_page_w = if client.right > 0 {
            client.right
        } else {
            page_w
        };
        let actual_page_h = if client.bottom > 0 {
            client.bottom
        } else {
            page_h
        };
        let (final_x, final_y) = if actual_page_w != page_w || actual_page_h != page_h {
            let new_extent_x = if allow_h {
                (content_w - actual_page_w).max(0)
            } else {
                0
            };
            let new_extent_y = if allow_v {
                (content_h - actual_page_h).max(0)
            } else {
                0
            };
            let (sx, sy, dx2, dy2) = SCROLL_VIEWS.with(|map| {
                let mut map = map.borrow_mut();
                let data = map.entry(self.hwnd as usize).or_default();
                let old = (data.scroll_x, data.scroll_y);
                data.page_w = actual_page_w;
                data.page_h = actual_page_h;
                data.extent_x = new_extent_x;
                data.extent_y = new_extent_y;
                data.scroll_x = data.scroll_x.clamp(0, new_extent_x);
                data.scroll_y = data.scroll_y.clamp(0, new_extent_y);
                (
                    data.scroll_x,
                    data.scroll_y,
                    old.0 - data.scroll_x,
                    old.1 - data.scroll_y,
                )
            });
            total_dx += dx2;
            total_dy += dy2;
            apply_bar(
                self.hwnd,
                SB_VERT,
                allow_v,
                content_h.max(1),
                actual_page_h,
                sy,
            );
            apply_bar(
                self.hwnd,
                SB_HORZ,
                allow_h,
                content_w.max(1),
                actual_page_w,
                sx,
            );
            (sx, sy)
        } else {
            (scroll_x, scroll_y)
        };
        if total_dx != 0 || total_dy != 0 {
            native::scroll_children(self.hwnd, total_dx, total_dy, &client);
        }
        (final_x, final_y, total_dx != 0 || total_dy != 0)
    }

    #[cfg(test)]
    pub(crate) fn offset(&self) -> (i32, i32) {
        offset_of(self.hwnd)
    }

    #[cfg(test)]
    pub(crate) fn extents(&self) -> (i32, i32) {
        SCROLL_VIEWS.with(|map| {
            map.borrow()
                .get(&(self.hwnd as usize))
                .map_or((0, 0), |d| (d.extent_x, d.extent_y))
        })
    }
}

impl Drop for ScrollView {
    fn drop(&mut self) {
        SCROLL_VIEWS.with(|map| {
            map.borrow_mut().remove(&(self.hwnd as usize));
        });
    }
}

/// Whether `hwnd` is a live `RocScrollView` container.
pub(crate) fn is_scroll_view(hwnd: HWND) -> bool {
    SCROLL_VIEWS.with(|map| map.borrow().contains_key(&(hwnd as usize)))
}

/// Current `(scroll_x, scroll_y)` offset for `hwnd`, or `(0, 0)`.
pub(crate) fn offset_of(hwnd: HWND) -> (i32, i32) {
    SCROLL_VIEWS.with(|map| {
        map.borrow()
            .get(&(hwnd as usize))
            .map_or((0, 0), |d| (d.scroll_x, d.scroll_y))
    })
}

/// Handle a mouse wheel (`vertical = true`) or horizontal wheel (`vertical = false`)
/// on a scroll view HWND. Returns `true` if the scroll view consumed it.
pub(crate) fn wheel(hwnd: HWND, vertical: bool, delta: i16) -> bool {
    let target = SCROLL_VIEWS.with(|map| {
        let mut map = map.borrow_mut();
        let data = map.get_mut(&(hwnd as usize))?;
        let extent = if vertical {
            data.extent_y
        } else {
            data.extent_x
        };
        if extent <= 0 {
            return None;
        }
        let step = scale(data.dpi, 48);
        if vertical {
            data.wheel_v += i32::from(delta);
            let lines = data.wheel_v / 120;
            data.wheel_v %= 120;
            Some((data.scroll_x, data.scroll_y - lines * step))
        } else {
            data.wheel_h += i32::from(delta);
            let lines = data.wheel_h / 120;
            data.wheel_h %= 120;
            Some((data.scroll_x + lines * step, data.scroll_y))
        }
    });
    match target {
        Some((x, y)) => {
            scroll_to(hwnd, x, y);
            true
        }
        None => false,
    }
}

/// Scroll a `RocScrollView` to `(x, y)` clamped to its current extents.
pub(crate) fn scroll_to(hwnd: HWND, x: i32, y: i32) -> (i32, i32) {
    let moved = SCROLL_VIEWS.with(|map| {
        let mut map = map.borrow_mut();
        let data = map.get_mut(&(hwnd as usize))?;
        let next_x = x.clamp(0, data.extent_x);
        let next_y = y.clamp(0, data.extent_y);
        let dx = data.scroll_x - next_x;
        let dy = data.scroll_y - next_y;
        data.scroll_x = next_x;
        data.scroll_y = next_y;
        Some((next_x, next_y, dx, dy))
    });
    let Some((next_x, next_y, dx, dy)) = moved else {
        return (0, 0);
    };
    if dx != 0 {
        let info = SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_POS,
            nPos: next_x,
            ..SCROLLINFO::default()
        };
        native::set_scroll_info(hwnd, SB_HORZ, &info, true);
    }
    if dy != 0 {
        let info = SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_POS,
            nPos: next_y,
            ..SCROLLINFO::default()
        };
        native::set_scroll_info(hwnd, SB_VERT, &info, true);
    }
    if dx != 0 || dy != 0 {
        let mut client = RECT::default();
        // SAFETY: `hwnd` is a live scroll view on this UI thread.
        unsafe { GetClientRect(hwnd, &mut client) };
        native::scroll_children(hwnd, dx, dy, &client);
    }
    (next_x, next_y)
}

fn bar_info(hwnd: HWND, bar: SCROLLBAR_CONSTANTS, mask: u32) -> SCROLLINFO {
    let mut info = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: mask,
        ..SCROLLINFO::default()
    };
    // SAFETY: `hwnd` is live and `info` has valid size/mask.
    unsafe { GetScrollInfo(hwnd, bar, &mut info) };
    info
}

fn apply_bar(
    hwnd: HWND,
    bar: SCROLLBAR_CONSTANTS,
    enabled: bool,
    content: i32,
    page: i32,
    pos: i32,
) {
    let desired = if enabled {
        SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
            nMin: 0,
            nMax: content.max(1) - 1,
            nPage: page.max(0) as u32,
            nPos: pos,
            ..SCROLLINFO::default()
        }
    } else {
        SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
            nMin: 0,
            nMax: 0,
            nPage: 1,
            nPos: 0,
            ..SCROLLINFO::default()
        }
    };
    let current = bar_info(hwnd, bar, SIF_RANGE | SIF_PAGE | SIF_POS);
    if (current.nMin, current.nMax, current.nPage, current.nPos)
        != (desired.nMin, desired.nMax, desired.nPage, desired.nPos)
    {
        native::set_scroll_info(hwnd, bar, &desired, true);
    }
}

fn handle_scroll_bar(hwnd: HWND, bar: SCROLLBAR_CONSTANTS, request: u16) {
    let info = bar_info(hwnd, bar, SIF_ALL);
    let state = SCROLL_VIEWS.with(|map| map.borrow().get(&(hwnd as usize)).copied());
    let Some(data) = state else { return };
    let line = scale(data.dpi, 18);
    let page = info.nPage as i32;
    let vertical = bar == SB_VERT;
    let current = if vertical {
        data.scroll_y
    } else {
        data.scroll_x
    };
    let next = match i32::from(request) {
        SB_LINEUP => current - line,
        SB_LINEDOWN => current + line,
        SB_PAGEUP => current - page,
        SB_PAGEDOWN => current + page,
        SB_THUMBTRACK | SB_THUMBPOSITION => info.nTrackPos,
        SB_TOP => 0,
        SB_BOTTOM => info.nMax,
        _ => return,
    };
    if vertical {
        scroll_to(hwnd, data.scroll_x, next);
    } else {
        scroll_to(hwnd, next, data.scroll_y);
    }
}

unsafe extern "system" fn scroll_view_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    // SAFETY: Standard Win32 message dispatch on the UI thread.
    unsafe {
        if let Some(result) = crate::theme::ctl_color(message, wparam, lparam) {
            return result;
        }
        match message {
            WM_ERASEBKGND => {
                if crate::theme::erase(hwnd, wparam as HDC) {
                    return 1;
                }
            }
            WM_DRAWITEM if lparam != 0 => {
                if let Some(result) = crate::theme::draw_item(lparam) {
                    return result;
                }
            }
            WM_MEASUREITEM => return 1,
            WM_NOTIFY if lparam != 0 => {
                let header = &*(lparam as *const NMHDR);
                if header.code == NM_CUSTOMDRAW
                    && let Some(result) = crate::theme::custom_draw(lparam)
                {
                    return result;
                }
                let root = GetAncestor(hwnd, GA_ROOT);
                if !root.is_null() && root != hwnd {
                    return SendMessageW(root, message, wparam, lparam);
                }
            }
            WM_COMMAND | APPLY_PENDING_EDIT => {
                let root = GetAncestor(hwnd, GA_ROOT);
                if !root.is_null() && root != hwnd {
                    return SendMessageW(root, message, wparam, lparam);
                }
            }
            WM_HSCROLL if lparam != 0 => {
                native::invalidate(lparam as HWND, false);
                let root = GetAncestor(hwnd, GA_ROOT);
                if !root.is_null() && root != hwnd {
                    return SendMessageW(root, message, wparam, lparam);
                }
            }
            WM_VSCROLL if lparam == 0 => {
                handle_scroll_bar(hwnd, SB_VERT, wparam as u16);
                return 0;
            }
            WM_HSCROLL if lparam == 0 => {
                handle_scroll_bar(hwnd, SB_HORZ, wparam as u16);
                return 0;
            }
            WM_MOUSEWHEEL => {
                let delta = (wparam >> 16) as i16;
                if wheel(hwnd, true, delta) {
                    return 0;
                }
                let parent = GetParent(hwnd);
                if !parent.is_null() {
                    return SendMessageW(parent, message, wparam, lparam);
                }
            }
            WM_MOUSEHWHEEL => {
                let delta = (wparam >> 16) as i16;
                if wheel(hwnd, false, delta) {
                    return 0;
                }
                let parent = GetParent(hwnd);
                if !parent.is_null() {
                    return SendMessageW(parent, message, wparam, lparam);
                }
            }
            WM_NCDESTROY => {
                SCROLL_VIEWS.with(|map| {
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
    use crate::test_host::{CONTENT, TestHost};

    const LIGHT: &str = "light;0,120,215;system;system";

    #[test]
    fn scroll_view_scrolls_independently_and_cleans_up_on_unmount() {
        crate::window::register_test_class();
        let window = crate::window::create_window("sv-unit").unwrap();
        let (hwnd, sv) = ScrollView::create(window.0).unwrap();
        assert!(is_scroll_view(hwnd));
        native::set_window_pos(
            hwnd,
            null_mut(),
            0,
            0,
            200,
            150,
            SWP_SHOWWINDOW | SWP_NOZORDER,
        );
        sv.configure(200, 150, 400, 600, ScrollAxis::Both, 96);
        assert!(sv.extents().0 > 0 && sv.extents().1 > 0);
        // Vertical wheel down (negative delta) increases scroll_y.
        assert!(wheel(hwnd, true, -120));
        assert_eq!(sv.offset().1, 48);
        // Horizontal wheel right (positive delta) increases scroll_x.
        assert!(wheel(hwnd, false, 120));
        assert_eq!(sv.offset().0, 48);
        // Dropping & destroying cleans up registry entry with zero leaks.
        drop(sv);
        // SAFETY: `hwnd` is owned by this test on the UI thread.
        unsafe { DestroyWindow(hwnd) };
        assert!(!is_scroll_view(hwnd));
    }

    #[test]
    fn sidebar_and_scroll_view_mount_independently_and_match_fresh_snapshot() {
        let build = |c: &mut crate::wire_builder::Commands| {
            c.element(3, CONTENT, 0, "ui-hstack")
                .attr(3, "spacing", Some("0"))
                .element(10, 3, 0, "ui-panel")
                .attr(10, "width", Some("200"))
                .attr(10, "height", Some("fill"))
                .element(11, 10, 0, "ui-button")
                .text(12, 11, 0, "Sidebar")
                .element(20, 3, 0, "ui-flex")
                .attr(20, "weight", Some("1"))
                .element(21, 20, 0, "ui-scroll-view")
                .attr(21, "axis", Some("vertical"))
                .attr(21, "height", Some("fill"))
                .attr(21, "padding", Some("8"))
                .element(22, 21, 0, "ui-vstack")
                .element(23, 22, 0, "ui-progress-bar")
                .attr(23, "height", Some("1200"))
                .attr(23, "progress", Some("1/2"))
                .element(24, 22, 0, "ui-button")
                .text(25, 24, 0, "Bottom");
        };
        let mut host = TestHost::mount(LIGHT, build);
        host.resync();
        let sv_key = host.tree.key(21).unwrap();
        let child_key = host.tree.key(24).unwrap();
        let sidebar_key = host.tree.key(11).unwrap();
        let sv_hwnd = host.surface().spec_handle(sv_key).unwrap();
        let child_hwnd = host.surface().spec_handle(child_key).unwrap();
        let sidebar_hwnd = host.surface().spec_handle(sidebar_key).unwrap();
        // Child inside scroll_view is mounted under the scroll_view HWND; sidebar under root.
        // SAFETY: Handles are live on this UI thread.
        unsafe {
            assert_eq!(GetParent(child_hwnd), sv_hwnd);
            assert_eq!(GetParent(sidebar_hwnd), host.window());
        }
        // Scrolling the scroll_view moves its child without scrolling the root window or sidebar.
        let before_y = {
            let mut r = RECT::default();
            unsafe {
                GetWindowRect(child_hwnd, &mut r);
            }
            r.top
        };
        let sidebar_y = {
            let mut r = RECT::default();
            unsafe {
                GetWindowRect(sidebar_hwnd, &mut r);
            }
            r.top
        };
        assert!(wheel(sv_hwnd, true, -240));
        let after_y = {
            let mut r = RECT::default();
            unsafe {
                GetWindowRect(child_hwnd, &mut r);
            }
            r.top
        };
        let sidebar_after_y = {
            let mut r = RECT::default();
            unsafe {
                GetWindowRect(sidebar_hwnd, &mut r);
            }
            r.top
        };
        assert_eq!(after_y, before_y - 96);
        assert_eq!(sidebar_after_y, sidebar_y);

        // Incremental edit inside scroll_view matches fresh mount snapshot.
        host.apply(|c| {
            c.set_text(25, "Updated Bottom");
        });
        let fresh = TestHost::mount(LIGHT, |c| {
            build(c);
            c.set_text(25, "Updated Bottom");
        });
        let inc_snap = NativeSnapshot::take(host.window(), host.surface(), &host.tree);
        let fresh_snap = NativeSnapshot::take(fresh.window(), fresh.surface(), &fresh.tree);
        assert_eq!(
            inc_snap.differences(&fresh_snap, &host.tree),
            Vec::<String>::new()
        );

        // Unmounting scroll_view cleans up its state and destroys its HWND.
        host.apply(|c| {
            c.remove(20);
        });
        assert!(!is_scroll_view(sv_hwnd));
    }
}
