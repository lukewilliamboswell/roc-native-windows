//! Automated integration tests for the Win32 scene shell:
//! - Windows `icu.dll` word breaking (ASCII, Japanese, Chinese, emoji)
//! - Windows UI font loader & `SystemFacts` wire encoder
//! - Deterministic `vello_cpu` offscreen render (`InfoBar` + `RangeSlider` histogram + `TextField`)
//! - Wire event contract (disabled click suppression + Enter/Space synthesis)
//! - Live Windows COM `IUIAutomation` against a real `SceneHost` `HWND`

use std::collections::HashSet;
use std::ptr::{null, null_mut};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

use host_scene::{Key as SceneKey, Modifiers, NodeId, NodeKind, PointerButton, WordBreaker};
use windows::Win32::Foundation::HWND as WinRsHwnd;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::{
    CUIAutomation, IUIAutomation, IUIAutomationInvokePattern, IUIAutomationRangeValuePattern,
    IUIAutomationSelectionItemPattern, IUIAutomationTextPattern, IUIAutomationTogglePattern,
    IUIAutomationValuePattern, TextPatternRangeEndpoint_End, TextPatternRangeEndpoint_Start,
    TextUnit_Character, ToggleState_Indeterminate, ToggleState_Off, TreeScope_Descendants,
    UIA_CheckBoxControlTypeId, UIA_ComboBoxControlTypeId, UIA_ControlTypePropertyId,
    UIA_EditControlTypeId, UIA_ImageControlTypeId, UIA_InvokePatternId, UIA_IsEnabledPropertyId,
    UIA_IsPasswordPropertyId, UIA_ListControlTypeId, UIA_ListItemControlTypeId,
    UIA_LiveSettingPropertyId, UIA_NamePropertyId, UIA_ProgressBarControlTypeId,
    UIA_RadioButtonControlTypeId, UIA_RangeValuePatternId, UIA_SelectionItemPatternId,
    UIA_SliderControlTypeId, UIA_TabControlTypeId, UIA_TabItemControlTypeId, UIA_TextPatternId,
    UIA_TogglePatternId, UIA_ToolBarControlTypeId, UIA_ValuePatternId,
};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{SetFocus, VK_SPACE};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
    PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, ShowWindow,
    TranslateMessage, WM_APP, WM_CLOSE, WM_DESTROY, WM_GETOBJECT, WM_KEYDOWN, WM_KILLFOCUS,
    WM_PAINT, WM_SETFOCUS, WNDCLASSEXW, WS_OVERLAPPEDWINDOW,
};
use windows_sys::core::w;

use crate::display_preferences::DisplaySettings;
use crate::win32::SCENE_A11Y_ACTION;

use super::compositor::Compositor;
use super::fonts;
use super::icu::IcuWordBreaker;
use super::system_facts::{ContrastPalette, Rgba, SystemFacts};
use super::{SceneHandle, SceneHost, SceneWireEvent, handle_wm_getobject, lookup_host};

#[test]
fn icu_word_breaker_loads_and_segments_ascii_cjk_emoji() {
    assert!(
        IcuWordBreaker::is_icu_loaded(),
        "Windows 10 1903+/11 system icu.dll must load cleanly"
    );
    let breaker = IcuWordBreaker::new();

    // ASCII with spaces and contraction.
    let ascii = "hello world don't";
    let b1 = breaker.next_word_boundary(ascii, 0);
    assert_eq!(&ascii[..b1], "hello");
    let b2 = breaker.next_word_boundary(ascii, b1);
    assert_eq!(ascii[b1..b2].trim(), "world");
    let b3 = breaker.next_word_boundary(ascii, b2);
    assert_eq!(b3, ascii.len());
    assert_eq!(breaker.prev_word_boundary(ascii, ascii.len()), 12);
    assert_eq!(breaker.prev_word_boundary(ascii, 12), 6);
    assert_eq!(breaker.prev_word_boundary(ascii, 6), 0);

    // Japanese dictionary segmentation via system icu.dll (`日本語` | `テスト` | `入力`).
    let jp = "日本語テスト入力";
    let mut jp_segments = Vec::new();
    let mut pos = 0;
    while pos < jp.len() {
        let next = breaker.next_word_boundary(jp, pos);
        assert!(next > pos && jp.is_char_boundary(next));
        jp_segments.push(&jp[pos..next]);
        pos = next;
    }
    assert!(
        jp_segments.len() >= 2,
        "expected ICU Japanese word segmentation to split {jp:?} into multiple words, got {jp_segments:?}"
    );
    // Reverse walk must land strictly on valid UTF-8 boundaries and reach 0.
    let mut rev_pos = jp.len();
    let mut rev_steps = 0;
    while rev_pos > 0 {
        let prev = breaker.prev_word_boundary(jp, rev_pos);
        assert!(prev < rev_pos && jp.is_char_boundary(prev));
        rev_pos = prev;
        rev_steps += 1;
    }
    assert!(rev_steps >= 2);

    // Simplified Chinese segmentation.
    let zh = "中文测试输入";
    let zh_first = breaker.next_word_boundary(zh, 0);
    assert!(zh_first > 0 && zh_first < zh.len() && zh.is_char_boundary(zh_first));

    // Emoji (UTF-16 surrogate pairs) must never split multi-byte UTF-8 chars.
    let emoji = "hello 🌍🚀 world";
    let mut e_pos = 0;
    while e_pos < emoji.len() {
        let next = breaker.next_word_boundary(emoji, e_pos);
        assert!(next > e_pos && emoji.is_char_boundary(next));
        e_pos = next;
    }
    let mut e_rev = emoji.len();
    while e_rev > 0 {
        let prev = breaker.prev_word_boundary(emoji, e_rev);
        assert!(prev < e_rev && emoji.is_char_boundary(prev));
        e_rev = prev;
    }
}

#[test]
fn system_ui_fonts_load_and_detect_extended_scripts() {
    let core = fonts::core_ui_fonts();
    assert!(
        !core.is_empty(),
        "Windows Fonts directory should provide Segoe UI / Segoe UI Variable"
    );
    assert!(!fonts::needs_extended_fonts("Hello Fluent 2 123"));
    assert!(fonts::needs_extended_fonts("日本語テスト"));
    assert!(fonts::needs_extended_fonts("Hello 🌍"));
}

#[test]
fn system_facts_wire_encoding_matches_roc_contract() {
    let light = SystemFacts {
        dark: false,
        high_contrast: None,
        accent: Rgba::rgb(0x00, 0x67, 0xC0),
        custom_palette: None,
        dpi_scale: 1.0,
        reduced_motion: false,
        ui_font: "Segoe UI Variable Text".to_owned(),
    };
    assert_eq!(
        light.encode(),
        "light;off;#0067C0FF;1;false;Segoe UI Variable Text"
    );

    let hc = SystemFacts {
        dark: true,
        high_contrast: Some(ContrastPalette {
            window: Rgba::rgb(0x20, 0x20, 0x20),
            window_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            highlight: Rgba::rgb(0x8E, 0xE3, 0xF0),
            highlight_text: Rgba::rgb(0x26, 0x3B, 0x50),
            button: Rgba::rgb(0x20, 0x20, 0x20),
            button_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            hotlight: Rgba::rgb(0x75, 0xE9, 0xFC),
            gray_text: Rgba::rgb(0xA6, 0xA6, 0xA6),
        }),
        accent: Rgba {
            r: 0x12,
            g: 0x34,
            b: 0x56,
            a: 0xEE,
        },
        custom_palette: None,
        dpi_scale: 1.5,
        reduced_motion: true,
        ui_font: "Custom;100% Font".to_owned(),
    };
    assert_eq!(
        hc.encode(),
        "dark;on:#202020FF,#FFFFFFFF,#8EE3F0FF,#263B50FF,#202020FF,#FFFFFFFF,#75E9FCFF,#A6A6A6FF;#123456EE;1.5;true;Custom%3B100%25 Font"
    );

    // Verify live OS query encodes into 6 well-formed semicolon-separated fields.
    let settings = DisplaySettings::new();
    let live_wire = settings.encode_system_facts(120);
    let fields: Vec<&str> = live_wire.split(';').collect();
    assert_eq!(fields.len(), 6, "unexpected live SystemFacts: {live_wire}");
    assert!(matches!(fields[0], "light" | "dark"));
    assert!(fields[1] == "off" || fields[1].starts_with("on:"));
    assert!(fields[2].starts_with('#') && fields[2].len() == 9);
    assert_eq!(fields[3], "1.25");
    assert!(matches!(fields[4], "true" | "false"));
    assert!(!fields[5].is_empty());
}

#[test]
fn vello_cpu_offscreen_render_infobar_rangeslider_textfield_is_deterministic() {
    let mut host = SceneHost::new(null_mut(), false, "Spec Scene");
    host.ensure_fonts_for_text("Hello 日本語");
    {
        let s = host.scene_mut();

        // Root column container.
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        s.set_attr(root, "layout-dir", "column");
        s.set_attr(root, "layout-gap", "12");
        s.set_attr(root, "layout-pad", "16,16,16,16");
        s.set_attr(root, "layout-w", "480");
        s.set_attr(root, "layout-h", "320");
        s.set_attr(root, "fill", "#F3F3F3FF");

        // 1. InfoBar (`prim-box` + status badge + title/message + dismiss button).
        let infobar = NodeId(10);
        s.create_node(infobar, NodeKind::Box);
        s.set_attr(infobar, "layout-dir", "row");
        s.set_attr(infobar, "layout-gap", "10");
        s.set_attr(infobar, "layout-pad", "10,12,10,12");
        s.set_attr(infobar, "layout-align", "center");
        s.set_attr(infobar, "fill", "#E8F4FDFF");
        s.set_attr(infobar, "border-color", "#0067C0FF");
        s.set_attr(infobar, "border-width", "1");
        s.set_attr(infobar, "radius", "6");
        s.set_attr(infobar, "a11y-role", "status");
        s.set_attr(infobar, "a11y-live", "polite");

        let icon = NodeId(11);
        s.create_node(icon, NodeKind::Shape);
        s.set_attr(icon, "shape-kind", "circle");
        s.set_attr(icon, "layout-w", "16");
        s.set_attr(icon, "layout-h", "16");
        s.set_attr(icon, "fill", "#0067C0FF");

        let msg = NodeId(12);
        s.create_node(msg, NodeKind::Text);
        s.set_attr(msg, "layout-grow", "1");
        s.set_attr(msg, "font-size", "14");
        s.set_attr(msg, "color", "#1A1A1AFF");
        s.set_text(msg, "Sync complete — 42 files updated.");

        let dismiss = NodeId(13);
        s.create_node(dismiss, NodeKind::Box);
        s.set_attr(dismiss, "layout-w", "28");
        s.set_attr(dismiss, "layout-h", "28");
        s.set_attr(dismiss, "fill", "#FFFFFFCC");
        s.set_attr(dismiss, "radius", "4");
        s.set_attr(dismiss, "a11y-role", "button");
        s.set_attr(dismiss, "a11y-name", "Dismiss");

        s.set_children(infobar, &[icon, msg, dismiss]);

        // 2. RangeSlider with histogram `shape-bars` + track + two thumbs.
        let slider = NodeId(20);
        s.create_node(slider, NodeKind::Box);
        s.set_attr(slider, "layout-dir", "column");
        s.set_attr(slider, "layout-gap", "6");
        s.set_attr(slider, "layout-pad", "8,8,8,8");
        s.set_attr(slider, "fill", "#FFFFFFFF");
        s.set_attr(slider, "border-color", "#DDDDDDFF");
        s.set_attr(slider, "border-width", "1");
        s.set_attr(slider, "radius", "6");

        let histogram = NodeId(21);
        s.create_node(histogram, NodeKind::Shape);
        s.set_attr(histogram, "layout-h", "44");
        s.set_attr(histogram, "shape-kind", "bars");
        s.set_attr(
            histogram,
            "shape-bars",
            "0.0,0.6,0.18,0.4,2,#CCCCCCFF;0.2,0.2,0.18,0.8,2,#0067C0FF;0.4,0.1,0.18,0.9,2,#0067C0FF;0.6,0.35,0.18,0.65,2,#0067C0FF;0.8,0.7,0.18,0.3,2,#CCCCCCFF",
        );

        let track_row = NodeId(22);
        s.create_node(track_row, NodeKind::Box);
        s.set_attr(track_row, "layout-dir", "row");
        s.set_attr(track_row, "layout-h", "20");
        s.set_attr(track_row, "layout-align", "center");
        s.set_attr(track_row, "layout-justify", "between");

        let thumb_low = NodeId(23);
        s.create_node(thumb_low, NodeKind::Shape);
        s.set_attr(thumb_low, "shape-kind", "circle");
        s.set_attr(thumb_low, "layout-w", "18");
        s.set_attr(thumb_low, "layout-h", "18");
        s.set_attr(thumb_low, "fill", "#0067C0FF");
        s.set_attr(thumb_low, "stroke-color", "#FFFFFFFF");
        s.set_attr(thumb_low, "stroke-width", "2");

        let thumb_high = NodeId(24);
        s.create_node(thumb_high, NodeKind::Shape);
        s.set_attr(thumb_high, "shape-kind", "circle");
        s.set_attr(thumb_high, "layout-w", "18");
        s.set_attr(thumb_high, "layout-h", "18");
        s.set_attr(thumb_high, "fill", "#0067C0FF");
        s.set_attr(thumb_high, "stroke-color", "#FFFFFFFF");
        s.set_attr(thumb_high, "stroke-width", "2");

        s.set_children(track_row, &[thumb_low, thumb_high]);
        s.set_children(slider, &[histogram, track_row]);

        // 3. TextField (`prim-text-edit`).
        let field = NodeId(30);
        s.create_node(field, NodeKind::TextEdit);
        s.set_attr(field, "layout-h", "36");
        s.set_attr(field, "layout-pad", "8,10,8,10");
        s.set_attr(field, "fill", "#FFFFFFFF");
        s.set_attr(field, "border-color", "#0067C0FF");
        s.set_attr(field, "border-width", "1,1,2,1");
        s.set_attr(field, "radius", "4");
        s.set_attr(field, "color", "#1A1A1AFF");
        s.set_attr(field, "value", "Hello 日本語");
        s.set_focus(Some(field));

        s.set_children(root, &[infobar, slider, field]);
        s.set_root(Some(root));
    }

    let mut comp_a = Compositor::new(false);
    let mut comp_b = Compositor::new(false);
    let frame_a = comp_a
        .capture_rgba(host.scene_mut(), 480, 320, 1.0)
        .expect("render A");
    let frame_b = comp_b
        .capture_rgba(host.scene_mut(), 480, 320, 1.0)
        .expect("render B");

    assert_eq!(frame_a.width, 480);
    assert_eq!(frame_a.height, 320);
    assert_eq!(frame_a.pixels.len(), 480 * 320 * 4);
    assert_eq!(
        frame_a.pixels, frame_b.pixels,
        "vello_cpu offscreen capture must be byte-for-byte deterministic"
    );

    // Verify multiple distinct colors are rendered (background, InfoBar, bars, thumbs, text).
    let distinct_colors: HashSet<[u8; 4]> =
        frame_a.pixels.as_chunks::<4>().0.iter().copied().collect();
    assert!(
        distinct_colors.len() >= 12,
        "expected rich rendered scene with >= 12 distinct RGBA values, got {}",
        distinct_colors.len()
    );
}

