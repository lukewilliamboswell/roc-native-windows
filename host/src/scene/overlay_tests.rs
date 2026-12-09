//! Tests for the Fluent 2 overlay host (`scene::overlay`):
//! - Pure `place_overlay_rect` geometry (fit, flips, clamps, centring, DPI)
//! - Pure `TooltipController` timing (spec defaults, warm switch, cancel)
//! - Pure `OverlayManager` stack rules (Escape order, light dismiss, modal)
//! - Pure `OwnerDisableGuard` RAII (release, drop, panic unwind)
//! - Live Win32 `OverlaySurface`s (Flyout, Tooltip, Dialog) presented through
//!   `vello_cpu` + DirectComposition / GDI and captured offscreen
//! - Live COM `IUIAutomation` against an overlay HWND (Button Invoke, Status)

use std::cell::{Cell, RefCell};
use std::ptr::{null, null_mut};
use std::rc::Rc;
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

use host_scene::{NodeId, NodeKind, Scene};
use windows::Win32::Foundation::HWND as WinRsHwnd;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::{
    CUIAutomation, IUIAutomation, IUIAutomationElement, IUIAutomationInvokePattern,
    TreeScope_Descendants, UIA_ButtonControlTypeId, UIA_ControlTypePropertyId, UIA_InvokePatternId,
    UIA_LiveSettingPropertyId, UIA_NamePropertyId,
};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromRect,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{IsWindowEnabled, VK_DOWN, VK_ESCAPE};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GWL_EXSTYLE, GWL_STYLE,
    GetMessageW, GetWindowLongPtrW, GetWindowRect, HTTRANSPARENT, IsWindow, MSG, PM_REMOVE,
    PeekMessageW, PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, SendMessageW,
    ShowWindow, TranslateMessage, WM_CLOSE, WM_DESTROY, WM_NCHITTEST, WNDCLASSEXW, WS_CLIPSIBLINGS,
    WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT, WS_OVERLAPPEDWINDOW, WS_POPUP,
};
use windows_sys::core::w;

use super::overlay::{
    BackdropEnvironment, DismissReason, OVERLAY_EVENTS, OverlayBackdrop, OverlayError,
    OverlayEvent, OverlayId, OverlayKind, OverlayManager, OverlayPlacement, OverlayRect,
    OverlayRequest, OverlaySide, OverlayStack, OwnerDisableGuard, OwnerWindow, PlacementMetrics,
    TooltipController, TooltipTiming, TooltipTrigger, TooltipUpdate, choose_backdrop, dip_to_px,
    hooks_installed, is_overlay_window, overlay_window_styles, place_overlay_rect, route_key,
    route_press, tooltip_key_keeps_open,
};
use super::{SCENE_CHILD_EVENTS, SceneHost, SceneWireEvent, lookup_host, try_capture_hwnd};

// -----------------------------------------------------------------------------
// Placement geometry
// -----------------------------------------------------------------------------

const MONITOR: OverlayRect = OverlayRect::new(0, 0, 1920, 1040);

fn flyout_96() -> PlacementMetrics {
    PlacementMetrics::flyout(96)
}

#[test]
fn place_bottom_start_fits_below_anchor_with_gap() {
    let anchor = OverlayRect::new(100, 100, 220, 132);
    let placed = place_overlay_rect(
        anchor,
        (200, 160),
        OverlayPlacement::BottomStart,
        MONITOR,
        PlacementMetrics::menu(96),
    );
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(100, 136, 200, 160)
    );
    assert_eq!(placed.side, OverlaySide::Below);
    assert!(!placed.flipped && !placed.shrunk);
}

#[test]
fn place_flips_to_top_near_bottom_edge() {
    let anchor = OverlayRect::new(300, 960, 420, 992);
    let placed = place_overlay_rect(
        anchor,
        (200, 160),
        OverlayPlacement::BottomStart,
        MONITOR,
        flyout_96(),
    );
    // Above: bottom edge 4 DIP above the anchor's top.
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(300, 796, 200, 160)
    );
    assert_eq!(placed.side, OverlaySide::Above);
    assert!(placed.flipped);

    // `Top` flips the other way near the top edge.
    let high = OverlayRect::new(300, 10, 420, 42);
    let placed = place_overlay_rect(
        high,
        (200, 160),
        OverlayPlacement::Top,
        MONITOR,
        flyout_96(),
    );
    assert_eq!(placed.side, OverlaySide::Below);
    assert!(placed.flipped);
    assert_eq!(placed.rect.top, 46);
    // Centred on the anchor.
    assert_eq!(placed.rect.left, 360 - 100);
}

#[test]
fn place_right_start_submenu_flips_left_near_right_edge() {
    let item = OverlayRect::new(1700, 200, 1900, 232);
    let placed = place_overlay_rect(
        item,
        (240, 300),
        OverlayPlacement::RightStart,
        MONITOR,
        PlacementMetrics::submenu(96),
    );
    // Left side, overlapping the item by 4 DIP: x = item.left + 4 - width.
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(1464, 200, 240, 300)
    );
    assert_eq!(placed.side, OverlaySide::Left);
    assert!(placed.flipped);

    // Room on the right: opens right with the 4 DIP overlap, top aligned.
    let item = OverlayRect::new(100, 200, 300, 232);
    let placed = place_overlay_rect(
        item,
        (240, 300),
        OverlayPlacement::RightStart,
        MONITOR,
        PlacementMetrics::submenu(96),
    );
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(296, 200, 240, 300)
    );
    assert_eq!(placed.side, OverlaySide::Right);

    // Too low: bottom-aligns with the item.
    let low = OverlayRect::new(100, 900, 300, 932);
    let placed = place_overlay_rect(
        low,
        (240, 300),
        OverlayPlacement::RightStart,
        MONITOR,
        PlacementMetrics::submenu(96),
    );
    assert_eq!(placed.rect.bottom, 932);
}

#[test]
fn place_clamps_and_shrinks_on_tiny_monitor() {
    let tiny = OverlayRect::new(0, 0, 160, 120);
    let anchor = OverlayRect::new(140, 50, 150, 60);
    let placed = place_overlay_rect(
        anchor,
        (400, 300),
        OverlayPlacement::BottomStart,
        tiny,
        flyout_96(),
    );
    let inner = tiny.inset(4);
    assert!(
        inner.contains_rect(placed.rect),
        "{:?} not inside {inner:?}",
        placed.rect
    );
    assert!(placed.shrunk);
    assert_eq!(placed.rect.width(), inner.width());
    // Neither side fits 112 px: stays below, shrunk to the room there (52),
    // which is above the 40 DIP minimum.
    assert_eq!(placed.side, OverlaySide::Below);
    assert_eq!(placed.rect.height(), 116 - 64);

    // When even the minimum does not fit below, the minimum wins and the
    // rect is clamped back inside the work area.
    let anchor = OverlayRect::new(10, 90, 20, 100);
    let placed = place_overlay_rect(
        anchor,
        (100, 100),
        OverlayPlacement::Bottom,
        OverlayRect::new(0, 0, 400, 120),
        flyout_96(),
    );
    assert_eq!(placed.rect.height(), 40);
    assert!(placed.shrunk);
    assert!(
        OverlayRect::new(0, 0, 400, 120)
            .inset(4)
            .contains_rect(placed.rect)
    );
}

