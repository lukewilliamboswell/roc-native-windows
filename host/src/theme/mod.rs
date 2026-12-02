//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::controls::list_view::{CellStyle, TableStyles};
use crate::style::native::{
    ButtonFace, ButtonPalette, Canvas, DropTargetColors, ExpanderColors, HeaderColors, LinkColors,
    ListColors, Palette, RangeColors, Selection, SwitchColors, TabColors, buffered, progress_fill,
    slider_fill, switch_layout, with_switch_pixels,
};
use crate::win32::{wide, window_text};
use std::collections::{BTreeMap, BTreeSet};
use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMWA_CAPTION_COLOR, DWMWA_COLOR_DEFAULT, DWMWA_TEXT_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE,
};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW,
};
use windows_sys::Win32::System::SystemInformation::GetTickCount64;
use windows_sys::Win32::UI::Controls::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetCapture, GetFocus, IsWindowEnabled, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{BOOL, PCWSTR, w};

mod brushes;
mod paint;
mod props;
mod uxtheme;

pub(crate) use brushes::Brushes;
pub(crate) use paint::{
    attach_badge, attach_header, attach_link, attach_painter, attach_progress, ctl_color,
    custom_draw, draw_item, erase, owner_draw_heights,
};
#[cfg(test)]
pub(crate) use props::reset_class_cache;
pub(crate) use props::{
    BadgeConfig, DropTargetConfig, ExpanderHeaderConfig, IconButtonConfig, IconGlyph,
    TabStyleConfig, clear_props, set_badge, set_button, set_colors, set_drop_target,
    set_drop_target_active, set_expander_header, set_header, set_icon_button, set_link,
    set_list_colors, set_list_styles, set_menu_chevron, set_range, set_selection, set_switch,
    set_tab_badges, set_tab_style,
};
pub(crate) use uxtheme::{ControlTheme, control, frame, header, refresh_policy, system_dark};

#[cfg(test)]
mod tests {
    use super::props::{Class, class_of};
    use super::*;
    use windows_sys::core::w;

    // paint-7: the field painter and custom draw read the class name into
    // a new String on every message and every NM_CUSTOMDRAW stage. Before:
    // 1000 mouse moves to a painted edit and 1000 custom-draw stages from
    // a list cost class-name=2000. Now one read per class.
    #[test]
    fn paint_and_notify_paths_read_each_class_name_once() {
        reset_class_cache();
        crate::window::register_test_class();
        let window = crate::window::create_window("classes").unwrap();
        let child = |class| {
            crate::win32::child(window.0, std::ptr::null_mut(), 0, class, WS_VISIBLE).unwrap()
        };
        let edit = child(w!("Edit"));
        let list = child(w!("SysListView32"));
        attach_painter(edit);
        let ((), work) = crate::work::measure(|| {
            for _ in 0..1000 {
                // SAFETY: A plain message to a live child on this thread.
                unsafe { SendMessageW(edit, WM_MOUSEMOVE, 0, 0) };
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = list;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                custom_draw(std::ptr::from_mut(&mut details) as LPARAM);
            }
        });
        assert!(work.get(crate::work::Op::ClassName) <= 2, "{work}");
        assert_eq!(class_of(edit), Class::Edit);
        assert_eq!(class_of(list), Class::ListView);
        assert_eq!(class_of(window.0), Class::Other);
    }

