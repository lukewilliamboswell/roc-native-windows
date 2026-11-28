//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::style::native::{Palette, SwitchColors, switch_layout, switch_pixels};
use crate::view::{wide, window_text};
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, RECT, SIZE, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMWA_CAPTION_COLOR, DWMWA_COLOR_DEFAULT, DWMWA_TEXT_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE,
    DwmSetWindowAttribute,
};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW,
};
use windows_sys::Win32::UI::Controls::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{BOOL, PCWSTR, w};

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
const SWITCH: PCWSTR = w!("RocWindows.SwitchColors");
const _: () = assert!(
    usize::BITS == 64,
    "theme colors pack into a 64-bit property"
);

/// Whether Windows asks apps to use dark mode. Contrast themes are handled
/// by the palette before this matters.
pub(crate) fn system_dark() -> bool {
    let mut value = 1u32;
    let mut size = std::mem::size_of::<u32>() as u32;
    // SAFETY: The value buffer and its size are writable locals.
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("AppsUseLightTheme"),
            RRF_RT_REG_DWORD,
            null_mut(),
            (&mut value as *mut u32).cast(),
            &mut size,
        )
    };
    status == 0 && value == 0
}

fn build_number() -> u32 {
    let mut text = [0u16; 16];
    let mut size = std::mem::size_of_val(&text) as u32;
    // SAFETY: The string buffer and its byte size are writable locals.
    let status = unsafe {
        RegGetValueW(
            HKEY_LOCAL_MACHINE,
            w!("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"),
            w!("CurrentBuildNumber"),
            RRF_RT_REG_SZ,
            null_mut(),
            text.as_mut_ptr().cast(),
            &mut size,
        )
    };
    if status != 0 {
        return 0;
    }
    let len = text
        .iter()
        .position(|&unit| unit == 0)
        .unwrap_or(text.len());
    String::from_utf16_lossy(&text[..len]).parse().unwrap_or(0)
}

type SetWindowThemeFn = unsafe extern "system" fn(HWND, PCWSTR, PCWSTR) -> i32;
type OpenThemeDataFn = unsafe extern "system" fn(HWND, PCWSTR) -> HTHEME;
type CloseThemeDataFn = unsafe extern "system" fn(HTHEME) -> i32;
type DrawThemeBackgroundFn =
    unsafe extern "system" fn(HTHEME, HDC, i32, i32, *const RECT, *const RECT) -> i32;
type GetThemePartSizeFn =
    unsafe extern "system" fn(HTHEME, HDC, i32, i32, *const RECT, THEMESIZE, *mut SIZE) -> i32;
type SetPreferredAppModeFn = unsafe extern "system" fn(i32) -> i32;
type AllowDarkModeForWindowFn = unsafe extern "system" fn(HWND, BOOL) -> BOOL;
type VoidFn = unsafe extern "system" fn();

/// uxtheme is loaded at run time so the link inputs stay unchanged. The
/// undocumented ordinals are only resolved on builds known to export them.
#[derive(Default)]
struct UxTheme {
    set_window_theme: Option<SetWindowThemeFn>,
    open: Option<OpenThemeDataFn>,
    close: Option<CloseThemeDataFn>,
    draw_background: Option<DrawThemeBackgroundFn>,
    part_size: Option<GetThemePartSizeFn>,
    set_preferred_app_mode: Option<SetPreferredAppModeFn>,
    allow_dark_mode_for_window: Option<AllowDarkModeForWindowFn>,
    refresh_policy: Option<VoidFn>,
    flush_menu_themes: Option<VoidFn>,
}