#[test]
fn place_center_in_owner_for_dialogs() {
    let owner = OverlayRect::new(200, 100, 1000, 700);
    let placed = place_overlay_rect(
        owner,
        (400, 240),
        OverlayPlacement::CenterInOwner,
        MONITOR,
        PlacementMetrics::dialog(96),
    );
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(400, 280, 400, 240)
    );
    assert_eq!(placed.side, OverlaySide::Center);

    // An owner hanging off the right edge: the dialog stays on screen.
    let off = OverlayRect::new(1700, 100, 2500, 700);
    let placed = place_overlay_rect(
        off,
        (400, 240),
        OverlayPlacement::CenterInOwner,
        MONITOR,
        PlacementMetrics::dialog(96),
    );
    assert_eq!(placed.rect.right, 1916);
    assert!(MONITOR.inset(4).contains_rect(placed.rect));
}

#[test]
fn place_scales_gap_and_margin_with_dpi() {
    // 150 %: 4 DIP gap = 6 px.
    let anchor = OverlayRect::new(100, 100, 280, 148);
    let placed = place_overlay_rect(
        anchor,
        (300, 240),
        OverlayPlacement::BottomStart,
        MONITOR,
        PlacementMetrics::flyout(144),
    );
    assert_eq!(placed.rect.top, 154);
    // Margin is 6 px at the right edge.
    let edge = OverlayRect::new(1800, 100, 1900, 148);
    let placed = place_overlay_rect(
        edge,
        (300, 240),
        OverlayPlacement::BottomStart,
        MONITOR,
        PlacementMetrics::flyout(144),
    );
    assert_eq!(placed.rect.right, 1920 - 6);
    assert_eq!(dip_to_px(4.0, 120), 5);
    assert_eq!(dip_to_px(-4.0, 144), -6);
}

#[test]
fn place_cursor_context_menu_opens_left_and_up_at_edges() {
    let at = OverlayRect::point(1850, 1000);
    let placed = place_overlay_rect(
        at,
        (200, 300),
        OverlayPlacement::Cursor,
        MONITOR,
        PlacementMetrics::context_menu(96),
    );
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(1650, 700, 200, 300)
    );
    assert_eq!(placed.side, OverlaySide::Above);
    assert!(placed.flipped);

    let at = OverlayRect::point(50, 60);
    let placed = place_overlay_rect(
        at,
        (200, 300),
        OverlayPlacement::Cursor,
        MONITOR,
        PlacementMetrics::context_menu(96),
    );
    assert_eq!(placed.rect, OverlayRect::from_origin_size(50, 60, 200, 300));
    assert!(!placed.flipped);
}

#[test]
fn place_tooltip_above_pointer_with_mouse_gap() {
    let pointer = OverlayRect::point(500, 500);
    let placed = place_overlay_rect(
        pointer,
        (120, 32),
        OverlayPlacement::Top,
        MONITOR,
        PlacementMetrics::tooltip(96, TooltipTrigger::Pointer),
    );
    assert_eq!(
        placed.rect,
        OverlayRect::from_origin_size(440, 448, 120, 32)
    );
    // Keyboard tooltips sit 12 DIP from the owner.
    let owner = OverlayRect::new(400, 300, 520, 332);
    let placed = place_overlay_rect(
        owner,
        (120, 32),
        OverlayPlacement::Top,
        MONITOR,
        PlacementMetrics::tooltip(96, TooltipTrigger::Keyboard),
    );
    assert_eq!(placed.rect.bottom, 288);
    // 2 DIP tolerance from the screen edge.
    let corner = OverlayRect::point(1919, 5);
    let placed = place_overlay_rect(
        corner,
        (120, 32),
        OverlayPlacement::Top,
        MONITOR,
        PlacementMetrics::tooltip(96, TooltipTrigger::Pointer),
    );
    assert_eq!(placed.rect.right, 1918);
    assert_eq!(placed.side, OverlaySide::Below);
}

#[test]
fn place_without_work_area_falls_back_to_anchor() {
    let placed = place_overlay_rect(
        OverlayRect::new(10, 10, 20, 20),
        (50, 40),
        OverlayPlacement::Bottom,
        OverlayRect::default(),
        flyout_96(),
    );
    assert_eq!(placed.rect, OverlayRect::from_origin_size(10, 24, 50, 40));
}

// -----------------------------------------------------------------------------
// Tooltip scheduler
// -----------------------------------------------------------------------------

#[test]
fn tooltip_spec_default_timing() {
    let timing = TooltipTiming::default();
    assert_eq!(timing.delay(TooltipTrigger::Pointer, false), 800);
    assert_eq!(timing.delay(TooltipTrigger::Pointer, true), 600);
    assert_eq!(timing.delay(TooltipTrigger::Keyboard, false), 800);
    assert_eq!(timing.delay(TooltipTrigger::Keyboard, true), 800);
    assert_eq!(timing.delay(TooltipTrigger::Touch, false), 400);
    assert_eq!(timing.delay(TooltipTrigger::Touch, true), 0);
    assert_eq!(timing.reshow_window_ms, 200);
    assert_eq!(timing.hide_delay_ms, 0);
    assert_eq!(TooltipTiming::from_hover_time(500).pointer_initial_ms, 1000);
}

/// A configured timing: 1000 ms initial delay, instant warm switch, 300 ms
/// hide grace.
fn custom_timing() -> TooltipTiming {
    TooltipTiming {
        pointer_initial_ms: 1000,
        pointer_reshow_ms: 0,
        hide_delay_ms: 300,
        ..TooltipTiming::default()
    }
}

#[test]
fn tooltip_initial_delay_then_show() {
    let mut tips = TooltipController::new(custom_timing());
    assert!(tips.pointer_enter(1u32, 0).is_empty());
    assert_eq!(tips.pending(), Some(1));
    assert_eq!(tips.deadline(), Some(1000));
    assert!(tips.tick(999).is_empty());
    // Moving within the owner does not restart the timer.
    assert!(tips.pointer_enter(1, 500).is_empty());
    assert_eq!(tips.deadline(), Some(1000));
    assert_eq!(
        tips.tick(1000),
        TooltipUpdate {
            hide: None,
            show: Some((1, TooltipTrigger::Pointer)),
        }
    );
    assert_eq!(tips.visible(), Some(1));
    assert_eq!(tips.deadline(), None);
}