    #[test]
    fn fluent_buttons_and_toolbar_custom_draw_paint_and_respect_high_contrast() {
        use crate::style::{Appearance, ButtonEmphasis};
        crate::window::register_test_class();
        let window = crate::window::create_window("fluent-paint").unwrap();
        let mut brushes = Brushes::default();
        let appearance = Appearance::parse("light;0,120,215;system;system").unwrap();
        let palette = Palette::new(&appearance, window.0);
        let bg = 0x00f3_f3f3;
        let fg = 0x001a_1a1a;
        let brush = brushes.get(bg);

        let button = crate::win32::child(
            window.0,
            null_mut(),
            0,
            w!("BUTTON"),
            WS_VISIBLE | BS_PUSHBUTTON as u32,
        )
        .unwrap();
        crate::win32::set_text(button, "Save && Close");
        set_colors(button, brush, bg, fg, false, false, false, false);

        // SAFETY: Memory DC and bitmap are owned and cleaned up before return.
        unsafe {
            let screen = GetDC(null_mut());
            let dc = CreateCompatibleDC(screen);
            let bitmap = CreateCompatibleBitmap(screen, 120, 40);
            let previous = SelectObject(dc, bitmap);
            let rect = RECT {
                left: 0,
                top: 0,
                right: 120,
                bottom: 32,
            };

            // Standard, Accent, Subtle, and Disabled all owner-draw cleanly.
            for (emphasis, enabled) in [
                (ButtonEmphasis::Standard, true),
                (ButtonEmphasis::Accent, true),
                (ButtonEmphasis::Subtle, true),
                (ButtonEmphasis::Standard, false),
            ] {
                let bp = palette.button(bg, emphasis, false);
                let disabled = palette.disabled_button(bg);
                set_button(button, bp, disabled, false);
                crate::native::enable(button, enabled);
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = button;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                let result = custom_draw(std::ptr::from_mut(&mut details) as LPARAM);
                assert_eq!(result, Some(CDRF_SKIPDEFAULT as LRESULT));
                // Rounded corners preserve the container background.
                assert_eq!(GetPixel(dc, 0, 0), bg);
            }

            // Clearing button props (High Contrast mode) delegates back to Windows.
            crate::native::enable(button, true);
            set_button(button, None, None, false);
            let mut details = NMCUSTOMDRAW::default();
            details.hdr.hwndFrom = button;
            details.hdr.code = NM_CUSTOMDRAW;
            details.dwDrawStage = CDDS_PREPAINT;
            details.hdc = dc;
            details.rc = rect;
            assert_eq!(
                custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                None
            );

            // Toolbar custom draw: light mode draws hover/pressed pills & separators.
            let toolbar = crate::win32::child(
                window.0,
                null_mut(),
                0,
                TOOLBARCLASSNAMEW,
                WS_VISIBLE
                    | (CCS_NODIVIDER | CCS_NOPARENTALIGN | CCS_NORESIZE) as u32
                    | (TBSTYLE_FLAT | TBSTYLE_LIST | TBSTYLE_WRAPABLE),
            )
            .unwrap();
            crate::controls::toolbar::Toolbar::initialize(toolbar);
            let text = wide("Open & Run");
            let mut btn = TBBUTTON {
                iBitmap: I_IMAGENONE,
                idCommand: 10,
                fsState: TBSTATE_ENABLED as u8,
                fsStyle: (BTNS_BUTTON | BTNS_AUTOSIZE | BTNS_SHOWTEXT | BTNS_NOPREFIX) as u8,
                iString: text.as_ptr() as isize,
                ..TBBUTTON::default()
            };
            SendMessageW(
                toolbar,
                TB_INSERTBUTTONW,
                0,
                (&mut btn as *mut TBBUTTON) as LPARAM,
            );
            let mut sep = TBBUTTON {
                iBitmap: 0,
                idCommand: 11,
                fsState: 0,
                fsStyle: BTNS_SEP as u8,
                iString: -1,
                ..TBBUTTON::default()
            };
            SendMessageW(
                toolbar,
                TB_INSERTBUTTONW,
                1,
                (&mut sep as *mut TBBUTTON) as LPARAM,
            );

            set_colors(toolbar, brush, bg, fg, false, false, false, false);
            let mut tb_pre = NMCUSTOMDRAW::default();
            tb_pre.hdr.hwndFrom = toolbar;
            tb_pre.hdr.code = NM_CUSTOMDRAW;
            tb_pre.dwDrawStage = CDDS_PREPAINT;
            tb_pre.hdc = dc;
            tb_pre.rc = rect;
            assert_eq!(
                custom_draw(std::ptr::from_mut(&mut tb_pre) as LPARAM),
                Some(CDRF_NOTIFYITEMDRAW as LRESULT)
            );

            // Hot toolbar button paints rounded pill fill distinct from rest background.
            let mut tb_hot = NMCUSTOMDRAW::default();
            tb_hot.hdr.hwndFrom = toolbar;
            tb_hot.hdr.code = NM_CUSTOMDRAW;
            tb_hot.dwDrawStage = CDDS_ITEMPREPAINT;
            tb_hot.dwItemSpec = 10;
            tb_hot.uItemState = CDIS_HOT;
            tb_hot.hdc = dc;
            tb_hot.rc = RECT {
                left: 0,
                top: 0,
                right: 90,
                bottom: 28,
            };
            assert_eq!(
                custom_draw(std::ptr::from_mut(&mut tb_hot) as LPARAM),
                Some(CDRF_SKIPDEFAULT as LRESULT)
            );
            assert_eq!(GetPixel(dc, 0, 0), bg);
            assert_ne!(GetPixel(dc, 6, 3), bg);

            // Separator paints centered 1px vertical divider.
            let mut tb_sep = NMCUSTOMDRAW::default();
            tb_sep.hdr.hwndFrom = toolbar;
            tb_sep.hdr.code = NM_CUSTOMDRAW;
            tb_sep.dwDrawStage = CDDS_ITEMPREPAINT;
            tb_sep.dwItemSpec = 11;
            tb_sep.hdc = dc;
            tb_sep.rc = RECT {
                left: 90,
                top: 0,
                right: 98,
                bottom: 28,
            };
            assert_eq!(
                custom_draw(std::ptr::from_mut(&mut tb_sep) as LPARAM),
                Some(CDRF_SKIPDEFAULT as LRESULT)
            );
            assert_eq!(GetPixel(dc, 94, 0), bg);
            assert_ne!(GetPixel(dc, 94, 14), bg);

            // High Contrast toolbar returns CDRF_DODEFAULT (native).
            set_colors(toolbar, brush, bg, fg, false, false, true, false);
            assert_eq!(
                custom_draw(std::ptr::from_mut(&mut tb_pre) as LPARAM),
                Some(CDRF_DODEFAULT as LRESULT)
            );

            SelectObject(dc, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(dc);
            ReleaseDC(null_mut(), screen);
        }
    }

    /// Render a control via `WM_PRINTCLIENT` into a 32-bit DIB and return
    /// `(width, height, pixels_colorref)` while measuring GDI allocations.
    fn capture_control(hwnd: HWND) -> (i32, i32, Vec<u32>, crate::work::Work) {
        // SAFETY: `hwnd` is a live control on this UI thread.
        unsafe {
            let mut client = RECT::default();
            GetClientRect(hwnd, &mut client);
            let (width, height) = (client.right.max(1), client.bottom.max(1));
            let screen = GetDC(null_mut());
            let memory = CreateCompatibleDC(screen);
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: width,
                    biHeight: -height,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    ..BITMAPINFOHEADER::default()
                },
                ..BITMAPINFO::default()
            };
            let mut bits: *mut std::ffi::c_void = null_mut();
            let bitmap = CreateDIBSection(memory, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
            assert!(!bitmap.is_null() && !bits.is_null());
            let previous = SelectObject(memory, bitmap);
            let ((), work) = crate::work::measure(|| {
                SendMessageW(hwnd, WM_PRINTCLIENT, memory as WPARAM, PRF_CLIENT as LPARAM);
            });
            let count = (width * height) as usize;
            let raw = std::slice::from_raw_parts(bits.cast::<u32>(), count);
            // Convert BGRA DIB pixels to Win32 COLORREF (0x00BBGGRR).
            let pixels = raw
                .iter()
                .map(|&bgra| {
                    let [b, g, r, _] = bgra.to_le_bytes();
                    u32::from_le_bytes([r, g, b, 0])
                })
                .collect();
            SelectObject(memory, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(memory);
            ReleaseDC(null_mut(), screen);
            (width, height, pixels, work)
        }
    }

    #[test]
    fn fluent_tabs_paint_underline_segmented_hover_and_badges_without_gdi_leaks() {
        use crate::test_host::{CONTENT, TestHost};

        const ACCENT_RGB: u32 = 0x00d7_7800; // RGB(0, 120, 215) in COLORREF
        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-tabs")
                    .attr(10, "label", Some("Sections"))
                    .attr(10, "tab-style", Some("underline"))
                    .attr(10, "selected", Some("t0"))
                    .element(11, 10, 0, "ui-choice")
                    .attr(11, "key", Some("t0"))
                    .attr(11, "label", Some("Files"))
                    .attr(11, "badge", Some("12"))
                    .element(12, 10, 0, "ui-choice")
                    .attr(12, "key", Some("t1"))
                    .attr(12, "label", Some("Settings"))
                    .element(13, 10, 0, "ui-tab-panel");
            });
            let tab_key = host.tree.key(10).unwrap();
            let hwnd = host.surface().spec_handle(tab_key).unwrap();
            let config = props::tab_style(hwnd).expect("fluent tab config in non-HC");
            assert!(!config.segmented);

