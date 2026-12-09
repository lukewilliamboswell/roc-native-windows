//! Windows IMM32 bridge for `host_scene::Scene` (`prim-text-edit`).
//!
//! Routes `WM_IME_STARTCOMPOSITION`, `WM_IME_COMPOSITION` (`GCS_COMPSTR` +
//! `GCS_CURSORPOS`, `GCS_RESULTSTR`), and `WM_IME_ENDCOMPOSITION` into
//! `host_scene::Scene`, and positions Windows's IME composition/candidate
//! windows cleanly via `ImmSetCompositionWindow` (`CFS_POINT`) and
//! `ImmSetCandidateWindow` (`CFS_EXCLUDE`) using `host_scene`'s exact caret rect.

use std::ptr::null_mut;

use host_scene::{Scene, utf16_units_to_utf8_byte};
use windows_sys::Win32::Foundation::{HWND, LPARAM, POINT, RECT};
use windows_sys::Win32::UI::Input::Ime::{
    CANDIDATEFORM, CFS_EXCLUDE, CFS_POINT, COMPOSITIONFORM, GCS_COMPSTR, GCS_CURSORPOS,
    GCS_RESULTSTR, HIMC, ImmGetCompositionStringW, ImmGetContext, ImmReleaseContext,
    ImmSetCandidateWindow, ImmSetCompositionWindow,
};

use super::fonts;

/// RAII guard for a Win32 `HIMC` acquired via `ImmGetContext`.
struct ImcGuard {
    hwnd: HWND,
    himc: HIMC,
}

impl ImcGuard {
    fn acquire(hwnd: HWND) -> Option<Self> {
        if hwnd.is_null() {
            return None;
        }
        // SAFETY: `hwnd` is a live window on this UI thread.
        let himc = unsafe { ImmGetContext(hwnd) };
        if himc.is_null() {
            None
        } else {
            Some(Self { hwnd, himc })
        }
    }
}

impl Drop for ImcGuard {
    fn drop(&mut self) {
        // SAFETY: Balances the `ImmGetContext` acquired on this UI thread.
        unsafe {
            ImmReleaseContext(self.hwnd, self.himc);
        }
    }
}

/// Handle `WM_IME_STARTCOMPOSITION`.
///
/// Returns `true` if a `prim-text-edit` node is focused and handled the message
/// (suppressing `DefWindowProcW`'s floating default composition window).
pub(crate) fn on_start_composition(hwnd: HWND, scene: &mut Scene) -> bool {
    scene.ime_start_composition();
    if !scene.is_ime_composing() {
        return false;
    }
    update_ime_window_position(hwnd, scene);
    true
}

/// Handle `WM_IME_COMPOSITION`.
///
/// Processes `GCS_RESULTSTR` (commit) and `GCS_COMPSTR` + `GCS_CURSORPOS`
/// (inline preedit, routing empty strings to `clear_compose()`), and keeps
/// candidate window placement aligned to the updated caret rect.
///
/// Returns `(handled, loaded_extended_fonts)` where `handled` suppresses the
/// default floating IME composition window.
pub(crate) fn on_composition(
    hwnd: HWND,
    lparam: LPARAM,
    scene: &mut Scene,
    extended_fonts_loaded: &mut bool,
) -> bool {
    let flags = lparam as u32;
    let Some(imc) = ImcGuard::acquire(hwnd) else {
        return scene.is_ime_composing();
    };

    let mut handled = false;

    if flags & GCS_RESULTSTR != 0
        && let Some(result) = read_comp_string(imc.himc, GCS_RESULTSTR)
    {
        if !*extended_fonts_loaded && fonts::needs_extended_fonts(&result) {
            fonts::register_extended_fallback_fonts(scene);
            *extended_fonts_loaded = true;
        }
        scene.ime_commit(&result);
        handled = true;
    }

    if flags & GCS_COMPSTR != 0
        && let Some(preedit) = read_comp_string(imc.himc, GCS_COMPSTR)
    {
        if !*extended_fonts_loaded && fonts::needs_extended_fonts(&preedit) {
            fonts::register_extended_fallback_fonts(scene);
            *extended_fonts_loaded = true;
        }
        let cursor = if preedit.is_empty() {
            None
        } else if flags & GCS_CURSORPOS != 0 {
            // SAFETY: `GCS_CURSORPOS` returns the UTF-16 cursor offset directly.
            let raw = unsafe { ImmGetCompositionStringW(imc.himc, GCS_CURSORPOS, null_mut(), 0) };
            if raw >= 0 {
                let byte = utf16_units_to_utf8_byte(&preedit, raw as usize);
                Some((byte, byte))
            } else {
                Some((preedit.len(), preedit.len()))
            }
        } else {
            Some((preedit.len(), preedit.len()))
        };
        scene.ime_preedit(&preedit, cursor);
        handled = true;
    }

    drop(imc);
    if handled || scene.is_ime_composing() {
        update_ime_window_position(hwnd, scene);
    }
    handled
}

/// Handle `WM_IME_ENDCOMPOSITION`.
pub(crate) fn on_end_composition(scene: &mut Scene) -> bool {
    let was_composing = scene.is_ime_composing();
    scene.ime_end_composition();
    was_composing
}

/// Position the Windows IME composition window (`CFS_POINT`) and candidate list
/// exclusion area (`CFS_EXCLUDE`) at the active `prim-text-edit` caret rect.
pub(crate) fn update_ime_window_position(hwnd: HWND, scene: &mut Scene) {
    let Some((x0_dip, y0_dip, x1_dip, y1_dip)) = scene.ime_caret_rect_dip() else {
        return;
    };
    let Some(imc) = ImcGuard::acquire(hwnd) else {
        return;
    };
    let scale = scene.scale().max(0.25);
    let left = (x0_dip * scale).round() as i32;
    let top = (y0_dip * scale).round() as i32;
    let right = (x1_dip * scale).round().max((left + 2) as f32) as i32;
    let bottom = (y1_dip * scale).round().max((top + 16) as f32) as i32;

    let comp = COMPOSITIONFORM {
        dwStyle: CFS_POINT,
        ptCurrentPos: POINT { x: left, y: top },
        rcArea: RECT::default(),
    };
    let cand = CANDIDATEFORM {
        dwIndex: 0,
        dwStyle: CFS_EXCLUDE,
        ptCurrentPos: POINT { x: left, y: bottom },
        rcArea: RECT {
            left,
            top,
            right,
            bottom,
        },
    };
    // SAFETY: `imc.himc` is a live context for `hwnd`, and both structs are
    // properly initialized for the synchronous Win32 IMM32 calls.
    unsafe {
        ImmSetCompositionWindow(imc.himc, &comp);
        ImmSetCandidateWindow(imc.himc, &cand);
    }
}

fn read_comp_string(himc: HIMC, index: u32) -> Option<String> {
    // SAFETY: Querying byte length with a null buffer is documented IMM32 usage.
    let bytes = unsafe { ImmGetCompositionStringW(himc, index, null_mut(), 0) };
    if bytes < 0 {
        return None;
    }
    if bytes == 0 {
        return Some(String::new());
    }
    let units = (bytes as usize) / 2;
    let mut buf = vec![0u16; units];
    // SAFETY: `buf` holds `units * 2 == bytes` writable bytes.
    let written = unsafe {
        ImmGetCompositionStringW(himc, index, buf.as_mut_ptr().cast(), (units * 2) as u32)
    };
    if written < 0 {
        return None;
    }
    let written_units = ((written as usize) / 2).min(buf.len());
    Some(String::from_utf16_lossy(&buf[..written_units]))
}