#[test]
fn tooltip_spec_reshow_after_recent_close() {
    let mut tips = TooltipController::new(TooltipTiming::default());
    let _ = tips.pointer_enter(1u32, 0);
    let _ = tips.tick(800);
    // Leaving closes at once (no hide delay in the spec).
    assert_eq!(tips.pointer_leave(1, 900).hide, Some(1));
    // Entering the neighbour within 200 ms uses the 600 ms re-show delay.
    assert!(tips.pointer_enter(2, 950).is_empty());
    assert_eq!(tips.deadline(), Some(1550));
    // After the window, the cold delay applies again.
    let _ = tips.pointer_leave(2, 1000);
    let _ = tips.pointer_enter(3, 5000);
    assert_eq!(tips.deadline(), Some(5800));
}

#[test]
fn tooltip_warm_switch_between_adjacent_targets_is_instant() {
    let mut tips = TooltipController::new(custom_timing());
    let _ = tips.pointer_enter(1u32, 0);
    let _ = tips.tick(1000);
    // Directly onto the adjacent target while the first is visible.
    let update = tips.pointer_enter(2, 1100);
    assert_eq!(
        update,
        TooltipUpdate {
            hide: Some(1),
            show: Some((2, TooltipTrigger::Pointer)),
        }
    );
    assert_eq!(tips.visible(), Some(2));
}

#[test]
fn tooltip_cancel_on_leave_key_press_and_blur() {
    let mut tips = TooltipController::new(custom_timing());

    // Leave before the delay: nothing shows.
    let _ = tips.pointer_enter(1u32, 0);
    assert!(tips.pointer_leave(1, 400).is_empty());
    assert!(tips.tick(2000).is_empty());
    assert_eq!(tips.visible(), None);

    // Hide grace: leaving starts a 300 ms hide, re-entering cancels it.
    let _ = tips.pointer_enter(1, 3000);
    let _ = tips.tick(4000);
    assert!(tips.pointer_leave(1, 4100).is_empty());
    assert_eq!(tips.deadline(), Some(4400));
    assert!(tips.pointer_enter(1, 4200).is_empty());
    assert_eq!(tips.visible(), Some(1));
    let _ = tips.pointer_leave(1, 4300);
    assert_eq!(tips.tick(4600).hide, Some(1));

    // Special keys keep it open; any other key closes it at once.
    let _ = tips.pointer_enter(1, 10_000);
    let _ = tips.tick(11_000);
    assert!(tips.key_down(VK_DOWN, 11_100).is_empty());
    assert_eq!(tips.key_down(0x41, 11_200).hide, Some(1));
    assert!(tips.tick(20_000).is_empty());

    // A press closes it and suppresses reopening until the pointer leaves.
    let _ = tips.pointer_enter(5, 30_000);
    let _ = tips.tick(31_000);
    assert_eq!(tips.press(5, 31_100).hide, Some(5));
    assert!(tips.pointer_enter(5, 31_200).is_empty());
    assert!(tips.tick(40_000).is_empty());
    assert!(tips.pointer_leave(5, 40_100).is_empty());
    let _ = tips.pointer_enter(5, 50_000);
    assert_eq!(tips.pending(), Some(5));

    // Keyboard focus: pointer leave does not close it; blur does.
    let mut tips = TooltipController::new(TooltipTiming::default());
    let _ = tips.focus(9u32, 0);
    assert_eq!(tips.tick(800).show, Some((9, TooltipTrigger::Keyboard)));
    assert!(tips.pointer_leave(9, 900).is_empty());
    assert_eq!(tips.blur(9, 1000).hide, Some(9));

    // Escape is not a special key.
    assert!(!tooltip_key_keeps_open(VK_ESCAPE));
    assert!(tooltip_key_keeps_open(VK_DOWN));
}

#[test]
fn tooltip_touch_and_removal() {
    let mut tips = TooltipController::new(TooltipTiming::default());
    let _ = tips.touch_down(1u32, 0);
    assert_eq!(tips.deadline(), Some(400));
    assert_eq!(tips.tick(400).show, Some((1, TooltipTrigger::Touch)));
    // A warm touch on a neighbour shows immediately.
    let update = tips.touch_down(2, 450);
    assert_eq!(update.hide, Some(1));
    assert_eq!(update.show, Some((2, TooltipTrigger::Touch)));
    assert_eq!(tips.target_removed(2, 500).hide, Some(2));
    assert!(tips.target_removed(2, 600).is_empty());
}

// -----------------------------------------------------------------------------
// Overlay stack rules
// -----------------------------------------------------------------------------

fn r(left: i32, top: i32, right: i32, bottom: i32) -> OverlayRect {
    OverlayRect::new(left, top, right, bottom)
}

fn dismissed(events: &[OverlayEvent]) -> Vec<(u32, DismissReason)> {
    events
        .iter()
        .filter_map(|event| match *event {
            OverlayEvent::Dismissed { id, reason, .. } => Some((id.get(), reason)),
            OverlayEvent::Opened { .. } => None,
        })
        .collect()
}

#[test]
fn manager_escape_dismisses_one_level_topmost_first() {
    let mut stack = OverlayManager::new();
    let (menu, _) = stack
        .open(OverlayKind::Menu, None, r(0, 0, 200, 300), None)
        .expect("menu");
    let (sub, _) = stack
        .open(OverlayKind::Menu, Some(menu), r(196, 40, 400, 300), None)
        .expect("submenu");
    let (subsub, _) = stack
        .open(OverlayKind::Menu, Some(sub), r(396, 80, 600, 300), None)
        .expect("subsubmenu");
    let (tip, _) = stack
        .open(OverlayKind::Tooltip, None, r(600, 0, 700, 32), None)
        .expect("tooltip");

    // One Escape closes the tooltip and the deepest submenu only.
    assert_eq!(
        dismissed(&stack.escape()),
        vec![
            (tip.get(), DismissReason::Escape),
            (subsub.get(), DismissReason::Escape)
        ]
    );
    assert_eq!(
        dismissed(&stack.escape()),
        vec![(sub.get(), DismissReason::Escape)]
    );
    assert_eq!(
        dismissed(&stack.escape()),
        vec![(menu.get(), DismissReason::Escape)]
    );
    assert!(stack.escape().is_empty());
    assert!(stack.is_empty());
}

