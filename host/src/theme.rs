//! Win32 plumbing that carries a resolved palette into native chrome and
//! stock controls: the DWM title bar, dark control themes, `WM_CTLCOLOR*`
//! brushes and the few controls that need custom painting when dark.
//!
//! Colors travel to controls as window properties rather than through the
//! app state. Paint and color messages arrive while the app state is
//! borrowed during sync, so they must not depend on it.

use crate::style::native::{
    AccentButton, ButtonFace, Canvas, HeaderColors, Palette, RangeColors, Selection, SwitchColors,
    buffered, progress_fill, slider_fill, switch_layout, switch_pixels,
};
use crate::win32::{wide, window_text};
use std::collections::{BTreeMap, BTreeSet};
use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows_sys::Win32::Graphics::Dwm::{
    DWMWA_CAPTION_COLOR, DWMWA_COLOR_DEFAULT, DWMWA_TEXT_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE,
};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW,
};
use windows_sys::Win32::System::SystemInformation::GetTickCount64;
use windows_sys::Win32::UI::Controls::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetCapture, GetFocus, IsWindowEnabled};
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{BOOL, PCWSTR, w};

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
const SWITCH: PCWSTR = w!("RocWindows.SwitchColors");
const SELECTION: PCWSTR = w!("RocWindows.Selection");
const SELECTION_MUTED: PCWSTR = w!("RocWindows.SelectionMuted");
const ACCENT: PCWSTR = w!("RocWindows.Accent");
const ACCENT_STATES: PCWSTR = w!("RocWindows.AccentStates");
const FACE: PCWSTR = w!("RocWindows.DisabledFace");
const FACE_BORDER: PCWSTR = w!("RocWindows.DisabledBorder");
const RANGE: PCWSTR = w!("RocWindows.Range");
const RANGE_THUMB: PCWSTR = w!("RocWindows.RangeThumb");
const HEADER: PCWSTR = w!("RocWindows.Header");
const HEADER_LINE: PCWSTR = w!("RocWindows.HeaderLine");
const CAPTION: PCWSTR = w!("RocWindows.Caption");
const ALL_PROPS: [PCWSTR; 14] = [
    BRUSH,
    COLORS,
    SWITCH,
    SELECTION,
    SELECTION_MUTED,
    ACCENT,
    ACCENT_STATES,
    FACE,
    FACE_BORDER,
    RANGE,
    RANGE_THUMB,
    HEADER,
    HEADER_LINE,
    CAPTION,
];
const RTL_FLAG: usize = 1;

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
    crate::work::touch(crate::work::Op::SetTheme, hwnd as usize);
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
    // Unsupported attributes fail harmlessly on older Windows builds.
    crate::native::dwm_set_dword(window, attribute as u32, value)
}

/// Windows 10 builds before 18985 read the dark title bar from attribute 19.
const DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1: i32 = 19;

/// Apply the title bar, scrollbar theme and erase brush of a top-level
/// window or owned dialog.
/// Colour the frame for the palette. Returns whether it redrew the frame
/// and every child, as a switch between light and dark does.
pub(crate) fn frame(
    window: HWND,
    palette: &Palette,
    brush: HBRUSH,
    previous: Option<bool>,
) -> bool {
    let dark = palette.dark();
    set_colors(
        window,
        brush,
        palette.background(),
        palette.foreground_on(palette.background()),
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
    // DWM repaints the frame for every write, so write only changes.
    // DWMWA_COLOR_DEFAULT does not fit 24 bits, so the flag marks it.
    let default =
        u32::from(caption == DWMWA_COLOR_DEFAULT) | u32::from(text == DWMWA_COLOR_DEFAULT) << 1;
    let old = pair(window, CAPTION).map(|(caption, text, flags)| {
        (
            if flags & 1 != 0 {
                DWMWA_COLOR_DEFAULT
            } else {
                caption
            },
            if flags & 2 != 0 {
                DWMWA_COLOR_DEFAULT
            } else {
                text
            },
        )
    });
    if set_pair(window, CAPTION, Some((caption, text)), default as usize) {
        // Write only the colour that changed (paint-9).
        if old.is_none_or(|(old, _)| old != caption) {
            set_dword(window, DWMWA_CAPTION_COLOR, caption);
        }
        if old.is_none_or(|(_, old)| old != text) {
            set_dword(window, DWMWA_TEXT_COLOR, text);
        }
    }
    let redraw = previous.is_some_and(|previous| previous != dark);
    if redraw {
        // The caption only repaints with dark mode after a frame change.
        crate::native::set_window_pos(
            window,
            null_mut(),
            0,
            0,
            0,
            0,
            SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
        );
        crate::native::redraw(
            window,
            RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
        );
    }
    redraw
}

/// The native theme class a stock control should use for the scheme.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ControlTheme {
    /// Buttons, checkboxes, radios, text areas, owner-drawn list boxes,
    /// list and tree views.
    Explorer,
    /// Edits and combo boxes.
    Field,
    /// Controls with no dark theme class; colors only.
    None,
}