#[test]
fn scene_host_wire_events_honor_disabled_and_enter_space_click_synthesis() {
    let mut host = SceneHost::new(null_mut(), false, "Events");
    {
        let s = host.scene_mut();
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        s.set_attr(root, "layout-dir", "column");
        s.set_attr(root, "layout-w", "300");
        s.set_attr(root, "layout-h", "200");

        let enabled_btn = NodeId(2);
        s.create_node(enabled_btn, NodeKind::Box);
        s.set_attr(enabled_btn, "layout-w", "120");
        s.set_attr(enabled_btn, "layout-h", "36");
        s.set_attr(enabled_btn, "a11y-role", "button");
        s.set_attr(enabled_btn, "focusable", "true");

        let disabled_btn = NodeId(3);
        s.create_node(disabled_btn, NodeKind::Box);
        s.set_attr(disabled_btn, "layout-w", "120");
        s.set_attr(disabled_btn, "layout-h", "36");
        s.set_attr(disabled_btn, "a11y-role", "button");
        s.set_attr(disabled_btn, "a11y-disabled", "true");
        s.set_attr(disabled_btn, "focusable", "true");

        let disabled_label = NodeId(4);
        s.create_node(disabled_label, NodeKind::Text);
        s.set_attr(disabled_label, "layout-w", "100");
        s.set_attr(disabled_label, "layout-h", "24");
        s.set_text(disabled_label, "Disabled");
        s.set_children(disabled_btn, &[disabled_label]);

        s.set_children(root, &[enabled_btn, disabled_btn]);
        s.set_root(Some(root));
        s.layout(300.0, 200.0, 1.0);
    }

    // 1. Clicking inside the disabled button's child label must NOT emit `click`.
    host.scene_mut()
        .pointer_down(20.0, 46.0, PointerButton::Primary);
    host.scene_mut()
        .pointer_up(20.0, 46.0, PointerButton::Primary);
    let events = host.drain_wire_events();
    assert!(
        !events.iter().any(|e| e.event == "click"),
        "disabled button must suppress click, got {events:?}"
    );

    // 2. Focusing enabled button and pressing Enter / Space synthesizes `click`.
    assert!(host.scene_mut().set_focus(Some(NodeId(2))));
    host.drain_wire_events();
    host.scene_mut()
        .key_down(SceneKey::Enter, Modifiers::default());
    let enter_events = host.drain_wire_events();
    assert!(
        enter_events
            .iter()
            .any(|e| e.node == 2 && e.event == "key-down" && e.payload == "Enter|"),
        "expected key-down Enter|, got {enter_events:?}"
    );
    assert!(
        enter_events
            .iter()
            .any(|e| e.node == 2 && e.event == "click"),
        "expected synthesized click on Enter for Role::Button, got {enter_events:?}"
    );

    host.scene_mut()
        .key_down(SceneKey::Space, Modifiers::default());
    let space_events = host.drain_wire_events();
    assert!(
        space_events
            .iter()
            .any(|e| e.node == 2 && e.event == "click"),
        "expected synthesized click on Space for Role::Button, got {space_events:?}"
    );

    // 3. Space synthesizes `click` on CheckBox, Switch, and Radio (and honors disabled).
    {
        let s = host.scene_mut();
        for (id, role) in [(10, "checkbox"), (11, "switch"), (12, "radio")] {
            let n = NodeId(id);
            s.create_node(n, NodeKind::Box);
            s.set_attr(n, "a11y-role", role);
            s.set_attr(n, "focusable", "true");
        }
        let disabled_group = NodeId(13);
        s.create_node(disabled_group, NodeKind::Box);
        s.set_attr(disabled_group, "a11y-disabled", "true");
        let disabled_radio = NodeId(14);
        s.create_node(disabled_radio, NodeKind::Box);
        s.set_attr(disabled_radio, "a11y-role", "radio");
        s.set_attr(disabled_radio, "focusable", "true");
        s.set_children(disabled_group, &[disabled_radio]);

        s.set_children(
            NodeId(1),
            &[
                NodeId(2),
                NodeId(3),
                NodeId(10),
                NodeId(11),
                NodeId(12),
                disabled_group,
            ],
        );
        s.layout(300.0, 200.0, 1.0);
    }

    for id in [10u64, 11, 12] {
        assert!(host.scene_mut().set_focus(Some(NodeId(id))));
        host.drain_wire_events();
        host.scene_mut()
            .key_down(SceneKey::Space, Modifiers::default());
        let evs = host.drain_wire_events();
        assert!(
            evs.iter()
                .any(|e| e.node == id as usize && e.event == "click"),
            "expected synthesized click on Space for node {id}, got {evs:?}"
        );
    }
    // Ancestor disabled must suppress Space click synthesis on Radio.
    assert!(host.scene_mut().set_focus(Some(NodeId(14))));
    host.drain_wire_events();
    host.scene_mut()
        .key_down(SceneKey::Space, Modifiers::default());
    let disabled_evs = host.drain_wire_events();
    assert!(
        !disabled_evs.iter().any(|e| e.event == "click"),
        "ancestor-disabled radio must not synthesize click on Space, got {disabled_evs:?}"
    );
}

// -----------------------------------------------------------------------------
// Live Windows COM `IUIAutomation` integration test against a real `SceneHost`
// -----------------------------------------------------------------------------

const UIA_TEST_CLASS: windows_sys::core::PCWSTR = w!("RocSceneHostUiaTestWindow");
const WM_QUERY_TEXT_SEL: u32 = WM_APP + 50;

struct UiaTestThreadState {
    events: Arc<Mutex<Vec<SceneWireEvent>>>,
    selection_reply: Arc<Mutex<Option<(usize, usize)>>>,
}

thread_local! {
    static UIA_TEST_STATE: std::cell::RefCell<Option<UiaTestThreadState>> =
        const { std::cell::RefCell::new(None) };
}

unsafe extern "system" fn uia_test_wndproc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == WM_GETOBJECT
        && let Some(deferred) = handle_wm_getobject(hwnd, wparam, lparam)
    {
        return deferred.into_lresult();
    }
    if message == WM_PAINT
        && let Some(host) = lookup_host(hwnd)
        && let Ok(mut h) = host.try_borrow_mut()
    {
        let _ = h.handle_wm_paint();
        return 0;
    }
    if matches!(
        message,
        SCENE_A11Y_ACTION | WM_KEYDOWN | WM_SETFOCUS | WM_KILLFOCUS
    ) {
        let (a11y_events, wire_events, needs_focus) = match lookup_host(hwnd) {
            Some(host) => match host.try_borrow_mut() {
                Ok(mut h) => {
                    let (_, a11y) = h.handle_message(message, wparam, lparam);
                    let wire = h.drain_wire_events();
                    let focus_req = h.take_pending_hwnd_focus();
                    (a11y, wire, focus_req)
                }
                Err(_) => (None, Vec::new(), false),
            },
            None => (None, Vec::new(), false),
        };
        if needs_focus {
            // SAFETY: Claim Win32 keyboard focus for this test window outside borrows.
            unsafe {
                SetFocus(hwnd);
            }
        }
        if let Some(ev) = a11y_events {
            ev.raise();
        }
        if !wire_events.is_empty() {
            UIA_TEST_STATE.with(|s| {
                if let Some(st) = s.borrow().as_ref()
                    && let Ok(mut log) = st.events.lock()
                {
                    log.extend(wire_events);
                }
            });
        }
        if message == SCENE_A11Y_ACTION || message == WM_KEYDOWN {
            return 0;
        }
    }
    if message == WM_QUERY_TEXT_SEL {
        let sel = lookup_host(hwnd).and_then(|host| {
            host.try_borrow().ok().and_then(|h| {
                h.scene()
                    .node(NodeId(40))
                    .and_then(|n| n.text_edit.as_ref())
                    .map(|e| {
                        let r = e.selection_byte_range();
                        (r.start, r.end)
                    })
            })
        });
        UIA_TEST_STATE.with(|s| {
            if let Some(st) = s.borrow().as_ref()
                && let Ok(mut slot) = st.selection_reply.lock()
            {
                *slot = sel;
            }
        });
        return 0;
    }
    if message == WM_CLOSE {
        // SAFETY: `hwnd` is owned by this UI thread.
        unsafe {
            DestroyWindow(hwnd);
        }
        return 0;
    }
    if message == WM_DESTROY {
        // SAFETY: Exits this test thread's message loop.
        unsafe {
            PostQuitMessage(0);
        }
        return 0;
    }
    // SAFETY: Standard Win32 default window procedure.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}

fn find_uia_by_name(
    uia: &IUIAutomation,
    root: &windows::Win32::UI::Accessibility::IUIAutomationElement,
    name: &str,
) -> windows::Win32::UI::Accessibility::IUIAutomationElement {
    let val = VARIANT::from(name);
    // SAFETY: Standard UIA property condition search on a live element.
    unsafe {
        let cond = uia
            .CreatePropertyCondition(UIA_NamePropertyId, &val)
            .expect("CreatePropertyCondition");
        root.FindFirst(TreeScope_Descendants, &cond)
            .unwrap_or_else(|e| panic!("FindFirst({name:?}) failed: {e}"))
    }
}

