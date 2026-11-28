use crate::Result;

/// Which color scheme a window asks for before contrast themes apply.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Scheme {
    #[default]
    FollowSystem,
    Light,
    Dark,
}

/// App-supplied base colors for one scheme, as Win32 COLORREF values.
/// Only the Windows palette reads them; portable builds only parse.
#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Tokens {
    pub(crate) window: u32,
    pub(crate) surface: u32,
    pub(crate) text: u32,
}

#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Caption {
    #[default]
    System,
    Accent,
    Custom(u32),
}

/// The decoded `appearance` attribute of `Ui.window`.
///
/// The wire form is `scheme;accent;palette;caption`. Each field is `system`
/// or a value: `light` or `dark`; `r,g,b`; six `/`-separated `r,g,b` colors
/// for the light window, surface and text, then the dark ones; and `accent`
/// or `r,g,b`. An empty attribute means every field follows the system.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Appearance {
    pub(crate) scheme: Scheme,
    pub(crate) accent: Option<u32>,
    pub(crate) palette: Option<[Tokens; 2]>,
    pub(crate) caption: Caption,
}

impl Appearance {
    pub(crate) fn parse(value: &str) -> Result<Self> {
        if value.is_empty() {
            return Ok(Self::default());
        }
        let [scheme, accent, palette, caption] = value.split(';').collect::<Vec<_>>()[..] else {
            return Err("a window appearance needs scheme, accent, palette and caption".into());
        };
        let scheme = match scheme {
            "system" => Scheme::FollowSystem,
            "light" => Scheme::Light,
            "dark" => Scheme::Dark,
            _ => return Err(format!("unknown window scheme {scheme:?}")),
        };
        let accent = match accent {
            "system" => None,
            color => Some(rgb(color)?),
        };
        let palette = match palette {
            "system" => None,
            colors => {
                let colors = colors.split('/').map(rgb).collect::<Result<Vec<_>>>()?;
                let [lw, ls, lt, dw, ds, dt] = colors[..] else {
                    return Err("a custom palette needs six colors".into());
                };
                Some([
                    Tokens {
                        window: lw,
                        surface: ls,
                        text: lt,
                    },
                    Tokens {
                        window: dw,
                        surface: ds,
                        text: dt,
                    },
                ])
            }
        };
        let caption = match caption {
            "system" => Caption::System,
            "accent" => Caption::Accent,
            color => Caption::Custom(rgb(color)?),
        };
        Ok(Self {
            scheme,
            accent,
            palette,
            caption,
        })
    }
}

/// Parse `r,g,b` decimal channels into a COLORREF.
fn rgb(value: &str) -> Result<u32> {
    let channels = value
        .split(',')
        .map(str::parse::<u8>)
        .collect::<std::result::Result<Vec<_>, _>>()
        .map_err(|_| format!("invalid appearance color {value:?}"))?;
    let [red, green, blue] = channels[..] else {
        return Err("an appearance color requires red, green and blue".into());
    };
    Ok(u32::from_le_bytes([red, green, blue, 0]))
}

#[cfg(test)]
mod appearance_tests {
    use super::*;

    #[test]
    fn empty_and_system_words_follow_the_system() {
        assert_eq!(Appearance::parse("").unwrap(), Appearance::default());
        assert_eq!(
            Appearance::parse("system;system;system;system").unwrap(),
            Appearance::default()
        );
    }

    #[test]
    fn parses_every_field() {
        let appearance =
            Appearance::parse("dark;1,2,3;9,9,9/9,0,0/0,0,9/8,8,8/8,0,0/0,0,8;4,5,6").unwrap();
        assert_eq!(appearance.scheme, Scheme::Dark);
        assert_eq!(appearance.accent, Some(0x0003_0201));
        let [light, dark] = appearance.palette.unwrap();
        assert_eq!(
            light,
            Tokens {
                window: 0x0009_0909,
                surface: 0x0000_0009,
                text: 0x0009_0000
            }
        );
        assert_eq!(dark.window, 0x0008_0808);
        assert_eq!(appearance.caption, Caption::Custom(0x0006_0504));
        assert_eq!(
            Appearance::parse("light;system;system;accent")
                .unwrap()
                .caption,
            Caption::Accent
        );
    }