/// Switch a control between its light and dark theme classes.
pub(crate) fn control(hwnd: HWND, theme: ControlTheme, dark: bool) {
    let name = match (theme, dark) {
        (ControlTheme::None, _) => return,
        (_, false) => None,
        (ControlTheme::Explorer, true) => Some(w!("DarkMode_Explorer")),
        (ControlTheme::Field, true) => Some(w!("DarkMode_CFD")),
    };
    allow_dark(hwnd, dark);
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
        let changed = !std::ptr::eq(GetPropW(hwnd, BRUSH), brush)
            || GetPropW(hwnd, COLORS) as usize != packed;
        if !changed {
            return;
        }
        let first = GetPropW(hwnd, COLORS).is_null();
        crate::native::set_prop(hwnd, BRUSH, brush as _);
        crate::native::set_prop(hwnd, COLORS, packed as _);
        if !first {
            // Repaint only what changed. Windows and dialogs paint their
            // background in WM_ERASEBKGND; controls paint opaquely.
            let top = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_CHILD == 0;
            crate::native::invalidate(hwnd, top);
        }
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
    let class = class_of(control);
    if class == Class::ListView {
        return list_draw(lparam, control);
    }
    if class == Class::TreeView {
        return tree_draw(lparam, control);
    }
    if !matches!(class, Class::Trackbar | Class::Toolbar | Class::Button) {
        return None;
    }
    let colors = inherited_colors(control)?;
    if class == Class::Trackbar {
        return slider_draw(details, control, colors);
    }
    if class == Class::Toolbar {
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
                toolbar.clrBtnFace = colors.background;
                toolbar.clrBtnHighlight = mix(colors.background, colors.foreground, 12);
                toolbar.clrHighlightHotTrack = mix(colors.background, colors.foreground, 12);
                // Themed toolbars draw system text unless told to use these.
                (CDRF_DODEFAULT | TBCDRF_USECDCOLORS) as LRESULT
            }
            _ => CDRF_DODEFAULT as LRESULT,
        });
    }
    if class != Class::Button || details.dwDrawStage != CDDS_PREPAINT {
        return None;
    }
    if let Some(switch) = switch_colors(control) {
        // SAFETY: The DC and rectangle come from the button's paint cycle.
        unsafe { paint_switch(control, details, colors, switch) };
        return Some(CDRF_SKIPDEFAULT as LRESULT);
    }
    // SAFETY: The control is a live button on this thread.
    let style = unsafe { GetWindowLongPtrW(control, GWL_STYLE) } as u32;
    let kind = style & BS_TYPEMASK as u32;
    if kind == BS_PUSHBUTTON as u32 || kind == BS_DEFPUSHBUTTON as u32 {
        // SAFETY: As above.
        let enabled = unsafe { IsWindowEnabled(control) } != 0;
        let face = if enabled {
            accent_button(control).map(ButtonPaint::Accent)
        } else {
            disabled_face(control).map(ButtonPaint::Disabled)
        }?;
        // SAFETY: The DC and rectangle come from the button's paint cycle.
        unsafe { paint_button(control, details, colors, face) };
        return Some(CDRF_SKIPDEFAULT as LRESULT);
    }
    if !colors.custom() {
        return None;
    }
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
        crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        if item & CDIS_FOCUS != 0 {
            let mut measured = text_rect;
            crate::native::draw_text(dc, text.as_ptr(), -1, &mut measured, format | DT_CALCRECT);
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
        crate::native::set_prop(hwnd, SWITCH, packed as _);
        crate::native::invalidate(hwnd, false);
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
        let stroke = crate::layout::scale(dpi, 1).max(1) as f32;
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
            crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        }
        let cues = SendMessageW(control, WM_QUERYUISTATE, 0, 0) as u32;
        if item & CDIS_FOCUS != 0 && cues & UISF_HIDEFOCUS == 0 {
            let mut focus = track;
            if labelled {
                let mut measured = layout.text;
                crate::native::draw_text(
                    dc,
                    text.as_ptr(),
                    -1,
                    &mut measured,
                    format | DT_CALCRECT,
                );
                let width =
                    (measured.right - measured.left).min(layout.text.right - layout.text.left);
                if rtl {
                    focus.left = layout.text.right - width;
                } else {
                    focus.right = layout.text.left + width;
                }
            }
            let pad = crate::layout::scale(dpi, 2);
            InflateRect(&mut focus, pad, pad);
            let mut clipped = RECT::default();
            IntersectRect(&mut clipped, &focus, &rect);
            DrawFocusRect(dc, &clipped);
        }
        RestoreDC(dc, saved);
    }
}

/// The control classes the painters treat differently.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Class {
    Button,
    Edit,
    ListView,
    TreeView,
    Trackbar,
    Toolbar,
    Status,
    Tab,
    Other,
}

