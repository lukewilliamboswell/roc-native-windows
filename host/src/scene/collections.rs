//! Self-contained, virtualized scene projection engine for Fluent 2 collections:
//! `ListViewWidget` (`spec-kind="list-view"`), `TreeViewWidget`
//! (`spec-kind="tree-view"`), and `DataGridWidget` (`spec-kind="data-grid"`).
//!
//! Matches the exact wire contracts emitted by `platform/FluentCollections.roc`,
//! `platform/FluentDataGrid.roc`, and `platform/Ui.roc`, and enforces every
//! formal state-machine invariant from `models/scene_collections.qnt` and
//! `models/data_grid.qnt`.
//!
//! Zero new Win32 imports: operates purely over `host_scene::Scene`,
//! `crate::wire::Tree`, and `SceneWireEvent`.

// Collection widgets are wired directly into `SceneHost` (`scene/mod.rs`).

use std::collections::{HashMap, HashSet};
use std::ops::Range;
use std::sync::Arc;

use host_a11y::{VirtualCollectionSnapshot, VirtualRowEntry};
use host_scene::{Key as SceneKey, Modifiers, NodeId, NodeKind, Scene};

use crate::Result;
use crate::wire::{Key as WireKey, Kind as WireKind, Node as WireNode, Tree as WireTree};

use super::SceneWireEvent;
use super::tokens::SceneTokens;

/// Host registration entry point for `Grants.grid`.
///
/// Data grids now run inside `SceneHost` with zero extra Win32 DLL imports, so
/// registration records the `Feature::Grid` grant for ABI compatibility.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_grid() -> u8 {
    crate::grants::register(host_policy::grants::Feature::Grid, || {})
}

/// High-bit tag (bit 61, distinct from `host-a11y`'s bit 63 `TEXT_RUN_TAG` and
/// `choice.rs`'s bit 62 `SYNTH_CHOICE_TAG`) reserving deterministic `NodeId`s
/// for projected collection subnodes.
const SYNTH_COLLECTION_TAG: u64 = 1 << 61;

/// Fluent 2 standard row height for ListView, TreeView, and DataGrid in DIPs.
pub(crate) const COLLECTION_ROW_HEIGHT_DIP: f32 = 32.0;
/// Fluent 2 ListView column header height in DIPs (`FluentCollections.roc`).
pub(crate) const LIST_HEADER_HEIGHT_DIP: f32 = 32.0;
/// Fluent 2 DataGrid column header height in DIPs (`FluentDataGrid.roc`).
pub(crate) const GRID_HEADER_HEIGHT_DIP: f32 = 36.0;
/// Default virtualization overscan rows above and below the visible viewport.
pub(crate) const DEFAULT_OVERSCAN_ROWS: usize = 2;
/// Fluent 2 TreeView per-level indent in DIPs (`tree-view.md` §1).
pub(crate) const TREE_INDENT_DIP: f32 = 16.0;
/// Fluent 2 TreeView chevron box size in DIPs (`tree-view.md` §1).
pub(crate) const TREE_CHEVRON_SIZE_DIP: f32 = 12.0;
/// Default column width in DIPs when a column specifies `Auto`.
const DEFAULT_COLUMN_WIDTH_DIP: u32 = 120;
/// Minimum column width in DIPs (`data-grid.md` §5).
const MIN_COLUMN_WIDTH_DIP: u32 = 20;
/// Reserved track height in DIPs below the rows viewport when a horizontal
/// scrollbar is visible so the thumb never paints across row text.
pub(crate) const HSCROLL_TRACK_HEIGHT_DIP: f32 = 10.0;

/// Synthetic slot constants under an owning collection `WireKey`.
const SLOT_HEADER: u64 = 1;
const SLOT_SCROLL: u64 = 2;
const SLOT_TOP_SPACER: u64 = 3;
const SLOT_BOTTOM_SPACER: u64 = 4;
const SLOT_INLINE_EDITOR: u64 = 5;
const SLOT_LABEL: u64 = 6;
const SLOT_FRAME: u64 = 7;
const SLOT_VSCROLL_THUMB: u64 = 8;
const SLOT_HSCROLL_THUMB: u64 = 9;
const SLOT_HSCROLL_TRACK: u64 = 10;
const SLOT_HEADER_CELL_BASE: u64 = 64;
const SLOT_HEADER_CELL_STRIDE: u64 = 4;
const SLOT_ROW_BASE: u64 = 4096;
/// Nodes reserved per materialized row: row box + pill/chevron/icon/label or up
/// to 60 columns * 2 nodes (`cell box` + `cell text`), plus trailing slots for
/// `TreeGrid` row disclosure chevron (`126..=127`).
const SLOT_ROW_STRIDE: u64 = 128;
const SLOT_GRID_ROW_CHEVRON_BOX: u64 = 126;
const SLOT_GRID_ROW_CHEVRON_TEXT: u64 = 127;
/// High synthetic slot range for per-cell pill/heat wrapper boxes (`1 << 28`),
/// disjoint from `SLOT_ROW_BASE + row * SLOT_ROW_STRIDE` for millions of rows.
const SLOT_CELL_PILL_BASE: u64 = 1 << 28;
const SLOT_CELL_PILL_ROW_STRIDE: u64 = 128;

/// Construct a deterministic synthetic `NodeId` for a projected collection subnode.
#[must_use]
pub(crate) const fn collection_synth_id(owner_wire_key: WireKey, slot: u64) -> NodeId {
    NodeId(
        SYNTH_COLLECTION_TAG
            | (((owner_wire_key as u64) & 0x01FF_FFFF) << 36)
            | (slot & 0x000F_FFFF_FFFF),
    )
}

/// Returns `true` if `id` is a synthetic projected collection node.
#[must_use]
pub(crate) const fn is_synth_collection_node(id: NodeId) -> bool {
    (id.0 & SYNTH_COLLECTION_TAG) != 0
}

/// Collection control variant projected inside `SceneHost`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CollectionKind {
    ListView,
    TreeView,
    DataGrid,
}

impl CollectionKind {
    #[must_use]
    pub(crate) fn from_spec_kind(spec_kind: Option<&str>) -> Option<Self> {
        match spec_kind {
            Some("list-view") => Some(Self::ListView),
            Some("tree-view") => Some(Self::TreeView),
            Some("data-grid") => Some(Self::DataGrid),
            _ => None,
        }
    }
}

/// Reverse lookup target for interactive synthetic collection nodes in `SceneHost`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CollectionTarget {
    ListHeader {
        owner: NodeId,
        col_index: usize,
    },
    ListScroll {
        owner: NodeId,
    },
    ListRow {
        owner: NodeId,
        item_index: usize,
    },
    TreeScroll {
        owner: NodeId,
    },
    TreeRow {
        owner: NodeId,
        visible_index: usize,
    },
    TreeChevron {
        owner: NodeId,
        visible_index: usize,
    },
    GridHeader {
        owner: NodeId,
        col_index: usize,
    },
    GridScroll {
        owner: NodeId,
    },
    GridCell {
        owner: NodeId,
        row_index: usize,
        col_index: usize,
    },
    GridRowChevron {
        owner: NodeId,
        row_index: usize,
    },
    GridEditor {
        owner: NodeId,
    },
}

/// Selection mode for UIA `ISelectionItemProvider` actions on `DataGridWidget` cells.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum GridSelectMode {
    Select,
    AddToSelection,
    RemoveFromSelection,
}

/// Height sizing mode shared by `ListView`, `TreeView`, and `DataGrid`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CollectionHeightMode {
    AutoRows,
    Fill,
    Fixed(u32),
}

impl CollectionHeightMode {
    #[must_use]
    pub(crate) fn parse(attr: Option<&str>) -> Self {
        match attr {
            Some("fill") => Self::Fill,
            Some(raw) if raw.starts_with("fixed:") => raw
                .strip_prefix("fixed:")
                .and_then(|n| n.trim().parse::<u32>().ok())
                .map_or(Self::AutoRows, Self::Fixed),
            _ => Self::AutoRows,
        }
    }
}

/// Row density controlling row height in DIPs (`list-view.md` / `data-grid.md`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum RowDensity {
    Compact,
    #[default]
    Standard,
    Comfortable,
}

impl RowDensity {
    #[must_use]
    pub(crate) fn parse(attr: Option<&str>) -> Self {
        match attr {
            Some("compact") => Self::Compact,
            Some("comfortable") => Self::Comfortable,
            _ => Self::Standard,
        }
    }

    #[must_use]
    pub(crate) const fn row_height_dip(self) -> f32 {
        match self {
            Self::Compact => 24.0,
            Self::Standard => COLLECTION_ROW_HEIGHT_DIP,
            Self::Comfortable => 40.0,
        }
    }
}

/// Column width declaration matching `FluentCollections.ColumnWidth` and
/// `FluentDataGrid.ColumnWidth`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ColumnWidth {
    Auto,
    Fixed(u32),
    Fill,
    Weighted(u32),
}

impl ColumnWidth {
    #[must_use]
    pub(crate) fn parse(raw: &str) -> Self {
        let s = raw.trim();
        if s == "auto" {
            Self::Auto
        } else if s == "fill" {
            Self::Fill
        } else if let Some(rest) = s.strip_prefix("fill:") {
            let weight = rest.trim().parse::<u32>().unwrap_or(1).max(1);
            Self::Weighted(weight)
        } else if let Ok(dip) = s.parse::<u32>()
            && dip > 0
        {
            Self::Fixed(dip)
        } else {
            Self::Auto
        }
    }
}

/// Horizontal text alignment for a column (`start` | `center` | `end`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum ColumnAlign {
    #[default]
    Start,
    Center,
    End,
}

impl ColumnAlign {
    #[must_use]
    pub(crate) fn parse(raw: &str) -> Self {
        match raw.trim() {
            "center" => Self::Center,
            "end" => Self::End,
            _ => Self::Start,
        }
    }

    #[must_use]
    pub(crate) const fn as_text_align(self) -> &'static str {
        match self {
            Self::Start => "start",
            Self::Center => "center",
            Self::End => "end",
        }
    }
}

/// Semantic tone emitted on `ui-list-cell` and `ui-grid-cell` (`cell-tone`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum CellTone {
    #[default]
    Primary,
    Secondary,
    Accent,
    Positive,
    Warning,
    Critical,
}

impl CellTone {
    #[must_use]
    pub(crate) fn parse(raw: Option<&str>) -> Self {
        match raw.map(str::trim) {
            Some("secondary") => Self::Secondary,
            Some("accent") => Self::Accent,
            Some("positive") => Self::Positive,
            Some("warning") => Self::Warning,
            Some("critical") => Self::Critical,
            _ => Self::Primary,
        }
    }
}

/// Presentation style emitted on `ui-list-cell` and `ui-grid-cell` (`cell-presentation`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum CellPresentation {
    #[default]
    Plain,
    Pill,
    Heat(u8),
}

impl CellPresentation {
    #[must_use]
    pub(crate) fn parse(raw: Option<&str>) -> Self {
        match raw.map(str::trim) {
            Some("pill") => Self::Pill,
            Some("heat-1") => Self::Heat(1),
            Some("heat-2") => Self::Heat(2),
            Some("heat-3") => Self::Heat(3),
            Some("heat-4") => Self::Heat(4),
            Some("heat-5") => Self::Heat(5),
            Some("heat-6") => Self::Heat(6),
            _ => Self::Plain,
        }
    }
}

/// Column sort indicator (`lv-sort` / `dg-sort` wire attribute).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) enum ColumnSort {
    #[default]
    Unsorted,
    Ascending(String),
    Descending(String),
}

impl ColumnSort {
    #[must_use]
    pub(crate) fn parse(raw: Option<&str>) -> Self {
        let Some(s) = raw else {
            return Self::Unsorted;
        };
        if let Some(key) = s.strip_prefix('+')
            && !key.is_empty()
        {
            Self::Ascending(key.to_owned())
        } else if let Some(key) = s.strip_prefix('-')
            && !key.is_empty()
        {
            Self::Descending(key.to_owned())
        } else {
            Self::Unsorted
        }
    }

    /// Encode back to wire form (`""`, `"+key"`, `"-key"`).
    #[must_use]
    pub(crate) fn to_wire_string(&self) -> String {
        match self {
            Self::Unsorted => String::new(),
            Self::Ascending(k) => format!("+{k}"),
            Self::Descending(k) => format!("-{k}"),
        }
    }

    /// Segoe Fluent Icons sort chevron (`U+E70E` up, `U+E70D` down).
    #[must_use]
    pub(crate) fn chevron_glyph_for(&self, col_key: &str) -> &'static str {
        match self {
            Self::Ascending(k) if k == col_key => "\u{E70E}",
            Self::Descending(k) if k == col_key => "\u{E70D}",
            _ => "",
        }
    }

    /// `a11y-sort` attribute value (`"ascending"` | `"descending"` | `""`).
    #[must_use]
    pub(crate) fn a11y_sort_for(&self, col_key: &str) -> &'static str {
        match self {
            Self::Ascending(k) if k == col_key => "ascending",
            Self::Descending(k) if k == col_key => "descending",
            _ => "",
        }
    }

    /// Spoken sort description for UIA HelpText (`data-grid.md` §4).
    #[must_use]
    pub(crate) fn description_for(&self, col_key: &str) -> &'static str {
        match self {
            Self::Ascending(k) if k == col_key => "Sorted ascending",
            Self::Descending(k) if k == col_key => "Sorted descending",
            _ => "",
        }
    }
}

// =============================================================================
// 1. Shared Virtualized Viewport Math (`ViewportWindow`)
// =============================================================================

/// Exact virtualized viewport slice for fixed-height row collections.
///
/// Guarantees:
/// - `first_visible <= last_visible <= total_rows`
/// - `top_spacer_dip + (last_visible - first_visible) * row_height_dip + bottom_spacer_dip == total_height_dip`
/// - `clamped_scroll_y` never exceeds `max_scroll_y` (`invViewportBounds`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct ViewportWindow {
    pub(crate) total_rows: usize,
    pub(crate) row_height_dip: f32,
    pub(crate) first_visible: usize,
    pub(crate) last_visible: usize,
    pub(crate) top_spacer_dip: f32,
    pub(crate) bottom_spacer_dip: f32,
    pub(crate) total_height_dip: f32,
    pub(crate) clamped_scroll_y: f32,
}

impl ViewportWindow {
    /// Compute the materialized `[first_visible..last_visible)` row range and
    /// exact top/bottom virtual spacer heights for a scrollable viewport.
    #[must_use]
    pub(crate) fn compute(
        total_rows: usize,
        row_height_dip: f32,
        scroll_y: f32,
        viewport_height: f32,
        overscan: usize,
    ) -> Self {
        let row_h = if row_height_dip.is_finite() && row_height_dip >= 1.0 {
            row_height_dip
        } else {
            COLLECTION_ROW_HEIGHT_DIP
        };
        let view_h = if viewport_height.is_finite() && viewport_height > 0.0 {
            viewport_height
        } else {
            0.0
        };
        let total_height_dip = (total_rows as f32) * row_h;
        let max_scroll_y = (total_height_dip - view_h).max(0.0);
        let clamped_scroll_y = if scroll_y.is_finite() {
            scroll_y.clamp(0.0, max_scroll_y)
        } else {
            0.0
        };

        if total_rows == 0 {
            return Self {
                total_rows: 0,
                row_height_dip: row_h,
                first_visible: 0,
                last_visible: 0,
                top_spacer_dip: 0.0,
                bottom_spacer_dip: 0.0,
                total_height_dip: 0.0,
                clamped_scroll_y: 0.0,
            };
        }

        let first_in_view = ((clamped_scroll_y / row_h).floor() as usize).min(total_rows - 1);
        let end_in_view = if view_h > 0.0 {
            (((clamped_scroll_y + view_h) / row_h).ceil() as usize).min(total_rows)
        } else {
            (first_in_view + 1).min(total_rows)
        };
        let first_visible = first_in_view.saturating_sub(overscan);
        let last_visible = end_in_view
            .saturating_add(overscan)
            .min(total_rows)
            .max(first_visible);
        let top_spacer_dip = (first_visible as f32) * row_h;
        let bottom_spacer_dip = ((total_rows - last_visible) as f32) * row_h;

        Self {
            total_rows,
            row_height_dip: row_h,
            first_visible,
            last_visible,
            top_spacer_dip,
            bottom_spacer_dip,
            total_height_dip,
            clamped_scroll_y,
        }
    }

    /// Range of row indices to materialize as scene nodes.
    #[must_use]
    pub(crate) const fn visible_range(&self) -> Range<usize> {
        self.first_visible..self.last_visible
    }

    /// Number of materialized rows in this window.
    #[must_use]
    pub(crate) const fn materialized_count(&self) -> usize {
        self.last_visible - self.first_visible
    }

    /// Smallest scroll offset in DIPs that brings `row_index` completely inside
    /// the viewport (`scrollIntoView` in `models/scene_collections.qnt`).
    #[must_use]
    pub(crate) fn scroll_offset_to_reveal(
        row_index: usize,
        total_rows: usize,
        row_height_dip: f32,
        current_scroll_y: f32,
        viewport_height: f32,
    ) -> f32 {
        if total_rows == 0 || !viewport_height.is_finite() || viewport_height <= 0.0 {
            return 0.0;
        }
        let row_h = if row_height_dip.is_finite() && row_height_dip >= 1.0 {
            row_height_dip
        } else {
            COLLECTION_ROW_HEIGHT_DIP
        };
        let idx = row_index.min(total_rows - 1);
        let total_h = (total_rows as f32) * row_h;
        let max_scroll = (total_h - viewport_height).max(0.0);
        let cur = if current_scroll_y.is_finite() {
            current_scroll_y.clamp(0.0, max_scroll)
        } else {
            0.0
        };
        let row_top = (idx as f32) * row_h;
        let row_bottom = row_top + row_h;
        if row_top < cur {
            row_top.clamp(0.0, max_scroll)
        } else if row_bottom > cur + viewport_height {
            (row_bottom - viewport_height).clamp(0.0, max_scroll)
        } else {
            cur
        }
    }
}

// =============================================================================
// 2. ListViewWidget (`spec-kind="list-view"`)
// =============================================================================

/// Resolved Fluent 2 `lv-*` tokens for `ListViewWidget`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ListViewPalette {
    pub(crate) bg: String,
    pub(crate) border: String,
    pub(crate) header_bg: String,
    pub(crate) header_text: String,
    pub(crate) header_sortable_bg: String,
    pub(crate) header_sortable_text: String,
    pub(crate) header_hover: String,
    pub(crate) header_pressed: String,
    pub(crate) header_hover_text: String,
    pub(crate) header_border: String,
    pub(crate) row_bg: String,
    pub(crate) row_hover: String,
    pub(crate) row_pressed: String,
    pub(crate) row_selected: String,
    pub(crate) row_selected_hover: String,
    pub(crate) row_selected_pressed: String,
    pub(crate) pill: String,
    pub(crate) pill_disabled: String,
    pub(crate) text: String,
    pub(crate) hover_text: String,
    pub(crate) selected_text: String,
    pub(crate) secondary_text: String,
    pub(crate) disabled_text: String,
    pub(crate) group_header_bg: String,
    pub(crate) group_header_text: String,
    pub(crate) divider: String,
    pub(crate) sort_glyph: String,
    pub(crate) focus_outer: String,
    pub(crate) focus_inner: String,
    pub(crate) high_contrast: bool,
    pub(crate) font_family: String,
}

impl ListViewPalette {
    /// Resolve `lv-*` tokens from the `spec-kind="collection-theme"` carrier if
    /// present, falling back to `owner_node` and Fluent 2 light defaults.
    #[cfg_attr(not(test), allow(dead_code))]
    #[must_use]
    pub(crate) fn from_wire(owner_node: &WireNode, theme_node: Option<&WireNode>) -> Self {
        Self::from_wire_with_tokens(owner_node, theme_node, &SceneTokens::default_light()).0
    }

    /// Resolve `lv-*` tokens from `theme_node` and `owner_node`, falling back
    /// to `tokens.list_view_palette()`. Returns `(palette, has_explicit_theme)`.
    #[must_use]
    pub(crate) fn from_wire_with_tokens(
        owner_node: &WireNode,
        theme_node: Option<&WireNode>,
        tokens: &SceneTokens,
    ) -> (Self, bool) {
        let defaults = tokens.list_view_palette();
        let mut explicit = theme_node.is_some();
        let mut pick = |name: &str, default: &str| {
            let (val, was_explicit) =
                pick_theme_attr_with_tokens(owner_node, theme_node, name, default, tokens);
            if was_explicit {
                explicit = true;
            }
            val
        };
        let hc_default = if defaults.high_contrast {
            "true"
        } else {
            "false"
        };
        let palette = Self {
            bg: pick("lv-bg", &defaults.bg),
            border: pick("lv-border", &defaults.border),
            header_bg: pick("lv-header-bg", &defaults.header_bg),
            header_text: pick("lv-header-text", &defaults.header_text),
            header_sortable_bg: pick("lv-header-sortable-bg", &defaults.header_sortable_bg),
            header_sortable_text: pick("lv-header-sortable-text", &defaults.header_sortable_text),
            header_hover: pick("lv-header-hover", &defaults.header_hover),
            header_pressed: pick("lv-header-pressed", &defaults.header_pressed),
            header_hover_text: pick("lv-header-hover-text", &defaults.header_hover_text),
            header_border: pick("lv-header-border", &defaults.header_border),
            row_bg: pick("lv-row-bg", &defaults.row_bg),
            row_hover: pick("lv-row-hover", &defaults.row_hover),
            row_pressed: pick("lv-row-pressed", &defaults.row_pressed),
            row_selected: pick("lv-row-selected", &defaults.row_selected),
            row_selected_hover: pick("lv-row-selected-hover", &defaults.row_selected_hover),
            row_selected_pressed: pick("lv-row-selected-pressed", &defaults.row_selected_pressed),
            pill: pick("lv-pill-color", &defaults.pill),
            pill_disabled: pick("lv-pill-disabled", &defaults.pill_disabled),
            text: pick("lv-text", &defaults.text),
            hover_text: pick("lv-hover-text", &defaults.hover_text),
            selected_text: pick("lv-selected-text", &defaults.selected_text),
            secondary_text: pick("lv-secondary-text", &defaults.secondary_text),
            disabled_text: pick("lv-disabled-text", &defaults.disabled_text),
            group_header_bg: pick("lv-group-header-bg", &defaults.group_header_bg),
            group_header_text: pick("lv-group-header-text", &defaults.group_header_text),
            divider: pick("lv-divider", &defaults.divider),
            sort_glyph: pick("lv-sort-glyph", &defaults.sort_glyph),
            focus_outer: pick("lv-focus-outer", &defaults.focus_outer),
            focus_inner: pick("lv-focus-inner", &defaults.focus_inner),
            high_contrast: pick("lv-hc", hc_default) == "true",
            font_family: pick("lv-font-family", &defaults.font_family),
        };
        (palette, explicit)
    }
}

/// Parsed column declaration for `ListViewWidget`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ListColumn {
    pub(crate) key: String,
    pub(crate) heading: String,
    pub(crate) width: ColumnWidth,
    pub(crate) min_width: u32,
    pub(crate) align: ColumnAlign,
    pub(crate) tabular: bool,
}

/// One cell of a `ListView` row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ListCell {
    pub(crate) text: String,
    pub(crate) tone: CellTone,
    pub(crate) presentation: CellPresentation,
}

/// One validated data row in a `ListView`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ListRow {
    pub(crate) key: String,
    pub(crate) cells: Vec<ListCell>,
    pub(crate) enabled: bool,
}

/// One item in the flattened `ListView` item stream (data row or group header).
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum ListItem {
    Row(ListRow),
    Group { key: String, label: String },
}

/// Parse `lv-columns` (`key,width,min,align,numerals,heading;...`) with `%25`/`%2C`/`%3B` unescaping.
pub(crate) fn parse_lv_columns(raw: &str) -> Result<Vec<ListColumn>> {
    if raw.is_empty() {
        return Ok(Vec::new());
    }
    let mut columns = Vec::new();
    let mut seen = HashSet::new();
    for record in raw.split(';') {
        if record.is_empty() {
            continue;
        }
        let parts: Vec<&str> = record.split(',').collect();
        if parts.len() < 6 {
            return Err(format!("malformed lv-columns record {record:?}"));
        }
        let key = unescape_lv_field(parts[0]);
        if key.is_empty() {
            return Err("list column key must not be empty".into());
        }
        if !seen.insert(key.clone()) {
            return Err(format!("duplicate list column key {key:?}"));
        }
        let width = ColumnWidth::parse(parts[1]);
        let min_width = parts[2]
            .trim()
            .parse::<u32>()
            .unwrap_or(MIN_COLUMN_WIDTH_DIP)
            .max(MIN_COLUMN_WIDTH_DIP);
        let align = ColumnAlign::parse(parts[3]);
        let tabular = parts[4].trim() == "tabular";
        let heading = unescape_lv_field(parts[5]);
        columns.push(ListColumn {
            key,
            heading,
            width,
            min_width,
            align,
            tabular,
        });
    }
    Ok(columns)
}

fn unescape_lv_field(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let bytes = raw.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            match &bytes[i + 1..i + 3] {
                b"25" => {
                    out.push('%');
                    i += 3;
                    continue;
                }
                b"2C" | b"2c" => {
                    out.push(',');
                    i += 3;
                    continue;
                }
                b"3B" | b"3b" => {
                    out.push(';');
                    i += 3;
                    continue;
                }
                _ => {}
            }
        }
        let ch = raw[i..].chars().next().expect("valid UTF-8 boundary");
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// Extract theme carrier, optional `ui-list-column` fallback columns, and
/// validated `ui-list-row` / `ui-list-group` items under `owner`.
fn collect_wire_list_items(
    tree: &WireTree,
    owner: WireKey,
    declared_columns: &[ListColumn],
) -> Result<(Option<WireKey>, Vec<ListColumn>, Vec<ListItem>)> {
    let mut theme_key = None;
    let mut fallback_columns = Vec::new();
    let mut col_seen = HashSet::new();
    let mut raw_entries: Vec<(WireKey, bool)> = Vec::new(); // (key, is_group)

    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("collection-theme") => {
                theme_key = Some(child_key);
            }
            WireKind::Element(_) if child.attr("spec-kind") == Some("list-view-header") => {
                // Header bar is projected by `ListViewWidget` directly so
                // column geometry and virtualized rows stay aligned.
            }
            WireKind::Element(tag) if tag == "ui-list-column" => {
                let key = child
                    .attr("list-key")
                    .or_else(|| child.attr("key"))
                    .filter(|k| !k.is_empty())
                    .ok_or("list column key must not be empty")?;
                if !col_seen.insert(key.to_owned()) {
                    return Err(format!("duplicate list column key {key:?}"));
                }
                let heading = wire_node_text(tree, child_key);
                fallback_columns.push(ListColumn {
                    key: key.to_owned(),
                    heading,
                    width: ColumnWidth::parse(child.attr("list-width").unwrap_or("auto")),
                    min_width: MIN_COLUMN_WIDTH_DIP,
                    align: ColumnAlign::parse(child.attr("list-align").unwrap_or("start")),
                    tabular: child.attr("list-numerals") == Some("tabular"),
                });
            }
            WireKind::Element(tag) if tag == "ui-list-row" => {
                raw_entries.push((child_key, false));
            }
            WireKind::Element(tag) if tag == "ui-list-group" => {
                raw_entries.push((child_key, true));
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(tag) => {
                return Err(format!("unexpected {tag:?} under list-view"));
            }
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }

    let columns: &[ListColumn] = if declared_columns.is_empty() {
        &fallback_columns
    } else {
        declared_columns
    };
    let col_index_by_key: HashMap<&str, usize> = columns
        .iter()
        .enumerate()
        .map(|(i, c)| (c.key.as_str(), i))
        .collect();

    let mut seen_row_keys: HashSet<String> = HashSet::new();
    let mut items = Vec::with_capacity(raw_entries.len());

    for (entry_key, is_group) in raw_entries {
        let node = tree.node(entry_key);
        if is_group {
            let group_key = node
                .attr("list-key")
                .or_else(|| node.attr("key"))
                .unwrap_or("")
                .to_owned();
            let label = node
                .attr("label")
                .map(str::to_owned)
                .unwrap_or_else(|| wire_node_text(tree, entry_key));
            items.push(ListItem::Group {
                key: group_key,
                label,
            });
            continue;
        }

        let row_key = node
            .attr("list-key")
            .or_else(|| node.attr("key"))
            .filter(|k| !k.is_empty())
            .ok_or("list row key must not be empty")?;
        if !seen_row_keys.insert(row_key.to_owned()) {
            return Err(format!("duplicate list row key {row_key:?}"));
        }
        let row_enabled =
            node.attr("enabled") != Some("false") && node.attr("a11y-disabled") != Some("true");

        let mut cell_nodes = Vec::new();
        for &cid in &node.children {
            if tree.contains(cid)
                && matches!(&tree.node(cid).kind, WireKind::Element(t) if t == "ui-list-cell")
            {
                cell_nodes.push(cid);
            }
        }

        let cells = if columns.is_empty() {
            if cell_nodes.is_empty() {
                let text = node
                    .attr("label")
                    .map(str::to_owned)
                    .unwrap_or_else(|| wire_node_text(tree, entry_key));
                vec![ListCell {
                    text,
                    tone: CellTone::Primary,
                    presentation: CellPresentation::Plain,
                }]
            } else {
                cell_nodes
                    .into_iter()
                    .map(|cid| {
                        let cn = tree.node(cid);
                        let text = cn
                            .attr("value")
                            .map(str::to_owned)
                            .unwrap_or_else(|| wire_node_text(tree, cid));
                        ListCell {
                            text,
                            tone: CellTone::parse(cn.attr("cell-tone")),
                            presentation: CellPresentation::parse(cn.attr("cell-presentation")),
                        }
                    })
                    .collect()
            }
        } else {
            let mut ordered: Vec<Option<ListCell>> = vec![None; columns.len()];
            if cell_nodes.is_empty() {
                let text = node
                    .attr("label")
                    .map(str::to_owned)
                    .unwrap_or_else(|| wire_node_text(tree, entry_key));
                ordered[0] = Some(ListCell {
                    text,
                    tone: CellTone::Primary,
                    presentation: CellPresentation::Plain,
                });
            } else {
                for (pos, cid) in cell_nodes.into_iter().enumerate() {
                    let cn = tree.node(cid);
                    let col_idx = cn
                        .attr("list-key")
                        .or_else(|| cn.attr("column"))
                        .or_else(|| cn.attr("key"))
                        .and_then(|k| col_index_by_key.get(k).copied())
                        .unwrap_or(pos);
                    if col_idx < ordered.len() {
                        let text = cn
                            .attr("value")
                            .map(str::to_owned)
                            .unwrap_or_else(|| wire_node_text(tree, cid));
                        ordered[col_idx] = Some(ListCell {
                            text,
                            tone: CellTone::parse(cn.attr("cell-tone")),
                            presentation: CellPresentation::parse(cn.attr("cell-presentation")),
                        });
                    }
                }
            }
            ordered
                .into_iter()
                .map(|c| {
                    c.unwrap_or_else(|| ListCell {
                        text: String::new(),
                        tone: CellTone::Primary,
                        presentation: CellPresentation::Plain,
                    })
                })
                .collect()
        };

        items.push(ListItem::Row(ListRow {
            key: row_key.to_owned(),
            cells,
            enabled: row_enabled,
        }));
    }

    Ok((theme_key, fallback_columns, items))
}

/// Retained virtualized `ListView` widget projected inside `host_scene::Scene`.
pub(crate) struct ListViewWidget {
    pub(crate) owner: NodeId,
    pub(crate) owner_wire_key: WireKey,
    pub(crate) a11y_name: String,
    pub(crate) visible_label: String,
    pub(crate) disabled: bool,
    pub(crate) selected_key: String,
    pub(crate) focused_key: Option<String>,
    pub(crate) sort: ColumnSort,
    pub(crate) visible_rows: u32,
    pub(crate) height_mode: CollectionHeightMode,
    pub(crate) density: RowDensity,
    pub(crate) columns: Vec<ListColumn>,
    pub(crate) items: Vec<ListItem>,
    pub(crate) palette: ListViewPalette,
    pub(crate) uses_host_tokens: bool,
    pub(crate) scroll_y: f32,
    pub(crate) viewport_height: f32,
    pub(crate) viewport_width: f32,
    pub(crate) overscan: usize,
    pub(crate) hovered_row: Option<usize>,
    pub(crate) hovered_header: Option<usize>,
    row_key_slots: HashMap<String, u32>,
    next_row_slot: u32,
    virtual_snapshot: Arc<VirtualCollectionSnapshot>,
    snapshot_generation: u64,
    synth_nodes: Vec<NodeId>,
    last_window: ViewportWindow,
}

