//! Shared GDI helpers for top-down 32bpp DIB creation.

use std::ffi::c_void;
use std::ptr::null_mut;
use windows_sys::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateDIBSection, DIB_RGB_COLORS, HBITMAP, HDC,
};

/// Allocate a top-down 32-bit BGRA DIB section, returning `(handle, pixel_ptr)`.
pub(crate) fn create_dib_section_32bpp(
    dc: HDC,
    width: i32,
    height: i32,
) -> Option<(HBITMAP, *mut c_void)> {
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
    let mut bits = null_mut();
    // SAFETY: `info` describes a valid top-down 32bpp DIB and `bits` is writable.
    let handle = unsafe { CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0) };
    if handle.is_null() || bits.is_null() {
        if !handle.is_null() {
            crate::native::delete_object(handle);
        }
        return None;
    }
    Some((handle, bits))
}
