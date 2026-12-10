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

/// A packaged TrueType or OpenType CFF font requested for a window's chrome and controls.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct AppearanceFont {
    pub(crate) asset: String,
    pub(crate) family: String,
    pub(crate) face: String,
}

#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Caption {
    #[default]
    System,
    Accent,
    Custom(u32),
}

/// DWM window border color preference (`DWMWA_BORDER_COLOR`).
#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum WindowBorder {
    #[default]
    System,
    Accent,
    Custom(u32),
    None,
}

/// DWM window corner rounding preference (`DWMWA_WINDOW_CORNER_PREFERENCE`).
#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum WindowCorners {
    #[default]
    System,
    Rounded,
    SmallRounded,
    Square,
}

/// Visual density scale for controls, spacing, rows, and typography.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub(crate) enum Density {
    Compact,
    #[default]
    Standard,
    Comfortable,
}

impl Density {
    /// Parse a wire density word (`"compact"`, `"standard"`, `"comfortable"`).
    #[must_use]
    pub(crate) fn parse(value: &str) -> Option<Self> {
        match value.trim() {
            "compact" => Some(Self::Compact),
            "standard" => Some(Self::Standard),
            "comfortable" => Some(Self::Comfortable),
            _ => None,
        }
    }
}

/// The decoded `appearance` attribute of `Ui.window`.
///
/// The canonical wire form is 8 semicolon-delimited fields:
/// `scheme;accent;palette;caption;font;border;corners;density`.
/// Each field is `system` (or `standard` for density) or a value:
/// - `scheme`: `system`, `light`, or `dark`
/// - `accent`: `system` or `r,g,b`
/// - `palette`: `system` or six `/`-separated `r,g,b` colors (light window,
///   surface, text, then dark window, surface, text)
/// - `caption`: `system`, `accent`, or `r,g,b`
/// - `font`: `system` or `packaged|face|family|asset` (with `%`, `;`, `|`
///   percent-encoded in `family` and `asset`)
/// - `border`: `system`, `accent`, `none`, or `r,g,b`
/// - `corners`: `system`, `rounded`, `small-rounded`, or `square`
/// - `density`: `compact`, `standard`, or `comfortable`
///
/// An empty attribute means every field follows its default.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Appearance {
    pub(crate) scheme: Scheme,
    pub(crate) accent: Option<u32>,
    pub(crate) palette: Option<[Tokens; 2]>,
    pub(crate) caption: Caption,
    pub(crate) font: Option<AppearanceFont>,
    pub(crate) border: WindowBorder,
    pub(crate) corners: WindowCorners,
    pub(crate) density: Density,
    /// What fills the window behind its content. The `backdrop` attribute,
    /// not the appearance word, carries it.
    pub(crate) material: crate::backdrop::Material,
}

