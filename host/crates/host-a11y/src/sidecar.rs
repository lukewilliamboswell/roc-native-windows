//! Pure-Rust accessibility sidecar metadata and custom action definitions.
//!
//! Carries host-extended accessibility state alongside `accesskit::TreeUpdate`
//! (imperative announcements, stable row/cell identity hashes, cross-HWND
//! overlay controller targets, scroll metrics, and virtualized collection
//! snapshots) without any OS-specific dependencies.

use std::collections::HashMap;
use std::sync::Arc;

use accesskit::{Action, ActionData, ActionRequest, NodeId as AkNodeId, TreeId};
use host_scene::A11yAnnouncement;

/// Custom AccessKit action ID for single-item selection (`ISelectionItemProvider::Select`).
pub const CUSTOM_ACTION_SELECT: i32 = 1;

/// Custom AccessKit action ID for additive selection (`ISelectionItemProvider::AddToSelection`).
pub const CUSTOM_ACTION_ADD_TO_SELECTION: i32 = 2;

/// Custom AccessKit action ID for subtractive selection (`ISelectionItemProvider::RemoveFromSelection`).
pub const CUSTOM_ACTION_REMOVE_FROM_SELECTION: i32 = 3;

/// Custom AccessKit action ID for realizing a virtualized off-screen row (`IVirtualizedItemProvider::Realize`).
pub const CUSTOM_ACTION_REALIZE_ROW: i32 = 4;

/// Custom AccessKit action ID for scrolling to normalized percentages (`IScrollProvider::SetScrollPercent`).
pub const CUSTOM_ACTION_SCROLL_TO_PERCENT: i32 = 5;

/// Custom AccessKit action ID for scrolling by discrete steps (`IScrollProvider::Scroll`).
pub const CUSTOM_ACTION_SCROLL_BY_AMOUNT: i32 = 6;

/// Custom AccessKit action ID for searching off-screen virtualized rows (`IItemContainerProvider::FindItemByProperty`).
pub const CUSTOM_ACTION_FIND_ITEM: i32 = 7;

/// Discrete scroll step matching Win32 UIA `ScrollAmount`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ScrollAmount {
    LargeDecrement,
    SmallDecrement,
    #[default]
    NoAmount,
    LargeIncrement,
    SmallIncrement,
}

impl ScrollAmount {
    /// Wire keyword for `scroll-by-amount:<h>,<v>` payloads.
    #[must_use]
    pub const fn as_wire(self) -> &'static str {
        match self {
            Self::LargeDecrement => "large-decrement",
            Self::SmallDecrement => "small-decrement",
            Self::NoAmount => "none",
            Self::LargeIncrement => "large-increment",
            Self::SmallIncrement => "small-increment",
        }
    }

    /// Parse a wire keyword into a `ScrollAmount`.
    #[must_use]
    pub fn from_wire(value: &str) -> Option<Self> {
        match value.trim() {
            "large-decrement" => Some(Self::LargeDecrement),
            "small-decrement" => Some(Self::SmallDecrement),
            "none" | "no-amount" => Some(Self::NoAmount),
            "large-increment" => Some(Self::LargeIncrement),
            "small-increment" => Some(Self::SmallIncrement),
            _ => None,
        }
    }
}

/// Scroll container viewport and content metrics in logical DIPs for UIA `IScrollProvider`.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ScrollA11yMetrics {
    pub scroll_x: f64,
    pub scroll_y: f64,
    pub content_w: f64,
    pub content_h: f64,
    pub view_w: f64,
    pub view_h: f64,
}

impl ScrollA11yMetrics {
    /// Maximum horizontal scroll offset in logical DIPs.
    #[must_use]
    pub fn max_scroll_x(&self) -> f64 {
        (self.content_w - self.view_w).max(0.0)
    }

    /// Maximum vertical scroll offset in logical DIPs.
    #[must_use]
    pub fn max_scroll_y(&self) -> f64 {
        (self.content_h - self.view_h).max(0.0)
    }