impl ListViewWidget {
    #[must_use]
    pub(crate) fn new(owner_wire_key: WireKey, palette: ListViewPalette) -> Self {
        Self {
            owner: NodeId(owner_wire_key as u64),
            owner_wire_key,
            a11y_name: String::new(),
            visible_label: String::new(),
            disabled: false,
            selected_key: String::new(),
            focused_key: None,
            sort: ColumnSort::Unsorted,
            visible_rows: 8,
            height_mode: CollectionHeightMode::AutoRows,
            density: RowDensity::Standard,
            columns: Vec::new(),
            items: Vec::new(),
            palette,
            uses_host_tokens: true,
            scroll_y: 0.0,
            viewport_height: 8.0 * COLLECTION_ROW_HEIGHT_DIP,
            viewport_width: 0.0,
            overscan: DEFAULT_OVERSCAN_ROWS,
            hovered_row: None,
            hovered_header: None,
            row_key_slots: HashMap::new(),
            next_row_slot: 0,
            virtual_snapshot: Arc::new(VirtualCollectionSnapshot::default()),
            snapshot_generation: 0,
            synth_nodes: Vec::new(),
            last_window: ViewportWindow::compute(0, COLLECTION_ROW_HEIGHT_DIP, 0.0, 0.0, 0),
        }
    }

    /// Return the stable slot assigned to data row `row_key`, if currently mounted.
    #[allow(dead_code)]
    #[must_use]
    pub(crate) fn row_slot(&self, row_key: &str) -> Option<u32> {
        self.row_key_slots.get(&format!("r:{row_key}")).copied()
    }

    /// Return the `NodeId` exposing this `ListView`'s UIA collection role
    /// (`table` / `list-box`) and owning its `VirtualCollectionSnapshot`.
    #[must_use]
    pub(crate) fn a11y_container_node_id(&self) -> NodeId {
        if self.visible_label.is_empty() {
            self.owner
        } else {
            collection_synth_id(self.owner_wire_key, SLOT_FRAME)
        }
    }

    /// Return the lock-free cached virtual collection snapshot (never cloned on scroll).
    #[must_use]
    pub(crate) fn virtual_snapshot(&self) -> Arc<VirtualCollectionSnapshot> {
        Arc::clone(&self.virtual_snapshot)
    }

    fn item_slot_key(item: &ListItem, item_idx: usize) -> String {
        match item {
            ListItem::Row(row) => format!("r:{}", row.key),
            ListItem::Group { key, label } => {
                if !key.is_empty() {
                    format!("g:{key}")
                } else {
                    format!("g:{label}:{item_idx}")
                }
            }
        }
    }

    fn reconcile_row_slots(&mut self) {
        let mut live_keys: HashSet<String> = HashSet::with_capacity(self.items.len());
        let mut ordered_keys: Vec<String> = Vec::with_capacity(self.items.len());
        for (idx, item) in self.items.iter().enumerate() {
            let k = Self::item_slot_key(item, idx);
            live_keys.insert(k.clone());
            ordered_keys.push(k);
        }
        self.row_key_slots.retain(|k, _| live_keys.contains(k));
        for k in ordered_keys {
            if !self.row_key_slots.contains_key(&k) {
                let slot = self.next_row_slot;
                self.next_row_slot = self.next_row_slot.saturating_add(1);
                self.row_key_slots.insert(k, slot);
            }
        }
    }

    fn rebuild_virtual_snapshot(&mut self) {
        self.snapshot_generation = self.snapshot_generation.wrapping_add(1);
        let mut rows = Vec::with_capacity(self.items.len());
        let mut row_ordinal = 0usize;
        for (item_idx, item) in self.items.iter().enumerate() {
            let ListItem::Row(row) = item else {
                continue;
            };
            let slot_key = Self::item_slot_key(item, item_idx);
            let stable_slot = self
                .row_key_slots
                .get(&slot_key)
                .copied()
                .unwrap_or(row_ordinal as u32);
            let name = row
                .cells
                .first()
                .map(|c| c.text.as_str())
                .filter(|s| !s.is_empty())
                .unwrap_or(&row.key)
                .to_owned();
            let cell_values = row.cells.iter().map(|c| c.text.clone()).collect();
            let selected = !self.selected_key.is_empty() && row.key == self.selected_key;
            rows.push(VirtualRowEntry {
                row_index: row_ordinal,
                stable_slot,
                key: row.key.clone(),
                name,
                cell_values,
                selected,
            });
            row_ordinal += 1;
        }
        let total_rows = rows.len();
        self.virtual_snapshot = Arc::new(VirtualCollectionSnapshot {
            generation: self.snapshot_generation,
            total_rows,
            column_count: self.columns.len().max(1),
            rows,
        });
    }

    /// Return the scroll viewport `NodeId` for focus/scroll routing.
    #[must_use]
    pub(crate) const fn scroll_node_id(&self) -> NodeId {
        collection_synth_id(self.owner_wire_key, SLOT_SCROLL)
    }

    /// Return the currently computed viewport window.
    #[must_use]
    pub(crate) const fn viewport_window(&self) -> ViewportWindow {
        self.last_window
    }

    /// Number of data rows (excluding group headers).
    #[must_use]
    pub(crate) fn data_row_count(&self) -> usize {
        self.items
            .iter()
            .filter(|i| matches!(i, ListItem::Row(_)))
            .count()
    }

    /// Return the item index of the row matching `key`, if any.
    #[must_use]
    pub(crate) fn item_index_of_key(&self, key: &str) -> Option<usize> {
        if key.is_empty() {
            return None;
        }
        self.items.iter().position(|item| match item {
            ListItem::Row(r) => r.key == key,
            ListItem::Group { .. } => false,
        })
    }

    /// Sync wire attributes, theme carrier, columns, and rows into this widget
    /// and materialize ONLY the visible viewport slice in `scene`.
    #[allow(dead_code)]
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Result<()> {
        self.sync_from_wire_with_tokens(tree, scene, targets, &SceneTokens::default_light())
    }

    /// Sync wire attributes using `tokens` whenever no explicit `collection-theme`
    /// carrier or `lv-*` overrides are present.
    pub(crate) fn sync_from_wire_with_tokens(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
        tokens: &SceneTokens,
    ) -> Result<()> {
        let node = tree.node(self.owner_wire_key);
        let declared_columns = parse_lv_columns(node.attr("lv-columns").unwrap_or(""))?;
        let (theme_key, fallback_columns, items) =
            collect_wire_list_items(tree, self.owner_wire_key, &declared_columns)?;
        let theme_node = theme_key.map(|k| tree.node(k));
        let (palette, explicit_theme) =
            ListViewPalette::from_wire_with_tokens(node, theme_node, tokens);
        self.uses_host_tokens = !explicit_theme;
        let columns = if declared_columns.is_empty() {
            fallback_columns
        } else {
            declared_columns
        };

        self.a11y_name = node
            .attr("a11y-name")
            .or_else(|| node.attr("label"))
            .unwrap_or("")
            .to_owned();
        self.visible_label = if node.attr("label-visibility") == Some("visible") {
            self.a11y_name.clone()
        } else {
            String::new()
        };
        self.disabled =
            node.attr("a11y-disabled") == Some("true") || node.attr("enabled") == Some("false");
        self.selected_key = node
            .attr("spec-selected")
            .or_else(|| node.attr("selected"))
            .unwrap_or("")
            .to_owned();
        self.sort = ColumnSort::parse(node.attr("lv-sort").or_else(|| node.attr("sort")));
        self.visible_rows = node
            .attr("visible-rows")
            .and_then(|s| s.trim().parse::<u32>().ok())
            .unwrap_or(8)
            .clamp(1, 100);
        self.height_mode = CollectionHeightMode::parse(node.attr("height"));
        self.density = RowDensity::parse(node.attr("row-density"));
        self.columns = columns;
        self.items = items;
        self.palette = palette;

        if self.height_mode == CollectionHeightMode::AutoRows {
            self.viewport_height = (self.visible_rows as f32) * self.density.row_height_dip();
        } else if let CollectionHeightMode::Fixed(dip) = self.height_mode {
            let header_h = if self.columns.is_empty() {
                0.0
            } else {
                LIST_HEADER_HEIGHT_DIP
            };
            self.viewport_height = ((dip as f32) - header_h).max(self.density.row_height_dip());
        } else if let Some(laid_h) = scene
            .node(self.scroll_node_id())
            .map(|n| n.abs_rect.height() as f32)
            .filter(|&h| h > 1.0)
        {
            self.viewport_height = laid_h;
        }

        // Reconcile selection & focus: never leave dangling keys (`invNoDanglingSelection`).
        if !self.selected_key.is_empty()
            && self
                .item_index_of_key(&self.selected_key)
                .is_none_or(|i| !self.is_focusable_item(i))
        {
            self.selected_key.clear();
        }
        if let Some(ref fkey) = self.focused_key {
            if self
                .item_index_of_key(fkey)
                .is_none_or(|i| !self.is_focusable_item(i))
            {
                self.focused_key =
                    (!self.selected_key.is_empty()).then(|| self.selected_key.clone());
            }
        } else if !self.selected_key.is_empty() {
            self.focused_key = Some(self.selected_key.clone());
        }
        if self.hovered_row.is_some_and(|i| i >= self.items.len()) {
            self.hovered_row = None;
        }
        if self.hovered_header.is_some_and(|i| i >= self.columns.len()) {
            self.hovered_header = None;
        }

        self.reconcile_row_slots();
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Ok(())
    }

    /// Re-apply host `SceneTokens` onto this `ListViewWidget` when no explicit
    /// wire theme overrides are active.
    pub(crate) fn apply_host_tokens(
        &mut self,
        tokens: &SceneTokens,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if !self.uses_host_tokens {
            return false;
        }
        let next = tokens.list_view_palette();
        if self.palette == next {
            return false;
        }
        self.palette = next;
        self.rebuild_scene(scene, targets);
        true
    }

    /// Update scroll offset / viewport height and re-materialize only the new visible slice.
    pub(crate) fn set_viewport(
        &mut self,
        scroll_y: f32,
        viewport_height: f32,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        self.scroll_y = scroll_y;
        if viewport_height.is_finite() && viewport_height > 0.0 {
            self.viewport_height = viewport_height;
        }
        self.rebuild_scene(scene, targets);
    }

    /// Re-project scrollbars and materialized rows when post-layout viewport
    /// dimensions diverge from the last projected size.
    pub(crate) fn sync_laid_out_viewport(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        let Some(rect) = scene.node(self.scroll_node_id()).map(|n| n.abs_rect) else {
            return false;
        };
        let laid_w = rect.width() as f32;
        let laid_h = rect.height() as f32;
        let width_changed = laid_w > 1.0 && (laid_w - self.viewport_width).abs() > 1.0;
        let height_changed = self.height_mode != CollectionHeightMode::AutoRows
            && laid_h > 1.0
            && (laid_h - self.viewport_height).abs() > 1.0;
        if !width_changed && !height_changed {
            return false;
        }
        if width_changed {
            self.viewport_width = laid_w;
        }
        if height_changed {
            self.viewport_height = laid_h;
        }
        self.rebuild_scene(scene, targets);
        true
    }

    /// Update hovered data row and refresh row visuals when changed.
    pub(crate) fn set_hovered_row(
        &mut self,
        item_index: Option<usize>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        if self.hovered_row != item_index {
            self.hovered_row = item_index;
            self.rebuild_scene(scene, targets);
        }
    }

    /// Update hovered column header and refresh header visuals when changed.
    pub(crate) fn set_hovered_header(
        &mut self,
        col_index: Option<usize>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        if self.hovered_header != col_index {
            self.hovered_header = col_index;
            self.rebuild_scene(scene, targets);
        }
    }

    /// Remove all synthetic nodes owned by this widget from `scene` and `targets`.
    pub(crate) fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        for id in self.synth_nodes.drain(..) {
            targets.remove(&id);
            scene.remove_node(id);
        }
    }

    /// Handle clicking column header `col_index`: emits `"sort"` with column key.
    #[must_use]
    pub(crate) fn handle_header_click(&self, col_index: usize) -> Option<SceneWireEvent> {
        if self.disabled {
            return None;
        }
        let col = self.columns.get(col_index)?;
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "sort",
            payload: col.key.clone(),
        })
    }

    /// Clear the list selection and emit `"select"` with `""` when changed.
    pub(crate) fn clear_selection(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.disabled || self.selected_key.is_empty() {
            return None;
        }
        self.selected_key.clear();
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: String::new(),
        })
    }

    /// Handle clicking a row item: updates focus/selection and emits `"select"`.
    pub(crate) fn handle_row_click(
        &mut self,
        item_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.disabled || !self.is_focusable_item(item_index) {
            return None;
        }
        let key = match self.items.get(item_index)? {
            ListItem::Row(r) => r.key.clone(),
            ListItem::Group { .. } => return None,
        };
        self.selected_key = key.clone();
        self.focused_key = Some(key.clone());
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: key,
        })
    }

    /// Handle UIA `ISelectionItemProvider::Select` on `row_index` (item index in `self.items`).
    #[allow(dead_code)]
    pub(crate) fn handle_a11y_select(
        &mut self,
        row_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        self.handle_row_click(row_index, scene, targets)
            .into_iter()
            .collect()
    }

    /// Scroll the virtualized viewport so data row `row_index` is materialized in `scene`.
    #[allow(dead_code)]
    pub(crate) fn realize_row(
        &mut self,
        row_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        let Some(item_idx) = self
            .items
            .iter()
            .enumerate()
            .filter(|(_, item)| matches!(item, ListItem::Row(_)))
            .nth(row_index)
            .map(|(idx, _)| idx)
        else {
            return false;
        };
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            item_idx,
            self.items.len(),
            self.density.row_height_dip(),
            self.scroll_y,
            self.viewport_height,
        );
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        self.last_window.visible_range().contains(&item_idx)
    }

    /// Handle double-clicking a row item: emits `"activate"`.
    #[must_use]
    pub(crate) fn handle_row_double_click(&self, item_index: usize) -> Option<SceneWireEvent> {
        if self.disabled || !self.is_focusable_item(item_index) {
            return None;
        }
        let key = match self.items.get(item_index)? {
            ListItem::Row(r) => r.key.clone(),
            ListItem::Group { .. } => return None,
        };
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "activate",
            payload: key,
        })
    }

    /// Handle keyboard navigation (`Up`/`Down`/`Home`/`End`/`PageUp`/`PageDown`/`Enter`/`Space`).
    pub(crate) fn handle_key_down(
        &mut self,
        key: &SceneKey,
        mods: Modifiers,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled || self.items.is_empty() || mods.alt || mods.meta {
            return Vec::new();
        }
        let cur_idx = self
            .focused_key
            .as_deref()
            .and_then(|k| self.item_index_of_key(k))
            .or_else(|| self.item_index_of_key(&self.selected_key));

        match key {
            SceneKey::Enter if !mods.ctrl => {
                if let Some(idx) = cur_idx
                    && self.is_focusable_item(idx)
                    && let Some(ListItem::Row(r)) = self.items.get(idx)
                {
                    return vec![SceneWireEvent {
                        node: self.owner_wire_key,
                        event: "activate",
                        payload: r.key.clone(),
                    }];
                }
                return Vec::new();
            }
            SceneKey::Space if !mods.ctrl => {
                if let Some(idx) = cur_idx
                    && self.is_focusable_item(idx)
                    && let Some(ListItem::Row(r)) = self.items.get(idx)
                {
                    let row_key = r.key.clone();
                    self.selected_key = row_key.clone();
                    self.focused_key = Some(row_key.clone());
                    self.rebuild_virtual_snapshot();
                    self.rebuild_scene(scene, targets);
                    return vec![SceneWireEvent {
                        node: self.owner_wire_key,
                        event: "select",
                        payload: row_key,
                    }];
                }
                return Vec::new();
            }
            _ => {}
        }

        let page = (self.visible_rows as usize).max(1);
        let next_idx = match key {
            SceneKey::ArrowDown => self.next_focusable_after(cur_idx),
            SceneKey::ArrowUp => self.prev_focusable_before(cur_idx),
            SceneKey::Home => self.first_focusable(),
            SceneKey::End => self.last_focusable(),
            SceneKey::PageDown => {
                let start = cur_idx
                    .unwrap_or(0)
                    .saturating_add(page)
                    .min(self.items.len() - 1);
                self.nearest_focusable_at_or_before(start)
                    .or_else(|| self.nearest_focusable_at_or_after(start))
            }
            SceneKey::PageUp => {
                let start = cur_idx.unwrap_or(self.items.len() - 1).saturating_sub(page);
                self.nearest_focusable_at_or_after(start)
                    .or_else(|| self.nearest_focusable_at_or_before(start))
            }
            _ => return Vec::new(),
        };

        let Some(target_idx) = next_idx else {
            return Vec::new();
        };
        let row_key = match &self.items[target_idx] {
            ListItem::Row(r) => r.key.clone(),
            ListItem::Group { .. } => return Vec::new(),
        };

        let row_h = self.density.row_height_dip();
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            target_idx,
            self.items.len(),
            row_h,
            self.scroll_y,
            self.viewport_height,
        );
        self.focused_key = Some(row_key.clone());
        let mut events = Vec::new();
        if !mods.ctrl {
            self.selected_key = row_key.clone();
            self.rebuild_virtual_snapshot();
            events.push(SceneWireEvent {
                node: self.owner_wire_key,
                event: "select",
                payload: row_key,
            });
        }
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        events
    }

    fn is_focusable_item(&self, idx: usize) -> bool {
        matches!(self.items.get(idx), Some(ListItem::Row(r)) if r.enabled)
    }

    fn first_focusable(&self) -> Option<usize> {
        (0..self.items.len()).find(|&i| self.is_focusable_item(i))
    }

    fn last_focusable(&self) -> Option<usize> {
        (0..self.items.len())
            .rev()
            .find(|&i| self.is_focusable_item(i))
    }

    fn next_focusable_after(&self, cur: Option<usize>) -> Option<usize> {
        let start = cur.map_or(0, |i| i + 1);
        (start..self.items.len()).find(|&i| self.is_focusable_item(i))
    }

    fn prev_focusable_before(&self, cur: Option<usize>) -> Option<usize> {
        let end = cur.unwrap_or(self.items.len());
        (0..end).rev().find(|&i| self.is_focusable_item(i))
    }

    fn nearest_focusable_at_or_after(&self, idx: usize) -> Option<usize> {
        (idx..self.items.len()).find(|&i| self.is_focusable_item(i))
    }

    fn nearest_focusable_at_or_before(&self, idx: usize) -> Option<usize> {
        (0..=idx.min(self.items.len().saturating_sub(1)))
            .rev()
            .find(|&i| self.is_focusable_item(i))
    }

    fn rebuild_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        let owner = self.owner;
        let row_h = self.density.row_height_dip();
        let window = ViewportWindow::compute(
            self.items.len(),
            row_h,
            self.scroll_y,
            self.viewport_height,
            self.overscan,
        );
        self.scroll_y = window.clamped_scroll_y;
        self.last_window = window;

        let multi_col = self.columns.len() > 1;
        let total_data_rows = self.data_row_count();
        let has_label = !self.visible_label.is_empty();
        let dark = is_dark_palette(&self.palette.text, &self.palette.bg);
        let hc = self.palette.high_contrast;
        let scroll_id = self.scroll_node_id();

        let root_h = match self.height_mode {
            CollectionHeightMode::Fill => "auto".to_owned(),
            CollectionHeightMode::Fixed(dip) => format!("{dip}"),
            CollectionHeightMode::AutoRows => "auto".to_owned(),
        };
        let is_fill_h = self.height_mode == CollectionHeightMode::Fill;

        let mut next_synth = Vec::with_capacity(20 + window.materialized_count() * 10);
        let container_id = if has_label {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "4");
            scene.set_attr(owner, "fill", "");
            scene.set_attr(owner, "border-width", "0");
            scene.set_attr(owner, "radius", "0");
            scene.set_attr(owner, "clip", "false");
            scene.set_attr(owner, "a11y-role", "generic");

            let frame_id = collection_synth_id(self.owner_wire_key, SLOT_FRAME);
            ensure_node(scene, frame_id, NodeKind::Box);
            scene.set_attr(frame_id, "layout-dir", "column");
            scene.set_attr(frame_id, "layout-w", "100%");
            scene.set_attr(frame_id, "layout-min-w", "0");
            match self.height_mode {
                CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                    scene.set_attr(frame_id, "layout-grow", "1");
                    scene.set_attr(frame_id, "layout-h", "auto");
                    scene.set_attr(frame_id, "layout-min-h", "0");
                }
                CollectionHeightMode::AutoRows => {
                    scene.set_attr(frame_id, "layout-grow", "0");
                    scene.set_attr(frame_id, "layout-h", "auto");
                }
            }
            next_synth.push(frame_id);
            frame_id
        } else {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "0");
            owner
        };

        let container_bg = if self.uses_host_tokens && dark && !hc {
            "#282828FF".to_owned()
        } else {
            effective_card_bg(&self.palette.bg, dark, hc, "#FFFFFFFF")
        };
        let container_border = effective_card_border(&self.palette.border, dark, hc);
        scene.set_attr(container_id, "fill", &container_bg);
        scene.set_attr(container_id, "border-color", &container_border);
        scene.set_attr(container_id, "border-width", "1");
        scene.set_attr(container_id, "radius", "4");
        scene.set_attr(container_id, "clip", "true");
        scene.set_attr(
            container_id,
            "a11y-role",
            if multi_col { "table" } else { "list-box" },
        );
        scene.set_attr(container_id, "a11y-name", &self.a11y_name);
        scene.set_attr(
            container_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );
        scene.set_attr(container_id, "a11y-row-count", &total_data_rows.to_string());
        scene.set_attr(
            container_id,
            "a11y-col-count",
            &self.columns.len().max(1).to_string(),
        );

        let view_w = resolve_viewport_width(scene, scroll_id, container_id, self.viewport_width);
        if view_w > 1.0 {
            self.viewport_width = view_w;
        }
        let scroll_x = scene.node(scroll_id).map_or(0.0, |n| n.scroll_x as f32);
        let total_cols_w = total_list_columns_width(&self.columns);
        let left_gutter = 6.0;
        let has_hscroll =
            !self.columns.is_empty() && view_w > 1.0 && total_cols_w + left_gutter > view_w + 1.0;
        let has_vscroll =
            window.total_height_dip > self.viewport_height + 0.5 && self.viewport_height > 0.0;
        let vscroll_gutter = if has_vscroll { 8.0 } else { 0.0 };
        let row_track_w = if has_hscroll {
            format!("{:.0}", total_cols_w + left_gutter + vscroll_gutter)
        } else {
            "100%".to_owned()
        };
        // Reserve 6 DIP left gutter on rows & headers (plus 6 DIP cell padding = 12 DIP
        // total) so the 3px selection pill at x=2..5 never touches column-0 text.
        let row_pad = if has_vscroll { "0,8,0,6" } else { "0,0,0,6" };

        let mut root_children = Vec::with_capacity(4);

        // 1. Column header bar (when columns are declared).
        if !self.columns.is_empty() {
            let header_id = collection_synth_id(self.owner_wire_key, SLOT_HEADER);
            ensure_node(scene, header_id, NodeKind::Box);
            scene.set_attr(header_id, "layout-dir", "row");
            scene.set_attr(header_id, "layout-align", "stretch");
            scene.set_attr(header_id, "layout-w", &row_track_w);
            scene.set_attr(header_id, "layout-h", &format!("{LIST_HEADER_HEIGHT_DIP}"));
            scene.set_attr(header_id, "layout-shrink", "0");
            scene.set_attr(header_id, "layout-pad", row_pad);
            scene.set_attr(
                header_id,
                "layout-margin",
                if has_hscroll && scroll_x > 0.5 {
                    format!("0,0,0,-{scroll_x:.1}")
                } else {
                    "0".to_owned()
                }
                .as_str(),
            );
            let header_bg = effective_header_bg(&self.palette.header_bg, dark, hc);
            scene.set_attr(header_id, "fill", &header_bg);
            scene.set_attr(header_id, "border-color", &self.palette.header_border);
            scene.set_attr(header_id, "border-width", "0,0,1,0");
            scene.set_attr(header_id, "a11y-role", "header");

            let col_count = self.columns.len();
            let mut header_cells = Vec::with_capacity(col_count);
            for (col_idx, col) in self.columns.iter().enumerate() {
                let base = SLOT_HEADER_CELL_BASE + (col_idx as u64) * SLOT_HEADER_CELL_STRIDE;
                let cell_id = collection_synth_id(self.owner_wire_key, base);
                let text_id = collection_synth_id(self.owner_wire_key, base + 1);
                let glyph_id = collection_synth_id(self.owner_wire_key, base + 2);

                let hovered = self.hovered_header == Some(col_idx) && !self.disabled;
                let is_last = col_idx + 1 == col_count;
                let align_str = col.align.as_text_align();

                ensure_node(scene, cell_id, NodeKind::Box);
                apply_column_width_attrs(scene, cell_id, col.width, col.min_width);
                scene.set_attr(cell_id, "layout-dir", "row");
                scene.set_attr(cell_id, "layout-align", "center");
                scene.set_attr(cell_id, "layout-justify", align_str);
                scene.set_attr(
                    cell_id,
                    "layout-pad",
                    if is_last && has_vscroll {
                        "0,12,0,6"
                    } else {
                        "0,6,0,6"
                    },
                );
                scene.set_attr(cell_id, "layout-gap", "4");
                scene.set_attr(
                    cell_id,
                    "fill",
                    if hovered {
                        &self.palette.header_hover
                    } else {
                        &self.palette.header_sortable_bg
                    },
                );
                if !is_last {
                    scene.set_attr(cell_id, "border-color", &self.palette.divider);
                    scene.set_attr(cell_id, "border-width", "0,1,0,0");
                } else {
                    scene.set_attr(cell_id, "border-width", "0");
                }
                scene.set_attr(
                    cell_id,
                    "cursor",
                    if self.disabled { "default" } else { "pointer" },
                );
                scene.set_attr(cell_id, "a11y-role", "column-header");
                scene.set_attr(cell_id, "a11y-name", &col.heading);
                scene.set_attr(cell_id, "a11y-col-index", &col_idx.to_string());
                scene.set_attr(cell_id, "a11y-sort", self.sort.a11y_sort_for(&col.key));
                scene.set_attr(
                    cell_id,
                    "a11y-description",
                    self.sort.description_for(&col.key),
                );
                scene.set_attr(
                    cell_id,
                    "a11y-disabled",
                    if self.disabled { "true" } else { "false" },
                );
                scene.set_attr(
                    cell_id,
                    "a11y-actions",
                    if self.disabled { "" } else { "click" },
                );

                ensure_node(scene, text_id, NodeKind::Text);
                scene.set_attr(text_id, "layout-w", "auto");
                scene.set_attr(text_id, "layout-grow", "0");
                scene.set_attr(text_id, "layout-shrink", "1");
                scene.set_attr(text_id, "layout-min-w", "0");
                scene.set_attr(text_id, "layout-max-w", "100%");
                scene.set_attr(text_id, "font-family", &self.palette.font_family);
                scene.set_attr(text_id, "font-size", "13");
                scene.set_attr(text_id, "font-weight", "600");
                scene.set_attr(
                    text_id,
                    "color",
                    if self.disabled {
                        &self.palette.disabled_text
                    } else if hovered {
                        &self.palette.header_hover_text
                    } else {
                        &self.palette.header_text
                    },
                );
                scene.set_attr(text_id, "text-align", align_str);
                scene.set_attr(text_id, "text-wrap", "ellipsis");
                scene.set_text(text_id, &col.heading);

                let glyph = self.sort.chevron_glyph_for(&col.key);
                if glyph.is_empty() {
                    scene.set_children(cell_id, &[text_id]);
                    next_synth.extend([cell_id, text_id]);
                } else {
                    ensure_node(scene, glyph_id, NodeKind::Text);
                    scene.set_attr(glyph_id, "layout-w", "14");
                    scene.set_attr(glyph_id, "layout-h", "16");
                    scene.set_attr(glyph_id, "layout-shrink", "0");
                    scene.set_attr(glyph_id, "font-family", "Segoe Fluent Icons");
                    scene.set_attr(glyph_id, "font-size", "12");
                    scene.set_attr(
                        glyph_id,
                        "color",
                        if self.disabled {
                            &self.palette.disabled_text
                        } else {
                            &self.palette.sort_glyph
                        },
                    );
                    scene.set_attr(glyph_id, "text-align", "center");
                    scene.set_attr(glyph_id, "text-wrap", "nowrap");
                    scene.set_attr(glyph_id, "a11y-hidden", "true");
                    scene.set_text(glyph_id, glyph);

                    if col.align == ColumnAlign::End {
                        scene.set_children(cell_id, &[glyph_id, text_id]);
                    } else {
                        scene.set_children(cell_id, &[text_id, glyph_id]);
                    }
                    next_synth.extend([cell_id, text_id, glyph_id]);
                }
                header_cells.push(cell_id);
                targets.insert(
                    cell_id,
                    CollectionTarget::ListHeader {
                        owner,
                        col_index: col_idx,
                    },
                );
            }
            scene.set_children(header_id, &header_cells);
            root_children.push(header_id);
            next_synth.push(header_id);
        }

        // 2. Virtualized scroll viewport.
        ensure_node(scene, scroll_id, NodeKind::Scroll);
        scene.set_attr(
            scroll_id,
            "scroll-axis",
            if has_hscroll { "both" } else { "y" },
        );
        scene.set_attr(scroll_id, "scrollbar-mode", "hidden");
        scene.set_attr(scroll_id, "layout-dir", "column");
        scene.set_attr(scroll_id, "layout-w", "100%");
        scene.set_attr(scroll_id, "layout-min-w", "0");
        match self.height_mode {
            CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                scene.set_attr(scroll_id, "layout-grow", "1");
                scene.set_attr(scroll_id, "layout-h", "auto");
                scene.set_attr(scroll_id, "layout-min-h", "0");
            }
            CollectionHeightMode::AutoRows => {
                scene.set_attr(scroll_id, "layout-grow", "0");
                scene.set_attr(scroll_id, "layout-h", &format!("{}", self.viewport_height));
            }
        }
        scene.set_attr(scroll_id, "clip", "true");
        scene.set_attr(
            scroll_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(scroll_id, "a11y-role", "generic");
        scene.set_attr(scroll_id, "a11y-actions", "focus");
        next_synth.push(scroll_id);
        targets.insert(scroll_id, CollectionTarget::ListScroll { owner });

        let mut scroll_children = Vec::with_capacity(window.materialized_count() + 2);

        if window.top_spacer_dip > 0.0 {
            let top_id = collection_synth_id(self.owner_wire_key, SLOT_TOP_SPACER);
            ensure_node(scene, top_id, NodeKind::Box);
            scene.set_attr(top_id, "layout-w", &row_track_w);
            scene.set_attr(top_id, "layout-h", &format!("{}", window.top_spacer_dip));
            scene.set_attr(top_id, "layout-shrink", "0");
            scene.set_attr(top_id, "a11y-role", "generic");
            scroll_children.push(top_id);
            next_synth.push(top_id);
        }

        // Precompute data-row ordinal up to `window.first_visible` so `a11y-row-index`
        // is exact even when group headers precede the viewport.
        let mut data_row_ordinal = self.items[..window.first_visible]
            .iter()
            .filter(|i| matches!(i, ListItem::Row(_)))
            .count();

        let pill_top = ((row_h - 16.0) * 0.5).max(0.0);
        let pill_inset = format!("{pill_top:.1},,,2");

        for item_idx in window.visible_range() {
            let slot_key = Self::item_slot_key(&self.items[item_idx], item_idx);
            let slot = self
                .row_key_slots
                .get(&slot_key)
                .copied()
                .unwrap_or(item_idx as u32);
            let base = SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE;
            let row_id = collection_synth_id(self.owner_wire_key, base);
            match &self.items[item_idx] {
                ListItem::Group { label, .. } => {
                    let text_id = collection_synth_id(self.owner_wire_key, base + 1);
                    ensure_node(scene, row_id, NodeKind::Box);
                    scene.set_attr(row_id, "layout-dir", "row");
                    scene.set_attr(row_id, "layout-align", "center");
                    scene.set_attr(row_id, "layout-w", &row_track_w);
                    scene.set_attr(row_id, "layout-h", &format!("{row_h}"));
                    scene.set_attr(row_id, "layout-shrink", "0");
                    scene.set_attr(row_id, "layout-min-w", "0");
                    scene.set_attr(row_id, "clip", "true");
                    scene.set_attr(
                        row_id,
                        "layout-pad",
                        if has_vscroll { "0,20,0,12" } else { "0,6,0,12" },
                    );
                    scene.set_attr(row_id, "fill", &self.palette.group_header_bg);
                    scene.set_attr(row_id, "border-color", &self.palette.divider);
                    scene.set_attr(row_id, "border-width", "0,0,1,0");
                    scene.set_attr(row_id, "a11y-role", "heading");
                    scene.set_attr(row_id, "a11y-name", label);

                    ensure_node(scene, text_id, NodeKind::Text);
                    scene.set_attr(text_id, "layout-grow", "1");
                    scene.set_attr(text_id, "layout-shrink", "1");
                    scene.set_attr(text_id, "layout-min-w", "0");
                    scene.set_attr(text_id, "font-family", &self.palette.font_family);
                    scene.set_attr(text_id, "font-size", "14");
                    scene.set_attr(text_id, "font-weight", "600");
                    scene.set_attr(text_id, "color", &self.palette.group_header_text);
                    scene.set_attr(text_id, "text-wrap", "ellipsis");
                    scene.set_text(text_id, label);

                    scene.set_children(row_id, &[text_id]);
                    scroll_children.push(row_id);
                    next_synth.extend([row_id, text_id]);
                }
                ListItem::Row(row) => {
                    let row_ordinal = data_row_ordinal;
                    data_row_ordinal += 1;

                    let row_disabled = self.disabled || !row.enabled;
                    let selected = !self.selected_key.is_empty() && row.key == self.selected_key;
                    let hovered = self.hovered_row == Some(item_idx) && !row_disabled;

                    ensure_node(scene, row_id, NodeKind::Box);
                    scene.set_attr(row_id, "layout-dir", "row");
                    scene.set_attr(row_id, "layout-align", "stretch");
                    scene.set_attr(row_id, "layout-w", &row_track_w);
                    scene.set_attr(row_id, "layout-h", &format!("{row_h}"));
                    scene.set_attr(row_id, "layout-shrink", "0");
                    scene.set_attr(row_id, "layout-pad", row_pad);
                    scene.set_attr(row_id, "radius", if multi_col { "0" } else { "4" });
                    scene.set_attr(row_id, "border-color", &self.palette.divider);
                    scene.set_attr(row_id, "border-width", "0,0,1,0");
                    scene.set_attr(
                        row_id,
                        "cursor",
                        if row_disabled { "default" } else { "pointer" },
                    );
                    let row_fill = if selected && hovered {
                        effective_selected_fill(&self.palette.row_selected_hover, dark, hc)
                    } else if selected {
                        effective_selected_fill(&self.palette.row_selected, dark, hc)
                    } else if hovered {
                        self.palette.row_hover.clone()
                    } else {
                        self.palette.row_bg.clone()
                    };
                    scene.set_attr(row_id, "fill", &row_fill);
                    scene.set_attr(
                        row_id,
                        "a11y-role",
                        if multi_col {
                            "list-item"
                        } else {
                            "list-box-option"
                        },
                    );
                    let row_name = row
                        .cells
                        .first()
                        .map(|c| c.text.as_str())
                        .filter(|s| !s.is_empty())
                        .unwrap_or(&row.key);
                    scene.set_attr(row_id, "a11y-name", row_name);
                    scene.set_attr(
                        row_id,
                        "a11y-selected",
                        if selected { "true" } else { "false" },
                    );
                    scene.set_attr(row_id, "a11y-row-index", &row_ordinal.to_string());
                    scene.set_attr(row_id, "a11y-row-count", &total_data_rows.to_string());
                    scene.set_attr(
                        row_id,
                        "a11y-stable-key",
                        &crate::scene::uia_ext::virtual_row_stable_key(container_id, slot),
                    );
                    scene.set_attr(
                        row_id,
                        "a11y-disabled",
                        if row_disabled { "true" } else { "false" },
                    );
                    scene.set_attr(
                        row_id,
                        "a11y-actions",
                        if row_disabled { "" } else { "select,click" },
                    );

                    // 3px left accent pill overlaid on selected row (zero flow offset so
                    // column boundaries stay pixel-aligned with the header bar).
                    let pill_id = collection_synth_id(self.owner_wire_key, base + 1);
                    ensure_node(scene, pill_id, NodeKind::Box);
                    scene.set_attr(pill_id, "layout-pos", "absolute");
                    scene.set_attr(pill_id, "layout-inset", &pill_inset);
                    scene.set_attr(pill_id, "layout-w", "3");
                    scene.set_attr(pill_id, "layout-h", "16");
                    scene.set_attr(pill_id, "radius", "1.5");
                    scene.set_attr(pill_id, "pick", "none");
                    scene.set_attr(pill_id, "a11y-hidden", "true");
                    scene.set_attr(
                        pill_id,
                        "fill",
                        if selected && row_disabled {
                            self.palette.pill_disabled.as_str()
                        } else if selected {
                            self.palette.pill.as_str()
                        } else {
                            ""
                        },
                    );
                    scene.set_attr(pill_id, "a11y-role", "generic");

                    let mut row_children = Vec::with_capacity(1 + row.cells.len());
                    next_synth.push(row_id);

                    let text_color = if row_disabled {
                        &self.palette.disabled_text
                    } else if selected {
                        &self.palette.selected_text
                    } else if hovered {
                        &self.palette.hover_text
                    } else {
                        &self.palette.text
                    };

                    let cell_count = row.cells.len();
                    for (col_idx, cell) in row.cells.iter().enumerate() {
                        let is_last_cell = col_idx + 1 == cell_count;
                        let cell_box_id = collection_synth_id(
                            self.owner_wire_key,
                            base + 2 + (col_idx as u64) * 2,
                        );
                        let cell_text_id = collection_synth_id(
                            self.owner_wire_key,
                            base + 3 + (col_idx as u64) * 2,
                        );
                        let col_opt = self.columns.get(col_idx);
                        let align_str = col_opt.map_or("start", |c| c.align.as_text_align());
                        let tabular = col_opt.is_some_and(|c| c.tabular);
                        let styled = resolve_cell_style(
                            cell.tone,
                            cell.presentation,
                            !cell.text.is_empty(),
                            &CellPaletteContext {
                                dark,
                                high_contrast: hc,
                                disabled: row_disabled,
                                accent: &self.palette.pill,
                                text: text_color,
                                secondary_text: &self.palette.secondary_text,
                                disabled_text: &self.palette.disabled_text,
                            },
                        );

                        ensure_node(scene, cell_box_id, NodeKind::Box);
                        if let Some(col) = col_opt {
                            apply_column_width_attrs(scene, cell_box_id, col.width, col.min_width);
                        } else {
                            scene.set_attr(cell_box_id, "layout-grow", "1");
                            scene.set_attr(cell_box_id, "layout-shrink", "1");
                            scene.set_attr(cell_box_id, "layout-w", "0");
                            scene.set_attr(cell_box_id, "layout-min-w", "0");
                            scene.set_attr(cell_box_id, "clip", "true");
                        }
                        scene.set_attr(cell_box_id, "layout-dir", "row");
                        scene.set_attr(cell_box_id, "layout-align", "center");
                        scene.set_attr(cell_box_id, "layout-justify", align_str);
                        scene.set_attr(
                            cell_box_id,
                            "layout-pad",
                            match styled.wrapper {
                                CellWrapperKind::Heat(_) => {
                                    if is_last_cell && has_vscroll {
                                        "2,12,2,3"
                                    } else {
                                        "2,3,2,3"
                                    }
                                }
                                CellWrapperKind::None | CellWrapperKind::Pill(_) => {
                                    if is_last_cell && has_vscroll {
                                        "0,12,0,6"
                                    } else {
                                        "0,6,0,6"
                                    }
                                }
                            },
                        );
                        if multi_col {
                            scene.set_attr(cell_box_id, "a11y-role", "cell");
                            scene.set_attr(cell_box_id, "a11y-name", &cell.text);
                            scene.set_attr(cell_box_id, "a11y-row-index", &row_ordinal.to_string());
                            scene.set_attr(cell_box_id, "a11y-col-index", &col_idx.to_string());
                            scene.set_attr(
                                cell_box_id,
                                "a11y-stable-key",
                                &crate::scene::uia_ext::virtual_cell_stable_key(
                                    container_id,
                                    slot,
                                    col_idx,
                                ),
                            );
                        } else {
                            scene.set_attr(cell_box_id, "a11y-role", "generic");
                        }

                        project_styled_cell_content(
                            scene,
                            &StyledCellSpec {
                                owner_wire_key: self.owner_wire_key,
                                row_slot_index: slot as usize,
                                col_index: col_idx,
                                cell_box_id,
                                cell_text_id,
                                leading_child: None,
                                text: &cell.text,
                                font_family: &self.palette.font_family,
                                align_str,
                                tabular,
                            },
                            &styled,
                            &mut next_synth,
                        );
                        row_children.push(cell_box_id);
                    }

                    // Place the absolute selection pill last so it paints crisp over the row edge.
                    row_children.push(pill_id);
                    next_synth.push(pill_id);

                    scene.set_children(row_id, &row_children);
                    scroll_children.push(row_id);
                    targets.insert(
                        row_id,
                        CollectionTarget::ListRow {
                            owner,
                            item_index: item_idx,
                        },
                    );
                }
            }
        }

        if window.bottom_spacer_dip > 0.0 {
            let bot_id = collection_synth_id(self.owner_wire_key, SLOT_BOTTOM_SPACER);
            ensure_node(scene, bot_id, NodeKind::Box);
            scene.set_attr(bot_id, "layout-w", &row_track_w);
            scene.set_attr(bot_id, "layout-h", &format!("{}", window.bottom_spacer_dip));
            scene.set_attr(bot_id, "layout-shrink", "0");
            scene.set_attr(bot_id, "a11y-role", "generic");
            scroll_children.push(bot_id);
            next_synth.push(bot_id);
        }

        scene.set_children(scroll_id, &scroll_children);
        root_children.push(scroll_id);

        let thumb_color = scrollbar_thumb_color(dark, hc, &self.palette.text);
        if has_vscroll {
            let header_offset = if self.columns.is_empty() {
                0.0
            } else {
                LIST_HEADER_HEIGHT_DIP
            };
            let vthumb_id = project_vertical_scrollbar(
                scene,
                self.owner_wire_key,
                header_offset,
                self.viewport_height,
                window.total_height_dip,
                window.clamped_scroll_y,
                &thumb_color,
            );
            root_children.push(vthumb_id);
            next_synth.push(vthumb_id);
        }
        if has_hscroll {
            let (htrack_id, hthumb_id) = project_horizontal_scrollbar(
                scene,
                self.owner_wire_key,
                HorizontalScrollbarSpec {
                    viewport_width_dip: view_w,
                    total_width_dip: total_cols_w + left_gutter + vscroll_gutter,
                    scroll_x_dip: scroll_x,
                    has_vscroll,
                    thumb_color: &thumb_color,
                    divider_color: &self.palette.divider,
                },
            );
            root_children.push(htrack_id);
            next_synth.extend([htrack_id, hthumb_id]);
        }

        scene.set_children(container_id, &root_children);
        if has_label {
            let label_id = collection_synth_id(self.owner_wire_key, SLOT_LABEL);
            ensure_collection_label(
                scene,
                label_id,
                &self.visible_label,
                &self.palette.font_family,
                if self.disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.text
                },
            );
            next_synth.push(label_id);
            scene.set_children(owner, &[label_id, container_id]);
        }

        reconcile_synth_nodes(scene, targets, &mut self.synth_nodes, next_synth);
    }
}

