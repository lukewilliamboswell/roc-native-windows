//! Pure Windows printing layout geometry, page range parsing, DPI scaling,
//! and anti-OOM horizontal band slicing.
//!
//! Designed to drive `PrintDlgExW` + banded `vello_cpu` rasterization into a
//! GDI printer `HDC` without ever allocating a full-page 600–1200 DPI bitmap:
//! - Page range parser (`"1, 3-5"`) with deduplication, sorted expansion,
//!   bounds clamping, and strict rejection of malformed, zero, or inverted
//!   ranges.
//! - Paper size and margin conversions across DIPs (96/in), inches, and
//!   millimeters, with orientation handling and hardware-margin clamping.
//! - Quality-tier DPI capping (`Draft`: 150, `Standard`: 300, `High`: 600) and
//!   `FitToPage`, `FillPage`, `ActualSize`, and `CustomScale` centering.
//! - Overflow-safe horizontal strip slicer (default 512 px strip height)
//!   guaranteeing contiguous, non-overlapping coverage of both render space and
//!   physical printer device space.

use std::collections::BTreeSet;
use std::fmt;

/// Device-independent pixels per inch (standard Windows / CSS DIP scale).
pub const DIP_PER_INCH: f64 = 96.0;

/// Millimeters per inch (exact international definition).
pub const MM_PER_INCH: f64 = 25.4;

/// Default horizontal strip height in pixels for banded `vello_cpu` rasterization.
pub const DEFAULT_BAND_HEIGHT_PX: u32 = 512;

/// Default user page margin in DIPs (0.375 inches).
pub const DEFAULT_MARGIN_DIP: f64 = 36.0;

/// Minimum assumed printer DPI when `GetDeviceCaps` reports an abnormally low
/// or zero value.
pub const MIN_PRINTER_DPI: u32 = 72;

/// Maximum pages permitted in a single print job (`Win.Print.pages`).
pub const MAX_PRINT_PAGES: u32 = 256;

/// Maximum single render dimension (width or height in pixels) accepted by
/// layout arithmetic to keep scratch buffers bounded and overflow-free.
pub const MAX_RENDER_DIM_PX: u32 = 65_536;

/// Convert inches to DIPs (96 DIP/inch).
#[must_use]
pub fn inches_to_dip(inches: f64) -> f64 {
    inches * DIP_PER_INCH
}

/// Convert millimeters to DIPs.
#[must_use]
pub fn mm_to_dip(mm: f64) -> f64 {
    (mm / MM_PER_INCH) * DIP_PER_INCH
}

/// Convert DIPs to inches.
#[must_use]
pub fn dip_to_inches(dip: f64) -> f64 {
    dip / DIP_PER_INCH
}

/// Convert DIPs to millimeters.
#[must_use]
pub fn dip_to_mm(dip: f64) -> f64 {
    (dip / DIP_PER_INCH) * MM_PER_INCH
}

/// Convert physical pixels at `dpi` to DIPs.
#[must_use]
pub fn px_to_dip(px: u32, dpi: u32) -> f64 {
    let eff_dpi = f64::from(dpi.max(1));
    f64::from(px) * DIP_PER_INCH / eff_dpi
}

/// Convert DIPs to rounded physical pixels at `dpi`, returning `None` on
/// non-finite, negative, or overflowing values.
#[must_use]
pub fn dip_to_px_checked(dip: f64, dpi: u32) -> Option<u32> {
    if !dip.is_finite() || dip < 0.0 || dpi == 0 {
        return None;
    }
    let px = (dip * f64::from(dpi) / DIP_PER_INCH).round();
    if !px.is_finite() || px < 0.0 || px > f64::from(u32::MAX) {
        return None;
    }
    Some(px as u32)
}

/// A 1-based inclusive page range (`start <= end`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PageRange {
    pub start: u32,
    pub end: u32,
}

/// Errors produced while parsing or expanding page ranges.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PageRangeError {
    /// Input string or document page count was empty.
    Empty,
    /// A comma-separated token was empty or syntactically invalid.
    MalformedToken,
    /// Page number `0` was specified (pages are 1-based).
    ZeroPage,
    /// Range had `start > end` (e.g. `"5-3"`).
    InvertedRange { start: u32, end: u32 },
    /// Numeric value overflowed `u32`.
    Overflow,
    /// Range started past the document's `total_pages` (or clamping yielded no
    /// pages in `1..=total_pages`).
    OutOfBounds { page: u32, total_pages: u32 },
    /// Expanded page set exceeded `MAX_PRINT_PAGES`.
    TooManyPages { count: usize, limit: u32 },
}

impl fmt::Display for PageRangeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => f.write_str("page range is empty"),
            Self::MalformedToken => f.write_str("malformed page range token"),
            Self::ZeroPage => f.write_str("page numbers are 1-based; page 0 is invalid"),
            Self::InvertedRange { start, end } => {
                write!(f, "inverted page range {start}-{end}")
            }
            Self::Overflow => f.write_str("page number overflowed u32"),
            Self::OutOfBounds { page, total_pages } => {
                write!(f, "page {page} exceeds document page count {total_pages}")
            }
            Self::TooManyPages { count, limit } => {
                write!(f, "selected {count} pages exceeds limit {limit}")
            }
        }
    }
}

impl std::error::Error for PageRangeError {}

