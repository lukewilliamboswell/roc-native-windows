//! DWM window framing and uxtheme dark-mode control styling.

use super::props::{BORDER_CORNERS, CAPTION, pair, set_pair};
use super::*;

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
pub(super) struct UxTheme {
    set_window_theme: Option<SetWindowThemeFn>,
    pub(super) open: Option<OpenThemeDataFn>,
    pub(super) close: Option<CloseThemeDataFn>,
    pub(super) draw_background: Option<DrawThemeBackgroundFn>,
    pub(super) part_size: Option<GetThemePartSizeFn>,
    set_preferred_app_mode: Option<SetPreferredAppModeFn>,
    allow_dark_mode_for_window: Option<AllowDarkModeForWindowFn>,
    refresh_policy: Option<VoidFn>,
    flush_menu_themes: Option<VoidFn>,
}

pub(super) fn uxtheme() -> &'static UxTheme {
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
    super::paint::clear_button_themes();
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
        palette.high_contrast(),
        palette.rtl(),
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
    let border = palette.border_dwm();
    let corners = palette.corners_dwm();
    let border_kind = if border == DWMWA_COLOR_DEFAULT {
        1usize
    } else if border == DWMWA_COLOR_NONE {
        2usize
    } else {
        0usize
    };
    let (old_border, old_corners) = pair(window, BORDER_CORNERS).map_or(
        (DWMWA_COLOR_DEFAULT, DWMWCP_DEFAULT as u32),
        |(b, c, flags)| {
            let decoded_border = match flags & 3 {
                1 => DWMWA_COLOR_DEFAULT,
                2 => DWMWA_COLOR_NONE,
                _ => b,
            };
            (decoded_border, c)
        },
    );
    if old_border != border || old_corners != corners {
        set_pair(window, BORDER_CORNERS, Some((border, corners)), border_kind);
        if old_border != border {
            set_dword(window, DWMWA_BORDER_COLOR, border);
        }
        if old_corners != corners {
            set_dword(window, DWMWA_WINDOW_CORNER_PREFERENCE, corners);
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
