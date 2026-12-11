//! Win32 DirectComposition overlay host for the four Fluent 2 overlay
//! surfaces: Flyout, Menu, Tooltip, and Dialog.
//!
//! The module has two layers:
//!
//! - A Win32-free core: monitor work-area placement (`place_overlay_rect`),
//!   the light-dismiss / submenu / modal stack (`OverlayManager`), the
//!   tooltip hover scheduler (`TooltipController`), the backdrop and window
//!   style decisions, and the owner-disable RAII guard (`OwnerDisableGuard`,
//!   generic over `OwnerWindow`). These take plain integers and rectangles so
//!   they are unit tested without windows.
//! - A thin Win32 shell: borderless `RocSceneOverlay` popup windows backed by
//!   `SceneHost` (`vello_cpu` + DirectComposition premultiplied swap chain,
//!   GDI fallback, `accesskit_windows` UIA), the DWM corner and transient
//!   backdrop attributes, and per-thread mouse / keyboard / call-window hooks
//!   that route outside presses, Escape and app deactivation into the core.
//!
//! No new DLL is imported: `d3d11.dll` / `dcomp.dll` stay behind the
//! compositor's `LoadLibraryW`, and the DWM, user32, kernel32 and advapi32
//! functions used here are already linked by the host.
//!
//! Re-entrancy follows the rest of `scene`: no `RefCell` borrow is held across
//! a call that can send window messages (`ShowWindow`, `DestroyWindow`,
//! `SetFocus`, `SetActiveWindow`), UIA `WM_GETOBJECT` replies are completed
//! through `DeferredGetObject` outside every borrow, UIA actions arrive as
//! posted `SCENE_A11Y_ACTION` messages, and overlay events are queued and
//! announced to the owner with a posted `OVERLAY_EVENTS` message.

// The owner window route (`host/src/window`) does not open overlays yet; the
// integration that wires `OverlayStack` into it lands separately. Tests
// exercise every item here.
#![cfg_attr(
    not(test),
    allow(
        dead_code,
        reason = "OverlayStack is wired into the window route by the overlay integration"
    )
)]

#[path = "overlay_bridge.rs"]
pub(crate) mod bridge;

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::fmt;
use std::ptr::{null, null_mut};
use std::rc::{Rc, Weak};
use std::sync::OnceLock;

use host_scene::{A11yRole, NodeId};
use windows::Win32::Foundation::HWND as WinRsHwnd;
use windows::Win32::UI::Accessibility::{IRawElementProviderSimple, UiaHostProviderFromHwnd};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMSBT_TRANSIENTWINDOW, DWMWA_SYSTEMBACKDROP_TYPE, DWMWA_USE_IMMERSIVE_DARK_MODE,
    DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND, DWMWCP_ROUNDSMALL, DwmExtendFrameIntoClientArea,
};
use windows_sys::Win32::Graphics::Gdi::{
    ClientToScreen, GetMonitorInfoW, HDC, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromRect,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW,
};
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows_sys::Win32::UI::Controls::MARGINS;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    EnableWindow, GetActiveWindow, GetFocus, IsWindowEnabled, SetActiveWindow, SetFocus, VK_BACK,
    VK_DELETE, VK_DOWN, VK_END, VK_ESCAPE, VK_HOME, VK_INSERT, VK_LEFT, VK_LMENU, VK_MENU, VK_NEXT,
    VK_PRIOR, VK_RIGHT, VK_RMENU, VK_SPACE, VK_TAB, VK_UP,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CS_DBLCLKS, CWPSTRUCT, CallNextHookEx, CreateWindowExW, DLGC_WANTALLKEYS, DefWindowProcW,
    DestroyWindow, GA_ROOT, GA_ROOTOWNER, GetAncestor, GetClientRect, GetForegroundWindow,
    GetWindowThreadProcessId, HC_ACTION, HHOOK, HTTRANSPARENT, HWND_TOP, IDC_ARROW, IsChild,
    IsWindow, LoadCursorW, MA_NOACTIVATE, MOUSEHOOKSTRUCT, PostMessageW, RegisterClassExW,
    SPI_GETHIGHCONTRAST, SPI_GETMOUSEHOVERTIME, SW_HIDE, SW_SHOW, SW_SHOWNOACTIVATE,
    SWP_NOACTIVATE, SWP_NOZORDER, SetWindowsHookExW, ShowWindow, SystemParametersInfoW,
    UnhookWindowsHookEx, WA_INACTIVE, WH_CALLWNDPROC, WH_KEYBOARD, WH_MOUSE, WM_ACTIVATE,
    WM_ACTIVATEAPP, WM_APP, WM_CANCELMODE, WM_CLOSE, WM_DPICHANGED, WM_ERASEBKGND, WM_GETDLGCODE,
    WM_GETOBJECT, WM_KEYDOWN, WM_KILLFOCUS, WM_LBUTTONDOWN, WM_MBUTTONDOWN, WM_MOUSEACTIVATE,
    WM_NCDESTROY, WM_NCHITTEST, WM_NCLBUTTONDOWN, WM_NCMBUTTONDOWN, WM_NCRBUTTONDOWN,
    WM_NCXBUTTONDOWN, WM_PAINT, WM_PRINTCLIENT, WM_RBUTTONDOWN, WM_SYSKEYDOWN, WM_XBUTTONDOWN,
    WNDCLASSEXW, WS_CLIPSIBLINGS, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT, WS_POPUP,
};
use windows_sys::core::{PCWSTR, w};

use crate::win32::SCENE_A11Y_ACTION;

use super::a11y::{
    A11yShell, handle_wm_getobject_for_hwnd, is_placeholder, root_provider_for_hwnd,
};
use super::uia_ext;
use super::{SCENE_CHILD_EVENTS, SceneHandle, SceneHost, SceneWireEvent, lookup_host};

// =============================================================================
// Geometry (pure)
// =============================================================================

/// A rectangle in physical screen pixels (`left`/`top` inclusive,
/// `right`/`bottom` exclusive), mirroring Win32 `RECT` without depending on it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) struct OverlayRect {
    pub(crate) left: i32,
    pub(crate) top: i32,
    pub(crate) right: i32,
    pub(crate) bottom: i32,
}

impl OverlayRect {
    pub(crate) const fn new(left: i32, top: i32, right: i32, bottom: i32) -> Self {
        Self {
            left,
            top,
            right,
            bottom,
        }
    }

    pub(crate) const fn from_origin_size(x: i32, y: i32, width: i32, height: i32) -> Self {
        Self::new(x, y, x.saturating_add(width), y.saturating_add(height))
    }

    /// A zero-size rectangle at a point (a pointer position).
    pub(crate) const fn point(x: i32, y: i32) -> Self {
        Self::new(x, y, x, y)
    }

    pub(crate) const fn width(self) -> i32 {
        self.right.saturating_sub(self.left)
    }

    pub(crate) const fn height(self) -> i32 {
        self.bottom.saturating_sub(self.top)
    }

    pub(crate) const fn is_empty(self) -> bool {
        self.width() <= 0 || self.height() <= 0
    }

    pub(crate) const fn contains(self, x: i32, y: i32) -> bool {
        x >= self.left && x < self.right && y >= self.top && y < self.bottom
    }

    pub(crate) const fn contains_rect(self, other: Self) -> bool {
        other.left >= self.left
            && other.top >= self.top
            && other.right <= self.right
            && other.bottom <= self.bottom
    }

    pub(crate) const fn inset(self, by: i32) -> Self {
        Self::new(
            self.left.saturating_add(by),
            self.top.saturating_add(by),
            self.right.saturating_sub(by),
            self.bottom.saturating_sub(by),
        )
    }

    pub(crate) fn intersect(self, other: Self) -> Option<Self> {
        let rect = Self::new(
            self.left.max(other.left),
            self.top.max(other.top),
            self.right.min(other.right),
            self.bottom.min(other.bottom),
        );
        (!rect.is_empty()).then_some(rect)
    }
}

impl From<RECT> for OverlayRect {
    fn from(rect: RECT) -> Self {
        Self::new(rect.left, rect.top, rect.right, rect.bottom)
    }
}

impl From<OverlayRect> for RECT {
    fn from(rect: OverlayRect) -> Self {
        Self {
            left: rect.left,
            top: rect.top,
            right: rect.right,
            bottom: rect.bottom,
        }
    }
}

/// Where an overlay opens relative to its anchor (canonical 12-anchor set).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OverlayPlacement {
    /// Above the anchor, left edges aligned. Flips below when it does not fit.
    TopStart,
    /// Above the anchor, centred on it (flyout and tooltip default). Flips
    /// below when it does not fit.
    Top,
    /// Above the anchor, right edges aligned. Flips below when it does not fit.
    TopEnd,
    /// Below the anchor, left edges aligned (`BottomEdgeAlignedLeft`, used by
    /// menu buttons). Flips above when it does not fit below.
    BottomStart,
    /// Below the anchor, centred on it. Flips above when it does not fit.
    Bottom,
    /// Below the anchor, right edges aligned. Flips above when it does not fit.
    BottomEnd,
    /// Left of the anchor, top edges aligned. Flips to the right when it does
    /// not fit; bottom-aligns when too low.
    LeftStart,
    /// Left of the anchor, vertically centred on it. Flips to the right when it
    /// does not fit.
    Left,
    /// Right of the anchor, top edges aligned (submenus). Flips to the left
    /// when it does not fit; bottom-aligns when too low.
    RightStart,
    /// Right of the anchor, vertically centred on it. Flips to the left when it
    /// does not fit.
    Right,
    /// Top-left corner at the anchor's top-left point (context menu at the
    /// pointer). Opens leftward / upward when it would overflow.
    Cursor,
    /// Centred on the anchor, which is the owner window rect (dialogs).
    CenterInOwner,
}

/// The side of the anchor an overlay ended up on (drives the entrance
/// animation direction).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OverlaySide {
    Below,
    Above,
    Right,
    Left,
    Center,
}

/// DIP metrics for one placement, scaled by `dpi` (96 = 100 %).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PlacementMetrics {
    pub(crate) dpi: u32,
    /// Gap between anchor and overlay on the side it opens toward. Negative
    /// values overlap the anchor (submenus overlap their item by 4).
    pub(crate) gap_dip: i32,
    /// Minimum distance kept from every edge of the bounds.
    pub(crate) margin_dip: i32,
    /// Spec minimum size. Only the height can shrink to fit one side of the
    /// anchor, and never below this; any size is still capped to the bounds.
    pub(crate) min_size_dip: (i32, i32),
}

impl PlacementMetrics {
    /// Flyout placement: 4 DIP gap to target and window edge, min 96 x 40.
    pub(crate) const fn flyout(dpi: u32) -> Self {
        Self {
            dpi,
            gap_dip: 4,
            margin_dip: 4,
            min_size_dip: (96, 40),
        }
    }

    /// Menu placement: 4 DIP gap and margin, min 96 x 32.
    pub(crate) const fn menu(dpi: u32) -> Self {
        Self {
            dpi,
            gap_dip: 4,
            margin_dip: 4,
            min_size_dip: (96, 32),
        }
    }

    /// Submenu placement: `x = subItem.right - 4` (4 DIP overlap).
    pub(crate) const fn submenu(dpi: u32) -> Self {
        Self {
            gap_dip: -4,
            ..Self::menu(dpi)
        }
    }

    /// Context menu placement: top-left at the pointer, no gap.
    pub(crate) const fn context_menu(dpi: u32) -> Self {
        Self {
            gap_dip: 0,
            ..Self::menu(dpi)
        }
    }

    /// Tooltip placement: 20 (mouse) / 12 (keyboard) / 44 (touch) DIP gap,
    /// clamped 2 DIP (`TOOLTIP_TOLERANCE`) inside the work area, no minimum size.
    pub(crate) const fn tooltip(dpi: u32, trigger: TooltipTrigger) -> Self {
        let gap_dip = match trigger {
            TooltipTrigger::Pointer => 20,
            TooltipTrigger::Keyboard => 12,
            TooltipTrigger::Touch => 44,
        };
        Self {
            dpi,
            gap_dip,
            margin_dip: 2,
            min_size_dip: (0, 0),
        }
    }

    /// Dialog placement: centered, min 320 x 184, 4 DIP from the work-area edge.
    pub(crate) const fn dialog(dpi: u32) -> Self {
        Self {
            dpi,
            gap_dip: 0,
            margin_dip: 4,
            min_size_dip: (320, 184),
        }
    }

    pub(crate) const fn for_kind(kind: OverlayKind, dpi: u32) -> Self {
        match kind {
            OverlayKind::Flyout => Self::flyout(dpi),
            OverlayKind::Menu => Self::menu(dpi),
            OverlayKind::Tooltip => Self::tooltip(dpi, TooltipTrigger::Pointer),
            OverlayKind::Dialog => Self::dialog(dpi),
        }
    }

    pub(crate) fn px(self, dip: i32) -> i32 {
        dip_to_px(f64::from(dip), self.dpi)
    }
}

/// Scale DIPs to physical pixels at `dpi`, rounding to nearest.
pub(crate) fn dip_to_px(dip: f64, dpi: u32) -> i32 {
    let dpi = if dpi == 0 { 96 } else { dpi };
    (dip * f64::from(dpi) / 96.0).round() as i32
}

/// The resolved placement of an overlay.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PlacedOverlay {
    /// Final window rect in physical screen pixels.
    pub(crate) rect: OverlayRect,
    pub(crate) side: OverlaySide,
    /// True when the overlay opened away from its preferred side.
    pub(crate) flipped: bool,
    /// True when the overlay is smaller than requested (its content scrolls).
    pub(crate) shrunk: bool,
}

/// Keep `[pos, pos + len)` inside `[lo, hi)` when it fits; otherwise pin it
/// to `lo`.
fn clamp_axis(pos: i32, len: i32, lo: i32, hi: i32) -> i32 {
    if hi.saturating_sub(lo) <= len {
        lo
    } else {
        pos.clamp(lo, hi - len)
    }
}

