//! Native popup & dialog keyboard query helpers (`ComboLBox`, `WM_GETDLGCODE`).

use windows_sys::Win32::Foundation::{HANDLE, HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE;
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

const NATIVE_PROC: PCWSTR = w!("RocWindows.NativeDialogProc");

/// Send an unhandled message through the original Win32 dialog procedure, if installed.
pub(crate) unsafe fn dialog_default(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> Option<LRESULT> {
    // SAFETY: GetPropW only reads an installed native dialog proc property.
    unsafe {
        let previous = GetPropW(hwnd, NATIVE_PROC);
        if previous.is_null() {
            return None;
        }
        let native = std::mem::transmute::<HANDLE, WNDPROC>(previous);
        let result = CallWindowProcW(native, hwnd, message, wparam, lparam);
        if message == WM_NCDESTROY {
            RemovePropW(hwnd, NATIVE_PROC);
        }
        Some(result)
    }
}

/// Enter and Escape belong to an open native list.
pub(crate) fn has_open_popup(focus: HWND) -> bool {
    if focus.is_null() {
        return false;
    }
    // SAFETY: The focus belongs to this UI thread. The native class string
    // and the query are used only for the duration of each synchronous call.
    unsafe {
        let mut class = [0_u16; 32];
        let len = GetClassNameW(focus, class.as_mut_ptr(), class.len() as i32).max(0) as usize;
        let class = String::from_utf16_lossy(&class[..len]);
        class.eq_ignore_ascii_case("ComboLBox")
            || (class.eq_ignore_ascii_case("ComboBox")
                && SendMessageW(focus, CB_GETDROPPEDSTATE, 0, 0) != 0)
    }
}

pub(crate) fn takes_escape(focus: HWND, message: &MSG) -> bool {
    if focus.is_null() {
        return false;
    }
    // SAFETY: The focused control and the borrowed message remain live.
    unsafe {
        let mut class = [0_u16; 32];
        let len = GetClassNameW(focus, class.as_mut_ptr(), class.len() as i32).max(0) as usize;
        if String::from_utf16_lossy(&class[..len]).eq_ignore_ascii_case("Edit") {
            // A standard multiline EDIT advertises WANTALLKEYS outside IME
            // composition, but ordinary Escape may still dismiss the dialog.
            return false;
        }
        let flags = SendMessageW(
            focus,
            WM_GETDLGCODE,
            usize::from(VK_ESCAPE),
            std::ptr::from_ref(message) as LPARAM,
        ) as u32;
        flags & DLGC_WANTALLKEYS != 0
    }
}
