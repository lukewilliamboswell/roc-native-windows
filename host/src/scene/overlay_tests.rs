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
    TooltipController, TooltipTiming, TooltipTrigger, TooltipUpdate, activates_on_show,
    choose_backdrop, dip_to_px, hooks_installed, is_overlay_window, overlay_window_styles,
    place_overlay_rect, route_key, route_press, tooltip_key_keeps_open,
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
fn light_dismiss_overlays_activate_only_in_the_foreground() {
    // (activating, light_dismiss, thread_is_foreground)
    assert!(activates_on_show(true, true, true));
    assert!(!activates_on_show(true, true, false));
    // Dialogs take activation even from the background.
    assert!(activates_on_show(true, false, false));
    assert!(!activates_on_show(false, false, true));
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
    let _uia_guard = super::a11y::lock_live_uia_test();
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
    let _uia_guard = super::a11y::lock_live_uia_test();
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
    let _uia_guard = super::a11y::lock_live_uia_test();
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
    let _uia_guard = super::a11y::lock_live_uia_test();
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

// =============================================================================
// OverlayBridge (`scene::overlay::bridge`) unit, live DComp, and live UIA tests
// =============================================================================

#[test]
fn bridge_parses_all_overlay_wire_attributes_and_theme_carrier() {
    use super::overlay::bridge::{
        DEFAULT_TOOLTIP_DELAY_MS, DEFAULT_TOOLTIP_RESHOW_MS, WireOverlayBackdrop,
        WireTooltipTrigger, context_menu_open_event, dismiss_reason_word, is_overlay_node,
        parse_overlay_backdrop, parse_overlay_kind, parse_overlay_placement, parse_overlay_spec,
        parse_rgba_hex,
    };
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;

    // 1. Standalone enum parsers.
    assert_eq!(parse_overlay_kind(Some("menu")), Some(OverlayKind::Menu));
    assert_eq!(
        parse_overlay_kind(Some("flyout")),
        Some(OverlayKind::Flyout)
    );
    assert_eq!(
        parse_overlay_kind(Some("tooltip")),
        Some(OverlayKind::Tooltip)
    );
    assert_eq!(
        parse_overlay_kind(Some("dialog")),
        Some(OverlayKind::Dialog)
    );
    assert_eq!(parse_overlay_kind(Some("unknown")), None);
    assert_eq!(parse_overlay_kind(None), None);

    assert_eq!(
        parse_overlay_placement(Some("bottom-start"), OverlayKind::Menu),
        OverlayPlacement::BottomStart
    );
    assert_eq!(
        parse_overlay_placement(Some("bottom"), OverlayKind::Flyout),
        OverlayPlacement::Bottom
    );
    assert_eq!(
        parse_overlay_placement(Some("top"), OverlayKind::Tooltip),
        OverlayPlacement::Top
    );
    assert_eq!(
        parse_overlay_placement(Some("right-start"), OverlayKind::Menu),
        OverlayPlacement::RightStart
    );
    assert_eq!(
        parse_overlay_placement(Some("cursor"), OverlayKind::Menu),
        OverlayPlacement::Cursor
    );
    assert_eq!(
        parse_overlay_placement(Some("center"), OverlayKind::Dialog),
        OverlayPlacement::CenterInOwner
    );
    assert_eq!(
        parse_overlay_placement(Some("auto"), OverlayKind::Menu),
        OverlayPlacement::BottomStart
    );
    assert_eq!(
        parse_overlay_placement(Some("auto"), OverlayKind::Flyout),
        OverlayPlacement::Top
    );
    assert_eq!(
        parse_overlay_placement(Some("auto"), OverlayKind::Tooltip),
        OverlayPlacement::Top
    );
    assert_eq!(
        parse_overlay_placement(Some("auto"), OverlayKind::Dialog),
        OverlayPlacement::CenterInOwner
    );

    let win11 = BackdropEnvironment {
        system_backdrops: true,
        high_contrast: false,
        transparency: true,
    };
    let hc = BackdropEnvironment {
        high_contrast: true,
        ..win11
    };
    assert_eq!(
        parse_overlay_backdrop(Some("acrylic"), OverlayKind::Menu),
        WireOverlayBackdrop::Acrylic
    );
    assert_eq!(
        parse_overlay_backdrop(Some("solid"), OverlayKind::Menu),
        WireOverlayBackdrop::Solid
    );
    assert_eq!(
        parse_overlay_backdrop(Some("smoke"), OverlayKind::Dialog),
        WireOverlayBackdrop::Smoke
    );
    assert_eq!(
        WireOverlayBackdrop::Acrylic.resolve(OverlayKind::Menu, win11),
        OverlayBackdrop::SystemTransient
    );
    assert_eq!(
        WireOverlayBackdrop::Acrylic.resolve(OverlayKind::Menu, hc),
        OverlayBackdrop::Opaque
    );
    assert_eq!(
        WireOverlayBackdrop::Solid.resolve(OverlayKind::Flyout, win11),
        OverlayBackdrop::Opaque
    );
    assert_eq!(
        WireOverlayBackdrop::Smoke.resolve(OverlayKind::Dialog, win11),
        OverlayBackdrop::Opaque
    );

    assert_eq!(parse_rgba_hex(Some("#0000004D")), Some([0, 0, 0, 0x4D]));
    assert_eq!(
        parse_rgba_hex(Some("#202020CC")),
        Some([0x20, 0x20, 0x20, 0xCC])
    );
    assert_eq!(
        parse_rgba_hex(Some("#112233")),
        Some([0x11, 0x22, 0x33, 0xFF])
    );
    assert_eq!(parse_rgba_hex(Some("invalid")), None);
    assert_eq!(parse_rgba_hex(None), None);

    assert_eq!(dismiss_reason_word(DismissReason::Escape), "escape");
    assert_eq!(
        dismiss_reason_word(DismissReason::OutsideClick),
        "outside-click"
    );
    assert_eq!(
        dismiss_reason_word(DismissReason::Deactivated),
        "deactivated"
    );
    assert_eq!(dismiss_reason_word(DismissReason::KeyPress), "key-press");
    assert_eq!(dismiss_reason_word(DismissReason::Replaced), "replaced");
    assert_eq!(
        dismiss_reason_word(DismissReason::ParentDismissed),
        "parent-dismissed"
    );
    assert_eq!(
        dismiss_reason_word(DismissReason::DpiChanged),
        "dpi-changed"
    );
    assert_eq!(dismiss_reason_word(DismissReason::CloseRequest), "close");
    assert_eq!(
        dismiss_reason_word(DismissReason::Programmatic),
        "programmatic"
    );

    // 2. Wire tree parsing across all four overlay kinds + overlay-theme carrier + context menu helper.
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    // Menu (dark via paint-shadow)
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("menu"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("bottom-start"))
        .attr(1, "overlay-backdrop", Some("acrylic"))
        .attr(1, "overlay-dismiss-on-outside", Some("true"))
        .attr(1, "overlay-modal", Some("false"))
        .attr(1, "paint-shadow", Some("flyout-dark"))
        .attr(1, "a11y-name", Some("File Menu"));

    // Flyout (fallback title via `title` attr, explicit non-dismiss)
    c.element(2, 0, 0, "prim-box")
        .attr(2, "overlay-kind", Some("flyout"))
        .attr(2, "overlay-open", Some("false"))
        .attr(2, "overlay-placement", Some("auto"))
        .attr(2, "overlay-backdrop", Some("solid"))
        .attr(2, "overlay-dismiss-on-outside", Some("false"))
        .attr(2, "title", Some("Inspector"));

    // Tooltip (controlled, custom delays)
    c.element(3, 0, 0, "prim-box")
        .attr(3, "overlay-kind", Some("tooltip"))
        .attr(3, "overlay-open", Some("true"))
        .attr(3, "overlay-placement", Some("top"))
        .attr(3, "tooltip-trigger", Some("controlled"))
        .attr(3, "tooltip-delay-ms", Some("500"))
        .attr(3, "tooltip-reshow-ms", Some("250"))
        .attr(3, "tooltip-hide-ms", Some("83"))
        .attr(3, "a11y-name", Some("Save (Ctrl+S)"));

    // Dialog with zero-sized `spec-kind="overlay-theme"` child overriding light defaults to dark HC
    c.element(4, 0, 0, "prim-box")
        .attr(4, "overlay-kind", Some("dialog"))
        .attr(4, "overlay-open", Some("true"))
        .attr(4, "overlay-placement", Some("center"))
        .attr(4, "overlay-backdrop", Some("smoke"))
        .attr(4, "overlay-dismiss-on-outside", Some("false"))
        .attr(4, "overlay-modal", Some("true"))
        .attr(4, "overlay-smoke", Some("#0000004D"))
        .attr(4, "a11y-name", Some("Delete file?"))
        .element(5, 4, 0, "prim-box")
        .attr(5, "spec-kind", Some("overlay-theme"))
        .attr(5, "overlay-dark", Some("true"))
        .attr(5, "overlay-backdrop", Some("solid"))
        .attr(5, "overlay-smoke", Some("#202020CC"));

    // Context menu wrapper (`spec-kind="context-menu"`) with content child and cursor menu
    c.element(10, 0, 0, "prim-box")
        .attr(10, "spec-kind", Some("context-menu"))
        .element(11, 10, 0, "prim-box")
        .element(12, 11, 0, "prim-text")
        .element(13, 10, 0, "prim-box")
        .attr(13, "overlay-kind", Some("menu"))
        .attr(13, "overlay-open", Some("false"))
        .attr(13, "overlay-placement", Some("cursor"));

    c.apply(&mut tree).expect("apply wire tree");

    let k1 = tree.key(1).unwrap();
    let k2 = tree.key(2).unwrap();
    let k3 = tree.key(3).unwrap();
    let k4 = tree.key(4).unwrap();
    let k11 = tree.key(11).unwrap();
    let k12 = tree.key(12).unwrap();
    let k13 = tree.key(13).unwrap();

    assert!(is_overlay_node(&tree, k1));
    assert!(!is_overlay_node(&tree, k11));

    let menu = parse_overlay_spec(&tree, k1).expect("menu spec");
    assert_eq!(menu.kind, OverlayKind::Menu);
    assert!(menu.open);
    assert_eq!(menu.placement, OverlayPlacement::BottomStart);
    assert_eq!(menu.backdrop, WireOverlayBackdrop::Acrylic);
    assert!(menu.dismiss_on_outside);
    assert!(!menu.modal);
    assert!(menu.dark);
    assert_eq!(menu.title, "File Menu");
    assert_eq!(menu.tooltip_trigger, WireTooltipTrigger::Automatic);
    assert_eq!(menu.tooltip_delay_ms, DEFAULT_TOOLTIP_DELAY_MS);
    assert_eq!(menu.tooltip_reshow_ms, DEFAULT_TOOLTIP_RESHOW_MS);

    let flyout = parse_overlay_spec(&tree, k2).expect("flyout spec");
    assert_eq!(flyout.kind, OverlayKind::Flyout);
    assert!(!flyout.open);
    assert_eq!(flyout.placement, OverlayPlacement::Top);
    assert_eq!(flyout.backdrop, WireOverlayBackdrop::Solid);
    assert!(!flyout.dismiss_on_outside);
    assert!(!flyout.modal);
    assert_eq!(flyout.title, "Inspector");

    let tip = parse_overlay_spec(&tree, k3).expect("tooltip spec");
    assert_eq!(tip.kind, OverlayKind::Tooltip);
    assert!(tip.open);
    assert_eq!(tip.placement, OverlayPlacement::Top);
    assert!(!tip.dismiss_on_outside);
    assert_eq!(tip.tooltip_trigger, WireTooltipTrigger::Controlled);
    assert_eq!(tip.tooltip_delay_ms, 500);
    assert_eq!(tip.tooltip_reshow_ms, 250);
    assert_eq!(tip.tooltip_hide_ms, 83);
    assert_eq!(tip.title, "Save (Ctrl+S)");

    let dialog = parse_overlay_spec(&tree, k4).expect("dialog spec");
    assert_eq!(dialog.kind, OverlayKind::Dialog);
    assert!(dialog.open);
    assert_eq!(dialog.placement, OverlayPlacement::CenterInOwner);
    assert_eq!(dialog.backdrop, WireOverlayBackdrop::Solid);
    assert!(!dialog.dismiss_on_outside);
    assert!(dialog.modal);
    assert!(dialog.dark);
    assert_eq!(dialog.smoke, Some([0x20, 0x20, 0x20, 0xCC]));
    assert_eq!(dialog.title, "Delete file?");

    // Right-clicking deeply inside `spec-kind="context-menu"` resolves to the cursor menu child.
    let ev = context_menu_open_event(&tree, k12).expect("context menu open event");
    assert_eq!(
        ev,
        SceneWireEvent {
            node: k13,
            event: "overlay-open-request",
            payload: String::new(),
        }
    );
    assert!(context_menu_open_event(&tree, k1).is_none());
}

#[test]
fn bridge_sync_opens_reuses_nests_submenus_and_closes_cleanly() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use windows_sys::Win32::UI::WindowsAndMessaging::WM_KEYDOWN;

    let owner = create_owner(w!("OverlayBridge Nesting Test"));
    let owner_rect = window_rect(owner);
    let mut bridge = OverlayBridge::new(owner);
    bridge.set_allow_dcomp(false);

    let mut tree = WireTree::new();
    let mut c = Commands::new();
    // Root menu (id 1) with an item (id 2) hosting a nested submenu (id 3)
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("menu"))
        .attr(1, "overlay-open", Some("false"))
        .attr(1, "overlay-placement", Some("bottom-start"))
        .attr(1, "a11y-name", Some("Root Menu"))
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("180"))
        .attr(1, "fill", Some("#F9F9F9FF"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "layout-h", Some("32"))
        .element(3, 2, 0, "prim-box")
        .attr(3, "overlay-kind", Some("menu"))
        .attr(3, "overlay-open", Some("false"))
        .attr(3, "overlay-placement", Some("right-start"))
        .attr(3, "a11y-name", Some("Export Submenu"))
        .attr(3, "layout-dir", Some("column"))
        .attr(3, "layout-w", Some("160"))
        .attr(3, "fill", Some("#F9F9F9FF"))
        .element(4, 3, 0, "prim-box")
        .attr(4, "layout-h", Some("32"));
    c.apply(&mut tree).expect("apply initial tree");

    let root_key = tree.key(1).unwrap();
    let sub_key = tree.key(3).unwrap();
    let button_anchor = RECT {
        left: owner_rect.left + 20,
        top: owner_rect.top + 40,
        right: owner_rect.left + 140,
        bottom: owner_rect.top + 72,
    };

    // Initially closed.
    bridge
        .sync_from_wire(&tree, &[root_key, sub_key], |_| Some(button_anchor), 1.0)
        .expect("sync closed");
    assert_eq!(bridge.open_count(), 0);
    assert!(!bridge.is_open(root_key));

    // Open root menu.
    let mut c = Commands::new();
    c.attr(1, "overlay-open", Some("true"));
    c.apply(&mut tree).expect("open root");
    bridge
        .sync_from_wire(&tree, &[root_key, sub_key], |_| Some(button_anchor), 1.0)
        .expect("sync open root");
    assert_eq!(bridge.open_count(), 1);
    assert!(bridge.is_open(root_key));
    let root_hwnd = bridge.active_overlay_hwnd(root_key).expect("root hwnd");
    let root_id = bridge.active_overlay_id(root_key).expect("root id");
    assert!(bridge.active_overlay_host(root_key).is_some());
    assert!(bridge.active_overlay_host_mut(root_key).is_some());

    // Updating content while open reuses the exact same HWND.
    let mut c = Commands::new();
    c.attr(1, "a11y-name", Some("Updated Root Menu"));
    c.apply(&mut tree).expect("update root");
    bridge
        .sync_from_wire(&tree, &[root_key, sub_key], |_| Some(button_anchor), 1.0)
        .expect("resync root");
    assert_eq!(bridge.active_overlay_hwnd(root_key), Some(root_hwnd));
    assert_eq!(
        bridge
            .active_overlay_spec(root_key)
            .map(|s| s.title.as_str()),
        Some("Updated Root Menu")
    );

    // Open nested submenu: parent-child stacking is established in OverlayStack.
    let mut c = Commands::new();
    c.attr(3, "overlay-open", Some("true"));
    c.apply(&mut tree).expect("open submenu");
    // Pass `sub_key` BEFORE `root_key` to verify topological parent-before-child sorting.
    bridge
        .sync_from_wire(
            &tree,
            &[sub_key, root_key],
            |k| (k == root_key).then_some(button_anchor),
            1.0,
        )
        .expect("sync submenu");
    assert_eq!(bridge.open_count(), 2);
    assert!(bridge.is_open(sub_key));
    let sub_id = bridge.active_overlay_id(sub_key).expect("sub id");
    assert_eq!(
        bridge.stack().entry_parent(sub_id),
        Some(root_id),
        "nested submenu must stack as child of root menu"
    );

    // Pressing Escape dismisses ONLY the submenu first and produces `overlay-dismiss`.
    assert!(bridge.handle_owner_message(WM_KEYDOWN, VK_ESCAPE as WPARAM, 0));
    assert!(!bridge.is_open(sub_key));
    assert!(bridge.is_open(root_key));
    assert_eq!(bridge.open_count(), 1);
    let events = bridge.drain_events();
    assert_eq!(
        events,
        vec![SceneWireEvent {
            node: sub_key,
            event: "overlay-dismiss",
            payload: "escape".to_owned(),
        }]
    );

    // Reopen submenu, then flip root `overlay-open` to `"false"` -> both close with NO spurious dismiss events.
    bridge
        .sync_from_wire(
            &tree,
            &[root_key, sub_key],
            |k| (k == root_key).then_some(button_anchor),
            1.0,
        )
        .expect("reopen submenu");
    assert_eq!(bridge.open_count(), 2);
    let mut c = Commands::new();
    c.attr(1, "overlay-open", Some("false"))
        .attr(3, "overlay-open", Some("false"));
    c.apply(&mut tree).expect("close both");
    bridge
        .sync_from_wire(&tree, &[root_key, sub_key], |_| Some(button_anchor), 1.0)
        .expect("sync closed both");
    assert_eq!(bridge.open_count(), 0);
    assert!(
        bridge.drain_events().is_empty(),
        "programmatic close from wire must not emit overlay-dismiss"
    );

    // Reopen root, then remove it from `WireTree` -> closes cleanly.
    let mut c = Commands::new();
    c.attr(1, "overlay-open", Some("true"));
    c.apply(&mut tree).expect("reopen root");
    bridge
        .sync_from_wire(&tree, &[root_key], |_| Some(button_anchor), 1.0)
        .expect("sync reopen");
    assert_eq!(bridge.open_count(), 1);
    let mut c = Commands::new();
    c.remove(1);
    c.apply(&mut tree).expect("remove root");
    bridge
        .sync_from_wire(&tree, &[], |_| Some(button_anchor), 1.0)
        .expect("sync after remove");
    assert_eq!(bridge.open_count(), 0);

    // `dismiss_all` clears everything cleanly.
    bridge.dismiss_all();
    assert_eq!(bridge.open_count(), 0);

    drop(bridge);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

#[test]
fn bridge_live_dcomp_menu_renders_clicks_items_and_dismisses() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::{OVERLAY_TOOLTIP_TIMER_ID, OverlayBridge};
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_KEYDOWN, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOVE, WM_TIMER,
    };

    let owner = create_owner(w!("OverlayBridge Live DComp Menu"));
    let owner_rect = window_rect(owner);
    let mut bridge = OverlayBridge::new(owner);

    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("menu"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("bottom-start"))
        .attr(1, "overlay-backdrop", Some("acrylic"))
        .attr(1, "overlay-dismiss-on-outside", Some("true"))
        .attr(1, "a11y-name", Some("Actions"))
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("180"))
        .attr(1, "fill", Some("#223344FF"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "layout-w", Some("100%"))
        .attr(2, "layout-h", Some("36"))
        .attr(2, "fill", Some("#223344FF"))
        .attr(2, "a11y-role", Some("menu-item"))
        .attr(2, "a11y-name", Some("New File"))
        .element(3, 1, 0, "prim-box")
        .attr(3, "layout-w", Some("100%"))
        .attr(3, "layout-h", Some("36"))
        .attr(3, "fill", Some("#223344FF"))
        .attr(3, "a11y-role", Some("menu-item"))
        .attr(3, "a11y-name", Some("Save"));
    c.apply(&mut tree).expect("apply menu wire tree");

    let menu_key = tree.key(1).unwrap();
    let item1_key = tree.key(2).unwrap();
    let anchor_btn = RECT {
        left: owner_rect.left + 30,
        top: owner_rect.top + 50,
        right: owner_rect.left + 150,
        bottom: owner_rect.top + 82,
    };

    bridge
        .sync_from_wire(&tree, &[menu_key], |_| Some(anchor_btn), 1.0)
        .expect("open live menu");
    assert!(bridge.is_open(menu_key));
    let menu_hwnd = bridge.active_overlay_hwnd(menu_key).expect("menu hwnd");
    assert!(is_overlay_window(menu_hwnd));

    // Verify offscreen `vello_cpu` capture renders the menu's `#223344FF` pixels.
    let (w, h, bgra) = try_capture_hwnd(menu_hwnd)
        .expect("overlay registered as SceneHost")
        .expect("vello_cpu capture");
    assert!(w >= 96 && h >= 72, "measured menu size {w}x{h}");
    let sample = ((16usize) * (w as usize) + 16) * 4;
    assert_eq!(&bgra[sample..sample + 4], &[0x44, 0x33, 0x22, 0xFF]);

    // Clicking item 1 on the live overlay window produces its `SceneWireEvent`.
    let pos = ((18u32) << 16) | 20u32;
    // SAFETY: Synchronous pointer messages to our own overlay window on this UI thread.
    unsafe {
        SendMessageW(menu_hwnd, WM_LBUTTONDOWN, 1, pos as LPARAM);
        SendMessageW(menu_hwnd, WM_LBUTTONUP, 0, pos as LPARAM);
    }
    let click_events = bridge.drain_events();
    assert!(
        click_events
            .iter()
            .any(|ev| ev.node == item1_key && ev.event == "click"),
        "expected click on item1 ({item1_key}), got {click_events:?}"
    );

    // Pressing Escape dismisses the menu and produces `overlay-dismiss` ("escape").
    assert!(bridge.handle_owner_message(WM_KEYDOWN, VK_ESCAPE as WPARAM, 0));
    assert!(!bridge.is_open(menu_key));
    let escape_events = bridge.drain_events();
    assert_eq!(
        escape_events,
        vec![SceneWireEvent {
            node: menu_key,
            event: "overlay-dismiss",
            payload: "escape".to_owned(),
        }]
    );

    // Reopen menu and test outside click via `handle_owner_message`.
    bridge
        .sync_from_wire(&tree, &[menu_key], |_| Some(anchor_btn), 1.0)
        .expect("reopen menu");
    assert!(bridge.is_open(menu_key));

    // Outside click near owner's bottom-right (well away from menu and anchor) dismisses & consumes.
    let far_client_lparam = (((380u32) << 16) | 520u32) as LPARAM;
    assert!(bridge.handle_owner_message(WM_LBUTTONDOWN, 1, far_client_lparam));
    assert!(!bridge.is_open(menu_key));
    let outside_events = bridge.drain_events();
    assert_eq!(
        outside_events,
        vec![SceneWireEvent {
            node: menu_key,
            event: "overlay-dismiss",
            payload: "outside-click".to_owned(),
        }]
    );

    // Reopen and verify owner `WM_MOVE` dismisses light-dismiss menu cleanly.
    bridge
        .sync_from_wire(&tree, &[menu_key], |_| Some(anchor_btn), 1.0)
        .expect("reopen menu for move");
    assert!(!bridge.handle_owner_message(WM_MOVE, 0, 0));
    assert!(!bridge.is_open(menu_key));
    let move_events = bridge.drain_events();
    assert_eq!(
        move_events,
        vec![SceneWireEvent {
            node: menu_key,
            event: "overlay-dismiss",
            payload: "deactivated".to_owned(),
        }]
    );

    // Tooltip timer message is claimed cleanly by `handle_owner_message`.
    assert!(bridge.handle_owner_message(WM_TIMER, OVERLAY_TOOLTIP_TIMER_ID, 0));

    drop(bridge);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

#[test]
fn bridge_live_modal_dialog_disables_owner_and_handles_close_and_drop() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;

    let owner = create_owner(w!("OverlayBridge Modal Dialog Test"));
    assert!(owner_enabled(owner));

    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("dialog"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("center"))
        .attr(1, "overlay-backdrop", Some("smoke"))
        .attr(1, "overlay-dismiss-on-outside", Some("false"))
        .attr(1, "overlay-modal", Some("true"))
        .attr(1, "overlay-smoke", Some("#0000004D"))
        .attr(1, "a11y-name", Some("Confirm Delete"))
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("360"))
        .attr(1, "layout-h", Some("200"))
        .attr(1, "fill", Some("#F3F3F3FF"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("overlay-theme"))
        .attr(2, "overlay-dark", Some("false"))
        .attr(2, "overlay-smoke", Some("#0000004D"));
    c.apply(&mut tree).expect("apply dialog tree");
    let dialog_key = tree.key(1).unwrap();

    // 1. Open dialog -> owner disabled; WM_CLOSE -> `overlay-dismiss` ("close") + owner re-enabled.
    let mut bridge = OverlayBridge::new(owner);
    bridge.set_allow_dcomp(false);
    bridge
        .sync_from_wire(&tree, &[dialog_key], |_| None, 1.0)
        .expect("open dialog");
    assert!(bridge.is_open(dialog_key));
    assert!(
        !owner_enabled(owner),
        "owner HWND must be disabled while modal dialog is open"
    );
    let dialog_hwnd = bridge.active_overlay_hwnd(dialog_key).expect("dialog hwnd");
    // SAFETY: Synchronous WM_CLOSE to our own live dialog window.
    unsafe {
        SendMessageW(dialog_hwnd, WM_CLOSE, 0, 0);
    }
    assert!(
        owner_enabled(owner),
        "owner HWND must be re-enabled after WM_CLOSE"
    );
    let close_events = bridge.drain_events();
    assert_eq!(
        close_events,
        vec![SceneWireEvent {
            node: dialog_key,
            event: "overlay-dismiss",
            payload: "close".to_owned(),
        }]
    );
    assert_eq!(bridge.open_count(), 0);

    // 2. Reopen dialog -> flip `overlay-open` to `"false"` -> owner re-enabled, no spurious dismiss.
    bridge
        .sync_from_wire(&tree, &[dialog_key], |_| None, 1.0)
        .expect("reopen dialog");
    assert!(!owner_enabled(owner));
    let mut c = Commands::new();
    c.attr(1, "overlay-open", Some("false"));
    c.apply(&mut tree).expect("flip dialog closed");
    bridge
        .sync_from_wire(&tree, &[dialog_key], |_| None, 1.0)
        .expect("sync closed dialog");
    assert!(
        owner_enabled(owner),
        "owner HWND must be re-enabled when overlay-open flips to false"
    );
    assert_eq!(bridge.open_count(), 0);
    assert!(bridge.drain_events().is_empty());

    // 3. Reopen dialog -> drop bridge -> owner re-enabled on Drop.
    let mut c = Commands::new();
    c.attr(1, "overlay-open", Some("true"));
    c.apply(&mut tree).expect("flip dialog open");
    bridge
        .sync_from_wire(&tree, &[dialog_key], |_| None, 1.0)
        .expect("reopen dialog before drop");
    assert!(!owner_enabled(owner));
    drop(bridge);
    assert!(
        owner_enabled(owner),
        "owner HWND must be re-enabled when OverlayBridge drops"
    );

    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

#[test]
fn bridge_live_uia_menu_item_invoke() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use windows::Win32::UI::Accessibility::UIA_MenuItemControlTypeId;

    let log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
    let (ready_tx, ready_rx) = mpsc::channel::<(usize, usize, usize)>();

    let ui_log = Arc::clone(&log);
    let ui_thread = std::thread::spawn(move || {
        QUIT_ON_DESTROY.with(|quit| quit.set(true));
        let owner = create_owner(w!("OverlayBridge UIA Live Test"));
        let owner_rect = window_rect(owner);
        let mut bridge = OverlayBridge::new(owner);
        bridge.set_allow_dcomp(false);

        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "overlay-kind", Some("menu"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("bottom-start"))
            .attr(1, "a11y-role", Some("menu"))
            .attr(1, "a11y-name", Some("Export Menu"))
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("200"))
            .attr(1, "fill", Some("#F9F9F9FF"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "layout-w", Some("100%"))
            .attr(2, "layout-h", Some("32"))
            .attr(2, "a11y-role", Some("menu-item"))
            .attr(2, "a11y-name", Some("Export PDF"))
            .attr(2, "a11y-actions", Some("click,focus"))
            .attr(2, "focusable", Some("true"));
        c.apply(&mut tree).expect("apply UIA menu tree");

        let menu_key = tree.key(1).unwrap();
        let item_key = tree.key(2).unwrap();
        let anchor = RECT {
            left: owner_rect.left + 40,
            top: owner_rect.top + 60,
            right: owner_rect.left + 160,
            bottom: owner_rect.top + 92,
        };
        bridge
            .sync_from_wire(&tree, &[menu_key], |_| Some(anchor), 1.0)
            .expect("sync UIA menu");
        let menu_hwnd = bridge.active_overlay_hwnd(menu_key).expect("menu hwnd");

        ready_tx
            .send((owner as usize, menu_hwnd as usize, item_key))
            .expect("send UIA handles");

        let mut msg = MSG::default();
        // SAFETY: Standard message loop on this UI thread.
        unsafe {
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
                let drained = bridge.drain_events();
                if !drained.is_empty()
                    && let Ok(mut guard) = ui_log.lock()
                {
                    guard.extend(drained);
                }
            }
        }
        drop(bridge);
    });

    let (owner_raw, menu_raw, item_key) = ready_rx
        .recv_timeout(Duration::from_secs(10))
        .expect("UI thread ready");
    let owner = owner_raw as HWND;
    let menu_hwnd = menu_raw as HWND;

    let _apartment = crate::win32::com::Apartment::mta().expect("MTA COM apartment");
    // SAFETY: Standard UIA client calls against our own test windows.
    let result = std::panic::catch_unwind(|| unsafe {
        let uia: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).expect("CUIAutomation");
        let root = uia
            .ElementFromHandle(WinRsHwnd(menu_hwnd))
            .expect("ElementFromHandle(overlay)");

        let item = find_by_name(&uia, &root, "Export PDF");
        let control_type = item
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("ControlType");
        assert_eq!(
            i32::try_from(&control_type).expect("ControlType i32"),
            UIA_MenuItemControlTypeId.0
        );
        let invoke: IUIAutomationInvokePattern = item
            .GetCurrentPatternAs(UIA_InvokePatternId)
            .expect("InvokePattern");
        invoke.Invoke().expect("Invoke()");
        assert!(
            wait_for(&log, |event| event.node == item_key
                && event.event == "click"),
            "Invoke() on OverlayBridge menu item must drain as SceneWireEvent, got {:?}",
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
fn bridge_live_uia_focus_bookmark_controller_for_and_lifecycle_events() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::SceneHandle;
    use super::a11y::{A11yShell, handle_wm_getobject_for_hwnd, is_placeholder};
    use super::overlay::bridge::OverlayBridge;
    use crate::win32::SCENE_A11Y_ACTION;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use windows::Win32::UI::Accessibility::{
        IUIAutomationEventHandler, IUIAutomationEventHandler_Impl, TreeScope_Subtree, UIA_EVENT_ID,
        UIA_MenuClosedEventId, UIA_MenuOpenedEventId, UIA_Window_WindowClosedEventId,
        UIA_Window_WindowOpenedEventId,
    };
    use windows::core::{Ref, Result as WinResult, implement};
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_APP, WM_GETOBJECT, WM_KEYDOWN, WM_PAINT};

    const WM_RUN_OVERLAY_CMD: u32 = WM_APP + 193;
    const OWNER_SCENE_CLASS: *const u16 = w!("RocOverlayUiaContinuityOwner");

    #[implement(IUIAutomationEventHandler)]
    struct LifecycleCollector {
        events: Arc<Mutex<Vec<UIA_EVENT_ID>>>,
    }

    #[allow(non_snake_case)]
    impl IUIAutomationEventHandler_Impl for LifecycleCollector_Impl {
        fn HandleAutomationEvent(
            &self,
            _sender: Ref<IUIAutomationElement>,
            eventid: UIA_EVENT_ID,
        ) -> WinResult<()> {
            if let Ok(mut guard) = self.events.lock() {
                guard.push(eventid);
            }
            Ok(())
        }
    }

    type OverlayCmdFn = Box<dyn FnOnce(&SceneHandle, &mut OverlayBridge, &mut WireTree) + Send>;
    type OverlayCmd = (OverlayCmdFn, mpsc::Sender<std::thread::Result<()>>);
    type OwnerTestState = (
        SceneHandle,
        OverlayBridge,
        WireTree,
        Arc<Mutex<Vec<OverlayCmd>>>,
    );

    thread_local! {
        static TEST_OWNER_STATE: RefCell<Option<OwnerTestState>> =
            const { RefCell::new(None) };
    }

    unsafe extern "system" fn owner_scene_wndproc(
        hwnd: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        if message == WM_GETOBJECT
            && let Some(deferred) = handle_wm_getobject_for_hwnd(hwnd, wparam, lparam)
        {
            return deferred.into_lresult();
        }
        if message == WM_PAINT
            && let Some(host) = lookup_host(hwnd)
        {
            let (a11y, anns) = match host.try_borrow_mut() {
                Ok(mut h) => {
                    let _ = h.handle_wm_paint();
                    if is_placeholder(hwnd) {
                        (h.sync_a11y(), h.take_pending_announcements())
                    } else {
                        (None, Vec::new())
                    }
                }
                Err(_) => (None, Vec::new()),
            };
            if let Some(ev) = a11y {
                ev.raise();
            }
            A11yShell::raise_pending_announcements(anns);
            return 0;
        }
        if message == SCENE_A11Y_ACTION
            && let Some(host) = lookup_host(hwnd)
        {
            let (a11y, anns) = match host.try_borrow_mut() {
                Ok(mut h) => {
                    let (_, a11y) = h.handle_message(message, wparam, lparam);
                    (a11y, h.take_pending_announcements())
                }
                Err(_) => {
                    // SAFETY: Re-post while busy.
                    unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                    return 0;
                }
            };
            if let Some(ev) = a11y {
                ev.raise();
            }
            A11yShell::raise_pending_announcements(anns);
            return 0;
        }
        if message == WM_RUN_OVERLAY_CMD {
            let cmds: Vec<OverlayCmd> = TEST_OWNER_STATE.with(|slot| {
                let borrow = slot.borrow();
                let Some((_, _, _, queue)) = borrow.as_ref() else {
                    return Vec::new();
                };
                queue
                    .lock()
                    .map(|mut g| g.drain(..).collect())
                    .unwrap_or_default()
            });
            for (cmd, done) in cmds {
                let mut entry = TEST_OWNER_STATE.with(|slot| slot.borrow_mut().take());
                // Assertions cannot unwind through a Win32 window procedure.
                // Restore the owner before propagating failures to the test.
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    let (handle, bridge, tree, _) = entry.as_mut().expect("live test owner");
                    cmd(handle, bridge, tree);
                }));
                TEST_OWNER_STATE.with(|slot| {
                    *slot.borrow_mut() = entry;
                });
                let _ = done.send(result);
            }
            return 0;
        }
        if message == WM_CLOSE {
            TEST_OWNER_STATE.with(|slot| {
                if let Some((_, ref mut bridge, _, _)) = *slot.borrow_mut() {
                    bridge.dismiss_all();
                }
            });
            // SAFETY: Destroy our own test owner window.
            unsafe { DestroyWindow(hwnd) };
            return 0;
        }
        if message == WM_DESTROY {
            TEST_OWNER_STATE.with(|slot| {
                *slot.borrow_mut() = None;
            });
            // SAFETY: Exit this test thread's message loop.
            unsafe { PostQuitMessage(0) };
            return 0;
        }
        // SAFETY: Standard default window procedure.
        unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
    }

    let cmds: Arc<Mutex<Vec<OverlayCmd>>> = Arc::new(Mutex::new(Vec::new()));
    let ui_cmds = Arc::clone(&cmds);
    let (ready_tx, ready_rx) = mpsc::channel::<(usize, usize, usize, usize, usize, usize)>();

    let ui_thread = std::thread::spawn(move || {
        // SAFETY: Create a live owner window backed by `SceneHandle` + `OverlayBridge`.
        unsafe {
            let instance = GetModuleHandleW(null());
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(owner_scene_wndproc),
                hInstance: instance,
                lpszClassName: OWNER_SCENE_CLASS,
                ..WNDCLASSEXW::default()
            };
            let _ = RegisterClassExW(&wc);
            let owner = CreateWindowExW(
                0,
                OWNER_SCENE_CLASS,
                w!("Overlay UIA Continuity Owner"),
                WS_OVERLAPPEDWINDOW,
                60,
                60,
                640,
                480,
                null_mut(),
                null_mut(),
                instance,
                null(),
            );
            assert!(!owner.is_null(), "CreateWindowExW failed");

            let mut tree = WireTree::new();
            let mut c = Commands::new();
            c.element(1, 0, 0, "prim-box")
                .attr(1, "layout-dir", Some("column"))
                .attr(1, "layout-w", Some("100%"))
                .attr(1, "layout-h", Some("100%"))
                // Opener 1: Menu button hosting a child menu overlay
                .element(2, 1, 0, "prim-box")
                .attr(2, "layout-w", Some("160"))
                .attr(2, "layout-h", Some("32"))
                .attr(2, "focusable", Some("true"))
                .attr(2, "a11y-role", Some("button"))
                .attr(2, "a11y-name", Some("Theme actions"))
                .attr(2, "a11y-actions", Some("click,focus"))
                .element(3, 2, 0, "prim-box")
                .attr(3, "overlay-kind", Some("menu"))
                .attr(3, "overlay-open", Some("false"))
                .attr(3, "overlay-placement", Some("bottom-start"))
                .attr(3, "a11y-role", Some("menu"))
                .attr(3, "a11y-name", Some("Theme menu"))
                .attr(3, "layout-dir", Some("column"))
                .attr(3, "layout-w", Some("180"))
                .attr(3, "fill", Some("#F9F9F9FF"))
                .element(4, 3, 0, "prim-box")
                .attr(4, "layout-w", Some("100%"))
                .attr(4, "layout-h", Some("32"))
                .attr(4, "focusable", Some("true"))
                .attr(4, "a11y-role", Some("menu-item"))
                .attr(4, "a11y-name", Some("Light mode"))
                .attr(4, "a11y-actions", Some("click,focus"))
                // Opener 2: Dialog opener hosting a modal dialog with an autofocus second button
                .element(5, 1, 0, "prim-box")
                .attr(5, "layout-w", Some("160"))
                .attr(5, "layout-h", Some("32"))
                .attr(5, "focusable", Some("true"))
                .attr(5, "a11y-role", Some("button"))
                .attr(5, "a11y-name", Some("Open dialog"))
                .attr(5, "a11y-actions", Some("click,focus"))
                .element(6, 5, 0, "prim-box")
                .attr(6, "overlay-kind", Some("dialog"))
                .attr(6, "overlay-open", Some("false"))
                .attr(6, "overlay-placement", Some("center"))
                .attr(6, "overlay-modal", Some("true"))
                .attr(6, "a11y-role", Some("dialog"))
                .attr(6, "a11y-modal", Some("true"))
                .attr(6, "a11y-name", Some("Settings dialog"))
                .attr(6, "layout-dir", Some("column"))
                .attr(6, "layout-w", Some("320"))
                .attr(6, "layout-h", Some("180"))
                .attr(6, "fill", Some("#FFFFFFFF"))
                .element(7, 6, 0, "prim-box")
                .attr(7, "layout-w", Some("120"))
                .attr(7, "layout-h", Some("32"))
                .attr(7, "focusable", Some("true"))
                .attr(7, "a11y-role", Some("button"))
                .attr(7, "a11y-name", Some("Cancel"))
                .element(8, 6, 0, "prim-box")
                .attr(8, "layout-w", Some("120"))
                .attr(8, "layout-h", Some("32"))
                .attr(8, "focusable", Some("true"))
                .attr(8, "autofocus", Some("true"))
                .attr(8, "a11y-role", Some("button"))
                .attr(8, "a11y-name", Some("Confirm"));
            c.apply(&mut tree).expect("apply owner tree");

            let root_key = tree.key(1).unwrap();
            let menu_btn_key = tree.key(2).unwrap();
            let menu_key = tree.key(3).unwrap();
            let menu_item_key = tree.key(4).unwrap();
            let dialog_key = tree.key(6).unwrap();
            let confirm_key = tree.key(8).unwrap();

            let handle = SceneHandle::new(owner, false, "Overlay UIA Continuity Owner".to_owned());
            {
                let mut host = handle.borrow_mut();
                let _ = host.sync_wire_tree(&tree, root_key).expect("sync owner");
                let _ = host
                    .scene_mut()
                    .set_focus(Some(NodeId(menu_btn_key as u64)));
                let _ = host.present();
            }
            let mut bridge = OverlayBridge::new(owner);
            bridge.set_allow_dcomp(false);

            TEST_OWNER_STATE.with(|slot| {
                *slot.borrow_mut() = Some((handle, bridge, tree, ui_cmds));
            });

            ShowWindow(owner, SW_SHOWNOACTIVATE);
            ready_tx
                .send((
                    owner as usize,
                    menu_btn_key,
                    menu_key,
                    menu_item_key,
                    dialog_key,
                    confirm_key,
                ))
                .expect("send ready");

            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    });

    let (owner_raw, menu_btn_key, menu_key, menu_item_key, dialog_key, confirm_key) = ready_rx
        .recv_timeout(Duration::from_secs(10))
        .expect("UI thread ready");
    let owner = owner_raw as HWND;

    let run_ui = |f: OverlayCmdFn| {
        let (tx, rx) = mpsc::channel();
        if let Ok(mut guard) = cmds.lock() {
            guard.push((f, tx));
        }
        // SAFETY: Post command message to live owner window.
        unsafe { PostMessageW(owner, WM_RUN_OVERLAY_CMD, 0, 0) };
        if let Err(payload) = rx
            .recv_timeout(Duration::from_secs(5))
            .expect("timed out waiting for UI command")
        {
            std::panic::resume_unwind(payload);
        }
    };

    let lifecycle_events: Arc<Mutex<Vec<UIA_EVENT_ID>>> = Arc::new(Mutex::new(Vec::new()));
    let _apartment = crate::win32::com::Apartment::mta().expect("MTA COM apartment");
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
        let uia: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).expect("CUIAutomation");
        let desktop_root = uia.GetRootElement().expect("GetRootElement");
        let handler: IUIAutomationEventHandler = LifecycleCollector {
            events: Arc::clone(&lifecycle_events),
        }
        .into();
        for ev_id in [
            UIA_MenuOpenedEventId,
            UIA_MenuClosedEventId,
            UIA_Window_WindowOpenedEventId,
            UIA_Window_WindowClosedEventId,
        ] {
            uia.AddAutomationEventHandler(ev_id, &desktop_root, TreeScope_Subtree, None, &handler)
                .expect("AddAutomationEventHandler");
        }

        let owner_el = uia
            .ElementFromHandle(WinRsHwnd(owner))
            .expect("ElementFromHandle(owner)");
        let menu_btn = find_by_name(&uia, &owner_el, "Theme actions");

        // 1. Open menu overlay -> deterministic initial focus, ControllerFor, MenuOpened.
        let initial_menu_focus = Arc::new(Mutex::new(None));
        let focus_capture = Arc::clone(&initial_menu_focus);
        run_ui(Box::new(move |handle, bridge, tree| {
            let mut c = Commands::new();
            c.attr(3, "overlay-open", Some("true"));
            c.apply(tree).unwrap();
            let rect = handle
                .borrow_mut()
                .node_screen_rect(NodeId(menu_btn_key as u64));
            bridge
                .sync_from_wire(tree, &[menu_key, dialog_key], |_| rect, 1.0)
                .expect("open menu");
            let focused = bridge
                .active_overlay_host(menu_key)
                .and_then(|h| h.scene().focused());
            *focus_capture.lock().unwrap() = focused;
        }));
        assert_eq!(
            *initial_menu_focus.lock().unwrap(),
            Some(NodeId(menu_item_key as u64)),
            "opening menu overlay must deterministically focus first focusable item"
        );

        let deadline = Instant::now() + Duration::from_secs(4);
        let mut saw_controller = false;
        while Instant::now() < deadline {
            if let Ok(ctrl) = menu_btn.CurrentControllerFor()
                && ctrl.Length().unwrap_or(0) == 1
            {
                saw_controller = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            saw_controller,
            "open menu anchor button must expose ControllerFor pointing to menu HWND"
        );

        let deadline = Instant::now() + Duration::from_secs(4);
        while Instant::now() < deadline {
            if lifecycle_events
                .lock()
                .is_ok_and(|g| g.contains(&UIA_MenuOpenedEventId))
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            lifecycle_events
                .lock()
                .unwrap()
                .contains(&UIA_MenuOpenedEventId),
            "opening Menu overlay must raise UIA_MenuOpenedEventId"
        );

        // 2. Dismiss menu via Escape -> MenuClosed, ControllerFor cleared, FocusBookmark restored!
        let restored_focus = Arc::new(Mutex::new(None));
        let restored_capture = Arc::clone(&restored_focus);
        run_ui(Box::new(move |handle, bridge, _tree| {
            // Mutate owner scene focus away while menu is open to verify FocusBookmark restores exact node.
            {
                let mut host = handle.borrow_mut();
                let _ = host.scene_mut().set_focus(None);
            }
            assert!(bridge.handle_owner_message(WM_KEYDOWN, VK_ESCAPE as WPARAM, 0));
            *restored_capture.lock().unwrap() = handle.borrow_mut().scene().focused();
        }));
        assert_eq!(
            *restored_focus.lock().unwrap(),
            Some(NodeId(menu_btn_key as u64)),
            "dismissing menu via Escape must restore FocusBookmark to exact opener node"
        );
        let ctrl_after = menu_btn
            .CurrentControllerFor()
            .map(|a| a.Length().unwrap_or(0))
            .unwrap_or(0);
        assert_eq!(
            ctrl_after, 0,
            "ControllerFor must be cleared when menu closes"
        );
        let deadline = Instant::now() + Duration::from_secs(4);
        while Instant::now() < deadline {
            if lifecycle_events
                .lock()
                .is_ok_and(|g| g.contains(&UIA_MenuClosedEventId))
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            lifecycle_events
                .lock()
                .unwrap()
                .contains(&UIA_MenuClosedEventId),
            "closing Menu overlay must raise UIA_MenuClosedEventId"
        );

        // 3. Open modal Dialog -> autofocus="true" picks Confirm button, WindowOpened & WindowClosed fire.
        let dialog_focus = Arc::new(Mutex::new(None));
        let df_capture = Arc::clone(&dialog_focus);
        run_ui(Box::new(move |_handle, bridge, tree| {
            let mut c = Commands::new();
            c.attr(3, "overlay-open", Some("false"))
                .attr(6, "overlay-open", Some("true"));
            c.apply(tree).unwrap();
            bridge
                .sync_from_wire(tree, &[menu_key, dialog_key], |_| None, 1.0)
                .expect("open dialog");
            let focused = bridge
                .active_overlay_host(dialog_key)
                .and_then(|h| h.scene().focused());
            *df_capture.lock().unwrap() = focused;
        }));
        assert_eq!(
            *dialog_focus.lock().unwrap(),
            Some(NodeId(confirm_key as u64)),
            "opening dialog must honor autofocus=\"true\" before ShowWindow"
        );

        let deadline = Instant::now() + Duration::from_secs(4);
        while Instant::now() < deadline {
            if lifecycle_events
                .lock()
                .is_ok_and(|g| g.contains(&UIA_Window_WindowOpenedEventId))
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            lifecycle_events
                .lock()
                .unwrap()
                .contains(&UIA_Window_WindowOpenedEventId),
            "opening Dialog overlay must raise UIA_Window_WindowOpenedEventId"
        );

        let dialog_restored = Arc::new(Mutex::new(None));
        let dr_capture = Arc::clone(&dialog_restored);
        run_ui(Box::new(move |handle, bridge, tree| {
            let mut c = Commands::new();
            c.attr(6, "overlay-open", Some("false"));
            c.apply(tree).unwrap();
            bridge
                .sync_from_wire(tree, &[menu_key, dialog_key], |_| None, 1.0)
                .expect("close dialog");
            *dr_capture.lock().unwrap() = handle.borrow_mut().scene().focused();
        }));
        assert_eq!(
            *dialog_restored.lock().unwrap(),
            Some(NodeId(menu_btn_key as u64)),
            "closing modal dialog must restore FocusBookmark on owner"
        );

        let deadline = Instant::now() + Duration::from_secs(4);
        while Instant::now() < deadline {
            if lifecycle_events
                .lock()
                .is_ok_and(|g| g.contains(&UIA_Window_WindowClosedEventId))
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            lifecycle_events
                .lock()
                .unwrap()
                .contains(&UIA_Window_WindowClosedEventId),
            "closing Dialog overlay must raise UIA_Window_WindowClosedEventId"
        );

        for ev_id in [
            UIA_MenuOpenedEventId,
            UIA_MenuClosedEventId,
            UIA_Window_WindowOpenedEventId,
            UIA_Window_WindowClosedEventId,
        ] {
            let _ = uia.RemoveAutomationEventHandler(ev_id, &desktop_root, &handler);
        }
    }));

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
fn bridge_hosted_menu_with_in_scene_fallback_insets_renders_visible_items_and_text() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use super::tokens::SceneTokens;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_LBUTTONDOWN, WM_LBUTTONUP};

    let owner = create_owner(w!("OverlayBridge Hosted Menu Regression"));
    let owner_rect = window_rect(owner);
    let mut bridge = OverlayBridge::new(owner);

    // Exact wire shape emitted by `FluentOverlays.hosted_menu_surface` (`BottomStart`)
    // for `examples/fluent` -> "Theme actions", including in-scene fallback
    // `layout-pos="absolute"` + `layout-inset="100%,,,0"`, `@menu.*` tokens,
    // `hosted_menu_tree` -> `hosted_menu_panel` -> `MenuAction` + `MenuSeparator`.
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-pos", Some("absolute"))
        .attr(1, "layout-inset", Some("100%,,,0"))
        .attr(1, "layout-pad", Some("2,0,2,0"))
        .attr(1, "layout-min-w", Some("96"))
        .attr(1, "layout-min-h", Some("32"))
        .attr(1, "fill", Some("@menu.fill"))
        .attr(1, "border-color", Some("@menu.border"))
        .attr(1, "border-width", Some("1"))
        .attr(1, "radius", Some("8"))
        .attr(1, "a11y-role", Some("menu"))
        .attr(1, "overlay-kind", Some("menu"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("bottom-start"))
        .attr(1, "overlay-backdrop", Some("acrylic"))
        .attr(1, "overlay-dismiss-on-outside", Some("true"))
        .attr(1, "overlay-modal", Some("false"))
        .attr(1, "spec-kind", Some("menu"))
        .attr(1, "a11y-name", Some("Theme actions"))
        // `hosted_menu_tree` outer box -> `hosted_menu_panel` box
        .element(2, 1, 0, "prim-box")
        .element(3, 2, 0, "prim-box")
        .attr(3, "focusable", Some("true"))
        // Item 1: "Switch to Iris" + "Ctrl+1"
        .element(10, 3, 0, "prim-box")
        .attr(10, "layout-dir", Some("row"))
        .attr(10, "layout-align", Some("center"))
        .attr(10, "layout-margin", Some("2,4,2,4"))
        .attr(10, "layout-pad", Some("2,9,3,9"))
        .attr(10, "layout-min-h", Some("29"))
        .attr(10, "border-width", Some("2"))
        .attr(10, "radius", Some("4"))
        .attr(10, "hover-fill", Some("@menu.item.hover"))
        .attr(10, "pressed-fill", Some("@menu.item.pressed"))
        .attr(10, "focus-fill", Some("@menu.item.hover"))
        .attr(10, "focus-border", Some("@stroke.focus.outer"))
        .attr(10, "a11y-role", Some("menu-item"))
        .attr(10, "a11y-name", Some("Switch to Iris"))
        .attr(10, "focusable", Some("true"))
        .attr(10, "capture-pointer", Some("on-press"))
        .element(11, 10, 0, "prim-text")
        .attr(11, "layout-grow", Some("1"))
        .attr(11, "text-style", Some("body"))
        .attr(11, "text-tone", Some("primary"))
        .attr(11, "text-wrap", Some("nowrap"))
        .text(12, 11, 0, "Switch to Iris")
        .element(13, 10, 0, "prim-text")
        .attr(13, "layout-shrink", Some("0"))
        .attr(13, "layout-margin", Some("4,0,0,24"))
        .attr(13, "text-style", Some("caption"))
        .attr(13, "text-tone", Some("secondary"))
        .attr(13, "text-align", Some("end"))
        .attr(13, "text-wrap", Some("nowrap"))
        .text(14, 13, 0, "Ctrl+1")
        // Separator
        .element(20, 3, 0, "prim-box")
        .attr(20, "layout-h", Some("1"))
        .attr(20, "layout-min-h", Some("1"))
        .attr(20, "layout-shrink", Some("0"))
        .attr(20, "layout-margin", Some("1,0,1,0"))
        .attr(20, "fill", Some("@menu.separator"))
        .attr(20, "a11y-role", Some("separator"))
        // Item 2: "Reset to Windows 11 Default"
        .element(30, 3, 0, "prim-box")
        .attr(30, "layout-dir", Some("row"))
        .attr(30, "layout-align", Some("center"))
        .attr(30, "layout-margin", Some("2,4,2,4"))
        .attr(30, "layout-pad", Some("2,9,3,9"))
        .attr(30, "layout-min-h", Some("29"))
        .attr(30, "border-width", Some("2"))
        .attr(30, "radius", Some("4"))
        .attr(30, "hover-fill", Some("@menu.item.hover"))
        .attr(30, "a11y-role", Some("menu-item"))
        .attr(30, "a11y-name", Some("Reset to Windows 11 Default"))
        .attr(30, "focusable", Some("true"))
        .attr(30, "capture-pointer", Some("on-press"))
        .element(31, 30, 0, "prim-text")
        .attr(31, "layout-grow", Some("1"))
        .attr(31, "text-style", Some("body"))
        .attr(31, "text-tone", Some("primary"))
        .attr(31, "text-wrap", Some("nowrap"))
        .text(32, 31, 0, "Reset to Windows 11 Default");
    c.apply(&mut tree).expect("apply hosted menu wire tree");

    let menu_key = tree.key(1).unwrap();
    let item1_key = tree.key(10).unwrap();
    let anchor = RECT {
        left: owner_rect.left + 40,
        top: owner_rect.top + 80,
        right: owner_rect.left + 180,
        bottom: owner_rect.top + 112,
    };

    // Light mode
    bridge.set_tokens(SceneTokens::default_light());
    bridge
        .sync_from_wire(&tree, &[menu_key], |_| Some(anchor), 1.0)
        .expect("open hosted menu in light mode");
    let menu_hwnd = bridge.active_overlay_hwnd(menu_key).expect("menu hwnd");

    // Verify root is laid out at origin (0, 0), NOT pushed off-screen by `layout-inset="100%,,,0"`.
    {
        let host = bridge.active_overlay_host(menu_key).expect("overlay host");
        let root_rect = host
            .scene()
            .node(NodeId(menu_key as u64))
            .expect("menu root node")
            .abs_rect;
        assert!(
            root_rect.x0.abs() < 1.0 && root_rect.y0.abs() < 1.0,
            "overlay root must sit at (0, 0) inside its popup viewport, got {root_rect:?}"
        );
    }

    let (w, h, bgra) = try_capture_hwnd(menu_hwnd)
        .expect("overlay registered as SceneHost")
        .expect("vello_cpu capture");
    assert!(w >= 160 && h >= 64, "measured menu size {w}x{h}");

    // Surface background must be opaque `#F9F9F9FF` (not blank transparent `0x00`),
    // and menu item text must produce dark-ink pixels (`R,G,B < 140`, `A == 255`).
    let mut light_surface_px = 0usize;
    let mut dark_ink_px = 0usize;
    for px in bgra.as_chunks::<4>().0 {
        if px[3] >= 240 && px[0] >= 235 && px[1] >= 235 && px[2] >= 235 {
            light_surface_px += 1;
        }
        if px[3] >= 240 && px[0] < 140 && px[1] < 140 && px[2] < 140 {
            dark_ink_px += 1;
        }
    }
    assert!(
        light_surface_px > (w as usize * h as usize) / 2,
        "expected opaque light menu surface, got {light_surface_px} light pixels out of {} ({w}x{h})",
        w as usize * h as usize
    );
    assert!(
        dark_ink_px >= 60,
        "expected visible dark text ink pixels inside Light menu popup, got {dark_ink_px}"
    );

    // Re-syncing the already-open menu must reuse the HWND and keep the same snug size.
    bridge
        .sync_from_wire(&tree, &[menu_key], |_| Some(anchor), 1.0)
        .expect("resync hosted menu");
    let (w2, h2, _) = try_capture_hwnd(menu_hwnd)
        .expect("overlay registered as SceneHost")
        .expect("resync capture");
    assert_eq!(
        (w2, h2),
        (w, h),
        "re-syncing an already-open overlay must keep snug measured dimensions"
    );

    // Click item 1 at its rendered coordinates inside the popup.
    let item1_center = {
        let host = bridge.active_overlay_host(menu_key).expect("overlay host");
        let rect = host
            .scene()
            .node(NodeId(item1_key as u64))
            .expect("item1 node")
            .abs_rect;
        assert!(
            rect.y0 >= 0.0 && rect.y1 <= f64::from(h),
            "item1 must lie inside visible popup height {h}, got {rect:?}"
        );
        (
            ((rect.x0 + rect.x1) * 0.5).round() as u32,
            ((rect.y0 + rect.y1) * 0.5).round() as u32,
        )
    };
    let lparam = ((item1_center.1 << 16) | (item1_center.0 & 0xFFFF)) as LPARAM;
    // SAFETY: Synchronous pointer messages to our own overlay window on this UI thread.
    unsafe {
        SendMessageW(menu_hwnd, WM_LBUTTONDOWN, 1, lparam);
        SendMessageW(menu_hwnd, WM_LBUTTONUP, 0, lparam);
    }
    let events = bridge.drain_events();
    assert!(
        events
            .iter()
            .any(|ev| ev.node == item1_key && ev.event == "click"),
        "expected click on hosted menu item1 ({item1_key}), got {events:?}"
    );

    // Switch live to Dark mode -> dark surface (`#2C2C2CFF`) with bright white text pixels!
    bridge.set_tokens(SceneTokens::default_dark());
    let (dw, dh, dark_bgra) = try_capture_hwnd(menu_hwnd)
        .expect("overlay registered as SceneHost")
        .expect("dark vello_cpu capture");
    let mut dark_surface_px = 0usize;
    let mut bright_ink_px = 0usize;
    for px in dark_bgra.as_chunks::<4>().0 {
        if px[3] >= 240 && px[0] <= 64 && px[1] <= 64 && px[2] <= 64 {
            dark_surface_px += 1;
        }
        if px[3] >= 240 && px[0] >= 180 && px[1] >= 180 && px[2] >= 180 {
            bright_ink_px += 1;
        }
    }
    assert!(
        dark_surface_px > (dw as usize * dh as usize) / 2,
        "expected opaque dark menu surface, got {dark_surface_px} dark pixels"
    );
    assert!(
        bright_ink_px >= 60,
        "expected visible bright text ink pixels inside Dark menu popup, got {bright_ink_px}"
    );

    drop(bridge);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

#[test]
fn bridge_hosted_flyout_tooltip_submenu_and_context_menu_with_fallback_insets_render_visible_text()
{
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use super::tokens::SceneTokens;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;

    fn count_light_surface_and_dark_ink(bgra: &[u8]) -> (usize, usize) {
        let mut surface = 0usize;
        let mut ink = 0usize;
        for px in bgra.as_chunks::<4>().0 {
            if px[3] >= 240 && px[0] >= 235 && px[1] >= 235 && px[2] >= 235 {
                surface += 1;
            }
            if px[3] >= 240 && px[0] < 140 && px[1] < 140 && px[2] < 140 {
                ink += 1;
            }
        }
        (surface, ink)
    }

    let owner = create_owner(w!("OverlayBridge All Placements Regression"));
    let owner_rect = window_rect(owner);
    let mut bridge = OverlayBridge::new(owner);
    bridge.set_tokens(SceneTokens::default_light());

    let anchor = RECT {
        left: owner_rect.left + 80,
        top: owner_rect.top + 160,
        right: owner_rect.left + 220,
        bottom: owner_rect.top + 192,
    };

    // 1. `Top`-placed Flyout (`layout-inset=",,100%,0"` -> bottom: 100%)
    {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-pos", Some("absolute"))
            .attr(1, "layout-inset", Some(",,100%,0"))
            .attr(1, "layout-pad", Some("15,16,17,16"))
            .attr(1, "layout-min-w", Some("96"))
            .attr(1, "layout-min-h", Some("40"))
            .attr(1, "layout-max-w", Some("456"))
            .attr(1, "layout-max-h", Some("758"))
            .attr(1, "fill", Some("@menu.fill"))
            .attr(1, "border-color", Some("@menu.border"))
            .attr(1, "border-width", Some("1"))
            .attr(1, "radius", Some("8"))
            .attr(1, "clip", Some("true"))
            .attr(1, "overlay-kind", Some("flyout"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("top"))
            .attr(1, "overlay-backdrop", Some("acrylic"))
            .attr(1, "a11y-name", Some("Details Flyout"))
            .element(2, 1, 0, "prim-text")
            .attr(2, "text-style", Some("body"))
            .attr(2, "text-tone", Some("primary"))
            .text(3, 2, 0, "Flyout details content");
        c.apply(&mut tree).expect("apply flyout tree");

        let key = tree.key(1).unwrap();
        bridge
            .sync_from_wire(&tree, &[key], |_| Some(anchor), 1.0)
            .expect("open top flyout");
        let hwnd = bridge.active_overlay_hwnd(key).expect("flyout hwnd");
        let root_rect = bridge
            .active_overlay_host(key)
            .expect("flyout host")
            .scene()
            .node(NodeId(key as u64))
            .expect("flyout root")
            .abs_rect;
        assert!(
            root_rect.x0.abs() < 1.0 && root_rect.y0.abs() < 1.0,
            "top flyout root must sit at (0, 0), got {root_rect:?}"
        );
        let (w, h, bgra) = try_capture_hwnd(hwnd)
            .expect("flyout host")
            .expect("flyout capture");
        let (surface, ink) = count_light_surface_and_dark_ink(&bgra);
        assert!(
            surface > (w as usize * h as usize) / 2 && ink >= 40,
            "top flyout must render visible surface ({surface}) and dark ink ({ink}) in {w}x{h}"
        );
        bridge.dismiss_all();
    }

    // 2. `Top`-placed Tooltip (`layout-inset=",,100%,0"`, `layout-max-w="320"`)
    {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-pos", Some("absolute"))
            .attr(1, "layout-inset", Some(",,100%,0"))
            .attr(1, "layout-pad", Some("6,9,8,9"))
            .attr(1, "layout-max-w", Some("320"))
            .attr(1, "fill", Some("@tooltip.fill"))
            .attr(1, "border-color", Some("@tooltip.border"))
            .attr(1, "border-width", Some("1"))
            .attr(1, "radius", Some("4"))
            .attr(1, "overlay-kind", Some("tooltip"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("top"))
            .attr(1, "overlay-backdrop", Some("acrylic"))
            .attr(1, "tooltip-trigger", Some("controlled"))
            .attr(1, "a11y-name", Some("Save"))
            .element(2, 1, 0, "prim-text")
            .attr(2, "text-style", Some("caption"))
            .attr(2, "color", Some("@tooltip.text"))
            .text(3, 2, 0, "Save");
        c.apply(&mut tree).expect("apply tooltip tree");

        let key = tree.key(1).unwrap();
        bridge
            .sync_from_wire(&tree, &[key], |_| Some(anchor), 1.0)
            .expect("open top tooltip");
        let hwnd = bridge.active_overlay_hwnd(key).expect("tooltip hwnd");
        let (w, h, bgra) = try_capture_hwnd(hwnd)
            .expect("tooltip host")
            .expect("tooltip capture");
        assert!(
            w < 160,
            "short tooltip 'Save' must shrink-wrap snugly instead of stretching to 320px, got {w}x{h}"
        );
        let (surface, ink) = count_light_surface_and_dark_ink(&bgra);
        assert!(
            surface > (w as usize * h as usize) / 2 && ink >= 15,
            "top tooltip must render visible surface ({surface}) and dark ink ({ink}) in {w}x{h}"
        );
        bridge.dismiss_all();
    }

    // 3. `RightStart` nested submenu (`layout-inset="0,,,100%"` -> left: 100%)
    {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-pos", Some("absolute"))
            .attr(1, "layout-inset", Some("100%,,,0"))
            .attr(1, "layout-pad", Some("2,0,2,0"))
            .attr(1, "layout-min-w", Some("96"))
            .attr(1, "layout-min-h", Some("32"))
            .attr(1, "fill", Some("@menu.fill"))
            .attr(1, "border-color", Some("@menu.border"))
            .attr(1, "border-width", Some("1"))
            .attr(1, "radius", Some("8"))
            .attr(1, "overlay-kind", Some("menu"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("bottom-start"))
            .attr(1, "a11y-name", Some("Root Menu"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "layout-dir", Some("row"))
            .attr(2, "layout-pad", Some("4,12,4,12"))
            .attr(2, "layout-min-h", Some("29"))
            .element(3, 2, 0, "prim-text")
            .attr(3, "text-style", Some("body"))
            .attr(3, "text-tone", Some("primary"))
            .text(4, 3, 0, "Export")
            .element(5, 2, 0, "prim-box")
            .attr(5, "layout-dir", Some("column"))
            .attr(5, "layout-pos", Some("absolute"))
            .attr(5, "layout-inset", Some("0,,,100%"))
            .attr(5, "layout-pad", Some("2,0,2,0"))
            .attr(5, "layout-min-w", Some("96"))
            .attr(5, "layout-min-h", Some("32"))
            .attr(5, "fill", Some("@menu.fill"))
            .attr(5, "border-color", Some("@menu.border"))
            .attr(5, "border-width", Some("1"))
            .attr(5, "radius", Some("8"))
            .attr(5, "overlay-kind", Some("menu"))
            .attr(5, "overlay-open", Some("true"))
            .attr(5, "overlay-placement", Some("right-start"))
            .attr(5, "a11y-name", Some("Export Submenu"))
            .element(6, 5, 0, "prim-box")
            .attr(6, "layout-dir", Some("row"))
            .attr(6, "layout-pad", Some("4,12,4,12"))
            .attr(6, "layout-min-h", Some("29"))
            .element(7, 6, 0, "prim-text")
            .attr(7, "text-style", Some("body"))
            .attr(7, "text-tone", Some("primary"))
            .text(8, 7, 0, "Export as PNG");
        c.apply(&mut tree).expect("apply submenu tree");

        let root_key = tree.key(1).unwrap();
        let sub_key = tree.key(5).unwrap();
        bridge
            .sync_from_wire(
                &tree,
                &[root_key, sub_key],
                |k| (k == root_key).then_some(anchor),
                1.0,
            )
            .expect("open root + right-start submenu");
        let sub_hwnd = bridge.active_overlay_hwnd(sub_key).expect("submenu hwnd");
        let sub_root_rect = bridge
            .active_overlay_host(sub_key)
            .expect("submenu host")
            .scene()
            .node(NodeId(sub_key as u64))
            .expect("submenu root")
            .abs_rect;
        assert!(
            sub_root_rect.x0.abs() < 1.0 && sub_root_rect.y0.abs() < 1.0,
            "right-start submenu root must sit at (0, 0), got {sub_root_rect:?}"
        );
        let (w, h, bgra) = try_capture_hwnd(sub_hwnd)
            .expect("submenu host")
            .expect("submenu capture");
        let (surface, ink) = count_light_surface_and_dark_ink(&bgra);
        assert!(
            surface > (w as usize * h as usize) / 2 && ink >= 30,
            "right-start submenu must render visible surface ({surface}) and dark ink ({ink}) in {w}x{h}"
        );
        bridge.dismiss_all();
    }

    // 4. `Cursor`-placed Context Menu (`layout-inset="0,,,0"`)
    {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-pos", Some("absolute"))
            .attr(1, "layout-inset", Some("0,,,0"))
            .attr(1, "layout-pad", Some("2,0,2,0"))
            .attr(1, "layout-min-w", Some("96"))
            .attr(1, "layout-min-h", Some("32"))
            .attr(1, "fill", Some("@menu.fill"))
            .attr(1, "border-color", Some("@menu.border"))
            .attr(1, "border-width", Some("1"))
            .attr(1, "radius", Some("8"))
            .attr(1, "overlay-kind", Some("menu"))
            .attr(1, "overlay-open", Some("true"))
            .attr(1, "overlay-placement", Some("cursor"))
            .attr(1, "a11y-name", Some("Context Menu"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "layout-dir", Some("row"))
            .attr(2, "layout-pad", Some("4,12,4,12"))
            .attr(2, "layout-min-h", Some("29"))
            .element(3, 2, 0, "prim-text")
            .attr(3, "text-style", Some("body"))
            .attr(3, "text-tone", Some("primary"))
            .text(4, 3, 0, "Light mode");
        c.apply(&mut tree).expect("apply context menu tree");

        let key = tree.key(1).unwrap();
        bridge
            .sync_from_wire(&tree, &[key], |_| None, 1.0)
            .expect("open cursor context menu");
        let hwnd = bridge.active_overlay_hwnd(key).expect("ctx hwnd");
        let (w, h, bgra) = try_capture_hwnd(hwnd)
            .expect("ctx host")
            .expect("ctx capture");
        let (surface, ink) = count_light_surface_and_dark_ink(&bgra);
        assert!(
            surface > (w as usize * h as usize) / 2 && ink >= 25,
            "cursor context menu must render visible surface ({surface}) and dark ink ({ink}) in {w}x{h}"
        );
        bridge.dismiss_all();
    }

    drop(bridge);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}

#[test]
fn place_all_twelve_canonical_placements_and_point_anchors() {
    let anchor = OverlayRect::new(400, 400, 520, 440);
    let mut metrics = PlacementMetrics::flyout(96);
    metrics.gap_dip = 8;

    let top_start = place_overlay_rect(
        anchor,
        (200, 80),
        OverlayPlacement::TopStart,
        MONITOR,
        metrics,
    );
    assert_eq!(
        top_start.rect,
        OverlayRect::from_origin_size(400, 312, 200, 80)
    );
    assert_eq!(top_start.side, OverlaySide::Above);

    let top_end = place_overlay_rect(
        anchor,
        (200, 80),
        OverlayPlacement::TopEnd,
        MONITOR,
        metrics,
    );
    assert_eq!(
        top_end.rect,
        OverlayRect::from_origin_size(320, 312, 200, 80)
    );
    assert_eq!(top_end.side, OverlaySide::Above);

    let bottom_end = place_overlay_rect(
        anchor,
        (200, 80),
        OverlayPlacement::BottomEnd,
        MONITOR,
        metrics,
    );
    assert_eq!(
        bottom_end.rect,
        OverlayRect::from_origin_size(320, 448, 200, 80)
    );
    assert_eq!(bottom_end.side, OverlaySide::Below);

    let left_start = place_overlay_rect(
        anchor,
        (160, 80),
        OverlayPlacement::LeftStart,
        MONITOR,
        metrics,
    );
    assert_eq!(
        left_start.rect,
        OverlayRect::from_origin_size(232, 400, 160, 80)
    );
    assert_eq!(left_start.side, OverlaySide::Left);
    assert!(!left_start.flipped);

    // LeftStart flips to Right near the left monitor edge.
    let near_left = OverlayRect::new(20, 400, 80, 440);
    let flipped_left = place_overlay_rect(
        near_left,
        (160, 80),
        OverlayPlacement::LeftStart,
        MONITOR,
        metrics,
    );
    assert_eq!(
        flipped_left.rect,
        OverlayRect::from_origin_size(88, 400, 160, 80)
    );
    assert_eq!(flipped_left.side, OverlaySide::Right);
    assert!(flipped_left.flipped);

    // Vertically centred Left and Right placements.
    let left_mid = place_overlay_rect(anchor, (160, 80), OverlayPlacement::Left, MONITOR, metrics);
    assert_eq!(
        left_mid.rect,
        OverlayRect::from_origin_size(232, 380, 160, 80)
    );
    assert_eq!(left_mid.side, OverlaySide::Left);

    let right_mid =
        place_overlay_rect(anchor, (160, 80), OverlayPlacement::Right, MONITOR, metrics);
    assert_eq!(
        right_mid.rect,
        OverlayRect::from_origin_size(528, 380, 160, 80)
    );
    assert_eq!(right_mid.side, OverlaySide::Right);

    // Point anchor (0x0 rect, e.g. canvas crosshair) places cleanly around the point.
    let pt = OverlayRect::point(600, 500);
    let tip = place_overlay_rect(pt, (120, 40), OverlayPlacement::Top, MONITOR, metrics);
    assert_eq!(tip.rect, OverlayRect::from_origin_size(540, 452, 120, 40));
    assert_eq!(tip.side, OverlaySide::Above);
}

#[test]
fn manager_dialog_honors_opt_in_dismiss_on_outside() {
    let mut manager = OverlayManager::new();
    let (dialog, _) = manager
        .open_with_dismiss(
            OverlayKind::Dialog,
            None,
            OverlayRect::new(200, 200, 600, 500),
            None,
            true,
        )
        .unwrap();

    // Deactivation (Alt-Tab) keeps the dialog open even with opt-in outside click.
    assert!(manager.deactivate(DismissReason::Deactivated).is_empty());
    assert!(manager.contains(dialog));

    // Clicking inside the dialog does not dismiss it.
    let inside = manager.outside_press(300, 300);
    assert!(inside.events.is_empty());
    assert!(!inside.consume);
    assert!(manager.contains(dialog));

    // An inner popup above the dialog closes first on outside click without closing the dialog.
    let (menu, _) = manager
        .open(
            OverlayKind::Menu,
            Some(dialog),
            OverlayRect::new(250, 260, 450, 400),
            None,
        )
        .unwrap();
    let first_click = manager.outside_press(50, 50);
    assert_eq!(
        dismissed(&first_click.events),
        vec![(menu.get(), DismissReason::OutsideClick)]
    );
    assert!(first_click.consume);
    assert!(manager.contains(dialog));

    // A second click outside the dialog now dismisses the dialog itself and consumes the press.
    let second_click = manager.outside_press(50, 50);
    assert_eq!(
        dismissed(&second_click.events),
        vec![(dialog.get(), DismissReason::OutsideClick)]
    );
    assert!(second_click.consume);
    assert!(manager.is_empty());
}

#[test]
fn bridge_parses_extended_placements_gap_override_and_dialog_bounds() {
    use super::overlay::bridge::{parse_overlay_placement, parse_overlay_spec};
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;

    // Canonical 12-anchor set maps 1:1; non-canonical aliases fall back to kind default.
    assert_eq!(
        parse_overlay_placement(Some("top-start"), OverlayKind::Flyout),
        OverlayPlacement::TopStart
    );
    assert_eq!(
        parse_overlay_placement(Some("top"), OverlayKind::Flyout),
        OverlayPlacement::Top
    );
    assert_eq!(
        parse_overlay_placement(Some("top-end"), OverlayKind::Flyout),
        OverlayPlacement::TopEnd
    );
    assert_eq!(
        parse_overlay_placement(Some("bottom-start"), OverlayKind::Flyout),
        OverlayPlacement::BottomStart
    );
    assert_eq!(
        parse_overlay_placement(Some("bottom"), OverlayKind::Flyout),
        OverlayPlacement::Bottom
    );
    assert_eq!(
        parse_overlay_placement(Some("bottom-end"), OverlayKind::Flyout),
        OverlayPlacement::BottomEnd
    );
    assert_eq!(
        parse_overlay_placement(Some("left-start"), OverlayKind::Flyout),
        OverlayPlacement::LeftStart
    );
    assert_eq!(
        parse_overlay_placement(Some("left"), OverlayKind::Flyout),
        OverlayPlacement::Left
    );
    assert_eq!(
        parse_overlay_placement(Some("right-start"), OverlayKind::Flyout),
        OverlayPlacement::RightStart
    );
    assert_eq!(
        parse_overlay_placement(Some("right"), OverlayKind::Flyout),
        OverlayPlacement::Right
    );
    assert_eq!(
        parse_overlay_placement(Some("cursor"), OverlayKind::Flyout),
        OverlayPlacement::Cursor
    );
    assert_eq!(
        parse_overlay_placement(Some("center"), OverlayKind::Flyout),
        OverlayPlacement::CenterInOwner
    );
    // Reject non-canonical aliases: fall back to kind default (Menu => BottomStart).
    assert_eq!(
        parse_overlay_placement(Some("top-center"), OverlayKind::Menu),
        OverlayPlacement::BottomStart
    );
    assert_eq!(
        parse_overlay_placement(Some("bottom-center"), OverlayKind::Menu),
        OverlayPlacement::BottomStart
    );

    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("dialog"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("center"))
        .attr(1, "overlay-dismiss-on-outside", Some("true"))
        .attr(1, "overlay-min-w", Some("480"))
        .attr(1, "overlay-max-w", Some("760"))
        .attr(1, "overlay-gap-dip", Some("8"));
    c.apply(&mut tree).unwrap();
    let spec = parse_overlay_spec(&tree, tree.key(1).unwrap()).unwrap();
    assert!(spec.dismiss_on_outside);
    assert_eq!(spec.min_w_dip, Some(480.0));
    assert_eq!(spec.max_w_dip, Some(760.0));
    assert_eq!(spec.gap_dip_override, Some(8));
}

#[test]
fn bridge_dialog_clamps_to_owner_inset_traps_modal_tab_and_restores_focus() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::overlay::bridge::OverlayBridge;
    use super::overlay::owner_client_screen_rect;
    use crate::wire::Tree as WireTree;
    use crate::wire_builder::Commands;

    let owner = create_owner(w!("OverlayBridge Dialog Clamp And Focus Trap"));
    let owner_client = owner_client_screen_rect(owner).expect("owner client rect");

    let mut tree = WireTree::new();
    let mut c = Commands::new();
    // Wide dialog (min 480, max 1200) with two focusable buttons and opt-in outside dismiss.
    c.element(1, 0, 0, "prim-box")
        .attr(1, "overlay-kind", Some("dialog"))
        .attr(1, "overlay-open", Some("true"))
        .attr(1, "overlay-placement", Some("center"))
        .attr(1, "overlay-dismiss-on-outside", Some("true"))
        .attr(1, "overlay-modal", Some("true"))
        .attr(1, "overlay-min-w", Some("480"))
        .attr(1, "overlay-max-w", Some("1200"))
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("1200"))
        .attr(1, "layout-h", Some("900"))
        .attr(1, "fill", Some("#F3F3F3FF"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("dialog-body"))
        .attr(2, "layout-dir", Some("column"))
        .element(3, 2, 0, "prim-box")
        .attr(3, "focusable", Some("true"))
        .attr(3, "layout-w", Some("100"))
        .attr(3, "layout-h", Some("32"))
        .element(4, 1, 0, "prim-box")
        .attr(4, "spec-kind", Some("dialog-footer"))
        .attr(4, "layout-dir", Some("row"))
        .element(5, 4, 0, "prim-box")
        .attr(5, "focusable", Some("true"))
        .attr(5, "layout-w", Some("100"))
        .attr(5, "layout-h", Some("32"));
    c.apply(&mut tree).expect("apply dialog tree");
    let dialog_key = tree.key(1).unwrap();
    let body_btn = NodeId(tree.key(3).unwrap() as u64);
    let footer_btn = NodeId(tree.key(5).unwrap() as u64);

    let mut bridge = OverlayBridge::new(owner);
    bridge.set_allow_dcomp(false);
    bridge
        .sync_from_wire(&tree, &[dialog_key], |_| None, 1.0)
        .expect("open clamped modal dialog");
    assert!(bridge.is_open(dialog_key));
    assert!(!owner_enabled(owner));

    // Dialog must be clamped strictly inside owner_client_rect inset by 12 DIP.
    let placed = bridge
        .active_overlay_placed(dialog_key)
        .expect("placed dialog");
    assert!(
        placed.rect.width() <= owner_client.width() - 24 + 1,
        "dialog width {} must clamp to owner client {} - 24",
        placed.rect.width(),
        owner_client.width()
    );
    assert!(
        placed.rect.height() <= owner_client.height() - 24 + 1,
        "dialog height {} must clamp to owner client {} - 24",
        placed.rect.height(),
        owner_client.height()
    );

    // Initial focus lands on the body button (not the footer).
    {
        let host = bridge.active_overlay_host(dialog_key).expect("dialog host");
        assert_eq!(host.scene().focused(), Some(body_btn));
    }

    // Modal Tab cycles body -> footer -> wraps back to body; Shift+Tab wraps body -> footer.
    assert!(bridge.trap_modal_tab(false));
    assert_eq!(
        bridge
            .active_overlay_host(dialog_key)
            .unwrap()
            .scene()
            .focused(),
        Some(footer_btn)
    );
    assert!(bridge.trap_modal_tab(false));
    assert_eq!(
        bridge
            .active_overlay_host(dialog_key)
            .unwrap()
            .scene()
            .focused(),
        Some(body_btn)
    );
    assert!(bridge.trap_modal_tab(true));
    assert_eq!(
        bridge
            .active_overlay_host(dialog_key)
            .unwrap()
            .scene()
            .focused(),
        Some(footer_btn)
    );

    // Programmatic focus targeting a wire key inside the open overlay succeeds.
    assert!(bridge.focus_node_in_open_overlay(tree.key(3).unwrap()));
    assert_eq!(
        bridge
            .active_overlay_host(dialog_key)
            .unwrap()
            .scene()
            .focused(),
        Some(body_btn)
    );

    // Drain focus/blur events generated during Tab cycling, then verify outside click dismisses.
    let _ = bridge.drain_events();
    let consumed = bridge
        .stack()
        .outside_press(owner_client.left + 2, owner_client.top + 2);
    assert!(consumed);
    assert!(owner_enabled(owner));
    let events = bridge.drain_events();
    assert_eq!(
        events,
        vec![SceneWireEvent {
            node: dialog_key,
            event: "overlay-dismiss",
            payload: "outside-click".to_owned(),
        }]
    );

    drop(bridge);
    // SAFETY: Destroying our own owner window.
    unsafe {
        DestroyWindow(owner);
    }
}