fn uxtheme() -> &'static UxTheme {
    static UXTHEME: OnceLock<UxTheme> = OnceLock::new();
    UXTHEME.get_or_init(|| {
        // SAFETY: uxtheme stays loaded for the process. Each symbol is cast
        // to its documented (or long-stable ordinal) signature.
        unsafe {
            let module =
                LoadLibraryExW(w!("uxtheme.dll"), null_mut(), LOAD_LIBRARY_SEARCH_SYSTEM32);
            if module.is_null() {
                return UxTheme::default();
            }
            let named = |name: &[u8]| GetProcAddress(module, name.as_ptr());
            let ordinal = |number: usize| GetProcAddress(module, number as *const u8);
            let dark = build_number() >= 17763;
            macro_rules! cast {
                ($proc:expr, $ty:ty) => {
                    $proc.map(|address| std::mem::transmute::<_, $ty>(address))
                };
            }
            UxTheme {
                set_window_theme: cast!(named(b"SetWindowTheme\0"), SetWindowThemeFn),
                open: cast!(named(b"OpenThemeData\0"), OpenThemeDataFn),
                close: cast!(named(b"CloseThemeData\0"), CloseThemeDataFn),
                draw_background: cast!(named(b"DrawThemeBackground\0"), DrawThemeBackgroundFn),
                part_size: cast!(named(b"GetThemePartSize\0"), GetThemePartSizeFn),
                // 17763 exports AllowDarkModeForApp(BOOL) at #135; later builds
                // export SetPreferredAppMode(mode). Both accept 0 and 2 here.
                set_preferred_app_mode: dark
                    .then(|| cast!(ordinal(135), SetPreferredAppModeFn))
                    .flatten(),
                allow_dark_mode_for_window: dark
                    .then(|| cast!(ordinal(133), AllowDarkModeForWindowFn))
                    .flatten(),
                refresh_policy: dark.then(|| cast!(ordinal(104), VoidFn)).flatten(),
                flush_menu_themes: dark.then(|| cast!(ordinal(136), VoidFn)).flatten(),
            }
        }
    })
}

fn set_window_theme(hwnd: HWND, name: Option<PCWSTR>) {
    if let Some(set) = uxtheme().set_window_theme {
        // SAFETY: The HWND is live on this thread and the name is static.
        unsafe { set(hwnd, name.unwrap_or(null()), null()) };
    }
}

fn allow_dark(hwnd: HWND, dark: bool) {
    if let Some(allow) = uxtheme().allow_dark_mode_for_window {
        // SAFETY: The HWND is live on this thread.
        unsafe { allow(hwnd, BOOL::from(dark)) };
    }
}

/// Reread the immersive color policy after Windows changes its app mode.
pub(crate) fn refresh_policy() {
    if let Some(refresh) = uxtheme().refresh_policy {
        // SAFETY: The ordinal takes no arguments.
        unsafe { refresh() };
    }
}

fn set_dword(window: HWND, attribute: i32, value: u32) -> bool {
    // SAFETY: DWM copies the four-byte value. Unsupported attributes fail
    // harmlessly on older Windows builds.
    unsafe {
        DwmSetWindowAttribute(
            window,
            attribute as u32,
            (&value as *const u32).cast::<c_void>(),
            4,
        ) >= 0
    }
}

/// Windows 10 builds before 18985 read the dark title bar from attribute 19.
const DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1: i32 = 19;

