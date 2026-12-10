//! Pure-Rust CSS Media Queries Level 3 / Level 4 parser and evaluator for
//! `Engine.media_changes` and Boot Section 6 (`host/src/wire.rs`).
//!
//! Zero Win32 dependencies so every parsing edge case, boundary condition,
//! DPI rounding rule, and compound `and`-query is deterministically unit-tested.

/// Maximum accepted viewport length in DIPs (matches `WindowStartup` bounds).
const MAX_LENGTH_DIP: f32 = 16_384.0;

/// Maximum number of `and`-joined feature clauses in a single media query.
const MAX_CLAUSES: usize = 4;

/// Default initial window size in DIPs before a top-level window is realized.
pub(crate) const DEFAULT_VIEWPORT_WIDTH_DIP: f32 = 1024.0;
pub(crate) const DEFAULT_VIEWPORT_HEIGHT_DIP: f32 = 720.0;

/// Round a DIP dimension to the nearest `0.5` DIP so fractional DPI scaling
/// (125% / 150% / 175%) never flickers off-by-one at exact breakpoint edges.
#[inline]
pub(crate) fn round_half_dip(dip: f32) -> f32 {
    if !dip.is_finite() {
        return 0.0;
    }
    (dip.max(0.0) * 2.0).round() * 0.5
}

/// Snapshot of live window & OS facts used to evaluate declared media queries.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct MediaSnapshot {
    /// Primary (or focused) top-level window client width in DIPs (`client_px / dpi_scale`).
    pub(crate) width_dip: f32,
    /// Primary (or focused) top-level window client height in DIPs.
    pub(crate) height_dip: f32,
    /// Effective dark color scheme (honors per-window `Appearance.scheme` override when set,
    /// otherwise `SystemFacts.dark`).
    pub(crate) dark: bool,
    /// True when Windows animations are disabled (`!DisplayPreferences.animations`).
    pub(crate) reduced_motion: bool,
    /// True when a Windows High Contrast theme is active (`ContrastPalette::read_live().is_some()`).
    pub(crate) forced_colors: bool,
}

impl Default for MediaSnapshot {
    fn default() -> Self {
        Self {
            width_dip: DEFAULT_VIEWPORT_WIDTH_DIP,
            height_dip: DEFAULT_VIEWPORT_HEIGHT_DIP,
            dark: false,
            reduced_motion: false,
            forced_colors: false,
        }
    }
}

impl MediaSnapshot {
    /// Build a snapshot from physical client dimensions and DPI scale (`dpi / 96.0`),
    /// applying the `0.5` DIP rounding guard.
    pub(crate) fn from_client_px(
        width_px: u32,
        height_px: u32,
        scale: f32,
        dark: bool,
        reduced_motion: bool,
        forced_colors: bool,
    ) -> Self {
        let safe_scale = if scale.is_finite() && scale > 0.0 {
            scale
        } else {
            1.0
        };
        Self {
            width_dip: round_half_dip(width_px as f32 / safe_scale),
            height_dip: round_half_dip(height_px as f32 / safe_scale),
            dark,
            reduced_motion,
            forced_colors,
        }
    }
}

/// One parsed media feature clause.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum MediaFeature {
    MinWidth(f32),
    MaxWidth(f32),
    WidthLt(f32),
    WidthGt(f32),
    MinHeight(f32),
    MaxHeight(f32),
    HeightLt(f32),
    HeightGt(f32),
    PrefersColorSchemeDark,
    PrefersColorSchemeLight,
    PrefersReducedMotionReduce,
    PrefersReducedMotionNoPreference,
    ForcedColorsActive,
    ForcedColorsNone,
}

impl MediaFeature {
    fn matches(&self, snapshot: &MediaSnapshot) -> bool {
        let w = round_half_dip(snapshot.width_dip);
        let h = round_half_dip(snapshot.height_dip);
        match *self {
            Self::MinWidth(v) => w >= v,
            Self::MaxWidth(v) => w <= v,
            Self::WidthLt(v) => w < v,
            Self::WidthGt(v) => w > v,
            Self::MinHeight(v) => h >= v,
            Self::MaxHeight(v) => h <= v,
            Self::HeightLt(v) => h < v,
            Self::HeightGt(v) => h > v,
            Self::PrefersColorSchemeDark => snapshot.dark,
            Self::PrefersColorSchemeLight => !snapshot.dark,
            Self::PrefersReducedMotionReduce => snapshot.reduced_motion,
            Self::PrefersReducedMotionNoPreference => !snapshot.reduced_motion,
            Self::ForcedColorsActive => snapshot.forced_colors,
            Self::ForcedColorsNone => !snapshot.forced_colors,
        }
    }
}