// =============================================================================
// 3. TreeViewWidget (`spec-kind="tree-view"`)
// =============================================================================

/// Resolved Fluent 2 `tv-*` tokens for `TreeViewWidget`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct TreeViewPalette {
    pub(crate) bg: String,
    pub(crate) border: String,
    pub(crate) hover_border: String,
    pub(crate) pressed_border: String,
    pub(crate) selected_border: String,
    pub(crate) selected_hover_border: String,
    pub(crate) selected_pressed_border: String,
    pub(crate) disabled_border: String,
    pub(crate) selected_disabled_border: String,
    pub(crate) item_hover: String,
    pub(crate) item_pressed: String,
    pub(crate) item_selected: String,
    pub(crate) item_selected_hover: String,
    pub(crate) item_selected_pressed: String,
    pub(crate) item_disabled: String,
    pub(crate) pill: String,
    pub(crate) pill_disabled: String,
    pub(crate) text: String,
    pub(crate) hover_text: String,
    pub(crate) pressed_text: String,
    pub(crate) selected_text: String,
    pub(crate) selected_hover_text: String,
    pub(crate) selected_pressed_text: String,
    pub(crate) chevron: String,
    pub(crate) disabled_text: String,
    pub(crate) focus_outer: String,
    pub(crate) focus_inner: String,
    pub(crate) high_contrast: bool,
    pub(crate) font_family: String,
}

impl TreeViewPalette {
    /// Resolve `tv-*` tokens from `spec-kind="collection-theme"` child if present,
    /// falling back to `owner_node` and Fluent 2 light defaults.
    #[cfg_attr(not(test), allow(dead_code))]
    #[must_use]
    pub(crate) fn from_wire(owner_node: &WireNode, theme_node: Option<&WireNode>) -> Self {
        Self::from_wire_with_tokens(owner_node, theme_node, &SceneTokens::default_light()).0
    }

    /// Resolve `tv-*` tokens from `theme_node` and `owner_node`, falling back to
    /// `tokens.tree_view_palette()`. Returns `(palette, has_explicit_theme)`.
    #[must_use]
    pub(crate) fn from_wire_with_tokens(
        owner_node: &WireNode,
        theme_node: Option<&WireNode>,
        tokens: &SceneTokens,
    ) -> (Self, bool) {
        let defaults = tokens.tree_view_palette();
        let mut explicit = theme_node.is_some();
        let mut pick = |name: &str, default: &str| {
            let (val, was_explicit) =
                pick_theme_attr_with_tokens(owner_node, theme_node, name, default, tokens);
            if was_explicit {
                explicit = true;
            }
            val
        };
        let hc_default = if defaults.high_contrast {
            "true"
        } else {
            "false"
        };
        let palette = Self {
            bg: pick("tv-bg", &defaults.bg),
            border: pick("tv-border", &defaults.border),
            hover_border: pick("tv-hover-border", &defaults.hover_border),
            pressed_border: pick("tv-pressed-border", &defaults.pressed_border),
            selected_border: pick("tv-selected-border", &defaults.selected_border),
            selected_hover_border: pick(
                "tv-selected-hover-border",
                &defaults.selected_hover_border,
            ),
            selected_pressed_border: pick(
                "tv-selected-pressed-border",
                &defaults.selected_pressed_border,
            ),
            disabled_border: pick("tv-disabled-border", &defaults.disabled_border),
            selected_disabled_border: pick(
                "tv-selected-disabled-border",
                &defaults.selected_disabled_border,
            ),
            item_hover: pick("tv-item-hover", &defaults.item_hover),
            item_pressed: pick("tv-item-pressed", &defaults.item_pressed),
            item_selected: pick("tv-item-selected", &defaults.item_selected),
            item_selected_hover: pick("tv-item-selected-hover", &defaults.item_selected_hover),
            item_selected_pressed: pick(
                "tv-item-selected-pressed",
                &defaults.item_selected_pressed,
            ),
            item_disabled: pick("tv-item-disabled", &defaults.item_disabled),
            pill: pick("tv-pill-color", &defaults.pill),
            pill_disabled: pick("tv-pill-disabled", &defaults.pill_disabled),
            text: pick("tv-text", &defaults.text),
            hover_text: pick("tv-hover-text", &defaults.hover_text),
            pressed_text: pick("tv-pressed-text", &defaults.pressed_text),
            selected_text: pick("tv-selected-text", &defaults.selected_text),
            selected_hover_text: pick("tv-selected-hover-text", &defaults.selected_hover_text),
            selected_pressed_text: pick(
                "tv-selected-pressed-text",
                &defaults.selected_pressed_text,
            ),
            chevron: pick("tv-chevron-color", &defaults.chevron),
            disabled_text: pick("tv-disabled-text", &defaults.disabled_text),
            focus_outer: pick("tv-focus-outer", &defaults.focus_outer),
            focus_inner: pick("tv-focus-inner", &defaults.focus_inner),
            high_contrast: pick("tv-hc", hc_default) == "true",
            font_family: pick("tv-font-family", &defaults.font_family),
        };
        (palette, explicit)
    }
}

/// One raw flat `ui-tree-node` entry read from the wire tree.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct TreeNodeEntry {
    pub(crate) key: String,
    pub(crate) label: String,
    pub(crate) parent: Option<String>,
    pub(crate) expanded: bool,
    pub(crate) icon: String,
    pub(crate) enabled: bool,
}

impl TreeNodeEntry {
    /// Decoded Segoe Fluent Icons glyph when `icon` / `command-icon` encodes `"glyph:<hex>"`.
    #[must_use]
    pub(crate) fn icon_glyph(&self) -> Option<char> {
        parse_icon_glyph(&self.icon)
    }
}

/// One visible (expanded-path) pre-order tree row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct VisibleTreeRow {
    pub(crate) key: String,
    pub(crate) label: String,
    pub(crate) parent: Option<String>,
    pub(crate) depth: u32,
    pub(crate) has_children: bool,
    pub(crate) is_expanded: bool,
    pub(crate) enabled: bool,
    pub(crate) icon: String,
    pub(crate) icon_glyph: Option<char>,
    pub(crate) position: u32,
    pub(crate) set_size: u32,
}

impl VisibleTreeRow {
    /// Segoe Fluent Icons chevron (`U+E70D` expanded, `U+E76C` collapsed, `""` leaf).
    #[must_use]
    pub(crate) const fn chevron_glyph(&self) -> &'static str {
        if !self.has_children {
            ""
        } else if self.is_expanded {
            "\u{E70D}"
        } else {
            "\u{E76C}"
        }
    }
}

/// Validate a flat tree description (no empty keys, no duplicate keys, no
/// missing parents, no cycles) and flatten its visible rows in pre-order.
pub(crate) fn flatten_visible_tree(entries: &[TreeNodeEntry]) -> Result<Vec<VisibleTreeRow>> {
    let mut by_key: HashMap<&str, &TreeNodeEntry> = HashMap::with_capacity(entries.len());
    for entry in entries {
        if entry.key.is_empty() {
            return Err("tree node key must not be empty".into());
        }
        if by_key.insert(entry.key.as_str(), entry).is_some() {
            return Err(format!("duplicate tree node key {:?}", entry.key));
        }
    }

    let mut roots: Vec<&TreeNodeEntry> = Vec::new();
    let mut children_map: HashMap<&str, Vec<&TreeNodeEntry>> = HashMap::new();
    for entry in entries {
        match entry.parent.as_deref() {
            None => roots.push(entry),
            Some(owner) => {
                if !by_key.contains_key(owner) {
                    return Err(format!(
                        "tree node {:?} references missing parent {owner:?}",
                        entry.key
                    ));
                }
                children_map.entry(owner).or_default().push(entry);
            }
        }
    }

    // Cycle check: every parent exists, so any node unreachable from roots lies on a cycle.
    let mut reached: HashSet<&str> = HashSet::with_capacity(entries.len());
    let mut pending: Vec<&str> = roots.iter().map(|r| r.key.as_str()).collect();
    while let Some(k) = pending.pop() {
        if reached.insert(k)
            && let Some(kids) = children_map.get(k)
        {
            for kid in kids {
                pending.push(kid.key.as_str());
            }
        }
    }
    for entry in entries {
        if !reached.contains(entry.key.as_str()) {
            return Err(format!("tree cycle detected involving {:?}", entry.key));
        }
    }

    // Pre-order DFS over expanded branches, preserving sibling declaration order.
    struct Frame<'a> {
        entry: &'a TreeNodeEntry,
        depth: u32,
        position: u32,
        set_size: u32,
    }

    let mut rows = Vec::with_capacity(entries.len());
    let mut stack: Vec<Frame<'_>> = Vec::with_capacity(entries.len());
    let root_set_size = roots.len() as u32;
    for (idx, entry) in roots.iter().enumerate().rev() {
        stack.push(Frame {
            entry,
            depth: 0,
            position: (idx as u32) + 1,
            set_size: root_set_size,
        });
    }

    while let Some(frame) = stack.pop() {
        let kids = children_map
            .get(frame.entry.key.as_str())
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let has_children = !kids.is_empty();
        let is_expanded = has_children && frame.entry.expanded;
        rows.push(VisibleTreeRow {
            key: frame.entry.key.clone(),
            label: frame.entry.label.clone(),
            parent: frame.entry.parent.clone(),
            depth: frame.depth,
            has_children,
            is_expanded,
            enabled: frame.entry.enabled,
            icon: frame.entry.icon.clone(),
            icon_glyph: frame.entry.icon_glyph(),
            position: frame.position,
            set_size: frame.set_size,
        });
        if is_expanded {
            let kid_set_size = kids.len() as u32;
            for (idx, kid) in kids.iter().enumerate().rev() {
                stack.push(Frame {
                    entry: kid,
                    depth: frame.depth + 1,
                    position: (idx as u32) + 1,
                    set_size: kid_set_size,
                });
            }
        }
    }

    Ok(rows)
}

/// Collect `spec-kind="collection-theme"` carrier and all `ui-tree-node` children.
fn collect_wire_tree_nodes(
    tree: &WireTree,
    owner: WireKey,
) -> Result<(Option<WireKey>, Vec<TreeNodeEntry>)> {
    let mut theme_key = None;
    let mut entries = Vec::new();
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();

    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("collection-theme") => {
                theme_key = Some(child_key);
            }
            WireKind::Element(tag) if tag == "ui-tree-node" => {
                let key = child.attr("key").unwrap_or("").to_owned();
                let label = child.attr("label").unwrap_or("").to_owned();
                let parent = match child.attr("parent") {
                    None | Some("") => None,
                    Some(raw) => {
                        let stripped = raw.strip_prefix('1').unwrap_or(raw);
                        if stripped.is_empty() {
                            return Err("invalid tree parent encoding".into());
                        }
                        Some(stripped.to_owned())
                    }
                };
                let expanded = child.attr("expanded") == Some("true");
                let icon = child
                    .attr("command-icon")
                    .filter(|s| !s.is_empty())
                    .or_else(|| child.attr("icon").filter(|s| !s.is_empty()))
                    .unwrap_or("")
                    .to_owned();
                let enabled = child.attr("enabled") != Some("false")
                    && child.attr("a11y-disabled") != Some("true");
                entries.push(TreeNodeEntry {
                    key,
                    label,
                    parent,
                    expanded,
                    icon,
                    enabled,
                });
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(tag) => {
                return Err(format!("unexpected {tag:?} under tree-view"));
            }
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }

    Ok((theme_key, entries))
}

/// Retained virtualized `TreeView` widget projected inside `host_scene::Scene`,
/// enforcing all invariants from `models/scene_collections.qnt`.
pub(crate) struct TreeViewWidget {
    pub(crate) owner: NodeId,
    pub(crate) owner_wire_key: WireKey,
    pub(crate) a11y_name: String,
    pub(crate) visible_label: String,
    pub(crate) disabled: bool,
    pub(crate) selected_key: String,
    pub(crate) focused_key: Option<String>,
    pub(crate) visible_rows_pref: u32,
    pub(crate) height_mode: CollectionHeightMode,
    pub(crate) palette: TreeViewPalette,
    pub(crate) uses_host_tokens: bool,
    pub(crate) entries: Vec<TreeNodeEntry>,
    pub(crate) visible_rows: Vec<VisibleTreeRow>,
    parent_map: HashMap<String, Option<String>>,
    pub(crate) scroll_y: f32,
    pub(crate) viewport_height: f32,
    pub(crate) overscan: usize,
    pub(crate) hovered_row: Option<usize>,
    row_key_slots: HashMap<String, u32>,
    next_row_slot: u32,
    virtual_snapshot: Arc<VirtualCollectionSnapshot>,
    snapshot_generation: u64,
    synth_nodes: Vec<NodeId>,
    last_window: ViewportWindow,
}

impl TreeViewWidget {
    #[must_use]
    pub(crate) fn new(owner_wire_key: WireKey, palette: TreeViewPalette) -> Self {
        Self {
            owner: NodeId(owner_wire_key as u64),
            owner_wire_key,
            a11y_name: String::new(),
            visible_label: String::new(),
            disabled: false,
            selected_key: String::new(),
            focused_key: None,
            visible_rows_pref: 8,
            height_mode: CollectionHeightMode::AutoRows,
            palette,
            uses_host_tokens: true,
            entries: Vec::new(),
            visible_rows: Vec::new(),
            parent_map: HashMap::new(),
            scroll_y: 0.0,
            viewport_height: 8.0 * COLLECTION_ROW_HEIGHT_DIP,
            overscan: DEFAULT_OVERSCAN_ROWS,
            hovered_row: None,
            row_key_slots: HashMap::new(),
            next_row_slot: 0,
            virtual_snapshot: Arc::new(VirtualCollectionSnapshot::default()),
            snapshot_generation: 0,
            synth_nodes: Vec::new(),
            last_window: ViewportWindow::compute(0, COLLECTION_ROW_HEIGHT_DIP, 0.0, 0.0, 0),
        }
    }

    /// Return the `NodeId` exposing this `TreeView`'s UIA collection role
    /// (`tree`) and owning its `VirtualCollectionSnapshot`.
    #[must_use]
    pub(crate) fn a11y_container_node_id(&self) -> NodeId {
        if self.visible_label.is_empty() {
            self.owner
        } else {
            collection_synth_id(self.owner_wire_key, SLOT_FRAME)
        }
    }

    /// Return the lock-free cached virtual collection snapshot (never cloned on scroll).
    #[must_use]
    pub(crate) fn virtual_snapshot(&self) -> Arc<VirtualCollectionSnapshot> {
        Arc::clone(&self.virtual_snapshot)
    }

    fn reconcile_row_slots(&mut self) {
        let live_entries: HashSet<&str> = self.entries.iter().map(|e| e.key.as_str()).collect();
        self.row_key_slots
            .retain(|k, _| live_entries.contains(k.as_str()));
        for row in &self.visible_rows {
            if !self.row_key_slots.contains_key(&row.key) {
                let slot = self.next_row_slot;
                self.next_row_slot = self.next_row_slot.saturating_add(1);
                self.row_key_slots.insert(row.key.clone(), slot);
            }
        }
    }

    fn rebuild_virtual_snapshot(&mut self) {
        self.snapshot_generation = self.snapshot_generation.wrapping_add(1);
        let rows: Vec<VirtualRowEntry> = self
            .visible_rows
            .iter()
            .enumerate()
            .map(|(vis_idx, row)| {
                let stable_slot = self
                    .row_key_slots
                    .get(&row.key)
                    .copied()
                    .unwrap_or(vis_idx as u32);
                let name = if row.label.is_empty() {
                    row.key.clone()
                } else {
                    row.label.clone()
                };
                let selected = !self.selected_key.is_empty() && row.key == self.selected_key;
                VirtualRowEntry {
                    row_index: vis_idx,
                    stable_slot,
                    key: row.key.clone(),
                    name: name.clone(),
                    cell_values: vec![name],
                    selected,
                }
            })
            .collect();
        let total_rows = rows.len();
        self.virtual_snapshot = Arc::new(VirtualCollectionSnapshot {
            generation: self.snapshot_generation,
            total_rows,
            column_count: 1,
            rows,
        });
    }

    #[must_use]
    pub(crate) const fn scroll_node_id(&self) -> NodeId {
        collection_synth_id(self.owner_wire_key, SLOT_SCROLL)
    }

    #[must_use]
    pub(crate) const fn viewport_window(&self) -> ViewportWindow {
        self.last_window
    }

    /// Return the visible row index for `key`, if visible.
    #[must_use]
    pub(crate) fn visible_index_of(&self, key: &str) -> Option<usize> {
        if key.is_empty() {
            return None;
        }
        self.visible_rows.iter().position(|r| r.key == key)
    }

    /// True if `ancestor` is a proper ancestor of `key` in the current forest.
    #[must_use]
    pub(crate) fn is_ancestor(&self, ancestor: &str, key: &str) -> bool {
        let mut cursor = self.parent_map.get(key).and_then(|p| p.as_deref());
        while let Some(p) = cursor {
            if p == ancestor {
                return true;
            }
            cursor = self.parent_map.get(p).and_then(|next| next.as_deref());
        }
        false
    }

    /// Find the nearest visible enabled ancestor of `key` (used by `collapseRefocus`).
    fn nearest_visible_enabled_ancestor(
        parent_map: &HashMap<String, Option<String>>,
        visible_rows: &[VisibleTreeRow],
        key: &str,
    ) -> Option<String> {
        let mut cursor = parent_map.get(key).and_then(|p| p.as_deref());
        while let Some(p) = cursor {
            if visible_rows.iter().any(|r| r.key == p && r.enabled) {
                return Some(p.to_owned());
            }
            cursor = parent_map.get(p).and_then(|next| next.as_deref());
        }
        None
    }

    /// Sync wire attributes, theme carrier, and `ui-tree-node` children into
    /// this widget, enforcing `invForestWellFormed`, `invNoDanglingSelection`,
    /// `invCollapseHidesFocusSafely`, and `invViewportBounds`.
    #[allow(dead_code)]
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Result<()> {
        self.sync_from_wire_with_tokens(tree, scene, targets, &SceneTokens::default_light())
    }

    pub(crate) fn sync_from_wire_with_tokens(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
        tokens: &SceneTokens,
    ) -> Result<()> {
        let node = tree.node(self.owner_wire_key);
        let (theme_key, entries) = collect_wire_tree_nodes(tree, self.owner_wire_key)?;
        let next_visible = flatten_visible_tree(&entries)?;
        let theme_node = theme_key.map(|k| tree.node(k));
        let (palette, explicit_theme) =
            TreeViewPalette::from_wire_with_tokens(node, theme_node, tokens);
        self.uses_host_tokens = !explicit_theme;

        let next_parent_map: HashMap<String, Option<String>> = entries
            .iter()
            .map(|e| (e.key.clone(), e.parent.clone()))
            .collect();

        // Capture old focus rank before replacing visible rows (for `removeItem` fallback).
        let old_focus_rank = self
            .focused_key
            .as_deref()
            .and_then(|k| self.visible_index_of(k));

        self.a11y_name = node
            .attr("a11y-name")
            .or_else(|| node.attr("label"))
            .unwrap_or("")
            .to_owned();
        self.visible_label = if node.attr("label-visibility") == Some("visible") {
            self.a11y_name.clone()
        } else {
            String::new()
        };
        self.disabled =
            node.attr("a11y-disabled") == Some("true") || node.attr("enabled") == Some("false");
        let wire_selected_opt = node.attr("spec-selected").or_else(|| node.attr("selected"));
        self.visible_rows_pref = node
            .attr("visible-rows")
            .and_then(|s| s.trim().parse::<u32>().ok())
            .unwrap_or(8)
            .clamp(1, 100);
        self.height_mode = CollectionHeightMode::parse(node.attr("height"));
        self.palette = palette;

        if self.height_mode == CollectionHeightMode::AutoRows {
            self.viewport_height = (self.visible_rows_pref as f32) * COLLECTION_ROW_HEIGHT_DIP;
        } else if let CollectionHeightMode::Fixed(dip) = self.height_mode {
            self.viewport_height = (dip as f32).max(COLLECTION_ROW_HEIGHT_DIP);
        } else if let Some(laid_h) = scene
            .node(self.scroll_node_id())
            .map(|n| n.abs_rect.height() as f32)
            .filter(|&h| h >= COLLECTION_ROW_HEIGHT_DIP)
        {
            self.viewport_height = laid_h;
        }

        // Reconcile visible selection: explicit `spec-selected` / `selected` wins,
        // and any selection not currently visible & enabled (removed, disabled, or
        // hidden under a collapsed branch) reports `""` without mutating the app's
        // controlled selection.
        let mut next_selected = wire_selected_opt
            .map(str::to_owned)
            .unwrap_or_else(|| self.selected_key.clone());
        if !next_selected.is_empty()
            && !next_visible
                .iter()
                .any(|r| r.key == next_selected && r.enabled)
        {
            next_selected.clear();
        }

        // Reconcile focus:
        // 1. If still visible & enabled, keep it.
        // 2. If still live in forest but hidden under a collapsed ancestor, move to collapsed ancestor.
        // 3. If removed, fallback to enabled item at `old_focus_rank` (after, else before, else None).
        let next_focus = match self.focused_key.as_deref() {
            Some(fkey) => {
                if next_visible.iter().any(|r| r.key == fkey && r.enabled) {
                    Some(fkey.to_owned())
                } else if next_parent_map.contains_key(fkey) {
                    Self::nearest_visible_enabled_ancestor(&next_parent_map, &next_visible, fkey)
                } else {
                    let rank = old_focus_rank.unwrap_or(0);
                    next_visible
                        .iter()
                        .skip(rank)
                        .find(|r| r.enabled)
                        .or_else(|| next_visible.iter().take(rank).rev().find(|r| r.enabled))
                        .map(|r| r.key.clone())
                }
            }
            None => (!next_selected.is_empty()).then(|| next_selected.clone()),
        };

        self.entries = entries;
        self.visible_rows = next_visible;
        self.parent_map = next_parent_map;
        self.selected_key = next_selected;
        self.focused_key = next_focus;
        if self
            .hovered_row
            .is_some_and(|i| i >= self.visible_rows.len())
        {
            self.hovered_row = None;
        }

        self.reconcile_row_slots();
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Ok(())
    }