/// Apply the title bar, scrollbar theme and erase brush of a top-level
/// window or owned dialog.
pub(crate) fn frame(window: HWND, palette: &Palette, brush: HBRUSH, previous: Option<bool>) {
    let dark = palette.dark();
    set_colors(
        window,
        brush,
        palette.background(),
        palette.foreground(),
        dark,
        false,
    );
    // Light is the native default, so a light first frame changes nothing.
    if previous.unwrap_or(false) != dark {
        let ux = uxtheme();
        if let Some(mode) = ux.set_preferred_app_mode {
            // ForceDark (2) keeps menus and scrollbars dark in a dark window
            // regardless of the system setting; Default (0) restores them.
            // SAFETY: The ordinal takes one integer mode.
            unsafe { mode(if dark { 2 } else { 0 }) };
            if let Some(flush) = ux.flush_menu_themes {
                // SAFETY: The ordinal takes no arguments.
                unsafe { flush() };
            }
        }
        allow_dark(window, dark);
        set_window_theme(window, dark.then_some(w!("DarkMode_Explorer")));
        if !set_dword(window, DWMWA_USE_IMMERSIVE_DARK_MODE, u32::from(dark)) {
            set_dword(
                window,
                DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1,
                u32::from(dark),
            );
        }
    }
    let (caption, text) = palette
        .caption()
        .unwrap_or((DWMWA_COLOR_DEFAULT, DWMWA_COLOR_DEFAULT));
    set_dword(window, DWMWA_CAPTION_COLOR, caption);
    set_dword(window, DWMWA_TEXT_COLOR, text);
    if previous.is_some_and(|previous| previous != dark) {
        // The caption only repaints with dark mode after a frame change.
        // SAFETY: The window is live on this thread.
        unsafe {
            SetWindowPos(
                window,
                null_mut(),
                0,
                0,
                0,
                0,
                SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
            );
            RedrawWindow(
                window,
                null(),
                null_mut(),
                RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
            );
        }
    }
}

/// The native theme class a stock control should use for the scheme.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ControlTheme {
    /// Buttons, checkboxes, radios, list boxes, list and tree views.
    Explorer,
    /// Edits and combo boxes.
    Field,
    /// The explorer theme without the dark window opt-in, which would turn
    /// the list box's system selection white.
    ListBox,
    /// Controls with no dark theme class; colors only.
    None,
}

/// Switch a control between its light and dark theme classes.
pub(crate) fn control(hwnd: HWND, theme: ControlTheme, dark: bool) {
    let name = match (theme, dark) {
        (ControlTheme::None, _) => return,
        (_, false) => None,
        (ControlTheme::Explorer | ControlTheme::ListBox, true) => Some(w!("DarkMode_Explorer")),
        (ControlTheme::Field, true) => Some(w!("DarkMode_CFD")),
    };
    if theme != ControlTheme::ListBox {
        allow_dark(hwnd, dark);
    }
    set_window_theme(hwnd, name);
}

/// Set a header control (list views) to its dark items theme.
pub(crate) fn header(hwnd: HWND, dark: bool) {
    if !hwnd.is_null() {
        allow_dark(hwnd, dark);
        set_window_theme(hwnd, dark.then_some(w!("DarkMode_ItemsView")));
    }
}

/// Record the colors a control's parent returns for `WM_CTLCOLOR*`.
/// A field is an edit, list or tree filled with the palette's field color.
pub(crate) fn set_colors(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    field: bool,
) {
    let packed = (background as usize & 0xff_ffff)
        | ((foreground as usize & 0xff_ffff) << 24)
        | (usize::from(dark) << 48)
        | (1 << 49)
        | (usize::from(field) << 50);
    // SAFETY: The HWND is live; the properties hold plain values, and the
    // surface keeps the brush alive while any of its controls reference it.
    unsafe {
        SetPropW(hwnd, BRUSH, brush as _);
        SetPropW(hwnd, COLORS, packed as _);
    }
}

#[derive(Clone, Copy)]
struct Colors {
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    field: bool,
}

impl Colors {
    /// Whether text must be drawn by the host: themed buttons, group boxes,
    /// tabs and status bars ignore `SetTextColor` and use system text.
    fn custom(&self) -> bool {
        // SAFETY: GetSysColor has no preconditions.
        self.dark || self.foreground != unsafe { GetSysColor(COLOR_WINDOWTEXT) }
    }
}

fn colors(hwnd: HWND) -> Option<Colors> {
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
        field: packed & (1 << 50) != 0,
    })
}

/// Colors for a control or, for inner windows such as radio buttons and
/// combo box edits, the nearest styled ancestor.
fn inherited_colors(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetParent only reads the window hierarchy.
    colors(hwnd).or_else(|| colors(unsafe { GetParent(hwnd) }))
}

