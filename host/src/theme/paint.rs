//! Top-level window erase (`WM_ERASEBKGND`) and flat Fluent status bar painting.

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

fn mix(from: COLORREF, toward: COLORREF, percent: u32) -> COLORREF {
    let from = from.to_le_bytes();
    let toward = toward.to_le_bytes();
    u32::from_le_bytes(std::array::from_fn(|index| {
        ((u32::from(from[index]) * (100 - percent) + u32::from(toward[index]) * percent) / 100)
            as u8
    }))
}

fn dpi(hwnd: HWND) -> u32 {
    // SAFETY: The HWND is live on this thread.
    unsafe { GetDpiForWindow(hwnd) }.max(96)
}

fn fill_rect(dc: HDC, rect: &RECT, color: COLORREF) {
    // SAFETY: The DC belongs to the current paint cycle; DC_BRUSH is a stock object.
    unsafe {
        let previous = SetDCBrushColor(dc, color);
        FillRect(dc, rect, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, previous);
    }
}

/// Attach flat Fluent painting to a native `StatusBar` child HWND.
pub(crate) fn attach_painter(hwnd: HWND) {
    // SAFETY: The callback is static and the HWND belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(painter), 0x7468, 0) };
}

unsafe extern "system" fn painter(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Windows invokes this on the UI thread with valid payloads.
    unsafe {
        if message == WM_NCDESTROY {
            clear_props(hwnd);
            RemoveWindowSubclass(hwnd, Some(painter), id);
        } else if matches!(message, WM_PAINT | WM_PRINTCLIENT | WM_ERASEBKGND)
            && let Some(colors) = colors(hwnd)
            && !colors.high_contrast
        {
            match message {
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let _paint = crate::work::paint(hwnd as usize);
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, |target| paint_status_bar(hwnd, target, colors));
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_status_bar(hwnd, wparam as HDC, colors);
                    return 0;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

/// Paint a clean flat Fluent status bar in both default light and dark modes:
/// flat background, 1px top hairline, subtle vertical pane dividers, and clean padding.
unsafe fn paint_status_bar(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC belongs to this status bar's paint or print cycle.
    unsafe {
        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colors.foreground);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        if !colors.brush.is_null() {
            FillRect(dc, &client, colors.brush);
        } else {
            fill_rect(dc, &client, colors.background);
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::scale(dpi, value);
        let top_line = mix(
            colors.background,
            colors.foreground,
            if colors.dark { 18 } else { 14 },
        );
        let divider_line = mix(
            colors.background,
            colors.foreground,
            if colors.dark { 18 } else { 16 },
        );
        let top = RECT {
            bottom: client.top + 1,
            ..client
        };
        fill_rect(dc, &top, top_line);
        let rtl = colors.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
        let parts = SendMessageW(hwnd, SB_GETPARTS, 0, 0).clamp(0, 255) as usize;
        let pad_lead = dip(8);
        let pad_trail = dip(6);
        let div_inset = dip(4);
        for index in 0..parts {
            let mut rect = RECT::default();
            if SendMessageW(hwnd, SB_GETRECT, index, (&mut rect as *mut RECT) as isize) == 0 {
                continue;
            }
            let len = SendMessageW(hwnd, SB_GETTEXTLENGTHW, index, 0) as u16 as usize;
            let mut text = vec![0u16; len + 1];
            SendMessageW(hwnd, SB_GETTEXTW, index, text.as_mut_ptr() as isize);
            if index > 0 {
                let divider = RECT {
                    left: rect.left - 1,
                    right: rect.left,
                    top: (rect.top + div_inset).min(rect.bottom),
                    bottom: (rect.bottom - div_inset).max(rect.top + div_inset),
                };
                fill_rect(dc, &divider, divider_line);
            }
            rect.left += pad_lead;
            rect.right = (rect.right - pad_trail).max(rect.left);
            let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            if rtl {
                format |= DT_RTLREADING | DT_RIGHT;
            }
            crate::native::draw_text(dc, text.as_ptr(), len as i32, &mut rect, format);
        }
        RestoreDC(dc, saved);
    }
}
