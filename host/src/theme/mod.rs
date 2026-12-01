//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::controls::list_view::{CellStyle, TableStyles};
use crate::style::native::{
    ButtonFace, ButtonPalette, Canvas, HeaderColors, ListColors, Palette, RangeColors, Selection,
    SwitchColors, buffered, progress_fill, slider_fill, switch_layout, with_switch_pixels,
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
    attach_header, attach_painter, attach_progress, ctl_color, custom_draw, draw_item, erase,
    owner_draw_heights,
};
#[cfg(test)]
pub(crate) use props::reset_class_cache;
pub(crate) use props::{
    clear_props, set_button, set_colors, set_header, set_list_colors, set_list_styles, set_range,
    set_selection, set_switch,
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
}