/// Answer `WM_CTLCOLOR*` from the colors recorded on the child.
pub(crate) fn ctl_color(message: u32, wparam: WPARAM, lparam: LPARAM) -> Option<LRESULT> {
    if !matches!(
        message,
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN | WM_CTLCOLOREDIT | WM_CTLCOLORLISTBOX | WM_CTLCOLORDLG
    ) {
        return None;
    }
    let child = lparam as HWND;
    let mut found = inherited_colors(child)?;
    if message == WM_CTLCOLORSTATIC && found.field {
        // Read-only and disabled edits keep the system's light read-only
        // fill, or take the window background when dark.
        if !found.dark {
            return None;
        }
        // SAFETY: GetAncestor only reads the window hierarchy.
        let window = colors(unsafe { GetAncestor(child, GA_ROOT) })?;
        found.brush = window.brush;
        found.background = window.background;
    }
    if found.brush.is_null() {
        return None;
    }
    let dc = wparam as HDC;
    // SAFETY: Windows supplies the control's paint DC for this message.
    unsafe {
        SetTextColor(dc, found.foreground);
        SetBkColor(dc, found.background);
    }
    Some(found.brush as LRESULT)
}

/// Fill a window's client area with its palette background.
/// Transparent toolbars forward their erase with their own DC, so the
/// DC's window picks the brush.
pub(crate) fn erase(hwnd: HWND, dc: HDC) -> bool {
    // SAFETY: WindowFromDC only inspects the DC.
    let source = unsafe { WindowFromDC(dc) };
    let Some(colors) = (source != hwnd)
        .then(|| colors(source))
        .flatten()
        .or_else(|| colors(hwnd))
        .filter(|colors| !colors.brush.is_null())
    else {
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

/// Fill toolbars with their container, and draw checkbox, radio and
/// toolbar text in palette colors when they differ from the system's.
pub(crate) fn custom_draw(lparam: LPARAM) -> Option<LRESULT> {
    // SAFETY: The caller checked NM_CUSTOMDRAW, so lparam is an NMCUSTOMDRAW.
    let details = unsafe { &*(lparam as *const NMCUSTOMDRAW) };
    let control = details.hdr.hwndFrom;
    let colors = inherited_colors(control)?;
    let class = class_name(control);
    if class.eq_ignore_ascii_case("ToolbarWindow32") {
        return Some(match details.dwDrawStage {
            CDDS_PREPAINT => {
                // A flat toolbar otherwise shows its own fill on panels.
                if !colors.brush.is_null() {
                    // SAFETY: The paint DC and client rectangle are live.
                    unsafe { FillRect(details.hdc, &details.rc, colors.brush) };
                }
                if colors.custom() {
                    CDRF_NOTIFYITEMDRAW as LRESULT
                } else {
                    CDRF_DODEFAULT as LRESULT
                }
            }
            CDDS_ITEMPREPAINT => {
                // SAFETY: Toolbars send the extended custom-draw payload.
                let toolbar = unsafe { &mut *(lparam as *mut NMTBCUSTOMDRAW) };
                toolbar.clrText = if details.uItemState & CDIS_DISABLED != 0 {
                    mix(colors.foreground, colors.background, 45)
                } else {
                    colors.foreground
                };
                toolbar.clrTextHighlight = colors.foreground;
                CDRF_DODEFAULT as LRESULT
            }
            _ => CDRF_DODEFAULT as LRESULT,
        });
    }
    if !class.eq_ignore_ascii_case("Button") || details.dwDrawStage != CDDS_PREPAINT {
        return None;
    }
    if let Some(switch) = switch_colors(control) {
        // SAFETY: The DC and rectangle come from the button's paint cycle.
        unsafe { paint_switch(control, details, colors, switch) };
        return Some(CDRF_SKIPDEFAULT as LRESULT);
    }
    if !colors.custom() {
        return None;
    }
    // SAFETY: The control is a live button on this thread.
    let style = unsafe { GetWindowLongPtrW(control, GWL_STYLE) } as u32;
    let part = match style & BS_TYPEMASK as u32 {
        kind if kind == BS_CHECKBOX as u32
            || kind == BS_AUTOCHECKBOX as u32
            || kind == BS_3STATE as u32
            || kind == BS_AUTO3STATE as u32 =>
        {
            BP_CHECKBOX
        }
        kind if kind == BS_RADIOBUTTON as u32 || kind == BS_AUTORADIOBUTTON as u32 => {
            BP_RADIOBUTTON
        }
        _ => return None,
    };
    let ux = uxtheme();
    let (open, close, draw, size_of) = (ux.open?, ux.close?, ux.draw_background?, ux.part_size?);
    // SAFETY: The DC and rectangle come from the button's paint cycle; the
    // theme handle is closed before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        FillRect(dc, &rect, colors.brush);
        let check = SendMessageW(control, BM_GETCHECK, 0, 0) as u32;
        let item = details.uItemState;
        let offset = if item & CDIS_DISABLED != 0 {
            3
        } else if item & CDIS_SELECTED != 0 {
            2
        } else if item & CDIS_HOT != 0 {
            1
        } else {
            0
        };
        let checked = match check {
            BST_CHECKED => 4,
            BST_INDETERMINATE if part == BP_CHECKBOX => 8,
            _ => 0,
        };
        let state = CBS_UNCHECKEDNORMAL + checked + offset;
        let theme = open(control, w!("Button"));
        let mut glyph = SIZE { cx: 13, cy: 13 };
        if theme != 0 {
            size_of(theme, dc, part, state, null(), TS_DRAW, &mut glyph);
        }
        let top = rect.top + (rect.bottom - rect.top - glyph.cy) / 2;
        let box_rect = RECT {
            left: rect.left,
            top,
            right: rect.left + glyph.cx,
            bottom: top + glyph.cy,
        };
        if theme != 0 {
            draw(theme, dc, part, state, &box_rect, null());
            close(theme);
        }
        let mut text_rect = RECT {
            left: box_rect.right + (glyph.cx / 3).max(3),
            ..rect
        };
        let text = wide(&window_text(control));
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        let saved = SaveDC(dc);
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(
            dc,
            if item & CDIS_DISABLED != 0 {
                mix(colors.foreground, colors.background, 45)
            } else {
                colors.foreground
            },
        );
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        DrawTextW(dc, text.as_ptr(), -1, &mut text_rect, format);
        if item & CDIS_FOCUS != 0 {
            let mut measured = text_rect;
            DrawTextW(dc, text.as_ptr(), -1, &mut measured, format | DT_CALCRECT);
            let height = measured.bottom - measured.top;
            measured.top = rect.top + (rect.bottom - rect.top - height) / 2 - 1;
            measured.bottom = measured.top + height + 2;
            measured.left -= 1;
            measured.right = (measured.right + 1).min(rect.right);
            DrawFocusRect(dc, &measured);
        }
        RestoreDC(dc, saved);
    }
    Some(CDRF_SKIPDEFAULT as LRESULT)
}

/// The accent fill and outline a toggle switch paints with, plus how it
/// lays out. Contrast themes take system colors at paint time.
#[derive(Clone, Copy)]
struct Switch {
    on: COLORREF,
    off: COLORREF,
    high_contrast: bool,
    rtl: bool,
}

/// Mark a check box as a toggle switch and record its colors for the
/// background it sits on.
pub(crate) fn set_switch(hwnd: HWND, palette: &Palette, background: COLORREF) {
    let colors = palette.switch(background);
    let packed = (colors.on as usize & 0xff_ffff)
        | ((colors.off as usize & 0xff_ffff) << 24)
        | (usize::from(palette.high_contrast()) << 48)
        | (1 << 49)
        | (usize::from(palette.rtl()) << 50);
    // SAFETY: The HWND is live and the property holds a plain value.
    let changed = unsafe { GetPropW(hwnd, SWITCH) } as usize != packed;
    if changed {
        // SAFETY: As above.
        unsafe {
            SetPropW(hwnd, SWITCH, packed as _);
            InvalidateRect(hwnd, null(), 1);
        }
    }
}

fn switch_colors(hwnd: HWND) -> Option<Switch> {
    // SAFETY: GetPropW only reads values set by set_switch.
    let packed = unsafe { GetPropW(hwnd, SWITCH) } as usize;
    (packed & (1 << 49) != 0).then_some(Switch {
        on: (packed & 0xff_ffff) as u32,
        off: ((packed >> 24) & 0xff_ffff) as u32,
        high_contrast: packed & (1 << 48) != 0,
        rtl: packed & (1 << 50) != 0,
    })
}

/// Paint a check box as a Fluent toggle switch with its label beside it.
unsafe fn paint_switch(control: HWND, details: &NMCUSTOMDRAW, colors: Colors, switch: Switch) {
    // SAFETY: The DC and rectangle come from the button's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        if !colors.brush.is_null() {
            FillRect(dc, &rect, colors.brush);
        }
        let on = SendMessageW(control, BM_GETCHECK, 0, 0) as u32 == BST_CHECKED;
        let item = details.uItemState;
        let disabled = item & CDIS_DISABLED != 0;
        let hot = !disabled && item & (CDIS_HOT | CDIS_SELECTED) != 0;
        // A mirrored DC already flips the drawing.
        let rtl = switch.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
        let dpi = GetDpiForWindow(control).max(96);
        let layout = switch_layout(rect, dpi, on, hot, rtl);
        let mut palette = if switch.high_contrast {
            SwitchColors::system()
        } else {
            SwitchColors::accent(switch.on, switch.off, colors.foreground, colors.background)
        };
        if disabled {
            palette = palette.disabled(colors.background, switch.high_contrast);
        }
        let stroke = crate::view::scale(dpi, 1).max(1) as f32;
        let pixels = switch_pixels(&layout, palette, colors.background, on, stroke);
        let track = layout.track;
        let (width, height) = (track.right - track.left, track.bottom - track.top);
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width,
                biHeight: -height,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB,
                ..BITMAPINFOHEADER::default()
            },
            ..BITMAPINFO::default()
        };
        SetDIBitsToDevice(
            dc,
            track.left,
            track.top,
            width as u32,
            height as u32,
            0,
            0,
            0,
            height as u32,
            pixels.as_ptr().cast(),
            &info,
            DIB_RGB_COLORS,
        );
        let text = wide(&window_text(control));
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        let saved = SaveDC(dc);
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, palette.text);
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if rtl {
            format |= DT_RIGHT | DT_RTLREADING;
        }
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        let mut text_rect = layout.text;
        let labelled = text.len() > 1;
        if labelled {
            DrawTextW(dc, text.as_ptr(), -1, &mut text_rect, format);
        }
        let cues = SendMessageW(control, WM_QUERYUISTATE, 0, 0) as u32;
        if item & CDIS_FOCUS != 0 && cues & UISF_HIDEFOCUS == 0 {
            let mut focus = track;
            if labelled {
                let mut measured = layout.text;
                DrawTextW(dc, text.as_ptr(), -1, &mut measured, format | DT_CALCRECT);
                let width =
                    (measured.right - measured.left).min(layout.text.right - layout.text.left);
                if rtl {
                    focus.left = layout.text.right - width;
                } else {
                    focus.right = layout.text.left + width;
                }
            }
            let pad = crate::view::scale(dpi, 2);
            InflateRect(&mut focus, pad, pad);
            let mut clipped = RECT::default();
            IntersectRect(&mut clipped, &focus, &rect);
            DrawFocusRect(dc, &clipped);
        }
        RestoreDC(dc, saved);
    }
}

