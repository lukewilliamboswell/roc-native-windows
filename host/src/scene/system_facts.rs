//! Live Windows `SystemFacts` reader and wire encoder matching
//! `platform/SystemFacts.roc` (`scheme;high_contrast;accent;dpi_scale;reduced_motion;ui_font`).

use windows_sys::Win32::Graphics::Dwm::DwmGetColorizationColor;
use windows_sys::Win32::Graphics::Gdi::{
    COLOR_BTNFACE, COLOR_BTNTEXT, COLOR_GRAYTEXT, COLOR_HIGHLIGHT, COLOR_HIGHLIGHTTEXT,
    COLOR_HOTLIGHT, COLOR_WINDOW, COLOR_WINDOWTEXT, GetSysColor,
};
use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows_sys::Win32::UI::WindowsAndMessaging::{SPI_GETHIGHCONTRAST, SystemParametersInfoW};

use super::fonts;
use crate::display_preferences::{DisplayPreferences, DisplaySettings};
use crate::style::native::Palette;

/// Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Rgba {
    pub(crate) r: u8,
    pub(crate) g: u8,
    pub(crate) b: u8,
    pub(crate) a: u8,
}

impl Rgba {
    pub(crate) const fn rgb(r: u8, g: u8, b: u8) -> Self {
        Self { r, g, b, a: 0xFF }
    }

    pub(crate) const fn from_colorref(colorref: u32) -> Self {
        let [r, g, b, _] = colorref.to_le_bytes();
        Self::rgb(r, g, b)
    }

    pub(crate) fn format_hex(self) -> String {
        format!("#{:02X}{:02X}{:02X}{:02X}", self.r, self.g, self.b, self.a)
    }
}

/// All 8 Win32 `GetSysColor` slots active under a High Contrast theme
/// (matching `color.highContrast.$win32` in `docs/design/fluent/tokens.json`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ContrastPalette {
    pub(crate) window: Rgba,
    pub(crate) window_text: Rgba,
    pub(crate) highlight: Rgba,
    pub(crate) highlight_text: Rgba,
    pub(crate) button: Rgba,
    pub(crate) button_text: Rgba,
    pub(crate) hotlight: Rgba,
    pub(crate) gray_text: Rgba,
}

impl ContrastPalette {
    /// The live High Contrast palette, or `None` outside High Contrast.
    pub(crate) fn read_live() -> Option<Self> {
        let mut hc = HIGHCONTRASTW {
            cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32,
            ..HIGHCONTRASTW::default()
        };
        // SAFETY: `SPI_GETHIGHCONTRAST` fills the sized struct.
        let on = unsafe {
            SystemParametersInfoW(
                SPI_GETHIGHCONTRAST,
                hc.cbSize,
                (&mut hc as *mut HIGHCONTRASTW).cast(),
                0,
            ) != 0
        } && (hc.dwFlags & HCF_HIGHCONTRASTON) != 0;
        on.then(Self::read_sys_colors)
    }

    /// The system colours `host-scene` forces on canvas layers.
    pub(crate) fn forced_colors(&self) -> host_scene::ForcedColors {
        let rgb = |c: Rgba| [c.r, c.g, c.b];
        host_scene::ForcedColors::from_rgb(
            rgb(self.window),
            rgb(self.window_text),
            rgb(self.highlight),
        )
    }

    /// Read all 8 Win32 High Contrast system color slots via `GetSysColor`.
    pub(crate) fn read_sys_colors() -> Self {
        // SAFETY: `GetSysColor` is a documented read-only Win32 query with no preconditions.
        unsafe {
            Self {
                window: Rgba::from_colorref(GetSysColor(COLOR_WINDOW)),
                window_text: Rgba::from_colorref(GetSysColor(COLOR_WINDOWTEXT)),
                highlight: Rgba::from_colorref(GetSysColor(COLOR_HIGHLIGHT)),
                highlight_text: Rgba::from_colorref(GetSysColor(COLOR_HIGHLIGHTTEXT)),
                button: Rgba::from_colorref(GetSysColor(COLOR_BTNFACE)),
                button_text: Rgba::from_colorref(GetSysColor(COLOR_BTNTEXT)),
                hotlight: Rgba::from_colorref(GetSysColor(COLOR_HOTLIGHT)),
                gray_text: Rgba::from_colorref(GetSysColor(COLOR_GRAYTEXT)),
            }
        }
    }
}

/// App-supplied base colors for the active Light/Dark scheme
/// (`Appearance::palette` / `Ui.CustomPalette`), ignored in High Contrast.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CustomPalette {
    pub(crate) window: Rgba,
    pub(crate) surface: Rgba,
    pub(crate) text: Rgba,
}

