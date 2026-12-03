//! Per-window lightweight native Win32 tooltip host (`TOOLTIPS_CLASSW`).

use crate::layout::scale;
use crate::theme::{self, ControlTheme};
use crate::win32::wide;
use std::collections::HashMap;
use std::mem::size_of;
use std::ptr::{null, null_mut};
use windows_sys::Win32::Foundation::{HWND, LPARAM};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Controls::{
    TOOLTIPS_CLASSW, TTF_IDISHWND, TTF_SUBCLASS, TTM_ADDTOOLW, TTM_DELTOOLW, TTM_SETMAXTIPWIDTH,
    TTM_UPDATETIPTEXTW, TTS_ALWAYSTIP, TTS_NOPREFIX, TTTOOLINFOW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CW_USEDEFAULT, CreateWindowExW, DestroyWindow, SendMessageW, WS_EX_TOPMOST, WS_POPUP,
};

/// Maximum tooltip line width in DIPs before wrapping.
const MAX_TIP_WIDTH_DIP: i32 = 320;

/// Lightweight per-window tooltip manager.
///
/// Creates its native `TOOLTIPS_CLASSW` window lazily on the first non-empty
/// tooltip, updates/deletes individual tools incrementally without redundant
/// Win32 messages, and destroys the tooltip HWND cleanly on drop.
pub(crate) struct TooltipHost {
    owner: HWND,
    tip: HWND,
    dark: bool,
    dpi: u32,
    tools: HashMap<usize, String>,
}

impl TooltipHost {
    pub(crate) fn new(owner: HWND, dark: bool, dpi: u32) -> Self {
        Self {
            owner,
            tip: null_mut(),
            dark,
            dpi,
            tools: HashMap::new(),
        }
    }

    /// Update theme and DPI scaling for the tooltip window when either changes.
    pub(crate) fn set_theme(&mut self, dark: bool, dpi: u32) {
        let dark_changed = self.dark != dark;
        let dpi_changed = self.dpi != dpi;
        self.dark = dark;
        self.dpi = dpi;
        if self.tip.is_null() {
            return;
        }
        if dark_changed {
            theme::control(self.tip, ControlTheme::Explorer, dark);
        }
        if dpi_changed {
            // SAFETY: `self.tip` is a live tooltip window owned by this thread.
            unsafe {
                SendMessageW(
                    self.tip,
                    TTM_SETMAXTIPWIDTH,
                    0,
                    scale(dpi, MAX_TIP_WIDTH_DIP) as LPARAM,
                );
            }
        }
    }

    /// Register, update, or remove a control's tooltip text.
    /// Empty text removes any existing tooltip for `control`.
    pub(crate) fn set(&mut self, control: HWND, text: &str) {
        if control.is_null() {
            return;
        }
        let key = control as usize;
        if text.is_empty() {
            self.remove(control);
            return;
        }
        if self.tools.get(&key).map(String::as_str) == Some(text) {
            return;
        }
        let Some(tip) = self.ensure_tip() else {
            return;
        };
        let mut wide_text = wide(text);
        let mut info = tool_info(self.owner, control, wide_text.as_mut_ptr());
        let existed = self.tools.contains_key(&key);
        // SAFETY: `tip` and `control` are live HWNDs on this thread, and
        // `wide_text` remains alive across the synchronous SendMessageW call.
        unsafe {
            if existed {
                SendMessageW(
                    tip,
                    TTM_UPDATETIPTEXTW,
                    0,
                    (&mut info as *mut TTTOOLINFOW) as LPARAM,
                );
            } else if SendMessageW(
                tip,
                TTM_ADDTOOLW,
                0,
                (&mut info as *mut TTTOOLINFOW) as LPARAM,
            ) == 0
            {
                // Fallback size for environments running Common Controls v5.
                info.cbSize =
                    (size_of::<TTTOOLINFOW>() - size_of::<*mut std::ffi::c_void>()) as u32;
                SendMessageW(
                    tip,
                    TTM_ADDTOOLW,
                    0,
                    (&mut info as *mut TTTOOLINFOW) as LPARAM,
                );
            }
        }
        self.tools.insert(key, text.to_owned());
    }

    /// Unregister `control` from the tooltip window if it was registered.
    pub(crate) fn remove(&mut self, control: HWND) {
        if control.is_null() {
            return;
        }
        let key = control as usize;
        if self.tools.remove(&key).is_none() || self.tip.is_null() {
            return;
        }
        let mut info = tool_info(self.owner, control, null_mut());
        // SAFETY: `self.tip` is live and `info` has valid size and tool ID.
        unsafe {
            SendMessageW(
                self.tip,
                TTM_DELTOOLW,
                0,
                (&mut info as *mut TTTOOLINFOW) as LPARAM,
            );
        }
    }

