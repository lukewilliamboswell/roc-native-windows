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

    impl Palette {
        /// The toggle switch colors on a background: the accent fill
        /// reaches 3:1 against it and the outline uses the secondary tone.
        pub(crate) fn switch(&self, background: COLORREF) -> SwitchColors {
            if self.high_contrast {
                return SwitchColors::system();
            }
            SwitchColors::accent(
                readable(self.accent, self.foreground, background, 3.0),
                self.text(background, "secondary", "", false).foreground,
                self.text(background, "primary", "", false).foreground,
                background,
            )
        }

        pub(crate) fn high_contrast(&self) -> bool {
            self.high_contrast
        }

        pub(crate) fn rtl(&self) -> bool {
            self.rtl
        }
    }

    /// The colors of a toggle switch. The track is filled with `on` and
    /// holds a `thumb`; when off, the outline and thumb both use `off`.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct SwitchColors {
        pub(crate) on: COLORREF,
        pub(crate) thumb: COLORREF,
        pub(crate) off: COLORREF,
        pub(crate) text: COLORREF,
    }

    impl SwitchColors {
        /// A filled track whose thumb is white on light backgrounds and
        /// black on dark ones, as in Fluent, unless the other reads better
        /// on the track.
        pub(crate) fn accent(
            on: COLORREF,
            off: COLORREF,
            text: COLORREF,
            background: COLORREF,
        ) -> Self {
            let (white, black) = (0x00ff_ffff, 0);
            let (preferred, other) = if contrast(black, background) >= contrast(white, background) {
                (white, black)
            } else {
                (black, white)
            };
            let thumb = if contrast(preferred, on) >= 3.0
                || contrast(preferred, on) >= contrast(other, on)
            {
                preferred
            } else {
                other
            };
            Self {
                on,
                thumb,
                off,
                text,
            }
        }

        /// Contrast themes draw with the paired system colors.
        pub(crate) fn system() -> Self {
            // SAFETY: GetSysColor has no preconditions.
            unsafe {
                Self {
                    on: GetSysColor(COLOR_HIGHLIGHT),
                    thumb: GetSysColor(COLOR_HIGHLIGHTTEXT),
                    off: GetSysColor(COLOR_WINDOWTEXT),
                    text: GetSysColor(COLOR_WINDOWTEXT),
                }
            }
        }

        /// Dim every part toward the background, or use the system's gray
        /// text in a contrast theme.
        pub(crate) fn disabled(self, background: COLORREF, high_contrast: bool) -> Self {
            if high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                let gray = unsafe { GetSysColor(COLOR_GRAYTEXT) };
                return Self {
                    on: gray,
                    thumb: background,
                    off: gray,
                    text: gray,
                };
            }
            let dim = |color| mix(color, background, 45);
            Self {
                on: dim(self.on),
                thumb: dim(self.thumb),
                off: dim(self.off),
                text: dim(self.text),
            }
        }
    }

    /// Where a toggle switch draws its track, thumb and label.
    #[derive(Clone, Copy)]
    pub(crate) struct SwitchLayout {
        pub(crate) track: RECT,
        pub(crate) thumb: RECT,
        pub(crate) text: RECT,
    }

    /// The Fluent switch: a 40×20 DIP pill with a 12 DIP thumb (14 when
    /// hovered) and the label 8 DIP from the track. Right to left puts the
    /// track at the right edge and the on position at its left end.
    pub(crate) fn switch_layout(
        client: RECT,
        dpi: u32,
        on: bool,
        hot: bool,
        rtl: bool,
    ) -> SwitchLayout {
        let dip = |value| crate::view::scale(dpi, value);
        let (width, height, gap) = (dip(40), dip(20), dip(8));
        let top = client.top + (client.bottom - client.top - height) / 2;
        let left = if rtl {
            client.right - width
        } else {
            client.left
        };
        let track = RECT {
            left,
            top,
            right: left + width,
            bottom: top + height,
        };
        let size = dip(if hot { 14 } else { 12 });
        let inset = (height - size) / 2;
        let thumb_left = if on != rtl {
            track.right - inset - size
        } else {
            track.left + inset
        };
        let thumb = RECT {
            left: thumb_left,
            top: top + inset,
            right: thumb_left + size,
            bottom: top + inset + size,
        };
        let text = if rtl {
            RECT {
                left: client.left,
                right: track.left - gap,
                ..client
            }
        } else {
            RECT {
                left: track.right + gap,
                ..client
            }
        };
        SwitchLayout { track, thumb, text }
    }

    /// The natural width of a switch whose label measures `text` pixels,
    /// with room for the focus rectangle past the label.
    pub(crate) fn switch_width(dpi: u32, text: i32) -> i32 {
        let dip = |value| crate::view::scale(dpi, value);
        dip(40) + if text > 0 { dip(8) + text + dip(2) } else { 0 }
    }

    /// Antialiased BGRA pixels for the track rectangle, composited over the
    /// background, in top-down rows.
    pub(crate) fn switch_pixels(
        layout: &SwitchLayout,
        colors: SwitchColors,
        background: COLORREF,
        on: bool,
        stroke: f32,
    ) -> Vec<u32> {
        let track = layout.track;
        let (width, height) = (track.right - track.left, track.bottom - track.top);
        let radius = height as f32 / 2.0;
        let ends = (track.left as f32 + radius, track.right as f32 - radius);
        let middle = track.top as f32 + radius;
        let thumb = layout.thumb;
        let thumb_radius = (thumb.right - thumb.left) as f32 / 2.0;
        let thumb_center = (
            (thumb.left + thumb.right) as f32 / 2.0,
            (thumb.top + thumb.bottom) as f32 / 2.0,
        );
        let coverage = |distance: f32| (0.5 - distance).clamp(0.0, 1.0);
        let blend = |under: [f32; 3], color: COLORREF, amount: f32| {
            let color = color.to_le_bytes();
            std::array::from_fn(|index| {
                under[index] + (f32::from(color[index]) - under[index]) * amount
            })
        };
        let base = background.to_le_bytes().map(f32::from);
        let base = [base[0], base[1], base[2]];
        let mut pixels = Vec::with_capacity((width.max(0) * height.max(0)) as usize);
        for row in 0..height {
            for column in 0..width {
                let x = (track.left + column) as f32 + 0.5;
                let y = (track.top + row) as f32 + 0.5;
                let nearest = x.clamp(ends.0, ends.1);
                let edge = ((x - nearest).powi(2) + (y - middle).powi(2)).sqrt() - radius;
                let mut color = if on {
                    blend(base, colors.on, coverage(edge))
                } else {
                    let ring = coverage(edge) - coverage(edge + stroke);
                    blend(base, colors.off, ring)
                };
                let thumb_edge = ((x - thumb_center.0).powi(2) + (y - thumb_center.1).powi(2))
                    .sqrt()
                    - thumb_radius;
                let knob = if on { colors.thumb } else { colors.off };
                color = blend(color, knob, coverage(thumb_edge));
                // COLORREF is red-first; a DIB pixel is blue-first.
                let [red, green, blue] = color.map(|channel| channel.round() as u8);
                pixels.push(u32::from_le_bytes([blue, green, red, 0]));
            }
        }
        pixels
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

        fn rect(rect: RECT) -> (i32, i32, i32, i32) {
            (rect.left, rect.top, rect.right, rect.bottom)
        }

        #[test]
        fn switch_track_thumb_and_label_scale_and_mirror() {
            let client = RECT {
                left: 0,
                top: 0,
                right: 200,
                bottom: 30,
            };
            let off = switch_layout(client, 96, false, false, false);
            assert_eq!(rect(off.track), (0, 5, 40, 25));
            assert_eq!(rect(off.thumb), (4, 9, 16, 21));
            assert_eq!(rect(off.text), (48, 0, 200, 30));
            let on = switch_layout(client, 96, true, true, false);
            assert_eq!(rect(on.thumb), (23, 8, 37, 22));
            let rtl = switch_layout(client, 96, true, false, true);
            assert_eq!(rect(rtl.track), (160, 5, 200, 25));
            assert_eq!(rect(rtl.thumb), (164, 9, 176, 21));
            assert_eq!(rect(rtl.text), (0, 0, 152, 30));
            let rtl_off = switch_layout(client, 96, false, false, true);
            assert_eq!(rect(rtl_off.thumb), (184, 9, 196, 21));
            let wide = RECT {
                bottom: 45,
                ..client
            };
            let scaled = switch_layout(wide, 144, false, false, false);
            assert_eq!(rect(scaled.track), (0, 7, 60, 37));
            assert_eq!(rect(scaled.thumb), (6, 13, 24, 31));
            assert_eq!(scaled.text.left, 72);
            assert_eq!(switch_width(96, 0), 40);
            assert_eq!(switch_width(96, 50), 100);
            assert_eq!(switch_width(144, 50), 125);
        }

        #[test]
        fn switch_colors_stay_visible_on_every_palette_and_panel() {
            let light = (0x00f0_f0f0, 0, mix(0x00f0_f0f0, 0, 4));
            let palettes = [
                DARK,
                light,
                (0x00e4_eff5, 0x0018_212b, 0x00d3_e4ed),
                (0x0016_1a1e, 0x00da_e6ed, 0x001e_242a),
                (0x0080_8080, 0x0090_9090, 0x0070_7070),
            ];
            for tokens in palettes {
                // System blue, white, black, a pale yellow and a dark red.
                for accent in [0x00d4_7800, 0x00ff_ffff, 0, 0x0080_ffff, 0x0000_0080] {
                    let palette = palette(tokens, accent);
                    for tinted in [false, true] {
                        let panel = palette.panel(tinted, false).background;
                        for background in [panel, palette.background] {
                            let colors = palette.switch(background);
                            let case = format!("{tokens:x?} {accent:x} {background:x}");
                            assert!(contrast(colors.on, background) >= 3.0, "{case}");
                            assert!(contrast(colors.thumb, colors.on) >= 3.0, "{case}");
                            assert!(contrast(colors.off, background) >= 3.0, "{case}");
                            assert!(contrast(colors.text, background) >= 4.5, "{case}");
                            assert_eq!(
                                colors.off,
                                palette.text(background, "secondary", "", false).foreground
                            );
                            let dimmed = colors.disabled(background, false);
                            assert!(
                                contrast(dimmed.on, background) < contrast(colors.on, background)
                                    || colors.on == background
                            );
                            assert_eq!(dimmed.off, mix(colors.off, background, 45));
                        }
                    }
                }
            }
            // Light backgrounds take a white thumb and dark ones a black thumb.
            assert_eq!(
                SwitchColors::accent(0x0080_0000, 0, 0, 0x00f0_f0f0).thumb,
                0x00ff_ffff
            );
            assert_eq!(
                SwitchColors::accent(0x00e0_a060, 0, 0, 0x0020_2020).thumb,
                0
            );
            // A mid-gray fill reads with either, so the background decides.
            assert_eq!(
                SwitchColors::accent(0x0077_7777, 0, 0, 0x00ff_ffff).thumb,
                0x00ff_ffff
            );
            assert_eq!(SwitchColors::accent(0x0077_7777, 0, 0, 0).thumb, 0);
            // A pale fill on a light background falls back to a black thumb.
            assert_eq!(
                SwitchColors::accent(0x00ff_ffc0, 0, 0, 0x00ff_ffff).thumb,
                0
            );
        }

        #[test]
        fn contrast_theme_switches_use_system_colors() {
            let palette = Palette {
                background: 0,
                foreground: 0x00ff_ffff,
                surface: 0,
                accent: 0x0000_80ff,
                caption: None,
                high_contrast: true,
                dark: false,
                rtl: false,
            };
            // SAFETY: GetSysColor has no preconditions.
            let system = |index| unsafe { GetSysColor(index) };
            let colors = palette.switch(0);
            assert_eq!(colors.on, system(COLOR_HIGHLIGHT));
            assert_eq!(colors.thumb, system(COLOR_HIGHLIGHTTEXT));
            assert_eq!(colors.off, system(COLOR_WINDOWTEXT));
            assert_eq!(colors.text, system(COLOR_WINDOWTEXT));
            let disabled = colors.disabled(0x0012_3456, true);
            assert_eq!(disabled.on, system(COLOR_GRAYTEXT));
            assert_eq!(disabled.off, system(COLOR_GRAYTEXT));
            assert_eq!(disabled.text, system(COLOR_GRAYTEXT));
            assert_eq!(disabled.thumb, 0x0012_3456);
        }

        #[test]
        fn switch_pixels_fill_the_track_when_on_and_outline_it_when_off() {
            let client = RECT {
                left: 10,
                top: 0,
                right: 210,
                bottom: 30,
            };
            let colors = SwitchColors::accent(0x00d4_7800, 0x0060_6060, 0, 0x00f0_f0f0);
            let background = 0x00f0_f0f0;
            let bgr = |color: COLORREF| {
                let [red, green, blue, _] = color.to_le_bytes();
                u32::from_le_bytes([blue, green, red, 0])
            };
            let at = |pixels: &[u32], x: i32, y: i32| pixels[(y * 40 + x) as usize];
            let on = switch_layout(client, 96, true, false, false);
            let pixels = switch_pixels(&on, colors, background, true, 1.0);
            assert_eq!(pixels.len(), 40 * 20);
            assert_eq!(at(&pixels, 0, 0), bgr(background));
            assert_eq!(at(&pixels, 10, 10), bgr(colors.on));
            assert_eq!(at(&pixels, 29, 10), bgr(colors.thumb));
            let off = switch_layout(client, 96, false, false, false);
            let pixels = switch_pixels(&off, colors, background, false, 1.0);
            assert_eq!(at(&pixels, 0, 0), bgr(background));
            assert_eq!(at(&pixels, 20, 0), bgr(colors.off));
            assert_eq!(at(&pixels, 30, 10), bgr(background));
            assert_eq!(at(&pixels, 10, 10), bgr(colors.off));
        }
    }
}
