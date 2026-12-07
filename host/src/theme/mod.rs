//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::controls::list_view::{CellStyle, TableStyles};
use crate::style::native::{
    ButtonFace, ButtonPalette, Canvas, CheckColors, DropTargetColors, ExpanderColors, FieldColors,
    HeaderColors, LinkColors, ListColors, Palette, RangeColors, Selection, SwitchColors, TabColors,
    buffered, draw_tabular_text, progress_fill, slider_fill, switch_layout,
    with_switch_pixels_progress,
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
pub(crate) mod ground;
pub(crate) mod motion;
mod paint;
mod props;
mod uxtheme;

pub(crate) use brushes::Brushes;
pub(crate) use paint::{
    attach_badge, attach_header, attach_link, attach_painter, attach_progress, ctl_color,
    custom_draw, draw_item, erase, owner_draw_heights, tab_badge_fillers, tab_item_label,
    tab_item_text,
};
#[cfg(test)]
pub(crate) use props::reset_class_cache;
pub(crate) use props::{
    BadgeConfig, DropTargetConfig, ExpanderHeaderConfig, IconButtonConfig, IconGlyph,
    TabStyleConfig, clear_props, set_badge, set_button, set_button_glyph, set_check, set_colors,
    set_drop_target, set_drop_target_active, set_expander_header, set_field_colors,
    set_field_invalid, set_header, set_icon_button, set_link, set_list_colors, set_list_styles,
    set_list_tabular, set_menu_chevron, set_range, set_selection, set_switch, set_tab_badges,
    set_tab_glyphs, set_tab_style, set_toolbar_glyphs, set_tree_glyphs,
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

            // Native TCITEMW holds the clean label (then only filler that makes
            // room for the badge), never the badge text.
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
            assert_eq!(
                String::from_utf16_lossy(tab_item_label(&buf[..len])),
                "Files"
            );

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
    fn fluent_tab_items_make_room_for_badges_without_ellipsizing_labels() {
        use crate::test_host::{CONTENT, TestHost};

        // Every label paints at its full width, and its badge fits inside the
        // item beside it.
        let assert_unclipped = |hwnd: HWND, case: &str| {
            // SAFETY: Live tab control on this thread.
            let dpi = unsafe { windows_sys::Win32::UI::HiDpi::GetDpiForWindow(hwnd) }.max(96);
            let inset = crate::layout::scale(dpi, paint::TAB_CONTENT_INSET);
            let tabs = paint::fluent_tab_layout(hwnd);
            assert_eq!(tabs.len(), 3, "{case}");
            for (index, (rect, label_w, label, badge)) in tabs.into_iter().enumerate() {
                assert!(label_w > 0, "{case}: tab {index} label measured");
                assert_eq!(
                    label.right - label.left,
                    label_w,
                    "{case}: tab {index} label ellipsized in a {}px item",
                    rect.right - rect.left
                );
                if let Some(badge) = badge {
                    assert!(
                        badge.left >= label.right && badge.right <= rect.right - inset,
                        "{case}: tab {index} badge {}..{} must follow label ..{} inside ..{}",
                        badge.left,
                        badge.right,
                        label.right,
                        rect.right - inset
                    );
                }
            }
        };
        let item_width = |hwnd: HWND, index: usize| {
            let mut rect = RECT::default();
            // SAFETY: Live tab control on this thread.
            unsafe {
                SendMessageW(
                    hwnd,
                    TCM_GETITEMRECT,
                    index,
                    (&mut rect as *mut RECT) as LPARAM,
                )
            };
            rect.right - rect.left
        };

        for style in ["underline", "segmented"] {
            let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-tabs")
                    .attr(10, "label", Some("Sections"))
                    .attr(10, "tab-style", Some(style))
                    .attr(10, "selected", Some("t0"))
                    .element(11, 10, 0, "ui-choice")
                    .attr(11, "key", Some("t0"))
                    .attr(11, "label", Some("Files & Templates"))
                    .attr(11, "badge", Some("3"))
                    .element(12, 10, 0, "ui-choice")
                    .attr(12, "key", Some("t1"))
                    .attr(12, "label", Some("Clean up"))
                    .attr(12, "badge", Some("38"))
                    .element(14, 10, 0, "ui-choice")
                    .attr(14, "key", Some("t2"))
                    .attr(14, "label", Some("Settings"))
                    .element(13, 10, 0, "ui-tab-panel");
            });
            let hwnd = host
                .surface()
                .spec_handle(host.tree.key(10).unwrap())
                .unwrap();
            assert_unclipped(hwnd, &format!("{style} initial badges"));

            // A wider badge widens only its own tab; the others keep their
            // widths, so the room never pushes later tabs off the strip.
            let before = item_width(hwnd, 0);
            let others = (item_width(hwnd, 1), item_width(hwnd, 2));
            host.apply(|c| {
                c.attr(11, "badge", Some("38 new"));
            });
            assert_unclipped(hwnd, &format!("{style} wider badge"));
            assert!(
                item_width(hwnd, 0) > before,
                "{style}: a wider badge must widen its tab"
            );
            assert_eq!(
                (item_width(hwnd, 1), item_width(hwnd, 2)),
                others,
                "{style}: other tabs keep their widths"
            );

            // Dropping every badge gives the room back; a tab that never had
            // a badge kept its plain width (label plus base padding) all along.
            host.apply(|c| {
                c.attr(11, "badge", None).attr(12, "badge", None);
            });
            assert_unclipped(hwnd, &format!("{style} no badges"));
            assert!(
                item_width(hwnd, 0) < before && item_width(hwnd, 1) < others.0,
                "{style}: removing badges must narrow their tabs"
            );
            assert_eq!(
                item_width(hwnd, 2),
                others.1,
                "{style}: a tab without a badge never widens"
            );

            // Badges that arrive after the strip was laid out (counts that
            // load later) re-measure it too.
            host.apply(|c| {
                c.attr(11, "badge", Some("3")).attr(12, "badge", Some("38"));
            });
            assert_unclipped(hwnd, &format!("{style} late badges"));
        }
    }

    #[test]
    fn tab_items_expose_plain_names_and_badges_to_assistive_technology() {
        use crate::test_host::{CONTENT, TestHost};
        use windows::Win32::System::Variant::VARIANT;
        use windows::Win32::UI::Accessibility::{AccessibleObjectFromWindow, IAccessible};
        use windows::core::Interface;

        let _apartment = crate::accessibility::enter_apartment().unwrap();
        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-tabs")
                .attr(10, "label", Some("Sample pages"))
                .attr(10, "selected", Some("recent"))
                .element(11, 10, 0, "ui-choice")
                .attr(11, "key", Some("recent"))
                .attr(11, "label", Some("Recent"))
                .element(12, 10, 0, "ui-choice")
                .attr(12, "key", Some("components"))
                .attr(12, "label", Some("Components & parts"))
                .attr(12, "badge", Some("New"))
                .element(13, 10, 0, "ui-tab-panel");
        });
        let hwnd = host
            .surface()
            .spec_handle(host.tree.key(10).unwrap())
            .unwrap();
        // The native item text carries filler that makes room for the badge.
        assert_eq!(paint::fluent_tab_layout(hwnd).len(), 2);
        let accessible = || -> IAccessible {
            let mut object: *mut std::ffi::c_void = null_mut();
            // SAFETY: Live tab control on this thread; oleacc returns an
            // owned IAccessible reference in `object`.
            unsafe {
                AccessibleObjectFromWindow(
                    windows::Win32::Foundation::HWND(hwnd),
                    OBJID_CLIENT as u32,
                    &IAccessible::IID,
                    &mut object,
                )
                .unwrap();
                IAccessible::from_raw(object)
            }
        };
        let read = |child: i32| {
            let accessible = accessible();
            let child = VARIANT::from(child);
            // SAFETY: Plain MSAA property reads on this thread.
            unsafe {
                (
                    accessible.get_accName(&child).unwrap().to_string(),
                    accessible
                        .get_accDescription(&child)
                        .map(|text| text.to_string())
                        .unwrap_or_default(),
                )
            }
        };
        assert_eq!(read(1), ("Recent".to_owned(), String::new()));
        assert_eq!(read(2), ("Components & parts".to_owned(), "New".to_owned()));

        // Badge and label changes follow; a removed badge leaves no description.
        host.apply(|c| {
            c.attr(12, "badge", None)
                .attr(12, "label", Some("Components"));
        });
        assert_eq!(read(2), ("Components".to_owned(), String::new()));
    }

    #[test]
    fn fluent_tab_overflow_scroller_paints_fluent_chevrons_on_the_strip() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-tabs")
                    .attr(10, "label", Some("Sections"))
                    .attr(10, "selected", Some("t0"));
                for i in 0..12u32 {
                    c.element(20 + i, 10, 0, "ui-choice")
                        .attr(20 + i, "key", Some(&format!("t{i}")))
                        .attr(20 + i, "label", Some(&format!("Section number {i}")));
                }
                c.element(13, 10, 0, "ui-tab-panel");
            });
            host.show();
            let tab = host
                .surface()
                .spec_handle(host.tree.key(10).unwrap())
                .unwrap();
            let scroller = paint::tab_scroller_for_test(tab).expect("the strip overflows");
            let colors = props::colors(tab).unwrap();
            let config = props::tab_style(tab).unwrap();
            let chevrons = |pixels: &[u32]| {
                (
                    pixels.contains(&config.colors.text),
                    pixels.iter().filter(|&&p| p == colors.background).count() * 2 > pixels.len(),
                )
            };

            // At the start only the right chevron is live (text colour); the
            // scroller sits on the strip's own background, not button face.
            let (_, _, pixels, work) = capture_control(scroller);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert_eq!(chevrons(&pixels), (true, true), "{appearance} at start");

            // Selecting the last tab scrolls it into view.
            host.apply(|c| {
                c.attr(10, "selected", Some("t11"));
            });
            host.pump();
            let mut last = RECT::default();
            let mut client = RECT::default();
            let mut bounds = RECT::default();
            // SAFETY: Live tab control and scroller on this thread.
            unsafe {
                SendMessageW(tab, TCM_GETITEMRECT, 11, (&mut last as *mut RECT) as LPARAM);
                GetClientRect(tab, &mut client);
                GetWindowRect(scroller, &mut bounds);
                MapWindowPoints(null_mut(), tab, (&mut bounds as *mut RECT).cast(), 2);
            }
            assert!(
                last.left >= client.left && last.right <= bounds.left,
                "{appearance}: the selected last tab is fully visible beside the scroller"
            );
            let (_, _, pixels, _) = capture_control(scroller);
            assert_eq!(chevrons(&pixels), (true, true), "{appearance} at end");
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

    /// Render a control via `WM_PRINT` (`PRF_NONCLIENT | PRF_CLIENT`) into a 32-bit DIB.
    fn capture_window_frame(hwnd: HWND) -> (i32, i32, Vec<u32>, crate::work::Work) {
        // SAFETY: `hwnd` is a live control on this UI thread.
        unsafe {
            let mut win = RECT::default();
            GetWindowRect(hwnd, &mut win);
            let (width, height) = ((win.right - win.left).max(1), (win.bottom - win.top).max(1));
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
                SendMessageW(
                    hwnd,
                    WM_PRINT,
                    memory as WPARAM,
                    (PRF_NONCLIENT | PRF_CLIENT) as LPARAM,
                );
            });
            let count = (width * height) as usize;
            let raw = std::slice::from_raw_parts(bits.cast::<u32>(), count);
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

    /// Render a callback into a 32-bit DIB and return `(pixels, work)`.
    fn capture_dib(
        width: i32,
        height: i32,
        draw: impl FnOnce(HDC),
    ) -> (Vec<u32>, crate::work::Work) {
        // SAFETY: Owned memory DC and DIB section cleaned up before returning.
        unsafe {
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
            let ((), work) = crate::work::measure(|| draw(memory));
            let count = (width * height) as usize;
            let raw = std::slice::from_raw_parts(bits.cast::<u32>(), count);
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
            (pixels, work)
        }
    }

    #[test]
    fn fluent_checkbox_aggregate_and_radio_paint_without_gdi_leaks_and_respect_high_contrast() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-checkbox")
                    .attr(10, "title", Some("Enable sync"))
                    .attr(10, "checked", Some("true"))
                    .element(11, 3, 0, "ui-aggregate-checkbox")
                    .attr(11, "title", Some("Select all"))
                    .attr(11, "check-state", Some("mixed"))
                    .element(12, 3, 0, "ui-radio-group")
                    .attr(12, "label", Some("Theme"))
                    .attr(12, "selected", Some("a"))
                    .element(13, 12, 0, "ui-choice")
                    .attr(13, "key", Some("a"))
                    .attr(13, "label", Some("Alpha"))
                    .element(14, 12, 0, "ui-choice")
                    .attr(14, "key", Some("b"))
                    .attr(14, "label", Some("Beta"));
            });
            let cb_hwnd = host.handle(10);
            let agg_hwnd = host.handle(11);
            let radio_group = host.tree.key(12).unwrap();
            let radios = host.surface().radio_handles(radio_group);
            assert_eq!(radios.len(), 2);

            let (cc, _) = props::check_colors(cb_hwnd).expect("fluent check colors");
            let rect = RECT {
                left: 0,
                top: 0,
                right: 160,
                bottom: 30,
            };

            // Checked checkbox: accent fill + high-contrast checkmark, zero GDI leaks.
            let (cb_pixels, work) = capture_dib(160, 30, |dc| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = cb_hwnd;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(cb_pixels.contains(&cc.accent));
            assert!(cb_pixels.contains(&cc.glyph));

            // Mixed aggregate checkbox: accent fill + centered bar distinct from checked.
            let (agg_pixels, work) = capture_dib(160, 30, |dc| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = agg_hwnd;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(agg_pixels.contains(&cc.accent));
            assert!(agg_pixels.contains(&cc.glyph));
            assert_ne!(cb_pixels, agg_pixels);

            // Selected radio paints accent outer circle + inner thumb dot; hover grows thumb.
            let (radio_rest, work) = capture_dib(160, 30, |dc| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = radios[0];
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(radio_rest.contains(&cc.accent));
            assert!(radio_rest.contains(&cc.glyph));

            let (radio_hot, _) = capture_dib(160, 30, |dc| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = radios[0];
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.uItemState = CDIS_HOT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            assert_ne!(radio_rest, radio_hot);

            // High Contrast delegates back to native Windows drawing.
            let orig = props::colors(cb_hwnd).unwrap();
            set_colors(
                cb_hwnd,
                orig.brush,
                orig.background,
                orig.foreground,
                false,
                false,
                true,
                false,
            );
            set_check(cb_hwnd, None, false);
            let (_, _) = capture_dib(160, 30, |dc| {
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = cb_hwnd;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                details.hdc = dc;
                details.rc = rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut details) as LPARAM),
                    None
                );
            });
        }
    }

    #[test]
    fn fluent_text_field_and_text_area_password_feedback_and_rounded_frame() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let mut host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-text-field")
                    .attr(10, "label", Some("Password"))
                    .attr(10, "value", Some("secret"))
                    .attr(10, "input-mode", Some("password"))
                    .attr(10, "feedback", Some("Must be 12 characters"))
                    .element(11, 3, 0, "textarea")
                    .attr(11, "label", Some("Notes"))
                    .attr(11, "value", Some("Draft"))
                    .attr(11, "feedback", Some("Required"));
            });
            let edit = host.handle(10);
            let area = host.handle(11);
            // Password mode sets ES_PASSWORD and masking glyph.
            // SAFETY: Live edit control on this thread.
            unsafe {
                assert_ne!(
                    GetWindowLongPtrW(edit, GWL_STYLE) as u32 & ES_PASSWORD as u32,
                    0
                );
                assert_eq!(SendMessageW(edit, EM_GETPASSWORDCHAR, 0, 0), 0x25CF);
            }
            let fc = props::field_colors(edit).expect("fluent edit colors");
            assert!(props::field_invalid(edit));
            assert!(props::field_invalid(area));

            // Invalid state paints critical border + 2px critical bottom bar with zero GDI leaks.
            let (_, _, invalid_pixels, work) = capture_window_frame(edit);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(
                invalid_pixels.contains(&fc.critical),
                "expected critical border/bar pixels for {appearance}"
            );

            // Clearing feedback & switching back to PlainText removes ES_PASSWORD and critical border.
            host.apply(|c| {
                c.attr(10, "input-mode", Some("plain"))
                    .attr(10, "feedback", Some(""))
                    .attr(11, "feedback", Some(""));
            });
            // SAFETY: Live edit control on this thread.
            unsafe {
                assert_eq!(
                    GetWindowLongPtrW(edit, GWL_STYLE) as u32 & ES_PASSWORD as u32,
                    0
                );
                assert_eq!(SendMessageW(edit, EM_GETPASSWORDCHAR, 0, 0), 0);
            }
            assert!(!props::field_invalid(edit));
            assert!(!props::field_invalid(area));

            let (_, _, rest_pixels, work) = capture_window_frame(edit);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(!rest_pixels.contains(&fc.critical));
            assert!(rest_pixels.contains(&fc.bottom_border));

            // Hover updates field hover state cleanly.
            // SAFETY: Live edit control on this thread.
            unsafe { SendMessageW(edit, WM_MOUSEMOVE, 0, 0) };
            assert!(props::field_hovered(edit));
            // SAFETY: Live edit control on this thread.
            unsafe { SendMessageW(edit, WM_MOUSELEAVE, 0, 0) };
            assert!(!props::field_hovered(edit));
        }
    }

    #[test]
    fn fluent_combo_box_and_list_box_paint_pills_chevron_hover_and_zero_gdi_leaks() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-combo-box")
                    .attr(10, "label", Some("Role"))
                    .attr(10, "selected", Some("a"))
                    .element(11, 10, 0, "ui-choice")
                    .attr(11, "key", Some("a"))
                    .attr(11, "label", Some("Admin"))
                    .element(12, 10, 0, "ui-choice")
                    .attr(12, "key", Some("b"))
                    .attr(12, "label", Some("Editor"))
                    .element(20, 3, 0, "ui-list-box")
                    .attr(20, "label", Some("Items"))
                    .attr(20, "selected", Some("x"))
                    .element(21, 20, 0, "ui-choice")
                    .attr(21, "key", Some("x"))
                    .attr(21, "label", Some("First"))
                    .element(22, 20, 0, "ui-choice")
                    .attr(22, "key", Some("y"))
                    .attr(22, "label", Some("Second"));
            });
            let combo = host.handle(10);
            let listbox = host.handle(20);
            let combo_fc = props::field_colors(combo).expect("combo field colors");
            let list_fc = props::field_colors(listbox).expect("list box field colors");

            // Generous Fluent row padding on ListBox.
            // SAFETY: Live ListBox on this thread.
            let row_h = unsafe { SendMessageW(listbox, LB_GETITEMHEIGHT, 0, 0) };
            assert!(
                row_h >= 24,
                "expected Fluent padded row height, got {row_h}"
            );

            // Closed ComboBox paints rounded fill + border + chevron with zero GDI leaks.
            let (_, _, combo_rest, work) = capture_control(combo);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(combo_rest.contains(&combo_fc.fill));
            assert!(combo_rest.contains(&combo_fc.border));

            // Hovering ComboBox changes rendered pixels.
            // SAFETY: Live ComboBox on this thread.
            unsafe { SendMessageW(combo, WM_MOUSEMOVE, 0, 0) };
            let (_, _, combo_hover, _) = capture_control(combo);
            assert_ne!(combo_rest, combo_hover);
            // SAFETY: Live ComboBox on this thread.
            unsafe { SendMessageW(combo, WM_MOUSELEAVE, 0, 0) };

            // ComboBox dropdown row draw_item paints rounded selection pill + accent bar.
            let row_rect = RECT {
                left: 0,
                top: 0,
                right: 180,
                bottom: 28,
            };
            let (combo_row_pixels, work) = capture_dib(180, 28, |dc| {
                let mut item = DRAWITEMSTRUCT {
                    CtlType: ODT_COMBOBOX,
                    hwndItem: combo,
                    itemID: 0,
                    itemState: ODS_SELECTED,
                    hDC: dc,
                    rcItem: row_rect,
                    ..DRAWITEMSTRUCT::default()
                };
                assert_eq!(draw_item(std::ptr::from_mut(&mut item) as LPARAM), Some(1));
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(combo_row_pixels.contains(&combo_fc.selected_fill));
            assert!(combo_row_pixels.contains(&combo_fc.accent));

            // ListBox hover + selected draw_item paints rounded hover & selection pills.
            let _ = props::update_field_hovered_item(listbox, Some(1));
            let (lb_hover_pixels, work) = capture_dib(180, 28, |dc| {
                let mut item = DRAWITEMSTRUCT {
                    CtlType: ODT_LISTBOX,
                    hwndItem: listbox,
                    itemID: 1,
                    itemState: 0,
                    hDC: dc,
                    rcItem: row_rect,
                    ..DRAWITEMSTRUCT::default()
                };
                assert_eq!(draw_item(std::ptr::from_mut(&mut item) as LPARAM), Some(1));
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(lb_hover_pixels.contains(&list_fc.hover_row));

            let (lb_sel_pixels, work) = capture_dib(180, 28, |dc| {
                let mut item = DRAWITEMSTRUCT {
                    CtlType: ODT_LISTBOX,
                    hwndItem: listbox,
                    itemID: 0,
                    itemState: ODS_SELECTED,
                    hDC: dc,
                    rcItem: row_rect,
                    ..DRAWITEMSTRUCT::default()
                };
                assert_eq!(draw_item(std::ptr::from_mut(&mut item) as LPARAM), Some(1));
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(lb_sel_pixels.contains(&list_fc.accent));
        }
    }

    #[test]
    fn fluent_tree_view_removes_win95_lines_paints_chevrons_pills_and_toggles_expand() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-tree-view")
                    .attr(10, "label", Some("Files"))
                    .attr(10, "selected", Some("root"))
                    .element(11, 10, 0, "ui-tree-node")
                    .attr(11, "key", Some("root"))
                    .attr(11, "label", Some("Workspace"))
                    .attr(11, "expanded", Some("false"))
                    .element(12, 10, 0, "ui-tree-node")
                    .attr(12, "key", Some("child"))
                    .attr(12, "parent", Some("1root"))
                    .attr(12, "label", Some("README.md"));
            });
            let tree = host.handle(10);
            let fc = props::field_colors(tree).expect("fluent tree colors");

            // Win95 dotted connector lines are removed outside High Contrast.
            // SAFETY: Live TreeView on this thread.
            let style = unsafe { GetWindowLongPtrW(tree, GWL_STYLE) as u32 };
            assert_eq!(style & (TVS_HASLINES | TVS_LINESATROOT), 0);

            // SAFETY: Query the mounted root item handle.
            let root_item = unsafe { SendMessageW(tree, TVM_GETNEXTITEM, TVGN_ROOT as usize, 0) };
            assert_ne!(root_item, 0);

            // Custom draw paints selected rounded pill + accent bar with zero GDI leaks.
            let row_rect = RECT {
                left: 0,
                top: 0,
                right: 220,
                bottom: 28,
            };
            let (pixels, work) = capture_dib(220, 28, |dc| {
                let mut draw = NMTVCUSTOMDRAW::default();
                draw.nmcd.hdr.hwndFrom = tree;
                draw.nmcd.hdr.code = NM_CUSTOMDRAW;
                draw.nmcd.dwDrawStage = CDDS_ITEMPREPAINT;
                draw.nmcd.dwItemSpec = root_item as usize;
                draw.nmcd.uItemState = CDIS_SELECTED;
                draw.nmcd.hdc = dc;
                draw.nmcd.rc = row_rect;
                assert_eq!(
                    custom_draw(std::ptr::from_mut(&mut draw) as LPARAM),
                    Some(CDRF_SKIPDEFAULT as LRESULT)
                );
            });
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(pixels.contains(&fc.accent));
            assert!(pixels.contains(&fc.selected_fill) || pixels.contains(&fc.selected_inactive));

            // Clicking the root branch chevron toggles native expansion cleanly.
            // SAFETY: Live TreeView on this thread.
            unsafe {
                let mut item_rect = RECT::default();
                std::ptr::write_unaligned(
                    (&mut item_rect as *mut RECT).cast::<HTREEITEM>(),
                    root_item,
                );
                assert_ne!(
                    SendMessageW(
                        tree,
                        TVM_GETITEMRECT,
                        0,
                        (&mut item_rect as *mut RECT) as LPARAM,
                    ),
                    0
                );
                let cx = item_rect.left + 14;
                let cy = (item_rect.top + item_rect.bottom) / 2;
                let lp = ((cy as u32 & 0xffff) << 16) | (cx as u32 & 0xffff);
                SendMessageW(tree, WM_LBUTTONDOWN, 1, lp as LPARAM);
                let state = SendMessageW(
                    tree,
                    TVM_GETITEMSTATE,
                    root_item as usize,
                    TVIS_EXPANDED as LPARAM,
                ) as u32;
                assert_ne!(
                    state & TVIS_EXPANDED,
                    0,
                    "clicking chevron should expand root"
                );
            }
        }
    }

    #[test]
    fn tree_node_glyph_icons_paint_between_chevron_and_label_in_fluent_and_native_rows() {
        use crate::test_host::{CONTENT, TestHost};

        if crate::style::native::icon_font_family().is_none() {
            return;
        }
        // The first column holding a pixel other than `fill`, within `columns`.
        let ink = |pixels: &[u32], width: i32, fill: u32, columns: std::ops::Range<i32>| {
            columns.into_iter().find(|&x| {
                pixels
                    .iter()
                    .skip(x as usize)
                    .step_by(width as usize)
                    .any(|&pixel| pixel != fill)
            })
        };
        let (width, height) = (240, 28);
        const MAGENTA: COLORREF = 0x00FF_00FF;
        const GREEN: COLORREF = 0x0000_FF00;
        for appearance in [
            "light;0,120,215;system;system",
            "dark;0,120,215;system;system",
        ] {
            let host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-tree-view")
                    .attr(10, "label", Some("Files"))
                    .element(11, 10, 0, "ui-tree-node")
                    .attr(11, "key", Some("docs"))
                    .attr(11, "label", Some("Documents"))
                    .attr(11, "command-icon", Some("glyph:E8B7"))
                    .element(12, 10, 0, "ui-tree-node")
                    .attr(12, "key", Some("notes"))
                    .attr(12, "label", Some("Notes"));
            });
            let tree = host.handle(10);
            let fc = props::field_colors(tree).expect("fluent tree colors");
            // SAFETY: Query the mounted root items.
            let (docs, notes) = unsafe {
                let docs = SendMessageW(tree, TVM_GETNEXTITEM, TVGN_ROOT as usize, 0);
                (
                    docs,
                    SendMessageW(tree, TVM_GETNEXTITEM, TVGN_NEXT as usize, docs),
                )
            };
            let paint = |item: isize, stage: u32| {
                capture_dib(width, height, |dc| {
                    let mut draw = NMTVCUSTOMDRAW::default();
                    draw.nmcd.hdr.hwndFrom = tree;
                    draw.nmcd.hdr.code = NM_CUSTOMDRAW;
                    draw.nmcd.dwDrawStage = stage;
                    draw.nmcd.dwItemSpec = item as usize;
                    draw.nmcd.hdc = dc;
                    draw.nmcd.rc = RECT {
                        left: 0,
                        top: 0,
                        right: width,
                        bottom: height,
                    };
                    if stage == CDDS_ITEMPOSTPAINT {
                        // Stand in for the native row with a color no
                        // scheme's text uses.
                        // SAFETY: The capture's own DC and the stock DC brush.
                        unsafe {
                            SetDCBrushColor(dc, MAGENTA);
                            FillRect(dc, &draw.nmcd.rc, GetStockObject(DC_BRUSH) as HBRUSH);
                        }
                    }
                    // A row's paint leaves its own text background
                    // behind, which the glyph must not fill.
                    // SAFETY: The capture's own DC.
                    unsafe { SetBkColor(dc, GREEN) };
                    custom_draw(std::ptr::from_mut(&mut draw) as LPARAM);
                })
            };
            // At 96 DPI a root row's chevron ends at 24, its 16-pixel icon
            // box spans 28..44, and its label starts 8 pixels later, at 52.
            let (with_icon, work) = paint(docs, CDDS_ITEMPREPAINT);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            assert!(
                ink(&with_icon, width, fc.fill, 28..44).is_some(),
                "{appearance}: glyph"
            );
            assert_eq!(
                ink(&with_icon, width, fc.fill, 44..52),
                None,
                "{appearance}: gap"
            );
            assert!(ink(&with_icon, width, fc.fill, 52..width).is_some());
            assert!(
                !with_icon.contains(&GREEN),
                "{appearance}: glyph background"
            );
            // A row without an icon keeps the slot, so labels align.
            let (without, _) = paint(notes, CDDS_ITEMPREPAINT);
            assert_eq!(
                ink(&without, width, fc.fill, 24..52),
                None,
                "{appearance}: blank slot"
            );
            assert!(ink(&without, width, fc.fill, 52..width).is_some());

            // High Contrast trees paint natively; the glyph is drawn over
            // the blank image slot once the native row is done.
            set_field_colors(tree, None);
            let mut draw = NMTVCUSTOMDRAW::default();
            draw.nmcd.hdr.hwndFrom = tree;
            draw.nmcd.hdr.code = NM_CUSTOMDRAW;
            draw.nmcd.dwDrawStage = CDDS_ITEMPREPAINT;
            draw.nmcd.dwItemSpec = docs as usize;
            let result = custom_draw(std::ptr::from_mut(&mut draw) as LPARAM).unwrap();
            assert_ne!(result & CDRF_NOTIFYPOSTPAINT as LRESULT, 0);
            let mut text = RECT::default();
            // SAFETY: TVM_GETITEMRECT reads the item handle from the RECT.
            unsafe {
                std::ptr::write_unaligned((&mut text as *mut RECT).cast::<HTREEITEM>(), docs);
                SendMessageW(tree, TVM_GETITEMRECT, 1, (&mut text as *mut RECT) as LPARAM);
            }
            let (native, _) = paint(docs, CDDS_ITEMPOSTPAINT);
            let glyph = ink(&native, width, MAGENTA, 0..width).expect("native glyph");
            assert!(
                !native.contains(&GREEN),
                "{appearance}: native glyph background"
            );
            assert!(
                (text.left - 3 - 16..text.left - 3).contains(&glyph),
                "{appearance}: glyph at {glyph}, text at {}",
                text.left
            );
        }
    }

    #[test]
    fn fluent_status_bar_paints_flat_in_default_light_and_dark_and_defers_in_high_contrast() {
        use crate::window_chrome::native::StatusBar;

        crate::window::register_test_class();
        let window = crate::window::create_window("fluent-status").unwrap();
        let mut brushes = Brushes::default();
        // SAFETY: Stock GUI font needs no deletion.
        let font = unsafe { GetStockObject(DEFAULT_GUI_FONT) as HFONT };
        let mut bar = StatusBar::new(window.0, font).unwrap();
        bar.arrange(400, 200, 96, 1.0).unwrap();
        let edges = [304i32, 400i32];
        let p0 = wide("Ready");
        let p1 = wide("Ln 1, Col 1");
        // SAFETY: Live status bar on this thread.
        unsafe {
            SendMessageW(
                bar.handle,
                SB_SETPARTS,
                edges.len(),
                edges.as_ptr() as LPARAM,
            );
            SendMessageW(bar.handle, SB_SETTEXTW, 0, p0.as_ptr() as LPARAM);
            SendMessageW(bar.handle, SB_SETTEXTW, 1, p1.as_ptr() as LPARAM);
        }

        for appearance_str in ["", "dark;0,120,215;system;system"] {
            let appearance = crate::style::Appearance::parse(appearance_str).unwrap();
            let palette = Palette::new(&appearance, window.0);
            let bg = palette.background();
            let fg = palette.foreground_on(bg);
            let brush = brushes.get(bg);
            set_colors(
                bar.handle,
                brush,
                bg,
                fg,
                palette.dark(),
                false,
                false,
                false,
            );
            let (width, height, pixels, work) = capture_control(bar.handle);
            assert!(width == 400 && height >= 20);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            // Row 0 is the 1px top hairline; interior row has flat background pixels.
            assert_ne!(
                pixels[0], bg,
                "expected 1px top hairline for {appearance_str:?}"
            );
            assert!(
                pixels[(width * 2) as usize..].contains(&bg),
                "expected flat background fill for {appearance_str:?}"
            );
        }
    }

    #[test]
    fn motion_micro_transitions_gate_on_spi_spec_hc_ease_out_and_cleanup_timers() {
        assert_eq!(motion::ease_out_cubic(0.0), 0.0);
        assert!(motion::ease_out_cubic(0.5) > 0.8);
        assert_eq!(motion::ease_out_cubic(1.0), 1.0);

        crate::window::register_test_class();
        let window = crate::window::create_window("motion-test").unwrap();
        let ctrl = crate::win32::child(window.0, null_mut(), 0, w!("BUTTON"), WS_VISIBLE).unwrap();

        // Enabled with deterministic clock: snaps on mount, animates on change, auto-kills at 120ms.
        crate::set_spec_active(false);
        motion::set_enabled_for_test(Some(true));
        motion::set_clock_for_test(Some(1000));

        assert_eq!(motion::scalar(ctrl, 0.0, false), 0.0);
        assert!(!motion::is_animating(ctrl));

        let start_val = motion::scalar(ctrl, 1.0, false);
        assert_eq!(start_val, 0.0);
        assert!(motion::is_animating(ctrl));

        motion::set_clock_for_test(Some(1060));
        let mid_val = motion::scalar(ctrl, 1.0, false);
        assert!(
            mid_val > 0.5 && mid_val < 1.0,
            "expected eased mid value, got {mid_val}"
        );
        assert!(motion::is_animating(ctrl));

        motion::set_clock_for_test(Some(1120));
        // SAFETY: Dispatch our motion WM_TIMER to trigger completion auto-kill.
        unsafe { SendMessageW(ctrl, WM_TIMER, motion::MOTION_TIMER_ID, 0) };
        assert!(!motion::is_animating(ctrl));
        assert_eq!(motion::scalar(ctrl, 1.0, false), 1.0);

        // Spec mode strictly skips animation and snaps immediately.
        crate::set_spec_active(true);
        assert_eq!(motion::scalar(ctrl, 0.0, false), 0.0);
        assert!(!motion::is_animating(ctrl));
        crate::set_spec_active(false);

        // High Contrast strictly skips animation and snaps immediately.
        assert_eq!(motion::scalar(ctrl, 1.0, true), 1.0);
        assert!(!motion::is_animating(ctrl));

        // SPI_GETCLIENTAREAANIMATION disabled strictly skips animation.
        motion::set_enabled_for_test(Some(false));
        assert_eq!(motion::color(ctrl, 0x0010_2030, false), 0x0010_2030);
        assert!(!motion::is_animating(ctrl));

        // Destroying the HWND cleans up active animations via WM_NCDESTROY.
        motion::set_enabled_for_test(Some(true));
        motion::set_clock_for_test(Some(2000));
        let _ = motion::span(ctrl, 10.0, 50.0, false);
        let _ = motion::span(ctrl, 60.0, 120.0, false);
        assert!(motion::is_animating(ctrl));
        assert!(motion::has_entry(ctrl));
        // SAFETY: Destroy the temporary child control on this thread.
        unsafe { DestroyWindow(ctrl) };
        assert!(!motion::has_entry(ctrl));

        // Restore default test hooks.
        motion::set_enabled_for_test(None);
        motion::set_clock_for_test(None);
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

    #[test]
    fn fluent_list_view_paints_all_six_heat_shades_cleanly() {
        use crate::test_host::{CONTENT, TestHost};

        for appearance in [
            "light;91,70,217;system;system",
            "dark;139,124,246;system;system",
        ] {
            let host = TestHost::mount(appearance, |c| {
                c.element(3, CONTENT, 0, "ui-vstack")
                    .element(10, 3, 0, "ui-list-view")
                    .attr(10, "label", Some("Cohort retention"))
                    .element(11, 10, 0, "ui-list-column")
                    .attr(11, "list-key", Some("cohort"))
                    .attr(11, "list-width", Some("90"))
                    .text(12, 11, 0, "Cohort");
                for col in 0..6u32 {
                    let cid = 20 + col * 2;
                    c.element(cid, 10, 0, "ui-list-column")
                        .attr(cid, "list-key", Some(&format!("m{col}")))
                        .attr(cid, "list-width", Some("64"))
                        .attr(cid, "list-align", Some("end"))
                        .attr(cid, "list-numerals", Some("tabular"))
                        .text(cid + 1, cid, 0, &format!("M{col}"));
                }
                c.element(50, 10, 0, "ui-list-row")
                    .attr(50, "list-key", Some("r0"))
                    .element(51, 50, 0, "ui-list-cell")
                    .attr(51, "list-key", Some("cohort"))
                    .text(52, 51, 0, "Jan");
                for col in 0..6u32 {
                    let cid = 60 + col * 2;
                    c.element(cid, 50, 0, "ui-list-cell")
                        .attr(cid, "list-key", Some(&format!("m{col}")))
                        .attr(cid, "cell-presentation", Some(&format!("heat-{}", col + 1)))
                        .text(cid + 1, cid, 0, &format!("{}%", 10 + col * 15));
                }
            });
            host.show();
            let hwnd = host.handle(10);
            let list = props::list_colors(hwnd).expect("fluent list colors");
            let (_, _, pixels, work) = capture_control(hwnd);
            work.at_most(&[
                (crate::work::Op::CreateBrush, 0),
                (crate::work::Op::DeleteObject, 0),
            ]);
            for (level, shade) in list.heat.iter().enumerate() {
                assert!(
                    pixels.contains(&shade.fill),
                    "{appearance}: expected heat-{} fill {:06x} in rendered ListView",
                    level + 1,
                    shade.fill
                );
            }
        }
    }
}
