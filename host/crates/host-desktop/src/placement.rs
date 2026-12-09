//! Debounced window placement persistence state machine, coordinate
//! conversion, wire codec, and `MONITOR_DEFAULTTONEAREST` startup clamping.
//!
//! Implements Proposal 05 §6 in pure Rust:
//! - [`PlacementTracker`]: suppresses startup chatter until settled, suppresses
//!   emissions during interactive drag/resize (`WM_ENTERSIZEMOVE..WM_EXITSIZEMOVE`),
//!   coalesces rapid `WM_MOVE` / `WM_SIZE` / `WM_DPICHANGED` updates with a
//!   configurable debounce window (default 250 ms), deduplicates unchanged
//!   placements, caches normal bounds across Maximized/Minimized/Fullscreen
//!   transitions, and flushes pending dirty placement synchronously on `WM_CLOSE`.
//! - Exact workspace <-> virtual-screen coordinate conversions for Win32
//!   `WINDOWPLACEMENT.rcNormalPosition` (handling top/left docked taskbars).
//! - Wire codec (`"<x>,<y>,<width>,<height>,<mode>,<dpi>"`) matching
//!   `platform/Ui.roc`'s `"window-placement"` listener.
//! - Pure `MONITOR_DEFAULTTONEAREST` monitor selection and startup work-area
//!   clamping across mixed-DPI multi-monitor layouts.

use std::fmt;

/// Default debounce window in milliseconds for non-drag placement changes.
pub const DEFAULT_DEBOUNCE_MS: u64 = 250;

/// Default short coalesce window in milliseconds after `WM_EXITSIZEMOVE`.
pub const EXIT_SIZE_MOVE_DEBOUNCE_MS: u64 = 100;

/// Win32 timer ID constant reserved in Proposal 05 §7.1 (`"PLAC"`).
pub const PLACEMENT_DEBOUNCE_TIMER_ID: usize = 0x504C_4143;

/// Minimum normal client dimension in DIPs.
pub const MIN_CLIENT_DIP: u32 = 1;

/// Maximum normal client dimension in DIPs.
pub const MAX_CLIENT_DIP: u32 = 16_384;

/// Standard Windows 100% DPI.
pub const STANDARD_DPI: u32 = 96;

/// Window show/presentation mode persisted in [`WindowPlacement`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum WindowMode {
    #[default]
    Normal,
    Maximized,
    Minimized,
    Fullscreen,
}

impl WindowMode {
    /// Wire representation used in `"window-placement"` events.
    #[must_use]
    pub const fn as_wire_str(self) -> &'static str {
        match self {
            Self::Normal => "normal",
            Self::Maximized => "maximized",
            Self::Minimized => "minimized",
            Self::Fullscreen => "fullscreen",
        }
    }

    /// Parse a wire mode token (`"normal"`, `"maximized"`, `"minimized"`, or
    /// `"fullscreen"`).
    #[must_use]
    pub fn from_wire_str(s: &str) -> Option<Self> {
        match s {
            "normal" => Some(Self::Normal),
            "maximized" => Some(Self::Maximized),
            "minimized" => Some(Self::Minimized),
            "fullscreen" => Some(Self::Fullscreen),
            _ => None,
        }
    }
}

/// Complete persisted geometry of a top-level window.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct WindowPlacement {
    /// Normal outer left coordinate in virtual-screen physical pixels.
    pub x: i32,
    /// Normal outer top coordinate in virtual-screen physical pixels.
    pub y: i32,
    /// Normal client width in DIPs (`1..=16384`).
    pub width: u32,
    /// Normal client height in DIPs (`1..=16384`).
    pub height: u32,
    /// Current window mode.
    pub mode: WindowMode,
    /// Effective monitor DPI (`96`, `120`, `144`, `192`, ...).
    pub dpi: u32,
}

/// Errors returned when decoding a `"window-placement"` wire payload.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PlacementWireError {
    WrongFieldCount,
    InvalidInt(&'static str),
    InvalidMode,
    DimensionOutOfRange(&'static str),
    InvalidDpi,
}

impl fmt::Display for PlacementWireError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::WrongFieldCount => {
                f.write_str("window-placement payload must have exactly 6 comma-separated fields")
            }
            Self::InvalidInt(field) => write!(f, "invalid integer for window-placement {field}"),
            Self::InvalidMode => f.write_str("invalid window-placement mode"),
            Self::DimensionOutOfRange(field) => {
                write!(f, "window-placement {field} outside 1..=16384 DIP range")
            }
            Self::InvalidDpi => f.write_str("window-placement DPI must be positive"),
        }
    }
}

impl std::error::Error for PlacementWireError {}

impl WindowPlacement {
    /// Encode as `"<x>,<y>,<width>,<height>,<mode>,<dpi>"` matching Proposal 05 §6.3.
    #[must_use]
    pub fn encode_wire(&self) -> String {
        format!(
            "{},{},{},{},{},{}",
            self.x,
            self.y,
            self.width,
            self.height,
            self.mode.as_wire_str(),
            self.dpi
        )
    }

