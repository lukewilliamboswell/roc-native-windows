//! Wire-driven overlay bridge (`OverlayBridge`) connecting `FluentOverlays.roc`
//! `overlay-*` and `tooltip-*` wire attributes to `OverlayStack`
//! (`host/src/scene/overlay.rs`).
//!
//! Responsibilities:
//! - Parse every `overlay-*`, `tooltip-*`, `paint-shadow`, `a11y-name`/`title`,
//!   and `spec-kind="overlay-theme"` carrier attribute from `crate::wire::Tree`.
//! - Reconcile desired open overlays onto live `RocSceneOverlay` popup surfaces
//!   (reusing live surfaces across frames, maintaining parent-child stacking
//!   order for cascading submenus and popups inside dialogs, and closing
//!   overlays that flip to `overlay-open="false"` or disappear from the tree).
//! - Drain `SceneWireEvent`s from every live overlay `SceneHost` and translate
//!   asynchronous `OverlayStack` dismissals (Escape, outside click, deactivation,
//!   `WM_CLOSE`, replacement, parent dismiss) into `"overlay-dismiss"` wire
//!   events routed to the overlay's `WireKey`.
//! - Forward owner window messages (move, resize, deactivate, cancel-mode, DPI
//!   change, Escape, outside clicks, tooltip timer ticks) into `OverlayStack`
//!   and `TooltipController`.

use std::cell::RefCell;
#[cfg(test)]
use std::cell::{Ref, RefMut};
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::time::Instant;

use host_scene::{A11yAnnouncement, A11yRole, NodeId};
use windows::Win32::UI::Accessibility::IRawElementProviderSimple;
use windows_sys::Win32::Foundation::{HWND, LPARAM, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::ClientToScreen;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetKeyState, SetFocus, VK_ESCAPE, VK_SHIFT, VK_TAB,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GetCursorPos, GetWindowRect, KillTimer, SetTimer, WA_INACTIVE, WM_ACTIVATE, WM_ACTIVATEAPP,
    WM_CANCELMODE, WM_DPICHANGED, WM_ENTERSIZEMOVE, WM_EXITSIZEMOVE, WM_KEYDOWN, WM_LBUTTONDOWN,
    WM_MBUTTONDOWN, WM_MOVE, WM_NCLBUTTONDOWN, WM_NCMBUTTONDOWN, WM_NCRBUTTONDOWN,
    WM_NCXBUTTONDOWN, WM_RBUTTONDOWN, WM_SIZE, WM_SYSKEYDOWN, WM_TIMER, WM_XBUTTONDOWN,
};

use crate::Result;
use crate::wire::{Key as WireKey, Kind as WireKind, Node as WireNode, Tree as WireTree};

use super::super::a11y::A11yShell;
use super::super::system_facts::SystemFacts;
use super::super::tokens::SceneTokens;
use super::super::{SceneHost, SceneWireEvent};
#[cfg(test)]
use super::{BackdropEnvironment, OverlayBackdrop, PlacedOverlay, choose_backdrop};
use super::{
    DismissReason, OVERLAY_EVENTS, OverlayEvent, OverlayId, OverlayKind, OverlayPlacement,
    OverlayRect, OverlayRequest, OverlayStack, PlacementMetrics, TooltipController, TooltipTiming,
    TooltipTrigger, TooltipUpdate, is_overlay_window, monitor_work_area, owner_client_screen_rect,
    tooltip_key_keeps_open,
};

/// Owner-window timer ID driving automatic tooltip hover/hide deadlines.
pub(crate) const OVERLAY_TOOLTIP_TIMER_ID: usize = 0x4F56_4C54;

/// Default automatic tooltip initial hover delay in milliseconds.
pub(crate) const DEFAULT_TOOLTIP_DELAY_MS: u64 = 800;

/// Default automatic tooltip warm re-show delay in milliseconds.
pub(crate) const DEFAULT_TOOLTIP_RESHOW_MS: u64 = 600;

/// Backdrop word declared on the wire (`overlay-backdrop`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WireOverlayBackdrop {
    Acrylic,
    Solid,
    Smoke,
}

#[cfg(test)]
impl WireOverlayBackdrop {
    /// Resolve this wire backdrop into the host's concrete `OverlayBackdrop`
    /// under `env`.
    pub(crate) const fn resolve(
        self,
        kind: OverlayKind,
        env: BackdropEnvironment,
    ) -> OverlayBackdrop {
        match self {
            Self::Acrylic => choose_backdrop(kind, env),
            Self::Solid | Self::Smoke => OverlayBackdrop::Opaque,
        }
    }
}

/// Tooltip trigger mode declared on the wire (`tooltip-trigger`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WireTooltipTrigger {
    Automatic,
    Controlled,
}

/// Parsed wire attributes for one `FluentOverlays.roc` overlay root node.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct WireOverlaySpec {
    pub(crate) kind: OverlayKind,
    pub(crate) open: bool,
    pub(crate) placement: OverlayPlacement,
    pub(crate) backdrop: WireOverlayBackdrop,
    pub(crate) dismiss_on_outside: bool,
    pub(crate) modal: bool,
    pub(crate) gap_dip_override: Option<i32>,
    pub(crate) min_w_dip: Option<f32>,
    pub(crate) max_w_dip: Option<f32>,
    #[cfg(test)]
    pub(crate) smoke: Option<[u8; 4]>,
    pub(crate) dark: bool,
    pub(crate) tooltip_trigger: WireTooltipTrigger,
    pub(crate) tooltip_delay_ms: u64,
    pub(crate) tooltip_reshow_ms: u64,
    pub(crate) tooltip_hide_ms: u64,
    pub(crate) title: String,
}

/// Parse `overlay-kind` wire word into `OverlayKind`.
pub(crate) fn parse_overlay_kind(raw: Option<&str>) -> Option<OverlayKind> {
    match raw?.trim() {
        "menu" => Some(OverlayKind::Menu),
        "flyout" => Some(OverlayKind::Flyout),
        "tooltip" => Some(OverlayKind::Tooltip),
        "dialog" => Some(OverlayKind::Dialog),
        _ => None,
    }
}

/// Default placement for an `OverlayKind` when `overlay-placement` is `"auto"`
/// or omitted.
pub(crate) const fn default_placement_for_kind(kind: OverlayKind) -> OverlayPlacement {
    match kind {
        OverlayKind::Menu => OverlayPlacement::BottomStart,
        OverlayKind::Flyout | OverlayKind::Tooltip => OverlayPlacement::Top,
        OverlayKind::Dialog => OverlayPlacement::CenterInOwner,
    }
}

/// Parse `overlay-placement` wire word into `OverlayPlacement`, resolving
/// `"auto"` and unknown values using `default_placement_for_kind(kind)`.
pub(crate) fn parse_overlay_placement(raw: Option<&str>, kind: OverlayKind) -> OverlayPlacement {
    match raw.map(str::trim) {
        Some("top-start") => OverlayPlacement::TopStart,
        Some("top") => OverlayPlacement::Top,
        Some("top-end") => OverlayPlacement::TopEnd,
        Some("bottom-start") => OverlayPlacement::BottomStart,
        Some("bottom") => OverlayPlacement::Bottom,
        Some("bottom-end") => OverlayPlacement::BottomEnd,
        Some("left-start") => OverlayPlacement::LeftStart,
        Some("left") => OverlayPlacement::Left,
        Some("right-start") => OverlayPlacement::RightStart,
        Some("right") => OverlayPlacement::Right,
        Some("cursor") => OverlayPlacement::Cursor,
        Some("center") => OverlayPlacement::CenterInOwner,
        Some("auto") | None | Some(_) => default_placement_for_kind(kind),
    }
}

/// Parse `overlay-backdrop` wire word into `WireOverlayBackdrop`.
pub(crate) fn parse_overlay_backdrop(raw: Option<&str>, kind: OverlayKind) -> WireOverlayBackdrop {
    match raw.map(str::trim) {
        Some("acrylic") => WireOverlayBackdrop::Acrylic,
        Some("solid") => WireOverlayBackdrop::Solid,
        Some("smoke") => WireOverlayBackdrop::Smoke,
        _ => {
            if kind == OverlayKind::Dialog {
                WireOverlayBackdrop::Smoke
            } else {
                WireOverlayBackdrop::Acrylic
            }
        }
    }
}

/// Parse a `#RRGGBBAA` (or `#RRGGBB`) straight-alpha sRGB hex color.
#[cfg(test)]
pub(crate) fn parse_rgba_hex(raw: Option<&str>) -> Option<[u8; 4]> {
    let hex = raw?.trim().strip_prefix('#')?;
    match hex.len() {
        8 => Some([
            u8::from_str_radix(&hex[0..2], 16).ok()?,
            u8::from_str_radix(&hex[2..4], 16).ok()?,
            u8::from_str_radix(&hex[4..6], 16).ok()?,
            u8::from_str_radix(&hex[6..8], 16).ok()?,
        ]),
        6 => Some([
            u8::from_str_radix(&hex[0..2], 16).ok()?,
            u8::from_str_radix(&hex[2..4], 16).ok()?,
            u8::from_str_radix(&hex[4..6], 16).ok()?,
            0xFF,
        ]),
        _ => None,
    }
}