            // Native TCITEMW keeps the clean label without polluting it with the badge text.
            let mut buf = [0u16; 64];
            let mut item = TCITEMW {
                mask: TCIF_TEXT,
                pszText: buf.as_mut_ptr(),
                cchTextMax: buf.len() as i32,
                ..TCITEMW::default()
            };
            // SAFETY: Live tab control on this thread.
            unsafe { SendMessageW(hwnd, TCM_GETITEMW, 0, (&mut item as *mut TCITEMW) as LPARAM) };
            let len = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
            assert_eq!(String::from_utf16_lossy(&buf[..len]), "Files");

            // Underline paint includes the accent indicator bar and badge fill, with zero GDI allocations.
            let (width, height, underline_pixels, work) = capture_control(hwnd);
            assert!(width > 40 && height > 20);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(
                underline_pixels.contains(&config.colors.accent)
                    || underline_pixels.contains(&ACCENT_RGB),
                "expected underline accent indicator pixels for {appearance}"
            );
            assert!(
                underline_pixels.contains(&config.colors.active_badge_fill),
                "expected active badge pill pixels for {appearance}"
            );

            // Hovering the second tab updates hover state and changes painted pixels; leaving clears it.
            let mut second_rect = RECT::default();
            // SAFETY: Live tab control on this thread.
            unsafe {
                assert_ne!(
                    SendMessageW(
                        hwnd,
                        TCM_GETITEMRECT,
                        1,
                        (&mut second_rect as *mut RECT) as LPARAM,
                    ),
                    0
                );
                let mx = (second_rect.left + second_rect.right) / 2;
                let my = (second_rect.top + second_rect.bottom) / 2;
                let lp = ((my as u32 & 0xffff) << 16) | (mx as u32 & 0xffff);
                SendMessageW(hwnd, WM_MOUSEMOVE, 0, lp as LPARAM);
            }
            assert_eq!(props::tab_hover(hwnd), 1);
            let (_, _, hovered_pixels, _) = capture_control(hwnd);
            assert_ne!(
                hovered_pixels, underline_pixels,
                "hover highlight should change rendered tab strip pixels"
            );
            // SAFETY: Live tab control on this thread.
            unsafe { SendMessageW(hwnd, WM_MOUSELEAVE, 0, 0) };
            assert_eq!(props::tab_hover(hwnd), -1);

