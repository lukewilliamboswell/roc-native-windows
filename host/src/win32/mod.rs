//! Leaf Win32 primitives shared across UI, controls, effects, and accessibility.
//!
//! This module sits at the bottom of the native dependency graph (depending only
//! on `crate::native`, `crate::work`, and Windows bindings) to prevent upward
//! cycles into `view` or `window`.

pub(crate) mod com;
pub(crate) mod console;
pub(crate) mod crypto;
pub(crate) mod gdi;
pub(crate) mod locale;
pub(crate) mod resources;

use crate::Result;
use crate::native;
use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::HashSet;
use std::ffi::OsString;
use std::os::windows::ffi::OsStringExt;
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicU8, AtomicUsize, Ordering};
use windows_sys::Win32::Foundation::{HWND, POINT};
use windows_sys::Win32::Graphics::Gdi::{HDC, HFONT};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Shell::{DragFinish, DragQueryFileW, DragQueryPoint, HDROP};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, GetWindowTextLengthW, GetWindowTextW, PostMessageW, WM_APP, WS_CHILD,
    WS_CLIPSIBLINGS, WS_EX_LAYERED,
};
use windows_sys::core::{PCWSTR, w};

/// Posted to the pump window by background threads after queueing UI work.
pub(crate) const WAKE_PUMP: u32 = WM_APP + 7;
/// Posted by a multiline edit subclass after focus loss or IME composition end.
pub(crate) const APPLY_PENDING_EDIT: u32 = WM_APP + 3;
/// Posted by a `Ui.split_pane` splitter bar when the user drags or nudges it.
pub(crate) const SPLIT_PANE_CHANGED: u32 = WM_APP + 9;
/// Posted to the pump window by the UI engine thread when a turn completes.
pub(crate) const TURN_COMPLETE: u32 = WM_APP + 11;

static PUMP_WINDOW: AtomicUsize = AtomicUsize::new(0);

/// Register the active pump window HWND so background threads can wake it.
pub(crate) fn set_pump_window(hwnd: HWND) {
    PUMP_WINDOW.store(hwnd as usize, Ordering::Release);
}

/// Clear the registered pump window HWND on teardown.
pub(crate) fn clear_pump_window() {
    PUMP_WINDOW.store(0, Ordering::Release);
}

/// Rearm the UI pump from any thread after queueing work it must poll.
pub(crate) fn wake_pump() {
    let pump = PUMP_WINDOW.load(Ordering::Acquire);
    if pump != 0 {
        // SAFETY: PostMessageW accepts a stale HWND and returns an error.
        unsafe { PostMessageW(pump as HWND, WAKE_PUMP, 0, 0) };
    }
}

pub(crate) fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16()
        .map(|word| if word == 0 { 0xfffd } else { word })
        .chain([0])
        .collect()
}

/// Escape `&` as `&&` so Win32 `BUTTON`-class controls display literal `&`
/// characters instead of consuming them as mnemonic prefixes.
pub(crate) fn escape_mnemonic(text: &str) -> Cow<'_, str> {
    if text.contains('&') {
        Cow::Owned(text.replace('&', "&&"))
    } else {
        Cow::Borrowed(text)
    }
}

pub(crate) fn set_text(hwnd: HWND, text: &str) {
    native::set_text(hwnd, &wide(text));
}

pub(crate) fn window_text(hwnd: HWND) -> String {
    // SAFETY: The child is on this thread. The count includes space for
    // Win32 to terminate the string.
    unsafe {
        let cap = GetWindowTextLengthW(hwnd) + 1;
        let mut buffer = vec![0_u16; cap as usize];
        let len = GetWindowTextW(hwnd, buffer.as_mut_ptr(), cap);
        String::from_utf16_lossy(&buffer[..len as usize])
    }
}

pub(crate) fn text_width(dc: HDC, text: &str) -> i32 {
    let text = wide(text);
    native::text_extent(dc, &text[..text.len() - 1]).cx
}

/// Whether the process manifest enables `WS_EX_LAYERED` on `WS_CHILD` HWNDs:
/// 0 = unknown, 1 = unsupported (e.g. unit test binary without manifest), 2 = supported.
static LAYERED_CHILDREN: AtomicU8 = AtomicU8::new(0);

thread_local! {
    /// Top-level HWNDs with an active backdrop ground whose direct children
    /// should be created with `WS_EX_LAYERED` up front to avoid a post-create
    /// `SetWindowLongPtrW(GWL_EXSTYLE)` style flip.
    static LAYERED_PARENTS: RefCell<HashSet<usize>> = RefCell::new(HashSet::new());
    /// `(hwnd, parent)` pairs created with `WS_EX_LAYERED` up front and awaiting
    /// ingestion into `theme::ground`'s layer cache.
    static PENDING_LAYERED: RefCell<Vec<(usize, usize)>> = const { RefCell::new(Vec::new()) };
}

/// Record whether direct children created under `parent` should receive
/// `WS_EX_LAYERED` up front at `CreateWindowExW` time.
pub(crate) fn set_layered_parent(parent: HWND, layered: bool) {
    LAYERED_PARENTS.with_borrow_mut(|parents| {
        if layered {
            parents.insert(parent as usize);
        } else {
            parents.remove(&(parent as usize));
        }
    });
}