/// Place an overlay of `size` (physical pixels) next to `anchor` inside
/// `work_area` (the monitor work area from `MonitorFromRect` +
/// `GetMonitorInfoW`, or the owner window for constrained flyouts).
///
/// - Vertical placements open on the preferred side, flip to the opposite
///   side when only that fits, and otherwise stay on the preferred side
///   shrunk to the space there, never below the minimum size.
/// - `RightStart` follows submenu rules: right, else left, else against the
///   edge with more room; bottom-aligned with the anchor when it would run
///   off the bottom, then the top of the bounds.
/// - `Cursor` follows the context-menu rule: shift left / up by its own size
///   when it would overflow.
/// - `CenterInOwner` centres on the anchor.
///
/// Every result is clamped inside `work_area` inset by the margin, and an
/// overlay larger than that area is shrunk to it.
pub(crate) fn place_overlay_rect(
    anchor: OverlayRect,
    size: (i32, i32),
    placement: OverlayPlacement,
    work_area: OverlayRect,
    metrics: PlacementMetrics,
) -> PlacedOverlay {
    let gap = metrics.px(metrics.gap_dip);
    let margin = metrics.px(metrics.margin_dip).max(0);
    let requested = (size.0.max(1), size.1.max(1));

    let inset = work_area.inset(margin);
    let bounds = if !inset.is_empty() {
        inset
    } else if !work_area.is_empty() {
        work_area
    } else {
        // No usable work area: open below the anchor, unclamped.
        return PlacedOverlay {
            rect: OverlayRect::from_origin_size(
                anchor.left,
                anchor.bottom.saturating_add(gap),
                requested.0,
                requested.1,
            ),
            side: OverlaySide::Below,
            flipped: false,
            shrunk: false,
        };
    };

    let min_h = metrics.px(metrics.min_size_dip.1).max(1);
    let mut w = requested.0.min(bounds.width());
    let mut h = requested.1.min(bounds.height());
    let mut flipped = false;

    let (x, y, side) = match placement {
        OverlayPlacement::TopStart
        | OverlayPlacement::Top
        | OverlayPlacement::TopEnd
        | OverlayPlacement::BottomStart
        | OverlayPlacement::Bottom
        | OverlayPlacement::BottomEnd => {
            let below_space = bounds.bottom - anchor.bottom.saturating_add(gap);
            let above_space = anchor.top.saturating_sub(gap) - bounds.top;
            let prefer_below = matches!(
                placement,
                OverlayPlacement::BottomStart
                    | OverlayPlacement::Bottom
                    | OverlayPlacement::BottomEnd
            );
            let (preferred, opposite) = if prefer_below {
                (below_space, above_space)
            } else {
                (above_space, below_space)
            };
            let below = if preferred >= h {
                prefer_below
            } else if opposite >= h {
                flipped = true;
                !prefer_below
            } else {
                h = preferred.clamp(min_h.min(h), h).max(1);
                prefer_below
            };
            let y = if below {
                anchor.bottom.saturating_add(gap)
            } else {
                anchor.top.saturating_sub(gap).saturating_sub(h)
            };
            let x = match placement {
                OverlayPlacement::BottomStart | OverlayPlacement::TopStart => anchor.left,
                OverlayPlacement::BottomEnd | OverlayPlacement::TopEnd => anchor.right - w,
                _ => anchor.left + (anchor.width() - w) / 2,
            };
            let side = if below {
                OverlaySide::Below
            } else {
                OverlaySide::Above
            };
            (x, y, side)
        }
        OverlayPlacement::LeftStart
        | OverlayPlacement::Left
        | OverlayPlacement::RightStart
        | OverlayPlacement::Right => {
            let prefer_right = matches!(
                placement,
                OverlayPlacement::RightStart | OverlayPlacement::Right
            );
            let right_x = anchor.right.saturating_add(gap);
            let left_x = anchor.left.saturating_sub(gap).saturating_sub(w);
            let (x, side) = if prefer_right {
                if right_x.saturating_add(w) <= bounds.right {
                    (right_x, OverlaySide::Right)
                } else if left_x >= bounds.left {
                    flipped = true;
                    (left_x, OverlaySide::Left)
                } else if bounds.right - anchor.right >= anchor.left - bounds.left {
                    (bounds.right - w, OverlaySide::Right)
                } else {
                    flipped = true;
                    (bounds.left, OverlaySide::Left)
                }
            } else if left_x >= bounds.left {
                (left_x, OverlaySide::Left)
            } else if right_x.saturating_add(w) <= bounds.right {
                flipped = true;
                (right_x, OverlaySide::Right)
            } else if anchor.left - bounds.left >= bounds.right - anchor.right {
                (bounds.left, OverlaySide::Left)
            } else {
                flipped = true;
                (bounds.right - w, OverlaySide::Right)
            };
            let y = match placement {
                OverlayPlacement::LeftStart | OverlayPlacement::RightStart => {
                    let mut y = anchor.top;
                    if y.saturating_add(h) > bounds.bottom {
                        y = anchor.bottom - h;
                    }
                    if y < bounds.top {
                        y = bounds.top;
                    }
                    y
                }
                _ => anchor.top + (anchor.height() - h) / 2,
            };
            (x, y, side)
        }
        OverlayPlacement::Cursor => {
            let (px, py) = (anchor.left, anchor.top);
            let x = if px.saturating_add(w) > bounds.right {
                flipped = true;
                px - w
            } else {
                px
            };
            let (y, side) = if py.saturating_add(h) > bounds.bottom {
                flipped = true;
                (py - h, OverlaySide::Above)
            } else {
                (py, OverlaySide::Below)
            };
            (x, y, side)
        }
        OverlayPlacement::CenterInOwner => (
            anchor.left + (anchor.width() - w) / 2,
            anchor.top + (anchor.height() - h) / 2,
            OverlaySide::Center,
        ),
    };

    w = w.max(1);
    h = h.max(1);
    let x = clamp_axis(x, w, bounds.left, bounds.right);
    let y = clamp_axis(y, h, bounds.top, bounds.bottom);
    PlacedOverlay {
        rect: OverlayRect::from_origin_size(x, y, w, h),
        side,
        flipped,
        shrunk: w < requested.0 || h < requested.1,
    }
}

// =============================================================================
// Tooltip hover scheduler (pure)
// =============================================================================

/// The input that opened (or would open) a tooltip.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum TooltipTrigger {
    Pointer,
    Keyboard,
    Touch,
}

/// Tooltip delays in milliseconds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct TooltipTiming {
    pub(crate) pointer_initial_ms: u64,
    pub(crate) pointer_reshow_ms: u64,
    pub(crate) keyboard_initial_ms: u64,
    pub(crate) keyboard_reshow_ms: u64,
    pub(crate) touch_initial_ms: u64,
    pub(crate) touch_reshow_ms: u64,
    /// A tooltip opened within this long after another closed (or while one
    /// is visible) uses the re-show delay (`BETWEEN_SHOW_DELAY_MS`).
    pub(crate) reshow_window_ms: u64,
    /// Grace period after the pointer leaves the safe zone before a visible
    /// tooltip hides. Defaults to 0 (closes immediately); re-entering cancels.
    pub(crate) hide_delay_ms: u64,
}

impl TooltipTiming {
    /// `SPI_GETMOUSEHOVERTIME` default.
    pub(crate) const DEFAULT_HOVER_TIME_MS: u32 = 400;

    /// Derive the spec delays from the system hover time `x`: pointer 2x
    /// initial / 1.5x re-show (*Our rule*: WinUI's documented intent),
    /// keyboard 2x / 2x, touch 1x / 0, re-show window 200 ms, no hide delay.
    pub(crate) const fn from_hover_time(hover_ms: u32) -> Self {
        let x = hover_ms as u64;
        Self {
            pointer_initial_ms: x * 2,
            pointer_reshow_ms: x * 3 / 2,
            keyboard_initial_ms: x * 2,
            keyboard_reshow_ms: x * 2,
            touch_initial_ms: x,
            touch_reshow_ms: 0,
            reshow_window_ms: 200,
            hide_delay_ms: 0,
        }
    }

    /// The open delay for `trigger`, warm (`reshow`) or cold.
    pub(crate) const fn delay(self, trigger: TooltipTrigger, warm: bool) -> u64 {
        match (trigger, warm) {
            (TooltipTrigger::Pointer, false) => self.pointer_initial_ms,
            (TooltipTrigger::Pointer, true) => self.pointer_reshow_ms,
            (TooltipTrigger::Keyboard, false) => self.keyboard_initial_ms,
            (TooltipTrigger::Keyboard, true) => self.keyboard_reshow_ms,
            (TooltipTrigger::Touch, false) => self.touch_initial_ms,
            (TooltipTrigger::Touch, true) => self.touch_reshow_ms,
        }
    }

    /// Read `SPI_GETMOUSEHOVERTIME` and derive the spec delays from it.
    pub(crate) fn read_system() -> Self {
        let mut hover: u32 = Self::DEFAULT_HOVER_TIME_MS;
        // SAFETY: `SPI_GETMOUSEHOVERTIME` writes one `UINT` to the out pointer.
        let ok = unsafe {
            SystemParametersInfoW(
                SPI_GETMOUSEHOVERTIME,
                0,
                (&mut hover as *mut u32).cast::<c_void>(),
                0,
            )
        } != 0;
        Self::from_hover_time(if ok && hover > 0 {
            hover
        } else {
            Self::DEFAULT_HOVER_TIME_MS
        })
    }
}

impl Default for TooltipTiming {
    fn default() -> Self {
        Self::from_hover_time(Self::DEFAULT_HOVER_TIME_MS)
    }
}

/// Keys that leave an open tooltip visible; any other key down (including
/// Escape) closes it.
pub(crate) const fn tooltip_key_keeps_open(vk: u16) -> bool {
    matches!(
        vk,
        VK_MENU
            | VK_LMENU
            | VK_RMENU
            | VK_BACK
            | VK_DELETE
            | VK_INSERT
            | VK_HOME
            | VK_END
            | VK_PRIOR
            | VK_NEXT
            | VK_LEFT
            | VK_UP
            | VK_RIGHT
            | VK_DOWN
            | VK_SPACE
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum TooltipPhase<K> {
    Idle,
    Pending {
        target: K,
        trigger: TooltipTrigger,
        due_ms: u64,
    },
    Shown {
        target: K,
        trigger: TooltipTrigger,
    },
    Hiding {
        target: K,
        trigger: TooltipTrigger,
        due_ms: u64,
    },
    /// Closed by a press on `target`; stays closed until the pointer leaves.
    Suppressed {
        target: K,
    },
}

/// What the shell must do after a `TooltipController` input: hide the
/// visible tooltip of `hide`, then show one for `show`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[must_use]
pub(crate) struct TooltipUpdate<K> {
    pub(crate) hide: Option<K>,
    pub(crate) show: Option<(K, TooltipTrigger)>,
}

impl<K> TooltipUpdate<K> {
    pub(crate) const fn none() -> Self {
        Self {
            hide: None,
            show: None,
        }
    }

    pub(crate) const fn is_empty(&self) -> bool {
        self.hide.is_none() && self.show.is_none()
    }
}

/// Pure tooltip hover and focus scheduler. One automatic tooltip exists at a
/// time. Time is passed in as monotonic milliseconds; the shell arms a timer
/// for `deadline()` and calls `tick`.
#[derive(Clone, Debug)]
pub(crate) struct TooltipController<K> {
    timing: TooltipTiming,
    phase: TooltipPhase<K>,
    last_hidden_ms: Option<u64>,
}

impl<K: Copy + Eq> TooltipController<K> {
    pub(crate) const fn new(timing: TooltipTiming) -> Self {
        Self {
            timing,
            phase: TooltipPhase::Idle,
            last_hidden_ms: None,
        }
    }

    pub(crate) const fn timing(&self) -> TooltipTiming {
        self.timing
    }

    /// The target whose tooltip is on screen (including during a hide grace).
    pub(crate) fn visible(&self) -> Option<K> {
        match self.phase {
            TooltipPhase::Shown { target, .. } | TooltipPhase::Hiding { target, .. } => {
                Some(target)
            }
            _ => None,
        }
    }

    /// The target waiting for its open delay.
    pub(crate) fn pending(&self) -> Option<K> {
        match self.phase {
            TooltipPhase::Pending { target, .. } => Some(target),
            _ => None,
        }
    }

    /// When `tick` next has work to do.
    pub(crate) fn deadline(&self) -> Option<u64> {
        match self.phase {
            TooltipPhase::Pending { due_ms, .. } | TooltipPhase::Hiding { due_ms, .. } => {
                Some(due_ms)
            }
            _ => None,
        }
    }

    fn current_target(&self) -> Option<K> {
        match self.phase {
            TooltipPhase::Idle => None,
            TooltipPhase::Pending { target, .. }
            | TooltipPhase::Shown { target, .. }
            | TooltipPhase::Hiding { target, .. }
            | TooltipPhase::Suppressed { target } => Some(target),
        }
    }

    fn is_warm(&self, now_ms: u64) -> bool {
        matches!(
            self.phase,
            TooltipPhase::Shown { .. } | TooltipPhase::Hiding { .. }
        ) || self
            .last_hidden_ms
            .is_some_and(|hidden| now_ms.saturating_sub(hidden) <= self.timing.reshow_window_ms)
    }

    /// Close whatever is open or pending; returns the target that was visible.
    fn hide_now(&mut self, now_ms: u64) -> Option<K> {
        let visible = self.visible();
        if visible.is_some() {
            self.last_hidden_ms = Some(now_ms);
        }
        self.phase = TooltipPhase::Idle;
        visible
    }

    fn begin(&mut self, target: K, trigger: TooltipTrigger, now_ms: u64) -> TooltipUpdate<K> {
        let warm = self.is_warm(now_ms);
        let hide = self.hide_now(now_ms);
        let delay = self.timing.delay(trigger, warm);
        if delay == 0 {
            self.phase = TooltipPhase::Shown { target, trigger };
            return TooltipUpdate {
                hide,
                show: Some((target, trigger)),
            };
        }
        self.phase = TooltipPhase::Pending {
            target,
            trigger,
            due_ms: now_ms.saturating_add(delay),
        };
        TooltipUpdate { hide, show: None }
    }

    fn enter(&mut self, target: K, trigger: TooltipTrigger, now_ms: u64) -> TooltipUpdate<K> {
        match self.phase {
            TooltipPhase::Suppressed { target: t }
            | TooltipPhase::Pending { target: t, .. }
            | TooltipPhase::Shown { target: t, .. }
                if t == target =>
            {
                TooltipUpdate::none()
            }
            TooltipPhase::Hiding {
                target: t,
                trigger: shown_by,
                ..
            } if t == target => {
                self.phase = TooltipPhase::Shown {
                    target,
                    trigger: shown_by,
                };
                TooltipUpdate::none()
            }
            _ => self.begin(target, trigger, now_ms),
        }
    }

    /// The pointer entered `target`. Moving within the same target does not
    /// restart the timer; entering another target while a tooltip is visible
    /// (or just closed) uses the warm re-show delay.
    pub(crate) fn pointer_enter(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        self.enter(target, TooltipTrigger::Pointer, now_ms)
    }

    /// A touch contact started on `target`.
    pub(crate) fn touch_down(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        self.enter(target, TooltipTrigger::Touch, now_ms)
    }

    /// The pointer (or touch contact) left `target`'s safe zone: the hull of
    /// the owner and its tooltip. Cancels a pending open; hides a visible
    /// pointer tooltip after `hide_delay_ms`. Keyboard tooltips ignore it.
    pub(crate) fn pointer_leave(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        match self.phase {
            TooltipPhase::Pending {
                target: t, trigger, ..
            } if t == target && trigger != TooltipTrigger::Keyboard => {
                self.phase = TooltipPhase::Idle;
                TooltipUpdate::none()
            }
            TooltipPhase::Shown { target: t, trigger }
                if t == target && trigger != TooltipTrigger::Keyboard =>
            {
                if self.timing.hide_delay_ms == 0 {
                    TooltipUpdate {
                        hide: self.hide_now(now_ms),
                        show: None,
                    }
                } else {
                    self.phase = TooltipPhase::Hiding {
                        target,
                        trigger,
                        due_ms: now_ms.saturating_add(self.timing.hide_delay_ms),
                    };
                    TooltipUpdate::none()
                }
            }
            TooltipPhase::Suppressed { target: t } if t == target => {
                self.phase = TooltipPhase::Idle;
                TooltipUpdate::none()
            }
            _ => TooltipUpdate::none(),
        }
    }

    /// `target` received keyboard focus (or programmatic UIA focus). Pointer
    /// focus must not call this.
    pub(crate) fn focus(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        if self.current_target() == Some(target) {
            return TooltipUpdate::none();
        }
        self.begin(target, TooltipTrigger::Keyboard, now_ms)
    }

    /// `target` lost focus: close its tooltip.
    pub(crate) fn blur(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        self.close_if_current(target, now_ms)
    }

    /// `target` was disabled, hidden or removed: close its tooltip.
    pub(crate) fn target_removed(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        self.close_if_current(target, now_ms)
    }

    fn close_if_current(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        if self.current_target() != Some(target) {
            return TooltipUpdate::none();
        }
        TooltipUpdate {
            hide: self.hide_now(now_ms),
            show: None,
        }
    }

    /// A pointer press on `target`: close at once and stay closed until the
    /// pointer leaves (*Our rule*, as Win32 tooltips do).
    pub(crate) fn press(&mut self, target: K, now_ms: u64) -> TooltipUpdate<K> {
        let hide = self.hide_now(now_ms);
        self.phase = TooltipPhase::Suppressed { target };
        TooltipUpdate { hide, show: None }
    }

    /// A key went down. Closes the tooltip (and any pending one) unless the
    /// key is one of `tooltip_key_keeps_open`.
    pub(crate) fn key_down(&mut self, vk: u16, now_ms: u64) -> TooltipUpdate<K> {
        if tooltip_key_keeps_open(vk) || self.current_target().is_none() {
            return TooltipUpdate::none();
        }
        TooltipUpdate {
            hide: self.hide_now(now_ms),
            show: None,
        }
    }

    /// Advance timers to `now_ms`.
    pub(crate) fn tick(&mut self, now_ms: u64) -> TooltipUpdate<K> {
        match self.phase {
            TooltipPhase::Pending {
                target,
                trigger,
                due_ms,
            } if now_ms >= due_ms => {
                self.phase = TooltipPhase::Shown { target, trigger };
                TooltipUpdate {
                    hide: None,
                    show: Some((target, trigger)),
                }
            }
            TooltipPhase::Hiding { due_ms, .. } if now_ms >= due_ms => TooltipUpdate {
                hide: self.hide_now(now_ms),
                show: None,
            },
            _ => TooltipUpdate::none(),
        }
    }
}

// =============================================================================
// Overlay stack, light dismiss and modal rules (pure)
// =============================================================================

/// Stable identity of an open overlay within one `OverlayManager`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub(crate) struct OverlayId(u32);

impl OverlayId {
    pub(crate) const fn get(self) -> u32 {
        self.0
    }
}

/// The four Fluent 2 overlay surfaces.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum OverlayKind {
    Flyout,
    Menu,
    Tooltip,
    Dialog,
}

impl OverlayKind {
    /// Flyouts, menus and tooltips light-dismiss; dialogs never do.
    pub(crate) const fn light_dismiss(self) -> bool {
        !matches!(self, Self::Dialog)
    }

    /// `DWMWA_WINDOW_CORNER_PREFERENCE`: `radius.overlay` 8 for flyouts,
    /// menus and dialogs; `radius.control` 4 for tooltips.
    pub(crate) const fn corner_preference(self) -> i32 {
        match self {
            Self::Tooltip => DWMWCP_ROUNDSMALL,
            Self::Flyout | Self::Menu | Self::Dialog => DWMWCP_ROUND,
        }
    }
}

/// Why an overlay closed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DismissReason {
    /// Escape key down: one level per press.
    Escape,
    /// Pointer press outside every open light-dismiss overlay.
    OutsideClick,
    /// The app (or the overlay chain) lost activation, or the system sent
    /// `WM_CANCELMODE`.
    Deactivated,
    /// A non-special key went down while a tooltip was open.
    KeyPress,
    /// Another overlay opened in its place.
    Replaced,
    /// Its parent overlay closed.
    ParentDismissed,
    /// The overlay's DPI changed (*Our rule*: close and let the user reopen).
    DpiChanged,
    /// The window received `WM_CLOSE` (for example Alt+F4 on a dialog).
    CloseRequest,
    /// The app closed it.
    Programmatic,
}