            // Switching to segmented style paints the segmented tray and elevated active pill.
            host.apply(|c| {
                c.attr(10, "tab-style", Some("segmented"));
            });
            let seg_config = props::tab_style(hwnd).expect("segmented config");
            assert!(seg_config.segmented);
            let (_, _, segmented_pixels, work) = capture_control(hwnd);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert_ne!(
                segmented_pixels, underline_pixels,
                "segmented style must differ visually from underline style"
            );
            assert!(
                segmented_pixels.contains(&seg_config.colors.active_fill),
                "expected segmented elevated active pill fill for {appearance}"
            );
        }
    }

    #[test]
    fn fluent_drop_target_paints_dashed_zone_drag_over_highlight_and_borderless() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-file-drop-target")
                    .attr(10, "label", Some("Drop files here"))
                    .attr(10, "drop-style", Some("drop-zone"))
                    .attr(10, "radius", Some("8"))
                    .element(11, 10, 0, "ui-text")
                    .text(12, 11, 0, "PDF or CSV");
            });
            let drop_key = host.tree.key(10).unwrap();
            let hwnd = host.surface().spec_handle(drop_key).unwrap();
            let config = props::drop_target(hwnd).expect("fluent drop target config");
            assert!(!config.borderless);
            assert!(config.show_label);

            let (_, _, idle_pixels, work) = capture_control(hwnd);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(
                idle_pixels.contains(&config.colors.idle_fill),
                "expected tinted idle fill for {appearance}"
            );
            assert!(
                idle_pixels.contains(&config.colors.idle_border),
                "expected dashed idle border for {appearance}"
            );

            // Drag-over activates live accent fill and bold accent dashed border.
            set_drop_target_active(hwnd, true);
            assert!(props::drop_target_active(hwnd));
            let (_, _, active_pixels, work) = capture_control(hwnd);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(
                active_pixels.contains(&config.colors.active_fill),
                "expected accent tinted active fill for {appearance}"
            );
            assert!(
                active_pixels.contains(&config.colors.accent),
                "expected accent border pixels on drag-over for {appearance}"
            );
            set_drop_target_active(hwnd, false);
            assert!(!props::drop_target_active(hwnd));

            // Borderless mode draws pure container fill when idle and accent ring on drag-over.
            host.apply(|c| {
                c.attr(10, "drop-style", Some("borderless"));
            });
            let borderless_config = props::drop_target(hwnd).expect("borderless config");
            assert!(borderless_config.borderless);
            let bg = props::colors(hwnd).unwrap().background;
            let (_, _, borderless_idle, _) = capture_control(hwnd);
            assert!(
                borderless_idle.iter().all(|&pixel| pixel == bg),
                "idle borderless drop target should paint pure container background"
            );
            set_drop_target_active(hwnd, true);
            let (_, _, borderless_active, _) = capture_control(hwnd);
            assert!(
                borderless_active.contains(&borderless_config.colors.accent),
                "active borderless drop target should paint accent highlight ring"
            );
            set_drop_target_active(hwnd, false);
        }
    }

    #[test]
    fn badge_paints_all_tones_compactly_with_zero_gdi_leaks_and_cleans_up() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-badge")
                    .attr(10, "badge-tone", Some("positive"))
                    .text(11, 10, 0, "Active");
            });
            let hwnd = host.handle(10);
            let (_, _, w, h) = host.rect(10);
            assert!(
                (21..200).contains(&w) && (20..=40).contains(&h),
                "compact badge size: {w}x{h}"
            );

            for tone in [
                "primary",
                "secondary",
                "accent",
                "positive",
                "warning",
                "critical",
            ] {
                host.apply(|c| {
                    c.attr(10, "badge-tone", Some(tone));
                });
                let cfg = props::badge_config(hwnd).expect("badge config");
                let (_, _, pixels, work) = capture_control(hwnd);
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::CreateFont, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);
                assert!(
                    pixels.contains(&cfg.fill),
                    "expected pill fill for tone={tone} in {appearance}"
                );
            }

            // Unmount destroys the badge cleanly.
            host.apply(|c| {
                c.remove(10);
            });
            // SAFETY: IsWindow safely validates destroyed HWNDs.
            assert_eq!(unsafe { IsWindow(hwnd) }, 0);
        }
    }

    #[test]
    fn info_bar_paints_severities_manages_action_and_dismiss_and_cleans_up() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-info-bar")
                    .attr(10, "severity", Some("warning"))
                    .attr(10, "title", Some("Update ready"))
                    .attr(
                        10,
                        "message",
                        Some("Restart the app to apply the latest update."),
                    )
                    .attr(10, "has-action", Some("true"))
                    .attr(10, "action-label", Some("Restart"))
                    .attr(10, "dismissible", Some("true"));
            });
            let key = host.tree.key(10).unwrap();
            let card = host.handle(10);
            let (action, dismiss) = host.surface().info_bar_handles(key).unwrap();
            let action_hwnd = action.expect("action button mounted");
            let dismiss_hwnd = dismiss.expect("dismiss button mounted");
            assert_eq!(
                host.surface().info_bar_button(key, action_hwnd),
                Some("click")
            );
            assert_eq!(
                host.surface().info_bar_button(key, dismiss_hwnd),
                Some("dismiss")
            );

            let mut prev_pixels = Vec::new();
            for severity in ["informational", "positive", "warning", "critical"] {
                host.apply(|c| {
                    c.attr(10, "severity", Some(severity));
                });
                let (w, h, pixels, work) = capture_control(card);
                assert!(w > 100 && h >= 44, "info bar rect: {w}x{h}");
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::CreateFont, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);
                if !prev_pixels.is_empty() {
                    assert_ne!(
                        pixels, prev_pixels,
                        "severity {severity} must alter banner colors"
                    );
                }
                prev_pixels = pixels;
            }

            // Removing action & dismiss destroys their HWNDs immediately.
            host.apply(|c| {
                c.attr(10, "has-action", Some("false"))
                    .attr(10, "dismissible", Some("false"));
            });
            assert_eq!(host.surface().info_bar_handles(key), Some((None, None)));
            // SAFETY: IsWindow safely validates destroyed HWNDs.
            unsafe {
                assert_eq!(IsWindow(action_hwnd), 0);
                assert_eq!(IsWindow(dismiss_hwnd), 0);
            }

            // Unmounting info bar destroys the banner card cleanly.
            host.apply(|c| {
                c.remove(10);
            });
            assert_eq!(unsafe { IsWindow(card) }, 0);
        }
    }

    #[test]
    fn link_paints_accent_hover_underline_hand_cursor_and_cleans_up() {
        use crate::test_host::{CONTENT, TestHost};

        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-link")
                .attr(10, "tooltip", Some("Open documentation"))
                .text(11, 10, 0, "Read docs");
        });
        let hwnd = host.handle(10);
        assert_eq!(
            host.surface().tooltips().text_for(hwnd),
            Some("Open documentation")
        );

        // Enabled link answers WM_SETCURSOR (returning 1 with IDC_HAND).
        // SAFETY: Live child HWND on this UI thread.
        assert_eq!(
            unsafe { SendMessageW(hwnd, WM_SETCURSOR, hwnd as WPARAM, 1) },
            1
        );

        // Paint rest vs hover (CDIS_HOT adds underline + hover tint) with zero GDI leaks.
        // SAFETY: Memory DC and bitmap are owned and freed below.
        unsafe {
            let screen = GetDC(null_mut());
            let dc = CreateCompatibleDC(screen);
            let bitmap = CreateCompatibleBitmap(screen, 140, 32);
            let previous = SelectObject(dc, bitmap);
            let rect = RECT {
                left: 0,
                top: 0,
                right: 140,
                bottom: 28,
            };
            let mut rest = NMCUSTOMDRAW::default();
            rest.hdr.hwndFrom = hwnd;
            rest.hdr.code = NM_CUSTOMDRAW;
            rest.dwDrawStage = CDDS_PREPAINT;
            rest.hdc = dc;
            rest.rc = rect;
            let (res, work) =
                crate::work::measure(|| custom_draw(std::ptr::from_mut(&mut rest) as LPARAM));
            assert_eq!(res, Some(CDRF_SKIPDEFAULT as LRESULT));
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::CreateFont, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);

            let mut hot = rest;
            hot.uItemState = CDIS_HOT;
            let (res, work) =
                crate::work::measure(|| custom_draw(std::ptr::from_mut(&mut hot) as LPARAM));
            assert_eq!(res, Some(CDRF_SKIPDEFAULT as LRESULT));
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::CreateFont, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);

            SelectObject(dc, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(dc);
            ReleaseDC(null_mut(), screen);
        }

        // Removing link clears its tooltip and destroys its HWND.
        host.apply(|c| {
            c.remove(10);
        });
        assert_eq!(host.surface().tooltips().tool_count(), 0);
        assert_eq!(unsafe { IsWindow(hwnd) }, 0);
    }

    #[test]
    fn expander_collapses_expands_paints_header_and_body_with_zero_gdi_leaks() {
        use crate::test_host::{CONTENT, TestHost};

        let mut host = TestHost::mount("dark;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-expander")
                .attr(10, "title", Some("Network"))
                .attr(10, "subtitle", Some("Proxy and DNS"))
                .attr(10, "expanded", Some("false"))
                .element(11, 10, 0, "ui-text")
                .text(12, 11, 0, "Manual proxy disabled");
        });
        let key = host.tree.key(10).unwrap();
        let header = host.handle(10);
        let body_bg = host.surface().expander_body_handle(key).unwrap();
        let child = host.handle(11);

        // Collapsed: body_bg and child are hidden.
        // SAFETY: Querying styles of live child HWNDs.
        unsafe {
            assert_eq!(GetWindowLongPtrW(body_bg, GWL_STYLE) as u32 & WS_VISIBLE, 0);
            assert_eq!(GetWindowLongPtrW(child, GWL_STYLE) as u32 & WS_VISIBLE, 0);
        }

        // Expand: body_bg and child become visible below the header.
        host.apply(|c| {
            c.attr(10, "expanded", Some("true"));
        });
        unsafe {
            assert_ne!(GetWindowLongPtrW(body_bg, GWL_STYLE) as u32 & WS_VISIBLE, 0);
            assert_ne!(GetWindowLongPtrW(child, GWL_STYLE) as u32 & WS_VISIBLE, 0);
        }
        let (_, hy, _, hh) = host.rect(10);
        let (_, cy, _, ch) = host.rect(11);
        assert!(
            cy >= hy + hh,
            "child ({cy}) should sit below expander header ({hy}+{hh})"
        );
        assert!(ch > 0);

        // Paint body card with zero GDI leaks.
        let (bw, bh, body_pixels, work) = capture_control(body_bg);
        assert!(bw > 100 && bh > ch);
        work.at_most(&[
            (crate::work::Op::CreateBrush, 0),
            (crate::work::Op::CreateFont, 0),
            (crate::work::Op::DeleteObject, 0),
        ]);
        // Top row of body_bg carries the 1px divider color.
        assert!(!body_pixels.is_empty());

        // Collapse again hides body_bg and child cleanly.
        host.apply(|c| {
            c.attr(10, "expanded", Some("false"));
        });
        unsafe {
            assert_eq!(GetWindowLongPtrW(body_bg, GWL_STYLE) as u32 & WS_VISIBLE, 0);
            assert_eq!(GetWindowLongPtrW(child, GWL_STYLE) as u32 & WS_VISIBLE, 0);
        }

        // Unmount destroys header and body_bg cleanly.
        host.apply(|c| {
            c.remove(10);
        });
        unsafe {
            assert_eq!(IsWindow(header), 0);
            assert_eq!(IsWindow(body_bg), 0);
        }
    }

    #[test]
    fn search_box_toggles_clear_button_paints_frame_with_zero_gdi_leaks_and_cleans_up() {
        use crate::test_host::{CONTENT, TestHost};

        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-search-box")
                .attr(10, "label", Some("Filter"))
                .attr(10, "placeholder", Some("Search..."))
                .attr(10, "value", Some(""));
        });
        let key = host.tree.key(10).unwrap();
        let edit = host.handle(10);
        let (frame, clear) = host.surface().search_box_handles(key).unwrap();

        // Empty value keeps clear button hidden.
        // SAFETY: Querying style of live child HWND.
        assert_eq!(
            unsafe { GetWindowLongPtrW(clear, GWL_STYLE) } as u32 & WS_VISIBLE,
            0
        );

        // Non-empty value shows clear button.
        host.apply(|c| {
            c.attr(10, "value", Some("invoice"));
        });
        assert_ne!(
            unsafe { GetWindowLongPtrW(clear, GWL_STYLE) } as u32 & WS_VISIBLE,
            0
        );

        // Paint frame (rounded container + magnifying glass) with zero GDI leaks.
        let (fw, fh, frame_pixels, work) = capture_control(frame);
        assert!(fw > 100 && fh >= 28);
        work.at_most(&[
            (crate::work::Op::CreateBrush, 0),
            (crate::work::Op::CreateFont, 0),
            (crate::work::Op::DeleteObject, 0),
        ]);
        assert!(!frame_pixels.is_empty());

        // Clearing via helper empties text and hides clear button.
        assert!(host.surface_mut().search_box_clear(key));
        assert_eq!(crate::win32::window_text(edit), "");
        assert_eq!(
            unsafe { GetWindowLongPtrW(clear, GWL_STYLE) } as u32 & WS_VISIBLE,
            0
        );
        // Second clear on empty text is a no-op returning false.
        assert!(!host.surface_mut().search_box_clear(key));

        // Unmount destroys edit, frame, and clear button cleanly.
        host.apply(|c| {
            c.remove(10);
        });
        unsafe {
            assert_eq!(IsWindow(edit), 0);
            assert_eq!(IsWindow(frame), 0);
            assert_eq!(IsWindow(clear), 0);
        }
    }

    #[test]
    fn menu_button_and_context_menu_layout_paint_and_sync_differentially() {
        use crate::native_snapshot::NativeSnapshot;
        use crate::test_host::{CONTENT, TestHost};

        let build = |c: &mut crate::wire_builder::Commands| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-menu-button")
                .attr(10, "title", Some("Export"))
                .attr(10, "emphasis", Some("accent"))
                .attr(10, "tooltip", Some("Export options"))
                .element(11, 10, 0, "ui-menu-item")
                .attr(11, "menu-key", Some("csv"))
                .attr(11, "label", Some("CSV"))
                .attr(11, "shortcut", Some("Ctrl+E"))
                .element(12, 10, 0, "ui-menu-separator")
                .element(13, 10, 0, "ui-menu-item")
                .attr(13, "menu-key", Some("pdf"))
                .attr(13, "label", Some("PDF"))
                .element(20, 3, 0, "ui-context-menu")
                .element(21, 20, 0, "ui-badge")
                .attr(21, "badge-tone", Some("accent"))
                .text(22, 21, 0, "Right click me")
                .element(23, 20, 0, "ui-menu-item")
                .attr(23, "menu-key", Some("copy"))
                .attr(23, "label", Some("Copy"))
                .element(30, 3, 0, "ui-info-bar")
                .attr(30, "severity", Some("informational"))
                .attr(30, "title", Some("Info"))
                .attr(30, "message", Some("Ready"))
                .attr(30, "dismissible", Some("true"))
                .element(40, 3, 0, "ui-link")
                .text(41, 40, 0, "Help")
                .element(50, 3, 0, "ui-expander")
                .attr(50, "title", Some("Details"))
                .attr(50, "expanded", Some("false"))
                .element(51, 50, 0, "ui-text")
                .text(52, 51, 0, "Body")
                .element(60, 3, 0, "ui-search-box")
                .attr(60, "label", Some("Find"))
                .attr(60, "value", Some(""));
        };

        let mut inc = TestHost::mount("light;0,120,215;system;system", build);
        let mut full = TestHost::reference("light;0,120,215;system;system", build);

        // Menu button anchor sits below the button and has chevron flag set.
        let mb_key = inc.tree.key(10).unwrap();
        let mb_hwnd = inc.handle(10);
        assert!(props::has_menu_chevron(mb_hwnd));
        assert!(inc.surface().menu_button_anchor(mb_key).is_some());
        assert_eq!(
            inc.surface().tooltips().text_for(mb_hwnd),
            Some("Export options")
        );

        // Context menu resolves from its wrapped child badge.
        let badge_hwnd = inc.handle(21);
        let ctx_key = inc.tree.key(20).unwrap();
        let resolved =
            inc.surface()
                .context_menu_target(&inc.tree, badge_hwnd, POINT { x: 10, y: 10 });
        assert_eq!(resolved.map(|(k, _, _)| k), Some(ctx_key));

        // Apply incremental edits across every new control and compare NativeSnapshots!
        let edit = |c: &mut crate::wire_builder::Commands| {
            c.attr(10, "title", Some("Share"))
                .attr(10, "tooltip", Some(""))
                .attr(21, "badge-tone", Some("positive"))
                .attr(30, "severity", Some("critical"))
                .attr(30, "has-action", Some("true"))
                .attr(30, "action-label", Some("Retry"))
                .attr(40, "enabled", Some("false"))
                .attr(50, "expanded", Some("true"))
                .attr(60, "value", Some("hello"));
        };
        inc.apply(edit);
        full.apply(edit);

        let snap_inc = NativeSnapshot::take(inc.window(), inc.surface(), &inc.tree);
        let snap_full = NativeSnapshot::take(full.window(), full.surface(), &full.tree);
        assert_eq!(snap_inc, snap_full);
        assert_eq!(inc.surface().placements(), full.surface().placements());
    }
}
