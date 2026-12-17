//! Clipboard request framing, plain text / image conversion, and opt-in
//! clipboard watch/read gated behind `Grants.clipboard_read` (`Feature::ClipboardRead = 55`).

#[cfg(windows)]
pub(crate) mod read;

use crate::{
    Result,
    raster::{self, MAX_ENCODED_BYTES, Pixels},
    wire::{Reader, service_answer},
};

/// Service request kinds for opt-in clipboard watching and reading (`docs/allocations.adoc`).
pub(crate) const KIND_WATCH_CHANGES: u16 = 262;
pub(crate) const KIND_READ_TEXT: u16 = 263;
pub(crate) const KIND_READ_IMAGE: u16 = 264;
/// Service request kind for rich HTML + plain-text clipboard writes (`docs/allocations.adoc`).
pub(crate) const KIND_WRITE_HTML: u16 = 67;

/// Service answer tags for opt-in clipboard watching and reading (`docs/allocations.adoc`).
pub(crate) const TAG_CHANGE_SUMMARY: u16 = 268;
pub(crate) const TAG_READ_TEXT_ANSWER: u16 = 269;
pub(crate) const TAG_READ_IMAGE_ANSWER: u16 = 270;
pub(crate) const TAG_READ_ERROR: u16 = 271;
/// Service answer tags for `Clipboard.write_html` (`docs/allocations.adoc`).
pub(crate) const TAG_WRITE_HTML_OK: u16 = 272;
pub(crate) const TAG_WRITE_HTML_ERR: u16 = 273;

/// Error code bytes carried by [`TAG_WRITE_HTML_ERR`].
pub(crate) const HTML_ERR_NOT_GRANTED: u8 = 1;
pub(crate) const HTML_ERR_NOT_ALLOWED: u8 = 2;
pub(crate) const HTML_ERR_UNAVAILABLE: u8 = 3;
pub(crate) const HTML_ERR_TOO_LARGE: u8 = 4;
pub(crate) const HTML_ERR_REFUSED: u8 = 5;

/// Maximum combined UTF-8 payload accepted by `Clipboard.write_html` / `Ui.copy_html_button` (8 MiB).
pub(crate) const MAX_WRITE_HTML_BYTES: usize = 8 * 1024 * 1024;

/// Error code bytes carried by [`TAG_READ_ERROR`].
pub(crate) const ERR_NOT_GRANTED: u8 = 1;
pub(crate) const ERR_EMPTY: u8 = 2;
pub(crate) const ERR_TOO_LARGE: u8 = 3;
pub(crate) const ERR_INVALID_IMAGE: u8 = 4;
pub(crate) const ERR_UNAVAILABLE: u8 = 5;
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) const ERR_REFUSED: u8 = 6;

/// Maximum UTF-8 byte length returned by `Clipboard.read_text` (1 MiB).
pub(crate) const MAX_READ_TEXT_BYTES: usize = 1024 * 1024;
/// Maximum encoded byte length accepted by `Clipboard.read_image` (32 MiB).
pub(crate) const MAX_READ_IMAGE_BYTES: usize = MAX_ENCODED_BYTES;

/// Standard Win32 clipboard format IDs (kept as portable constants so
/// classification and tests run without Win32 headers).
const CF_TEXT_ID: u32 = 1;
const CF_DIB_ID: u32 = 8;
const CF_OEMTEXT_ID: u32 = 7;
const CF_UNICODETEXT_ID: u32 = 13;
const CF_HDROP_ID: u32 = 15;
const CF_DIBV5_ID: u32 = 17;

/// Classified clipboard format matching `Clipboard.Format` in `platform/Clipboard.roc`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum ClipboardFormat {
    PlainText,
    Html,
    ImagePng,
    FileList,
    Other(String),
}

/// Summary emitted by `Clipboard.watch_changes` matching `Clipboard.Summary`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ClipboardSummary {
    pub(crate) sequence: u32,
    pub(crate) formats: Vec<ClipboardFormat>,
    pub(crate) owner_app: Option<String>,
}

/// Outcome of pure DIB decoding.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ReadImageError {
    TooLarge,
    InvalidImage,
    UnsupportedDib,
}

/// Return `true` when Windows privacy exclusion formats mark clipboard content
/// as excluded from monitor processing or clipboard history (for example,
/// password managers setting `"ExcludeClipboardContentFromMonitorProcessing"`
/// or `"CanIncludeInClipboardHistory"` = 0).
pub(crate) fn is_excluded_by_formats(
    has_monitor_exclude: bool,
    can_include_history_dword: Option<u32>,
) -> bool {
    has_monitor_exclude || can_include_history_dword == Some(0)
}

