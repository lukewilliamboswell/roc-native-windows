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
    UIA_CheckBoxControlTypeId, UIA_ControlTypePropertyId, UIA_EditControlTypeId,
    UIA_ImageControlTypeId, UIA_InvokePatternId, UIA_IsEnabledPropertyId, UIA_IsPasswordPropertyId,
    UIA_LiveSettingPropertyId, UIA_NamePropertyId, UIA_ProgressBarControlTypeId,
    UIA_RadioButtonControlTypeId, UIA_RangeValuePatternId, UIA_SelectionItemPatternId,
    UIA_SliderControlTypeId, UIA_TextPatternId, UIA_TogglePatternId, UIA_ValuePatternId,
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