    /// True if content overflows the viewport horizontally.
    #[must_use]
    pub fn horizontally_scrollable(&self) -> bool {
        self.max_scroll_x() > 0.5
    }

    /// True if content overflows the viewport vertically.
    #[must_use]
    pub fn vertically_scrollable(&self) -> bool {
        self.max_scroll_y() > 0.5
    }

    /// Visible horizontal viewport percentage (`0.0..=100.0`).
    #[must_use]
    pub fn horizontal_view_size(&self) -> f64 {
        if self.content_w > 0.0 {
            (self.view_w / self.content_w * 100.0).clamp(0.0, 100.0)
        } else {
            100.0
        }
    }

    /// Visible vertical viewport percentage (`0.0..=100.0`).
    #[must_use]
    pub fn vertical_view_size(&self) -> f64 {
        if self.content_h > 0.0 {
            (self.view_h / self.content_h * 100.0).clamp(0.0, 100.0)
        } else {
            100.0
        }
    }

    /// Current horizontal scroll percentage (`0.0..=100.0`), or `None` when not scrollable.
    #[must_use]
    pub fn horizontal_scroll_percent(&self) -> Option<f64> {
        let max_x = self.max_scroll_x();
        (max_x > 0.5).then(|| (self.scroll_x / max_x * 100.0).clamp(0.0, 100.0))
    }

    /// Current vertical scroll percentage (`0.0..=100.0`), or `None` when not scrollable.
    #[must_use]
    pub fn vertical_scroll_percent(&self) -> Option<f64> {
        let max_y = self.max_scroll_y();
        (max_y > 0.5).then(|| (self.scroll_y / max_y * 100.0).clamp(0.0, 100.0))
    }
}

/// Metadata for one logical row in a virtualized collection (`DataGrid`, `ListView`, `TreeView`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VirtualRowEntry {
    pub row_index: usize,
    pub stable_slot: u32,
    /// Optional explicit `a11y-stable-key` string matching the materialized scene node.
    pub stable_key: Option<String>,
    pub key: String,
    pub name: String,
    pub cell_values: Vec<String>,
    pub selected: bool,
}

/// Backing row index snapshot published by virtualized collections for UIA `IItemContainerProvider`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct VirtualCollectionSnapshot {
    /// Monotonic generation counter incremented when logical rows change.
    pub generation: u64,
    /// Total logical row count (e.g. `100_000`), independent of materialized viewport size.
    pub total_rows: usize,
    /// Total logical column count (`1` for `ListView` / `TreeView`).
    pub column_count: usize,
    /// Logical row entries available for `FindItemByProperty` and `Realize`.
    pub rows: Vec<VirtualRowEntry>,
}

/// Identifies a cross-HWND overlay target controlled by an owner node
/// (`UIA_ControllerForPropertyId`).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct OverlayTargetKey {
    /// Opaque platform surface / HWND handle value (`0` when unbound in pure tests).
    pub surface_id: usize,
    /// Target root node inside the controlled overlay surface.
    pub root_node: AkNodeId,
}

/// Pure-Rust sidecar metadata produced alongside an AccessKit `TreeUpdate`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct A11ySidecar {
    /// Imperative announcements drained from `Scene` during this diff.
    pub announcements: Vec<A11yAnnouncement>,
    /// Stable 64-bit identity hashes keyed by `accesskit::NodeId` (derived from `a11y-stable-key`).
    pub stable_ids: HashMap<AkNodeId, u64>,
    /// Cross-HWND overlay targets controlled by an opener/anchor node.
    pub controller_for: HashMap<AkNodeId, Vec<OverlayTargetKey>>,
    /// Viewport & content metrics for exposed scroll containers (`NodeKind::Scroll`).
    pub scroll_metrics: HashMap<AkNodeId, ScrollA11yMetrics>,
    /// Virtualized collection snapshots keyed by collection container `AkNodeId`.
    pub virtual_collections: HashMap<AkNodeId, Arc<VirtualCollectionSnapshot>>,
}

