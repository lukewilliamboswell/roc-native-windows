//! Pure AccessKit accessibility tree builder and action translator for `host-scene`.
//!
//! Zero `windows` or `windows-sys` dependencies: runs identically on every host OS.

pub mod bridge;
pub mod sidecar;
pub mod tree;

pub use bridge::{ParleyAccessBridge, TextRunSpan};
pub use sidecar::{
    A11ySidecar, CUSTOM_ACTION_ADD_TO_SELECTION, CUSTOM_ACTION_FIND_ITEM,
    CUSTOM_ACTION_REALIZE_ROW, CUSTOM_ACTION_REMOVE_FROM_SELECTION, CUSTOM_ACTION_SCROLL_BY_AMOUNT,
    CUSTOM_ACTION_SCROLL_TO_PERCENT, CUSTOM_ACTION_SELECT, OverlayTargetKey, ScrollA11yMetrics,
    ScrollAmount, VirtualCollectionSnapshot, VirtualRowEntry, encode_custom_action_request,
    encode_find_item_request, encode_realize_row_request, encode_scroll_by_amount_request,
    encode_scroll_to_percent_request, stable_key_hash,
};
pub use tree::{
    A11yTree, SceneAction, WINDOW_NODE_ID, a11y_to_mark_id, a11y_to_scene_id, mark_node_id,
    scene_to_a11y_id, text_run_node_id,
};