/// Parse a boolean wire attribute (`"true"` / `"1"` vs `"false"` / `"0"`).
fn parse_bool_attr(raw: Option<&str>) -> Option<bool> {
    match raw?.trim() {
        "true" | "1" => Some(true),
        "false" | "0" => Some(false),
        _ => None,
    }
}

fn parse_u64_attr(raw: Option<&str>, default: u64) -> u64 {
    raw.and_then(|s| s.trim().parse::<u64>().ok())
        .unwrap_or(default)
}

fn default_title_for_kind(kind: OverlayKind) -> &'static str {
    match kind {
        OverlayKind::Menu => "Menu",
        OverlayKind::Flyout => "Flyout",
        OverlayKind::Tooltip => "Tooltip",
        OverlayKind::Dialog => "Dialog",
    }
}

/// Find a direct `spec-kind="overlay-theme"` carrier child (stepping through
/// anonymous fragment wrappers if any).
fn find_overlay_theme_carrier(tree: &WireTree, owner: WireKey) -> Option<WireKey> {
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("overlay-theme") => {
                return Some(child_key);
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            _ => {}
        }
    }
    None
}

/// True when `tree.node(key)` declares a recognized `overlay-kind` attribute.
pub(crate) fn is_overlay_node(tree: &WireTree, key: WireKey) -> bool {
    tree.contains(key) && parse_overlay_kind(tree.node(key).attr("overlay-kind")).is_some()
}

/// Parse all `overlay-*`, `tooltip-*`, `paint-shadow`, title, and live
/// `spec-kind="overlay-theme"` carrier attributes from `tree.node(key)`,
/// defaulting `dark` to `false` when no explicit theme attribute is present.
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn parse_overlay_spec(tree: &WireTree, key: WireKey) -> Option<WireOverlaySpec> {
    parse_overlay_spec_with_default(tree, key, false)
}

/// Parse all `overlay-*`, `tooltip-*`, `paint-shadow`, title, and live
/// `spec-kind="overlay-theme"` carrier attributes from `tree.node(key)`,
/// falling back to `default_dark` when no explicit `overlay-theme` carrier or
/// `overlay-dark` / `paint-shadow` attribute is present.
pub(crate) fn parse_overlay_spec_with_default(
    tree: &WireTree,
    key: WireKey,
    default_dark: bool,
) -> Option<WireOverlaySpec> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    let kind = parse_overlay_kind(node.attr("overlay-kind"))?;
    let theme_node = find_overlay_theme_carrier(tree, key).map(|tk| tree.node(tk));

    let open = parse_bool_attr(node.attr("overlay-open")).unwrap_or(false);
    let placement = parse_overlay_placement(node.attr("overlay-placement"), kind);

    let backdrop_raw = theme_node
        .and_then(|t| t.attr("overlay-backdrop"))
        .or_else(|| node.attr("overlay-backdrop"));
    let backdrop = parse_overlay_backdrop(backdrop_raw, kind);

    let dismiss_on_outside = parse_bool_attr(node.attr("overlay-dismiss-on-outside"))
        .unwrap_or(matches!(kind, OverlayKind::Menu | OverlayKind::Flyout));

    let modal = parse_bool_attr(node.attr("overlay-modal"))
        .or_else(|| parse_bool_attr(node.attr("a11y-modal")))
        .unwrap_or(kind == OverlayKind::Dialog);

    let gap_dip_override = node
        .attr("overlay-gap-dip")
        .and_then(|s| s.trim().parse::<i32>().ok())
        .map(|gap| gap.clamp(0, 64));
    let min_w_dip = parse_px_attr(node.attr("overlay-min-w"));
    let max_w_dip = parse_px_attr(node.attr("overlay-max-w"));

    #[cfg(test)]
    let smoke = {
        let smoke_raw = theme_node
            .and_then(|t| t.attr("overlay-smoke"))
            .or_else(|| node.attr("overlay-smoke"));
        parse_rgba_hex(smoke_raw)
    };

    let dark = theme_node
        .and_then(|t| parse_bool_attr(t.attr("overlay-dark")))
        .or_else(|| parse_bool_attr(node.attr("overlay-dark")))
        .or_else(|| {
            theme_node
                .and_then(|t| t.attr("paint-shadow"))
                .or_else(|| node.attr("paint-shadow"))
                .map(|shadow| shadow.trim().ends_with("-dark"))
        })
        .unwrap_or(default_dark);

    let tooltip_trigger = match node.attr("tooltip-trigger").map(str::trim) {
        Some("controlled") => WireTooltipTrigger::Controlled,
        _ => WireTooltipTrigger::Automatic,
    };
    let tooltip_delay_ms = parse_u64_attr(node.attr("tooltip-delay-ms"), DEFAULT_TOOLTIP_DELAY_MS);
    let tooltip_reshow_ms =
        parse_u64_attr(node.attr("tooltip-reshow-ms"), DEFAULT_TOOLTIP_RESHOW_MS);
    let tooltip_hide_ms = parse_u64_attr(node.attr("tooltip-hide-ms"), 0);

    let title = node
        .attr("a11y-name")
        .filter(|s| !s.is_empty())
        .or_else(|| node.attr("title").filter(|s| !s.is_empty()))
        .or_else(|| node.attr("dialog-title").filter(|s| !s.is_empty()))
        .unwrap_or_else(|| default_title_for_kind(kind))
        .to_owned();

    Some(WireOverlaySpec {
        kind,
        open,
        placement,
        backdrop,
        dismiss_on_outside,
        modal,
        gap_dip_override,
        min_w_dip,
        max_w_dip,
        #[cfg(test)]
        smoke,
        dark,
        tooltip_trigger,
        tooltip_delay_ms,
        tooltip_reshow_ms,
        tooltip_hide_ms,
        title,
    })
}

/// Convert a `DismissReason` into the wire payload string delivered with
/// `"overlay-dismiss"`.
pub(crate) const fn dismiss_reason_word(reason: DismissReason) -> &'static str {
    match reason {
        DismissReason::Escape => "escape",
        DismissReason::OutsideClick => "outside-click",
        DismissReason::Deactivated => "deactivated",
        DismissReason::KeyPress => "key-press",
        DismissReason::Replaced => "replaced",
        DismissReason::ParentDismissed => "parent-dismissed",
        DismissReason::DpiChanged => "dpi-changed",
        DismissReason::CloseRequest => "close",
        DismissReason::Programmatic => "programmatic",
    }
}

/// Locate the nearest `spec-kind="context-menu"` ancestor of `hit_key` and build
/// the `"overlay-open-request"` wire event targeting its cursor-placed menu
/// child, if present.
pub(crate) fn context_menu_open_event(tree: &WireTree, hit_key: WireKey) -> Option<SceneWireEvent> {
    let mut cur = Some(hit_key);
    while let Some(key) = cur {
        if !tree.contains(key) {
            return None;
        }
        let node = tree.node(key);
        if node.attr("spec-kind") == Some("context-menu") {
            let mut stack: Vec<WireKey> = node.children.iter().rev().copied().collect();
            while let Some(child_key) = stack.pop() {
                if !tree.contains(child_key) {
                    continue;
                }
                let child = tree.node(child_key);
                if child.attr("overlay-kind") == Some("menu")
                    && child.attr("overlay-placement") == Some("cursor")
                {
                    return Some(SceneWireEvent {
                        node: child_key,
                        event: "overlay-open-request",
                        payload: String::new(),
                    });
                }
                if let WireKind::Element(tag) = &child.kind
                    && tag.is_empty()
                {
                    stack.extend(child.children.iter().rev().copied());
                }
            }
            return None;
        }
        cur = tree.parent(key);
    }
    None
}

// -----------------------------------------------------------------------------
// Measurement & placement helpers
// -----------------------------------------------------------------------------

fn parse_px_attr(raw: Option<&str>) -> Option<f32> {
    let s = raw?.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("auto") || s.ends_with('%') {
        return None;
    }
    let num = s.strip_suffix("px").unwrap_or(s).trim();
    num.parse::<f32>()
        .ok()
        .filter(|v| v.is_finite() && *v > 0.0)
}

fn default_measure_bounds(kind: OverlayKind) -> (f32, f32) {
    match kind {
        OverlayKind::Menu => (480.0, 720.0),
        OverlayKind::Flyout => (456.0, 758.0),
        OverlayKind::Tooltip => (320.0, 200.0),
        OverlayKind::Dialog => (548.0, 756.0),
    }
}

/// Normalize an overlay root node inside its dedicated `RocSceneOverlay`
/// `SceneHost` before intrinsic measurement.
///
/// `FluentOverlays.roc` attaches in-scene fallback `layout-pos="absolute"` and
/// `layout-inset` offsets (`top: 100%` for `BottomStart`/`Bottom`,
/// `bottom: 100%` for `Top`, `left: 100%` for `RightStart`) relative to an
/// anchor parent. Once lifted into its own popup HWND positioned by
/// `OverlayStack`, those fallback insets would push the entire overlay subtree
/// completely outside the popup's `(0, 0)..(W, H)` client viewport.
///
/// Keeping `layout-pos="absolute"` anchored at `(0, 0)` with the wire node's
/// original `layout-w`/`layout-h` (default `"auto"`) preserves shrink-to-fit
/// intrinsic width/height measurement across menus, flyouts, tooltips, and
/// dialogs, including on repeated reuse syncs.
fn prepare_overlay_root_for_measure(host: &mut SceneHost, wire_node: &WireNode, key: WireKey) {
    let root_id = NodeId(key as u64);
    let scene = host.scene_mut();
    scene.set_attr(root_id, "layout-pos", "absolute");
    scene.set_attr(root_id, "layout-inset", "0,,,0");
    scene.set_attr(
        root_id,
        "layout-w",
        wire_node.attr("layout-w").unwrap_or("auto"),
    );
    scene.set_attr(
        root_id,
        "layout-h",
        wire_node.attr("layout-h").unwrap_or("auto"),
    );
}