    /// Decode `"<x>,<y>,<width>,<height>,<mode>,<dpi>"` strictly.
    pub fn decode_wire(raw: &str) -> Result<Self, PlacementWireError> {
        let mut parts = raw.split(',');
        let x_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        let y_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        let w_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        let h_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        let mode_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        let dpi_str = parts.next().ok_or(PlacementWireError::WrongFieldCount)?;
        if parts.next().is_some() {
            return Err(PlacementWireError::WrongFieldCount);
        }

        let x = x_str
            .parse::<i32>()
            .map_err(|_| PlacementWireError::InvalidInt("x"))?;
        let y = y_str
            .parse::<i32>()
            .map_err(|_| PlacementWireError::InvalidInt("y"))?;
        let width = w_str
            .parse::<u32>()
            .map_err(|_| PlacementWireError::InvalidInt("width"))?;
        let height = h_str
            .parse::<u32>()
            .map_err(|_| PlacementWireError::InvalidInt("height"))?;
        let mode = WindowMode::from_wire_str(mode_str).ok_or(PlacementWireError::InvalidMode)?;
        let dpi = dpi_str
            .parse::<u32>()
            .map_err(|_| PlacementWireError::InvalidInt("dpi"))?;

        if !(MIN_CLIENT_DIP..=MAX_CLIENT_DIP).contains(&width) {
            return Err(PlacementWireError::DimensionOutOfRange("width"));
        }
        if !(MIN_CLIENT_DIP..=MAX_CLIENT_DIP).contains(&height) {
            return Err(PlacementWireError::DimensionOutOfRange("height"));
        }
        if dpi == 0 {
            return Err(PlacementWireError::InvalidDpi);
        }

        Ok(Self {
            x,
            y,
            width,
            height,
            mode,
            dpi,
        })
    }
}

/// Axis-aligned rectangle in physical pixels (Win32 `RECT` equivalent).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct RectI32 {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

impl RectI32 {
    /// Non-negative width in pixels (`right - left` clamped to `>= 0`).
    #[must_use]
    pub fn width(self) -> u32 {
        (i64::from(self.right) - i64::from(self.left)).max(0) as u32
    }

    /// Non-negative height in pixels (`bottom - top` clamped to `>= 0`).
    #[must_use]
    pub fn height(self) -> u32 {
        (i64::from(self.bottom) - i64::from(self.top)).max(0) as u32
    }

    /// Squared Euclidean distance from `(px, py)` to this rectangle (`0` when
    /// the point lies inside or on the boundary).
    #[must_use]
    pub fn squared_distance_to_point(self, px: i32, py: i32) -> u128 {
        let px = i64::from(px);
        let py = i64::from(py);
        let left = i64::from(self.left);
        let right = i64::from(self.right);
        let top = i64::from(self.top);
        let bottom = i64::from(self.bottom);

        let dx = if px < left {
            left - px
        } else if px > right {
            px - right
        } else {
            0
        };
        let dy = if py < top {
            top - py
        } else if py > bottom {
            py - bottom
        } else {
            0
        };

        let dx_u = dx.unsigned_abs() as u128;
        let dy_u = dy.unsigned_abs() as u128;
        dx_u * dx_u + dy_u * dy_u
    }
}

/// Physical monitor bounds, work area (`rcWork`), and effective DPI.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MonitorRect {
    /// Full monitor rectangle (`MONITORINFO.rcMonitor`) in virtual-screen px.
    pub monitor: RectI32,
    /// Usable work area excluding taskbars (`MONITORINFO.rcWork`) in
    /// virtual-screen px.
    pub work: RectI32,
    /// Effective monitor DPI (`>= 96` typically).
    pub dpi: u32,
}

/// Convert physical pixels at `dpi` into rounded DIPs clamped to
/// `MIN_CLIENT_DIP..=MAX_CLIENT_DIP` (`1..=16384`).
#[must_use]
pub fn px_to_dip_clamped(px: u32, dpi: u32) -> u32 {
    let eff_dpi = u64::from(dpi.max(1));
    let rounded = (u64::from(px) * u64::from(STANDARD_DPI) + eff_dpi / 2) / eff_dpi;
    rounded.clamp(u64::from(MIN_CLIENT_DIP), u64::from(MAX_CLIENT_DIP)) as u32
}

/// Convert DIPs into rounded physical pixels at `dpi`.
#[must_use]
pub fn dip_to_px_rounded(dip: u32, dpi: u32) -> u32 {
    let eff_dpi = u64::from(dpi.max(1));
    let rounded =
        (u64::from(dip) * eff_dpi + u64::from(STANDARD_DPI) / 2) / u64::from(STANDARD_DPI);
    rounded.min(u64::from(u32::MAX)) as u32
}

fn add_i32_clamped(a: i32, delta: i64) -> i32 {
    (i64::from(a) + delta).clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32
}