#[test]
fn manager_outside_click_dismisses_light_dismiss_stack_topmost_first() {
    let mut stack = OverlayManager::new();
    let (menu, _) = stack
        .open(OverlayKind::Menu, None, r(0, 0, 200, 300), None)
        .expect("menu");
    let (sub, _) = stack
        .open(OverlayKind::Menu, Some(menu), r(196, 40, 400, 300), None)
        .expect("submenu");

    // A press on another item of the parent menu closes the submenu and is
    // not consumed (the parent handles it).
    let outcome = stack.outside_press(50, 100);
    assert_eq!(
        dismissed(&outcome.events),
        vec![(sub.get(), DismissReason::OutsideClick)]
    );
    assert!(!outcome.consume);

    let (sub, _) = stack
        .open(OverlayKind::Menu, Some(menu), r(196, 40, 400, 300), None)
        .expect("submenu again");
    // A press inside the submenu changes nothing.
    let outcome = stack.outside_press(300, 100);
    assert!(outcome.events.is_empty() && !outcome.consume);

    // A press outside everything closes the whole chain, child first, and
    // is consumed.
    let outcome = stack.outside_press(900, 900);
    assert_eq!(
        dismissed(&outcome.events),
        vec![
            (sub.get(), DismissReason::ParentDismissed),
            (menu.get(), DismissReason::OutsideClick)
        ]
    );
    assert!(outcome.consume);
    assert!(stack.is_empty());
}

#[test]
fn manager_dialog_is_modal_and_never_light_dismissed() {
    let mut stack = OverlayManager::new();
    let (flyout, _) = stack
        .open(OverlayKind::Flyout, None, r(0, 0, 100, 100), None)
        .expect("flyout");
    // Opening a dialog light-dismisses the open flyout first.
    let (dialog, events) = stack
        .open(OverlayKind::Dialog, None, r(200, 200, 600, 500), None)
        .expect("dialog");
    assert_eq!(
        dismissed(&events),
        vec![(flyout.get(), DismissReason::Replaced)]
    );
    assert!(matches!(
        events.last(),
        Some(OverlayEvent::Opened {
            kind: OverlayKind::Dialog,
            ..
        })
    ));
    assert_eq!(stack.modal_dialog(), Some(dialog));

    // Only one dialog per owner.
    assert_eq!(
        stack
            .open(OverlayKind::Dialog, None, r(0, 0, 10, 10), None)
            .map(|(id, _)| id),
        Err(OverlayError::DialogAlreadyOpen { open: dialog })
    );

    // A combo box popup inside the dialog, then a press on the dialog body:
    // the popup closes, the dialog stays, and the press is consumed.
    let (combo, _) = stack
        .open(OverlayKind::Menu, Some(dialog), r(250, 260, 450, 400), None)
        .expect("combo popup");
    let outcome = stack.outside_press(500, 450);
    assert_eq!(
        dismissed(&outcome.events),
        vec![(combo.get(), DismissReason::OutsideClick)]
    );
    assert!(outcome.consume);
    assert!(stack.contains(dialog));

    // Outside the dialog: nothing to dismiss, nothing consumed.
    let outcome = stack.outside_press(5, 5);
    assert!(outcome.events.is_empty() && !outcome.consume);

    // Deactivation leaves the dialog; Escape closes it.
    let _ = stack
        .open(
            OverlayKind::Tooltip,
            Some(dialog),
            r(300, 180, 400, 200),
            None,
        )
        .expect("tooltip over dialog");
    let events = stack.deactivate(DismissReason::Deactivated);
    assert_eq!(dismissed(&events).len(), 1);
    assert!(stack.contains(dialog));
    assert_eq!(
        dismissed(&stack.escape()),
        vec![(dialog.get(), DismissReason::Escape)]
    );
}

#[test]
fn manager_replaces_siblings_tooltips_and_rejects_bad_parents() {
    let mut stack = OverlayManager::new();
    let (menu, _) = stack
        .open(OverlayKind::Menu, None, r(0, 0, 200, 300), None)
        .expect("menu");
    let (sub_a, _) = stack
        .open(OverlayKind::Menu, Some(menu), r(196, 0, 400, 100), None)
        .expect("submenu a");
    let (sub_a1, _) = stack
        .open(OverlayKind::Menu, Some(sub_a), r(396, 0, 600, 100), None)
        .expect("submenu a1");
    // Hovering a sibling sub-item replaces the open branch.
    let (sub_b, events) = stack
        .open(OverlayKind::Menu, Some(menu), r(196, 40, 400, 140), None)
        .expect("submenu b");
    assert_eq!(
        dismissed(&events),
        vec![
            (sub_a1.get(), DismissReason::ParentDismissed),
            (sub_a.get(), DismissReason::Replaced)
        ]
    );

    // One automatic tooltip at a time.
    let (tip1, _) = stack
        .open(OverlayKind::Tooltip, None, r(0, 400, 50, 420), None)
        .expect("tip 1");
    let (_tip2, events) = stack
        .open(OverlayKind::Tooltip, None, r(60, 400, 110, 420), None)
        .expect("tip 2");
    assert_eq!(
        dismissed(&events),
        vec![(tip1.get(), DismissReason::Replaced)]
    );
    assert!(stack.contains(sub_b));

    // A new root flyout replaces the open menu chain.
    let (_flyout, events) = stack
        .open(OverlayKind::Flyout, None, r(800, 0, 900, 100), None)
        .expect("flyout");
    assert_eq!(
        dismissed(&events),
        vec![
            (sub_b.get(), DismissReason::ParentDismissed),
            (menu.get(), DismissReason::Replaced)
        ]
    );

    let tip = stack
        .entries()
        .iter()
        .find(|entry| entry.kind == OverlayKind::Tooltip)
        .map(|entry| entry.id)
        .expect("tooltip open");
    assert_eq!(
        stack
            .open(OverlayKind::Menu, Some(tip), r(0, 0, 1, 1), None)
            .map(|(id, _)| id),
        Err(OverlayError::TooltipParent { parent: tip })
    );
    let unknown = {
        let mut other = OverlayManager::new();
        for _ in 0..20 {
            let _ = other.open(OverlayKind::Flyout, None, r(0, 0, 1, 1), None);
        }
        other.topmost().expect("other topmost")
    };
    assert_eq!(
        stack
            .open(OverlayKind::Menu, Some(unknown), r(0, 0, 1, 1), None)
            .map(|(id, _)| id),
        Err(OverlayError::UnknownParent { parent: unknown })
    );
}

#[test]
fn manager_pass_through_target_keeps_flyout_open() {
    let mut stack = OverlayManager::new();
    let target = r(10, 10, 110, 42);
    let (flyout, _) = stack
        .open(OverlayKind::Flyout, None, r(10, 46, 210, 200), Some(target))
        .expect("flyout");
    // The press on the flyout's own button reaches the button, which
    // toggles the flyout closed itself.
    let outcome = stack.outside_press(50, 20);
    assert!(outcome.events.is_empty() && !outcome.consume);
    assert!(stack.contains(flyout));
    let outcome = stack.outside_press(500, 500);
    assert!(outcome.consume);
    assert!(stack.is_empty());
}