thread_local! {
    /// Classes by window-class atom. Atoms are stable for the process, so
    /// a class name is read once per class, not on every paint or notify.
    static CLASSES: std::cell::RefCell<std::collections::HashMap<usize, Class>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

fn class_of(hwnd: HWND) -> Class {
    // SAFETY: GCW_ATOM reads the class of a live HWND on this thread.
    let atom = unsafe { GetClassLongPtrW(hwnd, GCW_ATOM) };
    if atom == 0 {
        return classify(hwnd);
    }
    CLASSES.with(|classes| {
        *classes
            .borrow_mut()
            .entry(atom)
            .or_insert_with(|| classify(hwnd))
    })
}

fn classify(hwnd: HWND) -> Class {
    crate::work::count(crate::work::Op::ClassName);
    let mut name = [0u16; 32];
    // SAFETY: The buffer length is passed with the writable buffer.
    let len = unsafe { GetClassNameW(hwnd, name.as_mut_ptr(), name.len() as i32) };
    let name = String::from_utf16_lossy(&name[..len.max(0) as usize]);
    [
        (BUTTON_CLASS, Class::Button),
        ("Edit", Class::Edit),
        ("SysListView32", Class::ListView),
        ("SysTreeView32", Class::TreeView),
        ("msctls_trackbar32", Class::Trackbar),
        ("ToolbarWindow32", Class::Toolbar),
        (STATUS_CLASS, Class::Status),
        (TAB_CLASS, Class::Tab),
    ]
    .into_iter()
    .find(|(known, _)| name.eq_ignore_ascii_case(known))
    .map_or(Class::Other, |(_, class)| class)
}

fn mix(from: COLORREF, toward: COLORREF, percent: u32) -> COLORREF {
    let from = from.to_le_bytes();
    let toward = toward.to_le_bytes();
    u32::from_le_bytes(std::array::from_fn(|index| {
        ((u32::from(from[index]) * (100 - percent) + u32::from(toward[index]) * percent) / 100)
            as u8
    }))
}

/// Store two colors and a few flags in one window property, or remove it.
/// Returns whether the value changed.
fn set_pair(hwnd: HWND, name: PCWSTR, pair: Option<(COLORREF, COLORREF)>, flags: usize) -> bool {
    let packed = pair.map_or(0, |(first, second)| {
        (first as usize & 0xff_ffff)
            | ((second as usize & 0xff_ffff) << 24)
            | ((flags & 0x7fff) << 48)
            | (1 << 63)
    });
    // SAFETY: The HWND is live on this thread and the property holds a
    // plain value.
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

fn pair(hwnd: HWND, name: PCWSTR) -> Option<(COLORREF, COLORREF, usize)> {
    // SAFETY: GetPropW only reads values set by set_pair.
    let packed = unsafe { GetPropW(hwnd, name) } as usize;
    (packed >> 63 != 0).then_some((
        (packed & 0xff_ffff) as u32,
        ((packed >> 24) & 0xff_ffff) as u32,
        (packed >> 48) & 0x7fff,
    ))
}

fn repaint_if(hwnd: HWND, changed: bool) {
    if changed {
        // Every custom painter fills its whole area, so skip the erase.
        // SAFETY: The HWND is live on this thread.
        crate::native::invalidate(hwnd, false);
    }
}

/// Draw a list's, tree's, grid's or dropdown's selected rows with these
/// colors, or with the native selection when `None`.
pub(crate) fn set_selection(hwnd: HWND, selection: Option<Selection>) {
    let first = set_pair(
        hwnd,
        SELECTION,
        selection.map(|colors| (colors.fill, colors.text)),
        0,
    );
    let second = set_pair(
        hwnd,
        SELECTION_MUTED,
        selection.map(|colors| (colors.muted, colors.muted_text)),
        0,
    );
    repaint_if(hwnd, first | second);
}

fn selection(hwnd: HWND) -> Option<Selection> {
    let (fill, text, _) = pair(hwnd, SELECTION)?;
    let (muted, muted_text, _) = pair(hwnd, SELECTION_MUTED)?;
    Some(Selection {
        fill,
        text,
        muted,
        muted_text,
    })
}

/// Paint a push button as an accent button and, when disabled, as a flat
/// disabled face. `None` keeps the native drawing.
pub(crate) fn set_button(
    hwnd: HWND,
    accent: Option<AccentButton>,
    disabled: Option<ButtonFace>,
    rtl: bool,
) {
    let flags = if rtl { RTL_FLAG } else { 0 };
    let changes = [
        set_pair(
            hwnd,
            ACCENT,
            accent.map(|colors| (colors.fill, colors.text)),
            flags,
        ),
        set_pair(
            hwnd,
            ACCENT_STATES,
            accent.map(|colors| (colors.hover, colors.pressed)),
            0,
        ),
        set_pair(
            hwnd,
            FACE,
            disabled.map(|face| (face.fill, face.text)),
            flags,
        ),
        set_pair(hwnd, FACE_BORDER, disabled.map(|face| (face.border, 0)), 0),
    ];
    repaint_if(hwnd, changes.contains(&true));
}

fn accent_button(hwnd: HWND) -> Option<(AccentButton, bool)> {
    let (fill, text, flags) = pair(hwnd, ACCENT)?;
    let (hover, pressed, _) = pair(hwnd, ACCENT_STATES)?;
    Some((
        AccentButton {
            fill,
            hover,
            pressed,
            text,
        },
        flags & RTL_FLAG != 0,
    ))
}

fn disabled_face(hwnd: HWND) -> Option<(ButtonFace, bool)> {
    let (fill, text, flags) = pair(hwnd, FACE)?;
    let (border, _, _) = pair(hwnd, FACE_BORDER)?;
    Some((ButtonFace { fill, border, text }, flags & RTL_FLAG != 0))
}

/// Paint a slider or progress bar with these colors, or natively.
pub(crate) fn set_range(hwnd: HWND, range: Option<RangeColors>) {
    let first = set_pair(
        hwnd,
        RANGE,
        range.map(|colors| (colors.fill, colors.track)),
        0,
    );
    let second = set_pair(hwnd, RANGE_THUMB, range.map(|colors| (colors.thumb, 0)), 0);
    // SAFETY: The HWND is live on this thread.
    unsafe {
        if (first | second) && GetCapture() != hwnd && class_of(hwnd) == Class::Trackbar {
            // A trackbar repaints from its last rendering, and its cached
            // background brush, until its enabled state is reapplied.
            crate::native::send_repaint(
                hwnd,
                WM_ENABLE,
                usize::from(IsWindowEnabled(hwnd) != 0),
                0,
            );
        }
    }
    repaint_if(hwnd, first | second);
}

fn range(hwnd: HWND) -> Option<RangeColors> {
    let (fill, track, _) = pair(hwnd, RANGE)?;
    let (thumb, _, _) = pair(hwnd, RANGE_THUMB)?;
    Some(RangeColors { fill, track, thumb })
}

/// Paint a list view's column header with these colors, or natively.
pub(crate) fn set_header(hwnd: HWND, colors: Option<HeaderColors>, rtl: bool) {
    if hwnd.is_null() {
        return;
    }
    let flags = if rtl { RTL_FLAG } else { 0 };
    let first = set_pair(
        hwnd,
        HEADER,
        colors.map(|colors| (colors.fill, colors.text)),
        flags,
    );
    let second = set_pair(hwnd, HEADER_LINE, colors.map(|colors| (colors.line, 0)), 0);
    repaint_if(hwnd, first | second);
}

fn header_colors(hwnd: HWND) -> Option<(HeaderColors, bool)> {
    let (fill, text, flags) = pair(hwnd, HEADER)?;
    let (line, _, _) = pair(hwnd, HEADER_LINE)?;
    Some((HeaderColors { fill, text, line }, flags & RTL_FLAG != 0))
}

fn focus_cues(hwnd: HWND) -> bool {
    // SAFETY: WM_QUERYUISTATE only reads the window's UI state.
    unsafe { SendMessageW(hwnd, WM_QUERYUISTATE, 0, 0) as u32 & UISF_HIDEFOCUS == 0 }
}

fn dpi(hwnd: HWND) -> u32 {
    // SAFETY: The HWND is live on this thread.
    unsafe { GetDpiForWindow(hwnd) }.max(96)
}

/// Copy a canvas to its area of the DC.
unsafe fn blit(dc: HDC, canvas: &Canvas) {
    let area = canvas.area;
    let (width, height) = (area.right - area.left, area.bottom - area.top);
    if width <= 0 || height <= 0 {
        return;
    }
    let pixels = canvas.bgr();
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
    // SAFETY: The pixel buffer holds width * height top-down DIB pixels.
    unsafe {
        SetDIBitsToDevice(
            dc,
            area.left,
            area.top,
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
    }
}

/// Replace the system-blue selection of a report list view with the
/// accent. The grid's focus rectangle still draws after paint.
fn list_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    let selection = selection(control)?;

    // SAFETY: List views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMLVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some((CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT) as LRESULT),
        CDDS_ITEMPREPAINT => {
            // SAFETY: The list view is live and the item index is its own.
            let state = unsafe {
                SendMessageW(
                    control,
                    LVM_GETITEMSTATE,
                    draw.nmcd.dwItemSpec,
                    (LVIS_SELECTED | LVIS_FOCUSED) as LPARAM,
                )
            } as u32;
            if state & LVIS_SELECTED == 0 {
                return Some(CDRF_DODEFAULT as LRESULT);
            }
            // The themed selection ignores custom colors, so selected rows
            // draw themselves.
            let (fill, text) = selected_colors(control, selection);
            // SAFETY: The DC belongs to the list view's paint cycle.
            unsafe { paint_list_row(control, &draw.nmcd, fill, text, state & LVIS_FOCUSED != 0) };
            Some(CDRF_SKIPDEFAULT as LRESULT)
        }
        // Let the grid draw its range after the rows.
        CDDS_POSTPAINT => None,
        _ => None,
    }
}

/// Paint one report row: the fill, each column's text in its column
/// alignment, and the focus rectangle when cues show.
unsafe fn paint_list_row(
    control: HWND,
    details: &NMCUSTOMDRAW,
    fill: COLORREF,
    text: COLORREF,
    focused: bool,
) {
    // SAFETY: The list view is live; buffers are sized for each message.
    unsafe {
        let dc = details.hdc;
        let row = details.dwItemSpec;
        let mut bounds = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        SendMessageW(
            control,
            LVM_GETITEMRECT,
            row,
            (&mut bounds as *mut RECT) as LPARAM,
        );
        fill_rect(dc, &bounds, fill);
        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let pad = crate::layout::scale(dpi(control), 6);
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let rtl = GetWindowLongPtrW(control, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0;
        for column in 0..columns {
            let mut cell = RECT {
                top: column as i32,
                left: LVIR_LABEL as i32,
                ..RECT::default()
            };
            let found = if column == 0 {
                cell.left = LVIR_LABEL as i32;
                SendMessageW(
                    control,
                    LVM_GETITEMRECT,
                    row,
                    (&mut cell as *mut RECT) as LPARAM,
                )
            } else {
                SendMessageW(
                    control,
                    LVM_GETSUBITEMRECT,
                    row,
                    (&mut cell as *mut RECT) as LPARAM,
                )
            };
            if found == 0 {
                continue;
            }
            let mut buffer = [0u16; 512];
            let mut item = LVITEMW {
                iSubItem: column as i32,
                pszText: buffer.as_mut_ptr(),
                cchTextMax: buffer.len() as i32,
                ..LVITEMW::default()
            };
            SendMessageW(
                control,
                LVM_GETITEMTEXTW,
                row,
                (&mut item as *mut LVITEMW) as LPARAM,
            );
            let mut info = LVCOLUMNW {
                mask: LVCF_FMT,
                ..LVCOLUMNW::default()
            };
            SendMessageW(
                control,
                LVM_GETCOLUMNW,
                column,
                (&mut info as *mut LVCOLUMNW) as LPARAM,
            );
            let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            format |= match info.fmt & LVCFMT_JUSTIFYMASK {
                LVCFMT_RIGHT => DT_RIGHT,
                LVCFMT_CENTER => DT_CENTER,
                _ => DT_LEFT,
            };
            if rtl {
                format |= DT_RTLREADING;
            }
            let lead = if column == 0 { pad / 3 } else { pad };
            cell.left += lead;
            cell.right -= pad;
            crate::native::draw_text(dc, item.pszText, -1, &mut cell, format);
        }
        RestoreDC(dc, saved);
        if focused && GetFocus() == control && focus_cues(control) {
            SetTextColor(dc, text);
            SetBkColor(dc, fill);
            DrawFocusRect(dc, &bounds);
        }
    }
}

/// The dark list view theme rules every column through the body; Fluent
/// lists have no column lines, so paint them over with the field.
unsafe fn erase_column_lines(
    control: HWND,
    dc: HDC,
    background: COLORREF,
    selected: Option<COLORREF>,
) {
    // SAFETY: The list view and its header are live on this thread.
    unsafe {
        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let mut client = RECT::default();
        GetClientRect(control, &mut client);
        let mut top = client.top;
        let mut frame = RECT::default();
        if !header.is_null() && GetWindowRect(header, &mut frame) != 0 {
            top += frame.bottom - frame.top;
        }
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        for column in 0..columns {
            let mut item = RECT::default();
            if SendMessageW(
                header,
                HDM_GETITEMRECT,
                column,
                (&mut item as *mut RECT) as LPARAM,
            ) == 0
            {
                continue;
            }
            // The rule sits just inside each column's right edge.
            let line = RECT {
                left: item.right - 2,
                top,
                right: item.right + 1,
                bottom: client.bottom,
            };
            // Cover the rule only where the theme drew one: sample first.
            let pixel = GetPixel(dc, item.right - 2, client.bottom - 1);
            {
                if pixel != background && pixel != CLR_INVALID {
                    fill_rect(dc, &line, background);
                    if let Some(fill) = selected {
                        restore_selected(control, dc, &line, fill);
                    }
                }
            }
        }
    }
}

/// Repaint the selected rows' share of an erased column line.
unsafe fn restore_selected(control: HWND, dc: HDC, line: &RECT, fill: COLORREF) {
    // SAFETY: The list view is live; the RECT is writable.
    unsafe {
        let mut row = -1isize;
        loop {
            row = SendMessageW(
                control,
                LVM_GETNEXTITEM,
                row as usize,
                LVNI_SELECTED as LPARAM,
            );
            if row < 0 {
                break;
            }
            let mut bounds = RECT {
                left: LVIR_BOUNDS as i32,
                ..RECT::default()
            };
            SendMessageW(
                control,
                LVM_GETITEMRECT,
                row as usize,
                (&mut bounds as *mut RECT) as LPARAM,
            );
            let mut segment = RECT::default();
            if IntersectRect(&mut segment, line, &bounds) != 0 {
                fill_rect(dc, &segment, fill);
            }
        }
    }
}

fn tree_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    let selection = selection(control)?;
    // SAFETY: Tree views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMTVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some(CDRF_NOTIFYITEMDRAW as LRESULT),
        CDDS_ITEMPREPAINT => {
            if draw.nmcd.uItemState & CDIS_SELECTED != 0 {
                let (fill, text) = selected_colors(control, selection);
                draw.clrText = text;
                draw.clrTextBk = fill;
                draw.nmcd.uItemState &= !(CDIS_SELECTED | CDIS_HOT);
                fill_rect(draw.nmcd.hdc, &draw.nmcd.rc, fill);
            }
            Some(CDRF_DODEFAULT as LRESULT)
        }
        _ => None,
    }
}