fn parse_positive_page(raw: &str) -> Result<u32, PageRangeError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || !trimmed.bytes().all(|b| b.is_ascii_digit()) {
        return Err(PageRangeError::MalformedToken);
    }
    let page = trimmed
        .parse::<u32>()
        .map_err(|_| PageRangeError::Overflow)?;
    if page == 0 {
        return Err(PageRangeError::ZeroPage);
    }
    Ok(page)
}

/// Parse a user-supplied page range expression (such as `"1, 3-5, 2"`) into a
/// sorted, deduplicated list of 1-based page numbers clamped to
/// `1..=total_pages`.
///
/// - Rejects empty input, empty segments (`"1,,2"`), non-digits, extra hyphens,
///   page `0`, and inverted ranges (`"5-3"`).
/// - Clamps range upper bounds exceeding `total_pages` when `start <= total_pages`.
/// - Returns [`PageRangeError::OutOfBounds`] if no specified page falls within
///   `1..=total_pages` (for example `"10-12"` on a 5-page document).
pub fn parse_page_ranges(input: &str, total_pages: u32) -> Result<Vec<u32>, PageRangeError> {
    if total_pages == 0 {
        return Err(PageRangeError::Empty);
    }
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err(PageRangeError::Empty);
    }

    let mut ranges = Vec::new();
    for part in trimmed.split(',') {
        let token = part.trim();
        if token.is_empty() {
            return Err(PageRangeError::MalformedToken);
        }
        if let Some((left, right)) = token.split_once('-') {
            if right.contains('-') {
                return Err(PageRangeError::MalformedToken);
            }
            let start = parse_positive_page(left)?;
            let end = parse_positive_page(right)?;
            if start > end {
                return Err(PageRangeError::InvertedRange { start, end });
            }
            ranges.push(PageRange { start, end });
        } else {
            let page = parse_positive_page(token)?;
            ranges.push(PageRange {
                start: page,
                end: page,
            });
        }
    }

    merge_page_ranges(&ranges, total_pages)
}

/// Merge, clamp to `1..=total_pages`, deduplicate, and sort a slice of
/// [`PageRange`] structs (for example from Win32 `PRINTPAGERANGE` buffers).
pub fn merge_page_ranges(
    ranges: &[PageRange],
    total_pages: u32,
) -> Result<Vec<u32>, PageRangeError> {
    if total_pages == 0 || ranges.is_empty() {
        return Err(PageRangeError::Empty);
    }

    let mut pages = BTreeSet::new();
    let mut first_oob: Option<u32> = None;

    for &range in ranges {
        if range.start == 0 || range.end == 0 {
            return Err(PageRangeError::ZeroPage);
        }
        if range.start > range.end {
            return Err(PageRangeError::InvertedRange {
                start: range.start,
                end: range.end,
            });
        }
        if range.start > total_pages {
            first_oob.get_or_insert(range.start);
            continue;
        }
        let clamped_end = range.end.min(total_pages);
        for page in range.start..=clamped_end {
            pages.insert(page);
            if pages.len() > MAX_PRINT_PAGES as usize {
                return Err(PageRangeError::TooManyPages {
                    count: pages.len(),
                    limit: MAX_PRINT_PAGES,
                });
            }
        }
    }

    if pages.is_empty() {
        return Err(PageRangeError::OutOfBounds {
            page: first_oob.unwrap_or(total_pages.saturating_add(1)),
            total_pages,
        });
    }

    Ok(pages.into_iter().collect())
}

/// Page orientation.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Orientation {
    #[default]
    Portrait,
    Landscape,
}

/// Rasterization quality tier capping effective render DPI to prevent printer
/// OOM spikes at 1200+ DPI.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PrintQuality {
    /// Capped at 150 DPI.
    Draft,
    /// Capped at 300 DPI (default).
    #[default]
    Standard,
    /// Capped at 600 DPI.
    High,
}

impl PrintQuality {
    /// Maximum render DPI for this quality tier.
    #[must_use]
    pub const fn max_dpi(self) -> u32 {
        match self {
            Self::Draft => 150,
            Self::Standard => 300,
            Self::High => 600,
        }
    }

    /// Compute the effective rasterization DPI from the hardware printer DPI.
    #[must_use]
    pub fn effective_dpi(self, printer_dpi: u32) -> u32 {
        printer_dpi.max(MIN_PRINTER_DPI).min(self.max_dpi())
    }
}

/// How scene/page content DIP dimensions are scaled onto the printable rect.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum ScaleMode {
    /// Preserve aspect ratio and fit completely inside the printable rect.
    #[default]
    FitToPage,
    /// Preserve aspect ratio and fill the printable rect (may clip one axis).
    FillPage,
    /// Render at 1:1 DIP size (`scale = 1.0`).
    ActualSize,
    /// Explicit positive uniform scale multiplier (e.g. `0.75` for 75%).
    CustomScale(f64),
}

/// Physical paper dimensions in DIPs.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PaperSizeDip {
    pub width_dip: f64,
    pub height_dip: f64,
}

impl PaperSizeDip {
    /// US Letter (8.5 × 11 inches = 816 × 1056 DIPs).
    pub const LETTER: Self = Self {
        width_dip: 8.5 * DIP_PER_INCH,
        height_dip: 11.0 * DIP_PER_INCH,
    };

    /// US Legal (8.5 × 14 inches = 816 × 1344 DIPs).
    pub const LEGAL: Self = Self {
        width_dip: 8.5 * DIP_PER_INCH,
        height_dip: 14.0 * DIP_PER_INCH,
    };