fn wait_for_event(
    log: &Arc<Mutex<Vec<SceneWireEvent>>>,
    pred: impl Fn(&SceneWireEvent) -> bool,
) -> bool {
    let deadline = Instant::now() + Duration::from_secs(3);
    while Instant::now() < deadline {
        if let Ok(guard) = log.lock()
            && guard.iter().any(&pred)
        {
            return true;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
    false
}

#[test]
fn live_uia_status_button_slider_and_cjk_text_input() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    let events_log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
    let sel_reply: Arc<Mutex<Option<(usize, usize)>>> = Arc::new(Mutex::new(None));
    let (ready_tx, ready_rx) = mpsc::channel::<usize>();

    let ui_events = Arc::clone(&events_log);
    let ui_sel = Arc::clone(&sel_reply);
    let ui_thread = std::thread::spawn(move || {
        // SAFETY: Registers a test window class and runs a message loop on its own UI thread.
        unsafe {
            let instance = GetModuleHandleW(null());
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(uia_test_wndproc),
                hInstance: instance,
                lpszClassName: UIA_TEST_CLASS,
                ..WNDCLASSEXW::default()
            };
            let _ = RegisterClassExW(&wc);

            let hwnd = CreateWindowExW(
                0,
                UIA_TEST_CLASS,
                w!("SceneHost UIA Live Test"),
                WS_OVERLAPPEDWINDOW,
                40,
                40,
                520,
                380,
                null_mut(),
                null_mut(),
                instance,
                null(),
            );
            assert!(!hwnd.is_null(), "CreateWindowExW failed");

            UIA_TEST_STATE.with(|s| {
                *s.borrow_mut() = Some(UiaTestThreadState {
                    events: ui_events,
                    selection_reply: ui_sel,
                });
            });

            let handle = SceneHandle::new(hwnd, false, "SceneHost UIA Live Test");
            {
                let mut host = handle.borrow_mut();
                host.ensure_fonts_for_text("日本語テスト");
                let s = host.scene_mut();

                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-dir", "column");
                s.set_attr(root, "layout-gap", "8");
                s.set_attr(root, "layout-pad", "12,12,12,12");
                s.set_attr(root, "layout-w", "480");
                s.set_attr(root, "layout-h", "320");

                // Role::Status with LiveSetting == Polite.
                let status = NodeId(10);
                s.create_node(status, NodeKind::Box);
                s.set_attr(status, "layout-h", "32");
                s.set_attr(status, "a11y-role", "status");
                s.set_attr(status, "a11y-live", "polite");
                s.set_attr(status, "a11y-name", "Sync Status");

                // Role::Button with Invoke.
                let button = NodeId(20);
                s.create_node(button, NodeKind::Box);
                s.set_attr(button, "layout-h", "32");
                s.set_attr(button, "a11y-role", "button");
                s.set_attr(button, "a11y-name", "Apply Filter");
                s.set_attr(button, "a11y-actions", "click,focus");
                s.set_attr(button, "focusable", "true");

                // Role::Slider with RangeValue.
                let slider = NodeId(30);
                s.create_node(slider, NodeKind::Box);
                s.set_attr(slider, "layout-h", "32");
                s.set_attr(slider, "a11y-role", "slider");
                s.set_attr(slider, "a11y-name", "Budget Limit");
                s.set_attr(slider, "a11y-value-now", "100");
                s.set_attr(slider, "a11y-value-min", "0");
                s.set_attr(slider, "a11y-value-max", "500");
                s.set_attr(slider, "a11y-value-step", "10");
                s.set_attr(
                    slider,
                    "a11y-actions",
                    "set-value,increment,decrement,focus",
                );
                s.set_attr(slider, "focusable", "true");

                // Role::TextInput with CJK text.
                let text_input = NodeId(40);
                s.create_node(text_input, NodeKind::TextEdit);
                s.set_attr(text_input, "layout-h", "36");
                s.set_attr(text_input, "a11y-name", "Search Query");
                s.set_attr(text_input, "value", "日本語テスト");

                // Role::ProgressIndicator with read-only RangeValue.
                let progress = NodeId(50);
                s.create_node(progress, NodeKind::Box);
                s.set_attr(progress, "layout-h", "8");
                s.set_attr(progress, "a11y-role", "progress");
                s.set_attr(progress, "a11y-read-only", "true");
                s.set_attr(progress, "a11y-min", "0");
                s.set_attr(progress, "a11y-max", "4");
                s.set_attr(progress, "a11y-value", "1");
                s.set_attr(progress, "a11y-name", "Transfer progress");

                // Role::CheckBox (unchecked, toggleable, focusable for VK_SPACE).
                let checkbox = NodeId(60);
                s.create_node(checkbox, NodeKind::Box);
                s.set_attr(checkbox, "layout-h", "28");
                s.set_attr(checkbox, "a11y-role", "checkbox");
                s.set_attr(checkbox, "a11y-name", "Accent title bar");
                s.set_attr(checkbox, "a11y-checked", "false");
                s.set_attr(checkbox, "a11y-actions", "click,focus");
                s.set_attr(checkbox, "focusable", "true");

                // Role::CheckBox (mixed -> ToggleState_Indeterminate).
                let mixed_cb = NodeId(61);
                s.create_node(mixed_cb, NodeKind::Box);
                s.set_attr(mixed_cb, "layout-h", "28");
                s.set_attr(mixed_cb, "a11y-role", "checkbox");
                s.set_attr(mixed_cb, "a11y-name", "Complete all tasks");
                s.set_attr(mixed_cb, "a11y-checked", "mixed");
                s.set_attr(mixed_cb, "a11y-actions", "click,focus");
                s.set_attr(mixed_cb, "focusable", "true");

                // Role::RadioButton (unchecked -> ISelectionItemProvider).
                let radio_dark = NodeId(70);
                s.create_node(radio_dark, NodeKind::Box);
                s.set_attr(radio_dark, "layout-h", "28");
                s.set_attr(radio_dark, "a11y-role", "radio");
                s.set_attr(radio_dark, "a11y-name", "Dark");
                s.set_attr(radio_dark, "a11y-checked", "false");
                s.set_attr(radio_dark, "a11y-actions", "click,focus");
                s.set_attr(radio_dark, "focusable", "true");

                // Role::Slider with a11y-disabled="true".
                let disabled_slider = NodeId(80);
                s.create_node(disabled_slider, NodeKind::Box);
                s.set_attr(disabled_slider, "layout-h", "28");
                s.set_attr(disabled_slider, "a11y-role", "slider");
                s.set_attr(disabled_slider, "a11y-name", "Accent hue");
                s.set_attr(disabled_slider, "a11y-disabled", "true");
                s.set_attr(disabled_slider, "a11y-value-now", "180");
                s.set_attr(disabled_slider, "a11y-value-min", "0");
                s.set_attr(disabled_slider, "a11y-value-max", "360");

                // Read-only multiline `prim-text-edit` (ControlType.Edit + ValuePattern.IsReadOnly == true).
                let ro_text_area = NodeId(90);
                s.create_node(ro_text_area, NodeKind::TextEdit);
                s.set_attr(ro_text_area, "layout-h", "60");
                s.set_attr(ro_text_area, "multiline", "true");
                s.set_attr(ro_text_area, "edit-read-only", "true");
                s.set_attr(ro_text_area, "a11y-name", "Audit Log");
                s.set_attr(ro_text_area, "edit-value", "line one\nline two");

                // Password `prim-text-edit` (ControlType.Edit + IsPassword == true).
                let password_edit = NodeId(91);
                s.create_node(password_edit, NodeKind::TextEdit);
                s.set_attr(password_edit, "layout-h", "32");
                s.set_attr(password_edit, "edit-input-mode", "password");
                s.set_attr(password_edit, "a11y-name", "Access Token");
                s.set_attr(password_edit, "edit-value", "top-secret");

                // Icon with `a11y-role="image"` (ControlType.Image).
                let icon_img = NodeId(92);
                s.create_node(icon_img, NodeKind::Text);
                s.set_attr(icon_img, "layout-w", "16");
                s.set_attr(icon_img, "layout-h", "16");
                s.set_attr(icon_img, "a11y-role", "image");
                s.set_attr(icon_img, "a11y-name", "Status Icon");

                // TabList + Tab items (ControlType.Tab + ControlType.TabItem + ISelectionItemProvider).
                let tab_list = NodeId(100);
                s.create_node(tab_list, NodeKind::Box);
                s.set_attr(tab_list, "layout-h", "36");
                s.set_attr(tab_list, "a11y-role", "tab-list");
                s.set_attr(tab_list, "a11y-name", "Workspace Sections");
                let tab_files = NodeId(101);
                s.create_node(tab_files, NodeKind::Box);
                s.set_attr(tab_files, "layout-w", "80");
                s.set_attr(tab_files, "layout-h", "32");
                s.set_attr(tab_files, "a11y-role", "tab");
                s.set_attr(tab_files, "a11y-name", "Files");
                s.set_attr(tab_files, "a11y-selected", "true");
                let tab_settings = NodeId(102);
                s.create_node(tab_settings, NodeKind::Box);
                s.set_attr(tab_settings, "layout-w", "80");
                s.set_attr(tab_settings, "layout-h", "32");
                s.set_attr(tab_settings, "a11y-role", "tab");
                s.set_attr(tab_settings, "a11y-name", "Settings");
                s.set_attr(tab_settings, "a11y-selected", "false");
                s.set_children(tab_list, &[tab_files, tab_settings]);

                // ComboBox (ControlType.ComboBox).
                let combo = NodeId(110);
                s.create_node(combo, NodeKind::Box);
                s.set_attr(combo, "layout-h", "32");
                s.set_attr(combo, "a11y-role", "combo-box");
                s.set_attr(combo, "a11y-name", "Region Picker");

                // ListBox + ListBoxOption (ControlType.List + ControlType.ListItem + ISelectionItemProvider).
                let list_box = NodeId(120);
                s.create_node(list_box, NodeKind::Box);
                s.set_attr(list_box, "layout-h", "64");
                s.set_attr(list_box, "a11y-role", "list-box");
                s.set_attr(list_box, "a11y-name", "Priority List");
                let opt_high = NodeId(121);
                s.create_node(opt_high, NodeKind::Box);
                s.set_attr(opt_high, "layout-h", "32");
                s.set_attr(opt_high, "a11y-role", "list-box-option");
                s.set_attr(opt_high, "a11y-name", "High");
                s.set_attr(opt_high, "a11y-selected", "true");
                let opt_low = NodeId(122);
                s.create_node(opt_low, NodeKind::Box);
                s.set_attr(opt_low, "layout-h", "32");
                s.set_attr(opt_low, "a11y-role", "list-box-option");
                s.set_attr(opt_low, "a11y-name", "Low");
                s.set_attr(opt_low, "a11y-selected", "false");
                s.set_children(list_box, &[opt_high, opt_low]);

                // Toolbar (ControlType.ToolBar).
                let toolbar = NodeId(130);
                s.create_node(toolbar, NodeKind::Box);
                s.set_attr(toolbar, "layout-h", "36");
                s.set_attr(toolbar, "a11y-role", "toolbar");
                s.set_attr(toolbar, "a11y-name", "Document Actions");

                s.set_children(
                    root,
                    &[
                        status,
                        button,
                        slider,
                        text_input,
                        progress,
                        checkbox,
                        mixed_cb,
                        radio_dark,
                        disabled_slider,
                        ro_text_area,
                        password_edit,
                        icon_img,
                        tab_list,
                        combo,
                        list_box,
                        toolbar,
                    ],
                );
                s.set_root(Some(root));
                host.layout_to_client();
                let _ = host.present();
            }

            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            ready_tx.send(hwnd as usize).expect("send hwnd");

            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            drop(handle);
            UIA_TEST_STATE.with(|s| {
                *s.borrow_mut() = None;
            });
        }
    });

    let hwnd_raw = ready_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("UI thread did not become ready");
    let hwnd = hwnd_raw as HWND;

    // Client thread uses MTA COM apartment (the standard UIA client model).
    let _apt = crate::win32::com::Apartment::mta().expect("MTA COM apartment");
    // SAFETY: Standard UIA COM client calls against our own test HWND.
    let result = std::panic::catch_unwind(|| unsafe {
        let uia: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).expect("CUIAutomation");
        let root = uia
            .ElementFromHandle(WinRsHwnd(hwnd))
            .expect("ElementFromHandle");

        // 1. Role::Status -> LiveSetting == Polite (1).
        let status_el = find_uia_by_name(&uia, &root, "Sync Status");
        let live_prop = status_el
            .GetCurrentPropertyValue(UIA_LiveSettingPropertyId)
            .expect("GetCurrentPropertyValue(LiveSetting)");
        let live_val = i32::try_from(&live_prop).expect("LiveSetting i32");
        assert_eq!(live_val, 1, "expected LiveSetting == Polite (1)");

        // 2. Role::Button -> IInvokeProvider::Invoke() queues & delivers `click`.
        let button_el = find_uia_by_name(&uia, &root, "Apply Filter");
        let invoke: IUIAutomationInvokePattern = button_el
            .GetCurrentPatternAs(UIA_InvokePatternId)
            .expect("IUIAutomationInvokePattern");
        invoke.Invoke().expect("Invoke()");
        assert!(
            wait_for_event(&events_log, |e| e.node == 20 && e.event == "click"),
            "expected click event from UIA Invoke(), got {:?}",
            events_log.lock().ok()
        );

        // 3. Role::Slider -> IRangeValueProvider::SetValue(350.0) delivers `set-value:350`.
        let slider_el = find_uia_by_name(&uia, &root, "Budget Limit");
        let range: IUIAutomationRangeValuePattern = slider_el
            .GetCurrentPatternAs(UIA_RangeValuePatternId)
            .expect("IUIAutomationRangeValuePattern");
        range.SetValue(350.0).expect("SetValue(350.0)");
        assert!(
            wait_for_event(&events_log, |e| e.node == 30
                && e.event == "a11y-action"
                && e.payload == "set-value:350"),
            "expected set-value:350 from UIA RangeValue, got {:?}",
            events_log.lock().ok()
        );

        // 4. Role::TextInput -> ITextProvider + CJK + SetTextSelection.
        let text_el = find_uia_by_name(&uia, &root, "Search Query");
        let text_pattern: IUIAutomationTextPattern = text_el
            .GetCurrentPatternAs(UIA_TextPatternId)
            .expect("IUIAutomationTextPattern");
        let doc_range = text_pattern.DocumentRange().expect("DocumentRange");
        let full_text = doc_range.GetText(-1).expect("GetText").to_string();
        assert_eq!(full_text, "日本語テスト");

        // Select the middle 3 characters (`テスト`, chars 3..6 -> UTF-8 bytes 9..18).
        let sel_range = doc_range.Clone().expect("Clone range");
        let _ = sel_range
            .MoveEndpointByUnit(TextPatternRangeEndpoint_Start, TextUnit_Character, 3)
            .expect("Move Start");
        let _ = sel_range
            .MoveEndpointByUnit(TextPatternRangeEndpoint_End, TextUnit_Character, 0)
            .expect("Keep End");
        sel_range.Select().expect("Select()");

        // Wait for the UI thread to apply `SetTextSelection` and inspect `TextEditState`.
        let deadline = Instant::now() + Duration::from_secs(3);
        let mut observed = None;
        while Instant::now() < deadline {
            PostMessageW(hwnd, WM_QUERY_TEXT_SEL, 0, 0);
            std::thread::sleep(Duration::from_millis(20));
            if let Ok(slot) = sel_reply.lock()
                && *slot == Some((9, 18))
            {
                observed = *slot;
                break;
            }
        }
        assert_eq!(
            observed,
            Some((9, 18)),
            "expected UTF-8 byte selection (9, 18) for CJK range 3..6, got {:?}",
            sel_reply.lock().ok()
        );

        // 5. Role::ProgressIndicator -> ControlType == ProgressBar, RangeValue IsReadOnly == true,
        //    and normalized progress (Value - Min) / (Max - Min) == 0.25.
        let progress_el = find_uia_by_name(&uia, &root, "Transfer progress");
        let ctrl_type = progress_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType)");
        let ctrl_type_id = i32::try_from(&ctrl_type).expect("ControlType i32");
        assert_eq!(
            ctrl_type_id, UIA_ProgressBarControlTypeId.0,
            "expected ControlType == ProgressBar"
        );
        let prog_range: IUIAutomationRangeValuePattern = progress_el
            .GetCurrentPatternAs(UIA_RangeValuePatternId)
            .expect("IUIAutomationRangeValuePattern on ProgressBar");
        assert!(
            prog_range
                .CurrentIsReadOnly()
                .expect("CurrentIsReadOnly")
                .as_bool(),
            "expected ProgressBar IRangeValueProvider::IsReadOnly == true"
        );
        let min = prog_range.CurrentMinimum().expect("CurrentMinimum");
        let max = prog_range.CurrentMaximum().expect("CurrentMaximum");
        let val = prog_range.CurrentValue().expect("CurrentValue");
        let ratio = (val - min) / (max - min);
        assert!(
            (ratio - 0.25).abs() < 1e-6,
            "expected normalized progress 0.25, got {ratio} (val={val}, min={min}, max={max})"
        );

        // 6. Role::CheckBox -> ControlType.CheckBox + IToggleProvider (Off, Toggle() -> click,
        //    Mixed -> ToggleState_Indeterminate, WM_KEYDOWN VK_SPACE -> click).
        let cb_el = find_uia_by_name(&uia, &root, "Accent title bar");
        let cb_type = cb_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on CheckBox");
        assert_eq!(
            i32::try_from(&cb_type).expect("CheckBox ControlType i32"),
            UIA_CheckBoxControlTypeId.0
        );
        let cb_toggle: IUIAutomationTogglePattern = cb_el
            .GetCurrentPatternAs(UIA_TogglePatternId)
            .expect("IUIAutomationTogglePattern on CheckBox");
        assert_eq!(
            cb_toggle.CurrentToggleState().expect("CurrentToggleState"),
            ToggleState_Off
        );
        cb_toggle.Toggle().expect("Toggle()");
        assert!(
            wait_for_event(&events_log, |e| e.node == 60 && e.event == "click"),
            "expected click from UIA Toggle(), got {:?}",
            events_log.lock().ok()
        );
        // Clear logged events, focus checkbox via UIA SetFocus, and post WM_KEYDOWN VK_SPACE.
        if let Ok(mut guard) = events_log.lock() {
            guard.clear();
        }
        cb_el.SetFocus().expect("SetFocus on CheckBox");
        PostMessageW(hwnd, WM_KEYDOWN, usize::from(VK_SPACE), 1);
        assert!(
            wait_for_event(&events_log, |e| e.node == 60 && e.event == "click"),
            "expected click from WM_KEYDOWN VK_SPACE on CheckBox, got {:?}",
            events_log.lock().ok()
        );

        let mixed_el = find_uia_by_name(&uia, &root, "Complete all tasks");
        let mixed_toggle: IUIAutomationTogglePattern = mixed_el
            .GetCurrentPatternAs(UIA_TogglePatternId)
            .expect("IUIAutomationTogglePattern on Mixed CheckBox");
        assert_eq!(
            mixed_toggle
                .CurrentToggleState()
                .expect("CurrentToggleState(Mixed)"),
            ToggleState_Indeterminate
        );

        // 7. Role::RadioButton -> ControlType.RadioButton + ISelectionItemProvider
        //    (CurrentIsSelected == false, Select() fires `click`).
        let radio_el = find_uia_by_name(&uia, &root, "Dark");
        let radio_type = radio_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on RadioButton");
        assert_eq!(
            i32::try_from(&radio_type).expect("RadioButton ControlType i32"),
            UIA_RadioButtonControlTypeId.0
        );
        let radio_sel: IUIAutomationSelectionItemPattern = radio_el
            .GetCurrentPatternAs(UIA_SelectionItemPatternId)
            .expect("IUIAutomationSelectionItemPattern on RadioButton");
        assert!(
            !radio_sel
                .CurrentIsSelected()
                .expect("CurrentIsSelected")
                .as_bool(),
            "expected Dark RadioButton CurrentIsSelected == false"
        );
        radio_sel.Select().expect("Select()");
        assert!(
            wait_for_event(&events_log, |e| e.node == 70 && e.event == "click"),
            "expected click from UIA Select() on RadioButton, got {:?}",
            events_log.lock().ok()
        );

        // 8. Role::Slider with a11y-disabled="true" -> ControlType.Slider + CurrentIsEnabled == false.
        let disabled_slider_el = find_uia_by_name(&uia, &root, "Accent hue");
        let ds_type = disabled_slider_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on disabled Slider");
        assert_eq!(
            i32::try_from(&ds_type).expect("disabled Slider ControlType i32"),
            UIA_SliderControlTypeId.0
        );
        let ds_enabled = disabled_slider_el
            .GetCurrentPropertyValue(UIA_IsEnabledPropertyId)
            .expect("GetCurrentPropertyValue(IsEnabled) on disabled Slider");
        assert!(
            !bool::try_from(&ds_enabled).expect("IsEnabled bool"),
            "expected disabled Slider CurrentIsEnabled == false"
        );

        // 9. Read-only multiline `prim-text-edit` -> ControlType.Edit + ValuePattern.IsReadOnly == true
        //    + TextPattern DocumentRange matches verbatim LF text.
        let ro_el = find_uia_by_name(&uia, &root, "Audit Log");
        let ro_type = ro_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on read-only TextArea");
        assert_eq!(
            i32::try_from(&ro_type).expect("read-only TextArea ControlType i32"),
            UIA_EditControlTypeId.0
        );
        let ro_value: IUIAutomationValuePattern = ro_el
            .GetCurrentPatternAs(UIA_ValuePatternId)
            .expect("IUIAutomationValuePattern on read-only TextArea");
        assert!(
            ro_value
                .CurrentIsReadOnly()
                .expect("CurrentIsReadOnly on read-only TextArea")
                .as_bool(),
            "expected read-only TextArea ValuePattern.IsReadOnly == true"
        );
        assert_eq!(
            ro_value
                .CurrentValue()
                .expect("CurrentValue on read-only TextArea")
                .to_string(),
            "line one\nline two"
        );
        let ro_text_pat: IUIAutomationTextPattern = ro_el
            .GetCurrentPatternAs(UIA_TextPatternId)
            .expect("IUIAutomationTextPattern on read-only TextArea");
        assert_eq!(
            ro_text_pat
                .DocumentRange()
                .expect("DocumentRange on read-only TextArea")
                .GetText(-1)
                .expect("GetText on read-only TextArea")
                .to_string(),
            "line one\nline two"
        );

        // 10. Password `prim-text-edit` -> ControlType.Edit + IsPassword == true.
        let pwd_el = find_uia_by_name(&uia, &root, "Access Token");
        let pwd_type = pwd_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on PasswordInput");
        assert_eq!(
            i32::try_from(&pwd_type).expect("PasswordInput ControlType i32"),
            UIA_EditControlTypeId.0
        );
        let pwd_flag = pwd_el
            .GetCurrentPropertyValue(UIA_IsPasswordPropertyId)
            .expect("GetCurrentPropertyValue(IsPassword) on PasswordInput");
        assert!(
            bool::try_from(&pwd_flag).expect("IsPassword bool"),
            "expected PasswordInput IsPassword == true"
        );

        // 11. `a11y-role="image"` -> ControlType.Image.
        let img_el = find_uia_by_name(&uia, &root, "Status Icon");
        let img_type = img_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on Image");
        assert_eq!(
            i32::try_from(&img_type).expect("Image ControlType i32"),
            UIA_ImageControlTypeId.0
        );

        // 12. Role::TabList (ControlType.Tab) + Role::Tab (ControlType.TabItem + ISelectionItemProvider).
        let tab_list_el = find_uia_by_name(&uia, &root, "Workspace Sections");
        let tab_list_type = tab_list_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on TabList");
        assert_eq!(
            i32::try_from(&tab_list_type).expect("TabList ControlType i32"),
            UIA_TabControlTypeId.0
        );
        let tab_files_el = find_uia_by_name(&uia, &root, "Files");
        let tab_files_type = tab_files_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on Tab");
        assert_eq!(
            i32::try_from(&tab_files_type).expect("Tab ControlType i32"),
            UIA_TabItemControlTypeId.0
        );
        let tab_files_sel: IUIAutomationSelectionItemPattern = tab_files_el
            .GetCurrentPatternAs(UIA_SelectionItemPatternId)
            .expect("IUIAutomationSelectionItemPattern on Files Tab");
        assert!(
            tab_files_sel
                .CurrentIsSelected()
                .expect("CurrentIsSelected on Files Tab")
                .as_bool(),
            "expected Files Tab CurrentIsSelected == true"
        );
        let tab_settings_el = find_uia_by_name(&uia, &root, "Settings");
        let tab_settings_sel: IUIAutomationSelectionItemPattern = tab_settings_el
            .GetCurrentPatternAs(UIA_SelectionItemPatternId)
            .expect("IUIAutomationSelectionItemPattern on Settings Tab");
        assert!(
            !tab_settings_sel
                .CurrentIsSelected()
                .expect("CurrentIsSelected on Settings Tab")
                .as_bool(),
            "expected Settings Tab CurrentIsSelected == false"
        );
        tab_settings_sel.Select().expect("Select() on Settings Tab");
        assert!(
            wait_for_event(&events_log, |e| e.node == 102 && e.event == "click"),
            "expected click from UIA Select() on Tab, got {:?}",
            events_log.lock().ok()
        );

        // 13. Role::ComboBox -> ControlType.ComboBox.
        let combo_el = find_uia_by_name(&uia, &root, "Region Picker");
        let combo_type = combo_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on ComboBox");
        assert_eq!(
            i32::try_from(&combo_type).expect("ComboBox ControlType i32"),
            UIA_ComboBoxControlTypeId.0
        );

        // 14. Role::ListBox (ControlType.List) + Role::ListBoxOption (ControlType.ListItem + ISelectionItemProvider).
        let list_el = find_uia_by_name(&uia, &root, "Priority List");
        let list_type = list_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on ListBox");
        assert_eq!(
            i32::try_from(&list_type).expect("ListBox ControlType i32"),
            UIA_ListControlTypeId.0
        );
        let opt_low_el = find_uia_by_name(&uia, &root, "Low");
        let opt_low_type = opt_low_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on ListBoxOption");
        assert_eq!(
            i32::try_from(&opt_low_type).expect("ListBoxOption ControlType i32"),
            UIA_ListItemControlTypeId.0
        );
        let opt_low_sel: IUIAutomationSelectionItemPattern = opt_low_el
            .GetCurrentPatternAs(UIA_SelectionItemPatternId)
            .expect("IUIAutomationSelectionItemPattern on ListBoxOption");
        assert!(
            !opt_low_sel
                .CurrentIsSelected()
                .expect("CurrentIsSelected on Low option")
                .as_bool(),
            "expected Low ListBoxOption CurrentIsSelected == false"
        );
        opt_low_sel.Select().expect("Select() on Low ListBoxOption");
        assert!(
            wait_for_event(&events_log, |e| e.node == 122 && e.event == "click"),
            "expected click from UIA Select() on ListBoxOption, got {:?}",
            events_log.lock().ok()
        );

        // 15. Role::Toolbar -> ControlType.ToolBar.
        let toolbar_el = find_uia_by_name(&uia, &root, "Document Actions");
        let toolbar_type = toolbar_el
            .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
            .expect("GetCurrentPropertyValue(ControlType) on Toolbar");
        assert_eq!(
            i32::try_from(&toolbar_type).expect("Toolbar ControlType i32"),
            UIA_ToolBarControlTypeId.0
        );
    });

    // Always close the test window and join the UI thread cleanly.
    // SAFETY: `WM_CLOSE` tears down our test window and posts `WM_QUIT`.
    unsafe {
        PostMessageW(hwnd, WM_CLOSE, 0, 0);
    }
    let _ = ui_thread.join();

    if let Err(payload) = result {
        std::panic::resume_unwind(payload);
    }
}