/// Focused lists fill selected rows with the accent; others use the muted
/// mix, as Windows does for inactive selection.
fn selected_colors(control: HWND, selection: Selection) -> (COLORREF, COLORREF) {
    // SAFETY: GetFocus only reads this thread's focus.
    if unsafe { GetFocus() } == control {
        (selection.fill, selection.text)
    } else {
        (selection.muted, selection.muted_text)
    }
}

fn fill_rect(dc: HDC, rect: &RECT, color: COLORREF) {
    // SAFETY: The DC belongs to the current paint cycle; DC_BRUSH is a stock object.
    unsafe {
        let previous = SetDCBrushColor(dc, color);
        FillRect(dc, rect, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, previous);
    }
}

fn frame_rect(dc: HDC, rect: &RECT, color: COLORREF) {
    // SAFETY: The DC belongs to the current paint cycle; DC_BRUSH is a stock object.
    unsafe {
        let previous = SetDCBrushColor(dc, color);
        FrameRect(dc, rect, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, previous);
    }
}

/// A Fluent slider: a rounded track, an accent fill up to the thumb and a
/// round thumb with an accent center.
fn slider_draw(details: &NMCUSTOMDRAW, control: HWND, colors: Colors) -> Option<LRESULT> {
    let range = range(control)?;
    Some(match details.dwDrawStage {
        CDDS_PREPAINT => CDRF_NOTIFYITEMDRAW as LRESULT,
        CDDS_ITEMPREPAINT => match details.dwItemSpec as u32 {
            TBCD_CHANNEL => {
                // SAFETY: The DC comes from the trackbar's paint cycle.
                unsafe { paint_slider(control, details.hdc, colors, range) };
                CDRF_SKIPDEFAULT as LRESULT
            }
            // The channel stage draws the thumb; Fluent sliders show no ticks.
            TBCD_THUMB | TBCD_TICS => CDRF_SKIPDEFAULT as LRESULT,
            _ => CDRF_DODEFAULT as LRESULT,
        },
        _ => CDRF_DODEFAULT as LRESULT,
    })
}

