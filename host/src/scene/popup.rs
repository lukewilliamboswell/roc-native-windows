//! Reusable borderless DirectComposition popup surface (`ScenePopup`) backed
//! by `SceneHost`.
//!
//! Used in Wave 2C by `combo-box` dropdowns and reused in Wave 4 by `menu`,
//! `flyout`, and `tooltip`. Supports premultiplied-alpha DirectComposition with
//! GDI fallback, optional Windows 11 `DWMSBT_TRANSIENTWINDOW` acrylic backdrop
//! and `DWMWCP_ROUND` rounded corners, monitor work-area clamping via
//! `MonitorFromRect` / `GetMonitorInfoW`, and automatic dismissal on Escape,
//! focus loss / outside click, or explicit selection.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ptr::{null, null_mut};
use std::sync::OnceLock;

use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMSBT_TRANSIENTWINDOW, DWMWA_SYSTEMBACKDROP_TYPE, DWMWA_USE_IMMERSIVE_DARK_MODE,
    DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND,
};
use windows_sys::Win32::Graphics::Gdi::{
    GetMonitorInfoW, HDC, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromRect,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{SetFocus, VK_ESCAPE};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CS_DBLCLKS, CreateWindowExW, DLGC_WANTALLKEYS, DefWindowProcW, DestroyWindow, GetSystemMetrics,
    HWND_TOPMOST, IDC_ARROW, IsWindow, LoadCursorW, RegisterClassExW, SM_CXSCREEN, SM_CYSCREEN,
    SW_HIDE, SW_SHOW, SW_SHOWNOACTIVATE, SWP_NOACTIVATE, SWP_SHOWWINDOW, ShowWindow, WA_INACTIVE,
    WM_ACTIVATE, WM_CANCELMODE, WM_ERASEBKGND, WM_GETDLGCODE, WM_GETOBJECT, WM_KEYDOWN,
    WM_KILLFOCUS, WM_MOUSEACTIVATE, WM_NCDESTROY, WM_PAINT, WM_PRINTCLIENT, WNDCLASSEXW,
    WS_CLIPSIBLINGS, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_sys::core::{PCWSTR, w};

use crate::Result;
use crate::win32::last_error;

use super::{SceneHandle, SceneHost, SceneWireEvent, handle_wm_getobject, lookup_host};

/// Window class name for reusable `ScenePopup` surfaces.
const POPUP_SCENE_CLASS: PCWSTR = w!("RocScenePopup");

/// `MA_NOACTIVATE` return value for `WM_MOUSEACTIVATE` on non-focusable popups (e.g. tooltips).
const MA_NOACTIVATE: LRESULT = 3;

/// Resolved physical-pixel placement of a popup clamped inside a monitor work area.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PopupPlacement {
    pub(crate) x: i32,
    pub(crate) y: i32,
    pub(crate) width: i32,
    pub(crate) height: i32,
}

/// Configuration for creating and positioning a `ScenePopup`.
pub(crate) struct PopupConfig {
    /// Owner HWND (keeps popup above owner and receives focus back on Escape/selection).
    pub(crate) owner: HWND,
    /// Anchor rect in physical screen coordinates.
    pub(crate) anchor_screen_rect: RECT,
    /// Desired popup width in physical pixels.
    pub(crate) desired_width_px: i32,
    /// Desired popup height in physical pixels.
    pub(crate) desired_height_px: i32,
    /// Gap between anchor edge and popup in physical pixels.
    pub(crate) gap_px: i32,
    /// Accessible window title exposed to UIA.
    pub(crate) title: String,
    /// Whether the popup takes activation/focus (true for combo/menu/flyout, false for tooltip).
    pub(crate) focusable: bool,
    /// Hint for `DWMWA_USE_IMMERSIVE_DARK_MODE`.
    pub(crate) dark_mode: bool,
    /// Request Windows 11 `DWMSBT_TRANSIENTWINDOW` acrylic backdrop when available.
    pub(crate) transient_backdrop: bool,
    /// Whether to enable DirectComposition (with automatic GDI fallback).
    pub(crate) allow_dcomp: bool,
}

/// Reason a `ScenePopup` was dismissed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DismissReason {
    /// User pressed Escape inside the popup.
    Escape,
    /// Focus left the popup or user clicked outside (`WM_ACTIVATE(WA_INACTIVE)` / `WM_KILLFOCUS`).
    FocusLost,
    /// Owner or selection explicitly closed the popup.
    Programmatic,
}

type WireEventCallback = Box<dyn FnMut(HWND, &mut SceneHost, Vec<SceneWireEvent>) -> bool>;
type DismissCallback = Box<dyn FnMut(DismissReason)>;