/// What happened to the overlay stack, for the owner to forward to Roc.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OverlayEvent {
    Opened {
        id: OverlayId,
        kind: OverlayKind,
    },
    Dismissed {
        id: OverlayId,
        kind: OverlayKind,
        reason: DismissReason,
    },
}

/// One open overlay, in stacking order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct OverlayEntry {
    pub(crate) id: OverlayId,
    pub(crate) kind: OverlayKind,
    pub(crate) parent: Option<OverlayId>,
    /// Screen rect of the overlay window.
    pub(crate) rect: OverlayRect,
    /// Presses here do not light-dismiss (the overlay's own target button,
    /// so a second click toggles it closed instead of reopening it).
    pub(crate) pass_through: Option<OverlayRect>,
    /// Whether an outside pointer press dismisses this overlay. Defaults to
    /// `kind.light_dismiss()`, and can be opted in on `OverlayKind::Dialog` via
    /// `overlay-dismiss-on-outside="true"`.
    pub(crate) dismiss_on_outside: bool,
}

/// The result of a pointer press routed through light dismiss.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct PressOutcome {
    pub(crate) events: Vec<OverlayEvent>,
    /// True when the press must not reach the window under it (an outside
    /// press that triggers light dismiss is consumed).
    pub(crate) consume: bool,
}

/// Errors from opening or managing overlays.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum OverlayError {
    /// Only one dialog may be open per owner.
    DialogAlreadyOpen { open: OverlayId },
    /// The requested parent is not open.
    UnknownParent { parent: OverlayId },
    /// Tooltips cannot parent other overlays.
    TooltipParent { parent: OverlayId },
    /// The overlay stack is borrowed by an outer call on this thread.
    StackBusy,
    /// `RegisterClassExW` failed with this Win32 error.
    RegisterClass { code: i32 },
    /// `CreateWindowExW` failed with this Win32 error.
    CreateWindow { code: i32 },
    /// `GetMonitorInfoW` failed with this Win32 error.
    MonitorInfo { code: i32 },
    /// `SetWindowPos` failed with this Win32 error.
    Position { code: i32 },
    /// The scene could not be presented.
    Present { detail: String },
}

impl fmt::Display for OverlayError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::DialogAlreadyOpen { open } => {
                write!(
                    f,
                    "a dialog is already open on this owner (overlay {})",
                    open.0
                )
            }
            Self::UnknownParent { parent } => write!(f, "parent overlay {} is not open", parent.0),
            Self::TooltipParent { parent } => {
                write!(f, "tooltip overlay {} cannot parent an overlay", parent.0)
            }
            Self::StackBusy => f.write_str("the overlay stack is busy on this thread"),
            Self::RegisterClass { code } => {
                write!(f, "register the RocSceneOverlay class: Win32 error {code}")
            }
            Self::CreateWindow { code } => {
                write!(f, "create the overlay window: Win32 error {code}")
            }
            Self::MonitorInfo { code } => {
                write!(f, "read the overlay monitor work area: Win32 error {code}")
            }
            Self::Position { code } => write!(f, "position the overlay window: Win32 error {code}"),
            Self::Present { detail } => write!(f, "present the overlay scene: {detail}"),
        }
    }
}

impl std::error::Error for OverlayError {}

/// Pure overlay stack for one owner window: nesting (menu -> submenu,
/// dialog -> combo box / tooltip), light dismiss and the single-dialog rule.
/// Every mutation returns the events it caused, topmost overlay first.
#[derive(Clone, Debug, Default)]
pub(crate) struct OverlayManager {
    entries: Vec<OverlayEntry>,
    next_id: u32,
}

impl OverlayManager {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    /// Open overlays, bottom of the stack first.
    pub(crate) fn entries(&self) -> &[OverlayEntry] {
        &self.entries
    }

    pub(crate) fn len(&self) -> usize {
        self.entries.len()
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub(crate) fn get(&self, id: OverlayId) -> Option<&OverlayEntry> {
        self.entries.iter().find(|entry| entry.id == id)
    }

    pub(crate) fn contains(&self, id: OverlayId) -> bool {
        self.get(id).is_some()
    }

    pub(crate) fn topmost(&self) -> Option<OverlayId> {
        self.entries.last().map(|entry| entry.id)
    }

    /// The open dialog, if any.
    pub(crate) fn modal_dialog(&self) -> Option<OverlayId> {
        self.entries
            .iter()
            .rev()
            .find(|entry| entry.kind == OverlayKind::Dialog)
            .map(|entry| entry.id)
    }

    pub(crate) fn has_light_dismiss(&self) -> bool {
        self.entries.iter().any(|entry| entry.kind.light_dismiss())
    }

    /// Update an overlay's screen rect after it moved.
    pub(crate) fn set_rect(&mut self, id: OverlayId, rect: OverlayRect) -> bool {
        match self.entries.iter_mut().find(|entry| entry.id == id) {
            Some(entry) => {
                entry.rect = rect;
                true
            }
            None => false,
        }
    }

    /// Index just above the topmost dialog: light dismiss never reaches
    /// below it.
    fn modal_floor(&self) -> usize {
        self.entries
            .iter()
            .rposition(|entry| entry.kind == OverlayKind::Dialog)
            .map_or(0, |index| index + 1)
    }

    fn is_ancestor(&self, ancestor: OverlayId, mut id: OverlayId) -> bool {
        let mut steps = 0;
        while let Some(parent) = self.get(id).and_then(|entry| entry.parent) {
            if parent == ancestor {
                return true;
            }
            id = parent;
            steps += 1;
            if steps > self.entries.len() {
                break;
            }
        }
        false
    }

    /// Open an overlay at `rect` (screen pixels).
    ///
    /// - A tooltip replaces any open tooltip and leaves everything else open.
    /// - A dialog light-dismisses every light-dismiss overlay first; a second
    ///   dialog is rejected.
    /// - A flyout or menu with a `parent` nests under it, replacing the
    ///   parent's open children (sibling submenu); without a parent it
    ///   replaces the open light-dismiss chain above the dialog, if any.
    pub(crate) fn open(
        &mut self,
        kind: OverlayKind,
        parent: Option<OverlayId>,
        rect: OverlayRect,
        pass_through: Option<OverlayRect>,
    ) -> Result<(OverlayId, Vec<OverlayEvent>), OverlayError> {
        self.open_with_dismiss(kind, parent, rect, pass_through, kind.light_dismiss())
    }

    /// Open an overlay with explicit `dismiss_on_outside` behavior (e.g.
    /// opt-in outside-click dismissal on `OverlayKind::Dialog`).
    pub(crate) fn open_with_dismiss(
        &mut self,
        kind: OverlayKind,
        parent: Option<OverlayId>,
        rect: OverlayRect,
        pass_through: Option<OverlayRect>,
        dismiss_on_outside: bool,
    ) -> Result<(OverlayId, Vec<OverlayEvent>), OverlayError> {
        if let Some(parent) = parent {
            match self.get(parent) {
                None => return Err(OverlayError::UnknownParent { parent }),
                Some(entry) if entry.kind == OverlayKind::Tooltip => {
                    return Err(OverlayError::TooltipParent { parent });
                }
                Some(_) => {}
            }
        }
        if kind == OverlayKind::Dialog
            && let Some(open) = self.modal_dialog()
        {
            return Err(OverlayError::DialogAlreadyOpen { open });
        }

        let replaced: Vec<OverlayId> = match (kind, parent) {
            (OverlayKind::Tooltip, _) => self
                .entries
                .iter()
                .filter(|entry| entry.kind == OverlayKind::Tooltip)
                .map(|entry| entry.id)
                .collect(),
            (OverlayKind::Dialog, _) => self
                .entries
                .iter()
                .filter(|entry| entry.kind.light_dismiss())
                .map(|entry| entry.id)
                .collect(),
            (OverlayKind::Flyout | OverlayKind::Menu, Some(parent)) => {
                let above = self
                    .entries
                    .iter()
                    .position(|entry| entry.id == parent)
                    .map_or(self.entries.len(), |index| index + 1);
                self.entries[above..]
                    .iter()
                    .filter(|entry| matches!(entry.kind, OverlayKind::Flyout | OverlayKind::Menu))
                    .map(|entry| entry.id)
                    .collect()
            }
            (OverlayKind::Flyout | OverlayKind::Menu, None) => self.entries[self.modal_floor()..]
                .iter()
                .filter(|entry| matches!(entry.kind, OverlayKind::Flyout | OverlayKind::Menu))
                .map(|entry| entry.id)
                .collect(),
        };
        let mut events = self.dismiss_many(&replaced, DismissReason::Replaced);

        self.next_id = self.next_id.wrapping_add(1);
        let id = OverlayId(self.next_id);
        self.entries.push(OverlayEntry {
            id,
            kind,
            parent,
            rect,
            pass_through,
            dismiss_on_outside,
        });
        events.push(OverlayEvent::Opened { id, kind });
        Ok((id, events))
    }

    /// Close `id` and everything nested under it, children first.
    pub(crate) fn dismiss(&mut self, id: OverlayId, reason: DismissReason) -> Vec<OverlayEvent> {
        self.dismiss_many(&[id], reason)
    }

    /// Escape: close every tooltip (any key closes a tooltip) and the topmost
    /// other overlay, one level per press. Dialogs close too unless the app
    /// cancels dismissal.
    pub(crate) fn escape(&mut self) -> Vec<OverlayEvent> {
        let mut events = self.dismiss_tooltips(DismissReason::Escape);
        if let Some(top) = self
            .entries
            .iter()
            .rev()
            .find(|entry| entry.kind != OverlayKind::Tooltip)
            .map(|entry| entry.id)
        {
            events.extend(self.dismiss(top, DismissReason::Escape));
        }
        events
    }

    /// Close every open tooltip.
    pub(crate) fn dismiss_tooltips(&mut self, reason: DismissReason) -> Vec<OverlayEvent> {
        let tooltips: Vec<OverlayId> = self
            .entries
            .iter()
            .filter(|entry| entry.kind == OverlayKind::Tooltip)
            .map(|entry| entry.id)
            .collect();
        self.dismiss_many(&tooltips, reason)
    }

    /// A pointer press at screen `(x, y)`.
    ///
    /// Tooltips always close. A press inside a pass-through target changes
    /// nothing else. Otherwise every light-dismiss overlay above the dialog
    /// that is not the pressed overlay or one of its ancestors closes. The
    /// press is consumed when that closed a flyout or menu and it did not
    /// land inside a flyout or menu (pressing another item in a parent menu
    /// closes the submenu and still reaches the parent).
    pub(crate) fn outside_press(&mut self, x: i32, y: i32) -> PressOutcome {
        let mut events = self.dismiss_tooltips(DismissReason::OutsideClick);
        let floor = self.modal_floor();
        if self.entries[floor..].iter().any(|entry| {
            entry.kind.light_dismiss() && entry.pass_through.is_some_and(|r| r.contains(x, y))
        }) {
            return PressOutcome {
                events,
                consume: false,
            };
        }
        let hit = self
            .entries
            .iter()
            .rev()
            .find(|entry| entry.rect.contains(x, y))
            .map(|entry| (entry.id, entry.kind));
        let victims: Vec<OverlayId> = self.entries[floor..]
            .iter()
            .filter(|entry| entry.kind.light_dismiss())
            .filter(|entry| {
                hit.is_none_or(|(hit_id, _)| {
                    entry.id != hit_id && !self.is_ancestor(entry.id, hit_id)
                })
            })
            .map(|entry| entry.id)
            .collect();
        let dismissed = self.dismiss_many(&victims, DismissReason::OutsideClick);
        let closed_popup = !dismissed.is_empty();
        let inside_popup = hit.is_some_and(|(_, kind)| kind.light_dismiss());
        events.extend(dismissed);
        if !closed_popup
            && hit.is_none()
            && let Some(dialog_id) = self.modal_dialog()
            && self
                .get(dialog_id)
                .is_some_and(|entry| entry.dismiss_on_outside)
        {
            events.extend(self.dismiss(dialog_id, DismissReason::OutsideClick));
            return PressOutcome {
                events,
                consume: true,
            };
        }
        PressOutcome {
            events,
            consume: closed_popup && !inside_popup,
        }
    }

    /// The app lost activation (or DPI changed): close every light-dismiss
    /// overlay at any depth. Dialogs stay.
    pub(crate) fn deactivate(&mut self, reason: DismissReason) -> Vec<OverlayEvent> {
        let victims: Vec<OverlayId> = self
            .entries
            .iter()
            .filter(|entry| entry.kind.light_dismiss())
            .map(|entry| entry.id)
            .collect();
        self.dismiss_many(&victims, reason)
    }

    /// Close everything, dialogs included.
    pub(crate) fn dismiss_all(&mut self, reason: DismissReason) -> Vec<OverlayEvent> {
        let all: Vec<OverlayId> = self.entries.iter().map(|entry| entry.id).collect();
        self.dismiss_many(&all, reason)
    }

    /// Close `roots` with `reason` and their open descendants with
    /// `ParentDismissed`, topmost first.
    fn dismiss_many(&mut self, roots: &[OverlayId], reason: DismissReason) -> Vec<OverlayEvent> {
        let doomed: Vec<bool> = self
            .entries
            .iter()
            .map(|entry| {
                roots.contains(&entry.id)
                    || roots.iter().any(|&root| self.is_ancestor(root, entry.id))
            })
            .collect();
        // A root nested under another root closes as that root's descendant.
        let is_root = |id: OverlayId| {
            roots.contains(&id)
                && !roots
                    .iter()
                    .any(|&other| other != id && self.is_ancestor(other, id))
        };
        let mut events = Vec::new();
        for (entry, &dies) in self.entries.iter().zip(&doomed).rev() {
            if dies {
                let reason = if is_root(entry.id) {
                    reason
                } else {
                    DismissReason::ParentDismissed
                };
                events.push(OverlayEvent::Dismissed {
                    id: entry.id,
                    kind: entry.kind,
                    reason,
                });
            }
        }
        let mut doomed = doomed.into_iter();
        self.entries.retain(|_| !doomed.next().unwrap_or(false));
        events
    }
}

// =============================================================================
// Window style, backdrop and owner-disable decisions (pure)
// =============================================================================

/// `(style, ex_style)` for an overlay window.
///
/// - Flyout / Menu: borderless tool window; `WS_EX_NOACTIVATE` unless it
///   takes focus when open.
/// - Tooltip: click-through (`WS_EX_TRANSPARENT`), never activates.
/// - Dialog: owned popup that activates.
pub(crate) const fn overlay_window_styles(kind: OverlayKind, activating: bool) -> (u32, u32) {
    let style = WS_POPUP | WS_CLIPSIBLINGS;
    let ex_style = match kind {
        OverlayKind::Tooltip => WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
        OverlayKind::Flyout | OverlayKind::Menu => {
            if activating {
                WS_EX_TOOLWINDOW
            } else {
                WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE
            }
        }
        OverlayKind::Dialog => 0,
    };
    (style, ex_style)
}

/// How an overlay's fill behind its content is produced.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OverlayBackdrop {
    /// Windows 11 22H2+: DWM `DWMSBT_TRANSIENTWINDOW` acrylic behind a
    /// transparent scene.
    SystemTransient,
    /// No system backdrop (Windows 10, older Windows 11): the scene paints
    /// `acrylic.default` itself.
    PaintedAcrylic,
    /// High contrast, transparency effects off, or a dialog: the scene paints
    /// an opaque fill (`material.acrylic.default.fallback`, `window`, or
    /// `background.solid.base`).
    Opaque,
}