/// Deterministic 64-bit FNV-1a hash of an `a11y-stable-key` string.
#[must_use]
pub fn stable_key_hash(key: &str) -> u64 {
    const OFFSET_BASIS: u64 = 0xcbf2_9ce4_8422_2325;
    const PRIME: u64 = 0x0100_0000_01b3;
    let mut hash = OFFSET_BASIS;
    for byte in key.as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(PRIME);
    }
    hash
}

/// Build an `ActionRequest` for a bare custom action ID (`CUSTOM_ACTION_SELECT`,
/// `CUSTOM_ACTION_ADD_TO_SELECTION`, `CUSTOM_ACTION_REMOVE_FROM_SELECTION`, ...).
#[must_use]
pub fn encode_custom_action_request(target_node: AkNodeId, action_id: i32) -> ActionRequest {
    ActionRequest {
        action: Action::CustomAction,
        target_tree: TreeId::ROOT,
        target_node,
        data: Some(ActionData::CustomAction(action_id)),
    }
}

/// Build an `ActionRequest` carrying `CUSTOM_ACTION_REALIZE_ROW` for `row_index`.
#[must_use]
pub fn encode_realize_row_request(target_node: AkNodeId, row_index: usize) -> ActionRequest {
    ActionRequest {
        action: Action::CustomAction,
        target_tree: TreeId::ROOT,
        target_node,
        data: Some(ActionData::Value(
            format!("{CUSTOM_ACTION_REALIZE_ROW}:{row_index}").into(),
        )),
    }
}

/// Build an `ActionRequest` carrying `CUSTOM_ACTION_SCROLL_TO_PERCENT`.
#[must_use]
pub fn encode_scroll_to_percent_request(
    target_node: AkNodeId,
    horizontal: Option<f64>,
    vertical: Option<f64>,
) -> ActionRequest {
    let fmt_opt = |v: Option<f64>| match v {
        Some(p) if p.is_finite() => format!("{}", p.clamp(0.0, 100.0)),
        _ => "none".to_owned(),
    };
    ActionRequest {
        action: Action::CustomAction,
        target_tree: TreeId::ROOT,
        target_node,
        data: Some(ActionData::Value(
            format!(
                "{CUSTOM_ACTION_SCROLL_TO_PERCENT}:{},{}",
                fmt_opt(horizontal),
                fmt_opt(vertical)
            )
            .into(),
        )),
    }
}

/// Build an `ActionRequest` carrying `CUSTOM_ACTION_SCROLL_BY_AMOUNT`.
#[must_use]
pub fn encode_scroll_by_amount_request(
    target_node: AkNodeId,
    horizontal: ScrollAmount,
    vertical: ScrollAmount,
) -> ActionRequest {
    ActionRequest {
        action: Action::CustomAction,
        target_tree: TreeId::ROOT,
        target_node,
        data: Some(ActionData::Value(
            format!(
                "{CUSTOM_ACTION_SCROLL_BY_AMOUNT}:{},{}",
                horizontal.as_wire(),
                vertical.as_wire()
            )
            .into(),
        )),
    }
}

/// Build an `ActionRequest` carrying `CUSTOM_ACTION_FIND_ITEM` for an off-screen lookup.
#[must_use]
pub fn encode_find_item_request(
    target_node: AkNodeId,
    seq: u64,
    property: &str,
    start_after_row: Option<usize>,
    value: &str,
) -> ActionRequest {
    let start_str = start_after_row.map_or_else(String::new, |r| r.to_string());
    ActionRequest {
        action: Action::CustomAction,
        target_tree: TreeId::ROOT,
        target_node,
        data: Some(ActionData::Value(
            format!("{CUSTOM_ACTION_FIND_ITEM}:{seq}\0{property}\0{start_str}\0{value}").into(),
        )),
    }
}