    /// Re-apply host `SceneTokens` onto this `TreeViewWidget` when no explicit
    /// wire theme overrides are active.
    pub(crate) fn apply_host_tokens(
        &mut self,
        tokens: &SceneTokens,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if !self.uses_host_tokens {
            return false;
        }
        let next = tokens.tree_view_palette();
        if self.palette == next {
            return false;
        }
        self.palette = next;
        self.rebuild_scene(scene, targets);
        true
    }

    /// Update scroll offset / viewport height and re-materialize visible rows.
    pub(crate) fn set_viewport(
        &mut self,
        scroll_y: f32,
        viewport_height: f32,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        self.scroll_y = scroll_y;
        if viewport_height.is_finite() && viewport_height > 0.0 {
            self.viewport_height = viewport_height;
        }
        self.rebuild_scene(scene, targets);
    }

    /// Re-project scrollbar and visible rows when post-layout viewport height changes.
    pub(crate) fn sync_laid_out_viewport(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if self.height_mode == CollectionHeightMode::AutoRows {
            return false;
        }
        let Some(laid_h) = scene
            .node(self.scroll_node_id())
            .map(|n| n.abs_rect.height() as f32)
            .filter(|&h| h > 1.0)
        else {
            return false;
        };
        if (laid_h - self.viewport_height).abs() <= 1.0 {
            return false;
        }
        self.viewport_height = laid_h;
        self.rebuild_scene(scene, targets);
        true
    }

    /// Update hovered visible row and refresh row visuals when changed.
    pub(crate) fn set_hovered_row(
        &mut self,
        visible_index: Option<usize>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        if self.hovered_row != visible_index {
            self.hovered_row = visible_index;
            self.rebuild_scene(scene, targets);
        }
    }

    /// Remove all synthetic nodes owned by this widget from `scene` and `targets`.
    pub(crate) fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        for id in self.synth_nodes.drain(..) {
            targets.remove(&id);
            scene.remove_node(id);
        }
    }

    /// Clear the tree selection and emit `"select"` with `""` when changed.
    pub(crate) fn clear_selection(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.disabled || self.selected_key.is_empty() {
            return None;
        }
        self.selected_key.clear();
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: String::new(),
        })
    }

    /// Handle clicking a tree row: selects & focuses it and emits `"select"`.
    pub(crate) fn handle_row_click(
        &mut self,
        visible_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.disabled {
            return None;
        }
        let row = self.visible_rows.get(visible_index)?;
        if !row.enabled {
            return None;
        }
        let key = row.key.clone();
        self.selected_key = key.clone();
        self.focused_key = Some(key.clone());
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: key,
        })
    }

    /// Scroll the virtualized viewport so visible tree row `row_index` is materialized in `scene`.
    #[allow(dead_code)]
    pub(crate) fn realize_row(
        &mut self,
        row_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if row_index >= self.visible_rows.len() {
            return false;
        }
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            row_index,
            self.visible_rows.len(),
            COLLECTION_ROW_HEIGHT_DIP,
            self.scroll_y,
            self.viewport_height,
        );
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        self.last_window.visible_range().contains(&row_index)
    }

    /// Handle clicking the expand/collapse chevron on a visible branch row.
    /// Emits `"toggle"` (`"1<key>"` or `"0<key>"`), and if collapsing would hide
    /// the focused/selected descendant, moves focus/selection cleanly to the
    /// collapsed branch (`invCollapseHidesFocusSafely`).
    pub(crate) fn handle_chevron_click(
        &mut self,
        visible_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled {
            return Vec::new();
        }
        let Some(row) = self.visible_rows.get(visible_index) else {
            return Vec::new();
        };
        if !row.has_children {
            return Vec::new();
        }
        let key = row.key.clone();
        let next_expanded = !row.is_expanded;
        self.apply_toggle_intent(&key, next_expanded, scene, targets)
    }

    /// Expand or collapse a visible tree branch for a spec step, emitting ONLY
    /// `"toggle"` so collapsing a branch preserves the app's controlled selection.
    pub(crate) fn handle_spec_expand(
        &mut self,
        visible_index: usize,
        expand: bool,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Result<Option<SceneWireEvent>> {
        if self.disabled {
            return Err("control is disabled".into());
        }
        let Some(row) = self.visible_rows.get(visible_index) else {
            return Err("tree item is not visible".into());
        };
        if !row.has_children {
            return Err(format!("no tree branch has key {:?}", row.key));
        }
        if row.is_expanded == expand {
            return Ok(None);
        }
        let key = row.key.clone();
        if !expand {
            if self
                .focused_key
                .as_deref()
                .is_some_and(|f| self.is_ancestor(&key, f))
            {
                self.focused_key = Some(key.clone());
            }
            if !self.selected_key.is_empty() && self.is_ancestor(&key, &self.selected_key) {
                self.selected_key.clear();
            }
        }
        if let Some(entry) = self.entries.iter_mut().find(|e| e.key == key) {
            entry.expanded = expand;
            if let Ok(next_visible) = flatten_visible_tree(&self.entries) {
                self.visible_rows = next_visible;
                self.reconcile_row_slots();
                self.rebuild_virtual_snapshot();
                self.rebuild_scene(scene, targets);
                scene.set_scroll_offset(
                    self.scroll_node_id(),
                    0.0,
                    f64::from(self.last_window.clamped_scroll_y),
                );
            }
        }
        Ok(Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "toggle",
            payload: format!("{}{key}", u8::from(expand)),
        }))
    }

    /// Handle UIA `Expand` or `Collapse` action on a visible tree row.
    pub(crate) fn handle_a11y_expand_collapse(
        &mut self,
        visible_index: usize,
        expand: bool,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled {
            return Vec::new();
        }
        let Some(row) = self.visible_rows.get(visible_index) else {
            return Vec::new();
        };
        if !row.has_children || row.is_expanded == expand {
            return Vec::new();
        }
        let key = row.key.clone();
        self.apply_toggle_intent(&key, expand, scene, targets)
    }

    /// Handle keyboard navigation enforcing `models/scene_collections.qnt` and
    /// `platform/FluentCollections.roc::step_tree_key`.
    pub(crate) fn handle_key_down(
        &mut self,
        key: &SceneKey,
        mods: Modifiers,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled || self.visible_rows.is_empty() || mods.alt || mods.meta || mods.shift {
            return Vec::new();
        }
        let cur_idx = self
            .focused_key
            .as_deref()
            .and_then(|k| self.visible_index_of(k))
            .or_else(|| self.visible_index_of(&self.selected_key));

        match key {
            SceneKey::ArrowDown => {
                let start = cur_idx.map_or(0, |i| i + 1);
                let target =
                    (start..self.visible_rows.len()).find(|&i| self.visible_rows[i].enabled);
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            SceneKey::ArrowUp => {
                let end = cur_idx.unwrap_or(self.visible_rows.len());
                let target = (0..end).rev().find(|&i| self.visible_rows[i].enabled);
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            SceneKey::Home => {
                let target = (0..self.visible_rows.len()).find(|&i| self.visible_rows[i].enabled);
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            SceneKey::End => {
                let target = (0..self.visible_rows.len())
                    .rev()
                    .find(|&i| self.visible_rows[i].enabled);
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            SceneKey::PageDown => {
                let page = (self.visible_rows_pref as usize).max(1);
                let hint = cur_idx
                    .unwrap_or(0)
                    .saturating_add(page)
                    .min(self.visible_rows.len() - 1);
                let target = (0..=hint)
                    .rev()
                    .find(|&i| self.visible_rows[i].enabled)
                    .or_else(|| {
                        (hint..self.visible_rows.len()).find(|&i| self.visible_rows[i].enabled)
                    });
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            SceneKey::PageUp => {
                let page = (self.visible_rows_pref as usize).max(1);
                let hint = cur_idx
                    .unwrap_or(self.visible_rows.len() - 1)
                    .saturating_sub(page);
                let target = (hint..self.visible_rows.len())
                    .find(|&i| self.visible_rows[i].enabled)
                    .or_else(|| (0..=hint).rev().find(|&i| self.visible_rows[i].enabled));
                self.focus_and_select_index(target, mods.ctrl, scene, targets)
            }
            _ if mods.ctrl => Vec::new(),
            SceneKey::ArrowRight => {
                let Some(idx) = cur_idx else {
                    return Vec::new();
                };
                let row = &self.visible_rows[idx];
                if !row.has_children {
                    return Vec::new();
                }
                if !row.is_expanded {
                    // Collapsed branch -> expand, focus stays.
                    let key = row.key.clone();
                    return self.apply_toggle_intent(&key, true, scene, targets);
                }
                // Expanded branch -> descend to first enabled direct child.
                let parent_key = row.key.clone();
                let child_idx = (idx + 1..self.visible_rows.len()).find(|&i| {
                    let candidate = &self.visible_rows[i];
                    candidate.enabled && candidate.parent.as_deref() == Some(parent_key.as_str())
                });
                self.focus_and_select_index(child_idx, false, scene, targets)
            }
            SceneKey::ArrowLeft => {
                let Some(idx) = cur_idx else {
                    return Vec::new();
                };
                let row = &self.visible_rows[idx];
                if row.has_children && row.is_expanded {
                    // Expanded branch -> collapse, focus stays.
                    let key = row.key.clone();
                    return self.apply_toggle_intent(&key, false, scene, targets);
                }
                // Collapsed branch or leaf -> ascend to enabled parent.
                let Some(parent_key) = row.parent.clone() else {
                    return Vec::new();
                };
                let parent_idx = self
                    .visible_index_of(&parent_key)
                    .filter(|&i| self.visible_rows[i].enabled);
                self.focus_and_select_index(parent_idx, false, scene, targets)
            }
            SceneKey::Enter | SceneKey::Space => {
                let Some(idx) = cur_idx else {
                    return Vec::new();
                };
                if self.visible_rows[idx].enabled {
                    let key = self.visible_rows[idx].key.clone();
                    self.selected_key = key.clone();
                    self.focused_key = Some(key.clone());
                    self.rebuild_virtual_snapshot();
                    self.rebuild_scene(scene, targets);
                    return vec![SceneWireEvent {
                        node: self.owner_wire_key,
                        event: "select",
                        payload: key,
                    }];
                }
                Vec::new()
            }
            _ => Vec::new(),
        }
    }

    fn apply_toggle_intent(
        &mut self,
        key: &str,
        expand: bool,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        let mut events = Vec::new();
        let mut refocused_selection = false;
        if !expand {
            // `collapseRefocus`: if focus or selection sits on a descendant of
            // `key`, move it cleanly onto `key` so focus is never left hidden.
            if self
                .focused_key
                .as_deref()
                .is_some_and(|f| self.is_ancestor(key, f))
            {
                self.focused_key = Some(key.to_owned());
            }
            if !self.selected_key.is_empty() && self.is_ancestor(key, &self.selected_key) {
                self.selected_key = key.to_owned();
                refocused_selection = true;
            }
        }

        // Optimistically update local expansion state and re-flatten so local
        // invariants hold even before the next wire sync arrives.
        if let Some(entry) = self.entries.iter_mut().find(|e| e.key == key) {
            entry.expanded = expand;
            if let Ok(next_visible) = flatten_visible_tree(&self.entries) {
                self.visible_rows = next_visible;
                self.reconcile_row_slots();
                self.rebuild_virtual_snapshot();
                self.rebuild_scene(scene, targets);
                scene.set_scroll_offset(
                    self.scroll_node_id(),
                    0.0,
                    f64::from(self.last_window.clamped_scroll_y),
                );
            }
        }

        events.push(SceneWireEvent {
            node: self.owner_wire_key,
            event: "toggle",
            payload: format!("{}{key}", u8::from(expand)),
        });
        if refocused_selection {
            events.push(SceneWireEvent {
                node: self.owner_wire_key,
                event: "select",
                payload: key.to_owned(),
            });
        }
        events
    }

    fn focus_and_select_index(
        &mut self,
        target: Option<usize>,
        ctrl_focus_only: bool,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        let Some(idx) = target else {
            return Vec::new();
        };
        let key = self.visible_rows[idx].key.clone();
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            idx,
            self.visible_rows.len(),
            COLLECTION_ROW_HEIGHT_DIP,
            self.scroll_y,
            self.viewport_height,
        );
        self.focused_key = Some(key.clone());
        let mut events = Vec::new();
        if !ctrl_focus_only {
            self.selected_key = key.clone();
            self.rebuild_virtual_snapshot();
            events.push(SceneWireEvent {
                node: self.owner_wire_key,
                event: "select",
                payload: key,
            });
        }
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        events
    }

    fn rebuild_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        let owner = self.owner;
        let window = ViewportWindow::compute(
            self.visible_rows.len(),
            COLLECTION_ROW_HEIGHT_DIP,
            self.scroll_y,
            self.viewport_height,
            self.overscan,
        );
        self.scroll_y = window.clamped_scroll_y;
        self.last_window = window;

        let has_label = !self.visible_label.is_empty();
        let root_h = match self.height_mode {
            CollectionHeightMode::Fill => "auto".to_owned(),
            CollectionHeightMode::Fixed(dip) => format!("{dip}"),
            CollectionHeightMode::AutoRows => "auto".to_owned(),
        };
        let is_fill_h = self.height_mode == CollectionHeightMode::Fill;

        let mut next_synth = Vec::with_capacity(6 + window.materialized_count() * 6);
        let container_id = if has_label {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "4");
            scene.set_attr(owner, "fill", "");
            scene.set_attr(owner, "border-width", "0");
            scene.set_attr(owner, "radius", "0");
            scene.set_attr(owner, "clip", "false");
            scene.set_attr(owner, "a11y-role", "generic");

            let frame_id = collection_synth_id(self.owner_wire_key, SLOT_FRAME);
            ensure_node(scene, frame_id, NodeKind::Box);
            scene.set_attr(frame_id, "layout-dir", "column");
            scene.set_attr(frame_id, "layout-w", "100%");
            scene.set_attr(frame_id, "layout-min-w", "0");
            match self.height_mode {
                CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                    scene.set_attr(frame_id, "layout-grow", "1");
                    scene.set_attr(frame_id, "layout-h", "auto");
                    scene.set_attr(frame_id, "layout-min-h", "0");
                }
                CollectionHeightMode::AutoRows => {
                    scene.set_attr(frame_id, "layout-grow", "0");
                    scene.set_attr(frame_id, "layout-h", "auto");
                }
            }
            next_synth.push(frame_id);
            frame_id
        } else {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "0");
            owner
        };

        let dark = is_dark_palette(&self.palette.text, &self.palette.bg);
        let hc = self.palette.high_contrast;
        let container_bg = effective_card_bg(&self.palette.bg, dark, hc, "#FAF9FCFF");
        let container_border = effective_card_border(&self.palette.border, dark, hc);
        scene.set_attr(container_id, "fill", &container_bg);
        scene.set_attr(container_id, "border-color", &container_border);
        scene.set_attr(container_id, "border-width", "1");
        scene.set_attr(container_id, "radius", "4");
        scene.set_attr(container_id, "clip", "true");
        scene.set_attr(container_id, "a11y-role", "tree");
        scene.set_attr(container_id, "a11y-name", &self.a11y_name);
        scene.set_attr(
            container_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );

        let scroll_id = self.scroll_node_id();
        ensure_node(scene, scroll_id, NodeKind::Scroll);
        scene.set_attr(scroll_id, "scroll-axis", "y");
        scene.set_attr(scroll_id, "scrollbar-mode", "hidden");
        scene.set_attr(scroll_id, "layout-dir", "column");
        scene.set_attr(scroll_id, "layout-w", "100%");
        scene.set_attr(scroll_id, "layout-min-w", "0");
        match self.height_mode {
            CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                scene.set_attr(scroll_id, "layout-grow", "1");
                scene.set_attr(scroll_id, "layout-h", "auto");
                scene.set_attr(scroll_id, "layout-min-h", "0");
            }
            CollectionHeightMode::AutoRows => {
                scene.set_attr(scroll_id, "layout-grow", "0");
                scene.set_attr(scroll_id, "layout-h", &format!("{}", self.viewport_height));
            }
        }
        scene.set_attr(scroll_id, "clip", "true");
        scene.set_attr(
            scroll_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(scroll_id, "a11y-role", "generic");
        scene.set_attr(scroll_id, "a11y-actions", "focus");

        next_synth.push(scroll_id);
        targets.insert(scroll_id, CollectionTarget::TreeScroll { owner });

        let mut scroll_children = Vec::with_capacity(window.materialized_count() + 2);

        if window.top_spacer_dip > 0.0 {
            let top_id = collection_synth_id(self.owner_wire_key, SLOT_TOP_SPACER);
            ensure_node(scene, top_id, NodeKind::Box);
            scene.set_attr(top_id, "layout-w", "100%");
            scene.set_attr(top_id, "layout-h", &format!("{}", window.top_spacer_dip));
            scene.set_attr(top_id, "layout-shrink", "0");
            scene.set_attr(top_id, "a11y-role", "generic");
            scroll_children.push(top_id);
            next_synth.push(top_id);
        }

        let has_vscroll =
            window.total_height_dip > self.viewport_height + 0.5 && self.viewport_height > 0.0;
        let right_pad = if has_vscroll { 14 } else { 6 };
        let pill_top = ((COLLECTION_ROW_HEIGHT_DIP - 16.0) * 0.5).max(0.0);
        let pill_inset = format!("{pill_top:.1},,,4");

        for vis_idx in window.visible_range() {
            let row = &self.visible_rows[vis_idx];
            let slot = self
                .row_key_slots
                .get(&row.key)
                .copied()
                .unwrap_or(vis_idx as u32);
            let base = SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE;
            let row_id = collection_synth_id(self.owner_wire_key, base);
            let pill_id = collection_synth_id(self.owner_wire_key, base + 1);
            let chev_box_id = collection_synth_id(self.owner_wire_key, base + 2);
            let chev_text_id = collection_synth_id(self.owner_wire_key, base + 3);
            let label_id = collection_synth_id(self.owner_wire_key, base + 4);
            let icon_id = collection_synth_id(self.owner_wire_key, base + 5);

            let row_disabled = self.disabled || !row.enabled;
            let selected = !self.selected_key.is_empty() && row.key == self.selected_key;
            let hovered = self.hovered_row == Some(vis_idx) && !row_disabled;
            let left_pad = 10.0 + (row.depth as f32) * TREE_INDENT_DIP;

            ensure_node(scene, row_id, NodeKind::Box);
            scene.set_attr(row_id, "layout-dir", "row");
            scene.set_attr(row_id, "layout-align", "center");
            scene.set_attr(row_id, "layout-w", "100%");
            scene.set_attr(row_id, "layout-h", &format!("{COLLECTION_ROW_HEIGHT_DIP}"));
            scene.set_attr(row_id, "layout-shrink", "0");
            scene.set_attr(row_id, "layout-min-w", "0");
            scene.set_attr(row_id, "clip", "true");
            scene.set_attr(row_id, "layout-pad", &format!("0,{right_pad},0,{left_pad}"));
            scene.set_attr(row_id, "layout-gap", "4");
            scene.set_attr(row_id, "radius", "4");
            scene.set_attr(
                row_id,
                "cursor",
                if row_disabled { "default" } else { "pointer" },
            );

            let fill = if row_disabled {
                self.palette.item_disabled.clone()
            } else if selected && hovered {
                effective_selected_fill(&self.palette.item_selected_hover, dark, hc)
            } else if selected {
                effective_selected_fill(&self.palette.item_selected, dark, hc)
            } else if hovered {
                self.palette.item_hover.clone()
            } else {
                String::new()
            };
            scene.set_attr(row_id, "fill", &fill);
            if hc {
                let border = if row_disabled && selected {
                    &self.palette.selected_disabled_border
                } else if row_disabled {
                    &self.palette.disabled_border
                } else if selected && hovered {
                    &self.palette.selected_hover_border
                } else if selected {
                    &self.palette.selected_border
                } else if hovered {
                    &self.palette.hover_border
                } else {
                    &self.palette.border
                };
                scene.set_attr(row_id, "border-color", border);
                scene.set_attr(row_id, "border-width", "1");
            } else {
                scene.set_attr(row_id, "border-width", "0");
            }

            scene.set_attr(row_id, "a11y-role", "tree-item");
            scene.set_attr(
                row_id,
                "a11y-name",
                if row.label.is_empty() {
                    &row.key
                } else {
                    &row.label
                },
            );
            scene.set_attr(row_id, "a11y-level", &(row.depth + 1).to_string());
            scene.set_attr(row_id, "a11y-row-index", &vis_idx.to_string());
            scene.set_attr(
                row_id,
                "a11y-stable-key",
                &crate::scene::uia_ext::virtual_row_stable_key(container_id, slot),
            );
            scene.set_attr(
                row_id,
                "a11y-selected",
                if selected { "true" } else { "false" },
            );
            scene.set_attr(
                row_id,
                "a11y-disabled",
                if row_disabled { "true" } else { "false" },
            );
            // Only branches expose `a11y-expanded` (`ExpandCollapsePattern`); leaves
            // clear it so AccessKit/UIA reports leaf state.
            if row.has_children {
                scene.set_attr(
                    row_id,
                    "a11y-expanded",
                    if row.is_expanded { "true" } else { "false" },
                );
            } else {
                scene.set_attr(row_id, "a11y-expanded", "");
            }
            scene.set_attr(
                row_id,
                "a11y-actions",
                if row_disabled { "" } else { "click" },
            );

            // 3px accent pill anchored at the left edge of the selected row.
            ensure_node(scene, pill_id, NodeKind::Box);
            scene.set_attr(pill_id, "layout-pos", "absolute");
            scene.set_attr(pill_id, "layout-inset", &pill_inset);
            scene.set_attr(pill_id, "layout-w", "3");
            scene.set_attr(pill_id, "layout-h", "16");
            scene.set_attr(pill_id, "radius", "1.5");
            scene.set_attr(pill_id, "pick", "none");
            scene.set_attr(pill_id, "a11y-hidden", "true");
            scene.set_attr(
                pill_id,
                "fill",
                if selected && row_disabled {
                    self.palette.pill_disabled.as_str()
                } else if selected {
                    self.palette.pill.as_str()
                } else {
                    ""
                },
            );
            scene.set_attr(pill_id, "a11y-role", "generic");

            // 12 DIP chevron box (`U+E76C` collapsed / `U+E70D` expanded).
            ensure_node(scene, chev_box_id, NodeKind::Box);
            scene.set_attr(chev_box_id, "layout-w", &format!("{TREE_CHEVRON_SIZE_DIP}"));
            scene.set_attr(chev_box_id, "layout-h", &format!("{TREE_CHEVRON_SIZE_DIP}"));
            scene.set_attr(chev_box_id, "layout-align", "center");
            scene.set_attr(chev_box_id, "layout-justify", "center");
            scene.set_attr(chev_box_id, "layout-shrink", "0");
            scene.set_attr(
                chev_box_id,
                "cursor",
                if !self.disabled && row.has_children {
                    "pointer"
                } else {
                    "default"
                },
            );
            scene.set_attr(chev_box_id, "a11y-role", "generic");

            ensure_node(scene, chev_text_id, NodeKind::Text);
            scene.set_attr(chev_text_id, "font-family", "Segoe Fluent Icons");
            scene.set_attr(chev_text_id, "font-size", "12");
            scene.set_attr(
                chev_text_id,
                "color",
                if row_disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.chevron
                },
            );
            scene.set_attr(chev_text_id, "text-align", "center");
            scene.set_attr(chev_text_id, "text-wrap", "nowrap");
            scene.set_text(chev_text_id, row.chevron_glyph());
            scene.set_children(chev_box_id, &[chev_text_id]);

            let text_color = if row_disabled {
                &self.palette.disabled_text
            } else if selected && hovered {
                &self.palette.selected_hover_text
            } else if selected {
                &self.palette.selected_text
            } else if hovered {
                &self.palette.hover_text
            } else {
                &self.palette.text
            };

            // Item label text (clips & ellipsizes long filenames cleanly).
            ensure_node(scene, label_id, NodeKind::Text);
            scene.set_attr(label_id, "layout-grow", "1");
            scene.set_attr(label_id, "layout-shrink", "1");
            scene.set_attr(label_id, "layout-min-w", "0");
            scene.set_attr(label_id, "clip", "true");
            scene.set_attr(label_id, "font-family", &self.palette.font_family);
            scene.set_attr(label_id, "font-size", "14");
            scene.set_attr(label_id, "color", text_color);
            scene.set_attr(label_id, "text-wrap", "ellipsis");
            scene.set_text(label_id, &row.label);

            if let Some(ch) = row.icon_glyph {
                ensure_node(scene, icon_id, NodeKind::Text);
                scene.set_attr(icon_id, "layout-w", "18");
                scene.set_attr(icon_id, "layout-h", "18");
                scene.set_attr(icon_id, "layout-pad", "2,0,0,2");
                scene.set_attr(icon_id, "layout-shrink", "0");
                scene.set_attr(icon_id, "font-family", "Segoe Fluent Icons");
                scene.set_attr(icon_id, "font-size", "14");
                let icon_color = tree_icon_color(
                    ch,
                    row_disabled,
                    dark,
                    hc,
                    text_color,
                    &self.palette.disabled_text,
                );
                scene.set_attr(icon_id, "color", &icon_color);
                scene.set_attr(icon_id, "text-align", "center");
                scene.set_attr(icon_id, "text-wrap", "nowrap");
                scene.set_attr(icon_id, "a11y-hidden", "true");
                scene.set_attr(icon_id, "a11y-role", "generic");
                let mut glyph_buf = [0u8; 4];
                scene.set_text(icon_id, ch.encode_utf8(&mut glyph_buf));

                scene.set_children(row_id, &[chev_box_id, icon_id, label_id, pill_id]);
                next_synth.extend([
                    row_id,
                    pill_id,
                    chev_box_id,
                    chev_text_id,
                    icon_id,
                    label_id,
                ]);
            } else {
                scene.set_children(row_id, &[chev_box_id, label_id, pill_id]);
                next_synth.extend([row_id, pill_id, chev_box_id, chev_text_id, label_id]);
            }

            scroll_children.push(row_id);
            targets.insert(
                row_id,
                CollectionTarget::TreeRow {
                    owner,
                    visible_index: vis_idx,
                },
            );
            if row.has_children {
                targets.insert(
                    chev_box_id,
                    CollectionTarget::TreeChevron {
                        owner,
                        visible_index: vis_idx,
                    },
                );
            }
        }

        if window.bottom_spacer_dip > 0.0 {
            let bot_id = collection_synth_id(self.owner_wire_key, SLOT_BOTTOM_SPACER);
            ensure_node(scene, bot_id, NodeKind::Box);
            scene.set_attr(bot_id, "layout-w", "100%");
            scene.set_attr(bot_id, "layout-h", &format!("{}", window.bottom_spacer_dip));
            scene.set_attr(bot_id, "layout-shrink", "0");
            scene.set_attr(bot_id, "a11y-role", "generic");
            scroll_children.push(bot_id);
            next_synth.push(bot_id);
        }

        scene.set_children(scroll_id, &scroll_children);
        let mut container_children = Vec::with_capacity(2);
        container_children.push(scroll_id);
        if has_vscroll {
            let thumb_color = scrollbar_thumb_color(dark, hc, &self.palette.text);
            let vthumb_id = project_vertical_scrollbar(
                scene,
                self.owner_wire_key,
                0.0,
                self.viewport_height,
                window.total_height_dip,
                window.clamped_scroll_y,
                &thumb_color,
            );
            container_children.push(vthumb_id);
            next_synth.push(vthumb_id);
        }
        scene.set_children(container_id, &container_children);
        if has_label {
            let label_id = collection_synth_id(self.owner_wire_key, SLOT_LABEL);
            ensure_collection_label(
                scene,
                label_id,
                &self.visible_label,
                &self.palette.font_family,
                if self.disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.text
                },
            );
            next_synth.push(label_id);
            scene.set_children(owner, &[label_id, container_id]);
        }
        reconcile_synth_nodes(scene, targets, &mut self.synth_nodes, next_synth);
    }
}

// =============================================================================
// 4. DataGridWidget (`spec-kind="data-grid"`)
// =============================================================================

/// Resolved Fluent 2 `dg-*` tokens for `DataGridWidget`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct DataGridPalette {
    pub(crate) bg: String,
    pub(crate) border: String,
    pub(crate) header_bg: String,
    pub(crate) header_text: String,
    pub(crate) header_hover: String,
    pub(crate) header_hover_text: String,
    pub(crate) header_pressed: String,
    pub(crate) gridline: String,
    pub(crate) row_bg: String,
    pub(crate) row_alt_bg: String,
    pub(crate) row_hover: String,
    pub(crate) cell_selected_bg: String,
    pub(crate) cell_selected_text: String,
    pub(crate) cell_focus_border: String,
    pub(crate) editor_bg: String,
    pub(crate) editor_border: String,
    pub(crate) editor_accent: String,
    pub(crate) invalid_border: String,
    pub(crate) invalid_bg: String,
    pub(crate) invalid_text: String,
    pub(crate) text: String,
    pub(crate) disabled_text: String,
    pub(crate) high_contrast: bool,
    pub(crate) font_family: String,
}

impl DataGridPalette {
    /// Resolve `dg-*` tokens from `spec-kind="grid-theme"` child if present,
    /// falling back to `owner_node` and Fluent 2 light defaults (`FluentDataGrid.roc`).
    #[cfg_attr(not(test), allow(dead_code))]
    #[must_use]
    pub(crate) fn from_wire(owner_node: &WireNode, theme_node: Option<&WireNode>) -> Self {
        Self::from_wire_with_tokens(owner_node, theme_node, &SceneTokens::default_light()).0
    }

