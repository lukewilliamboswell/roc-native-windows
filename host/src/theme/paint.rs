//! Top-level window erase (`WM_ERASEBKGND`).

use super::props::*;
use super::*;

/// Fill a top-level window's client area with its ground or palette background.
pub(crate) fn erase(hwnd: HWND, dc: HDC) -> bool {
    // SAFETY: WindowFromDC only inspects the DC.
    let source = unsafe { WindowFromDC(dc) };
    if (source == hwnd || source.is_null()) && super::ground::paint(hwnd, dc) {
        return true;
    }
    let Some(colors) = colors(hwnd).filter(|colors| !colors.brush.is_null()) else {
        return false;
    };
    let mut rect = RECT::default();
    // SAFETY: The DC is supplied with WM_ERASEBKGND for this window.
    unsafe {
        GetClientRect(hwnd, &mut rect);
        FillRect(dc, &rect, colors.brush);
    }
    true
}