/// The system facts that decide an overlay backdrop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct BackdropEnvironment {
    /// DWM draws system backdrops (Windows 11 22H2, build 22621, or later).
    pub(crate) system_backdrops: bool,
    pub(crate) high_contrast: bool,
    /// Settings > Personalization > Colors > Transparency effects.
    pub(crate) transparency: bool,
}

/// First Windows 11 build with `DWMWA_SYSTEMBACKDROP_TYPE`.
const SYSTEM_BACKDROP_BUILD: u32 = 22_621;

impl BackdropEnvironment {
    /// Read the live system facts.
    pub(crate) fn read() -> Self {
        Self {
            system_backdrops: system_backdrops_supported(),
            high_contrast: high_contrast_on(),
            transparency: transparency_effects_on(),
        }
    }
}

/// Choose the backdrop for `kind` based on OS backdrop support, High Contrast,
/// and transparency settings.
pub(crate) const fn choose_backdrop(
    kind: OverlayKind,
    env: BackdropEnvironment,
) -> OverlayBackdrop {
    if matches!(kind, OverlayKind::Dialog) || env.high_contrast || !env.transparency {
        OverlayBackdrop::Opaque
    } else if env.system_backdrops {
        OverlayBackdrop::SystemTransient
    } else {
        OverlayBackdrop::PaintedAcrylic
    }
}

/// The owner-window operations `OwnerDisableGuard` needs.
pub(crate) trait OwnerWindow {
    fn is_enabled(&self) -> bool;
    fn set_enabled(&mut self, enabled: bool);
    /// Remember the element focused before the dialog opened.
    fn remember_focus(&mut self);
    /// Put focus back on the remembered element (or the owner).
    fn restore_focus(&mut self);
}

/// Disables an owner while a modal dialog is open and re-enables it (and
/// restores focus) exactly once: on `release` or on `Drop`, including during
/// a panic unwind, so the owner is never left disabled. An owner that was
/// already disabled (by an outer modal) is left disabled.
pub(crate) struct OwnerDisableGuard<W: OwnerWindow> {
    owner: W,
    re_enable: bool,
    released: bool,
}

impl<W: OwnerWindow> OwnerDisableGuard<W> {
    pub(crate) fn engage(mut owner: W) -> Self {
        owner.remember_focus();
        let re_enable = owner.is_enabled();
        if re_enable {
            owner.set_enabled(false);
        }
        Self {
            owner,
            re_enable,
            released: false,
        }
    }

    /// Re-enable the owner (if this guard disabled it) and restore focus.
    /// Call before destroying the dialog window, so Windows activates the
    /// owner rather than another application.
    pub(crate) fn release(&mut self) {
        if self.released {
            return;
        }
        self.released = true;
        if self.re_enable {
            self.owner.set_enabled(true);
        }
        self.owner.restore_focus();
    }

    /// Re-enable the owner without moving focus yet (used when `FocusBookmark`
    /// restores focus and re-announces UIA focus after destroying the overlay HWND).
    fn release_enable_only(&mut self) {
        if self.released {
            return;
        }
        self.released = true;
        if self.re_enable {
            self.owner.set_enabled(true);
        }
    }

    pub(crate) const fn is_released(&self) -> bool {
        self.released
    }

    pub(crate) const fn owner(&self) -> &W {
        &self.owner
    }
}

impl<W: OwnerWindow> Drop for OwnerDisableGuard<W> {
    fn drop(&mut self) {
        self.release();
    }
}

// =============================================================================
// Win32 shell
// =============================================================================

/// Window class for overlay surfaces.
const OVERLAY_CLASS: PCWSTR = w!("RocSceneOverlay");

/// Posted to the owner's root window when overlay events are queued; `wparam`
/// is the owner HWND. Drain them with `OverlayStack::drain_events`.
pub(crate) const OVERLAY_EVENTS: u32 = WM_APP + 120;

/// Posted to an overlay to light-dismiss its stack outside any sent message;
/// `wparam` is 1 for a DPI change, 0 for deactivation.
const OVERLAY_DEACTIVATE: u32 = WM_APP + 121;

fn last_win32_error() -> i32 {
    std::io::Error::last_os_error().raw_os_error().unwrap_or(0)
}

/// Saved owner focus state captured before opening a focusable overlay
/// (modal dialog, menu, flyout, or command palette) so dismissal restores
/// both Win32 HWND focus and exact `SceneHost` `NodeId` focus (or the nearest
/// surviving focusable control if the opener was unmounted).
#[derive(Clone, Copy, Debug)]
struct FocusBookmark {
    owner_hwnd: HWND,
    owner_scene_node: Option<NodeId>,
    owner_focus_index: Option<usize>,
}

const fn should_restore_owner_focus(reason: DismissReason) -> bool {
    matches!(
        reason,
        DismissReason::Escape | DismissReason::CloseRequest | DismissReason::Programmatic
    )
}

fn capture_focus_bookmark(owner_hwnd: HWND) -> Option<FocusBookmark> {
    if owner_hwnd.is_null() {
        return None;
    }
    let (owner_scene_node, owner_focus_index) = lookup_host(owner_hwnd)
        .and_then(|host| {
            let h = host.try_borrow().ok()?;
            let focused = h.scene().focused();
            let idx =
                focused.and_then(|f| h.scene().focusable_order().iter().position(|&id| id == f));
            Some((focused, idx))
        })
        .unwrap_or((None, None));
    Some(FocusBookmark {
        owner_hwnd,
        owner_scene_node,
        owner_focus_index,
    })
}

fn restore_focus_bookmark(bookmark: FocusBookmark) {
    let owner = bookmark.owner_hwnd;
    if owner.is_null() {
        return;
    }
    // SAFETY: Check window validity and enabled state before restoring focus.
    let ok = unsafe { IsWindow(owner) != 0 && IsWindowEnabled(owner) != 0 };
    if !ok {
        return;
    }
    // SAFETY: Claim Win32 keyboard focus on `owner` outside all borrows.
    unsafe {
        SetFocus(owner);
    }
    let (a11y_events, announcements) = lookup_host(owner)
        .and_then(|host| {
            let mut h = host.try_borrow_mut().ok()?;
            let restored = bookmark.owner_scene_node.is_some_and(|node| {
                h.scene().is_live_in_tree(node) && h.scene_mut().set_focus(Some(node))
            });
            if !restored {
                let order = h.scene().focusable_order();
                if !order.is_empty() {
                    let idx = bookmark
                        .owner_focus_index
                        .map_or(0, |i| i.min(order.len() - 1));
                    let _ = h.scene_mut().set_focus(Some(order[idx]));
                }
            }
            let _ = h.present_if_dirty();
            let a11y = h.force_reannounce_focus();
            let anns = h.take_pending_announcements();
            Some((a11y, anns))
        })
        .unwrap_or((None, Vec::new()));
    if let Some(events) = a11y_events {
        events.raise();
    }
    A11yShell::raise_pending_announcements(announcements);
}

fn reannounce_owner_scene_focus(owner: HWND) {
    if owner.is_null() {
        return;
    }
    let (a11y_events, announcements) = lookup_host(owner)
        .and_then(|host| {
            let mut h = host.try_borrow_mut().ok()?;
            let _ = h.present_if_dirty();
            let a11y = h.force_reannounce_focus();
            let anns = h.take_pending_announcements();
            Some((a11y, anns))
        })
        .unwrap_or((None, Vec::new()));
    if let Some(events) = a11y_events {
        events.raise();
    }
    A11yShell::raise_pending_announcements(announcements);
}

fn set_controller_for_link(anchor_hwnd: HWND, anchor_node: NodeId, overlay_hwnds: Vec<HWND>) {
    if anchor_hwnd.is_null() {
        return;
    }
    if let Some(host) = lookup_host(anchor_hwnd)
        && let Ok(mut h) = host.try_borrow_mut()
    {
        h.set_controller_for(anchor_node, overlay_hwnds);
    }
}

fn overlay_a11y_provider(hwnd: HWND) -> Option<IRawElementProviderSimple> {
    if hwnd.is_null() {
        return None;
    }
    // SAFETY: `IsWindow` safely validates any HWND value.
    if unsafe { IsWindow(hwnd) == 0 } {
        return None;
    }
    root_provider_for_hwnd(hwnd)
        .or_else(|| {
            lookup_host(hwnd).and_then(|host| {
                let mut h = host.try_borrow_mut().ok()?;
                h.ensure_a11y_root_provider()
            })
        })
        .or_else(|| {
            // SAFETY: `hwnd` was just validated with `IsWindow` on this UI thread.
            unsafe { UiaHostProviderFromHwnd(WinRsHwnd(hwnd)).ok() }
        })
}

fn raise_overlay_opened_events(
    hwnd: HWND,
    kind: OverlayKind,
    is_menu_role: bool,
    first_menu_in_stack: bool,
) {
    let Some(provider) = overlay_a11y_provider(hwnd) else {
        return;
    };
    match kind {
        OverlayKind::Tooltip => uia_ext::raise_tooltip_opened(&provider),
        OverlayKind::Menu => {
            if first_menu_in_stack {
                uia_ext::raise_menu_mode_start(&provider);
            }
            uia_ext::raise_menu_opened(&provider);
        }
        OverlayKind::Flyout if is_menu_role => {
            if first_menu_in_stack {
                uia_ext::raise_menu_mode_start(&provider);
            }
            uia_ext::raise_menu_opened(&provider);
        }
        OverlayKind::Dialog | OverlayKind::Flyout => uia_ext::raise_window_opened(&provider),
    }
}

fn raise_overlay_closed_events(
    hwnd: HWND,
    kind: OverlayKind,
    is_menu_role: bool,
    last_menu_in_stack: bool,
) {
    let Some(provider) = overlay_a11y_provider(hwnd) else {
        return;
    };
    match kind {
        OverlayKind::Tooltip => uia_ext::raise_tooltip_closed(&provider),
        OverlayKind::Menu => {
            uia_ext::raise_menu_closed(&provider);
            if last_menu_in_stack {
                uia_ext::raise_menu_mode_end(&provider);
            }
        }
        OverlayKind::Flyout if is_menu_role => {
            uia_ext::raise_menu_closed(&provider);
            if last_menu_in_stack {
                uia_ext::raise_menu_mode_end(&provider);
            }
        }
        OverlayKind::Dialog | OverlayKind::Flyout => uia_ext::raise_window_closed(&provider),
    }
}

/// The owner window behind `OwnerDisableGuard` for a real dialog.
pub(crate) struct Win32Owner {
    hwnd: HWND,
    prior_focus: HWND,
}

impl Win32Owner {
    pub(crate) const fn new(hwnd: HWND) -> Self {
        Self {
            hwnd,
            prior_focus: null_mut(),
        }
    }

    pub(crate) const fn hwnd(&self) -> HWND {
        self.hwnd
    }
}

impl OwnerWindow for Win32Owner {
    fn is_enabled(&self) -> bool {
        // SAFETY: `IsWindowEnabled` tolerates any HWND value.
        !self.hwnd.is_null() && unsafe { IsWindowEnabled(self.hwnd) } != 0
    }

    fn set_enabled(&mut self, enabled: bool) {
        if !self.hwnd.is_null() {
            // SAFETY: `EnableWindow` tolerates a stale HWND.
            unsafe {
                EnableWindow(self.hwnd, i32::from(enabled));
            }
        }
    }

    fn remember_focus(&mut self) {
        // SAFETY: Thread focus query on the UI thread.
        self.prior_focus = unsafe { GetFocus() };
    }

    fn restore_focus(&mut self) {
        if self.hwnd.is_null() {
            return;
        }
        let prior = self.prior_focus;
        // SAFETY: Window validity is checked before `SetFocus`; both calls are
        // on the UI thread that owns the windows.
        unsafe {
            let prior_ok = !prior.is_null()
                && IsWindow(prior) != 0
                && IsWindowEnabled(prior) != 0
                && (prior == self.hwnd || IsChild(self.hwnd, prior) != 0);
            if prior_ok {
                SetFocus(prior);
            } else if IsWindow(self.hwnd) != 0 && IsWindowEnabled(self.hwnd) != 0 {
                SetFocus(self.hwnd);
            }
        }
    }
}