/// Snapshot of live OS theme, accessibility, DPI, motion, and UI font facts.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct SystemFacts {
    pub(crate) dark: bool,
    pub(crate) high_contrast: Option<ContrastPalette>,
    pub(crate) accent: Rgba,
    pub(crate) custom_palette: Option<CustomPalette>,
    pub(crate) dpi_scale: f32,
    pub(crate) reduced_motion: bool,
    pub(crate) ui_font: String,
}

impl SystemFacts {
    /// Sample effective `SystemFacts` for a mounted window surface, honoring
    /// per-window `Ui.window({ appearance: ... })` scheme, custom-accent, and
    /// custom-palette overrides (while High Contrast always wins).
    pub(crate) fn from_surface(palette: &Palette, prefs: DisplayPreferences, dpi: u32) -> Self {
        let dark = palette.dark();
        let high_contrast = palette
            .high_contrast()
            .then(ContrastPalette::read_sys_colors);
        let accent = Rgba::from_colorref(palette.accent());
        let custom_palette = if high_contrast.is_some() {
            None
        } else {
            palette.custom_tokens().map(|tokens| CustomPalette {
                window: Rgba::from_colorref(tokens.window),
                surface: Rgba::from_colorref(tokens.surface),
                text: Rgba::from_colorref(tokens.text),
            })
        };
        let dpi_scale = ((dpi.max(24) as f32) / 96.0).clamp(0.25, 16.0);
        let reduced_motion = !prefs.animations;
        let ui_font = fonts::preferred_ui_font_family().to_owned();

        Self {
            dark,
            high_contrast,
            accent,
            custom_palette,
            dpi_scale,
            reduced_motion,
            ui_font,
        }
    }

    /// Sample live Windows system facts using `DisplaySettings` and current `dpi`.
    pub(crate) fn read_live(settings: &DisplaySettings, dpi: u32) -> Self {
        Self::from_preferences(settings.read(), dpi)
    }

    /// Sample live Windows system facts given already-read `DisplayPreferences` and `dpi`.
    pub(crate) fn from_preferences(prefs: DisplayPreferences, dpi: u32) -> Self {
        let high_contrast = ContrastPalette::read_live();
        let mut argb: u32 = 0;
        let mut opaque: i32 = 0;
        // SAFETY: Documented read-only Win32 system queries with valid out-pointers.
        let accent = unsafe {
            if DwmGetColorizationColor(&mut argb, &mut opaque) >= 0 {
                let [blue, green, red, _] = argb.to_le_bytes();
                Rgba::rgb(red, green, blue)
            } else {
                Rgba::from_colorref(GetSysColor(COLOR_HIGHLIGHT))
            }
        };

        let dark = crate::theme::system_dark();
        let dpi_scale = ((dpi.max(24) as f32) / 96.0).clamp(0.25, 16.0);
        let reduced_motion = !prefs.animations;
        let ui_font = fonts::preferred_ui_font_family().to_owned();

        Self {
            dark,
            high_contrast,
            accent,
            custom_palette: None,
            dpi_scale,
            reduced_motion,
            ui_font,
        }
    }

    /// Encode into the semicolon-delimited wire contract decoded by `platform/SystemFacts.roc`:
    /// `scheme;high_contrast;accent;dpi_scale;reduced_motion;ui_font`
    pub(crate) fn encode(&self) -> String {
        let scheme = if self.dark { "dark" } else { "light" };
        let hc = match self.high_contrast {
            None => "off".to_owned(),
            Some(p) => format!(
                "on:{},{},{},{},{},{},{},{}",
                p.window.format_hex(),
                p.window_text.format_hex(),
                p.highlight.format_hex(),
                p.highlight_text.format_hex(),
                p.button.format_hex(),
                p.button_text.format_hex(),
                p.hotlight.format_hex(),
                p.gray_text.format_hex(),
            ),
        };
        let accent = self.accent.format_hex();
        let scale = if self.dpi_scale.is_finite() && self.dpi_scale > 0.0 {
            self.dpi_scale.clamp(0.25, 16.0)
        } else {
            1.0
        };
        let motion = if self.reduced_motion { "true" } else { "false" };
        let font = escape_field(if self.ui_font.is_empty() {
            "Segoe UI Variable Text"
        } else {
            &self.ui_font
        });
        format!("{scheme};{hc};{accent};{scale};{motion};{font}")
    }
}

fn escape_field(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        match ch {
            '%' => out.push_str("%25"),
            ';' => out.push_str("%3B"),
            '\r' => out.push_str("%0D"),
            '\n' => out.push_str("%0A"),
            '\0' => {}
            other => out.push(other),
        }
    }
    out
}
