//! Windows system `icu.dll` word-boundary breaker implementing
//! `host_scene::WordBreaker` with zero binary bloat (`parley/complex-scripts`
//! stays OFF) and graceful fallback to `host_scene::DefaultWordBreaker`.

use std::ffi::{c_char, c_void};
use std::ptr::null;
use std::sync::OnceLock;

use host_scene::{DefaultWordBreaker, WordBreaker, clamp_char_boundary, utf16_units_to_utf8_byte};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::core::w;

/// ICU `UBreakIteratorType::UBRK_WORD` (`unicode/ubrk.h`: CHARACTER=0, WORD=1, LINE=2).
const UBRK_WORD: i32 = 1;
/// ICU sentinel returned when no further boundary exists.
const UBRK_DONE: i32 = -1;

type UbrkOpenFn = unsafe extern "C" fn(
    break_type: i32,
    locale: *const c_char,
    text: *const u16,
    text_length: i32,
    status: *mut i32,
) -> *mut c_void;
type UbrkCloseFn = unsafe extern "C" fn(bi: *mut c_void);
type UbrkPrecedingFn = unsafe extern "C" fn(bi: *mut c_void, offset: i32) -> i32;
type UbrkFollowingFn = unsafe extern "C" fn(bi: *mut c_void, offset: i32) -> i32;
type UbrkFirstFn = unsafe extern "C" fn(bi: *mut c_void) -> i32;
type UbrkNextFn = unsafe extern "C" fn(bi: *mut c_void) -> i32;

struct IcuApi {
    ubrk_open: UbrkOpenFn,
    ubrk_close: UbrkCloseFn,
    ubrk_preceding: UbrkPrecedingFn,
    ubrk_following: UbrkFollowingFn,
    ubrk_first: UbrkFirstFn,
    ubrk_next: UbrkNextFn,
}

// SAFETY: Resolved function pointers inside system `icu.dll` stay valid for the
// lifetime of the process (we deliberately never call `FreeLibrary`).
unsafe impl Send for IcuApi {}
// SAFETY: Function pointers are read-only and safe to invoke from any thread.
unsafe impl Sync for IcuApi {}

static ICU_API: OnceLock<Option<IcuApi>> = OnceLock::new();

fn load_icu_api() -> Option<&'static IcuApi> {
    ICU_API
        .get_or_init(|| {
            // SAFETY: `icu.dll` is a standard Windows 10 1903+ / Windows 11 system DLL.
            // We intentionally keep the module loaded for process lifetime so resolved
            // function pointers never dangle.
            unsafe {
                let module = LoadLibraryW(w!("icu.dll"));
                if module.is_null() {
                    return None;
                }
                let open = GetProcAddress(module, c"ubrk_open".as_ptr().cast())?;
                let close = GetProcAddress(module, c"ubrk_close".as_ptr().cast())?;
                let preceding = GetProcAddress(module, c"ubrk_preceding".as_ptr().cast())?;
                let following = GetProcAddress(module, c"ubrk_following".as_ptr().cast())?;
                let first = GetProcAddress(module, c"ubrk_first".as_ptr().cast())?;
                let next = GetProcAddress(module, c"ubrk_next".as_ptr().cast())?;
                Some(IcuApi {
                    ubrk_open: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkOpenFn,
                    >(open),
                    ubrk_close: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkCloseFn,
                    >(close),
                    ubrk_preceding: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkPrecedingFn,
                    >(preceding),
                    ubrk_following: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkFollowingFn,
                    >(following),
                    ubrk_first: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkFirstFn,
                    >(first),
                    ubrk_next: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        UbrkNextFn,
                    >(next),
                })
            }
        })
        .as_ref()
}

/// RAII wrapper around an ICU `UBreakIterator*`.
struct BreakIterator<'a> {
    api: &'static IcuApi,
    raw: *mut c_void,
    _text: &'a [u16],
}

impl<'a> BreakIterator<'a> {
    fn open_word(api: &'static IcuApi, utf16: &'a [u16]) -> Option<Self> {
        let len = i32::try_from(utf16.len()).ok()?;
        let mut status: i32 = 0;
        // SAFETY: `utf16` stays alive for the lifetime `'a` of this iterator;
        // passing a null locale uses the OS default ICU locale.
        let raw = unsafe { (api.ubrk_open)(UBRK_WORD, null(), utf16.as_ptr(), len, &mut status) };
        if raw.is_null() || status > 0 {
            if !raw.is_null() {
                // SAFETY: `raw` was returned by `ubrk_open`.
                unsafe { (api.ubrk_close)(raw) };
            }
            return None;
        }
        Some(Self {
            api,
            raw,
            _text: utf16,
        })
    }

    fn preceding(&self, offset: i32) -> i32 {
        // SAFETY: `self.raw` is a live ICU break iterator bound to `self._text`.
        unsafe { (self.api.ubrk_preceding)(self.raw, offset) }
    }

    fn following(&self, offset: i32) -> i32 {
        // SAFETY: `self.raw` is a live ICU break iterator bound to `self._text`.
        unsafe { (self.api.ubrk_following)(self.raw, offset) }
    }

    fn first(&self) -> i32 {
        // SAFETY: `self.raw` is a live ICU break iterator bound to `self._text`.
        unsafe { (self.api.ubrk_first)(self.raw) }
    }