/// Everything needed to open one overlay.
pub(crate) struct OverlayRequest {
    pub(crate) kind: OverlayKind,
    /// Accessible window title (UIA root name).
    pub(crate) title: String,
    /// Nest under this overlay (submenu, combo box inside a dialog).
    pub(crate) parent: Option<OverlayId>,
    /// Anchor in physical screen pixels: the target's rect, the pointer
    /// position (`OverlayRect::point`), or the owner rect for dialogs.
    pub(crate) anchor: OverlayRect,
    pub(crate) placement: OverlayPlacement,
    /// Requested size in DIPs.
    pub(crate) size_dip: (f32, f32),
    /// Overrides `PlacementMetrics::for_kind` (submenus, context menus,
    /// keyboard tooltips).
    pub(crate) metrics: Option<PlacementMetrics>,
    /// See `OverlayEntry::pass_through`.
    pub(crate) pass_through: Option<OverlayRect>,
    /// Flyouts and menus that take focus when open activate their window.
    /// Tooltips never do; dialogs always do.
    pub(crate) focusable: bool,
    /// Use DirectComposition (falls back to GDI when unavailable).
    pub(crate) allow_dcomp: bool,
    /// `DWMWA_USE_IMMERSIVE_DARK_MODE`, so the transient backdrop tints dark.
    pub(crate) dark: bool,
    /// Request DWM transient acrylic backdrop when supported by the system.
    pub(crate) transient_backdrop: bool,
    /// Disable the owner window while this overlay is open (true for modal dialogs).
    pub(crate) modal: bool,
    /// Whether an outside pointer press dismisses this overlay (opt-in for dialogs).
    pub(crate) dismiss_on_outside: bool,
    /// Owner or parent overlay HWND hosting `anchor_node` for
    /// `UIA_ControllerForPropertyId` (defaults to the stack's owner HWND when null).
    pub(crate) anchor_host_hwnd: HWND,
    /// Scene `NodeId` of the opener/anchor control exposing `UIA_ControllerForPropertyId`.
    pub(crate) anchor_node: Option<NodeId>,
}

impl OverlayRequest {
    pub(crate) fn new(
        kind: OverlayKind,
        title: impl Into<String>,
        anchor: OverlayRect,
        placement: OverlayPlacement,
        size_dip: (f32, f32),
    ) -> Self {
        Self {
            kind,
            title: title.into(),
            parent: None,
            anchor,
            placement,
            size_dip,
            metrics: None,
            pass_through: None,
            focusable: kind != OverlayKind::Tooltip,
            allow_dcomp: true,
            dark: false,
            transient_backdrop: kind != OverlayKind::Dialog,
            modal: kind == OverlayKind::Dialog,
            dismiss_on_outside: kind.light_dismiss(),
            anchor_host_hwnd: null_mut(),
            anchor_node: None,
        }
    }

    const fn activating(&self) -> bool {
        match self.kind {
            OverlayKind::Dialog => true,
            OverlayKind::Tooltip => false,
            OverlayKind::Flyout | OverlayKind::Menu => self.focusable,
        }
    }
}

/// Callback invoked synchronously when a standalone callback-driven popup
/// (`ScenePopup`) produces wire events. Returning `true` dismisses the popup
/// and restores focus to its owner.
pub(crate) type PopupEventCallback =
    Box<dyn FnMut(HWND, &mut SceneHost, Vec<SceneWireEvent>) -> bool>;

/// Callback invoked once when a standalone popup (`ScenePopup`) is dismissed.
pub(crate) type PopupDismissCallback = Box<dyn FnMut(DismissReason)>;

struct PopupCallbacks {
    dismissed: bool,
    on_events: Option<PopupEventCallback>,
    on_dismiss: Option<PopupDismissCallback>,
}

enum OverlayBinding {
    Stack(Weak<RefCell<StackInner>>),
    Popup(PopupCallbacks),
}

struct OverlayWindowInfo {
    kind: OverlayKind,
    activating: bool,
    modal: bool,
    owner: HWND,
    binding: OverlayBinding,
}

thread_local! {
    /// Live overlay windows on this UI thread.
    static OVERLAY_WINDOWS: RefCell<HashMap<usize, OverlayWindowInfo>> =
        RefCell::new(HashMap::new());
    /// Live overlay stacks on this UI thread (one per owner window).
    static STACKS: RefCell<Vec<Weak<RefCell<StackInner>>>> = const { RefCell::new(Vec::new()) };
    /// Light-dismiss hooks, installed while any stack has an overlay open.
    static HOOKS: RefCell<Option<HookSet>> = const { RefCell::new(None) };
}

fn window_info<R>(hwnd: HWND, f: impl FnOnce(&OverlayWindowInfo) -> R) -> Option<R> {
    OVERLAY_WINDOWS.with(|map| map.try_borrow().ok()?.get(&(hwnd as usize)).map(f))
}

/// True if `hwnd` is a live overlay window on this thread.
pub(crate) fn is_overlay_window(hwnd: HWND) -> bool {
    !hwnd.is_null() && window_info(hwnd, |_| ()).is_some()
}

/// True if `hwnd` is a live activating overlay window (menu, flyout, combo
/// dropdown, or dialog) owned by `owner`.
pub(crate) fn is_owned_activating_overlay(owner: HWND, hwnd: HWND) -> bool {
    if owner.is_null() || hwnd.is_null() {
        return false;
    }
    window_info(hwnd, |info| {
        info.owner == owner
            && info.activating
            && match &info.binding {
                OverlayBinding::Popup(p) => !p.dismissed,
                OverlayBinding::Stack(_) => true,
            }
    })
    .unwrap_or(false)
}

/// True if `owner` currently owns at least one live activating overlay popup
/// on this thread.
pub(crate) fn has_owned_activating_overlay(owner: HWND) -> bool {
    if owner.is_null() {
        return false;
    }
    OVERLAY_WINDOWS.with(|map| {
        let Ok(map) = map.try_borrow() else {
            return false;
        };
        map.iter().any(|(&raw_hwnd, info)| {
            if info.owner != owner || !info.activating {
                return false;
            }
            if let OverlayBinding::Popup(p) = &info.binding
                && p.dismissed
            {
                return false;
            }
            let hwnd = raw_hwnd as HWND;
            // SAFETY: `IsWindow` safely validates any HWND value.
            unsafe { IsWindow(hwnd) != 0 }
        })
    })
}

/// Return the live standalone `ScenePopup` HWND currently owned by `owner`, if any.
pub(crate) fn active_popup_hwnd_for_owner(owner: HWND) -> Option<HWND> {
    if owner.is_null() {
        return None;
    }
    OVERLAY_WINDOWS.with(|map| {
        let map = map.try_borrow().ok()?;
        map.iter().find_map(|(&raw_hwnd, info)| {
            if info.owner != owner {
                return None;
            }
            let OverlayBinding::Popup(popup) = &info.binding else {
                return None;
            };
            if popup.dismissed {
                return None;
            }
            let hwnd = raw_hwnd as HWND;
            // SAFETY: `IsWindow` safely validates any HWND value.
            (unsafe { IsWindow(hwnd) != 0 }).then_some(hwnd)
        })
    })
}

fn is_popup_overlay(hwnd: HWND) -> bool {
    window_info(hwnd, |info| {
        matches!(info.binding, OverlayBinding::Popup(_))
    }) == Some(true)
}

fn stack_for(hwnd: HWND) -> Option<Rc<RefCell<StackInner>>> {
    window_info(hwnd, |info| match &info.binding {
        OverlayBinding::Stack(weak) => weak.upgrade(),
        OverlayBinding::Popup(_) => None,
    })
    .flatten()
}

fn take_popup_event_callback(hwnd: HWND) -> Option<PopupEventCallback> {
    OVERLAY_WINDOWS.with(|map| {
        let mut map = map.try_borrow_mut().ok()?;
        let info = map.get_mut(&(hwnd as usize))?;
        match &mut info.binding {
            OverlayBinding::Popup(popup) => popup.on_events.take(),
            OverlayBinding::Stack(_) => None,
        }
    })
}

fn restore_popup_event_callback(hwnd: HWND, cb: Option<PopupEventCallback>) {
    let Some(cb) = cb else {
        return;
    };
    OVERLAY_WINDOWS.with(|map| {
        if let Ok(mut map) = map.try_borrow_mut()
            && let Some(info) = map.get_mut(&(hwnd as usize))
            && let OverlayBinding::Popup(popup) = &mut info.binding
            && !popup.dismissed
        {
            popup.on_events = Some(cb);
        }
    });
}

fn trigger_popup_dismiss(hwnd: HWND, reason: DismissReason, restore_owner_focus: bool) {
    let taken = OVERLAY_WINDOWS.with(|map| {
        let mut map = map.try_borrow_mut().ok()?;
        let info = map.get_mut(&(hwnd as usize))?;
        let OverlayBinding::Popup(popup) = &mut info.binding else {
            return None;
        };
        if popup.dismissed {
            return None;
        }
        popup.dismissed = true;
        popup.on_events = None;
        Some((info.owner, popup.on_dismiss.take()))
    });

    if let Some((owner, callback)) = taken {
        raise_overlay_closed_events(hwnd, OverlayKind::Menu, true, true);
        // SAFETY: Hide the popup window before restoring focus / notifying the owner.
        unsafe {
            if IsWindow(hwnd) != 0 {
                ShowWindow(hwnd, SW_HIDE);
            }
            if restore_owner_focus && !owner.is_null() && IsWindow(owner) != 0 {
                SetFocus(owner);
            }
        }
        if restore_owner_focus {
            reannounce_owner_scene_focus(owner);
        }
        if let Some(mut cb) = callback {
            cb(reason);
        }
    }
}

fn live_stacks() -> Vec<Rc<RefCell<StackInner>>> {
    STACKS.with(|stacks| {
        let Ok(mut stacks) = stacks.try_borrow_mut() else {
            return Vec::new();
        };
        stacks.retain(|weak| weak.strong_count() > 0);
        stacks.iter().filter_map(Weak::upgrade).collect()
    })
}

fn ensure_overlay_class() -> Result<(), OverlayError> {
    static REGISTERED: OnceLock<Result<(), OverlayError>> = OnceLock::new();
    REGISTERED
        .get_or_init(|| {
            // SAFETY: Registers a standard Win32 class with a static WndProc.
            unsafe {
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    style: CS_DBLCLKS,
                    lpfnWndProc: Some(overlay_proc),
                    hInstance: GetModuleHandleW(null()),
                    hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                    // No background brush: DirectComposition (or the GDI blit)
                    // paints every pixel, and transparent pixels show the
                    // DWM backdrop.
                    hbrBackground: null_mut(),
                    lpszClassName: OVERLAY_CLASS,
                    ..WNDCLASSEXW::default()
                };
                if RegisterClassExW(&wc) == 0 {
                    let code = last_win32_error();
                    // ERROR_CLASS_ALREADY_EXISTS is benign.
                    if code != 1410 {
                        return Err(OverlayError::RegisterClass { code });
                    }
                }
                Ok(())
            }
        })
        .clone()
}

fn set_dwm_i32(hwnd: HWND, attribute: i32, value: i32) -> bool {
    crate::native::dwm_set_dword(hwnd, attribute as u32, value as u32)
}

/// Apply rounded corners, dark mode and the transient backdrop; returns the
/// backdrop DWM actually accepted.
fn apply_dwm(
    hwnd: HWND,
    kind: OverlayKind,
    wanted: OverlayBackdrop,
    dark: bool,
) -> OverlayBackdrop {
    // Windows 10 rejects the corner attribute; square corners are its look.
    let _ = set_dwm_i32(
        hwnd,
        DWMWA_WINDOW_CORNER_PREFERENCE,
        kind.corner_preference(),
    );
    let _ = set_dwm_i32(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, i32::from(dark));
    if wanted != OverlayBackdrop::SystemTransient {
        return wanted;
    }
    let margins = MARGINS {
        cxLeftWidth: -1,
        cxRightWidth: -1,
        cyTopHeight: -1,
        cyBottomHeight: -1,
    };
    // SAFETY: `margins` outlives the call; `hwnd` is live on this thread.
    let extended = unsafe { DwmExtendFrameIntoClientArea(hwnd, &margins) } >= 0;
    if extended && set_dwm_i32(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, DWMSBT_TRANSIENTWINDOW) {
        OverlayBackdrop::SystemTransient
    } else {
        OverlayBackdrop::PaintedAcrylic
    }
}

fn system_backdrops_supported() -> bool {
    static SUPPORTED: OnceLock<bool> = OnceLock::new();
    *SUPPORTED.get_or_init(|| {
        let mut text = [0u16; 16];
        let mut size = std::mem::size_of_val(&text) as u32;
        // SAFETY: The buffer and its byte size outlive the call.
        let status = unsafe {
            RegGetValueW(
                HKEY_LOCAL_MACHINE,
                w!("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"),
                w!("CurrentBuildNumber"),
                RRF_RT_REG_SZ,
                null_mut(),
                text.as_mut_ptr().cast(),
                &mut size,
            )
        };
        status == 0
            && String::from_utf16_lossy(&text)
                .trim_end_matches('\0')
                .parse::<u32>()
                .is_ok_and(|build| build >= SYSTEM_BACKDROP_BUILD)
    })
}

fn high_contrast_on() -> bool {
    let mut hc = HIGHCONTRASTW {
        cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32,
        ..HIGHCONTRASTW::default()
    };
    // SAFETY: `SPI_GETHIGHCONTRAST` fills the sized struct.
    unsafe {
        SystemParametersInfoW(
            SPI_GETHIGHCONTRAST,
            hc.cbSize,
            (&mut hc as *mut HIGHCONTRASTW).cast(),
            0,
        ) != 0
            && (hc.dwFlags & HCF_HIGHCONTRASTON) != 0
    }
}

fn transparency_effects_on() -> bool {
    let mut value = 1u32;
    let mut size = std::mem::size_of::<u32>() as u32;
    // SAFETY: The value buffer and its size are writable locals.
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("EnableTransparency"),
            RRF_RT_REG_DWORD,
            null_mut(),
            (&mut value as *mut u32).cast(),
            &mut size,
        )
    };
    // Missing value: transparency is on (the Windows default).
    status != 0 || value != 0
}

fn dpi_of(hwnd: HWND) -> u32 {
    if hwnd.is_null() {
        return 96;
    }
    // SAFETY: `GetDpiForWindow` returns 0 for an invalid HWND.
    match unsafe { GetDpiForWindow(hwnd) } {
        0 => 96,
        dpi => dpi,
    }
}

/// Query the monitor work area containing (or nearest to) `anchor` in physical
/// screen pixels.
pub(crate) fn monitor_work_area(anchor: OverlayRect) -> Result<OverlayRect, OverlayError> {
    let anchor_rect = RECT::from(anchor);
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..MONITORINFO::default()
    };
    // SAFETY: `anchor_rect` and `info` are initialized locals; the monitor
    // handle comes straight from `MonitorFromRect`.
    let ok = unsafe {
        let monitor = MonitorFromRect(&anchor_rect, MONITOR_DEFAULTTONEAREST);
        !monitor.is_null() && GetMonitorInfoW(monitor, &mut info) != 0
    };
    if !ok {
        return Err(OverlayError::MonitorInfo {
            code: last_win32_error(),
        });
    }
    Ok(OverlayRect::from(info.rcWork))
}