/// A parsed media query ready for O(1) evaluation against `MediaSnapshot`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ParsedMediaQuery {
    /// Non-empty conjunction of up to 4 features; `None` means syntactically unsupported
    /// (evaluates deterministically to `false`, matching CSS `matchMedia`).
    features: Option<Vec<MediaFeature>>,
}

impl ParsedMediaQuery {
    /// Parse a CSS Media Queries Level 3 / Level 4 query string.
    ///
    /// Unsupported syntax, out-of-range lengths, unmatched parentheses, or more
    /// than 4 `and`-joined clauses yield `ParsedMediaQuery { features: None }`,
    /// which deterministically evaluates to `false` without panicking.
    pub(crate) fn parse(raw: &str) -> Self {
        Self {
            features: parse_query(raw),
        }
    }

    /// Evaluate this query against `snapshot`.
    pub(crate) fn matches(&self, snapshot: &MediaSnapshot) -> bool {
        self.features
            .as_ref()
            .is_some_and(|features| features.iter().all(|f| f.matches(snapshot)))
    }

    /// True if the query parsed into a supported feature list.
    #[cfg(test)]
    pub(crate) fn is_valid(&self) -> bool {
        self.features.is_some()
    }
}

fn parse_query(raw: &str) -> Option<Vec<MediaFeature>> {
    let mut rest = raw.trim();
    if rest.is_empty() {
        return None;
    }

    let mut features = Vec::new();
    loop {
        if features.len() >= MAX_CLAUSES {
            return None;
        }
        rest = rest.strip_prefix('(')?;
        let close = rest.find(')')?;
        let inner = &rest[..close];
        // Reject nested parentheses inside a feature clause.
        if inner.contains('(') {
            return None;
        }
        let feature = parse_feature(inner)?;
        features.push(feature);

        rest = rest[close + 1..].trim_start();
        if rest.is_empty() {
            break;
        }
        // Must be followed by case-insensitive ASCII `and` + boundary before `(`.
        if rest.len() < 3 || !rest.as_bytes()[..3].eq_ignore_ascii_case(b"and") {
            return None;
        }
        let after_and = &rest[3..];
        let next = after_and.trim_start();
        // Require either whitespace or `(` right after `and` (rejects `android(...)`).
        if next.len() == after_and.len() && !next.starts_with('(') {
            return None;
        }
        if !next.starts_with('(') {
            return None;
        }
        rest = next;
    }

    if features.is_empty() {
        None
    } else {
        Some(features)
    }
}

fn parse_feature(inner: &str) -> Option<MediaFeature> {
    let trimmed = inner.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some((name, value)) = trimmed.split_once(':') {
        return parse_colon_feature(name.trim(), value.trim());
    }
    parse_range_feature(trimmed)
}

fn parse_colon_feature(name: &str, value: &str) -> Option<MediaFeature> {
    if name.eq_ignore_ascii_case("min-width") {
        return Some(MediaFeature::MinWidth(parse_length(value)?));
    }
    if name.eq_ignore_ascii_case("max-width") {
        return Some(MediaFeature::MaxWidth(parse_length(value)?));
    }
    if name.eq_ignore_ascii_case("min-height") {
        return Some(MediaFeature::MinHeight(parse_length(value)?));
    }
    if name.eq_ignore_ascii_case("max-height") {
        return Some(MediaFeature::MaxHeight(parse_length(value)?));
    }
    if name.eq_ignore_ascii_case("prefers-color-scheme") {
        if value.eq_ignore_ascii_case("dark") {
            return Some(MediaFeature::PrefersColorSchemeDark);
        }
        if value.eq_ignore_ascii_case("light") {
            return Some(MediaFeature::PrefersColorSchemeLight);
        }
        return None;
    }
    if name.eq_ignore_ascii_case("prefers-reduced-motion") {
        if value.eq_ignore_ascii_case("reduce") {
            return Some(MediaFeature::PrefersReducedMotionReduce);
        }
        if value.eq_ignore_ascii_case("no-preference") {
            return Some(MediaFeature::PrefersReducedMotionNoPreference);
        }
        return None;
    }
    if name.eq_ignore_ascii_case("forced-colors") {
        if value.eq_ignore_ascii_case("active") {
            return Some(MediaFeature::ForcedColorsActive);
        }
        if value.eq_ignore_ascii_case("none") {
            return Some(MediaFeature::ForcedColorsNone);
        }
        return None;
    }
    None
}