impl Appearance {
    pub(crate) fn parse(value: &str) -> Result<Self> {
        if value.is_empty() {
            return Ok(Self::default());
        }
        let parts = value.split(';').collect::<Vec<_>>();
        let [
            scheme,
            accent,
            palette,
            caption,
            font_part,
            border_part,
            corners_part,
            density_part,
        ] = parts[..]
        else {
            return Err(
                "a window appearance needs 8 fields: scheme;accent;palette;caption;font;border;corners;density"
                    .into(),
            );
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
        let font = match font_part {
            "system" => None,
            encoded => Some(parse_appearance_font(encoded)?),
        };
        let border = match border_part {
            "system" => WindowBorder::System,
            "accent" => WindowBorder::Accent,
            "none" => WindowBorder::None,
            color => WindowBorder::Custom(rgb(color)?),
        };
        let corners = match corners_part {
            "system" => WindowCorners::System,
            "rounded" => WindowCorners::Rounded,
            "small-rounded" => WindowCorners::SmallRounded,
            "square" => WindowCorners::Square,
            other => return Err(format!("unknown window corner preference {other:?}")),
        };
        let density = Density::parse(density_part)
            .ok_or_else(|| format!("unknown window density {density_part:?}"))?;
        Ok(Self {
            scheme,
            accent,
            palette,
            caption,
            font,
            border,
            corners,
            density,
            material: crate::backdrop::Material::Solid,
        })
    }
}

fn parse_appearance_font(encoded: &str) -> Result<AppearanceFont> {
    let parts = encoded.split('|').collect::<Vec<_>>();
    let ["packaged", face, family, asset] = parts[..] else {
        return Err(format!("invalid appearance font {encoded:?}"));
    };
    if !matches!(face, "regular" | "bold" | "italic" | "bold-italic") {
        return Err(format!("unknown appearance font face {face:?}"));
    }
    let family = unescape_appearance_part(family)?;
    let asset = unescape_appearance_part(asset)?;
    if family.is_empty() || asset.is_empty() || family.contains('\0') || asset.contains('\0') {
        return Err("appearance font family and asset must be nonempty without NUL".into());
    }
    Ok(AppearanceFont {
        asset,
        family,
        face: face.to_owned(),
    })
}

fn unescape_appearance_part(value: &str) -> Result<String> {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            if index + 2 >= bytes.len() {
                return Err(format!("truncated percent escape in {value:?}"));
            }
            let hi = hex_nibble(bytes[index + 1])
                .ok_or_else(|| format!("invalid percent escape in {value:?}"))?;
            let lo = hex_nibble(bytes[index + 2])
                .ok_or_else(|| format!("invalid percent escape in {value:?}"))?;
            out.push((hi << 4) | lo);
            index += 3;
        } else {
            out.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8(out).map_err(|_| format!("invalid UTF-8 in appearance field {value:?}"))
}

fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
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
            Appearance::parse("system;system;system;system;system;system;system;standard").unwrap(),
            Appearance::default()
        );
    }

    #[test]
    fn parses_every_field() {
        let appearance = Appearance::parse(
            "dark;1,2,3;9,9,9/9,0,0/0,0,9/8,8,8/8,0,0/0,0,8;4,5,6;system;system;system;compact",
        )
        .unwrap();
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
        assert_eq!(appearance.density, Density::Compact);
        assert_eq!(
            Appearance::parse("light;system;system;accent;system;system;system;comfortable")
                .unwrap()
                .caption,
            Caption::Accent
        );
        assert_eq!(
            Appearance::parse("light;system;system;accent;system;system;system;comfortable")
                .unwrap()
                .density,
            Density::Comfortable
        );
    }

    #[test]
    fn parses_packaged_appearance_font_and_escapes() {
        assert_eq!(
            Appearance::parse("light;system;system;system;system;system;system;standard")
                .unwrap()
                .font,
            None
        );
        let plain = Appearance::parse(
            "dark;system;system;system;packaged|regular|App Sans|fonts/App-Regular.ttf;system;system;standard",
        )
        .unwrap();
        assert_eq!(
            plain.font,
            Some(AppearanceFont {
                asset: "fonts/App-Regular.ttf".into(),
                family: "App Sans".into(),
                face: "regular".into(),
            })
        );
        let escaped = Appearance::parse(
            "system;system;system;system;packaged|bold-italic|A%7CB%3BC%25D|fonts/100%25%7Csemi%3Bbold.ttf;system;system;standard",
        )
        .unwrap();
        assert_eq!(
            escaped.font,
            Some(AppearanceFont {
                asset: "fonts/100%|semi;bold.ttf".into(),
                family: "A|B;C%D".into(),
                face: "bold-italic".into(),
            })
        );
    }

    #[test]
    fn parses_window_border_corners_and_density() {
        let accent_round =
            Appearance::parse("dark;10,20,30;system;system;system;accent;rounded;compact").unwrap();
        assert_eq!(accent_round.border, WindowBorder::Accent);
        assert_eq!(accent_round.corners, WindowCorners::Rounded);
        assert_eq!(accent_round.density, Density::Compact);

        let custom_small = Appearance::parse(
            "light;system;system;system;packaged|regular|App Sans|a.otf;12,34,56;small-rounded;standard",
        )
        .unwrap();
        assert_eq!(custom_small.border, WindowBorder::Custom(0x0038_220C));
        assert_eq!(custom_small.corners, WindowCorners::SmallRounded);
        assert_eq!(custom_small.density, Density::Standard);
        assert!(custom_small.font.is_some());

        let none_square =
            Appearance::parse("system;system;system;system;system;none;square;comfortable")
                .unwrap();
        assert_eq!(none_square.border, WindowBorder::None);
        assert_eq!(none_square.corners, WindowCorners::Square);
        assert_eq!(none_square.density, Density::Comfortable);

        for bad in [
            "light;system;system;system",
            "dark;system;system;system;system",
            "light;system;system;system;system;accent;rounded",
            "light;system;system;system;system;purple;rounded;standard",
            "light;system;system;system;system;accent;beveled;standard",
            "light;system;system;system;system;accent;rounded;cozy",
            "light;system;system;system;system;accent;rounded;standard;extra",
        ] {
            assert!(Appearance::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn rejects_malformed_appearance() {
        for bad in [
            "dark",
            "dusk;system;system;system;system;system;system;standard",
            "light;1,2;system;system;system;system;system;standard",
            "light;1,2,300;system;system;system;system;system;standard",
            "light;system;1,2,3/4,5,6;system;system;system;system;standard",
            "light;system;system;system;extra;system;system;standard",
            "light;system;system;teal;system;system;system;standard",
            "light;system;system;system;packaged|regular|App;system;system;standard",
            "light;system;system;system;packaged|thin|App|a.ttf;system;system;standard",
            "light;system;system;system;packaged|regular||a.ttf;system;system;standard",
            "light;system;system;system;packaged|regular|App|;system;system;standard",
            "light;system;system;system;packaged|regular|A%2|a.ttf;system;system;standard",
            "light;system;system;system;packaged|regular|A%ZZ|a.ttf;system;system;standard",
            "light;system;system;system;packaged|regular|A%00|a.ttf;system;system;standard",
        ] {
            assert!(Appearance::parse(bad).is_err(), "{bad}");
        }
    }
}

#[cfg(windows)]
pub(crate) mod native {
    use super::{Appearance, Caption, Scheme, WindowBorder, WindowCorners};
    use crate::Result;
    use crate::backdrop::Material;
    use std::ptr::null;
    use windows_sys::Win32::Foundation::{COLORREF, HWND, RECT};
    use windows_sys::Win32::Globalization::{GetLocaleInfoEx, LOCALE_IREADINGLAYOUT};
    use windows_sys::Win32::Graphics::Dwm::{
        DWMWA_COLOR_DEFAULT, DWMWA_COLOR_NONE, DWMWCP_DEFAULT, DWMWCP_DONOTROUND, DWMWCP_ROUND,
        DWMWCP_ROUNDSMALL, DwmGetColorizationColor,
    };
    use windows_sys::Win32::Graphics::Gdi::*;
    use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
    use windows_sys::Win32::UI::HiDpi::SystemParametersInfoForDpi;
    use windows_sys::Win32::UI::WindowsAndMessaging::*;

    const MAX_BACKBUFFER_PIXELS: i64 = 1_048_576;

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) enum FontRole {
        #[default]
        Body,
    }

    pub(crate) struct Fonts {
        body: HFONT,
        message_font: LOGFONTW,
    }

    impl Fonts {
        pub(crate) fn new(dpi: u32, text_scale: f64) -> Result<Self> {
            let mut metrics = NONCLIENTMETRICSW {
                cbSize: std::mem::size_of::<NONCLIENTMETRICSW>() as u32,
                ..NONCLIENTMETRICSW::default()
            };
            // SAFETY: The struct size matches the Win32 API and the font is owned by Fonts.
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
            let body = crate::native::create_font(&metrics.lfMessageFont);
            if body.is_null() {
                return Err(format!(
                    "cannot create Windows message font: {}",
                    std::io::Error::last_os_error()
                ));
            }
            Ok(Self {
                body,
                message_font: metrics.lfMessageFont,
            })
        }

        pub(crate) fn get(&self, _role: FontRole) -> HFONT {
            self.body
        }

        pub(crate) fn packaged_metrics(&self, _role: FontRole) -> LOGFONTW {
            self.message_font
        }
    }

    impl Drop for Fonts {
        fn drop(&mut self) {
            crate::native::delete_object(self.body);
        }
    }

    pub(crate) struct Palette {
        background: COLORREF,
        foreground: COLORREF,
        accent: COLORREF,
        custom_tokens: Option<super::Tokens>,
        caption: Option<COLORREF>,
        border: WindowBorder,
        corners: WindowCorners,
        high_contrast: bool,
        dark: bool,
        rtl: bool,
        /// The backdrop showing through the window ground and the color
        /// that keys it, when one applies.
        ground: Option<(Material, COLORREF)>,
    }

    /// Fluent's dark window and text colors.
    const DARK: (COLORREF, COLORREF) = (0x0020_2020, 0x00ff_ffff);

    /// The tone a system material settles to without a palette, from
    /// Fluent's fallback colors.
    pub(crate) fn material_tone(material: Material, dark: bool) -> Option<COLORREF> {
        Some(match (material, dark) {
            (Material::Mica, false) => 0x00f3_f3f3,
            (Material::Mica, true) => 0x0020_2020,
            (Material::MicaAlt, false) => 0x00da_dada,
            (Material::MicaAlt, true) => 0x000a_0a0a,
            (Material::Acrylic, false) => 0x00fc_fcfc,
            (Material::Acrylic, true) => 0x002c_2c2c,
            (Material::Solid | Material::Shader, _) => return None,
        })
    }

    /// The color that keys a backdrop through the window ground.
    pub(crate) fn ground_key(ground: COLORREF) -> COLORREF {
        if ground & 0x00ff_0000 == 0 {
            ground + 0x0001_0000
        } else {
            ground - 0x0001_0000
        }
    }

    impl Palette {
        pub(crate) fn new(appearance: &Appearance, window: HWND) -> Self {
            let system = System::current();
            let high_contrast = system.high_contrast;
            // SAFETY: GetSysColor and GetWindowLongPtrW only read.
            unsafe {
                let accent = appearance.accent.unwrap_or(system.accent);
                let style = GetWindowLongPtrW(window, GWL_EXSTYLE) as u32;
                let dark = !high_contrast
                    && match appearance.scheme {
                        Scheme::Light => false,
                        Scheme::Dark => true,
                        Scheme::FollowSystem => system.dark,
                    };
                // Dialogs and contrast themes keep a solid ground.
                let material = Some(appearance.material).filter(|&material| {
                    !high_contrast
                        && style & WS_EX_DLGMODALFRAME == 0
                        && crate::theme::ground::supported(material)
                });
                let custom_tokens = if !high_contrast {
                    appearance.palette.map(|tokens| tokens[usize::from(dark)])
                } else {
                    None
                };
                let (background, foreground) = if let Some(tokens) = custom_tokens {
                    (tokens.window, tokens.text)
                } else if let Some(tone) =
                    material.and_then(|material| material_tone(material, dark))
                {
                    if dark {
                        (tone, DARK.1)
                    } else {
                        (tone, GetSysColor(COLOR_WINDOWTEXT))
                    }
                } else if dark {
                    DARK
                } else {
                    let (background, foreground) = if style & WS_EX_DLGMODALFRAME != 0 {
                        (COLOR_BTNFACE, COLOR_BTNTEXT)
                    } else {
                        (COLOR_WINDOW, COLOR_WINDOWTEXT)
                    };
                    (GetSysColor(background), GetSysColor(foreground))
                };
                let ground = material.map(|material| (material, ground_key(background)));
                Self {
                    background,
                    foreground,
                    accent,
                    custom_tokens,
                    caption: match appearance.caption {
                        _ if high_contrast => None,
                        Caption::System => None,
                        Caption::Accent => Some(accent),
                        Caption::Custom(color) => Some(color),
                    },
                    border: if high_contrast {
                        WindowBorder::System
                    } else {
                        appearance.border
                    },
                    corners: appearance.corners,
                    high_contrast,
                    dark,
                    rtl: system.rtl || style & (WS_EX_LAYOUTRTL | WS_EX_RTLREADING) != 0,
                    ground,
                }
            }
        }

        /// The window ground: under a backdrop, the color that keys it.
        pub(crate) fn background(&self) -> COLORREF {
            self.ground.map_or(self.background, |(_, key)| key)
        }

        /// The backdrop behind the window ground and the color that keys it.
        pub(crate) fn ground(&self) -> Option<(Material, COLORREF)> {
            self.ground
        }

        /// The DWM border color (`DWMWA_BORDER_COLOR`), ignoring overrides in High Contrast.
        pub(crate) fn border_dwm(&self) -> u32 {
            if self.high_contrast {
                return DWMWA_COLOR_DEFAULT;
            }
            match self.border {
                WindowBorder::System => DWMWA_COLOR_DEFAULT,
                WindowBorder::Accent => self.accent,
                WindowBorder::Custom(color) => color,
                WindowBorder::None => DWMWA_COLOR_NONE,
            }
        }

        /// The DWM corner rounding preference (`DWMWA_WINDOW_CORNER_PREFERENCE`).
        pub(crate) fn corners_dwm(&self) -> u32 {
            match self.corners {
                WindowCorners::System => DWMWCP_DEFAULT as u32,
                WindowCorners::Rounded => DWMWCP_ROUND as u32,
                WindowCorners::SmallRounded => DWMWCP_ROUNDSMALL as u32,
                WindowCorners::Square => DWMWCP_DONOTROUND as u32,
            }
        }

        /// The readable text color on `fill` (>= 4.5:1 outside High Contrast).
        pub(crate) fn foreground_on(&self, fill: COLORREF) -> COLORREF {
            if self.high_contrast {
                self.foreground
            } else {
                readable(self.foreground, self.foreground, fill, 4.5)
            }
        }

        pub(crate) fn dark(&self) -> bool {
            self.dark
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

        pub(crate) fn high_contrast(&self) -> bool {
            self.high_contrast
        }

        pub(crate) fn accent(&self) -> COLORREF {
            self.accent
        }

        /// Active custom palette tokens for the resolved Light/Dark scheme, or
        /// `None` when using `SystemPalette` or while High Contrast is active.
        pub(crate) fn custom_tokens(&self) -> Option<super::Tokens> {
            self.custom_tokens
        }

        pub(crate) fn rtl(&self) -> bool {
            self.rtl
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

    /// Cached OS theme/accent/high-contrast/RTL settings, refreshed on broadcast.
    #[derive(Clone, Copy)]
    struct System {
        high_contrast: bool,
        accent: COLORREF,
        dark: bool,
        rtl: bool,
    }

    thread_local! {
        static SYSTEM: std::cell::Cell<Option<System>> = const { std::cell::Cell::new(None) };
    }

    /// Forget the cached system settings; the next palette reads them.
    pub(crate) fn system_changed() {
        SYSTEM.set(None);
    }

    impl System {
        fn current() -> Self {
            if let Some(system) = SYSTEM.get() {
                return system;
            }
            let system = Self::read();
            SYSTEM.set(Some(system));
            system
        }

        fn read() -> Self {
            crate::work::count(crate::work::Op::SystemQuery);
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
                let accent = if DwmGetColorizationColor(&mut argb, &mut opaque) >= 0 {
                    let [blue, green, red, _] = argb.to_le_bytes();
                    u32::from_le_bytes([red, green, blue, 0])
                } else {
                    GetSysColor(COLOR_HIGHLIGHT)
                };
                GetLocaleInfoEx(null(), LOCALE_IREADINGLAYOUT, direction.as_mut_ptr(), 2);
                Self {
                    high_contrast,
                    accent,
                    dark: crate::theme::system_dark(),
                    rtl: direction[0] == b'1' as u16,
                }
            }
        }
    }

    /// Reusable off-screen bitmap per UI thread for flicker-free status bar painting.
    struct BackBuffer {
        dc: HDC,
        bitmap: HBITMAP,
        previous: HGDIOBJ,
        width: i32,
        height: i32,
    }

    impl BackBuffer {
        fn ensure(slot: &mut Option<Self>, target: HDC, width: i32, height: i32) -> Option<HDC> {
            if let Some(back) = slot.as_ref()
                && back.width >= width
                && back.height >= height
            {
                return Some(back.dc);
            }
            let (width, height) = slot.as_ref().map_or((width, height), |back| {
                (back.width.max(width), back.height.max(height))
            });
            *slot = None;
            // SAFETY: The DC and bitmap are owned by the buffer and freed on drop.
            unsafe {
                let dc = CreateCompatibleDC(target);
                if dc.is_null() {
                    return None;
                }
                let bitmap = CreateCompatibleBitmap(target, width, height);
                if bitmap.is_null() {
                    DeleteDC(dc);
                    return None;
                }
                let previous = SelectObject(dc, bitmap);
                *slot = Some(Self {
                    dc,
                    bitmap,
                    previous,
                    width,
                    height,
                });
                Some(dc)
            }
        }
    }

    impl Drop for BackBuffer {
        fn drop(&mut self) {
            // SAFETY: The buffer owns both objects; deselect before deleting.
            unsafe {
                SelectObject(self.dc, self.previous);
                crate::native::delete_object(self.bitmap);
                DeleteDC(self.dc);
            }
        }
    }

    thread_local! {
        static BACK_BUFFER: std::cell::RefCell<Option<BackBuffer>> =
            const { std::cell::RefCell::new(None) };
    }

    /// Paint a window's client area off screen and copy it in one blit.
    pub(crate) unsafe fn buffered(hwnd: HWND, dc: HDC, paint: impl FnOnce(HDC)) {
        if dc.is_null() {
            return;
        }
        // SAFETY: The shared memory DC's state is saved and restored around
        // each paint; the target is this window's paint DC.
        unsafe {
            let mut client = RECT::default();
            GetClientRect(hwnd, &mut client);
            let (width, height) = (client.right, client.bottom);
            let mut paint = Some(paint);
            BACK_BUFFER.with(|back| {
                let Ok(mut back) = back.try_borrow_mut() else {
                    return;
                };
                if width <= 0 || height <= 0 {
                    return;
                }
                let Some(memory) = BackBuffer::ensure(&mut back, dc, width, height) else {
                    return;
                };
                let saved = SaveDC(memory);
                SetLayout(memory, GetLayout(dc));
                (paint.take().unwrap())(memory);
                BitBlt(dc, 0, 0, width, height, memory, 0, 0, SRCCOPY);
                RestoreDC(memory, saved);
                if let Some(existing) = back.as_ref() {
                    let existing_area = i64::from(existing.width) * i64::from(existing.height);
                    let used_area = i64::from(width) * i64::from(height);
                    if existing_area > MAX_BACKBUFFER_PIXELS && used_area * 4 < existing_area {
                        *back = None;
                    }
                }
            });
            if let Some(paint) = paint {
                paint(dc);
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn a_backdrop_keys_the_window_ground() {
            crate::window::register_test_class();
            let window = crate::window::create_window("ground-palette").unwrap();
            assert_eq!(ground_key(0x00f3_f3f3), 0x00f2_f3f3);
            assert_eq!(ground_key(0x0000_2020), 0x0001_2020);
            // SAFETY: GetSysColor has no preconditions.
            let white = unsafe { GetSysColor(COLOR_WINDOW) };
            for (word, base) in [
                (
                    "light;0,120,215;system;system;system;system;system;standard",
                    white,
                ),
                (
                    "light;system;250,250,250/240,240,240/0,0,0/32,32,32/40,40,40/255,255,255;system;system;system;system;standard",
                    0x00fa_fafa,
                ),
            ] {
                let mut appearance = Appearance::parse(word).unwrap();
                appearance.material = Material::Shader;
                let palette = Palette::new(&appearance, window.0);
                let (material, key) = palette.ground().unwrap();
                assert_eq!((material, key), (Material::Shader, ground_key(base)));
                assert_eq!(palette.background(), key);
            }
            let mut mica =
                Appearance::parse("light;system;system;system;system;system;system;standard")
                    .unwrap();
            mica.material = Material::Mica;
            let palette = Palette::new(&mica, window.0);
            if crate::theme::ground::supported(Material::Mica) {
                assert_eq!(
                    palette.ground(),
                    Some((Material::Mica, ground_key(0x00f3_f3f3)))
                );
            } else {
                assert_eq!(palette.ground(), None);
            }
            assert_eq!(
                Palette::new(&Appearance::default(), window.0).ground(),
                None
            );
        }

        #[test]
        fn system_materials_key_on_their_fluent_tone() {
            crate::window::register_test_class();
            let window = crate::window::create_window("material-tones").unwrap();
            if !crate::theme::ground::supported(Material::Mica) {
                return;
            }
            for material in [Material::Mica, Material::MicaAlt, Material::Acrylic] {
                for (word, dark) in [("light", false), ("dark", true)] {
                    let mut appearance = Appearance::parse(&format!(
                        "{word};system;system;system;system;system;system;standard"
                    ))
                    .unwrap();
                    appearance.material = material;
                    let palette = Palette::new(&appearance, window.0);
                    let tone = material_tone(material, dark).unwrap();
                    assert_eq!(palette.ground(), Some((material, ground_key(tone))));
                }
            }
        }

        #[test]
        fn appearance_steps_reuse_the_system_settings() {
            let window = unsafe { GetDesktopWindow() };
            system_changed();
            let ((), work) = crate::work::measure(|| {
                for hue in 0..50u32 {
                    let wire =
                        format!("system;{hue},120,215;system;accent;system;system;system;standard");
                    let appearance = Appearance::parse(&wire).unwrap();
                    Palette::new(&appearance, window);
                }
            });
            assert_eq!(work.get(crate::work::Op::SystemQuery), 1);
            system_changed();
            let appearance =
                Appearance::parse("light;0,120,215;system;accent;system;system;system;standard")
                    .unwrap();
            let ((), work) = crate::work::measure(|| {
                Palette::new(&appearance, window);
            });
            assert_eq!(work.get(crate::work::Op::SystemQuery), 1);
        }

        #[test]
        fn caption_and_foreground_maintain_contrast() {
            for accent in [0, 0x00ff_ffff, 0x0000_80ff, 0x0080_00ff] {
                let palette = Palette {
                    background: 0x00f0_f0f0,
                    foreground: 0,
                    accent,
                    custom_tokens: None,
                    caption: Some(accent),
                    border: WindowBorder::System,
                    corners: WindowCorners::System,
                    high_contrast: false,
                    dark: false,
                    rtl: false,
                    ground: None,
                };
                let (_, text) = palette.caption().unwrap();
                assert!(contrast(text, accent) >= 4.5);
                assert!(contrast(palette.foreground_on(0x0010_1010), 0x0010_1010) >= 4.5);
            }
        }
    }
}