    /// Resolve `dg-*` tokens from `theme_node` and `owner_node`, falling back to
    /// `tokens.data_grid_palette()`. Returns `(palette, has_explicit_theme)`.
    #[must_use]
    pub(crate) fn from_wire_with_tokens(
        owner_node: &WireNode,
        theme_node: Option<&WireNode>,
        tokens: &SceneTokens,
    ) -> (Self, bool) {
        let defaults = tokens.data_grid_palette();
        let mut explicit = theme_node.is_some();
        let mut pick = |name: &str, default: &str| {
            let (val, was_explicit) =
                pick_theme_attr_with_tokens(owner_node, theme_node, name, default, tokens);
            if was_explicit {
                explicit = true;
            }
            val
        };
        let hc_default = if defaults.high_contrast {
            "true"
        } else {
            "false"
        };
        let palette = Self {
            bg: pick("dg-bg", &defaults.bg),
            border: pick("dg-border", &defaults.border),
            header_bg: pick("dg-header-bg", &defaults.header_bg),
            header_text: pick("dg-header-text", &defaults.header_text),
            header_hover: pick("dg-header-hover", &defaults.header_hover),
            header_hover_text: pick("dg-header-hover-text", &defaults.header_hover_text),
            header_pressed: pick("dg-header-pressed", &defaults.header_pressed),
            gridline: pick("dg-gridline", &defaults.gridline),
            row_bg: pick("dg-row-bg", &defaults.row_bg),
            row_alt_bg: pick("dg-row-alt-bg", &defaults.row_alt_bg),
            row_hover: pick("dg-row-hover", &defaults.row_hover),
            cell_selected_bg: pick("dg-cell-selected-bg", &defaults.cell_selected_bg),
            cell_selected_text: pick("dg-cell-selected-text", &defaults.cell_selected_text),
            cell_focus_border: pick("dg-cell-focus-border", &defaults.cell_focus_border),
            editor_bg: pick("dg-editor-bg", &defaults.editor_bg),
            editor_border: pick("dg-editor-border", &defaults.editor_border),
            editor_accent: pick("dg-editor-accent", &defaults.editor_accent),
            invalid_border: pick("dg-invalid-border", &defaults.invalid_border),
            invalid_bg: pick("dg-invalid-bg", &defaults.invalid_bg),
            invalid_text: pick("dg-invalid-text", &defaults.invalid_text),
            text: pick("dg-text", &defaults.text),
            disabled_text: pick("dg-disabled-text", &defaults.disabled_text),
            high_contrast: pick("dg-hc", hc_default) == "true",
            font_family: pick("dg-font-family", &defaults.font_family),
        };
        (palette, explicit)
    }
}

/// Declared `DataGrid` column (`dg-columns` wire attribute).
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct GridColumn {
    pub(crate) key: String,
    pub(crate) heading: String,
    pub(crate) width: ColumnWidth,
    pub(crate) align: ColumnAlign,
    pub(crate) sortable: bool,
    pub(crate) tabular: bool,
}

/// One mounted cell's committed value, editability, validation feedback, tone,
/// presentation, and wire key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct GridCell {
    pub(crate) value: String,
    pub(crate) editable: bool,
    pub(crate) feedback: String,
    pub(crate) tone: CellTone,
    pub(crate) presentation: CellPresentation,
    pub(crate) wire_key: WireKey,
    pub(crate) listens_grid_commit: bool,
}

/// One mounted row in visual order with a stable row key and optional `TreeGrid` hierarchy metadata.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct GridRow {
    pub(crate) key: String,
    pub(crate) cells: Vec<GridCell>,
    pub(crate) depth: usize,
    pub(crate) has_children: bool,
    pub(crate) expanded: bool,
}

/// Stable cell identity (`(row_key, col)` from `models/data_grid.qnt`).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) struct GridCoord {
    pub(crate) row_key: String,
    pub(crate) col: usize,
}

impl GridCoord {
    #[must_use]
    pub(crate) fn new(row_key: impl Into<String>, col: usize) -> Self {
        Self {
            row_key: row_key.into(),
            col,
        }
    }
}

/// Active cell and rectangular Shift+Arrow selection anchor.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) enum GridSelection {
    #[default]
    NoCell,
    Range {
        anchor: GridCoord,
        active: GridCoord,
    },
}

impl GridSelection {
    /// Encode as `FluentDataGrid.encode_selection` wire payload
    /// (`""` or `anchor_row\0anchor_col\0active_row\0active_col`).
    #[must_use]
    pub(crate) fn encode(&self) -> String {
        match self {
            Self::NoCell => String::new(),
            Self::Range { anchor, active } => {
                format!(
                    "{}\0{}\0{}\0{}",
                    anchor.row_key, anchor.col, active.row_key, active.col
                )
            }
        }
    }
}

/// Normalized visual rectangle `(top, left, bottom, right)` (`rectOf` in `models/data_grid.qnt`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct GridRect {
    pub(crate) top: usize,
    pub(crate) left: usize,
    pub(crate) bottom: usize,
    pub(crate) right: usize,
}

impl GridRect {
    #[must_use]
    pub(crate) const fn contains(self, row: usize, col: usize) -> bool {
        row >= self.top && row <= self.bottom && col >= self.left && col <= self.right
    }

    #[must_use]
    pub(crate) const fn height(self) -> usize {
        self.bottom - self.top + 1
    }

    #[must_use]
    pub(crate) const fn width(self) -> usize {
        self.right - self.left + 1
    }
}

/// In-place `prim-text-edit` cell editor lifecycle (`EditorState` in `models/data_grid.qnt`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) enum GridEditorState {
    #[default]
    Closed,
    Open {
        coord: GridCoord,
        editor_row: usize,
        draft: String,
        original: String,
    },
}

/// One cell write planned by a validated rectangular paste.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CellWrite {
    pub(crate) coord: GridCoord,
    pub(crate) value: String,
}

/// Validated atomic rectangular paste plan (`PastePlan` in `FluentDataGrid.roc`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct PastePlan {
    pub(crate) top: usize,
    pub(crate) left: usize,
    pub(crate) height: usize,
    pub(crate) width: usize,
    pub(crate) writes: Vec<CellWrite>,
}

/// Atomic rectangular paste rejection reason (`PasteError` in `FluentDataGrid.roc`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum GridPasteError {
    EmptyClipboard,
    NotRectangular,
    GridDisabled,
    EditorOpen,
    NoActiveCell,
    SelectionMismatch,
    OutOfBounds,
    ReadOnlyTarget,
}

/// Reason an in-place edit could not begin (`EditError` in `FluentDataGrid.roc`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum GridEditError {
    GridDisabled,
    EditorOpen,
    NoActiveCell,
    OutOfBounds,
    ReadOnlyTarget,
}

/// Reason an open editor could not commit (`CommitError` in `FluentDataGrid.roc`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum GridCommitError {
    NoEditor,
    GridDisabled,
    OutOfBounds,
    ReadOnlyTarget,
    StaleOriginal,
}

/// Parse `dg-columns` (`\u{001E}` records of `\u{001F}`-separated `key,width,align,sortable`).
pub(crate) fn parse_dg_columns(raw: &str) -> Result<Vec<GridColumn>> {
    if raw.is_empty() {
        return Ok(Vec::new());
    }
    let mut columns = Vec::new();
    let mut seen = HashSet::new();
    for record in raw.split('\u{001E}') {
        if record.is_empty() {
            continue;
        }
        let parts: Vec<&str> = record.split('\u{001F}').collect();
        if parts.len() < 4 {
            return Err(format!("malformed dg-columns record {record:?}"));
        }
        let key = parts[0].to_owned();
        if key.is_empty() {
            return Err("grid column key must not be empty".into());
        }
        if !seen.insert(key.clone()) {
            return Err(format!("duplicate grid column key {key:?}"));
        }
        let width = ColumnWidth::parse(parts[1]);
        let align = ColumnAlign::parse(parts[2]);
        let sortable = parts[3].trim() == "sortable";
        let heading = parts
            .get(4)
            .filter(|h| !h.is_empty())
            .map_or_else(|| key.clone(), |h| (*h).to_owned());
        columns.push(GridColumn {
            key,
            heading,
            width,
            align,
            sortable,
            tabular: align == ColumnAlign::End,
        });
    }
    Ok(columns)
}

/// Parse clipboard TSV text into a rectangular matrix (`FluentDataGrid.parse_tsv_matrix`).
pub(crate) fn parse_tsv_matrix(
    text: &str,
) -> std::result::Result<Vec<Vec<String>>, GridPasteError> {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    let body = normalized.strip_suffix('\n').unwrap_or(&normalized);
    if body.is_empty() {
        return Err(GridPasteError::EmptyClipboard);
    }
    let rows: Vec<Vec<String>> = body
        .split('\n')
        .map(|line| line.split('\t').map(str::to_owned).collect())
        .collect();
    let width = rows.first().map_or(0, Vec::len);
    if width == 0 || rows.iter().any(|r| r.len() != width) {
        return Err(GridPasteError::NotRectangular);
    }
    Ok(rows)
}

/// Collect `spec-kind="grid-theme"` carrier, optional header headings / `ui-list-column`
/// definitions, and validated `ui-grid-row` / `ui-grid-cell` children.
fn collect_wire_grid_data(
    tree: &WireTree,
    owner: WireKey,
    declared_columns: &[GridColumn],
) -> Result<(Option<WireKey>, Vec<GridColumn>, Vec<GridRow>)> {
    let mut theme_key = None;
    let mut header_headings: HashMap<String, String> = HashMap::new();
    let mut header_numerals: HashMap<String, bool> = HashMap::new();
    let mut fallback_columns = Vec::new();
    let mut col_seen = HashSet::new();
    let mut raw_rows: Vec<WireKey> = Vec::new();

    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("grid-theme") => {
                theme_key = Some(child_key);
            }
            WireKind::Element(_) if child.attr("spec-kind") == Some("grid-header") => {
                // Read display headings from `grid-column-header` descendants
                // (unwrapping any state/fragment wrappers emitted by `FluentDataGrid`).
                let mut hdr_stack: Vec<WireKey> = child.children.iter().rev().copied().collect();
                while let Some(hdr_cell) = hdr_stack.pop() {
                    if !tree.contains(hdr_cell) {
                        continue;
                    }
                    let hn = tree.node(hdr_cell);
                    if hn.attr("spec-kind") == Some("grid-column-header")
                        && let Some(col_key) = hn.attr("list-key")
                    {
                        let label = hn
                            .attr("a11y-name")
                            .map(str::to_owned)
                            .unwrap_or_else(|| wire_node_text(tree, hdr_cell));
                        if !label.is_empty() {
                            header_headings.insert(col_key.to_owned(), label);
                        }
                        match hn.attr("list-numerals") {
                            Some("tabular") => {
                                header_numerals.insert(col_key.to_owned(), true);
                            }
                            Some("proportional") => {
                                header_numerals.insert(col_key.to_owned(), false);
                            }
                            _ => {}
                        }
                    } else if matches!(&hn.kind, WireKind::Element(tag) if tag.is_empty())
                        || !matches!(&hn.kind, WireKind::Element(_))
                    {
                        hdr_stack.extend(hn.children.iter().rev().copied());
                    }
                }
            }
            WireKind::Element(tag) if tag == "ui-list-column" => {
                let key = child
                    .attr("list-key")
                    .or_else(|| child.attr("key"))
                    .filter(|k| !k.is_empty())
                    .ok_or("grid column key must not be empty")?;
                if !col_seen.insert(key.to_owned()) {
                    return Err(format!("duplicate grid column key {key:?}"));
                }
                let heading = wire_node_text(tree, child_key);
                let align = ColumnAlign::parse(child.attr("list-align").unwrap_or("start"));
                let tabular = match child.attr("list-numerals") {
                    Some("tabular") => true,
                    Some("proportional") => false,
                    _ => align == ColumnAlign::End,
                };
                fallback_columns.push(GridColumn {
                    key: key.to_owned(),
                    heading,
                    width: ColumnWidth::parse(child.attr("list-width").unwrap_or("auto")),
                    align,
                    sortable: child.attr("sortable") == Some("true"),
                    tabular,
                });
            }
            WireKind::Element(tag) if tag == "ui-grid-row" => {
                raw_rows.push(child_key);
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(tag) => {
                return Err(format!("unexpected {tag:?} under data-grid"));
            }
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }

    let mut columns: Vec<GridColumn> = if declared_columns.is_empty() {
        fallback_columns
    } else {
        declared_columns.to_vec()
    };
    for col in &mut columns {
        if let Some(heading) = header_headings.get(&col.key) {
            col.heading = heading.clone();
        }
        if let Some(&tabular) = header_numerals.get(&col.key) {
            col.tabular = tabular;
        }
    }

    let col_index_by_key: HashMap<&str, usize> = columns
        .iter()
        .enumerate()
        .map(|(i, c)| (c.key.as_str(), i))
        .collect();

    let mut seen_rows: HashSet<String> = HashSet::new();
    let mut rows = Vec::with_capacity(raw_rows.len());

    for row_wire_key in raw_rows {
        let rnode = tree.node(row_wire_key);
        let row_key = match rnode.attr("list-key").or_else(|| rnode.attr("key")) {
            Some("") => return Err("grid row key must not be empty".into()),
            Some(explicit) => explicit.to_owned(),
            None => format!("row-{row_wire_key}"),
        };
        if !seen_rows.insert(row_key.clone()) {
            return Err(format!("duplicate grid row key {row_key:?}"));
        }

        let mut cell_nodes = Vec::new();
        for &cid in &rnode.children {
            if tree.contains(cid)
                && matches!(&tree.node(cid).kind, WireKind::Element(t) if t == "ui-grid-cell")
            {
                cell_nodes.push(cid);
            }
        }

        let num_cols = if columns.is_empty() {
            cell_nodes.len()
        } else {
            columns.len()
        };
        let mut ordered: Vec<Option<GridCell>> = vec![None; num_cols];
        for (pos, cid) in cell_nodes.into_iter().enumerate() {
            let cnode = tree.node(cid);
            let col_idx = cnode
                .attr("list-key")
                .or_else(|| cnode.attr("column"))
                .or_else(|| cnode.attr("key"))
                .and_then(|k| col_index_by_key.get(k).copied())
                .unwrap_or(pos);
            if col_idx < ordered.len() {
                let value = cnode
                    .attr("value")
                    .map(str::to_owned)
                    .unwrap_or_else(|| wire_node_text(tree, cid));
                let listens_grid_commit = cnode.listens("grid-commit");
                let editable = match cnode.attr("editable") {
                    Some("true") => true,
                    Some("false") => false,
                    _ => listens_grid_commit && cnode.attr("a11y-read-only") != Some("true"),
                };
                let feedback = cnode.attr("feedback").unwrap_or("").to_owned();
                let tone = CellTone::parse(cnode.attr("cell-tone"));
                let presentation = CellPresentation::parse(cnode.attr("cell-presentation"));
                ordered[col_idx] = Some(GridCell {
                    value,
                    editable,
                    feedback,
                    tone,
                    presentation,
                    wire_key: cid,
                    listens_grid_commit,
                });
            }
        }

        let cells = ordered
            .into_iter()
            .map(|c| {
                c.unwrap_or_else(|| GridCell {
                    value: String::new(),
                    editable: false,
                    feedback: String::new(),
                    tone: CellTone::Primary,
                    presentation: CellPresentation::Plain,
                    wire_key: 0,
                    listens_grid_commit: false,
                })
            })
            .collect();
        let depth = rnode
            .attr("row-depth")
            .and_then(|s| s.trim().parse::<usize>().ok())
            .unwrap_or(0);
        let has_children = rnode.attr("row-has-children") == Some("true");
        let expanded = rnode.attr("row-expanded") == Some("true");
        rows.push(GridRow {
            key: row_key,
            cells,
            depth,
            has_children,
            expanded,
        });
    }

    Ok((theme_key, columns, rows))
}

/// Retained virtualized `DataGrid` widget projected inside `host_scene::Scene`,
/// enforcing EVERY formal invariant from `models/data_grid.qnt`.
pub(crate) struct DataGridWidget {
    pub(crate) owner: NodeId,
    pub(crate) owner_wire_key: WireKey,
    pub(crate) a11y_name: String,
    pub(crate) visible_label: String,
    pub(crate) disabled: bool,
    pub(crate) listens_grid_paste: bool,
    pub(crate) sort: ColumnSort,
    pub(crate) visible_rows: u32,
    pub(crate) height_mode: CollectionHeightMode,
    pub(crate) density: RowDensity,
    pub(crate) columns: Vec<GridColumn>,
    pub(crate) rows: Vec<GridRow>,
    pub(crate) selection: GridSelection,
    extra_selected: HashSet<GridCoord>,
    pub(crate) editor: GridEditorState,
    pub(crate) palette: DataGridPalette,
    pub(crate) uses_host_tokens: bool,
    pub(crate) revision: u64,
    pub(crate) scroll_y: f32,
    pub(crate) viewport_height: f32,
    pub(crate) viewport_width: f32,
    pub(crate) overscan: usize,
    pub(crate) hovered_header: Option<usize>,
    pub(crate) hovered_row: Option<usize>,
    row_key_slots: HashMap<String, u32>,
    next_row_slot: u32,
    virtual_snapshot: Arc<VirtualCollectionSnapshot>,
    snapshot_generation: u64,
    synth_nodes: Vec<NodeId>,
    last_window: ViewportWindow,
    cell_feedback_announce: HashMap<GridCoord, (u64, String)>,
    next_feedback_announce_seq: u64,
    pending_feedback_commit: Option<GridCoord>,
}

impl DataGridWidget {
    #[must_use]
    pub(crate) fn new(owner_wire_key: WireKey, palette: DataGridPalette) -> Self {
        Self {
            owner: NodeId(owner_wire_key as u64),
            owner_wire_key,
            a11y_name: String::new(),
            visible_label: String::new(),
            disabled: false,
            sort: ColumnSort::Unsorted,
            visible_rows: 8,
            height_mode: CollectionHeightMode::AutoRows,
            density: RowDensity::Standard,
            columns: Vec::new(),
            rows: Vec::new(),
            listens_grid_paste: false,
            selection: GridSelection::NoCell,
            extra_selected: HashSet::new(),
            editor: GridEditorState::Closed,
            palette,
            uses_host_tokens: true,
            revision: 0,
            scroll_y: 0.0,
            viewport_height: 8.0 * COLLECTION_ROW_HEIGHT_DIP,
            viewport_width: 0.0,
            overscan: DEFAULT_OVERSCAN_ROWS,
            hovered_header: None,
            hovered_row: None,
            row_key_slots: HashMap::new(),
            next_row_slot: 0,
            virtual_snapshot: Arc::new(VirtualCollectionSnapshot::default()),
            snapshot_generation: 0,
            synth_nodes: Vec::new(),
            last_window: ViewportWindow::compute(0, COLLECTION_ROW_HEIGHT_DIP, 0.0, 0.0, 0),
            cell_feedback_announce: HashMap::new(),
            next_feedback_announce_seq: 0,
            pending_feedback_commit: None,
        }
    }

    /// Returns `true` if any row declares hierarchical `TreeGrid` depth or child branches.
    #[must_use]
    pub(crate) fn is_tree_grid(&self) -> bool {
        self.rows.iter().any(|r| r.depth > 0 || r.has_children)
    }

    /// Return the stable slot allocated to `row_key`, if currently mounted.
    #[allow(dead_code)]
    #[must_use]
    pub(crate) fn row_slot(&self, row_key: &str) -> Option<u32> {
        self.row_key_slots.get(row_key).copied()
    }

    /// Return the synthetic `NodeId` for mounted row `row_key`.
    #[allow(dead_code)]
    #[must_use]
    pub(crate) fn row_node_id(&self, row_key: &str) -> Option<NodeId> {
        let slot = self.row_slot(row_key)?;
        Some(collection_synth_id(
            self.owner_wire_key,
            SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE,
        ))
    }

    /// Return the synthetic `NodeId` for mounted cell `(row_key, col_index)`.
    #[allow(dead_code)]
    #[must_use]
    pub(crate) fn cell_node_id(&self, row_key: &str, col_index: usize) -> Option<NodeId> {
        let slot = self.row_slot(row_key)?;
        Some(collection_synth_id(
            self.owner_wire_key,
            SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE + 1 + (col_index as u64) * 2,
        ))
    }

    /// Return the `NodeId` exposing this `DataGrid`'s UIA collection role
    /// (`grid` / `tree-grid`) and owning its `VirtualCollectionSnapshot`.
    #[must_use]
    pub(crate) fn a11y_container_node_id(&self) -> NodeId {
        if self.visible_label.is_empty() {
            self.owner
        } else {
            collection_synth_id(self.owner_wire_key, SLOT_FRAME)
        }
    }

    /// Resolve a materialized synthetic row `NodeId` to its current logical row index.
    #[must_use]
    pub(crate) fn row_index_for_node(&self, node: NodeId) -> Option<usize> {
        self.rows
            .iter()
            .enumerate()
            .find(|(_, row)| {
                self.row_key_slots.get(&row.key).is_some_and(|&slot| {
                    collection_synth_id(
                        self.owner_wire_key,
                        SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE,
                    ) == node
                })
            })
            .map(|(idx, _)| idx)
    }

    /// Return the lock-free cached virtual collection snapshot (never cloned on scroll).
    #[must_use]
    pub(crate) fn virtual_snapshot(&self) -> Arc<VirtualCollectionSnapshot> {
        Arc::clone(&self.virtual_snapshot)
    }

    fn row_a11y_name(row: &GridRow, row_idx: usize) -> String {
        row.cells
            .iter()
            .find(|c| !c.value.is_empty())
            .map_or_else(|| format!("Row {}", row_idx + 1), |c| c.value.clone())
    }

    fn reconcile_row_slots(&mut self) {
        let live_keys: HashSet<&str> = self.rows.iter().map(|r| r.key.as_str()).collect();
        self.row_key_slots
            .retain(|k, _| live_keys.contains(k.as_str()));
        for row in &self.rows {
            if !self.row_key_slots.contains_key(&row.key) {
                let slot = self.next_row_slot;
                self.next_row_slot = self.next_row_slot.saturating_add(1);
                self.row_key_slots.insert(row.key.clone(), slot);
            }
        }
    }

    fn rebuild_virtual_snapshot(&mut self) {
        self.snapshot_generation = self.snapshot_generation.wrapping_add(1);
        let sel_rect = self.selection_rect();
        let rows: Vec<VirtualRowEntry> = self
            .rows
            .iter()
            .enumerate()
            .map(|(row_idx, row)| {
                let stable_slot = self
                    .row_key_slots
                    .get(&row.key)
                    .copied()
                    .unwrap_or(row_idx as u32);
                let name = Self::row_a11y_name(row, row_idx);
                let cell_values = row.cells.iter().map(|c| c.value.clone()).collect();
                let selected = sel_rect.is_some_and(|r| row_idx >= r.top && row_idx <= r.bottom)
                    || self.extra_selected.iter().any(|c| c.row_key == row.key);
                VirtualRowEntry {
                    row_index: row_idx,
                    stable_slot,
                    key: row.key.clone(),
                    name,
                    cell_values,
                    selected,
                }
            })
            .collect();
        let total_rows = rows.len();
        self.virtual_snapshot = Arc::new(VirtualCollectionSnapshot {
            generation: self.snapshot_generation,
            total_rows,
            column_count: self.columns.len(),
            rows,
        });
    }

    fn is_cell_selected(
        &self,
        row_idx: usize,
        row_key: &str,
        col_idx: usize,
        sel_rect: Option<GridRect>,
    ) -> bool {
        if sel_rect.is_some_and(|r| r.contains(row_idx, col_idx)) {
            return true;
        }
        if self.extra_selected.is_empty() {
            return false;
        }
        self.extra_selected
            .iter()
            .any(|c| c.col == col_idx && c.row_key == row_key)
    }

    fn focused_cell_in_grid(
        &self,
        scene: &Scene,
        targets: &HashMap<NodeId, CollectionTarget>,
    ) -> Option<(usize, usize)> {
        let focused = scene.focused()?;
        match targets.get(&focused) {
            Some(&CollectionTarget::GridCell {
                owner,
                row_index,
                col_index,
            }) if owner == self.owner
                && row_index < self.rows.len()
                && col_index < self.columns.len() =>
            {
                Some((row_index, col_index))
            }
            _ => None,
        }
    }

    fn collect_selected_coords(&self) -> HashSet<GridCoord> {
        let mut out = self.extra_selected.clone();
        if let Some(rect) = self.selection_rect() {
            for r in rect.top..=rect.bottom {
                if let Some(row) = self.rows.get(r) {
                    for c in rect.left..=rect.right {
                        if c < self.columns.len() {
                            out.insert(GridCoord::new(row.key.clone(), c));
                        }
                    }
                }
            }
        }
        out
    }

    fn set_selected_coords(
        &mut self,
        coords: &HashSet<GridCoord>,
        preferred_active: Option<GridCoord>,
    ) {
        self.extra_selected.clear();
        if coords.is_empty() {
            self.selection = GridSelection::NoCell;
            return;
        }
        let mut resolved: Vec<(usize, usize, GridCoord)> = coords
            .iter()
            .filter_map(|c| {
                let r = self.row_index(&c.row_key)?;
                (c.col < self.columns.len()).then(|| (r, c.col, c.clone()))
            })
            .collect();
        if resolved.is_empty() {
            self.selection = GridSelection::NoCell;
            return;
        }
        resolved.sort_unstable_by_key(|(r, c, _)| (*r, *c));
        let (min_r, max_r) = (
            resolved.iter().map(|(r, _, _)| *r).min().unwrap_or(0),
            resolved.iter().map(|(r, _, _)| *r).max().unwrap_or(0),
        );
        let (min_c, max_c) = (
            resolved.iter().map(|(_, c, _)| *c).min().unwrap_or(0),
            resolved.iter().map(|(_, c, _)| *c).max().unwrap_or(0),
        );
        let rect_area = (max_r - min_r + 1) * (max_c - min_c + 1);
        if rect_area == resolved.len() {
            // Exact contiguous rectangle: encode cleanly as `GridSelection::Range`.
            let top_left = GridCoord::new(self.rows[min_r].key.clone(), min_c);
            let bottom_right = GridCoord::new(self.rows[max_r].key.clone(), max_c);
            let (anchor, active) = match preferred_active {
                Some(ref pref) if *pref == top_left => (bottom_right, top_left),
                _ => (top_left, bottom_right),
            };
            self.selection = GridSelection::Range { anchor, active };
            return;
        }
        let active = preferred_active
            .filter(|p| coords.contains(p))
            .unwrap_or_else(|| resolved[0].2.clone());
        self.selection = GridSelection::Range {
            anchor: active.clone(),
            active: active.clone(),
        };
        for (_, _, coord) in resolved {
            if coord != active {
                self.extra_selected.insert(coord);
            }
        }
    }

    #[must_use]
    pub(crate) const fn scroll_node_id(&self) -> NodeId {
        collection_synth_id(self.owner_wire_key, SLOT_SCROLL)
    }

    #[must_use]
    pub(crate) const fn inline_editor_node_id(&self) -> NodeId {
        collection_synth_id(self.owner_wire_key, SLOT_INLINE_EDITOR)
    }

    #[must_use]
    pub(crate) const fn is_editing(&self) -> bool {
        matches!(self.editor, GridEditorState::Open { .. })
    }

    #[must_use]
    pub(crate) const fn focus_node_id(&self) -> NodeId {
        if self.is_editing() {
            self.inline_editor_node_id()
        } else {
            self.scroll_node_id()
        }
    }

    /// Returns `true` when `Tab` / `Shift+Tab` should be handled inside the grid
    /// (always while editing; otherwise whenever the next/prev cell stays in bounds).
    #[must_use]
    pub(crate) fn can_handle_tab(&self, shift: bool) -> bool {
        if self.disabled {
            return false;
        }
        if self.is_editing() {
            return true;
        }
        if self.rows.is_empty() || self.columns.is_empty() {
            return false;
        }
        let last_row = self.rows.len() - 1;
        let last_col = self.columns.len() - 1;
        let (cur_row, cur_col) = match &self.selection {
            GridSelection::Range { active, .. } => self
                .row_index(&active.row_key)
                .filter(|_| active.col < self.columns.len())
                .map_or((0, 0), |r| (r, active.col)),
            GridSelection::NoCell => (0, 0),
        };
        if shift {
            !(cur_row == 0 && cur_col == 0)
        } else {
            !(cur_row == last_row && cur_col == last_col)
        }
    }

    #[must_use]
    pub(crate) const fn viewport_window(&self) -> ViewportWindow {
        self.last_window
    }

    #[must_use]
    pub(crate) fn row_index(&self, row_key: &str) -> Option<usize> {
        self.rows.iter().position(|r| r.key == row_key)
    }

    #[must_use]
    pub(crate) fn cell_at(&self, coord: &GridCoord) -> Option<&GridCell> {
        if coord.col >= self.columns.len() {
            return None;
        }
        let row = self.rows.iter().find(|r| r.key == coord.row_key)?;
        row.cells.get(coord.col)
    }

    #[must_use]
    pub(crate) fn first_coord(&self) -> Option<GridCoord> {
        if self.columns.is_empty() {
            return None;
        }
        let first = self.rows.first()?;
        Some(GridCoord::new(first.key.clone(), 0))
    }

    /// Normalized visual rectangle of the current selection (`rectOf`).
    #[must_use]
    pub(crate) fn selection_rect(&self) -> Option<GridRect> {
        let GridSelection::Range { anchor, active } = &self.selection else {
            return None;
        };
        if anchor.col >= self.columns.len() || active.col >= self.columns.len() {
            return None;
        }
        let ar = self.row_index(&anchor.row_key)?;
        let er = self.row_index(&active.row_key)?;
        Some(GridRect {
            top: ar.min(er),
            left: anchor.col.min(active.col),
            bottom: ar.max(er),
            right: anchor.col.max(active.col),
        })
    }

    /// Sync wire attributes, theme carrier, columns, and rows into this grid,
    /// reconciling selection and editor per `models/data_grid.qnt` (`reconcileSelection`
    /// and `reconcileEditor`) and materializing only the visible rows in `scene`.
    #[allow(dead_code)]
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Result<()> {
        self.sync_from_wire_with_tokens(tree, scene, targets, &SceneTokens::default_light())
    }

    pub(crate) fn sync_from_wire_with_tokens(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
        tokens: &SceneTokens,
    ) -> Result<()> {
        let node = tree.node(self.owner_wire_key);
        let declared_columns = parse_dg_columns(node.attr("dg-columns").unwrap_or(""))?;
        let (theme_key, columns, rows) =
            collect_wire_grid_data(tree, self.owner_wire_key, &declared_columns)?;
        let theme_node = theme_key.map(|k| tree.node(k));
        let (palette, explicit_theme) =
            DataGridPalette::from_wire_with_tokens(node, theme_node, tokens);
        self.uses_host_tokens = !explicit_theme;

        self.a11y_name = node
            .attr("a11y-name")
            .or_else(|| node.attr("label"))
            .unwrap_or("")
            .to_owned();
        self.visible_label = if node.attr("label-visibility") == Some("visible") {
            self.a11y_name.clone()
        } else {
            String::new()
        };
        self.disabled =
            node.attr("a11y-disabled") == Some("true") || node.attr("enabled") == Some("false");
        self.listens_grid_paste = node.listens("grid-paste");
        self.sort = ColumnSort::parse(node.attr("dg-sort").or_else(|| node.attr("sort")));
        self.visible_rows = node
            .attr("visible-rows")
            .and_then(|s| s.trim().parse::<u32>().ok())
            .unwrap_or(8)
            .clamp(1, 100);
        self.height_mode = CollectionHeightMode::parse(node.attr("height"));
        self.density = RowDensity::parse(node.attr("row-density"));
        self.columns = columns;
        self.rows = rows;
        self.reconcile_cell_feedback_announcements();
        self.palette = palette;
        self.revision = self.revision.wrapping_add(1);

        if self.height_mode == CollectionHeightMode::AutoRows {
            self.viewport_height = (self.visible_rows as f32) * self.density.row_height_dip();
        } else if let CollectionHeightMode::Fixed(dip) = self.height_mode {
            let header_h = if self.columns.is_empty() {
                0.0
            } else {
                GRID_HEADER_HEIGHT_DIP
            };
            self.viewport_height = ((dip as f32) - header_h).max(self.density.row_height_dip());
        } else if let Some(laid_h) = scene
            .node(self.scroll_node_id())
            .map(|n| n.abs_rect.height() as f32)
            .filter(|&h| h > 1.0)
        {
            self.viewport_height = laid_h;
        }

        self.reconcile_state();
        if self.hovered_row.is_some_and(|i| i >= self.rows.len()) {
            self.hovered_row = None;
        }
        if self.hovered_header.is_some_and(|i| i >= self.columns.len()) {
            self.hovered_header = None;
        }

        self.reconcile_row_slots();
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        Ok(())
    }

    /// Re-apply host `SceneTokens` onto this `DataGridWidget` when no explicit
    /// wire theme overrides are active.
    pub(crate) fn apply_host_tokens(
        &mut self,
        tokens: &SceneTokens,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if !self.uses_host_tokens {
            return false;
        }
        let next = tokens.data_grid_palette();
        if self.palette == next {
            return false;
        }
        self.palette = next;
        self.rebuild_scene(scene, targets);
        true
    }