/// Pin an overlay root node to `(0, 0)` filling 100% of its placed
/// `RocSceneOverlay` client viewport so backgrounds and borders align
/// edge-to-edge even when clamped to `min_size` or monitor work-area bounds.
fn pin_overlay_root_to_viewport(host: &mut SceneHost, key: WireKey) {
    let root_id = NodeId(key as u64);
    let scene = host.scene_mut();
    scene.set_attr(root_id, "layout-pos", "relative");
    scene.set_attr(root_id, "layout-inset", "");
    scene.set_attr(root_id, "layout-w", "100%");
    scene.set_attr(root_id, "layout-h", "100%");
}

fn owner_client_dip(owner: HWND, scale: f32) -> Option<(f32, f32)> {
    let rect = owner_client_screen_rect(owner)?;
    let safe_scale = scale.max(0.25);
    Some((
        rect.width() as f32 / safe_scale,
        rect.height() as f32 / safe_scale,
    ))
}

fn work_area_dip(anchor: OverlayRect, metrics: PlacementMetrics, scale: f32) -> Option<(f32, f32)> {
    let work = monitor_work_area(anchor).ok()?;
    let safe_scale = scale.max(0.25);
    let margin = (metrics.margin_dip.max(0) * 2) as f32;
    let w = (work.width() as f32 / safe_scale - margin).max(1.0);
    let h = (work.height() as f32 / safe_scale - margin).max(1.0);
    Some((w, h))
}

fn measure_overlay_dip(
    host: &mut SceneHost,
    node: &WireNode,
    spec: &WireOverlaySpec,
    metrics: PlacementMetrics,
    owner_client: Option<(f32, f32)>,
    work_area: Option<(f32, f32)>,
) -> (f32, f32) {
    let (default_w, default_h) = default_measure_bounds(spec.kind);
    let max_w = spec
        .max_w_dip
        .or_else(|| parse_px_attr(node.attr("layout-max-w")));
    let max_h = parse_px_attr(node.attr("layout-max-h"));
    let dialog_clamp = if spec.kind == OverlayKind::Dialog {
        owner_client.map(|(cw, ch)| ((cw - 24.0).max(1.0), (ch - 24.0).max(1.0)))
    } else {
        None
    };

    // Unconstrained flyouts (such as wide multi-pane pickers like DateRangePicker)
    // measure up to the monitor work area width/height instead of clipping at
    // 456 DIP; flyouts that declare explicit `layout-max-w` / `overlay-max-w`
    // still honor their declared cap.
    let (fallback_w, fallback_h) = if spec.kind == OverlayKind::Flyout {
        work_area.unwrap_or((960.0, default_h))
    } else {
        (default_w, default_h)
    };

    let mut avail_w = parse_px_attr(node.attr("layout-w"))
        .or(max_w)
        .unwrap_or(fallback_w);
    let mut avail_h = parse_px_attr(node.attr("layout-h"))
        .or(max_h)
        .unwrap_or(fallback_h);
    if let Some((cw, ch)) = dialog_clamp {
        avail_w = avail_w.min(cw);
        avail_h = avail_h.min(ch);
    }

    let (measured_w, measured_h) = host.measure_preferred_dip(avail_w, avail_h);
    let mut min_w = spec
        .min_w_dip
        .or_else(|| parse_px_attr(node.attr("layout-min-w")))
        .unwrap_or(metrics.min_size_dip.0 as f32)
        .max(1.0);
    let mut min_h = parse_px_attr(node.attr("layout-min-h"))
        .unwrap_or(metrics.min_size_dip.1 as f32)
        .max(1.0);
    if let Some((cw, ch)) = dialog_clamp {
        min_w = min_w.min(cw);
        min_h = min_h.min(ch);
    }
    let mut w = measured_w.max(min_w);
    let mut h = measured_h.max(min_h);
    if let Some(limit) = max_w {
        w = w.min(limit.max(min_w));
    }
    if let Some(limit) = max_h {
        h = h.min(limit.max(min_h));
    }
    if let Some((cw, ch)) = dialog_clamp {
        w = w.min(cw);
        h = h.min(ch);
    }
    (w.max(1.0), h.max(1.0))
}

fn placement_metrics_for(
    spec: &WireOverlaySpec,
    has_parent_overlay: bool,
    dpi: u32,
    tooltip_trigger: TooltipTrigger,
) -> PlacementMetrics {
    let mut metrics = match spec.kind {
        OverlayKind::Menu if has_parent_overlay => PlacementMetrics::submenu(dpi),
        OverlayKind::Menu if spec.placement == OverlayPlacement::Cursor => {
            PlacementMetrics::context_menu(dpi)
        }
        OverlayKind::Menu => PlacementMetrics::menu(dpi),
        OverlayKind::Flyout => PlacementMetrics::flyout(dpi),
        OverlayKind::Tooltip => PlacementMetrics::tooltip(dpi, tooltip_trigger),
        OverlayKind::Dialog => PlacementMetrics::dialog(dpi),
    };
    if let Some(gap) = spec.gap_dip_override {
        metrics.gap_dip = gap;
    }
    metrics
}

fn owner_window_rect(owner: HWND) -> Option<OverlayRect> {
    if owner.is_null() {
        return None;
    }
    let mut rect = RECT::default();
    // SAFETY: `GetWindowRect` validates the HWND and writes to our local `RECT`.
    if unsafe { GetWindowRect(owner, &mut rect) } != 0 {
        let overlay = OverlayRect::from(rect);
        if !overlay.is_empty() {
            return Some(overlay);
        }
    }
    None
}

fn cursor_screen_point() -> OverlayRect {
    let mut pt = POINT::default();
    // SAFETY: `GetCursorPos` writes the cursor position into our local `POINT`.
    if unsafe { GetCursorPos(&mut pt) } != 0 {
        OverlayRect::point(pt.x, pt.y)
    } else {
        OverlayRect::point(100, 100)
    }
}

fn resolve_anchor_rect(
    owner_hwnd: HWND,
    stack: &OverlayStack,
    parent_id: Option<OverlayId>,
    spec: &WireOverlaySpec,
    explicit_anchor: Option<OverlayRect>,
) -> OverlayRect {
    if let Some(rect) = explicit_anchor {
        return rect;
    }
    match spec.placement {
        OverlayPlacement::Cursor => cursor_screen_point(),
        OverlayPlacement::CenterInOwner => {
            owner_window_rect(owner_hwnd).unwrap_or_else(|| OverlayRect::new(0, 0, 800, 600))
        }
        _ => parent_id
            .and_then(|pid| stack.placed(pid).map(|placed| placed.rect))
            .or_else(|| owner_window_rect(owner_hwnd))
            .unwrap_or_else(|| OverlayRect::point(100, 100)),
    }
}

fn find_parent_overlay_key(
    tree: &WireTree,
    key: WireKey,
    open_set: &HashSet<WireKey>,
) -> Option<WireKey> {
    let mut cur = tree.parent(key);
    while let Some(ancestor) = cur {
        if open_set.contains(&ancestor) {
            return Some(ancestor);
        }
        cur = tree.parent(ancestor);
    }
    None
}

fn overlay_ancestor_depth(tree: &WireTree, key: WireKey, open_set: &HashSet<WireKey>) -> usize {
    let mut depth = 0;
    let mut cur = tree.parent(key);
    while let Some(ancestor) = cur {
        if open_set.contains(&ancestor) {
            depth += 1;
        }
        cur = tree.parent(ancestor);
    }
    depth
}

fn find_anchor_wire_key(tree: &WireTree, key: WireKey) -> Option<WireKey> {
    if !tree.contains(key) {
        return None;
    }
    if is_overlay_node(tree, key) {
        let mut cur = tree.parent(key);
        while let Some(p) = cur {
            if !tree.contains(p) {
                return None;
            }
            if matches!(&tree.node(p).kind, WireKind::Element(tag) if !tag.is_empty()) {
                return Some(p);
            }
            cur = tree.parent(p);
        }
        None
    } else {
        Some(key)
    }
}

fn find_autofocus_wire_key(tree: &WireTree, root_key: WireKey) -> Option<WireKey> {
    let mut stack = vec![root_key];
    while let Some(k) = stack.pop() {
        if !tree.contains(k) {
            continue;
        }
        if k != root_key && is_overlay_node(tree, k) {
            continue;
        }
        let node = tree.node(k);
        if parse_bool_attr(node.attr("autofocus")) == Some(true) {
            return Some(k);
        }
        for &child in node.children.iter().rev() {
            stack.push(child);
        }
    }
    None
}

fn find_window_default_wire_key(tree: &WireTree, root_key: WireKey) -> Option<WireKey> {
    let mut stack = vec![root_key];
    while let Some(k) = stack.pop() {
        if !tree.contains(k) {
            continue;
        }
        if k != root_key && is_overlay_node(tree, k) {
            continue;
        }
        let node = tree.node(k);
        if parse_bool_attr(node.attr("window-default")) == Some(true) {
            return Some(k);
        }
        for &child in node.children.iter().rev() {
            stack.push(child);
        }
    }
    None
}

