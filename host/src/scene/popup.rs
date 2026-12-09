//! Thin popup facade (`ScenePopup`) delegating onto the unified DirectComposition
//! overlay engine (`scene::overlay`).
//!
//! Used by `combo-box` dropdowns (`scene::choice`) and shares the single
//! `RocSceneOverlay` Win32 window class, `OverlaySurface` lifecycle, DWM corner
//! and transient acrylic backdrop setup, monitor work-area query, and
//! `place_overlay_rect` clamping with `OverlayStack`.

use windows_sys::Win32::Foundation::{HWND, RECT};
use windows_sys::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN};

use crate::Result;

use super::SceneHandle;
#[cfg_attr(not(test), allow(unused_imports))]
pub(crate) use super::overlay::DismissReason;
use super::overlay::{
    OverlayPlacement, OverlayRect, OverlaySurface, PlacementMetrics, PopupDismissCallback,
    PopupEventCallback, monitor_work_area, place_overlay_rect,
};

/// Resolved physical-pixel placement of a popup clamped inside a monitor work area.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PopupPlacement {
    pub(crate) x: i32,
    pub(crate) y: i32,
    pub(crate) width: i32,
    pub(crate) height: i32,
}

impl PopupPlacement {
    const fn from_overlay_rect(rect: OverlayRect) -> Self {
        Self {
            x: rect.left,
            y: rect.top,
            width: rect.width(),
            height: rect.height(),
        }
    }

    const fn to_overlay_rect(self) -> OverlayRect {
        OverlayRect::from_origin_size(self.x, self.y, self.width, self.height)
    }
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

/// Compute a popup's screen-pixel placement relative to `anchor`, clamped to
/// `work_area`. Delegates directly to `overlay::place_overlay_rect`.
#[must_use]
pub(crate) fn compute_popup_rect(
    anchor: RECT,
    work_area: RECT,
    desired_width: i32,
    desired_height: i32,
    gap_px: i32,
) -> PopupPlacement {
    let placed = place_overlay_rect(
        OverlayRect::from(anchor),
        (desired_width, desired_height),
        OverlayPlacement::BottomStart,
        OverlayRect::from(work_area),
        PlacementMetrics {
            dpi: 96,
            gap_dip: gap_px.max(0),
            margin_dip: 0,
            min_size_dip: (1, 1),
        },
    );
    PopupPlacement::from_overlay_rect(placed.rect)
}

/// Query the monitor work area containing (or nearest to) `anchor` in screen pixels.
#[must_use]
pub(crate) fn monitor_work_area_for_rect(anchor: RECT) -> RECT {
    if let Ok(work) = monitor_work_area(OverlayRect::from(anchor)) {
        return RECT::from(work);
    }
    // SAFETY: `GetSystemMetrics` queries primary display bounds with no pointers.
    unsafe {
        RECT {
            left: 0,
            top: 0,
            right: GetSystemMetrics(SM_CXSCREEN).max(640),
            bottom: GetSystemMetrics(SM_CYSCREEN).max(480),
        }
    }
}

/// Reusable borderless popup window backed by `overlay::OverlaySurface`.
pub(crate) struct ScenePopup {
    surface: OverlaySurface,
    placement: PopupPlacement,
}

impl ScenePopup {
    /// Create and position a borderless popup HWND (initially hidden until `show()`).
    pub(crate) fn new(
        config: PopupConfig,
        on_events: Option<PopupEventCallback>,
        on_dismiss: Option<PopupDismissCallback>,
    ) -> Result<Self> {
        let work_area = monitor_work_area_for_rect(config.anchor_screen_rect);
        let placement = compute_popup_rect(
            config.anchor_screen_rect,
            work_area,
            config.desired_width_px,
            config.desired_height_px,
            config.gap_px,
        );

        let mut surface = OverlaySurface::create_popup(
            config.owner,
            config.title,
            config.focusable,
            config.dark_mode,
            config.transient_backdrop,
            config.allow_dcomp,
            on_events,
            on_dismiss,
        )
        .map_err(|err| err.to_string())?;
        surface
            .place_rect(placement.to_overlay_rect())
            .map_err(|err| err.to_string())?;

        Ok(Self { surface, placement })
    }

    /// Raw Win32 handle of the popup window.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn hwnd(&self) -> HWND {
        self.surface.hwnd()
    }

    /// Current physical-pixel placement of the popup.
    #[allow(dead_code)]
    pub(crate) fn placement(&self) -> PopupPlacement {
        self.placement
    }

    /// Access the popup's underlying `SceneHandle`.
    pub(crate) fn scene_handle(&self) -> &SceneHandle {
        self.surface
            .scene_handle()
            .expect("ScenePopup owns a live OverlaySurface scene")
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
        let _ = self.surface.place_rect(placement.to_overlay_rect());
        let _ = self.surface.present();
    }

    /// Present the popup scene and show the window (activating it if `focusable`).
    pub(crate) fn show(&self) -> Result<()> {
        self.surface
            .show_and_present()
            .map_err(|err| err.to_string())
    }

    /// Close the popup cleanly without triggering a redundant deactivation dismissal.
    pub(crate) fn close(&mut self, restore_owner_focus: bool) {
        self.surface.dismiss_popup(restore_owner_focus);
    }
}
