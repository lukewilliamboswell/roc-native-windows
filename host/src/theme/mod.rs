//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::controls::list_view::{CellStyle, TableStyles};
use crate::style::native::{
    ButtonFace, ButtonPalette, Canvas, DropTargetColors, HeaderColors, ListColors, Palette,
    RangeColors, Selection, SwitchColors, TabColors, buffered, draw_tabular_text, progress_fill,
    slider_fill, switch_layout, with_switch_pixels,
};
use crate::win32::{wide, window_text};
use std::collections::{BTreeMap, BTreeSet};
use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMWA_BORDER_COLOR, DWMWA_CAPTION_COLOR, DWMWA_COLOR_DEFAULT, DWMWA_COLOR_NONE,
    DWMWA_TEXT_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE, DWMWA_WINDOW_CORNER_PREFERENCE,
    DWMWCP_DEFAULT,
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
    attach_header, attach_painter, attach_progress, ctl_color, custom_draw, draw_item, erase,
    owner_draw_heights,
};
#[cfg(test)]
pub(crate) use props::reset_class_cache;
pub(crate) use props::{
    DropTargetConfig, TabStyleConfig, clear_props, set_button, set_button_glyph, set_colors,
    set_drop_target, set_drop_target_active, set_header, set_list_colors, set_list_styles,
    set_list_tabular, set_range, set_selection, set_switch, set_tab_badges, set_tab_glyphs,
    set_tab_style, set_toolbar_glyphs,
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
    fn vector_glyphs_paint_on_buttons_toolbars_tabs_and_standalone_icon_without_gdi_leaks() {
        use crate::style::{Appearance, ButtonEmphasis, native::Fonts};
        use crate::test_host::{CONTENT, TestHost};

        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-button")
                .attr(10, "emphasis", Some("critical"))
                .attr(10, "command-icon", Some("glyph:E74D"))
                .text(11, 10, 0, "Delete")
                .element(12, 3, 0, "ui-icon")
                .attr(12, "glyph", Some("E713"))
                .attr(12, "size", Some("24"))
                .attr(12, "tone", Some("critical"))
                .attr(12, "graphic-kind", Some("described"))
                .attr(12, "label", Some("Settings"))
                .element(20, 3, 0, "ui-toolbar")
                .attr(20, "label", Some("Actions"))
                .element(21, 20, 0, "ui-toolbar-button")
                .attr(21, "command-key", Some("save"))
                .attr(21, "command-icon", Some("glyph:E74E"))
                .text(22, 21, 0, "Save")
                .element(30, 3, 0, "ui-tabs")
                .attr(30, "label", Some("Views"))
                .attr(30, "tab-style", Some("underline"))
                .attr(30, "selected", Some("home"))
                .element(31, 30, 0, "ui-choice")
                .attr(31, "key", Some("home"))
                .attr(31, "label", Some("Home"))
                .attr(31, "command-icon", Some("glyph:E80F"))
                .element(32, 30, 0, "ui-choice")
                .attr(32, "key", Some("settings"))
                .attr(32, "label", Some("Settings"))
                .attr(32, "command-icon", Some("glyph:E713"))
                .element(33, 30, 0, "ui-tab-panel");
        });

        let btn_hwnd = host.handle(10);
        let icon_hwnd = host.handle(12);
        let tb_hwnd = host.handle(20);
        let tab_hwnd = host.handle(30);

        // Standalone `Ui.icon` paints with zero GDI allocations.
        let (w, h, _, work) = capture_control(icon_hwnd);
        assert!(w >= 24 && h >= 24, "icon size {w}x{h}");
        work.at_most(&[
            (crate::work::Op::CreateBrush, 0),
            (crate::work::Op::DeleteObject, 0),
        ]);

        // Tab with vector glyph paints with zero GDI allocations.
        let (_, _, _, work) = capture_control(tab_hwnd);
        work.at_most(&[
            (crate::work::Op::CreateBrush, 0),
            (crate::work::Op::DeleteObject, 0),
        ]);

        // Push button (Critical + Disabled + High Contrast) and toolbar button custom draw with 0 GDI leaks.
        let appearance = Appearance::parse("light;0,120,215;system;system").unwrap();
        let palette = Palette::new(&appearance, host.window());
        let fonts = Fonts::new(96, 1.0).unwrap();
        // SAFETY: Memory DC and bitmap are owned and freed before returning.
        unsafe {
            let screen = GetDC(null_mut());
            let dc = CreateCompatibleDC(screen);
            let bitmap = CreateCompatibleBitmap(screen, 140, 40);
            let previous = SelectObject(dc, bitmap);
            let rect = RECT {
                left: 0,
                top: 0,
                right: 140,
                bottom: 36,
            };

            let ((), work) = crate::work::measure(|| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = btn_hwnd;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );

                // High Contrast glyph button also paints cleanly via system colors.
                set_button(btn_hwnd, None, None, false);
                if let Some(icon_font) = fonts.icon(16) {
                    set_button_glyph(btn_hwnd, Some(('\u{E74D}', icon_font)));
                    assert_eq!(
                        custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                        Some(CDRF_SKIPDEFAULT as LRESULT)
                    );
                }

                // Restore Critical button palette and paint toolbar item.
                set_button(
                    btn_hwnd,
                    palette.button(0x00ff_ffff, ButtonEmphasis::Critical, false),
                    palette.disabled_button(0x00ff_ffff),
                    false,
                );
                let mut tb = NMCUSTOMDRAW::default();
                tb.hdr.hwndFrom = tb_hwnd;
                tb.hdr.code = NM_CUSTOMDRAW;
                tb.dwDrawStage = CDDS_ITEMPREPAINT;
                tb.dwItemSpec = 1;
                tb.hdc = dc;
                tb.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut tb) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);

            SelectObject(dc, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(dc);
            ReleaseDC(null_mut(), screen);
        }

        // Removing the glyph from the button clears cleanly.
        host.apply(|c| {
            c.attr(10, "command-icon", Some(""));
        });
        assert!(props::button_glyph(btn_hwnd).is_none());
    }
}