/// Return the owner window's client rectangle in physical screen pixels, if live
/// and non-empty.
pub(crate) fn owner_client_screen_rect(owner: HWND) -> Option<OverlayRect> {
    if owner.is_null() {
        return None;
    }
    let mut client = RECT::default();
    // SAFETY: `GetClientRect` validates `owner` and writes to our local `RECT`.
    if unsafe { GetClientRect(owner, &mut client) } == 0 {
        return None;
    }
    let w = client.right - client.left;
    let h = client.bottom - client.top;
    if w <= 0 || h <= 0 {
        return None;
    }
    let mut origin = POINT { x: 0, y: 0 };
    // SAFETY: `ClientToScreen` converts the live client origin to screen pixels.
    if unsafe { ClientToScreen(owner, &mut origin) } == 0 {
        return None;
    }
    Some(OverlayRect::from_origin_size(origin.x, origin.y, w, h))
}

/// Bounds an overlay is placed in: the work area of the monitor nearest the
/// anchor for flyouts, menus, and tooltips (matching WinUI 3
/// `ShouldConstrainToRootBounds = false` so pickers are never clipped by small
/// owner windows), and inset by `12 * scale` inside the owner's client area for
/// dialogs.
fn placement_bounds(
    kind: OverlayKind,
    owner: HWND,
    anchor: OverlayRect,
    metrics: PlacementMetrics,
) -> Result<(OverlayRect, PlacementMetrics), OverlayError> {
    let work = monitor_work_area(anchor)?;
    match kind {
        OverlayKind::Dialog if !owner.is_null() => {
            let work_inset = work.inset(metrics.px(metrics.margin_dip).max(0));
            let effective_work = if work_inset.is_empty() {
                work
            } else {
                work_inset
            };
            if let Some(client) = owner_client_screen_rect(owner) {
                let pad = dip_to_px(12.0, metrics.dpi).max(0);
                let client_inset = client.inset(pad);
                if !client_inset.is_empty()
                    && let Some(clamped) = client_inset.intersect(effective_work)
                {
                    let mut adjusted = metrics;
                    adjusted.margin_dip = 0;
                    return Ok((clamped, adjusted));
                }
            }
            Ok((work, metrics))
        }
        _ => Ok((work, metrics)),
    }
}

/// Whether showing an overlay activates it. A light-dismiss menu, flyout or
/// popup activates only while this thread owns the foreground: a UIA
/// `Expand()` from an inspector or automation client in front (or on a
/// desktop with no foreground at all) would otherwise bounce activation
/// straight back to the owner, and that light-dismisses the overlay it just
/// opened. Dialogs always take activation.
pub(crate) const fn activates_on_show(
    activating: bool,
    light_dismiss: bool,
    thread_is_foreground: bool,
) -> bool {
    activating && (!light_dismiss || thread_is_foreground)
}

/// A borderless top-level overlay window backed by `SceneHost`.
///
/// Closing (explicitly or by `Drop`) re-enables a dialog's owner before the
/// window is destroyed.
pub(crate) struct OverlaySurface {
    hwnd: HWND,
    owner: HWND,
    kind: OverlayKind,
    activating: bool,
    modal: bool,
    backdrop: OverlayBackdrop,
    placed: Option<PlacedOverlay>,
    scene: Option<SceneHandle>,
    owner_guard: Option<OwnerDisableGuard<Win32Owner>>,
    controller_link: Option<(HWND, NodeId)>,
}

impl OverlaySurface {
    #[allow(clippy::too_many_arguments)]
    fn create_with_binding(
        kind: OverlayKind,
        title: String,
        owner: HWND,
        activating: bool,
        modal: bool,
        dark: bool,
        transient_backdrop: bool,
        allow_dcomp: bool,
        binding: OverlayBinding,
    ) -> Result<Self, OverlayError> {
        ensure_overlay_class()?;
        let (style, ex_style) = overlay_window_styles(kind, activating);
        let wide_title = crate::win32::wide(&title);
        // SAFETY: The class is registered and `owner` (possibly null) is a
        // window of this thread; the title outlives the call.
        let hwnd = unsafe {
            CreateWindowExW(
                ex_style,
                OVERLAY_CLASS,
                wide_title.as_ptr(),
                style,
                0,
                0,
                1,
                1,
                owner,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            )
        };
        if hwnd.is_null() {
            return Err(OverlayError::CreateWindow {
                code: last_win32_error(),
            });
        }
        OVERLAY_WINDOWS.with(|map| {
            map.borrow_mut().insert(
                hwnd as usize,
                OverlayWindowInfo {
                    kind,
                    activating,
                    modal,
                    owner,
                    binding,
                },
            );
        });
        let wanted = if transient_backdrop {
            choose_backdrop(kind, BackdropEnvironment::read())
        } else {
            OverlayBackdrop::Opaque
        };
        let backdrop = apply_dwm(hwnd, kind, wanted, dark);
        let scene = SceneHandle::new(hwnd, allow_dcomp, title);
        if !activating {
            scene.borrow_mut().set_non_activating(true);
        }
        Ok(Self {
            hwnd,
            owner,
            kind,
            activating,
            modal,
            backdrop,
            placed: None,
            scene: Some(scene),
            owner_guard: None,
            controller_link: None,
        })
    }

    fn create(
        request: &OverlayRequest,
        owner: HWND,
        stack: Weak<RefCell<StackInner>>,
    ) -> Result<Self, OverlayError> {
        Self::create_with_binding(
            request.kind,
            request.title.clone(),
            owner,
            request.activating(),
            request.modal,
            request.dark,
            request.transient_backdrop,
            request.allow_dcomp,
            OverlayBinding::Stack(stack),
        )
    }

    /// Create a standalone callback-driven popup surface (used by `ScenePopup` /
    /// `ComboBox`) sharing the single `RocSceneOverlay` window class and
    /// DirectComposition + DWM lifecycle.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn create_popup(
        owner: HWND,
        title: String,
        focusable: bool,
        dark_mode: bool,
        transient_backdrop: bool,
        allow_dcomp: bool,
        on_events: Option<PopupEventCallback>,
        on_dismiss: Option<PopupDismissCallback>,
    ) -> Result<Self, OverlayError> {
        Self::create_with_binding(
            OverlayKind::Menu,
            title,
            owner,
            focusable,
            false,
            dark_mode,
            transient_backdrop,
            allow_dcomp,
            OverlayBinding::Popup(PopupCallbacks {
                dismissed: false,
                on_events,
                on_dismiss,
            }),
        )
    }

    pub(crate) const fn hwnd(&self) -> HWND {
        self.hwnd
    }

    pub(crate) const fn kind(&self) -> OverlayKind {
        self.kind
    }

    pub(crate) const fn backdrop(&self) -> OverlayBackdrop {
        self.backdrop
    }

    pub(crate) const fn placed(&self) -> Option<PlacedOverlay> {
        self.placed
    }

    pub(crate) fn scene_handle(&self) -> Option<&SceneHandle> {
        self.scene.as_ref()
    }

    fn is_menu_role(&self) -> bool {
        if self.kind == OverlayKind::Menu {
            return true;
        }
        if self.kind != OverlayKind::Flyout {
            return false;
        }
        self.scene
            .as_ref()
            .and_then(|s| s.inner().try_borrow().ok())
            .and_then(|h| {
                let root = h.scene().root()?;
                Some(h.scene().node(root)?.a11y.role == Some(A11yRole::Menu))
            })
            .unwrap_or(false)
    }

    fn with_host<R>(&self, f: impl FnOnce(&mut SceneHost) -> R) -> Option<R> {
        let scene = self.scene.as_ref()?;
        let mut host = scene.inner().try_borrow_mut().ok()?;
        Some(f(&mut host))
    }

    /// Move and resize the overlay window to `rect` in physical screen pixels,
    /// syncing DPI and laying out the scene to match.
    pub(crate) fn place_rect(&mut self, rect: OverlayRect) -> Result<(), OverlayError> {
        let moved = crate::native::set_window_pos(
            self.hwnd,
            HWND_TOP,
            rect.left,
            rect.top,
            rect.width(),
            rect.height(),
            SWP_NOACTIVATE,
        );
        if !moved {
            return Err(OverlayError::Position {
                code: last_win32_error(),
            });
        }
        let dpi = dpi_of(self.hwnd);
        let _ = self.with_host(|host| {
            host.set_dpi(dpi);
            host.layout_to_client();
        });
        Ok(())
    }

    /// Size, place and move the (hidden or visible) window.
    fn place(
        &mut self,
        anchor: OverlayRect,
        size_dip: (f32, f32),
        placement: OverlayPlacement,
        metrics: Option<PlacementMetrics>,
    ) -> Result<PlacedOverlay, OverlayError> {
        let metrics = metrics.unwrap_or_else(|| {
            PlacementMetrics::for_kind(
                self.kind,
                dpi_of(if self.owner.is_null() {
                    self.hwnd
                } else {
                    self.owner
                }),
            )
        });
        let size = (
            dip_to_px(f64::from(size_dip.0.max(1.0)).ceil(), metrics.dpi),
            dip_to_px(f64::from(size_dip.1.max(1.0)).ceil(), metrics.dpi),
        );
        let (bounds, effective_metrics) = placement_bounds(self.kind, self.owner, anchor, metrics)?;
        let placed = place_overlay_rect(anchor, size, placement, bounds, effective_metrics);
        self.place_rect(placed.rect)?;
        self.placed = Some(placed);
        Ok(placed)
    }

    /// Present the underlying scene to this overlay surface.
    pub(crate) fn present(&self) -> Result<(), OverlayError> {
        self.with_host(SceneHost::present)
            .unwrap_or(Ok(()))
            .map_err(|detail| OverlayError::Present { detail })
    }

    /// Lay out, show (activating only when `self.activating`), and present the
    /// overlay surface.
    pub(crate) fn show_and_present(&self) -> Result<(), OverlayError> {
        let _ = self.with_host(|host| {
            host.layout_to_client();
        });
        // SAFETY: `self.hwnd` is a live window of this thread; no borrow on
        // the stack or the scene host is held across these calls.
        unsafe {
            let fg = GetForegroundWindow();
            let thread_is_foreground =
                !fg.is_null() && GetWindowThreadProcessId(fg, null_mut()) == GetCurrentThreadId();
            let activate = activates_on_show(
                self.activating,
                self.kind.light_dismiss() || is_popup_overlay(self.hwnd),
                thread_is_foreground,
            );
            ShowWindow(
                self.hwnd,
                if activate { SW_SHOW } else { SW_SHOWNOACTIVATE },
            );
            if activate {
                SetFocus(self.hwnd);
            }
        }
        let result = self.present();
        if result.is_ok() && is_popup_overlay(self.hwnd) {
            raise_overlay_opened_events(self.hwnd, OverlayKind::Menu, true, true);
        }
        result
    }

    /// Show the window (disabling a modal overlay's owner first) and present.
    fn show(&mut self) -> Result<(), OverlayError> {
        if self.modal && self.owner_guard.is_none() && !self.owner.is_null() {
            self.owner_guard = Some(OwnerDisableGuard::engage(Win32Owner::new(self.owner)));
        }
        self.show_and_present()
    }

    /// Mark a standalone popup dismissed, detach its callbacks, hide it, and
    /// optionally restore keyboard focus to its owner.
    pub(crate) fn dismiss_popup(&mut self, restore_owner_focus: bool) {
        if self.hwnd.is_null() {
            return;
        }
        let already_dismissed = OVERLAY_WINDOWS.with(|map| {
            let Ok(mut map) = map.try_borrow_mut() else {
                return true;
            };
            if let Some(info) = map.get_mut(&(self.hwnd as usize))
                && let OverlayBinding::Popup(popup) = &mut info.binding
            {
                let prev = popup.dismissed;
                popup.dismissed = true;
                popup.on_dismiss = None;
                popup.on_events = None;
                prev
            } else {
                true
            }
        });
        if !already_dismissed {
            raise_overlay_closed_events(self.hwnd, OverlayKind::Menu, true, true);
            // SAFETY: Hide the popup before restoring focus so the owner activates cleanly.
            unsafe {
                if IsWindow(self.hwnd) != 0 {
                    ShowWindow(self.hwnd, SW_HIDE);
                }
                if restore_owner_focus && !self.owner.is_null() && IsWindow(self.owner) != 0 {
                    SetFocus(self.owner);
                }
            }
            if restore_owner_focus {
                reannounce_owner_scene_focus(self.owner);
            }
        }
    }

    /// Hide and destroy the window. A dialog's owner is re-enabled first;
    /// if this window is active, activation moves to `successor` (the
    /// next overlay down, or the owner).
    fn close(&mut self, successor: HWND, defer_focus_restore: bool) {
        let hwnd = std::mem::replace(&mut self.hwnd, null_mut());
        if hwnd.is_null() {
            return;
        }
        if let Some((anchor_hwnd, anchor_node)) = self.controller_link.take() {
            set_controller_for_link(anchor_hwnd, anchor_node, Vec::new());
        }
        OVERLAY_WINDOWS.with(|map| {
            if let Ok(mut map) = map.try_borrow_mut() {
                map.remove(&(hwnd as usize));
            }
        });
        if let Some(mut guard) = self.owner_guard.take() {
            if defer_focus_restore {
                guard.release_enable_only();
            } else {
                guard.release();
            }
        }
        // SAFETY: Window validity is checked first; every call runs on the UI
        // thread that owns `hwnd`, outside any stack or scene borrow.
        unsafe {
            if IsWindow(hwnd) != 0 {
                if GetActiveWindow() == hwnd {
                    let next =
                        if !successor.is_null() && successor != hwnd && IsWindow(successor) != 0 {
                            successor
                        } else {
                            self.owner
                        };
                    if !next.is_null() && IsWindowEnabled(next) != 0 {
                        SetActiveWindow(next);
                    }
                }
                ShowWindow(hwnd, SW_HIDE);
                DestroyWindow(hwnd);
            }
        }
        self.scene = None;
    }
}

impl Drop for OverlaySurface {
    fn drop(&mut self) {
        self.close(null_mut(), false);
    }
}

struct StackInner {
    owner: HWND,
    manager: OverlayManager,
    surfaces: HashMap<OverlayId, OverlaySurface>,
    events: Vec<OverlayEvent>,
    focus_bookmark: Option<FocusBookmark>,
}

impl StackInner {
    /// Queue `events` and take the surfaces they dismissed, topmost first.
    fn take_dismissed(&mut self, events: &[OverlayEvent]) -> Vec<(OverlaySurface, DismissReason)> {
        self.events.extend_from_slice(events);
        events
            .iter()
            .filter_map(|event| match *event {
                OverlayEvent::Dismissed { id, reason, .. } => {
                    self.surfaces.remove(&id).map(|surface| (surface, reason))
                }
                OverlayEvent::Opened { .. } => None,
            })
            .collect()
    }

    /// The window that should become active when the active overlay closes.
    fn successor(&self) -> HWND {
        self.manager
            .entries()
            .iter()
            .rev()
            .filter_map(|entry| self.surfaces.get(&entry.id))
            .find(|surface| surface.activating && !surface.hwnd.is_null())
            .map_or(self.owner, |surface| surface.hwnd)
    }

    fn has_activating_surface(&self) -> bool {
        self.surfaces
            .values()
            .any(|surface| surface.activating && !surface.hwnd.is_null())
    }

    fn menu_surface_count(&self) -> usize {
        self.surfaces
            .values()
            .filter(|surface| !surface.hwnd.is_null() && surface.is_menu_role())
            .count()
    }
}

/// Run a manager mutation, then close the dismissed windows, raise UIA
/// lifecycle events, restore owner focus when appropriate, and notify the
/// owner outside every borrow. `None` if the stack is already borrowed.
fn stack_op<R>(
    stack: &Rc<RefCell<StackInner>>,
    op: impl FnOnce(&mut OverlayManager) -> (Vec<OverlayEvent>, R),
) -> Option<(Vec<OverlayEvent>, R)> {
    stack_op_with_focus_policy(stack, true, op)
}