    fn next(&self) -> i32 {
        // SAFETY: `self.raw` is a live ICU break iterator bound to `self._text`.
        unsafe { (self.api.ubrk_next)(self.raw) }
    }
}

impl Drop for BreakIterator<'_> {
    fn drop(&mut self) {
        // SAFETY: `self.raw` was created by `ubrk_open` and has not been closed yet.
        unsafe { (self.api.ubrk_close)(self.raw) };
    }
}

/// Windows system `icu.dll` word-boundary breaker with automatic fallback to
/// `host_scene::DefaultWordBreaker`.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct IcuWordBreaker;

impl IcuWordBreaker {
    /// Construct a new `IcuWordBreaker` (probing `icu.dll` lazily on first use).
    pub(crate) const fn new() -> Self {
        Self
    }

    /// Returns `true` if Windows's system `icu.dll` loaded and resolved all
    /// `ubrk_*` entry points cleanly.
    #[cfg(test)]
    pub(crate) fn is_icu_loaded() -> bool {
        load_icu_api().is_some()
    }
}

fn utf8_byte_to_utf16_unit(text: &str, byte_index: usize) -> usize {
    let clamped = clamp_char_boundary(text, byte_index);
    text[..clamped].encode_utf16().count()
}

impl WordBreaker for IcuWordBreaker {
    fn prev_word_boundary(&self, text: &str, byte_index: usize) -> usize {
        let clamped = clamp_char_boundary(text, byte_index);
        if clamped == 0 {
            return 0;
        }
        let Some(api) = load_icu_api() else {
            return DefaultWordBreaker.prev_word_boundary(text, clamped);
        };
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let Some(iter) = BreakIterator::open_word(api, &utf16) else {
            return DefaultWordBreaker.prev_word_boundary(text, clamped);
        };
        let mut cur_u16 = match i32::try_from(utf8_byte_to_utf16_unit(text, clamped)) {
            Ok(v) => v,
            Err(_) => return DefaultWordBreaker.prev_word_boundary(text, clamped),
        };
        let mut cur_byte = clamped;

        loop {
            let prev_u16 = iter.preceding(cur_u16);
            if prev_u16 == UBRK_DONE || prev_u16 <= 0 {
                return 0;
            }
            let prev_byte = utf16_units_to_utf8_byte(text, prev_u16 as usize);
            if prev_byte >= cur_byte {
                return 0;
            }
            // Skip pure-whitespace gaps so Ctrl+Left jumps to the start of the
            // preceding word (matching standard Windows text-editing behavior).
            if text[prev_byte..cur_byte].chars().all(char::is_whitespace) {
                cur_u16 = prev_u16;
                cur_byte = prev_byte;
                continue;
            }
            return prev_byte;
        }
    }

    fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize {
        let clamped = clamp_char_boundary(text, byte_index);
        if clamped >= text.len() {
            return text.len();
        }
        let Some(api) = load_icu_api() else {
            return DefaultWordBreaker.next_word_boundary(text, clamped);
        };
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let Some(iter) = BreakIterator::open_word(api, &utf16) else {
            return DefaultWordBreaker.next_word_boundary(text, clamped);
        };
        let mut cur_u16 = match i32::try_from(utf8_byte_to_utf16_unit(text, clamped)) {
            Ok(v) => v,
            Err(_) => return DefaultWordBreaker.next_word_boundary(text, clamped),
        };
        let mut cur_byte = clamped;

        loop {
            let next_u16 = iter.following(cur_u16);
            if next_u16 == UBRK_DONE {
                return text.len();
            }
            let next_byte = utf16_units_to_utf8_byte(text, next_u16 as usize);
            if next_byte <= cur_byte {
                return text.len();
            }
            // Skip leading whitespace runs so Ctrl+Right lands at the end of the
            // next word (matching `DefaultWordBreaker` and Windows editors).
            if text[cur_byte..next_byte].chars().all(char::is_whitespace) {
                if next_byte >= text.len() {
                    return text.len();
                }
                cur_u16 = next_u16;
                cur_byte = next_byte;
                continue;
            }
            return next_byte;
        }
    }

    fn word_starts(&self, text: &str) -> Vec<usize> {
        if text.is_empty() {
            return Vec::new();
        }
        let Some(api) = load_icu_api() else {
            return DefaultWordBreaker.word_starts(text);
        };
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let Some(iter) = BreakIterator::open_word(api, &utf16) else {
            return DefaultWordBreaker.word_starts(text);
        };
        let mut starts = Vec::new();
        let mut start_u16 = iter.first();
        while start_u16 != UBRK_DONE {
            let end_u16 = iter.next();
            if end_u16 == UBRK_DONE {
                break;
            }
            if end_u16 > start_u16 {
                let b0 = utf16_units_to_utf8_byte(text, start_u16 as usize);
                let b1 = utf16_units_to_utf8_byte(text, end_u16 as usize);
                if b1 > b0
                    && let Some((rel, _)) = text[b0..b1]
                        .char_indices()
                        .find(|(_, c)| !c.is_whitespace())
                {
                    starts.push(b0 + rel);
                }
            }
            start_u16 = end_u16;
        }
        starts
    }
}