#[test]
fn direct_composition_and_capture_hook_bypass_wm_print() {
    // SAFETY: Creates a temporary top-level test window on this thread and destroys it before returning.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(uia_test_wndproc),
            hInstance: instance,
            lpszClassName: UIA_TEST_CLASS,
            ..WNDCLASSEXW::default()
        };
        let _ = RegisterClassExW(&wc);

        let hwnd = CreateWindowExW(
            0,
            UIA_TEST_CLASS,
            w!("SceneHost Capture Test"),
            WS_OVERLAPPEDWINDOW,
            60,
            60,
            240,
            160,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        assert!(!hwnd.is_null());
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);

        let handle = SceneHandle::new(hwnd, true, "SceneHost Capture Test");
        {
            let mut host = handle.borrow_mut();
            let s = host.scene_mut();
            let root = NodeId(1);
            s.create_node(root, NodeKind::Box);
            s.set_attr(root, "layout-w", "100%");
            s.set_attr(root, "layout-h", "100%");
            s.set_attr(root, "fill", "#112233FF");
            s.set_root(Some(root));
            host.present().expect("DirectComposition or GDI present");
        }

        // `capture::print_window` must route through `SceneHost` / `vello_cpu` directly.
        let (w, h, bgra) = crate::capture::print_window(hwnd).expect("vello_cpu capture");
        assert!(w > 0 && h > 0);
        assert_eq!(bgra.len(), (w as usize) * (h as usize) * 4);
        let root_node = handle
            .inner()
            .borrow()
            .scene()
            .node(NodeId(1))
            .map(|n| (n.abs_rect, n.effective_fill()));
        // Solid fill `#112233FF` in BGRA is `[0x33, 0x22, 0x11, 0xFF]`.
        let center = ((h as usize / 2) * (w as usize) + (w as usize / 2)) * 4;
        assert_eq!(
            &bgra[center..center + 4],
            &[0x33, 0x22, 0x11, 0xFF],
            "w={w} h={h} root={root_node:?}"
        );

        drop(handle);
        DestroyWindow(hwnd);
    }
}

