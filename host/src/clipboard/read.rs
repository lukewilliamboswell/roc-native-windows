use std::sync::Arc;
use std::time::Duration;

use windows_sys::Win32::Foundation::{CloseHandle, HWND};
use windows_sys::Win32::System::DataExchange::{
    AddClipboardFormatListener, CloseClipboard, EnumClipboardFormats, GetClipboardData,
    GetClipboardFormatNameW, GetClipboardOwner, GetClipboardSequenceNumber,
    IsClipboardFormatAvailable, OpenClipboard, RegisterClipboardFormatW,
    RemoveClipboardFormatListener,
};
use windows_sys::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
use windows_sys::Win32::System::Ole::{CF_DIB, CF_DIBV5, CF_UNICODETEXT};
use windows_sys::Win32::System::Threading::{
    OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, QueryFullProcessImageNameW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowThreadProcessId;
use windows_sys::core::w;

use super::{
    ClipboardFormat, ClipboardSummary, ERR_EMPTY, ERR_INVALID_IMAGE, ERR_TOO_LARGE,
    ERR_UNAVAILABLE, MAX_READ_IMAGE_BYTES, MAX_READ_TEXT_BYTES, ReadImageError, classify_format,
    decode_dib, extract_exe_basename, is_excluded_by_formats, wrap_dib_as_bmp,
};

const LIMIT_BYTES: usize = 65_536;
const OPEN_CLIPBOARD_ATTEMPTS: usize = 3;
const OPEN_CLIPBOARD_RETRY_MS: u64 = 10;

pub(crate) enum ClipboardText {
    Text(String),
    Oversized,
    Unavailable,
}

impl ClipboardText {
    pub(crate) fn from_text(text: &str) -> Self {
        if text.encode_utf16().count() >= LIMIT_BYTES / 2 {
            Self::Oversized
        } else if text.contains('\0') {
            Self::Unavailable
        } else {
            Self::Text(text.into())
        }
    }
}

pub(crate) fn read(hwnd: HWND) -> ClipboardText {
    // SAFETY: The owner HWND is on this UI thread. Closing the clipboard
    // and releasing the allocation happen before this method returns.
    unsafe {
        if OpenClipboard(hwnd) == 0 {
            return ClipboardText::Unavailable;
        }
        let clipboard = Clipboard;
        let memory = GetClipboardData(u32::from(CF_UNICODETEXT));
        if memory.is_null() {
            return ClipboardText::Unavailable;
        }
        let bytes = GlobalSize(memory);
        if bytes > LIMIT_BYTES {
            return ClipboardText::Oversized;
        }
        if bytes < 2 || !bytes.is_multiple_of(2) {
            return ClipboardText::Unavailable;
        }
        let buffer = GlobalLock(memory).cast::<u16>();
        if buffer.is_null() {
            return ClipboardText::Unavailable;
        }
        let text = std::slice::from_raw_parts(buffer, bytes / 2);
        let owned = text
            .iter()
            .position(|&value| value == 0)
            .and_then(|end| String::from_utf16(&text[..end]).ok());
        GlobalUnlock(memory);
        drop(clipboard);
        owned.map_or(ClipboardText::Unavailable, ClipboardText::Text)
    }
}

/// Register `hwnd` to receive `WM_CLIPBOARDUPDATE`.
pub(crate) fn add_listener(hwnd: HWND) -> bool {
    // SAFETY: `hwnd` is the live message-only pump window owned by this UI thread.
    unsafe { AddClipboardFormatListener(hwnd) != 0 }
}

/// Unregister `hwnd` from receiving `WM_CLIPBOARDUPDATE`.
pub(crate) fn remove_listener(hwnd: HWND) -> bool {
    // SAFETY: `hwnd` is the pump window previously registered on this UI thread.
    unsafe { RemoveClipboardFormatListener(hwnd) != 0 }
}

/// Open the clipboard with brief retry to ride out transient contention right
/// after `WM_CLIPBOARDUPDATE` or when another application holds the lock.
pub(super) fn open_clipboard_with_retry(hwnd: HWND) -> Option<Clipboard> {
    for attempt in 0..OPEN_CLIPBOARD_ATTEMPTS {
        // SAFETY: Called on the UI thread with the app's own HWND.
        if unsafe { OpenClipboard(hwnd) != 0 } {
            return Some(Clipboard);
        }
        if attempt + 1 < OPEN_CLIPBOARD_ATTEMPTS {
            std::thread::sleep(Duration::from_millis(OPEN_CLIPBOARD_RETRY_MS));
        }
    }
    None
}

/// Resolve the clipboard owner window's executable basename, if accessible.
fn clipboard_owner_exe_name() -> Option<String> {
    // SAFETY: Queries the current clipboard owner HWND, its PID, and its
    // limited-information image path; every opened process handle is closed.
    unsafe {
        let owner = GetClipboardOwner();
        if owner.is_null() {
            return None;
        }
        let mut pid: u32 = 0;
        GetWindowThreadProcessId(owner, &mut pid);
        if pid == 0 {
            return None;
        }
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return None;
        }
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(process, 0, buf.as_mut_ptr(), &mut len) != 0;
        CloseHandle(process);
        if !ok || len == 0 {
            return None;
        }
        let full_path = String::from_utf16_lossy(&buf[..len as usize]);
        extract_exe_basename(&full_path)
    }
}