struct PopupEntry {
    owner: HWND,
    focusable: bool,
    dismissed: bool,
    on_events: Option<WireEventCallback>,
    on_dismiss: Option<DismissCallback>,
}

thread_local! {
    static POPUPS: RefCell<HashMap<usize, PopupEntry>> = RefCell::new(HashMap::new());
}

/// Compute a popup's screen-pixel placement relative to `anchor`, clamped to
/// `work_area`. Prefers placing below `anchor.bottom + gap_px`, flipping above
/// `anchor.top - gap_px` when space below is insufficient and space above is
/// better, and always clamps horizontally and vertically inside `work_area`.
#[must_use]
pub(crate) fn compute_popup_rect(
    anchor: RECT,
    work_area: RECT,
    desired_width: i32,
    desired_height: i32,
    gap_px: i32,
) -> PopupPlacement {
    let work_w = (work_area.right - work_area.left).max(1);
    let work_h = (work_area.bottom - work_area.top).max(1);
    let gap = gap_px.max(0);

    let width = desired_width.max(1).min(work_w);
    let mut height = desired_height.max(1).min(work_h);

    let space_below = (work_area.bottom - anchor.bottom - gap).max(0);
    let space_above = (anchor.top - work_area.top - gap).max(0);

    let y = if space_below >= height {
        anchor.bottom + gap
    } else if space_above >= height {
        anchor.top - gap - height
    } else if space_above > space_below {
        height = height.min(space_above.max(1));
        (anchor.top - gap - height).clamp(work_area.top, work_area.bottom - height)
    } else {
        height = height.min(space_below.max(1));
        (anchor.bottom + gap).clamp(work_area.top, work_area.bottom - height)
    };

    let max_x = (work_area.right - width).max(work_area.left);
    let x = anchor.left.clamp(work_area.left, max_x);

    PopupPlacement {
        x,
        y,
        width,
        height,
    }
}

/// Query the monitor work area containing (or nearest to) `anchor` in screen pixels.
#[must_use]
pub(crate) fn monitor_work_area_for_rect(anchor: RECT) -> RECT {
    // SAFETY: `MonitorFromRect` and `GetMonitorInfoW` operate on stack-allocated structs.
    unsafe {
        let monitor = MonitorFromRect(&anchor, MONITOR_DEFAULTTONEAREST);
        if !monitor.is_null() {
            let mut info = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..MONITORINFO::default()
            };
            if GetMonitorInfoW(monitor, &mut info) != 0 {
                return info.rcWork;
            }
        }
        RECT {
            left: 0,
            top: 0,
            right: GetSystemMetrics(SM_CXSCREEN).max(640),
            bottom: GetSystemMetrics(SM_CYSCREEN).max(480),
        }
    }
}

/// Reusable borderless popup window hosting a `SceneHost` (DirectComposition + GDI fallback).
pub(crate) struct ScenePopup {
    hwnd: HWND,
    owner: HWND,
    focusable: bool,
    placement: PopupPlacement,
    scene: SceneHandle,
}

impl ScenePopup {
    /// Create and position a borderless popup HWND (initially hidden until `show()`).
    pub(crate) fn new(
        config: PopupConfig,
        on_events: Option<WireEventCallback>,
        on_dismiss: Option<DismissCallback>,
    ) -> Result<Self> {
        ensure_popup_class()?;

        let work_area = monitor_work_area_for_rect(config.anchor_screen_rect);
        let placement = compute_popup_rect(
            config.anchor_screen_rect,
            work_area,
            config.desired_width_px,
            config.desired_height_px,
            config.gap_px,
        );

        let mut ex_style = WS_EX_TOOLWINDOW | WS_EX_TOPMOST;
        if !config.focusable {
            ex_style |= WS_EX_NOACTIVATE;
        }
        let style = WS_POPUP | WS_CLIPSIBLINGS;

        // SAFETY: `POPUP_SCENE_CLASS` is registered and `owner` is either null or a live HWND.
        let hwnd = unsafe {
            CreateWindowExW(
                ex_style,
                POPUP_SCENE_CLASS,
                w!(""),
                style,
                placement.x,
                placement.y,
                placement.width,
                placement.height,
                config.owner,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            )
        };
        if hwnd.is_null() {
            return Err(last_error("create RocScenePopup window"));
        }

        // Apply optional Windows 11 rounded corners, dark mode, and transient acrylic backdrop.
        // Ignored cleanly on Windows 10 or systems where DWM declines the attribute.
        let _ = crate::native::dwm_set_dword(
            hwnd,
            DWMWA_WINDOW_CORNER_PREFERENCE as u32,
            DWMWCP_ROUND as u32,
        );
        let _ = crate::native::dwm_set_dword(
            hwnd,
            DWMWA_USE_IMMERSIVE_DARK_MODE as u32,
            u32::from(config.dark_mode),
        );
        if config.transient_backdrop {
            let _ = crate::native::dwm_set_dword(
                hwnd,
                DWMWA_SYSTEMBACKDROP_TYPE as u32,
                DWMSBT_TRANSIENTWINDOW as u32,
            );
        }

        let scene = SceneHandle::new(hwnd, config.allow_dcomp, config.title);
        POPUPS.with(|map| {
            map.borrow_mut().insert(
                hwnd as usize,
                PopupEntry {
                    owner: config.owner,
                    focusable: config.focusable,
                    dismissed: false,
                    on_events,
                    on_dismiss,
                },
            );
        });

        Ok(Self {
            hwnd,
            owner: config.owner,
            focusable: config.focusable,
            placement,
            scene,
        })
    }

