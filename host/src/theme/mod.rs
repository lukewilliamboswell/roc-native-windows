//! Win32 plumbing that carries a resolved palette into top-level window chrome
//! (DWM title bar, border, rounded corners, backdrop) and the native status bar.

use crate::style::native::{Palette, buffered};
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
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{BOOL, PCWSTR, w};

mod brushes;
pub(crate) mod ground;
mod paint;
mod props;
mod uxtheme;

pub(crate) use brushes::Brushes;
pub(crate) use paint::{attach_painter, erase};
pub(crate) use props::{clear_props, set_colors};
pub(crate) use uxtheme::{frame, refresh_policy, system_dark};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::win32::wide;

    /// Render a control via `WM_PRINTCLIENT` into a 32-bit DIB and return
    /// `(width, height, pixels_colorref, work)`.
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

        for appearance_str in [
            "",
            "dark;0,120,215;system;system;system;system;system;standard",
        ] {
            let appearance = crate::style::Appearance::parse(appearance_str).unwrap();
            let palette = Palette::new(&appearance, window.0);
            let bg = palette.background();
            let fg = palette.foreground_on(bg);
            let brush = brushes.get(bg);
            set_colors(bar.handle, brush, bg, fg, palette.dark(), false, false);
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
}