/// Convert a Win32 `WINDOWPLACEMENT.rcNormalPosition` rectangle (which is in
/// **workspace coordinates** relative to `rcWork` origin) into virtual-screen
/// physical coordinates.
///
/// Accounts for top-docked or left-docked taskbars where
/// `rcWork.left != rcMonitor.left` or `rcWork.top != rcMonitor.top`.
#[must_use]
pub fn workspace_rect_to_virtual_screen(workspace_rect: RectI32, monitor: &MonitorRect) -> RectI32 {
    let dx = i64::from(monitor.work.left) - i64::from(monitor.monitor.left);
    let dy = i64::from(monitor.work.top) - i64::from(monitor.monitor.top);
    RectI32 {
        left: add_i32_clamped(workspace_rect.left, dx),
        top: add_i32_clamped(workspace_rect.top, dy),
        right: add_i32_clamped(workspace_rect.right, dx),
        bottom: add_i32_clamped(workspace_rect.bottom, dy),
    }
}

/// Inverse of [`workspace_rect_to_virtual_screen`]: convert a virtual-screen
/// rectangle into Win32 `WINDOWPLACEMENT.rcNormalPosition` workspace
/// coordinates.
#[must_use]
pub fn virtual_screen_rect_to_workspace(screen_rect: RectI32, monitor: &MonitorRect) -> RectI32 {
    let dx = i64::from(monitor.work.left) - i64::from(monitor.monitor.left);
    let dy = i64::from(monitor.work.top) - i64::from(monitor.monitor.top);
    RectI32 {
        left: add_i32_clamped(screen_rect.left, -dx),
        top: add_i32_clamped(screen_rect.top, -dy),
        right: add_i32_clamped(screen_rect.right, -dx),
        bottom: add_i32_clamped(screen_rect.bottom, -dy),
    }
}

/// Derive a [`WindowPlacement`] from a Win32 `WINDOWPLACEMENT.rcNormalPosition`
/// workspace rectangle, target [`MonitorRect`], non-client frame delta (from
/// `AdjustWindowRectExForDpi`), and current [`WindowMode`].
#[must_use]
pub fn placement_from_workspace_rect(
    workspace_rect: RectI32,
    monitor: &MonitorRect,
    nc_frame_width_px: u32,
    nc_frame_height_px: u32,
    mode: WindowMode,
) -> WindowPlacement {
    let screen = workspace_rect_to_virtual_screen(workspace_rect, monitor);
    let client_w_px = screen.width().saturating_sub(nc_frame_width_px);
    let client_h_px = screen.height().saturating_sub(nc_frame_height_px);
    let dpi = monitor.dpi.max(STANDARD_DPI);

    WindowPlacement {
        x: screen.left,
        y: screen.top,
        width: px_to_dip_clamped(client_w_px, dpi),
        height: px_to_dip_clamped(client_h_px, dpi),
        mode,
        dpi,
    }
}

/// Clamp `desired` outer window rectangle into `work_area`, matching
/// `host/src/surfaces.rs::clamp_window_rect_to_work_area`:
/// - Width and height never exceed `work_area`'s dimensions.
/// - Top-left is clamped to `[work.left, work.right - width]` and
///   `[work.top, work.bottom - height]` so the title bar stays reachable.
#[must_use]
pub fn clamp_rect_to_work_area(desired: RectI32, work_area: RectI32) -> RectI32 {
    let work_left = i64::from(work_area.left);
    let work_top = i64::from(work_area.top);
    let work_right = i64::from(work_area.right);
    let work_bottom = i64::from(work_area.bottom);
    let work_w = (work_right - work_left).max(0);
    let work_h = (work_bottom - work_top).max(0);

    let desired_w = (i64::from(desired.right) - i64::from(desired.left)).max(0);
    let desired_h = (i64::from(desired.bottom) - i64::from(desired.top)).max(0);

    let width = desired_w.min(work_w);
    let height = desired_h.min(work_h);

    let left = i64::from(desired.left).clamp(work_left, work_right - width);
    let top = i64::from(desired.top).clamp(work_top, work_bottom - height);

    RectI32 {
        left: left as i32,
        top: top as i32,
        right: (left + width) as i32,
        bottom: (top + height) as i32,
    }
}

/// Select the monitor nearest to virtual-screen `point`, mirroring Win32
/// `MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)`.
#[must_use]
pub fn select_nearest_monitor(point: (i32, i32), monitors: &[MonitorRect]) -> Option<&MonitorRect> {
    monitors
        .iter()
        .min_by_key(|m| m.monitor.squared_distance_to_point(point.0, point.1))
}