    /// Raw Win32 handle of the popup window.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn hwnd(&self) -> HWND {
        self.hwnd
    }

    /// Current physical-pixel placement of the popup.
    #[allow(dead_code)]
    pub(crate) fn placement(&self) -> PopupPlacement {
        self.placement
    }

    /// Access the popup's underlying `SceneHandle`.
    pub(crate) fn scene_handle(&self) -> &SceneHandle {
        &self.scene
    }

    /// Reposition and resize the popup relative to a new anchor rect.
    pub(crate) fn reposition(
        &mut self,
        anchor_screen_rect: RECT,
        desired_width_px: i32,
        desired_height_px: i32,
        gap_px: i32,
    ) {
        let work_area = monitor_work_area_for_rect(anchor_screen_rect);
        let placement = compute_popup_rect(
            anchor_screen_rect,
            work_area,
            desired_width_px,
            desired_height_px,
            gap_px,
        );
        self.placement = placement;
        crate::native::set_window_pos(
            self.hwnd,
            HWND_TOPMOST,
            placement.x,
            placement.y,
            placement.width,
            placement.height,
            SWP_NOACTIVATE,
        );
        if let Ok(mut host) = self.scene.inner().try_borrow_mut() {
            host.layout_to_client();
            let _ = host.present();
        }
    }

    /// Present the popup scene and show the window (activating it if `focusable`).
    pub(crate) fn show(&self) -> Result<()> {
        {
            let mut host = self.scene.borrow_mut();
            host.layout_to_client();
            host.present()?;
        }
        // SAFETY: `self.hwnd` is live on this UI thread; no `RefCell` borrows are held.
        unsafe {
            if self.focusable {
                ShowWindow(self.hwnd, SW_SHOW);
                SetFocus(self.hwnd);
            } else {
                crate::native::set_window_pos(
                    self.hwnd,
                    HWND_TOPMOST,
                    self.placement.x,
                    self.placement.y,
                    self.placement.width,
                    self.placement.height,
                    SWP_NOACTIVATE | SWP_SHOWWINDOW,
                );
                ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            }
        }
        Ok(())
    }

    /// Close the popup cleanly without triggering a redundant `FocusLost` dismissal.
    pub(crate) fn close(&mut self, restore_owner_focus: bool) {
        let already_dismissed = POPUPS.with(|map| {
            let mut map = map.borrow_mut();
            if let Some(entry) = map.get_mut(&(self.hwnd as usize)) {
                let prev = entry.dismissed;
                entry.dismissed = true;
                entry.on_dismiss = None;
                entry.on_events = None;
                prev
            } else {
                true
            }
        });
        if !already_dismissed {
            // SAFETY: Hide the popup before restoring focus so the owner activates cleanly.
            unsafe {
                if IsWindow(self.hwnd) != 0 {
                    ShowWindow(self.hwnd, SW_HIDE);
                }
                if restore_owner_focus && !self.owner.is_null() && IsWindow(self.owner) != 0 {
                    SetFocus(self.owner);
                }
            }
        }
    }
}

impl Drop for ScenePopup {
    fn drop(&mut self) {
        POPUPS.with(|map| {
            map.borrow_mut().remove(&(self.hwnd as usize));
        });
        // SAFETY: Destroy the owned popup HWND if it is still live.
        unsafe {
            if !self.hwnd.is_null() && IsWindow(self.hwnd) != 0 {
                DestroyWindow(self.hwnd);
            }
        }
    }
}

fn trigger_dismiss(hwnd: HWND, reason: DismissReason, restore_owner_focus: bool) {
    let (owner, callback) = POPUPS.with(|map| {
        let mut map = map.borrow_mut();
        let Some(entry) = map.get_mut(&(hwnd as usize)) else {
            return (null_mut(), None);
        };
        if entry.dismissed {
            return (null_mut(), None);
        }
        entry.dismissed = true;
        entry.on_events = None;
        (entry.owner, entry.on_dismiss.take())
    });

    if let Some(mut cb) = callback {
        // SAFETY: Hide the popup window before notifying the owner.
        unsafe {
            if IsWindow(hwnd) != 0 {
                ShowWindow(hwnd, SW_HIDE);
            }
            if restore_owner_focus && !owner.is_null() && IsWindow(owner) != 0 {
                SetFocus(owner);
            }
        }
        cb(reason);
    }
}