fn class_name(hwnd: HWND) -> String {
    let mut name = [0u16; 32];
    // SAFETY: The buffer length is passed with the writable buffer.
    let len = unsafe { GetClassNameW(hwnd, name.as_mut_ptr(), name.len() as i32) };
    String::from_utf16_lossy(&name[..len.max(0) as usize])
}

fn mix(from: COLORREF, toward: COLORREF, percent: u32) -> COLORREF {
    let from = from.to_le_bytes();
    let toward = toward.to_le_bytes();
    u32::from_le_bytes(std::array::from_fn(|index| {
        ((u32::from(from[index]) * (100 - percent) + u32::from(toward[index]) * percent) / 100)
            as u8
    }))
}

/// Paint group box interiors, and group boxes, tabs and status bars in
/// palette colors when they differ from the system's. Also flatten the
/// light client edge of fields in dark windows.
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
            RemoveWindowSubclass(hwnd, Some(painter), id);
        } else if let Some(colors) = colors(hwnd) {
            let class = class_name(hwnd);
            // Group boxes leave their interior unpainted, so they are
            // filled in both schemes. Status bars and tabs only when dark.
            let group = class.eq_ignore_ascii_case(BUTTON_CLASS);
            let painted = group
                || (colors.custom()
                    && [STATUS_CLASS, TAB_CLASS]
                        .iter()
                        .any(|name| class.eq_ignore_ascii_case(name)));
            let draw = |dc: HDC| {
                if colors.custom() {
                    paint_custom(hwnd, dc, colors);
                } else if !dc.is_null() {
                    let mut client = RECT::default();
                    GetClientRect(hwnd, &mut client);
                    FillRect(dc, &client, colors.brush);
                    DefSubclassProc(hwnd, WM_PRINTCLIENT, dc as WPARAM, PRF_CLIENT as LPARAM);
                }
            };
            match message {
                WM_NCPAINT if colors.dark && !painted => {
                    DefSubclassProc(hwnd, message, wparam, lparam);
                    paint_edge(hwnd, colors);
                    return 0;
                }
                _ if !painted => {}
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    draw(dc);
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    draw(wparam as HDC);
                    return 0;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_custom(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC is this window's paint or print DC; objects are restored.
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
        let line = CreateSolidBrush(mix(colors.background, colors.foreground, 35));
        let class = class_name(hwnd);
        if class.eq_ignore_ascii_case(TAB_CLASS) {
            paint_tabs(hwnd, dc, colors, client, line);
        } else if class.eq_ignore_ascii_case(STATUS_CLASS) {
            FillRect(dc, &client, colors.brush);
            let top = RECT {
                bottom: client.top + 1,
                ..client
            };
            FillRect(dc, &top, line);
            let parts = SendMessageW(hwnd, SB_GETPARTS, 0, 0).clamp(0, 255) as usize;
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
                        top: rect.top + 3,
                        bottom: rect.bottom - 3,
                    };
                    FillRect(dc, &divider, line);
                }
                rect.left += 6;
                rect.right -= 4;
                DrawTextW(
                    dc,
                    text.as_ptr(),
                    len as i32,
                    &mut rect,
                    DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS,
                );
            }
        } else {
            // A group box: a 1 px outline below the caption's midline.
            FillRect(dc, &client, colors.brush);
            let caption = wide(&window_text(hwnd));
            let mut measured = RECT::default();
            DrawTextW(
                dc,
                caption.as_ptr(),
                -1,
                &mut measured,
                DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX,
            );
            let height = (measured.bottom - measured.top).max(1);
            let frame = RECT {
                top: client.top + height / 2,
                ..client
            };
            FrameRect(dc, &frame, line);
            if caption.len() > 1 {
                let inset = height / 2;
                let mut label = RECT {
                    left: client.left + inset,
                    top: client.top,
                    right: (client.left + inset + measured.right + 4).min(client.right),
                    bottom: client.top + height,
                };
                FillRect(dc, &label, colors.brush);
                label.left += 2;
                DrawTextW(
                    dc,
                    caption.as_ptr(),
                    -1,
                    &mut label,
                    DT_SINGLELINE | DT_NOPREFIX,
                );
            }
        }
        DeleteObject(line);
        RestoreDC(dc, saved);
    }
}