    /// Remove all registered tools and destroy the native tooltip window.
    pub(crate) fn clear(&mut self) {
        self.tools.clear();
        let tip = std::mem::replace(&mut self.tip, null_mut());
        if !tip.is_null() {
            // SAFETY: `tip` is owned exclusively by this `TooltipHost` on the UI thread.
            unsafe {
                theme::clear_props(tip);
                DestroyWindow(tip);
            }
        }
    }

    fn ensure_tip(&mut self) -> Option<HWND> {
        if !self.tip.is_null() {
            return Some(self.tip);
        }
        if self.owner.is_null() {
            return None;
        }
        // SAFETY: Creating a standard tooltip owned by `self.owner` on this UI thread.
        let tip = unsafe {
            CreateWindowExW(
                WS_EX_TOPMOST,
                TOOLTIPS_CLASSW,
                null(),
                WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                self.owner,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            )
        };
        if tip.is_null() {
            return None;
        }
        theme::control(tip, ControlTheme::Explorer, self.dark);
        // SAFETY: `tip` was just created on this thread.
        unsafe {
            SendMessageW(
                tip,
                TTM_SETMAXTIPWIDTH,
                0,
                scale(self.dpi, MAX_TIP_WIDTH_DIP) as LPARAM,
            );
        }
        self.tip = tip;
        Some(tip)
    }

    #[cfg(test)]
    pub(crate) fn handle(&self) -> Option<HWND> {
        (!self.tip.is_null()).then_some(self.tip)
    }

    #[cfg(test)]
    pub(crate) fn tool_count(&self) -> usize {
        self.tools.len()
    }

    #[cfg(test)]
    pub(crate) fn text_for(&self, control: HWND) -> Option<&str> {
        self.tools.get(&(control as usize)).map(String::as_str)
    }
}

impl Drop for TooltipHost {
    fn drop(&mut self) {
        self.clear();
    }
}

fn tool_info(owner: HWND, control: HWND, text: *mut u16) -> TTTOOLINFOW {
    TTTOOLINFOW {
        cbSize: size_of::<TTTOOLINFOW>() as u32,
        uFlags: TTF_IDISHWND | TTF_SUBCLASS,
        hwnd: owner,
        uId: control as usize,
        lpszText: text,
        ..TTTOOLINFOW::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::UI::Controls::TTM_GETTOOLCOUNT;
    use windows_sys::Win32::UI::WindowsAndMessaging::{BS_PUSHBUTTON, IsWindow, WS_VISIBLE};
    use windows_sys::core::w;

    #[test]
    fn tooltip_host_registers_updates_removes_and_cleans_up_without_leaks() {
        crate::window::register_test_class();
        let window = crate::window::create_window("tooltip-test").unwrap();
        let btn = crate::win32::child(
            window.0,
            null_mut(),
            0,
            w!("BUTTON"),
            WS_VISIBLE | BS_PUSHBUTTON as u32,
        )
        .unwrap();

        let mut host = TooltipHost::new(window.0, false, 96);
        assert!(host.handle().is_none());
        assert_eq!(host.tool_count(), 0);

        // Empty tooltip does not lazily create the tooltip window.
        host.set(btn, "");
        assert!(host.handle().is_none());

        // First non-empty tooltip creates the window and registers 1 tool.
        host.set(btn, "Save changes");
        let tip = host.handle().expect("tooltip HWND should be created");
        assert_eq!(host.tool_count(), 1);
        assert_eq!(host.text_for(btn), Some("Save changes"));
        // SAFETY: `tip` is a live tooltip window on this thread.
        assert_eq!(unsafe { SendMessageW(tip, TTM_GETTOOLCOUNT, 0, 0) }, 1);

        // Updating text keeps count at 1 and updates stored text.
        host.set(btn, "Save changes (Ctrl+S)");
        assert_eq!(host.tool_count(), 1);
        assert_eq!(host.text_for(btn), Some("Save changes (Ctrl+S)"));
        assert_eq!(unsafe { SendMessageW(tip, TTM_GETTOOLCOUNT, 0, 0) }, 1);

        // Switching dark mode and DPI preserves registered tool.
        host.set_theme(true, 144);
        assert_eq!(unsafe { SendMessageW(tip, TTM_GETTOOLCOUNT, 0, 0) }, 1);

        // Setting empty tooltip removes the tool.
        host.set(btn, "");
        assert_eq!(host.tool_count(), 0);
        assert_eq!(host.text_for(btn), None);
        assert_eq!(unsafe { SendMessageW(tip, TTM_GETTOOLCOUNT, 0, 0) }, 0);

        // Re-adding and dropping destroys the tooltip HWND cleanly.
        host.set(btn, "Re-added");
        assert_eq!(unsafe { SendMessageW(tip, TTM_GETTOOLCOUNT, 0, 0) }, 1);
        drop(host);
        // SAFETY: Querying IsWindow after DestroyWindow is documented safe.
        assert_eq!(unsafe { IsWindow(tip) }, 0);
    }
}
