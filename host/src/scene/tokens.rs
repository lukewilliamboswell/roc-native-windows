//! Host-owned Fluent 2 semantic token engine (`SceneTokens`).
//!
//! Derives the complete Fluent 2 Light, Dark, custom-accent (7-shade palette),
//! High Contrast (`ContrastPalette`), and optical typography token table ONCE
//! per appearance change on `SceneHost`, eliminating per-control Roc
//! `SystemFacts` / `FluentTokens.derive` recomputation.
//!
//! Every color derivation, alpha composite, contrast check, and High Contrast
//! slot mapping matches `platform/FluentTokens.roc` and
//! `docs/design/fluent/tokens.json` 1:1 to the exact `#RRGGBBAA` byte.

use super::choice::{ChoiceKind, ChoicePalette};
use super::collections::{DataGridPalette, ListViewPalette, TreeViewPalette};
use super::split_pane::SplitPanePalette;
use super::system_facts::{ContrastPalette, CustomPalette, Rgba, SystemFacts};
pub(crate) use crate::style::Density;

/// WinUI 3 density metric table (all 20 `@size.*`, `@space.*`, `@text.*` DIP scalars).
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct DensityMetrics {
    pub(crate) size_control_h: f32,
    pub(crate) size_control_sm_h: f32,
    pub(crate) size_row_h: f32,
    pub(crate) size_nav_item_h: f32,
    pub(crate) size_header_h: f32,
    pub(crate) size_toolbar_h: f32,
    pub(crate) size_tab_h: f32,
    pub(crate) size_status_bar_h: f32,
    pub(crate) size_icon: f32,
    pub(crate) space_pad_x: f32,
    pub(crate) space_pad_y: f32,
    pub(crate) space_card_pad: f32,
    pub(crate) space_page_pad: f32,
    pub(crate) space_gap: f32,
    pub(crate) space_gap_sm: f32,
    pub(crate) space_gap_lg: f32,
    pub(crate) text_body_size: f32,
    pub(crate) text_body_lh: f32,
    pub(crate) text_caption_size: f32,
    pub(crate) text_caption_lh: f32,
}

/// Const DIP metric table for `Compact`, `Standard`, and `Comfortable` density.
#[must_use]
pub(crate) const fn metrics_for(density: Density) -> DensityMetrics {
    match density {
        Density::Compact => DensityMetrics {
            size_control_h: 24.0,
            size_control_sm_h: 22.0,
            size_row_h: 28.0,
            size_nav_item_h: 32.0,
            size_header_h: 36.0,
            size_toolbar_h: 36.0,
            size_tab_h: 32.0,
            size_status_bar_h: 24.0,
            size_icon: 14.0,
            space_pad_x: 8.0,
            space_pad_y: 3.0,
            space_card_pad: 12.0,
            space_page_pad: 12.0,
            space_gap: 6.0,
            space_gap_sm: 4.0,
            space_gap_lg: 10.0,
            text_body_size: 13.0,
            text_body_lh: 18.0,
            text_caption_size: 11.0,
            text_caption_lh: 14.0,
        },
        Density::Standard => DensityMetrics {
            size_control_h: 32.0,
            size_control_sm_h: 28.0,
            size_row_h: 32.0,
            size_nav_item_h: 40.0,
            size_header_h: 44.0,
            size_toolbar_h: 44.0,
            size_tab_h: 40.0,
            size_status_bar_h: 28.0,
            size_icon: 16.0,
            space_pad_x: 12.0,
            space_pad_y: 5.0,
            space_card_pad: 16.0,
            space_page_pad: 20.0,
            space_gap: 8.0,
            space_gap_sm: 6.0,
            space_gap_lg: 16.0,
            text_body_size: 14.0,
            text_body_lh: 20.0,
            text_caption_size: 12.0,
            text_caption_lh: 16.0,
        },
        Density::Comfortable => DensityMetrics {
            size_control_h: 38.0,
            size_control_sm_h: 34.0,
            size_row_h: 40.0,
            size_nav_item_h: 44.0,
            size_header_h: 52.0,
            size_toolbar_h: 52.0,
            size_tab_h: 44.0,
            size_status_bar_h: 32.0,
            size_icon: 18.0,
            space_pad_x: 16.0,
            space_pad_y: 8.0,
            space_card_pad: 20.0,
            space_page_pad: 24.0,
            space_gap: 12.0,
            space_gap_sm: 8.0,
            space_gap_lg: 20.0,
            text_body_size: 14.0,
            text_body_lh: 22.0,
            text_caption_size: 12.0,
            text_caption_lh: 16.0,
        },
    }
}

/// Resolve a `@size.*`, `@space.*`, or `@text.*` density metric token to its DIP scalar.
#[must_use]
pub(crate) fn resolve_metric_for(density: Density, token: &str) -> Option<f32> {
    let key = token.trim();
    let key = key.strip_prefix('@').unwrap_or(key);
    let m = metrics_for(density);
    Some(match key {
        "size.control-h" => m.size_control_h,
        "size.control-sm-h" => m.size_control_sm_h,
        "size.row-h" => m.size_row_h,
        "size.nav-item-h" => m.size_nav_item_h,
        "size.header-h" => m.size_header_h,
        "size.toolbar-h" => m.size_toolbar_h,
        "size.tab-h" => m.size_tab_h,
        "size.status-bar-h" => m.size_status_bar_h,
        "size.icon" => m.size_icon,
        "space.pad-x" => m.space_pad_x,
        "space.pad-y" => m.space_pad_y,
        "space.card-pad" => m.space_card_pad,
        "space.page-pad" => m.space_page_pad,
        "space.gap" => m.space_gap,
        "space.gap-sm" => m.space_gap_sm,
        "space.gap-lg" => m.space_gap_lg,
        "text.body-size" => m.text_body_size,
        "text.body-lh" => m.text_body_lh,
        "text.caption-size" => m.text_caption_size,
        "text.caption-lh" => m.text_caption_lh,
        _ => return None,
    })
}

/// Returns `true` if a color/gradient/list attribute value contains at least one `@token` reference.
#[must_use]
pub(crate) fn has_color_token(value: &str) -> bool {
    if !value.contains('@') {
        return false;
    }
    value.split(';').any(|entry| {
        let trimmed = entry.trim();
        if trimmed.starts_with('@') {
            return true;
        }
        if let Some((name, rest)) = trimmed.split_once('(')
            && let Some(body) = rest.strip_suffix(')')
        {
            let skip = match name.trim() {
                "linear" => 1,
                "radial" => 3,
                _ => return false,
            };
            return body.split(',').skip(skip).any(|stop| {
                stop.trim()
                    .rsplit_once('@')
                    .is_some_and(|(color_part, _)| color_part.trim().starts_with('@'))
            });
        }
        false
    })
}

const WHITE: Rgba = Rgba::rgb(255, 255, 255);
const BLACK: Rgba = Rgba::rgb(0, 0, 0);
const TRANSPARENT: Rgba = Rgba {
    r: 0,
    g: 0,
    b: 0,
    a: 0,
};
const TRANSPARENT_WHITE: Rgba = Rgba {
    r: 255,
    g: 255,
    b: 255,
    a: 0,
};
/// Default Windows 11 system accent blue (`#0078D4FF`).
pub(crate) const DEFAULT_WINUI_ACCENT: Rgba = Rgba::rgb(0x00, 0x78, 0xD4);
const DEFAULT_UI_FONT: &str = "Segoe UI Variable Text";

/// Replace the alpha channel of an [`Rgba`] color.
#[must_use]
pub(crate) const fn with_alpha(color: Rgba, a: u8) -> Rgba {
    Rgba {
        r: color.r,
        g: color.g,
        b: color.b,
        a,
    }
}

/// Construct an [`Rgba`] color with explicit alpha (`0..=255`).
#[must_use]
const fn rgba(r: u8, g: u8, b: u8, a: u8) -> Rgba {
    Rgba { r, g, b, a }
}

/// Porter-Duff source-over alpha composite of `src` over `dst`
/// (exact integer arithmetic matching `FluentTokens.blend_over`).
#[must_use]
pub(crate) const fn blend_over(src: Rgba, dst: Rgba) -> Rgba {
    if src.a == 255 {
        return src;
    }
    if src.a == 0 {
        return dst;
    }
    let sa = src.a as u32;
    let da = dst.a as u32;
    let sa255 = sa * 255;
    let inv = da * (255 - sa);
    let out_a_num = sa255 + inv;
    if out_a_num == 0 {
        return TRANSPARENT;
    }
    let half = out_a_num / 2;
    let r = (src.r as u32 * sa255 + dst.r as u32 * inv + half) / out_a_num;
    let g = (src.g as u32 * sa255 + dst.g as u32 * inv + half) / out_a_num;
    let b = (src.b as u32 * sa255 + dst.b as u32 * inv + half) / out_a_num;
    let a = (out_a_num + 127) / 255;
    Rgba {
        r: if r > 255 { 255 } else { r as u8 },
        g: if g > 255 { 255 } else { g as u8 },
        b: if b > 255 { 255 } else { b as u8 },
        a: if a > 255 { 255 } else { a as u8 },
    }
}

/// Linearly mix `from` toward `toward` by `percent` (`0..=100`), matching
/// `FluentTokens.mix` to the byte.
#[must_use]
pub(crate) const fn mix(from: Rgba, toward: Rgba, percent: u8) -> Rgba {
    let p = if percent > 100 { 100 } else { percent } as u16;
    let inv = 100 - p;
    Rgba {
        r: ((from.r as u16 * inv + toward.r as u16 * p) / 100) as u8,
        g: ((from.g as u16 * inv + toward.g as u16 * p) / 100) as u8,
        b: ((from.b as u16 * inv + toward.b as u16 * p) / 100) as u8,
        a: ((from.a as u16 * inv + toward.a as u16 * p) / 100) as u8,
    }
}

/// Exact sRGB electro-optical transfer function (`x^2.4` via `x^2 * (x^(1/5))^2`),
/// matching `FluentTokens.roc::linearize_channel`.
#[must_use]
fn linearize_channel(channel: u8) -> f64 {
    let v = f64::from(channel) / 255.0;
    if v <= 0.04045 {
        v / 12.92
    } else {
        let t = (v + 0.055) / 1.055;
        let mut y = 0.5 + 0.5 * t;
        for _ in 0..8 {
            let y2 = y * y;
            let y4 = y2 * y2;
            y = (4.0 * y + t / y4) / 5.0;
        }
        t * t * y * y
    }
}

/// WCAG 2.1 relative luminance (`0.0` black to `1.0` white) of `color`'s sRGB channels.
#[must_use]
pub(crate) fn luminance(color: Rgba) -> f64 {
    0.2126 * linearize_channel(color.r)
        + 0.7152 * linearize_channel(color.g)
        + 0.0722 * linearize_channel(color.b)
}

/// WCAG 2.1 contrast ratio (`1.0` to `21.0`) between two opaque colors.
#[must_use]
pub(crate) fn contrast_ratio(first: Rgba, second: Rgba) -> f64 {
    let l1 = luminance(first);
    let l2 = luminance(second);
    let (hi, lo) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
    (hi + 0.05) / (lo + 0.05)
}

/// Effective WCAG contrast ratio of `fg` (composited over `bg`) against `bg`.
#[must_use]
#[cfg(test)]
pub(crate) fn contrast_on(fg: Rgba, bg: Rgba) -> f64 {
    contrast_ratio(blend_over(fg, bg), bg)
}

/// Black or white, whichever achieves higher contrast against `fill`.
#[must_use]
pub(crate) fn ink(fill: Rgba) -> Rgba {
    if contrast_ratio(WHITE, fill) >= contrast_ratio(BLACK, fill) {
        WHITE
    } else {
        BLACK
    }
}

/// Step `preferred` toward `foreground` in 10% increments until
/// `contrast_ratio(candidate, background) >= minimum`, falling back to
/// `foreground`, black, or white (`FluentTokens.readable`).
#[must_use]
pub(crate) fn readable(preferred: Rgba, foreground: Rgba, background: Rgba, minimum: f64) -> Rgba {
    let mut pct = 0u8;
    while pct <= 90 {
        let candidate = mix(preferred, foreground, pct);
        if contrast_ratio(candidate, background) >= minimum {
            return candidate;
        }
        pct += 10;
    }
    if contrast_ratio(foreground, background) >= minimum {
        foreground
    } else if contrast_ratio(BLACK, background) >= minimum {
        BLACK
    } else {
        WHITE
    }
}

/// Pick the lowest alpha >= `preferred_alpha` such that `with_alpha(base, alpha)`
/// composited over both `bg1` and `bg2` meets `minimum` WCAG contrast, falling
/// back to `readable(base, ink(bg2), bg2, minimum)`.
#[must_use]
fn readable_alpha_text(
    base: Rgba,
    preferred_alpha: u8,
    bg1: Rgba,
    bg2: Rgba,
    minimum: f64,
) -> Rgba {
    for alpha in [preferred_alpha, 0xB8, 0xCC, 0xE0, 0xF0, 0xFF] {
        let a = alpha.max(preferred_alpha);
        let candidate = with_alpha(base, a);
        let on1 = contrast_ratio(blend_over(candidate, bg1), bg1);
        let on2 = contrast_ratio(blend_over(candidate, bg2), bg2);
        if on1 >= minimum && on2 >= minimum {
            return candidate;
        }
    }
    readable(base, ink(bg2), bg2, minimum)
}

/// WinUI 3 7-shade system accent palette (`Dark3..Dark1`, `Accent`, `Light1..Light3`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct AccentPalette {
    pub(crate) dark3: Rgba,
    pub(crate) dark2: Rgba,
    pub(crate) dark1: Rgba,
    pub(crate) accent: Rgba,
    pub(crate) light1: Rgba,
    pub(crate) light2: Rgba,
    pub(crate) light3: Rgba,
}

/// Derive the WinUI 7-shade accent palette from a base system accent color,
/// matching `FluentTokens.derive_accent_palette` (including Dark Mode custom
/// accent preservation from commit `b1729ff`).
#[must_use]
pub(crate) const fn derive_accent_palette(accent: Rgba) -> AccentPalette {
    let base = with_alpha(accent, 255);
    if base.r == DEFAULT_WINUI_ACCENT.r
        && base.g == DEFAULT_WINUI_ACCENT.g
        && base.b == DEFAULT_WINUI_ACCENT.b
    {
        AccentPalette {
            dark3: Rgba::rgb(0x00, 0x1A, 0x68),
            dark2: Rgba::rgb(0x00, 0x3E, 0x92),
            dark1: Rgba::rgb(0x00, 0x5F, 0xB8),
            accent: DEFAULT_WINUI_ACCENT,
            light1: Rgba::rgb(0x4C, 0xC2, 0xFF),
            light2: Rgba::rgb(0x60, 0xCD, 0xFF),
            light3: Rgba::rgb(0x99, 0xEB, 0xFF),
        }
    } else {
        AccentPalette {
            dark3: mix(base, BLACK, 58),
            dark2: mix(base, BLACK, 38),
            dark1: mix(base, BLACK, 18),
            accent: base,
            light1: mix(base, WHITE, 4),
            light2: mix(base, WHITE, 8),
            light3: mix(base, WHITE, 42),
        }
    }
}

/// Resolved typography preset for `prim-text` (`text-style` wire attribute).
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct TextStylePreset<'a> {
    pub(crate) font_family: &'a str,
    pub(crate) font_size: f32,
    pub(crate) font_weight: u16,
    pub(crate) line_height: Option<f32>,
}

/// Resolved InfoBar severity colors.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct InfoBarColors {
    fill: Rgba,
    border: Rgba,
    icon_bg: Rgba,
    icon_fg: Rgba,
    title: Rgba,
    message: Rgba,
}