    #[test]
    fn rejects_malformed_appearance() {
        for bad in [
            "dark",
            "dusk;system;system;system",
            "light;1,2;system;system",
            "light;1,2,300;system;system",
            "light;system;1,2,3/4,5,6;system",
            "light;system;system;system;extra",
            "light;system;system;teal",
        ] {
            assert!(Appearance::parse(bad).is_err(), "{bad}");
        }
    }
}

#[cfg(windows)]
pub(crate) mod native {
    use super::{Appearance, Caption, Scheme};
    use crate::Result;
    use crate::view::{wide, window_text};
    use std::ptr::null;
    use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows_sys::Win32::Globalization::{GetLocaleInfoEx, LOCALE_IREADINGLAYOUT};
    use windows_sys::Win32::Graphics::Dwm::DwmGetColorizationColor;
    use windows_sys::Win32::Graphics::Gdi::*;
    use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
    use windows_sys::Win32::UI::HiDpi::SystemParametersInfoForDpi;
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::*;

    #[derive(Clone, Copy, Default, PartialEq, Eq)]
    pub(crate) enum FontRole {
        #[default]
        Body,
        Caption,
        Heading,
        Title,
        Display,
        Monospace,
    }

    impl FontRole {
        const ALL: [Self; 6] = [
            Self::Body,
            Self::Caption,
            Self::Heading,
            Self::Title,
            Self::Display,
            Self::Monospace,
        ];

        pub(crate) fn read(value: &str) -> Self {
            match value {
                "caption" => Self::Caption,
                "heading" => Self::Heading,
                "title" => Self::Title,
                "display" => Self::Display,
                "monospace" => Self::Monospace,
                _ => Self::Body,
            }
        }

        fn metrics(self, mut font: LOGFONTW) -> LOGFONTW {
            let size = match self {
                Self::Caption => 90,
                Self::Heading => 122,
                Self::Title => 166,
                Self::Display => 280,
                _ => 100,
            };
            font.lfHeight = font.lfHeight * size / 100;
            if matches!(self, Self::Heading | Self::Title | Self::Display) {
                font.lfWeight = font.lfWeight.max(FW_SEMIBOLD as i32);
            }
            if self == Self::Monospace {
                font.lfPitchAndFamily = FIXED_PITCH;
                font.lfFaceName = [0; 32];
                let name = wide("Consolas");
                font.lfFaceName[..name.len()].copy_from_slice(&name);
            }
            font
        }
    }

    pub(crate) struct Fonts {
        handles: Vec<HFONT>,
        message_font: LOGFONTW,
    }

    impl Fonts {
        pub(crate) fn new(dpi: u32, text_scale: f64) -> Result<Self> {
            let mut metrics = NONCLIENTMETRICSW {
                cbSize: std::mem::size_of::<NONCLIENTMETRICSW>() as u32,
                ..NONCLIENTMETRICSW::default()
            };

            // SAFETY: The struct size matches the Win32 API and each font is owned by Fonts.
            unsafe {
                if SystemParametersInfoForDpi(
                    SPI_GETNONCLIENTMETRICS,
                    metrics.cbSize,
                    (&mut metrics as *mut NONCLIENTMETRICSW).cast(),
                    0,
                    dpi,
                ) == 0
                {
                    return Err(format!(
                        "cannot read Windows message font: {}",
                        std::io::Error::last_os_error()
                    ));
                }
                metrics.lfMessageFont.lfHeight =
                    (f64::from(metrics.lfMessageFont.lfHeight) * text_scale).round() as i32;
            }
            let mut fonts = Self {
                handles: Vec::with_capacity(FontRole::ALL.len()),
                message_font: metrics.lfMessageFont,
            };
            for role in FontRole::ALL {
                // SAFETY: GDI reads the role-specific logical metrics synchronously.
                unsafe {
                    let font = CreateFontIndirectW(&role.metrics(metrics.lfMessageFont));
                    if font.is_null() {
                        return Err(format!(
                            "cannot create Windows message font: {}",
                            std::io::Error::last_os_error()
                        ));
                    }
                    fonts.handles.push(font);
                }
            }
            Ok(fonts)
        }