fn stack_op_with_focus_policy<R>(
    stack: &Rc<RefCell<StackInner>>,
    allow_focus_restore: bool,
    op: impl FnOnce(&mut OverlayManager) -> (Vec<OverlayEvent>, R),
) -> Option<(Vec<OverlayEvent>, R)> {
    let (
        events,
        result,
        closing,
        successor,
        owner,
        remaining_menus,
        restore_bookmark,
        defer_modal_guard_focus,
    ) = {
        let mut inner = stack.try_borrow_mut().ok()?;
        let (events, result) = op(&mut inner.manager);
        let closing = inner.take_dismissed(&events);
        let successor = inner.successor();
        let remaining_menus = inner.menu_surface_count();
        let has_opened = events
            .iter()
            .any(|e| matches!(e, OverlayEvent::Opened { .. }));
        let had_activating_closing = closing.iter().any(|(s, _)| s.activating);
        let wants_restore = closing.iter().any(|(s, reason)| {
            s.activating
                && (should_restore_owner_focus(*reason)
                    || (s.modal && *reason == DismissReason::OutsideClick))
        });
        let restore_bookmark =
            if !has_opened && had_activating_closing && !inner.has_activating_surface() {
                let bm = inner.focus_bookmark.take();
                if allow_focus_restore && wants_restore {
                    bm
                } else {
                    None
                }
            } else {
                None
            };
        let defer_modal_guard_focus =
            restore_bookmark.is_some() && lookup_host(inner.owner).is_some();
        (
            events,
            result,
            closing,
            successor,
            inner.owner,
            remaining_menus,
            restore_bookmark,
            defer_modal_guard_focus,
        )
    };
    let last_menu_closing_idx = closing
        .iter()
        .enumerate()
        .rev()
        .find(|(_, (s, _))| s.is_menu_role())
        .map(|(idx, _)| idx);
    for (idx, (mut surface, _reason)) in closing.into_iter().enumerate() {
        let is_menu = surface.is_menu_role();
        let last_menu_in_stack =
            is_menu && remaining_menus == 0 && last_menu_closing_idx == Some(idx);
        raise_overlay_closed_events(surface.hwnd, surface.kind, is_menu, last_menu_in_stack);
        surface.close(successor, defer_modal_guard_focus);
    }
    if let Some(bookmark) = restore_bookmark {
        restore_focus_bookmark(bookmark);
    }
    if !events.is_empty() {
        notify_owner(owner);
    }
    sync_hooks();
    Some((events, result))
}

fn notify_owner(owner: HWND) {
    if owner.is_null() {
        return;
    }
    // SAFETY: `GetAncestor` and `PostMessageW` tolerate stale HWNDs.
    unsafe {
        let root = GetAncestor(owner, GA_ROOT);
        let target = if root.is_null() { owner } else { root };
        PostMessageW(target, OVERLAY_EVENTS, owner as usize, 0);
    }
}

/// The overlays of one owner window. Dropping it closes every overlay and
/// re-enables the owner if a dialog was open.
pub(crate) struct OverlayStack {
    inner: Rc<RefCell<StackInner>>,
}

impl OverlayStack {
    pub(crate) fn new(owner: HWND) -> Self {
        let inner = Rc::new(RefCell::new(StackInner {
            owner,
            manager: OverlayManager::new(),
            surfaces: HashMap::new(),
            events: Vec::new(),
            focus_bookmark: None,
        }));
        STACKS.with(|stacks| stacks.borrow_mut().push(Rc::downgrade(&inner)));
        Self { inner }
    }

    pub(crate) fn owner(&self) -> HWND {
        self.inner.borrow().owner
    }

    /// Create, fill (`build`), place and show an overlay, applying the stack
    /// rules of `OverlayManager::open` first.
    pub(crate) fn open(
        &self,
        request: &OverlayRequest,
        build: impl FnOnce(&mut SceneHost),
    ) -> Result<OverlayId, OverlayError> {
        self.open_measured(request, |host| {
            build(host);
            Ok((request.size_dip, None))
        })
    }

    /// Create, build and measure (`build_and_measure`), place and show an
    /// overlay, raising any UIA events outside every `RefCell` borrow.
    pub(crate) fn open_measured(
        &self,
        request: &OverlayRequest,
        build_and_measure: impl FnOnce(
            &mut SceneHost,
        ) -> Result<
            ((f32, f32), Option<accesskit_windows::QueuedEvents>),
            String,
        >,
    ) -> Result<OverlayId, OverlayError> {
        let (owner, needs_bookmark) = {
            let inner = self
                .inner
                .try_borrow()
                .map_err(|_| OverlayError::StackBusy)?;
            (
                inner.owner,
                request.activating() && inner.focus_bookmark.is_none(),
            )
        };
        if needs_bookmark
            && let Some(bookmark) = capture_focus_bookmark(owner)
            && let Ok(mut inner) = self.inner.try_borrow_mut()
            && inner.focus_bookmark.is_none()
        {
            inner.focus_bookmark = Some(bookmark);
        }
        let mut surface = OverlaySurface::create(request, owner, Rc::downgrade(&self.inner))?;
        let built = surface
            .with_host(|host| {
                let res = build_and_measure(host);
                if res.is_ok() && request.activating() && host.scene().focused().is_none() {
                    let _ = host.focus_first_eligible();
                }
                let post_a11y = if res.is_ok() { host.sync_a11y() } else { None };
                let announcements = host.take_pending_announcements();
                (res, post_a11y, announcements)
            })
            .ok_or(OverlayError::StackBusy)?;
        let (res, post_a11y, announcements) = built;
        let (size_dip, a11y_events) = res.map_err(|detail| OverlayError::Present { detail })?;
        if let Some(events) = a11y_events {
            events.raise();
        }
        if let Some(events) = post_a11y {
            events.raise();
        }
        A11yShell::raise_pending_announcements(announcements);
        let placed = surface.place(request.anchor, size_dip, request.placement, request.metrics)?;

        let (id, _) = stack_op(&self.inner, |manager| {
            match manager.open_with_dismiss(
                request.kind,
                request.parent,
                placed.rect,
                request.pass_through,
                request.dismiss_on_outside,
            ) {
                Ok((id, events)) => (events, Ok(id)),
                Err(error) => (Vec::new(), Err(error)),
            }
        })
        .ok_or(OverlayError::StackBusy)
        .and_then(|(events, id)| id.map(|id| (id, events)))?;

        let prior_menu_count = self
            .inner
            .try_borrow()
            .map_or(0, |inner| inner.menu_surface_count());

        if let Err(error) = surface.show() {
            drop(surface);
            let _ = stack_op(&self.inner, |manager| {
                (manager.dismiss(id, DismissReason::Programmatic), ())
            });
            return Err(error);
        }

        let overlay_hwnd = surface.hwnd();
        let is_menu_role = surface.is_menu_role();
        if let Some(anchor_node) = request.anchor_node {
            let anchor_hwnd = if !request.anchor_host_hwnd.is_null() {
                request.anchor_host_hwnd
            } else {
                owner
            };
            if !anchor_hwnd.is_null() && !overlay_hwnd.is_null() {
                set_controller_for_link(anchor_hwnd, anchor_node, vec![overlay_hwnd]);
                surface.controller_link = Some((anchor_hwnd, anchor_node));
            }
        }

        let (leftover, installed) = {
            let mut inner = self
                .inner
                .try_borrow_mut()
                .map_err(|_| OverlayError::StackBusy)?;
            if inner.manager.contains(id) {
                inner.surfaces.insert(id, surface);
                (None, true)
            } else {
                (Some(surface), false)
            }
        };
        drop(leftover);
        if installed {
            raise_overlay_opened_events(
                overlay_hwnd,
                request.kind,
                is_menu_role,
                prior_menu_count == 0,
            );
        }
        sync_hooks();
        Ok(id)
    }

    /// Re-measure and reposition an already-open overlay surface, syncing its
    /// manager rect and presenting if dirty.
    pub(crate) fn reposition(
        &self,
        id: OverlayId,
        anchor: OverlayRect,
        size_dip: (f32, f32),
        placement: OverlayPlacement,
        metrics: Option<PlacementMetrics>,
    ) -> Result<PlacedOverlay, OverlayError> {
        let (placed, scene) = {
            let mut inner = self
                .inner
                .try_borrow_mut()
                .map_err(|_| OverlayError::StackBusy)?;
            let Some(surface) = inner.surfaces.get_mut(&id) else {
                return Err(OverlayError::UnknownParent { parent: id });
            };
            let placed = surface.place(anchor, size_dip, placement, metrics)?;
            let scene = surface.scene.as_ref().map(|s| s.inner().clone());
            inner.manager.set_rect(id, placed.rect);
            (placed, scene)
        };
        if let Some(scene) = scene
            && let Ok(mut host) = scene.try_borrow_mut()
        {
            let _ = host.present_if_dirty();
        }
        Ok(placed)
    }

    /// Close every open overlay in this stack (including dialogs).
    pub(crate) fn dismiss_all(&self, reason: DismissReason) -> Vec<OverlayEvent> {
        stack_op(&self.inner, |manager| (manager.dismiss_all(reason), ()))
            .map(|(events, ())| events)
            .unwrap_or_default()
    }

    /// Close every open tooltip in this stack.
    pub(crate) fn dismiss_tooltips(&self, reason: DismissReason) -> Vec<OverlayEvent> {
        stack_op(&self.inner, |manager| {
            (manager.dismiss_tooltips(reason), ())
        })
        .map(|(events, ())| events)
        .unwrap_or_default()
    }

    /// Clone the `Rc<RefCell<SceneHost>>` backing an open overlay.
    pub(crate) fn scene_rc(&self, id: OverlayId) -> Option<Rc<RefCell<SceneHost>>> {
        self.inner
            .try_borrow()
            .ok()?
            .surfaces
            .get(&id)?
            .scene
            .as_ref()
            .map(|handle| handle.inner().clone())
    }

    /// The parent `OverlayId` of an open overlay entry, if nested.
    pub(crate) fn entry_parent(&self, id: OverlayId) -> Option<OverlayId> {
        self.inner
            .try_borrow()
            .ok()?
            .manager
            .get(id)
            .and_then(|entry| entry.parent)
    }

    /// Close `id` and its nested overlays.
    pub(crate) fn dismiss(&self, id: OverlayId, reason: DismissReason) -> Vec<OverlayEvent> {
        stack_op(&self.inner, |manager| (manager.dismiss(id, reason), ()))
            .map(|(events, ())| events)
            .unwrap_or_default()
    }

    /// Escape: see `OverlayManager::escape`.
    pub(crate) fn escape(&self) -> Vec<OverlayEvent> {
        stack_escape(&self.inner)
    }

    /// A press at screen `(x, y)`; returns whether to consume it.
    pub(crate) fn outside_press(&self, x: i32, y: i32) -> bool {
        stack_outside_press(&self.inner, x, y)
    }

    /// Close every light-dismiss overlay.
    pub(crate) fn deactivate(&self, reason: DismissReason) -> Vec<OverlayEvent> {
        stack_deactivate(&self.inner, reason)
    }

    /// Take the queued events (also announced by a posted `OVERLAY_EVENTS`).
    pub(crate) fn drain_events(&self) -> Vec<OverlayEvent> {
        self.inner
            .try_borrow_mut()
            .map(|mut inner| std::mem::take(&mut inner.events))
            .unwrap_or_default()
    }

    pub(crate) fn len(&self) -> usize {
        self.inner.borrow().manager.len()
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.inner.borrow().manager.is_empty()
    }

    pub(crate) fn contains(&self, id: OverlayId) -> bool {
        self.inner.borrow().manager.contains(id)
    }

    pub(crate) fn hwnd(&self, id: OverlayId) -> Option<HWND> {
        self.inner
            .borrow()
            .surfaces
            .get(&id)
            .map(OverlaySurface::hwnd)
    }

    pub(crate) fn placed(&self, id: OverlayId) -> Option<PlacedOverlay> {
        self.inner
            .borrow()
            .surfaces
            .get(&id)
            .and_then(OverlaySurface::placed)
    }

    pub(crate) fn backdrop(&self, id: OverlayId) -> Option<OverlayBackdrop> {
        self.inner
            .borrow()
            .surfaces
            .get(&id)
            .map(OverlaySurface::backdrop)
    }

    /// Run `f` on the overlay's scene host (e.g. to update content), then
    /// present it if dirty.
    pub(crate) fn with_host<R>(
        &self,
        id: OverlayId,
        f: impl FnOnce(&mut SceneHost) -> R,
    ) -> Option<R> {
        let scene = self
            .inner
            .borrow()
            .surfaces
            .get(&id)?
            .scene
            .as_ref()?
            .inner()
            .clone();
        let mut host = scene.try_borrow_mut().ok()?;
        let result = f(&mut host);
        let _ = host.present_if_dirty();
        Some(result)
    }
}

impl Drop for OverlayStack {
    fn drop(&mut self) {
        let _ = stack_op_with_focus_policy(&self.inner, false, |manager| {
            (manager.dismiss_all(DismissReason::Programmatic), ())
        });
        let leftovers: Vec<OverlaySurface> = self
            .inner
            .try_borrow_mut()
            .map(|mut inner| inner.surfaces.drain().map(|(_, surface)| surface).collect())
            .unwrap_or_default();
        drop(leftovers);
        STACKS.with(|stacks| {
            if let Ok(mut stacks) = stacks.try_borrow_mut() {
                stacks.retain(|weak| !std::ptr::eq(weak.as_ptr(), Rc::as_ptr(&self.inner)));
            }
        });
        sync_hooks();
    }
}

fn stack_escape(stack: &Rc<RefCell<StackInner>>) -> Vec<OverlayEvent> {
    stack_op(stack, |manager| (manager.escape(), ()))
        .map(|(events, ())| events)
        .unwrap_or_default()
}

fn stack_deactivate(stack: &Rc<RefCell<StackInner>>, reason: DismissReason) -> Vec<OverlayEvent> {
    stack_op(stack, |manager| (manager.deactivate(reason), ()))
        .map(|(events, ())| events)
        .unwrap_or_default()
}

fn stack_outside_press(stack: &Rc<RefCell<StackInner>>, x: i32, y: i32) -> bool {
    stack_op(stack, |manager| {
        let outcome = manager.outside_press(x, y);
        (outcome.events, outcome.consume)
    })
    .is_some_and(|(_, consume)| consume)
}

/// Route a pointer press at screen `(x, y)` on `target` through every
/// overlay stack on this thread; true when the press must be swallowed.
pub(crate) fn route_press(x: i32, y: i32, target: HWND) -> bool {
    let target_is_overlay = is_overlay_window(target);
    let mut consume = false;
    for stack in live_stacks() {
        consume |= stack_outside_press(&stack, x, y);
    }
    consume && !target_is_overlay
}

/// Route a key down (virtual key `vk`) with `focus` focused. Escape
/// dismisses one level of the stack that owns `focus`; any other key
/// outside `tooltip_key_keeps_open` closes tooltips. True when the key must
/// be swallowed.
pub(crate) fn route_key(vk: u16, focus: HWND) -> bool {
    let stacks = live_stacks();
    if vk == VK_ESCAPE {
        // SAFETY: `GetAncestor` tolerates null and stale HWNDs.
        let focus_root = unsafe { GetAncestor(focus, GA_ROOTOWNER) };
        let mut consumed = false;
        for stack in stacks {
            let owns_focus = stack.try_borrow().is_ok_and(|inner| {
                // SAFETY: As above.
                let owner_root = unsafe { GetAncestor(inner.owner, GA_ROOTOWNER) };
                !focus.is_null()
                    && (focus == inner.owner
                        || (!focus_root.is_null() && focus_root == owner_root)
                        || inner.surfaces.values().any(|s| s.hwnd == focus))
            });
            if owns_focus {
                consumed |= !stack_escape(&stack).is_empty();
            }
        }
        return consumed;
    }
    if !tooltip_key_keeps_open(vk) {
        for stack in stacks {
            let _ = stack_op(&stack, |manager| {
                (manager.dismiss_tooltips(DismissReason::KeyPress), ())
            });
        }
    }
    false
}

