//! Window properties (`SetPropW`) storing per-HWND colors and DWM frame state.

use super::*;

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
pub(super) const CAPTION: PCWSTR = w!("RocWindows.Caption");
pub(super) const BORDER_CORNERS: PCWSTR = w!("RocWindows.BorderCorners");
const ALL_PROPS: [PCWSTR; 4] = [BRUSH, COLORS, CAPTION, BORDER_CORNERS];

/// Remove every window property installed by `theme` before HWND destruction.
pub(crate) fn clear_props(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    // SAFETY: RemovePropW tolerates absent properties on live HWNDs.
    unsafe {
        for prop in ALL_PROPS {
            RemovePropW(hwnd, prop);
        }
    }
}

const _: () = assert!(
    usize::BITS == 64,
    "theme colors pack into a 64-bit property"
);

/// Record the palette colors and erase brush for a top-level window or status bar.
pub(crate) fn set_colors(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    high_contrast: bool,
    rtl: bool,
) {
    set_colors_inner(
        hwnd,
        brush,
        background,
        foreground,
        dark,
        high_contrast,
        rtl,
        true,
    );
}

pub(super) fn set_colors_no_invalidate(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    high_contrast: bool,
    rtl: bool,
) {
    set_colors_inner(
        hwnd,
        brush,
        background,
        foreground,
        dark,
        high_contrast,
        rtl,
        false,
    );
}

#[allow(clippy::too_many_arguments)]
fn set_colors_inner(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    high_contrast: bool,
    rtl: bool,
    invalidate: bool,
) {
    let packed = (background as usize & 0xff_ffff)
        | ((foreground as usize & 0xff_ffff) << 24)
        | (usize::from(dark) << 48)
        | (1 << 49)
        | (usize::from(high_contrast) << 51)
        | (usize::from(rtl) << 52);
    // SAFETY: The HWND is live; the properties hold plain values, and the
    // surface keeps the brush alive while referenced.
    unsafe {
        let prev_brush = GetPropW(hwnd, BRUSH);
        let prev_colors = GetPropW(hwnd, COLORS);
        let brush_changed = !std::ptr::eq(prev_brush, brush);
        let colors_changed = prev_colors as usize != packed;
        if !brush_changed && !colors_changed {
            return;
        }
        let first = prev_colors.is_null();
        if brush_changed {
            crate::native::set_prop(hwnd, BRUSH, brush as _);
        }
        if colors_changed {
            crate::native::set_prop(hwnd, COLORS, packed as _);
        }
        if !first && invalidate {
            let top = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_CHILD == 0;
            crate::native::invalidate(hwnd, top);
        }
    }
}

#[derive(Clone, Copy)]
pub(super) struct Colors {
    pub(super) brush: HBRUSH,
    pub(super) background: COLORREF,
    pub(super) foreground: COLORREF,
    pub(super) dark: bool,
    pub(super) high_contrast: bool,
    pub(super) rtl: bool,
}

pub(super) fn colors(hwnd: HWND) -> Option<Colors> {
    if hwnd.is_null() {
        return None;
    }
    // SAFETY: GetPropW only reads values set by set_colors.
    let packed = unsafe { GetPropW(hwnd, COLORS) } as usize;
    if packed & (1 << 49) == 0 {
        return None;
    }
    Some(Colors {
        // SAFETY: As above.
        brush: unsafe { GetPropW(hwnd, BRUSH) } as HBRUSH,
        background: (packed & 0xff_ffff) as u32,
        foreground: ((packed >> 24) & 0xff_ffff) as u32,
        dark: packed & (1 << 48) != 0,
        high_contrast: packed & (1 << 51) != 0,
        rtl: packed & (1 << 52) != 0,
    })
}

/// Store two colors and a few flags in one window property, or remove it.
/// Returns whether the value changed.
pub(super) fn set_pair(
    hwnd: HWND,
    name: PCWSTR,
    pair: Option<(COLORREF, COLORREF)>,
    flags: usize,
) -> bool {
    let packed = pair.map_or(0, |(first, second)| {
        (first as usize & 0xff_ffff)
            | ((second as usize & 0xff_ffff) << 24)
            | ((flags & 0x7fff) << 48)
            | (1 << 63)
    });
    // SAFETY: The HWND is live on this thread and the property holds a plain value.
    unsafe {
        if GetPropW(hwnd, name) as usize == packed {
            return false;
        }
        if packed == 0 {
            RemovePropW(hwnd, name);
        } else {
            crate::native::set_prop(hwnd, name, packed as _);
        }
    }
    true
}

pub(super) fn pair(hwnd: HWND, name: PCWSTR) -> Option<(COLORREF, COLORREF, usize)> {
    // SAFETY: GetPropW only reads values set by set_pair.
    let packed = unsafe { GetPropW(hwnd, name) } as usize;
    (packed >> 63 != 0).then_some((
        (packed & 0xff_ffff) as u32,
        ((packed >> 24) & 0xff_ffff) as u32,
        (packed >> 48) & 0x7fff,
    ))
}