#[test]
fn scene_popup_rect_clamps_and_flips_within_work_area() {
    use super::popup::compute_popup_rect;
    use windows_sys::Win32::Foundation::RECT;

    let work = RECT {
        left: 0,
        top: 0,
        right: 1280,
        bottom: 720,
    };

    // Fits comfortably below anchor.
    let anchor = RECT {
        left: 100,
        top: 200,
        right: 300,
        bottom: 232,
    };
    let placed = compute_popup_rect(anchor, work, 200, 180, 2);
    assert_eq!(placed.x, 100);
    assert_eq!(placed.y, 234);
    assert_eq!(placed.width, 200);
    assert_eq!(placed.height, 180);

    // Near bottom edge: flips cleanly above the anchor.
    let bottom_anchor = RECT {
        left: 100,
        top: 660,
        right: 300,
        bottom: 692,
    };
    let flipped = compute_popup_rect(bottom_anchor, work, 200, 180, 2);
    assert_eq!(flipped.y, 660 - 2 - 180);
    assert_eq!(flipped.height, 180);

    // Near right edge: clamps horizontally inside the work area.
    let right_anchor = RECT {
        left: 1180,
        top: 100,
        right: 1260,
        bottom: 132,
    };
    let clamped = compute_popup_rect(right_anchor, work, 240, 150, 2);
    assert_eq!(clamped.x, 1280 - 240);
    assert_eq!(clamped.width, 240);
}

#[test]
fn scene_popup_opens_renders_and_dismisses_on_escape() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use super::popup::{DismissReason, PopupConfig, ScenePopup};
    use std::cell::Cell;
    use std::rc::Rc;
    use windows_sys::Win32::Foundation::RECT;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;

    // SAFETY: Temporary top-level owner window and popup window on this UI thread.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(uia_test_wndproc),
            hInstance: instance,
            lpszClassName: UIA_TEST_CLASS,
            ..WNDCLASSEXW::default()
        };
        let _ = RegisterClassExW(&wc);
        let owner = CreateWindowExW(
            0,
            UIA_TEST_CLASS,
            w!("ScenePopup Owner"),
            WS_OVERLAPPEDWINDOW,
            80,
            80,
            320,
            240,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        assert!(!owner.is_null());

        let dismissed = Rc::new(Cell::new(None));
        let dismissed_cb = Rc::clone(&dismissed);
        let popup = ScenePopup::new(
            PopupConfig {
                owner,
                anchor_screen_rect: RECT {
                    left: 100,
                    top: 120,
                    right: 280,
                    bottom: 152,
                },
                desired_width_px: 180,
                desired_height_px: 120,
                gap_px: 2,
                title: "Options Popup".to_owned(),
                focusable: false,
                dark_mode: false,
                transient_backdrop: true,
                allow_dcomp: true,
            },
            None,
            Some(Box::new(move |reason| {
                dismissed_cb.set(Some(reason));
            })),
        )
        .expect("ScenePopup::new");

        {
            let mut host = popup.scene_handle().borrow_mut();
            let s = host.scene_mut();
            s.create_node(NodeId(1), NodeKind::Box);
            s.set_attr(NodeId(1), "layout-w", "100%");
            s.set_attr(NodeId(1), "layout-h", "100%");
            s.set_attr(NodeId(1), "fill", "#224466FF");
            s.set_root(Some(NodeId(1)));
        }
        popup.show().expect("ScenePopup::show");

        let (w, h, bgra) = crate::capture::print_window(popup.hwnd()).expect("popup capture");
        assert!(w >= 180 && h >= 120);
        let center = ((h as usize / 2) * (w as usize) + (w as usize / 2)) * 4;
        assert_eq!(&bgra[center..center + 4], &[0x66, 0x44, 0x22, 0xFF]);

        SendMessageW(popup.hwnd(), WM_KEYDOWN, usize::from(VK_ESCAPE), 1);
        assert_eq!(dismissed.get(), Some(DismissReason::Escape));

        drop(popup);
        DestroyWindow(owner);
    }
}

#[test]
fn choice_wire_projection_handles_theme_child_validation_and_large_combo() {
    use crate::wire::Tree;
    use crate::wire_builder::Commands;

    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{VK_DOWN, VK_END};

    let mut host = SceneHost::new(null_mut(), false, "Choice Test");

    // 1. ComboBox with `choice-theme` reactive child and 1,000 `ui-choice` options:
    //    must ignore `choice-theme` during option validation, pick up live palette attrs,
    //    and keep closed scene node count O(1).
    let mut tree = Tree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("combo-box"))
        .attr(1, "a11y-role", Some("combo-box"))
        .attr(1, "a11y-name", Some("Carrier"))
        .attr(1, "spec-selected", Some("k500"))
        .attr(1, "choice-bg", Some("#FFFFFFFF"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("choice-theme"))
        .attr(2, "layout-w", Some("0"))
        .attr(2, "layout-h", Some("0"))
        .attr(2, "choice-bg", Some("#2B2B2BFF"))
        .attr(2, "choice-text", Some("#F5F5F5FF"));
    for i in 0..1000u32 {
        let id = 100 + i;
        c.element(id, 1, 0, "ui-choice")
            .attr(id, "key", Some(&format!("k{i}")))
            .attr(id, "label", Some(&format!("Option {i}")));
    }
    c.apply(&mut tree).expect("apply 1000-option combo");
    let root_key = tree.key(1).unwrap();
    host.sync_wire_tree(&tree, root_key)
        .expect("sync 1000-option combo");
    assert!(
        host.scene().node_count() <= 10,
        "closed 1,000-option combo-box must stay O(1) in Scene nodes, got {}",
        host.scene().node_count()
    );
    // Keyboard ArrowDown on the focused combo-box advances selection from k500 -> k501.
    let _ = host.focus_node_or_first(NodeId(1));
    host.handle_message(WM_KEYDOWN, usize::from(VK_DOWN), 1);
    let events = host.drain_wire_events();
    assert_eq!(
        events,
        vec![SceneWireEvent {
            node: 1,
            event: "select",
            payload: "k501".to_owned(),
        }]
    );

    // 2. Duplicate option key is rejected cleanly.
    let mut dup_tree = Tree::new();
    let mut dup = Commands::new();
    dup.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-box"))
        .element(2, 1, 0, "ui-choice")
        .attr(2, "key", Some("dup"))
        .attr(2, "label", Some("First"))
        .element(3, 1, 0, "ui-choice")
        .attr(3, "key", Some("dup"))
        .attr(3, "label", Some("Second"));
    dup.apply(&mut dup_tree).unwrap();
    let dup_err = match host.sync_wire_tree(&dup_tree, dup_tree.key(1).unwrap()) {
        Ok(_) => panic!("duplicate key must error"),
        Err(err) => err,
    };
    assert!(dup_err.contains("duplicate"), "unexpected error: {dup_err}");

    // 3. ListBox with `choice-theme` child: keyboard End emits `"select"`.
    let mut list_host = SceneHost::new(null_mut(), false, "ListBox Test");
    let mut list_tree = Tree::new();
    let mut lc = Commands::new();
    lc.element(10, 0, 0, "prim-box")
        .attr(10, "spec-kind", Some("list-box"))
        .attr(10, "a11y-role", Some("list-box"))
        .attr(10, "a11y-name", Some("Fruits"))
        .attr(10, "spec-selected", Some("apple"))
        .attr(10, "visible-rows", Some("3"))
        .element(11, 10, 0, "prim-box")
        .attr(11, "spec-kind", Some("choice-theme"))
        .attr(11, "choice-accent", Some("#0078D4FF"))
        .element(12, 10, 0, "ui-choice")
        .attr(12, "key", Some("apple"))
        .attr(12, "label", Some("Apple"))
        .element(13, 10, 0, "ui-choice")
        .attr(13, "key", Some("banana"))
        .attr(13, "label", Some("Banana"))
        .element(14, 10, 0, "ui-choice")
        .attr(14, "key", Some("cherry"))
        .attr(14, "label", Some("Cherry"));
    lc.apply(&mut list_tree).unwrap();
    let list_key = list_tree.key(10).unwrap();
    list_host
        .sync_wire_tree(&list_tree, list_key)
        .expect("sync list-box");
    let _ = list_host.focus_node_or_first(NodeId(list_key as u64));
    list_host.handle_message(WM_KEYDOWN, usize::from(VK_END), 1);
    assert_eq!(
        list_host.drain_wire_events(),
        vec![SceneWireEvent {
            node: list_key,
            event: "select",
            payload: "cherry".to_owned(),
        }]
    );
}

#[test]
fn scene_host_delivers_expand_and_collapse_a11y_actions_on_wire() {
    use accesskit::{Action, ActionRequest};
    use host_a11y::{A11yTree, SceneAction, scene_to_a11y_id};

    let mut host = SceneHost::new(null_mut(), false, "Expand/Collapse");
    let tree_item = NodeId(42);
    let disabled_item = NodeId(43);
    {
        let s = host.scene_mut();
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        s.set_attr(root, "a11y-role", "tree");

        s.create_node(tree_item, NodeKind::Box);
        s.set_attr(tree_item, "a11y-role", "tree-item");
        s.set_attr(tree_item, "a11y-name", "Documents");
        s.set_attr(tree_item, "a11y-expanded", "false");

        s.create_node(disabled_item, NodeKind::Box);
        s.set_attr(disabled_item, "a11y-role", "tree-item");
        s.set_attr(disabled_item, "a11y-name", "Locked");
        s.set_attr(disabled_item, "a11y-expanded", "false");
        s.set_attr(disabled_item, "a11y-disabled", "true");

        s.set_children(root, &[tree_item, disabled_item]);
        s.set_root(Some(root));
        s.layout(300.0, 200.0, 1.0);
    }

    let mut a11y = A11yTree::new();
    let _ = a11y.build_initial_update(host.scene_mut(), "Expand/Collapse");

    let expand_req = ActionRequest {
        action: Action::Expand,
        target_tree: accesskit::TreeId::ROOT,
        target_node: scene_to_a11y_id(tree_item),
        data: None,
    };
    let expand_action = a11y
        .translate_action(&expand_req)
        .expect("translate Expand");
    assert_eq!(expand_action, SceneAction::Expand { node: tree_item });
    a11y.apply_action(host.scene_mut(), &expand_action);

    let collapse_req = ActionRequest {
        action: Action::Collapse,
        target_tree: accesskit::TreeId::ROOT,
        target_node: scene_to_a11y_id(tree_item),
        data: None,
    };
    let collapse_action = a11y
        .translate_action(&collapse_req)
        .expect("translate Collapse");
    assert_eq!(collapse_action, SceneAction::Collapse { node: tree_item });
    a11y.apply_action(host.scene_mut(), &collapse_action);

    // Disabled node must suppress expand/collapse wire delivery.
    let disabled_expand = SceneAction::Expand {
        node: disabled_item,
    };
    a11y.apply_action(host.scene_mut(), &disabled_expand);

    assert_eq!(
        host.drain_wire_events(),
        vec![
            SceneWireEvent {
                node: 42,
                event: "a11y-action",
                payload: "expand".to_owned(),
            },
            SceneWireEvent {
                node: 42,
                event: "a11y-action",
                payload: "collapse".to_owned(),
            },
        ]
    );
}