        pub(crate) fn get(&self, role: FontRole) -> HFONT {
            self.handles[role as usize]
        }

        pub(crate) fn packaged_metrics(&self, role: FontRole) -> LOGFONTW {
            role.metrics(self.message_font)
        }
    }

    impl Drop for Fonts {
        fn drop(&mut self) {
            for &font in &self.handles {
                // SAFETY: The callers have discarded all views, or selected the new fonts.
                unsafe { DeleteObject(font) };
            }
        }
    }

    pub(crate) struct Palette {
        background: COLORREF,
        foreground: COLORREF,
        surface: COLORREF,
        accent: COLORREF,
        caption: Option<COLORREF>,
        high_contrast: bool,
        dark: bool,
        rtl: bool,
    }

    /// Fluent's dark window, layer and text colors.
    const DARK: (COLORREF, COLORREF, COLORREF) = (0x0020_2020, 0x00ff_ffff, 0x002b_2b2b);

    impl Palette {
        pub(crate) fn new(appearance: &Appearance, window: HWND) -> Self {
            let mut contrast = HIGHCONTRASTW {
                cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32,
                ..HIGHCONTRASTW::default()
            };
            let mut argb = 0;
            let mut opaque = 0;
            let mut direction = [0; 2];
            // SAFETY: The out pointers reference the documented writable structures.
            unsafe {
                let high_contrast = SystemParametersInfoW(
                    SPI_GETHIGHCONTRAST,
                    contrast.cbSize,
                    (&mut contrast as *mut HIGHCONTRASTW).cast(),
                    0,
                ) != 0
                    && contrast.dwFlags & HCF_HIGHCONTRASTON != 0;
                let accent = appearance.accent.unwrap_or_else(|| {
                    if DwmGetColorizationColor(&mut argb, &mut opaque) >= 0 {
                        let [blue, green, red, _] = argb.to_le_bytes();
                        u32::from_le_bytes([red, green, blue, 0])
                    } else {
                        GetSysColor(COLOR_HIGHLIGHT)
                    }
                });
                GetLocaleInfoEx(null(), LOCALE_IREADINGLAYOUT, direction.as_mut_ptr(), 2);
                let style = GetWindowLongPtrW(window, GWL_EXSTYLE) as u32;
                let dark = !high_contrast
                    && match appearance.scheme {
                        Scheme::Light => false,
                        Scheme::Dark => true,
                        Scheme::FollowSystem => crate::theme::system_dark(),
                    };
                let (background, foreground, surface) =
                    if let (false, Some(tokens)) = (high_contrast, appearance.palette) {
                        let tokens = tokens[usize::from(dark)];
                        (tokens.window, tokens.text, tokens.surface)
                    } else if dark {
                        DARK
                    } else {
                        let (background, foreground) = if style & WS_EX_DLGMODALFRAME != 0 {
                            (COLOR_BTNFACE, COLOR_BTNTEXT)
                        } else {
                            (COLOR_WINDOW, COLOR_WINDOWTEXT)
                        };
                        let background = GetSysColor(background);
                        let foreground = GetSysColor(foreground);
                        (background, foreground, mix(background, foreground, 4))
                    };
                Self {
                    background,
                    foreground,
                    surface,
                    accent,
                    caption: match appearance.caption {
                        _ if high_contrast => None,
                        Caption::System => None,
                        Caption::Accent => Some(accent),
                        Caption::Custom(color) => Some(color),
                    },
                    high_contrast,
                    dark,
                    rtl: direction[0] == b'1' as u16
                        || style & (WS_EX_LAYOUTRTL | WS_EX_RTLREADING) != 0,
                }
            }
        }

        pub(crate) fn background(&self) -> COLORREF {
            self.background
        }

        pub(crate) fn foreground(&self) -> COLORREF {
            self.foreground
        }