// -----------------------------------------------------------------------------
// Owner guard, styles and backdrop decisions
// -----------------------------------------------------------------------------

#[derive(Clone)]
struct FakeOwner {
    enabled: Rc<Cell<bool>>,
    log: Rc<RefCell<Vec<&'static str>>>,
}

impl FakeOwner {
    fn new(enabled: bool) -> Self {
        Self {
            enabled: Rc::new(Cell::new(enabled)),
            log: Rc::new(RefCell::new(Vec::new())),
        }
    }
}

impl OwnerWindow for FakeOwner {
    fn is_enabled(&self) -> bool {
        self.enabled.get()
    }

    fn set_enabled(&mut self, enabled: bool) {
        self.enabled.set(enabled);
        self.log
            .borrow_mut()
            .push(if enabled { "enable" } else { "disable" });
    }

    fn remember_focus(&mut self) {
        self.log.borrow_mut().push("remember");
    }

    fn restore_focus(&mut self) {
        self.log.borrow_mut().push("restore");
    }
}

#[test]
fn owner_guard_reenables_on_release_drop_and_panic() {
    let owner = FakeOwner::new(true);
    let mut guard = OwnerDisableGuard::engage(owner.clone());
    assert!(!owner.enabled.get());
    assert!(guard.owner().log.borrow().contains(&"disable"));
    guard.release();
    guard.release();
    assert!(guard.is_released());
    drop(guard);
    assert!(owner.enabled.get());
    assert_eq!(
        *owner.log.borrow(),
        vec!["remember", "disable", "enable", "restore"],
        "re-enabled exactly once, before focus is restored"
    );

    let owner = FakeOwner::new(true);
    {
        let _guard = OwnerDisableGuard::engage(owner.clone());
        assert!(!owner.enabled.get());
    }
    assert!(owner.enabled.get());

    let owner = FakeOwner::new(true);
    let probe = owner.clone();
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || {
        let _guard = OwnerDisableGuard::engage(owner);
        panic!("dialog handler panicked");
    }));
    assert!(result.is_err());
    assert!(probe.enabled.get(), "owner re-enabled during unwind");

    // An owner already disabled by an outer modal stays disabled.
    let owner = FakeOwner::new(false);
    drop(OwnerDisableGuard::engage(owner.clone()));
    assert!(!owner.enabled.get());
}

#[test]
fn overlay_styles_corners_and_backdrops() {
    let (style, ex) = overlay_window_styles(OverlayKind::Tooltip, false);
    assert_eq!(style, WS_POPUP | WS_CLIPSIBLINGS);
    assert_eq!(ex, WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT);
    let (_, ex) = overlay_window_styles(OverlayKind::Menu, false);
    assert_eq!(ex, WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE);
    let (_, ex) = overlay_window_styles(OverlayKind::Flyout, true);
    assert_eq!(ex, WS_EX_TOOLWINDOW);
    let (_, ex) = overlay_window_styles(OverlayKind::Dialog, true);
    assert_eq!(ex, 0);

    use windows_sys::Win32::Graphics::Dwm::{DWMWCP_ROUND, DWMWCP_ROUNDSMALL};
    assert_eq!(OverlayKind::Tooltip.corner_preference(), DWMWCP_ROUNDSMALL);
    assert_eq!(OverlayKind::Menu.corner_preference(), DWMWCP_ROUND);
    assert_eq!(OverlayKind::Dialog.corner_preference(), DWMWCP_ROUND);

    let win11 = BackdropEnvironment {
        system_backdrops: true,
        high_contrast: false,
        transparency: true,
    };
    assert_eq!(
        choose_backdrop(OverlayKind::Menu, win11),
        OverlayBackdrop::SystemTransient
    );
    assert_eq!(
        choose_backdrop(OverlayKind::Dialog, win11),
        OverlayBackdrop::Opaque
    );
    let win10 = BackdropEnvironment {
        system_backdrops: false,
        ..win11
    };
    assert_eq!(
        choose_backdrop(OverlayKind::Tooltip, win10),
        OverlayBackdrop::PaintedAcrylic
    );
    let hc = BackdropEnvironment {
        high_contrast: true,
        ..win11
    };
    assert_eq!(
        choose_backdrop(OverlayKind::Flyout, hc),
        OverlayBackdrop::Opaque
    );
    let solid = BackdropEnvironment {
        transparency: false,
        ..win11
    };
    assert_eq!(
        choose_backdrop(OverlayKind::Flyout, solid),
        OverlayBackdrop::Opaque
    );
}

// -----------------------------------------------------------------------------
// Live Win32 overlays
// -----------------------------------------------------------------------------

const OWNER_CLASS: windows_sys::core::PCWSTR = w!("RocOverlayTestOwner");

thread_local! {
    static OWNER_LOG: RefCell<Option<Arc<Mutex<Vec<SceneWireEvent>>>>> =
        const { RefCell::new(None) };
    static OWNER_NOTIFIED: Cell<u32> = const { Cell::new(0) };
    static QUIT_ON_DESTROY: Cell<bool> = const { Cell::new(false) };
}

unsafe extern "system" fn owner_test_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == SCENE_CHILD_EVENTS {
        let events = lookup_host(wparam as HWND)
            .and_then(|host| {
                host.try_borrow_mut()
                    .ok()
                    .map(|mut h| h.drain_wire_events())
            })
            .unwrap_or_default();
        OWNER_LOG.with(|log| {
            if let Some(log) = log.borrow().as_ref()
                && let Ok(mut log) = log.lock()
            {
                log.extend(events);
            }
        });
        return 0;
    }
    if message == OVERLAY_EVENTS {
        OWNER_NOTIFIED.with(|n| n.set(n.get() + 1));
        return 0;
    }
    if message == WM_CLOSE {
        // SAFETY: `hwnd` belongs to this test thread.
        unsafe {
            DestroyWindow(hwnd);
        }
        return 0;
    }
    if message == WM_DESTROY && QUIT_ON_DESTROY.with(Cell::get) {
        // SAFETY: Ends this test thread's message loop.
        unsafe {
            PostQuitMessage(0);
        }
        return 0;
    }
    // SAFETY: Default window procedure.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}

fn create_owner(title: windows_sys::core::PCWSTR) -> HWND {
    // SAFETY: Registers the test class (idempotent) and creates a visible
    // top-level window on the calling thread.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(owner_test_proc),
            hInstance: instance,
            lpszClassName: OWNER_CLASS,
            ..WNDCLASSEXW::default()
        };
        let _ = RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            0,
            OWNER_CLASS,
            title,
            WS_OVERLAPPEDWINDOW,
            120,
            120,
            640,
            480,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        assert!(!hwnd.is_null(), "create owner window");
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        hwnd
    }
}