/// Compact host-owned Fluent 2 semantic token table derived once per window
/// appearance / accent / High Contrast / font change.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SceneTokens {
    pub(crate) dark: bool,
    pub(crate) high_contrast: bool,
    pub(crate) reduced_motion: bool,
    pub(crate) density: Density,
    pub(crate) accent_input: Rgba,
    pub(crate) contrast_palette: Option<ContrastPalette>,
    pub(crate) custom_palette: Option<CustomPalette>,
    pub(crate) ui_font: String,
    small_font: String,
    body_font: String,
    display_font: String,

    // Text
    text_primary: Rgba,
    text_secondary: Rgba,
    text_tertiary: Rgba,
    text_disabled: Rgba,
    text_inverse: Rgba,
    text_accent: Rgba,
    text_accent_secondary: Rgba,
    text_accent_tertiary: Rgba,
    text_on_accent: Rgba,
    text_on_accent_secondary: Rgba,
    text_on_accent_disabled: Rgba,
    text_critical: Rgba,
    text_success: Rgba,
    text_warning: Rgba,

    // Control fills
    control_default: Rgba,
    control_secondary: Rgba,
    control_tertiary: Rgba,
    control_disabled: Rgba,
    control_input_active: Rgba,
    control_solid: Rgba,
    control_alt_secondary: Rgba,
    control_alt_tertiary: Rgba,
    control_alt_quaternary: Rgba,
    control_strong_default: Rgba,
    control_strong_disabled: Rgba,
    subtle_transparent: Rgba,
    subtle_secondary: Rgba,
    subtle_tertiary: Rgba,
    subtle_disabled: Rgba,

    // Accent & Critical buttons
    accent_default: Rgba,
    accent_secondary: Rgba,
    accent_tertiary: Rgba,
    accent_disabled: Rgba,
    accent_selected_text_bg: Rgba,
    critical_default: Rgba,
    critical_secondary: Rgba,
    critical_tertiary: Rgba,
    critical_disabled: Rgba,
    critical_text: Rgba,
    critical_text_secondary: Rgba,

    // Strokes
    stroke_control_default: Rgba,
    stroke_control_secondary: Rgba,
    stroke_control_bottom: Rgba,
    stroke_control_disabled: Rgba,
    stroke_control_strong: Rgba,
    stroke_control_strong_disabled: Rgba,
    stroke_on_accent_default: Rgba,
    stroke_on_accent_secondary: Rgba,
    stroke_card_default: Rgba,
    stroke_divider: Rgba,
    stroke_surface: Rgba,
    stroke_surface_flyout: Rgba,
    stroke_focus_outer: Rgba,
    stroke_focus_inner: Rgba,

    // Surfaces / Cards / Layers
    bg_solid: Rgba,
    bg_mica_fallback: Rgba,
    bg_acrylic_fallback: Rgba,
    card_default: Rgba,
    card_secondary: Rgba,
    card_elevated: Rgba,
    layer_default: Rgba,
    layer_alt: Rgba,
    smoke: Rgba,

    // Input fields
    field_rest_fill: Rgba,
    field_hover_fill: Rgba,
    field_focused_fill: Rgba,
    field_disabled_fill: Rgba,
    field_rest_border: Rgba,
    field_rest_bottom: Rgba,
    field_hover_border: Rgba,
    field_focused_border: Rgba,
    field_focused_bottom: Rgba,
    field_disabled_border: Rgba,
    field_error_border: Rgba,
    field_selection: Rgba,
    field_caret: Rgba,
    field_placeholder: Rgba,

    // Badges
    badge_neutral_fill: Rgba,
    badge_neutral_border: Rgba,
    badge_neutral_text: Rgba,
    badge_secondary_text: Rgba,
    badge_accent_fill: Rgba,
    badge_accent_border: Rgba,
    badge_accent_text: Rgba,
    badge_success_fill: Rgba,
    badge_success_border: Rgba,
    badge_success_text: Rgba,
    badge_warning_fill: Rgba,
    badge_warning_border: Rgba,
    badge_warning_text: Rgba,
    badge_critical_fill: Rgba,
    badge_critical_border: Rgba,
    badge_critical_text: Rgba,

    // InfoBar
    infobar_info: InfoBarColors,
    infobar_success: InfoBarColors,
    infobar_warning: InfoBarColors,
    infobar_error: InfoBarColors,

    // Slider
    slider_track: Rgba,
    slider_track_hover: Rgba,
    slider_fill: Rgba,
    slider_fill_hover: Rgba,
    slider_fill_pressed: Rgba,
    slider_thumb_fill: Rgba,
    slider_thumb_inner: Rgba,
    slider_thumb_inner_hover: Rgba,
    slider_thumb_inner_pressed: Rgba,
    slider_thumb_border: Rgba,
    slider_disabled_track: Rgba,
    slider_disabled_fill: Rgba,

    // Progress
    progress_track: Rgba,
    progress_border: Rgba,
    progress_fill: Rgba,

    // Toggle
    toggle_off_fill: Rgba,
    toggle_off_border: Rgba,
    toggle_off_knob: Rgba,
    toggle_on_fill: Rgba,
    toggle_on_knob: Rgba,

    // Checkbox
    checkbox_unchecked_fill: Rgba,
    checkbox_unchecked_border: Rgba,
    checkbox_checked_fill: Rgba,
    checkbox_checked_fg: Rgba,

    // Tab
    tab_text: Rgba,
    tab_selected_text: Rgba,
    tab_selected_fill: Rgba,
    tab_selected_indicator: Rgba,
    tab_hover_fill: Rgba,
    tab_pressed_fill: Rgba,
    tab_track_fill: Rgba,
    tab_track_border: Rgba,

    // Menu / Tooltip / Dialog
    menu_fill: Rgba,
    menu_border: Rgba,
    menu_separator: Rgba,
    menu_item_hover: Rgba,
    menu_item_pressed: Rgba,
    tooltip_fill: Rgba,
    tooltip_border: Rgba,
    tooltip_text: Rgba,
    dialog_fill: Rgba,
    dialog_border: Rgba,
    dialog_content: Rgba,
    dialog_footer: Rgba,
    dialog_separator: Rgba,

    // Control-specific tokens that differ in High Contrast
    system_critical: Rgba,
    system_critical_bg: Rgba,
    split_rest: Rgba,
    split_hover: Rgba,
    split_pressed: Rgba,
    split_dragging: Rgba,
    split_disabled: Rgba,
    split_grip: Rgba,

    // Grid, Drag-and-Drop, and Scrollbars (Proposal 01)
    grid_bg: Rgba,
    grid_border: Rgba,
    grid_header_bg: Rgba,
    grid_header_text: Rgba,
    grid_header_hover: Rgba,
    grid_header_pressed: Rgba,
    grid_line: Rgba,
    grid_row_bg: Rgba,
    grid_row_alt: Rgba,
    grid_row_hover: Rgba,
    grid_row_selected: Rgba,
    grid_cell_selected: Rgba,
    grid_cell_focus: Rgba,
    grid_sticky_shadow: Rgba,
    dnd_indicator: Rgba,
    dnd_target_fill: Rgba,
    dnd_ghost_border: Rgba,
    scroll_thumb: Rgba,
    scroll_thumb_hover: Rgba,
    scroll_thumb_pressed: Rgba,
    scroll_track: Rgba,

    // Data visualization (Proposal 02)
    viz_cat: [Rgba; 8],
    viz_seq: [Rgba; 5],
    viz_div: [Rgba; 5],
    viz_paper: Rgba,
    viz_gridline: Rgba,
    viz_axis: Rgba,
    viz_label: Rgba,
    viz_title: Rgba,
    viz_crosshair: Rgba,
    viz_positive: Rgba,
    viz_negative: Rgba,
    viz_brush_fill: Rgba,
    viz_brush_stroke: Rgba,

    // Geographic map chrome (Proposal 07)
    map_water: Rgba,
    map_land: Rgba,
    map_land_stroke: Rgba,
    map_separator: Rgba,
    map_label: Rgba,
    map_label_halo: Rgba,
    map_selection: Rgba,
    map_scalebar_bg: Rgba,
    map_scalebar_ink: Rgba,
}

impl Default for SceneTokens {
    fn default() -> Self {
        Self::default_light()
    }
}

impl SceneTokens {
    /// Default Light Fluent 2 tokens (matching `FluentTokens.default_light`).
    #[must_use]
    pub(crate) fn default_light() -> Self {
        Self::derive(false, DEFAULT_WINUI_ACCENT, false, None, None)
    }

    /// Default Dark Fluent 2 tokens (matching `FluentTokens.default_dark`).
    #[must_use]
    #[cfg(test)]
    pub(crate) fn default_dark() -> Self {
        Self::derive(true, DEFAULT_WINUI_ACCENT, false, None, None)
    }

    /// Derive a [`SceneTokens`] table from a live [`SystemFacts`] snapshot.
    #[must_use]
    pub(crate) fn from_system_facts(facts: &SystemFacts) -> Self {
        let font = if facts.ui_font.trim().is_empty() {
            None
        } else {
            Some(facts.ui_font.as_str())
        };
        Self::derive_with_palette(
            facts.dark,
            facts.accent,
            facts.reduced_motion,
            font,
            facts.high_contrast,
            facts.custom_palette,
        )
    }

    /// Derive a [`SceneTokens`] table from explicit appearance parameters using
    /// the default system palette.
    #[must_use]
    pub(crate) fn derive(
        dark: bool,
        accent: Rgba,
        reduced_motion: bool,
        font_family: Option<&str>,
        high_contrast: Option<ContrastPalette>,
    ) -> Self {
        Self::derive_with_palette(
            dark,
            accent,
            reduced_motion,
            font_family,
            high_contrast,
            None,
        )
    }

    /// Derive a [`SceneTokens`] table from explicit appearance parameters and
    /// an optional app-supplied [`CustomPalette`] (ignored when `high_contrast`
    /// is `Some`).
    #[must_use]
    pub(crate) fn derive_with_palette(
        dark: bool,
        accent: Rgba,
        reduced_motion: bool,
        font_family: Option<&str>,
        high_contrast: Option<ContrastPalette>,
        custom_palette: Option<CustomPalette>,
    ) -> Self {
        let ui_font = font_family
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(DEFAULT_UI_FONT);
        let is_segoe = ui_font == "Segoe UI Variable Text" || ui_font == "Segoe UI Variable";
        let small_font = if is_segoe {
            "Segoe UI Variable Small"
        } else {
            ui_font
        }
        .to_owned();
        let body_font = if is_segoe {
            "Segoe UI Variable Text"
        } else {
            ui_font
        }
        .to_owned();
        let display_font = if is_segoe {
            "Segoe UI Variable Display"
        } else {
            ui_font
        }
        .to_owned();

        if let Some(hc) = high_contrast {
            Self::derive_high_contrast(
                hc,
                accent,
                reduced_motion,
                ui_font.to_owned(),
                small_font,
                body_font,
                display_font,
            )
        } else {
            Self::derive_standard(
                dark,
                accent,
                reduced_motion,
                ui_font.to_owned(),
                small_font,
                body_font,
                display_font,
                custom_palette,
            )
        }
    }