    /// Track cell validation feedback transitions so every rejected edit emits
    /// a fresh monotonic `a11y-announce` (`UiaRaiseNotificationEvent`).
    fn reconcile_cell_feedback_announcements(&mut self) {
        let mut live_coords = HashSet::new();
        for row in &self.rows {
            for (col_idx, cell) in row.cells.iter().enumerate() {
                let coord = GridCoord::new(&row.key, col_idx);
                if cell.feedback.is_empty() {
                    self.cell_feedback_announce.remove(&coord);
                } else {
                    live_coords.insert(coord.clone());
                    let re_committed = self.pending_feedback_commit.as_ref() == Some(&coord);
                    let changed = self
                        .cell_feedback_announce
                        .get(&coord)
                        .is_none_or(|(_, prev)| prev != &cell.feedback);
                    if changed || re_committed {
                        self.next_feedback_announce_seq =
                            self.next_feedback_announce_seq.saturating_add(1);
                        self.cell_feedback_announce.insert(
                            coord,
                            (self.next_feedback_announce_seq, cell.feedback.clone()),
                        );
                    }
                }
            }
        }
        self.pending_feedback_commit = None;
        self.cell_feedback_announce
            .retain(|coord, _| live_coords.contains(coord));
    }

    /// Reconcile `selection` and `editor` against the current `rows`, `columns`,
    /// and `disabled` flag (`models/data_grid.qnt::reconcileSelection` & `reconcileEditor`).
    fn reconcile_state(&mut self) {
        // 1. Reconcile selection (`invSelectionInBounds`).
        let col_count = self.columns.len();
        let rows = &self.rows;
        self.extra_selected.retain(|c| {
            c.col < col_count
                && rows
                    .iter()
                    .any(|r| r.key == c.row_key && c.col < r.cells.len())
        });
        self.selection = match self.first_coord() {
            None => GridSelection::NoCell,
            Some(first) => match &self.selection {
                GridSelection::NoCell => GridSelection::Range {
                    anchor: first.clone(),
                    active: first,
                },
                GridSelection::Range { anchor, active } => {
                    let anchor_live = self.cell_at(anchor).is_some();
                    let active_live = self.cell_at(active).is_some();
                    if anchor_live && active_live {
                        GridSelection::Range {
                            anchor: anchor.clone(),
                            active: active.clone(),
                        }
                    } else if active_live {
                        GridSelection::Range {
                            anchor: active.clone(),
                            active: active.clone(),
                        }
                    } else {
                        GridSelection::Range {
                            anchor: first.clone(),
                            active: first,
                        }
                    }
                }
            },
        };

        // 2. Reconcile open editor (`invEditorOnLiveEditableCell` & `invEditorFollowsRowIdentity`).
        let next_editor = match &self.editor {
            GridEditorState::Closed => GridEditorState::Closed,
            GridEditorState::Open {
                coord,
                draft,
                original,
                ..
            } => {
                if !self.disabled
                    && let Some(new_row) = self.row_index(&coord.row_key)
                    && let Some(cell) = self.cell_at(coord)
                    && cell.editable
                    && cell.value == *original
                {
                    GridEditorState::Open {
                        coord: coord.clone(),
                        editor_row: new_row,
                        draft: draft.clone(),
                        original: original.clone(),
                    }
                } else {
                    GridEditorState::Closed
                }
            }
        };
        self.editor = next_editor;
    }

    /// Update scroll offset / viewport height and re-materialize visible rows.
    pub(crate) fn set_viewport(
        &mut self,
        scroll_y: f32,
        viewport_height: f32,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        self.scroll_y = scroll_y;
        if viewport_height.is_finite() && viewport_height > 0.0 {
            self.viewport_height = viewport_height;
        }
        self.rebuild_scene(scene, targets);
    }

    /// Re-project scrollbars and materialized rows when post-layout viewport
    /// dimensions diverge from the last projected size.
    pub(crate) fn sync_laid_out_viewport(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        let Some(rect) = scene.node(self.scroll_node_id()).map(|n| n.abs_rect) else {
            return false;
        };
        let laid_w = rect.width() as f32;
        let laid_h = rect.height() as f32;
        let width_changed = laid_w > 1.0 && (laid_w - self.viewport_width).abs() > 1.0;
        let height_changed = self.height_mode != CollectionHeightMode::AutoRows
            && laid_h > 1.0
            && (laid_h - self.viewport_height).abs() > 1.0;
        if !width_changed && !height_changed {
            return false;
        }
        if width_changed {
            self.viewport_width = laid_w;
        }
        if height_changed {
            self.viewport_height = laid_h;
        }
        self.rebuild_scene(scene, targets);
        true
    }

    /// Update hovered row and refresh visuals when changed.
    pub(crate) fn set_hovered_row(
        &mut self,
        row_index: Option<usize>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        if self.hovered_row != row_index {
            self.hovered_row = row_index;
            self.rebuild_scene(scene, targets);
        }
    }

    /// Update hovered column header and refresh visuals when changed.
    pub(crate) fn set_hovered_header(
        &mut self,
        col_index: Option<usize>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        if self.hovered_header != col_index {
            self.hovered_header = col_index;
            self.rebuild_scene(scene, targets);
        }
    }