/// Classify a Win32 clipboard format ID and optional registered format name
/// into `Clipboard.Format`.
pub(crate) fn classify_format(id: u32, registered_name: Option<&str>) -> Option<ClipboardFormat> {
    if let Some(name) = registered_name {
        let trimmed = name.trim();
        if trimmed.is_empty() {
            return None;
        }
        if trimmed.eq_ignore_ascii_case("ExcludeClipboardContentFromMonitorProcessing")
            || trimmed.eq_ignore_ascii_case("CanIncludeInClipboardHistory")
            || trimmed.eq_ignore_ascii_case("CanUploadToCloudClipboard")
        {
            return None;
        }
        if trimmed.eq_ignore_ascii_case("HTML Format") {
            return Some(ClipboardFormat::Html);
        }
        if trimmed.eq_ignore_ascii_case("PNG") {
            return Some(ClipboardFormat::ImagePng);
        }
        return Some(ClipboardFormat::Other(trimmed.to_owned()));
    }
    match id {
        CF_UNICODETEXT_ID | CF_TEXT_ID | CF_OEMTEXT_ID => Some(ClipboardFormat::PlainText),
        CF_HDROP_ID => Some(ClipboardFormat::FileList),
        CF_DIB_ID | CF_DIBV5_ID => Some(ClipboardFormat::ImagePng),
        _ => None,
    }
}

/// Extract the executable filename from a full Windows or POSIX path.
pub(crate) fn extract_exe_basename(full_path: &str) -> Option<String> {
    let name = full_path
        .rsplit(['\\', '/'])
        .next()
        .map(str::trim)
        .filter(|s| !s.is_empty())?;
    Some(name.to_owned())
}

/// Decode a UTF-16 clipboard buffer bounded to `MAX_READ_TEXT_BYTES` UTF-8 bytes.
pub(crate) fn decode_utf16_bounded(
    slice: &[u16],
    total_units: usize,
) -> std::result::Result<String, u8> {
    let nul_pos = slice.iter().position(|&unit| unit == 0);
    let end = match nul_pos {
        Some(pos) => pos,
        None if total_units > MAX_READ_TEXT_BYTES => return Err(ERR_TOO_LARGE),
        None => slice.len(),
    };
    let text = String::from_utf16(&slice[..end]).map_err(|_| ERR_UNAVAILABLE)?;
    if text.len() > MAX_READ_TEXT_BYTES {
        return Err(ERR_TOO_LARGE);
    }
    Ok(text)
}

/// Encode a `Clipboard.Summary` subscription update (`ends = false`, tag `268`).
pub(crate) fn encode_summary(summary: &ClipboardSummary) -> Vec<u8> {
    let mut body = Vec::new();
    body.extend_from_slice(&summary.sequence.to_le_bytes());
    match &summary.owner_app {
        None => body.push(0),
        Some(app) => {
            body.push(1);
            push_str(&mut body, app);
        }
    }
    body.extend_from_slice(&(summary.formats.len() as u32).to_le_bytes());
    for fmt in &summary.formats {
        match fmt {
            ClipboardFormat::PlainText => body.push(0),
            ClipboardFormat::Html => body.push(1),
            ClipboardFormat::ImagePng => body.push(2),
            ClipboardFormat::FileList => body.push(3),
            ClipboardFormat::Other(name) => {
                body.push(4);
                push_str(&mut body, name);
            }
        }
    }
    service_answer(false, TAG_CHANGE_SUMMARY, 0, &body)
}

/// Encode a `Clipboard.read_text` answer (`ends = true`, tag `269`).
pub(crate) fn encode_text_answer(text: &str) -> Vec<u8> {
    let mut body = Vec::with_capacity(4 + text.len());
    push_str(&mut body, text);
    service_answer(true, TAG_READ_TEXT_ANSWER, 0, &body)
}

/// Encode a `Clipboard` watch/read error (`ends = true`, tag `271`).
pub(crate) fn encode_error(code: u8) -> Vec<u8> {
    service_answer(true, TAG_READ_ERROR, 0, &[code])
}

/// Encode a `Clipboard.write_html` success answer (`ends = true`, tag `272`).
pub(crate) fn encode_write_html_ok() -> Vec<u8> {
    service_answer(true, TAG_WRITE_HTML_OK, 0, &[])
}

/// Encode a `Clipboard.write_html` error answer (`ends = true`, tag `273`).
pub(crate) fn encode_write_html_err(code: u8) -> Vec<u8> {
    service_answer(true, TAG_WRITE_HTML_ERR, 0, &[code])
}

/// Decode `{ html : Str, text : Str }` for `Clipboard.write_html`.
pub(crate) fn decode_write_html_request(payload: &[u8]) -> Result<(&str, &str)> {
    let mut reader = Reader::new(payload);
    let html = reader.string()?;
    let text = reader.string()?;
    if !reader.done() {
        return Err("unexpected trailing bytes in clipboard write_html request".into());
    }
    Ok((html, text))
}

/// Validate combined UTF-8 payload cap and interior NUL freedom before writing.
pub(crate) fn validate_write_html(html: &str, text: &str) -> std::result::Result<(), u8> {
    if html.len().saturating_add(text.len()) > MAX_WRITE_HTML_BYTES {
        return Err(HTML_ERR_TOO_LARGE);
    }
    if html.contains('\0') || text.contains('\0') {
        return Err(HTML_ERR_REFUSED);
    }
    Ok(())
}