#[test]
fn compositor_rasterizes_only_damaged_pixels_after_the_first_frame() {
    use crate::work::{self, Op};
    let mut scene = host_scene::Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "100%");
    scene.set_attr(root, "layout-h", "100%");
    scene.set_attr(root, "layout-dir", "stack");
    let dot = NodeId(2);
    scene.create_node(dot, NodeKind::Box);
    scene.set_attr(dot, "layout-pos", "absolute");
    scene.set_attr(dot, "layout-inset", "10,,,10");
    scene.set_attr(dot, "layout-w", "16");
    scene.set_attr(dot, "layout-h", "16");
    scene.set_attr(dot, "fill", "#FF0000FF");
    scene.set_children(root, &[dot]);
    scene.set_root(Some(root));

    let mut comp = Compositor::new(false);
    let (w, h) = (400, 300);
    let ((), first) = work::measure(|| {
        comp.present(null_mut(), &mut scene, w, h, 1.0)
            .expect("present");
    });
    assert_eq!(first.get(Op::SceneRaster), u64::from(w * h), "{first}");

    scene.set_attr(dot, "fill", "#00FF00FF");
    let ((), partial) = work::measure(|| {
        comp.present(null_mut(), &mut scene, w, h, 1.0)
            .expect("present");
    });
    let raster = partial.get(Op::SceneRaster);
    assert!(raster > 0 && raster <= 24 * 24, "{partial}");
    assert!(!scene.damage().is_dirty());
}

#[test]
fn double_clicks_and_key_releases_reach_the_scene() {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{VK_F5, VK_OEM_PLUS};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_KEYUP, WM_LBUTTONDBLCLK, WM_LBUTTONDOWN, WM_LBUTTONUP,
    };

    let mut host = SceneHost::new(null_mut(), false, "Input");
    let button = NodeId(2);
    {
        let s = host.scene_mut();
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        s.set_attr(root, "layout-w", "200");
        s.set_attr(root, "layout-h", "100");
        s.create_node(button, NodeKind::Box);
        s.set_attr(button, "layout-w", "120");
        s.set_attr(button, "layout-h", "36");
        s.set_attr(button, "focusable", "true");
        s.set_children(root, &[button]);
        s.set_root(Some(root));
        s.layout(200.0, 100.0, 1.0);
    }
    let at = (10 | (10 << 16)) as LPARAM;
    host.handle_message(WM_LBUTTONDOWN, 1, at);
    host.handle_message(WM_LBUTTONUP, 0, at);
    // The second press of a double click arrives as `WM_LBUTTONDBLCLK`.
    host.handle_message(WM_LBUTTONDBLCLK, 1, at);
    host.handle_message(WM_LBUTTONUP, 0, at);
    let clicks = host
        .drain_wire_events()
        .into_iter()
        .filter(|e| e.event == "click")
        .count();
    assert_eq!(clicks, 2);

    assert_eq!(host.scene().focused(), Some(button));
    let (handled, _) = host.handle_message(WM_KEYUP, usize::from(VK_F5), 0);
    assert!(handled);
    host.handle_message(WM_KEYUP, usize::from(VK_OEM_PLUS), 0);
    let ups: Vec<String> = host
        .drain_wire_events()
        .into_iter()
        .filter(|e| e.event == "key-up")
        // Modifiers come from the live keyboard state; check the key only.
        .filter_map(|e| e.payload.split_once('|').map(|(key, _)| key.to_owned()))
        .collect();
    assert_eq!(ups, ["F5", "+"]);
}

/// A pannable 200x100 canvas with a labelled layer holding mark 4.
fn canvas_host() -> (SceneHost, NodeId) {
    let mut host = SceneHost::new(null_mut(), false, "Canvas");
    let canvas = NodeId(1);
    let bars = NodeId(2);
    let s = host.scene_mut();
    s.create_node(canvas, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "200"),
        ("layout-h", "100"),
        ("canvas-world", "0,0,200,100"),
        ("canvas-interaction", "pan"),
    ] {
        s.set_attr(canvas, k, v);
    }
    s.create_node(bars, NodeKind::Layer);
    for (k, v) in [
        ("layer-key", "q"),
        ("layer-kind", "rects"),
        ("layer-x", "150"),
        ("layer-y", "0"),
        ("layer-w", "20"),
        ("layer-h", "100"),
        ("layer-ids", "4"),
        ("layer-a11y-labels", "Q4"),
        ("a11y-name", "Revenue"),
    ] {
        s.set_attr(bars, k, v);
    }
    s.set_children(canvas, &[bars]);
    s.set_root(Some(canvas));
    s.layout(200.0, 100.0, 1.0);
    (host, bars)
}

#[test]
fn canvas_drags_report_viewport_changes_on_the_wire() {
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_TIMER,
    };

    let (mut host, _) = canvas_host();
    let at = |x: isize| (x | (50 << 16)) as LPARAM;
    host.handle_message(WM_LBUTTONDOWN, 1, at(10));
    host.handle_message(WM_MOUSEMOVE, 1, at(40));
    host.handle_message(WM_TIMER, super::SCENE_ANIM_TIMER, 0);
    host.handle_message(WM_LBUTTONUP, 0, at(40));
    let changes: Vec<String> = host
        .drain_wire_events()
        .into_iter()
        .filter(|e| e.event == "viewport-change" && e.node == 1)
        .map(|e| e.payload)
        .collect();
    assert_eq!(
        changes.first().map(String::as_str),
        Some("begin,0,0,1,1,pointer,false")
    );
    assert_eq!(
        changes.last().map(String::as_str),
        Some("end,30,0,1,1,pointer,false")
    );
}

#[test]
fn uia_mark_actions_reach_the_wire() {
    use host_a11y::SceneAction;

    let (mut host, bars) = canvas_host();
    let tree = host_a11y::A11yTree::new();
    tree.apply_action(
        host.scene_mut(),
        &SceneAction::MarkClick {
            layer: bars,
            mark_id: 4,
        },
    );
    host.collect_scene_events();
    let actions: Vec<String> = host
        .drain_wire_events()
        .into_iter()
        .filter(|e| e.event == "a11y-action")
        .map(|e| e.payload)
        .collect();
    assert_eq!(actions, ["mark:q:4:click"]);
}

/// `viewport-change` payloads of canvas 1, as `(phase, tx, ty, scale_x, source)`.
fn viewport_changes(host: &mut SceneHost) -> Vec<(String, f64, f64, f64, String)> {
    host.drain_wire_events()
        .into_iter()
        .filter(|e| e.event == "viewport-change" && e.node == 1)
        .map(|e| {
            let f: Vec<&str> = e.payload.split(',').collect();
            (
                f[0].to_owned(),
                f[1].parse().unwrap(),
                f[2].parse().unwrap(),
                f[3].parse().unwrap(),
                f[5].to_owned(),
            )
        })
        .collect()
}

#[test]
fn spec_pinch_wheel_and_drag_drive_a_canvas_like_real_input() {
    let (mut host, _) = canvas_host();
    let canvas = NodeId(1);
    host.scene_mut()
        .set_attr(canvas, "canvas-interaction", "pan;zoom:0.25..8;inertia");
    host.scene_mut().layout(200.0, 100.0, 1.0);

    // Two touch contacts spread to twice their distance about the middle.
    host.spec_pinch(canvas, (0.5, 0.5), 2.0).unwrap();
    let pinch = viewport_changes(&mut host);
    assert_eq!(pinch.first().map(|c| c.0.as_str()), Some("begin"));
    let (phase, tx, ty, scale, source) = pinch.last().unwrap().clone();
    assert_eq!((phase.as_str(), source.as_str()), ("end", "touch"));
    // The middle (100, 50) stays put: t' = r - r * 2. No inertia follows.
    assert!((scale - 2.0).abs() < 1e-9, "{pinch:?}");
    assert!(
        (tx + 100.0).abs() < 1e-6 && (ty + 50.0).abs() < 1e-6,
        "{pinch:?}"
    );
    assert!(!host.scene().has_active_transitions());

    // Ctrl+wheel away from the user starts a smooth zoom-in animation about
    // the pointer and settles to `("end", "wheel")` once its frames complete.
    host.spec_wheel(canvas, (0.5, 0.5), (0.0, -48.0), true)
        .unwrap();
    assert!(host.scene().has_active_transitions());
    assert!(host.scene().has_pending_viewports());
    let mut now = host.now_ms();
    while host.scene_mut().step_transitions(now) {
        now += 16;
        host.collect_scene_events();
        assert!(now < 10_000, "wheel zoom settled");
    }
    host.collect_scene_events();
    assert!(!host.scene().has_pending_viewports());
    let wheel = viewport_changes(&mut host);
    assert_eq!(wheel.first().map(|c| c.0.as_str()), Some("begin"));
    let (phase, _, _, zoomed, source) = wheel.last().unwrap().clone();
    assert_eq!((phase.as_str(), source.as_str()), ("end", "wheel"));
    assert!(zoomed > scale, "{wheel:?}");

    // A drag on the background pans by the pointer's travel.
    host.spec_drag(canvas, (0.1, 0.5), (0.5, 0.5), 4).unwrap();
    let drag = viewport_changes(&mut host);
    let (phase, panned, _, _, source) = drag.last().unwrap().clone();
    assert_eq!((phase.as_str(), source.as_str()), ("end", "pointer"));
    let before = wheel.last().unwrap().1;
    assert!((panned - before - 80.0).abs() < 1e-6, "{drag:?}");
    assert!(!host.scene().has_active_transitions());

    // A pinch needs an interactive canvas under it.
    host.scene_mut()
        .set_attr(canvas, "canvas-interaction", "none");
    assert!(host.spec_pinch(canvas, (0.5, 0.5), 2.0).is_err());
    assert!(host.spec_pinch(canvas, (0.5, 0.5), 0.0).is_err());
    assert!(
        host.spec_wheel(NodeId(99), (0.5, 0.5), (0.0, 48.0), false)
            .is_err()
    );
}

#[test]
fn spec_canvas_pixels_read_the_deterministic_capture_from_the_box_corner() {
    let mut host = SceneHost::new(null_mut(), false, "Pixels");
    let (root, swatch) = (NodeId(1), NodeId(2));
    {
        let s = host.scene_mut();
        s.create_node(root, NodeKind::Box);
        for (k, v) in [
            ("layout-w", "60"),
            ("layout-h", "30"),
            ("fill", "#2266CCFF"),
        ] {
            s.set_attr(root, k, v);
        }
        s.create_node(swatch, NodeKind::Box);
        for (k, v) in [
            ("layout-w", "20"),
            ("layout-h", "10"),
            ("fill", "#FF0000FF"),
        ] {
            s.set_attr(swatch, k, v);
        }
        s.set_children(root, &[swatch]);
        s.set_root(Some(root));
        s.layout(60.0, 30.0, 1.0);
    }
    let size = (60, 30);
    assert_eq!(
        host.spec_pixel_in(swatch, (5, 5), size).unwrap(),
        [0xFF, 0, 0]
    );
    assert_eq!(
        host.spec_pixel_in(root, (40, 20), size).unwrap(),
        [0x22, 0x66, 0xCC]
    );
    assert!(host.spec_pixel_in(root, (60, 0), size).is_err());
    assert!(host.spec_pixel_in(NodeId(9), (0, 0), size).is_err());
}

#[test]
fn touchpad_manipulation_is_never_created_without_a_window_or_in_spec_mode() {
    assert!(super::manipulation::Manipulation::new(null_mut()).is_none());
    crate::set_spec_active(true);
    let created = super::manipulation::Manipulation::new(0x1234 as HWND);
    crate::set_spec_active(false);
    assert!(created.is_none());
}

#[test]
fn touchpad_manipulation_activates_and_idles_on_a_live_window() {
    let _apartment = crate::win32::com::Apartment::sta().unwrap();
    // SAFETY: Creates a hidden child-less test window on this thread and
    // destroys it before returning.
    let hwnd = unsafe {
        CreateWindowExW(
            0,
            w!("STATIC"),
            w!("Touchpad"),
            WS_OVERLAPPEDWINDOW,
            0,
            0,
            200,
            100,
            null_mut(),
            null_mut(),
            GetModuleHandleW(null()),
            null(),
        )
    };
    assert!(!hwnd.is_null());
    let mut manipulation =
        super::manipulation::Manipulation::new(hwnd).expect("DirectManipulation is available");
    assert!(!manipulation.active());
    // Nothing to pump until a contact arrives.
    assert!(manipulation.pump(1.0).is_empty());
    drop(manipulation);
    // SAFETY: Destroys the window created above on this thread.
    unsafe {
        DestroyWindow(hwnd);
    }
}