    fn derive_high_contrast(
        hc: ContrastPalette,
        accent_input: Rgba,
        reduced_motion: bool,
        ui_font: String,
        small_font: String,
        body_font: String,
        display_font: String,
    ) -> Self {
        let dark = luminance(hc.window) < 0.2;
        let hc_info = InfoBarColors {
            fill: hc.window,
            border: hc.button_text,
            icon_bg: hc.highlight,
            icon_fg: hc.highlight_text,
            title: hc.window_text,
            message: hc.window_text,
        };
        let badge_sev_text = if contrast_ratio(hc.highlight_text, hc.window_text) >= 4.5 {
            hc.highlight_text
        } else {
            hc.window
        };
        let on_window = |color: Rgba| readable(color, hc.window_text, hc.window, 3.0);
        let toward = |color: Rgba, pct: u8| mix(hc.window, color, pct);

        Self {
            dark,
            high_contrast: true,
            reduced_motion,
            density: Density::Standard,
            accent_input: with_alpha(accent_input, 255),
            contrast_palette: Some(hc),
            custom_palette: None,
            ui_font,
            small_font,
            body_font,
            display_font,

            // Text
            text_primary: hc.window_text,
            text_secondary: hc.window_text,
            text_tertiary: hc.window_text,
            text_disabled: hc.gray_text,
            text_inverse: hc.window_text,
            text_accent: hc.hotlight,
            text_accent_secondary: hc.window_text,
            text_accent_tertiary: hc.highlight,
            text_on_accent: hc.highlight_text,
            text_on_accent_secondary: hc.highlight_text,
            text_on_accent_disabled: hc.gray_text,
            text_critical: hc.window_text,
            text_success: hc.window_text,
            text_warning: hc.window_text,

            // Control fills (standard button HC uses button / highlightText / highlightText / button)
            control_default: hc.button,
            control_secondary: hc.highlight_text,
            control_tertiary: hc.highlight_text,
            control_disabled: hc.button,
            control_input_active: hc.button,
            control_solid: hc.button,
            control_alt_secondary: hc.button,
            control_alt_tertiary: hc.button,
            control_alt_quaternary: hc.button,
            control_strong_default: hc.button,
            control_strong_disabled: hc.button,
            subtle_transparent: TRANSPARENT,
            subtle_secondary: hc.highlight,
            subtle_tertiary: hc.highlight,
            subtle_disabled: TRANSPARENT,

            // Accent & Critical buttons (accent HC uses highlight / buttonText / button / button)
            accent_default: hc.highlight,
            accent_secondary: hc.button_text,
            accent_tertiary: hc.button,
            accent_disabled: hc.button,
            accent_selected_text_bg: hc.highlight,
            critical_default: hc.highlight,
            critical_secondary: hc.button_text,
            critical_tertiary: hc.button,
            critical_disabled: hc.button,
            critical_text: hc.highlight_text,
            critical_text_secondary: hc.highlight_text,

            // Strokes
            stroke_control_default: hc.button_text,
            stroke_control_secondary: hc.button_text,
            stroke_control_bottom: hc.button_text,
            stroke_control_disabled: hc.gray_text,
            stroke_control_strong: hc.button_text,
            stroke_control_strong_disabled: hc.gray_text,
            stroke_on_accent_default: hc.highlight,
            stroke_on_accent_secondary: hc.highlight,
            stroke_card_default: hc.window_text,
            stroke_divider: hc.window_text,
            stroke_surface: hc.window_text,
            stroke_surface_flyout: hc.window_text,
            stroke_focus_outer: hc.window_text,
            stroke_focus_inner: hc.window,

            // Surfaces / Cards / Layers
            bg_solid: hc.window,
            bg_mica_fallback: hc.window,
            bg_acrylic_fallback: hc.window,
            card_default: hc.window,
            card_secondary: hc.window,
            card_elevated: hc.window,
            layer_default: hc.window,
            layer_alt: hc.window,
            smoke: with_alpha(hc.window, 0xCC),

            // Input fields
            field_rest_fill: hc.button,
            field_hover_fill: hc.button,
            field_focused_fill: hc.button,
            field_disabled_fill: hc.button,
            field_rest_border: hc.button_text,
            field_rest_bottom: hc.button_text,
            field_hover_border: hc.highlight,
            field_focused_border: hc.highlight,
            field_focused_bottom: hc.highlight,
            field_disabled_border: hc.gray_text,
            field_error_border: hc.highlight,
            field_selection: hc.highlight,
            field_caret: hc.button_text,
            field_placeholder: hc.window_text,

            // Badges
            badge_neutral_fill: hc.window_text,
            badge_neutral_border: hc.button_text,
            badge_neutral_text: badge_sev_text,
            badge_secondary_text: badge_sev_text,
            badge_accent_fill: hc.highlight,
            badge_accent_border: hc.highlight,
            badge_accent_text: hc.highlight_text,
            badge_success_fill: hc.window_text,
            badge_success_border: hc.button_text,
            badge_success_text: badge_sev_text,
            badge_warning_fill: hc.window_text,
            badge_warning_border: hc.button_text,
            badge_warning_text: badge_sev_text,
            badge_critical_fill: hc.window_text,
            badge_critical_border: hc.button_text,
            badge_critical_text: badge_sev_text,

            // InfoBar
            infobar_info: hc_info,
            infobar_success: hc_info,
            infobar_warning: hc_info,
            infobar_error: hc_info,

            // Slider
            slider_track: hc.button_text,
            slider_track_hover: hc.button_text,
            slider_fill: hc.highlight,
            slider_fill_hover: hc.highlight,
            slider_fill_pressed: hc.highlight,
            slider_thumb_fill: hc.button_text,
            slider_thumb_inner: hc.button_text,
            slider_thumb_inner_hover: hc.highlight,
            slider_thumb_inner_pressed: hc.hotlight,
            slider_thumb_border: hc.button_text,
            slider_disabled_track: hc.gray_text,
            slider_disabled_fill: hc.gray_text,

            // Progress
            progress_track: hc.window,
            progress_border: hc.window_text,
            progress_fill: hc.highlight,

            // Toggle
            toggle_off_fill: hc.button,
            toggle_off_border: hc.button_text,
            toggle_off_knob: hc.button_text,
            toggle_on_fill: hc.highlight,
            toggle_on_knob: hc.highlight_text,

            // Checkbox
            checkbox_unchecked_fill: hc.button,
            checkbox_unchecked_border: hc.button_text,
            checkbox_checked_fill: hc.highlight,
            checkbox_checked_fg: hc.highlight_text,

            // Tab
            tab_text: hc.button_text,
            tab_selected_text: hc.button_text,
            tab_selected_fill: hc.highlight,
            tab_selected_indicator: hc.highlight,
            tab_hover_fill: TRANSPARENT,
            tab_pressed_fill: TRANSPARENT,
            tab_track_fill: hc.button,
            tab_track_border: hc.button_text,

            // Menu / Tooltip / Dialog
            menu_fill: hc.window,
            menu_border: hc.window_text,
            menu_separator: hc.window_text,
            menu_item_hover: hc.highlight,
            menu_item_pressed: hc.highlight,
            tooltip_fill: hc.window,
            tooltip_border: hc.window_text,
            tooltip_text: hc.window_text,
            dialog_fill: hc.window,
            dialog_border: hc.window_text,
            dialog_content: hc.window,
            dialog_footer: hc.window,
            dialog_separator: hc.window_text,

            // Misc
            system_critical: hc.window_text,
            system_critical_bg: hc.window,
            split_rest: TRANSPARENT_WHITE,
            split_hover: hc.highlight_text,
            split_pressed: hc.highlight,
            split_dragging: hc.highlight,
            split_disabled: hc.window,
            split_grip: hc.button_text,

            // Grid, DnD, Scrollbars
            grid_bg: hc.window,
            grid_border: hc.gray_text,
            grid_header_bg: hc.window,
            grid_header_text: hc.window_text,
            grid_header_hover: hc.highlight,
            grid_header_pressed: hc.highlight,
            grid_line: hc.gray_text,
            grid_row_bg: hc.window,
            grid_row_alt: hc.window,
            grid_row_hover: hc.highlight,
            grid_row_selected: hc.highlight,
            grid_cell_selected: hc.highlight,
            grid_cell_focus: hc.highlight,
            grid_sticky_shadow: hc.gray_text,
            dnd_indicator: hc.highlight,
            dnd_target_fill: hc.highlight,
            dnd_ghost_border: hc.highlight,
            scroll_thumb: hc.button_text,
            scroll_thumb_hover: hc.highlight,
            scroll_thumb_pressed: hc.highlight,
            scroll_track: hc.window,

            // Data visualization (matching `FluentTokens.roc::data_viz_high_contrast`)
            viz_cat: [
                on_window(hc.highlight),
                on_window(hc.hotlight),
                on_window(hc.window_text),
                on_window(hc.gray_text),
                on_window(hc.button_text),
                on_window(hc.highlight_text),
                on_window(hc.highlight),
                on_window(hc.hotlight),
            ],
            viz_seq: [
                toward(hc.window_text, 20),
                toward(hc.window_text, 40),
                toward(hc.window_text, 60),
                toward(hc.window_text, 80),
                toward(hc.window_text, 100),
            ],
            viz_div: [
                on_window(hc.highlight),
                toward(hc.highlight, 50),
                toward(hc.window_text, 15),
                toward(hc.hotlight, 50),
                on_window(hc.hotlight),
            ],
            viz_paper: hc.window,
            viz_gridline: hc.gray_text,
            viz_axis: hc.window_text,
            viz_label: hc.window_text,
            viz_title: hc.window_text,
            viz_crosshair: hc.highlight,
            viz_positive: hc.highlight,
            viz_negative: hc.hotlight,
            viz_brush_fill: with_alpha(hc.highlight, 0x40),
            viz_brush_stroke: hc.highlight,

            // Geographic map chrome
            map_water: hc.window,
            map_land: hc.window,
            map_land_stroke: hc.window_text,
            map_separator: hc.window,
            map_label: hc.window_text,
            map_label_halo: hc.window,
            map_selection: hc.highlight,
            map_scalebar_bg: hc.window,
            map_scalebar_ink: hc.window_text,
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn derive_standard(
        dark: bool,
        accent: Rgba,
        reduced_motion: bool,
        ui_font: String,
        small_font: String,
        body_font: String,
        display_font: String,
        custom_palette: Option<CustomPalette>,
    ) -> Self {
        let custom = custom_palette.map(|cp| CustomPalette {
            window: with_alpha(cp.window, 255),
            surface: with_alpha(cp.surface, 255),
            text: with_alpha(cp.text, 255),
        });
        let window = match custom {
            Some(cp) => cp.window,
            None if dark => Rgba::rgb(0x20, 0x20, 0x20),
            None => Rgba::rgb(0xF3, 0xF3, 0xF3),
        };
        let card_default = match custom {
            Some(cp) => cp.surface,
            None if dark => rgba(0xFF, 0xFF, 0xFF, 0x0D),
            None => rgba(0xFF, 0xFF, 0xFF, 0xB3),
        };
        let card_secondary = match custom {
            Some(cp) => mix(cp.window, cp.surface, if dark { 55 } else { 45 }),
            None if dark => rgba(0xFF, 0xFF, 0xFF, 0x08),
            None => rgba(0xF6, 0xF6, 0xF6, 0x80),
        };
        let card_elevated = match custom {
            Some(cp) => mix(cp.surface, WHITE, if dark { 6 } else { 50 }),
            None if dark => rgba(0xFF, 0xFF, 0xFF, 0x12),
            None => WHITE,
        };

        let (text_primary, text_secondary, text_tertiary, text_disabled, text_inverse) =
            if let Some(cp) = custom {
                let on_surface = readable(cp.text, ink(cp.surface), cp.surface, 4.5);
                let base_text = readable(on_surface, ink(cp.window), cp.window, 4.5);
                (
                    base_text,
                    readable_alpha_text(
                        base_text,
                        if dark { 0xC5 } else { 0x9E },
                        cp.window,
                        cp.surface,
                        4.5,
                    ),
                    with_alpha(base_text, if dark { 0x87 } else { 0x72 }),
                    with_alpha(base_text, if dark { 0x5D } else { 0x5C }),
                    ink(base_text),
                )
            } else if dark {
                (
                    rgba(0xFF, 0xFF, 0xFF, 0xFF),
                    rgba(0xFF, 0xFF, 0xFF, 0xC5),
                    rgba(0xFF, 0xFF, 0xFF, 0x87),
                    rgba(0xFF, 0xFF, 0xFF, 0x5D),
                    rgba(0x00, 0x00, 0x00, 0xE4),
                )
            } else {
                (
                    rgba(0x00, 0x00, 0x00, 0xE4),
                    rgba(0x00, 0x00, 0x00, 0x9E),
                    rgba(0x00, 0x00, 0x00, 0x72),
                    rgba(0x00, 0x00, 0x00, 0x5C),
                    rgba(0xFF, 0xFF, 0xFF, 0xFF),
                )
            };
        let text_primary_opaque = blend_over(text_primary, window);

        let control_default = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x0F)
        } else {
            rgba(0xFF, 0xFF, 0xFF, 0xB3)
        };
        let control_secondary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x15)
        } else {
            rgba(0xF9, 0xF9, 0xF9, 0x80)
        };
        let control_tertiary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x08)
        } else {
            rgba(0xF9, 0xF9, 0xF9, 0x4D)
        };
        let control_input_active = match custom {
            Some(cp) if dark => with_alpha(cp.window, 0xCC),
            Some(_) => WHITE,
            None if dark => rgba(0x1E, 0x1E, 0x1E, 0xB3),
            None => rgba(0xFF, 0xFF, 0xFF, 0xFF),
        };
        let control_disabled = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x0B)
        } else {
            rgba(0xF9, 0xF9, 0xF9, 0x4D)
        };
        let control_strong_default = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x8B)
        } else {
            rgba(0x00, 0x00, 0x00, 0x72)
        };
        let control_strong_disabled = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x3F)
        } else {
            rgba(0x00, 0x00, 0x00, 0x51)
        };
        let control_solid = match custom {
            Some(cp) if dark => mix(cp.surface, WHITE, 16),
            Some(_) => WHITE,
            None if dark => Rgba::rgb(0x45, 0x45, 0x45),
            None => WHITE,
        };
        let control_alt_secondary = if dark {
            rgba(0x00, 0x00, 0x00, 0x19)
        } else {
            rgba(0x00, 0x00, 0x00, 0x06)
        };
        let control_alt_tertiary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x0B)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };
        let control_alt_quaternary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x12)
        } else {
            rgba(0x00, 0x00, 0x00, 0x18)
        };

        let subtle_secondary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x0F)
        } else {
            rgba(0x00, 0x00, 0x00, 0x09)
        };
        let subtle_tertiary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x0A)
        } else {
            rgba(0x00, 0x00, 0x00, 0x06)
        };

        let stroke_control_default = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x12)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };
        let stroke_control_secondary = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x18)
        } else {
            rgba(0x00, 0x00, 0x00, 0x29)
        };
        let stroke_on_accent_default = rgba(0xFF, 0xFF, 0xFF, 0x14);
        let stroke_on_accent_secondary = if dark {
            rgba(0x00, 0x00, 0x00, 0x23)
        } else {
            rgba(0x00, 0x00, 0x00, 0x66)
        };
        let stroke_control_strong = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x8B)
        } else {
            rgba(0x00, 0x00, 0x00, 0x72)
        };
        let stroke_control_strong_disabled = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x28)
        } else {
            rgba(0x00, 0x00, 0x00, 0x37)
        };
        let stroke_card_default = if dark {
            rgba(0x00, 0x00, 0x00, 0x19)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };
        let stroke_divider = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x15)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };
        let stroke_surface = rgba(0x75, 0x75, 0x75, 0x66);
        let stroke_surface_flyout = if dark {
            rgba(0x00, 0x00, 0x00, 0x33)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };
        let smoke = rgba(0x00, 0x00, 0x00, 0x4D);
        let layer_default = match custom {
            Some(cp) => mix(cp.window, cp.surface, if dark { 70 } else { 65 }),
            None if dark => rgba(0x3A, 0x3A, 0x3A, 0x4C),
            None => rgba(0xFF, 0xFF, 0xFF, 0x80),
        };
        let layer_alt = match custom {
            Some(cp) => cp.surface,
            None if dark => rgba(0xFF, 0xFF, 0xFF, 0x0D),
            None => WHITE,
        };
        let acrylic_fallback = match custom {
            Some(cp) if dark => mix(cp.surface, WHITE, 4),
            Some(cp) => cp.surface,
            None if dark => Rgba::rgb(0x2C, 0x2C, 0x2C),
            None => Rgba::rgb(0xF9, 0xF9, 0xF9),
        };
        let focus_outer = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0xFF)
        } else {
            rgba(0x00, 0x00, 0x00, 0xE4)
        };
        let focus_inner = if dark {
            rgba(0x00, 0x00, 0x00, 0xB3)
        } else {
            rgba(0xFF, 0xFF, 0xFF, 0xB3)
        };

        // WinUI 7-shade accent palette derivation (`FluentTokens.roc` lines 1486-1525).
        let accent_opaque = with_alpha(accent, 255);
        let pal = derive_accent_palette(accent_opaque);
        let is_default_accent = accent_opaque == DEFAULT_WINUI_ACCENT && custom.is_none();

        let accent_ref_bg = if let Some(cp) = custom {
            if dark {
                if luminance(cp.surface) >= luminance(cp.window) {
                    cp.surface
                } else {
                    cp.window
                }
            } else if luminance(cp.window) <= luminance(cp.surface) {
                cp.window
            } else {
                cp.surface
            }
        } else if dark {
            // Representative elevated/tinted dark card surface (covers #202020, #282828,
            // #323A33 Forest Dark, and #33323D Iris Dark) so accent controls and nav
            // selection pills always clear WCAG 1.4.11 (>= 3.0:1) on cards as well as ground.
            Rgba::rgb(0x38, 0x3A, 0x38)
        } else {
            window
        };

        let accent_default = if is_default_accent {
            if dark { pal.light2 } else { pal.dark1 }
        } else {
            readable(
                if dark { pal.light2 } else { pal.dark1 },
                text_primary_opaque,
                accent_ref_bg,
                3.0,
            )
        };
        let accent_secondary = with_alpha(accent_default, 0xE5);
        let accent_tertiary = with_alpha(accent_default, 0xCC);
        let accent_disabled = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x28)
        } else {
            rgba(0x00, 0x00, 0x00, 0x37)
        };
        let accent_selected_text_bg = pal.accent;

        let text_accent = if is_default_accent {
            if dark { pal.light3 } else { pal.dark2 }
        } else {
            readable(
                if dark { pal.light3 } else { pal.dark2 },
                text_primary_opaque,
                accent_ref_bg,
                4.5,
            )
        };
        let text_accent_secondary = if is_default_accent {
            if dark { pal.light3 } else { pal.dark3 }
        } else {
            readable(
                if dark { pal.light3 } else { pal.dark3 },
                text_primary_opaque,
                accent_ref_bg,
                4.5,
            )
        };
        let text_accent_tertiary = if is_default_accent {
            if dark { pal.light2 } else { pal.dark1 }
        } else {
            readable(
                if dark { pal.light2 } else { pal.dark1 },
                text_primary_opaque,
                accent_ref_bg,
                4.5,
            )
        };

        let text_on_accent = ink(accent_default);
        let text_on_accent_secondary = if text_on_accent == WHITE {
            rgba(0xFF, 0xFF, 0xFF, 0xB3)
        } else {
            rgba(0x00, 0x00, 0x00, 0x80)
        };
        let text_on_accent_disabled = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x87)
        } else {
            WHITE
        };

        // Semantic system colors (`FluentTokens.roc` lines 1528-1539).
        let system_critical = if dark {
            Rgba::rgb(0xFF, 0x99, 0xA4)
        } else {
            Rgba::rgb(0xC4, 0x2B, 0x1C)
        };
        let system_success = if dark {
            Rgba::rgb(0x6C, 0xCB, 0x5F)
        } else {
            Rgba::rgb(0x0F, 0x7B, 0x0F)
        };
        let system_caution = if dark {
            Rgba::rgb(0xFC, 0xE1, 0x00)
        } else {
            Rgba::rgb(0x9D, 0x5D, 0x00)
        };
        let system_attention = if is_default_accent {
            if dark { pal.light2 } else { pal.accent }
        } else {
            readable(
                if dark { pal.light2 } else { pal.accent },
                text_primary_opaque,
                accent_ref_bg,
                3.0,
            )
        };
        let system_critical_bg = if dark {
            Rgba::rgb(0x44, 0x27, 0x26)
        } else {
            Rgba::rgb(0xFD, 0xE7, 0xE9)
        };
        let system_success_bg = if dark {
            Rgba::rgb(0x39, 0x3D, 0x1B)
        } else {
            Rgba::rgb(0xDF, 0xF6, 0xDD)
        };
        let system_attention_bg = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x08)
        } else {
            rgba(0xF6, 0xF6, 0xF6, 0x80)
        };
        let system_caution_bg = if dark {
            Rgba::rgb(0x43, 0x35, 0x19)
        } else {
            Rgba::rgb(0xFF, 0xF4, 0xCE)
        };

        let crit_text_primary = ink(system_critical);
        let crit_text_secondary = if crit_text_primary == WHITE {
            rgba(0xFF, 0xFF, 0xFF, 0xB3)
        } else {
            rgba(0x00, 0x00, 0x00, 0x80)
        };

        let make_info = |fill: Rgba, icon_bg: Rgba| InfoBarColors {
            fill,
            border: stroke_card_default,
            icon_bg,
            icon_fg: text_inverse,
            title: text_primary,
            message: text_primary,
        };

        // Badges (soft light tints + muted dark fills, matching `b1729ff`).
        let badge_accent_fill = if dark {
            blend_over(with_alpha(accent_default, 0x38), window)
        } else {
            blend_over(
                with_alpha(accent_default, 0x24),
                custom.map_or(WHITE, |cp| cp.surface),
            )
        };
        let badge_accent_text = readable(text_accent, text_primary_opaque, badge_accent_fill, 4.5);
        let badge_neutral_fill = if dark {
            rgba(0xFF, 0xFF, 0xFF, 0x14)
        } else {
            rgba(0x00, 0x00, 0x00, 0x0F)
        };

        let grid_header_bg = if dark {
            custom.map_or(Rgba::rgb(0x2D, 0x2D, 0x2D), |cp| mix(cp.surface, WHITE, 4))
        } else {
            TRANSPARENT_WHITE
        };
        let (viz_cat, viz_seq, viz_div) = if dark {
            (
                [
                    Rgba::rgb(0xE6, 0x9F, 0x00),
                    Rgba::rgb(0x56, 0xB4, 0xE9),
                    Rgba::rgb(0x00, 0x9E, 0x73),
                    Rgba::rgb(0xF0, 0xE4, 0x42),
                    Rgba::rgb(0x26, 0x87, 0xBD),
                    Rgba::rgb(0xD5, 0x5E, 0x00),
                    Rgba::rgb(0xCC, 0x79, 0xA7),
                    Rgba::rgb(0x99, 0x99, 0x99),
                ],
                [
                    Rgba::rgb(0x1B, 0x3A, 0x57),
                    Rgba::rgb(0x24, 0x60, 0x9A),
                    Rgba::rgb(0x31, 0x82, 0xBD),
                    Rgba::rgb(0x6B, 0xAE, 0xD6),
                    Rgba::rgb(0xC6, 0xDB, 0xEF),
                ],
                [
                    Rgba::rgb(0xF4, 0xA5, 0x82),
                    Rgba::rgb(0xB6, 0x5A, 0x3E),
                    Rgba::rgb(0x4A, 0x4A, 0x4A),
                    Rgba::rgb(0x3F, 0x7F, 0xAF),
                    Rgba::rgb(0x92, 0xC5, 0xDE),
                ],
            )
        } else {
            (
                [
                    Rgba::rgb(0xB5, 0x7D, 0x00),
                    Rgba::rgb(0x43, 0x8E, 0xB8),
                    Rgba::rgb(0x00, 0x9A, 0x70),
                    Rgba::rgb(0x90, 0x88, 0x27),
                    Rgba::rgb(0x00, 0x72, 0xB2),
                    Rgba::rgb(0xD5, 0x5E, 0x00),
                    Rgba::rgb(0xBB, 0x6F, 0x99),
                    Rgba::rgb(0x86, 0x86, 0x86),
                ],
                [
                    Rgba::rgb(0xDE, 0xEB, 0xF7),
                    Rgba::rgb(0x9E, 0xCA, 0xE1),
                    Rgba::rgb(0x6B, 0xAE, 0xD6),
                    Rgba::rgb(0x31, 0x82, 0xBD),
                    Rgba::rgb(0x08, 0x51, 0x9C),
                ],
                [
                    Rgba::rgb(0xCA, 0x00, 0x20),
                    Rgba::rgb(0xF4, 0xA5, 0x82),
                    Rgba::rgb(0xD4, 0xD4, 0xD4),
                    Rgba::rgb(0x92, 0xC5, 0xDE),
                    Rgba::rgb(0x05, 0x71, 0xB0),
                ],
            )
        };

        Self {
            dark,
            high_contrast: false,
            reduced_motion,
            density: Density::Standard,
            accent_input: accent_opaque,
            contrast_palette: None,
            custom_palette: custom,
            ui_font,
            small_font,
            body_font,
            display_font,

            // Text
            text_primary,
            text_secondary,
            text_tertiary,
            text_disabled,
            text_inverse,
            text_accent,
            text_accent_secondary,
            text_accent_tertiary,
            text_on_accent,
            text_on_accent_secondary,
            text_on_accent_disabled,
            text_critical: system_critical,
            text_success: system_success,
            text_warning: system_caution,

            // Control fills
            control_default,
            control_secondary,
            control_tertiary,
            control_disabled,
            control_input_active,
            control_solid,
            control_alt_secondary,
            control_alt_tertiary,
            control_alt_quaternary,
            control_strong_default,
            control_strong_disabled,
            subtle_transparent: TRANSPARENT_WHITE,
            subtle_secondary,
            subtle_tertiary,
            subtle_disabled: TRANSPARENT_WHITE,

            // Accent & Critical buttons
            accent_default,
            accent_secondary,
            accent_tertiary,
            accent_disabled,
            accent_selected_text_bg,
            critical_default: system_critical,
            critical_secondary: with_alpha(system_critical, 0xE5),
            critical_tertiary: with_alpha(system_critical, 0xCC),
            critical_disabled: accent_disabled,
            critical_text: crit_text_primary,
            critical_text_secondary: crit_text_secondary,

            // Strokes
            stroke_control_default,
            stroke_control_secondary,
            stroke_control_bottom: stroke_control_secondary,
            stroke_control_disabled: stroke_control_default,
            stroke_control_strong,
            stroke_control_strong_disabled,
            stroke_on_accent_default,
            stroke_on_accent_secondary,
            stroke_card_default,
            stroke_divider,
            stroke_surface,
            stroke_surface_flyout,
            stroke_focus_outer: focus_outer,
            stroke_focus_inner: focus_inner,

            // Surfaces / Cards / Layers
            bg_solid: window,
            bg_mica_fallback: window,
            bg_acrylic_fallback: acrylic_fallback,
            card_default,
            card_secondary,
            card_elevated,
            layer_default,
            layer_alt,
            smoke,

            // Input fields
            field_rest_fill: control_default,
            field_hover_fill: control_secondary,
            field_focused_fill: control_input_active,
            field_disabled_fill: control_disabled,
            field_rest_border: stroke_control_default,
            field_rest_bottom: stroke_control_strong,
            field_hover_border: stroke_control_default,
            field_focused_border: stroke_control_default,
            field_focused_bottom: accent_default,
            field_disabled_border: stroke_control_default,
            field_error_border: system_critical,
            field_selection: accent_selected_text_bg,
            field_caret: text_primary,
            field_placeholder: text_secondary,

            // Badges
            badge_neutral_fill,
            badge_neutral_border: TRANSPARENT,
            badge_neutral_text: text_primary,
            badge_secondary_text: text_secondary,
            badge_accent_fill,
            badge_accent_border: TRANSPARENT,
            badge_accent_text,
            badge_success_fill: system_success_bg,
            badge_success_border: TRANSPARENT,
            badge_success_text: system_success,
            badge_warning_fill: system_caution_bg,
            badge_warning_border: TRANSPARENT,
            badge_warning_text: system_caution,
            badge_critical_fill: system_critical_bg,
            badge_critical_border: TRANSPARENT,
            badge_critical_text: system_critical,

            // InfoBar
            infobar_info: make_info(system_attention_bg, system_attention),
            infobar_success: make_info(system_success_bg, system_success),
            infobar_warning: make_info(system_caution_bg, system_caution),
            infobar_error: make_info(system_critical_bg, system_critical),

            // Slider
            slider_track: control_strong_default,
            slider_track_hover: control_strong_default,
            slider_fill: accent_default,
            slider_fill_hover: accent_secondary,
            slider_fill_pressed: accent_tertiary,
            slider_thumb_fill: control_solid,
            slider_thumb_inner: accent_default,
            slider_thumb_inner_hover: accent_secondary,
            slider_thumb_inner_pressed: accent_tertiary,
            slider_thumb_border: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0x1F)
            } else {
                stroke_control_secondary
            },
            slider_disabled_track: control_strong_disabled,
            slider_disabled_fill: accent_disabled,

            // Progress
            progress_track: stroke_control_strong,
            progress_border: TRANSPARENT,
            progress_fill: accent_default,

            // Toggle
            toggle_off_fill: control_alt_secondary,
            toggle_off_border: stroke_control_strong,
            toggle_off_knob: text_secondary,
            toggle_on_fill: accent_default,
            toggle_on_knob: text_on_accent,

            // Checkbox
            checkbox_unchecked_fill: control_alt_secondary,
            checkbox_unchecked_border: stroke_control_strong,
            checkbox_checked_fill: accent_default,
            checkbox_checked_fg: text_on_accent,

            // Tab
            tab_text: text_secondary,
            tab_selected_text: text_primary,
            tab_selected_fill: control_default,
            tab_selected_indicator: accent_default,
            tab_hover_fill: subtle_secondary,
            tab_pressed_fill: subtle_tertiary,
            tab_track_fill: control_alt_secondary,
            tab_track_border: stroke_control_default,

            // Menu / Tooltip / Dialog
            menu_fill: acrylic_fallback,
            menu_border: stroke_surface_flyout,
            menu_separator: stroke_divider,
            menu_item_hover: subtle_secondary,
            menu_item_pressed: subtle_tertiary,
            tooltip_fill: acrylic_fallback,
            tooltip_border: stroke_surface_flyout,
            tooltip_text: text_primary,
            dialog_fill: window,
            dialog_border: stroke_surface,
            dialog_content: layer_alt,
            dialog_footer: window,
            dialog_separator: stroke_card_default,

            // Misc
            system_critical,
            system_critical_bg,
            split_rest: TRANSPARENT_WHITE,
            split_hover: control_alt_tertiary,
            split_pressed: control_alt_tertiary,
            split_dragging: control_alt_quaternary,
            split_disabled: TRANSPARENT_WHITE,
            split_grip: control_strong_default,

            // Grid, DnD, Scrollbars
            grid_bg: card_default,
            grid_border: stroke_divider,
            grid_header_bg,
            grid_header_text: text_secondary,
            grid_header_hover: subtle_secondary,
            grid_header_pressed: subtle_tertiary,
            grid_line: stroke_divider,
            grid_row_bg: TRANSPARENT_WHITE,
            grid_row_alt: subtle_tertiary,
            grid_row_hover: subtle_secondary,
            grid_row_selected: subtle_secondary,
            grid_cell_selected: with_alpha(accent_default, if dark { 0x2E } else { 0x1F }),
            grid_cell_focus: focus_outer,
            grid_sticky_shadow: if dark {
                rgba(0x00, 0x00, 0x00, 0x40)
            } else {
                rgba(0x00, 0x00, 0x00, 0x18)
            },
            dnd_indicator: accent_default,
            dnd_target_fill: with_alpha(accent_default, if dark { 0x29 } else { 0x1A }),
            dnd_ghost_border: stroke_surface_flyout,
            scroll_thumb: control_strong_default,
            scroll_thumb_hover: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0xB3)
            } else {
                rgba(0x00, 0x00, 0x00, 0x99)
            },
            scroll_thumb_pressed: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0xD9)
            } else {
                rgba(0x00, 0x00, 0x00, 0xBD)
            },
            scroll_track: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0x0D)
            } else {
                rgba(0x00, 0x00, 0x00, 0x0A)
            },

            // Data visualization
            viz_cat,
            viz_seq,
            viz_div,
            viz_paper: TRANSPARENT_WHITE,
            viz_gridline: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0x14)
            } else {
                rgba(0x00, 0x00, 0x00, 0x14)
            },
            viz_axis: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0x38)
            } else {
                rgba(0x00, 0x00, 0x00, 0x38)
            },
            viz_label: text_secondary,
            viz_title: text_primary,
            viz_crosshair: if dark {
                rgba(0xFF, 0xFF, 0xFF, 0x59)
            } else {
                rgba(0x00, 0x00, 0x00, 0x4D)
            },
            viz_positive: system_success,
            viz_negative: system_critical,
            viz_brush_fill: with_alpha(accent_default, if dark { 0x38 } else { 0x2E }),
            viz_brush_stroke: accent_default,

            // Geographic map chrome
            map_water: if dark {
                Rgba::rgb(0x14, 0x19, 0x23)
            } else {
                Rgba::rgb(0xF4, 0xF7, 0xFB)
            },
            map_land: if dark {
                Rgba::rgb(0x23, 0x2A, 0x38)
            } else {
                Rgba::rgb(0xE8, 0xED, 0xF5)
            },
            map_land_stroke: if dark {
                Rgba::rgb(0x46, 0x53, 0x68)
            } else {
                Rgba::rgb(0xB4, 0xC0, 0xD2)
            },
            map_separator: if dark {
                rgba(0x18, 0x1A, 0x1F, 0xB3)
            } else {
                rgba(0xF8, 0xF9, 0xFB, 0xB3)
            },
            map_label: if dark {
                Rgba::rgb(0xE2, 0xE8, 0xF0)
            } else {
                Rgba::rgb(0x1E, 0x29, 0x3B)
            },
            map_label_halo: if dark {
                rgba(0x18, 0x1A, 0x1F, 0xE6)
            } else {
                rgba(0xF8, 0xF9, 0xFB, 0xE6)
            },
            map_selection: accent_default,
            map_scalebar_bg: if dark {
                rgba(0x1E, 0x24, 0x30, 0xCC)
            } else {
                rgba(0xFF, 0xFF, 0xFF, 0xCC)
            },
            map_scalebar_ink: if dark {
                Rgba::rgb(0xE2, 0xE8, 0xF0)
            } else {
                Rgba::rgb(0x1E, 0x29, 0x3B)
            },
        }
    }

    /// Resolve a semantic `@token` (or bare `token` name), optionally suffixed
    /// with `*<alpha>` (`0.0..=1.0`), to its [`Rgba`] color.
    #[must_use]
    pub(crate) fn resolve_rgba(&self, token: &str) -> Option<Rgba> {
        let name = token.trim();
        let raw_key = name.strip_prefix('@').unwrap_or(name);
        let (key, alpha_mul) = if let Some((base, alpha_str)) = raw_key.rsplit_once('*') {
            let alpha = alpha_str.trim().parse::<f32>().ok()?;
            if !alpha.is_finite() || !(0.0..=1.0).contains(&alpha) {
                return None;
            }
            (base.trim(), Some(alpha))
        } else {
            (raw_key, None)
        };
        let color = match key {
            // Text
            "text.primary" => self.text_primary,
            "text.secondary" => self.text_secondary,
            "text.tertiary" => self.text_tertiary,
            "text.disabled" => self.text_disabled,
            "text.inverse" => self.text_inverse,
            "text.accent" => self.text_accent,
            "text.accent.secondary" => self.text_accent_secondary,
            "text.accent.tertiary" => self.text_accent_tertiary,
            "text.on-accent" => self.text_on_accent,
            "text.on-accent.secondary" => self.text_on_accent_secondary,
            "text.on-accent.disabled" => self.text_on_accent_disabled,
            "text.critical" => self.text_critical,
            "text.success" => self.text_success,
            "text.warning" => self.text_warning,

            // Control fills
            "control.default" => self.control_default,
            "control.secondary" => self.control_secondary,
            "control.tertiary" => self.control_tertiary,
            "control.disabled" => self.control_disabled,
            "control.input-active" => self.control_input_active,
            "control.solid" => self.control_solid,
            "control.alt.secondary" => self.control_alt_secondary,
            "control.alt.tertiary" => self.control_alt_tertiary,
            "control.alt.quarternary" | "control.alt.quaternary" => self.control_alt_quaternary,
            "control.strong.default" => self.control_strong_default,
            "control.strong.disabled" => self.control_strong_disabled,
            "subtle.transparent" => self.subtle_transparent,
            "subtle.secondary" => self.subtle_secondary,
            "subtle.tertiary" => self.subtle_tertiary,
            "subtle.disabled" => self.subtle_disabled,

            // Accent & Critical buttons
            "accent.default" => self.accent_default,
            "accent.secondary" => self.accent_secondary,
            "accent.tertiary" => self.accent_tertiary,
            "accent.disabled" => self.accent_disabled,
            "accent.selected-text-bg" => self.accent_selected_text_bg,
            "critical.default" => self.critical_default,
            "critical.secondary" => self.critical_secondary,
            "critical.tertiary" => self.critical_tertiary,
            "critical.disabled" => self.critical_disabled,
            "critical.text" => self.critical_text,
            "critical.text.secondary" => self.critical_text_secondary,

            // Strokes
            "stroke.control.default" => self.stroke_control_default,
            "stroke.control.secondary" => self.stroke_control_secondary,
            "stroke.control.bottom" => self.stroke_control_bottom,
            "stroke.control.disabled" => self.stroke_control_disabled,
            "stroke.control.strong" => self.stroke_control_strong,
            "stroke.control.strong.disabled" => self.stroke_control_strong_disabled,
            "stroke.control.on-accent.default" => self.stroke_on_accent_default,
            "stroke.control.on-accent.secondary" => self.stroke_on_accent_secondary,
            "stroke.card.default" => self.stroke_card_default,
            "stroke.divider" => self.stroke_divider,
            "stroke.surface" => self.stroke_surface,
            "stroke.surface.flyout" => self.stroke_surface_flyout,
            "stroke.focus.outer" => self.stroke_focus_outer,
            "stroke.focus.inner" => self.stroke_focus_inner,

            // Surfaces / Cards / Layers
            "bg.solid" => self.bg_solid,
            "bg.mica-fallback" => self.bg_mica_fallback,
            "bg.acrylic-fallback" => self.bg_acrylic_fallback,
            "card.default" => self.card_default,
            "card.secondary" => self.card_secondary,
            "card.elevated" => self.card_elevated,
            "layer.default" => self.layer_default,
            "layer.alt" => self.layer_alt,
            "smoke" => self.smoke,

            // Input fields
            "field.rest.fill" => self.field_rest_fill,
            "field.hover.fill" => self.field_hover_fill,
            "field.focused.fill" => self.field_focused_fill,
            "field.disabled.fill" => self.field_disabled_fill,
            "field.rest.border" => self.field_rest_border,
            "field.rest.bottom" => self.field_rest_bottom,
            "field.hover.border" => self.field_hover_border,
            "field.focused.border" => self.field_focused_border,
            "field.focused.bottom" => self.field_focused_bottom,
            "field.disabled.border" => self.field_disabled_border,
            "field.error.border" => self.field_error_border,
            "field.selection" => self.field_selection,
            "field.caret" => self.field_caret,
            "field.placeholder" => self.field_placeholder,

            // Badges
            "badge.neutral.fill" | "badge.primary.fill" | "badge.secondary.fill" => {
                self.badge_neutral_fill
            }
            "badge.neutral.border" | "badge.primary.border" | "badge.secondary.border" => {
                self.badge_neutral_border
            }
            "badge.neutral.text" | "badge.primary.text" => self.badge_neutral_text,
            "badge.secondary.text" => self.badge_secondary_text,
            "badge.accent.fill" => self.badge_accent_fill,
            "badge.accent.border" => self.badge_accent_border,
            "badge.accent.text" => self.badge_accent_text,
            "badge.success.fill" | "badge.positive.fill" => self.badge_success_fill,
            "badge.success.border" | "badge.positive.border" => self.badge_success_border,
            "badge.success.text" | "badge.positive.text" => self.badge_success_text,
            "badge.warning.fill" => self.badge_warning_fill,
            "badge.warning.border" => self.badge_warning_border,
            "badge.warning.text" => self.badge_warning_text,
            "badge.critical.fill" => self.badge_critical_fill,
            "badge.critical.border" => self.badge_critical_border,
            "badge.critical.text" => self.badge_critical_text,

            // InfoBar
            "infobar.info.fill" => self.infobar_info.fill,
            "infobar.info.border" => self.infobar_info.border,
            "infobar.info.icon-bg" => self.infobar_info.icon_bg,
            "infobar.info.icon-fg" => self.infobar_info.icon_fg,
            "infobar.info.title" => self.infobar_info.title,
            "infobar.info.message" => self.infobar_info.message,
            "infobar.success.fill" => self.infobar_success.fill,
            "infobar.success.border" => self.infobar_success.border,
            "infobar.success.icon-bg" => self.infobar_success.icon_bg,
            "infobar.success.icon-fg" => self.infobar_success.icon_fg,
            "infobar.success.title" => self.infobar_success.title,
            "infobar.success.message" => self.infobar_success.message,
            "infobar.warning.fill" => self.infobar_warning.fill,
            "infobar.warning.border" => self.infobar_warning.border,
            "infobar.warning.icon-bg" => self.infobar_warning.icon_bg,
            "infobar.warning.icon-fg" => self.infobar_warning.icon_fg,
            "infobar.warning.title" => self.infobar_warning.title,
            "infobar.warning.message" => self.infobar_warning.message,
            "infobar.error.fill" => self.infobar_error.fill,
            "infobar.error.border" => self.infobar_error.border,
            "infobar.error.icon-bg" => self.infobar_error.icon_bg,
            "infobar.error.icon-fg" => self.infobar_error.icon_fg,
            "infobar.error.title" => self.infobar_error.title,
            "infobar.error.message" => self.infobar_error.message,

            // Slider
            "slider.track" => self.slider_track,
            "slider.track.hover" => self.slider_track_hover,
            "slider.fill" => self.slider_fill,
            "slider.fill.hover" => self.slider_fill_hover,
            "slider.fill.pressed" => self.slider_fill_pressed,
            "slider.thumb.fill" => self.slider_thumb_fill,
            "slider.thumb.inner" => self.slider_thumb_inner,
            "slider.thumb.inner.hover" => self.slider_thumb_inner_hover,
            "slider.thumb.inner.pressed" => self.slider_thumb_inner_pressed,
            "slider.thumb.border" => self.slider_thumb_border,
            "slider.disabled.track" => self.slider_disabled_track,
            "slider.disabled.fill" => self.slider_disabled_fill,

            // Progress
            "progress.track" => self.progress_track,
            "progress.border" => self.progress_border,
            "progress.fill" => self.progress_fill,

            // Toggle
            "toggle.off.fill" => self.toggle_off_fill,
            "toggle.off.border" => self.toggle_off_border,
            "toggle.off.knob" => self.toggle_off_knob,
            "toggle.on.fill" => self.toggle_on_fill,
            "toggle.on.knob" => self.toggle_on_knob,

            // Checkbox
            "checkbox.unchecked.fill" => self.checkbox_unchecked_fill,
            "checkbox.unchecked.border" => self.checkbox_unchecked_border,
            "checkbox.checked.fill" => self.checkbox_checked_fill,
            "checkbox.checked.fg" => self.checkbox_checked_fg,

            // Tab
            "tab.text" => self.tab_text,
            "tab.selected.text" => self.tab_selected_text,
            "tab.selected.fill" => self.tab_selected_fill,
            "tab.selected.indicator" => self.tab_selected_indicator,
            "tab.hover.fill" => self.tab_hover_fill,
            "tab.pressed.fill" => self.tab_pressed_fill,
            "tab.track.fill" => self.tab_track_fill,
            "tab.track.border" => self.tab_track_border,

            // Menu / Tooltip / Dialog
            "menu.fill" => self.menu_fill,
            "menu.border" => self.menu_border,
            "menu.separator" => self.menu_separator,
            "menu.item.hover" => self.menu_item_hover,
            "menu.item.pressed" => self.menu_item_pressed,
            "tooltip.fill" => self.tooltip_fill,
            "tooltip.border" => self.tooltip_border,
            "tooltip.text" => self.tooltip_text,
            "dialog.fill" => self.dialog_fill,
            "dialog.border" => self.dialog_border,
            "dialog.content" => self.dialog_content,
            "dialog.footer" => self.dialog_footer,
            "dialog.separator" => self.dialog_separator,

            // Grid, Drag-and-Drop, and Scrollbars
            "grid.bg" => self.grid_bg,
            "grid.border" => self.grid_border,
            "grid.header.bg" => self.grid_header_bg,
            "grid.header.text" => self.grid_header_text,
            "grid.header.hover" => self.grid_header_hover,
            "grid.header.pressed" => self.grid_header_pressed,
            "grid.line" => self.grid_line,
            "grid.row.bg" => self.grid_row_bg,
            "grid.row.alt" => self.grid_row_alt,
            "grid.row.hover" => self.grid_row_hover,
            "grid.row.selected" => self.grid_row_selected,
            "grid.cell.selected" => self.grid_cell_selected,
            "grid.cell.focus" => self.grid_cell_focus,
            "grid.sticky.shadow" => self.grid_sticky_shadow,
            "dnd.indicator" => self.dnd_indicator,
            "dnd.target.fill" => self.dnd_target_fill,
            "dnd.ghost.border" => self.dnd_ghost_border,
            "scroll.thumb" => self.scroll_thumb,
            "scroll.thumb.hover" => self.scroll_thumb_hover,
            "scroll.thumb.pressed" => self.scroll_thumb_pressed,
            "scroll.track" => self.scroll_track,

            // Data visualization
            "viz.1" => self.viz_cat[0],
            "viz.2" => self.viz_cat[1],
            "viz.3" => self.viz_cat[2],
            "viz.4" => self.viz_cat[3],
            "viz.5" => self.viz_cat[4],
            "viz.6" => self.viz_cat[5],
            "viz.7" => self.viz_cat[6],
            "viz.8" => self.viz_cat[7],
            "viz.seq.1" => self.viz_seq[0],
            "viz.seq.2" => self.viz_seq[1],
            "viz.seq.3" => self.viz_seq[2],
            "viz.seq.4" => self.viz_seq[3],
            "viz.seq.5" => self.viz_seq[4],
            "viz.div.1" => self.viz_div[0],
            "viz.div.2" => self.viz_div[1],
            "viz.div.3" => self.viz_div[2],
            "viz.div.4" => self.viz_div[3],
            "viz.div.5" => self.viz_div[4],
            "viz.paper" => self.viz_paper,
            "viz.gridline" => self.viz_gridline,
            "viz.axis" => self.viz_axis,
            "viz.label" => self.viz_label,
            "viz.title" => self.viz_title,
            "viz.crosshair" => self.viz_crosshair,
            "viz.positive" => self.viz_positive,
            "viz.negative" => self.viz_negative,
            "viz.brush.fill" => self.viz_brush_fill,
            "viz.brush.stroke" => self.viz_brush_stroke,

            // Geographic map chrome
            "map.water" => self.map_water,
            "map.land" => self.map_land,
            "map.land.stroke" => self.map_land_stroke,
            "map.separator" => self.map_separator,
            "map.label" => self.map_label,
            "map.label.halo" => self.map_label_halo,
            "map.selection" => self.map_selection,
            "map.scalebar.bg" => self.map_scalebar_bg,
            "map.scalebar.ink" => self.map_scalebar_ink,

            _ => return None,
        };
        let color = match alpha_mul {
            Some(alpha) => with_alpha(
                color,
                (f32::from(color.a) * alpha).round().clamp(0.0, 255.0) as u8,
            ),
            None => color,
        };
        Some(color)
    }

    /// Resolve a semantic `@token` (or bare `token` name) to uppercase `#RRGGBBAA`.
    #[must_use]
    pub(crate) fn resolve_color(&self, token: &str) -> Option<String> {
        self.resolve_rgba(token).map(Rgba::format_hex)
    }

    /// Resolve a color attribute value containing a single `@token[*alpha]`, a
    /// `;`-separated token/color list, or `linear(...)`/`radial(...)` gradient
    /// stop `@token[*alpha]` references.
    #[must_use]
    pub(crate) fn resolve_color_attr(&self, value: &str) -> String {
        let mut out = String::with_capacity(value.len());
        for (idx, part) in value.split(';').enumerate() {
            if idx > 0 {
                out.push(';');
            }
            let trimmed = part.trim();
            if trimmed.starts_with('@') {
                if let Some(hex) = self.resolve_color(trimmed) {
                    out.push_str(&hex);
                }
            } else if let Some(resolved_grad) = self.resolve_gradient_tokens(trimmed) {
                out.push_str(&resolved_grad);
            } else {
                out.push_str(trimmed);
            }
        }
        out
    }

    fn resolve_gradient_tokens(&self, value: &str) -> Option<String> {
        let (name, rest) = value.split_once('(')?;
        let body = rest.strip_suffix(')')?;
        let name_trimmed = name.trim();
        let skip = match name_trimmed {
            "linear" => 1,
            "radial" => 3,
            _ => return None,
        };
        let mut out = String::with_capacity(value.len() + 16);
        out.push_str(name_trimmed);
        out.push('(');
        for (idx, part) in body.split(',').enumerate() {
            if idx > 0 {
                out.push(',');
            }
            let trimmed = part.trim();
            if idx >= skip
                && let Some((color_part, offset_part)) = trimmed.rsplit_once('@')
                && color_part.trim().starts_with('@')
            {
                if let Some(hex) = self.resolve_color(color_part.trim()) {
                    out.push_str(&hex);
                }
                out.push('@');
                out.push_str(offset_part.trim());
            } else {
                out.push_str(trimmed);
            }
        }
        out.push(')');
        Some(out)
    }

    /// Resolve a `text-tone` shortcut (`"primary"`, `"secondary"`, `"tertiary"`,
    /// `"disabled"`, `"accent"`, `"critical"`, `"success"`, `"warning"`, `"on-accent"`)
    /// to uppercase `#RRGGBBAA`.
    #[must_use]
    pub(crate) fn resolve_text_tone(&self, tone: &str) -> Option<String> {
        let color = match tone.trim() {
            "primary" => self.text_primary,
            "secondary" => self.text_secondary,
            "tertiary" => self.text_tertiary,
            "disabled" => self.text_disabled,
            "accent" => self.text_accent,
            "critical" => self.text_critical,
            "success" | "positive" => self.text_success,
            "warning" | "caution" => self.text_warning,
            "on-accent" => self.text_on_accent,
            _ => return None,
        };
        Some(color.format_hex())
    }

    /// Resolve a `text-style` shortcut using this token table's active density
    /// and UI font family.
    #[must_use]
    pub(crate) fn resolve_text_style(&self, style: &str) -> Option<TextStylePreset<'_>> {
        self.resolve_text_style_for(self.density, style)
    }

    /// Resolve a `text-style` shortcut (`"caption"`, `"body"`, `"body-strong"`,
    /// `"subtitle"`, `"title"`, `"heading"`, `"monospace"`, `"badge"`, plus ramp
    /// entries `"body-large"`, `"body-large-strong"`, `"title-large"`, `"display"`)
    /// for an explicit [`Density`] and this token table's active UI font family.
    #[must_use]
    pub(crate) fn resolve_text_style_for(
        &self,
        density: Density,
        style: &str,
    ) -> Option<TextStylePreset<'_>> {
        let m = metrics_for(density);
        let preset = match style.trim() {
            "badge" => TextStylePreset {
                font_family: &self.small_font,
                font_size: 11.0,
                font_weight: 400,
                line_height: None,
            },
            "caption" => TextStylePreset {
                font_family: &self.small_font,
                font_size: m.text_caption_size,
                font_weight: 400,
                line_height: Some(m.text_caption_lh),
            },
            "body" => TextStylePreset {
                font_family: &self.body_font,
                font_size: m.text_body_size,
                font_weight: 400,
                line_height: Some(m.text_body_lh),
            },
            "body-strong" => TextStylePreset {
                font_family: &self.body_font,
                font_size: m.text_body_size,
                font_weight: 600,
                line_height: Some(m.text_body_lh),
            },
            "body-large" => TextStylePreset {
                font_family: &self.body_font,
                font_size: 18.0,
                font_weight: 400,
                line_height: Some(24.0),
            },
            "heading" | "body-large-strong" => TextStylePreset {
                font_family: &self.body_font,
                font_size: 18.0,
                font_weight: 600,
                line_height: Some(24.0),
            },
            "subtitle" => TextStylePreset {
                font_family: &self.display_font,
                font_size: 20.0,
                font_weight: 600,
                line_height: Some(28.0),
            },
            "title" => TextStylePreset {
                font_family: &self.display_font,
                font_size: 28.0,
                font_weight: 600,
                line_height: Some(36.0),
            },
            "title-large" => TextStylePreset {
                font_family: &self.display_font,
                font_size: 40.0,
                font_weight: 600,
                line_height: Some(52.0),
            },
            "display" => TextStylePreset {
                font_family: &self.display_font,
                font_size: 68.0,
                font_weight: 600,
                line_height: Some(92.0),
            },
            "monospace" => TextStylePreset {
                font_family: "Consolas",
                font_size: m.text_body_size,
                font_weight: 400,
                line_height: Some(m.text_body_lh),
            },
            _ => return None,
        };
        Some(preset)
    }

    /// Derive a [`ChoicePalette`] for `combo-box` or `list-box` matching
    /// `FluentTokens.roc::choice_list` 1:1.
    #[must_use]
    pub(crate) fn choice_palette(&self, kind: ChoiceKind) -> ChoicePalette {
        if let Some(hc) = self.contrast_palette {
            let (fill, hover_fill, pressed_fill, disabled_fill, border, bottom_border) = match kind
            {
                ChoiceKind::ListBox => (
                    hc.window,
                    hc.highlight,
                    hc.highlight,
                    hc.button,
                    hc.button_text,
                    hc.button_text,
                ),
                ChoiceKind::ComboBox => (
                    hc.button,
                    hc.window,
                    hc.button,
                    hc.button,
                    hc.button_text,
                    hc.button_text,
                ),
            };
            return ChoicePalette {
                fill: fill.format_hex(),
                hover_fill: hover_fill.format_hex(),
                pressed_fill: pressed_fill.format_hex(),
                disabled_fill: disabled_fill.format_hex(),
                border: border.format_hex(),
                bottom_border: bottom_border.format_hex(),
                focus_border: hc.highlight.format_hex(),
                text: hc.button_text.format_hex(),
                chevron: hc.button_text.format_hex(),
                disabled_text: hc.gray_text.format_hex(),
                label_text: hc.window_text.format_hex(),
                selected_fill: hc.highlight.format_hex(),
                selected_text: hc.highlight_text.format_hex(),
                item_hover_fill: hc.highlight.format_hex(),
                accent_pill: hc.highlight_text.format_hex(),
                popup_fill: hc.button.format_hex(),
                popup_border: hc.button_text.format_hex(),
                font_family: self.body_font.clone(),
                font_size: "14".to_owned(),
                high_contrast: true,
            };
        }

        let (fill, hover_fill, pressed_fill) = match kind {
            ChoiceKind::ListBox => (
                self.card_default,
                self.subtle_secondary,
                self.subtle_tertiary,
            ),
            ChoiceKind::ComboBox => (
                self.control_default,
                self.control_secondary,
                self.control_tertiary,
            ),
        };
        ChoicePalette {
            fill: fill.format_hex(),
            hover_fill: hover_fill.format_hex(),
            pressed_fill: pressed_fill.format_hex(),
            disabled_fill: self.control_disabled.format_hex(),
            border: self.stroke_control_default.format_hex(),
            bottom_border: self.stroke_control_default.format_hex(),
            focus_border: self.stroke_focus_outer.format_hex(),
            text: self.text_primary.format_hex(),
            chevron: self.text_secondary.format_hex(),
            disabled_text: self.text_disabled.format_hex(),
            label_text: self.text_primary.format_hex(),
            selected_fill: self.subtle_secondary.format_hex(),
            selected_text: self.text_primary.format_hex(),
            item_hover_fill: self.subtle_secondary.format_hex(),
            accent_pill: self.accent_default.format_hex(),
            popup_fill: self.bg_acrylic_fallback.format_hex(),
            popup_border: self.stroke_surface_flyout.format_hex(),
            font_family: self.body_font.clone(),
            font_size: "14".to_owned(),
            high_contrast: false,
        }
    }

    /// Derive a [`ListViewPalette`] matching `FluentTokens.roc::list_view` 1:1.
    #[must_use]
    pub(crate) fn list_view_palette(&self) -> ListViewPalette {
        if let Some(hc) = self.contrast_palette {
            return ListViewPalette {
                bg: hc.window.format_hex(),
                border: hc.gray_text.format_hex(),
                header_bg: hc.window.format_hex(),
                header_text: hc.window_text.format_hex(),
                header_sortable_bg: hc.button.format_hex(),
                header_sortable_text: hc.button_text.format_hex(),
                header_hover: hc.highlight.format_hex(),
                header_pressed: hc.highlight.format_hex(),
                header_hover_text: hc.highlight_text.format_hex(),
                header_border: hc.gray_text.format_hex(),
                row_bg: hc.window.format_hex(),
                row_hover: hc.highlight.format_hex(),
                row_pressed: hc.highlight.format_hex(),
                row_selected: hc.highlight.format_hex(),
                row_selected_hover: hc.highlight.format_hex(),
                row_selected_pressed: hc.highlight.format_hex(),
                pill: hc.highlight_text.format_hex(),
                pill_disabled: hc.gray_text.format_hex(),
                text: hc.window_text.format_hex(),
                hover_text: hc.highlight_text.format_hex(),
                selected_text: hc.highlight_text.format_hex(),
                secondary_text: hc.window_text.format_hex(),
                disabled_text: hc.gray_text.format_hex(),
                group_header_bg: hc.button.format_hex(),
                group_header_text: hc.button_text.format_hex(),
                divider: hc.gray_text.format_hex(),
                sort_glyph: hc.window_text.format_hex(),
                focus_outer: hc.window_text.format_hex(),
                focus_inner: hc.window.format_hex(),
                high_contrast: true,
                font_family: self.body_font.clone(),
            };
        }

        let header_bg = if self.dark {
            self.custom_palette
                .map_or(Rgba::rgb(0x2D, 0x2D, 0x2D), |cp| mix(cp.surface, WHITE, 4))
        } else {
            TRANSPARENT_WHITE
        };

        ListViewPalette {
            bg: self.card_default.format_hex(),
            border: self.stroke_divider.format_hex(),
            header_bg: header_bg.format_hex(),
            header_text: self.text_secondary.format_hex(),
            header_sortable_bg: TRANSPARENT_WHITE.format_hex(),
            header_sortable_text: self.text_secondary.format_hex(),
            header_hover: self.subtle_secondary.format_hex(),
            header_pressed: self.subtle_tertiary.format_hex(),
            header_hover_text: self.text_secondary.format_hex(),
            header_border: self.stroke_divider.format_hex(),
            row_bg: TRANSPARENT_WHITE.format_hex(),
            row_hover: self.subtle_secondary.format_hex(),
            row_pressed: self.subtle_tertiary.format_hex(),
            row_selected: self.subtle_secondary.format_hex(),
            row_selected_hover: self.subtle_tertiary.format_hex(),
            row_selected_pressed: self.subtle_secondary.format_hex(),
            pill: self.accent_default.format_hex(),
            pill_disabled: self.accent_disabled.format_hex(),
            text: self.text_primary.format_hex(),
            hover_text: self.text_primary.format_hex(),
            selected_text: self.text_primary.format_hex(),
            secondary_text: self.text_secondary.format_hex(),
            disabled_text: self.text_disabled.format_hex(),
            group_header_bg: TRANSPARENT_WHITE.format_hex(),
            group_header_text: self.text_primary.format_hex(),
            divider: self.stroke_divider.format_hex(),
            sort_glyph: self.text_primary.format_hex(),
            focus_outer: self.stroke_focus_outer.format_hex(),
            focus_inner: self.stroke_focus_inner.format_hex(),
            high_contrast: false,
            font_family: self.body_font.clone(),
        }
    }

    /// Derive a [`TreeViewPalette`] matching `FluentTokens.roc::tree_view` 1:1.
    #[must_use]
    pub(crate) fn tree_view_palette(&self) -> TreeViewPalette {
        if let Some(hc) = self.contrast_palette {
            return TreeViewPalette {
                bg: hc.window.format_hex(),
                border: hc.window.format_hex(),
                hover_border: hc.highlight.format_hex(),
                pressed_border: hc.window.format_hex(),
                selected_border: hc.highlight.format_hex(),
                selected_hover_border: hc.button_text.format_hex(),
                selected_pressed_border: hc.button.format_hex(),
                disabled_border: hc.window.format_hex(),
                selected_disabled_border: hc.gray_text.format_hex(),
                item_hover: hc.window.format_hex(),
                item_pressed: hc.window.format_hex(),
                item_selected: hc.window.format_hex(),
                item_selected_hover: hc.button.format_hex(),
                item_selected_pressed: hc.button.format_hex(),
                item_disabled: hc.window.format_hex(),
                pill: hc.highlight.format_hex(),
                pill_disabled: hc.gray_text.format_hex(),
                text: hc.button_text.format_hex(),
                hover_text: hc.highlight.format_hex(),
                pressed_text: hc.highlight.format_hex(),
                selected_text: hc.highlight.format_hex(),
                selected_hover_text: hc.button_text.format_hex(),
                selected_pressed_text: hc.button_text.format_hex(),
                chevron: hc.button_text.format_hex(),
                disabled_text: hc.gray_text.format_hex(),
                focus_outer: hc.window_text.format_hex(),
                focus_inner: hc.window.format_hex(),
                high_contrast: true,
                font_family: self.body_font.clone(),
            };
        }

        let bg = if self.dark {
            self.custom_palette
                .map_or(Rgba::rgb(0x28, 0x28, 0x28), |cp| cp.surface)
        } else {
            TRANSPARENT_WHITE
        };

        TreeViewPalette {
            bg: bg.format_hex(),
            border: TRANSPARENT_WHITE.format_hex(),
            hover_border: TRANSPARENT_WHITE.format_hex(),
            pressed_border: TRANSPARENT_WHITE.format_hex(),
            selected_border: TRANSPARENT_WHITE.format_hex(),
            selected_hover_border: TRANSPARENT_WHITE.format_hex(),
            selected_pressed_border: TRANSPARENT_WHITE.format_hex(),
            disabled_border: TRANSPARENT_WHITE.format_hex(),
            selected_disabled_border: TRANSPARENT_WHITE.format_hex(),
            item_hover: self.subtle_secondary.format_hex(),
            item_pressed: self.subtle_tertiary.format_hex(),
            item_selected: self.subtle_secondary.format_hex(),
            item_selected_hover: self.subtle_tertiary.format_hex(),
            item_selected_pressed: self.subtle_secondary.format_hex(),
            item_disabled: TRANSPARENT_WHITE.format_hex(),
            pill: self.accent_default.format_hex(),
            pill_disabled: self.text_disabled.format_hex(),
            text: self.text_primary.format_hex(),
            hover_text: self.text_primary.format_hex(),
            pressed_text: self.text_secondary.format_hex(),
            selected_text: self.text_primary.format_hex(),
            selected_hover_text: self.text_primary.format_hex(),
            selected_pressed_text: self.text_secondary.format_hex(),
            chevron: self.text_primary.format_hex(),
            disabled_text: self.text_disabled.format_hex(),
            focus_outer: self.stroke_focus_outer.format_hex(),
            focus_inner: self.stroke_focus_inner.format_hex(),
            high_contrast: false,
            font_family: self.body_font.clone(),
        }
    }

    /// Derive a [`DataGridPalette`] matching `FluentTokens.roc::data_grid` 1:1.
    #[must_use]
    pub(crate) fn data_grid_palette(&self) -> DataGridPalette {
        if let Some(hc) = self.contrast_palette {
            return DataGridPalette {
                bg: hc.window.format_hex(),
                border: hc.gray_text.format_hex(),
                header_bg: hc.window.format_hex(),
                header_text: hc.window_text.format_hex(),
                header_hover: hc.highlight.format_hex(),
                header_hover_text: hc.highlight_text.format_hex(),
                header_pressed: hc.highlight.format_hex(),
                gridline: hc.gray_text.format_hex(),
                row_bg: hc.window.format_hex(),
                row_alt_bg: hc.window.format_hex(),
                row_hover: hc.highlight.format_hex(),
                cell_selected_bg: hc.highlight.format_hex(),
                cell_selected_text: hc.highlight_text.format_hex(),
                cell_focus_border: hc.highlight_text.format_hex(),
                editor_bg: hc.button.format_hex(),
                editor_border: hc.highlight.format_hex(),
                editor_accent: hc.highlight.format_hex(),
                invalid_border: hc.window_text.format_hex(),
                invalid_bg: hc.window.format_hex(),
                invalid_text: hc.window_text.format_hex(),
                text: hc.window_text.format_hex(),
                disabled_text: hc.gray_text.format_hex(),
                high_contrast: true,
                font_family: self.body_font.clone(),
            };
        }

        let bg = if self.dark {
            self.custom_palette
                .map_or(Rgba::rgb(0x28, 0x28, 0x28), |cp| cp.surface)
        } else {
            TRANSPARENT_WHITE
        };
        let header_bg = if self.dark {
            self.custom_palette
                .map_or(Rgba::rgb(0x2D, 0x2D, 0x2D), |cp| mix(cp.surface, WHITE, 4))
        } else {
            TRANSPARENT_WHITE
        };

        DataGridPalette {
            bg: bg.format_hex(),
            border: self.stroke_divider.format_hex(),
            header_bg: header_bg.format_hex(),
            header_text: self.text_secondary.format_hex(),
            header_hover: self.subtle_secondary.format_hex(),
            header_hover_text: self.text_secondary.format_hex(),
            header_pressed: self.subtle_tertiary.format_hex(),
            gridline: self.stroke_divider.format_hex(),
            row_bg: TRANSPARENT_WHITE.format_hex(),
            row_alt_bg: self.subtle_tertiary.format_hex(),
            row_hover: self.subtle_secondary.format_hex(),
            cell_selected_bg: self.subtle_secondary.format_hex(),
            cell_selected_text: self.text_primary.format_hex(),
            cell_focus_border: self.accent_default.format_hex(),
            editor_bg: self.control_input_active.format_hex(),
            editor_border: self.stroke_control_default.format_hex(),
            editor_accent: self.accent_default.format_hex(),
            invalid_border: self.system_critical.format_hex(),
            invalid_bg: self.system_critical_bg.format_hex(),
            invalid_text: self.system_critical.format_hex(),
            text: self.text_primary.format_hex(),
            disabled_text: self.text_disabled.format_hex(),
            high_contrast: false,
            font_family: self.body_font.clone(),
        }
    }

    /// Derive a [`SplitPanePalette`] matching `FluentTokens.roc::split_pane` 1:1.
    #[must_use]
    pub(crate) fn split_pane_palette(&self) -> SplitPanePalette {
        SplitPanePalette {
            rest: self.split_rest.format_hex(),
            hover: self.split_hover.format_hex(),
            pressed: self.split_pressed.format_hex(),
            dragging: self.split_dragging.format_hex(),
            disabled: self.split_disabled.format_hex(),
            grip: self.split_grip.format_hex(),
            focus_outer: self.stroke_focus_outer.format_hex(),
            focus_inner: self.stroke_focus_inner.format_hex(),
            reduced_motion: self.reduced_motion,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn aquatic_hc() -> ContrastPalette {
        ContrastPalette {
            window: Rgba::rgb(0x20, 0x20, 0x20),
            window_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            highlight: Rgba::rgb(0x8E, 0xE3, 0xF0),
            highlight_text: Rgba::rgb(0x26, 0x3B, 0x50),
            button: Rgba::rgb(0x20, 0x20, 0x20),
            button_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            hotlight: Rgba::rgb(0x75, 0xE9, 0xFC),
            gray_text: Rgba::rgb(0xA6, 0xA6, 0xA6),
        }
    }

    #[test]
    fn light_tokens_match_fluent_tokens_roc_exact_bytes() {
        let t = SceneTokens::default_light();
        assert!(!t.dark);
        assert!(!t.high_contrast);

        assert_eq!(t.resolve_color("@bg.solid").as_deref(), Some("#F3F3F3FF"));
        assert_eq!(
            t.resolve_color("@bg.mica-fallback").as_deref(),
            Some("#F3F3F3FF")
        );
        assert_eq!(
            t.resolve_color("@card.default").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(
            t.resolve_color("@card.secondary").as_deref(),
            Some("#F6F6F680")
        );
        assert_eq!(
            t.resolve_color("@card.elevated").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@layer.default").as_deref(),
            Some("#FFFFFF80")
        );
        assert_eq!(t.resolve_color("@layer.alt").as_deref(), Some("#FFFFFFFF"));
        assert_eq!(t.resolve_color("@smoke").as_deref(), Some("#0000004D"));

        // Text
        assert_eq!(
            t.resolve_color("@text.primary").as_deref(),
            Some("#000000E4")
        );
        assert_eq!(
            t.resolve_color("@text.secondary").as_deref(),
            Some("#0000009E")
        );
        assert_eq!(
            t.resolve_color("@text.tertiary").as_deref(),
            Some("#00000072")
        );
        assert_eq!(
            t.resolve_color("@text.disabled").as_deref(),
            Some("#0000005C")
        );
        assert_eq!(
            t.resolve_color("@text.accent").as_deref(),
            Some("#003E92FF")
        );
        assert_eq!(
            t.resolve_color("@text.accent.secondary").as_deref(),
            Some("#001A68FF")
        );
        assert_eq!(
            t.resolve_color("@text.on-accent").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@text.on-accent.secondary").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(
            t.resolve_color("@text.critical").as_deref(),
            Some("#C42B1CFF")
        );
        assert_eq!(
            t.resolve_color("@text.success").as_deref(),
            Some("#0F7B0FFF")
        );
        assert_eq!(
            t.resolve_color("@text.warning").as_deref(),
            Some("#9D5D00FF")
        );

        // Controls & Accent
        assert_eq!(
            t.resolve_color("@control.default").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(
            t.resolve_color("@control.secondary").as_deref(),
            Some("#F9F9F980")
        );
        assert_eq!(
            t.resolve_color("@control.tertiary").as_deref(),
            Some("#F9F9F94D")
        );
        assert_eq!(
            t.resolve_color("@control.disabled").as_deref(),
            Some("#F9F9F94D")
        );
        assert_eq!(
            t.resolve_color("@control.alt.secondary").as_deref(),
            Some("#00000006")
        );
        assert_eq!(
            t.resolve_color("@control.alt.tertiary").as_deref(),
            Some("#0000000F")
        );
        assert_eq!(
            t.resolve_color("@control.alt.quarternary").as_deref(),
            Some("#00000018")
        );
        assert_eq!(
            t.resolve_color("@control.strong.default").as_deref(),
            Some("#00000072")
        );
        assert_eq!(
            t.resolve_color("@control.strong.disabled").as_deref(),
            Some("#00000051")
        );
        assert_eq!(
            t.resolve_color("@subtle.transparent").as_deref(),
            Some("#FFFFFF00")
        );
        assert_eq!(
            t.resolve_color("@subtle.secondary").as_deref(),
            Some("#00000009")
        );
        assert_eq!(
            t.resolve_color("@subtle.tertiary").as_deref(),
            Some("#00000006")
        );
        assert_eq!(
            t.resolve_color("@accent.default").as_deref(),
            Some("#005FB8FF")
        );
        assert_eq!(
            t.resolve_color("@accent.secondary").as_deref(),
            Some("#005FB8E5")
        );
        assert_eq!(
            t.resolve_color("@accent.tertiary").as_deref(),
            Some("#005FB8CC")
        );
        assert_eq!(
            t.resolve_color("@accent.disabled").as_deref(),
            Some("#00000037")
        );
        assert_eq!(
            t.resolve_color("@critical.default").as_deref(),
            Some("#C42B1CFF")
        );
        assert_eq!(
            t.resolve_color("@critical.text").as_deref(),
            Some("#FFFFFFFF")
        );

        // Badges & InfoBar (b1729ff soft Light tints)
        assert_eq!(
            t.resolve_color("@badge.accent.fill").as_deref(),
            Some("#DBE8F5FF")
        );
        assert_eq!(
            t.resolve_color("@badge.accent.text").as_deref(),
            Some("#003E92FF")
        );
        assert_eq!(
            t.resolve_color("@badge.neutral.fill").as_deref(),
            Some("#0000000F")
        );
        assert_eq!(
            t.resolve_color("@badge.success.fill").as_deref(),
            Some("#DFF6DDFF")
        );
        assert_eq!(
            t.resolve_color("@badge.warning.fill").as_deref(),
            Some("#FFF4CEFF")
        );
        assert_eq!(
            t.resolve_color("@badge.critical.fill").as_deref(),
            Some("#FDE7E9FF")
        );
        assert_eq!(
            t.resolve_color("@infobar.info.fill").as_deref(),
            Some("#F6F6F680")
        );
        assert_eq!(
            t.resolve_color("@infobar.info.icon-bg").as_deref(),
            Some("#0078D4FF")
        );
        assert_eq!(
            t.resolve_color("@infobar.error.fill").as_deref(),
            Some("#FDE7E9FF")
        );
        assert_eq!(
            t.resolve_color("@infobar.error.icon-bg").as_deref(),
            Some("#C42B1CFF")
        );

        // Strokes, Fields, Slider, Progress, Toggle, Checkbox, Tab, Menu, Tooltip, Dialog
        assert_eq!(
            t.resolve_color("@stroke.control.default").as_deref(),
            Some("#0000000F")
        );
        assert_eq!(
            t.resolve_color("@stroke.control.bottom").as_deref(),
            Some("#00000029")
        );
        assert_eq!(
            t.resolve_color("@stroke.divider").as_deref(),
            Some("#0000000F")
        );
        assert_eq!(
            t.resolve_color("@stroke.focus.outer").as_deref(),
            Some("#000000E4")
        );
        assert_eq!(
            t.resolve_color("@stroke.focus.inner").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(
            t.resolve_color("@field.focused.fill").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@field.focused.bottom").as_deref(),
            Some("#005FB8FF")
        );
        assert_eq!(
            t.resolve_color("@slider.thumb.fill").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@progress.track").as_deref(),
            Some("#00000072")
        );
        assert_eq!(
            t.resolve_color("@toggle.on.fill").as_deref(),
            Some("#005FB8FF")
        );
        assert_eq!(
            t.resolve_color("@checkbox.checked.fg").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@tab.selected.indicator").as_deref(),
            Some("#005FB8FF")
        );
        assert_eq!(t.resolve_color("@menu.fill").as_deref(), Some("#F9F9F9FF"));
        assert_eq!(
            t.resolve_color("@tooltip.text").as_deref(),
            Some("#000000E4")
        );
        assert_eq!(
            t.resolve_color("@dialog.border").as_deref(),
            Some("#75757566")
        );
    }

    #[test]
    fn dark_tokens_match_fluent_tokens_roc_exact_bytes() {
        let t = SceneTokens::default_dark();
        assert!(t.dark);
        assert!(!t.high_contrast);

        assert_eq!(t.resolve_color("@bg.solid").as_deref(), Some("#202020FF"));
        assert_eq!(
            t.resolve_color("@card.default").as_deref(),
            Some("#FFFFFF0D")
        );
        assert_eq!(
            t.resolve_color("@card.secondary").as_deref(),
            Some("#FFFFFF08")
        );
        assert_eq!(
            t.resolve_color("@text.primary").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(
            t.resolve_color("@text.secondary").as_deref(),
            Some("#FFFFFFC5")
        );
        assert_eq!(
            t.resolve_color("@text.tertiary").as_deref(),
            Some("#FFFFFF87")
        );
        assert_eq!(
            t.resolve_color("@text.disabled").as_deref(),
            Some("#FFFFFF5D")
        );
        assert_eq!(
            t.resolve_color("@text.accent").as_deref(),
            Some("#99EBFFFF")
        );
        assert_eq!(
            t.resolve_color("@text.on-accent").as_deref(),
            Some("#000000FF")
        );
        assert_eq!(
            t.resolve_color("@accent.default").as_deref(),
            Some("#60CDFFFF")
        );
        assert_eq!(
            t.resolve_color("@accent.secondary").as_deref(),
            Some("#60CDFFE5")
        );
        assert_eq!(
            t.resolve_color("@accent.tertiary").as_deref(),
            Some("#60CDFFCC")
        );
        assert_eq!(
            t.resolve_color("@accent.disabled").as_deref(),
            Some("#FFFFFF28")
        );
        assert_eq!(
            t.resolve_color("@field.focused.fill").as_deref(),
            Some("#1E1E1EB3")
        );
        assert_eq!(
            t.resolve_color("@badge.accent.fill").as_deref(),
            Some("#2E4651FF")
        );
        assert_eq!(
            t.resolve_color("@badge.accent.text").as_deref(),
            Some("#99EBFFFF")
        );
        assert_eq!(
            t.resolve_color("@badge.success.fill").as_deref(),
            Some("#393D1BFF")
        );
        assert_eq!(
            t.resolve_color("@badge.warning.fill").as_deref(),
            Some("#433519FF")
        );
        assert_eq!(
            t.resolve_color("@badge.critical.fill").as_deref(),
            Some("#442726FF")
        );
        assert_eq!(
            t.resolve_color("@slider.thumb.fill").as_deref(),
            Some("#454545FF")
        );
        assert_eq!(t.resolve_color("@menu.fill").as_deref(), Some("#2C2C2CFF"));
        assert_eq!(
            t.resolve_color("@menu.border").as_deref(),
            Some("#00000033")
        );
    }

    #[test]
    fn dark_custom_accent_clears_wcag_on_cards_and_buttons() {
        let iris = Rgba::rgb(0x5B, 0x4A, 0xE0);
        let dark = SceneTokens::derive(true, iris, false, None, None);

        assert!(contrast_on(dark.text_on_accent, dark.accent_default) >= 4.5);
        assert!(contrast_on(dark.accent_default, dark.bg_solid) >= 3.0);
        assert!(contrast_on(dark.accent_default, Rgba::rgb(0x32, 0x3A, 0x33)) >= 3.0);
        assert!(contrast_on(dark.accent_default, Rgba::rgb(0x33, 0x32, 0x3D)) >= 3.0);
        assert!(contrast_on(dark.text_accent, dark.bg_solid) >= 4.5);
        assert!(contrast_on(dark.text_accent, Rgba::rgb(0x33, 0x32, 0x3D)) >= 4.5);
    }

    #[test]
    fn custom_themes_meet_wcag_aa_buttons_toggles_and_dark_nav_indicators() {
        let themes = [
            ("Amber", Rgba::rgb(0xCA, 0x50, 0x10)),
            ("Rose", Rgba::rgb(0xC2, 0x39, 0xB3)),
            ("Forest", Rgba::rgb(0x10, 0x7C, 0x10)),
            ("Iris", Rgba::rgb(0x63, 0x5B, 0xFF)),
        ];
        let dark_cards = [
            ("neutral", Rgba::rgb(0x28, 0x28, 0x28)),
            ("forest-card", Rgba::rgb(0x32, 0x3A, 0x33)),
            ("iris-card", Rgba::rgb(0x33, 0x32, 0x3D)),
        ];

        for (name, accent) in themes {
            for dark in [false, true] {
                let t = SceneTokens::derive(dark, accent, false, None, None);
                let ground = if dark {
                    Rgba::rgb(0x2B, 0x2B, 0x2B)
                } else {
                    Rgba::rgb(0xFB, 0xFB, 0xFB)
                };

                // Standard button: WinUI 3 Dark uses ControlFillColorDefault (#FFFFFF0F) &
                // ControlFillColorDisabled (#FFFFFF0B) regardless of custom accent.
                if dark {
                    assert_eq!(
                        t.resolve_color("@control.default").as_deref(),
                        Some("#FFFFFF0F"),
                        "{name} dark control.default"
                    );
                    assert_eq!(
                        t.resolve_color("@control.disabled").as_deref(),
                        Some("#FFFFFF0B"),
                        "{name} dark control.disabled"
                    );
                    assert_eq!(
                        t.resolve_color("@slider.thumb.border").as_deref(),
                        Some("#FFFFFF1F"),
                        "{name} dark slider thumb outer border"
                    );
                }
                let std_fill = blend_over(t.control_default, ground);
                let std_cr = contrast_on(t.text_primary, std_fill);
                assert!(
                    std_cr >= 4.5,
                    "{name} (dark={dark}) Standard button contrast {std_cr:.2} < 4.5"
                );

                // Accent button & Toggle ON track: WCAG AA >= 4.5:1.
                let accent_cr = contrast_on(t.text_on_accent, t.accent_default);
                assert!(
                    accent_cr >= 4.5,
                    "{name} (dark={dark}) Accent button contrast {accent_cr:.2} < 4.5"
                );
                assert_eq!(
                    t.toggle_on_fill, t.accent_default,
                    "{name} (dark={dark}) Toggle ON fill must match accent.default"
                );
                let toggle_cr = contrast_on(t.toggle_on_knob, t.toggle_on_fill);
                assert!(
                    toggle_cr >= 4.5,
                    "{name} (dark={dark}) Toggle ON contrast {toggle_cr:.2} < 4.5"
                );

                // Critical button: WCAG AA >= 4.5:1.
                let crit_cr = contrast_on(t.critical_text, t.critical_default);
                assert!(
                    crit_cr >= 4.5,
                    "{name} (dark={dark}) Critical button contrast {crit_cr:.2} < 4.5"
                );

                // Dark nav selection indicator: WCAG 1.4.11 >= 3.0:1 on neutral & tinted cards.
                if dark {
                    for (card_name, card_bg) in dark_cards {
                        let nav_cr = contrast_ratio(t.accent_default, card_bg);
                        assert!(
                            nav_cr >= 3.0,
                            "{name} dark nav indicator on {card_name} contrast {nav_cr:.2} < 3.0"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn high_contrast_maps_all_eight_sys_color_slots() {
        let hc = aquatic_hc();
        let t = SceneTokens::derive(true, DEFAULT_WINUI_ACCENT, false, None, Some(hc));
        assert!(t.high_contrast);
        assert_eq!(t.resolve_rgba("@bg.solid"), Some(hc.window));
        assert_eq!(t.resolve_rgba("@text.primary"), Some(hc.window_text));
        assert_eq!(t.resolve_rgba("@text.disabled"), Some(hc.gray_text));
        assert_eq!(t.resolve_rgba("@text.accent"), Some(hc.hotlight));
        assert_eq!(t.resolve_rgba("@accent.default"), Some(hc.highlight));
        assert_eq!(t.resolve_rgba("@text.on-accent"), Some(hc.highlight_text));
        assert_eq!(t.resolve_rgba("@control.default"), Some(hc.button));
        assert_eq!(
            t.resolve_rgba("@stroke.control.default"),
            Some(hc.button_text)
        );
        assert_eq!(t.resolve_rgba("@infobar.error.fill"), Some(hc.window));
        assert_eq!(
            t.resolve_rgba("@infobar.error.border"),
            Some(hc.button_text)
        );
        assert_eq!(t.resolve_rgba("@infobar.error.icon-bg"), Some(hc.highlight));
        assert_eq!(
            t.resolve_rgba("@infobar.error.icon-fg"),
            Some(hc.highlight_text)
        );
    }

    #[test]
    fn typography_presets_and_tones_match_fluent_spec() {
        let segoe = SceneTokens::default_light();
        assert_eq!(
            segoe.resolve_text_style("badge"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Small",
                font_size: 11.0,
                font_weight: 400,
                line_height: None,
            })
        );
        assert_eq!(
            segoe.resolve_text_style("caption"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Small",
                font_size: 12.0,
                font_weight: 400,
                line_height: Some(16.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("body"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Text",
                font_size: 14.0,
                font_weight: 400,
                line_height: Some(20.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("body-strong"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Text",
                font_size: 14.0,
                font_weight: 600,
                line_height: Some(20.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("heading"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Text",
                font_size: 18.0,
                font_weight: 600,
                line_height: Some(24.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("subtitle"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Display",
                font_size: 20.0,
                font_weight: 600,
                line_height: Some(28.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("title"),
            Some(TextStylePreset {
                font_family: "Segoe UI Variable Display",
                font_size: 28.0,
                font_weight: 600,
                line_height: Some(36.0),
            })
        );
        assert_eq!(
            segoe.resolve_text_style("monospace"),
            Some(TextStylePreset {
                font_family: "Consolas",
                font_size: 14.0,
                font_weight: 400,
                line_height: Some(20.0),
            })
        );

        let custom = SceneTokens::derive(false, DEFAULT_WINUI_ACCENT, false, Some("Inter"), None);
        assert_eq!(
            custom.resolve_text_style("caption").unwrap().font_family,
            "Inter"
        );
        assert_eq!(
            custom.resolve_text_style("title").unwrap().font_family,
            "Inter"
        );
        assert_eq!(
            custom.resolve_text_style("monospace").unwrap().font_family,
            "Consolas"
        );

        assert_eq!(
            segoe.resolve_text_tone("primary").as_deref(),
            Some("#000000E4")
        );
        assert_eq!(
            segoe.resolve_text_tone("secondary").as_deref(),
            Some("#0000009E")
        );
        assert_eq!(
            segoe.resolve_text_tone("tertiary").as_deref(),
            Some("#00000072")
        );
        assert_eq!(
            segoe.resolve_text_tone("disabled").as_deref(),
            Some("#0000005C")
        );
        assert_eq!(
            segoe.resolve_text_tone("accent").as_deref(),
            Some("#003E92FF")
        );
        assert_eq!(
            segoe.resolve_text_tone("critical").as_deref(),
            Some("#C42B1CFF")
        );
        assert_eq!(
            segoe.resolve_text_tone("success").as_deref(),
            Some("#0F7B0FFF")
        );
        assert_eq!(
            segoe.resolve_text_tone("warning").as_deref(),
            Some("#9D5D00FF")
        );
        assert_eq!(
            segoe.resolve_text_tone("on-accent").as_deref(),
            Some("#FFFFFFFF")
        );
        assert_eq!(segoe.resolve_text_tone("unknown"), None);
    }

    #[test]
    fn widget_palettes_match_light_dark_and_hc() {
        let light = SceneTokens::default_light();
        let dark = SceneTokens::default_dark();
        let hc = SceneTokens::derive(true, DEFAULT_WINUI_ACCENT, false, None, Some(aquatic_hc()));

        assert_eq!(light.list_view_palette().bg, "#FFFFFFB3");
        assert_eq!(dark.list_view_palette().bg, "#FFFFFF0D");
        assert_eq!(dark.list_view_palette().header_bg, "#2D2D2DFF");
        assert_eq!(dark.list_view_palette().pill, "#60CDFFFF");
        assert!(hc.list_view_palette().high_contrast);
        assert_eq!(hc.list_view_palette().row_selected, "#8EE3F0FF");

        assert_eq!(light.tree_view_palette().pill, "#005FB8FF");
        assert_eq!(dark.tree_view_palette().bg, "#282828FF");
        assert_eq!(dark.tree_view_palette().pill, "#60CDFFFF");
        assert_eq!(hc.tree_view_palette().selected_border, "#8EE3F0FF");

        assert_eq!(light.data_grid_palette().editor_bg, "#FFFFFFFF");
        assert_eq!(dark.data_grid_palette().bg, "#282828FF");
        assert_eq!(dark.data_grid_palette().header_bg, "#2D2D2DFF");
        assert_eq!(dark.data_grid_palette().editor_bg, "#1E1E1EB3");
        assert_eq!(hc.data_grid_palette().gridline, "#A6A6A6FF");

        assert_eq!(light.choice_palette(ChoiceKind::ComboBox).fill, "#FFFFFFB3");
        assert_eq!(
            light.choice_palette(ChoiceKind::ComboBox).bottom_border,
            "#0000000F"
        );
        assert_eq!(dark.choice_palette(ChoiceKind::ComboBox).fill, "#FFFFFF0F");
        assert_eq!(
            dark.choice_palette(ChoiceKind::ComboBox).bottom_border,
            "#FFFFFF12"
        );
        assert_eq!(dark.choice_palette(ChoiceKind::ListBox).fill, "#FFFFFF0D");
        assert_eq!(
            dark.choice_palette(ChoiceKind::ComboBox).popup_fill,
            "#2C2C2CFF"
        );

        assert_eq!(light.split_pane_palette().hover, "#0000000F");
        assert_eq!(dark.split_pane_palette().hover, "#FFFFFF0B");
        assert_eq!(hc.split_pane_palette().pressed, "#8EE3F0FF");
    }

    #[test]
    fn custom_palette_applies_in_dark_and_light_while_high_contrast_overrides() {
        let cool_slate_dark = CustomPalette {
            window: Rgba::rgb(0x11, 0x13, 0x1A),
            surface: Rgba::rgb(0x1A, 0x1D, 0x28),
            text: Rgba::rgb(0xF1, 0xF3, 0xF9),
        };
        let dark_facts = SystemFacts {
            dark: true,
            high_contrast: None,
            accent: Rgba::rgb(0x63, 0x5B, 0xFF),
            custom_palette: Some(cool_slate_dark),
            dpi_scale: 1.0,
            reduced_motion: false,
            ui_font: "Segoe UI Variable Text".to_owned(),
        };
        let dark = SceneTokens::from_system_facts(&dark_facts);

        // Core surfaces, dialogs, cards, layers, and text honor the cool-slate Dark palette
        // instead of hardcoded #202020 / #2B2B2B neutral greys.
        assert_eq!(
            dark.resolve_color("@bg.solid").as_deref(),
            Some("#11131AFF")
        );
        assert_eq!(
            dark.resolve_color("@dialog.fill").as_deref(),
            Some("#11131AFF")
        );
        assert_eq!(
            dark.resolve_color("@dialog.footer").as_deref(),
            Some("#11131AFF")
        );
        assert_eq!(
            dark.resolve_color("@dialog.content").as_deref(),
            Some("#1A1D28FF")
        );
        assert_eq!(
            dark.resolve_color("@card.default").as_deref(),
            Some("#1A1D28FF")
        );
        assert_eq!(
            dark.resolve_color("@layer.alt").as_deref(),
            Some("#1A1D28FF")
        );
        assert_ne!(
            dark.resolve_color("@card.secondary").as_deref(),
            Some("#FFFFFF08")
        );
        assert_ne!(
            dark.resolve_color("@layer.default").as_deref(),
            Some("#3A3A3A4C")
        );
        assert_eq!(
            dark.resolve_color("@text.primary").as_deref(),
            Some("#F1F3F9FF")
        );

        // Projected widget default palettes also honor CustomPalette (never #282828 / #2D2D2D).
        assert_eq!(dark.data_grid_palette().bg, "#1A1D28FF");
        assert_ne!(dark.data_grid_palette().header_bg, "#2D2D2DFF");
        assert_eq!(dark.list_view_palette().bg, "#1A1D28FF");
        assert_ne!(dark.list_view_palette().header_bg, "#2D2D2DFF");
        assert_eq!(dark.tree_view_palette().bg, "#1A1D28FF");
        assert_eq!(dark.choice_palette(ChoiceKind::ListBox).fill, "#1A1D28FF");
        assert_ne!(
            dark.choice_palette(ChoiceKind::ComboBox).popup_fill,
            "#2C2C2CFF"
        );

        // WCAG AA contrast (>= 4.5:1) on both window and card surface.
        assert!(contrast_on(dark.text_primary, cool_slate_dark.window) >= 4.5);
        assert!(contrast_on(dark.text_primary, cool_slate_dark.surface) >= 4.5);
        assert!(contrast_on(dark.text_secondary, cool_slate_dark.window) >= 4.5);
        assert!(contrast_on(dark.text_secondary, cool_slate_dark.surface) >= 4.5);
        assert!(contrast_on(dark.text_accent, cool_slate_dark.surface) >= 4.5);
        assert!(contrast_ratio(dark.accent_default, cool_slate_dark.surface) >= 3.0);

        // Light CustomPalette (warm lavender/indigo) also resolves cleanly and meets WCAG AA.
        let iris_light = CustomPalette {
            window: Rgba::rgb(0xF4, 0xF3, 0xFB),
            surface: Rgba::rgb(0xFC, 0xFC, 0xFF),
            text: Rgba::rgb(0x1C, 0x1A, 0x2E),
        };
        let light_facts = SystemFacts {
            dark: false,
            high_contrast: None,
            accent: Rgba::rgb(0x63, 0x5B, 0xFF),
            custom_palette: Some(iris_light),
            dpi_scale: 1.0,
            reduced_motion: false,
            ui_font: "Segoe UI Variable Text".to_owned(),
        };
        let light = SceneTokens::from_system_facts(&light_facts);

        assert_eq!(
            light.resolve_color("@bg.solid").as_deref(),
            Some("#F4F3FBFF")
        );
        assert_eq!(
            light.resolve_color("@dialog.fill").as_deref(),
            Some("#F4F3FBFF")
        );
        assert_eq!(
            light.resolve_color("@dialog.footer").as_deref(),
            Some("#F4F3FBFF")
        );
        assert_eq!(
            light.resolve_color("@dialog.content").as_deref(),
            Some("#FCFCFFFF")
        );
        assert_eq!(
            light.resolve_color("@card.default").as_deref(),
            Some("#FCFCFFFF")
        );
        assert_ne!(
            light.resolve_color("@card.secondary").as_deref(),
            Some("#F6F6F680")
        );
        assert_ne!(
            light.resolve_color("@layer.default").as_deref(),
            Some("#FFFFFF80")
        );
        assert_eq!(
            light.resolve_color("@text.primary").as_deref(),
            Some("#1C1A2EFF")
        );
        assert!(contrast_on(light.text_primary, iris_light.window) >= 4.5);
        assert!(contrast_on(light.text_primary, iris_light.surface) >= 4.5);
        assert!(contrast_on(light.text_secondary, iris_light.window) >= 4.5);
        assert!(contrast_on(light.text_secondary, iris_light.surface) >= 4.5);
        assert!(contrast_on(light.text_accent, iris_light.window) >= 4.5);

        // High Contrast ALWAYS wins over CustomPalette.
        let hc = aquatic_hc();
        let hc_facts = SystemFacts {
            high_contrast: Some(hc),
            ..dark_facts.clone()
        };
        let hc_tokens = SceneTokens::from_system_facts(&hc_facts);
        assert!(hc_tokens.high_contrast);
        assert_eq!(hc_tokens.custom_palette, None);
        assert_eq!(hc_tokens.resolve_rgba("@dialog.fill"), Some(hc.window));
        assert_eq!(hc_tokens.resolve_rgba("@card.default"), Some(hc.window));
        assert_eq!(
            hc_tokens.resolve_rgba("@text.primary"),
            Some(hc.window_text)
        );

        // SystemPalette (`custom_palette: None`) matches exact WinUI 3 defaults byte-for-byte.
        let sys_dark_facts = SystemFacts {
            dark: true,
            high_contrast: None,
            accent: DEFAULT_WINUI_ACCENT,
            custom_palette: None,
            dpi_scale: 1.0,
            reduced_motion: false,
            ui_font: "Segoe UI Variable Text".to_owned(),
        };
        assert_eq!(
            SceneTokens::from_system_facts(&sys_dark_facts),
            SceneTokens::default_dark()
        );
        let sys_light_facts = SystemFacts {
            dark: false,
            ..sys_dark_facts
        };
        assert_eq!(
            SceneTokens::from_system_facts(&sys_light_facts),
            SceneTokens::default_light()
        );
    }

    #[test]
    fn density_metrics_and_density_aware_typography_match_proposal_03() {
        for (
            density,
            expected_ctrl_h,
            expected_row_h,
            expected_pad_x,
            expected_pad_y,
            expected_body,
            expected_body_lh,
            expected_caption,
            expected_caption_lh,
        ) in [
            (
                Density::Compact,
                24.0,
                28.0,
                8.0,
                3.0,
                13.0,
                18.0,
                11.0,
                14.0,
            ),
            (
                Density::Standard,
                32.0,
                32.0,
                12.0,
                5.0,
                14.0,
                20.0,
                12.0,
                16.0,
            ),
            (
                Density::Comfortable,
                38.0,
                40.0,
                16.0,
                8.0,
                14.0,
                22.0,
                12.0,
                16.0,
            ),
        ] {
            let m = metrics_for(density);
            assert_eq!(m.size_control_h, expected_ctrl_h);
            assert_eq!(m.size_row_h, expected_row_h);
            assert_eq!(m.space_pad_x, expected_pad_x);
            assert_eq!(m.space_pad_y, expected_pad_y);
            assert_eq!(m.text_body_size, expected_body);
            assert_eq!(m.text_body_lh, expected_body_lh);
            assert_eq!(m.text_caption_size, expected_caption);
            assert_eq!(m.text_caption_lh, expected_caption_lh);

            assert_eq!(
                resolve_metric_for(density, "@size.control-h"),
                Some(expected_ctrl_h)
            );
            assert_eq!(
                resolve_metric_for(density, "@size.row-h"),
                Some(expected_row_h)
            );
            assert_eq!(
                resolve_metric_for(density, "@space.pad-x"),
                Some(expected_pad_x)
            );
            assert_eq!(
                resolve_metric_for(density, "@space.pad-y"),
                Some(expected_pad_y)
            );
            assert_eq!(
                resolve_metric_for(density, "@text.body-size"),
                Some(expected_body)
            );
            assert_eq!(
                resolve_metric_for(density, "@text.body-lh"),
                Some(expected_body_lh)
            );
            assert_eq!(
                resolve_metric_for(density, "@text.caption-size"),
                Some(expected_caption)
            );
            assert_eq!(
                resolve_metric_for(density, "@text.caption-lh"),
                Some(expected_caption_lh)
            );
        }

        // Verify all 20 metric token names resolve cleanly.
        for name in [
            "@size.control-h",
            "@size.control-sm-h",
            "@size.row-h",
            "@size.nav-item-h",
            "@size.header-h",
            "@size.toolbar-h",
            "@size.tab-h",
            "@size.status-bar-h",
            "@size.icon",
            "@space.pad-x",
            "@space.pad-y",
            "@space.card-pad",
            "@space.page-pad",
            "@space.gap",
            "@space.gap-sm",
            "@space.gap-lg",
            "@text.body-size",
            "@text.body-lh",
            "@text.caption-size",
            "@text.caption-lh",
        ] {
            assert!(
                resolve_metric_for(Density::Standard, name).is_some(),
                "missing metric token {name}"
            );
        }
        assert_eq!(resolve_metric_for(Density::Standard, "@size.nope"), None);

        // Density-aware typography scales body/body-strong/monospace/caption while anchoring title/heading.
        let tokens = SceneTokens::default_light();
        let compact_body = tokens
            .resolve_text_style_for(Density::Compact, "body")
            .unwrap();
        assert_eq!(compact_body.font_size, 13.0);
        assert_eq!(compact_body.line_height, Some(18.0));
        let comf_body_strong = tokens
            .resolve_text_style_for(Density::Comfortable, "body-strong")
            .unwrap();
        assert_eq!(comf_body_strong.font_size, 14.0);
        assert_eq!(comf_body_strong.font_weight, 600);
        assert_eq!(comf_body_strong.line_height, Some(22.0));
        let compact_title = tokens
            .resolve_text_style_for(Density::Compact, "title")
            .unwrap();
        assert_eq!(compact_title.font_size, 28.0);
        assert_eq!(compact_title.line_height, Some(36.0));
    }

    #[test]
    fn v040_grid_dnd_scroll_viz_map_tokens_alpha_lists_and_gradients() {
        let light = SceneTokens::default_light();
        let dark = SceneTokens::default_dark();
        let hc = SceneTokens::from_system_facts(&SystemFacts {
            dark: true,
            high_contrast: Some(aquatic_hc()),
            accent: DEFAULT_WINUI_ACCENT,
            custom_palette: None,
            dpi_scale: 1.0,
            reduced_motion: false,
            ui_font: "Segoe UI Variable Text".to_owned(),
        });

        // Proposal 01: @grid.*, @dnd.*, @scroll.*
        assert_eq!(
            light.resolve_color("@grid.bg").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(
            light.resolve_color("@grid.header.bg").as_deref(),
            Some("#FFFFFF00")
        );
        assert_eq!(
            light.resolve_color("@grid.cell.selected").as_deref(),
            Some("#005FB81F")
        );
        assert_eq!(
            light.resolve_color("@grid.sticky.shadow").as_deref(),
            Some("#00000018")
        );
        assert_eq!(
            dark.resolve_color("@grid.header.bg").as_deref(),
            Some("#2D2D2DFF")
        );
        assert_eq!(
            dark.resolve_color("@grid.cell.selected").as_deref(),
            Some("#60CDFF2E")
        );
        assert_eq!(
            dark.resolve_color("@grid.sticky.shadow").as_deref(),
            Some("#00000040")
        );
        assert_eq!(
            light.resolve_color("@dnd.target.fill").as_deref(),
            Some("#005FB81A")
        );
        assert_eq!(
            dark.resolve_color("@dnd.target.fill").as_deref(),
            Some("#60CDFF29")
        );
        assert_eq!(
            light.resolve_color("@scroll.thumb.hover").as_deref(),
            Some("#00000099")
        );
        assert_eq!(
            dark.resolve_color("@scroll.thumb.hover").as_deref(),
            Some("#FFFFFFB3")
        );
        assert_eq!(hc.resolve_rgba("@grid.bg"), Some(aquatic_hc().window));
        assert_eq!(
            hc.resolve_rgba("@grid.cell.selected"),
            Some(aquatic_hc().highlight)
        );

        // Proposal 02: @viz.* (exact byte-for-byte parity with FluentTokens.roc)
        assert_eq!(light.resolve_color("@viz.1").as_deref(), Some("#B57D00FF"));
        assert_eq!(light.resolve_color("@viz.5").as_deref(), Some("#0072B2FF"));
        assert_eq!(dark.resolve_color("@viz.1").as_deref(), Some("#E69F00FF"));
        assert_eq!(dark.resolve_color("@viz.5").as_deref(), Some("#2687BDFF"));
        assert_eq!(
            light.resolve_color("@viz.seq.1").as_deref(),
            Some("#DEEBF7FF")
        );
        assert_eq!(
            light.resolve_color("@viz.seq.5").as_deref(),
            Some("#08519CFF")
        );
        assert_eq!(
            dark.resolve_color("@viz.div.3").as_deref(),
            Some("#4A4A4AFF")
        );
        assert_eq!(
            light.resolve_color("@viz.paper").as_deref(),
            Some("#FFFFFF00")
        );
        assert_eq!(
            light.resolve_color("@viz.gridline").as_deref(),
            Some("#00000014")
        );
        assert_eq!(
            dark.resolve_color("@viz.gridline").as_deref(),
            Some("#FFFFFF14")
        );
        assert_eq!(
            light.resolve_color("@viz.brush.fill").as_deref(),
            Some("#005FB82E")
        );
        assert_eq!(
            dark.resolve_color("@viz.brush.fill").as_deref(),
            Some("#60CDFF38")
        );
        assert_eq!(hc.resolve_rgba("@viz.paper"), Some(aquatic_hc().window));
        assert_eq!(
            hc.resolve_rgba("@viz.gridline"),
            Some(aquatic_hc().gray_text)
        );
        assert_eq!(
            hc.resolve_rgba("@viz.brush.fill"),
            Some(with_alpha(aquatic_hc().highlight, 0x40))
        );

        // Proposal 07: @map.*
        assert_eq!(
            light.resolve_color("@map.water").as_deref(),
            Some("#F4F7FBFF")
        );
        assert_eq!(
            light.resolve_color("@map.land").as_deref(),
            Some("#E8EDF5FF")
        );
        assert_eq!(
            light.resolve_color("@map.land.stroke").as_deref(),
            Some("#B4C0D2FF")
        );
        assert_eq!(
            light.resolve_color("@map.separator").as_deref(),
            Some("#F8F9FBB3")
        );
        assert_eq!(
            light.resolve_color("@map.label").as_deref(),
            Some("#1E293BFF")
        );
        assert_eq!(
            light.resolve_color("@map.label.halo").as_deref(),
            Some("#F8F9FBE6")
        );
        assert_eq!(
            light.resolve_color("@map.selection").as_deref(),
            Some("#005FB8FF")
        );
        assert_eq!(
            light.resolve_color("@map.scalebar.bg").as_deref(),
            Some("#FFFFFFCC")
        );
        assert_eq!(
            light.resolve_color("@map.scalebar.ink").as_deref(),
            Some("#1E293BFF")
        );
        assert_eq!(
            dark.resolve_color("@map.water").as_deref(),
            Some("#141923FF")
        );
        assert_eq!(
            dark.resolve_color("@map.land").as_deref(),
            Some("#232A38FF")
        );
        assert_eq!(
            dark.resolve_color("@map.land.stroke").as_deref(),
            Some("#465368FF")
        );
        assert_eq!(
            dark.resolve_color("@map.selection").as_deref(),
            Some("#60CDFFFF")
        );
        assert_eq!(hc.resolve_rgba("@map.water"), Some(aquatic_hc().window));
        assert_eq!(hc.resolve_rgba("@map.land"), Some(aquatic_hc().button));
        assert_eq!(
            hc.resolve_rgba("@map.selection"),
            Some(aquatic_hc().highlight)
        );

        // `@token*alpha` suffix (clamped/validated 0.0..=1.0)
        assert_eq!(
            light.resolve_color("@viz.5*0.35").as_deref(),
            Some("#0072B259")
        );
        assert_eq!(
            light.resolve_color("@viz.5*0.02").as_deref(),
            Some("#0072B205")
        );
        assert_eq!(
            light.resolve_color("@viz.5*0.0").as_deref(),
            Some("#0072B200")
        );
        assert_eq!(
            light.resolve_color("@viz.5*1.0").as_deref(),
            Some("#0072B2FF")
        );
        assert_eq!(light.resolve_color("@viz.5*1.5"), None);
        assert_eq!(light.resolve_color("@viz.5*-0.1"), None);
        assert_eq!(light.resolve_color("@viz.5*NaN"), None);

        // `;`-separated token lists
        assert_eq!(
            light.resolve_color_attr("@viz.1;#FF0000FF;@viz.5*0.35"),
            "#B57D00FF;#FF0000FF;#0072B259"
        );
        assert_eq!(
            dark.resolve_color_attr("@stroke.focus.outer;@stroke.focus.inner"),
            "#FFFFFFFF;#000000B3"
        );

        // Gradient stop `@token` & `@token*alpha` resolution (`rsplit_once('@')`)
        assert!(has_color_token("linear(90,@viz.5*0.35@0,@viz.5*0.02@1)"));
        assert!(has_color_token("radial(0.5,0.5,0.5,@viz.1@0,@viz.2*0.5@1)"));
        assert!(!has_color_token("linear(90,#FF0000FF@0,#0000FFFF@1)"));
        assert_eq!(
            light.resolve_color_attr("linear(90,@viz.5*0.35@0,@viz.5*0.02@1)"),
            "linear(90,#0072B259@0,#0072B205@1)"
        );
        assert_eq!(
            dark.resolve_color_attr("radial(0.5,0.5,0.5,@viz.1@0,#00000000@1)"),
            "radial(0.5,0.5,0.5,#E69F00FF@0,#00000000@1)"
        );
    }
}