    /// ISO A4 (210 × 297 mm).
    pub const A4: Self = Self {
        width_dip: (210.0 / MM_PER_INCH) * DIP_PER_INCH,
        height_dip: (297.0 / MM_PER_INCH) * DIP_PER_INCH,
    };

    /// ISO A3 (297 × 420 mm).
    pub const A3: Self = Self {
        width_dip: (297.0 / MM_PER_INCH) * DIP_PER_INCH,
        height_dip: (420.0 / MM_PER_INCH) * DIP_PER_INCH,
    };

    /// Construct paper size from inches.
    #[must_use]
    pub fn from_inches(width_in: f64, height_in: f64) -> Self {
        Self {
            width_dip: inches_to_dip(width_in),
            height_dip: inches_to_dip(height_in),
        }
    }

    /// Construct paper size from millimeters.
    #[must_use]
    pub fn from_mm(width_mm: f64, height_mm: f64) -> Self {
        Self {
            width_dip: mm_to_dip(width_mm),
            height_dip: mm_to_dip(height_mm),
        }
    }

    /// Return paper dimensions oriented according to `orientation`.
    #[must_use]
    pub fn oriented(self, orientation: Orientation) -> Self {
        let short = self.width_dip.min(self.height_dip);
        let long = self.width_dip.max(self.height_dip);
        match orientation {
            Orientation::Portrait => Self {
                width_dip: short,
                height_dip: long,
            },
            Orientation::Landscape => Self {
                width_dip: long,
                height_dip: short,
            },
        }
    }
}

/// Page margins in DIPs.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MarginsDip {
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
    pub left: f64,
}

impl Default for MarginsDip {
    fn default() -> Self {
        Self::uniform(DEFAULT_MARGIN_DIP)
    }
}

impl MarginsDip {
    /// Uniform margin on all four edges in DIPs.
    #[must_use]
    pub const fn uniform(dip: f64) -> Self {
        Self {
            top: dip,
            right: dip,
            bottom: dip,
            left: dip,
        }
    }

    /// Construct margins from inches.
    #[must_use]
    pub fn from_inches(top: f64, right: f64, bottom: f64, left: f64) -> Self {
        Self {
            top: inches_to_dip(top),
            right: inches_to_dip(right),
            bottom: inches_to_dip(bottom),
            left: inches_to_dip(left),
        }
    }

    /// Construct margins from millimeters.
    #[must_use]
    pub fn from_mm(top: f64, right: f64, bottom: f64, left: f64) -> Self {
        Self {
            top: mm_to_dip(top),
            right: mm_to_dip(right),
            bottom: mm_to_dip(bottom),
            left: mm_to_dip(left),
        }
    }
}

/// Rectangle in DIP coordinates.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RectDip {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

/// Hardware capabilities queried from a Windows printer `HDC` via
/// `GetDeviceCaps`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PrinterMetrics {
    /// `LOGPIXELSX`.
    pub dpi_x: u32,
    /// `LOGPIXELSY`.
    pub dpi_y: u32,
    /// `PHYSICALWIDTH` in device pixels.
    pub physical_width_px: u32,
    /// `PHYSICALHEIGHT` in device pixels.
    pub physical_height_px: u32,
    /// `HORZRES` (hardware printable width in device pixels).
    pub printable_width_px: u32,
    /// `VERTRES` (hardware printable height in device pixels).
    pub printable_height_px: u32,
    /// `PHYSICALOFFSETX` (unprintable left border in device pixels).
    pub physical_offset_x_px: u32,
    /// `PHYSICALOFFSETY` (unprintable top border in device pixels).
    pub physical_offset_y_px: u32,
}

impl PrinterMetrics {
    /// Construct synthetic full-bleed or offset metrics from a [`PaperSizeDip`],
    /// DPI, and uniform hardware unprintable border (helpful for tests and spec
    /// runner stubs).
    #[must_use]
    pub fn from_paper(paper: PaperSizeDip, dpi: u32, hardware_border_dip: f64) -> Option<Self> {
        let eff_dpi = dpi.max(MIN_PRINTER_DPI);
        let phys_w = dip_to_px_checked(paper.width_dip, eff_dpi)?;
        let phys_h = dip_to_px_checked(paper.height_dip, eff_dpi)?;
        let border = dip_to_px_checked(hardware_border_dip.max(0.0), eff_dpi)?;
        let printable_w = phys_w.checked_sub(border.checked_mul(2)?)?;
        let printable_h = phys_h.checked_sub(border.checked_mul(2)?)?;
        Some(Self {
            dpi_x: eff_dpi,
            dpi_y: eff_dpi,
            physical_width_px: phys_w,
            physical_height_px: phys_h,
            printable_width_px: printable_w,
            printable_height_px: printable_h,
            physical_offset_x_px: border,
            physical_offset_y_px: border,
        })
    }

    /// Return metrics oriented to match `orientation`, swapping axes if the
    /// printer paper orientation differs from the requested orientation.
    #[must_use]
    pub const fn oriented(self, orientation: Orientation) -> Self {
        let is_landscape = self.physical_width_px > self.physical_height_px;
        let want_landscape = matches!(orientation, Orientation::Landscape);
        if is_landscape == want_landscape {
            self
        } else {
            Self {
                dpi_x: self.dpi_y,
                dpi_y: self.dpi_x,
                physical_width_px: self.physical_height_px,
                physical_height_px: self.physical_width_px,
                printable_width_px: self.printable_height_px,
                printable_height_px: self.printable_width_px,
                physical_offset_x_px: self.physical_offset_y_px,
                physical_offset_y_px: self.physical_offset_x_px,
            }
        }
    }
}