#[derive(Clone, Copy)]
enum RangeOp {
    Lt,
    Le,
    Gt,
    Ge,
}

#[derive(Clone, Copy)]
enum Axis {
    Width,
    Height,
}

fn parse_axis(token: &str) -> Option<Axis> {
    if token.eq_ignore_ascii_case("width") {
        Some(Axis::Width)
    } else if token.eq_ignore_ascii_case("height") {
        Some(Axis::Height)
    } else {
        None
    }
}

fn parse_range_feature(expr: &str) -> Option<MediaFeature> {
    // Check two-character operators before single-character ones so `<=`/`>=`
    // are not split as `<` / `>`.
    let (lhs, op, rhs) = if let Some((l, r)) = expr.split_once("<=") {
        (l.trim(), RangeOp::Le, r.trim())
    } else if let Some((l, r)) = expr.split_once(">=") {
        (l.trim(), RangeOp::Ge, r.trim())
    } else if let Some((l, r)) = expr.split_once('<') {
        (l.trim(), RangeOp::Lt, r.trim())
    } else if let Some((l, r)) = expr.split_once('>') {
        (l.trim(), RangeOp::Gt, r.trim())
    } else {
        return None;
    };

    // Reject chained range comparisons or duplicate operators (e.g. `640px <= width <= 1008px`
    // should be written as `(width >= 640px) and (width <= 1008px)`).
    if lhs.contains(['<', '>', '=']) || rhs.contains(['<', '>', '=']) {
        return None;
    }

    if let Some(axis) = parse_axis(lhs) {
        let len = parse_length(rhs)?;
        return Some(make_range_feature(axis, op, len));
    }
    if let Some(axis) = parse_axis(rhs) {
        let len = parse_length(lhs)?;
        let flipped = match op {
            RangeOp::Lt => RangeOp::Gt,
            RangeOp::Le => RangeOp::Ge,
            RangeOp::Gt => RangeOp::Lt,
            RangeOp::Ge => RangeOp::Le,
        };
        return Some(make_range_feature(axis, flipped, len));
    }
    None
}

fn make_range_feature(axis: Axis, op: RangeOp, len: f32) -> MediaFeature {
    match (axis, op) {
        (Axis::Width, RangeOp::Ge) => MediaFeature::MinWidth(len),
        (Axis::Width, RangeOp::Le) => MediaFeature::MaxWidth(len),
        (Axis::Width, RangeOp::Lt) => MediaFeature::WidthLt(len),
        (Axis::Width, RangeOp::Gt) => MediaFeature::WidthGt(len),
        (Axis::Height, RangeOp::Ge) => MediaFeature::MinHeight(len),
        (Axis::Height, RangeOp::Le) => MediaFeature::MaxHeight(len),
        (Axis::Height, RangeOp::Lt) => MediaFeature::HeightLt(len),
        (Axis::Height, RangeOp::Gt) => MediaFeature::HeightGt(len),
    }
}