/// Clamp a persisted startup [`WindowPlacement`] onto the nearest connected
/// monitor's work area (`MONITOR_DEFAULTTONEAREST` semantics), recomputing
/// pixel dimensions at the target monitor's effective DPI for mixed-DPI
/// accuracy.
///
/// Returns `(clamped_outer_rect_px, adjusted_placement)` or `None` if
/// `monitors` is empty.
#[must_use]
pub fn clamp_restored_placement(
    saved: WindowPlacement,
    nc_frame_width_px: u32,
    nc_frame_height_px: u32,
    monitors: &[MonitorRect],
) -> Option<(RectI32, WindowPlacement)> {
    let target_monitor = select_nearest_monitor((saved.x, saved.y), monitors)?;
    let target_dpi = target_monitor.dpi.max(STANDARD_DPI);

    let clamped_w_dip = saved.width.clamp(MIN_CLIENT_DIP, MAX_CLIENT_DIP);
    let clamped_h_dip = saved.height.clamp(MIN_CLIENT_DIP, MAX_CLIENT_DIP);

    let outer_w_px = dip_to_px_rounded(clamped_w_dip, target_dpi).saturating_add(nc_frame_width_px);
    let outer_h_px =
        dip_to_px_rounded(clamped_h_dip, target_dpi).saturating_add(nc_frame_height_px);

    let desired_rect = RectI32 {
        left: saved.x,
        top: saved.y,
        right: add_i32_clamped(saved.x, i64::from(outer_w_px)),
        bottom: add_i32_clamped(saved.y, i64::from(outer_h_px)),
    };

    let clamped_rect = clamp_rect_to_work_area(desired_rect, target_monitor.work);
    let effective_client_w = clamped_rect.width().saturating_sub(nc_frame_width_px);
    let effective_client_h = clamped_rect.height().saturating_sub(nc_frame_height_px);

    let adjusted = WindowPlacement {
        x: clamped_rect.left,
        y: clamped_rect.top,
        width: px_to_dip_clamped(effective_client_w, target_dpi),
        height: px_to_dip_clamped(effective_client_h, target_dpi),
        mode: saved.mode,
        dpi: target_dpi,
    };

    Some((clamped_rect, adjusted))
}

/// Side effects requested by [`PlacementTracker`] for the window shell.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlacementEvent {
    /// Emit a `"window-placement"` event to Roc with this settled placement.
    Emit(WindowPlacement),
    /// Arm or reset the Win32 debounce timer (`PLACEMENT_DEBOUNCE_TIMER_ID`)
    /// to fire after `delay_ms` milliseconds.
    ScheduleTimer { delay_ms: u64 },
    /// Cancel any pending debounce timer.
    CancelTimer,
}

/// Pure debouncing and deduplication state machine for `on_placement_change`.
#[derive(Clone, Debug)]
pub struct PlacementTracker {
    debounce_ms: u64,
    exit_size_move_debounce_ms: u64,
    settled: bool,
    in_size_move: bool,
    last_emitted: Option<WindowPlacement>,
    latest: Option<WindowPlacement>,
    cached_normal: Option<(i32, i32, u32, u32)>,
    timer_armed: bool,
    deadline_ms: Option<u64>,
}

impl Default for PlacementTracker {
    fn default() -> Self {
        Self::new()
    }
}

impl PlacementTracker {
    /// Create a tracker with Proposal 05's default timing (250 ms regular
    /// debounce, 100 ms coalesce after `WM_EXITSIZEMOVE`).
    #[must_use]
    pub const fn new() -> Self {
        Self::with_debounce(DEFAULT_DEBOUNCE_MS, EXIT_SIZE_MOVE_DEBOUNCE_MS)
    }

    /// Create a tracker with custom debounce durations in milliseconds.
    #[must_use]
    pub const fn with_debounce(debounce_ms: u64, exit_size_move_debounce_ms: u64) -> Self {
        Self {
            debounce_ms,
            exit_size_move_debounce_ms,
            settled: false,
            in_size_move: false,
            last_emitted: None,
            latest: None,
            cached_normal: None,
            timer_armed: false,
            deadline_ms: None,
        }
    }

    /// Whether startup placement has settled.
    #[must_use]
    pub const fn is_settled(&self) -> bool {
        self.settled
    }

    /// Whether the user is currently in an interactive `WM_ENTERSIZEMOVE`
    /// move/resize modal loop.
    #[must_use]
    pub const fn in_size_move(&self) -> bool {
        self.in_size_move
    }

    /// Whether a debounce timer is currently armed.
    #[must_use]
    pub const fn is_timer_armed(&self) -> bool {
        self.timer_armed
    }

    /// Virtual-clock deadline of the currently armed timer, if any.
    #[must_use]
    pub const fn deadline_ms(&self) -> Option<u64> {
        self.deadline_ms
    }

    /// Whether `latest` differs from `last_emitted`.
    #[must_use]
    pub fn is_dirty(&self) -> bool {
        self.settled && self.latest.is_some() && self.latest != self.last_emitted
    }

    /// Last placement emitted (or seeded at startup).
    #[must_use]
    pub const fn last_emitted(&self) -> Option<WindowPlacement> {
        self.last_emitted
    }

    /// Most recently observed placement.
    #[must_use]
    pub const fn latest(&self) -> Option<WindowPlacement> {
        self.latest
    }

    /// Cached `(x, y, width_dip, height_dip)` from the most recent `Normal`
    /// state, reusable when the window transitions to `Maximized`, `Minimized`,
    /// or `Fullscreen`.
    #[must_use]
    pub const fn cached_normal(&self) -> Option<(i32, i32, u32, u32)> {
        self.cached_normal
    }