/// Errors produced during print layout or band calculation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PrintLayoutError {
    InvalidDpi,
    InvalidPaperMetrics,
    InvalidContentSize,
    InvalidMargins,
    InvalidScale,
    PrintableAreaEmpty,
    InvalidBandHeight,
    DimensionOverflow,
}

impl fmt::Display for PrintLayoutError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidDpi => f.write_str("printer DPI must be positive"),
            Self::InvalidPaperMetrics => {
                f.write_str("printer physical/printable metrics are invalid")
            }
            Self::InvalidContentSize => {
                f.write_str("content dimensions must be finite and positive")
            }
            Self::InvalidMargins => f.write_str("margins must be finite and non-negative"),
            Self::InvalidScale => f.write_str("custom print scale must be finite and positive"),
            Self::PrintableAreaEmpty => {
                f.write_str("margins leave zero printable area on the page")
            }
            Self::InvalidBandHeight => f.write_str("band height must be at least 1 pixel"),
            Self::DimensionOverflow => f.write_str("computed render dimensions overflowed limits"),
        }
    }
}

impl std::error::Error for PrintLayoutError {}

/// Complete computed geometry for printing one page.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PageLayout {
    /// Effective rasterization DPI along X (capped by [`PrintQuality`]).
    pub render_dpi_x: u32,
    /// Effective rasterization DPI along Y (capped by [`PrintQuality`]).
    pub render_dpi_y: u32,
    /// Target render bitmap width in pixels at `render_dpi_x`.
    pub target_width_px: u32,
    /// Target render bitmap height in pixels at `render_dpi_y`.
    pub target_height_px: u32,
    /// Destination X in printer device coordinates (relative to printable
    /// origin, ready for `StretchDIBits`).
    pub device_dest_x_px: u32,
    /// Destination Y in printer device coordinates (relative to printable
    /// origin, ready for `StretchDIBits`).
    pub device_dest_y_px: u32,
    /// Destination width in printer device pixels for `StretchDIBits`.
    pub device_dest_width_px: u32,
    /// Destination height in printer device pixels for `StretchDIBits`.
    pub device_dest_height_px: u32,
    /// Effective printable rectangle in physical-page DIPs after clamping user
    /// margins against hardware unprintable margins.
    pub printable_rect_dip: RectDip,
    /// Centered content rectangle in printable-rect-local DIPs.
    pub content_rect_dip: RectDip,
    /// Effective uniform scale factor applied to content DIPs.
    pub scale: f64,
    /// Horizontal centering offset inside `printable_rect_dip` (in DIPs).
    pub offset_x_dip: f64,
    /// Vertical centering offset inside `printable_rect_dip` (in DIPs).
    pub offset_y_dip: f64,
}

/// One horizontal rasterization band covering a contiguous slice of the page.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BandSlice {
    /// Zero-based strip index.
    pub index: u32,
    /// Top pixel row in render bitmap coordinates (`[0, target_height_px)`).
    pub src_y_px: u32,
    /// Height in render pixels (`1..=band_height_px`).
    pub height_px: u32,
    /// Vertical translation offset in DIPs for `Affine::translate((0.0, -y_offset_dip))`.
    pub y_offset_dip: f64,
    /// Top destination pixel row in printer device coordinates.
    pub device_y_px: u32,
    /// Destination band height in printer device pixels.
    pub device_height_px: u32,
}

impl BandSlice {
    /// Overflow-safe BGRA8 (`4 bytes/pixel`) scratch buffer size in bytes for a
    /// strip of width `target_width_px`.
    #[must_use]
    pub fn buffer_bytes(&self, target_width_px: u32) -> Option<usize> {
        let pixels = u64::from(target_width_px).checked_mul(u64::from(self.height_px))?;
        let bytes = pixels.checked_mul(4)?;
        usize::try_from(bytes).ok()
    }
}