/// The app lost activation: post a light dismiss to every stack (handled
/// outside the sent `WM_ACTIVATEAPP`).
fn route_app_deactivated() {
    for stack in live_stacks() {
        let target = stack.try_borrow().ok().and_then(|inner| {
            inner
                .manager
                .entries()
                .iter()
                .rev()
                .find(|entry| entry.kind.light_dismiss())
                .and_then(|entry| inner.surfaces.get(&entry.id))
                .map(|surface| surface.hwnd)
        });
        if let Some(hwnd) = target.filter(|hwnd| !hwnd.is_null()) {
            // SAFETY: `PostMessageW` tolerates a stale HWND.
            unsafe {
                PostMessageW(hwnd, OVERLAY_DEACTIVATE, 0, 0);
            }
        }
    }
}

/// Per-thread `WH_MOUSE`, `WH_KEYBOARD` and `WH_CALLWNDPROC` hooks.
struct HookSet {
    hooks: Vec<HHOOK>,
}

impl HookSet {
    fn install() -> Option<Self> {
        // SAFETY: Thread hooks on the current UI thread with procedures in
        // this module; a null module handle is valid for thread hooks.
        unsafe {
            let thread = GetCurrentThreadId();
            let mut set = Self { hooks: Vec::new() };
            for (id, proc) in [
                (
                    WH_MOUSE,
                    mouse_hook as unsafe extern "system" fn(i32, WPARAM, LPARAM) -> LRESULT,
                ),
                (WH_KEYBOARD, keyboard_hook),
                (WH_CALLWNDPROC, call_wnd_proc_hook),
            ] {
                let hook = SetWindowsHookExW(id, Some(proc), null_mut(), thread);
                if hook.is_null() {
                    // Dropping `set` unhooks the ones already installed;
                    // overlays then dismiss through activation only.
                    return None;
                }
                set.hooks.push(hook);
            }
            Some(set)
        }
    }
}

impl Drop for HookSet {
    fn drop(&mut self) {
        for hook in self.hooks.drain(..) {
            // SAFETY: Each handle came from `SetWindowsHookExW` on this thread.
            unsafe {
                UnhookWindowsHookEx(hook);
            }
        }
    }
}

/// Install the hooks while any stack on this thread has an overlay open and
/// remove them when none does.
fn sync_hooks() {
    let needed = live_stacks().iter().any(|stack| {
        stack
            .try_borrow()
            .map_or(true, |inner| !inner.manager.is_empty())
    });
    let previous = HOOKS.with(|hooks| {
        let Ok(mut hooks) = hooks.try_borrow_mut() else {
            return None;
        };
        if needed && hooks.is_none() {
            *hooks = HookSet::install();
            None
        } else if !needed {
            hooks.take()
        } else {
            None
        }
    });
    drop(previous);
}

/// True if the hooks are installed on this thread.
pub(crate) fn hooks_installed() -> bool {
    HOOKS.with(|hooks| hooks.try_borrow().is_ok_and(|hooks| hooks.is_some()))
}

const fn is_button_down(message: u32) -> bool {
    matches!(
        message,
        WM_LBUTTONDOWN
            | WM_RBUTTONDOWN
            | WM_MBUTTONDOWN
            | WM_XBUTTONDOWN
            | WM_NCLBUTTONDOWN
            | WM_NCRBUTTONDOWN
            | WM_NCMBUTTONDOWN
            | WM_NCXBUTTONDOWN
    )
}

unsafe extern "system" fn mouse_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && is_button_down(wparam as u32) && lparam != 0 {
        // SAFETY: For `HC_ACTION`, `lparam` points at a `MOUSEHOOKSTRUCT`.
        let info = unsafe { &*(lparam as *const MOUSEHOOKSTRUCT) };
        let POINT { x, y } = info.pt;
        if route_press(x, y, info.hwnd) {
            return 1;
        }
    }
    // SAFETY: Pass the event on to the next hook.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
}

unsafe extern "system" fn keyboard_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    // Bit 31 of `lparam` is the transition state: 0 for key down.
    let key_down = (lparam as u32) & 0x8000_0000 == 0;
    if code == HC_ACTION as i32 && key_down {
        // SAFETY: Thread focus query on the UI thread.
        let focus = unsafe { GetFocus() };
        if route_key(wparam as u16, focus) {
            return 1;
        }
    }
    // SAFETY: Pass the event on to the next hook.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
}

unsafe extern "system" fn call_wnd_proc_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && lparam != 0 {
        // SAFETY: For `HC_ACTION`, `lparam` points at a `CWPSTRUCT`.
        let message = unsafe { &*(lparam as *const CWPSTRUCT) };
        if message.message == WM_ACTIVATEAPP && message.wParam == 0 {
            route_app_deactivated();
        }
    }
    // SAFETY: Pass the event on to the next hook.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
}

unsafe extern "system" fn overlay_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        WM_GETOBJECT => {
            if let Some(deferred) = handle_wm_getobject_for_hwnd(hwnd, wparam, lparam) {
                return deferred.into_lresult();
            }
            // SAFETY: Default handling for unclaimed object IDs.
            return unsafe { DefWindowProcW(hwnd, message, wparam, lparam) };
        }
        WM_ERASEBKGND => return 1,
        WM_NCHITTEST if window_info(hwnd, |info| info.kind) == Some(OverlayKind::Tooltip) => {
            // Tooltips are click-through and never take the pointer.
            return HTTRANSPARENT as LRESULT;
        }
        WM_MOUSEACTIVATE if window_info(hwnd, |info| info.activating) == Some(false) => {
            return MA_NOACTIVATE as LRESULT;
        }
        WM_GETDLGCODE => return DLGC_WANTALLKEYS as LRESULT,
        WM_PAINT => {
            if let Some(host) = lookup_host(hwnd) {
                let (painted, a11y_events, announcements) = match host.try_borrow_mut() {
                    Ok(mut host) => {
                        let _ = host.handle_wm_paint();
                        if is_placeholder(hwnd) {
                            let a11y = host.sync_a11y();
                            let anns = host.take_pending_announcements();
                            (true, a11y, anns)
                        } else {
                            (true, None, Vec::new())
                        }
                    }
                    Err(_) => (false, None, Vec::new()),
                };
                if let Some(events) = a11y_events {
                    events.raise();
                }
                A11yShell::raise_pending_announcements(announcements);
                if painted {
                    return 0;
                }
            }
        }
        WM_PRINTCLIENT => {
            if let Some(host) = lookup_host(hwnd)
                && let Ok(mut host) = host.try_borrow_mut()
            {
                host.paint_to_dc(wparam as HDC);
                return 0;
            }
        }
        WM_KEYDOWN | WM_SYSKEYDOWN if wparam as u16 == VK_ESCAPE => {
            // Reached for stack overlays when the keyboard hook is absent, and
            // directly for standalone `ScenePopup` surfaces.
            if let Some(stack) = stack_for(hwnd) {
                let _ = stack_escape(&stack);
                return 0;
            }
            if is_popup_overlay(hwnd) {
                trigger_popup_dismiss(hwnd, DismissReason::Escape, true);
                return 0;
            }
        }
        WM_KEYDOWN
            if wparam as u16 == VK_TAB && window_info(hwnd, |info| info.modal) == Some(true) =>
        {
            // Trap Tab / Shift+Tab strictly inside modal dialogs so focus never
            // escapes to the owner window or Win32 default dialog navigation.
            if let Some(host) = lookup_host(hwnd) {
                let (a11y_events, announcements) = match host.try_borrow_mut() {
                    Ok(mut host) => {
                        let (_, a11y) = host.handle_message(message, wparam, lparam);
                        let anns = host.take_pending_announcements();
                        (a11y, anns)
                    }
                    Err(_) => (None, Vec::new()),
                };
                if let Some(events) = a11y_events {
                    events.raise();
                }
                A11yShell::raise_pending_announcements(announcements);
            }
            return 0;
        }
        WM_ACTIVATE if (wparam & 0xFFFF) as u32 == WA_INACTIVE => {
            let other = lparam as HWND;
            if is_popup_overlay(hwnd) {
                let owner = window_info(hwnd, |info| info.owner).unwrap_or(null_mut());
                // Dismiss when activation leaves the owner+popup pair (another
                // app or sibling window). Returning activation to `owner`
                // itself is handled by `SceneHost` clicks / `WM_ENTERSIZEMOVE`
                // and must NOT preempt UIA `ExpandCollapse.Collapse()`, which
                // may reactivate `owner` before invoking `Collapse()`.
                if other != owner {
                    // SAFETY: Posting to our own live window.
                    unsafe {
                        PostMessageW(hwnd, OVERLAY_DEACTIVATE, 0, 0);
                    }
                }
                return 0;
            }
            // Activation left the overlay chain (another app, or the owner
            // activated programmatically): light-dismiss after this sent
            // message returns.
            if !is_overlay_window(other) && is_overlay_window(hwnd) {
                // SAFETY: Posting to our own live window.
                unsafe {
                    PostMessageW(hwnd, OVERLAY_DEACTIVATE, 0, 0);
                }
            }
        }
        WM_KILLFOCUS => {
            if is_popup_overlay(hwnd) {
                let next_focus = wparam as HWND;
                let owner = window_info(hwnd, |info| info.owner).unwrap_or(null_mut());
                if !next_focus.is_null() && next_focus != owner {
                    // SAFETY: Posting to our own live window; defers dismissal
                    // out of the sent `WM_KILLFOCUS`.
                    unsafe {
                        PostMessageW(hwnd, OVERLAY_DEACTIVATE, 0, 0);
                    }
                }
            }
        }
        WM_CANCELMODE => {
            if is_popup_overlay(hwnd) {
                trigger_popup_dismiss(hwnd, DismissReason::Deactivated, false);
                // SAFETY: Stop processing if the dismiss callback destroyed `hwnd`.
                if unsafe { IsWindow(hwnd) } == 0 {
                    return 0;
                }
            } else if is_overlay_window(hwnd) {
                // SAFETY: Posting to our own live window.
                unsafe {
                    PostMessageW(hwnd, OVERLAY_DEACTIVATE, 0, 0);
                }
            }
        }
        WM_DPICHANGED => {
            if !is_popup_overlay(hwnd) {
                let light = window_info(hwnd, |info| info.kind.light_dismiss());
                if light == Some(true) {
                    // SAFETY: Posting to our own live window.
                    unsafe {
                        PostMessageW(hwnd, OVERLAY_DEACTIVATE, 1, 0);
                    }
                } else if light == Some(false) && lparam != 0 {
                    // Dialogs re-lay out in DIPs at the suggested rect.
                    // SAFETY: For `WM_DPICHANGED`, `lparam` points at a `RECT`.
                    let suggested = unsafe { *(lparam as *const RECT) };
                    let _ = crate::native::set_window_pos(
                        hwnd,
                        null_mut(),
                        suggested.left,
                        suggested.top,
                        suggested.right - suggested.left,
                        suggested.bottom - suggested.top,
                        SWP_NOACTIVATE | SWP_NOZORDER,
                    );
                }
            }
        }
        OVERLAY_DEACTIVATE => {
            if let Some(stack) = stack_for(hwnd) {
                let reason = if wparam == 1 {
                    DismissReason::DpiChanged
                } else {
                    DismissReason::Deactivated
                };
                let _ = stack_deactivate(&stack, reason);
            } else if is_popup_overlay(hwnd) {
                trigger_popup_dismiss(hwnd, DismissReason::Deactivated, false);
            }
            return 0;
        }
        WM_CLOSE => {
            if let Some(stack) = stack_for(hwnd) {
                let target_id = stack.try_borrow().ok().and_then(|inner| {
                    inner
                        .surfaces
                        .iter()
                        .find(|(_, surface)| surface.hwnd == hwnd)
                        .map(|(&id, _)| id)
                });
                if let Some(id) = target_id {
                    let _ = stack_op(&stack, |manager| {
                        (manager.dismiss(id, DismissReason::CloseRequest), ())
                    });
                }
                return 0;
            }
            if is_popup_overlay(hwnd) {
                trigger_popup_dismiss(hwnd, DismissReason::CloseRequest, true);
                return 0;
            }
        }
        WM_NCDESTROY => {
            OVERLAY_WINDOWS.with(|map| {
                if let Ok(mut map) = map.try_borrow_mut() {
                    map.remove(&(hwnd as usize));
                }
            });
        }
        _ => {}
    }

    if let Some(host) = lookup_host(hwnd) {
        let is_popup = is_popup_overlay(hwnd);
        let (handled, a11y_events, announcements, has_wire_events, popup_wire_events, needs_focus) =
            match host.try_borrow_mut() {
                Ok(mut host) => {
                    let (handled, a11y) = host.handle_message(message, wparam, lparam);
                    let anns = host.take_pending_announcements();
                    let focus = host.take_pending_hwnd_focus();
                    if is_popup {
                        let events = host.drain_wire_events();
                        (handled, a11y, anns, false, events, focus)
                    } else {
                        let has_events = !host.pending_wire_events.is_empty();
                        (handled, a11y, anns, has_events, Vec::new(), focus)
                    }
                }
                Err(_) => {
                    if message == SCENE_A11Y_ACTION {
                        // SAFETY: Re-post so queued UIA actions are never dropped while busy.
                        unsafe {
                            PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0);
                        }
                        return 0;
                    }
                    (false, None, Vec::new(), false, Vec::new(), false)
                }
            };
        if needs_focus && window_info(hwnd, |info| info.activating) == Some(true) {
            // SAFETY: Claim keyboard focus for this overlay outside borrows.
            unsafe {
                SetFocus(hwnd);
            }
        }
        if let Some(events) = a11y_events {
            events.raise();
        }
        A11yShell::raise_pending_announcements(announcements);
        if is_popup {
            if !popup_wire_events.is_empty() {
                // Temporarily take the event callback out of `OVERLAY_WINDOWS` so
                // it may inspect or dismiss the popup without a `RefCell` conflict.
                let mut cb = take_popup_event_callback(hwnd);
                let mut should_dismiss = false;
                if let Some(ref mut handler) = cb
                    && let Ok(mut h) = host.try_borrow_mut()
                {
                    should_dismiss = handler(hwnd, &mut h, popup_wire_events);
                }
                restore_popup_event_callback(hwnd, cb);
                if should_dismiss {
                    trigger_popup_dismiss(hwnd, DismissReason::Programmatic, true);
                }
            }
        } else if has_wire_events && let Some(owner) = window_info(hwnd, |info| info.owner) {
            // The owner route drains this overlay's host by HWND, exactly as
            // it does for embedded `RocSceneHost` children.
            // SAFETY: `GetAncestor` and `PostMessageW` tolerate stale HWNDs.
            unsafe {
                let root = GetAncestor(owner, GA_ROOT);
                if !root.is_null() {
                    PostMessageW(root, SCENE_CHILD_EVENTS, hwnd as usize, 0);
                }
            }
        }
        if handled {
            return 0;
        }
    }
    // SAFETY: Standard fallback for unhandled messages.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}
