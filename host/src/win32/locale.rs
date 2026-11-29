//! Shared Windows locale queries via `GetLocaleInfoEx`.

use crate::Result;
use std::ptr::{null, null_mut};
use windows_sys::Win32::Globalization::GetLocaleInfoEx;

/// Read a user-default locale string property (`LCTYPE`).
pub(crate) fn locale_setting(kind: u32) -> Result<String> {
    // SAFETY: A null locale selects user preferences, including overrides.
    let len = unsafe { GetLocaleInfoEx(null(), kind, null_mut(), 0) };
    if len <= 0 {
        return Err("Windows regional setting unavailable".into());
    }
    let mut buffer = vec![0u16; len as usize];
    // SAFETY: Buffer has the exact length reported by the size query.
    let written = unsafe { GetLocaleInfoEx(null(), kind, buffer.as_mut_ptr(), len) };
    if written <= 0 {
        return Err("Windows regional setting unavailable".into());
    }
    let end = buffer[..written as usize]
        .iter()
        .position(|&word| word == 0)
        .unwrap_or(written as usize);
    String::from_utf16(&buffer[..end])
        .map_err(|_| "Windows regional setting unavailable".to_string())
}