    /// Mark initial window placement settled, seeding `last_emitted` so
    /// opening a window does not emit a redundant initial change event.
    pub fn mark_settled(&mut self, initial: WindowPlacement) {
        self.settled = true;
        self.last_emitted = Some(initial);
        self.latest = Some(initial);
        if initial.mode == WindowMode::Normal {
            self.cached_normal = Some((initial.x, initial.y, initial.width, initial.height));
        }
        self.timer_armed = false;
        self.deadline_ms = None;
    }

    /// Handle `WM_ENTERSIZEMOVE`: suppress emission until `WM_EXITSIZEMOVE`
    /// and cancel any active debounce timer.
    pub fn on_enter_size_move(&mut self) -> Vec<PlacementEvent> {
        self.in_size_move = true;
        if self.timer_armed {
            self.timer_armed = false;
            self.deadline_ms = None;
            vec![PlacementEvent::CancelTimer]
        } else {
            Vec::new()
        }
    }

    /// Handle `WM_MOVE`, `WM_SIZE`, or `WM_DPICHANGED` at timestamp `now_ms`.
    pub fn on_update(&mut self, placement: WindowPlacement, now_ms: u64) -> Vec<PlacementEvent> {
        if placement.mode == WindowMode::Normal {
            self.cached_normal =
                Some((placement.x, placement.y, placement.width, placement.height));
        }
        self.latest = Some(placement);

        if !self.settled || self.in_size_move {
            return Vec::new();
        }

        if self.latest == self.last_emitted {
            if self.timer_armed {
                self.timer_armed = false;
                self.deadline_ms = None;
                return vec![PlacementEvent::CancelTimer];
            }
            return Vec::new();
        }

        if self.debounce_ms == 0 {
            self.timer_armed = false;
            self.deadline_ms = None;
            self.last_emitted = Some(placement);
            return vec![PlacementEvent::Emit(placement)];
        }

        self.timer_armed = true;
        self.deadline_ms = Some(now_ms.saturating_add(self.debounce_ms));
        vec![PlacementEvent::ScheduleTimer {
            delay_ms: self.debounce_ms,
        }]
    }

    /// Handle `WM_EXITSIZEMOVE` with the final sampled placement at `now_ms`.
    pub fn on_exit_size_move(
        &mut self,
        final_placement: WindowPlacement,
        now_ms: u64,
    ) -> Vec<PlacementEvent> {
        self.in_size_move = false;
        if final_placement.mode == WindowMode::Normal {
            self.cached_normal = Some((
                final_placement.x,
                final_placement.y,
                final_placement.width,
                final_placement.height,
            ));
        }
        self.latest = Some(final_placement);

        if !self.settled || self.latest == self.last_emitted {
            return Vec::new();
        }

        if self.exit_size_move_debounce_ms == 0 {
            self.timer_armed = false;
            self.deadline_ms = None;
            self.last_emitted = Some(final_placement);
            return vec![PlacementEvent::Emit(final_placement)];
        }

        self.timer_armed = true;
        self.deadline_ms = Some(now_ms.saturating_add(self.exit_size_move_debounce_ms));
        vec![PlacementEvent::ScheduleTimer {
            delay_ms: self.exit_size_move_debounce_ms,
        }]
    }

    /// Handle `WM_TIMER` (`PLACEMENT_DEBOUNCE_TIMER_ID`) at timestamp `now_ms`.
    pub fn on_timer(&mut self, now_ms: u64) -> Vec<PlacementEvent> {
        if !self.settled || self.in_size_move || !self.timer_armed {
            return Vec::new();
        }
        if let Some(deadline) = self.deadline_ms
            && now_ms < deadline
        {
            return Vec::new();
        }

        self.timer_armed = false;
        self.deadline_ms = None;

        let Some(latest) = self.latest else {
            return Vec::new();
        };
        if self.last_emitted == Some(latest) {
            return Vec::new();
        }

        self.last_emitted = Some(latest);
        vec![PlacementEvent::Emit(latest)]
    }