    /// Remove all synthetic nodes owned by this widget from `scene` and `targets`.
    pub(crate) fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        for id in self.synth_nodes.drain(..) {
            targets.remove(&id);
            scene.remove_node(id);
        }
    }

    /// Handle clicking a sortable column header: emits `"sort"` with column key.
    #[must_use]
    pub(crate) fn handle_header_click(&self, col_index: usize) -> Option<SceneWireEvent> {
        if self.disabled {
            return None;
        }
        let col = self.columns.get(col_index)?;
        if !col.sortable {
            return None;
        }
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "sort",
            payload: col.key.clone(),
        })
    }

    /// Returns `true` when `(row_index, col_index)` is the active cell.
    #[must_use]
    pub(crate) fn is_active_cell(&self, row_index: usize, col_index: usize) -> bool {
        let GridSelection::Range { active, .. } = &self.selection else {
            return false;
        };
        self.row_index(&active.row_key) == Some(row_index) && active.col == col_index
    }

    fn sync_focused_cell_if_cell_focused(&self, was_cell_focused: bool, scene: &mut Scene) {
        if !was_cell_focused {
            return;
        }
        if let GridSelection::Range { active, .. } = &self.selection
            && let Some(cell_id) = self.cell_node_id(&active.row_key, active.col)
            && scene.node(cell_id).is_some()
        {
            let _ = scene.set_focus(Some(cell_id));
        }
    }

    /// Select a rectangular range from `(first_row, first_col)` to `(last_row, last_col)`,
    /// cancelling any open editor, and return the resulting `"select"` event.
    pub(crate) fn select_range(
        &mut self,
        first_row: usize,
        first_col: usize,
        last_row: usize,
        last_col: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Result<Option<SceneWireEvent>> {
        if self.disabled {
            return Err("grid is disabled".into());
        }
        let anchor_row = self
            .rows
            .get(first_row)
            .ok_or_else(|| format!("grid row {first_row} out of bounds"))?;
        let active_row = self
            .rows
            .get(last_row)
            .ok_or_else(|| format!("grid row {last_row} out of bounds"))?;
        if first_col >= self.columns.len() || last_col >= self.columns.len() {
            return Err("grid column out of bounds".into());
        }
        let cell_was_focused = self.focused_cell_in_grid(scene, targets).is_some();
        self.extra_selected.clear();
        self.selection = GridSelection::Range {
            anchor: GridCoord::new(anchor_row.key.clone(), first_col),
            active: GridCoord::new(active_row.key.clone(), last_col),
        };
        self.editor = GridEditorState::Closed;
        self.revision = self.revision.wrapping_add(1);
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        self.sync_focused_cell_if_cell_focused(cell_was_focused, scene);
        Ok(Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: self.selection.encode(),
        }))
    }

    /// Click cell `(row_index, col_index)`: selects it (cancelling any open
    /// editor, per `clickCell` in `models/data_grid.qnt`) and emits `"select"`.
    pub(crate) fn handle_cell_click(
        &mut self,
        row_index: usize,
        col_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.disabled {
            return None;
        }
        let row = self.rows.get(row_index)?;
        if col_index >= self.columns.len() {
            return None;
        }
        let cell_was_focused = self.focused_cell_in_grid(scene, targets).is_some();
        let target = GridCoord::new(row.key.clone(), col_index);
        self.extra_selected.clear();
        self.selection = GridSelection::Range {
            anchor: target.clone(),
            active: target,
        };
        self.editor = GridEditorState::Closed;
        self.revision = self.revision.wrapping_add(1);
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        self.sync_focused_cell_if_cell_focused(cell_was_focused, scene);
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: self.selection.encode(),
        })
    }

    /// Handle UIA `ISelectionItemProvider::{Select, AddToSelection, RemoveFromSelection}`
    /// on cell `(row_index, col_index)`, updating `a11y-selected` on all affected cells.
    #[allow(dead_code)]
    pub(crate) fn handle_a11y_select(
        &mut self,
        row_index: usize,
        col_index: usize,
        mode: GridSelectMode,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled || col_index >= self.columns.len() {
            return Vec::new();
        }
        let Some(row) = self.rows.get(row_index) else {
            return Vec::new();
        };
        let cell_was_focused = self.focused_cell_in_grid(scene, targets).is_some();
        let target = GridCoord::new(row.key.clone(), col_index);
        match mode {
            GridSelectMode::Select => {
                self.extra_selected.clear();
                self.selection = GridSelection::Range {
                    anchor: target.clone(),
                    active: target,
                };
            }
            GridSelectMode::AddToSelection => {
                let mut coords = self.collect_selected_coords();
                coords.insert(target.clone());
                self.set_selected_coords(&coords, Some(target));
            }
            GridSelectMode::RemoveFromSelection => {
                let mut coords = self.collect_selected_coords();
                if !coords.remove(&target) {
                    return Vec::new();
                }
                let prev_active = match &self.selection {
                    GridSelection::Range { active, .. } => Some(active.clone()),
                    GridSelection::NoCell => None,
                };
                self.set_selected_coords(&coords, prev_active);
            }
        }
        self.editor = GridEditorState::Closed;
        self.revision = self.revision.wrapping_add(1);
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        self.sync_focused_cell_if_cell_focused(cell_was_focused, scene);
        vec![SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: self.selection.encode(),
        }]
    }

    /// Scroll the virtualized viewport so `row_index` is materialized in `scene`.
    #[allow(dead_code)]
    pub(crate) fn realize_row(
        &mut self,
        row_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if row_index >= self.rows.len() {
            return false;
        }
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            row_index,
            self.rows.len(),
            self.density.row_height_dip(),
            self.scroll_y,
            self.viewport_height,
        );
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        self.last_window.visible_range().contains(&row_index)
    }

    /// Handle UIA `IExpandCollapseProvider::{Expand, Collapse}` on a `TreeGrid` row,
    /// emitting `"toggle"` with `row.key` when the requested state differs.
    #[allow(dead_code)]
    pub(crate) fn handle_a11y_expand_collapse(
        &mut self,
        row_index: usize,
        expand: bool,
    ) -> Vec<SceneWireEvent> {
        if self.disabled {
            return Vec::new();
        }
        let Some(row) = self.rows.get(row_index) else {
            return Vec::new();
        };
        if !row.has_children || row.expanded == expand {
            return Vec::new();
        }
        vec![SceneWireEvent {
            node: self.owner_wire_key,
            event: "toggle",
            payload: row.key.clone(),
        }]
    }

    /// Handle clicking a `TreeGrid` disclosure chevron in column 0.
    pub(crate) fn handle_row_chevron_click(&mut self, row_index: usize) -> Vec<SceneWireEvent> {
        let Some(row) = self.rows.get(row_index) else {
            return Vec::new();
        };
        let next_expanded = !row.expanded;
        self.handle_a11y_expand_collapse(row_index, next_expanded)
    }

    /// Double-click cell `(row_index, col_index)`: selects it and opens the
    /// inline `prim-text-edit` editor if editable (`begin_edit(DoubleClick)`).
    pub(crate) fn handle_cell_double_click(
        &mut self,
        row_index: usize,
        col_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> std::result::Result<SceneWireEvent, GridEditError> {
        if self.disabled {
            return Err(GridEditError::GridDisabled);
        }
        if matches!(self.editor, GridEditorState::Open { .. }) {
            return Err(GridEditError::EditorOpen);
        }
        let row = self.rows.get(row_index).ok_or(GridEditError::OutOfBounds)?;
        let cell = row.cells.get(col_index).ok_or(GridEditError::OutOfBounds)?;
        if !cell.editable {
            return Err(GridEditError::ReadOnlyTarget);
        }
        let coord = GridCoord::new(row.key.clone(), col_index);
        self.extra_selected.clear();
        self.selection = GridSelection::Range {
            anchor: coord.clone(),
            active: coord.clone(),
        };
        self.editor = GridEditorState::Open {
            coord,
            editor_row: row_index,
            draft: cell.value.clone(),
            original: cell.value.clone(),
        };
        self.revision = self.revision.wrapping_add(1);
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        let _ = scene.set_focus(Some(self.inline_editor_node_id()));
        scene.key_down(SceneKey::End, Modifiers::default());
        Ok(SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: self.selection.encode(),
        })
    }

    /// Open the in-place `prim-text-edit` editor on the active cell (F2 / Enter / typed char).
    pub(crate) fn begin_edit(
        &mut self,
        initial_draft: Option<&str>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> std::result::Result<(), GridEditError> {
        if self.disabled {
            return Err(GridEditError::GridDisabled);
        }
        if matches!(self.editor, GridEditorState::Open { .. }) {
            return Err(GridEditError::EditorOpen);
        }
        if let Some((fr, fc)) = self.focused_cell_in_grid(scene, targets)
            && !self.is_active_cell(fr, fc)
        {
            let focused_coord = GridCoord::new(self.rows[fr].key.clone(), fc);
            self.extra_selected.clear();
            self.selection = GridSelection::Range {
                anchor: focused_coord.clone(),
                active: focused_coord,
            };
            self.rebuild_virtual_snapshot();
        }
        let GridSelection::Range { active, .. } = &self.selection else {
            return Err(GridEditError::NoActiveCell);
        };
        let row_idx = self
            .row_index(&active.row_key)
            .ok_or(GridEditError::OutOfBounds)?;
        let cell = self.cell_at(active).ok_or(GridEditError::OutOfBounds)?;
        if !cell.editable {
            return Err(GridEditError::ReadOnlyTarget);
        }
        let draft = initial_draft.map_or_else(|| cell.value.clone(), str::to_owned);
        self.editor = GridEditorState::Open {
            coord: active.clone(),
            editor_row: row_idx,
            draft,
            original: cell.value.clone(),
        };
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            row_idx,
            self.rows.len(),
            self.density.row_height_dip(),
            self.scroll_y,
            self.viewport_height,
        );
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        let _ = scene.set_focus(Some(self.inline_editor_node_id()));
        scene.key_down(SceneKey::End, Modifiers::default());
        Ok(())
    }

    /// Update the live draft text inside the open inline editor (`typeDraft`).
    /// Committed cell values remain untouched until commit.
    pub(crate) fn update_editor_draft(
        &mut self,
        draft: impl Into<String>,
        scene: &mut Scene,
    ) -> bool {
        let GridEditorState::Open {
            draft: ref mut current,
            ..
        } = self.editor
        else {
            return false;
        };
        let next = draft.into();
        *current = next.clone();
        let editor_id = self.inline_editor_node_id();
        if scene.node(editor_id).is_some() {
            scene.set_attr(editor_id, "value", &next);
        }
        true
    }

    /// Commit the open inline editor: closes editor and returns `"edit"` wire
    /// event (`row_key\0col\0draft`) for Roc validation.
    pub(crate) fn commit_edit(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> std::result::Result<SceneWireEvent, GridCommitError> {
        let GridEditorState::Open {
            coord,
            draft,
            original,
            ..
        } = &self.editor
        else {
            return Err(GridCommitError::NoEditor);
        };
        if self.disabled {
            return Err(GridCommitError::GridDisabled);
        }
        let cell = self.cell_at(coord).ok_or(GridCommitError::OutOfBounds)?;
        if !cell.editable {
            return Err(GridCommitError::ReadOnlyTarget);
        }
        if cell.value != *original {
            return Err(GridCommitError::StaleOriginal);
        }
        let (event_node, event_name, payload) = if cell.listens_grid_commit {
            (cell.wire_key, "grid-commit", draft.clone())
        } else {
            (
                self.owner_wire_key,
                "edit",
                format!("{}\0{}\0{}", coord.row_key, coord.col, draft),
            )
        };
        let edited_coord = coord.clone();
        self.pending_feedback_commit = Some(edited_coord.clone());
        self.editor = GridEditorState::Closed;
        self.revision = self.revision.wrapping_add(1);
        self.rebuild_scene(scene, targets);
        let focus_target = self
            .cell_node_id(&edited_coord.row_key, edited_coord.col)
            .filter(|id| scene.node(*id).is_some())
            .unwrap_or_else(|| self.scroll_node_id());
        let _ = scene.set_focus(Some(focus_target));
        Ok(SceneWireEvent {
            node: event_node,
            event: event_name,
            payload,
        })
    }

    /// Cancel the open inline editor (Escape / focus departure): discards draft
    /// and restores committed cell display and focus directly on `cell_id`.
    pub(crate) fn cancel_edit(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        let GridEditorState::Open { coord, .. } = &self.editor else {
            return false;
        };
        let edited_coord = coord.clone();
        self.editor = GridEditorState::Closed;
        self.rebuild_scene(scene, targets);
        let focus_target = self
            .cell_node_id(&edited_coord.row_key, edited_coord.col)
            .filter(|id| scene.node(*id).is_some())
            .unwrap_or_else(|| self.scroll_node_id());
        let _ = scene.set_focus(Some(focus_target));
        true
    }

    /// Dismiss the open inline editor when focus departs to another control,
    /// without stealing focus back to the grid viewport.
    pub(crate) fn dismiss_editor_on_blur(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        if matches!(self.editor, GridEditorState::Closed) {
            return false;
        }
        self.editor = GridEditorState::Closed;
        self.rebuild_scene(scene, targets);
        true
    }

    /// Format the currently selected cell rectangle as TSV (`Ctrl+C`),
    /// sanitizing embedded tabs and line breaks (`FluentDataGrid.format_tsv_selection`).
    #[must_use]
    pub(crate) fn copy_selection_tsv(&self) -> Option<String> {
        let rect = self.selection_rect()?;
        let mut lines = Vec::with_capacity(rect.height());
        for row in &self.rows[rect.top..=rect.bottom] {
            let mut cols = Vec::with_capacity(rect.width());
            for cell in &row.cells[rect.left..=rect.right] {
                cols.push(tsv_safe(&cell.value));
            }
            lines.push(cols.join("\t"));
        }
        Some(lines.join("\r\n"))
    }

    /// Atomically validate clipboard TSV text against the current grid state and
    /// selection (`FluentDataGrid.plan_rectangular_paste` / `models/data_grid.qnt`).
    ///
    /// Guarantees zero mutation on rejection.
    pub(crate) fn plan_rectangular_paste(
        &self,
        text: &str,
    ) -> std::result::Result<PastePlan, GridPasteError> {
        if self.disabled {
            return Err(GridPasteError::GridDisabled);
        }
        if matches!(self.editor, GridEditorState::Open { .. }) {
            return Err(GridPasteError::EditorOpen);
        }
        let rect = self.selection_rect().ok_or(GridPasteError::NoActiveCell)?;
        let matrix = parse_tsv_matrix(text)?;
        let height = matrix.len();
        let width = matrix.first().map_or(0, Vec::len);

        if (rect.height() > 1 || rect.width() > 1)
            && (height != rect.height() || width != rect.width())
        {
            return Err(GridPasteError::SelectionMismatch);
        }
        if rect.top + height > self.rows.len() || rect.left + width > self.columns.len() {
            return Err(GridPasteError::OutOfBounds);
        }

        let mut writes = Vec::with_capacity(height * width);
        for (r, values) in matrix.into_iter().enumerate() {
            let row = self
                .rows
                .get(rect.top + r)
                .ok_or(GridPasteError::OutOfBounds)?;
            for (c, value) in values.into_iter().enumerate() {
                let col_idx = rect.left + c;
                let cell = row.cells.get(col_idx).ok_or(GridPasteError::OutOfBounds)?;
                if !cell.editable {
                    return Err(GridPasteError::ReadOnlyTarget);
                }
                writes.push(CellWrite {
                    coord: GridCoord::new(row.key.clone(), col_idx),
                    value,
                });
            }
        }

        Ok(PastePlan {
            top: rect.top,
            left: rect.left,
            height,
            width,
            writes,
        })
    }

    /// Encode a clipboard paste for `Ui.data_grid`'s `"grid-paste"` listener
    /// (`Ui.grid_paste_from_payload` wire codec). Roc performs validation and
    /// delivers `Unavailable`, `Malformed`, `TooLarge`, `OutsideGrid`,
    /// `SelectionMismatch`, or `ReadOnlyCell` to the app's `on_paste` handler.
    #[must_use]
    pub(crate) fn handle_grid_paste(
        &self,
        clipboard: crate::clipboard::read::ClipboardText,
    ) -> Option<SceneWireEvent> {
        if self.disabled || !self.listens_grid_paste || self.is_editing() {
            return None;
        }
        let rect = self.selection_rect()?;
        let height = (self.rows.len() - rect.top).min(64);
        let width = (self.columns.len() - rect.left).min(32);
        let payload = match clipboard {
            crate::clipboard::read::ClipboardText::Oversized => "oversized".to_owned(),
            crate::clipboard::read::ClipboardText::Unavailable => "unavailable".to_owned(),
            crate::clipboard::read::ClipboardText::Text(raw) => {
                let mut parts = vec![
                    (rect.top + 1).to_string(),
                    rect.height().to_string(),
                    rect.width().to_string(),
                    height.to_string(),
                    width.to_string(),
                ];
                parts.extend(
                    self.columns[rect.left..rect.left + width]
                        .iter()
                        .map(|column| column.key.clone()),
                );
                let mut mask = String::with_capacity(height * width);
                for row in &self.rows[rect.top..rect.top + height] {
                    for cell in &row.cells[rect.left..rect.left + width] {
                        mask.push(if cell.editable { '1' } else { '0' });
                    }
                }
                parts.push(mask);
                parts.push(raw);
                parts.join("\0")
            }
        };
        Some(SceneWireEvent {
            node: self.owner_wire_key,
            event: "grid-paste",
            payload,
        })
    }

    /// Validate a rectangular TSV paste (`Ctrl+V`) atomically and, if accepted,
    /// emit the `"paste"` wire event (`FluentDataGrid.encode_paste_request`).
    /// On error, emits nothing and mutates zero cells.
    pub(crate) fn handle_paste(
        &self,
        clipboard_text: &str,
    ) -> std::result::Result<(PastePlan, SceneWireEvent), GridPasteError> {
        let plan = self.plan_rectangular_paste(clipboard_text)?;
        let payload = match &self.selection {
            GridSelection::NoCell => format!("\0\0\0\0{clipboard_text}"),
            GridSelection::Range { anchor, active } => format!(
                "{}\0{}\0{}\0{}\0{clipboard_text}",
                anchor.row_key, anchor.col, active.row_key, active.col
            ),
        };
        Ok((
            plan,
            SceneWireEvent {
                node: self.owner_wire_key,
                event: "paste",
                payload,
            },
        ))
    }

    /// Handle keyboard input for both closed-editor navigation/edit triggers
    /// and open-editor Enter/Escape/Tab commits (`FluentDataGrid.handle_key`).
    pub(crate) fn handle_key_down(
        &mut self,
        key: &SceneKey,
        mods: Modifiers,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Vec<SceneWireEvent> {
        if self.disabled || mods.alt || mods.meta {
            return Vec::new();
        }

        // Open-editor keys: Enter commits, Escape cancels, Tab/Shift+Tab commits
        // and advances to next/previous editable cell.
        if matches!(self.editor, GridEditorState::Open { .. }) {
            match key {
                SceneKey::Enter if !mods.ctrl => {
                    return self.commit_edit(scene, targets).into_iter().collect();
                }
                SceneKey::Escape => {
                    let _ = self.cancel_edit(scene, targets);
                    return Vec::new();
                }
                SceneKey::Tab if !mods.ctrl => {
                    let Ok(edit_ev) = self.commit_edit(scene, targets) else {
                        return Vec::new();
                    };
                    let mut events = vec![edit_ev];
                    if let Some(sel_ev) = self.move_to_next_editable(mods.shift, scene, targets) {
                        events.push(sel_ev);
                    }
                    return events;
                }
                _ => return Vec::new(),
            }
        }

        // Closed-editor keys: F2 / Enter / printable character open the inline editor.
        match key {
            SceneKey::Named(name) if name == "F2" && !mods.ctrl => {
                let _ = self.begin_edit(None, scene, targets);
                return Vec::new();
            }
            SceneKey::Enter if !mods.ctrl => {
                let _ = self.begin_edit(None, scene, targets);
                return Vec::new();
            }
            SceneKey::Character(ch)
                if !mods.ctrl && ch.chars().count() == 1 && !ch.chars().any(char::is_control) =>
            {
                let _ = self.begin_edit(Some(ch), scene, targets);
                return Vec::new();
            }
            _ => {}
        }

        // Navigation keys.
        if self.rows.is_empty() || self.columns.is_empty() {
            return Vec::new();
        }
        let cell_was_focused = self.focused_cell_in_grid(scene, targets);
        let extend = mods.shift;
        let last_row = self.rows.len() - 1;
        let last_col = self.columns.len() - 1;
        let page = (self.visible_rows as usize).max(1);

        let (cur_row, cur_col, cur_anchor) = if let Some((fr, fc)) = cell_was_focused
            && !self.is_active_cell(fr, fc)
        {
            let focused_coord = GridCoord::new(self.rows[fr].key.clone(), fc);
            (fr, fc, Some(focused_coord))
        } else {
            match &self.selection {
                GridSelection::Range { anchor, active } => {
                    if let Some(r) = self.row_index(&active.row_key)
                        && active.col < self.columns.len()
                    {
                        let live_anchor = if self.cell_at(anchor).is_some() {
                            anchor.clone()
                        } else {
                            active.clone()
                        };
                        (r, active.col, Some(live_anchor))
                    } else {
                        (0, 0, None)
                    }
                }
                GridSelection::NoCell => (0, 0, None),
            }
        };

        // WAI-ARIA APG `TreeGrid` Left/Right expand, collapse, and parent navigation.
        if self.is_tree_grid() && !mods.ctrl && !mods.shift {
            let row = &self.rows[cur_row];
            match key {
                SceneKey::ArrowRight if cur_col == 0 && row.has_children && !row.expanded => {
                    return vec![SceneWireEvent {
                        node: self.owner_wire_key,
                        event: "toggle",
                        payload: row.key.clone(),
                    }];
                }
                SceneKey::ArrowLeft if cur_col == 0 => {
                    if row.has_children && row.expanded {
                        return vec![SceneWireEvent {
                            node: self.owner_wire_key,
                            event: "toggle",
                            payload: row.key.clone(),
                        }];
                    }
                    if row.depth > 0
                        && let Some(parent_row) = (0..cur_row)
                            .rev()
                            .find(|&p| self.rows[p].depth == row.depth - 1)
                    {
                        let parent_coord = GridCoord::new(self.rows[parent_row].key.clone(), 0);
                        self.extra_selected.clear();
                        self.selection = GridSelection::Range {
                            anchor: parent_coord.clone(),
                            active: parent_coord.clone(),
                        };
                        self.revision = self.revision.wrapping_add(1);
                        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
                            parent_row,
                            self.rows.len(),
                            self.density.row_height_dip(),
                            self.scroll_y,
                            self.viewport_height,
                        );
                        self.rebuild_virtual_snapshot();
                        self.rebuild_scene(scene, targets);
                        scene.set_scroll_offset(
                            self.scroll_node_id(),
                            0.0,
                            f64::from(self.last_window.clamped_scroll_y),
                        );
                        if cell_was_focused.is_some()
                            && let Some(parent_cell_id) =
                                self.cell_node_id(&parent_coord.row_key, 0)
                            && scene.node(parent_cell_id).is_some()
                        {
                            let _ = scene.set_focus(Some(parent_cell_id));
                        }
                        return vec![SceneWireEvent {
                            node: self.owner_wire_key,
                            event: "select",
                            payload: self.selection.encode(),
                        }];
                    }
                }
                _ => {}
            }
        }

        let (next_row, next_col, wraps) = match key {
            SceneKey::ArrowUp if !mods.ctrl => (cur_row.saturating_sub(1), cur_col, false),
            SceneKey::ArrowDown if !mods.ctrl => ((cur_row + 1).min(last_row), cur_col, false),
            SceneKey::ArrowLeft if !mods.ctrl => (cur_row, cur_col.saturating_sub(1), false),
            SceneKey::ArrowRight if !mods.ctrl => (cur_row, (cur_col + 1).min(last_col), false),
            SceneKey::Tab if !mods.ctrl => {
                if mods.shift {
                    if cur_col > 0 {
                        (cur_row, cur_col - 1, true)
                    } else if cur_row > 0 {
                        (cur_row - 1, last_col, true)
                    } else {
                        (cur_row, cur_col, true)
                    }
                } else if cur_col < last_col {
                    (cur_row, cur_col + 1, true)
                } else if cur_row < last_row {
                    (cur_row + 1, 0, true)
                } else {
                    (cur_row, cur_col, true)
                }
            }
            SceneKey::Home => {
                if mods.ctrl {
                    (0, 0, false)
                } else {
                    (cur_row, 0, false)
                }
            }
            SceneKey::End => {
                if mods.ctrl {
                    (last_row, last_col, false)
                } else {
                    (cur_row, last_col, false)
                }
            }
            SceneKey::PageUp if !mods.ctrl => (cur_row.saturating_sub(page), cur_col, false),
            SceneKey::PageDown if !mods.ctrl => ((cur_row + page).min(last_row), cur_col, false),
            _ => return Vec::new(),
        };

        let next_active = GridCoord::new(self.rows[next_row].key.clone(), next_col);
        let next_anchor = if extend && !wraps {
            cur_anchor.unwrap_or_else(|| next_active.clone())
        } else {
            next_active.clone()
        };
        self.extra_selected.clear();
        self.selection = GridSelection::Range {
            anchor: next_anchor,
            active: next_active.clone(),
        };
        self.revision = self.revision.wrapping_add(1);
        self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
            next_row,
            self.rows.len(),
            self.density.row_height_dip(),
            self.scroll_y,
            self.viewport_height,
        );
        self.rebuild_virtual_snapshot();
        self.rebuild_scene(scene, targets);
        scene.set_scroll_offset(
            self.scroll_node_id(),
            0.0,
            f64::from(self.last_window.clamped_scroll_y),
        );
        if cell_was_focused.is_some()
            && let Some(next_cell_id) = self.cell_node_id(&next_active.row_key, next_active.col)
            && scene.node(next_cell_id).is_some()
        {
            let _ = scene.set_focus(Some(next_cell_id));
        }

        vec![SceneWireEvent {
            node: self.owner_wire_key,
            event: "select",
            payload: self.selection.encode(),
        }]
    }

    fn move_to_next_editable(
        &mut self,
        backwards: bool,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> Option<SceneWireEvent> {
        if self.rows.is_empty() || self.columns.is_empty() {
            return None;
        }
        let GridSelection::Range { active, .. } = &self.selection else {
            return None;
        };
        let mut r = self.row_index(&active.row_key)?;
        let mut c = active.col;
        let last_row = self.rows.len() - 1;
        let last_col = self.columns.len() - 1;

        let total = self.rows.len() * self.columns.len();
        for _ in 0..total {
            let (nr, nc) = if backwards {
                if c > 0 {
                    (r, c - 1)
                } else if r > 0 {
                    (r - 1, last_col)
                } else {
                    return None;
                }
            } else if c < last_col {
                (r, c + 1)
            } else if r < last_row {
                (r + 1, 0)
            } else {
                return None;
            };
            r = nr;
            c = nc;
            if self.rows[r].cells.get(c).is_some_and(|cell| cell.editable) {
                let target = GridCoord::new(self.rows[r].key.clone(), c);
                self.extra_selected.clear();
                self.selection = GridSelection::Range {
                    anchor: target.clone(),
                    active: target.clone(),
                };
                self.scroll_y = ViewportWindow::scroll_offset_to_reveal(
                    r,
                    self.rows.len(),
                    self.density.row_height_dip(),
                    self.scroll_y,
                    self.viewport_height,
                );
                self.rebuild_virtual_snapshot();
                self.rebuild_scene(scene, targets);
                scene.set_scroll_offset(
                    self.scroll_node_id(),
                    0.0,
                    f64::from(self.last_window.clamped_scroll_y),
                );
                if let Some(next_cell_id) = self.cell_node_id(&target.row_key, c)
                    && scene.node(next_cell_id).is_some()
                {
                    let _ = scene.set_focus(Some(next_cell_id));
                }
                return Some(SceneWireEvent {
                    node: self.owner_wire_key,
                    event: "select",
                    payload: self.selection.encode(),
                });
            }
        }
        None
    }

    fn rebuild_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        let owner = self.owner;
        let editor_id = self.inline_editor_node_id();
        let editor_was_focused = scene.focused() == Some(editor_id);
        let row_h = self.density.row_height_dip();
        let window = ViewportWindow::compute(
            self.rows.len(),
            row_h,
            self.scroll_y,
            self.viewport_height,
            self.overscan,
        );
        self.scroll_y = window.clamped_scroll_y;
        self.last_window = window;

        let sel_rect = self.selection_rect();
        let active_coord = match &self.selection {
            GridSelection::Range { active, .. } => Some(active.clone()),
            GridSelection::NoCell => None,
        };
        let has_label = !self.visible_label.is_empty();
        let dark = is_dark_palette(&self.palette.text, &self.palette.bg);
        let hc = self.palette.high_contrast;
        let scroll_id = self.scroll_node_id();
        let root_h = match self.height_mode {
            CollectionHeightMode::Fill => "auto".to_owned(),
            CollectionHeightMode::Fixed(dip) => format!("{dip}"),
            CollectionHeightMode::AutoRows => "auto".to_owned(),
        };
        let is_fill_h = self.height_mode == CollectionHeightMode::Fill;

        let mut next_synth =
            Vec::with_capacity(20 + window.materialized_count() * (2 + self.columns.len() * 3));
        let container_id = if has_label {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "4");
            scene.set_attr(owner, "fill", "");
            scene.set_attr(owner, "border-width", "0");
            scene.set_attr(owner, "radius", "0");
            scene.set_attr(owner, "clip", "false");
            scene.set_attr(owner, "a11y-role", "generic");

            let frame_id = collection_synth_id(self.owner_wire_key, SLOT_FRAME);
            ensure_node(scene, frame_id, NodeKind::Box);
            scene.set_attr(frame_id, "layout-dir", "column");
            scene.set_attr(frame_id, "layout-w", "100%");
            scene.set_attr(frame_id, "layout-min-w", "0");
            match self.height_mode {
                CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                    scene.set_attr(frame_id, "layout-grow", "1");
                    scene.set_attr(frame_id, "layout-h", "auto");
                    scene.set_attr(frame_id, "layout-min-h", "0");
                }
                CollectionHeightMode::AutoRows => {
                    scene.set_attr(frame_id, "layout-grow", "0");
                    scene.set_attr(frame_id, "layout-h", "auto");
                }
            }
            next_synth.push(frame_id);
            frame_id
        } else {
            scene.set_attr(owner, "layout-dir", "column");
            scene.set_attr(owner, "layout-w", "100%");
            scene.set_attr(owner, "layout-min-w", "0");
            scene.set_attr(owner, "layout-h", &root_h);
            scene.set_attr(owner, "layout-grow", if is_fill_h { "1" } else { "0" });
            if is_fill_h {
                scene.set_attr(owner, "layout-min-h", "0");
            }
            scene.set_attr(owner, "layout-gap", "0");
            owner
        };

        let container_bg = if self.uses_host_tokens && dark && !hc {
            "#282828FF".to_owned()
        } else {
            effective_card_bg(&self.palette.bg, dark, hc, "#FFFFFFFF")
        };
        let container_border = effective_card_border(&self.palette.border, dark, hc);
        let is_tree_grid = self.is_tree_grid();
        scene.set_attr(container_id, "fill", &container_bg);
        scene.set_attr(container_id, "border-color", &container_border);
        scene.set_attr(container_id, "border-width", "1");
        scene.set_attr(container_id, "radius", "4");
        scene.set_attr(container_id, "clip", "true");
        scene.set_attr(
            container_id,
            "a11y-role",
            if is_tree_grid { "tree-grid" } else { "grid" },
        );
        scene.set_attr(container_id, "a11y-name", &self.a11y_name);
        scene.set_attr(container_id, "a11y-multiselectable", "true");
        scene.set_attr(
            container_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );
        scene.set_attr(container_id, "a11y-row-count", &self.rows.len().to_string());
        scene.set_attr(
            container_id,
            "a11y-col-count",
            &self.columns.len().to_string(),
        );

        let view_w = resolve_viewport_width(scene, scroll_id, container_id, self.viewport_width);
        if view_w > 1.0 {
            self.viewport_width = view_w;
        }
        let scroll_x = scene.node(scroll_id).map_or(0.0, |n| n.scroll_x as f32);
        let total_cols_w = total_grid_columns_width(&self.columns);
        let left_gutter = 6.0;
        let has_hscroll =
            !self.columns.is_empty() && view_w > 1.0 && total_cols_w + left_gutter > view_w + 1.0;
        let has_vscroll =
            window.total_height_dip > self.viewport_height + 0.5 && self.viewport_height > 0.0;
        let vscroll_gutter = if has_vscroll { 8.0 } else { 0.0 };
        let row_track_w = if has_hscroll {
            format!("{:.0}", total_cols_w + left_gutter + vscroll_gutter)
        } else {
            "100%".to_owned()
        };
        // Reserve 6 DIP left gutter on rows & headers (plus 6 DIP cell padding = 12 DIP
        // total) so the 3px selection pill at x=2..5 never touches column-0 text.
        let row_pad = if has_vscroll { "0,8,0,6" } else { "0,0,0,6" };

        let mut root_children = Vec::with_capacity(4);

        // 1. Column header bar.
        if !self.columns.is_empty() {
            let header_id = collection_synth_id(self.owner_wire_key, SLOT_HEADER);
            ensure_node(scene, header_id, NodeKind::Box);
            scene.set_attr(header_id, "layout-dir", "row");
            scene.set_attr(header_id, "layout-align", "stretch");
            scene.set_attr(header_id, "layout-w", &row_track_w);
            scene.set_attr(header_id, "layout-h", &format!("{GRID_HEADER_HEIGHT_DIP}"));
            scene.set_attr(header_id, "layout-shrink", "0");
            scene.set_attr(header_id, "layout-pad", row_pad);
            scene.set_attr(
                header_id,
                "layout-margin",
                if has_hscroll && scroll_x > 0.5 {
                    format!("0,0,0,-{scroll_x:.1}")
                } else {
                    "0".to_owned()
                }
                .as_str(),
            );
            let header_bg = effective_header_bg(&self.palette.header_bg, dark, hc);
            scene.set_attr(header_id, "fill", &header_bg);
            scene.set_attr(header_id, "border-color", &self.palette.gridline);
            scene.set_attr(header_id, "border-width", "0,0,1,0");
            scene.set_attr(header_id, "a11y-role", "header");

            let col_count = self.columns.len();
            let mut header_cells = Vec::with_capacity(col_count);
            for (col_idx, col) in self.columns.iter().enumerate() {
                let base = SLOT_HEADER_CELL_BASE + (col_idx as u64) * SLOT_HEADER_CELL_STRIDE;
                let cell_id = collection_synth_id(self.owner_wire_key, base);
                let text_id = collection_synth_id(self.owner_wire_key, base + 1);
                let glyph_id = collection_synth_id(self.owner_wire_key, base + 2);
                let hovered =
                    col.sortable && self.hovered_header == Some(col_idx) && !self.disabled;
                let is_last = col_idx + 1 == col_count;
                let align_str = col.align.as_text_align();

                ensure_node(scene, cell_id, NodeKind::Box);
                apply_column_width_attrs(scene, cell_id, col.width, MIN_COLUMN_WIDTH_DIP);
                scene.set_attr(cell_id, "layout-dir", "row");
                scene.set_attr(cell_id, "layout-align", "center");
                scene.set_attr(cell_id, "layout-justify", align_str);
                scene.set_attr(
                    cell_id,
                    "layout-pad",
                    if is_last && has_vscroll {
                        "0,12,0,6"
                    } else {
                        "0,6,0,6"
                    },
                );
                scene.set_attr(cell_id, "layout-gap", "4");
                scene.set_attr(
                    cell_id,
                    "fill",
                    if hovered {
                        &self.palette.header_hover
                    } else {
                        &self.palette.header_bg
                    },
                );
                if !is_last {
                    scene.set_attr(cell_id, "border-color", &self.palette.gridline);
                    scene.set_attr(cell_id, "border-width", "0,1,0,0");
                } else {
                    scene.set_attr(cell_id, "border-width", "0");
                }
                scene.set_attr(
                    cell_id,
                    "cursor",
                    if col.sortable && !self.disabled {
                        "pointer"
                    } else {
                        "default"
                    },
                );
                scene.set_attr(cell_id, "a11y-role", "column-header");
                scene.set_attr(cell_id, "a11y-name", &col.heading);
                scene.set_attr(cell_id, "a11y-col-index", &col_idx.to_string());
                scene.set_attr(cell_id, "a11y-sort", self.sort.a11y_sort_for(&col.key));
                scene.set_attr(
                    cell_id,
                    "a11y-description",
                    self.sort.description_for(&col.key),
                );
                scene.set_attr(
                    cell_id,
                    "a11y-disabled",
                    if self.disabled { "true" } else { "false" },
                );
                scene.set_attr(
                    cell_id,
                    "a11y-actions",
                    if col.sortable && !self.disabled {
                        "click"
                    } else {
                        ""
                    },
                );

                ensure_node(scene, text_id, NodeKind::Text);
                scene.set_attr(text_id, "layout-w", "auto");
                scene.set_attr(text_id, "layout-grow", "0");
                scene.set_attr(text_id, "layout-shrink", "1");
                scene.set_attr(text_id, "layout-min-w", "0");
                scene.set_attr(text_id, "layout-max-w", "100%");
                scene.set_attr(text_id, "font-family", &self.palette.font_family);
                scene.set_attr(text_id, "font-size", "13");
                scene.set_attr(text_id, "font-weight", "600");
                scene.set_attr(
                    text_id,
                    "color",
                    if self.disabled {
                        &self.palette.disabled_text
                    } else if hovered {
                        &self.palette.header_hover_text
                    } else {
                        &self.palette.header_text
                    },
                );
                scene.set_attr(text_id, "text-align", align_str);
                scene.set_attr(text_id, "text-wrap", "ellipsis");
                scene.set_text(text_id, &col.heading);

                let glyph = self.sort.chevron_glyph_for(&col.key);
                if glyph.is_empty() {
                    scene.set_children(cell_id, &[text_id]);
                    next_synth.extend([cell_id, text_id]);
                } else {
                    ensure_node(scene, glyph_id, NodeKind::Text);
                    scene.set_attr(glyph_id, "layout-w", "14");
                    scene.set_attr(glyph_id, "layout-h", "16");
                    scene.set_attr(glyph_id, "layout-shrink", "0");
                    scene.set_attr(glyph_id, "font-family", "Segoe Fluent Icons");
                    scene.set_attr(glyph_id, "font-size", "12");
                    scene.set_attr(
                        glyph_id,
                        "color",
                        if self.disabled {
                            &self.palette.disabled_text
                        } else {
                            &self.palette.text
                        },
                    );
                    scene.set_attr(glyph_id, "text-align", "center");
                    scene.set_attr(glyph_id, "text-wrap", "nowrap");
                    scene.set_attr(glyph_id, "a11y-hidden", "true");
                    scene.set_text(glyph_id, glyph);

                    if col.align == ColumnAlign::End {
                        scene.set_children(cell_id, &[glyph_id, text_id]);
                    } else {
                        scene.set_children(cell_id, &[text_id, glyph_id]);
                    }
                    next_synth.extend([cell_id, text_id, glyph_id]);
                }
                header_cells.push(cell_id);
                targets.insert(
                    cell_id,
                    CollectionTarget::GridHeader {
                        owner,
                        col_index: col_idx,
                    },
                );
            }
            scene.set_children(header_id, &header_cells);
            root_children.push(header_id);
            next_synth.push(header_id);
        }

        // 2. Virtualized scroll viewport.
        ensure_node(scene, scroll_id, NodeKind::Scroll);
        scene.set_attr(
            scroll_id,
            "scroll-axis",
            if has_hscroll { "both" } else { "y" },
        );
        scene.set_attr(scroll_id, "scrollbar-mode", "hidden");
        scene.set_attr(scroll_id, "layout-dir", "column");
        scene.set_attr(scroll_id, "layout-w", "100%");
        scene.set_attr(scroll_id, "layout-min-w", "0");
        match self.height_mode {
            CollectionHeightMode::Fill | CollectionHeightMode::Fixed(_) => {
                scene.set_attr(scroll_id, "layout-grow", "1");
                scene.set_attr(scroll_id, "layout-h", "auto");
                scene.set_attr(scroll_id, "layout-min-h", "0");
            }
            CollectionHeightMode::AutoRows => {
                scene.set_attr(scroll_id, "layout-grow", "0");
                scene.set_attr(scroll_id, "layout-h", &format!("{}", self.viewport_height));
            }
        }
        scene.set_attr(scroll_id, "clip", "true");
        scene.set_attr(
            scroll_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(scroll_id, "a11y-role", "generic");
        scene.set_attr(scroll_id, "a11y-actions", "focus");
        next_synth.push(scroll_id);
        targets.insert(scroll_id, CollectionTarget::GridScroll { owner });

        let mut scroll_children = Vec::with_capacity(window.materialized_count() + 2);

        if window.top_spacer_dip > 0.0 {
            let top_id = collection_synth_id(self.owner_wire_key, SLOT_TOP_SPACER);
            ensure_node(scene, top_id, NodeKind::Box);
            scene.set_attr(top_id, "layout-w", &row_track_w);
            scene.set_attr(top_id, "layout-h", &format!("{}", window.top_spacer_dip));
            scene.set_attr(top_id, "layout-shrink", "0");
            scene.set_attr(top_id, "a11y-role", "generic");
            scroll_children.push(top_id);
            next_synth.push(top_id);
        }

        let total_rows = self.rows.len();
        let total_cols = self.columns.len();

        for row_idx in window.visible_range() {
            let row = &self.rows[row_idx];
            let slot = self
                .row_key_slots
                .get(&row.key)
                .copied()
                .unwrap_or(row_idx as u32);
            let base = SLOT_ROW_BASE + u64::from(slot) * SLOT_ROW_STRIDE;
            let row_id = collection_synth_id(self.owner_wire_key, base);
            let row_hovered = self.hovered_row == Some(row_idx) && !self.disabled;
            let row_a11y_name = Self::row_a11y_name(row, row_idx);

            ensure_node(scene, row_id, NodeKind::Box);
            scene.set_attr(row_id, "layout-dir", "row");
            scene.set_attr(row_id, "layout-align", "stretch");
            scene.set_attr(row_id, "layout-w", &row_track_w);
            scene.set_attr(row_id, "layout-h", &format!("{row_h}"));
            scene.set_attr(row_id, "layout-shrink", "0");
            scene.set_attr(row_id, "layout-pad", row_pad);
            let base_row_fill = if row_hovered {
                &self.palette.row_hover
            } else if row_idx % 2 == 1 {
                &self.palette.row_alt_bg
            } else {
                &self.palette.row_bg
            };
            scene.set_attr(row_id, "fill", base_row_fill);
            scene.set_attr(row_id, "border-color", &self.palette.gridline);
            scene.set_attr(row_id, "border-width", "0,0,1,0");
            scene.set_attr(row_id, "a11y-role", "row");
            scene.set_attr(row_id, "a11y-name", &row_a11y_name);
            scene.set_attr(row_id, "a11y-row-index", &row_idx.to_string());
            scene.set_attr(row_id, "a11y-row-count", &total_rows.to_string());
            scene.set_attr(
                row_id,
                "a11y-stable-key",
                &crate::scene::uia_ext::virtual_row_stable_key(container_id, slot),
            );
            scene.set_attr(
                row_id,
                "a11y-disabled",
                if self.disabled { "true" } else { "false" },
            );
            if is_tree_grid {
                scene.set_attr(row_id, "a11y-level", &(row.depth + 1).to_string());
                if row.has_children {
                    scene.set_attr(
                        row_id,
                        "a11y-expanded",
                        if row.expanded { "true" } else { "false" },
                    );
                    scene.set_attr(
                        row_id,
                        "a11y-actions",
                        if self.disabled {
                            ""
                        } else {
                            "expand,collapse,focus"
                        },
                    );
                } else {
                    scene.set_attr(row_id, "a11y-expanded", "");
                    scene.set_attr(row_id, "a11y-actions", "");
                }
            } else {
                scene.set_attr(row_id, "a11y-level", "");
                scene.set_attr(row_id, "a11y-expanded", "");
                scene.set_attr(row_id, "a11y-actions", "");
            }

            let mut row_children = Vec::with_capacity(row.cells.len());
            next_synth.push(row_id);

            for (col_idx, cell) in row.cells.iter().enumerate() {
                let cell_id =
                    collection_synth_id(self.owner_wire_key, base + 1 + (col_idx as u64) * 2);
                let text_id =
                    collection_synth_id(self.owner_wire_key, base + 2 + (col_idx as u64) * 2);

                let in_selection = self.is_cell_selected(row_idx, &row.key, col_idx, sel_rect);
                let is_active = active_coord
                    .as_ref()
                    .is_some_and(|a| a.row_key == row.key && a.col == col_idx);
                let is_invalid = !cell.feedback.is_empty();
                let is_editing_here = match &self.editor {
                    GridEditorState::Open { coord, .. } => {
                        coord.row_key == row.key && coord.col == col_idx
                    }
                    GridEditorState::Closed => false,
                };
                let is_last = col_idx + 1 == total_cols;
                let col_opt = self.columns.get(col_idx);
                let align_str = col_opt.map_or("start", |c| c.align.as_text_align());
                let base_ink = if self.disabled {
                    &self.palette.disabled_text
                } else if is_invalid {
                    &self.palette.invalid_text
                } else if in_selection {
                    &self.palette.cell_selected_text
                } else {
                    &self.palette.text
                };
                let styled = if is_invalid {
                    ResolvedCellStyle {
                        text_color: self.palette.invalid_text.clone(),
                        font_weight: "400",
                        font_size: "14",
                        wrapper: CellWrapperKind::None,
                    }
                } else {
                    resolve_cell_style(
                        cell.tone,
                        cell.presentation,
                        !cell.value.is_empty(),
                        &CellPaletteContext {
                            dark,
                            high_contrast: hc,
                            disabled: self.disabled,
                            accent: &self.palette.cell_focus_border,
                            text: base_ink,
                            secondary_text: &self.palette.header_text,
                            disabled_text: &self.palette.disabled_text,
                        },
                    )
                };

                ensure_node(scene, cell_id, NodeKind::Box);
                if let Some(col) = col_opt {
                    apply_column_width_attrs(scene, cell_id, col.width, MIN_COLUMN_WIDTH_DIP);
                } else {
                    scene.set_attr(cell_id, "layout-grow", "1");
                    scene.set_attr(cell_id, "layout-shrink", "1");
                    scene.set_attr(cell_id, "layout-w", "0");
                    scene.set_attr(cell_id, "layout-min-w", "0");
                    scene.set_attr(cell_id, "clip", "true");
                }
                scene.set_attr(cell_id, "layout-dir", "row");
                scene.set_attr(cell_id, "layout-align", "center");
                scene.set_attr(cell_id, "layout-justify", align_str);
                let tree_indent = if is_tree_grid && col_idx == 0 {
                    (row.depth as f32) * TREE_INDENT_DIP
                } else {
                    0.0
                };
                scene.set_attr(
                    cell_id,
                    "layout-gap",
                    if is_tree_grid && col_idx == 0 {
                        "4"
                    } else {
                        "0"
                    },
                );
                let cell_pad = if is_editing_here {
                    format!("2,4,2,{}", 4.0 + tree_indent)
                } else if matches!(styled.wrapper, CellWrapperKind::Heat(_)) {
                    format!("2,3,2,{}", 3.0 + tree_indent)
                } else {
                    format!("0,6,0,{}", 6.0 + tree_indent)
                };
                scene.set_attr(cell_id, "layout-pad", &cell_pad);
                scene.set_attr(
                    cell_id,
                    "cursor",
                    if self.disabled { "default" } else { "pointer" },
                );
                scene.set_attr(
                    cell_id,
                    "focusable",
                    if self.disabled { "false" } else { "true" },
                );

                let cell_fill = if is_invalid {
                    self.palette.invalid_bg.clone()
                } else if in_selection {
                    effective_selected_fill(&self.palette.cell_selected_bg, dark, hc)
                } else {
                    String::new()
                };
                scene.set_attr(cell_id, "fill", &cell_fill);

                if is_invalid {
                    scene.set_attr(cell_id, "border-color", &self.palette.invalid_border);
                    scene.set_attr(cell_id, "border-width", "1");
                } else if is_active {
                    scene.set_attr(cell_id, "border-color", &self.palette.cell_focus_border);
                    scene.set_attr(cell_id, "border-width", "2");
                } else if !is_last {
                    scene.set_attr(cell_id, "border-color", &self.palette.gridline);
                    scene.set_attr(cell_id, "border-width", "0,1,0,0");
                } else {
                    scene.set_attr(cell_id, "border-width", "0");
                }

                let col_heading = col_opt.map_or("", |c| c.heading.as_str());
                let cell_a11y_name = if col_heading.is_empty() {
                    format!("Row {}, Column {}", row_idx + 1, col_idx + 1)
                } else {
                    format!("{col_heading}, Row {}", row_idx + 1)
                };
                scene.set_attr(cell_id, "a11y-role", "cell");
                scene.set_attr(cell_id, "a11y-name", &cell_a11y_name);
                scene.set_attr(cell_id, "a11y-row-index", &row_idx.to_string());
                scene.set_attr(cell_id, "a11y-col-index", &col_idx.to_string());
                scene.set_attr(cell_id, "a11y-row-count", &total_rows.to_string());
                scene.set_attr(cell_id, "a11y-col-count", &total_cols.to_string());
                scene.set_attr(
                    cell_id,
                    "a11y-stable-key",
                    &crate::scene::uia_ext::virtual_cell_stable_key(container_id, slot, col_idx),
                );
                scene.set_attr(
                    cell_id,
                    "a11y-selected",
                    if in_selection { "true" } else { "false" },
                );
                scene.set_attr(
                    cell_id,
                    "a11y-read-only",
                    if cell.editable { "false" } else { "true" },
                );
                scene.set_attr(
                    cell_id,
                    "a11y-invalid",
                    if is_invalid { "true" } else { "false" },
                );
                scene.set_attr(cell_id, "a11y-description", &cell.feedback);
                let cell_coord = GridCoord::new(&row.key, col_idx);
                if let Some((seq, text)) = self.cell_feedback_announce.get(&cell_coord)
                    && !text.is_empty()
                {
                    let announce =
                        format!("{seq}|assertive|action-aborted|roc.grid.validation|{text}");
                    scene.set_attr(cell_id, "a11y-announce", &announce);
                } else {
                    scene.set_attr(cell_id, "a11y-announce", "");
                }
                scene.set_attr(cell_id, "a11y-value-text", &cell.value);
                scene.set_attr(
                    cell_id,
                    "a11y-disabled",
                    if self.disabled { "true" } else { "false" },
                );
                scene.set_attr(
                    cell_id,
                    "a11y-actions",
                    if self.disabled {
                        ""
                    } else if cell.editable {
                        "select,add-to-selection,remove-from-selection,focus,click,set-value"
                    } else {
                        "select,add-to-selection,remove-from-selection,focus,click"
                    },
                );

                if is_editing_here && let GridEditorState::Open { draft, .. } = &self.editor {
                    let editor_id = self.inline_editor_node_id();
                    let editor_a11y_name = if col_heading.is_empty() {
                        cell_a11y_name.as_str()
                    } else {
                        col_heading
                    };
                    ensure_node(scene, editor_id, NodeKind::TextEdit);
                    scene.set_attr(editor_id, "layout-grow", "1");
                    scene.set_attr(editor_id, "layout-min-w", "0");
                    scene.set_attr(
                        editor_id,
                        "layout-h",
                        &format!("{}", (row_h - 4.0).max(20.0)),
                    );
                    scene.set_attr(editor_id, "layout-pad", "2,6,2,6");
                    scene.set_attr(editor_id, "fill", &self.palette.editor_bg);
                    scene.set_attr(editor_id, "border-color", &self.palette.editor_accent);
                    scene.set_attr(editor_id, "border-width", "1,1,2,1");
                    scene.set_attr(editor_id, "radius", "2");
                    scene.set_attr(editor_id, "font-family", &self.palette.font_family);
                    scene.set_attr(editor_id, "font-size", "14");
                    scene.set_attr(editor_id, "color", &self.palette.text);
                    scene.set_attr(editor_id, "value", draft);
                    scene.set_attr(editor_id, "focusable", "true");
                    scene.set_attr(editor_id, "a11y-name", editor_a11y_name);
                    scene.set_attr(editor_id, "a11y-description", &cell.feedback);
                    scene.set_attr(
                        editor_id,
                        "a11y-invalid",
                        if is_invalid { "true" } else { "false" },
                    );
                    scene.set_children(cell_id, &[editor_id]);
                    next_synth.extend([cell_id, editor_id]);
                    targets.insert(editor_id, CollectionTarget::GridEditor { owner });
                } else {
                    let leading_child = if is_tree_grid && col_idx == 0 {
                        let chev_box_id = collection_synth_id(
                            self.owner_wire_key,
                            base + SLOT_GRID_ROW_CHEVRON_BOX,
                        );
                        let chev_text_id = collection_synth_id(
                            self.owner_wire_key,
                            base + SLOT_GRID_ROW_CHEVRON_TEXT,
                        );
                        ensure_node(scene, chev_box_id, NodeKind::Box);
                        scene.set_attr(
                            chev_box_id,
                            "layout-w",
                            &format!("{TREE_CHEVRON_SIZE_DIP}"),
                        );
                        scene.set_attr(
                            chev_box_id,
                            "layout-h",
                            &format!("{TREE_CHEVRON_SIZE_DIP}"),
                        );
                        scene.set_attr(chev_box_id, "layout-align", "center");
                        scene.set_attr(chev_box_id, "layout-justify", "center");
                        scene.set_attr(chev_box_id, "layout-shrink", "0");
                        scene.set_attr(
                            chev_box_id,
                            "cursor",
                            if !self.disabled && row.has_children {
                                "pointer"
                            } else {
                                "default"
                            },
                        );
                        scene.set_attr(chev_box_id, "a11y-role", "generic");
                        scene.set_attr(chev_box_id, "a11y-hidden", "true");

                        ensure_node(scene, chev_text_id, NodeKind::Text);
                        scene.set_attr(chev_text_id, "font-family", "Segoe Fluent Icons");
                        scene.set_attr(chev_text_id, "font-size", "12");
                        scene.set_attr(
                            chev_text_id,
                            "color",
                            if self.disabled {
                                &self.palette.disabled_text
                            } else {
                                &self.palette.text
                            },
                        );
                        scene.set_attr(chev_text_id, "text-align", "center");
                        scene.set_attr(chev_text_id, "text-wrap", "nowrap");
                        scene.set_attr(chev_text_id, "a11y-hidden", "true");
                        let chev_glyph = if !row.has_children {
                            ""
                        } else if row.expanded {
                            "\u{E70D}"
                        } else {
                            "\u{E76C}"
                        };
                        scene.set_text(chev_text_id, chev_glyph);
                        scene.set_children(chev_box_id, &[chev_text_id]);
                        next_synth.extend([chev_box_id, chev_text_id]);
                        if row.has_children {
                            targets.insert(
                                chev_box_id,
                                CollectionTarget::GridRowChevron {
                                    owner,
                                    row_index: row_idx,
                                },
                            );
                        }
                        Some(chev_box_id)
                    } else {
                        None
                    };
                    project_styled_cell_content(
                        scene,
                        &StyledCellSpec {
                            owner_wire_key: self.owner_wire_key,
                            row_slot_index: slot as usize,
                            col_index: col_idx,
                            cell_box_id: cell_id,
                            cell_text_id: text_id,
                            leading_child,
                            text: &cell.value,
                            font_family: &self.palette.font_family,
                            align_str,
                            tabular: col_opt.is_some_and(|c| c.tabular),
                        },
                        &styled,
                        &mut next_synth,
                    );
                }

                row_children.push(cell_id);
                targets.insert(
                    cell_id,
                    CollectionTarget::GridCell {
                        owner,
                        row_index: row_idx,
                        col_index: col_idx,
                    },
                );
            }

            scene.set_children(row_id, &row_children);
            scroll_children.push(row_id);
        }

        if window.bottom_spacer_dip > 0.0 {
            let bot_id = collection_synth_id(self.owner_wire_key, SLOT_BOTTOM_SPACER);
            ensure_node(scene, bot_id, NodeKind::Box);
            scene.set_attr(bot_id, "layout-w", &row_track_w);
            scene.set_attr(bot_id, "layout-h", &format!("{}", window.bottom_spacer_dip));
            scene.set_attr(bot_id, "layout-shrink", "0");
            scene.set_attr(bot_id, "a11y-role", "generic");
            scroll_children.push(bot_id);
            next_synth.push(bot_id);
        }

        scene.set_children(scroll_id, &scroll_children);
        root_children.push(scroll_id);

        let thumb_color = scrollbar_thumb_color(dark, hc, &self.palette.text);
        if has_vscroll {
            let header_offset = if self.columns.is_empty() {
                0.0
            } else {
                GRID_HEADER_HEIGHT_DIP
            };
            let vthumb_id = project_vertical_scrollbar(
                scene,
                self.owner_wire_key,
                header_offset,
                self.viewport_height,
                window.total_height_dip,
                window.clamped_scroll_y,
                &thumb_color,
            );
            root_children.push(vthumb_id);
            next_synth.push(vthumb_id);
        }
        if has_hscroll {
            let (htrack_id, hthumb_id) = project_horizontal_scrollbar(
                scene,
                self.owner_wire_key,
                HorizontalScrollbarSpec {
                    viewport_width_dip: view_w,
                    total_width_dip: total_cols_w + left_gutter + vscroll_gutter,
                    scroll_x_dip: scroll_x,
                    has_vscroll,
                    thumb_color: &thumb_color,
                    divider_color: &self.palette.gridline,
                },
            );
            root_children.push(htrack_id);
            next_synth.extend([htrack_id, hthumb_id]);
        }

        scene.set_children(container_id, &root_children);
        if has_label {
            let label_id = collection_synth_id(self.owner_wire_key, SLOT_LABEL);
            ensure_collection_label(
                scene,
                label_id,
                &self.visible_label,
                &self.palette.font_family,
                if self.disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.text
                },
            );
            next_synth.push(label_id);
            scene.set_children(owner, &[label_id, container_id]);
        }
        reconcile_synth_nodes(scene, targets, &mut self.synth_nodes, next_synth);
        if editor_was_focused && self.is_editing() && scene.focused() != Some(editor_id) {
            let _ = scene.set_focus(Some(editor_id));
        }
    }
}

// =============================================================================
// Shared Internal Helpers
// =============================================================================

fn ensure_collection_label(
    scene: &mut Scene,
    label_id: NodeId,
    text: &str,
    font_family: &str,
    color: &str,
) {
    ensure_node(scene, label_id, NodeKind::Text);
    scene.set_attr(label_id, "layout-w", "100%");
    scene.set_attr(label_id, "layout-shrink", "0");
    scene.set_attr(label_id, "font-family", font_family);
    scene.set_attr(label_id, "font-size", "14");
    scene.set_attr(label_id, "color", color);
    scene.set_attr(label_id, "text-wrap", "nowrap");
    scene.set_text(label_id, text);
}

fn ensure_node(scene: &mut Scene, id: NodeId, kind: NodeKind) {
    if scene.node(id).is_none_or(|n| n.kind != kind) {
        scene.create_node(id, kind);
    }
}

