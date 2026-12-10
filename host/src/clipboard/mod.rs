//! Clipboard request framing and plain text conversion.

#[cfg(windows)]
pub(crate) mod read;

use crate::{Result, wire::Reader};

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Format {
    Plain,
    Rich,
}

pub(crate) fn request<'a>(reader: &mut Reader<'a>) -> Result<(&'a str, Format)> {
    let text = reader.string()?;
    let format = match reader.u8()? {
        0 => Format::Plain,
        1 => {
            reader.string()?;
            Format::Rich
        }
        mode => return Err(format!("unknown clipboard format {mode}")),
    };
    Ok((text, format))
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum CopyRefusal {
    InvalidText,
    TooLarge,
}

pub(crate) fn validate_copy(text: &str) -> std::result::Result<(), CopyRefusal> {
    // Count UTF-16, including the carriage returns added for lone LFs and
    // the terminator, before the clipboard or simulator receives the text.
    let mut size = 1;
    let mut previous = 0;
    for unit in text.encode_utf16() {
        if unit == 0 {
            return Err(CopyRefusal::InvalidText);
        }
        size += if unit == 10 && previous != 13 { 2 } else { 1 };
        if size > 32_768 {
            return Err(CopyRefusal::TooLarge);
        }
        previous = unit;
    }
    Ok(())
}

fn utf16(text: &str) -> Option<Vec<u16>> {
    if text.contains('\0') {
        return None;
    }
    let mut units = Vec::new();
    let mut previous = 0;
    for unit in text.encode_utf16() {
        if unit == 10 && previous != 13 {
            units.push(13);
        }
        units.push(unit);
        previous = unit;
    }
    units.push(0);
    Some(units)
}

#[cfg(windows)]
pub(crate) fn write(window: windows_sys::Win32::Foundation::HWND, text: &str) -> Option<()> {
    use windows_sys::Win32::Foundation::GlobalFree;
    use windows_sys::Win32::System::DataExchange::{
        CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData,
    };
    use windows_sys::Win32::System::Memory::{
        GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock,
    };
    use windows_sys::Win32::System::Ole::CF_UNICODETEXT;

    let units = utf16(text)?;
    let size = units.len().checked_mul(std::mem::size_of::<u16>())?;
    // SAFETY: Called on the owner window's UI thread. The buffer is filled
    // while locked, then either transferred to Windows or freed here.
    unsafe {
        let memory = GlobalAlloc(GMEM_MOVEABLE, size);
        if memory.is_null() {
            return None;
        }
        let buffer = GlobalLock(memory).cast::<u16>();
        if buffer.is_null() {
            GlobalFree(memory);
            return None;
        }
        buffer.copy_from_nonoverlapping(units.as_ptr(), units.len());
        GlobalUnlock(memory);
        if OpenClipboard(window) == 0 {
            GlobalFree(memory);
            return None;
        }
        let transferred =
            EmptyClipboard() != 0 && !SetClipboardData(u32::from(CF_UNICODETEXT), memory).is_null();
        CloseClipboard();
        if !transferred {
            GlobalFree(memory);
        }
        transferred.then_some(())
    }
}

/// Build a bottom-up `BITMAPV5HEADER` (`CF_DIBV5`, `BI_BITFIELDS`, `LCS_sRGB`)
/// buffer from top-down straight BGRA8 pixels.
pub(crate) fn build_dibv5(width: u32, height: u32, straight_bgra: &[u8]) -> Option<Vec<u8>> {
    if width == 0 || height == 0 {
        return None;
    }
    let w_i32 = i32::try_from(width).ok()?;
    let h_i32 = i32::try_from(height).ok()?;
    let stride = (width as usize).checked_mul(4)?;
    let img_bytes = stride.checked_mul(height as usize)?;
    if straight_bgra.len() != img_bytes {
        return None;
    }
    let img_bytes_u32 = u32::try_from(img_bytes).ok()?;
    const HEADER_SIZE: usize = 124;
    const BI_BITFIELDS: u32 = 3;
    const LCS_SRGB: u32 = 0x7352_4742;

    let mut out = vec![0u8; HEADER_SIZE.checked_add(img_bytes)?];
    // BITMAPV5HEADER (124 bytes, little-endian)
    out[0..4].copy_from_slice(&(HEADER_SIZE as u32).to_le_bytes()); // bV5Size
    out[4..8].copy_from_slice(&w_i32.to_le_bytes()); // bV5Width
    out[8..12].copy_from_slice(&h_i32.to_le_bytes()); // bV5Height (positive = bottom-up)
    out[12..14].copy_from_slice(&1u16.to_le_bytes()); // bV5Planes
    out[14..16].copy_from_slice(&32u16.to_le_bytes()); // bV5BitCount
    out[16..20].copy_from_slice(&BI_BITFIELDS.to_le_bytes()); // bV5Compression
    out[20..24].copy_from_slice(&img_bytes_u32.to_le_bytes()); // bV5SizeImage
    out[40..44].copy_from_slice(&0x00FF_0000u32.to_le_bytes()); // bV5RedMask
    out[44..48].copy_from_slice(&0x0000_FF00u32.to_le_bytes()); // bV5GreenMask
    out[48..52].copy_from_slice(&0x0000_00FFu32.to_le_bytes()); // bV5BlueMask
    out[52..56].copy_from_slice(&0xFF00_0000u32.to_le_bytes()); // bV5AlphaMask
    out[56..60].copy_from_slice(&LCS_SRGB.to_le_bytes()); // bV5CSType

    // Copy scanlines bottom-up (y = height - 1 down to 0).
    for dst_row in 0..height as usize {
        let src_row = height as usize - 1 - dst_row;
        let src_off = src_row * stride;
        let dst_off = HEADER_SIZE + dst_row * stride;
        out[dst_off..dst_off + stride].copy_from_slice(&straight_bgra[src_off..src_off + stride]);
    }
    Some(out)
}

#[cfg(windows)]
pub(crate) fn write_image(
    window: windows_sys::Win32::Foundation::HWND,
    width: u32,
    height: u32,
    straight_bgra: &[u8],
    png_bytes: &[u8],
) -> Option<()> {
    use windows_sys::Win32::Foundation::GlobalFree;
    use windows_sys::Win32::System::DataExchange::{
        CloseClipboard, EmptyClipboard, OpenClipboard, RegisterClipboardFormatW, SetClipboardData,
    };
    use windows_sys::Win32::System::Memory::{
        GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock,
    };
    use windows_sys::Win32::System::Ole::CF_DIBV5;

    let dib = build_dibv5(width, height, straight_bgra)?;
    if png_bytes.is_empty() {
        return None;
    }

    let alloc_copy = |bytes: &[u8]| -> Option<*mut core::ffi::c_void> {
        // SAFETY: Allocates moveable global memory and copies `bytes` into it.
        unsafe {
            let mem = GlobalAlloc(GMEM_MOVEABLE, bytes.len());
            if mem.is_null() {
                return None;
            }
            let ptr = GlobalLock(mem).cast::<u8>();
            if ptr.is_null() {
                GlobalFree(mem);
                return None;
            }
            ptr.copy_from_nonoverlapping(bytes.as_ptr(), bytes.len());
            GlobalUnlock(mem);
            Some(mem)
        }
    };

    let dib_mem = alloc_copy(&dib)?;
    let png_mem = match alloc_copy(png_bytes) {
        Some(m) => m,
        None => {
            // SAFETY: `dib_mem` has not been transferred to the clipboard.
            unsafe {
                GlobalFree(dib_mem);
            }
            return None;
        }
    };

    // SAFETY: Called on the owner window's UI thread. Each HGLOBAL transferred
    // to `SetClipboardData` becomes owned by Windows; any untransferred handle
    // is freed before returning.
    unsafe {
        if OpenClipboard(window) == 0 {
            GlobalFree(dib_mem);
            GlobalFree(png_mem);
            return None;
        }
        let mut dib_transferred = false;
        let mut png_transferred = false;
        if EmptyClipboard() != 0 {
            dib_transferred = !SetClipboardData(u32::from(CF_DIBV5), dib_mem).is_null();
            let png_name: [u16; 4] = [b'P' as u16, b'N' as u16, b'G' as u16, 0];
            let png_fmt = RegisterClipboardFormatW(png_name.as_ptr());
            if png_fmt != 0 {
                png_transferred = !SetClipboardData(png_fmt, png_mem).is_null();
            }
        }
        CloseClipboard();
        if !dib_transferred {
            GlobalFree(dib_mem);
        }
        if !png_transferred {
            GlobalFree(png_mem);
        }
        (dib_transferred || png_transferred).then_some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn consumes_the_full_clipboard_request() {
        let mut plain = Reader::new(b"\x01\0\0\0a\x00\x55");
        assert_eq!(request(&mut plain).unwrap(), ("a", Format::Plain));
        assert_eq!(plain.u8().unwrap(), 0x55);
        let mut rich = Reader::new(b"\x01\0\0\0a\x01\x03\0\0\0<b>\x55");
        assert_eq!(request(&mut rich).unwrap(), ("a", Format::Rich));
        assert_eq!(rich.u8().unwrap(), 0x55);
        assert!(request(&mut Reader::new(b"\x01\0\0\0a\x01")).is_err());
        assert!(request(&mut Reader::new(b"\x01\0\0\0a\x02")).is_err());
    }

    #[test]
    fn native_copy_checks_the_normalized_size_and_rejects_nul() {
        assert!(validate_copy(&"a".repeat(32_767)).is_ok());
        assert_eq!(
            validate_copy(&"a".repeat(32_768)),
            Err(CopyRefusal::TooLarge)
        );
        assert_eq!(
            validate_copy(&"\n".repeat(16_384)),
            Err(CopyRefusal::TooLarge)
        );
        assert_eq!(validate_copy("a\0b"), Err(CopyRefusal::InvalidText));
    }

    #[test]
    fn preserves_unicode_and_tabs_with_windows_line_endings() {
        let expected: Vec<_> = "café\t🦀\r\nnext\r\nend\0".encode_utf16().collect();
        assert_eq!(utf16("café\t🦀\nnext\r\nend"), Some(expected));
        assert!(utf16("a\0b").is_none());
    }

    #[test]
    fn build_dibv5_emits_124_byte_bottom_up_header_and_flipped_scanlines() {
        // 2x2 straight BGRA: top row = [row0_p0, row0_p1], bottom row = [row1_p0, row1_p1].
        let row0 = [10u8, 20, 30, 255, 40, 50, 60, 255];
        let row1 = [70u8, 80, 90, 128, 100, 110, 120, 0];
        let mut bgra = Vec::new();
        bgra.extend_from_slice(&row0);
        bgra.extend_from_slice(&row1);
        let dib = build_dibv5(2, 2, &bgra).expect("valid DIBV5");
        assert_eq!(dib.len(), 124 + 16);
        assert_eq!(u32::from_le_bytes(dib[0..4].try_into().unwrap()), 124); // bV5Size
        assert_eq!(i32::from_le_bytes(dib[4..8].try_into().unwrap()), 2); // bV5Width
        assert_eq!(i32::from_le_bytes(dib[8..12].try_into().unwrap()), 2); // positive bottom-up bV5Height
        assert_eq!(u16::from_le_bytes(dib[12..14].try_into().unwrap()), 1); // bV5Planes
        assert_eq!(u16::from_le_bytes(dib[14..16].try_into().unwrap()), 32); // bV5BitCount
        assert_eq!(u32::from_le_bytes(dib[16..20].try_into().unwrap()), 3); // BI_BITFIELDS
        assert_eq!(
            u32::from_le_bytes(dib[40..44].try_into().unwrap()),
            0x00FF_0000
        ); // R mask
        assert_eq!(
            u32::from_le_bytes(dib[44..48].try_into().unwrap()),
            0x0000_FF00
        ); // G mask
        assert_eq!(
            u32::from_le_bytes(dib[48..52].try_into().unwrap()),
            0x0000_00FF
        ); // B mask
        assert_eq!(
            u32::from_le_bytes(dib[52..56].try_into().unwrap()),
            0xFF00_0000
        ); // A mask
        assert_eq!(
            u32::from_le_bytes(dib[56..60].try_into().unwrap()),
            0x7352_4742
        ); // LCS_sRGB
        // Bottom-up pixel rows: row1 comes first, row0 comes second.
        assert_eq!(&dib[124..132], &row1);
        assert_eq!(&dib[132..140], &row0);
        // Rejects mismatched buffer lengths and zero dimensions.
        assert!(build_dibv5(0, 2, &[]).is_none());
        assert!(build_dibv5(2, 2, &row0).is_none());
    }
}