unsafe fn paint_slider(control: HWND, dc: HDC, colors: Colors, range: RangeColors) {
    // SAFETY: The trackbar is live and fills the supplied rectangles.
    unsafe {
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut client = RECT::default();
        let mut channel = RECT::default();
        let mut thumb = RECT::default();
        GetClientRect(control, &mut client);
        SendMessageW(
            control,
            TBM_GETCHANNELRECT,
            0,
            (&mut channel as *mut RECT) as LPARAM,
        );
        SendMessageW(
            control,
            TBM_GETTHUMBRECT,
            0,
            (&mut thumb as *mut RECT) as LPARAM,
        );
        let enabled = IsWindowEnabled(control) != 0;
        let pressed = enabled && GetCapture() == control;
        let mut cursor = POINT::default();
        GetCursorPos(&mut cursor);
        ScreenToClient(control, &mut cursor);
        let hot = enabled && PtInRect(&thumb, cursor) != 0;
        let dim = |color| {
            if enabled {
                color
            } else {
                mix(color, colors.background, 45)
            }
        };
        let middle = (channel.top + channel.bottom) / 2;
        let height = dip(4);
        let track = RECT {
            left: channel.left,
            top: middle - height / 2,
            right: channel.right,
            bottom: middle - height / 2 + height,
        };
        let style = GetWindowLongPtrW(control, GWL_STYLE) as u32;
        let mut canvas = Canvas::new(client, colors.background);
        let round = height as f32 / 2.0;
        canvas.fill(track, round, dim(range.track));
        canvas.fill(
            slider_fill(track, thumb, style & TBS_REVERSED != 0),
            round,
            dim(range.fill),
        );
        let size = dip(20).min(client.bottom - client.top);
        let center = (thumb.left + thumb.right) / 2;
        let knob = RECT {
            left: center - size / 2,
            top: middle - size / 2,
            right: center - size / 2 + size,
            bottom: middle - size / 2 + size,
        };
        let radius = size as f32 / 2.0;
        canvas.fill(knob, radius, dim(range.thumb));
        canvas.ring(knob, radius, dip(1).max(1) as f32, dim(range.track));
        let dot = dip(if pressed {
            8
        } else if hot {
            12
        } else {
            10
        });
        let inner = RECT {
            left: center - dot / 2,
            top: middle - dot / 2,
            right: center - dot / 2 + dot,
            bottom: middle - dot / 2 + dot,
        };
        canvas.fill(inner, dot as f32 / 2.0, dim(range.fill));
        blit(dc, &canvas);
    }
}

pub(crate) enum ButtonPaint {
    Accent((AccentButton, bool)),
    Disabled((ButtonFace, bool)),
}

/// A Fluent push button over the native BUTTON: 4 DIP corners, accent or
/// disabled fill, centered icon and text, and an inner focus ring.
unsafe fn paint_button(control: HWND, details: &NMCUSTOMDRAW, colors: Colors, face: ButtonPaint) {
    // SAFETY: The DC and rectangle come from the button's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let state = SendMessageW(control, BM_GETSTATE, 0, 0) as u32;
        let item = details.uItemState;
        let pressed = state & BST_PUSHED != 0 || item & CDIS_SELECTED != 0;
        let hot = state & BST_HOT != 0 || item & CDIS_HOT != 0;
        let (fill, border, text, rtl) = match face {
            ButtonPaint::Accent((accent, rtl)) => (
                if pressed {
                    accent.pressed
                } else if hot {
                    accent.hover
                } else {
                    accent.fill
                },
                None,
                accent.text,
                rtl,
            ),
            ButtonPaint::Disabled((face, rtl)) => (face.fill, Some(face.border), face.text, rtl),
        };
        let mut canvas = Canvas::new(rect, colors.background);
        let mut shape = rect;
        InflateRect(&mut shape, -1, -1);
        let radius = dip(4) as f32;
        let stroke = dip(1).max(1) as f32;
        canvas.fill(shape, radius, fill);
        if let Some(border) = border {
            canvas.ring(shape, radius, stroke, border);
        }
        if item & CDIS_FOCUS != 0 && focus_cues(control) {
            let inset = dip(2) + 1;
            let mut ring = shape;
            InflateRect(&mut ring, -inset, -inset);
            canvas.ring(ring, (radius - inset as f32).max(1.0), stroke, text);
        }
        blit(dc, &canvas);
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let caption = wide(&window_text(control));
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        if rtl {
            format |= DT_RTLREADING;
        }
        let mut measured = rect;
        crate::native::draw_text(
            dc,
            caption.as_ptr(),
            -1,
            &mut measured,
            format | DT_CALCRECT,
        );
        let text_width = if caption.len() > 1 {
            measured.right - measured.left
        } else {
            0
        };
        let mut images = BUTTON_IMAGELIST::default();
        SendMessageW(
            control,
            BCM_GETIMAGELIST,
            0,
            (&mut images as *mut BUTTON_IMAGELIST) as LPARAM,
        );
        let (mut icon_width, mut icon_height) = (0, 0);
        if images.himl != 0 {
            ImageList_GetIconSize(images.himl, &mut icon_width, &mut icon_height);
        }
        let gap = if icon_width > 0 && text_width > 0 {
            dip(6)
        } else {
            0
        };
        let total = icon_width + gap + text_width;
        let mut left = rect.left + (rect.right - rect.left - total) / 2;
        // A mirrored DC flips the layout; otherwise right to left puts the
        // icon after the text.
        let mirrored = GetLayout(dc) & LAYOUT_RTL != 0;
        let icon_first = !rtl || mirrored;
        if icon_width > 0 {
            let x = if icon_first {
                left
            } else {
                left + text_width + gap
            };
            let y = rect.top + (rect.bottom - rect.top - icon_height) / 2;
            let blend = if matches!(face, ButtonPaint::Disabled(_)) {
                ILD_BLEND50
            } else {
                0
            };
            ImageList_Draw(images.himl, 0, dc, x, y, ILD_TRANSPARENT | blend);
            if icon_first {
                left += icon_width + gap;
            }
        }
        if text_width > 0 {
            let mut text_rect = RECT {
                left,
                right: (left + text_width).min(rect.right),
                ..rect
            };
            crate::native::draw_text(dc, caption.as_ptr(), -1, &mut text_rect, format);
        }
        RestoreDC(dc, saved);
    }
}

/// Paint a progress bar's track and accent fill, or a sweeping segment
/// for a marquee. Contrast themes and the light system palette keep the
/// native bar.
pub(crate) fn attach_progress(hwnd: HWND) {
    // SAFETY: The callback is static and the HWND belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(progress_proc), 0x7072, 0) };
}

