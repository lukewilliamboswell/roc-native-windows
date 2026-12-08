//! Live Windows `SystemFacts` reader and wire encoder matching
//! `platform/SystemFacts.roc` (`scheme;high_contrast;accent;dpi_scale;reduced_motion;ui_font`).
#![allow(dead_code)] // Phase 3 cutover wires live SystemFacts into Roc environment updates.

use windows_sys::Win32::Graphics::Dwm::DwmGetColorizationColor;
use windows_sys::Win32::Graphics::Gdi::{
    COLOR_BTNFACE, COLOR_BTNTEXT, COLOR_GRAYTEXT, COLOR_HIGHLIGHT, COLOR_WINDOW, COLOR_WINDOWTEXT,
    GetSysColor,
};
use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows_sys::Win32::UI::WindowsAndMessaging::{SPI_GETHIGHCONTRAST, SystemParametersInfoW};

use super::fonts;
use crate::display_preferences::{DisplayPreferences, DisplaySettings};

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

/// Paired Windows system colors active under a High Contrast theme.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ContrastPalette {
    pub(crate) window: Rgba,
    pub(crate) surface: Rgba,
    pub(crate) text: Rgba,
    pub(crate) accent: Rgba,
    pub(crate) disabled: Rgba,
    pub(crate) border: Rgba,
}

/// Snapshot of live OS theme, accessibility, DPI, motion, and UI font facts.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct SystemFacts {
    pub(crate) dark: bool,
    pub(crate) high_contrast: Option<ContrastPalette>,
    pub(crate) accent: Rgba,
    pub(crate) dpi_scale: f32,
    pub(crate) reduced_motion: bool,
    pub(crate) ui_font: String,
}

impl SystemFacts {
    /// Sample live Windows system facts using `DisplaySettings` and current `dpi`.
    pub(crate) fn read_live(settings: &DisplaySettings, dpi: u32) -> Self {
        Self::from_preferences(settings.read(), dpi)
    }

    /// Sample live Windows system facts given already-read `DisplayPreferences` and `dpi`.
    pub(crate) fn from_preferences(prefs: DisplayPreferences, dpi: u32) -> Self {
        let mut hc = HIGHCONTRASTW {
            cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32,
            ..HIGHCONTRASTW::default()
        };
        let mut argb: u32 = 0;
        let mut opaque: i32 = 0;
        // SAFETY: Documented read-only Win32 system queries with valid out-pointers.
        let (high_contrast, accent) = unsafe {
            let hc_on = SystemParametersInfoW(
                SPI_GETHIGHCONTRAST,
                hc.cbSize,
                (&mut hc as *mut HIGHCONTRASTW).cast(),
                0,
            ) != 0
                && (hc.dwFlags & HCF_HIGHCONTRASTON) != 0;

            let palette = hc_on.then(|| ContrastPalette {
                window: Rgba::from_colorref(GetSysColor(COLOR_WINDOW)),
                surface: Rgba::from_colorref(GetSysColor(COLOR_BTNFACE)),
                text: Rgba::from_colorref(GetSysColor(COLOR_WINDOWTEXT)),
                accent: Rgba::from_colorref(GetSysColor(COLOR_HIGHLIGHT)),
                disabled: Rgba::from_colorref(GetSysColor(COLOR_GRAYTEXT)),
                border: Rgba::from_colorref(GetSysColor(COLOR_BTNTEXT)),
            });

            let accent = if DwmGetColorizationColor(&mut argb, &mut opaque) >= 0 {
                let [blue, green, red, _] = argb.to_le_bytes();
                Rgba::rgb(red, green, blue)
            } else {
                Rgba::from_colorref(GetSysColor(COLOR_HIGHLIGHT))
            };
            (palette, accent)
        };

        let dark = crate::theme::system_dark();
        let dpi_scale = ((dpi.max(24) as f32) / 96.0).clamp(0.25, 16.0);
        let reduced_motion = !prefs.animations;
        let ui_font = fonts::preferred_ui_font_family().to_owned();

        Self {
            dark,
            high_contrast,
            accent,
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
                "on:{},{},{},{},{},{}",
                p.window.format_hex(),
                p.surface.format_hex(),
                p.text.format_hex(),
                p.accent.format_hex(),
                p.disabled.format_hex(),
                p.border.format_hex(),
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