fn parse_length(raw: &str) -> Option<f32> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let num_str = if s.len() >= 2 && s.as_bytes()[s.len() - 2..].eq_ignore_ascii_case(b"px") {
        &s[..s.len() - 2]
    } else if s.len() >= 3 && s.as_bytes()[s.len() - 3..].eq_ignore_ascii_case(b"dip") {
        &s[..s.len() - 3]
    } else {
        s
    };
    // Disallow whitespace between number and unit, signs, or non-ASCII digits.
    if num_str.is_empty()
        || num_str.starts_with(['+', '-'])
        || num_str.bytes().any(|b| b.is_ascii_whitespace())
    {
        return None;
    }
    let val = num_str.parse::<f32>().ok()?;
    if !val.is_finite() || !(0.0..=MAX_LENGTH_DIP).contains(&val) {
        return None;
    }
    Some(val)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap(width_dip: f32, height_dip: f32) -> MediaSnapshot {
        MediaSnapshot {
            width_dip,
            height_dip,
            dark: false,
            reduced_motion: false,
            forced_colors: false,
        }
    }

    #[test]
    fn parses_and_evaluates_min_max_width_and_height() {
        let min_w = ParsedMediaQuery::parse("(min-width: 640px)");
        let max_w = ParsedMediaQuery::parse("(max-width: 639dip)");
        let min_h = ParsedMediaQuery::parse("(min-height: 600)");
        let max_h = ParsedMediaQuery::parse("(max-height: 599px)");

        assert!(min_w.matches(&snap(640.0, 720.0)));
        assert!(!min_w.matches(&snap(639.5, 720.0)));
        assert!(max_w.matches(&snap(639.0, 720.0)));
        assert!(!max_w.matches(&snap(640.0, 720.0)));
        assert!(min_h.matches(&snap(1024.0, 600.0)));
        assert!(!min_h.matches(&snap(1024.0, 599.5)));
        assert!(max_h.matches(&snap(1024.0, 599.0)));
        assert!(!max_h.matches(&snap(1024.0, 600.0)));
    }

    #[test]
    fn parses_and_evaluates_mq4_range_syntax() {
        let lt = ParsedMediaQuery::parse("(width < 640px)");
        let le = ParsedMediaQuery::parse("(width <= 1007px)");
        let ge = ParsedMediaQuery::parse("(width >= 1008px)");
        let gt = ParsedMediaQuery::parse("(width > 1440px)");
        let h_lt = ParsedMediaQuery::parse("(height < 600px)");
        let h_ge = ParsedMediaQuery::parse("(height >= 600px)");
        let reversed = ParsedMediaQuery::parse("(1008px <= width)");

        assert!(lt.matches(&snap(639.5, 700.0)));
        assert!(!lt.matches(&snap(640.0, 700.0)));
        assert!(le.matches(&snap(1007.0, 700.0)));
        assert!(!le.matches(&snap(1008.0, 700.0)));
        assert!(ge.matches(&snap(1008.0, 700.0)));
        assert!(!ge.matches(&snap(1007.5, 700.0)));
        assert!(gt.matches(&snap(1440.5, 700.0)));
        assert!(!gt.matches(&snap(1440.0, 700.0)));
        assert!(h_lt.matches(&snap(1000.0, 599.0)));
        assert!(!h_lt.matches(&snap(1000.0, 600.0)));
        assert!(h_ge.matches(&snap(1000.0, 600.0)));
        assert!(reversed.matches(&snap(1008.0, 700.0)));
        assert!(!reversed.matches(&snap(1007.0, 700.0)));
    }

    #[test]
    fn parses_and_evaluates_os_preference_queries() {
        let dark_q = ParsedMediaQuery::parse("(prefers-color-scheme: dark)");
        let light_q = ParsedMediaQuery::parse("(prefers-color-scheme: light)");
        let reduce_q = ParsedMediaQuery::parse("(prefers-reduced-motion: reduce)");
        let no_pref_q = ParsedMediaQuery::parse("(prefers-reduced-motion: no-preference)");
        let hc_active = ParsedMediaQuery::parse("(forced-colors: active)");
        let hc_none = ParsedMediaQuery::parse("(forced-colors: none)");

        let light = MediaSnapshot {
            width_dip: 1024.0,
            height_dip: 720.0,
            dark: false,
            reduced_motion: false,
            forced_colors: false,
        };
        let dark_hc = MediaSnapshot {
            width_dip: 1024.0,
            height_dip: 720.0,
            dark: true,
            reduced_motion: true,
            forced_colors: true,
        };

        assert!(!dark_q.matches(&light) && light_q.matches(&light));
        assert!(dark_q.matches(&dark_hc) && !light_q.matches(&dark_hc));
        assert!(!reduce_q.matches(&light) && no_pref_q.matches(&light));
        assert!(reduce_q.matches(&dark_hc) && !no_pref_q.matches(&dark_hc));
        assert!(!hc_active.matches(&light) && hc_none.matches(&light));
        assert!(hc_active.matches(&dark_hc) && !hc_none.matches(&dark_hc));
    }

    #[test]
    fn case_insensitive_and_whitespace_tolerant_with_up_to_four_clauses() {
        let q = ParsedMediaQuery::parse(
            "  ( MIN-WIDTH : 640PX )  AND  ( width <= 1007DIP )  and  (Prefers-Color-Scheme: DARK)  and  (forced-colors: none) ",
        );
        assert!(q.is_valid());
        let matching = MediaSnapshot {
            width_dip: 800.0,
            height_dip: 600.0,
            dark: true,
            reduced_motion: false,
            forced_colors: false,
        };
        assert!(q.matches(&matching));
        assert!(!q.matches(&MediaSnapshot {
            width_dip: 1008.0,
            ..matching
        }));
        assert!(!q.matches(&MediaSnapshot {
            dark: false,
            ..matching
        }));
    }

    #[test]
    fn rejects_invalid_or_overlong_queries_without_panicking() {
        let invalid = [
            "",
            "   ",
            "min-width: 640px",
            "(min-width: 640px",
            "((min-width: 640px))",
            "(min-width: -10px)",
            "(min-width: 16385px)",
            "(min-width: NaNpx)",
            "(min-width: inf)",
            "(min-width: 640em)",
            "(min-width: 640 px)",
            "(width == 640px)",
            "(640px <= width <= 1008px)",
            "(prefers-color-scheme: sepia)",
            "(prefers-reduced-motion: slow)",
            "(forced-colors: maybe)",
            "(hover: hover)",
            "(min-width: 640px) or (max-width: 1007px)",
            "(min-width: 640px) android (max-width: 1007px)",
            "(min-width: 640px) and ",
            // 5 clauses exceeds MAX_CLAUSES = 4.
            "(min-width: 100px) and (max-width: 2000px) and (min-height: 100px) and (max-height: 2000px) and (forced-colors: none)",
        ];
        let s = snap(800.0, 600.0);
        for raw in invalid {
            let parsed = ParsedMediaQuery::parse(raw);
            assert!(!parsed.is_valid(), "expected invalid: {raw:?}");
            assert!(!parsed.matches(&s), "expected false for invalid: {raw:?}");
        }
    }

    #[test]
    fn half_dip_epsilon_prevents_fractional_dpi_flicker() {
        let expanded = ParsedMediaQuery::parse("(min-width: 1008px)");
        let medium = ParsedMediaQuery::parse("(min-width: 640px)");

        // 125% DPI: 1008 * 1.25 = 1260px
        let s125 = MediaSnapshot::from_client_px(1260, 900, 1.25, false, false, false);
        assert_eq!(s125.width_dip, 1008.0);
        assert!(expanded.matches(&s125));

        // 150% DPI: 640 * 1.5 = 960px, 1008 * 1.5 = 1512px
        let s150_med = MediaSnapshot::from_client_px(960, 900, 1.5, false, false, false);
        assert_eq!(s150_med.width_dip, 640.0);
        assert!(medium.matches(&s150_med));

        let s150_exp = MediaSnapshot::from_client_px(1512, 900, 1.5, false, false, false);
        assert_eq!(s150_exp.width_dip, 1008.0);
        assert!(expanded.matches(&s150_exp));

        // Slightly below 1008 due to 175% DPI rounding (1764 / 1.75 = 1008.0; 1763 / 1.75 = 1007.428 -> 1007.5)
        let s175_under = MediaSnapshot::from_client_px(1763, 900, 1.75, false, false, false);
        assert_eq!(s175_under.width_dip, 1007.5);
        assert!(!expanded.matches(&s175_under));

        // Tiny floating point drift just under 1008 (1007.85 -> rounds to 1008.0)
        assert!(expanded.matches(&snap(1007.85, 720.0)));
    }
}