#[test]
fn canvas_picking_and_virtual_a11y_marks_increment_work_counters() {
    let mut host = SceneHost::new(null_mut(), false, "Counters");
    let (canvas, layer) = (NodeId(1), NodeId(2));
    {
        let s = host.scene_mut();
        s.create_node(canvas, NodeKind::Canvas);
        for (k, v) in [
            ("layout-w", "100"),
            ("layout-h", "100"),
            ("canvas-world", "0,0,100,100"),
            ("canvas-a11y-threshold", "3"),
            ("a11y-name", "Chart"),
        ] {
            s.set_attr(canvas, k, v);
        }
        s.create_node(layer, NodeKind::Layer);
        for (k, v) in [
            ("layer-key", "bars"),
            ("layer-kind", "rects"),
            ("layer-x", "10,30,50,70,90"),
            ("layer-y", "10"),
            ("layer-w", "10"),
            ("layer-h", "80"),
            ("layer-fill", "#2266CCFF"),
            ("layer-pick", "fill"),
            ("a11y-name", "Bars"),
            ("layer-a11y-labels", "A\nB\nC\nD\nE"),
        ] {
            s.set_attr(layer, k, v);
        }
        s.set_children(canvas, &[layer]);
        s.set_root(Some(canvas));
        s.layout(100.0, 100.0, 1.0);
    }

    let (_, pick_work) = crate::work::measure(|| {
        host.spec_drag(canvas, (0.15, 0.5), (0.35, 0.5), 1).unwrap();
    });
    assert!(
        pick_work.get(crate::work::Op::Pick) >= 1,
        "expected pick counter to increment: {pick_work}"
    );

    let mut tree = host_a11y::A11yTree::new();
    let (_, a11y_work) = crate::work::measure(|| {
        let initial = tree.build_initial_update(host.scene_mut(), "Counters");
        super::a11y::count_virtual_marks(&initial);
    });
    assert_eq!(a11y_work.get(crate::work::Op::A11yVirtualNodes), 3);
}

#[test]
fn scene_host_delivers_function_and_context_menu_keys_on_wire() {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{VK_APPS, VK_F2, VK_F4, VK_F10};
    use windows_sys::Win32::UI::WindowsAndMessaging::WM_SYSKEYDOWN;

    let mut host = SceneHost::new(null_mut(), false, "Overlay Keys");
    {
        let s = host.scene_mut();
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        let target = NodeId(7);
        s.create_node(target, NodeKind::Box);
        s.set_attr(target, "focusable", "true");
        s.set_children(root, &[target]);
        s.set_root(Some(root));
        s.layout(200.0, 100.0, 1.0);
    }

    assert!(host.scene_mut().set_focus(Some(NodeId(7))));
    host.drain_wire_events();

    host.handle_message(WM_KEYDOWN, usize::from(VK_F2), 1);
    host.handle_message(WM_KEYDOWN, usize::from(VK_F4), 1);
    host.handle_message(WM_SYSKEYDOWN, usize::from(VK_F10), 1);
    host.handle_message(WM_KEYDOWN, usize::from(VK_APPS), 1);

    let key_names: Vec<String> = host
        .drain_wire_events()
        .into_iter()
        .filter(|e| e.node == 7 && e.event == "key-down")
        .map(|e| {
            e.payload
                .split_once('|')
                .map_or(e.payload.as_str(), |(k, _)| k)
                .to_owned()
        })
        .collect();
    assert_eq!(key_names, vec!["F2", "F4", "F10", "ContextMenu"]);
}

#[test]
fn scene_host_synthesizes_click_for_menu_item_and_honors_disabled() {
    use crate::wire::Tree;

    let mut host = SceneHost::new(null_mut(), false, "MenuItem Activation");
    {
        let s = host.scene_mut();
        let root = NodeId(1);
        s.create_node(root, NodeKind::Box);
        s.set_attr(root, "a11y-role", "menu");

        let enabled_item = NodeId(2);
        s.create_node(enabled_item, NodeKind::Box);
        s.set_attr(enabled_item, "a11y-role", "menu-item");
        s.set_attr(enabled_item, "a11y-name", "Rename");
        s.set_attr(enabled_item, "focusable", "true");

        let disabled_item = NodeId(3);
        s.create_node(disabled_item, NodeKind::Box);
        s.set_attr(disabled_item, "a11y-role", "menu-item");
        s.set_attr(disabled_item, "a11y-name", "Delete");
        s.set_attr(disabled_item, "a11y-disabled", "true");
        s.set_attr(disabled_item, "focusable", "true");

        let disabled_group = NodeId(4);
        s.create_node(disabled_group, NodeKind::Box);
        s.set_attr(disabled_group, "a11y-disabled", "true");
        let inherited_disabled_item = NodeId(5);
        s.create_node(inherited_disabled_item, NodeKind::Box);
        s.set_attr(inherited_disabled_item, "a11y-role", "menu-item");
        s.set_attr(inherited_disabled_item, "a11y-name", "Share");
        s.set_attr(inherited_disabled_item, "focusable", "true");
        s.set_children(disabled_group, &[inherited_disabled_item]);

        s.set_children(root, &[enabled_item, disabled_item, disabled_group]);
        s.set_root(Some(root));
        s.layout(240.0, 160.0, 1.0);
    }

    // Enabled MenuItem consumes Enter and synthesizes click on unmodified Enter and Space.
    assert!(host.scene_mut().set_focus(Some(NodeId(2))));
    host.drain_wire_events();
    let empty_tree = Tree::new();
    assert!(host.focused_consumes_enter(&empty_tree));

    host.scene_mut()
        .key_down(SceneKey::Enter, Modifiers::default());
    let enter_evs = host.drain_wire_events();
    assert!(
        enter_evs
            .iter()
            .any(|e| e.node == 2 && e.event == "key-down" && e.payload == "Enter|"),
        "expected Enter key-down, got {enter_evs:?}"
    );
    assert!(
        enter_evs.iter().any(|e| e.node == 2 && e.event == "click"),
        "expected synthesized click on Enter for MenuItem, got {enter_evs:?}"
    );

    host.scene_mut()
        .key_down(SceneKey::Space, Modifiers::default());
    let space_evs = host.drain_wire_events();
    assert!(
        space_evs.iter().any(|e| e.node == 2 && e.event == "click"),
        "expected synthesized click on Space for MenuItem, got {space_evs:?}"
    );

    // Modified Enter/Space must not synthesize click.
    host.scene_mut().key_down(
        SceneKey::Enter,
        Modifiers {
            ctrl: true,
            ..Modifiers::default()
        },
    );
    let mod_evs = host.drain_wire_events();
    assert!(
        !mod_evs.iter().any(|e| e.event == "click"),
        "Ctrl+Enter must not synthesize click, got {mod_evs:?}"
    );

    // Directly disabled MenuItem cannot receive focus; ancestor-disabled MenuItem suppresses click.
    assert!(
        !host.scene_mut().set_focus(Some(NodeId(3))),
        "directly disabled MenuItem must not be focus-eligible"
    );
    assert!(host.scene_mut().set_focus(Some(NodeId(5))));
    host.drain_wire_events();
    host.scene_mut()
        .key_down(SceneKey::Enter, Modifiers::default());
    host.scene_mut()
        .key_down(SceneKey::Space, Modifiers::default());
    let disabled_evs = host.drain_wire_events();
    assert!(
        !disabled_evs.iter().any(|e| e.event == "click"),
        "ancestor-disabled MenuItem must suppress synthesized click, got {disabled_evs:?}"
    );

    // Dynamically disabling a currently focused MenuItem also suppresses Enter/Space click.
    assert!(host.scene_mut().set_focus(Some(NodeId(2))));
    host.drain_wire_events();
    host.scene_mut()
        .set_attr(NodeId(2), "a11y-disabled", "true");
    host.scene_mut()
        .key_down(SceneKey::Enter, Modifiers::default());
    host.scene_mut()
        .key_down(SceneKey::Space, Modifiers::default());
    let dyn_disabled_evs = host.drain_wire_events();
    assert!(
        !dyn_disabled_evs.iter().any(|e| e.event == "click"),
        "dynamically disabled MenuItem must suppress synthesized click, got {dyn_disabled_evs:?}"
    );
}

#[test]
fn scene_host_non_activating_suppresses_set_focus_while_handling_pointer_events() {
    let _uia_guard = super::a11y::lock_live_uia_test();
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE};

    // SAFETY: Creates two temporary windows on this UI thread and destroys both before returning.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(uia_test_wndproc),
            hInstance: instance,
            lpszClassName: UIA_TEST_CLASS,
            ..WNDCLASSEXW::default()
        };
        let _ = RegisterClassExW(&wc);

        let owner = CreateWindowExW(
            0,
            UIA_TEST_CLASS,
            w!("Non-Activating Focus Owner"),
            WS_OVERLAPPEDWINDOW,
            40,
            40,
            240,
            160,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        let overlay = CreateWindowExW(
            0,
            UIA_TEST_CLASS,
            w!("Non-Activating Overlay"),
            WS_OVERLAPPEDWINDOW,
            300,
            40,
            200,
            120,
            owner,
            null_mut(),
            instance,
            null(),
        );
        assert!(!owner.is_null() && !overlay.is_null());
        ShowWindow(owner, SW_SHOWNOACTIVATE);
        ShowWindow(overlay, SW_SHOWNOACTIVATE);
        let _ = SetFocus(owner);
        let focus_before = GetFocus();

        let mut host = SceneHost::new(overlay, false, "Non-Activating Surface");
        assert!(!host.is_non_activating());
        host.set_non_activating(true);
        assert!(host.is_non_activating());
        {
            let s = host.scene_mut();
            let root = NodeId(1);
            s.create_node(root, NodeKind::Box);
            s.set_attr(root, "layout-w", "200");
            s.set_attr(root, "layout-h", "120");
            let item = NodeId(10);
            s.create_node(item, NodeKind::Box);
            s.set_attr(item, "layout-w", "160");
            s.set_attr(item, "layout-h", "40");
            s.set_attr(item, "focusable", "true");
            s.set_children(root, &[item]);
            s.set_root(Some(root));
            s.layout(200.0, 120.0, 1.0);
        }

        let pos = ((20u32) << 16) | 20u32;
        host.handle_message(WM_MOUSEMOVE, 0, pos as LPARAM);
        host.handle_message(WM_LBUTTONDOWN, 0, pos as LPARAM);
        let focus_after_down = GetFocus();
        host.handle_message(WM_LBUTTONUP, 0, pos as LPARAM);

        assert_ne!(
            focus_after_down, overlay,
            "non-activating SceneHost must never call SetFocus(overlay) on pointer down"
        );
        assert_eq!(
            focus_after_down, focus_before,
            "non-activating SceneHost must leave thread focus untouched"
        );

        let events = host.drain_wire_events();
        assert!(
            events
                .iter()
                .any(|e| e.node == 10 && e.event == "hover-change" && e.payload == "true"),
            "expected hover-change on non-activating host, got {events:?}"
        );
        assert!(
            events
                .iter()
                .any(|e| e.node == 10 && e.event == "pointer-down"),
            "expected pointer-down on non-activating host, got {events:?}"
        );
        assert!(
            events.iter().any(|e| e.node == 10 && e.event == "click"),
            "expected click on non-activating host, got {events:?}"
        );

        DestroyWindow(overlay);
        DestroyWindow(owner);
    }
}