unsafe extern "system" fn progress_proc(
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
            RemoveWindowSubclass(hwnd, Some(progress_proc), id);
        } else if let Some(range) = range(hwnd) {
            match message {
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, |target| paint_progress(hwnd, target, range));
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_progress(hwnd, wparam as HDC, range);
                    return 0;
                }
                WM_TIMER => {
                    // The native marquee timer advances our segment too.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & PBS_MARQUEE != 0 {
                        crate::native::invalidate(hwnd, false);
                    }
                    return result;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_progress(hwnd: HWND, dc: HDC, range: RangeColors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The progress bar is live on this thread.
    unsafe {
        let background = inherited_colors(hwnd).map_or(0x00ff_ffff, |colors| colors.background);
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        let middle = (client.top + client.bottom) / 2;
        let band = |height: i32| {
            let height = height.min(client.bottom - client.top).max(1);
            RECT {
                left: client.left,
                top: middle - height / 2,
                right: client.right,
                bottom: middle - height / 2 + height,
            }
        };
        let track = band(dip(2));
        let bar = band(dip(4));
        let marquee = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & PBS_MARQUEE != 0;
        let position = (!marquee).then(|| {
            let low = SendMessageW(hwnd, PBM_GETRANGE, 1, 0) as i32;
            let high = SendMessageW(hwnd, PBM_GETRANGE, 0, 0) as i32;
            let position = SendMessageW(hwnd, PBM_GETPOS, 0, 0) as i32;
            (position - low, high - low)
        });
        let mut canvas = Canvas::new(client, background);
        canvas.fill(track, track.bottom as f32, range.track);
        let fill = progress_fill(bar, position, GetTickCount64());
        canvas.fill(fill, (bar.bottom - bar.top) as f32 / 2.0, range.fill);
        blit(dc, &canvas);
    }
}

/// Column headers in palette colors: a flat fill, dividers, aligned text
/// and a sort chevron.
unsafe fn header_draw(details: &NMCUSTOMDRAW) -> Option<LRESULT> {
    let header = details.hdr.hwndFrom;
    let (colors, rtl) = header_colors(header)?;
    let dc = details.hdc;
    let dpi = dpi(header);
    let dip = |value| crate::layout::scale(dpi, value);
    // SAFETY: The DC and rectangles come from the header's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        match details.dwDrawStage {
            CDDS_PREPAINT => {
                fill_rect(dc, &details.rc, colors.fill);
                let rule = RECT {
                    top: details.rc.bottom - 1,
                    ..details.rc
                };
                fill_rect(dc, &rule, colors.line);
                Some((CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT) as LRESULT)
            }
            CDDS_POSTPAINT => {
                // The header fills the space past its last column itself.
                let count = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
                let mut end = details.rc.left;
                for index in 0..count {
                    let mut item = RECT::default();
                    if SendMessageW(
                        header,
                        HDM_GETITEMRECT,
                        index,
                        (&mut item as *mut RECT) as LPARAM,
                    ) != 0
                    {
                        end = end.max(item.right);
                    }
                }
                if end < details.rc.right {
                    let rest = RECT {
                        left: end,
                        bottom: details.rc.bottom - 1,
                        ..details.rc
                    };
                    fill_rect(dc, &rest, colors.fill);
                }
                Some(CDRF_DODEFAULT as LRESULT)
            }
            CDDS_ITEMPREPAINT => {
                let rect = details.rc;
                let item = details.uItemState;
                let fill = if item & CDIS_SELECTED != 0 {
                    mix(colors.fill, colors.text, 14)
                } else if item & CDIS_HOT != 0 {
                    mix(colors.fill, colors.text, 7)
                } else {
                    colors.fill
                };
                fill_rect(
                    dc,
                    &RECT {
                        bottom: rect.bottom - 1,
                        ..rect
                    },
                    fill,
                );
                let divider = RECT {
                    left: rect.right - 1,
                    top: rect.top + dip(4),
                    right: rect.right,
                    bottom: rect.bottom - dip(4),
                };
                fill_rect(dc, &divider, colors.line);
                let mut text = [0u16; 260];
                let mut info = HDITEMW {
                    mask: HDI_TEXT | HDI_FORMAT,
                    pszText: text.as_mut_ptr(),
                    cchTextMax: text.len() as i32,
                    ..HDITEMW::default()
                };
                SendMessageW(
                    header,
                    HDM_GETITEMW,
                    details.dwItemSpec,
                    (&mut info as *mut HDITEMW) as LPARAM,
                );
                let saved = SaveDC(dc);
                let font = SendMessageW(header, WM_GETFONT, 0, 0) as HFONT;
                if !font.is_null() {
                    SelectObject(dc, font);
                }
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, colors.text);
                let format = info.fmt;
                let mut format_flags = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                format_flags |= if format & HDF_CENTER != 0 {
                    DT_CENTER
                } else if format & HDF_RIGHT != 0 {
                    DT_RIGHT
                } else {
                    DT_LEFT
                };
                if rtl {
                    format_flags |= DT_RTLREADING;
                }
                let mut label = RECT {
                    left: rect.left + dip(8),
                    right: rect.right - dip(8),
                    ..rect
                };
                crate::native::draw_text(dc, text.as_ptr(), -1, &mut label, format_flags);
                if format & (HDF_SORTUP | HDF_SORTDOWN) != 0 {
                    // A small chevron centered above the label, as in Explorer.
                    let center = (rect.left + rect.right) / 2;
                    let (width, height) = (dip(4), dip(2).max(2));
                    let top = rect.top + dip(1);
                    let up = format & HDF_SORTUP != 0;
                    let (tip, base) = if up {
                        (top, top + height)
                    } else {
                        (top + height, top)
                    };
                    let previous = SelectObject(dc, GetStockObject(DC_PEN));
                    let previous_color = SetDCPenColor(dc, colors.text);
                    let points = [
                        POINT {
                            x: center - width,
                            y: base,
                        },
                        POINT { x: center, y: tip },
                        POINT {
                            x: center + width + 1,
                            y: base + if up { 1 } else { -1 },
                        },
                    ];
                    Polyline(dc, points.as_ptr(), points.len() as i32);
                    SetDCPenColor(dc, previous_color);
                    SelectObject(dc, previous);
                }
                RestoreDC(dc, saved);
                Some(CDRF_SKIPDEFAULT as LRESULT)
            }
            _ => Some(CDRF_DODEFAULT as LRESULT),
        }
    }
}