fn has_ancestor_spec_kind(
    tree: &WireTree,
    mut key: WireKey,
    stop: WireKey,
    spec_kind: &str,
) -> bool {
    loop {
        if !tree.contains(key) {
            return false;
        }
        if tree.node(key).attr("spec-kind") == Some(spec_kind) {
            return true;
        }
        if key == stop {
            return false;
        }
        let Some(parent) = tree.parent(key) else {
            return false;
        };
        key = parent;
    }
}

fn focus_initial_overlay_node(
    host: &mut SceneHost,
    tree: &WireTree,
    root_key: WireKey,
    kind: OverlayKind,
) {
    if let Some(af_key) = find_autofocus_wire_key(tree, root_key) {
        let _ = host.focus_node_or_first(NodeId(af_key as u64));
        if host.scene().focused().is_some() {
            return;
        }
    }
    if kind == OverlayKind::Menu {
        let order = host.scene().focusable_order();
        // Focus the first enabled `MenuItem` inside the menu rather than the
        // outer `hosted_menu_panel` wrapper.
        if let Some(&menu_item) = order.iter().find(|&&id| {
            host.scene().node(id).is_some_and(|node| {
                !node.is_effectively_disabled() && node.a11y.role == Some(A11yRole::MenuItem)
            })
        }) {
            let _ = host.focus_node_or_first(menu_item);
            if host.scene().focused().is_some() {
                return;
            }
        }
    }
    if kind == OverlayKind::Dialog {
        let order = host.scene().focusable_order();
        // Focus the first focusable node inside the dialog body (skipping the
        // header close icon and footer), else `window-default`, else the first
        // eligible control.
        if let Some(&body_node) = order.iter().find(|&&id| {
            let k = id.0 as WireKey;
            tree.contains(k)
                && !has_ancestor_spec_kind(tree, k, root_key, "dialog-footer")
                && !has_ancestor_spec_kind(tree, k, root_key, "dialog-close")
        }) {
            let _ = host.focus_node_or_first(body_node);
            if host.scene().focused().is_some() {
                return;
            }
        }
        if let Some(def_key) = find_window_default_wire_key(tree, root_key) {
            let _ = host.focus_node_or_first(NodeId(def_key as u64));
            if host.scene().focused().is_some() {
                return;
            }
        }
    }
    let _ = host.focus_first_eligible();
}

fn lparam_point(lparam: LPARAM) -> POINT {
    POINT {
        x: i32::from((lparam as u32 & 0xFFFF) as i16),
        y: i32::from(((lparam as u32 >> 16) & 0xFFFF) as i16),
    }
}

// -----------------------------------------------------------------------------
// OverlayBridge
// -----------------------------------------------------------------------------

struct ActiveOverlay {
    id: OverlayId,
    parent_wire_key: Option<WireKey>,
    spec: WireOverlaySpec,
    host: Rc<RefCell<SceneHost>>,
}

/// Wire-driven bridge managing all live `RocSceneOverlay` popup surfaces for
/// one owner HWND.
pub(crate) struct OverlayBridge {
    owner_hwnd: HWND,
    stack: OverlayStack,
    active: HashMap<WireKey, ActiveOverlay>,
    id_to_key: HashMap<OverlayId, WireKey>,
    pending_events: Vec<SceneWireEvent>,
    tooltip_controller: TooltipController<WireKey>,
    tooltip_trigger: TooltipTrigger,
    auto_tooltip_open: Option<WireKey>,
    tooltip_timer_armed: bool,
    /// Registered plain `tooltip` wire attributes keyed by control `WireKey`.
    attr_tooltips: HashMap<WireKey, String>,
    /// Current surface dark theme state for plain attribute tooltips.
    dark: bool,
    /// Host-owned semantic Fluent 2 tokens propagated to every overlay `SceneHost`.
    tokens: SceneTokens,
    start_instant: Instant,
    allow_dcomp: bool,
}

impl OverlayBridge {
    /// Construct a new `OverlayBridge` bound to `owner_hwnd`.
    pub(crate) fn new(owner_hwnd: HWND) -> Self {
        Self {
            owner_hwnd,
            stack: OverlayStack::new(owner_hwnd),
            active: HashMap::new(),
            id_to_key: HashMap::new(),
            pending_events: Vec::new(),
            tooltip_controller: TooltipController::new(TooltipTiming::default()),
            tooltip_trigger: TooltipTrigger::Pointer,
            auto_tooltip_open: None,
            tooltip_timer_armed: false,
            attr_tooltips: HashMap::new(),
            dark: false,
            tokens: SceneTokens::default_light(),
            start_instant: Instant::now(),
            allow_dcomp: true,
        }
    }

    /// Borrow the active semantic token table used by overlay surfaces.
    #[allow(dead_code)]
    pub(crate) fn tokens(&self) -> &SceneTokens {
        &self.tokens
    }

    /// Update the surface's dark-theme flag used by attribute-backed tooltips
    /// and overlays without an explicit `overlay-theme` carrier.
    pub(crate) fn set_dark(&mut self, dark: bool) {
        self.dark = dark;
        if self.tokens.dark != dark && !self.tokens.high_contrast {
            let next = SceneTokens::derive(
                dark,
                self.tokens.accent_input,
                self.tokens.reduced_motion,
                Some(&self.tokens.ui_font),
                self.tokens.contrast_palette,
            );
            self.set_tokens(next);
        }
    }

    /// Update `OverlayBridge` and all currently live overlay `SceneHost`s from
    /// a `SystemFacts` snapshot without triggering any Roc turns.
    #[allow(dead_code)]
    pub(crate) fn set_system_facts(&mut self, facts: &SystemFacts) {
        self.set_tokens(SceneTokens::from_system_facts(facts));
    }

    /// Update the semantic token table and propagate it to every currently live
    /// overlay `SceneHost` with zero Roc turns.
    pub(crate) fn set_tokens(&mut self, tokens: SceneTokens) {
        if self.tokens == tokens {
            self.dark = tokens.dark;
            return;
        }
        self.dark = tokens.dark;
        self.tokens = tokens;
        for entry in self.active.values() {
            if let Ok(mut host) = entry.host.try_borrow_mut() {
                host.set_tokens(self.tokens.clone());
                let _ = host.present_if_dirty();
            }
        }
    }

    /// Register, update, or clear a control's plain `tooltip` attribute text.
    pub(crate) fn set_attr_tooltip(&mut self, key: WireKey, text: &str) {
        if text.is_empty() {
            self.remove_attr_tooltip(key);
            return;
        }
        if self.attr_tooltips.get(&key).map(String::as_str) == Some(text) {
            return;
        }
        self.attr_tooltips.insert(key, text.to_owned());
    }

    /// Remove a registered plain `tooltip` attribute and dismiss it if active.
    pub(crate) fn remove_attr_tooltip(&mut self, key: WireKey) {
        if self.attr_tooltips.remove(&key).is_some() && self.auto_tooltip_open == Some(key) {
            let update = self.tooltip_controller.target_removed(key, self.now_ms());
            self.apply_tooltip_update(update);
        }
    }

    /// True if `key` currently has a non-empty plain `tooltip` attribute registered.
    pub(crate) fn has_attr_tooltip(&self, key: WireKey) -> bool {
        self.attr_tooltips.contains_key(&key)
    }

    /// Clear all registered plain `tooltip` attributes.
    pub(crate) fn clear_attr_tooltips(&mut self) {
        self.attr_tooltips.clear();
    }

    /// Inspect registered plain tooltip text for `key` in unit tests.
    #[cfg(test)]
    pub(crate) fn attr_tooltip_text(&self, key: WireKey) -> Option<&str> {
        self.attr_tooltips.get(&key).map(String::as_str)
    }

    /// Number of registered plain attribute tooltips, for unit tests.
    #[cfg(test)]
    pub(crate) fn attr_tooltip_count(&self) -> usize {
        self.attr_tooltips.len()
    }

    /// Enable or disable DirectComposition on newly created overlay surfaces
    /// (falls back to GDI when false).
    #[cfg(test)]
    pub(crate) fn set_allow_dcomp(&mut self, allow_dcomp: bool) {
        self.allow_dcomp = allow_dcomp;
    }

    /// Borrow the underlying `OverlayStack`.
    #[cfg(test)]
    pub(crate) fn stack(&self) -> &OverlayStack {
        &self.stack
    }

    /// Current monotonic milliseconds since this bridge was created.
    fn now_ms(&self) -> u64 {
        self.start_instant.elapsed().as_millis() as u64
    }