#[test]
fn scene_host_split_pane_sync_drag_keys_uia_and_removal_without_synth_leaks() {
    use crate::wire::Tree;
    use crate::wire_builder::Commands;
    use host_scene::parse_color;

    let mut tree = Tree::new();
    let mut c = Commands::new();
    // Root 600x400 container holding an uncontrolled split-pane with a live split-theme
    // carrier and two real prim-box panes.
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-align", Some("stretch"))
        .attr(1, "layout-w", Some("600"))
        .attr(1, "layout-h", Some("400"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("split-pane"))
        .attr(2, "split-orientation", Some("horizontal"))
        .attr(2, "split-initial-primary", Some("260"))
        .attr(2, "split-min-primary", Some("140"))
        .attr(2, "split-min-secondary", Some("180"))
        .attr(2, "split-height", Some("fill"))
        .element(3, 2, 0, "prim-box")
        .attr(3, "spec-kind", Some("split-theme"))
        .attr(3, "split-grip", Some("#112233FF"))
        .attr(3, "split-reduced-motion", Some("true"))
        .element(4, 2, 0, "prim-box")
        .attr(4, "fill", Some("#224466FF"))
        .element(5, 2, 0, "prim-box")
        .attr(5, "fill", Some("#664422FF"));
    c.apply(&mut tree).unwrap();

    let root_key = tree.key(1).unwrap();
    let split_key = tree.key(2).unwrap();
    let primary_key = tree.key(4).unwrap();
    let secondary_key = tree.key(5).unwrap();
    let split_id = NodeId(split_key as u64);
    let primary_id = NodeId(primary_key as u64);
    let secondary_id = NodeId(secondary_key as u64);

    let mut host = SceneHost::new(null_mut(), false, "SplitPane Integration");
    host.sync_wire_tree(&tree, root_key)
        .expect("sync split-pane tree");
    host.layout_scene_with_splits(600.0, 400.0, 1.0);

    // Initial layout: primary = 260, bar = 16 at x=260..276, secondary = 324.
    assert_eq!(host.split_pane_primary_size(split_id), Some(260.0));
    assert_eq!(
        host.scene().node(primary_id).unwrap().abs_rect.width(),
        260.0
    );
    assert_eq!(
        host.scene().node(secondary_id).unwrap().abs_rect.width(),
        324.0
    );

    let bar_id = host.split_panes.get(&split_id).unwrap().bar_node_id();
    let grip_id = host.split_panes.get(&split_id).unwrap().grip_node_id();
    assert_eq!(
        host.scene().node(grip_id).unwrap().paint_props.fill,
        parse_color("#112233FF")
    );
    assert_eq!(
        host.scene().node(bar_id).unwrap().a11y.value_max,
        Some(404.0)
    );

    let assert_no_synth_split_leak = |events: &[SceneWireEvent]| {
        for ev in events {
            assert!(
                ev.node == root_key
                    || ev.node == split_key
                    || ev.node == primary_key
                    || ev.node == secondary_key,
                "synthetic split-pane NodeId leaked onto the wire: {ev:?}"
            );
            assert!(
                !matches!(
                    ev.event,
                    "pointer-down"
                        | "pointer-move"
                        | "pointer-up"
                        | "click"
                        | "focus-change"
                        | "key-down"
                        | "a11y-action"
                ),
                "unexpected interactive split event leaked onto the wire: {ev:?}"
            );
        }
    };

    // 1. Pointer drag +40 DIP right (from x=268 to x=308) -> primary becomes 300 DIP.
    host.scene_mut()
        .pointer_down(268.0, 200.0, PointerButton::Primary);
    host.scene_mut()
        .pointer_move(308.0, 200.0, PointerButton::Primary);
    let mid_events = host.drain_wire_events();
    assert_no_synth_split_leak(&mid_events);
    assert_eq!(host.split_pane_primary_size(split_id), Some(300.0));
    // Re-layout before release (matching `present_if_dirty` on real WM_MOUSEMOVE) so the
    // bar moves to 300..316 under x=308.
    host.layout_scene_with_splits(600.0, 400.0, 1.0);
    assert_eq!(
        host.scene().node(primary_id).unwrap().abs_rect.width(),
        300.0
    );
    host.scene_mut()
        .pointer_up(308.0, 200.0, PointerButton::Primary);
    let up_events = host.drain_wire_events();
    assert_no_synth_split_leak(&up_events);

    // 2. Keyboard ArrowRight (+8 DIP -> 308) and ArrowLeft (-8 DIP -> 300) on focused bar.
    let _ = host.focus_node_or_first(split_id);
    assert_eq!(host.scene().focused(), Some(bar_id));
    host.scene_mut()
        .key_down(SceneKey::ArrowRight, Modifiers::default());
    let right_events = host.drain_wire_events();
    assert!(
        right_events.is_empty(),
        "synthetic split-pane key events must never leak onto the wire: {right_events:?}"
    );
    assert_eq!(host.split_pane_primary_size(split_id), Some(308.0));

    host.scene_mut()
        .key_down(SceneKey::ArrowLeft, Modifiers::default());
    assert!(host.drain_wire_events().is_empty());
    assert_eq!(host.split_pane_primary_size(split_id), Some(300.0));

    // 3. UIA set-value action updates primary size cleanly without wire leaks.
    host.scene_mut()
        .push_a11y_action(bar_id, "set-value:210".to_owned());
    assert!(host.drain_wire_events().is_empty());
    assert_eq!(host.split_pane_primary_size(split_id), Some(210.0));
    assert_eq!(
        host.scene().node(bar_id).unwrap().a11y.value_now,
        Some(210.0)
    );

    // Direct spec runner helper `set_split_pane_primary_size` clamps to [140, 404].
    assert_eq!(
        host.set_split_pane_primary_size(split_id, 500.0),
        Some(404.0)
    );
    assert_eq!(host.split_pane_primary_size(split_id), Some(404.0));

    // 4. Shrinking the container re-clamps primary automatically on layout.
    let mut shrink = Commands::new();
    shrink.attr(1, "layout-w", Some("380"));
    shrink.apply(&mut tree).unwrap();
    host.sync_wire_tree(&tree, root_key).unwrap();
    host.layout_scene_with_splits(380.0, 400.0, 1.0);
    assert_eq!(host.split_pane_primary_size(split_id), Some(184.0)); // 380 - 16 - 180
    assert_eq!(
        host.scene().node(primary_id).unwrap().abs_rect.width(),
        184.0
    );

    // 5. Removing the split-pane cleans up all synthetic nodes and targets.
    let mut remove = Commands::new();
    remove.remove(2);
    remove.apply(&mut tree).unwrap();
    host.sync_wire_tree(&tree, root_key).unwrap();
    assert!(host.split_panes.is_empty());
    assert!(host.split_targets.is_empty());
    assert!(host.scene().node(bar_id).is_none());
    assert!(host.scene().node(grip_id).is_none());
    assert_eq!(host.split_pane_primary_size(split_id), None);
}

#[test]
fn scene_host_prim_image_sync_and_capture_rgba_renders_pixels() {
    use crate::wire::Tree;
    use crate::wire_builder::Commands;

    assert!(super::is_primitive_tag("prim-image"));
    assert!(super::is_primitive_tag("prim-box"));
    assert!(super::is_primitive_tag("prim-layer"));
    assert!(!super::is_primitive_tag("ui-unknown"));

    let mut tree = Tree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-w", Some("64"))
        .attr(1, "layout-h", Some("64"))
        .element(2, 1, 0, "prim-image")
        .attr(2, "layout-w", Some("32"))
        .attr(2, "layout-h", Some("32"))
        .attr(2, "image-fit", Some("fill"));
    c.apply(&mut tree).unwrap();

    let root_key = tree.key(1).unwrap();
    let img_id = NodeId(tree.key(2).unwrap() as u64);

    let mut host = SceneHost::new(null_mut(), false, "Image Integration");
    host.sync_wire_tree(&tree, root_key)
        .expect("sync prim-image tree");
    assert_eq!(host.image_natural_size(img_id), None);

    // Upload a 4x4 opaque red premultiplied RGBA8 bitmap.
    let pixels: Vec<u8> = [255u8, 0, 0, 255].repeat(16);
    assert!(host.set_image_premul_rgba(img_id, 4, 4, pixels));
    assert_eq!(host.image_natural_size(img_id), Some((4, 4)));

    let mut comp = Compositor::new(false);
    let frame = comp
        .capture_rgba(host.scene_mut(), 64, 64, 1.0)
        .expect("capture prim-image");
    // Sample pixel (10, 10) inside the 32x32 image box: must be non-zero red.
    let idx = (10 * 64 + 10) * 4;
    assert_eq!(frame.pixels[idx], 255);
    assert_eq!(frame.pixels[idx + 1], 0);
    assert_eq!(frame.pixels[idx + 2], 0);
    assert_eq!(frame.pixels[idx + 3], 255);

    // Clear image resets natural size and produces transparent pixels.
    host.clear_image(img_id);
    assert_eq!(host.image_natural_size(img_id), None);
    let cleared = comp
        .capture_rgba(host.scene_mut(), 64, 64, 1.0)
        .expect("capture cleared prim-image");
    assert_eq!(cleared.pixels[idx + 3], 0);
}

#[test]
fn scene_host_forwards_panel_theme_and_scroll_view_theme_carriers_live() {
    use crate::wire::Tree;
    use crate::wire_builder::Commands;
    use host_scene::parse_color;

    let mut tree = Tree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("panel"))
        .attr(1, "layout-w", Some("200"))
        .attr(1, "layout-h", Some("100"))
        // Live panel-theme carrier child (Light mode).
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("panel-theme"))
        .attr(2, "fill", Some("#FFFFFF80"))
        .attr(2, "border-color", Some("#0000000F"))
        .attr(2, "border-width", Some("1"))
        .attr(2, "radius", Some("8"))
        // Real panel content: a hosted scroll view with a scroll-view-theme carrier.
        .element(3, 1, 0, "prim-scroll")
        .attr(3, "spec-kind", Some("scroll-view"))
        .attr(3, "sv-thumb", Some("#00000072"))
        .element(4, 3, 0, "prim-box")
        .attr(4, "spec-kind", Some("scroll-view-theme"))
        .attr(4, "sv-thumb", Some("#FFFFFF8B"))
        .attr(4, "sv-track", Some("#2C2C2CFF"))
        .element(5, 3, 0, "prim-text")
        .text(6, 5, 0, "Panel body");
    c.apply(&mut tree).unwrap();

    let panel_key = tree.key(1).unwrap();
    let scroll_key = tree.key(3).unwrap();
    let text_key = tree.key(5).unwrap();
    let panel_id = NodeId(panel_key as u64);
    let scroll_id = NodeId(scroll_key as u64);
    let text_id = NodeId(text_key as u64);

    let mut host = SceneHost::new(null_mut(), false, "Theme Carriers");
    host.sync_wire_tree(&tree, panel_key)
        .expect("sync panel with theme carrier");

    // Parent panel picks up live paint from panel-theme without mounting the carrier child.
    let panel_node = host.scene().node(panel_id).unwrap();
    assert_eq!(panel_node.paint_props.fill, parse_color("#FFFFFF80"));
    assert_eq!(
        panel_node.paint_props.border_color,
        parse_color("#0000000F")
    );
    assert_eq!(panel_node.paint_props.border_width.top, 1.0);
    assert_eq!(panel_node.paint_props.radius, 8.0);
    assert_eq!(panel_node.children, vec![scroll_id]);

    // Scroll view picks up live sv-* attrs from scroll-view-theme without mounting the carrier.
    let scroll_node = host.scene().node(scroll_id).unwrap();
    assert_eq!(scroll_node.children, vec![text_id]);
    assert_eq!(
        host.synced_attrs
            .get(&scroll_id)
            .and_then(|m| m.get("sv-thumb"))
            .map(String::as_str),
        Some("#FFFFFF8B")
    );
    assert_eq!(
        host.synced_attrs
            .get(&scroll_id)
            .and_then(|m| m.get("sv-track"))
            .map(String::as_str),
        Some("#2C2C2CFF")
    );

    // Switch panel-theme live to High Contrast Outline (2px border) and verify update.
    let mut hc = Commands::new();
    hc.attr(2, "fill", Some("#202020FF"))
        .attr(2, "border-color", Some("#FFFFFFFF"))
        .attr(2, "border-width", Some("2"));
    hc.apply(&mut tree).unwrap();
    host.sync_wire_tree(&tree, panel_key).unwrap();
    let panel_hc = host.scene().node(panel_id).unwrap();
    assert_eq!(panel_hc.paint_props.fill, parse_color("#202020FF"));
    assert_eq!(panel_hc.paint_props.border_color, parse_color("#FFFFFFFF"));
    assert_eq!(panel_hc.paint_props.border_width.top, 2.0);

    // Switch panel-theme to Transparent / NoBorder (attrs removed) -> parent clears fill/border.
    let mut clear = Commands::new();
    clear
        .attr(2, "fill", None)
        .attr(2, "border-color", None)
        .attr(2, "border-width", None);
    clear.apply(&mut tree).unwrap();
    host.sync_wire_tree(&tree, panel_key).unwrap();
    let panel_clear = host.scene().node(panel_id).unwrap();
    assert_eq!(panel_clear.paint_props.fill, None);
    assert_eq!(panel_clear.paint_props.border_color, None);
    assert_eq!(panel_clear.paint_props.border_width.top, 0.0);
}

#[test]
fn scene_host_loads_packaged_font_asset_safely_and_rejects_traversal() {
    use crate::wire::Tree;
    use crate::wire_builder::Commands;

    const FONT_BYTES: &[u8] = include_bytes!("../../tests/fixtures/fonts/IBMPlexSans-Bold.ttf");

    let scratch = crate::test_host::Scratch::new("scene-font-asset");
    let assets_dir = scratch.path().join("assets");
    let fonts_subdir = assets_dir.join("fonts");
    std::fs::create_dir_all(&fonts_subdir).unwrap();
    std::fs::write(fonts_subdir.join("IBMPlexSans-Bold.ttf"), FONT_BYTES).unwrap();
    // Place a decoy font outside `assets/` to verify path traversal is rejected.
    std::fs::write(scratch.path().join("outside.ttf"), FONT_BYTES).unwrap();

    let mut tree = Tree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .element(2, 1, 0, "prim-text")
        .attr(2, "font-asset", Some("fonts/IBMPlexSans-Bold.ttf"))
        .attr(2, "font-family", Some("IBM Plex Sans"))
        .attr(2, "font-weight", Some("700"))
        .text(3, 2, 0, "Packaged Font")
        .element(4, 1, 0, "prim-text")
        .attr(4, "font-asset", Some("../outside.ttf"))
        .text(5, 4, 0, "Traversal Rejected");
    c.apply(&mut tree).unwrap();

    let root_key = tree.key(1).unwrap();
    let mut host = SceneHost::new(null_mut(), false, "Font Asset");
    host.set_assets_dir(assets_dir);
    host.sync_wire_tree(&tree, root_key)
        .expect("sync packaged font tree");

    assert!(
        host.loaded_font_assets
            .contains("fonts/IBMPlexSans-Bold.ttf")
    );
    assert!(!host.loaded_font_assets.contains("../outside.ttf"));
    assert_eq!(host.loaded_font_assets.len(), 1);

    scratch.remove();
}