        /// Whether controls should use their dark theme classes.
        pub(crate) fn dark(&self) -> bool {
            self.dark
        }

        /// The fill behind editable fields, lists and trees.
        pub(crate) fn field(&self) -> COLORREF {
            if self.dark {
                self.surface
            } else {
                self.background
            }
        }

        /// The title bar color and its readable caption text, if custom.
        pub(crate) fn caption(&self) -> Option<(COLORREF, COLORREF)> {
            self.caption.map(|caption| {
                let ratio = |text| contrast(text, caption);
                let text = if ratio(0x00ff_ffff) >= ratio(0) {
                    0x00ff_ffff
                } else {
                    0
                };
                (caption, text)
            })
        }

        pub(crate) fn panel(&self, tinted: bool, outlined: bool) -> Paint {
            let background = if self.high_contrast {
                self.background
            } else if tinted {
                mix(self.background, self.accent, 13)
            } else {
                self.surface
            };
            let border = if outlined {
                Some(if self.high_contrast {
                    self.foreground
                } else {
                    readable(
                        mix(background, self.foreground, 28),
                        self.foreground,
                        background,
                        3.0,
                    )
                })
            } else {
                None
            };
            Paint {
                background,
                foreground: self.foreground,
                border,
                format: 0,
                panel: true,
            }
        }

        pub(crate) fn text(
            &self,
            background: COLORREF,
            tone: &str,
            align: &str,
            ellipsis: bool,
        ) -> Paint {
            let foreground = if self.high_contrast {
                self.foreground
            } else {
                let preferred = match tone {
                    "secondary" => mix(self.foreground, background, 34),
                    "accent" => self.accent,
                    _ => self.foreground,
                };
                readable(preferred, self.foreground, background, 4.5)
            };
            let horizontal = match align {
                "center" => DT_CENTER,
                "end" if !self.rtl => DT_RIGHT,
                "end" => DT_LEFT,
                _ if self.rtl => DT_RIGHT,
                _ => DT_LEFT,
            };
            let direction = if self.rtl { DT_RTLREADING } else { 0 };
            let lines = if ellipsis {
                DT_END_ELLIPSIS | DT_SINGLELINE
            } else {
                DT_WORDBREAK
            };
            Paint {
                background,
                foreground,
                border: None,
                format: horizontal | direction | lines | DT_NOPREFIX,
                panel: false,
            }
        }
    }

    fn mix(from: COLORREF, toward: COLORREF, percent: u16) -> COLORREF {
        let from = from.to_le_bytes();
        let toward = toward.to_le_bytes();
        u32::from_le_bytes(std::array::from_fn(|index| {
            ((u16::from(from[index]) * (100 - percent) + u16::from(toward[index]) * percent) / 100)
                as u8
        }))
    }

    fn luminance(color: COLORREF) -> f32 {
        let color = color.to_le_bytes();
        [0.2126, 0.7152, 0.0722]
            .into_iter()
            .zip(color)
            .map(|(weight, channel)| {
                let value = f32::from(channel) / 255.0;
                weight
                    * if value <= 0.04045 {
                        value / 12.92
                    } else {
                        ((value + 0.055) / 1.055).powf(2.4)
                    }
            })
            .sum()
    }

    fn contrast(first: COLORREF, second: COLORREF) -> f32 {
        let (first, second) = (luminance(first), luminance(second));
        (first.max(second) + 0.05) / (first.min(second) + 0.05)
    }

    fn readable(
        preferred: COLORREF,
        foreground: COLORREF,
        background: COLORREF,
        minimum: f32,
    ) -> COLORREF {
        let background_luminance = luminance(background);
        let passes = |candidate| {
            let candidate = luminance(candidate);
            (candidate.max(background_luminance) + 0.05)
                / (candidate.min(background_luminance) + 0.05)
                >= minimum
        };
        for percent in (0..=90).step_by(10) {
            let color = mix(preferred, foreground, percent);
            if passes(color) {
                return color;
            }
        }
        if passes(foreground) {
            foreground
        } else if passes(0) {
            0
        } else {
            0x00ff_ffff
        }
    }