/// Check Windows privacy exclusion formats while the clipboard is open.
/// Returns `true` when content must NOT be observed or recorded.
///
/// SAFETY: Caller must hold an open `Clipboard` lock on this UI thread.
unsafe fn is_clipboard_excluded() -> bool {
    // SAFETY: Registered format names are static NUL-terminated UTF-16 strings;
    // the clipboard is open on this UI thread.
    unsafe {
        let exclude_fmt =
            RegisterClipboardFormatW(w!("ExcludeClipboardContentFromMonitorProcessing"));
        let has_monitor_exclude = exclude_fmt != 0 && IsClipboardFormatAvailable(exclude_fmt) != 0;

        let history_fmt = RegisterClipboardFormatW(w!("CanIncludeInClipboardHistory"));
        let can_include_history = if history_fmt != 0
            && IsClipboardFormatAvailable(history_fmt) != 0
        {
            let mem = GetClipboardData(history_fmt);
            if mem.is_null() {
                // Fail closed if the format is advertised but unreadable.
                Some(0)
            } else {
                let size = GlobalSize(mem);
                if size < 4 {
                    Some(0)
                } else {
                    let ptr = GlobalLock(mem).cast::<u8>();
                    let value = if ptr.is_null() {
                        0
                    } else {
                        let bytes = std::slice::from_raw_parts(ptr, 4);
                        let dword = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
                        GlobalUnlock(mem);
                        dword
                    };
                    Some(value)
                }
            }
        } else {
            None
        };

        is_excluded_by_formats(has_monitor_exclude, can_include_history)
    }
}

/// Snapshot the current clipboard summary on `WM_CLIPBOARDUPDATE`.
/// Returns `None` if the clipboard cannot be opened or if privacy exclusion
/// formats mark the content excluded (password managers, etc.).
pub(crate) fn snapshot_summary(hwnd: HWND) -> Option<ClipboardSummary> {
    // SAFETY: `GetClipboardSequenceNumber` is thread-safe and requires no open clipboard.
    let sequence = unsafe { GetClipboardSequenceNumber() };
    let owner_app = clipboard_owner_exe_name();
    let _clipboard = open_clipboard_with_retry(hwnd)?;
    // SAFETY: `_clipboard` holds the clipboard open on this UI thread.
    unsafe {
        if is_clipboard_excluded() {
            return None;
        }
        let mut formats: Vec<ClipboardFormat> = Vec::new();
        let mut fmt = 0u32;
        let mut name_buf = [0u16; 256];
        for _ in 0..128 {
            fmt = EnumClipboardFormats(fmt);
            if fmt == 0 {
                break;
            }
            let registered_name = if fmt >= 0xC000 {
                let len =
                    GetClipboardFormatNameW(fmt, name_buf.as_mut_ptr(), name_buf.len() as i32);
                if len > 0 {
                    Some(String::from_utf16_lossy(&name_buf[..len as usize]))
                } else {
                    None
                }
            } else {
                None
            };
            if let Some(classified) = classify_format(fmt, registered_name.as_deref())
                && !formats.contains(&classified)
            {
                formats.push(classified);
                if formats.len() >= 64 {
                    break;
                }
            }
        }
        Some(ClipboardSummary {
            sequence,
            formats,
            owner_app,
        })
    }
}

