//! Pure AccessKit accessibility tree builder and action translator for `host-scene`.
//!
//! Zero `windows` or `windows-sys` dependencies: runs identically on every host OS.

pub mod bridge;
pub mod tree;

pub use bridge::{ParleyAccessBridge, TextRunSpan};
pub use tree::{
    A11yTree, SceneAction, WINDOW_NODE_ID, a11y_to_mark_id, a11y_to_scene_id, mark_node_id,
    scene_to_a11y_id, text_run_node_id,
};