/// Owner-drawn list boxes and dropdowns: palette colors, the accent or
/// system selection and a focus rectangle.
pub(crate) fn draw_item(lparam: LPARAM) -> Option<LRESULT> {
    // SAFETY: The caller checked WM_DRAWITEM, so lparam is a DRAWITEMSTRUCT.
    let item = unsafe { &*(lparam as *const DRAWITEMSTRUCT) };
    if item.CtlType != ODT_LISTBOX && item.CtlType != ODT_COMBOBOX {
        return None;
    }
    let control = item.hwndItem;
    let combo = item.CtlType == ODT_COMBOBOX;
    // SAFETY: GetSysColor has no preconditions.
    let system = |index| unsafe { GetSysColor(index) };
    let colors = inherited_colors(control);
    let (background, foreground) = colors
        .map_or((system(COLOR_WINDOW), system(COLOR_WINDOWTEXT)), |colors| {
            (colors.background, colors.foreground)
        });
    let state = item.itemState;
    let field = state & ODS_COMBOBOXEDIT != 0;
    let selected = state & ODS_SELECTED != 0;
    let disabled = state & ODS_DISABLED != 0;
    let accent = selection(control);
    let (fill, text) = if selected && !disabled {
        match accent {
            // An open dropdown always has the keyboard.
            Some(colors) if combo => (colors.fill, colors.text),
            Some(colors) => selected_colors(control, colors),
            None => (system(COLOR_HIGHLIGHT), system(COLOR_HIGHLIGHTTEXT)),
        }
    } else if disabled {
        let gray = if colors.is_some_and(|colors| colors.custom()) {
            mix(foreground, background, 45)
        } else {
            system(COLOR_GRAYTEXT)
        };
        (background, gray)
    } else {
        (background, foreground)
    };
    let dc = item.hDC;
    let rect = item.rcItem;
    let dpi = dpi(control);
    // SAFETY: The DC belongs to this owner-draw call; the text buffer is
    // sized from the control's reported length.
    unsafe {
        // The themed dropdown face shows through an unselected field.
        if !(field && !selected) {
            fill_rect(dc, &rect, fill);
        }
        if item.itemID != u32::MAX {
            let (length, read) = if combo {
                (CB_GETLBTEXTLEN, CB_GETLBTEXT)
            } else {
                (LB_GETTEXTLEN, LB_GETTEXT)
            };
            let len = SendMessageW(control, length, item.itemID as usize, 0);
            if len > 0 {
                let mut buffer = vec![0u16; len as usize + 1];
                SendMessageW(
                    control,
                    read,
                    item.itemID as usize,
                    buffer.as_mut_ptr() as LPARAM,
                );
                let style = GetWindowLongPtrW(control, GWL_EXSTYLE) as u32;
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                if style & WS_EX_RTLREADING != 0 {
                    format |= DT_RTLREADING;
                }
                if style & WS_EX_RIGHT != 0 {
                    format |= DT_RIGHT;
                }
                let pad = crate::layout::scale(dpi, if combo { 4 } else { 3 });
                let mut text_rect = RECT {
                    left: rect.left + pad,
                    right: rect.right - pad,
                    ..rect
                };
                let saved = SaveDC(dc);
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, text);
                crate::native::draw_text(dc, buffer.as_ptr(), -1, &mut text_rect, format);
                RestoreDC(dc, saved);
            }
        }
        if state & ODS_FOCUS != 0 && state & ODS_NOFOCUSRECT == 0 {
            SetTextColor(dc, text);
            SetBkColor(dc, fill);
            DrawFocusRect(dc, &rect);
        }
    }
    Some(1)
}

/// Owner-drawn rows keep the native heights for the font: rows as tall as
/// the text and a dropdown field two pixels taller.
pub(crate) fn owner_draw_heights(hwnd: HWND, font: HFONT, combo: bool) {
    // SAFETY: The control is live on this thread; the DC and font selection
    // are restored before returning.
    unsafe {
        let dc = GetDC(hwnd);
        if dc.is_null() {
            return;
        }
        let previous = SelectObject(dc, font);
        let mut metrics = TEXTMETRICW::default();
        GetTextMetricsW(dc, &mut metrics);
        SelectObject(dc, previous);
        ReleaseDC(hwnd, dc);
        let row = metrics.tmHeight.max(1) as LPARAM;
        if combo {
            SendMessageW(hwnd, CB_SETITEMHEIGHT, usize::MAX, row + 2);
            SendMessageW(hwnd, CB_SETITEMHEIGHT, 0, row);
        } else {
            SendMessageW(hwnd, LB_SETITEMHEIGHT, 0, row);
        }
    }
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
            clear_props(hwnd);
            RemoveWindowSubclass(hwnd, Some(painter), id);
        } else if !matches!(
            message,
            WM_NOTIFY | WM_NCPAINT | WM_PAINT | WM_PRINTCLIENT | WM_PRINT | WM_ERASEBKGND
        ) {
            // Mouse, keyboard and list messages pass straight through.
        } else if message == WM_NOTIFY
            && lparam != 0
            && (*(lparam as *const NMHDR)).code == NM_CUSTOMDRAW
            && let Some(result) = header_draw(&*(lparam as *const NMCUSTOMDRAW))
        {
            // List view headers notify the list view, not the window.
            return result;
        } else if let Some(colors) = colors(hwnd) {
            let class = class_of(hwnd);
            // Group boxes leave their interior unpainted, so they are
            // filled in both schemes. Status bars and tabs only when dark.
            let group = class == Class::Button;
            let painted = group || (colors.custom() && matches!(class, Class::Status | Class::Tab));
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
                    crate::work::touch(crate::work::Op::NcPaint, hwnd as usize);
                    DefSubclassProc(hwnd, message, wparam, lparam);
                    let dc = GetWindowDC(hwnd);
                    if !dc.is_null() {
                        paint_edge(hwnd, dc, colors);
                        ReleaseDC(hwnd, dc);
                    }
                    return 0;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && class == Class::ListView => {
                    // The dark list theme rules every column after custom
                    // draw ends, so render first and then erase the rules.
                    let render = |dc: HDC| {
                        DefSubclassProc(
                            hwnd,
                            WM_PRINTCLIENT,
                            dc as WPARAM,
                            (PRF_CLIENT | PRF_ERASEBKGND) as LPARAM,
                        );
                        erase_column_lines(
                            hwnd,
                            dc,
                            colors.background,
                            selection(hwnd).map(|selection| selected_colors(hwnd, selection).0),
                        );
                    };
                    if message == WM_PAINT {
                        let mut paint = PAINTSTRUCT::default();
                        let dc = BeginPaint(hwnd, &mut paint);
                        buffered(hwnd, dc, render);
                        EndPaint(hwnd, &paint);
                    } else {
                        render(wparam as HDC);
                    }
                    return 0;
                }
                WM_PRINT if colors.dark && !painted && lparam & PRF_NONCLIENT as LPARAM != 0 => {
                    // Captures print the frame without WM_NCPAINT.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    paint_edge(hwnd, wparam as HDC, colors);
                    return result;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && colors.field && disabled_edit(hwnd) => {
                    if message == WM_PAINT {
                        let mut paint = PAINTSTRUCT::default();
                        let dc = BeginPaint(hwnd, &mut paint);
                        buffered(hwnd, dc, |target| paint_disabled_edit(hwnd, target, colors));
                        EndPaint(hwnd, &paint);
                    } else {
                        paint_disabled_edit(hwnd, wparam as HDC, colors);
                    }
                    return 0;
                }
                _ if !painted => {}
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, draw);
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
        let line_color = mix(colors.background, colors.foreground, 35);
        let class = class_of(hwnd);
        if class == Class::Tab {
            paint_tabs(hwnd, dc, colors, client, line_color);
        } else if class == Class::Status {
            FillRect(dc, &client, colors.brush);
            let top = RECT {
                bottom: client.top + 1,
                ..client
            };
            fill_rect(dc, &top, line_color);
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
                    fill_rect(dc, &divider, line_color);
                }
                rect.left += 6;
                rect.right -= 4;
                crate::native::draw_text(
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
            crate::native::draw_text(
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
            frame_rect(dc, &frame, line_color);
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
                crate::native::draw_text(
                    dc,
                    caption.as_ptr(),
                    -1,
                    &mut label,
                    DT_SINGLELINE | DT_NOPREFIX,
                );
            }
        }
        RestoreDC(dc, saved);
    }
}

