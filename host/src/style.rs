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
pub(crate) enum ButtonEmphasis {
    #[default]
    Standard,
    Accent,
    Subtle,
    Critical,
}

#[cfg_attr(not(windows), allow(dead_code))]
impl ButtonEmphasis {
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("accent") => Self::Accent,
            Some("subtle") => Self::Subtle,
            Some("critical") => Self::Critical,
            _ => Self::Standard,
        }
    }
}

#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum InfoBarSeverity {
    #[default]
    Informational,
    Positive,
    Warning,
    Critical,
}

#[cfg_attr(not(windows), allow(dead_code))]
impl InfoBarSeverity {
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("positive") => Self::Positive,
            Some("warning") => Self::Warning,
            Some("critical") => Self::Critical,
            _ => Self::Informational,
        }
    }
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

/// The decoded `appearance` attribute of `Ui.window`.
///
/// The wire form is `scheme;accent;palette;caption` with an optional fifth
/// field `system` or `packaged|face|family|asset` (with `%`, `;`, `|`
/// percent-encoded in `family` and `asset`), and optional sixth and seventh
/// fields `border;corners`. Each field is `system` or a value: `light` or
/// `dark`; `r,g,b`; six `/`-separated `r,g,b` colors for the light window,
/// surface and text, then the dark ones; `accent` or `r,g,b`; `accent`,
/// `none` or `r,g,b`; and `rounded`, `small-rounded` or `square`. An empty
/// attribute means every field follows the system.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Appearance {
    pub(crate) scheme: Scheme,
    pub(crate) accent: Option<u32>,
    pub(crate) palette: Option<[Tokens; 2]>,
    pub(crate) caption: Caption,
    pub(crate) font: Option<AppearanceFont>,
    pub(crate) border: WindowBorder,
    pub(crate) corners: WindowCorners,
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
        let (scheme, accent, palette, caption, font_part, border_part, corners_part) = match parts[..]
        {
            [scheme, accent, palette, caption] => {
                (scheme, accent, palette, caption, None, None, None)
            }
            [scheme, accent, palette, caption, font] => {
                (scheme, accent, palette, caption, Some(font), None, None)
            }
            [scheme, accent, palette, caption, font, border, corners] => (
                scheme,
                accent,
                palette,
                caption,
                Some(font),
                Some(border),
                Some(corners),
            ),
            _ => {
                return Err("a window appearance needs scheme, accent, palette and caption".into());
            }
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
            None | Some("system") => None,
            Some(encoded) => Some(parse_appearance_font(encoded)?),
        };
        let border = match border_part {
            None | Some("system") => WindowBorder::System,
            Some("accent") => WindowBorder::Accent,
            Some("none") => WindowBorder::None,
            Some(color) => WindowBorder::Custom(rgb(color)?),
        };
        let corners = match corners_part {
            None | Some("system") => WindowCorners::System,
            Some("rounded") => WindowCorners::Rounded,
            Some("small-rounded") => WindowCorners::SmallRounded,
            Some("square") => WindowCorners::Square,
            Some(other) => return Err(format!("unknown window corner preference {other:?}")),
        };
        Ok(Self {
            scheme,
            accent,
            palette,
            caption,
            font,
            border,
            corners,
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
    fn parses_packaged_appearance_font_and_escapes() {
        assert_eq!(
            Appearance::parse("light;system;system;system;system")
                .unwrap()
                .font,
            None
        );
        let plain = Appearance::parse(
            "dark;system;system;system;packaged|regular|App Sans|fonts/App-Regular.ttf",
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
            "system;system;system;system;packaged|bold-italic|A%7CB%3BC%25D|fonts/100%25%7Csemi%3Bbold.ttf",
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
    fn parses_window_border_and_corners_preserving_legacy_forms() {
        let legacy4 = Appearance::parse("light;system;system;system").unwrap();
        assert_eq!(legacy4.border, WindowBorder::System);
        assert_eq!(legacy4.corners, WindowCorners::System);

        let legacy5 = Appearance::parse("dark;system;system;system;system").unwrap();
        assert_eq!(legacy5.border, WindowBorder::System);
        assert_eq!(legacy5.corners, WindowCorners::System);

        let accent_round =
            Appearance::parse("dark;10,20,30;system;system;system;accent;rounded").unwrap();
        assert_eq!(accent_round.border, WindowBorder::Accent);
        assert_eq!(accent_round.corners, WindowCorners::Rounded);

        let custom_small = Appearance::parse(
            "light;system;system;system;packaged|regular|App Sans|a.otf;12,34,56;small-rounded",
        )
        .unwrap();
        assert_eq!(custom_small.border, WindowBorder::Custom(0x0038_220C));
        assert_eq!(custom_small.corners, WindowCorners::SmallRounded);
        assert!(custom_small.font.is_some());

        let none_square =
            Appearance::parse("system;system;system;system;system;none;square").unwrap();
        assert_eq!(none_square.border, WindowBorder::None);
        assert_eq!(none_square.corners, WindowCorners::Square);

        for bad in [
            "light;system;system;system;system;purple;rounded",
            "light;system;system;system;system;accent;beveled",
            "light;system;system;system;system;accent;rounded;extra",
        ] {
            assert!(Appearance::parse(bad).is_err(), "{bad}");
        }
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
            "light;system;system;system;system;extra",
            "light;system;system;system;packaged|regular|App",
            "light;system;system;system;packaged|thin|App|a.ttf",
            "light;system;system;system;packaged|regular||a.ttf",
            "light;system;system;system;packaged|regular|App|",
            "light;system;system;system;packaged|regular|A%2|a.ttf",
            "light;system;system;system;packaged|regular|A%ZZ|a.ttf",
            "light;system;system;system;packaged|regular|A%00|a.ttf",
        ] {
            assert!(Appearance::parse(bad).is_err(), "{bad}");
        }
    }
}

#[cfg(windows)]
pub(crate) mod native {
    use super::{
        Appearance, ButtonEmphasis, Caption, InfoBarSeverity, Scheme, WindowBorder, WindowCorners,
    };
    use crate::Result;
    use crate::backdrop::Material;
    use crate::controls::list_view::CellTone;
    use crate::win32::{wide, window_text};
    use std::cell::RefCell;
    use std::collections::BTreeMap;
    use std::ptr::{null, null_mut};
    use std::sync::OnceLock;
    use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows_sys::Win32::Globalization::{GetLocaleInfoEx, LOCALE_IREADINGLAYOUT};
    use windows_sys::Win32::Graphics::Dwm::{
        DWMWA_COLOR_DEFAULT, DWMWA_COLOR_NONE, DWMWCP_DEFAULT, DWMWCP_DONOTROUND, DWMWCP_ROUND,
        DWMWCP_ROUNDSMALL, DwmGetColorizationColor,
    };
    use windows_sys::Win32::Graphics::Gdi::*;
    use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
    use windows_sys::Win32::UI::HiDpi::{GetDpiForWindow, SystemParametersInfoForDpi};
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::*;

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) enum FontRole {
        #[default]
        Body,
        BodyStrong,
        Caption,
        Heading,
        Subtitle,
        Title,
        Display,
        Monospace,
    }

    impl FontRole {
        const ALL: [Self; 8] = [
            Self::Body,
            Self::BodyStrong,
            Self::Caption,
            Self::Heading,
            Self::Subtitle,
            Self::Title,
            Self::Display,
            Self::Monospace,
        ];

        pub(crate) fn read(value: &str) -> Self {
            match value {
                "body-strong" => Self::BodyStrong,
                "caption" => Self::Caption,
                "heading" => Self::Heading,
                "subtitle" => Self::Subtitle,
                "title" => Self::Title,
                "display" => Self::Display,
                "monospace" => Self::Monospace,
                _ => Self::Body,
            }
        }

        pub(crate) fn metrics(self, mut font: LOGFONTW) -> LOGFONTW {
            let size = match self {
                Self::Caption => 90,
                Self::Heading => 122,
                Self::Subtitle => 140,
                Self::Title => 166,
                Self::Display => 280,
                Self::Body | Self::BodyStrong | Self::Monospace => 100,
            };
            font.lfHeight = font.lfHeight * size / 100;
            if matches!(
                self,
                Self::BodyStrong | Self::Heading | Self::Subtitle | Self::Title | Self::Display
            ) {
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

    unsafe extern "system" fn enum_font_found(
        _: *const LOGFONTW,
        _: *const TEXTMETRICW,
        _: u32,
        lparam: LPARAM,
    ) -> i32 {
        // SAFETY: `lparam` points to a stack `bool` in `font_family_installed`.
        unsafe { *(lparam as *mut bool) = true };
        0
    }

    fn font_family_installed(family: &str) -> bool {
        // SAFETY: Screen DC is released immediately; `found` lives across the synchronous call.
        unsafe {
            let dc = GetDC(null_mut());
            if dc.is_null() {
                return false;
            }
            let mut query = LOGFONTW {
                lfCharSet: DEFAULT_CHARSET,
                ..LOGFONTW::default()
            };
            let encoded = wide(family);
            let len = encoded.len().min(query.lfFaceName.len());
            query.lfFaceName[..len].copy_from_slice(&encoded[..len]);
            let mut found = false;
            EnumFontFamiliesExW(
                dc,
                &query,
                Some(enum_font_found),
                std::ptr::from_mut(&mut found) as LPARAM,
                0,
            );
            ReleaseDC(null_mut(), dc);
            found
        }
    }

    /// Detect the installed Fluent vector icon font: Windows 11 `"Segoe Fluent Icons"`,
    /// falling back to Windows 10 `"Segoe MDL2 Assets"`, or `None` if neither is installed.
    pub(crate) fn icon_font_family() -> Option<&'static str> {
        static FAMILY: OnceLock<Option<&'static str>> = OnceLock::new();
        *FAMILY.get_or_init(|| {
            ["Segoe Fluent Icons", "Segoe MDL2 Assets"]
                .into_iter()
                .find(|&family| font_family_installed(family))
        })
    }

    fn create_icon_font(family: &str, dpi: u32, size_dip: u16) -> Option<HFONT> {
        let px = crate::layout::scale(dpi, i32::from(size_dip.clamp(8, 256))).max(1);
        let mut lf = LOGFONTW {
            lfHeight: -px,
            lfWeight: FW_NORMAL as i32,
            lfCharSet: DEFAULT_CHARSET,
            lfQuality: CLEARTYPE_QUALITY,
            ..LOGFONTW::default()
        };
        let encoded = wide(family);
        let len = encoded.len().min(lf.lfFaceName.len());
        lf.lfFaceName[..len].copy_from_slice(&encoded[..len]);
        let handle = crate::native::create_font(&lf);
        (!handle.is_null()).then_some(handle)
    }

    pub(crate) struct Fonts {
        handles: Vec<HFONT>,
        message_font: LOGFONTW,
        dpi: u32,
        /// Cached 16-DIP vector icon font (Segoe Fluent Icons or MDL2 fallback).
        icon_default: Option<HFONT>,
        /// Lazily cached custom-size vector icon fonts for `Ui.icon`, freed on drop.
        icon_sized: RefCell<BTreeMap<u16, HFONT>>,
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
                dpi,
                icon_default: None,
                icon_sized: RefCell::new(BTreeMap::new()),
            };
            for role in FontRole::ALL {
                let font = crate::native::create_font(&role.metrics(metrics.lfMessageFont));
                if font.is_null() {
                    return Err(format!(
                        "cannot create Windows message font: {}",
                        std::io::Error::last_os_error()
                    ));
                }
                fonts.handles.push(font);
            }
            fonts.icon_default =
                icon_font_family().and_then(|family| create_icon_font(family, dpi, 16));
            Ok(fonts)
        }

        pub(crate) fn get(&self, role: FontRole) -> HFONT {
            self.handles[role as usize]
        }

        pub(crate) fn body_strong(&self) -> HFONT {
            self.get(FontRole::BodyStrong)
        }

        /// Return the cached per-DPI Segoe Fluent Icons (or MDL2) font at `size_dip`
        /// (16 DIP uses the pre-created default handle), or `None` if unavailable.
        pub(crate) fn icon(&self, size_dip: u16) -> Option<HFONT> {
            let size = size_dip.clamp(8, 256);
            if size == 16 {
                return self.icon_default;
            }
            let family = icon_font_family()?;
            let mut sized = self.icon_sized.borrow_mut();
            if let Some(&handle) = sized.get(&size) {
                return Some(handle);
            }
            let handle = create_icon_font(family, self.dpi, size)?;
            sized.insert(size, handle);
            Some(handle)
        }

        pub(crate) fn packaged_metrics(&self, role: FontRole) -> LOGFONTW {
            role.metrics(self.message_font)
        }
    }

    impl Drop for Fonts {
        fn drop(&mut self) {
            for &font in &self.handles {
                // The callers have discarded all views, or selected the new fonts.
                crate::native::delete_object(font);
            }
            if let Some(font) = self.icon_default.take() {
                crate::native::delete_object(font);
            }
            for (_, font) in std::mem::take(self.icon_sized.get_mut()) {
                crate::native::delete_object(font);
            }
        }
    }

    pub(crate) struct Palette {
        background: COLORREF,
        foreground: COLORREF,
        surface: COLORREF,
        accent: COLORREF,
        caption: Option<COLORREF>,
        border: WindowBorder,
        corners: WindowCorners,
        high_contrast: bool,
        dark: bool,
        rtl: bool,
        /// Whether the app chose its own accent or palette tokens.
        custom: bool,
        /// The system field fill when it differs from the background: a
        /// light dialog paints its face in `COLOR_BTNFACE`, but its edits,
        /// lists and trees keep `COLOR_WINDOW`.
        system_field: Option<COLORREF>,
        /// The backdrop showing through the window ground and the color
        /// that keys it, when one applies.
        ground: Option<(Material, COLORREF)>,
    }

    /// Fluent's dark window, layer and text colors.
    const DARK: (COLORREF, COLORREF, COLORREF) = (0x0020_2020, 0x00ff_ffff, 0x002b_2b2b);

    /// The tone a system material settles to without a palette, from
    /// Fluent's fallback colors: what text on it anti-aliases against.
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

    /// The color that keys a backdrop through the controls on the window
    /// ground: the ground color one step less blue, which no fill derived
    /// from the palette matches by accident. A step down keeps it no
    /// lighter than the ground, so light fields never take it as their fill.
    pub(crate) fn ground_key(ground: COLORREF) -> COLORREF {
        if ground & 0x00ff_0000 == 0 {
            ground + 0x0001_0000
        } else {
            ground - 0x0001_0000
        }
    }

    /// Surface fill of a `Ui.panel`.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) enum PanelSurface {
        #[default]
        Inset,
        Elevated,
        AccentTint,
        Transparent,
        /// An elevated card that shows its own baked shader backdrop.
        Shader,
    }

    impl PanelSurface {
        pub(crate) fn parse(surface: Option<&str>, legacy_accent_tint: bool) -> Self {
            match surface {
                Some("elevated") => Self::Elevated,
                Some("accent-tint") => Self::AccentTint,
                Some("transparent") => Self::Transparent,
                Some("shader") => Self::Shader,
                Some(_) => Self::Inset,
                None if legacy_accent_tint => Self::AccentTint,
                None => Self::Inset,
            }
        }
    }

    /// Border style of a `Ui.panel`.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) enum PanelBorder {
        #[default]
        None,
        Subtle,
        TopSubtle,
        Outline,
    }

    impl PanelBorder {
        pub(crate) fn parse(border: Option<&str>, legacy_outline: bool) -> Self {
            match border {
                Some("subtle") => Self::Subtle,
                Some("top-subtle") => Self::TopSubtle,
                Some("outline") => Self::Outline,
                Some(_) => Self::None,
                None if legacy_outline => Self::Outline,
                None => Self::None,
            }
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
                let mut system_field = None;
                // Dialogs and contrast themes keep a solid ground.
                let material = Some(appearance.material).filter(|&material| {
                    !high_contrast
                        && style & WS_EX_DLGMODALFRAME == 0
                        && crate::theme::ground::supported(material)
                });
                let (background, foreground, mut surface) =
                    if let (false, Some(tokens)) = (high_contrast, appearance.palette) {
                        let tokens = tokens[usize::from(dark)];
                        (tokens.window, tokens.text, tokens.surface)
                    } else if let Some(tone) =
                        material.and_then(|material| material_tone(material, dark))
                    {
                        // The material's own fallback tone, which text
                        // anti-aliases against, with layers over it.
                        if dark {
                            (tone, DARK.1, DARK.2)
                        } else {
                            (
                                tone,
                                GetSysColor(COLOR_WINDOWTEXT),
                                mix(tone, 0x00ff_ffff, 50),
                            )
                        }
                    } else if dark {
                        DARK
                    } else {
                        let (background, foreground) = if style & WS_EX_DLGMODALFRAME != 0 {
                            system_field = Some(GetSysColor(COLOR_WINDOW));
                            (COLOR_BTNFACE, COLOR_BTNTEXT)
                        } else {
                            (COLOR_WINDOW, COLOR_WINDOWTEXT)
                        };
                        let background = GetSysColor(background);
                        let foreground = GetSysColor(foreground);
                        (background, foreground, mix(background, foreground, 4))
                    };
                let ground = material.map(|material| {
                    // Fields stay opaque: light ones keep their own fill
                    // rather than the keyed ground.
                    if !dark {
                        system_field = Some(if appearance.palette.is_some() {
                            background
                        } else {
                            GetSysColor(COLOR_WINDOW)
                        });
                    }
                    // Fills derive from the ground color itself, so only
                    // the ground and what matches it show the backdrop.
                    let key = ground_key(background);
                    if surface == background {
                        surface = key;
                    }
                    (material, key)
                });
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
                    border: if high_contrast {
                        WindowBorder::System
                    } else {
                        appearance.border
                    },
                    corners: appearance.corners,
                    high_contrast,
                    dark,
                    rtl: system.rtl || style & (WS_EX_LAYOUTRTL | WS_EX_RTLREADING) != 0,
                    custom: appearance.accent.is_some() || appearance.palette.is_some(),
                    system_field,
                    ground,
                }
            }
        }

        /// The window ground: under a backdrop, the color that keys it.
        pub(crate) fn background(&self) -> COLORREF {
            self.ground.map_or(self.background, |(_, key)| key)
        }

        /// The backdrop behind the window ground and the color that keys
        /// it: a control pixel in exactly this color shows the backdrop.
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

        /// Whether custom-painted controls should use crisp sharp architectural
        /// corners (`WindowCorners::Square`) instead of Fluent rounding.
        pub(crate) fn square_corners(&self) -> bool {
            self.corners == WindowCorners::Square
        }

        /// The text color for a control filled with `fill`: the palette's
        /// text, or black or white where that would fall below 4.5:1.
        /// Contrast themes keep their paired system colors.
        pub(crate) fn foreground_on(&self, fill: COLORREF) -> COLORREF {
            if self.high_contrast {
                self.foreground
            } else {
                readable(self.foreground, self.foreground, fill, 4.5)
            }
        }

        /// Whether controls should use their dark theme classes.
        pub(crate) fn dark(&self) -> bool {
            self.dark
        }

        /// The fill behind editable fields, lists and trees on `surface`,
        /// the fill of the panel or window they sit on. A light field is
        /// never darker than that surface: on a card lighter than the field
        /// fill, such as a custom palette's Elevated card, it takes the
        /// card's fill instead of looking recessed. Dark and contrast
        /// themes keep their fixed field fill.
        pub(crate) fn field_on(&self, surface: COLORREF) -> COLORREF {
            if self.dark {
                return self.surface;
            }
            let field = self.system_field.unwrap_or(self.background);
            if !self.high_contrast && luminance(surface) > luminance(field) {
                surface
            } else {
                field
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

        pub(crate) fn panel(
            &self,
            parent_background: COLORREF,
            surface: PanelSurface,
            border: PanelBorder,
            radius_dip: u16,
        ) -> Paint {
            let background = match surface {
                PanelSurface::Transparent => parent_background,
                _ if self.high_contrast => self.background,
                PanelSurface::Inset => self.surface,
                PanelSurface::Elevated | PanelSurface::Shader => {
                    if self.dark {
                        mix(self.surface, 0x00ff_ffff, 6)
                    } else if self.custom {
                        mix(self.background, 0x00ff_ffff, 85)
                    } else {
                        0x00ff_ffff
                    }
                }
                PanelSurface::AccentTint => mix(self.background, self.accent, 13),
            };
            let border_color = match border {
                PanelBorder::None => None,
                PanelBorder::Subtle | PanelBorder::TopSubtle => Some(if self.high_contrast {
                    self.foreground
                } else if self.dark {
                    mix(background, 0x00ff_ffff, 10)
                } else {
                    mix(background, self.foreground, 12)
                }),
                PanelBorder::Outline => Some(if self.high_contrast {
                    self.foreground
                } else {
                    readable(
                        mix(background, self.foreground, 28),
                        self.foreground,
                        background,
                        3.0,
                    )
                }),
            };
            let elevation = (matches!(surface, PanelSurface::Elevated | PanelSurface::Shader)
                && !self.high_contrast)
                .then(|| {
                    if self.dark {
                        mix(parent_background, 0, 35)
                    } else {
                        mix(parent_background, 0, 10)
                    }
                });
            Paint {
                background,
                foreground: self.foreground,
                border: border_color,
                format: 0,
                panel: true,
                top_border_only: border == PanelBorder::TopSubtle,
                tabular: false,
                glyph: None,
                outer_background: parent_background,
                radius_dip,
                elevation,
            }
        }

        pub(crate) fn divider(&self, background: COLORREF) -> Paint {
            let line = self.divider_color(background);
            Paint {
                background: line,
                foreground: self.foreground,
                border: None,
                format: 0,
                panel: true,
                top_border_only: false,
                tabular: false,
                glyph: None,
                outer_background: background,
                radius_dip: 0,
                elevation: None,
            }
        }

        pub(crate) fn divider_color(&self, background: COLORREF) -> COLORREF {
            if self.high_contrast {
                self.foreground
            } else if self.dark {
                mix(background, 0x00ff_ffff, 10)
            } else {
                mix(background, self.foreground, 12)
            }
        }

        pub(crate) fn splitter(&self, background: COLORREF) -> SplitterColors {
            let hairline = self.divider_color(background);
            let accent = if self.high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                unsafe { GetSysColor(COLOR_HIGHLIGHT) }
            } else {
                self.accent_fill(background)
            };
            SplitterColors {
                background,
                hairline,
                accent,
                focus: self.foreground_on(background),
                high_contrast: self.high_contrast,
            }
        }

        pub(crate) fn text(
            &self,
            background: COLORREF,
            tone: &str,
            align: &str,
            ellipsis: bool,
        ) -> Paint {
            self.text_styled(background, tone, align, ellipsis, false)
        }

        pub(crate) fn text_styled(
            &self,
            background: COLORREF,
            tone: &str,
            align: &str,
            ellipsis: bool,
            tabular: bool,
        ) -> Paint {
            let foreground = self.semantic_text(CellTone::parse(Some(tone)), background);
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
                top_border_only: false,
                tabular,
                glyph: None,
                outer_background: background,
                radius_dip: 0,
                elevation: None,
            }
        }

        /// Paint parameters for a standalone `Ui.icon` vector glyph tinted with `tone`.
        pub(crate) fn icon(
            &self,
            background: COLORREF,
            tone: CellTone,
            glyph: Option<char>,
        ) -> Paint {
            Paint {
                background,
                foreground: self.semantic_text(tone, background),
                border: None,
                format: DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX,
                panel: false,
                top_border_only: false,
                tabular: false,
                glyph,
                outer_background: background,
                radius_dip: 0,
                elevation: None,
            }
        }

        /// Semantic plain text foreground on `background`, guaranteed >= 4.5:1
        /// outside High Contrast.
        pub(crate) fn semantic_text(&self, tone: CellTone, background: COLORREF) -> COLORREF {
            if self.high_contrast {
                return self.foreground;
            }
            let dark_bg = luminance(background) < 0.2;
            let preferred = match tone {
                CellTone::Primary => self.foreground,
                CellTone::Secondary => mix(self.foreground, background, 34),
                CellTone::Accent => self.accent,
                CellTone::Positive => {
                    if dark_bg {
                        color(0x6C, 0xCB, 0x5F)
                    } else {
                        color(0x0F, 0x7B, 0x0F)
                    }
                }
                CellTone::Warning => {
                    if dark_bg {
                        color(0xFC, 0xE1, 0x00)
                    } else {
                        color(0x9D, 0x5D, 0x00)
                    }
                }
                CellTone::Critical => {
                    if dark_bg {
                        color(0xFF, 0x99, 0xA4)
                    } else {
                        color(0xC4, 0x2B, 0x1C)
                    }
                }
            };
            readable(preferred, self.foreground, background, 4.5)
        }

        /// Tinted pill badge fill and WCAG AA >= 4.5:1 foreground text for `tone`
        /// sitting on `field`. High Contrast uses system foreground + outline.
        pub(crate) fn pill(&self, tone: CellTone, field: COLORREF) -> PillColors {
            if self.high_contrast {
                return PillColors {
                    fill: field,
                    text: self.foreground,
                };
            }
            let dark_bg = luminance(field) < 0.2;
            let fill = match tone {
                CellTone::Primary => mix(field, self.foreground, if dark_bg { 16 } else { 10 }),
                CellTone::Secondary => mix(field, self.foreground, if dark_bg { 12 } else { 8 }),
                CellTone::Accent => mix(field, self.accent, if dark_bg { 22 } else { 14 }),
                CellTone::Positive => {
                    if dark_bg {
                        color(0x1C, 0x3B, 0x1E)
                    } else {
                        color(0xDF, 0xF6, 0xDD)
                    }
                }
                CellTone::Warning => {
                    if dark_bg {
                        color(0x43, 0x35, 0x19)
                    } else {
                        color(0xFF, 0xF4, 0xCE)
                    }
                }
                CellTone::Critical => {
                    if dark_bg {
                        color(0x44, 0x27, 0x26)
                    } else {
                        color(0xFD, 0xE7, 0xE9)
                    }
                }
            };
            let dark_pill = luminance(fill) < 0.2;
            let preferred = match tone {
                CellTone::Primary => self.foreground,
                CellTone::Secondary => mix(self.foreground, fill, 24),
                CellTone::Accent => self.accent,
                CellTone::Positive => {
                    if dark_pill {
                        color(0x6C, 0xCB, 0x5F)
                    } else {
                        color(0x0F, 0x7B, 0x0F)
                    }
                }
                CellTone::Warning => {
                    if dark_pill {
                        color(0xFC, 0xE1, 0x00)
                    } else {
                        color(0x9D, 0x5D, 0x00)
                    }
                }
                CellTone::Critical => {
                    if dark_pill {
                        color(0xFF, 0x99, 0xA4)
                    } else {
                        color(0xC4, 0x2B, 0x1C)
                    }
                }
            };
            PillColors {
                fill,
                text: readable(preferred, self.foreground, fill, 4.5),
            }
        }

        pub(crate) fn semantic_colors(
            &self,
            background: COLORREF,
            field: COLORREF,
        ) -> SemanticColors {
            SemanticColors {
                text: CellTone::ALL.map(|tone| self.semantic_text(tone, background)),
                pill: CellTone::ALL.map(|tone| self.pill(tone, field)),
            }
        }
    }

    const fn color(red: u8, green: u8, blue: u8) -> COLORREF {
        u32::from_le_bytes([red, green, blue, 0])
    }

    fn mix(from: COLORREF, toward: COLORREF, percent: u16) -> COLORREF {
        let from = from.to_le_bytes();
        let toward = toward.to_le_bytes();
        u32::from_le_bytes(std::array::from_fn(|index| {
            ((u16::from(from[index]) * (100 - percent) + u16::from(toward[index]) * percent) / 100)
                as u8
        }))
    }

    /// Blend two `COLORREF` colors by `t` in `0.0..=1.0`.
    pub(crate) fn mix_color(from: COLORREF, toward: COLORREF, t: f32) -> COLORREF {
        let t = t.clamp(0.0, 1.0);
        let from = from.to_le_bytes();
        let toward = toward.to_le_bytes();
        u32::from_le_bytes(std::array::from_fn(|index| {
            (f32::from(from[index]) + (f32::from(toward[index]) - f32::from(from[index])) * t)
                .round()
                .clamp(0.0, 255.0) as u8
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

    /// The Fluent switch: a 40Ã—20 DIP pill with a 12 DIP thumb (14 when
    /// hovered) and the label 8 DIP from the track. Right to left puts the
    /// track at the right edge and the on position at its left end.
    pub(crate) fn switch_layout(
        client: RECT,
        dpi: u32,
        on: bool,
        hot: bool,
        rtl: bool,
    ) -> SwitchLayout {
        let dip = |value| crate::layout::scale(dpi, value);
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

    /// Antialiased BGRA pixels for the track rectangle, composited over the
    /// background, in top-down rows, written into a reusable thread-local buffer.
    #[cfg(test)]
    pub(crate) fn with_switch_pixels<R>(
        layout: &SwitchLayout,
        colors: SwitchColors,
        background: COLORREF,
        on: bool,
        stroke: f32,
        f: impl FnOnce(&[u32]) -> R,
    ) -> R {
        let thumb = layout.thumb;
        let thumb_radius = (thumb.right - thumb.left) as f32 / 2.0;
        let thumb_center = (
            (thumb.left + thumb.right) as f32 / 2.0,
            (thumb.top + thumb.bottom) as f32 / 2.0,
        );
        with_switch_pixels_at(
            layout.track,
            thumb_center,
            thumb_radius,
            colors,
            background,
            None,
            if on { 1.0 } else { 0.0 },
            stroke,
            false,
            f,
        )
    }

    /// Signed distance to an axis-aligned rounded box centered at `(cx, cy)`
    /// with half-extents `(hx, hy)` and corner radius `r`.
    fn sd_round_rect(x: f32, y: f32, cx: f32, cy: f32, hx: f32, hy: f32, r: f32) -> f32 {
        let r = r.min(hx).min(hy).max(0.0);
        let qx = (x - cx).abs() - (hx - r);
        let qy = (y - cy).abs() - (hy - r);
        let outside = (qx.max(0.0).powi(2) + qy.max(0.0).powi(2)).sqrt();
        let inside = qx.max(qy).min(0.0);
        outside + inside - r
    }

    /// Antialiased BGRA pixels for a toggle switch at continuous animation
    /// `progress` in `0.0..=1.0` (`0.0` = off, `1.0` = on), smoothly gliding
    /// the thumb X and crossfading track fill & thumb color. When `backdrop`
    /// is supplied (top-down BGR pixels matching `layout.track`), uncovered
    /// pixels and antialiased edges blend directly over the baked shader.
    /// When `square` is true, renders a crisp rectangular track and square
    /// inner thumb (1–2 DIP radius) instead of a capsule and circle.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn with_switch_pixels_progress<R>(
        layout: &SwitchLayout,
        colors: SwitchColors,
        background: COLORREF,
        backdrop: Option<&[u32]>,
        progress: f32,
        rtl: bool,
        stroke: f32,
        square: bool,
        f: impl FnOnce(&[u32]) -> R,
    ) -> R {
        let progress = progress.clamp(0.0, 1.0);
        let track = layout.track;
        let height = track.bottom - track.top;
        let size = layout.thumb.right - layout.thumb.left;
        let inset = (height - size) / 2;
        let left_x = (track.left + inset) as f32 + size as f32 / 2.0;
        let right_x = (track.right - inset - size) as f32 + size as f32 / 2.0;
        let (off_x, on_x) = if rtl {
            (right_x, left_x)
        } else {
            (left_x, right_x)
        };
        let thumb_center = (
            off_x + (on_x - off_x) * progress,
            (layout.thumb.top + layout.thumb.bottom) as f32 / 2.0,
        );
        with_switch_pixels_at(
            track,
            thumb_center,
            size as f32 / 2.0,
            colors,
            background,
            backdrop,
            progress,
            stroke,
            square,
            f,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn with_switch_pixels_at<R>(
        track: RECT,
        thumb_center: (f32, f32),
        thumb_radius: f32,
        colors: SwitchColors,
        background: COLORREF,
        backdrop: Option<&[u32]>,
        progress: f32,
        stroke: f32,
        square: bool,
        f: impl FnOnce(&[u32]) -> R,
    ) -> R {
        let (width, height) = (track.right - track.left, track.bottom - track.top);
        let radius = height as f32 / 2.0;
        let ends = (track.left as f32 + radius, track.right as f32 - radius);
        let middle = track.top as f32 + radius;
        let track_cx = (track.left + track.right) as f32 / 2.0;
        let track_cy = (track.top + track.bottom) as f32 / 2.0;
        let track_hx = width as f32 / 2.0;
        let track_hy = height as f32 / 2.0;
        let square_track_r = (stroke * 1.5).clamp(1.0, 2.0);
        let square_thumb_r = stroke.clamp(1.0, 1.5);
        let coverage = |distance: f32| (0.5 - distance).clamp(0.0, 1.0);
        let blend = |under: [f32; 3], color: COLORREF, amount: f32| {
            let color = color.to_le_bytes();
            std::array::from_fn(|index| {
                under[index] + (f32::from(color[index]) - under[index]) * amount
            })
        };
        let solid = background.to_le_bytes().map(f32::from);
        let solid = [solid[0], solid[1], solid[2]];
        let knob = if progress <= 0.0 {
            colors.off
        } else if progress >= 1.0 {
            colors.thumb
        } else {
            mix_color(colors.off, colors.thumb, progress)
        };
        let count = (width.max(0) * height.max(0)) as usize;
        CANVAS_BGR.with(|scratch| {
            let mut pixels = scratch.borrow_mut();
            pixels.clear();
            pixels.reserve(count);
            for row in 0..height {
                for column in 0..width {
                    let base = if let Some(under) = backdrop {
                        let index = (row * width + column) as usize;
                        let [blue, green, red, _] =
                            under.get(index).copied().unwrap_or(0).to_le_bytes();
                        [f32::from(red), f32::from(green), f32::from(blue)]
                    } else {
                        solid
                    };
                    let x = (track.left + column) as f32 + 0.5;
                    let y = (track.top + row) as f32 + 0.5;
                    let edge = if square {
                        sd_round_rect(x, y, track_cx, track_cy, track_hx, track_hy, square_track_r)
                    } else {
                        let nearest = x.clamp(ends.0, ends.1);
                        ((x - nearest).powi(2) + (y - middle).powi(2)).sqrt() - radius
                    };
                    let mut color = if progress >= 1.0 {
                        blend(base, colors.on, coverage(edge))
                    } else if progress <= 0.0 {
                        let ring = coverage(edge) - coverage(edge + stroke);
                        blend(base, colors.off, ring)
                    } else {
                        let ring = (coverage(edge) - coverage(edge + stroke)) * (1.0 - progress);
                        let under = blend(base, colors.off, ring);
                        blend(under, colors.on, coverage(edge) * progress)
                    };
                    let thumb_edge = if square {
                        sd_round_rect(
                            x,
                            y,
                            thumb_center.0,
                            thumb_center.1,
                            thumb_radius,
                            thumb_radius,
                            square_thumb_r,
                        )
                    } else {
                        ((x - thumb_center.0).powi(2) + (y - thumb_center.1).powi(2)).sqrt()
                            - thumb_radius
                    };
                    color = blend(color, knob, coverage(thumb_edge));
                    // COLORREF is red-first; a DIB pixel is blue-first.
                    let [red, green, blue] = color.map(|channel| channel.round() as u8);
                    pixels.push(u32::from_le_bytes([blue, green, red, 0]));
                }
            }
            let result = f(&pixels);
            if pixels.capacity() > MAX_SCRATCH_PIXELS {
                pixels.clear();
                pixels.shrink_to_fit();
            }
            result
        })
    }

    /// Antialiased BGRA pixels for the track rectangle, for tests.
    #[cfg(test)]
    pub(crate) fn switch_pixels(
        layout: &SwitchLayout,
        colors: SwitchColors,
        background: COLORREF,
        on: bool,
        stroke: f32,
    ) -> Vec<u32> {
        with_switch_pixels(layout, colors, background, on, stroke, |pixels| {
            pixels.to_vec()
        })
    }

    /// Black or white, whichever reads better on a fill. The better of the
    /// two always reaches at least 4.58:1, so text on any fill passes 4.5:1.
    pub(crate) fn ink(fill: COLORREF) -> COLORREF {
        if contrast(0x00ff_ffff, fill) >= contrast(0, fill) {
            0x00ff_ffff
        } else {
            0
        }
    }

    fn button_text(preferred: COLORREF, fills: [COLORREF; 3]) -> COLORREF {
        let candidate = readable(preferred, preferred, fills[0], 4.5);
        if fills.iter().all(|&bg| contrast(candidate, bg) >= 4.5) {
            candidate
        } else if fills.iter().all(|&bg| contrast(0, bg) >= 4.5) {
            0
        } else if fills.iter().all(|&bg| contrast(0x00ff_ffff, bg) >= 4.5) {
            0x00ff_ffff
        } else {
            ink(fills[0])
        }
    }

    /// Selected rows in lists, trees and grids. The focused fill keeps 3:1
    /// against the field; both fills carry 4.5:1 text.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct Selection {
        pub(crate) fill: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) muted: COLORREF,
        pub(crate) muted_text: COLORREF,
    }

    /// Resolve a control corner radius in pixels: preserves `rounded_dip` for
    /// standard Fluent schemes, and tightens to a crisp `1 DIP` architectural
    /// bevel (or `0` when `rounded_dip == 0`) under `WindowCorners::Square`.
    pub(crate) fn control_radius(square: bool, rounded_dip: i32, dpi: u32) -> f32 {
        if !square {
            crate::layout::scale(dpi, rounded_dip) as f32
        } else if rounded_dip <= 0 {
            0.0
        } else {
            crate::layout::scale(dpi, 1).max(1) as f32
        }
    }

    /// A Fluent push button's colors across rest, hover, and pressed states.
    /// Every state keeps at least 4.5:1 text contrast.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct ButtonPalette {
        pub(crate) fill: COLORREF,
        pub(crate) hover: COLORREF,
        pub(crate) pressed: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) border: Option<COLORREF>,
        pub(crate) bottom_border: Option<COLORREF>,
        pub(crate) square: bool,
    }

    /// A flat button face, used for disabled buttons that draw themselves.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct ButtonFace {
        pub(crate) fill: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) square: bool,
    }

    /// Slider and progress colors: an accent fill over a neutral track, and
    /// a slider thumb ringed in the track color.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct RangeColors {
        pub(crate) fill: COLORREF,
        pub(crate) track: COLORREF,
        pub(crate) thumb: COLORREF,
        pub(crate) square: bool,
    }

    /// Colors for a Fluent 2 dual-handle `Ui.range_slider` with optional histogram preview.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) struct RangeSliderColors {
        pub(crate) background: COLORREF,
        pub(crate) fill: COLORREF,
        pub(crate) track: COLORREF,
        pub(crate) thumb: COLORREF,
        pub(crate) thumb_border: COLORREF,
        pub(crate) focus: COLORREF,
        pub(crate) hist_active: COLORREF,
        pub(crate) hist_inactive: COLORREF,
        pub(crate) disabled_track: COLORREF,
        pub(crate) disabled_fill: COLORREF,
        pub(crate) dark: bool,
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    /// Column headers above a list or grid.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct HeaderColors {
        pub(crate) fill: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) line: COLORREF,
    }

    /// Tinted pill badge fill and foreground text.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct PillColors {
        pub(crate) fill: COLORREF,
        pub(crate) text: COLORREF,
    }

    /// Resolved semantic foreground and pill badge colors for every `CellTone`.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct SemanticColors {
        pub(crate) text: [COLORREF; 6],
        pub(crate) pill: [PillColors; 6],
    }

    /// Modern Fluent colors for report tables (`ListView` and `DataGrid`).
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct ListColors {
        pub(crate) field: COLORREF,
        pub(crate) hover: COLORREF,
        pub(crate) divider: COLORREF,
        pub(crate) selected_fill: COLORREF,
        pub(crate) selected_inactive: COLORREF,
        pub(crate) accent_bar: COLORREF,
        pub(crate) semantic: SemanticColors,
        pub(crate) selected_semantic: SemanticColors,
        pub(crate) heat: [PillColors; 6],
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    /// Colors for modern Fluent underline and segmented tab strips.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct TabColors {
        pub(crate) accent: COLORREF,
        pub(crate) surface: COLORREF,
        pub(crate) hover_fill: COLORREF,
        pub(crate) active_fill: COLORREF,
        pub(crate) active_border: COLORREF,
        pub(crate) line: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) muted_text: COLORREF,
        pub(crate) badge_fill: COLORREF,
        pub(crate) badge_text: COLORREF,
        pub(crate) active_badge_fill: COLORREF,
        pub(crate) active_badge_text: COLORREF,
        pub(crate) square: bool,
    }

    /// Colors for an interactive `Ui.split_pane` splitter bar.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) struct SplitterColors {
        pub(crate) background: COLORREF,
        pub(crate) hairline: COLORREF,
        pub(crate) accent: COLORREF,
        pub(crate) focus: COLORREF,
        pub(crate) high_contrast: bool,
    }

    /// Colors for modern Fluent rounded file drop targets.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct DropTargetColors {
        pub(crate) accent: COLORREF,
        pub(crate) idle_fill: COLORREF,
        pub(crate) active_fill: COLORREF,
        pub(crate) idle_border: COLORREF,
        pub(crate) label_text: COLORREF,
        pub(crate) active_label_text: COLORREF,
    }

    /// Colors for Fluent `Canvas`-painted checkboxes and radio buttons.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct CheckColors {
        pub(crate) field: COLORREF,
        pub(crate) field_hover: COLORREF,
        pub(crate) field_pressed: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) border_hover: COLORREF,
        pub(crate) accent: COLORREF,
        pub(crate) accent_hover: COLORREF,
        pub(crate) accent_pressed: COLORREF,
        pub(crate) glyph: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) focus: COLORREF,
    }

    /// Colors for Fluent input fields, combo boxes, list boxes, and tree views.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct FieldColors {
        pub(crate) outer: COLORREF,
        pub(crate) fill: COLORREF,
        pub(crate) fill_hover: COLORREF,
        pub(crate) fill_pressed: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) border_hover: COLORREF,
        pub(crate) bottom_border: COLORREF,
        pub(crate) accent: COLORREF,
        pub(crate) critical: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) muted_text: COLORREF,
        pub(crate) selected_fill: COLORREF,
        pub(crate) selected_inactive: COLORREF,
        pub(crate) hover_row: COLORREF,
        pub(crate) focus: COLORREF,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    /// Colors for a Fluent inline notification banner (`Ui.info_bar`).
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct InfoBarColors {
        pub(crate) severity: InfoBarSeverity,
        pub(crate) outer_bg: COLORREF,
        pub(crate) fill: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) icon_bg: COLORREF,
        pub(crate) icon_fg: COLORREF,
        pub(crate) title: COLORREF,
        pub(crate) message: COLORREF,
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    /// Colors for an accessible hyperlink (`Ui.link`).
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct LinkColors {
        pub(crate) background: COLORREF,
        pub(crate) text: COLORREF,
        pub(crate) hover: COLORREF,
        pub(crate) pressed: COLORREF,
        pub(crate) disabled: COLORREF,
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
    }

    /// Colors for a Fluent Windows 11 settings accordion card (`Ui.expander`).
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct ExpanderColors {
        pub(crate) outer_bg: COLORREF,
        pub(crate) fill: COLORREF,
        pub(crate) hover: COLORREF,
        pub(crate) pressed: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) divider: COLORREF,
        pub(crate) title: COLORREF,
        pub(crate) subtitle: COLORREF,
        pub(crate) chevron: COLORREF,
        pub(crate) disabled_text: COLORREF,
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    /// Colors for a Fluent search input (`Ui.search_box`).
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) struct SearchBoxColors {
        pub(crate) outer_bg: COLORREF,
        pub(crate) fill: COLORREF,
        pub(crate) border: COLORREF,
        pub(crate) bottom_border: COLORREF,
        pub(crate) focus_accent: COLORREF,
        pub(crate) icon: COLORREF,
        pub(crate) hover_fill: COLORREF,
        pub(crate) pressed_fill: COLORREF,
        pub(crate) disabled_fill: COLORREF,
        pub(crate) disabled_text: COLORREF,
        pub(crate) high_contrast: bool,
        pub(crate) rtl: bool,
        pub(crate) square: bool,
    }

    impl Palette {
        /// Whether lists and dropdowns replace the system selection with the
        /// accent: the app chose an accent or palette and no contrast theme
        /// is active.
        pub(crate) fn accented(&self) -> bool {
            self.custom && !self.high_contrast
        }

        /// Whether sliders and progress bars draw themselves: anything but
        /// the light system palette (and always over a shader backdrop),
        /// outside contrast themes.
        pub(crate) fn custom_ranges(&self) -> bool {
            !self.high_contrast
                && (self.dark
                    || self.custom
                    || self
                        .ground
                        .is_some_and(|(material, _)| material == Material::Shader))
        }

        fn accent_fill(&self, background: COLORREF) -> COLORREF {
            readable(self.accent, self.foreground, background, 3.0)
        }

        pub(crate) fn selection(&self, field: COLORREF) -> Option<Selection> {
            if !self.accented() {
                return None;
            }
            let fill = self.accent_fill(field);
            let muted = mix(field, fill, 28);
            Some(Selection {
                fill,
                text: ink(fill),
                muted,
                muted_text: readable(self.foreground, self.foreground, muted, 4.5),
            })
        }

        pub(crate) fn button(
            &self,
            background: COLORREF,
            emphasis: ButtonEmphasis,
            window_default: bool,
        ) -> Option<ButtonPalette> {
            let mut colors = self.button_states(background, emphasis, window_default)?;
            // A hover or pressed fill in the ground key would show the
            // backdrop instead of the state: step it off the key.
            if let Some((_, key)) = self.ground {
                for state in [&mut colors.hover, &mut colors.pressed] {
                    if *state == key {
                        *state = ground_key(key);
                    }
                }
            }
            Some(colors)
        }

        fn button_states(
            &self,
            background: COLORREF,
            emphasis: ButtonEmphasis,
            window_default: bool,
        ) -> Option<ButtonPalette> {
            if self.high_contrast {
                return None;
            }
            Some(match emphasis {
                ButtonEmphasis::Accent => {
                    let fill = self.accent_fill(background);
                    let text = ink(fill);
                    // Fluent lightens hover and pressed fills toward the container,
                    // here only as far as the text stays readable.
                    let state = |percent: u16| {
                        (0..=percent)
                            .rev()
                            .step_by(2)
                            .map(|step| mix(fill, background, step))
                            .find(|&color| contrast(text, color) >= 4.5)
                            .unwrap_or(fill)
                    };
                    ButtonPalette {
                        fill,
                        hover: state(10),
                        pressed: state(20),
                        text,
                        border: None,
                        bottom_border: None,
                        square: self.square_corners(),
                    }
                }
                ButtonEmphasis::Standard => {
                    let dark = self.dark || luminance(background) < 0.2;
                    let (fill, hover, pressed, border, bottom_border) = if dark {
                        (
                            mix(background, 0x00ff_ffff, 7),
                            mix(background, 0x00ff_ffff, 11),
                            mix(background, 0x00ff_ffff, 4),
                            Some(if window_default {
                                self.accent_fill(background)
                            } else {
                                mix(background, 0x00ff_ffff, 14)
                            }),
                            None,
                        )
                    } else {
                        let fill = mix(background, 0x00ff_ffff, 70);
                        (
                            fill,
                            mix(fill, self.foreground, 4),
                            mix(fill, self.foreground, 8),
                            Some(if window_default {
                                self.accent_fill(background)
                            } else {
                                mix(background, self.foreground, 14)
                            }),
                            (!window_default).then(|| mix(background, self.foreground, 22)),
                        )
                    };
                    ButtonPalette {
                        fill,
                        hover,
                        pressed,
                        text: button_text(self.foreground, [fill, hover, pressed]),
                        border,
                        bottom_border,
                        square: self.square_corners(),
                    }
                }
                ButtonEmphasis::Subtle => {
                    let fill = background;
                    let hover = mix(background, self.foreground, 6);
                    let pressed = mix(background, self.foreground, 11);
                    ButtonPalette {
                        fill,
                        hover,
                        pressed,
                        text: button_text(self.foreground, [fill, hover, pressed]),
                        border: None,
                        bottom_border: None,
                        square: self.square_corners(),
                    }
                }
                ButtonEmphasis::Critical => {
                    let dark = self.dark || luminance(background) < 0.2;
                    let preferred = if dark {
                        color(0xE0, 0x43, 0x43)
                    } else {
                        color(0xC4, 0x2B, 0x1C)
                    };
                    let fill = readable(preferred, self.foreground, background, 3.0);
                    let text = ink(fill);
                    let state = |percent: u16| {
                        (0..=percent)
                            .rev()
                            .step_by(2)
                            .map(|step| mix(fill, background, step))
                            .find(|&color| contrast(text, color) >= 4.5)
                            .unwrap_or(fill)
                    };
                    ButtonPalette {
                        fill,
                        hover: state(10),
                        pressed: state(20),
                        text,
                        border: None,
                        bottom_border: None,
                        square: self.square_corners(),
                    }
                }
            })
        }

        #[cfg(test)]
        pub(crate) fn accent_button(&self, background: COLORREF) -> Option<ButtonPalette> {
            self.button(background, ButtonEmphasis::Accent, false)
        }

        /// A disabled button: a flat, faint face with dimmed text that is
        /// clearly unlike an enabled button. Disabled text is exempt from the
        /// contrast minimum, as in Windows.
        pub(crate) fn disabled_button(&self, background: COLORREF) -> Option<ButtonFace> {
            (!self.high_contrast).then(|| ButtonFace {
                fill: mix(background, self.foreground, 5),
                border: mix(background, self.foreground, 16),
                text: mix(self.foreground, background, 58),
                square: self.square_corners(),
            })
        }

        pub(crate) fn range(&self, background: COLORREF) -> Option<RangeColors> {
            self.progress_range(background, CellTone::Accent)
        }

        /// Colors for a Fluent 2 dual-handle `Ui.range_slider`, including High Contrast
        /// system-color fallback and RTL direction.
        pub(crate) fn range_slider(&self, background: COLORREF) -> RangeSliderColors {
            if self.high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                let (highlight, gray) =
                    unsafe { (GetSysColor(COLOR_HIGHLIGHT), GetSysColor(COLOR_GRAYTEXT)) };
                return RangeSliderColors {
                    background,
                    fill: highlight,
                    track: self.foreground,
                    thumb: background,
                    thumb_border: self.foreground,
                    focus: self.foreground,
                    hist_active: highlight,
                    hist_inactive: gray,
                    disabled_track: gray,
                    disabled_fill: gray,
                    dark: luminance(background) < 0.2,
                    high_contrast: true,
                    rtl: self.rtl,
                    square: self.square_corners(),
                };
            }
            let dark_bg = luminance(background) < 0.2;
            let fill = readable(self.accent, self.foreground, background, 3.0);
            let track = readable(
                mix(background, self.foreground, 40),
                self.foreground,
                background,
                3.0,
            );
            let thumb = if luminance(background) < 0.3 {
                mix(background, 0x00ff_ffff, 18)
            } else {
                0x00ff_ffff
            };
            let thumb_border = if dark_bg {
                mix(thumb, 0x00ff_ffff, 18)
            } else {
                mix(background, self.foreground, 26)
            };
            RangeSliderColors {
                background,
                fill,
                track,
                thumb,
                thumb_border,
                focus: self.foreground_on(background),
                hist_active: mix(background, fill, if dark_bg { 78 } else { 72 }),
                hist_inactive: mix(background, self.foreground, if dark_bg { 20 } else { 16 }),
                disabled_track: mix(track, background, 48),
                disabled_fill: mix(fill, background, 52),
                dark: dark_bg,
                high_contrast: false,
                rtl: self.rtl,
                square: self.square_corners(),
            }
        }

        /// Progress bar colors for a semantic tone. Defers to native in High Contrast
        /// and on default light system windows when using the default `Accent` tone.
        pub(crate) fn progress_range(
            &self,
            background: COLORREF,
            tone: CellTone,
        ) -> Option<RangeColors> {
            self.progress_range_inner(background, tone, false)
        }

        /// Slider or progress colors forced onto the Fluent custom painter
        /// (outside High Contrast), used when sitting on a `ShaderSurface` card
        /// inside a solid light system window.
        pub(crate) fn shader_range(
            &self,
            background: COLORREF,
            tone: CellTone,
        ) -> Option<RangeColors> {
            self.progress_range_inner(background, tone, true)
        }

        fn progress_range_inner(
            &self,
            background: COLORREF,
            tone: CellTone,
            force_custom: bool,
        ) -> Option<RangeColors> {
            if self.high_contrast {
                return None;
            }
            if tone == CellTone::Accent && !self.custom_ranges() && !force_custom {
                return None;
            }
            let dark_bg = luminance(background) < 0.2;
            let preferred_fill = match tone {
                CellTone::Accent => self.accent,
                CellTone::Primary => self.foreground,
                CellTone::Secondary => mix(self.foreground, background, 34),
                CellTone::Positive => {
                    if dark_bg {
                        color(0x6C, 0xCB, 0x5F)
                    } else {
                        color(0x0F, 0x7B, 0x0F)
                    }
                }
                CellTone::Warning => {
                    if dark_bg {
                        color(0xFC, 0xE1, 0x00)
                    } else {
                        color(0x9D, 0x5D, 0x00)
                    }
                }
                CellTone::Critical => {
                    if dark_bg {
                        color(0xF1, 0x70, 0x7A)
                    } else {
                        color(0xC4, 0x2B, 0x1C)
                    }
                }
            };
            let fill = readable(preferred_fill, self.foreground, background, 3.0);
            let track = readable(
                mix(background, self.foreground, 40),
                self.foreground,
                background,
                3.0,
            );
            let thumb = if luminance(background) < 0.3 {
                mix(background, 0x00ff_ffff, 18)
            } else {
                0x00ff_ffff
            };
            Some(RangeColors {
                fill,
                track,
                thumb,
                square: self.square_corners(),
            })
        }

        pub(crate) fn header(&self, field: COLORREF) -> HeaderColors {
            if self.high_contrast {
                return HeaderColors {
                    fill: field,
                    text: self.foreground,
                    line: self.foreground,
                };
            }
            let fill = mix(field, self.foreground, 4);
            HeaderColors {
                fill,
                text: readable(mix(self.foreground, fill, 22), self.foreground, fill, 4.5),
                line: mix(fill, self.foreground, 14),
            }
        }

        /// Six-step monochromatic accent heat ramp from `field` toward
        /// `self.accent`, with guaranteed WCAG AA >= 4.5:1 text contrast on
        /// every shade. High Contrast preserves paired system colors.
        pub(crate) fn heat_ramp(&self, field: COLORREF) -> [PillColors; 6] {
            if self.high_contrast {
                return [PillColors {
                    fill: field,
                    text: self.foreground,
                }; 6];
            }
            let dark_bg = luminance(field) < 0.2;
            let percents: [u16; 6] = if dark_bg {
                [12, 24, 38, 54, 72, 90]
            } else {
                [8, 18, 31, 48, 70, 92]
            };
            percents.map(|percent| {
                let fill = mix(field, self.accent, percent);
                let text = if contrast(self.foreground, fill) >= 4.5 {
                    self.foreground
                } else {
                    ink(fill)
                };
                PillColors { fill, text }
            })
        }

        /// Modern Fluent report table colors for both Light and Dark mode.
        pub(crate) fn list(&self, field: COLORREF) -> ListColors {
            let heat = self.heat_ramp(field);
            if self.high_contrast {
                let semantic = self.semantic_colors(field, field);
                return ListColors {
                    field,
                    hover: field,
                    divider: self.foreground,
                    selected_fill: field,
                    selected_inactive: field,
                    accent_bar: self.foreground,
                    semantic,
                    selected_semantic: semantic,
                    heat,
                    high_contrast: true,
                    rtl: self.rtl,
                    square: self.square_corners(),
                };
            }
            let dark_bg = luminance(field) < 0.2;
            let accent_bar = self.accent_fill(field);
            let selected_fill = mix(field, accent_bar, if dark_bg { 20 } else { 12 });
            let selected_inactive = mix(field, self.foreground, if dark_bg { 9 } else { 6 });
            ListColors {
                field,
                hover: mix(field, self.foreground, 5),
                divider: mix(field, self.foreground, 7),
                selected_fill,
                selected_inactive,
                accent_bar,
                semantic: self.semantic_colors(field, field),
                selected_semantic: self.semantic_colors(selected_fill, field),
                heat,
                high_contrast: false,
                rtl: self.rtl,
                square: self.square_corners(),
            }
        }

        /// Fluent tab strip colors in both light and dark schemes; `None`
        /// under contrast themes so native system painting takes over.
        pub(crate) fn tabs(&self, background: COLORREF) -> Option<TabColors> {
            if self.high_contrast {
                return None;
            }
            let accent = self.accent_fill(background);
            let text = self.foreground_on(background);
            let muted_text = self.text(background, "secondary", "", false).foreground;
            let surface = mix(background, self.foreground, if self.dark { 7 } else { 6 });
            let hover_fill = mix(background, self.foreground, if self.dark { 8 } else { 6 });
            let active_fill = if self.dark {
                mix(background, 0x00ff_ffff, 14)
            } else {
                0x00ff_ffff
            };
            let active_border = mix(
                active_fill,
                self.foreground,
                if self.dark { 18 } else { 14 },
            );
            let line = mix(background, self.foreground, if self.dark { 16 } else { 14 });
            let badge_fill = mix(background, self.foreground, if self.dark { 14 } else { 10 });
            let badge_text = readable(muted_text, self.foreground, badge_fill, 4.5);
            let active_badge_fill = mix(background, accent, if self.dark { 26 } else { 16 });
            let active_badge_text = readable(accent, self.foreground, active_badge_fill, 4.5);
            Some(TabColors {
                accent,
                surface,
                hover_fill,
                active_fill,
                active_border,
                line,
                text,
                muted_text,
                badge_fill,
                badge_text,
                active_badge_fill,
                active_badge_text,
                square: self.square_corners(),
            })
        }

        /// Fluent file drop target colors in both light and dark schemes;
        /// `None` under contrast themes.
        pub(crate) fn drop_target(&self, background: COLORREF) -> Option<DropTargetColors> {
            if self.high_contrast {
                return None;
            }
            let accent = self.accent_fill(background);
            let idle_fill = mix(background, self.foreground, 3);
            let active_fill = mix(background, accent, 12);
            let idle_border = mix(idle_fill, self.foreground, if self.dark { 28 } else { 24 });
            let label_text = self.text(idle_fill, "secondary", "", false).foreground;
            let active_label_text = readable(accent, self.foreground, active_fill, 4.5);
            Some(DropTargetColors {
                accent,
                idle_fill,
                active_fill,
                idle_border,
                label_text,
                active_label_text,
            })
        }

        /// Fluent checkbox and radio button colors in both light and dark
        /// schemes; `None` under contrast themes so native painting takes over.
        pub(crate) fn check(&self, background: COLORREF) -> Option<CheckColors> {
            if self.high_contrast {
                return None;
            }
            let dark = self.dark || luminance(background) < 0.2;
            let accent = self.accent_fill(background);
            let glyph = ink(accent);
            let accent_state = |percent: u16| {
                (0..=percent)
                    .rev()
                    .step_by(2)
                    .map(|step| mix(accent, background, step))
                    .find(|&color| contrast(glyph, color) >= 4.5)
                    .unwrap_or(accent)
            };
            let field = if dark {
                mix(background, 0x00ff_ffff, 4)
            } else {
                mix(background, 0x00ff_ffff, 70)
            };
            let field_hover = if dark {
                mix(background, 0x00ff_ffff, 9)
            } else {
                mix(field, self.foreground, 4)
            };
            let field_pressed = if dark {
                mix(background, 0x00ff_ffff, 3)
            } else {
                mix(field, self.foreground, 8)
            };
            let border = readable(
                mix(background, self.foreground, if dark { 42 } else { 40 }),
                self.foreground,
                background,
                3.0,
            );
            let border_hover = mix(border, self.foreground, 25);
            let text = self.foreground_on(background);
            Some(CheckColors {
                field,
                field_hover,
                field_pressed,
                border,
                border_hover,
                accent,
                accent_hover: accent_state(10),
                accent_pressed: accent_state(20),
                glyph,
                text,
                focus: text,
            })
        }

        /// Fluent field, combo, list box, and tree view colors in both light
        /// and dark schemes; `None` under contrast themes so native painting
        /// takes over.
        pub(crate) fn field_colors(&self, outer: COLORREF, fill: COLORREF) -> Option<FieldColors> {
            if self.high_contrast {
                return None;
            }
            let dark = self.dark || luminance(fill) < 0.2;
            let accent = self.accent_fill(fill);
            let critical = self.semantic_text(CellTone::Critical, fill);
            let text = self.foreground_on(fill);
            let muted_text = self.text(fill, "secondary", "", false).foreground;
            let fill_hover = if dark {
                mix(fill, 0x00ff_ffff, 6)
            } else {
                mix(fill, self.foreground, 3)
            };
            let fill_pressed = if dark {
                mix(fill, 0x00ff_ffff, 3)
            } else {
                mix(fill, self.foreground, 6)
            };
            let border = mix(fill, self.foreground, if dark { 16 } else { 18 });
            let border_hover = mix(fill, self.foreground, if dark { 28 } else { 30 });
            let bottom_border = mix(fill, self.foreground, if dark { 44 } else { 46 });
            let selected_fill = mix(fill, accent, if dark { 20 } else { 12 });
            let selected_inactive = mix(fill, self.foreground, if dark { 9 } else { 6 });
            let hover_row = mix(fill, self.foreground, 5);
            Some(FieldColors {
                outer,
                fill,
                fill_hover,
                fill_pressed,
                border,
                border_hover,
                bottom_border,
                accent,
                critical,
                text,
                muted_text,
                selected_fill,
                selected_inactive,
                hover_row,
                focus: text,
                rtl: self.rtl,
                square: self.square_corners(),
            })
        }

        /// Colors for a Fluent inline notification banner (`Ui.info_bar`).
        pub(crate) fn info_bar(
            &self,
            severity: InfoBarSeverity,
            outer_bg: COLORREF,
        ) -> InfoBarColors {
            if self.high_contrast {
                return InfoBarColors {
                    severity,
                    outer_bg,
                    fill: self.background,
                    border: self.foreground,
                    icon_bg: self.foreground,
                    icon_fg: self.background,
                    title: self.foreground,
                    message: self.foreground,
                    high_contrast: true,
                    rtl: self.rtl,
                    square: self.square_corners(),
                };
            }
            let dark = self.dark || luminance(outer_bg) < 0.2;
            let (fill, icon_bg) = match severity {
                InfoBarSeverity::Informational => {
                    let fill = if dark {
                        mix(self.surface, 0x00ff_ffff, 4)
                    } else {
                        mix(self.background, self.accent, 8)
                    };
                    (fill, self.accent_fill(fill))
                }
                InfoBarSeverity::Positive => {
                    if dark {
                        (color(0x1C, 0x3B, 0x1E), color(0x6C, 0xCB, 0x5F))
                    } else {
                        (color(0xDF, 0xF6, 0xDD), color(0x0F, 0x7B, 0x0F))
                    }
                }
                InfoBarSeverity::Warning => {
                    if dark {
                        (color(0x43, 0x35, 0x19), color(0xFC, 0xE1, 0x00))
                    } else {
                        (color(0xFF, 0xF4, 0xCE), color(0x9D, 0x5D, 0x00))
                    }
                }
                InfoBarSeverity::Critical => {
                    if dark {
                        (color(0x44, 0x27, 0x26), color(0xFF, 0x99, 0xA4))
                    } else {
                        (color(0xFD, 0xE7, 0xE9), color(0xC4, 0x2B, 0x1C))
                    }
                }
            };
            let border = mix(fill, self.foreground, if dark { 16 } else { 14 });
            let title = readable(self.foreground, self.foreground, fill, 4.5);
            let message = readable(mix(self.foreground, fill, 22), self.foreground, fill, 4.5);
            InfoBarColors {
                severity,
                outer_bg,
                fill,
                border,
                icon_bg,
                icon_fg: ink(icon_bg),
                title,
                message,
                high_contrast: false,
                rtl: self.rtl,
                square: self.square_corners(),
            }
        }

        /// Colors for an accessible hyperlink (`Ui.link`).
        pub(crate) fn link(&self, background: COLORREF) -> LinkColors {
            if self.high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                let (hotlight, disabled) =
                    unsafe { (GetSysColor(COLOR_HOTLIGHT), GetSysColor(COLOR_GRAYTEXT)) };
                return LinkColors {
                    background,
                    text: hotlight,
                    hover: hotlight,
                    pressed: hotlight,
                    disabled,
                    high_contrast: true,
                    rtl: self.rtl,
                };
            }
            let text = readable(self.accent, self.foreground, background, 4.5);
            let hover = readable(
                mix(text, self.foreground, 18),
                self.foreground,
                background,
                4.5,
            );
            let pressed = readable(mix(text, background, 18), self.foreground, background, 4.5);
            let disabled = mix(self.foreground, background, 55);
            LinkColors {
                background,
                text,
                hover,
                pressed,
                disabled,
                high_contrast: false,
                rtl: self.rtl,
            }
        }

        /// Colors for a Fluent Windows 11 settings accordion card (`Ui.expander`).
        pub(crate) fn expander(&self, outer_bg: COLORREF) -> ExpanderColors {
            let card = self.panel(outer_bg, PanelSurface::Elevated, PanelBorder::Subtle, 8);
            let fill = card.background;
            let border = card.border.unwrap_or(self.foreground);
            if self.high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                let disabled_text = unsafe { GetSysColor(COLOR_GRAYTEXT) };
                return ExpanderColors {
                    outer_bg,
                    fill,
                    hover: fill,
                    pressed: fill,
                    border,
                    divider: border,
                    title: self.foreground,
                    subtitle: self.foreground,
                    chevron: self.foreground,
                    disabled_text,
                    high_contrast: true,
                    rtl: self.rtl,
                    square: self.square_corners(),
                };
            }
            let dark = self.dark || luminance(fill) < 0.2;
            let hover = if dark {
                mix(fill, 0x00ff_ffff, 6)
            } else {
                mix(fill, self.foreground, 4)
            };
            let pressed = if dark {
                mix(fill, 0x00ff_ffff, 3)
            } else {
                mix(fill, self.foreground, 8)
            };
            let title = self.foreground_on(fill);
            let subtitle = self.semantic_text(CellTone::Secondary, fill);
            ExpanderColors {
                outer_bg,
                fill,
                hover,
                pressed,
                border,
                divider: border,
                title,
                subtitle,
                chevron: title,
                disabled_text: mix(self.foreground, fill, 55),
                high_contrast: false,
                rtl: self.rtl,
                square: self.square_corners(),
            }
        }

        /// Colors for a Fluent search input (`Ui.search_box`).
        pub(crate) fn search_box(&self, outer_bg: COLORREF) -> SearchBoxColors {
            let fill = self.field_on(outer_bg);
            if self.high_contrast {
                // SAFETY: GetSysColor has no preconditions.
                let (highlight, gray) =
                    unsafe { (GetSysColor(COLOR_HIGHLIGHT), GetSysColor(COLOR_GRAYTEXT)) };
                return SearchBoxColors {
                    outer_bg,
                    fill,
                    border: self.foreground,
                    bottom_border: self.foreground,
                    focus_accent: highlight,
                    icon: self.foreground,
                    hover_fill: fill,
                    pressed_fill: fill,
                    disabled_fill: fill,
                    disabled_text: gray,
                    high_contrast: true,
                    rtl: self.rtl,
                    square: self.square_corners(),
                };
            }
            let dark = self.dark || luminance(fill) < 0.2;
            let border = if dark {
                mix(fill, 0x00ff_ffff, 14)
            } else {
                mix(fill, self.foreground, 14)
            };
            let bottom_border = if dark {
                mix(fill, 0x00ff_ffff, 36)
            } else {
                mix(fill, self.foreground, 36)
            };
            let focus_accent = self.accent_fill(fill);
            let icon = self.semantic_text(CellTone::Secondary, fill);
            let hover_fill = mix(fill, self.foreground, 7);
            let pressed_fill = mix(fill, self.foreground, 12);
            let disabled_fill = mix(outer_bg, self.foreground, 4);
            let disabled_text = mix(self.foreground, disabled_fill, 55);
            SearchBoxColors {
                outer_bg,
                fill,
                border,
                bottom_border,
                focus_accent,
                icon,
                hover_fill,
                pressed_fill,
                disabled_fill,
                disabled_text,
                high_contrast: false,
                rtl: self.rtl,
                square: self.square_corners(),
            }
        }
    }

    /// Antialiased rounded shapes composited over a background, blitted to
    /// a DC as one top-down 32-bit DIB.
    pub(crate) struct Canvas {
        pub(crate) area: RECT,
        pixels: Vec<[f32; 3]>,
    }

    /// What a shape blends toward: one color, or a pixel each.
    #[derive(Clone, Copy)]
    enum Fill<'a> {
        Color(COLORREF),
        Pixels(&'a [u32]),
    }

    const MAX_SCRATCH_PIXELS: usize = 262_144;
    const MAX_BACKBUFFER_PIXELS: i64 = 1_048_576;

    impl Canvas {
        pub(crate) fn new(area: RECT, background: COLORREF) -> Self {
            let (width, height) = (area.right - area.left, area.bottom - area.top);
            let count = (width.max(0) * height.max(0)) as usize;
            let base = background.to_le_bytes().map(f32::from);
            let mut pixels = CANVAS_PIXELS
                .with(|pool| pool.borrow_mut().take())
                .unwrap_or_default();
            pixels.clear();
            pixels.resize(count, [base[0], base[1], base[2]]);
            Self { area, pixels }
        }

        /// Fill a rounded rectangle; a radius of half the shorter side makes
        /// a pill or circle.
        pub(crate) fn fill(&mut self, shape: RECT, radius: f32, color: COLORREF) {
            self.shape(shape, radius, color, None, None);
        }

        /// Blend a rounded rectangle of `color` at `alpha` (0 to 1) over whatever
        /// the canvas currently holds.
        pub(crate) fn fill_alpha(&mut self, shape: RECT, radius: f32, color: COLORREF, alpha: f32) {
            self.shape_with(
                shape,
                radius,
                Fill::Color(color),
                None,
                None,
                alpha.clamp(0.0, 1.0),
            );
        }

        /// Start from these blue-first pixels, one per pixel of the area in
        /// top-down rows, rather than one background color.
        pub(crate) fn seed(&mut self, bgr: &[u32]) {
            for (pixel, &value) in self.pixels.iter_mut().zip(bgr) {
                let [blue, green, red, _] = value.to_le_bytes();
                *pixel = [red, green, blue].map(f32::from);
            }
        }

        /// Darken what a rounded rectangle covers by `amount` (0 to 1), as a
        /// translucent shadow over whatever the canvas holds.
        pub(crate) fn shade(&mut self, shape: RECT, radius: f32, amount: f32) {
            self.shape_with(
                shape,
                radius,
                Fill::Color(0),
                None,
                None,
                amount.clamp(0.0, 1.0),
            );
        }

        /// Fill a rounded rectangle with these blue-first pixels, one per
        /// pixel of the area, such as a card's own backdrop.
        pub(crate) fn fill_from(&mut self, shape: RECT, radius: f32, bgr: &[u32]) {
            self.shape_with(shape, radius, Fill::Pixels(bgr), None, None, 1.0);
        }

        /// Stroke a rounded rectangle's inside edge.
        pub(crate) fn ring(&mut self, shape: RECT, radius: f32, stroke: f32, color: COLORREF) {
            self.shape(shape, radius, color, Some(stroke), None);
        }

        /// Stroke only the bottom inside edge of a rounded rectangle (Fluent
        /// standard button elevation stroke).
        pub(crate) fn bottom_stroke(
            &mut self,
            shape: RECT,
            radius: f32,
            stroke: f32,
            color: COLORREF,
        ) {
            let min_y = (shape.bottom - stroke.ceil().max(1.0) as i32).max(shape.top);
            self.shape(shape, radius, color, Some(stroke), Some(min_y));
        }

        /// Stroke an antialiased rounded-cap polyline in a single pass so
        /// connected segments never double-blend at their vertices.
        pub(crate) fn polyline(&mut self, points: &[(f32, f32)], width: f32, color: COLORREF) {
            if points.len() < 2 || width <= 0.0 {
                return;
            }
            let half = width / 2.0;
            let margin = half + 1.5;
            let mut min_x = f32::INFINITY;
            let mut max_x = f32::NEG_INFINITY;
            let mut min_y = f32::INFINITY;
            let mut max_y = f32::NEG_INFINITY;
            for &(x, y) in points {
                min_x = min_x.min(x);
                max_x = max_x.max(x);
                min_y = min_y.min(y);
                max_y = max_y.max(y);
            }
            let left = (min_x - margin).floor().max(self.area.left as f32) as i32;
            let right = (max_x + margin).ceil().min(self.area.right as f32) as i32;
            let top = (min_y - margin).floor().max(self.area.top as f32) as i32;
            let bottom = (max_y + margin).ceil().min(self.area.bottom as f32) as i32;
            if left >= right || top >= bottom {
                return;
            }
            let columns = self.area.right - self.area.left;
            let color = color.to_le_bytes().map(f32::from);
            for y in top..bottom {
                let py = y as f32 + 0.5;
                for x in left..right {
                    let px = x as f32 + 0.5;
                    let mut best = f32::INFINITY;
                    for pair in points.windows(2) {
                        let (ax, ay) = pair[0];
                        let (bx, by) = pair[1];
                        let dx = bx - ax;
                        let dy = by - ay;
                        let len_sq = dx * dx + dy * dy;
                        let t = if len_sq > 0.0 {
                            (((px - ax) * dx + (py - ay) * dy) / len_sq).clamp(0.0, 1.0)
                        } else {
                            0.0
                        };
                        let dist = (px - (ax + dx * t)).hypot(py - (ay + dy * t));
                        best = best.min(dist);
                    }
                    let amount = (0.5 - (best - half)).clamp(0.0, 1.0);
                    if amount <= 0.0 {
                        continue;
                    }
                    let index = ((y - self.area.top) * columns + x - self.area.left) as usize;
                    let pixel = &mut self.pixels[index];
                    for channel in 0..3 {
                        pixel[channel] += (color[channel] - pixel[channel]) * amount;
                    }
                }
            }
        }

        /// Stroke a rounded rectangle's inside edge with antialiased dashes.
        pub(crate) fn dashed_ring(
            &mut self,
            shape: RECT,
            radius: f32,
            stroke: f32,
            dash: f32,
            gap: f32,
            color: COLORREF,
        ) {
            let (width, height) = (
                (shape.right - shape.left) as f32,
                (shape.bottom - shape.top) as f32,
            );
            if width <= 0.0 || height <= 0.0 || stroke <= 0.0 {
                return;
            }
            if dash <= 0.0 || gap <= 0.0 {
                self.ring(shape, radius, stroke, color);
                return;
            }
            let radius = radius.clamp(0.0, width.min(height) / 2.0);
            let ws = (width - 2.0 * radius).max(0.0);
            let hs = (height - 2.0 * radius).max(0.0);
            let arc = std::f32::consts::FRAC_PI_2 * radius;
            let perimeter = 2.0 * ws + 2.0 * hs + 4.0 * arc;
            if perimeter <= 0.0 {
                return;
            }
            let count = (perimeter / (dash + gap)).round().max(4.0);
            let period = perimeter / count;
            let dash_len = period * (dash / (dash + gap));
            let center = (
                (shape.left + shape.right) as f32 / 2.0,
                (shape.top + shape.bottom) as f32 / 2.0,
            );
            let half = (width / 2.0 - radius, height / 2.0 - radius);
            let coverage = |distance: f32| (0.5 - distance).clamp(0.0, 1.0);
            let color = color.to_le_bytes().map(f32::from);
            let columns = self.area.right - self.area.left;
            let left = shape.left.max(self.area.left);
            let right = shape.right.min(self.area.right);
            let top = shape.top.max(self.area.top);
            let bottom = shape.bottom.min(self.area.bottom);
            for y in top..bottom {
                for x in left..right {
                    let dx = x as f32 + 0.5 - center.0;
                    let dy = y as f32 + 0.5 - center.1;
                    let qx = dx.abs() - half.0;
                    let qy = dy.abs() - half.1;
                    let outside = qx.max(0.0).hypot(qy.max(0.0));
                    let distance = outside + qx.max(qy).min(0.0) - radius;
                    let ring_cov = coverage(distance) - coverage(distance + stroke);
                    if ring_cov <= 0.0 {
                        continue;
                    }
                    let s = if dx > half.0 && dy < -half.1 {
                        ws + (dx - half.0).atan2(-(dy + half.1)) * radius
                    } else if dx > half.0 && dy > half.1 {
                        ws + arc + hs + (dy - half.1).atan2(dx - half.0) * radius
                    } else if dx < -half.0 && dy > half.1 {
                        2.0 * ws + 2.0 * arc + hs + (-(dx + half.0)).atan2(dy - half.1) * radius
                    } else if dx < -half.0 && dy < -half.1 {
                        2.0 * ws
                            + 3.0 * arc
                            + 2.0 * hs
                            + (-(dy + half.1)).atan2(-(dx + half.0)) * radius
                    } else if dy < 0.0 && dx.abs() <= half.0 {
                        dx + half.0
                    } else if dx > 0.0 && dy.abs() <= half.1 {
                        ws + arc + (dy + half.1)
                    } else if dy >= 0.0 && dx.abs() <= half.0 {
                        ws + 2.0 * arc + hs + (half.0 - dx)
                    } else {
                        2.0 * ws + 3.0 * arc + hs + (half.1 - dy)
                    };
                    let t = s.rem_euclid(period);
                    let dash_dist = if t <= dash_len {
                        -t.min(dash_len - t)
                    } else {
                        (t - dash_len).min(period - t)
                    };
                    let amount = ring_cov * coverage(dash_dist);
                    if amount <= 0.0 {
                        continue;
                    }
                    let index = ((y - self.area.top) * columns + x - self.area.left) as usize;
                    let pixel = &mut self.pixels[index];
                    for channel in 0..3 {
                        pixel[channel] += (color[channel] - pixel[channel]) * amount;
                    }
                }
            }
        }

        fn shape(
            &mut self,
            shape: RECT,
            radius: f32,
            color: COLORREF,
            stroke: Option<f32>,
            min_y: Option<i32>,
        ) {
            self.shape_with(shape, radius, Fill::Color(color), stroke, min_y, 1.0);
        }

        fn shape_with(
            &mut self,
            shape: RECT,
            radius: f32,
            fill: Fill<'_>,
            stroke: Option<f32>,
            min_y: Option<i32>,
            opacity: f32,
        ) {
            let (width, height) = (
                (shape.right - shape.left) as f32,
                (shape.bottom - shape.top) as f32,
            );
            if width <= 0.0 || height <= 0.0 {
                return;
            }
            let radius = radius.clamp(0.0, width.min(height) / 2.0);
            let center = (
                (shape.left + shape.right) as f32 / 2.0,
                (shape.top + shape.bottom) as f32 / 2.0,
            );
            let half = (width / 2.0 - radius, height / 2.0 - radius);
            let coverage = |distance: f32| (0.5 - distance).clamp(0.0, 1.0);
            let uniform = match fill {
                Fill::Color(color) => color.to_le_bytes().map(f32::from),
                Fill::Pixels(_) => [0.0; 4],
            };
            let columns = self.area.right - self.area.left;
            let left = shape.left.max(self.area.left);
            let right = shape.right.min(self.area.right);
            let top = shape
                .top
                .max(self.area.top)
                .max(min_y.unwrap_or(self.area.top));
            let bottom = shape.bottom.min(self.area.bottom);
            for y in top..bottom {
                for x in left..right {
                    let qx = (x as f32 + 0.5 - center.0).abs() - half.0;
                    let qy = (y as f32 + 0.5 - center.1).abs() - half.1;
                    let outside = qx.max(0.0).hypot(qy.max(0.0));
                    let distance = outside + qx.max(qy).min(0.0) - radius;
                    let amount = opacity
                        * match stroke {
                            Some(stroke) => coverage(distance) - coverage(distance + stroke),
                            None => coverage(distance),
                        };
                    if amount <= 0.0 {
                        continue;
                    }
                    let index = ((y - self.area.top) * columns + x - self.area.left) as usize;
                    let color = match fill {
                        Fill::Color(_) => uniform,
                        Fill::Pixels(pixels) => {
                            let [blue, green, red, _] =
                                pixels.get(index).copied().unwrap_or(0).to_le_bytes();
                            [red, green, blue, 0].map(f32::from)
                        }
                    };
                    let pixel = &mut self.pixels[index];
                    for channel in 0..3 {
                        pixel[channel] += (color[channel] - pixel[channel]) * amount;
                    }
                }
            }
        }

        /// The composited color at a point inside the area, for tests.
        #[cfg(test)]
        pub(crate) fn at(&self, x: i32, y: i32) -> COLORREF {
            let columns = self.area.right - self.area.left;
            let pixel = self.pixels[((y - self.area.top) * columns + x - self.area.left) as usize];
            let [red, green, blue] = pixel.map(|channel| channel.round() as u8);
            u32::from_le_bytes([red, green, blue, 0])
        }

        /// Blue-first DIB pixels in top-down rows, written into a reusable thread-local buffer.
        pub(crate) fn with_bgr<R>(&self, f: impl FnOnce(&[u32]) -> R) -> R {
            CANVAS_BGR.with(|scratch| {
                let mut pixels = scratch.borrow_mut();
                pixels.clear();
                pixels.reserve(self.pixels.len());
                pixels.extend(self.pixels.iter().map(|pixel| {
                    let [red, green, blue] = pixel.map(|channel| channel.round() as u8);
                    u32::from_le_bytes([blue, green, red, 0])
                }));
                let result = f(&pixels);
                if pixels.capacity() > MAX_SCRATCH_PIXELS {
                    pixels.clear();
                    pixels.shrink_to_fit();
                }
                result
            })
        }

        /// Blue-first DIB pixels in top-down rows, for tests.
        #[cfg(test)]
        pub(crate) fn bgr(&self) -> Vec<u32> {
            self.with_bgr(|pixels| pixels.to_vec())
        }
    }

    impl Drop for Canvas {
        fn drop(&mut self) {
            if self.pixels.capacity() <= MAX_SCRATCH_PIXELS {
                let reused = std::mem::take(&mut self.pixels);
                CANVAS_PIXELS.with(|pool| {
                    let _ = pool.borrow_mut().replace(reused);
                });
            }
        }
    }

    /// Where a horizontal slider's accent fill ends: the thumb center, or
    /// the far end of the track when the range is reversed.
    pub(crate) fn slider_fill(channel: RECT, thumb: RECT, reversed: bool) -> RECT {
        let middle = ((thumb.left + thumb.right) / 2).clamp(channel.left, channel.right);
        if reversed {
            RECT {
                left: middle,
                ..channel
            }
        } else {
            RECT {
                right: middle,
                ..channel
            }
        }
    }

    /// The accent bar of a progress bar at `position` of `range`, or, for a
    /// marquee, a 30% segment that sweeps the track every two seconds.
    pub(crate) fn progress_fill(track: RECT, position: Option<(i32, i32)>, millis: u64) -> RECT {
        let width = track.right - track.left;
        match position {
            Some((position, range)) => RECT {
                right: track.left
                    + (i64::from(width) * i64::from(position.clamp(0, range.max(1)))
                        / i64::from(range.max(1))) as i32,
                ..track
            },
            None => {
                let segment = width * 3 / 10;
                let travel = width + segment;
                let offset = (millis % 2000) as i64 * i64::from(travel) / 2000;
                let left = track.left - segment + offset as i32;
                RECT {
                    left: left.max(track.left),
                    right: (left + segment).min(track.right),
                    ..track
                }
            }
        }
    }

    /// The system settings a palette derives from. Reading them costs a
    /// registry read, SPI, DWM and locale calls, so they are read once and
    /// again only after a theme, colour or settings broadcast.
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

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    pub(crate) struct Paint {
        pub(crate) background: COLORREF,
        foreground: COLORREF,
        border: Option<COLORREF>,
        format: u32,
        panel: bool,
        top_border_only: bool,
        tabular: bool,
        glyph: Option<char>,
        outer_background: COLORREF,
        radius_dip: u16,
        elevation: Option<COLORREF>,
    }

    pub(crate) struct StyledWindow {
        hwnd: HWND,
        paint: Box<Paint>,
    }

    impl StyledWindow {
        /// What the window paints with now.
        pub(crate) fn paint(&self) -> Paint {
            *self.paint
        }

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
                crate::native::invalidate(self.hwnd, false);
            }
        }
    }

    impl Drop for StyledWindow {
        fn drop(&mut self) {
            crate::theme::ground::forget_painter(self.hwnd);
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
                    let _paint = crate::work::paint(hwnd as usize);
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, |target| {
                        draw(hwnd, target, *(data as *const Paint))
                    });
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

    /// Paint a window's client area off screen and copy it in one blit, so
    /// a repaint never shows its background without its text.
    /// One off-screen bitmap per UI thread, grown to the largest client
    /// painted so far and kept selected in its memory DC between paints.
    struct BackBuffer {
        dc: HDC,
        bitmap: HBITMAP,
        previous: HGDIOBJ,
        width: i32,
        height: i32,
    }

    impl BackBuffer {
        /// A buffer of at least this size, compatible with `target`.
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
        /// Reusable pixel scratch buffers for custom-painted controls.
        static CANVAS_PIXELS: std::cell::RefCell<Option<Vec<[f32; 3]>>> =
            const { std::cell::RefCell::new(None) };
        static CANVAS_BGR: std::cell::RefCell<Vec<u32>> =
            const { std::cell::RefCell::new(Vec::new()) };
        /// The caption being painted, reused so a paint allocates nothing.
        static CAPTION: std::cell::RefCell<Vec<u16>> = const { std::cell::RefCell::new(Vec::new()) };
    }

    /// Paint a window's client area off screen and copy it in one blit, so
    /// a repaint never shows its background without its text.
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
                // A nested paint draws directly rather than share the buffer.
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
                // Release an oversized high-water bitmap once normal paints resume.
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

    /// Blit a `Canvas` to its rectangle on `dc` without allocating GDI objects.
    pub(crate) unsafe fn blit_canvas(dc: HDC, canvas: &Canvas) {
        let area = canvas.area;
        let (width, height) = (area.right - area.left, area.bottom - area.top);
        if width <= 0 || height <= 0 {
            return;
        }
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
        canvas.with_bgr(|pixels| {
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
        });
    }

    /// How much darker an elevation shadow is than the surface it falls
    /// on, so it can darken a backdrop by as much.
    fn shade(surface: COLORREF, shadow: COLORREF) -> f32 {
        let green = |color: COLORREF| f32::from(color.to_le_bytes()[1]).max(1.0);
        (1.0 - green(shadow) / green(surface)).clamp(0.0, 1.0)
    }

    unsafe fn fill_rect(dc: HDC, brush: HGDIOBJ, rect: RECT, color: COLORREF) {
        if rect.right <= rect.left || rect.bottom <= rect.top {
            return;
        }
        // SAFETY: `brush` is the stock DC_BRUSH and `dc` is live.
        unsafe {
            SetDCBrushColor(dc, color);
            FillRect(dc, &rect, brush);
        }
    }

    /// Paint a rounded (and optionally bordered / elevated) panel with crisp
    /// antialiased corners and zero GDI allocations. Large panels render the
    /// straight interior and edges via fast GDI `FillRect` and only the four
    /// small corner tiles via `Canvas`, keeping memory bounded for arbitrarily
    /// tall scrolling panels.
    #[allow(clippy::too_many_arguments)]
    unsafe fn draw_rounded_panel(
        hwnd: HWND,
        dc: HDC,
        brush: HGDIOBJ,
        rect: RECT,
        paint: Paint,
        radius_px: i32,
        stroke_px: i32,
        shadow_px: i32,
    ) {
        let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
        let card = RECT {
            bottom: rect.bottom - shadow_px,
            ..rect
        };
        let (card_w, card_h) = (card.right - card.left, card.bottom - card.top);
        let r = radius_px.min(card_w / 2).min(card_h / 2);
        let radius = r as f32;
        let stroke = stroke_px as f32;
        let shadow_rect = RECT {
            top: rect.top + shadow_px,
            ..rect
        };
        // On a shader backdrop the corners and the shadow blend with the
        // backdrop itself, not with the color that keys it.
        let paint_tile = |tile: RECT| {
            let mut canvas = Canvas::new(tile, paint.outer_background);
            let under = crate::theme::ground::backdrop_under(hwnd, tile, paint.outer_background);
            if let Some(under) = &under {
                canvas.seed(under);
            }
            if shadow_px > 0
                && let Some(shadow) = paint.elevation
            {
                if under.is_some() {
                    canvas.shade(shadow_rect, radius, shade(paint.outer_background, shadow));
                } else {
                    canvas.fill(shadow_rect, radius, shadow);
                }
            }
            // A card with its own backdrop fills with it.
            match crate::theme::ground::backdrop_under(hwnd, tile, paint.background) {
                Some(own) => canvas.fill_from(card, radius, &own),
                None => canvas.fill(card, radius, paint.background),
            }
            if let Some(border) = paint.border {
                canvas.ring(card, radius, stroke, border);
            }
            // SAFETY: `dc` is live and `canvas` holds `tile`'s pixels.
            unsafe { blit_canvas(dc, &canvas) };
        };

        // The card's straight interior: its own backdrop, or its color.
        let fill_surface = |part: RECT| {
            // SAFETY: `dc` and `brush` are valid for the duration of `draw`.
            unsafe {
                if !crate::theme::ground::paint_under(hwnd, dc, part, paint.background) {
                    fill_rect(dc, brush, part, paint.background);
                }
            }
        };
        let corner_w = r + stroke_px + 1;
        let top_h = r + stroke_px + 1;
        let bot_h = r + stroke_px + shadow_px + 1;
        if corner_w * 2 < width && top_h + bot_h < height {
            let cx0 = rect.left + corner_w;
            let cx1 = rect.right - corner_w;
            let mid_top = rect.top + top_h;
            let mid_bot = rect.bottom - bot_h;
            // SAFETY: `dc` and `brush` are valid for the duration of `draw`.
            unsafe {
                // Middle straight band.
                if let Some(border) = paint.border {
                    fill_rect(
                        dc,
                        brush,
                        RECT {
                            left: rect.left,
                            top: mid_top,
                            right: rect.left + stroke_px,
                            bottom: mid_bot,
                        },
                        border,
                    );
                    fill_rect(
                        dc,
                        brush,
                        RECT {
                            left: rect.right - stroke_px,
                            top: mid_top,
                            right: rect.right,
                            bottom: mid_bot,
                        },
                        border,
                    );
                    fill_surface(RECT {
                        left: rect.left + stroke_px,
                        top: mid_top,
                        right: rect.right - stroke_px,
                        bottom: mid_bot,
                    });
                } else {
                    fill_surface(RECT {
                        left: rect.left,
                        top: mid_top,
                        right: rect.right,
                        bottom: mid_bot,
                    });
                }
                // Top straight strip between corners.
                if let Some(border) = paint.border {
                    fill_rect(
                        dc,
                        brush,
                        RECT {
                            left: cx0,
                            top: rect.top,
                            right: cx1,
                            bottom: rect.top + stroke_px,
                        },
                        border,
                    );
                    fill_surface(RECT {
                        left: cx0,
                        top: rect.top + stroke_px,
                        right: cx1,
                        bottom: mid_top,
                    });
                } else {
                    fill_surface(RECT {
                        left: cx0,
                        top: rect.top,
                        right: cx1,
                        bottom: mid_top,
                    });
                }
                // Bottom straight strip between corners.
                if let Some(border) = paint.border {
                    fill_surface(RECT {
                        left: cx0,
                        top: mid_bot,
                        right: cx1,
                        bottom: card.bottom - stroke_px,
                    });
                    fill_rect(
                        dc,
                        brush,
                        RECT {
                            left: cx0,
                            top: card.bottom - stroke_px,
                            right: cx1,
                            bottom: card.bottom,
                        },
                        border,
                    );
                } else {
                    fill_surface(RECT {
                        left: cx0,
                        top: mid_bot,
                        right: cx1,
                        bottom: card.bottom,
                    });
                }
                if shadow_px > 0
                    && let Some(shadow) = paint.elevation
                {
                    let strip = RECT {
                        left: cx0,
                        top: card.bottom,
                        right: cx1,
                        bottom: rect.bottom,
                    };
                    if crate::theme::ground::baked_under(hwnd, paint.outer_background) {
                        paint_tile(strip);
                    } else {
                        fill_rect(dc, brush, strip, shadow);
                    }
                }
            }
            // Four antialiased corner tiles.
            paint_tile(RECT {
                left: rect.left,
                top: rect.top,
                right: cx0,
                bottom: mid_top,
            });
            paint_tile(RECT {
                left: cx1,
                top: rect.top,
                right: rect.right,
                bottom: mid_top,
            });
            paint_tile(RECT {
                left: rect.left,
                top: mid_bot,
                right: cx0,
                bottom: rect.bottom,
            });
            paint_tile(RECT {
                left: cx1,
                top: mid_bot,
                right: rect.right,
                bottom: rect.bottom,
            });
            return;
        }

        // Small panel or large radius where corner tiles would overlap:
        // render in bounded horizontal strips so memory never exceeds MAX_SCRATCH_PIXELS.
        let strip_h =
            (MAX_SCRATCH_PIXELS / (width as usize).max(1)).clamp(1, height as usize) as i32;
        let mut y = rect.top;
        while y < rect.bottom {
            let bottom = (y + strip_h).min(rect.bottom);
            paint_tile(RECT {
                left: rect.left,
                top: y,
                right: rect.right,
                bottom,
            });
            y = bottom;
        }
    }

    /// Return the uniform advance width in pixels of ASCII digits `'0'..='9'`
    /// in the DC's currently selected font.
    pub(crate) fn tabular_digit_width(dc: HDC) -> i32 {
        let mut widths = [0i32; 10];
        // SAFETY: `dc` is live with a font selected and `widths` holds 10 entries ('0'..='9').
        let ok =
            unsafe { GetCharWidth32W(dc, u32::from(b'0'), u32::from(b'9'), widths.as_mut_ptr()) };
        if ok != 0 {
            let max = widths.into_iter().max().unwrap_or(0);
            if max > 0 {
                return max;
            }
        }
        let mut max_w = 0;
        for d in b'0'..=b'9' {
            let unit = [u16::from(d)];
            max_w = max_w.max(crate::native::text_extent(dc, &unit).cx);
        }
        max_w.max(1)
    }

    fn is_ascii_digit_u16(unit: u16) -> bool {
        (u16::from(b'0')..=u16::from(b'9')).contains(&unit)
    }

    /// Measure the width in pixels of UTF-16 `units` rendered with uniform
    /// `digit_w`-wide cells for every ASCII digit `'0'..='9'`.
    pub(crate) fn tabular_units_width(dc: HDC, units: &[u16], digit_w: i32) -> i32 {
        let mut width = 0i32;
        let mut i = 0;
        while i < units.len() {
            if is_ascii_digit_u16(units[i]) {
                width = width.saturating_add(digit_w);
                i += 1;
            } else {
                let start = i;
                while i < units.len() && !is_ascii_digit_u16(units[i]) {
                    i += 1;
                }
                width = width.saturating_add(crate::native::text_extent(dc, &units[start..i]).cx);
            }
        }
        width
    }

    /// Measure the single-line width in pixels of `text` with uniform tabular digit cells.
    pub(crate) fn tabular_text_width(dc: HDC, text: &str) -> i32 {
        if !text.bytes().any(|b| b.is_ascii_digit()) {
            return crate::win32::text_width(dc, text);
        }
        let units: Vec<u16> = text.encode_utf16().collect();
        tabular_units_width(dc, &units, tabular_digit_width(dc))
    }

    /// Draw a single line of UTF-16 text with fixed-width tabular digit cells,
    /// supporting left/center/right alignment and end-ellipsis truncation.
    unsafe fn draw_tabular_line(dc: HDC, units: &[u16], rect: RECT, format: u32, digit_w: i32) {
        let avail = (rect.right - rect.left).max(0);
        if units.is_empty() || avail == 0 {
            return;
        }
        let total = tabular_units_width(dc, units, digit_w);
        let ellipsis_unit = [0x2026u16];
        let mut slice = units;
        let mut append_ellipsis = false;
        let mut drawn_w = total;

        if format & DT_END_ELLIPSIS != 0 && total > avail {
            let ell_w = crate::native::text_extent(dc, &ellipsis_unit).cx;
            let budget = (avail - ell_w).max(0);
            let mut acc = 0i32;
            let mut keep = 0usize;
            while keep < units.len() {
                let step = if (0xD800..=0xDBFF).contains(&units[keep]) && keep + 1 < units.len() {
                    2
                } else {
                    1
                };
                let w = if step == 1 && is_ascii_digit_u16(units[keep]) {
                    digit_w
                } else {
                    crate::native::text_extent(dc, &units[keep..keep + step]).cx
                };
                if acc + w > budget {
                    break;
                }
                acc += w;
                keep += step;
            }
            slice = &units[..keep];
            append_ellipsis = true;
            drawn_w = acc + ell_w;
        }

        let mut x = if format & DT_RIGHT != 0 {
            (rect.right - drawn_w).max(rect.left)
        } else if format & DT_CENTER != 0 {
            rect.left + ((avail - drawn_w) / 2).max(0)
        } else {
            rect.left
        };
        let vcenter = format & DT_VCENTER;
        let rtl_read = format & DT_RTLREADING;
        let mut i = 0;
        // SAFETY: `dc` is live and slices point to valid UTF-16 buffers.
        unsafe {
            while i < slice.len() && x < rect.right {
                if is_ascii_digit_u16(slice[i]) {
                    let mut cell = RECT {
                        left: x,
                        top: rect.top,
                        right: (x + digit_w).min(rect.right),
                        bottom: rect.bottom,
                    };
                    crate::native::draw_text(
                        dc,
                        slice[i..=i].as_ptr(),
                        1,
                        &mut cell,
                        DT_SINGLELINE | DT_CENTER | DT_NOPREFIX | vcenter,
                    );
                    x += digit_w;
                    i += 1;
                } else {
                    let start = i;
                    while i < slice.len() && !is_ascii_digit_u16(slice[i]) {
                        i += 1;
                    }
                    let run = &slice[start..i];
                    let run_w = crate::native::text_extent(dc, run).cx;
                    let mut cell = RECT {
                        left: x,
                        top: rect.top,
                        right: (x + run_w).min(rect.right),
                        bottom: rect.bottom,
                    };
                    crate::native::draw_text(
                        dc,
                        run.as_ptr(),
                        run.len() as i32,
                        &mut cell,
                        DT_SINGLELINE | DT_LEFT | DT_NOPREFIX | vcenter | rtl_read,
                    );
                    x += run_w;
                }
            }
            if append_ellipsis && x < rect.right {
                let mut cell = RECT {
                    left: x,
                    top: rect.top,
                    right: rect.right,
                    bottom: rect.bottom,
                };
                crate::native::draw_text(
                    dc,
                    ellipsis_unit.as_ptr(),
                    1,
                    &mut cell,
                    DT_SINGLELINE | DT_LEFT | DT_NOPREFIX | vcenter,
                );
            }
        }
    }

    /// Draw UTF-16 text into `rect` with uniform tabular advance for ASCII digits `'0'..='9'`.
    pub(crate) unsafe fn draw_tabular_text(dc: HDC, units: &[u16], mut rect: RECT, format: u32) {
        if !units.iter().any(|&u| is_ascii_digit_u16(u)) {
            // SAFETY: Upheld by caller.
            unsafe {
                crate::native::draw_text(dc, units.as_ptr(), units.len() as i32, &mut rect, format);
            }
            return;
        }
        let digit_w = tabular_digit_width(dc);
        if format & DT_SINGLELINE != 0 {
            // SAFETY: Upheld by caller.
            unsafe { draw_tabular_line(dc, units, rect, format, digit_w) };
            return;
        }
        let mut tm = TEXTMETRICW::default();
        // SAFETY: `dc` is live with a font selected.
        let line_h = if unsafe { GetTextMetricsW(dc, &mut tm) } != 0 && tm.tmHeight > 0 {
            tm.tmHeight + tm.tmExternalLeading
        } else {
            crate::native::text_extent(dc, &[u16::from(b'0')]).cy.max(1)
        };
        let mut y = rect.top;
        for raw_line in units.split(|&u| u == u16::from(b'\n')) {
            if y >= rect.bottom {
                break;
            }
            let line = raw_line
                .strip_suffix(&[u16::from(b'\r')])
                .unwrap_or(raw_line);
            let line_rect = RECT {
                left: rect.left,
                top: y,
                right: rect.right,
                bottom: (y + line_h).min(rect.bottom),
            };
            // SAFETY: Upheld by caller.
            unsafe {
                draw_tabular_line(
                    dc,
                    line,
                    line_rect,
                    (format & !DT_VCENTER) | DT_SINGLELINE,
                    digit_w,
                );
            }
            y += line_h;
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
            if rect.right <= rect.left || rect.bottom <= rect.top {
                return;
            }
            // The DC brush takes any colour without creating a GDI object.
            let brush = GetStockObject(DC_BRUSH);
            let prior_color = SetDCBrushColor(dc, paint.background);
            if paint.panel {
                let dpi = GetDpiForWindow(hwnd).max(96);
                let radius_px = crate::layout::scale(dpi, i32::from(paint.radius_dip)).max(0);
                let stroke_px = crate::layout::scale(dpi, 1).max(1);
                let height = rect.bottom - rect.top;
                let shadow_px = if paint.elevation.is_some() && height > stroke_px * 2 {
                    stroke_px
                } else {
                    0
                };
                if paint.top_border_only {
                    if !crate::theme::ground::paint_under(hwnd, dc, rect, paint.background) {
                        FillRect(dc, &rect, brush);
                    }
                    if let Some(border) = paint.border {
                        fill_rect(
                            dc,
                            brush,
                            RECT {
                                bottom: (rect.top + stroke_px).min(rect.bottom),
                                ..rect
                            },
                            border,
                        );
                    }
                } else if radius_px > 0 {
                    draw_rounded_panel(
                        hwnd, dc, brush, rect, paint, radius_px, stroke_px, shadow_px,
                    );
                } else if shadow_px > 0
                    && let Some(shadow) = paint.elevation
                {
                    let card = RECT {
                        bottom: rect.bottom - shadow_px,
                        ..rect
                    };
                    if !crate::theme::ground::paint_under(hwnd, dc, card, paint.background) {
                        fill_rect(dc, brush, card, paint.background);
                    }
                    if let Some(border) = paint.border {
                        SetDCBrushColor(dc, border);
                        if stroke_px == 1 {
                            FrameRect(dc, &card, brush);
                        } else {
                            fill_rect(
                                dc,
                                brush,
                                RECT {
                                    bottom: card.top + stroke_px,
                                    ..card
                                },
                                border,
                            );
                            fill_rect(
                                dc,
                                brush,
                                RECT {
                                    top: card.bottom - stroke_px,
                                    ..card
                                },
                                border,
                            );
                            fill_rect(
                                dc,
                                brush,
                                RECT {
                                    right: card.left + stroke_px,
                                    ..card
                                },
                                border,
                            );
                            fill_rect(
                                dc,
                                brush,
                                RECT {
                                    left: card.right - stroke_px,
                                    ..card
                                },
                                border,
                            );
                        }
                    }
                    let strip = RECT {
                        top: card.bottom,
                        ..rect
                    };
                    match crate::theme::ground::backdrop_under(hwnd, strip, paint.outer_background)
                    {
                        // A shadow on a shader backdrop darkens the backdrop.
                        Some(under) => {
                            let mut canvas = Canvas::new(strip, paint.outer_background);
                            canvas.seed(&under);
                            canvas.shade(strip, 0.0, shade(paint.outer_background, shadow));
                            blit_canvas(dc, &canvas);
                        }
                        None => fill_rect(dc, brush, strip, shadow),
                    }
                } else {
                    if !crate::theme::ground::paint_under(hwnd, dc, rect, paint.background) {
                        FillRect(dc, &rect, brush);
                    }
                    if let Some(border) = paint.border {
                        SetDCBrushColor(dc, border);
                        FrameRect(dc, &rect, brush);
                    }
                }
                SetDCBrushColor(dc, prior_color);
                return;
            }
            // Text on a shader backdrop draws over the backdrop itself, so
            // its anti-aliasing blends with what shows around it.
            if !crate::theme::ground::paint_under(hwnd, dc, rect, paint.background) {
                FillRect(dc, &rect, brush);
            }
            if let Some(border) = paint.border {
                SetDCBrushColor(dc, border);
                FrameRect(dc, &rect, brush);
            }
            SetDCBrushColor(dc, prior_color);
            let prior = SaveDC(dc);
            if prior == 0 {
                return;
            }
            let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
            if let Some(glyph) = paint.glyph {
                if !font.is_null() {
                    SelectObject(dc, font);
                    SetBkMode(dc, TRANSPARENT as i32);
                    SetTextColor(dc, paint.foreground);
                    let mut buf = [0u16; 2];
                    let encoded = glyph.encode_utf16(&mut buf);
                    crate::native::draw_text(
                        dc,
                        encoded.as_ptr(),
                        encoded.len() as i32,
                        &mut rect,
                        DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX,
                    );
                }
                RestoreDC(dc, prior);
                return;
            }
            if !font.is_null() {
                SelectObject(dc, font);
            }
            SetBkMode(dc, TRANSPARENT as i32);
            SetTextColor(dc, paint.foreground);
            CAPTION.with(|caption| {
                let Ok(mut text) = caption.try_borrow_mut() else {
                    let text = wide(&window_text(hwnd));
                    let len = text.len().saturating_sub(1);
                    if paint.tabular {
                        draw_tabular_text(dc, &text[..len], rect, paint.format);
                    } else {
                        crate::native::draw_text(dc, text.as_ptr(), -1, &mut rect, paint.format);
                    }
                    return;
                };
                let length = GetWindowTextLengthW(hwnd).max(0) as usize;
                text.clear();
                text.resize(length + 1, 0);
                let copied =
                    GetWindowTextW(hwnd, text.as_mut_ptr(), text.len() as i32).max(0) as usize;
                if paint.tabular {
                    draw_tabular_text(dc, &text[..copied], rect, paint.format);
                } else {
                    crate::native::draw_text(
                        dc,
                        text.as_ptr(),
                        copied as i32,
                        &mut rect,
                        paint.format,
                    );
                }
            });
            RestoreDC(dc, prior);
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        // A backdrop keys only the window ground: cards, tints and fields
        // derive from the ground color itself and stay opaque.
        #[test]
        fn a_backdrop_keys_the_ground_but_not_the_fills_derived_from_it() {
            crate::window::register_test_class();
            let window = crate::window::create_window("ground-palette").unwrap();
            assert_eq!(ground_key(0x00f3_f3f3), 0x00f2_f3f3);
            assert_eq!(ground_key(0x0000_2020), 0x0001_2020);
            // SAFETY: GetSysColor has no preconditions.
            let white = unsafe { GetSysColor(COLOR_WINDOW) };
            for (word, base) in [
                ("light;0,120,215;system;system", white),
                (
                    "light;system;250,250,250/240,240,240/0,0,0/32,32,32/40,40,40/255,255,255;system",
                    0x00fa_fafa,
                ),
            ] {
                let mut appearance = Appearance::parse(word).unwrap();
                appearance.material = Material::Shader;
                let palette = Palette::new(&appearance, window.0);
                let (material, key) = palette.ground().unwrap();
                assert_eq!((material, key), (Material::Shader, ground_key(base)));
                assert_eq!(palette.background(), key);
                for surface in [
                    PanelSurface::Inset,
                    PanelSurface::Elevated,
                    PanelSurface::AccentTint,
                ] {
                    let fill = palette.panel(key, surface, PanelBorder::None, 0).background;
                    assert_ne!(fill, key, "{word} {surface:?}");
                }
                let clear = palette.panel(key, PanelSurface::Transparent, PanelBorder::None, 0);
                assert_eq!(clear.background, key);
                assert_ne!(palette.field_on(key), key, "{word}");
            }
            let mut mica = Appearance::parse("light;system;system;system").unwrap();
            mica.material = Material::Mica;
            let palette = Palette::new(&mica, window.0);
            if crate::theme::ground::supported(Material::Mica) {
                assert_eq!(
                    palette.ground(),
                    Some((Material::Mica, ground_key(0x00f3_f3f3)))
                );
                assert_eq!(palette.field_on(palette.background()), white);
            } else {
                assert_eq!(palette.ground(), None);
            }
            assert_eq!(
                Palette::new(&Appearance::default(), window.0).ground(),
                None
            );
        }

        // Text on a system material anti-aliases against the window color,
        // so each material keys on its own Fluent tone in each scheme, and
        // a button's hover and pressed fills never take the key and vanish.
        #[test]
        fn system_materials_key_on_their_tone_and_button_states_avoid_the_key() {
            crate::window::register_test_class();
            let window = crate::window::create_window("material-tones").unwrap();
            if !crate::theme::ground::supported(Material::Mica) {
                return;
            }
            for material in [Material::Mica, Material::MicaAlt, Material::Acrylic] {
                for (word, dark) in [("light", false), ("dark", true)] {
                    let mut appearance =
                        Appearance::parse(&format!("{word};system;system;system")).unwrap();
                    appearance.material = material;
                    let palette = Palette::new(&appearance, window.0);
                    let tone = material_tone(material, dark).unwrap();
                    assert_eq!(palette.ground(), Some((material, ground_key(tone))));
                }
            }
            // A palette whose text is its window color makes a subtle
            // button's hover mix to the key itself.
            let mut appearance = Appearance::parse(
                "light;system;243,243,243/250,250,250/243,243,243/32,32,32/40,40,40/255,255,255;system",
            )
            .unwrap();
            appearance.material = Material::Mica;
            let palette = Palette::new(&appearance, window.0);
            let (_, key) = palette.ground().unwrap();
            for emphasis in [
                ButtonEmphasis::Standard,
                ButtonEmphasis::Accent,
                ButtonEmphasis::Subtle,
                ButtonEmphasis::Critical,
            ] {
                let colors = palette.button(key, emphasis, false).unwrap();
                assert_ne!(colors.hover, key, "{emphasis:?}");
                assert_ne!(colors.pressed, key, "{emphasis:?}");
            }
        }

        #[test]
        fn resizing_a_styled_child_invalidates_its_entire_client_area() {
            use crate::surfaces::OwnedWindow;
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
                    crate::win32::child(
                        parent.0,
                        std::ptr::null_mut(),
                        0,
                        w!("STATIC"),
                        WS_VISIBLE,
                    )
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
                    crate::native::delete_object(region);
                    assert_eq!(update, SIMPLEREGION);
                    assert_eq!(
                        (bounds.left, bounds.top, bounds.right, bounds.bottom),
                        (0, 0, width, height)
                    );
                }
            }
        }

        // paint-12: every appearance step re-read high contrast, the DWM
        // colour, the locale layout and the registry. Before: 50 steps
        // cost 50 of each. Now they are read once until a broadcast.
        #[test]
        fn appearance_steps_reuse_the_system_settings() {
            let window = unsafe { GetDesktopWindow() };
            system_changed();
            let ((), work) = crate::work::measure(|| {
                for hue in 0..50u32 {
                    let wire = format!("system;{hue},120,215;system;accent");
                    let appearance = Appearance::parse(&wire).unwrap();
                    Palette::new(&appearance, window);
                }
            });
            assert_eq!(work.get(crate::work::Op::SystemQuery), 1);
            system_changed();
            let appearance = Appearance::parse("light;0,120,215;system;accent").unwrap();
            let ((), work) = crate::work::measure(|| {
                Palette::new(&appearance, window);
            });
            assert_eq!(work.get(crate::work::Op::SystemQuery), 1);
        }

        // reconcile-13 / paint-8: every WM_PAINT of a styled Text or Panel
        // created and deleted a background brush, a border brush and an
        // off-screen bitmap, and copied the caption through a String.
        // Before: 100 repaints cost create-brush=200 delete-object=300.
        #[test]
        fn repainting_a_styled_window_allocates_no_gdi_objects() {
            use crate::surfaces::OwnedWindow;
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
                let child = OwnedWindow(
                    crate::win32::child(
                        parent.0,
                        std::ptr::null_mut(),
                        0,
                        w!("STATIC"),
                        WS_VISIBLE,
                    )
                    .unwrap(),
                );
                crate::native::set_text(child.0, &wide("Styled"));
                let paint = Paint {
                    background: 0x0000_00ff,
                    foreground: 0x00ff_ffff,
                    border: Some(0x0000_ff00),
                    format: DT_LEFT,
                    panel: false,
                    top_border_only: false,
                    tabular: false,
                    glyph: None,
                    outer_background: 0x0000_00ff,
                    radius_dip: 0,
                    elevation: None,
                };
                let _style = StyledWindow::new(child.0, paint).unwrap();
                crate::view::position(child.0, HWND_TOP, 0, 0, 100, 80);
                ShowWindow(parent.0, SW_SHOWNOACTIVATE);
                // The first paint may size the shared back buffer.
                crate::native::redraw(child.0, RDW_INVALIDATE | RDW_UPDATENOW);
                let ((), work) = crate::work::measure(|| {
                    for _ in 0..100 {
                        crate::native::redraw(child.0, RDW_INVALIDATE | RDW_UPDATENOW);
                    }
                });
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);

                // WM_PRINTCLIENT draws the same pixels without allocating.
                let screen = GetDC(std::ptr::null_mut());
                let memory = CreateCompatibleDC(screen);
                let bitmap = CreateCompatibleBitmap(screen, 100, 80);
                let previous = SelectObject(memory, bitmap);
                let ((), work) = crate::work::measure(|| {
                    SendMessageW(
                        child.0,
                        WM_PRINTCLIENT,
                        memory as usize,
                        PRF_CLIENT as isize,
                    );
                });
                assert_eq!(work.get(crate::work::Op::CreateBrush), 0);
                assert_eq!(GetPixel(memory, 0, 0), 0x0000_ff00);
                assert_eq!(GetPixel(memory, 50, 70), 0x0000_00ff);
                SelectObject(memory, previous);
                crate::native::delete_object(bitmap);
                DeleteDC(memory);
                ReleaseDC(std::ptr::null_mut(), screen);
            }
        }

        #[test]
        fn dashed_ring_draws_alternating_dashes_and_gaps_around_rounded_rect() {
            let area = RECT {
                left: 0,
                top: 0,
                right: 120,
                bottom: 80,
            };
            let bg = 0x00ff_ffff;
            let border = 0x00d7_7800;
            let mut canvas = Canvas::new(area, bg);
            canvas.dashed_ring(
                RECT {
                    left: 2,
                    top: 2,
                    right: 118,
                    bottom: 78,
                },
                8.0,
                2.0,
                6.0,
                4.0,
                border,
            );
            // Sample along the top horizontal straight edge (y = 2) between corners.
            let mut drawn = 0;
            let mut gaps = 0;
            for x in 14..106 {
                let pixel = canvas.at(x, 2);
                if pixel == border {
                    drawn += 1;
                } else if pixel == bg {
                    gaps += 1;
                }
            }
            assert!(
                drawn > 20,
                "expected dashed pixels along top edge, got {drawn}"
            );
            assert!(gaps > 10, "expected gap pixels along top edge, got {gaps}");
            // Center interior remains untouched background.
            assert_eq!(canvas.at(60, 40), bg);
            // Outer rounded corner remains untouched background.
            assert_eq!(canvas.at(2, 2), bg);
        }

        fn palette(tokens: (COLORREF, COLORREF, COLORREF), accent: COLORREF) -> Palette {
            let (background, foreground, surface) = tokens;
            Palette {
                background,
                foreground,
                surface,
                accent,
                caption: Some(accent),
                border: WindowBorder::System,
                corners: WindowCorners::System,
                high_contrast: false,
                dark: luminance(background) < 0.2,
                rtl: false,
                custom: true,
                system_field: None,
                ground: None,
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
                    for surface in [
                        PanelSurface::Inset,
                        PanelSurface::Elevated,
                        PanelSurface::AccentTint,
                        PanelSurface::Transparent,
                    ] {
                        let panel =
                            palette.panel(palette.background, surface, PanelBorder::Outline, 8);
                        if surface == PanelSurface::Inset {
                            assert_eq!(panel.background, tokens.2);
                        }
                        if surface == PanelSurface::Transparent {
                            assert_eq!(panel.background, palette.background);
                        }
                        assert!(contrast(panel.border.unwrap(), panel.background) >= 3.0);
                        for background in [
                            panel.background,
                            palette.background,
                            palette.field_on(palette.background),
                        ] {
                            for tone in [
                                "primary",
                                "secondary",
                                "accent",
                                "positive",
                                "warning",
                                "critical",
                            ] {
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
                border: WindowBorder::System,
                corners: WindowCorners::System,
                high_contrast: true,
                dark: false,
                rtl: true,
                custom: true,
                system_field: None,
                ground: None,
            };
            let panel = palette.panel(
                palette.background,
                PanelSurface::AccentTint,
                PanelBorder::Outline,
                8,
            );
            let text = palette.text(panel.background, "accent", "start", false);
            assert_eq!(text.background, palette.background);
            assert_eq!(text.foreground, palette.foreground);
            assert_eq!(panel.border, Some(palette.foreground));
            assert_eq!(panel.elevation, None);
            assert_ne!(text.format & DT_RIGHT, 0);
            assert_ne!(text.format & DT_RTLREADING, 0);
            // High contrast subtle borders still use the foreground color.
            let subtle = palette.panel(
                palette.background,
                PanelSurface::Elevated,
                PanelBorder::Subtle,
                8,
            );
            assert_eq!(subtle.background, palette.background);
            assert_eq!(subtle.border, Some(palette.foreground));
            assert_eq!(subtle.elevation, None);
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
            let switch_width = crate::layout::switch_width;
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
                    for surface in [
                        PanelSurface::Inset,
                        PanelSurface::Elevated,
                        PanelSurface::AccentTint,
                    ] {
                        let panel = palette
                            .panel(palette.background, surface, PanelBorder::None, 0)
                            .background;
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
                border: WindowBorder::System,
                corners: WindowCorners::System,
                high_contrast: true,
                dark: false,
                rtl: false,
                custom: true,
                system_field: None,
                ground: None,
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

        const PALETTES: [(COLORREF, COLORREF, COLORREF); 6] = [
            DARK,
            (0x00f0_f0f0, 0, 0x00e6_e6e6),
            (0x00e4_eff5, 0x0018_212b, 0x00d3_e4ed),
            (0x0016_1a1e, 0x00da_e6ed, 0x001e_242a),
            (0x0080_8080, 0x0090_9090, 0x0070_7070),
            (0x0010_1010, 0x0020_2020, 0x0018_1818),
        ];
        // System blue, white, black, pale yellow, dark red and mid gray.
        const ACCENTS: [COLORREF; 6] = [
            0x00d4_7800,
            0x00ff_ffff,
            0,
            0x0080_ffff,
            0x0000_0080,
            0x0077_7777,
        ];

        #[test]
        fn ink_always_reads_on_any_fill() {
            for value in (0..=255u32).step_by(5) {
                for fill in [value * 0x0001_0101, value, value << 8, value << 16] {
                    assert!(contrast(ink(fill), fill) >= 4.5, "{fill:x}");
                }
            }
        }

        #[test]
        fn accent_selection_buttons_and_ranges_stay_readable() {
            for tokens in PALETTES {
                for accent in ACCENTS {
                    let palette = palette(tokens, accent);
                    for background in [
                        palette.field_on(palette.background),
                        palette.background,
                        palette.surface,
                    ] {
                        let case = format!("{tokens:x?} {accent:x} {background:x}");
                        let selection = palette.selection(background).unwrap();
                        assert!(contrast(selection.fill, background) >= 3.0, "{case}");
                        assert!(contrast(selection.text, selection.fill) >= 4.5, "{case}");
                        assert!(
                            contrast(selection.muted_text, selection.muted) >= 4.5,
                            "{case}"
                        );
                        assert_ne!(selection.muted, background, "{case}");
                        let button = palette.accent_button(background).unwrap();
                        assert!(contrast(button.fill, background) >= 3.0, "{case}");
                        for fill in [button.fill, button.hover, button.pressed] {
                            assert!(contrast(button.text, fill) >= 4.5, "{case}");
                        }
                        for emphasis in [
                            ButtonEmphasis::Standard,
                            ButtonEmphasis::Subtle,
                            ButtonEmphasis::Critical,
                        ] {
                            for default in [false, true] {
                                let styled = palette.button(background, emphasis, default).unwrap();
                                if emphasis == ButtonEmphasis::Critical {
                                    assert!(
                                        contrast(styled.fill, background) >= 3.0,
                                        "{case} Critical fill"
                                    );
                                }
                                for fill in [styled.fill, styled.hover, styled.pressed] {
                                    assert!(
                                        contrast(styled.text, fill) >= 4.5,
                                        "{case} {emphasis:?} default={default}"
                                    );
                                }
                            }
                        }
                        let disabled = palette.disabled_button(background).unwrap();
                        assert!(
                            contrast(disabled.text, background)
                                < contrast(palette.foreground, background)
                                || palette.foreground == background,
                            "{case}"
                        );
                        let range = palette.range(background).unwrap();
                        assert!(contrast(range.fill, background) >= 3.0, "{case}");
                        assert!(contrast(range.track, background) >= 3.0, "{case}");
                        let header = palette.header(background);
                        assert!(contrast(header.text, header.fill) >= 4.5, "{case}");
                    }
                }
            }
        }

        #[test]
        fn system_palettes_keep_native_selection_and_light_ranges() {
            let mut light = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x00d4_7800);
            light.custom = false;
            light.dark = false;
            assert!(light.selection(0x00ff_ffff).is_none());
            assert!(light.range(0x00ff_ffff).is_none());
            assert!(light.accent_button(0x00ff_ffff).is_some());
            let mut dark = palette(DARK, 0x00d4_7800);
            dark.custom = false;
            assert!(dark.selection(dark.field_on(dark.background)).is_none());
            assert!(dark.range(dark.background).is_some());
            let mut contrast_theme = palette(DARK, 0x00d4_7800);
            contrast_theme.high_contrast = true;
            assert!(contrast_theme.selection(0).is_none());
            assert!(contrast_theme.accent_button(0).is_none());
            assert!(
                contrast_theme
                    .button(0, ButtonEmphasis::Standard, false)
                    .is_none()
            );
            assert!(
                contrast_theme
                    .button(0, ButtonEmphasis::Subtle, false)
                    .is_none()
            );
            assert!(
                contrast_theme
                    .button(0, ButtonEmphasis::Critical, false)
                    .is_none()
            );
            assert!(contrast_theme.disabled_button(0).is_none());
            assert!(contrast_theme.range(0).is_none());
            let header = contrast_theme.header(0x0012_3456);
            assert_eq!(header.text, contrast_theme.foreground);
            assert_eq!(header.fill, 0x0012_3456);

            // Light standard non-default has a border and bottom elevation stroke;
            // default replaces it with an accent ring; subtle has no border and
            // matches container at rest. Non-default Standard and Subtle are
            // unaffected by accent hue changes.
            let light_a = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x00d4_7800);
            let light_b = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x0038_c800);
            let std_a = light_a
                .button(0x00ff_ffff, ButtonEmphasis::Standard, false)
                .unwrap();
            let std_b = light_b
                .button(0x00ff_ffff, ButtonEmphasis::Standard, false)
                .unwrap();
            assert_eq!(std_a, std_b);
            assert!(std_a.border.is_some());
            assert!(std_a.bottom_border.is_some());
            let std_def = light_a
                .button(0x00ff_ffff, ButtonEmphasis::Standard, true)
                .unwrap();
            assert_ne!(std_def.border, std_a.border);
            assert!(std_def.bottom_border.is_none());
            let subtle_a = light_a
                .button(0x00ff_ffff, ButtonEmphasis::Subtle, false)
                .unwrap();
            let subtle_b = light_b
                .button(0x00ff_ffff, ButtonEmphasis::Subtle, false)
                .unwrap();
            assert_eq!(subtle_a, subtle_b);
            assert_eq!(subtle_a.fill, 0x00ff_ffff);
            assert_ne!(subtle_a.hover, subtle_a.fill);
            assert_ne!(subtle_a.pressed, subtle_a.hover);
            assert!(subtle_a.border.is_none());
            assert!(subtle_a.bottom_border.is_none());
            let dark_std = palette(DARK, 0x00d4_7800)
                .button(DARK.0, ButtonEmphasis::Standard, false)
                .unwrap();
            assert!(dark_std.border.is_some());
            assert!(dark_std.bottom_border.is_none());
        }

        #[test]
        fn canvas_bottom_stroke_paints_only_the_bottom_edge() {
            let area = RECT {
                left: 0,
                top: 0,
                right: 40,
                bottom: 20,
            };
            let mut canvas = Canvas::new(area, 0x00ff_ffff);
            canvas.fill(area, 4.0, 0x00f0_f0f0);
            canvas.bottom_stroke(area, 4.0, 1.0, 0x0010_1010);
            // Top edge stays fill; bottom edge middle gets the bottom stroke; corner stays bg.
            assert_eq!(canvas.at(20, 0), 0x00f0_f0f0);
            assert_eq!(canvas.at(0, 0), 0x00ff_ffff);
            assert_eq!(canvas.at(0, 19), 0x00ff_ffff);
            assert_eq!(canvas.at(20, 19), 0x0010_1010);
        }

        #[test]
        fn canvas_fills_rounded_shapes_and_rings() {
            let area = RECT {
                left: 10,
                top: 20,
                right: 50,
                bottom: 40,
            };
            let mut canvas = Canvas::new(area, 0x00ff_ffff);
            canvas.fill(area, 4.0, 0x0000_00ff);
            // Corners stay background; edges and the middle are filled.
            assert_eq!(canvas.at(10, 20), 0x00ff_ffff);
            assert_eq!(canvas.at(30, 20), 0x0000_00ff);
            assert_eq!(canvas.at(10, 30), 0x0000_00ff);
            assert_ne!(canvas.at(11, 21), 0x0000_00ff);
            let inner = RECT {
                left: 20,
                top: 25,
                right: 30,
                bottom: 35,
            };
            canvas.ring(inner, 5.0, 1.0, 0);
            // The one-pixel ring's top edge is almost fully covered.
            assert!(canvas.at(25, 25) & 0xff < 16);
            assert_eq!(canvas.at(25, 30), 0x0000_00ff);
            assert_eq!(canvas.bgr().len(), 40 * 20);
            assert_eq!(canvas.bgr()[20 * 40 / 2], 0x00ff_0000);
        }

        #[test]
        fn slider_and_progress_fills_follow_value_direction_and_marquee() {
            let channel = RECT {
                left: 10,
                top: 8,
                right: 210,
                bottom: 12,
            };
            let thumb = RECT {
                left: 55,
                top: 0,
                right: 65,
                bottom: 20,
            };
            assert_eq!(rect(slider_fill(channel, thumb, false)), (10, 8, 60, 12));
            assert_eq!(rect(slider_fill(channel, thumb, true)), (60, 8, 210, 12));
            let past = RECT {
                left: 300,
                right: 310,
                ..thumb
            };
            assert_eq!(rect(slider_fill(channel, past, false)), (10, 8, 210, 12));
            assert_eq!(
                rect(progress_fill(channel, Some((2500, 10_000)), 0)),
                (10, 8, 60, 12)
            );
            assert_eq!(rect(progress_fill(channel, Some((0, 0)), 0)).2, 10);
            let start = progress_fill(channel, None, 0);
            assert_eq!(start.right - start.left, 0);
            let middle = progress_fill(channel, None, 1000);
            assert_eq!(rect(middle), (80, 8, 140, 12));
            let end = progress_fill(channel, None, 1999);
            assert!(end.left > 200 && end.right == 210);
        }

        #[test]
        fn panel_surfaces_borders_and_legacy_parsing() {
            assert_eq!(PanelSurface::parse(None, false), PanelSurface::Inset);
            assert_eq!(PanelSurface::parse(None, true), PanelSurface::AccentTint);
            assert_eq!(
                PanelSurface::parse(Some("elevated"), false),
                PanelSurface::Elevated
            );
            assert_eq!(
                PanelSurface::parse(Some("transparent"), true),
                PanelSurface::Transparent
            );
            assert_eq!(PanelBorder::parse(None, false), PanelBorder::None);
            assert_eq!(PanelBorder::parse(None, true), PanelBorder::Outline);
            assert_eq!(
                PanelBorder::parse(Some("subtle"), false),
                PanelBorder::Subtle
            );
            assert_eq!(PanelBorder::parse(Some("none"), true), PanelBorder::None);

            // System light palette: Elevated is pure white, Subtle is decorative hairline (< 3:1).
            let mut light = palette((0x00f3_f3f3, 0, 0x00ea_eaea), 0x00d4_7800);
            light.custom = false;
            light.dark = false;
            let card = light.panel(0x00f3_f3f3, PanelSurface::Elevated, PanelBorder::Subtle, 8);
            assert_eq!(card.background, 0x00ff_ffff);
            assert_eq!(card.outer_background, 0x00f3_f3f3);
            assert_eq!(card.radius_dip, 8);
            assert_eq!(card.border, Some(mix(0x00ff_ffff, 0, 12)));
            assert!(contrast(card.border.unwrap(), card.background) < 3.0);
            assert_eq!(card.elevation, Some(mix(0x00f3_f3f3, 0, 10)));

            // Custom light palette: Elevated lifts toward white without losing warm tint.
            let custom_light = palette((0x00e4_eff5, 0x0018_212b, 0x00d3_e4ed), 0x00d4_7800);
            let custom_card =
                custom_light.panel(0x00e4_eff5, PanelSurface::Elevated, PanelBorder::Subtle, 8);
            assert_eq!(custom_card.background, mix(0x00e4_eff5, 0x00ff_ffff, 85));

            // Dark palette: Elevated lifts above surface, Subtle mixes 10% white.
            let dark = palette(DARK, 0x00d4_7800);
            let dark_card = dark.panel(DARK.0, PanelSurface::Elevated, PanelBorder::Subtle, 8);
            assert_eq!(dark_card.background, mix(DARK.2, 0x00ff_ffff, 6));
            assert_eq!(
                dark_card.border,
                Some(mix(dark_card.background, 0x00ff_ffff, 10))
            );
            assert_eq!(dark_card.elevation, Some(mix(DARK.0, 0, 35)));

            // Transparent inherits the supplied parent background.
            let transparent =
                dark.panel(0x0033_2211, PanelSurface::Transparent, PanelBorder::None, 0);
            assert_eq!(transparent.background, 0x0033_2211);
            assert_eq!(transparent.border, None);
            assert_eq!(transparent.elevation, None);
        }

        #[test]
        fn light_fields_are_never_darker_than_the_surface_they_sit_on() {
            let surfaces = [
                PanelSurface::Inset,
                PanelSurface::Elevated,
                PanelSurface::AccentTint,
                PanelSurface::Transparent,
            ];
            // The Fluent preset's light tokens: a grey window under lighter cards.
            let custom = palette(
                (
                    color(243, 243, 243),
                    color(27, 27, 27),
                    color(251, 251, 251),
                ),
                0x00d4_7800,
            );
            let window = custom.background;
            let on = |surface| {
                let card = custom.panel(window, surface, PanelBorder::Subtle, 8);
                (card.background, custom.field_on(card.background))
            };
            assert_eq!(on(PanelSurface::Elevated), (0x00fd_fdfd, 0x00fd_fdfd));
            assert_eq!(on(PanelSurface::Inset), (0x00fb_fbfb, 0x00fb_fbfb));
            assert_eq!(on(PanelSurface::Transparent), (window, window));
            let (tint, tint_field) = on(PanelSurface::AccentTint);
            assert!(luminance(tint) < luminance(window));
            assert_eq!(tint_field, window);
            assert_eq!(custom.field_on(window), window);
            for surface in surfaces {
                let (card, field) = on(surface);
                assert!(luminance(field) >= luminance(card), "{surface:?}");
                // The outline is derived from the fill, so a field lifted
                // onto a card keeps the outline it has on the window.
                let colors = custom.field_colors(card, field).unwrap();
                let on_window = custom.field_colors(window, window).unwrap();
                let tolerance = 0.05;
                assert!(
                    contrast(colors.bottom_border, field) + tolerance
                        >= contrast(on_window.bottom_border, window),
                    "{surface:?}"
                );
                assert!(contrast(colors.border, card) > 1.2, "{surface:?}");
                assert!(contrast(colors.focus, field) >= 4.5, "{surface:?}");
            }
            // A warm custom window with a darker surface: only Elevated lifts.
            let warm = palette((0x00e4_eff5, 0x0018_212b, 0x00d3_e4ed), 0x00d4_7800);
            let card = warm.panel(
                warm.background,
                PanelSurface::Elevated,
                PanelBorder::None,
                8,
            );
            assert_eq!(
                warm.field_on(card.background),
                mix(0x00e4_eff5, 0x00ff_ffff, 85)
            );
            assert_eq!(warm.field_on(warm.surface), warm.background);

            // System light (built-in Fluent): white fields everywhere.
            let mut system = palette((0x00ff_ffff, 0, mix(0x00ff_ffff, 0, 4)), 0x00d4_7800);
            system.custom = false;
            for surface in surfaces {
                let card = system.panel(0x00ff_ffff, surface, PanelBorder::Subtle, 8);
                assert_eq!(system.field_on(card.background), 0x00ff_ffff, "{surface:?}");
            }
            // A light dialog face keeps the system window fill for fields.
            let mut dialog = palette((0x00f0_f0f0, 0, mix(0x00f0_f0f0, 0, 4)), 0x00d4_7800);
            dialog.custom = false;
            dialog.system_field = Some(0x00ff_ffff);
            for surface in surfaces {
                let card = dialog.panel(0x00f0_f0f0, surface, PanelBorder::Subtle, 8);
                assert_eq!(dialog.field_on(card.background), 0x00ff_ffff, "{surface:?}");
            }

            // Dark schemes keep the surface fill, custom or not.
            let dark = palette(DARK, 0x00d4_7800);
            let dark_custom = palette((0x0019_1d22, 0x00f0_e8e2, 0x0021_2824), 0x00d4_7800);
            for palette in [&dark, &dark_custom] {
                for surface in surfaces {
                    let card = palette.panel(palette.background, surface, PanelBorder::None, 8);
                    assert_eq!(palette.field_on(card.background), palette.surface);
                }
            }
            assert_eq!(dark.field_on(0x00ff_ffff), DARK.2);

            // Contrast themes keep the paired system window color.
            for (window, text) in [(0, 0x00ff_ffff), (0x00ff_ffff, 0)] {
                let mut contrast_theme = palette((window, text, window), 0x00d4_7800);
                contrast_theme.high_contrast = true;
                contrast_theme.dark = false;
                for card in [0, 0x00ff_ffff, 0x0080_8080] {
                    assert_eq!(contrast_theme.field_on(card), window);
                }
            }
        }

        #[test]
        fn rounded_elevated_panel_renders_antialiased_corners_without_gdi_allocations() {
            use crate::surfaces::OwnedWindow;
            use windows_sys::core::w;

            // SAFETY: Both HWNDs and GDI memory DC belong to this test on this thread.
            unsafe {
                let parent = OwnedWindow(CreateWindowExW(
                    WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                    w!("STATIC"),
                    w!(""),
                    WS_POPUP | WS_CLIPCHILDREN,
                    0,
                    0,
                    200,
                    120,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    null(),
                ));
                let child = OwnedWindow(
                    crate::win32::child(
                        parent.0,
                        std::ptr::null_mut(),
                        0,
                        w!("STATIC"),
                        WS_VISIBLE,
                    )
                    .unwrap(),
                );
                let paint = Paint {
                    background: 0x00ff_ffff,
                    foreground: 0,
                    border: Some(0x00d0_d0d0),
                    format: 0,
                    panel: true,
                    top_border_only: false,
                    tabular: false,
                    glyph: None,
                    outer_background: 0x00f0_f0f0,
                    radius_dip: 8,
                    elevation: Some(0x00d8_d8d8),
                };
                let _style = StyledWindow::new(child.0, paint).unwrap();
                crate::view::position(child.0, HWND_TOP, 0, 0, 120, 80);
                ShowWindow(parent.0, SW_SHOWNOACTIVATE);
                // Warm up the shared back buffer.
                crate::native::redraw(child.0, RDW_INVALIDATE | RDW_UPDATENOW);
                let ((), work) = crate::work::measure(|| {
                    for _ in 0..100 {
                        crate::native::redraw(child.0, RDW_INVALIDATE | RDW_UPDATENOW);
                    }
                });
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);

                // Verify pixels match a single full-rect Canvas bit-for-bit.
                let screen = GetDC(std::ptr::null_mut());
                let memory = CreateCompatibleDC(screen);
                let bitmap = CreateCompatibleBitmap(screen, 120, 80);
                let previous = SelectObject(memory, bitmap);
                SendMessageW(
                    child.0,
                    WM_PRINTCLIENT,
                    memory as usize,
                    PRF_CLIENT as isize,
                );
                let dpi = GetDpiForWindow(child.0).max(96);
                let radius_px = crate::layout::scale(dpi, i32::from(paint.radius_dip));
                let stroke_px = crate::layout::scale(dpi, 1).max(1);
                let shadow_px = stroke_px;
                let rect = RECT {
                    left: 0,
                    top: 0,
                    right: 120,
                    bottom: 80,
                };
                let card = RECT {
                    bottom: 80 - shadow_px,
                    ..rect
                };
                let shadow_rect = RECT {
                    top: shadow_px,
                    ..rect
                };
                let mut reference = Canvas::new(rect, paint.outer_background);
                reference.fill(shadow_rect, radius_px as f32, paint.elevation.unwrap());
                reference.fill(card, radius_px as f32, paint.background);
                reference.ring(
                    card,
                    radius_px as f32,
                    stroke_px as f32,
                    paint.border.unwrap(),
                );

                // Corner pixel stays outer_background; interior is card background;
                // bottom center edge shows elevation shadow.
                assert_eq!(GetPixel(memory, 0, 0), paint.outer_background);
                assert_eq!(GetPixel(memory, 60, 40), paint.background);
                assert_eq!(GetPixel(memory, 60, 79), paint.elevation.unwrap());
                // Every pixel across corners and edges matches the reference Canvas.
                for y in 0..80 {
                    for x in 0..120 {
                        assert_eq!(
                            GetPixel(memory, x, y),
                            reference.at(x, y),
                            "pixel mismatch at ({x}, {y})"
                        );
                    }
                }
                SelectObject(memory, previous);
                crate::native::delete_object(bitmap);
                DeleteDC(memory);
                ReleaseDC(std::ptr::null_mut(), screen);
            }
        }

        #[test]
        fn semantic_table_and_pill_colors_meet_wcag_aa_across_light_and_dark_themes() {
            for tokens in PALETTES {
                for accent in ACCENTS {
                    let palette = palette(tokens, accent);
                    for field in [
                        palette.field_on(palette.background),
                        palette.background,
                        palette.surface,
                    ] {
                        let list = palette.list(field);
                        assert!(!list.high_contrast);
                        assert!(
                            contrast(list.accent_bar, field) >= 3.0,
                            "{tokens:x?} {accent:x} {field:x}"
                        );
                        for tone in CellTone::ALL {
                            let idx = tone.index();
                            assert!(
                                contrast(list.semantic.text[idx], field) >= 4.5,
                                "plain text {tone:?} on {field:x} ({tokens:x?})"
                            );
                            assert!(
                                contrast(list.selected_semantic.text[idx], list.selected_fill)
                                    >= 4.5,
                                "selected text {tone:?} on {:x} ({tokens:x?})",
                                list.selected_fill
                            );
                            let pill = list.semantic.pill[idx];
                            assert!(
                                contrast(pill.text, pill.fill) >= 4.5,
                                "pill {tone:?} text {:x} on fill {:x} ({tokens:x?})",
                                pill.text,
                                pill.fill
                            );
                        }
                    }
                }
            }

            // Standard Light and Dark pill tint colors match Fluent specification.
            let light = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x00d4_7800);
            let light_list = light.list(0x00ff_ffff);
            assert_eq!(
                light_list.semantic.pill[CellTone::Positive.index()].fill,
                color(0xDF, 0xF6, 0xDD)
            );
            assert_eq!(
                light_list.semantic.pill[CellTone::Warning.index()].fill,
                color(0xFF, 0xF4, 0xCE)
            );
            assert_eq!(
                light_list.semantic.pill[CellTone::Critical.index()].fill,
                color(0xFD, 0xE7, 0xE9)
            );

            let dark = palette(DARK, 0x00d4_7800);
            let dark_list = dark.list(dark.field_on(dark.background));
            assert_eq!(
                dark_list.semantic.pill[CellTone::Positive.index()].fill,
                color(0x1C, 0x3B, 0x1E)
            );
            assert_eq!(
                dark_list.semantic.pill[CellTone::Warning.index()].fill,
                color(0x43, 0x35, 0x19)
            );
            assert_eq!(
                dark_list.semantic.pill[CellTone::Critical.index()].fill,
                color(0x44, 0x27, 0x26)
            );

            // High Contrast preserves system colors and sets high_contrast flag.
            let mut hc = palette(DARK, 0x00d4_7800);
            hc.high_contrast = true;
            let hc_list = hc.list(0x0012_3456);
            assert!(hc_list.high_contrast);
            assert_eq!(
                hc_list.semantic.text[CellTone::Positive.index()],
                hc.foreground
            );
            assert_eq!(
                hc_list.semantic.pill[CellTone::Critical.index()].fill,
                0x0012_3456
            );
            assert_eq!(
                hc_list.semantic.pill[CellTone::Critical.index()].text,
                hc.foreground
            );
            for shade in hc_list.heat {
                assert_eq!(shade.fill, 0x0012_3456);
                assert_eq!(shade.text, hc.foreground);
            }
        }

        #[test]
        fn list_heat_ramp_is_monotonic_distinct_and_wcag_aa_in_light_and_dark() {
            let color_dist = |a: COLORREF, b: COLORREF| -> i32 {
                let a = a.to_le_bytes();
                let b = b.to_le_bytes();
                (0..3)
                    .map(|i| (i32::from(a[i]) - i32::from(b[i])).abs())
                    .sum()
            };
            let check_ramp = |name: &str, p: &Palette, field: COLORREF| {
                let list = p.list(field);
                let mut prev_dist = 0;
                for (level, shade) in list.heat.iter().enumerate() {
                    let ratio = contrast(shade.text, shade.fill);
                    assert!(
                        ratio >= 4.5,
                        "{name} heat-{} contrast {ratio:.2} < 4.5 (text={:06x}, fill={:06x})",
                        level + 1,
                        shade.text,
                        shade.fill
                    );
                    let dist = color_dist(field, shade.fill);
                    assert!(
                        dist > prev_dist,
                        "{name} heat-{} fill {:06x} did not move strictly further from field {:06x} ({dist} <= {prev_dist})",
                        level + 1,
                        shade.fill,
                        field
                    );
                    if level > 0 {
                        assert_ne!(
                            shade.fill,
                            list.heat[level - 1].fill,
                            "{name} heat-{} must be distinct from heat-{}",
                            level + 1,
                            level
                        );
                    }
                    prev_dist = dist;
                }
            };

            // System Light and Dark palettes.
            let light_sys = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x00d4_7800);
            check_ramp("system-light", &light_sys, 0x00ff_ffff);
            let dark_sys = palette(DARK, 0x00d4_7800);
            check_ramp(
                "system-dark",
                &dark_sys,
                dark_sys.field_on(dark_sys.background),
            );

            // Cubit Slate & Iris Light palette (#EEF0F6 / #FDFDFE / #141826 / #5B46D9).
            let cubit_light = palette(
                (
                    color(0xEE, 0xF0, 0xF6),
                    color(0x14, 0x18, 0x26),
                    color(0xFD, 0xFD, 0xFE),
                ),
                color(0x5B, 0x46, 0xD9),
            );
            check_ramp("cubit-light-surface", &cubit_light, color(0xFD, 0xFD, 0xFE));
            check_ramp("cubit-light-white", &cubit_light, color(0xFF, 0xFF, 0xFF));
            // Verify exact 6-shade ramp for pure white field + #5B46D9 Iris accent.
            let white_iris = cubit_light.list(color(0xFF, 0xFF, 0xFF)).heat;
            assert_eq!(
                white_iris.map(|s| s.fill),
                [
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 8),
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 18),
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 31),
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 48),
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 70),
                    mix(color(0xFF, 0xFF, 0xFF), color(0x5B, 0x46, 0xD9), 92),
                ]
            );

            // Cubit Dark palette (#11131A / #1A1D28 / #F1F3F9 / #8B7CF6).
            let cubit_dark = palette(
                (
                    color(0x11, 0x13, 0x1A),
                    color(0xF1, 0xF3, 0xF9),
                    color(0x1A, 0x1D, 0x28),
                ),
                color(0x8B, 0x7C, 0xF6),
            );
            check_ramp("cubit-dark", &cubit_dark, color(0x1A, 0x1D, 0x28));
        }

        #[test]
        fn body_strong_and_subtitle_font_metrics_and_icon_font_cache_free_cleanly() {
            assert_eq!(FontRole::read("body-strong"), FontRole::BodyStrong);
            assert_eq!(FontRole::read("subtitle"), FontRole::Subtitle);
            let base = LOGFONTW {
                lfHeight: -20,
                lfWeight: FW_NORMAL as i32,
                ..LOGFONTW::default()
            };
            let strong = FontRole::BodyStrong.metrics(base);
            assert_eq!(strong.lfHeight, -20);
            assert_eq!(strong.lfWeight, FW_SEMIBOLD as i32);

            let subtitle = FontRole::Subtitle.metrics(base);
            assert_eq!(subtitle.lfHeight, -28);
            assert_eq!(subtitle.lfWeight, FW_SEMIBOLD as i32);

            // Creating Fonts + requesting cached icon fonts + dropping frees every created HFONT.
            let ((), work) = crate::work::measure(|| {
                let fonts = Fonts::new(96, 1.0).unwrap();
                assert_ne!(fonts.get(FontRole::Body), fonts.get(FontRole::BodyStrong));
                assert_ne!(fonts.get(FontRole::Body), fonts.get(FontRole::Subtitle));
                let first = fonts.icon(24);
                let second = fonts.icon(24);
                assert_eq!(first, second);
                let _ = fonts.icon(16);
                drop(fonts);
            });
            assert_eq!(
                work.get(crate::work::Op::CreateFont),
                work.get(crate::work::Op::DeleteObject),
                "every created font handle must be deleted on drop: {work}"
            );
        }

        #[test]
        fn progress_tones_meet_contrast_and_respect_system_and_high_contrast() {
            for tokens in PALETTES {
                for accent in ACCENTS {
                    let p = palette(tokens, accent);
                    for bg in [p.background, p.surface] {
                        for tone in CellTone::ALL {
                            let range = p.progress_range(bg, tone).unwrap();
                            assert!(
                                contrast(range.fill, bg) >= 3.0,
                                "{tokens:x?} {accent:x} {tone:?} fill"
                            );
                            assert!(
                                contrast(range.track, bg) >= 3.0,
                                "{tokens:x?} {accent:x} {tone:?} track"
                            );
                        }
                    }
                }
            }
            // Light system palette defers default Accent to native, but custom-paints semantic tones.
            let mut light_sys = palette((0x00ff_ffff, 0, 0x00f5_f5f5), 0x00d4_7800);
            light_sys.custom = false;
            light_sys.dark = false;
            assert!(
                light_sys
                    .progress_range(0x00ff_ffff, CellTone::Accent)
                    .is_none()
            );
            let pos = light_sys
                .progress_range(0x00ff_ffff, CellTone::Positive)
                .unwrap();
            let warn = light_sys
                .progress_range(0x00ff_ffff, CellTone::Warning)
                .unwrap();
            let crit = light_sys
                .progress_range(0x00ff_ffff, CellTone::Critical)
                .unwrap();
            assert_ne!(pos.fill, warn.fill);
            assert_ne!(pos.fill, crit.fill);
            assert_ne!(warn.fill, crit.fill);

            // High Contrast always defers to native.
            let mut hc = palette(DARK, 0x00d4_7800);
            hc.high_contrast = true;
            for tone in CellTone::ALL {
                assert!(hc.progress_range(0, tone).is_none());
            }
        }

        #[test]
        fn window_border_and_corners_dwm_values_and_high_contrast_override() {
            let mut p = palette(DARK, 0x00d7_7800);
            assert_eq!(p.border_dwm(), DWMWA_COLOR_DEFAULT);
            assert_eq!(p.corners_dwm(), DWMWCP_DEFAULT as u32);

            p.border = WindowBorder::Accent;
            assert_eq!(p.border_dwm(), 0x00d7_7800);
            p.border = WindowBorder::Custom(0x0011_2233);
            assert_eq!(p.border_dwm(), 0x0011_2233);
            p.border = WindowBorder::None;
            assert_eq!(p.border_dwm(), DWMWA_COLOR_NONE);

            // High Contrast ignores border overrides.
            p.high_contrast = true;
            assert_eq!(p.border_dwm(), DWMWA_COLOR_DEFAULT);

            p.corners = WindowCorners::Rounded;
            assert_eq!(p.corners_dwm(), DWMWCP_ROUND as u32);
            p.corners = WindowCorners::SmallRounded;
            assert_eq!(p.corners_dwm(), DWMWCP_ROUNDSMALL as u32);
            p.corners = WindowCorners::Square;
            assert_eq!(p.corners_dwm(), DWMWCP_DONOTROUND as u32);
        }

        #[test]
        fn tabular_numerals_align_digits_to_uniform_width_and_paint_without_gdi_leaks() {
            let fonts = Fonts::new(96, 1.0).unwrap();
            // SAFETY: Memory DC and bitmap are owned and freed before returning.
            unsafe {
                let screen = GetDC(null_mut());
                let dc = CreateCompatibleDC(screen);
                let bitmap = CreateCompatibleBitmap(screen, 200, 60);
                let prev_bmp = SelectObject(dc, bitmap);
                let prev_font = SelectObject(dc, fonts.get(FontRole::Body));

                let digit_w = tabular_digit_width(dc);
                assert!(digit_w > 0);
                // Strings with equal digit count and non-digit punctuation have identical tabular width.
                let narrow_digits = tabular_text_width(dc, "$1,111.11");
                let wide_digits = tabular_text_width(dc, "$8,888.88");
                let mixed_digits = tabular_text_width(dc, "$1,234.50");
                assert_eq!(narrow_digits, wide_digits);
                assert_eq!(narrow_digits, mixed_digits);

                let units = wide("$1,234.50");
                let rect = RECT {
                    left: 0,
                    top: 0,
                    right: 200,
                    bottom: 30,
                };
                let ((), work) = crate::work::measure(|| {
                    draw_tabular_text(
                        dc,
                        &units[..units.len() - 1],
                        rect,
                        DT_SINGLELINE | DT_RIGHT | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS,
                    );
                });
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);

                SelectObject(dc, prev_font);
                SelectObject(dc, prev_bmp);
                crate::native::delete_object(bitmap);
                DeleteDC(dc);
                ReleaseDC(null_mut(), screen);
            }
        }

        #[test]
        fn top_subtle_border_paints_only_top_hairline_for_dialog_footer() {
            use crate::surfaces::OwnedWindow;
            use windows_sys::core::w;

            assert_eq!(
                PanelBorder::parse(Some("top-subtle"), false),
                PanelBorder::TopSubtle
            );
            let p = palette((0x00ff_ffff, 0, 0x00f3_f3f3), 0x00d4_7800);
            let footer = p.panel(p.background, PanelSurface::Inset, PanelBorder::TopSubtle, 0);
            assert!(footer.top_border_only);
            let hairline = footer.border.unwrap();
            assert_ne!(hairline, footer.background);

            // SAFETY: Both HWNDs and memory DC belong to this test thread and are cleaned up.
            unsafe {
                let parent = OwnedWindow(CreateWindowExW(
                    WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                    w!("STATIC"),
                    w!(""),
                    WS_POPUP | WS_CLIPCHILDREN,
                    0,
                    0,
                    160,
                    80,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    null(),
                ));
                let child = OwnedWindow(
                    crate::win32::child(parent.0, null_mut(), 0, w!("STATIC"), WS_VISIBLE).unwrap(),
                );
                let _style = StyledWindow::new(child.0, footer).unwrap();
                crate::view::position(child.0, HWND_TOP, 0, 0, 120, 40);
                let screen = GetDC(null_mut());
                let memory = CreateCompatibleDC(screen);
                let bitmap = CreateCompatibleBitmap(screen, 120, 40);
                let previous = SelectObject(memory, bitmap);
                let ((), work) = crate::work::measure(|| {
                    SendMessageW(
                        child.0,
                        WM_PRINTCLIENT,
                        memory as usize,
                        PRF_CLIENT as isize,
                    );
                });
                work.at_most(&[
                    (crate::work::Op::CreateBrush, 0),
                    (crate::work::Op::DeleteObject, 0),
                ]);
                // Top edge is the hairline; left/bottom/interior are the inset fill.
                assert_eq!(GetPixel(memory, 60, 0), hairline);
                assert_eq!(GetPixel(memory, 0, 20), footer.background);
                assert_eq!(GetPixel(memory, 60, 39), footer.background);
                assert_eq!(GetPixel(memory, 60, 20), footer.background);
                SelectObject(memory, previous);
                crate::native::delete_object(bitmap);
                DeleteDC(memory);
                ReleaseDC(null_mut(), screen);
            }
        }

        #[test]
        fn square_corners_propagates_to_custom_controls_without_affecting_rounded_or_system() {
            let make = |corners| {
                let mut p = palette((0x001e_1e1e, 0x00ff_ffff, 0x002b_2b2b), 0x00d7_7800);
                p.dark = true;
                p.corners = corners;
                p
            };
            let square_pal = make(WindowCorners::Square);
            let rounded_pal = make(WindowCorners::Rounded);
            let system_pal = make(WindowCorners::System);
            let small_pal = make(WindowCorners::SmallRounded);

            assert!(square_pal.square_corners());
            assert!(!rounded_pal.square_corners());
            assert!(!system_pal.square_corners());
            assert!(!small_pal.square_corners());

            // Control radius helper tightens only for Square.
            assert_eq!(control_radius(true, 8, 96), 1.0);
            assert_eq!(control_radius(true, 4, 96), 1.0);
            assert_eq!(control_radius(true, 0, 96), 0.0);
            assert_eq!(control_radius(false, 8, 96), 8.0);
            assert_eq!(control_radius(false, 4, 96), 4.0);

            let bg = square_pal.background;
            let field = square_pal.field_on(bg);

            // Every custom-painted control color bundle reflects square_corners().
            assert!(
                square_pal
                    .button(bg, ButtonEmphasis::Standard, false)
                    .unwrap()
                    .square
            );
            assert!(
                !rounded_pal
                    .button(bg, ButtonEmphasis::Standard, false)
                    .unwrap()
                    .square
            );
            assert!(
                square_pal
                    .button(bg, ButtonEmphasis::Accent, false)
                    .unwrap()
                    .square
            );
            assert!(square_pal.disabled_button(bg).unwrap().square);
            assert!(!system_pal.disabled_button(bg).unwrap().square);
            assert!(square_pal.range(bg).unwrap().square);
            assert!(!rounded_pal.range(bg).unwrap().square);
            assert!(square_pal.range_slider(bg).square);
            assert!(!rounded_pal.range_slider(bg).square);
            assert!(square_pal.list(field).square);
            assert!(!rounded_pal.list(field).square);
            assert!(square_pal.tabs(bg).unwrap().square);
            assert!(!rounded_pal.tabs(bg).unwrap().square);
            assert!(square_pal.field_colors(bg, field).unwrap().square);
            assert!(!rounded_pal.field_colors(bg, field).unwrap().square);
            assert!(square_pal.info_bar(InfoBarSeverity::Warning, bg).square);
            assert!(!rounded_pal.info_bar(InfoBarSeverity::Warning, bg).square);
            assert!(square_pal.expander(bg).square);
            assert!(!rounded_pal.expander(bg).square);
            assert!(square_pal.search_box(bg).square);
            assert!(!rounded_pal.search_box(bg).square);

            // High Contrast preserves system-color fallback while still respecting Square.
            let mut hc_square = make(WindowCorners::Square);
            hc_square.high_contrast = true;
            assert!(hc_square.range_slider(bg).high_contrast);
            assert!(hc_square.range_slider(bg).square);
            assert!(hc_square.list(field).high_contrast);
            assert!(hc_square.list(field).square);
            assert!(
                hc_square
                    .info_bar(InfoBarSeverity::Informational, bg)
                    .high_contrast
            );
            assert!(
                hc_square
                    .info_bar(InfoBarSeverity::Informational, bg)
                    .square
            );
            assert!(hc_square.expander(bg).high_contrast);
            assert!(hc_square.expander(bg).square);
            assert!(hc_square.search_box(bg).high_contrast);
            assert!(hc_square.search_box(bg).square);

            // ToggleSwitch: rectangular track fills the (1, 1) corner in Square mode
            // whereas the capsule track leaves (1, 1) as the background color.
            let client = RECT {
                left: 0,
                top: 0,
                right: 120,
                bottom: 32,
            };
            let layout = switch_layout(client, 96, true, false, false);
            let switch_colors = SwitchColors::accent(0x00d7_7800, 0x0088_8888, 0x00ff_ffff, bg);
            let track_w = (layout.track.right - layout.track.left) as usize;
            let corner_idx = track_w + 1; // (x=1, y=1) inside the track rect
            let bg_bgr = {
                let [r, g, b, _] = bg.to_le_bytes();
                u32::from_le_bytes([b, g, r, 0])
            };
            let rounded_corner = with_switch_pixels_progress(
                &layout,
                switch_colors,
                bg,
                None,
                1.0,
                false,
                1.0,
                false,
                |px| px[corner_idx],
            );
            let square_corner = with_switch_pixels_progress(
                &layout,
                switch_colors,
                bg,
                None,
                1.0,
                false,
                1.0,
                true,
                |px| px[corner_idx],
            );
            assert_eq!(
                rounded_corner, bg_bgr,
                "capsule switch track should leave outer corner (1, 1) at background"
            );
            assert_ne!(
                square_corner, bg_bgr,
                "square switch track should fill rectangular corner (1, 1) with accent"
            );
        }
    }
}