    /// Handle `WM_CLOSE`: cancel any armed timer and synchronously flush the
    /// latest dirty placement so a resize right before clicking `×` is never
    /// lost.
    pub fn on_close(&mut self) -> Vec<PlacementEvent> {
        let mut events = Vec::new();
        self.in_size_move = false;
        if self.timer_armed {
            self.timer_armed = false;
            self.deadline_ms = None;
            events.push(PlacementEvent::CancelTimer);
        }
        if self.settled
            && let Some(latest) = self.latest
            && self.last_emitted != Some(latest)
        {
            self.last_emitted = Some(latest);
            events.push(PlacementEvent::Emit(latest));
        }
        events
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn sample_placement(x: i32, y: i32, w: u32, h: u32, mode: WindowMode) -> WindowPlacement {
        WindowPlacement {
            x,
            y,
            width: w,
            height: h,
            mode,
            dpi: 96,
        }
    }

    #[test]
    fn wire_codec_roundtrips_all_modes_and_negative_coords() {
        for mode in [
            WindowMode::Normal,
            WindowMode::Maximized,
            WindowMode::Minimized,
            WindowMode::Fullscreen,
        ] {
            let p = WindowPlacement {
                x: -1200,
                y: -40,
                width: 1024,
                height: 720,
                mode,
                dpi: 144,
            };
            let wire = p.encode_wire();
            assert_eq!(WindowPlacement::decode_wire(&wire), Ok(p));
        }

        assert_eq!(
            WindowPlacement::decode_wire("-1200,80,1024,720,maximized,144"),
            Ok(WindowPlacement {
                x: -1200,
                y: 80,
                width: 1024,
                height: 720,
                mode: WindowMode::Maximized,
                dpi: 144,
            })
        );
        assert_eq!(
            WindowPlacement::decode_wire("1,2,0,100,normal,96"),
            Err(PlacementWireError::DimensionOutOfRange("width"))
        );
        assert_eq!(
            WindowPlacement::decode_wire("1,2,100,100,unknown,96"),
            Err(PlacementWireError::InvalidMode)
        );
        assert_eq!(
            WindowPlacement::decode_wire("1,2,100,100,normal,0"),
            Err(PlacementWireError::InvalidDpi)
        );
        assert_eq!(
            WindowPlacement::decode_wire("1,2,100"),
            Err(PlacementWireError::WrongFieldCount)
        );
    }

    #[test]
    fn tracker_suppresses_startup_and_coalesces_rapid_updates() {
        let mut tracker = PlacementTracker::new();
        let initial = sample_placement(100, 100, 800, 600, WindowMode::Normal);

        // Pre-settled chatter emits nothing
        assert!(tracker.on_update(initial, 0).is_empty());
        assert!(!tracker.is_settled());

        tracker.mark_settled(initial);
        assert!(tracker.is_settled());
        assert!(!tracker.is_dirty());

        // Identical update is a no-op
        assert!(tracker.on_update(initial, 10).is_empty());

        // Rapid updates reset the 250 ms timer without emitting
        let p1 = sample_placement(120, 100, 800, 600, WindowMode::Normal);
        let p2 = sample_placement(140, 100, 820, 600, WindowMode::Normal);
        assert_eq!(
            tracker.on_update(p1, 100),
            vec![PlacementEvent::ScheduleTimer { delay_ms: 250 }]
        );
        assert_eq!(tracker.deadline_ms(), Some(350));

        assert_eq!(
            tracker.on_update(p2, 200),
            vec![PlacementEvent::ScheduleTimer { delay_ms: 250 }]
        );
        assert_eq!(tracker.deadline_ms(), Some(450));

        // Early timer tick does nothing
        assert!(tracker.on_timer(400).is_empty());
        assert!(tracker.is_timer_armed());

        // At deadline -> emits p2 once
        assert_eq!(tracker.on_timer(450), vec![PlacementEvent::Emit(p2)]);
        assert!(!tracker.is_dirty());
        assert!(!tracker.is_timer_armed());

        // Returning to p2 after moving away cancels the armed timer
        let p3 = sample_placement(200, 200, 820, 600, WindowMode::Normal);
        assert_eq!(
            tracker.on_update(p3, 500),
            vec![PlacementEvent::ScheduleTimer { delay_ms: 250 }]
        );
        assert_eq!(
            tracker.on_update(p2, 550),
            vec![PlacementEvent::CancelTimer]
        );
        assert!(!tracker.is_dirty());
    }

    #[test]
    fn tracker_suppresses_during_size_move_and_flushes_on_close() {
        let mut tracker = PlacementTracker::new();
        let initial = sample_placement(100, 100, 800, 600, WindowMode::Normal);
        tracker.mark_settled(initial);

        // Arm a timer first, then enter size/move -> cancels timer
        let p1 = sample_placement(110, 100, 800, 600, WindowMode::Normal);
        let _ = tracker.on_update(p1, 10);
        assert_eq!(
            tracker.on_enter_size_move(),
            vec![PlacementEvent::CancelTimer]
        );
        assert!(tracker.in_size_move());

        // Updates during drag emit nothing
        for step in 0..20 {
            let p = sample_placement(110 + step * 10, 120, 800, 600, WindowMode::Normal);
            assert!(tracker.on_update(p, 20 + step as u64 * 16).is_empty());
        }

        // Exit size/move schedules 100 ms coalesce timer
        let final_p = sample_placement(400, 250, 900, 650, WindowMode::Normal);
        assert_eq!(
            tracker.on_exit_size_move(final_p, 500),
            vec![PlacementEvent::ScheduleTimer { delay_ms: 100 }]
        );
        assert!(!tracker.in_size_move());

        // User hits Close before the 100 ms timer fires -> CancelTimer + Emit!
        assert_eq!(
            tracker.on_close(),
            vec![PlacementEvent::CancelTimer, PlacementEvent::Emit(final_p)]
        );
        assert!(!tracker.is_dirty());

        // Second close emits nothing (deduplicated)
        assert!(tracker.on_close().is_empty());
    }

    #[test]
    fn workspace_to_virtual_screen_handles_left_and_top_taskbars() {
        // Monitor with 48 px top taskbar and 60 px left taskbar
        let monitor = MonitorRect {
            monitor: RectI32 {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1080,
            },
            work: RectI32 {
                left: 60,
                top: 48,
                right: 1920,
                bottom: 1080,
            },
            dpi: 144,
        };
        let ws = RectI32 {
            left: 100,
            top: 80,
            right: 1616,
            bottom: 1120,
        };
        let screen = workspace_rect_to_virtual_screen(ws, &monitor);
        assert_eq!(
            screen,
            RectI32 {
                left: 160,
                top: 128,
                right: 1676,
                bottom: 1168,
            }
        );
        assert_eq!(virtual_screen_rect_to_workspace(screen, &monitor), ws);

        let placement = placement_from_workspace_rect(ws, &monitor, 16, 40, WindowMode::Maximized);
        assert_eq!(placement.x, 160);
        assert_eq!(placement.y, 128);
        // Client width = (1516 - 16) = 1500 px @ 144 DPI -> 1000 DIP
        assert_eq!(placement.width, 1000);
        // Client height = (1040 - 40) = 1000 px @ 144 DPI -> 667 DIP
        assert_eq!(placement.height, 667);
        assert_eq!(placement.mode, WindowMode::Maximized);
        assert_eq!(placement.dpi, 144);
    }

    #[test]
    fn restore_clamps_disconnected_monitor_onto_nearest_work_area() {
        let primary = MonitorRect {
            monitor: RectI32 {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1080,
            },
            work: RectI32 {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1032,
            },
            dpi: 96,
        };
        let secondary_150 = MonitorRect {
            monitor: RectI32 {
                left: 1920,
                top: 0,
                right: 4480,
                bottom: 1440,
            },
            work: RectI32 {
                left: 1920,
                top: 0,
                right: 4480,
                bottom: 1380,
            },
            dpi: 144,
        };

        // Window saved on a now-unplugged left monitor (-1500, 200) -> clamps onto primary!
        let saved_unplugged = WindowPlacement {
            x: -1500,
            y: 200,
            width: 1000,
            height: 700,
            mode: WindowMode::Normal,
            dpi: 96,
        };
        let (rect, adjusted) =
            clamp_restored_placement(saved_unplugged, 16, 39, &[primary]).unwrap();
        assert!(rect.left >= primary.work.left);
        assert!(rect.right <= primary.work.right);
        assert!(rect.top >= primary.work.top);
        assert!(rect.bottom <= primary.work.bottom);
        assert_eq!(adjusted.x, 0);
        assert_eq!(adjusted.y, 200);
        assert_eq!(adjusted.dpi, 96);

        // Window saved on the 150% secondary monitor keeps DIP size at 144 DPI
        let saved_secondary = WindowPlacement {
            x: 2000,
            y: 100,
            width: 800,
            height: 600,
            mode: WindowMode::Normal,
            dpi: 96,
        };
        let (rect2, adjusted2) =
            clamp_restored_placement(saved_secondary, 24, 58, &[primary, secondary_150]).unwrap();
        assert_eq!(adjusted2.dpi, 144);
        assert_eq!(adjusted2.width, 800);
        assert_eq!(adjusted2.height, 600);
        assert_eq!(rect2.left, 2000);
        assert_eq!(rect2.width(), 1200 + 24);
        assert_eq!(rect2.height(), 900 + 58);
    }

    #[test]
    fn restore_shrinks_oversized_window_and_tracks_cached_normal_bounds() {
        let laptop = MonitorRect {
            monitor: RectI32 {
                left: 0,
                top: 0,
                right: 1366,
                bottom: 768,
            },
            work: RectI32 {
                left: 0,
                top: 0,
                right: 1366,
                bottom: 728,
            },
            dpi: 96,
        };
        let saved_4k = WindowPlacement {
            x: 200,
            y: 100,
            width: 3000,
            height: 2000,
            mode: WindowMode::Normal,
            dpi: 96,
        };
        let (rect, adjusted) = clamp_restored_placement(saved_4k, 16, 39, &[laptop]).unwrap();
        assert_eq!(rect, laptop.work);
        assert_eq!(adjusted.x, 0);
        assert_eq!(adjusted.y, 0);
        assert_eq!(adjusted.width, 1366 - 16);
        assert_eq!(adjusted.height, 728 - 39);
        assert!(clamp_restored_placement(saved_4k, 16, 39, &[]).is_none());

        // Cached normal bounds stay preserved when maximizing/minimizing
        let mut tracker = PlacementTracker::with_debounce(0, 0);
        let normal = sample_placement(50, 60, 900, 600, WindowMode::Normal);
        tracker.mark_settled(normal);
        assert_eq!(tracker.cached_normal(), Some((50, 60, 900, 600)));

        let maxed = sample_placement(50, 60, 900, 600, WindowMode::Maximized);
        assert_eq!(
            tracker.on_update(maxed, 10),
            vec![PlacementEvent::Emit(maxed)]
        );
        assert_eq!(tracker.cached_normal(), Some((50, 60, 900, 600)));
    }

    proptest! {
        #[test]
        fn prop_wire_roundtrip(
            x in -100_000i32..=100_000,
            y in -100_000i32..=100_000,
            width in MIN_CLIENT_DIP..=MAX_CLIENT_DIP,
            height in MIN_CLIENT_DIP..=MAX_CLIENT_DIP,
            mode_idx in 0u8..4,
            dpi in 72u32..=480,
        ) {
            let mode = match mode_idx {
                0 => WindowMode::Normal,
                1 => WindowMode::Maximized,
                2 => WindowMode::Minimized,
                _ => WindowMode::Fullscreen,
            };
            let p = WindowPlacement { x, y, width, height, mode, dpi };
            let encoded = p.encode_wire();
            prop_assert_eq!(WindowPlacement::decode_wire(&encoded), Ok(p));
        }

        #[test]
        fn prop_workspace_virtual_screen_roundtrip(
            left in -10_000i32..=10_000,
            top in -10_000i32..=10_000,
            w in 100i32..=3000,
            h in 100i32..=2000,
            tb_left in 0i32..=120,
            tb_top in 0i32..=120,
        ) {
            let monitor = MonitorRect {
                monitor: RectI32 { left: 0, top: 0, right: 3840, bottom: 2160 },
                work: RectI32 { left: tb_left, top: tb_top, right: 3840, bottom: 2160 },
                dpi: 96,
            };
            let rect = RectI32 { left, top, right: left + w, bottom: top + h };
            let screen = workspace_rect_to_virtual_screen(rect, &monitor);
            let back = virtual_screen_rect_to_workspace(screen, &monitor);
            prop_assert_eq!(back, rect);
        }

        #[test]
        fn prop_clamped_placement_always_inside_selected_work_area(
            x in -10_000i32..=10_000,
            y in -10_000i32..=10_000,
            width in 1u32..=4000,
            height in 1u32..=3000,
            dpi in prop::sample::select(vec![96u32, 120, 144, 192]),
        ) {
            let monitor = MonitorRect {
                monitor: RectI32 { left: 0, top: 0, right: 1920, bottom: 1080 },
                work: RectI32 { left: 0, top: 40, right: 1920, bottom: 1040 },
                dpi,
            };
            let saved = WindowPlacement {
                x,
                y,
                width,
                height,
                mode: WindowMode::Normal,
                dpi: 96,
            };
            let Some((rect, adjusted)) = clamp_restored_placement(saved, 16, 39, &[monitor]) else {
                prop_assert!(false, "expected Some for non-empty monitor list");
                return Ok(());
            };
            prop_assert!(rect.left >= monitor.work.left);
            prop_assert!(rect.top >= monitor.work.top);
            prop_assert!(rect.right <= monitor.work.right);
            prop_assert!(rect.bottom <= monitor.work.bottom);
            prop_assert!(adjusted.width >= MIN_CLIENT_DIP && adjusted.width <= MAX_CLIENT_DIP);
            prop_assert!(adjusted.height >= MIN_CLIENT_DIP && adjusted.height <= MAX_CLIENT_DIP);
        }

        #[test]
        fn prop_tracker_never_emits_duplicates_or_during_drag(
            updates in prop::collection::vec(
                (-500i32..=500, -500i32..=500, 200u32..=1200, 200u32..=900, 0u8..4, 1u64..=400),
                1..=25
            )
        ) {
            let mut tracker = PlacementTracker::new();
            let initial = sample_placement(0, 0, 800, 600, WindowMode::Normal);
            tracker.mark_settled(initial);

            let mut last_seen_emit = initial;
            let mut now = 0u64;

            for (x, y, w, h, action, dt) in updates {
                now = now.saturating_add(dt);
                let p = sample_placement(x, y, w, h, WindowMode::Normal);
                let events = match action {
                    0 => tracker.on_update(p, now),
                    1 => tracker.on_enter_size_move(),
                    2 => tracker.on_exit_size_move(p, now),
                    _ => tracker.on_timer(now),
                };
                for ev in events {
                    if let PlacementEvent::Emit(emitted) = ev {
                        prop_assert!(!tracker.in_size_move());
                        prop_assert_ne!(emitted, last_seen_emit);
                        last_seen_emit = emitted;
                    }
                }
            }

            // On close, if latest != last_seen_emit, close flushes exactly once
            let close_events = tracker.on_close();
            let mut close_emits = 0usize;
            for ev in close_events {
                if let PlacementEvent::Emit(emitted) = ev {
                    prop_assert_ne!(emitted, last_seen_emit);
                    last_seen_emit = emitted;
                    close_emits += 1;
                }
            }
            prop_assert!(close_emits <= 1);
            prop_assert_eq!(tracker.last_emitted(), Some(last_seen_emit));
        }
    }
}