/// Compute the page geometry, clamped margins, scale & centering, and target
/// render / printer device pixel dimensions.
pub fn compute_page_layout(
    metrics: &PrinterMetrics,
    content_size_dip: (f64, f64),
    orientation: Orientation,
    margins: MarginsDip,
    scale_mode: ScaleMode,
    quality: PrintQuality,
) -> Result<PageLayout, PrintLayoutError> {
    let m = metrics.oriented(orientation);

    if m.dpi_x == 0 || m.dpi_y == 0 {
        return Err(PrintLayoutError::InvalidDpi);
    }
    if m.printable_width_px == 0 || m.printable_height_px == 0 {
        return Err(PrintLayoutError::InvalidPaperMetrics);
    }

    let phys_w_px = m
        .physical_width_px
        .max(m.physical_offset_x_px.saturating_add(m.printable_width_px));
    let phys_h_px = m
        .physical_height_px
        .max(m.physical_offset_y_px.saturating_add(m.printable_height_px));

    let (content_w, content_h) = content_size_dip;
    if !content_w.is_finite() || !content_h.is_finite() || content_w <= 0.0 || content_h <= 0.0 {
        return Err(PrintLayoutError::InvalidContentSize);
    }

    if !margins.top.is_finite()
        || !margins.right.is_finite()
        || !margins.bottom.is_finite()
        || !margins.left.is_finite()
        || margins.top < 0.0
        || margins.right < 0.0
        || margins.bottom < 0.0
        || margins.left < 0.0
    {
        return Err(PrintLayoutError::InvalidMargins);
    }

    let eff_printer_dpi_x = m.dpi_x.max(MIN_PRINTER_DPI);
    let eff_printer_dpi_y = m.dpi_y.max(MIN_PRINTER_DPI);

    let phys_w_dip = px_to_dip(phys_w_px, eff_printer_dpi_x);
    let phys_h_dip = px_to_dip(phys_h_px, eff_printer_dpi_y);

    // Hardware unprintable margins in DIPs.
    let hw_left_dip = px_to_dip(m.physical_offset_x_px, eff_printer_dpi_x);
    let hw_top_dip = px_to_dip(m.physical_offset_y_px, eff_printer_dpi_y);
    let hw_right_px =
        phys_w_px.saturating_sub(m.physical_offset_x_px.saturating_add(m.printable_width_px));
    let hw_bottom_px =
        phys_h_px.saturating_sub(m.physical_offset_y_px.saturating_add(m.printable_height_px));
    let hw_right_dip = px_to_dip(hw_right_px, eff_printer_dpi_x);
    let hw_bottom_dip = px_to_dip(hw_bottom_px, eff_printer_dpi_y);

    // Effective margins are never smaller than the printer's unprintable border.
    let eff_left = margins.left.max(hw_left_dip);
    let eff_top = margins.top.max(hw_top_dip);
    let eff_right = margins.right.max(hw_right_dip);
    let eff_bottom = margins.bottom.max(hw_bottom_dip);

    let avail_w_dip = phys_w_dip - eff_left - eff_right;
    let avail_h_dip = phys_h_dip - eff_top - eff_bottom;
    if avail_w_dip <= 0.0 || avail_h_dip <= 0.0 {
        return Err(PrintLayoutError::PrintableAreaEmpty);
    }

    let scale = match scale_mode {
        ScaleMode::FitToPage => (avail_w_dip / content_w).min(avail_h_dip / content_h),
        ScaleMode::FillPage => (avail_w_dip / content_w).max(avail_h_dip / content_h),
        ScaleMode::ActualSize => 1.0,
        ScaleMode::CustomScale(s) => {
            if !s.is_finite() || s <= 0.0 {
                return Err(PrintLayoutError::InvalidScale);
            }
            s
        }
    };

    if !scale.is_finite() || scale <= 0.0 {
        return Err(PrintLayoutError::InvalidScale);
    }

    let scaled_w_dip = content_w * scale;
    let scaled_h_dip = content_h * scale;
    let offset_x_dip = (avail_w_dip - scaled_w_dip) * 0.5;
    let offset_y_dip = (avail_h_dip - scaled_h_dip) * 0.5;

    let render_dpi_x = quality.effective_dpi(eff_printer_dpi_x);
    let render_dpi_y = quality.effective_dpi(eff_printer_dpi_y);

    let target_width_px = dip_to_px_checked(avail_w_dip, render_dpi_x)
        .filter(|&v| v > 0 && v <= MAX_RENDER_DIM_PX)
        .ok_or(PrintLayoutError::DimensionOverflow)?;
    let target_height_px = dip_to_px_checked(avail_h_dip, render_dpi_y)
        .filter(|&v| v > 0 && v <= MAX_RENDER_DIM_PX)
        .ok_or(PrintLayoutError::DimensionOverflow)?;

    // Device destination rect relative to the printable origin (PHYSICALOFFSETX/Y).
    let dest_x_dip = (eff_left - hw_left_dip).max(0.0);
    let dest_y_dip = (eff_top - hw_top_dip).max(0.0);

    let device_dest_x_px = dip_to_px_checked(dest_x_dip, eff_printer_dpi_x)
        .ok_or(PrintLayoutError::DimensionOverflow)?
        .min(m.printable_width_px.saturating_sub(1));
    let device_dest_y_px = dip_to_px_checked(dest_y_dip, eff_printer_dpi_y)
        .ok_or(PrintLayoutError::DimensionOverflow)?
        .min(m.printable_height_px.saturating_sub(1));

    let max_dest_w = m.printable_width_px.saturating_sub(device_dest_x_px);
    let max_dest_h = m.printable_height_px.saturating_sub(device_dest_y_px);

    let device_dest_width_px = dip_to_px_checked(avail_w_dip, eff_printer_dpi_x)
        .ok_or(PrintLayoutError::DimensionOverflow)?
        .clamp(1, max_dest_w.max(1));
    let device_dest_height_px = dip_to_px_checked(avail_h_dip, eff_printer_dpi_y)
        .ok_or(PrintLayoutError::DimensionOverflow)?
        .clamp(1, max_dest_h.max(1));

    Ok(PageLayout {
        render_dpi_x,
        render_dpi_y,
        target_width_px,
        target_height_px,
        device_dest_x_px,
        device_dest_y_px,
        device_dest_width_px,
        device_dest_height_px,
        printable_rect_dip: RectDip {
            x: eff_left,
            y: eff_top,
            width: avail_w_dip,
            height: avail_h_dip,
        },
        content_rect_dip: RectDip {
            x: offset_x_dip,
            y: offset_y_dip,
            width: scaled_w_dip,
            height: scaled_h_dip,
        },
        scale,
        offset_x_dip,
        offset_y_dip,
    })
}

