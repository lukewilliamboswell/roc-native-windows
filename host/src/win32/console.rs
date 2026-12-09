//! Let a GUI app's stderr reach the terminal that launched it.
//!
//! Apps link as Windows GUI programs, so they start without a console.
//! Launched from a terminal (directly, or by `windows.roc dev`), they
//! inherit the terminal's console handles, but a process that is not
//! attached to that console cannot write to them, so everything the host
//! prints to stderr (the observatory's path and summary, the budget
//! sentry, `dbg`) is lost. Attaching to the parent's console fixes that.
//!
//! Only a stderr that is a console, or missing, is replaced: a pipe or
//! file the parent chose (the spec runner, the bench, a redirect) is left
//! alone, and stdout is never touched because the spec runner reads it.

use windows_sys::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE, INVALID_HANDLE_VALUE};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_TYPE_CHAR, FILE_TYPE_UNKNOWN, GetFileType,
    OPEN_EXISTING,
};
use windows_sys::Win32::System::Console::{
    ATTACH_PARENT_PROCESS, AttachConsole, GetConsoleWindow, GetStdHandle, STD_ERROR_HANDLE,
    SetConsoleCtrlHandler, SetStdHandle,
};
use windows_sys::w;

/// Attach to the parent process's console when stderr cannot otherwise
/// reach it. Safe to call more than once; only the first call acts.
pub(crate) fn reach_parent_console() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        // SAFETY: These calls take no pointers except the constant device
        // name, and every returned handle is checked before use.
        unsafe {
            if !GetConsoleWindow().is_null() {
                return; // Already attached: stderr works as it is.
            }
            let stderr = GetStdHandle(STD_ERROR_HANDLE);
            let replaceable = stderr.is_null()
                || stderr == INVALID_HANDLE_VALUE
                || matches!(GetFileType(stderr), FILE_TYPE_CHAR | FILE_TYPE_UNKNOWN);
            if !replaceable || AttachConsole(ATTACH_PARENT_PROCESS) == 0 {
                return; // Redirected, or launched without a console.
            }
            // Ctrl+C in the terminal stops the launcher, as it did before
            // the app was attached; it must not end the app mid-write.
            SetConsoleCtrlHandler(None, 1);
            let console = CreateFileW(
                w!("CONOUT$"),
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                std::ptr::null(),
                OPEN_EXISTING,
                0,
                std::ptr::null_mut(),
            );
            if console != INVALID_HANDLE_VALUE {
                // std's stderr reads the standard handle on every write.
                SetStdHandle(STD_ERROR_HANDLE, console);
            }
        }
    });
}