fn wants_layered_child(parent: HWND) -> bool {
    !parent.is_null()
        && LAYERED_CHILDREN.load(Ordering::Relaxed) != 1
        && LAYERED_PARENTS.with_borrow(|parents| parents.contains(&(parent as usize)))
}

/// Drain the `(hwnd, parent)` pairs created with `WS_EX_LAYERED` since the
/// last drain so `theme::ground` tracks them without extra Win32 style reads.
pub(crate) fn take_pending_layered() -> Vec<(usize, usize)> {
    PENDING_LAYERED.with_borrow_mut(std::mem::take)
}

/// Create a child HWND under `parent`, passing `WS_EX_LAYERED` directly in
/// `CreateWindowExW` when `parent` is a grounded top-level window and the
/// process manifest supports layered child windows.
pub(crate) fn create_child_window(
    parent: HWND,
    ex: u32,
    class: PCWSTR,
    style: u32,
) -> Result<HWND> {
    // SAFETY: `parent` is live on this thread and `class` is a valid terminated
    // window class string.
    unsafe {
        let instance = GetModuleHandleW(null());
        let mut created_layered = false;
        let hwnd = if ex & WS_EX_LAYERED == 0 && wants_layered_child(parent) {
            let layered = CreateWindowExW(
                ex | WS_EX_LAYERED,
                class,
                w!(""),
                style,
                0,
                0,
                0,
                0,
                parent,
                null_mut(),
                instance,
                null(),
            );
            if layered.is_null() {
                LAYERED_CHILDREN.store(1, Ordering::Relaxed);
                CreateWindowExW(
                    ex,
                    class,
                    w!(""),
                    style,
                    0,
                    0,
                    0,
                    0,
                    parent,
                    null_mut(),
                    instance,
                    null(),
                )
            } else {
                LAYERED_CHILDREN.store(2, Ordering::Relaxed);
                created_layered = true;
                layered
            }
        } else {
            CreateWindowExW(
                ex,
                class,
                w!(""),
                style,
                0,
                0,
                0,
                0,
                parent,
                null_mut(),
                instance,
                null(),
            )
        };
        if hwnd.is_null() {
            return Err(format!(
                "cannot create Windows control: {}",
                std::io::Error::last_os_error()
            ));
        }
        if created_layered {
            PENDING_LAYERED.with_borrow_mut(|pending| {
                pending.push((hwnd as usize, parent as usize));
            });
        }
        Ok(hwnd)
    }
}

pub(crate) fn child(parent: HWND, font: HFONT, ex: u32, class: PCWSTR, style: u32) -> Result<HWND> {
    let hwnd = create_child_window(parent, ex, class, WS_CHILD | WS_CLIPSIBLINGS | style)?;
    native::count_paints(hwnd);
    if !font.is_null() {
        native::set_font(hwnd, font, false);
    }
    Ok(hwnd)
}

pub(crate) fn last_error(operation: &str) -> String {
    format!("{operation}: {}", std::io::Error::last_os_error())
}

pub(crate) fn addr_of<T>(value: &mut T) -> isize {
    std::ptr::from_mut(value) as isize
}

/// Read the file paths carried by an `HDROP` without releasing the handle.
pub(crate) fn paths_from_hdrop(drop: HDROP) -> Vec<PathBuf> {
    let mut paths = Vec::new();
    // SAFETY: Caller supplies a live HDROP; each UTF-16 buffer includes room
    // for the nul terminator.
    unsafe {
        let count = DragQueryFileW(drop, u32::MAX, null_mut(), 0);
        for index in 0..count {
            let len = DragQueryFileW(drop, index, null_mut(), 0);
            let mut name = vec![0; len as usize + 1];
            let len = DragQueryFileW(drop, index, name.as_mut_ptr(), name.len() as u32);
            if len != 0 {
                paths.push(PathBuf::from(OsString::from_wide(&name[..len as usize])));
            }
        }
    }
    paths
}

pub(crate) fn paths_from_drop(drop: HDROP) -> (Option<POINT>, Vec<PathBuf>) {
    let mut point = POINT::default();
    let client;
    let paths;
    // SAFETY: The drop handle came from WM_DROPFILES and DragFinish consumes it.
    unsafe {
        client = DragQueryPoint(drop, &mut point) != 0;
        paths = paths_from_hdrop(drop);
        DragFinish(drop);
    }
    (client.then_some(point), paths)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escape_mnemonic_borrows_plain_text_and_doubles_ampersands() {
        assert!(matches!(escape_mnemonic("Save"), Cow::Borrowed("Save")));
        assert!(matches!(escape_mnemonic(""), Cow::Borrowed("")));
        assert_eq!(
            escape_mnemonic("Formats & Leading Zeroes"),
            Cow::<str>::Owned("Formats && Leading Zeroes".into())
        );
        assert_eq!(
            escape_mnemonic("A & B && C"),
            Cow::<str>::Owned("A && B &&&& C".into())
        );
    }
}