fn encode_utf8_nul(html: &str) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(html.len() + 1);
    bytes.extend_from_slice(html.as_bytes());
    bytes.push(0);
    bytes
}

fn push_str(out: &mut Vec<u8>, value: &str) {
    out.extend_from_slice(&(value.len() as u32).to_le_bytes());
    out.extend_from_slice(value.as_bytes());
}

fn read_u16_le(bytes: &[u8], offset: usize) -> Option<u16> {
    let slice = bytes.get(offset..offset + 2)?;
    Some(u16::from_le_bytes([slice[0], slice[1]]))
}

fn read_u32_le(bytes: &[u8], offset: usize) -> Option<u32> {
    let slice = bytes.get(offset..offset + 4)?;
    Some(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn read_i32_le(bytes: &[u8], offset: usize) -> Option<i32> {
    let slice = bytes.get(offset..offset + 4)?;
    Some(i32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn extract_masked_channel(pixel: u32, mask: u32) -> u8 {
    if mask == 0 {
        return 0;
    }
    let shift = mask.trailing_zeros();
    let max_val = mask >> shift;
    if max_val == 0 {
        return 0;
    }
    let raw = (pixel & mask) >> shift;
    if max_val == 255 {
        raw as u8
    } else {
        ((u64::from(raw) * 255 + u64::from(max_val) / 2) / u64::from(max_val)) as u8
    }
}

/// Decode a Windows `CF_DIB` or `CF_DIBV5` memory block (24-bit `BI_RGB` or
/// 32-bit `BI_RGB`/`BI_BITFIELDS`) into top-down premultiplied BGRA `Pixels`.
/// Returns `Err(ReadImageError::UnsupportedDib)` for indexed/16-bit/RLE DIBs
/// so the Windows caller can fall back to wrapping in a BMP header for WIC.
pub(crate) fn decode_dib(bytes: &[u8]) -> std::result::Result<Pixels, ReadImageError> {
    if bytes.len() > MAX_READ_IMAGE_BYTES {
        return Err(ReadImageError::TooLarge);
    }
    if bytes.len() < 40 {
        return Err(ReadImageError::InvalidImage);
    }
    let header_size = read_u32_le(bytes, 0).ok_or(ReadImageError::InvalidImage)? as usize;
    if header_size < 40 || header_size > bytes.len() {
        return Err(ReadImageError::InvalidImage);
    }
    let raw_width = read_i32_le(bytes, 4).ok_or(ReadImageError::InvalidImage)?;
    let raw_height = read_i32_le(bytes, 8).ok_or(ReadImageError::InvalidImage)?;
    let planes = read_u16_le(bytes, 12).ok_or(ReadImageError::InvalidImage)?;
    let bit_count = read_u16_le(bytes, 14).ok_or(ReadImageError::InvalidImage)?;
    let compression = read_u32_le(bytes, 16).ok_or(ReadImageError::InvalidImage)?;
    let clr_used = read_u32_le(bytes, 32).ok_or(ReadImageError::InvalidImage)?;

    if planes != 1 || raw_width <= 0 || raw_height == 0 {
        return Err(ReadImageError::InvalidImage);
    }
    let width = raw_width as u32;
    let top_down = raw_height < 0;
    let height = raw_height.unsigned_abs();
    let Some(out_len) = raster::byte_count(width, height) else {
        return Err(ReadImageError::TooLarge);
    };

    const BI_RGB: u32 = 0;
    const BI_BITFIELDS: u32 = 3;

    let palette_entries = if bit_count <= 8 {
        if clr_used == 0 {
            1usize << bit_count
        } else {
            clr_used as usize
        }
    } else {
        clr_used as usize
    };
    let palette_bytes = palette_entries
        .checked_mul(4)
        .ok_or(ReadImageError::InvalidImage)?;

    match (bit_count, compression) {
        (32, BI_RGB | BI_BITFIELDS) => {
            let (r_mask, g_mask, b_mask, a_mask, pixel_offset) = if compression == BI_BITFIELDS {
                if header_size >= 56 {
                    let r = read_u32_le(bytes, 40).ok_or(ReadImageError::InvalidImage)?;
                    let g = read_u32_le(bytes, 44).ok_or(ReadImageError::InvalidImage)?;
                    let b = read_u32_le(bytes, 48).ok_or(ReadImageError::InvalidImage)?;
                    let a = read_u32_le(bytes, 52).ok_or(ReadImageError::InvalidImage)?;
                    let off = header_size
                        .checked_add(palette_bytes)
                        .ok_or(ReadImageError::InvalidImage)?;
                    (r, g, b, a, off)
                } else if header_size == 40 {
                    let r = read_u32_le(bytes, 40).ok_or(ReadImageError::InvalidImage)?;
                    let g = read_u32_le(bytes, 44).ok_or(ReadImageError::InvalidImage)?;
                    let b = read_u32_le(bytes, 48).ok_or(ReadImageError::InvalidImage)?;
                    let off = 40usize
                        .checked_add(12)
                        .and_then(|v| v.checked_add(palette_bytes))
                        .ok_or(ReadImageError::InvalidImage)?;
                    (r, g, b, 0, off)
                } else {
                    return Err(ReadImageError::UnsupportedDib);
                }
            } else {
                let off = header_size
                    .checked_add(palette_bytes)
                    .ok_or(ReadImageError::InvalidImage)?;
                (
                    0x00FF_0000u32,
                    0x0000_FF00u32,
                    0x0000_00FFu32,
                    0xFF00_0000u32,
                    off,
                )
            };

            let row_stride = (width as usize)
                .checked_mul(4)
                .ok_or(ReadImageError::TooLarge)?;
            let needed = row_stride
                .checked_mul(height as usize)
                .and_then(|n| pixel_offset.checked_add(n))
                .ok_or(ReadImageError::TooLarge)?;
            if bytes.len() < needed {
                return Err(ReadImageError::InvalidImage);
            }

            let pixel_data = &bytes[pixel_offset..needed];
            // For 32-bit BI_RGB without an explicit alpha mask, GDI often leaves
            // the 4th byte as 0 for fully opaque screenshots. Detect whether any
            // pixel carries nonzero alpha.
            let has_explicit_alpha = if compression == BI_BITFIELDS {
                a_mask != 0
            } else {
                pixel_data.as_chunks::<4>().0.iter().any(|p| p[3] != 0)
            };

            let mut bgra = vec![0u8; out_len];
            for dst_y in 0..height as usize {
                let src_y = if top_down {
                    dst_y
                } else {
                    height as usize - 1 - dst_y
                };
                let src_row = &pixel_data[src_y * row_stride..(src_y + 1) * row_stride];
                let dst_row = &mut bgra[dst_y * row_stride..(dst_y + 1) * row_stride];
                for (src_px, dst_px) in src_row
                    .as_chunks::<4>()
                    .0
                    .iter()
                    .zip(dst_row.as_chunks_mut::<4>().0.iter_mut())
                {
                    let (r, g, b, a) = if compression == BI_RGB {
                        let a = if has_explicit_alpha { src_px[3] } else { 255 };
                        (src_px[2], src_px[1], src_px[0], a)
                    } else {
                        let word = u32::from_le_bytes(*src_px);
                        let r = extract_masked_channel(word, r_mask);
                        let g = extract_masked_channel(word, g_mask);
                        let b = extract_masked_channel(word, b_mask);
                        let a = if has_explicit_alpha {
                            extract_masked_channel(word, a_mask)
                        } else {
                            255
                        };
                        (r, g, b, a)
                    };
                    if a == 255 {
                        *dst_px = [b, g, r, 255];
                    } else if a == 0 {
                        *dst_px = [0, 0, 0, 0];
                    } else {
                        let a16 = u16::from(a);
                        *dst_px = [
                            ((u16::from(b) * a16 + 127) / 255) as u8,
                            ((u16::from(g) * a16 + 127) / 255) as u8,
                            ((u16::from(r) * a16 + 127) / 255) as u8,
                            a,
                        ];
                    }
                }
            }
            Ok(Pixels {
                width,
                height,
                bgra,
            })
        }
        (24, BI_RGB) => {
            let pixel_offset = header_size
                .checked_add(palette_bytes)
                .ok_or(ReadImageError::InvalidImage)?;
            let src_stride = (width as usize)
                .checked_mul(3)
                .and_then(|n| n.checked_add(3))
                .map(|n| n & !3)
                .ok_or(ReadImageError::TooLarge)?;
            let needed = src_stride
                .checked_mul(height as usize)
                .and_then(|n| pixel_offset.checked_add(n))
                .ok_or(ReadImageError::TooLarge)?;
            if bytes.len() < needed {
                return Err(ReadImageError::InvalidImage);
            }
            let pixel_data = &bytes[pixel_offset..needed];
            let dst_stride = (width as usize) * 4;
            let mut bgra = vec![0u8; out_len];
            for dst_y in 0..height as usize {
                let src_y = if top_down {
                    dst_y
                } else {
                    height as usize - 1 - dst_y
                };
                let src_row = &pixel_data[src_y * src_stride..(src_y + 1) * src_stride];
                let dst_row = &mut bgra[dst_y * dst_stride..(dst_y + 1) * dst_stride];
                for x in 0..width as usize {
                    let s = x * 3;
                    let d = x * 4;
                    dst_row[d] = src_row[s];
                    dst_row[d + 1] = src_row[s + 1];
                    dst_row[d + 2] = src_row[s + 2];
                    dst_row[d + 3] = 255;
                }
            }
            Ok(Pixels {
                width,
                height,
                bgra,
            })
        }
        _ => Err(ReadImageError::UnsupportedDib),
    }
}

/// Prepend a 14-byte `BITMAPFILEHEADER` (`"BM"`) to a raw `CF_DIB` buffer so
/// WIC's BMP decoder can decode exotic bit depths or RLE-compressed DIBs.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn wrap_dib_as_bmp(dib: &[u8]) -> Option<Vec<u8>> {
    if dib.len() < 40 || dib.len() > MAX_READ_IMAGE_BYTES.saturating_sub(14) {
        return None;
    }
    let header_size = read_u32_le(dib, 0)? as usize;
    if header_size < 40 || header_size > dib.len() {
        return None;
    }
    let bit_count = read_u16_le(dib, 14)?;
    let compression = read_u32_le(dib, 16)?;
    let clr_used = read_u32_le(dib, 32)? as usize;
    let mask_bytes = if header_size == 40 && compression == 3 {
        12usize
    } else {
        0usize
    };
    let palette_entries = if bit_count <= 8 {
        if clr_used == 0 {
            1usize << bit_count
        } else {
            clr_used
        }
    } else {
        clr_used
    };
    let pixel_offset = 14usize
        .checked_add(header_size)?
        .checked_add(mask_bytes)?
        .checked_add(palette_entries.checked_mul(4)?)?;
    let file_size = 14usize.checked_add(dib.len())?;
    let file_size_u32 = u32::try_from(file_size).ok()?;
    let pixel_offset_u32 = u32::try_from(pixel_offset).ok()?;

    let mut out = Vec::with_capacity(file_size);
    out.extend_from_slice(b"BM");
    out.extend_from_slice(&file_size_u32.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes());
    out.extend_from_slice(&pixel_offset_u32.to_le_bytes());
    out.extend_from_slice(dib);
    Some(out)
}

#[cfg(windows)]
#[derive(Clone, Copy)]
struct ClipboardReadVtable {
    add_listener: fn(windows_sys::Win32::Foundation::HWND) -> bool,
    remove_listener: fn(windows_sys::Win32::Foundation::HWND) -> bool,
    snapshot_summary: fn(windows_sys::Win32::Foundation::HWND) -> Option<ClipboardSummary>,
    read_text: fn(windows_sys::Win32::Foundation::HWND) -> std::result::Result<String, u8>,
    read_image:
        fn(windows_sys::Win32::Foundation::HWND) -> std::result::Result<std::sync::Arc<Pixels>, u8>,
}

#[cfg(windows)]
thread_local! {
    static CLIPBOARD_READ_VTABLE: std::cell::Cell<Option<ClipboardReadVtable>> =
        const { std::cell::Cell::new(None) };
}

/// Hosted registration entrypoint called by `Grants.clipboard_read` during startup.
#[cfg(windows)]
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_clipboard_read() -> u8 {
    crate::grants::register(
        host_policy::grants::Feature::ClipboardRead,
        install_clipboard_read,
    )
}

#[cfg(windows)]
fn install_clipboard_read() {
    CLIPBOARD_READ_VTABLE.set(Some(ClipboardReadVtable {
        add_listener: read::add_listener,
        remove_listener: read::remove_listener,
        snapshot_summary: read::snapshot_summary,
        read_text: read::read_text_bounded,
        read_image: read::read_image_bounded,
    }));
}

#[cfg(windows)]
pub(crate) fn is_read_installed() -> bool {
    CLIPBOARD_READ_VTABLE.get().is_some()
}

#[cfg(windows)]
pub(crate) fn add_listener(hwnd: windows_sys::Win32::Foundation::HWND) -> bool {
    CLIPBOARD_READ_VTABLE
        .get()
        .is_some_and(|vt| (vt.add_listener)(hwnd))
}

#[cfg(windows)]
pub(crate) fn remove_listener(hwnd: windows_sys::Win32::Foundation::HWND) -> bool {
    CLIPBOARD_READ_VTABLE
        .get()
        .is_some_and(|vt| (vt.remove_listener)(hwnd))
}

#[cfg(windows)]
pub(crate) fn snapshot_summary(
    hwnd: windows_sys::Win32::Foundation::HWND,
) -> Option<ClipboardSummary> {
    CLIPBOARD_READ_VTABLE
        .get()
        .and_then(|vt| (vt.snapshot_summary)(hwnd))
}

#[cfg(windows)]
pub(crate) fn read_text_bounded(
    hwnd: windows_sys::Win32::Foundation::HWND,
) -> std::result::Result<String, u8> {
    let Some(vt) = CLIPBOARD_READ_VTABLE.get() else {
        return Err(ERR_NOT_GRANTED);
    };
    (vt.read_text)(hwnd)
}

#[cfg(windows)]
pub(crate) fn read_image_bounded(
    hwnd: windows_sys::Win32::Foundation::HWND,
) -> std::result::Result<std::sync::Arc<Pixels>, u8> {
    let Some(vt) = CLIPBOARD_READ_VTABLE.get() else {
        return Err(ERR_NOT_GRANTED);
    };
    (vt.read_image)(hwnd)
}

#[cfg(all(test, windows))]
pub(crate) fn register_read_for_tests() {
    install_clipboard_read();
}

#[cfg(all(test, windows))]
pub(crate) fn clear_read_for_tests() {
    CLIPBOARD_READ_VTABLE.set(None);
}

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

/// Write both Win32 `"HTML Format"` (UTF-8, NUL-terminated) and `CF_UNICODETEXT`
/// (UTF-16 CRLF, NUL-terminated) in a single `OpenClipboard` transaction,
/// retrying briefly if another application holds the clipboard lock.
#[cfg(windows)]
pub(crate) fn write_html(
    window: windows_sys::Win32::Foundation::HWND,
    html: &str,
    text: &str,
) -> std::result::Result<(), u8> {
    use windows_sys::Win32::Foundation::{GlobalFree, HGLOBAL};
    use windows_sys::Win32::System::DataExchange::{
        EmptyClipboard, RegisterClipboardFormatW, SetClipboardData,
    };
    use windows_sys::Win32::System::Memory::{
        GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock,
    };
    use windows_sys::Win32::System::Ole::CF_UNICODETEXT;
    use windows_sys::core::w;

    unsafe fn alloc_global_bytes(bytes: &[u8]) -> Option<HGLOBAL> {
        // SAFETY: Allocates movable global memory, copies `bytes`, unlocks before returning.
        unsafe {
            let memory = GlobalAlloc(GMEM_MOVEABLE, bytes.len());
            if memory.is_null() {
                return None;
            }
            let ptr = GlobalLock(memory).cast::<u8>();
            if ptr.is_null() {
                GlobalFree(memory);
                return None;
            }
            ptr.copy_from_nonoverlapping(bytes.as_ptr(), bytes.len());
            GlobalUnlock(memory);
            Some(memory)
        }
    }

    unsafe fn alloc_global_u16(units: &[u16]) -> Option<HGLOBAL> {
        let size = units.len().checked_mul(std::mem::size_of::<u16>())?;
        // SAFETY: Allocates movable global memory, copies `units`, unlocks before returning.
        unsafe {
            let memory = GlobalAlloc(GMEM_MOVEABLE, size);
            if memory.is_null() {
                return None;
            }
            let ptr = GlobalLock(memory).cast::<u16>();
            if ptr.is_null() {
                GlobalFree(memory);
                return None;
            }
            ptr.copy_from_nonoverlapping(units.as_ptr(), units.len());
            GlobalUnlock(memory);
            Some(memory)
        }
    }

    validate_write_html(html, text)?;
    let html_bytes = encode_utf8_nul(html);
    let text_units = utf16(text).ok_or(HTML_ERR_REFUSED)?;

    // SAFETY: Called on the owner window's UI thread. Both HGLOBAL blocks are
    // freed unless Windows takes ownership via a successful `SetClipboardData`.
    unsafe {
        let cf_html = RegisterClipboardFormatW(w!("HTML Format"));
        if cf_html == 0 {
            return Err(HTML_ERR_UNAVAILABLE);
        }
        let Some(html_mem) = alloc_global_bytes(&html_bytes) else {
            return Err(HTML_ERR_UNAVAILABLE);
        };
        let Some(text_mem) = alloc_global_u16(&text_units) else {
            GlobalFree(html_mem);
            return Err(HTML_ERR_UNAVAILABLE);
        };
        let Some(_guard) = read::open_clipboard_with_retry(window) else {
            GlobalFree(html_mem);
            GlobalFree(text_mem);
            return Err(HTML_ERR_UNAVAILABLE);
        };
        if EmptyClipboard() == 0 {
            GlobalFree(html_mem);
            GlobalFree(text_mem);
            return Err(HTML_ERR_UNAVAILABLE);
        }
        let html_ok = !SetClipboardData(cf_html, html_mem).is_null();
        if !html_ok {
            GlobalFree(html_mem);
            GlobalFree(text_mem);
            return Err(HTML_ERR_UNAVAILABLE);
        }
        let text_ok = !SetClipboardData(u32::from(CF_UNICODETEXT), text_mem).is_null();
        if !text_ok {
            GlobalFree(text_mem);
            return Err(HTML_ERR_UNAVAILABLE);
        }
        Ok(())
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
    fn exclusion_formats_suppress_password_manager_content() {
        assert!(!is_excluded_by_formats(false, None));
        assert!(!is_excluded_by_formats(false, Some(1)));
        assert!(is_excluded_by_formats(true, None));
        assert!(is_excluded_by_formats(true, Some(1)));
        assert!(is_excluded_by_formats(false, Some(0)));
        assert!(is_excluded_by_formats(true, Some(0)));
    }

    #[test]
    fn classifies_standard_and_registered_clipboard_formats() {
        assert_eq!(
            classify_format(CF_UNICODETEXT_ID, None),
            Some(ClipboardFormat::PlainText)
        );
        assert_eq!(
            classify_format(CF_TEXT_ID, None),
            Some(ClipboardFormat::PlainText)
        );
        assert_eq!(
            classify_format(CF_HDROP_ID, None),
            Some(ClipboardFormat::FileList)
        );
        assert_eq!(
            classify_format(CF_DIB_ID, None),
            Some(ClipboardFormat::ImagePng)
        );
        assert_eq!(
            classify_format(CF_DIBV5_ID, None),
            Some(ClipboardFormat::ImagePng)
        );
        assert_eq!(
            classify_format(0xC010, Some("HTML Format")),
            Some(ClipboardFormat::Html)
        );
        assert_eq!(
            classify_format(0xC011, Some("PNG")),
            Some(ClipboardFormat::ImagePng)
        );
        assert_eq!(
            classify_format(0xC012, Some("Rich Text Format")),
            Some(ClipboardFormat::Other("Rich Text Format".into()))
        );
        assert_eq!(
            classify_format(0xC013, Some("ExcludeClipboardContentFromMonitorProcessing")),
            None
        );
        assert_eq!(
            classify_format(0xC014, Some("CanIncludeInClipboardHistory")),
            None
        );
        assert_eq!(classify_format(16, None), None);
    }

    #[test]
    fn extracts_owner_exe_basename() {
        assert_eq!(
            extract_exe_basename(r"C:\Windows\System32\notepad.exe"),
            Some("notepad.exe".into())
        );
        assert_eq!(
            extract_exe_basename("/usr/bin/editor"),
            Some("editor".into())
        );
        assert_eq!(extract_exe_basename("  "), None);
    }

    #[test]
    fn bounded_utf16_decode_enforces_one_mib_utf8_cap() {
        let hello: Vec<u16> = "hello\0trailing".encode_utf16().collect();
        assert_eq!(
            decode_utf16_bounded(&hello, hello.len()),
            Ok("hello".into())
        );

        let exact_ascii: Vec<u16> = std::iter::repeat_n(b'a' as u16, MAX_READ_TEXT_BYTES)
            .chain(std::iter::once(0))
            .collect();
        assert_eq!(
            decode_utf16_bounded(&exact_ascii, exact_ascii.len())
                .unwrap()
                .len(),
            MAX_READ_TEXT_BYTES
        );

        let oversized_ascii: Vec<u16> = vec![b'a' as u16; MAX_READ_TEXT_BYTES + 1];
        assert_eq!(
            decode_utf16_bounded(&oversized_ascii, MAX_READ_TEXT_BYTES + 2),
            Err(ERR_TOO_LARGE)
        );

        // Multi-byte UTF-8 characters can exceed 1 MiB UTF-8 with fewer UTF-16 units.
        let mut multi_utf16 = vec!['é' as u16; (MAX_READ_TEXT_BYTES / 2) + 1];
        multi_utf16.push(0);
        assert_eq!(
            decode_utf16_bounded(&multi_utf16, multi_utf16.len()),
            Err(ERR_TOO_LARGE)
        );
    }

    #[test]
    fn summary_text_and_error_wire_encoding_matches_roc_contract() {
        let summary = ClipboardSummary {
            sequence: 42,
            formats: vec![
                ClipboardFormat::PlainText,
                ClipboardFormat::Html,
                ClipboardFormat::ImagePng,
                ClipboardFormat::FileList,
                ClipboardFormat::Other("RTF".into()),
            ],
            owner_app: Some("code.exe".into()),
        };
        let encoded = encode_summary(&summary);
        let mut reader = Reader::new(&encoded);
        assert_eq!(reader.u8().unwrap(), 32); // service_answer opcode
        assert_eq!(reader.u8().unwrap(), 0); // ends = false (subscription)
        assert_eq!(reader.u16().unwrap(), TAG_CHANGE_SUMMARY);
        assert_eq!(reader.u32().unwrap(), 0); // 0 handles
        let _body_len = reader.u32().unwrap();
        assert_eq!(reader.u32().unwrap(), 42); // sequence
        assert_eq!(reader.u8().unwrap(), 1); // App(...)
        assert_eq!(reader.string().unwrap(), "code.exe");
        assert_eq!(reader.u32().unwrap(), 5);
        assert_eq!(reader.u8().unwrap(), 0);
        assert_eq!(reader.u8().unwrap(), 1);
        assert_eq!(reader.u8().unwrap(), 2);
        assert_eq!(reader.u8().unwrap(), 3);
        assert_eq!(reader.u8().unwrap(), 4);
        assert_eq!(reader.string().unwrap(), "RTF");
        assert!(reader.done());

        let text_pkt = encode_text_answer("clip");
        let mut tr = Reader::new(&text_pkt);
        assert_eq!(tr.u8().unwrap(), 32);
        assert_eq!(tr.u8().unwrap(), 1);
        assert_eq!(tr.u16().unwrap(), TAG_READ_TEXT_ANSWER);
        assert_eq!(tr.u32().unwrap(), 0);
        let _body_len = tr.u32().unwrap();
        assert_eq!(tr.string().unwrap(), "clip");
        assert!(tr.done());

        let err_pkt = encode_error(ERR_NOT_GRANTED);
        let mut er = Reader::new(&err_pkt);
        assert_eq!(er.u8().unwrap(), 32);
        assert_eq!(er.u8().unwrap(), 1);
        assert_eq!(er.u16().unwrap(), TAG_READ_ERROR);
        assert_eq!(er.u32().unwrap(), 0);
        let _body_len = er.u32().unwrap();
        assert_eq!(er.u8().unwrap(), ERR_NOT_GRANTED);
        assert!(er.done());
    }

    #[test]
    fn decode_dib_round_trips_dibv5_and_decodes_24bit_padded_rows() {
        // 2x2 straight BGRA: opaque red, 50% green, clear, opaque blue.
        let straight_bgra = [
            0u8, 0, 255, 255, // top-left: red
            0, 200, 0, 128, // top-right: translucent green
            0, 0, 0, 0, // bottom-left: clear
            255, 0, 0, 255, // bottom-right: blue
        ];
        let dibv5 = build_dibv5(2, 2, &straight_bgra).expect("valid DIBV5");
        let decoded = decode_dib(&dibv5).expect("decode DIBV5");
        assert_eq!((decoded.width, decoded.height), (2, 2));
        assert_eq!(&decoded.bgra[0..4], &[0, 0, 255, 255]);
        assert_eq!(decoded.bgra[7], 128);
        assert!((decoded.bgra[5] as i16 - 100).abs() <= 1);
        assert_eq!(&decoded.bgra[8..12], &[0, 0, 0, 0]);
        assert_eq!(&decoded.bgra[12..16], &[255, 0, 0, 255]);

        // 3x2 24-bit bottom-up CF_DIB (each row = 9 bytes + 3 padding bytes = 12 bytes).
        let mut dib24 = vec![0u8; 40 + 24];
        dib24[0..4].copy_from_slice(&40u32.to_le_bytes());
        dib24[4..8].copy_from_slice(&3i32.to_le_bytes());
        dib24[8..12].copy_from_slice(&2i32.to_le_bytes());
        dib24[12..14].copy_from_slice(&1u16.to_le_bytes());
        dib24[14..16].copy_from_slice(&24u16.to_le_bytes());
        // Bottom row (src_y=0 -> dst_y=1): 3 blue pixels.
        dib24[40..49].copy_from_slice(&[255, 0, 0, 255, 0, 0, 255, 0, 0]);
        // Top row (src_y=1 -> dst_y=0): 3 red pixels.
        dib24[52..61].copy_from_slice(&[0, 0, 255, 0, 0, 255, 0, 0, 255]);
        let decoded24 = decode_dib(&dib24).expect("decode 24-bit DIB");
        assert_eq!((decoded24.width, decoded24.height), (3, 2));
        assert_eq!(&decoded24.bgra[0..4], &[0, 0, 255, 255]); // top row red
        assert_eq!(&decoded24.bgra[12..16], &[255, 0, 0, 255]); // bottom row blue

        // Reject truncated / invalid DIBs.
        assert_eq!(
            decode_dib(&dib24[..20]).err(),
            Some(ReadImageError::InvalidImage)
        );
        assert_eq!(
            decode_dib(&dib24[..50]).err(),
            Some(ReadImageError::InvalidImage)
        );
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

    #[test]
    fn write_html_validates_payload_limits_nul_bytes_and_wire_framing() {
        let mut req = Vec::new();
        push_str(&mut req, "<b>Hi</b>");
        push_str(&mut req, "Hi");
        let (html, text) = decode_write_html_request(&req).unwrap();
        assert_eq!((html, text), ("<b>Hi</b>", "Hi"));
        assert!(validate_write_html(html, text).is_ok());
        assert!(decode_write_html_request(&[0, 0]).is_err());

        // Exact 8 MiB combined UTF-8 succeeds; one extra byte returns TooLarge.
        let half = MAX_WRITE_HTML_BYTES / 2;
        let max_html = "a".repeat(half);
        let max_text = "b".repeat(MAX_WRITE_HTML_BYTES - half);
        assert!(validate_write_html(&max_html, &max_text).is_ok());

        let over_text = "b".repeat(MAX_WRITE_HTML_BYTES - half + 1);
        assert_eq!(
            validate_write_html(&max_html, &over_text),
            Err(HTML_ERR_TOO_LARGE)
        );

        // Interior NUL in either field refuses cleanly.
        assert_eq!(
            validate_write_html("<b>\0</b>", "ok"),
            Err(HTML_ERR_REFUSED)
        );
        assert_eq!(
            validate_write_html("<b>ok</b>", "a\0b"),
            Err(HTML_ERR_REFUSED)
        );
        assert_eq!(encode_utf8_nul("abc"), b"abc\0");
        assert_eq!(
            encode_write_html_ok(),
            service_answer(true, TAG_WRITE_HTML_OK, 0, &[])
        );
        assert_eq!(
            encode_write_html_err(HTML_ERR_TOO_LARGE),
            service_answer(true, TAG_WRITE_HTML_ERR, 0, &[HTML_ERR_TOO_LARGE])
        );
    }
}