fn ensure_popup_class() -> Result<()> {
    static REGISTERED: OnceLock<std::result::Result<(), String>> = OnceLock::new();
    REGISTERED
        .get_or_init(|| {
            // SAFETY: Registers a standard Win32 class with our static popup WndProc.
            unsafe {
                let instance = GetModuleHandleW(null());
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    style: CS_DBLCLKS,
                    lpfnWndProc: Some(popup_scene_proc),
                    hInstance: instance,
                    hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                    lpszClassName: POPUP_SCENE_CLASS,
                    ..WNDCLASSEXW::default()
                };
                if RegisterClassExW(&wc) == 0 {
                    let err = std::io::Error::last_os_error();
                    if err.raw_os_error() != Some(1410) {
                        return Err(format!("register RocScenePopup class: {err}"));
                    }
                }
                Ok(())
            }
        })
        .clone()
}

unsafe extern "system" fn popup_scene_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == WM_GETOBJECT {
        if let Some(deferred) = handle_wm_getobject(hwnd, wparam, lparam) {
            return deferred.into_lresult();
        }
        // SAFETY: Standard Win32 fallback.
        return unsafe { DefWindowProcW(hwnd, message, wparam, lparam) };
    }
    if message == WM_ERASEBKGND {
        return 1;
    }
    if message == WM_GETDLGCODE {
        return DLGC_WANTALLKEYS as LRESULT;
    }
    if message == WM_MOUSEACTIVATE {
        let focusable = POPUPS.with(|map| {
            map.borrow()
                .get(&(hwnd as usize))
                .is_none_or(|entry| entry.focusable)
        });
        if !focusable {
            return MA_NOACTIVATE;
        }
    }
    if message == WM_KEYDOWN && wparam as u16 == VK_ESCAPE {
        trigger_dismiss(hwnd, DismissReason::Escape, true);
        return 0;
    }
    if message == WM_ACTIVATE && (wparam & 0xFFFF) as u32 == WA_INACTIVE {
        trigger_dismiss(hwnd, DismissReason::FocusLost, false);
        return 0;
    }
    if message == WM_KILLFOCUS || message == WM_CANCELMODE {
        trigger_dismiss(hwnd, DismissReason::FocusLost, false);
    }
    if message == WM_NCDESTROY {
        POPUPS.with(|map| {
            map.borrow_mut().remove(&(hwnd as usize));
        });
        // SAFETY: Standard Win32 teardown.
        return unsafe { DefWindowProcW(hwnd, message, wparam, lparam) };
    }
    if message == WM_PAINT
        && let Some(host) = lookup_host(hwnd)
        && let Ok(mut host) = host.try_borrow_mut()
    {
        let _ = host.handle_wm_paint();
        return 0;
    }
    if message == WM_PRINTCLIENT
        && let Some(host) = lookup_host(hwnd)
        && let Ok(mut host) = host.try_borrow_mut()
    {
        host.paint_to_dc(wparam as HDC);
        return 0;
    }

    if let Some(host) = lookup_host(hwnd) {
        let (handled, a11y_events, wire_events) = match host.try_borrow_mut() {
            Ok(mut h) => {
                let (handled, a11y) = h.handle_message(message, wparam, lparam);
                let events = h.drain_wire_events();
                (handled, a11y, events)
            }
            Err(_) => (false, None, Vec::new()),
        };
        if let Some(events) = a11y_events {
            events.raise();
        }
        if !wire_events.is_empty() {
            // Temporarily take the event callback out of `POPUPS` so it may
            // inspect or dismiss the popup without causing a `RefCell` conflict.
            let mut cb = POPUPS.with(|map| {
                map.borrow_mut()
                    .get_mut(&(hwnd as usize))
                    .and_then(|entry| entry.on_events.take())
            });
            let mut should_dismiss = false;
            if let Some(ref mut handler) = cb
                && let Ok(mut h) = host.try_borrow_mut()
            {
                should_dismiss = handler(hwnd, &mut h, wire_events);
            }
            POPUPS.with(|map| {
                if let Some(entry) = map.borrow_mut().get_mut(&(hwnd as usize))
                    && !entry.dismissed
                {
                    entry.on_events = cb;
                }
            });
            if should_dismiss {
                trigger_dismiss(hwnd, DismissReason::Programmatic, true);
            }
        }
        if handled {
            return 0;
        }
    }

    // SAFETY: Standard fallback for unhandled Win32 messages.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}