    #[derive(Clone, Copy, Default, PartialEq, Eq)]
    pub(crate) struct Paint {
        pub(crate) background: COLORREF,
        foreground: COLORREF,
        border: Option<COLORREF>,
        format: u32,
        panel: bool,
    }

    pub(crate) struct StyledWindow {
        hwnd: HWND,
        paint: Box<Paint>,
    }

    impl StyledWindow {
        pub(crate) fn new(hwnd: HWND, paint: Paint) -> Result<Self> {
            let mut paint = Box::new(paint);
            // SAFETY: The Box address stays live until the subclass is detached.
            if unsafe {
                SetWindowSubclass(
                    hwnd,
                    Some(styled_proc),
                    1,
                    (&mut *paint as *mut Paint) as usize,
                )
            } == 0
            {
                return Err("could not attach native style painter".into());
            }
            Ok(Self { hwnd, paint })
        }

        pub(crate) fn update(&mut self, paint: Paint) {
            if *self.paint != paint {
                *self.paint = paint;
                // SAFETY: The subclass is installed on this UI thread.
                unsafe { InvalidateRect(self.hwnd, null(), 0) };
            }
        }
    }

    impl Drop for StyledWindow {
        fn drop(&mut self) {
            // SAFETY: Removal is idempotent if WM_NCDESTROY already detached the subclass.
            unsafe { RemoveWindowSubclass(self.hwnd, Some(styled_proc), 1) };
        }
    }