const STATUS_CLASS: &str = "msctls_statusbar32";
const TAB_CLASS: &str = "SysTabControl32";
const BUTTON_CLASS: &str = "Button";

/// Replace the light sunken client edge with a flat outline, on a DC
/// whose origin is the window's top-left corner.
unsafe fn paint_edge(hwnd: HWND, dc: HDC, colors: Colors) {
    // SAFETY: The DC is live for this paint cycle; DC_BRUSH is a stock object.
    unsafe {
        if dc.is_null() || GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_CLIENTEDGE == 0 {
            return;
        }
        let mut rect = RECT::default();
        GetWindowRect(hwnd, &mut rect);
        OffsetRect(&mut rect, -rect.left, -rect.top);
        frame_rect(dc, &rect, mix(colors.background, colors.foreground, 35));
        InflateRect(&mut rect, -1, -1);
        FrameRect(dc, &rect, colors.brush);
    }
}

/// A disabled single-line edit, whose text Windows always draws in the
/// system gray, which barely shows on dark fields.
fn disabled_edit(hwnd: HWND) -> bool {
    // SAFETY: The HWND is live on this thread.
    unsafe {
        IsWindowEnabled(hwnd) == 0
            && GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & ES_MULTILINE as u32 == 0
            && class_of(hwnd) == Class::Edit
    }
}

unsafe fn paint_disabled_edit(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC is this edit's paint or print DC; objects are restored.
    unsafe {
        // Disabled fields sit on the window background, as WM_CTLCOLORSTATIC
        // answers for them.
        let window = colors_of_root(hwnd).unwrap_or(colors);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        fill_rect(dc, &client, window.background);
        let mut text_rect = RECT::default();
        SendMessageW(hwnd, EM_GETRECT, 0, (&mut text_rect as *mut RECT) as LPARAM);
        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, mix(window.foreground, window.background, 40));
        let mut format = DT_SINGLELINE | DT_NOPREFIX | DT_EDITCONTROL | DT_END_ELLIPSIS;
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
        if style & ES_RIGHT as u32 != 0 {
            format |= DT_RIGHT;
        } else if style & ES_CENTER as u32 != 0 {
            format |= DT_CENTER;
        }
        if GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0 {
            format |= DT_RTLREADING;
        }
        let text = wide(&window_text(hwnd));
        crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        RestoreDC(dc, saved);
    }
}

fn colors_of_root(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetAncestor only reads the window hierarchy.
    colors(unsafe { GetAncestor(hwnd, GA_ROOT) })
}

unsafe fn paint_tabs(hwnd: HWND, dc: HDC, colors: Colors, client: RECT, line_color: COLORREF) {
    // SAFETY: The tab control is live and fills the supplied buffers.
    unsafe {
        FillRect(dc, &client, colors.brush);
        let count = SendMessageW(hwnd, TCM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let selected = SendMessageW(hwnd, TCM_GETCURSEL, 0, 0);
        let fill_color = mix(colors.background, colors.foreground, 12);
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
                fill_rect(dc, &rect, fill_color);
                frame_rect(dc, &rect, line_color);
            }
            crate::native::draw_text(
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
        fill_rect(dc, &rule, line_color);
    }
}

/// Solid brushes shared by one surface, keyed by color.
#[derive(Default)]
pub(crate) struct Brushes {
    brushes: BTreeMap<COLORREF, HBRUSH>,
    /// The colours asked for since `begin`.
    used: BTreeSet<COLORREF>,
}

impl Brushes {
    /// Start a full restyle, after which `sweep` keeps only the brushes it
    /// asked for. Restyling one control between sweeps keeps every brush.
    pub(crate) fn begin(&mut self) {
        self.used.clear();
    }

    pub(crate) fn get(&mut self, color: COLORREF) -> HBRUSH {
        self.used.insert(color);
        // SAFETY: GDI owns the brush until Brushes deletes it.
        *self
            .brushes
            .entry(color)
            .or_insert_with(|| crate::native::create_solid_brush(color))
    }

    /// Delete brushes no control asked for since the last sweep.
    pub(crate) fn sweep(&mut self) {
        let used = std::mem::take(&mut self.used);
        self.brushes.retain(|color, brush| {
            let keep = used.contains(color);
            if !keep {
                // SAFETY: No control property references an unused brush.
                crate::native::delete_object(*brush);
            }
            keep
        });
    }
}

impl Drop for Brushes {
    fn drop(&mut self) {
        for brush in self.brushes.values() {
            // SAFETY: The surface is being torn down with its controls.
            crate::native::delete_object(*brush);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::core::w;

    // paint-7: the field painter and custom draw read the class name into
    // a new String on every message and every NM_CUSTOMDRAW stage. Before:
    // 1000 mouse moves to a painted edit and 1000 custom-draw stages from
    // a list cost class-name=2000. Now one read per class.
    #[test]
    fn paint_and_notify_paths_read_each_class_name_once() {
        crate::window::register_test_class();
        let window = crate::window::create_window("classes").unwrap();
        let child = |class| {
            crate::win32::child(window.0, std::ptr::null_mut(), 0, class, WS_VISIBLE).unwrap()
        };
        let edit = child(w!("Edit"));
        let list = child(w!("SysListView32"));
        attach_painter(edit);
        let ((), work) = crate::work::measure(|| {
            for _ in 0..1000 {
                // SAFETY: A plain message to a live child on this thread.
                unsafe { SendMessageW(edit, WM_MOUSEMOVE, 0, 0) };
                let mut details = NMCUSTOMDRAW::default();
                details.hdr.hwndFrom = list;
                details.hdr.code = NM_CUSTOMDRAW;
                details.dwDrawStage = CDDS_PREPAINT;
                custom_draw(std::ptr::from_mut(&mut details) as LPARAM);
            }
        });
        assert!(work.get(crate::work::Op::ClassName) <= 2, "{work}");
        assert_eq!(class_of(edit), Class::Edit);
        assert_eq!(class_of(list), Class::ListView);
        assert_eq!(class_of(window.0), Class::Other);
    }
}