/// Slice a [`PageLayout`] into horizontal bands of height `<= band_height_px`
/// (use [`DEFAULT_BAND_HEIGHT_PX`] = `512`).
///
/// Guarantees:
/// - Render strips partition `[0, layout.target_height_px)` with zero gaps and
///   zero overlaps.
/// - Device destination strips partition
///   `[layout.device_dest_y_px, layout.device_dest_y_px + layout.device_dest_height_px)`
///   with zero gaps and zero overlaps.
/// - All integer arithmetic uses overflow-checked `u64` intermediates.
pub fn slice_bands(
    layout: &PageLayout,
    band_height_px: u32,
) -> Result<Vec<BandSlice>, PrintLayoutError> {
    if band_height_px == 0 {
        return Err(PrintLayoutError::InvalidBandHeight);
    }
    if layout.target_width_px == 0 || layout.target_height_px == 0 {
        return Err(PrintLayoutError::PrintableAreaEmpty);
    }

    let total_src = u64::from(layout.target_height_px);
    let total_dev = u64::from(layout.device_dest_height_px);
    let base_dev_y = u64::from(layout.device_dest_y_px);
    let step = u64::from(band_height_px);

    let band_count = total_src.div_ceil(step);
    let cap = usize::try_from(band_count).map_err(|_| PrintLayoutError::DimensionOverflow)?;
    let mut bands = Vec::with_capacity(cap);

    let mut src_y: u64 = 0;
    let mut prev_dev_end: u64 = 0;
    let mut index: u32 = 0;

    while src_y < total_src {
        let next_src_y = src_y.saturating_add(step).min(total_src);
        let height_px =
            u32::try_from(next_src_y - src_y).map_err(|_| PrintLayoutError::DimensionOverflow)?;

        // Map cumulative source boundary proportionally onto device space so
        // adjacent strips share exact boundaries with zero rounding drift.
        let next_dev_end = if next_src_y == total_src {
            total_dev
        } else {
            next_src_y
                .checked_mul(total_dev)
                .ok_or(PrintLayoutError::DimensionOverflow)?
                / total_src
        };

        let dev_y_u64 = base_dev_y
            .checked_add(prev_dev_end)
            .ok_or(PrintLayoutError::DimensionOverflow)?;
        let dev_h_u64 = next_dev_end.saturating_sub(prev_dev_end);

        let src_y_px = u32::try_from(src_y).map_err(|_| PrintLayoutError::DimensionOverflow)?;
        let device_y_px =
            u32::try_from(dev_y_u64).map_err(|_| PrintLayoutError::DimensionOverflow)?;
        let device_height_px =
            u32::try_from(dev_h_u64).map_err(|_| PrintLayoutError::DimensionOverflow)?;

        bands.push(BandSlice {
            index,
            src_y_px,
            height_px,
            y_offset_dip: px_to_dip(src_y_px, layout.render_dpi_y),
            device_y_px,
            device_height_px,
        });

        src_y = next_src_y;
        prev_dev_end = next_dev_end;
        index = index
            .checked_add(1)
            .ok_or(PrintLayoutError::DimensionOverflow)?;
    }

    Ok(bands)
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn page_range_parser_expands_dedups_and_clamps() {
        assert_eq!(parse_page_ranges("1, 3-5", 10), Ok(vec![1, 3, 4, 5]));
        assert_eq!(
            parse_page_ranges("5, 2-4, 3, 1", 10),
            Ok(vec![1, 2, 3, 4, 5])
        );
        // Upper bound clamped to document page count
        assert_eq!(parse_page_ranges("1, 3-9", 5), Ok(vec![1, 3, 4, 5]));
        // Single page
        assert_eq!(parse_page_ranges("2", 2), Ok(vec![2]));
    }

    #[test]
    fn page_range_parser_rejects_malformed_zero_inverted_and_oob() {
        assert_eq!(parse_page_ranges("", 5), Err(PageRangeError::Empty));
        assert_eq!(parse_page_ranges("   ", 5), Err(PageRangeError::Empty));
        assert_eq!(parse_page_ranges("1", 0), Err(PageRangeError::Empty));
        assert_eq!(parse_page_ranges("0", 5), Err(PageRangeError::ZeroPage));
        assert_eq!(parse_page_ranges("0-3", 5), Err(PageRangeError::ZeroPage));
        assert_eq!(
            parse_page_ranges("5-3", 10),
            Err(PageRangeError::InvertedRange { start: 5, end: 3 })
        );
        assert_eq!(
            parse_page_ranges("1,,2", 5),
            Err(PageRangeError::MalformedToken)
        );
        assert_eq!(
            parse_page_ranges("1-", 5),
            Err(PageRangeError::MalformedToken)
        );
        assert_eq!(
            parse_page_ranges("-3", 5),
            Err(PageRangeError::MalformedToken)
        );
        assert_eq!(
            parse_page_ranges("1-2-3", 5),
            Err(PageRangeError::MalformedToken)
        );
        assert_eq!(
            parse_page_ranges("abc", 5),
            Err(PageRangeError::MalformedToken)
        );
        assert_eq!(
            parse_page_ranges("9-12", 5),
            Err(PageRangeError::OutOfBounds {
                page: 9,
                total_pages: 5
            })
        );
        assert_eq!(
            parse_page_ranges("99999999999999999999", 5),
            Err(PageRangeError::Overflow)
        );
    }

    #[test]
    fn unit_conversions_and_paper_orientation() {
        assert!((inches_to_dip(8.5) - 816.0).abs() < 1e-6);
        assert!((dip_to_inches(96.0) - 1.0).abs() < 1e-6);
        assert!((mm_to_dip(25.4) - 96.0).abs() < 1e-6);
        assert!((dip_to_mm(96.0) - 25.4).abs() < 1e-6);

        let portrait = PaperSizeDip::LETTER.oriented(Orientation::Portrait);
        let landscape = PaperSizeDip::LETTER.oriented(Orientation::Landscape);
        assert!(portrait.width_dip < portrait.height_dip);
        assert!(landscape.width_dip > landscape.height_dip);
        assert!((portrait.width_dip - landscape.height_dip).abs() < 1e-6);
    }

    #[test]
    fn layout_quality_caps_dpi_and_centers_fit_actual_custom() {
        let metrics = PrinterMetrics::from_paper(PaperSizeDip::LETTER, 1200, 12.0).unwrap();

        // Standard caps 1200 DPI printer to 300 DPI.
        let fit = compute_page_layout(
            &metrics,
            (400.0, 200.0),
            Orientation::Portrait,
            MarginsDip::uniform(36.0),
            ScaleMode::FitToPage,
            PrintQuality::Standard,
        )
        .unwrap();
        assert_eq!(fit.render_dpi_x, 300);
        assert_eq!(fit.render_dpi_y, 300);
        // Available width: 816 - 72 = 744 DIP -> scale = 744 / 400 = 1.86
        assert!((fit.scale - 744.0 / 400.0).abs() < 1e-3);
        assert!(fit.offset_x_dip.abs() < 1e-3);
        assert!(fit.offset_y_dip > 0.0);

        // ActualSize keeps scale == 1.0 and centers both axes.
        let actual = compute_page_layout(
            &metrics,
            (400.0, 200.0),
            Orientation::Portrait,
            MarginsDip::uniform(36.0),
            ScaleMode::ActualSize,
            PrintQuality::Draft,
        )
        .unwrap();
        assert_eq!(actual.render_dpi_x, 150);
        assert!((actual.scale - 1.0).abs() < 1e-9);
        assert!(
            (actual.offset_x_dip - (actual.printable_rect_dip.width - 400.0) * 0.5).abs() < 1e-6
        );

        // CustomScale applies exact factor.
        let custom = compute_page_layout(
            &metrics,
            (400.0, 200.0),
            Orientation::Landscape,
            MarginsDip::uniform(36.0),
            ScaleMode::CustomScale(0.5),
            PrintQuality::High,
        )
        .unwrap();
        assert_eq!(custom.render_dpi_x, 600);
        assert!((custom.scale - 0.5).abs() < 1e-9);
        assert!(custom.printable_rect_dip.width > custom.printable_rect_dip.height);
    }

    #[test]
    fn bands_cover_600_dpi_a3_with_bounded_scratch_ram() {
        let metrics = PrinterMetrics::from_paper(PaperSizeDip::A3, 600, 12.0).unwrap();
        let layout = compute_page_layout(
            &metrics,
            (1000.0, 1400.0),
            Orientation::Portrait,
            MarginsDip::uniform(36.0),
            ScaleMode::FitToPage,
            PrintQuality::High,
        )
        .unwrap();

        let bands = slice_bands(&layout, DEFAULT_BAND_HEIGHT_PX).unwrap();
        assert!(!bands.is_empty());

        let mut expected_src = 0u32;
        let mut expected_dev = layout.device_dest_y_px;
        for band in &bands {
            assert_eq!(band.src_y_px, expected_src);
            assert!(band.height_px >= 1 && band.height_px <= DEFAULT_BAND_HEIGHT_PX);
            expected_src += band.height_px;

            assert_eq!(band.device_y_px, expected_dev);
            expected_dev += band.device_height_px;

            // Peak scratch RAM stays <= 16 MiB even on 600 DPI A3!
            let bytes = band.buffer_bytes(layout.target_width_px).unwrap();
            assert!(bytes <= 16 * 1024 * 1024, "band used {bytes} bytes");
        }
        assert_eq!(expected_src, layout.target_height_px);
        assert_eq!(
            expected_dev,
            layout.device_dest_y_px + layout.device_dest_height_px
        );
    }

    #[test]
    fn rejects_invalid_layout_inputs() {
        let metrics = PrinterMetrics::from_paper(PaperSizeDip::LETTER, 300, 12.0).unwrap();
        assert_eq!(
            compute_page_layout(
                &metrics,
                (0.0, 100.0),
                Orientation::Portrait,
                MarginsDip::default(),
                ScaleMode::FitToPage,
                PrintQuality::Standard,
            ),
            Err(PrintLayoutError::InvalidContentSize)
        );
        assert_eq!(
            compute_page_layout(
                &metrics,
                (100.0, 100.0),
                Orientation::Portrait,
                MarginsDip::uniform(500.0),
                ScaleMode::FitToPage,
                PrintQuality::Standard,
            ),
            Err(PrintLayoutError::PrintableAreaEmpty)
        );
        assert_eq!(
            compute_page_layout(
                &metrics,
                (100.0, 100.0),
                Orientation::Portrait,
                MarginsDip::default(),
                ScaleMode::CustomScale(-1.0),
                PrintQuality::Standard,
            ),
            Err(PrintLayoutError::InvalidScale)
        );
        let ok_layout = compute_page_layout(
            &metrics,
            (100.0, 100.0),
            Orientation::Portrait,
            MarginsDip::default(),
            ScaleMode::FitToPage,
            PrintQuality::Standard,
        )
        .unwrap();
        assert_eq!(
            slice_bands(&ok_layout, 0),
            Err(PrintLayoutError::InvalidBandHeight)
        );
    }

    #[test]
    fn hardware_margin_clamping_fill_page_and_overflow_safety() {
        // Printer has 24 DIP unprintable border on all sides; user requests 0 DIP margin.
        let metrics = PrinterMetrics::from_paper(PaperSizeDip::A4, 300, 24.0).unwrap();
        let fill = compute_page_layout(
            &metrics,
            (800.0, 400.0),
            Orientation::Portrait,
            MarginsDip::uniform(0.0),
            ScaleMode::FillPage,
            PrintQuality::Standard,
        )
        .unwrap();
        assert!((fill.printable_rect_dip.x - 24.0).abs() < 0.5);
        assert!((fill.printable_rect_dip.y - 24.0).abs() < 0.5);
        assert_eq!(fill.device_dest_x_px, 0);
        assert_eq!(fill.device_dest_y_px, 0);
        // FillPage covers both axes (>= printable width and height)
        assert!(fill.content_rect_dip.width >= fill.printable_rect_dip.width - 1e-6);
        assert!(fill.content_rect_dip.height >= fill.printable_rect_dip.height - 1e-6);

        // Overflow checks
        assert_eq!(dip_to_px_checked(f64::NAN, 300), None);
        assert_eq!(dip_to_px_checked(f64::INFINITY, 300), None);
        assert_eq!(dip_to_px_checked(-1.0, 300), None);
        assert_eq!(dip_to_px_checked(100.0, 0), None);
        let huge_band = BandSlice {
            index: 0,
            src_y_px: 0,
            height_px: u32::MAX,
            y_offset_dip: 0.0,
            device_y_px: 0,
            device_height_px: u32::MAX,
        };
        assert_eq!(huge_band.buffer_bytes(u32::MAX), None);
    }

    proptest! {
        #[test]
        fn prop_bands_partition_source_and_device_space_exactly(
            dpi in prop::sample::select(vec![96u32, 150, 300, 600, 1200]),
            band_h in 16u32..=1024,
            margin_dip in 0.0f64..120.0,
            content_w in 50.0f64..2000.0,
            content_h in 50.0f64..2000.0,
            landscape in any::<bool>(),
        ) {
            let Some(metrics) = PrinterMetrics::from_paper(PaperSizeDip::LETTER, dpi, 12.0) else {
                return Ok(());
            };
            let orient = if landscape { Orientation::Landscape } else { Orientation::Portrait };
            let layout = compute_page_layout(
                &metrics,
                (content_w, content_h),
                orient,
                MarginsDip::uniform(margin_dip),
                ScaleMode::FitToPage,
                PrintQuality::Standard,
            );
            let Ok(layout) = layout else {
                return Ok(());
            };

            // FitToPage preserves aspect ratio and fits inside printable rect
            let expected_aspect = content_w / content_h;
            let actual_aspect = layout.content_rect_dip.width / layout.content_rect_dip.height;
            prop_assert!((expected_aspect - actual_aspect).abs() < 1e-6);
            prop_assert!(layout.content_rect_dip.width <= layout.printable_rect_dip.width + 1e-6);
            prop_assert!(layout.content_rect_dip.height <= layout.printable_rect_dip.height + 1e-6);

            let Ok(bands) = slice_bands(&layout, band_h) else {
                prop_assert!(false, "slice_bands failed on valid layout");
                return Ok(());
            };
            prop_assert!(!bands.is_empty());

            let mut cur_src = 0u32;
            let mut cur_dev = layout.device_dest_y_px;
            for (idx, b) in bands.iter().enumerate() {
                prop_assert_eq!(b.index as usize, idx);
                prop_assert_eq!(b.src_y_px, cur_src);
                prop_assert!(b.height_px >= 1 && b.height_px <= band_h);
                cur_src += b.height_px;

                prop_assert_eq!(b.device_y_px, cur_dev);
                cur_dev += b.device_height_px;
            }
            prop_assert_eq!(cur_src, layout.target_height_px);
            prop_assert_eq!(cur_dev, layout.device_dest_y_px + layout.device_dest_height_px);
        }

        #[test]
        fn prop_page_ranges_sorted_unique_and_in_bounds(
            ranges in prop::collection::vec((1u32..=40, 1u32..=40), 1..=8),
            total_pages in 1u32..=30,
        ) {
            let expr = ranges
                .iter()
                .map(|&(a, b)| {
                    let lo = a.min(b);
                    let hi = a.max(b);
                    if lo == hi { format!("{lo}") } else { format!("{lo}-{hi}") }
                })
                .collect::<Vec<_>>()
                .join(", ");

            let has_in_bounds = ranges.iter().any(|&(a, b)| a.min(b) <= total_pages);
            match parse_page_ranges(&expr, total_pages) {
                Ok(pages) => {
                    prop_assert!(has_in_bounds);
                    prop_assert!(!pages.is_empty());
                    for w in pages.windows(2) {
                        prop_assert!(w[0] < w[1]);
                    }
                    prop_assert!(*pages.first().unwrap_or(&0) >= 1);
                    prop_assert!(*pages.last().unwrap_or(&u32::MAX) <= total_pages);
                }
                Err(PageRangeError::OutOfBounds { .. }) => {
                    prop_assert!(!has_in_bounds);
                }
                Err(other) => {
                    prop_assert!(false, "unexpected error {other:?} for expr {expr:?}");
                }
            }
        }
    }
}