fn pump_pending() {
    let mut msg = MSG::default();
    // SAFETY: Standard non-blocking pump on the calling thread.
    unsafe {
        while PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) != 0 {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}

fn window_rect(hwnd: HWND) -> OverlayRect {
    let mut rect = RECT::default();
    // SAFETY: `hwnd` is a live window; `rect` is writable.
    assert_ne!(unsafe { GetWindowRect(hwnd, &mut rect) }, 0);
    OverlayRect::from(rect)
}

fn work_area_of(rect: OverlayRect) -> OverlayRect {
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..MONITORINFO::default()
    };
    let raw = RECT::from(rect);
    // SAFETY: Initialized locals; monitor handle from `MonitorFromRect`.
    unsafe {
        let monitor = MonitorFromRect(&raw, MONITOR_DEFAULTTONEAREST);
        assert_ne!(GetMonitorInfoW(monitor, &mut info), 0);
    }
    OverlayRect::from(info.rcWork)
}

fn ex_style(hwnd: HWND) -> u32 {
    // SAFETY: Reading a style of a live window.
    unsafe { GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 }
}

fn fill_scene(scene: &mut Scene, fill: &str) {
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "100%");
    scene.set_attr(root, "layout-h", "100%");
    scene.set_attr(root, "fill", fill);
    scene.set_root(Some(root));
}

fn build_fill(fill: &'static str) -> impl FnOnce(&mut SceneHost) {
    move |host: &mut SceneHost| fill_scene(host.scene_mut(), fill)
}

#[test]
fn live_flyout_and_tooltip_present_capture_place_and_light_dismiss() {
    let owner = create_owner(w!("Overlay Flyout Live Test"));
    let owner_rect = window_rect(owner);
    let stack = OverlayStack::new(owner);

    // A flyout under a button near the owner's top-left, presented through
    // DirectComposition (or GDI) and captured offscreen through `vello_cpu`.
    let button = OverlayRect::from_origin_size(owner_rect.left + 40, owner_rect.top + 60, 120, 32);
    let mut request = OverlayRequest::new(
        OverlayKind::Flyout,
        "Options",
        button,
        OverlayPlacement::BottomStart,
        (200.0, 120.0),
    );
    request.pass_through = Some(button);
    request.focusable = false;
    let flyout = stack
        .open(&request, build_fill("#112233FF"))
        .expect("open flyout");
    let flyout_hwnd = stack.hwnd(flyout).expect("flyout hwnd");
    let placed = stack.placed(flyout).expect("flyout placed");
    assert!(is_overlay_window(flyout_hwnd));
    assert!(hooks_installed(), "light-dismiss hooks installed");
    assert_eq!(window_rect(flyout_hwnd), placed.rect);
    assert_eq!(placed.side, OverlaySide::Below);
    assert!(
        placed.rect.top > button.bottom,
        "4 DIP gap below the button"
    );
    assert!(work_area_of(button).contains_rect(placed.rect));
    // SAFETY: Reading a style of a live window.
    let style = unsafe { GetWindowLongPtrW(flyout_hwnd, GWL_STYLE) } as u32;
    assert_eq!(style & WS_POPUP, WS_POPUP);
    assert_eq!(
        ex_style(flyout_hwnd) & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE),
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE
    );
    assert!(stack.backdrop(flyout).is_some());

    let (w, h, bgra) = try_capture_hwnd(flyout_hwnd)
        .expect("overlay registered as a scene host")
        .expect("vello_cpu capture");
    assert_eq!(
        (w as i32, h as i32),
        (placed.rect.width(), placed.rect.height())
    );
    let center = ((h as usize / 2) * (w as usize) + (w as usize / 2)) * 4;
    assert_eq!(&bgra[center..center + 4], &[0x33, 0x22, 0x11, 0xFF]);

    // A tooltip: click-through, never activating, small corners.
    let pointer = OverlayRect::point(button.left + 20, button.top + 10);
    let tip_request = OverlayRequest::new(
        OverlayKind::Tooltip,
        "Save the document (Ctrl+S)",
        pointer,
        OverlayPlacement::Top,
        (180.0, 32.0),
    );
    let tip = stack
        .open(&tip_request, build_fill("#202020FF"))
        .expect("open tooltip");
    let tip_hwnd = stack.hwnd(tip).expect("tooltip hwnd");
    assert_eq!(
        ex_style(tip_hwnd) & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT),
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT
    );
    // SAFETY: Synchronous hit test on our own window.
    let hit = unsafe { SendMessageW(tip_hwnd, WM_NCHITTEST, 0, 0) };
    assert_eq!(hit, HTTRANSPARENT as LRESULT);
    assert!(stack.contains(flyout), "a tooltip leaves the flyout open");

    // A second tooltip replaces the first.
    let tip2 = stack
        .open(&tip_request, build_fill("#202020FF"))
        .expect("second tooltip");
    // SAFETY: Validity probe.
    assert_eq!(unsafe { IsWindow(tip_hwnd) }, 0, "first tooltip destroyed");
    // A plain key closes tooltips (not consumed); arrows would not.
    assert!(!route_key(VK_DOWN, null_mut()));
    assert!(stack.contains(tip2));
    assert!(!route_key(0x41, null_mut()));
    assert!(!stack.contains(tip2));

    // A press on the flyout's own button passes through and keeps it open.
    assert!(!route_press(button.left + 5, button.top + 5, owner));
    assert!(stack.contains(flyout));
    // A press inside the flyout is never consumed.
    assert!(!route_press(
        placed.rect.left + 5,
        placed.rect.top + 5,
        flyout_hwnd
    ));
    assert!(stack.contains(flyout));
    // A press elsewhere on the owner light-dismisses and is consumed.
    assert!(route_press(
        owner_rect.right - 10,
        owner_rect.bottom - 10,
        owner
    ));
    assert!(stack.is_empty());
    // SAFETY: Validity probe.
    assert_eq!(unsafe { IsWindow(flyout_hwnd) }, 0, "flyout destroyed");
    assert!(!hooks_installed(), "hooks removed with the last overlay");

    let events = stack.drain_events();
    assert!(events.contains(&OverlayEvent::Dismissed {
        id: flyout,
        kind: OverlayKind::Flyout,
        reason: DismissReason::OutsideClick,
    }));
    assert!(events.contains(&OverlayEvent::Dismissed {
        id: tip,
        kind: OverlayKind::Tooltip,
        reason: DismissReason::Replaced,
    }));
    assert!(events.contains(&OverlayEvent::Dismissed {
        id: tip2,
        kind: OverlayKind::Tooltip,
        reason: DismissReason::KeyPress,
    }));
    pump_pending();
    assert!(
        OWNER_NOTIFIED.with(Cell::get) > 0,
        "owner told about events"
    );

    drop(stack);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