fn pick_theme_attr_with_tokens(
    owner_node: &WireNode,
    theme_node: Option<&WireNode>,
    name: &str,
    default: &str,
    tokens: &SceneTokens,
) -> (String, bool) {
    let resolve = |raw: &str| -> String {
        if raw.starts_with('@')
            && let Some(hex) = tokens.resolve_color(raw)
        {
            return hex;
        }
        raw.to_owned()
    };
    if let Some(v) = theme_node
        .and_then(|t| t.attr(name))
        .filter(|s| !s.is_empty())
    {
        return (resolve(v), true);
    }
    if let Some(v) = owner_node.attr(name).filter(|s| !s.is_empty()) {
        return (resolve(v), true);
    }
    (default.to_owned(), false)
}

fn wire_node_text(tree: &WireTree, node_key: WireKey) -> String {
    let mut out = String::new();
    for &cid in &tree.node(node_key).children {
        if tree.contains(cid) {
            let child = tree.node(cid);
            if matches!(child.kind, WireKind::Text) {
                out.push_str(&child.text);
            }
        }
    }
    out
}

fn apply_column_width_attrs(scene: &mut Scene, id: NodeId, width: ColumnWidth, min_width: u32) {
    let min_dip = min_width.max(MIN_COLUMN_WIDTH_DIP);
    scene.set_attr(id, "clip", "true");
    match width {
        ColumnWidth::Auto => {
            let w = DEFAULT_COLUMN_WIDTH_DIP.max(min_dip);
            scene.set_attr(id, "layout-w", &format!("{w}"));
            scene.set_attr(id, "layout-min-w", &format!("{w}"));
            scene.set_attr(id, "layout-grow", "0");
            scene.set_attr(id, "layout-shrink", "0");
        }
        ColumnWidth::Fixed(dip) => {
            let w = dip.max(min_dip);
            scene.set_attr(id, "layout-w", &format!("{w}"));
            scene.set_attr(id, "layout-min-w", &format!("{w}"));
            scene.set_attr(id, "layout-grow", "0");
            scene.set_attr(id, "layout-shrink", "0");
        }
        ColumnWidth::Fill => {
            scene.set_attr(id, "layout-w", &format!("{min_dip}"));
            scene.set_attr(id, "layout-min-w", &format!("{min_dip}"));
            scene.set_attr(id, "layout-grow", "1");
            scene.set_attr(id, "layout-shrink", "1");
        }
        ColumnWidth::Weighted(weight) => {
            scene.set_attr(id, "layout-w", &format!("{min_dip}"));
            scene.set_attr(id, "layout-min-w", &format!("{min_dip}"));
            scene.set_attr(id, "layout-grow", &format!("{}", weight.max(1)));
            scene.set_attr(id, "layout-shrink", "1");
        }
    }
}

struct CellPaletteContext<'a> {
    dark: bool,
    high_contrast: bool,
    disabled: bool,
    accent: &'a str,
    text: &'a str,
    secondary_text: &'a str,
    disabled_text: &'a str,
}

enum CellWrapperKind {
    None,
    Pill(String),
    Heat(String),
}

struct ResolvedCellStyle {
    text_color: String,
    font_weight: &'static str,
    font_size: &'static str,
    wrapper: CellWrapperKind,
}

struct StyledCellSpec<'a> {
    owner_wire_key: WireKey,
    row_slot_index: usize,
    col_index: usize,
    cell_box_id: NodeId,
    cell_text_id: NodeId,
    leading_child: Option<NodeId>,
    text: &'a str,
    font_family: &'a str,
    align_str: &'a str,
    tabular: bool,
}

fn parse_hex_rgba(hex: &str) -> Option<(u8, u8, u8, u8)> {
    let s = hex.trim().strip_prefix('#')?;
    match s.len() {
        6 => Some((
            u8::from_str_radix(&s[0..2], 16).ok()?,
            u8::from_str_radix(&s[2..4], 16).ok()?,
            u8::from_str_radix(&s[4..6], 16).ok()?,
            255,
        )),
        8 => Some((
            u8::from_str_radix(&s[0..2], 16).ok()?,
            u8::from_str_radix(&s[2..4], 16).ok()?,
            u8::from_str_radix(&s[4..6], 16).ok()?,
            u8::from_str_radix(&s[6..8], 16).ok()?,
        )),
        _ => None,
    }
}

fn format_hex_rgba(r: u8, g: u8, b: u8, a: u8) -> String {
    format!("#{r:02X}{g:02X}{b:02X}{a:02X}")
}

fn relative_luma(r: u8, g: u8, b: u8) -> u8 {
    (((u32::from(r) * 77) + (u32::from(g) * 150) + (u32::from(b) * 29)) >> 8) as u8
}

fn blend_rgb(fg: (u8, u8, u8), bg: (u8, u8, u8), alpha: f32) -> (u8, u8, u8) {
    let a = alpha.clamp(0.0, 1.0);
    let inv = 1.0 - a;
    let mix = |f: u8, b: u8| -> u8 {
        (f32::from(f) * a + f32::from(b) * inv)
            .round()
            .clamp(0.0, 255.0) as u8
    };
    (mix(fg.0, bg.0), mix(fg.1, bg.1), mix(fg.2, bg.2))
}

fn is_dark_palette(text_hex: &str, bg_hex: &str) -> bool {
    if let Some((r, g, b, a)) = parse_hex_rgba(text_hex)
        && a > 0
    {
        return relative_luma(r, g, b) > 128;
    }
    if let Some((r, g, b, a)) = parse_hex_rgba(bg_hex)
        && a >= 128
    {
        return relative_luma(r, g, b) < 128;
    }
    false
}

fn accent_ink_rgb(accent: (u8, u8, u8), dark: bool) -> (u8, u8, u8) {
    let luma = relative_luma(accent.0, accent.1, accent.2);
    if dark {
        if luma < 165 {
            blend_rgb((255, 255, 255), accent, 0.38)
        } else {
            accent
        }
    } else if luma > 135 {
        blend_rgb((0, 0, 0), accent, 0.25)
    } else {
        accent
    }
}

fn effective_card_bg(
    raw_bg: &str,
    dark: bool,
    high_contrast: bool,
    light_fallback: &str,
) -> String {
    if high_contrast {
        return raw_bg.to_owned();
    }
    match parse_hex_rgba(raw_bg) {
        Some((0, 0, 0, _)) => {
            if dark {
                "#20222AFF".to_owned()
            } else {
                light_fallback.to_owned()
            }
        }
        Some((_, _, _, a)) if a >= 0x18 => raw_bg.to_owned(),
        _ => {
            if dark {
                "#20222AFF".to_owned()
            } else {
                light_fallback.to_owned()
            }
        }
    }
}

fn effective_card_border(raw_border: &str, dark: bool, high_contrast: bool) -> String {
    if high_contrast {
        return raw_border.to_owned();
    }
    match parse_hex_rgba(raw_border) {
        Some((_, _, _, a)) if a > 0 => raw_border.to_owned(),
        _ => {
            if dark {
                "#FFFFFF18".to_owned()
            } else {
                "#00000014".to_owned()
            }
        }
    }
}

fn effective_header_bg(raw_header_bg: &str, dark: bool, high_contrast: bool) -> String {
    if high_contrast {
        return raw_header_bg.to_owned();
    }
    match parse_hex_rgba(raw_header_bg) {
        Some((_, _, _, a)) if a >= 0x10 => raw_header_bg.to_owned(),
        _ => {
            if dark {
                "#262832FF".to_owned()
            } else {
                "#F6F6F9FF".to_owned()
            }
        }
    }
}

fn effective_selected_fill(raw_selected: &str, dark: bool, high_contrast: bool) -> String {
    if high_contrast {
        return raw_selected.to_owned();
    }
    match parse_hex_rgba(raw_selected) {
        Some((_, _, _, a)) if a >= 0x0C => raw_selected.to_owned(),
        _ => {
            if dark {
                "#FFFFFF14".to_owned()
            } else {
                "#0000000E".to_owned()
            }
        }
    }
}

fn scrollbar_thumb_color(dark: bool, high_contrast: bool, text_hex: &str) -> String {
    if high_contrast {
        text_hex.to_owned()
    } else if dark {
        "#FFFFFF59".to_owned()
    } else {
        "#0000004D".to_owned()
    }
}

fn resolve_cell_style(
    tone: CellTone,
    presentation: CellPresentation,
    has_text: bool,
    ctx: &CellPaletteContext<'_>,
) -> ResolvedCellStyle {
    if ctx.disabled {
        return ResolvedCellStyle {
            text_color: ctx.disabled_text.to_owned(),
            font_weight: "400",
            font_size: "14",
            wrapper: CellWrapperKind::None,
        };
    }
    if ctx.high_contrast {
        return ResolvedCellStyle {
            text_color: ctx.text.to_owned(),
            font_weight: "400",
            font_size: "14",
            wrapper: CellWrapperKind::None,
        };
    }

    let accent_rgb = parse_hex_rgba(ctx.accent)
        .map(|(r, g, b, _)| (r, g, b))
        .unwrap_or((0x00, 0x5F, 0xB8));
    let surface_rgb = if ctx.dark {
        (0x28, 0x28, 0x28)
    } else {
        (0xFF, 0xFF, 0xFF)
    };

    match presentation {
        CellPresentation::Plain => {
            let text_color = match tone {
                CellTone::Primary => ctx.text.to_owned(),
                CellTone::Secondary => ctx.secondary_text.to_owned(),
                CellTone::Accent => {
                    let (r, g, b) = accent_ink_rgb(accent_rgb, ctx.dark);
                    format_hex_rgba(r, g, b, 255)
                }
                CellTone::Positive => {
                    if ctx.dark {
                        "#6CCB5FFF".to_owned()
                    } else {
                        "#0F7B0FFF".to_owned()
                    }
                }
                CellTone::Warning => {
                    if ctx.dark {
                        "#FCE100FF".to_owned()
                    } else {
                        "#9D5D00FF".to_owned()
                    }
                }
                CellTone::Critical => {
                    if ctx.dark {
                        "#FF99A4FF".to_owned()
                    } else {
                        "#C42B1CFF".to_owned()
                    }
                }
            };
            ResolvedCellStyle {
                text_color,
                font_weight: "400",
                font_size: "14",
                wrapper: CellWrapperKind::None,
            }
        }
        CellPresentation::Pill if !has_text => ResolvedCellStyle {
            text_color: ctx.text.to_owned(),
            font_weight: "400",
            font_size: "14",
            wrapper: CellWrapperKind::None,
        },
        CellPresentation::Pill => {
            let (fill, text_color) = match tone {
                CellTone::Accent => {
                    let alpha = if ctx.dark { 0.24 } else { 0.14 };
                    let (fr, fg, fb) = blend_rgb(accent_rgb, surface_rgb, alpha);
                    let (tr, tg, tb) = accent_ink_rgb(accent_rgb, ctx.dark);
                    (
                        format_hex_rgba(fr, fg, fb, 255),
                        format_hex_rgba(tr, tg, tb, 255),
                    )
                }
                CellTone::Positive => {
                    if ctx.dark {
                        ("#1F3A22FF".to_owned(), "#6CCB5FFF".to_owned())
                    } else {
                        ("#DFF6DDFF".to_owned(), "#0F7B0FFF".to_owned())
                    }
                }
                CellTone::Warning => {
                    if ctx.dark {
                        ("#433519FF".to_owned(), "#FCE100FF".to_owned())
                    } else {
                        ("#FFF4CEFF".to_owned(), "#8A4F00FF".to_owned())
                    }
                }
                CellTone::Critical => {
                    if ctx.dark {
                        ("#442726FF".to_owned(), "#FF99A4FF".to_owned())
                    } else {
                        ("#FDE7E9FF".to_owned(), "#C42B1CFF".to_owned())
                    }
                }
                CellTone::Secondary | CellTone::Primary => {
                    if ctx.dark {
                        ("#333333FF".to_owned(), "#D4D4D4FF".to_owned())
                    } else {
                        ("#ECECEFFF".to_owned(), "#52525BFF".to_owned())
                    }
                }
            };
            ResolvedCellStyle {
                text_color,
                font_weight: "600",
                font_size: "12",
                wrapper: CellWrapperKind::Pill(fill),
            }
        }
        CellPresentation::Heat(level) => {
            let idx = (level.clamp(1, 6) - 1) as usize;
            const LIGHT_ALPHAS: [f32; 6] = [0.12, 0.22, 0.34, 0.48, 0.64, 0.94];
            const DARK_ALPHAS: [f32; 6] = [0.14, 0.24, 0.36, 0.48, 0.64, 0.80];
            let alpha = if ctx.dark {
                DARK_ALPHAS[idx]
            } else {
                LIGHT_ALPHAS[idx]
            };
            let (r, g, b) = blend_rgb(accent_rgb, surface_rgb, alpha);
            let fill = format_hex_rgba(r, g, b, 255);
            let text_color = heat_ink_for_fill(r, g, b);
            ResolvedCellStyle {
                text_color,
                font_weight: if level >= 5 { "600" } else { "400" },
                font_size: "13",
                wrapper: CellWrapperKind::Heat(fill),
            }
        }
    }
}

fn project_styled_cell_content(
    scene: &mut Scene,
    spec: &StyledCellSpec<'_>,
    styled: &ResolvedCellStyle,
    next_synth: &mut Vec<NodeId>,
) {
    ensure_node(scene, spec.cell_text_id, NodeKind::Text);
    scene.set_attr(spec.cell_text_id, "layout-w", "auto");
    scene.set_attr(spec.cell_text_id, "layout-grow", "0");
    scene.set_attr(spec.cell_text_id, "layout-shrink", "1");
    scene.set_attr(spec.cell_text_id, "layout-min-w", "0");
    scene.set_attr(spec.cell_text_id, "layout-max-w", "100%");
    scene.set_attr(spec.cell_text_id, "font-family", spec.font_family);
    scene.set_attr(spec.cell_text_id, "font-size", styled.font_size);
    scene.set_attr(spec.cell_text_id, "font-weight", styled.font_weight);
    scene.set_attr(spec.cell_text_id, "color", &styled.text_color);
    scene.set_attr(spec.cell_text_id, "text-align", spec.align_str);
    scene.set_attr(spec.cell_text_id, "text-wrap", "ellipsis");
    scene.set_attr(
        spec.cell_text_id,
        "text-tabular",
        if spec.tabular { "true" } else { "false" },
    );
    scene.set_text(spec.cell_text_id, spec.text);

    match &styled.wrapper {
        CellWrapperKind::None => {
            if let Some(lead) = spec.leading_child {
                scene.set_children(spec.cell_box_id, &[lead, spec.cell_text_id]);
            } else {
                scene.set_children(spec.cell_box_id, &[spec.cell_text_id]);
            }
            next_synth.extend([spec.cell_box_id, spec.cell_text_id]);
        }
        CellWrapperKind::Pill(fill) => {
            let pill_slot = SLOT_CELL_PILL_BASE
                + (spec.row_slot_index as u64) * SLOT_CELL_PILL_ROW_STRIDE
                + (spec.col_index as u64);
            let pill_box_id = collection_synth_id(spec.owner_wire_key, pill_slot);
            ensure_node(scene, pill_box_id, NodeKind::Box);
            scene.set_attr(pill_box_id, "layout-dir", "row");
            scene.set_attr(pill_box_id, "layout-align", "center");
            scene.set_attr(pill_box_id, "layout-justify", spec.align_str);
            scene.set_attr(pill_box_id, "layout-w", "auto");
            scene.set_attr(pill_box_id, "layout-h", "auto");
            scene.set_attr(pill_box_id, "layout-grow", "0");
            scene.set_attr(pill_box_id, "layout-shrink", "1");
            scene.set_attr(pill_box_id, "layout-min-w", "0");
            scene.set_attr(pill_box_id, "layout-max-w", "100%");
            scene.set_attr(pill_box_id, "layout-pad", "2,6,2,6");
            scene.set_attr(pill_box_id, "radius", "4");
            scene.set_attr(pill_box_id, "clip", "true");
            scene.set_attr(pill_box_id, "fill", fill);
            scene.set_attr(pill_box_id, "a11y-role", "generic");
            scene.set_children(pill_box_id, &[spec.cell_text_id]);
            if let Some(lead) = spec.leading_child {
                scene.set_children(spec.cell_box_id, &[lead, pill_box_id]);
            } else {
                scene.set_children(spec.cell_box_id, &[pill_box_id]);
            }
            next_synth.extend([spec.cell_box_id, pill_box_id, spec.cell_text_id]);
        }
        CellWrapperKind::Heat(fill) => {
            let heat_slot = SLOT_CELL_PILL_BASE
                + (spec.row_slot_index as u64) * SLOT_CELL_PILL_ROW_STRIDE
                + (spec.col_index as u64);
            let heat_box_id = collection_synth_id(spec.owner_wire_key, heat_slot);
            ensure_node(scene, heat_box_id, NodeKind::Box);
            scene.set_attr(heat_box_id, "layout-dir", "row");
            scene.set_attr(heat_box_id, "layout-align", "center");
            scene.set_attr(heat_box_id, "layout-justify", spec.align_str);
            scene.set_attr(heat_box_id, "layout-w", "100%");
            scene.set_attr(heat_box_id, "layout-h", "100%");
            scene.set_attr(heat_box_id, "layout-grow", "1");
            scene.set_attr(heat_box_id, "layout-shrink", "1");
            scene.set_attr(heat_box_id, "layout-min-w", "0");
            scene.set_attr(heat_box_id, "layout-max-w", "100%");
            scene.set_attr(heat_box_id, "layout-pad", "0,6,0,6");
            scene.set_attr(heat_box_id, "radius", "3");
            scene.set_attr(heat_box_id, "clip", "true");
            scene.set_attr(heat_box_id, "fill", fill);
            scene.set_attr(heat_box_id, "a11y-role", "generic");
            scene.set_children(heat_box_id, &[spec.cell_text_id]);
            if let Some(lead) = spec.leading_child {
                scene.set_children(spec.cell_box_id, &[lead, heat_box_id]);
            } else {
                scene.set_children(spec.cell_box_id, &[heat_box_id]);
            }
            next_synth.extend([spec.cell_box_id, heat_box_id, spec.cell_text_id]);
        }
    }
}

fn parse_icon_glyph(raw: &str) -> Option<char> {
    let trimmed = raw.trim();
    let hex = trimmed
        .strip_prefix("glyph:")
        .or_else(|| trimmed.strip_prefix("GLYPH:"))?
        .trim();
    if hex.is_empty() || hex.len() > 8 {
        return None;
    }
    let code = u32::from_str_radix(hex, 16).ok()?;
    if code < 0x20 {
        return None;
    }
    char::from_u32(code)
}

fn tree_icon_color(
    ch: char,
    disabled: bool,
    dark: bool,
    high_contrast: bool,
    text_color: &str,
    disabled_text: &str,
) -> String {
    if disabled {
        return disabled_text.to_owned();
    }
    if high_contrast {
        return text_color.to_owned();
    }
    match ch {
        '\u{E7BA}' => {
            if dark {
                "#FCE100FF".to_owned()
            } else {
                "#9D5D00FF".to_owned()
            }
        }
        '\u{E783}' => {
            if dark {
                "#FF99A4FF".to_owned()
            } else {
                "#C42B1CFF".to_owned()
            }
        }
        _ => text_color.to_owned(),
    }
}

fn total_list_columns_width(columns: &[ListColumn]) -> f32 {
    columns
        .iter()
        .map(|col| {
            let min_dip = col.min_width.max(MIN_COLUMN_WIDTH_DIP);
            match col.width {
                ColumnWidth::Auto => DEFAULT_COLUMN_WIDTH_DIP.max(min_dip) as f32,
                ColumnWidth::Fixed(dip) => dip.max(min_dip) as f32,
                ColumnWidth::Fill | ColumnWidth::Weighted(_) => min_dip as f32,
            }
        })
        .sum()
}

fn total_grid_columns_width(columns: &[GridColumn]) -> f32 {
    columns
        .iter()
        .map(|col| match col.width {
            ColumnWidth::Auto => DEFAULT_COLUMN_WIDTH_DIP.max(MIN_COLUMN_WIDTH_DIP) as f32,
            ColumnWidth::Fixed(dip) => dip.max(MIN_COLUMN_WIDTH_DIP) as f32,
            ColumnWidth::Fill | ColumnWidth::Weighted(_) => MIN_COLUMN_WIDTH_DIP as f32,
        })
        .sum()
}

fn resolve_viewport_width(
    scene: &Scene,
    scroll_id: NodeId,
    container_id: NodeId,
    stored_w: f32,
) -> f32 {
    scene
        .node(scroll_id)
        .map(|n| n.abs_rect.width() as f32)
        .filter(|&w| w > 1.0)
        .or_else(|| {
            scene
                .node(container_id)
                .map(|n| n.abs_rect.width() as f32)
                .filter(|&w| w > 1.0)
        })
        .or_else(|| (stored_w > 1.0).then_some(stored_w))
        .or_else(|| {
            let (vw, _) = scene.viewport();
            (vw > 1.0).then_some(vw)
        })
        .unwrap_or(0.0)
}

fn project_vertical_scrollbar(
    scene: &mut Scene,
    owner_wire_key: WireKey,
    header_offset_dip: f32,
    viewport_height_dip: f32,
    total_height_dip: f32,
    scroll_y_dip: f32,
    thumb_color: &str,
) -> NodeId {
    let thumb_id = collection_synth_id(owner_wire_key, SLOT_VSCROLL_THUMB);
    let inset = if viewport_height_dip < 16.0 { 2.0 } else { 4.0 };
    let track_h = (viewport_height_dip - inset * 2.0).max(4.0);
    let visible_ratio = (viewport_height_dip / total_height_dip).clamp(0.0, 1.0);
    let thumb_h = (track_h * visible_ratio).clamp(24.0_f32.min(track_h), track_h);
    let max_scroll = (total_height_dip - viewport_height_dip).max(1.0);
    let scroll_frac = (scroll_y_dip / max_scroll).clamp(0.0, 1.0);
    let thumb_top = header_offset_dip + inset + scroll_frac * (track_h - thumb_h).max(0.0);

    ensure_node(scene, thumb_id, NodeKind::Box);
    scene.set_attr(thumb_id, "layout-pos", "absolute");
    scene.set_attr(thumb_id, "layout-inset", &format!("{thumb_top:.1},4,,"));
    scene.set_attr(thumb_id, "layout-w", "4");
    scene.set_attr(thumb_id, "layout-h", &format!("{thumb_h:.1}"));
    scene.set_attr(thumb_id, "radius", "2");
    scene.set_attr(thumb_id, "fill", thumb_color);
    scene.set_attr(thumb_id, "pick", "none");
    scene.set_attr(thumb_id, "a11y-hidden", "true");
    scene.set_attr(thumb_id, "a11y-role", "generic");
    thumb_id
}

struct HorizontalScrollbarSpec<'a> {
    viewport_width_dip: f32,
    total_width_dip: f32,
    scroll_x_dip: f32,
    has_vscroll: bool,
    thumb_color: &'a str,
    divider_color: &'a str,
}

fn project_horizontal_scrollbar(
    scene: &mut Scene,
    owner_wire_key: WireKey,
    spec: HorizontalScrollbarSpec<'_>,
) -> (NodeId, NodeId) {
    let track_id = collection_synth_id(owner_wire_key, SLOT_HSCROLL_TRACK);
    let thumb_id = collection_synth_id(owner_wire_key, SLOT_HSCROLL_THUMB);
    let right_reserve = if spec.has_vscroll { 12.0 } else { 4.0 };
    let track_w = (spec.viewport_width_dip - 4.0 - right_reserve).max(24.0);
    let visible_ratio = (spec.viewport_width_dip / spec.total_width_dip).clamp(0.0, 1.0);
    let thumb_w = (track_w * visible_ratio).clamp(24.0_f32.min(track_w), track_w);
    let max_scroll = (spec.total_width_dip - spec.viewport_width_dip).max(1.0);
    let scroll_frac = (spec.scroll_x_dip / max_scroll).clamp(0.0, 1.0);
    let thumb_left = 4.0 + scroll_frac * (track_w - thumb_w).max(0.0);

    ensure_node(scene, track_id, NodeKind::Box);
    scene.set_attr(track_id, "layout-dir", "row");
    scene.set_attr(track_id, "layout-w", "100%");
    scene.set_attr(track_id, "layout-h", &format!("{HSCROLL_TRACK_HEIGHT_DIP}"));
    scene.set_attr(track_id, "layout-shrink", "0");
    scene.set_attr(track_id, "border-color", spec.divider_color);
    scene.set_attr(track_id, "border-width", "1,0,0,0");
    scene.set_attr(track_id, "clip", "true");
    scene.set_attr(track_id, "pick", "none");
    scene.set_attr(track_id, "a11y-hidden", "true");
    scene.set_attr(track_id, "a11y-role", "generic");

    ensure_node(scene, thumb_id, NodeKind::Box);
    scene.set_attr(thumb_id, "layout-pos", "absolute");
    scene.set_attr(thumb_id, "layout-inset", &format!("3,,,{thumb_left:.1}"));
    scene.set_attr(thumb_id, "layout-w", &format!("{thumb_w:.1}"));
    scene.set_attr(thumb_id, "layout-h", "4");
    scene.set_attr(thumb_id, "radius", "2");
    scene.set_attr(thumb_id, "fill", spec.thumb_color);
    scene.set_attr(thumb_id, "pick", "none");
    scene.set_attr(thumb_id, "a11y-hidden", "true");
    scene.set_attr(thumb_id, "a11y-role", "generic");

    scene.set_children(track_id, &[thumb_id]);
    (track_id, thumb_id)
}

fn reconcile_synth_nodes(
    scene: &mut Scene,
    targets: &mut HashMap<NodeId, CollectionTarget>,
    prev_synth: &mut Vec<NodeId>,
    next_synth: Vec<NodeId>,
) {
    let keep: HashSet<NodeId> = next_synth.iter().copied().collect();
    for old_id in prev_synth.iter() {
        if !keep.contains(old_id) {
            targets.remove(old_id);
            scene.remove_node(*old_id);
        }
    }
    *prev_synth = next_synth;
}

/// Pick high-contrast foreground ink (`#FFFFFFFF`, `#18181BFF`, or `#000000FF`)
/// for a `Heat1..Heat6` cell fill using exact WCAG 2.1 relative luminance so
/// every heat level guarantees `>= 4.5:1` AA contrast on every accent color.
fn heat_ink_for_fill(r: u8, g: u8, b: u8) -> String {
    use super::system_facts::Rgba;
    let fill = Rgba::rgb(r, g, b);
    let white = Rgba::rgb(0xFF, 0xFF, 0xFF);
    let near_black = Rgba::rgb(0x18, 0x18, 0x1B);
    let white_cr = super::tokens::contrast_ratio(white, fill);
    let near_black_cr = super::tokens::contrast_ratio(near_black, fill);
    if white_cr >= near_black_cr {
        if white_cr >= 4.5 {
            "#FFFFFFFF".to_owned()
        } else {
            "#000000FF".to_owned()
        }
    } else if near_black_cr >= 4.5 {
        "#18181BFF".to_owned()
    } else {
        "#000000FF".to_owned()
    }
}

fn tsv_safe(value: &str) -> String {
    value.replace("\r\n", " ").replace(['\r', '\n', '\t'], " ")
}

#[cfg(test)]
mod polish_tests {
    use super::*;
    use crate::scene::system_facts::Rgba;
    use crate::scene::tokens::contrast_ratio;
    use crate::wire_builder::Commands;

    #[test]
    fn list_view_clears_selection_pill_and_scrollbar_thumb() {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "spec-kind", Some("list-view"))
            .attr(
                1,
                "lv-columns",
                Some("name,fill,80,start,proportional,Control;ver,48,40,end,tabular,Ver"),
            )
            .attr(1, "visible-rows", Some("3"))
            .attr(1, "spec-selected", Some("r0"));
        for i in 0..8u32 {
            let rid = 20 + i * 5;
            c.element(rid, 1, 0, "ui-list-row")
                .attr(rid, "list-key", Some(&format!("r{i}")))
                .element(rid + 1, rid, 0, "ui-list-cell")
                .attr(rid + 1, "list-key", Some("name"))
                .text(rid + 2, rid + 1, 0, "Button")
                .element(rid + 3, rid, 0, "ui-list-cell")
                .attr(rid + 3, "list-key", Some("ver"))
                .text(rid + 4, rid + 3, 0, "2.4");
        }
        c.apply(&mut tree).unwrap();

        let owner = tree.key(1).unwrap();
        let mut scene = Scene::new();
        scene.create_node(NodeId(owner as u64), NodeKind::Box);
        scene.set_root(Some(NodeId(owner as u64)));
        scene.set_attr(NodeId(owner as u64), "layout-w", "360");
        scene.layout(360.0, 200.0, 1.0);

        let mut targets = HashMap::new();
        let tokens = SceneTokens::default_light();
        let mut lv = ListViewWidget::new(owner, tokens.list_view_palette());
        lv.sync_from_wire_with_tokens(&tree, &mut scene, &mut targets, &tokens)
            .expect("sync list-view");
        scene.layout(360.0, 200.0, 1.0);

        let row0 = scene
            .node(collection_synth_id(owner, SLOT_ROW_BASE))
            .unwrap();
        let pill = scene
            .node(collection_synth_id(owner, SLOT_ROW_BASE + 1))
            .unwrap();
        let first_text = scene
            .node(collection_synth_id(owner, SLOT_ROW_BASE + 3))
            .unwrap();
        let last_text = scene
            .node(collection_synth_id(owner, SLOT_ROW_BASE + 5))
            .unwrap();
        let vthumb = scene
            .node(collection_synth_id(owner, SLOT_VSCROLL_THUMB))
            .expect("vertical scrollbar thumb present");

        // Column 0 text clears the 3px left selection pill with >= 10 DIP total left offset
        // and >= 6 DIP air gap past the pill's right edge.
        let left_offset = first_text.abs_rect.x0 - row0.abs_rect.x0;
        let pill_gap = first_text.abs_rect.x0 - pill.abs_rect.x1;
        assert!(
            left_offset >= 10.0,
            "column 0 text left offset {left_offset:.1} < 10.0 DIP"
        );
        assert!(
            pill_gap >= 6.0,
            "column 0 text collided with selection pill: gap={pill_gap:.1} DIP"
        );

        // Trailing cell text clears the vertical scrollbar thumb by >= 11 DIP.
        let thumb_gap = vthumb.abs_rect.x0 - last_text.abs_rect.x1;
        assert!(
            thumb_gap >= 11.0,
            "trailing cell text too close to vertical scrollbar thumb: gap={thumb_gap:.1} DIP"
        );
    }

    #[test]
    fn heat_cells_guarantee_wcag_aa_contrast_across_all_levels_and_themes() {
        let accents = [
            ("Default", Rgba::rgb(0x00, 0x78, 0xD4)),
            ("Iris", Rgba::rgb(0x63, 0x5B, 0xFF)),
            ("Forest", Rgba::rgb(0x10, 0x7C, 0x10)),
            ("Amber", Rgba::rgb(0xCA, 0x50, 0x10)),
            ("Rose", Rgba::rgb(0xC2, 0x39, 0xB3)),
        ];

        for (name, accent) in accents {
            for dark in [false, true] {
                let tokens = SceneTokens::derive(dark, accent, false, None, None);
                let dg_pal = tokens.data_grid_palette();
                for level in 1..=6u8 {
                    let styled = resolve_cell_style(
                        CellTone::Primary,
                        CellPresentation::Heat(level),
                        true,
                        &CellPaletteContext {
                            dark,
                            high_contrast: false,
                            disabled: false,
                            accent: &dg_pal.cell_focus_border,
                            text: &dg_pal.text,
                            secondary_text: &dg_pal.header_text,
                            disabled_text: &dg_pal.disabled_text,
                        },
                    );
                    let CellWrapperKind::Heat(fill_hex) = styled.wrapper else {
                        panic!("expected Heat wrapper for level {level}");
                    };
                    let (fr, fg, fb, _) = parse_hex_rgba(&fill_hex).expect("valid heat fill");
                    let (tr, tg, tb, _) =
                        parse_hex_rgba(&styled.text_color).expect("valid heat text color");
                    let cr = contrast_ratio(Rgba::rgb(tr, tg, tb), Rgba::rgb(fr, fg, fb));
                    assert!(
                        cr >= 4.5,
                        "{name} (dark={dark}) Heat{level} contrast {cr:.2} < 4.5 (fg={} on bg={fill_hex})",
                        styled.text_color
                    );
                }
            }
        }
    }
}