    unsafe extern "system" fn styled_proc(
        hwnd: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
        id: usize,
        data: usize,
    ) -> LRESULT {
        // SAFETY: Windows invokes this on the UI thread with valid message payloads.
        unsafe {
            match message {
                WM_NCDESTROY => {
                    RemoveWindowSubclass(hwnd, Some(styled_proc), id);
                }
                WM_NCCALCSIZE if wparam != 0 => {
                    // Text and panel borders depend on the whole client rectangle.
                    // Keep the native frame calculation, then repaint instead of
                    // preserving pixels drawn for the previous size.
                    DefSubclassProc(hwnd, message, wparam, lparam);
                    return WVR_REDRAW as LRESULT;
                }
                WM_ERASEBKGND => return 1,
                WM_NCHITTEST if (*(data as *const Paint)).panel => return HTTRANSPARENT as LRESULT,
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    draw(hwnd, dc, *(data as *const Paint));
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    draw(hwnd, wparam as HDC, *(data as *const Paint));
                    return 0;
                }
                _ => {}
            }
            DefSubclassProc(hwnd, message, wparam, lparam)
        }
    }

    unsafe fn draw(hwnd: HWND, dc: HDC, paint: Paint) {
        if dc.is_null() {
            return;
        }
        // SAFETY: The DC is supplied by Win32 or by the recorder and its selected objects are restored.
        unsafe {
            let mut rect = RECT::default();
            GetClientRect(hwnd, &mut rect);
            let brush = CreateSolidBrush(paint.background);
            if !brush.is_null() {
                FillRect(dc, &rect, brush);
                DeleteObject(brush);
            }
            if let Some(border) = paint.border {
                let brush = CreateSolidBrush(border);
                if !brush.is_null() {
                    FrameRect(dc, &rect, brush);
                    DeleteObject(brush);
                }
            }
            if !paint.panel {
                let prior = SaveDC(dc);
                if prior == 0 {
                    return;
                }
                let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
                if !font.is_null() {
                    SelectObject(dc, font);
                }
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, paint.foreground);
                let text = wide(&window_text(hwnd));
                DrawTextW(dc, text.as_ptr(), -1, &mut rect, paint.format);
                RestoreDC(dc, prior);
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn resizing_a_styled_child_invalidates_its_entire_client_area() {
            use crate::windows::OwnedWindow;
            use windows_sys::core::w;

            // SAFETY: Both HWNDs belong to this thread and the test owns them.
            unsafe {
                let parent = OwnedWindow(CreateWindowExW(
                    WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                    w!("STATIC"),
                    w!(""),
                    WS_POPUP | WS_CLIPCHILDREN,
                    0,
                    0,
                    160,
                    120,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    null(),
                ));
                assert!(!parent.0.is_null());
                let child = OwnedWindow(
                    crate::view::child(parent.0, std::ptr::null_mut(), 0, w!("STATIC"), WS_VISIBLE)
                        .unwrap(),
                );
                let _style = StyledWindow::new(child.0, Paint::default()).unwrap();
                crate::view::position(child.0, HWND_TOP, 0, 0, 100, 80);
                ShowWindow(parent.0, SW_SHOWNOACTIVATE);
                for (width, height) in [(120, 90), (80, 60)] {
                    ValidateRect(child.0, null());
                    crate::view::position(child.0, HWND_TOP, 0, 0, width, height);
                    let region = CreateRectRgn(0, 0, 0, 0);
                    assert!(!region.is_null());
                    let update = GetUpdateRgn(child.0, region, 0);
                    let mut bounds = RECT::default();
                    GetRgnBox(region, &mut bounds);
                    DeleteObject(region);
                    assert_eq!(update, SIMPLEREGION);
                    assert_eq!(
                        (bounds.left, bounds.top, bounds.right, bounds.bottom),
                        (0, 0, width, height)
                    );
                }
            }
        }

        fn palette(tokens: (COLORREF, COLORREF, COLORREF), accent: COLORREF) -> Palette {
            let (background, foreground, surface) = tokens;
            Palette {
                background,
                foreground,
                surface,
                accent,
                caption: Some(accent),
                high_contrast: false,
                dark: luminance(background) < 0.2,
                rtl: false,
            }
        }

        #[test]
        fn text_and_outlines_remain_readable_for_system_and_custom_palettes() {
            let light = (0x00f0_f0f0, 0, mix(0x00f0_f0f0, 0, 4));
            let palettes = [
                DARK,
                light,
                // Warm paper and ink, then its dark counterpart.
                (0x00e4_eff5, 0x0018_212b, 0x00d3_e4ed),
                (0x0016_1a1e, 0x00da_e6ed, 0x001e_242a),
                // App tokens that are themselves too close to read.
                (0x0080_8080, 0x0090_9090, 0x0070_7070),
                (0x0010_1010, 0x0020_2020, 0x0018_1818),
            ];
            for tokens in palettes {
                for accent in [0, 0x00ff_ffff, 0x0000_80ff, 0x0080_00ff] {
                    let palette = palette(tokens, accent);
                    let (_, text) = palette.caption().unwrap();
                    assert!(contrast(text, accent) >= 4.5);
                    for tinted in [false, true] {
                        let panel = palette.panel(tinted, true);
                        if !tinted {
                            assert_eq!(panel.background, tokens.2);
                        }
                        assert!(contrast(panel.border.unwrap(), panel.background) >= 3.0);
                        for background in [panel.background, palette.background, palette.field()] {
                            for tone in ["primary", "secondary", "accent"] {
                                let text = palette.text(background, tone, "", false);
                                assert!(
                                    contrast(text.foreground, background) >= 4.5,
                                    "{tokens:x?} {accent:x} {tone}"
                                );
                            }
                        }
                    }
                }
            }
        }

        #[test]
        fn contrast_theme_replaces_accent_and_uses_paired_system_colors() {
            let palette = Palette {
                background: 0x0012_3456,
                foreground: 0x0065_4321,
                surface: 0x0012_3456,
                accent: 0x00ff_ffff,
                caption: None,
                high_contrast: true,
                dark: false,
                rtl: true,
            };
            let panel = palette.panel(true, true);
            let text = palette.text(panel.background, "accent", "start", false);
            assert_eq!(text.background, palette.background);
            assert_eq!(text.foreground, palette.foreground);
            assert_eq!(panel.border, Some(palette.foreground));
            assert_ne!(text.format & DT_RIGHT, 0);
            assert_ne!(text.format & DT_RTLREADING, 0);
        }
    }
}