fn open_dialog(stack: &OverlayStack, owner: HWND) -> Result<OverlayId, OverlayError> {
    let request = OverlayRequest::new(
        OverlayKind::Dialog,
        "Delete file?",
        window_rect(owner),
        OverlayPlacement::CenterInOwner,
        (360.0, 200.0),
    );
    stack.open(&request, build_fill("#F3F3F3FF"))
}

fn owner_enabled(owner: HWND) -> bool {
    // SAFETY: Query on a live window.
    unsafe { IsWindowEnabled(owner) != 0 }
}

#[test]
fn live_dialog_disables_owner_and_always_reenables_it() {
    let owner = create_owner(w!("Overlay Dialog Live Test"));
    let owner_rect = window_rect(owner);

    // Escape closes the dialog and re-enables the owner.
    let stack = OverlayStack::new(owner);
    let dialog = open_dialog(&stack, owner).expect("open dialog");
    let dialog_hwnd = stack.hwnd(dialog).expect("dialog hwnd");
    assert!(
        !owner_enabled(owner),
        "owner disabled while the dialog is open"
    );
    let placed = stack.placed(dialog).expect("dialog placed");
    assert_eq!(placed.side, OverlaySide::Center);
    let dx = (placed.rect.left - owner_rect.left) - (owner_rect.right - placed.rect.right);
    assert!(
        dx.abs() <= 1,
        "centred horizontally: {placed:?} in {owner_rect:?}"
    );
    assert_eq!(ex_style(dialog_hwnd) & WS_EX_NOACTIVATE, 0);
    assert!(matches!(
        open_dialog(&stack, owner),
        Err(OverlayError::DialogAlreadyOpen { open }) if open == dialog
    ));
    assert!(!owner_enabled(owner));
    let events = stack.escape();
    assert_eq!(
        events,
        vec![OverlayEvent::Dismissed {
            id: dialog,
            kind: OverlayKind::Dialog,
            reason: DismissReason::Escape,
        }]
    );
    assert!(owner_enabled(owner), "owner re-enabled on close");
    // SAFETY: Validity probe.
    assert_eq!(unsafe { IsWindow(dialog_hwnd) }, 0);

    // Dropping the stack with the dialog open re-enables the owner.
    let _ = open_dialog(&stack, owner).expect("reopen dialog");
    assert!(!owner_enabled(owner));
    drop(stack);
    assert!(owner_enabled(owner), "owner re-enabled on drop");

    // A panic while the dialog is open still re-enables the owner.
    let result = std::panic::catch_unwind(|| {
        let stack = OverlayStack::new(owner);
        let _ = open_dialog(&stack, owner).expect("open dialog");
        assert!(!owner_enabled(owner));
        panic!("dialog content panicked");
    });
    assert!(result.is_err());
    assert!(owner_enabled(owner), "owner re-enabled during unwind");

    // A flyout above the dialog light-dismisses on deactivation; the dialog
    // and the disabled owner stay.
    let stack = OverlayStack::new(owner);
    let dialog = open_dialog(&stack, owner).expect("open dialog");
    let dialog_rect = stack.placed(dialog).expect("placed").rect;
    let mut combo = OverlayRequest::new(
        OverlayKind::Menu,
        "Choices",
        OverlayRect::from_origin_size(dialog_rect.left + 20, dialog_rect.top + 40, 160, 32),
        OverlayPlacement::BottomStart,
        (160.0, 120.0),
    );
    combo.parent = Some(dialog);
    combo.allow_dcomp = false;
    let menu = stack
        .open(&combo, build_fill("#FFFFFFFF"))
        .expect("open combo popup");
    let events = stack.deactivate(DismissReason::Deactivated);
    assert_eq!(events.len(), 1);
    assert!(!stack.contains(menu));
    assert!(stack.contains(dialog));
    assert!(!owner_enabled(owner));
    drop(stack);
    assert!(owner_enabled(owner));

    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

// -----------------------------------------------------------------------------
// Live COM `IUIAutomation` on an overlay HWND
// -----------------------------------------------------------------------------

fn find_by_name(
    uia: &IUIAutomation,
    root: &IUIAutomationElement,
    name: &str,
) -> IUIAutomationElement {
    let value = VARIANT::from(name);
    // SAFETY: Standard UIA property search on a live element.
    unsafe {
        let condition = uia
            .CreatePropertyCondition(UIA_NamePropertyId, &value)
            .expect("CreatePropertyCondition");
        root.FindFirst(TreeScope_Descendants, &condition)
            .unwrap_or_else(|error| panic!("FindFirst({name:?}) failed: {error}"))
    }
}

fn wait_for(log: &Arc<Mutex<Vec<SceneWireEvent>>>, pred: impl Fn(&SceneWireEvent) -> bool) -> bool {
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline {
        if log.lock().is_ok_and(|log| log.iter().any(&pred)) {
            return true;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
    false
}

#[test]
fn live_uia_overlay_button_invoke_and_status() {
    let log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
    let (ready_tx, ready_rx) = mpsc::channel::<(usize, usize)>();

    let ui_log = Arc::clone(&log);
    let ui_thread = std::thread::spawn(move || {
        OWNER_LOG.with(|slot| *slot.borrow_mut() = Some(ui_log));
        QUIT_ON_DESTROY.with(|quit| quit.set(true));
        let owner = create_owner(w!("Overlay UIA Live Test"));
        let owner_rect = window_rect(owner);
        let stack = OverlayStack::new(owner);
        let anchor =
            OverlayRect::from_origin_size(owner_rect.left + 40, owner_rect.top + 60, 120, 32);
        let mut request = OverlayRequest::new(
            OverlayKind::Flyout,
            "Overlay UIA Flyout",
            anchor,
            OverlayPlacement::BottomStart,
            (240.0, 120.0),
        );
        request.focusable = false;
        let flyout = stack
            .open(&request, |host: &mut SceneHost| {
                let s = host.scene_mut();
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-dir", "column");
                s.set_attr(root, "layout-gap", "8");
                s.set_attr(root, "layout-pad", "12,12,12,12");
                s.set_attr(root, "layout-w", "100%");
                s.set_attr(root, "layout-h", "100%");

                let status = NodeId(10);
                s.create_node(status, NodeKind::Box);
                s.set_attr(status, "layout-h", "24");
                s.set_attr(status, "a11y-role", "status");
                s.set_attr(status, "a11y-live", "polite");
                s.set_attr(status, "a11y-name", "Overlay Status");

                let button = NodeId(20);
                s.create_node(button, NodeKind::Box);
                s.set_attr(button, "layout-h", "32");
                s.set_attr(button, "a11y-role", "button");
                s.set_attr(button, "a11y-name", "Confirm");
                s.set_attr(button, "a11y-actions", "click,focus");
                s.set_attr(button, "focusable", "true");

                s.set_children(root, &[status, button]);
                s.set_root(Some(root));
            })
            .expect("open flyout");
        let flyout_hwnd = stack.hwnd(flyout).expect("flyout hwnd");
        ready_tx
            .send((owner as usize, flyout_hwnd as usize))
            .expect("send hwnds");

        let mut msg = MSG::default();
        // SAFETY: Standard message loop on this UI thread.
        unsafe {
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        drop(stack);
        OWNER_LOG.with(|slot| *slot.borrow_mut() = None);
    });

    let (owner_raw, flyout_raw) = ready_rx
        .recv_timeout(Duration::from_secs(10))
        .expect("UI thread ready");
    let owner = owner_raw as HWND;
    let flyout = flyout_raw as HWND;

    let _apartment = crate::win32::com::Apartment::mta().expect("MTA COM apartment");
    // SAFETY: Standard UIA client calls against our own test windows.
    let result = std::panic::catch_unwind(|| unsafe {
        let uia: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).expect("CUIAutomation");
        let root = uia
            .ElementFromHandle(WinRsHwnd(flyout))
            .expect("ElementFromHandle(overlay)");

        let status = find_by_name(&uia, &root, "Overlay Status");
        let live = status
            .GetCurrentPropertyValue(UIA_LiveSettingPropertyId)
            .expect("LiveSetting");
        assert_eq!(i32::try_from(&live).expect("LiveSetting i32"), 1, "Polite");

        let button = find_by_name(&uia, &root, "Confirm");
        let control_type = button
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("ControlType");
        assert_eq!(
            i32::try_from(&control_type).expect("ControlType i32"),
            UIA_ButtonControlTypeId.0
        );
        let invoke: IUIAutomationInvokePattern = button
            .GetCurrentPatternAs(UIA_InvokePatternId)
            .expect("InvokePattern");
        invoke.Invoke().expect("Invoke()");
        assert!(
            wait_for(&log, |event| event.node == 20 && event.event == "click"),
            "Invoke() on the overlay button reached the owner route, got {:?}",
            log.lock().ok()
        );
    });

    // SAFETY: Ask the UI thread to close its owner window and exit.
    unsafe {
        PostMessageW(owner, WM_CLOSE, 0, 0);
    }
    let _ = ui_thread.join();
    if let Err(payload) = result {
        std::panic::resume_unwind(payload);
    }
}

#[test]
fn unified_scene_popup_shares_overlay_class_and_non_activating_discipline() {
    use super::popup::{PopupConfig, ScenePopup};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetClassNameW, WM_LBUTTONDOWN, WM_LBUTTONUP,
    };

    fn class_name(hwnd: HWND) -> String {
        let mut buf = [0u16; 64];
        // SAFETY: `hwnd` is a live window on this thread and `buf` is writable.
        let len = unsafe { GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32) };
        String::from_utf16_lossy(&buf[..len.max(0) as usize])
    }

    let owner = create_owner(w!("Unified Overlay/Popup Test"));
    let owner_rect = window_rect(owner);
    let stack = OverlayStack::new(owner);

    // 1. Tooltip & non-focusable Flyout on OverlayStack mark SceneHost non-activating.
    let tip_req = OverlayRequest::new(
        OverlayKind::Tooltip,
        "Hint",
        OverlayRect::point(owner_rect.left + 30, owner_rect.top + 30),
        OverlayPlacement::Top,
        (120.0, 28.0),
    );
    let tip = stack
        .open(&tip_req, build_fill("#202020FF"))
        .expect("open tooltip");
    let tip_hwnd = stack.hwnd(tip).expect("tip hwnd");
    assert_eq!(class_name(tip_hwnd), "RocSceneOverlay");
    assert_eq!(
        stack.with_host(tip, |host| host.is_non_activating()),
        Some(true),
        "Tooltip overlay must set SceneHost::non_activating"
    );

    // 2. Standalone ScenePopup uses the exact same `RocSceneOverlay` class,
    //    registers with `is_overlay_window`, honors `focusable` -> `non_activating`,
    //    and routes wire-event + dismiss callbacks through `overlay_proc`.
    let clicked = Rc::new(Cell::new(false));
    let clicked_cb = Rc::clone(&clicked);
    let dismissed = Rc::new(Cell::new(None));
    let dismissed_cb = Rc::clone(&dismissed);
    let mut popup = ScenePopup::new(
        PopupConfig {
            owner,
            anchor_screen_rect: RECT {
                left: owner_rect.left + 20,
                top: owner_rect.top + 40,
                right: owner_rect.left + 180,
                bottom: owner_rect.top + 72,
            },
            desired_width_px: 160,
            desired_height_px: 80,
            gap_px: 2,
            title: "Unified Combo Popup".to_owned(),
            focusable: false,
            dark_mode: false,
            transient_backdrop: true,
            allow_dcomp: false,
        },
        Some(Box::new(move |_hwnd, _host, events| {
            if events.iter().any(|e| e.node == 2 && e.event == "click") {
                clicked_cb.set(true);
                return true;
            }
            false
        })),
        Some(Box::new(move |reason| {
            dismissed_cb.set(Some(reason));
        })),
    )
    .expect("ScenePopup::new");

    let popup_hwnd = popup.hwnd();
    assert_eq!(class_name(popup_hwnd), "RocSceneOverlay");
    assert!(is_overlay_window(popup_hwnd));
    assert!(
        popup.scene_handle().borrow_mut().is_non_activating(),
        "non-focusable ScenePopup must set SceneHost::non_activating"
    );

    {
        let mut host = popup.scene_handle().borrow_mut();
        let s = host.scene_mut();
        s.create_node(NodeId(1), NodeKind::Box);
        s.set_attr(NodeId(1), "layout-w", "100%");
        s.set_attr(NodeId(1), "layout-h", "100%");
        s.create_node(NodeId(2), NodeKind::Box);
        s.set_attr(NodeId(2), "layout-w", "100%");
        s.set_attr(NodeId(2), "layout-h", "40");
        s.set_children(NodeId(1), &[NodeId(2)]);
        s.set_root(Some(NodeId(1)));
    }
    popup.show().expect("popup.show");

    let pos = ((16u32) << 16) | 16u32;
    // SAFETY: Synchronous pointer messages to our own popup window on this UI thread.
    unsafe {
        SendMessageW(popup_hwnd, WM_LBUTTONDOWN, 1, pos as LPARAM);
        SendMessageW(popup_hwnd, WM_LBUTTONUP, 0, pos as LPARAM);
    }
    assert!(clicked.get(), "popup on_events callback must receive click");
    assert_eq!(
        dismissed.get(),
        Some(DismissReason::Programmatic),
        "returning true from on_events must dismiss popup programmatically"
    );

    popup.close(false);
    drop(popup);
    assert!(!is_overlay_window(popup_hwnd));

    drop(stack);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}