/// Read UTF-8 text from the clipboard, bounded to 1 MiB UTF-8, with brief
/// `OpenClipboard` retry.
pub(crate) fn read_text_bounded(hwnd: HWND) -> Result<String, u8> {
    let _clipboard = open_clipboard_with_retry(hwnd).ok_or(ERR_UNAVAILABLE)?;
    // SAFETY: `_clipboard` holds the clipboard open on this UI thread.
    unsafe {
        if IsClipboardFormatAvailable(u32::from(CF_UNICODETEXT)) == 0 {
            return Err(ERR_EMPTY);
        }
        let memory = GetClipboardData(u32::from(CF_UNICODETEXT));
        if memory.is_null() {
            return Err(ERR_EMPTY);
        }
        let bytes = GlobalSize(memory);
        if bytes < 2 {
            return Err(ERR_EMPTY);
        }
        let buffer = GlobalLock(memory).cast::<u16>();
        if buffer.is_null() {
            return Err(ERR_UNAVAILABLE);
        }
        let total_units = bytes / 2;
        // A 1 MiB UTF-8 string has at most 1 MiB UTF-16 code units (ASCII).
        let inspect_units = total_units.min(MAX_READ_TEXT_BYTES + 1);
        let slice = std::slice::from_raw_parts(buffer, inspect_units);
        let result = super::decode_utf16_bounded(slice, total_units);
        GlobalUnlock(memory);
        result
    }
}

/// Read a clipboard image (`"PNG"`, `CF_DIBV5`, or `CF_DIB`) into a bounded
/// premultiplied BGRA `Pixels` buffer (max 32 MiB encoded / 8 MP decoded).
pub(crate) fn read_image_bounded(hwnd: HWND) -> Result<Arc<crate::raster::Pixels>, u8> {
    enum RawClipboardImage {
        Png(Vec<u8>),
        Dib(Vec<u8>),
    }

    let raw = {
        let _clipboard = open_clipboard_with_retry(hwnd).ok_or(ERR_UNAVAILABLE)?;
        // SAFETY: `_clipboard` holds the clipboard open on this UI thread.
        unsafe {
            let png_fmt = RegisterClipboardFormatW(w!("PNG"));
            let read_hglobal = |fmt: u32| -> Result<Vec<u8>, u8> {
                let mem = GetClipboardData(fmt);
                if mem.is_null() {
                    return Err(ERR_EMPTY);
                }
                let size = GlobalSize(mem);
                if size == 0 {
                    return Err(ERR_INVALID_IMAGE);
                }
                if size > MAX_READ_IMAGE_BYTES {
                    return Err(ERR_TOO_LARGE);
                }
                let ptr = GlobalLock(mem).cast::<u8>();
                if ptr.is_null() {
                    return Err(ERR_UNAVAILABLE);
                }
                let out = std::slice::from_raw_parts(ptr, size).to_vec();
                GlobalUnlock(mem);
                Ok(out)
            };

            if png_fmt != 0 && IsClipboardFormatAvailable(png_fmt) != 0 {
                RawClipboardImage::Png(read_hglobal(png_fmt)?)
            } else if IsClipboardFormatAvailable(u32::from(CF_DIBV5)) != 0 {
                RawClipboardImage::Dib(read_hglobal(u32::from(CF_DIBV5))?)
            } else if IsClipboardFormatAvailable(u32::from(CF_DIB)) != 0 {
                RawClipboardImage::Dib(read_hglobal(u32::from(CF_DIB))?)
            } else {
                return Err(ERR_EMPTY);
            }
        }
    };

    match raw {
        RawClipboardImage::Png(bytes) => decode_encoded_image(&bytes),
        RawClipboardImage::Dib(bytes) => match decode_dib(&bytes) {
            Ok(pixels) => Ok(Arc::new(pixels)),
            Err(ReadImageError::TooLarge) => Err(ERR_TOO_LARGE),
            Err(ReadImageError::InvalidImage) => Err(ERR_INVALID_IMAGE),
            Err(ReadImageError::UnsupportedDib) => {
                let bmp = wrap_dib_as_bmp(&bytes).ok_or(ERR_INVALID_IMAGE)?;
                decode_encoded_image(&bmp)
            }
        },
    }
}

fn decode_encoded_image(bytes: &[u8]) -> Result<Arc<crate::raster::Pixels>, u8> {
    if bytes.len() > MAX_READ_IMAGE_BYTES {
        return Err(ERR_TOO_LARGE);
    }
    crate::raster::decode_bytes(bytes).map_err(|error| {
        if error.contains("exceeds 32 MiB") || error.contains("dimensions exceed") {
            ERR_TOO_LARGE
        } else {
            ERR_INVALID_IMAGE
        }
    })
}

pub(super) struct Clipboard;

impl Drop for Clipboard {
    fn drop(&mut self) {
        // SAFETY: A successful OpenClipboard created this UI-thread guard.
        unsafe { CloseClipboard() };
    }
}
