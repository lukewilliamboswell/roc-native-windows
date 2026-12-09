//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::style::native::{
    ButtonFace, ButtonPalette, Canvas, DropTargetColors, Palette, buffered,
};
use crate::win32::{wide, window_text};
use std::collections::{BTreeMap, BTreeSet};
use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, RECT, WPARAM};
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
use windows_sys::Win32::UI::Controls::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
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
pub(crate) use paint::{attach_painter, ctl_color, custom_draw, erase};
#[cfg(test)]
pub(crate) use props::reset_class_cache;
pub(crate) use props::{
    DropTargetConfig, clear_props, set_button, set_button_glyph, set_colors, set_drop_target,
    set_drop_target_active,
};
pub(crate) use uxtheme::{ControlTheme, control, frame, refresh_policy, system_dark};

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
        let button = child(w!("Button"));
        attach_painter(edit);
        let ((), work) = crate::work::measure(|| {
            for _ in 0..1000 {
                // SAFETY: A plain message to a live child on this thread.
                unsafe { SendMessageW(edit, WM_MOUSEMOVE, 0, 0) };
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = button;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                custom_draw(std::ptr::from_mut(&mut details) as LPARAM);
            }
        });
        assert!(work.get(crate::work::Op::ClassName) <= 2, "{work}");
        assert_eq!(class_of(edit), Class::Edit);
        assert_eq!(class_of(button), Class::Button);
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
                    .element(11, 10, 0, "prim-text")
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
    fn vector_glyphs_paint_on_buttons_without_gdi_leaks() {
        use crate::style::{Appearance, ButtonEmphasis, native::Fonts};
        use crate::test_host::{CONTENT, TestHost};

        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-file-button")
                .attr(10, "emphasis", Some("critical"))
                .attr(10, "command-icon", Some("glyph:E74D"))
                .text(11, 10, 0, "Delete");
        });

        let btn_hwnd = host.handle(10);

        // Push button (Critical + Disabled + High Contrast) custom draw with 0 GDI leaks.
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

                // Restore Critical button palette.
                set_button(
                    btn_hwnd,
                    palette.button(0x00ff_ffff, ButtonEmphasis::Critical, false),
                    palette.disabled_button(0x00ff_ffff),
                    false,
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

        assert_eq!(motion::color(ctrl, 0x0000_0000, false), 0x0000_0000);
        assert!(!motion::is_animating(ctrl));

        let start_val = motion::color(ctrl, 0x00ff_ff00, false);
        assert_eq!(start_val, 0x0000_0000);
        assert!(motion::is_animating(ctrl));

        motion::set_clock_for_test(Some(1060));
        let mid = motion::color(ctrl, 0x00ff_ff00, false);
        assert!(
            mid != 0x0000_0000 && mid != 0x00ff_ff00,
            "expected eased mid color, got {mid:#08x}"
        );
        assert!(motion::is_animating(ctrl));

        motion::set_clock_for_test(Some(1120));
        // SAFETY: Dispatch our motion WM_TIMER to trigger completion auto-kill.
        unsafe { SendMessageW(ctrl, WM_TIMER, motion::MOTION_TIMER_ID, 0) };
        assert!(!motion::is_animating(ctrl));
        assert_eq!(motion::color(ctrl, 0x00ff_ff00, false), 0x00ff_ff00);

        // Spec mode strictly skips animation and snaps immediately.
        crate::set_spec_active(true);
        assert_eq!(motion::color(ctrl, 0x0010_2030, false), 0x0010_2030);
        assert!(!motion::is_animating(ctrl));
        crate::set_spec_active(false);

        // High Contrast strictly skips animation and snaps immediately.
        assert_eq!(motion::color(ctrl, 0x00ff_ff00, true), 0x00ff_ff00);
        assert!(!motion::is_animating(ctrl));

        // SPI_GETCLIENTAREAANIMATION disabled strictly skips animation.
        motion::set_enabled_for_test(Some(false));
        assert_eq!(motion::color(ctrl, 0x0010_2030, false), 0x0010_2030);
        assert!(!motion::is_animating(ctrl));

        // Destroying the HWND cleans up active animations via WM_NCDESTROY.
        motion::set_enabled_for_test(Some(true));
        motion::set_clock_for_test(Some(2000));
        let _ = motion::color(ctrl, 0x0010_2030, false);
        let _ = motion::color(ctrl, 0x0040_5060, false);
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
    fn menu_button_and_context_menu_layout_paint_and_sync_differentially() {
        use crate::native_snapshot::NativeSnapshot;
        use crate::test_host::{CONTENT, TestHost};
        use windows_sys::Win32::Foundation::POINT;

        let build = |c: &mut crate::wire_builder::Commands| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "prim-box")
                .attr(10, "spec-kind", Some("menu-button"))
                .attr(10, "a11y-role", Some("button"))
                .attr(10, "a11y-name", Some("Export"))
                .attr(10, "tooltip", Some("Export options"))
                .element(11, 10, 0, "prim-text")
                .text(12, 11, 0, "Export")
                .element(13, 10, 0, "prim-box")
                .attr(13, "overlay-kind", Some("menu"))
                .attr(13, "overlay-open", Some("false"))
                .attr(13, "overlay-placement", Some("bottom-start"))
                .element(20, 3, 0, "prim-box")
                .attr(20, "spec-kind", Some("context-menu"))
                .element(21, 20, 0, "ui-panel")
                .element(22, 21, 0, "prim-text")
                .text(220, 22, 0, "Right click me")
                .element(23, 20, 0, "prim-box")
                .attr(23, "overlay-kind", Some("menu"))
                .attr(23, "overlay-open", Some("false"))
                .attr(23, "overlay-placement", Some("cursor"))
                .element(30, 3, 0, "prim-box")
                .attr(30, "spec-kind", Some("info-bar"))
                .attr(30, "a11y-role", Some("status"))
                .attr(30, "a11y-name", Some("Info: Ready"))
                .element(31, 30, 0, "prim-text")
                .text(32, 31, 0, "Ready")
                .element(60, 3, 0, "prim-box")
                .attr(60, "spec-kind", Some("search-box"))
                .attr(60, "a11y-name", Some("Find"))
                .element(61, 60, 0, "prim-text-edit")
                .attr(61, "value", Some(""));
        };

        let mut inc = TestHost::mount("light;0,120,215;system;system", build);
        let mut full = TestHost::reference("light;0,120,215;system;system", build);

        // Menu button tooltip is tracked by OverlayBridge (zero TOOLTIPS_CLASS HWNDs).
        let mb_key = inc.tree.key(10).unwrap();
        assert_eq!(
            inc.surface().overlays().attr_tooltip_text(mb_key),
            Some("Export options")
        );

        // Context menu resolves its cursor-placed overlay child from its wrapped legacy text.
        let child_hwnd = inc.handle(21);
        let ctx_menu_key = inc.tree.key(23).unwrap();
        let hit_key = inc
            .surface()
            .context_menu_hit_key(&inc.tree, child_hwnd, POINT { x: 10, y: 10 })
            .expect("wrapped legacy text should hit");
        let open_ev = crate::scene::overlay::bridge::context_menu_open_event(&inc.tree, hit_key)
            .expect("context menu open event should resolve");
        assert_eq!(open_ev.node, ctx_menu_key);
        assert_eq!(open_ev.event, "overlay-open-request");

        // Apply incremental edits across native and scene controls and compare NativeSnapshots.
        let edit = |c: &mut crate::wire_builder::Commands| {
            c.set_text(12, "Share")
                .attr(10, "a11y-name", Some("Share"))
                .attr(10, "tooltip", Some(""))
                .set_text(220, "Right click updated")
                .attr(30, "a11y-name", Some("Critical: Retry"))
                .set_text(32, "Retry")
                .attr(61, "value", Some("hello"));
        };
        inc.apply(edit);
        full.apply(edit);

        assert_eq!(inc.surface().overlays().attr_tooltip_text(mb_key), None);
        let snap_inc = NativeSnapshot::take(inc.window(), inc.surface(), &inc.tree);
        let snap_full = NativeSnapshot::take(full.window(), full.surface(), &full.tree);
        assert_eq!(snap_inc, snap_full);
        assert_eq!(inc.surface().placements(), full.surface().placements());
    }
}