const STATUS_CLASS: &str = "msctls_statusbar32";
const TAB_CLASS: &str = "SysTabControl32";
const BUTTON_CLASS: &str = "Button";

/// Replace the light sunken client edge with a flat outline.
unsafe fn paint_edge(hwnd: HWND, colors: Colors) {
    // SAFETY: The window DC is released before returning.
    unsafe {
        if GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_CLIENTEDGE == 0 {
            return;
        }
        let dc = GetWindowDC(hwnd);
        if dc.is_null() {
            return;
        }
        let mut rect = RECT::default();
        GetWindowRect(hwnd, &mut rect);
        OffsetRect(&mut rect, -rect.left, -rect.top);
        let line = CreateSolidBrush(mix(colors.background, colors.foreground, 35));
        FrameRect(dc, &rect, line);
        InflateRect(&mut rect, -1, -1);
        FrameRect(dc, &rect, colors.brush);
        DeleteObject(line);
        ReleaseDC(hwnd, dc);
    }
}

unsafe fn paint_tabs(hwnd: HWND, dc: HDC, colors: Colors, client: RECT, line: HBRUSH) {
    // SAFETY: The tab control is live and fills the supplied buffers.
    unsafe {
        FillRect(dc, &client, colors.brush);
        let count = SendMessageW(hwnd, TCM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let selected = SendMessageW(hwnd, TCM_GETCURSEL, 0, 0);
        let fill = CreateSolidBrush(mix(colors.background, colors.foreground, 12));
        let mut bottom = client.top;
        for index in 0..count {
            let mut rect = RECT::default();
            if SendMessageW(
                hwnd,
                TCM_GETITEMRECT,
                index,
                (&mut rect as *mut RECT) as isize,
            ) == 0
            {
                continue;
            }
            bottom = bottom.max(rect.bottom);
            let mut text = [0u16; 128];
            let mut item = TCITEMW {
                mask: TCIF_TEXT,
                pszText: text.as_mut_ptr(),
                cchTextMax: text.len() as i32,
                ..TCITEMW::default()
            };
            SendMessageW(
                hwnd,
                TCM_GETITEMW,
                index,
                (&mut item as *mut TCITEMW) as isize,
            );
            if index as isize == selected {
                FillRect(dc, &rect, fill);
                FrameRect(dc, &rect, line);
            }
            DrawTextW(
                dc,
                item.pszText,
                -1,
                &mut rect,
                DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX,
            );
            if index as isize == selected && GetFocus() == hwnd {
                InflateRect(&mut rect, -3, -3);
                DrawFocusRect(dc, &rect);
            }
        }
        let rule = RECT {
            top: bottom - 1,
            bottom,
            ..client
        };
        FillRect(dc, &rule, line);
        DeleteObject(fill);
    }
}

/// Solid brushes shared by one surface, keyed by color.
#[derive(Default)]
pub(crate) struct Brushes {
    brushes: BTreeMap<COLORREF, HBRUSH>,
    used: Vec<COLORREF>,
}

impl Brushes {
    pub(crate) fn get(&mut self, color: COLORREF) -> HBRUSH {
        self.used.push(color);
        // SAFETY: GDI owns the brush until Brushes deletes it.
        *self
            .brushes
            .entry(color)
            .or_insert_with(|| unsafe { CreateSolidBrush(color) })
    }

    /// Delete brushes no control asked for since the last sweep.
    pub(crate) fn sweep(&mut self) {
        let used = std::mem::take(&mut self.used);
        self.brushes.retain(|color, brush| {
            let keep = used.contains(color);
            if !keep {
                // SAFETY: No control property references an unused brush.
                unsafe { DeleteObject(*brush) };
            }
            keep
        });
    }
}

impl Drop for Brushes {
    fn drop(&mut self) {
        for brush in self.brushes.values() {
            // SAFETY: The surface is being torn down with its controls.
            unsafe { DeleteObject(*brush) };
        }
    }
}