    /// Reconcile `overlay_keys` from `tree` onto live `OverlayStack` surfaces.
    ///
    /// - Closes overlays whose `overlay-open` flipped to `"false"`, that were
    ///   removed from `tree`, or whose kind/modality/parent changed.
    /// - Opens overlays where `overlay-open == "true"` (in parent-before-child
    ///   order so nested submenus and popups inside dialogs stack cleanly).
    /// - Reuses already-open surfaces, syncing their wire subtrees, re-measuring,
    ///   and repositioning them relative to `anchor_rect_fn` / cursor / owner.
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        overlay_keys: &[WireKey],
        anchor_rect_fn: impl Fn(WireKey) -> Option<RECT>,
        scale: f32,
    ) -> Result<()> {
        self.harvest_stack_events();

        let dpi = ((scale.max(0.25) * 96.0).round() as u32).max(96);

        // 1. Parse all live overlay specs (preserving deduplicated order).
        let mut seen = HashSet::new();
        let mut parsed: Vec<(WireKey, WireOverlaySpec)> = Vec::new();
        for &key in overlay_keys {
            if !seen.insert(key) {
                continue;
            }
            if let Some(spec) = parse_overlay_spec_with_default(tree, key, self.tokens.dark) {
                parsed.push((key, spec));
            }
        }

        // Update automatic tooltip timing if any automatic tooltip declares custom delays.
        if let Some((_, tip_spec)) = parsed.iter().find(|(_, spec)| {
            spec.kind == OverlayKind::Tooltip
                && spec.tooltip_trigger == WireTooltipTrigger::Automatic
        }) {
            let timing = self.tooltip_controller.timing();
            if timing.pointer_initial_ms != tip_spec.tooltip_delay_ms
                || timing.pointer_reshow_ms != tip_spec.tooltip_reshow_ms
                || timing.hide_delay_ms != tip_spec.tooltip_hide_ms
            {
                let mut next = timing;
                next.pointer_initial_ms = tip_spec.tooltip_delay_ms;
                next.keyboard_initial_ms = tip_spec.tooltip_delay_ms;
                next.pointer_reshow_ms = tip_spec.tooltip_reshow_ms;
                next.keyboard_reshow_ms = tip_spec.tooltip_reshow_ms;
                next.hide_delay_ms = tip_spec.tooltip_hide_ms;
                self.tooltip_controller = TooltipController::new(next);
            }
        }

        // If the tracked automatic tooltip disappeared from both the wire
        // overlay set and registered `tooltip` attributes, cancel it.
        if let Some(auto_key) = self.auto_tooltip_open
            && !parsed.iter().any(|(k, _)| *k == auto_key)
            && !self.attr_tooltips.contains_key(&auto_key)
        {
            let update = self
                .tooltip_controller
                .target_removed(auto_key, self.now_ms());
            self.apply_tooltip_update(update);
        }

        // Check if an attribute-backed plain tooltip should be displayed.
        let synthetic_tooltip: Option<(WireKey, String)> = self
            .auto_tooltip_open
            .filter(|k| !parsed.iter().any(|(pk, _)| pk == k))
            .and_then(|k| self.attr_tooltips.get(&k).map(|text| (k, text.clone())));

        // 2. Determine desired open set.
        let mut desired: Vec<(WireKey, WireOverlaySpec)> = Vec::new();
        for (key, spec) in parsed {
            let should_open = if spec.kind == OverlayKind::Tooltip
                && spec.tooltip_trigger == WireTooltipTrigger::Automatic
            {
                spec.open || self.auto_tooltip_open == Some(key)
            } else {
                spec.open
            };
            if should_open {
                desired.push((key, spec));
            }
        }
        let mut desired_set: HashSet<WireKey> = desired.iter().map(|(k, _)| *k).collect();
        if let Some((tip_key, _)) = &synthetic_tooltip {
            desired_set.insert(*tip_key);
        }

        // 3. Close overlays that are no longer desired open, or whose kind /
        //    modality / parent overlay changed.
        let desired_map: HashMap<WireKey, &WireOverlaySpec> =
            desired.iter().map(|(k, s)| (*k, s)).collect();
        let mut to_close: Vec<(usize, WireKey, OverlayId)> = Vec::new();
        for (&key, active) in &self.active {
            let keep_synthetic = synthetic_tooltip
                .as_ref()
                .is_some_and(|(tip_key, _)| *tip_key == key)
                && active.spec.kind == OverlayKind::Tooltip;
            let keep = keep_synthetic
                || desired_map.get(&key).is_some_and(|spec| {
                    let next_parent = find_parent_overlay_key(tree, key, &desired_set);
                    spec.kind == active.spec.kind
                        && spec.modal == active.spec.modal
                        && spec.dismiss_on_outside == active.spec.dismiss_on_outside
                        && next_parent == active.parent_wire_key
                });
            if !keep {
                let depth = if tree.contains(key) {
                    overlay_ancestor_depth(tree, key, &desired_set)
                } else {
                    usize::MAX
                };
                to_close.push((depth, key, active.id));
            }
        }
        // Close deepest descendants first so parent dismissals do not race children.
        to_close.sort_by_key(|a| std::cmp::Reverse(a.0));
        for (_, key, id) in to_close {
            self.drain_single_host_events(key);
            if self.stack.contains(id) {
                let _ = self.stack.dismiss(id, DismissReason::Programmatic);
            }
            self.active.remove(&key);
            self.id_to_key.remove(&id);
        }
        self.harvest_stack_events();

        // 4. Sort desired open overlays so ancestors always open/update before
        //    nested children (cascading submenus, popups inside dialogs).
        let mut ordered: Vec<(usize, WireKey, WireOverlaySpec)> = desired
            .into_iter()
            .map(|(key, spec)| (overlay_ancestor_depth(tree, key, &desired_set), key, spec))
            .collect();
        ordered.sort_by_key(|(depth, key, _)| (*depth, *key));

        for (_, key, spec) in ordered {
            let parent_wire_key = find_parent_overlay_key(tree, key, &desired_set);
            let parent_id = parent_wire_key.and_then(|pk| {
                self.active
                    .get(&pk)
                    .filter(|a| self.stack.contains(a.id))
                    .map(|a| a.id)
            });
            let explicit_anchor = anchor_rect_fn(key)
                .or_else(|| {
                    let pk = parent_wire_key?;
                    let anchor_wire_key = tree.parent(key)?;
                    let parent_host = self.active.get(&pk)?.host.try_borrow().ok()?;
                    parent_host.node_screen_rect(NodeId(anchor_wire_key as u64))
                })
                .map(OverlayRect::from);
            let anchor = resolve_anchor_rect(
                self.owner_hwnd,
                &self.stack,
                parent_id,
                &spec,
                explicit_anchor,
            );
            let metrics =
                placement_metrics_for(&spec, parent_id.is_some(), dpi, self.tooltip_trigger);
            let wire_node = tree.node(key);

            if let Some(existing_id) = self
                .active
                .get(&key)
                .filter(|a| self.stack.contains(a.id))
                .map(|a| a.id)
            {
                let host_rc = self.active[&key].host.clone();
                let (size_dip, a11y_events, announcements) = {
                    let mut host = host_rc
                        .try_borrow_mut()
                        .map_err(|_| "overlay scene host is busy".to_owned())?;
                    host.set_dpi(dpi);
                    host.set_title(&spec.title);
                    host.set_tokens(self.tokens.clone());
                    let a11y = host.sync_wire_tree(tree, key)?;
                    let anns = host.take_pending_announcements();
                    prepare_overlay_root_for_measure(&mut host, wire_node, key);
                    let owner_client = owner_client_dip(self.owner_hwnd, scale);
                    let work_area = work_area_dip(anchor, metrics, scale);
                    let size = measure_overlay_dip(
                        &mut host,
                        wire_node,
                        &spec,
                        metrics,
                        owner_client,
                        work_area,
                    );
                    pin_overlay_root_to_viewport(&mut host, key);
                    (size, a11y, anns)
                };
                if let Some(events) = a11y_events {
                    events.raise();
                }
                A11yShell::raise_pending_announcements(announcements);
                self.stack
                    .reposition(existing_id, anchor, size_dip, spec.placement, Some(metrics))
                    .map_err(|err| err.to_string())?;
                if let Some(active) = self.active.get_mut(&key) {
                    active.spec = spec;
                    active.parent_wire_key = parent_wire_key;
                }
                continue;
            }

            let pass_through = if parent_id.is_none()
                && spec.dismiss_on_outside
                && matches!(spec.kind, OverlayKind::Menu | OverlayKind::Flyout)
                && matches!(
                    spec.placement,
                    OverlayPlacement::BottomStart
                        | OverlayPlacement::Bottom
                        | OverlayPlacement::Top
                ) {
                explicit_anchor.filter(|rect| !rect.is_empty())
            } else {
                None
            };

            let mut request = OverlayRequest::new(
                spec.kind,
                spec.title.clone(),
                anchor,
                spec.placement,
                default_measure_bounds(spec.kind),
            );
            request.parent = parent_id;
            request.metrics = Some(metrics);
            request.pass_through = pass_through;
            request.focusable = spec.kind != OverlayKind::Tooltip;
            request.allow_dcomp = self.allow_dcomp;
            request.dark = spec.dark;
            request.transient_backdrop =
                spec.backdrop == WireOverlayBackdrop::Acrylic && spec.kind != OverlayKind::Dialog;
            request.modal = spec.modal;
            request.dismiss_on_outside = spec.dismiss_on_outside;
            request.anchor_host_hwnd = parent_id
                .and_then(|pid| self.stack.hwnd(pid))
                .unwrap_or(self.owner_hwnd);
            request.anchor_node = find_anchor_wire_key(tree, key).map(|k| NodeId(k as u64));

            let owner_client = owner_client_dip(self.owner_hwnd, scale);
            let work_area = work_area_dip(anchor, metrics, scale);
            let id = self
                .stack
                .open_measured(&request, |host| {
                    host.set_dpi(dpi);
                    host.set_title(&spec.title);
                    host.set_tokens(self.tokens.clone());
                    let a11y = host.sync_wire_tree(tree, key)?;
                    if request.focusable {
                        focus_initial_overlay_node(host, tree, key, spec.kind);
                    }
                    prepare_overlay_root_for_measure(host, wire_node, key);
                    let size = measure_overlay_dip(
                        host,
                        wire_node,
                        &spec,
                        metrics,
                        owner_client,
                        work_area,
                    );
                    pin_overlay_root_to_viewport(host, key);
                    Ok((size, a11y))
                })
                .map_err(|err| err.to_string())?;

            // Harvest any overlays replaced by opening this one.
            self.harvest_stack_events();

            if let Some(host) = self.stack.scene_rc(id) {
                self.id_to_key.insert(id, key);
                self.active.insert(
                    key,
                    ActiveOverlay {
                        id,
                        parent_wire_key,
                        spec,
                        host,
                    },
                );
            }
        }

        // 5. Open or refresh an active attribute-backed Fluent 2 tooltip.
        if let Some((tip_key, tip_text)) = synthetic_tooltip {
            let dark = self.dark;
            let spec = WireOverlaySpec {
                kind: OverlayKind::Tooltip,
                open: true,
                placement: OverlayPlacement::Top,
                backdrop: WireOverlayBackdrop::Acrylic,
                dismiss_on_outside: false,
                modal: false,
                gap_dip_override: None,
                min_w_dip: None,
                max_w_dip: None,
                #[cfg(test)]
                smoke: None,
                dark,
                tooltip_trigger: WireTooltipTrigger::Automatic,
                tooltip_delay_ms: DEFAULT_TOOLTIP_DELAY_MS,
                tooltip_reshow_ms: DEFAULT_TOOLTIP_RESHOW_MS,
                tooltip_hide_ms: 0,
                title: tip_text.clone(),
            };
            let explicit_anchor = anchor_rect_fn(tip_key).map(OverlayRect::from);
            let anchor =
                resolve_anchor_rect(self.owner_hwnd, &self.stack, None, &spec, explicit_anchor);
            let metrics = PlacementMetrics::tooltip(dpi, self.tooltip_trigger);
            if let Some(existing_id) = self
                .active
                .get(&tip_key)
                .filter(|a| self.stack.contains(a.id))
                .map(|a| a.id)
            {
                let host_rc = self.active[&tip_key].host.clone();
                let (size_dip, a11y_events, announcements) = {
                    let mut host = host_rc
                        .try_borrow_mut()
                        .map_err(|_| "overlay scene host is busy".to_owned())?;
                    host.set_dpi(dpi);
                    host.set_tokens(self.tokens.clone());
                    let (size, a11y) = host.sync_plain_tooltip(&tip_text, dark);
                    let anns = host.take_pending_announcements();
                    (size, a11y, anns)
                };
                if let Some(events) = a11y_events {
                    events.raise();
                }
                A11yShell::raise_pending_announcements(announcements);
                self.stack
                    .reposition(existing_id, anchor, size_dip, spec.placement, Some(metrics))
                    .map_err(|err| err.to_string())?;
                if let Some(active) = self.active.get_mut(&tip_key) {
                    active.spec = spec;
                }
            } else {
                let mut request = OverlayRequest::new(
                    OverlayKind::Tooltip,
                    tip_text.clone(),
                    anchor,
                    OverlayPlacement::Top,
                    default_measure_bounds(OverlayKind::Tooltip),
                );
                request.metrics = Some(metrics);
                request.focusable = false;
                request.allow_dcomp = self.allow_dcomp;
                request.dark = dark;
                request.transient_backdrop = true;
                request.modal = false;
                request.anchor_host_hwnd = self.owner_hwnd;
                request.anchor_node = Some(NodeId(tip_key as u64));

                let id = self
                    .stack
                    .open_measured(&request, |host| {
                        host.set_dpi(dpi);
                        host.set_tokens(self.tokens.clone());
                        Ok(host.sync_plain_tooltip(&tip_text, dark))
                    })
                    .map_err(|err| err.to_string())?;
                self.harvest_stack_events();
                if let Some(host) = self.stack.scene_rc(id) {
                    self.id_to_key.insert(id, tip_key);
                    self.active.insert(
                        tip_key,
                        ActiveOverlay {
                            id,
                            parent_wire_key: None,
                            spec,
                            host,
                        },
                    );
                }
            }
        }

        Ok(())
    }

    /// Drain wire events from all open overlay `SceneHost`s plus any converted
    /// `OverlayStack` dismiss notifications (`"overlay-dismiss"`).
    pub(crate) fn drain_events(&mut self) -> Vec<SceneWireEvent> {
        self.harvest_stack_events();

        // Drain wire events from every currently live overlay host in stable key order.
        let mut keys: Vec<WireKey> = self.active.keys().copied().collect();
        keys.sort_unstable();
        for key in keys {
            self.drain_single_host_events(key);
        }

        std::mem::take(&mut self.pending_events)
    }

    /// Drain queued imperative UIA announcements (`a11y-announce`) from all
    /// currently live overlay `SceneHost`s.
    pub(crate) fn take_pending_announcements(
        &mut self,
    ) -> Vec<(Option<IRawElementProviderSimple>, A11yAnnouncement)> {
        let mut out = Vec::new();
        for entry in self.active.values() {
            if let Ok(mut host) = entry.host.try_borrow_mut() {
                out.extend(host.take_pending_announcements());
            }
        }
        out
    }

    /// Forward owner window messages (move, resize, deactivate, cancel-mode,
    /// DPI change, Escape, outside clicks, tooltip timer ticks, and
    /// `OVERLAY_EVENTS`) into `OverlayStack` and `TooltipController`.
    ///
    /// Returns `true` when the message was consumed and should not be processed
    /// further by the owner.
    pub(crate) fn handle_owner_message(
        &mut self,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> bool {
        match msg {
            OVERLAY_EVENTS => {
                self.harvest_stack_events();
                true
            }
            WM_TIMER if wparam == OVERLAY_TOOLTIP_TIMER_ID => {
                let _ = self.tick_tooltip();
                true
            }
            WM_MOVE | WM_SIZE | WM_ENTERSIZEMOVE | WM_EXITSIZEMOVE => {
                let _ = self.stack.deactivate(DismissReason::Deactivated);
                self.harvest_stack_events();
                self.recenter_open_dialogs();
                false
            }
            WM_ACTIVATE if (wparam & 0xFFFF) as u32 == WA_INACTIVE => {
                let other = lparam as HWND;
                if !is_overlay_window(other) {
                    let _ = self.stack.deactivate(DismissReason::Deactivated);
                    self.harvest_stack_events();
                }
                false
            }
            WM_ACTIVATEAPP if wparam == 0 => {
                let _ = self.stack.deactivate(DismissReason::Deactivated);
                self.harvest_stack_events();
                false
            }
            WM_CANCELMODE => {
                let _ = self.stack.deactivate(DismissReason::Deactivated);
                self.harvest_stack_events();
                false
            }
            WM_DPICHANGED => {
                let _ = self.stack.deactivate(DismissReason::DpiChanged);
                self.harvest_stack_events();
                false
            }
            WM_KEYDOWN | WM_SYSKEYDOWN => {
                let vk = wparam as u16;
                if vk == VK_ESCAPE {
                    let events = self.stack.escape();
                    self.harvest_stack_events();
                    return !events.is_empty();
                }
                if vk == VK_TAB && self.has_modal_dialog() {
                    // SAFETY: Read-only Win32 modifier state query.
                    let shift = unsafe { (GetKeyState(i32::from(VK_SHIFT)) as u16 & 0x8000) != 0 };
                    return self.trap_modal_tab(shift);
                }
                let tip_update = self.tooltip_controller.key_down(vk, self.now_ms());
                self.apply_tooltip_update(tip_update);
                if !tooltip_key_keeps_open(vk) {
                    let _ = self.stack.dismiss_tooltips(DismissReason::KeyPress);
                    self.harvest_stack_events();
                }
                false
            }
            WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN => {
                let mut pt = lparam_point(lparam);
                if !self.owner_hwnd.is_null() {
                    // SAFETY: `ClientToScreen` converts our local client point using a live owner HWND.
                    unsafe {
                        ClientToScreen(self.owner_hwnd, &mut pt);
                    }
                }
                let consumed = self.stack.outside_press(pt.x, pt.y);
                self.harvest_stack_events();
                consumed
            }
            WM_NCLBUTTONDOWN | WM_NCRBUTTONDOWN | WM_NCMBUTTONDOWN | WM_NCXBUTTONDOWN => {
                let pt = lparam_point(lparam);
                let consumed = self.stack.outside_press(pt.x, pt.y);
                self.harvest_stack_events();
                consumed
            }
            _ => false,
        }
    }

    /// True if `key` currently has a live open overlay surface.
    #[cfg(test)]
    pub(crate) fn is_open(&self, key: WireKey) -> bool {
        self.active
            .get(&key)
            .is_some_and(|entry| self.stack.contains(entry.id))
    }

    /// Number of currently live open overlay surfaces tracked by this bridge.
    pub(crate) fn open_count(&self) -> usize {
        self.active
            .values()
            .filter(|entry| self.stack.contains(entry.id))
            .count()
    }

    /// True if a live modal dialog is currently open in this bridge.
    pub(crate) fn has_modal_dialog(&self) -> bool {
        self.active
            .values()
            .any(|entry| entry.spec.modal && self.stack.contains(entry.id))
    }

    /// Cycle keyboard focus (`Tab` / `Shift+Tab`) strictly inside the active
    /// modal dialog's `SceneHost`, wrapping at both ends so focus never escapes
    /// to the disabled owner window.
    pub(crate) fn trap_modal_tab(&mut self, shift: bool) -> bool {
        let Some((id, host_rc)) = self
            .active
            .values()
            .find(|entry| entry.spec.modal && self.stack.contains(entry.id))
            .map(|entry| (entry.id, entry.host.clone()))
        else {
            return false;
        };
        let (a11y_events, announcements) = match host_rc.try_borrow_mut() {
            Ok(mut host) => {
                if shift {
                    let _ = host.scene_mut().focus_prev();
                } else {
                    let _ = host.scene_mut().focus_next();
                }
                let _ = host.present_if_dirty();
                let a11y = host.sync_a11y();
                let anns = host.take_pending_announcements();
                (a11y, anns)
            }
            Err(_) => (None, Vec::new()),
        };
        if let Some(hwnd) = self.stack.hwnd(id)
            && !hwnd.is_null()
        {
            // SAFETY: Claim keyboard focus on the live modal overlay HWND outside borrows.
            unsafe {
                SetFocus(hwnd);
            }
        }
        if let Some(events) = a11y_events {
            events.raise();
        }
        A11yShell::raise_pending_announcements(announcements);
        true
    }

    /// Focus wire node `key` inside whichever currently open overlay `SceneHost`
    /// owns it (supporting `Engine.command(Focus(ref))` targeting `initial_focus`
    /// inside an open dialog or flyout). Returns `true` if handled.
    pub(crate) fn focus_node_in_open_overlay(&mut self, key: WireKey) -> bool {
        let target = NodeId(key as u64);
        let found = self.active.values().find_map(|entry| {
            if !self.stack.contains(entry.id) {
                return None;
            }
            let live = entry
                .host
                .try_borrow()
                .ok()
                .is_some_and(|h| h.scene().is_live_in_tree(target));
            live.then(|| (entry.id, entry.host.clone()))
        });
        let Some((id, host_rc)) = found else {
            return false;
        };
        let (a11y_events, announcements) = match host_rc.try_borrow_mut() {
            Ok(mut host) => {
                let a11y = host.focus_node_or_first(target);
                let _ = host.present_if_dirty();
                let anns = host.take_pending_announcements();
                (a11y, anns)
            }
            Err(_) => (None, Vec::new()),
        };
        if let Some(hwnd) = self.stack.hwnd(id)
            && !hwnd.is_null()
        {
            // SAFETY: Claim keyboard focus on the live overlay HWND outside borrows.
            unsafe {
                SetFocus(hwnd);
            }
        }
        if let Some(events) = a11y_events {
            events.raise();
        }
        A11yShell::raise_pending_announcements(announcements);
        true
    }

    /// Borrow the live `SceneHost` backing open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_host(&self, key: WireKey) -> Option<Ref<'_, SceneHost>> {
        let entry = self.active.get(&key)?;
        if !self.stack.contains(entry.id) {
            return None;
        }
        entry.host.try_borrow().ok()
    }

    /// Mutably borrow the live `SceneHost` backing open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_host_mut(&self, key: WireKey) -> Option<RefMut<'_, SceneHost>> {
        let entry = self.active.get(&key)?;
        if !self.stack.contains(entry.id) {
            return None;
        }
        entry.host.try_borrow_mut().ok()
    }

    /// Return the live Win32 `HWND` for open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_hwnd(&self, key: WireKey) -> Option<HWND> {
        let entry = self.active.get(&key)?;
        self.stack.hwnd(entry.id)
    }

    /// Return the resolved `PlacedOverlay` rect and side for open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_placed(&self, key: WireKey) -> Option<PlacedOverlay> {
        let entry = self.active.get(&key)?;
        self.stack.placed(entry.id)
    }

    /// Return the `OverlayId` in `OverlayStack` for open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_id(&self, key: WireKey) -> Option<OverlayId> {
        let entry = self.active.get(&key)?;
        self.stack.contains(entry.id).then_some(entry.id)
    }

    /// Return the last synced `WireOverlaySpec` for open overlay `key`.
    #[cfg(test)]
    pub(crate) fn active_overlay_spec(&self, key: WireKey) -> Option<&WireOverlaySpec> {
        let entry = self.active.get(&key)?;
        self.stack.contains(entry.id).then_some(&entry.spec)
    }

    /// Programmatically close every open overlay surface (including dialogs)
    /// without emitting spurious `"overlay-dismiss"` wire events.
    pub(crate) fn dismiss_all(&mut self) {
        let keys: Vec<WireKey> = self.active.keys().copied().collect();
        for key in keys {
            self.drain_single_host_events(key);
        }
        let _ = self.stack.dismiss_all(DismissReason::Programmatic);
        self.active.clear();
        self.id_to_key.clear();
        self.auto_tooltip_open = None;
        self.stop_tooltip_timer();
        // Flush the Programmatic dismiss events queued in `self.stack`.
        self.harvest_stack_events();
    }

    // -------------------------------------------------------------------------
    // Automatic tooltip scheduling helpers
    // -------------------------------------------------------------------------

    /// Notify the tooltip scheduler that the pointer entered `tooltip_key`'s owner.
    pub(crate) fn tooltip_pointer_enter(&mut self, tooltip_key: WireKey) -> TooltipUpdate<WireKey> {
        let update = self
            .tooltip_controller
            .pointer_enter(tooltip_key, self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// Notify the tooltip scheduler that the pointer left `tooltip_key`'s safe zone.
    pub(crate) fn tooltip_pointer_leave(&mut self, tooltip_key: WireKey) -> TooltipUpdate<WireKey> {
        let update = self
            .tooltip_controller
            .pointer_leave(tooltip_key, self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// Notify the tooltip scheduler that `tooltip_key`'s owner gained keyboard focus.
    pub(crate) fn tooltip_focus(&mut self, tooltip_key: WireKey) -> TooltipUpdate<WireKey> {
        let update = self.tooltip_controller.focus(tooltip_key, self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// Notify the tooltip scheduler that `tooltip_key`'s owner lost keyboard focus.
    pub(crate) fn tooltip_blur(&mut self, tooltip_key: WireKey) -> TooltipUpdate<WireKey> {
        let update = self.tooltip_controller.blur(tooltip_key, self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// Notify the tooltip scheduler of a pointer press on `tooltip_key`'s owner.
    pub(crate) fn tooltip_press(&mut self, tooltip_key: WireKey) -> TooltipUpdate<WireKey> {
        let update = self.tooltip_controller.press(tooltip_key, self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// Advance the tooltip scheduler to the current monotonic clock.
    pub(crate) fn tick_tooltip(&mut self) -> TooltipUpdate<WireKey> {
        let update = self.tooltip_controller.tick(self.now_ms());
        self.apply_tooltip_update(update);
        update
    }

    /// The automatic tooltip currently scheduled to be visible, if any.
    pub(crate) fn auto_tooltip_open(&self) -> Option<WireKey> {
        self.auto_tooltip_open
    }

    // -------------------------------------------------------------------------
    // Internal helpers
    // -------------------------------------------------------------------------

    fn apply_tooltip_update(&mut self, update: TooltipUpdate<WireKey>) {
        if let Some(hide_key) = update.hide {
            if self.auto_tooltip_open == Some(hide_key) {
                self.auto_tooltip_open = None;
            }
            if let Some(id) = self.active.get(&hide_key).map(|a| a.id)
                && self.stack.contains(id)
            {
                let _ = self.stack.dismiss(id, DismissReason::Programmatic);
                self.harvest_stack_events();
            }
        }
        if let Some((show_key, trigger)) = update.show {
            self.auto_tooltip_open = Some(show_key);
            self.tooltip_trigger = trigger;
        }
        self.sync_tooltip_timer();
    }

    fn sync_tooltip_timer(&mut self) {
        if self.owner_hwnd.is_null() {
            return;
        }
        if let Some(due_ms) = self.tooltip_controller.deadline() {
            let now = self.now_ms();
            let delay = due_ms.saturating_sub(now).clamp(16, u64::from(u32::MAX)) as u32;
            // SAFETY: `SetTimer` arms or replaces a timer on our live owner window.
            unsafe {
                SetTimer(self.owner_hwnd, OVERLAY_TOOLTIP_TIMER_ID, delay, None);
            }
            self.tooltip_timer_armed = true;
        } else {
            self.stop_tooltip_timer();
        }
    }

    fn stop_tooltip_timer(&mut self) {
        if self.tooltip_timer_armed && !self.owner_hwnd.is_null() {
            // SAFETY: `KillTimer` tolerates an already-stopped timer or stale HWND.
            unsafe {
                KillTimer(self.owner_hwnd, OVERLAY_TOOLTIP_TIMER_ID);
            }
        }
        self.tooltip_timer_armed = false;
    }

    fn recenter_open_dialogs(&mut self) {
        let Some(owner_rect) = owner_window_rect(self.owner_hwnd) else {
            return;
        };
        let dialogs: Vec<(OverlayId, PlacementMetrics)> = self
            .active
            .values()
            .filter(|entry| {
                entry.spec.kind == OverlayKind::Dialog
                    && entry.spec.placement == OverlayPlacement::CenterInOwner
                    && self.stack.contains(entry.id)
            })
            .map(|entry| {
                let dpi = entry
                    .host
                    .try_borrow()
                    .ok()
                    .map_or(96, |h| (h.scale() * 96.0).round() as u32);
                (entry.id, PlacementMetrics::dialog(dpi))
            })
            .collect();
        for (id, metrics) in dialogs {
            if let Some(placed) = self.stack.placed(id) {
                let scale = (metrics.dpi as f32 / 96.0).max(0.25);
                let size_dip = (
                    placed.rect.width() as f32 / scale,
                    placed.rect.height() as f32 / scale,
                );
                let _ = self.stack.reposition(
                    id,
                    owner_rect,
                    size_dip,
                    OverlayPlacement::CenterInOwner,
                    Some(metrics),
                );
            }
        }
    }

    fn drain_single_host_events(&mut self, key: WireKey) {
        let Some(host_rc) = self.active.get(&key).map(|entry| entry.host.clone()) else {
            return;
        };
        if let Ok(mut host) = host_rc.try_borrow_mut() {
            let events = host.drain_wire_events();
            self.pending_events.extend(events);
        }
    }

    /// Pull queued `OverlayEvent`s from `self.stack`, clean up dismissed
    /// surfaces, and convert non-programmatic dismissals into `"overlay-dismiss"`
    /// wire events.
    fn harvest_stack_events(&mut self) {
        for event in self.stack.drain_events() {
            match event {
                OverlayEvent::Opened { .. } => {}
                OverlayEvent::Dismissed { id, reason, .. } => {
                    let Some(wire_key) = self.id_to_key.remove(&id) else {
                        continue;
                    };
                    if self.active.get(&wire_key).is_some_and(|a| a.id == id) {
                        self.drain_single_host_events(wire_key);
                        self.active.remove(&wire_key);
                    }
                    if self.auto_tooltip_open == Some(wire_key) {
                        self.auto_tooltip_open = None;
                    }
                    if reason != DismissReason::Programmatic {
                        self.pending_events.push(SceneWireEvent {
                            node: wire_key,
                            event: "overlay-dismiss",
                            payload: dismiss_reason_word(reason).to_owned(),
                        });
                    }
                }
            }
        }

        // Prune any entry whose stack surface is no longer live.
        let dead_keys: Vec<(WireKey, OverlayId)> = self
            .active
            .iter()
            .filter(|(_, entry)| !self.stack.contains(entry.id))
            .map(|(&k, entry)| (k, entry.id))
            .collect();
        for (key, id) in dead_keys {
            self.drain_single_host_events(key);
            self.active.remove(&key);
            self.id_to_key.remove(&id);
        }
    }
}

impl Drop for OverlayBridge {
    fn drop(&mut self) {
        self.stop_tooltip_timer();
        // Drop our cloned `Rc<RefCell<SceneHost>>` references before `self.stack` drops.
        self.active.clear();
        self.id_to_key.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;
    use windows_sys::Win32::UI::WindowsAndMessaging::MoveWindow;

    #[test]
    fn wide_flyout_unclamped_to_small_owner_and_above_456_dip() {
        crate::window::register_test_class();
        let owner = crate::window::create_window("wide-flyout-owner").unwrap();
        // Small 360x260 owner window near top-left of the primary monitor work area.
        // SAFETY: `owner` belongs to this thread.
        unsafe {
            MoveWindow(owner.0, 120, 120, 360, 260, 0);
        }
        let mut owner_rect = RECT::default();
        // SAFETY: `owner` is a live window on this thread.
        unsafe {
            GetWindowRect(owner.0, &mut owner_rect);
        }
        let anchor = RECT {
            left: owner_rect.left + 20,
            top: owner_rect.top + 60,
            right: owner_rect.left + 140,
            bottom: owner_rect.top + 92,
        };

        // 1. Wide DateRangePicker-like flyout (680 DIP wide) without `layout-max-w`:
        //    must NOT be clipped to 456 DIP and must NOT be clamped to the 360px owner.
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("row"))
            .attr(1, "overlay-kind", Some("flyout"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("bottom-start"))
            .attr(1, "a11y-name", Some("Date Range Picker"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "layout-w", Some("340"))
            .attr(2, "layout-h", Some("240"))
            .element(3, 1, 0, "prim-box")
            .attr(3, "layout-w", Some("340"))
            .attr(3, "layout-h", Some("240"));
        c.apply(&mut tree).expect("apply wide flyout tree");

        let mut bridge = OverlayBridge::new(owner.0);
        let key = tree.key(1).unwrap();
        bridge
            .sync_from_wire(&tree, &[key], |_| Some(anchor), 1.0)
            .expect("open wide flyout");
        let placed = bridge
            .active_overlay_placed(key)
            .expect("wide flyout placed");
        assert!(
            placed.rect.width() >= 670,
            "wide flyout without layout-max-w must not clip at 456 DIP or small 360px owner; got {:?}",
            placed.rect
        );
        let work = monitor_work_area(OverlayRect::from(anchor)).expect("work area");
        assert!(
            work.contains_rect(placed.rect),
            "wide flyout {:?} must remain within monitor work area {:?}",
            placed.rect,
            work
        );

        // 2. Explicit `layout-max-w="456"` is still respected when declared.
        let mut c2 = Commands::new();
        c2.attr(1, "layout-max-w", Some("456"));
        c2.apply(&mut tree).expect("set explicit layout-max-w");
        bridge
            .sync_from_wire(&tree, &[key], |_| Some(anchor), 1.0)
            .expect("reposition capped flyout");
        let capped = bridge
            .active_overlay_placed(key)
            .expect("capped flyout placed");
        assert!(
            capped.rect.width() <= 460,
            "explicit layout-max-w=456 must still cap flyout width; got {:?}",
            capped.rect
        );
        bridge.dismiss_all();
    }

    #[test]
    fn menu_initial_focus_picks_first_enabled_menu_item_over_panel() {
        crate::window::register_test_class();
        let owner = crate::window::create_window("menu-focus-owner").unwrap();
        // SAFETY: `owner` belongs to this thread.
        unsafe {
            MoveWindow(owner.0, 120, 120, 480, 360, 0);
        }
        let mut owner_rect = RECT::default();
        // SAFETY: `owner` is a live window on this thread.
        unsafe {
            GetWindowRect(owner.0, &mut owner_rect);
        }
        let anchor = RECT {
            left: owner_rect.left + 20,
            top: owner_rect.top + 60,
            right: owner_rect.left + 140,
            bottom: owner_rect.top + 92,
        };

        // Hosted menu shape: focusable outer `hosted_menu_panel` (3), disabled
        // first item (10), enabled second item (20).
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "overlay-kind", Some("menu"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("bottom-start"))
            .attr(1, "a11y-role", Some("menu"))
            .attr(1, "a11y-name", Some("Actions"))
            .element(3, 1, 0, "prim-box")
            .attr(3, "focusable", Some("true"))
            .element(10, 3, 0, "prim-box")
            .attr(10, "a11y-role", Some("menu-item"))
            .attr(10, "a11y-name", Some("Disabled Item"))
            .attr(10, "a11y-disabled", Some("true"))
            .attr(10, "focusable", Some("true"))
            .element(20, 3, 0, "prim-box")
            .attr(20, "a11y-role", Some("menu-item"))
            .attr(20, "a11y-name", Some("Enabled Item"))
            .attr(20, "focusable", Some("true"));
        c.apply(&mut tree).expect("apply menu tree");

        let mut bridge = OverlayBridge::new(owner.0);
        let menu_key = tree.key(1).unwrap();
        let enabled_item_key = tree.key(20).unwrap();
        bridge
            .sync_from_wire(&tree, &[menu_key], |_| Some(anchor), 1.0)
            .expect("open menu");

        let focused = bridge
            .active_overlay_host(menu_key)
            .expect("menu host")
            .scene()
            .focused();
        assert_eq!(
            focused,
            Some(NodeId(enabled_item_key as u64)),
            "menu must focus first enabled MenuItem instead of hosted_menu_panel or disabled item"
        );
        bridge.dismiss_all();

        // Fallback when no enabled MenuItem exists: focuses first eligible node (`hosted_menu_panel`).
        let mut fallback_tree = WireTree::new();
        let mut c2 = Commands::new();
        c2.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "overlay-kind", Some("menu"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "a11y-role", Some("menu"))
            .element(3, 1, 0, "prim-box")
            .attr(3, "focusable", Some("true"));
        c2.apply(&mut fallback_tree).expect("apply fallback menu");
        let fb_menu_key = fallback_tree.key(1).unwrap();
        let panel_key = fallback_tree.key(3).unwrap();
        bridge
            .sync_from_wire(&fallback_tree, &[fb_menu_key], |_| Some(anchor), 1.0)
            .expect("open fallback menu");
        let fb_focused = bridge
            .active_overlay_host(fb_menu_key)
            .expect("fallback menu host")
            .scene()
            .focused();
        assert_eq!(fb_focused, Some(NodeId(panel_key as u64)));
        bridge.dismiss_all();
    }
}
