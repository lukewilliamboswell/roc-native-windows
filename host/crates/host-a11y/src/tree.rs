//! Pure `A11yTree` diff engine and `ActionRequest` -> `SceneAction` translator.

use std::collections::HashMap;
use std::sync::Arc;

use accesskit::{
    Action, ActionData, ActionRequest, Affine as AkAffine, CustomAction, Invalid, Live, Node,
    NodeId as AkNodeId, Rect as AkRect, Role, SortDirection, Toggled, TreeId, TreeInfo, TreeUpdate,
};
use host_scene::{
    A11yChecked, A11yLive, A11yRole, A11ySort, DefaultWordBreaker, InputMode, NodeId, NodeKind,
    Scene, SceneEvent, SceneNode, ScrollAxis, WordBreaker,
};

use crate::bridge::ParleyAccessBridge;
use crate::sidecar::{
    A11ySidecar, CUSTOM_ACTION_ADD_TO_SELECTION, CUSTOM_ACTION_FIND_ITEM,
    CUSTOM_ACTION_REALIZE_ROW, CUSTOM_ACTION_REMOVE_FROM_SELECTION, CUSTOM_ACTION_SCROLL_BY_AMOUNT,
    CUSTOM_ACTION_SCROLL_TO_PERCENT, CUSTOM_ACTION_SELECT, ScrollA11yMetrics, ScrollAmount,
    VirtualCollectionSnapshot, VirtualRowEntry, stable_key_hash,
};

/// Reserved `accesskit::NodeId` for the top-level window root.
pub const WINDOW_NODE_ID: AkNodeId = AkNodeId(1);

/// High-bit tag reserving the top half of the 64-bit `accesskit::NodeId` space
/// for generated `Role::TextRun` children so they never collide with scene nodes.
const TEXT_RUN_TAG: u64 = 1 << 63;

/// Tag (`0b11` in bits 63..62) of virtual `GraphicsSymbol` mark children;
/// text runs use `0b10`.
const MARK_TAG: u64 = 0b11 << 62;

/// Layer summary for layers with more labelled marks than are exposed.
fn too_many_marks(total: usize) -> String {
    format!("{total} items; use arrow keys or companion data table")
}

/// `accesskit::NodeId` of mark `mark_id` of `layer`.
#[must_use]
pub const fn mark_node_id(layer: NodeId, mark_id: u32) -> AkNodeId {
    AkNodeId(MARK_TAG | ((layer.0 & 0x3FFF_FFFF) << 32) | (mark_id as u64))
}

/// The `(layer, mark id)` of a virtual mark node.
#[must_use]
pub const fn a11y_to_mark_id(id: AkNodeId) -> Option<(NodeId, u32)> {
    if id.0 & MARK_TAG == MARK_TAG {
        Some((
            NodeId((id.0 >> 32) & 0x3FFF_FFFF),
            (id.0 & 0xFFFF_FFFF) as u32,
        ))
    } else {
        None
    }
}

/// Convert a `host_scene::NodeId` into its deterministic `accesskit::NodeId`.
#[must_use]
pub const fn scene_to_a11y_id(id: NodeId) -> AkNodeId {
    AkNodeId((id.0.wrapping_add(2)) & !TEXT_RUN_TAG)
}

/// Convert an `accesskit::NodeId` back to a `host_scene::NodeId`, returning
/// `None` for the window root or generated `TextRun` nodes.
#[must_use]
pub const fn a11y_to_scene_id(id: AkNodeId) -> Option<NodeId> {
    if id.0 == WINDOW_NODE_ID.0 || id.0 < 2 || (id.0 & TEXT_RUN_TAG) != 0 {
        None
    } else {
        Some(NodeId(id.0 - 2))
    }
}

/// Allocate a deterministic `accesskit::NodeId` for the `run_index`-th
/// `Role::TextRun` child of `owner`.
#[must_use]
pub const fn text_run_node_id(owner: NodeId, run_index: u32) -> AkNodeId {
    AkNodeId(TEXT_RUN_TAG | ((owner.0 & 0xFFFF_FFFF) << 24) | ((run_index as u64) & 0x00FF_FFFF))
}

/// Scene-level action translated from an incoming `accesskit::ActionRequest`.
#[derive(Clone, Debug, PartialEq)]
pub enum SceneAction {
    Click {
        node: NodeId,
    },
    Focus {
        node: NodeId,
    },
    SetValue {
        node: NodeId,
        value: String,
    },
    Increment {
        node: NodeId,
    },
    Decrement {
        node: NodeId,
    },
    SetTextSelection {
        node: NodeId,
        anchor_byte: usize,
        focus_byte: usize,
    },
    ReplaceSelectedText {
        node: NodeId,
        text: String,
    },
    /// Expand a tree item, expander, or other node exposing `a11y-expanded`.
    Expand {
        node: NodeId,
    },
    /// Collapse a tree item, expander, or other node exposing `a11y-expanded`.
    Collapse {
        node: NodeId,
    },
    /// Click a canvas mark (`GraphicsSymbol`).
    MarkClick {
        layer: NodeId,
        mark_id: u32,
    },
    /// Focus a canvas mark (`GraphicsSymbol`).
    MarkFocus {
        layer: NodeId,
        mark_id: u32,
    },
    /// Select a single item/cell (`ISelectionItemProvider::Select`).
    Select {
        node: NodeId,
    },
    /// Add an item/cell to the current selection (`ISelectionItemProvider::AddToSelection`).
    AddToSelection {
        node: NodeId,
    },
    /// Remove an item/cell from the current selection (`ISelectionItemProvider::RemoveFromSelection`).
    RemoveFromSelection {
        node: NodeId,
    },
    /// Realize an off-screen virtualized collection row (`IVirtualizedItemProvider::Realize`).
    RealizeRow {
        node: NodeId,
        row_index: usize,
    },
    /// Scroll a container to normalized horizontal/vertical percentages (`0.0..=100.0`).
    ScrollToPercent {
        node: NodeId,
        horizontal: Option<f64>,
        vertical: Option<f64>,
    },
    /// Scroll a container by discrete UIA scroll amounts (`IScrollProvider::Scroll`).
    ScrollByAmount {
        node: NodeId,
        horizontal: ScrollAmount,
        vertical: ScrollAmount,
    },
    /// Search off-screen virtualized rows (`IItemContainerProvider::FindItemByProperty`).
    FindItem {
        node: NodeId,
        seq: u64,
        property: String,
        start_after: Option<usize>,
        value: String,
    },
}

/// Pure retained accessibility tree mirroring a `host_scene::Scene`.
///
/// Tracks previously emitted AccessKit nodes so each update emits only changed
/// or newly created nodes, resolves `a11y-labelled-by` / `a11y-described-by`
/// cross-references via `a11y-id`, maintains `ParleyAccessBridge` instances per
/// `prim-text-edit`, and translates incoming `accesskit::ActionRequest`s into
/// `SceneAction`s.
#[derive(Clone, Debug, Default)]
pub struct A11yTree {
    initialized: bool,
    prev_nodes: HashMap<AkNodeId, Node>,
    prev_focus: Option<AkNodeId>,
    text_bridges: HashMap<NodeId, ParleyAccessBridge>,
}

impl A11yTree {
    /// Create a fresh, uninitialized `A11yTree`.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Build a full initial `TreeUpdate` (including `TreeInfo::new(WINDOW_NODE_ID)`),
    /// resetting any prior diff snapshot.
    pub fn build_initial_update(&mut self, scene: &mut Scene, window_title: &str) -> TreeUpdate {
        self.build_initial_update_with_sidecar(scene, window_title, &DefaultWordBreaker)
            .0
    }

    /// Build a full initial `(TreeUpdate, A11ySidecar)` using a caller-supplied
    /// `WordBreaker`, resetting any prior diff snapshot.
    pub fn build_initial_update_with_sidecar(
        &mut self,
        scene: &mut Scene,
        window_title: &str,
        breaker: &dyn WordBreaker,
    ) -> (TreeUpdate, A11ySidecar) {
        self.initialized = false;
        self.prev_nodes.clear();
        self.prev_focus = None;
        self.diff_with_sidecar(scene, window_title, breaker)
            .expect("initial update always emits a TreeUpdate")
    }

    /// Compute a minimal `TreeUpdate` against the previously committed snapshot.
    ///
    /// Returns `None` if already initialized and no nodes, focus, or announcements changed.
    pub fn diff(&mut self, scene: &mut Scene, window_title: &str) -> Option<TreeUpdate> {
        self.diff_with_sidecar(scene, window_title, &DefaultWordBreaker)
            .map(|(update, _)| update)
    }

    /// Compute a minimal `(TreeUpdate, A11ySidecar)` against the previously
    /// committed snapshot, using `breaker` for `Role::TextRun` word boundaries.
    ///
    /// Drains any pending imperative announcements from `scene` into
    /// `A11ySidecar::announcements`. Even if no `accesskit::Node` properties
    /// changed, returns `Some` when pending announcements exist so repeated
    /// identical announcements are never dropped.
    pub fn diff_with_sidecar(
        &mut self,
        scene: &mut Scene,
        window_title: &str,
        breaker: &dyn WordBreaker,
    ) -> Option<(TreeUpdate, A11ySidecar)> {
        let mut current_nodes: HashMap<AkNodeId, Node> = HashMap::new();
        let mut id_lookup: HashMap<String, Vec<NodeId>> = HashMap::new();
        let mut sidecar = A11ySidecar {
            announcements: scene.drain_announcements(),
            ..A11ySidecar::default()
        };

        // Pass 1: collect `a11y-id` -> live `NodeId` candidates (for ancestor-scoped resolution).
        if let Some(root_id) = scene.root() {
            collect_a11y_ids(scene, root_id, &mut id_lookup);
        }

        // Pass 2: build the window root node and all reachable scene nodes.
        let (vw, vh) = scene.viewport();
        let root_dialog = scene.root().and_then(|rid| {
            let n = scene.node(rid)?;
            (is_exposed(n) && n.a11y.role == Some(A11yRole::Dialog))
                .then_some((n.a11y.modal, n.a11y.name.clone()))
        });
        let mut window_node = Node::new(if root_dialog.is_some() {
            Role::Dialog
        } else {
            Role::Window
        });
        if let Some((is_modal, root_name)) = root_dialog {
            if is_modal {
                window_node.set_modal();
            }
            if !window_title.is_empty() {
                window_node.set_label(window_title);
            } else if let Some(name) = root_name {
                window_node.set_label(name);
            }
        } else if !window_title.is_empty() {
            window_node.set_label(window_title);
        }
        window_node.set_bounds(AkRect {
            x0: 0.0,
            y0: 0.0,
            x1: f64::from(vw.max(0.0)),
            y1: f64::from(vh.max(0.0)),
        });
        // Scene coordinates are DIPs; AccessKit expects physical pixels.
        let dpi = f64::from(scene.scale());
        if (dpi - 1.0).abs() > f64::EPSILON {
            window_node.set_transform(AkAffine::scale(dpi));
        }

        let mut active_text_edits = Vec::new();
        if let Some(root_id) = scene.root()
            && scene.node(root_id).is_some_and(is_exposed)
        {
            window_node.set_children(vec![scene_to_a11y_id(root_id)]);
            self.build_subtree(
                scene,
                root_id,
                &id_lookup,
                breaker,
                &mut current_nodes,
                &mut sidecar,
                &mut active_text_edits,
            );
        }
        current_nodes.insert(WINDOW_NODE_ID, window_node);

        // Drop stale text bridges for removed `prim-text-edit` nodes.
        self.text_bridges
            .retain(|nid, _| active_text_edits.contains(nid));

        let focus_ak = scene
            .focused_mark()
            .map(|(layer, id)| mark_node_id(layer, id))
            .filter(|id| current_nodes.contains_key(id))
            .or_else(|| {
                scene
                    .focused()
                    .map(scene_to_a11y_id)
                    .filter(|id| current_nodes.contains_key(id))
            })
            .unwrap_or(WINDOW_NODE_ID);

        if !self.initialized {
            let mut nodes: Vec<(AkNodeId, Node)> = current_nodes
                .iter()
                .map(|(&id, node)| (id, node.clone()))
                .collect();
            nodes.sort_by_key(|(id, _)| id.0);
            self.prev_nodes = current_nodes;
            self.prev_focus = Some(focus_ak);
            self.initialized = true;
            return Some((
                TreeUpdate {
                    nodes,
                    tree: Some(TreeInfo::new(WINDOW_NODE_ID)),
                    tree_id: TreeId::ROOT,
                    focus: focus_ak,
                },
                sidecar,
            ));
        }

        // Minimal diff: emit only nodes that are new or changed.
        let mut changed_nodes: Vec<(AkNodeId, Node)> = Vec::new();
        for (&id, node) in &current_nodes {
            if self.prev_nodes.get(&id) != Some(node) {
                changed_nodes.push((id, node.clone()));
            }
        }
        changed_nodes.sort_by_key(|(id, _)| id.0);

        let focus_changed = self.prev_focus != Some(focus_ak);
        let removed_any = self
            .prev_nodes
            .keys()
            .any(|id| !current_nodes.contains_key(id));

        if changed_nodes.is_empty()
            && !focus_changed
            && !removed_any
            && sidecar.announcements.is_empty()
        {
            return None;
        }

        self.prev_nodes = current_nodes;
        self.prev_focus = Some(focus_ak);

        Some((
            TreeUpdate {
                nodes: changed_nodes,
                tree: None,
                tree_id: TreeId::ROOT,
                focus: focus_ak,
            },
            sidecar,
        ))
    }

    #[allow(clippy::too_many_arguments)]
    fn build_subtree(
        &mut self,
        scene: &mut Scene,
        node_id: NodeId,
        id_lookup: &HashMap<String, Vec<NodeId>>,
        breaker: &dyn WordBreaker,
        out: &mut HashMap<AkNodeId, Node>,
        sidecar: &mut A11ySidecar,
        active_text_edits: &mut Vec<NodeId>,
    ) {
        let Some((
            kind,
            children,
            abs_rect,
            local_affine,
            a11y,
            text_content,
            text_edit_props,
            pad,
            scroll_axis,
            scroll_x,
            scroll_y,
            content_w,
            content_h,
            enabled,
            focus_eligible,
        )) = scene.node(node_id).map(|n| {
            (
                n.kind,
                n.children.clone(),
                n.abs_rect,
                n.local_affine(),
                n.a11y.clone(),
                n.text_content.clone(),
                n.text_edit_props.clone(),
                n.layout_props.pad,
                n.scroll_props.axis,
                n.scroll_x,
                n.scroll_y,
                n.content_w,
                n.content_h,
                n.is_enabled(),
                n.is_focus_eligible(),
            )
        })
        else {
            return;
        };

        let ak_id = scene_to_a11y_id(node_id);
        if let Some(stable_key) = a11y.stable_key.as_deref() {
            sidecar
                .stable_ids
                .insert(ak_id, stable_key_hash(stable_key));
        }
        if kind == NodeKind::Scroll {
            let view_w = abs_rect.width().max(0.0);
            let view_h = abs_rect.height().max(0.0);
            let (allow_x, allow_y) = match scroll_axis {
                ScrollAxis::Y => (false, true),
                ScrollAxis::X => (true, false),
                ScrollAxis::Both => (true, true),
            };
            sidecar.scroll_metrics.insert(
                ak_id,
                ScrollA11yMetrics {
                    scroll_x: if allow_x { scroll_x } else { 0.0 },
                    scroll_y: if allow_y { scroll_y } else { 0.0 },
                    content_w: if allow_x { content_w } else { view_w },
                    content_h: if allow_y { content_h } else { view_h },
                    view_w,
                    view_h,
                },
            );
        }

        let role = match resolve_role(
            kind,
            a11y.role,
            text_edit_props.input_mode,
            text_edit_props.multiline,
        ) {
            Role::Image if kind == NodeKind::Canvas && focus_eligible => Role::GraphicsDocument,
            role => role,
        };
        // Reduced motion stills an indeterminate progress indicator, so it is
        // exposed as steady "<label> (busy)" text instead, as the platform's
        // `progress_a11y` documents for progress bars and rings.
        // A label's UIA Name comes from its value, so the text is set as both.
        let busy_text =
            (role == Role::ProgressIndicator && a11y.value_now.is_none() && scene.reduced_motion())
                .then(|| match a11y.name.as_deref() {
                    Some(name) if !name.is_empty() => format!("{name} (busy)"),
                    None | Some(_) => "(busy)".to_owned(),
                });
        let role = if busy_text.is_some() {
            Role::Label
        } else {
            role
        };
        let mut ak_node = Node::new(role);

        // AccessKit bounds live in the space of the nearest transformed
        // ancestor. Scene nodes report absolute DIP rects and add their own
        // `transform`/`scale` as an AccessKit transform; text owners also
        // move the origin to their top-left so text-run bounds stay local.
        let has_runs = matches!(kind, NodeKind::Text | NodeKind::TextEdit);
        let (transform, bounds) = if has_runs {
            (
                local_affine * kurbo::Affine::translate((abs_rect.x0, abs_rect.y0)),
                kurbo::Rect::new(0.0, 0.0, abs_rect.width(), abs_rect.height()),
            )
        } else {
            (local_affine, abs_rect)
        };
        if transform != kurbo::Affine::IDENTITY {
            ak_node.set_transform(AkAffine::new(transform.as_coeffs()));
        }
        ak_node.set_bounds(AkRect {
            x0: bounds.x0,
            y0: bounds.y0,
            x1: bounds.x1,
            y1: bounds.y1,
        });

        if let Some(busy) = busy_text.as_deref() {
            ak_node.set_label(busy);
        } else if let Some(name) = a11y.name.as_deref() {
            ak_node.set_label(name);
        } else if kind == NodeKind::Text
            && matches!(role, Role::Status | Role::Alert | Role::Label)
            && !text_content.is_empty()
        {
            ak_node.set_label(text_content.clone());
        }
        if let Some(desc) = a11y.description.as_deref() {
            ak_node.set_description(desc);
        }
        if let Some(role_description) = a11y.role_description.as_deref() {
            ak_node.set_role_description(role_description);
        } else if kind == NodeKind::Layer {
            ak_node.set_role_description("layer");
        }
        match a11y.live {
            A11yLive::Off => {}
            A11yLive::Polite => ak_node.set_live(Live::Polite),
            A11yLive::Assertive => ak_node.set_live(Live::Assertive),
        }
        if !enabled {
            ak_node.set_disabled();
        }
        let is_read_only =
            a11y.read_only || (kind == NodeKind::TextEdit && text_edit_props.read_only);
        if is_read_only {
            ak_node.set_read_only();
        }
        if let Some(expanded) = a11y.expanded {
            ak_node.set_expanded(expanded);
        }
        if let Some(checked) = a11y.checked {
            ak_node.set_toggled(match checked {
                A11yChecked::True => Toggled::True,
                A11yChecked::False => Toggled::False,
                A11yChecked::Mixed => Toggled::Mixed,
            });
            if role == Role::RadioButton {
                ak_node.set_selected(checked == A11yChecked::True);
            }
        }
        if let Some(selected) = a11y.selected {
            ak_node.set_selected(selected);
        }
        if a11y.invalid {
            ak_node.set_invalid(Invalid::True);
        }
        if let Some(v) = a11y.value_now {
            ak_node.set_numeric_value(v);
        }
        if let Some(v) = a11y.value_min {
            ak_node.set_min_numeric_value(v);
        }
        if let Some(v) = a11y.value_max {
            ak_node.set_max_numeric_value(v);
        }
        if let Some(v) = a11y.value_step {
            ak_node.set_numeric_value_step(v);
        }
        if let Some(busy) = busy_text.as_deref() {
            ak_node.set_value(busy);
        } else if let Some(vt) = a11y.value_text.as_deref() {
            ak_node.set_value(vt);
        } else if kind == NodeKind::Text && !text_content.is_empty() {
            ak_node.set_value(text_content);
        }

        // Table / grid / tree structure.
        if let Some(i) = a11y.row_index {
            ak_node.set_row_index(i);
        }
        if let Some(i) = a11y.col_index {
            ak_node.set_column_index(i);
        }
        if let Some(n) = a11y.row_count {
            ak_node.set_row_count(n);
        }
        if let Some(n) = a11y.col_count {
            ak_node.set_column_count(n);
        }
        if let Some(span) = a11y.row_span {
            ak_node.set_row_span(span);
        }
        if let Some(span) = a11y.col_span {
            ak_node.set_column_span(span);
        }
        if let Some(pos) = a11y.pos_in_set {
            ak_node.set_position_in_set(pos);
        }
        if let Some(size) = a11y.set_size {
            ak_node.set_size_of_set(size);
        }
        if let Some(level) = a11y.level {
            ak_node.set_level(level);
        }
        if a11y.required {
            ak_node.set_required();
        }
        if a11y.modal {
            ak_node.set_modal();
        }
        if a11y.multiselectable {
            ak_node.set_multiselectable();
        }
        if let Some(sort) = a11y.sort {
            ak_node.set_sort_direction(match sort {
                A11ySort::Ascending => SortDirection::Ascending,
                A11ySort::Descending => SortDirection::Descending,
            });
        }

        // Cross-reference resolution via `a11y-id` (nearest ancestor-scoped before global fallback).
        if let Some(ref raw) = a11y.labelled_by {
            let refs = resolve_id_refs(scene, node_id, raw, id_lookup);
            if !refs.is_empty() {
                ak_node.set_labelled_by(refs);
            }
        }
        if let Some(ref raw) = a11y.described_by {
            let refs = resolve_id_refs(scene, node_id, raw, id_lookup);
            if !refs.is_empty() {
                ak_node.set_described_by(refs);
            }
        }
        if let Some(ref raw) = a11y.active_descendant {
            let refs = resolve_id_refs(scene, node_id, raw, id_lookup);
            if let Some(&first) = refs.first() {
                ak_node.set_active_descendant(first);
            }
        }
        if let Some(ref raw) = a11y.controls {
            let refs = resolve_id_refs(scene, node_id, raw, id_lookup);
            if !refs.is_empty() {
                ak_node.set_controls(refs);
            }
        }

        // Actions (explicit wire `a11y-actions` + implicit control actions).
        if a11y.actions.click {
            ak_node.add_action(Action::Click);
        }
        if a11y.actions.focus || focus_eligible {
            ak_node.add_action(Action::Focus);
        }
        if a11y.actions.set_value {
            ak_node.add_action(Action::SetValue);
        }
        if a11y.actions.increment {
            ak_node.add_action(Action::Increment);
        }
        if a11y.actions.decrement {
            ak_node.add_action(Action::Decrement);
        }
        if enabled && a11y.actions.expand {
            ak_node.add_action(Action::Expand);
        }
        if enabled && a11y.actions.collapse {
            ak_node.add_action(Action::Collapse);
        }
        // Expandable nodes offer the action that toggles their current state.
        if enabled && let Some(expanded) = a11y.expanded {
            ak_node.add_action(if expanded {
                Action::Collapse
            } else {
                Action::Expand
            });
        }
        if enabled
            && (a11y.actions.select
                || a11y.actions.add_to_selection
                || a11y.actions.remove_from_selection)
        {
            let mut custom_actions = Vec::new();
            if a11y.actions.select {
                custom_actions.push(CustomAction {
                    id: CUSTOM_ACTION_SELECT,
                    description: "Select".into(),
                });
            }
            if a11y.actions.add_to_selection {
                custom_actions.push(CustomAction {
                    id: CUSTOM_ACTION_ADD_TO_SELECTION,
                    description: "Add to selection".into(),
                });
            }
            if a11y.actions.remove_from_selection {
                custom_actions.push(CustomAction {
                    id: CUSTOM_ACTION_REMOVE_FROM_SELECTION,
                    description: "Remove from selection".into(),
                });
            }
            ak_node.add_action(Action::CustomAction);
            ak_node.set_custom_actions(custom_actions);
        }

        if kind == NodeKind::TextEdit {
            active_text_edits.push(node_id);
            if !text_edit_props.placeholder.is_empty() {
                ak_node.set_placeholder(text_edit_props.placeholder.clone());
            }
            if enabled {
                if !is_read_only {
                    ak_node.add_action(Action::SetValue);
                    ak_node.add_action(Action::ReplaceSelectedText);
                }
                ak_node.add_action(Action::SetTextSelection);
            }

            let is_focused = scene.focused() == Some(node_id);
            let mut run_nodes = Vec::new();
            let bridge = self.text_bridges.entry(node_id).or_default();

            // Temporarily extract `TextEditState` from `SceneNode` so we can pass
            // `&mut FontContext` + `&mut LayoutContext` without borrow conflicts.
            let mut edit_opt = scene.node_mut(node_id).and_then(|n| n.text_edit.take());
            if let Some(mut edit) = edit_opt.take() {
                // Expose displayed text (masked bullets in password mode) as value too.
                if a11y.value_text.is_none() {
                    ak_node.set_value(edit.displayed_text().to_owned());
                }
                let (anchor_byte, focus_byte) = edit.selection_endpoints();
                let selection =
                    (is_focused || anchor_byte != focus_byte).then_some((anchor_byte, focus_byte));
                let (font_cx, layout_cx) = scene.text_contexts_mut();
                bridge.build_text_runs_with_selection(
                    &mut run_nodes,
                    &mut ak_node,
                    edit.editor_mut(),
                    font_cx,
                    layout_cx,
                    (f64::from(pad.left), f64::from(pad.top)),
                    breaker,
                    selection,
                    |idx| text_run_node_id(node_id, idx),
                );
                if let Some(node) = scene.node_mut(node_id) {
                    node.text_edit = Some(edit);
                }
            }

            for (run_id, run_node) in run_nodes {
                out.insert(run_id, run_node);
            }
        } else if kind != NodeKind::Text {
            // Decorative (`a11y-hidden`) subtrees are left out entirely.
            let exposed: Vec<NodeId> = children
                .iter()
                .copied()
                .filter(|&cid| scene.node(cid).is_some_and(is_exposed))
                .collect();
            for &cid in &exposed {
                self.build_subtree(
                    scene,
                    cid,
                    id_lookup,
                    breaker,
                    out,
                    sidecar,
                    active_text_edits,
                );
            }
            if kind != NodeKind::Scroll
                && matches!(
                    role,
                    Role::Grid | Role::Table | Role::TreeGrid | Role::List | Role::Tree
                )
            {
                if !sidecar.scroll_metrics.contains_key(&ak_id)
                    && let Some(child_metrics) = exposed.iter().find_map(|&cid| {
                        sidecar.scroll_metrics.get(&scene_to_a11y_id(cid)).copied()
                    })
                {
                    sidecar.scroll_metrics.insert(ak_id, child_metrics);
                }
                if let Some(scroll_cid) = exposed
                    .iter()
                    .copied()
                    .find(|&cid| scene.node(cid).is_some_and(|n| n.kind == NodeKind::Scroll))
                {
                    let scroll_info = scene.node(scroll_cid).map(|sn| {
                        (
                            sn.scroll_props.is_virtual(),
                            sn.scroll_props.virtual_count.unwrap_or(0) as usize,
                            sn.scroll_props.virtual_window_start as usize,
                            sn.children.clone(),
                        )
                    });
                    if let Some((is_virtual, virtual_total, virtual_start, scroll_children)) =
                        scroll_info
                    {
                        let body_children: Vec<NodeId> = scroll_children
                            .iter()
                            .copied()
                            .filter(|&sc_cid| {
                                scene.node(sc_cid).is_some_and(|n| {
                                    is_exposed(n)
                                        && !n.layout_props.sticky.top
                                        && !n.layout_props.sticky.bottom
                                })
                            })
                            .collect();
                        let total_rows = if is_virtual {
                            virtual_total
                        } else {
                            a11y.row_count.unwrap_or(body_children.len())
                        };
                        let window_start = if is_virtual { virtual_start } else { 0 };
                        if a11y.row_count.is_none() {
                            ak_node.set_row_count(total_rows);
                        }
                        let mut col_headings: HashMap<usize, String> = HashMap::new();
                        collect_column_headings(scene, &exposed, out, &mut col_headings);
                        let col_count = a11y.col_count.unwrap_or_else(|| col_headings.len().max(1));

                        let mut snap_rows = Vec::new();
                        for (body_ordinal, sc_cid) in body_children.into_iter().enumerate() {
                            let Some(sc_node) = scene.node(sc_cid) else {
                                continue;
                            };
                            let logical_row = window_start.saturating_add(body_ordinal);

                            let target_row_cid = find_row_node_for_item(scene, sc_cid, out);
                            let target_row_node = scene.node(target_row_cid).unwrap_or(sc_node);
                            let row_ak_id = scene_to_a11y_id(target_row_cid);
                            let mut row_name = String::new();
                            let mut row_selected = false;
                            let row_stable_key = target_row_node
                                .a11y
                                .stable_key
                                .clone()
                                .or_else(|| sc_node.a11y.stable_key.clone());
                            let effective_row = target_row_node
                                .a11y
                                .row_index
                                .or(sc_node.a11y.row_index)
                                .unwrap_or(logical_row);
                            if let Some(row_ak) = out.get_mut(&row_ak_id) {
                                if row_ak.row_index().is_none() {
                                    row_ak.set_row_index(effective_row);
                                }
                                if row_ak.row_count().is_none()
                                    && matches!(row_ak.role(), Role::Row)
                                {
                                    row_ak.set_row_count(total_rows);
                                }
                                if let Some(lbl) = row_ak.label() {
                                    row_name = lbl.to_owned();
                                }
                                row_selected = row_ak.is_selected().unwrap_or(false);
                            }

                            let mut cell_values: Vec<String> = Vec::new();
                            stamp_row_cells(
                                scene,
                                target_row_cid,
                                effective_row,
                                total_rows,
                                col_count,
                                &col_headings,
                                out,
                                &mut cell_values,
                            );
                            if row_name.is_empty()
                                && let Some(first_val) = cell_values.first()
                            {
                                row_name.clone_from(first_val);
                                if let Some(row_ak) = out.get_mut(&row_ak_id) {
                                    row_ak.set_label(row_name.clone());
                                }
                            }
                            if is_virtual {
                                let key = row_stable_key.as_deref().unwrap_or(&row_name).to_owned();
                                snap_rows.push(VirtualRowEntry {
                                    row_index: effective_row,
                                    stable_slot: effective_row as u32,
                                    stable_key: row_stable_key,
                                    key,
                                    name: row_name,
                                    cell_values,
                                    selected: row_selected,
                                });
                            }
                        }

                        if is_virtual {
                            sidecar.virtual_collections.insert(
                                ak_id,
                                Arc::new(VirtualCollectionSnapshot {
                                    generation: 1,
                                    total_rows,
                                    column_count: col_count,
                                    rows: snap_rows,
                                }),
                            );
                        }
                    }
                }
            }
            // Virtualized tree views lay out rows as flat siblings tagged with
            // `a11y-level` (`1`, `2`, ...). Reconstruct the parent-child
            // `Role::TreeItem` hierarchy so screen readers and UIA clients can
            // navigate descendants inside expanded tree items.
            let mut direct_children: Vec<AkNodeId> = Vec::with_capacity(exposed.len());
            let mut tree_item_stack: Vec<(usize, AkNodeId)> = Vec::new();
            for &cid in &exposed {
                let ak_id = scene_to_a11y_id(cid);
                let item_level = out
                    .get(&ak_id)
                    .filter(|n| n.role() == Role::TreeItem)
                    .and_then(Node::level);
                if let Some(level) = item_level {
                    while tree_item_stack
                        .last()
                        .is_some_and(|&(prev_level, _)| prev_level >= level)
                    {
                        tree_item_stack.pop();
                    }
                    if let Some(&(_, parent_ak_id)) = tree_item_stack.last()
                        && let Some(parent_node) = out.get_mut(&parent_ak_id)
                    {
                        let mut nested = parent_node.children().to_vec();
                        nested.push(ak_id);
                        parent_node.set_children(nested);
                    } else {
                        direct_children.push(ak_id);
                    }
                    tree_item_stack.push((level, ak_id));
                } else {
                    tree_item_stack.clear();
                    direct_children.push(ak_id);
                }
            }
            if !direct_children.is_empty() {
                ak_node.set_children(direct_children);
            }
        }

        if kind == NodeKind::Layer {
            // Labelled marks become virtual `GraphicsSymbol` children, at
            // most `canvas-a11y-threshold` of them around the focused mark.
            let (marks, total) = scene.layer_a11y_marks(node_id);
            if marks.len() < total && a11y.description.is_none() {
                ak_node.set_description(too_many_marks(total));
            }
            if !marks.is_empty() {
                ak_node.set_children(
                    marks
                        .iter()
                        .map(|m| mark_node_id(node_id, m.id))
                        .collect::<Vec<_>>(),
                );
            }
            for m in marks {
                let mut mark = Node::new(Role::GraphicsSymbol);
                mark.set_label(m.label);
                if let Some(b) = m.bounds {
                    mark.set_bounds(AkRect {
                        x0: b.x0,
                        y0: b.y0,
                        x1: b.x1,
                        y1: b.y1,
                    });
                }
                mark.set_position_in_set(m.position);
                mark.set_size_of_set(total);
                if enabled {
                    mark.add_action(Action::Click);
                    mark.add_action(Action::Focus);
                }
                out.insert(mark_node_id(node_id, m.id), mark);
            }
        }

        out.insert(scene_to_a11y_id(node_id), ak_node);
    }

    /// Translate an incoming `accesskit::ActionRequest` into a `SceneAction`.
    #[must_use]
    pub fn translate_action(&self, request: &ActionRequest) -> Option<SceneAction> {
        if let Some((layer, mark_id)) = a11y_to_mark_id(request.target_node) {
            return match request.action {
                Action::Click => Some(SceneAction::MarkClick { layer, mark_id }),
                Action::Focus => Some(SceneAction::MarkFocus { layer, mark_id }),
                _ => None,
            };
        }
        let node = a11y_to_scene_id(request.target_node)?;
        match request.action {
            Action::Click => Some(SceneAction::Click { node }),
            Action::Focus => Some(SceneAction::Focus { node }),
            Action::Increment => Some(SceneAction::Increment { node }),
            Action::Decrement => Some(SceneAction::Decrement { node }),
            Action::Expand => Some(SceneAction::Expand { node }),
            Action::Collapse => Some(SceneAction::Collapse { node }),
            Action::SetValue => {
                let value = match request.data.as_ref()? {
                    ActionData::Value(v) => v.to_string(),
                    ActionData::NumericValue(n) => format_numeric(*n),
                    _ => return None,
                };
                Some(SceneAction::SetValue { node, value })
            }
            Action::SetTextSelection => {
                let ActionData::SetTextSelection(sel) = request.data.as_ref()? else {
                    return None;
                };
                let bridge = self.text_bridges.get(&node)?;
                let (anchor_byte, focus_byte) = bridge.text_selection_to_bytes(sel)?;
                Some(SceneAction::SetTextSelection {
                    node,
                    anchor_byte,
                    focus_byte,
                })
            }
            Action::ReplaceSelectedText => {
                let ActionData::Value(text) = request.data.as_ref()? else {
                    return None;
                };
                Some(SceneAction::ReplaceSelectedText {
                    node,
                    text: text.to_string(),
                })
            }
            Action::CustomAction => translate_custom_action(node, request.data.as_ref()?),
            _ => None,
        }
    }

    /// Apply a translated `SceneAction` directly onto `scene`, emitting the
    /// corresponding `SceneEvent`s (`Click`, `FocusChange`, `TextInput`, `A11yAction`).
    pub fn apply_action(&self, scene: &mut Scene, action: &SceneAction) {
        match action {
            SceneAction::MarkClick { layer, mark_id }
            | SceneAction::MarkFocus { layer, mark_id } => {
                let click = matches!(action, SceneAction::MarkClick { .. });
                let Some((canvas, key)) = scene
                    .node(*layer)
                    .and_then(|n| Some((n.parent?, n.layer_props.as_ref()?.key.clone())))
                else {
                    return;
                };
                let done = if click {
                    scene.click_mark(*layer, *mark_id)
                } else {
                    scene.focus_mark(*layer, *mark_id)
                };
                if done {
                    let verb = if click { "click" } else { "focus" };
                    scene.push_a11y_action(canvas, format!("mark:{key}:{mark_id}:{verb}"));
                }
            }
            SceneAction::Click { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_event(SceneEvent::Click { node: *node });
                    scene.push_a11y_action(*node, "click".to_owned());
                }
            }
            SceneAction::Focus { node } => {
                if scene.set_focus(Some(*node)) {
                    scene.push_a11y_action(*node, "focus".to_owned());
                }
            }
            SceneAction::Increment { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "increment".to_owned());
                }
            }
            SceneAction::Decrement { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "decrement".to_owned());
                }
            }
            SceneAction::Expand { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "expand".to_owned());
                }
            }
            SceneAction::Collapse { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "collapse".to_owned());
                }
            }
            SceneAction::SetValue { node, value } => {
                let is_writable_text_edit = scene.node(*node).is_some_and(|n| {
                    n.kind == NodeKind::TextEdit && n.is_enabled() && !n.is_read_only()
                });
                let is_text_edit = scene
                    .node(*node)
                    .is_some_and(|n| n.kind == NodeKind::TextEdit);
                if is_writable_text_edit {
                    scene.set_text(*node, value);
                    let committed = scene
                        .node(*node)
                        .and_then(|n| n.text_edit.as_ref())
                        .map_or_else(|| value.clone(), |e| e.committed_text());
                    scene.push_event(SceneEvent::TextInput {
                        node: *node,
                        text: committed,
                    });
                } else if !is_text_edit
                    && scene.is_live_in_tree(*node)
                    && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, format!("set-value:{value}"));
                }
            }
            SceneAction::SetTextSelection {
                node,
                anchor_byte,
                focus_byte,
            } => {
                let mut edit_opt = scene.node_mut(*node).and_then(|n| n.text_edit.take());
                if let Some(mut edit) = edit_opt.take() {
                    let (font_cx, layout_cx) = scene.text_contexts_mut();
                    edit.select_byte_range(*anchor_byte, *focus_byte, font_cx, layout_cx);
                    if let Some(n) = scene.node_mut(*node) {
                        n.text_edit = Some(edit);
                    }
                }
            }
            SceneAction::ReplaceSelectedText { node, text } => {
                let mut edit_opt = scene.node_mut(*node).and_then(|n| n.text_edit.take());
                let mut committed = None;
                if let Some(mut edit) = edit_opt.take() {
                    let (font_cx, layout_cx) = scene.text_contexts_mut();
                    if edit.replace_selected_text(text, font_cx, layout_cx) {
                        committed = Some(edit.committed_text());
                    }
                    if let Some(n) = scene.node_mut(*node) {
                        n.text_edit = Some(edit);
                    }
                }
                if let Some(text) = committed {
                    scene.push_event(SceneEvent::TextInput { node: *node, text });
                }
            }
            SceneAction::Select { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "select".to_owned());
                }
            }
            SceneAction::AddToSelection { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "add-to-selection".to_owned());
                }
            }
            SceneAction::RemoveFromSelection { node } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, "remove-from-selection".to_owned());
                }
            }
            SceneAction::RealizeRow { node, row_index } => {
                if scene.is_live_in_tree(*node) && scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    scene.push_a11y_action(*node, format!("realize-row:{row_index}"));
                }
            }
            SceneAction::ScrollToPercent {
                node,
                horizontal,
                vertical,
            } => {
                if !scene.is_live_in_tree(*node)
                    || !scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    return;
                }
                let scroll_target = scene.node(*node).and_then(|n| {
                    if n.kind == NodeKind::Scroll {
                        Some(*node)
                    } else {
                        n.children.iter().copied().find(|&cid| {
                            scene.node(cid).is_some_and(|c| c.kind == NodeKind::Scroll)
                        })
                    }
                });
                if let Some(scroll_id) = scroll_target
                    && let Some((cur_x, cur_y, content_w, content_h, view_w, view_h)) =
                        scene.node(scroll_id).map(|n| {
                            (
                                n.scroll_x,
                                n.scroll_y,
                                n.content_w,
                                n.content_h,
                                n.abs_rect.width().max(0.0),
                                n.abs_rect.height().max(0.0),
                            )
                        })
                {
                    let max_x = (content_w - view_w).max(0.0);
                    let max_y = (content_h - view_h).max(0.0);
                    let next_x =
                        horizontal.map_or(cur_x, |pct| (pct.clamp(0.0, 100.0) / 100.0) * max_x);
                    let next_y =
                        vertical.map_or(cur_y, |pct| (pct.clamp(0.0, 100.0) / 100.0) * max_y);
                    scene.scroll_to(scroll_id, next_x, next_y);
                }
                let fmt_opt = |v: Option<f64>| match v {
                    Some(p) if p.is_finite() => format_numeric(p.clamp(0.0, 100.0)),
                    _ => "none".to_owned(),
                };
                scene.push_a11y_action(
                    *node,
                    format!(
                        "scroll-to-percent:{},{}",
                        fmt_opt(*horizontal),
                        fmt_opt(*vertical)
                    ),
                );
            }
            SceneAction::ScrollByAmount {
                node,
                horizontal,
                vertical,
            } => {
                if !scene.is_live_in_tree(*node)
                    || !scene.node(*node).is_some_and(|n| n.is_enabled())
                {
                    return;
                }
                let scroll_target = scene.node(*node).and_then(|n| {
                    if n.kind == NodeKind::Scroll {
                        Some(*node)
                    } else {
                        n.children.iter().copied().find(|&cid| {
                            scene.node(cid).is_some_and(|c| c.kind == NodeKind::Scroll)
                        })
                    }
                });
                if let Some(scroll_id) = scroll_target
                    && let Some((cur_x, cur_y, view_w, view_h)) = scene.node(scroll_id).map(|n| {
                        (
                            n.scroll_x,
                            n.scroll_y,
                            n.abs_rect.width().max(0.0) as f32,
                            n.abs_rect.height().max(0.0) as f32,
                        )
                    })
                {
                    let dx = f64::from(scroll_amount_delta(*horizontal, view_w));
                    let dy = f64::from(scroll_amount_delta(*vertical, view_h));
                    scene.scroll_to(scroll_id, (cur_x + dx).max(0.0), (cur_y + dy).max(0.0));
                }
                scene.push_a11y_action(
                    *node,
                    format!(
                        "scroll-by-amount:{},{}",
                        horizontal.as_wire(),
                        vertical.as_wire()
                    ),
                );
            }
            SceneAction::FindItem {
                node,
                seq,
                property,
                start_after,
                value,
            } => {
                if scene.is_live_in_tree(*node) {
                    let start_str = start_after.map_or_else(String::new, |r| r.to_string());
                    scene.push_a11y_action(
                        *node,
                        format!("find-item:{seq}\0{property}\0{start_str}\0{value}"),
                    );
                }
            }
        }
    }

    /// Look up the retained `ParleyAccessBridge` for a `prim-text-edit` node.
    #[must_use]
    pub fn text_bridge(&self, node: NodeId) -> Option<&ParleyAccessBridge> {
        self.text_bridges.get(&node)
    }

    /// Look up the last emitted `accesskit::Node` by its `accesskit::NodeId`.
    #[must_use]
    pub fn emitted_node(&self, id: AkNodeId) -> Option<&Node> {
        self.prev_nodes.get(&id)
    }
}

/// Whether a scene node appears in the AccessKit tree: decorative
/// (`a11y-hidden`) subtrees and unlabelled canvas layers are left out.
fn is_exposed(node: &SceneNode) -> bool {
    !node.a11y.hidden
        && (node.kind != NodeKind::Layer
            || node.a11y.name.as_deref().is_some_and(|n| !n.is_empty()))
}

fn collect_a11y_ids(scene: &Scene, node_id: NodeId, out: &mut HashMap<String, Vec<NodeId>>) {
    let Some(node) = scene.node(node_id) else {
        return;
    };
    if !is_exposed(node) {
        return;
    }
    if let Some(ref a11y_id) = node.a11y.id {
        out.entry(a11y_id.clone()).or_default().push(node_id);
    }
    for &cid in &node.children {
        collect_a11y_ids(scene, cid, out);
    }
}

/// Resolve space/comma-separated `a11y-id` references, preferring the nearest
/// ancestor-scoped match before falling back to window-global lookup.
fn resolve_id_refs(
    scene: &Scene,
    from_node: NodeId,
    raw: &str,
    lookup: &HashMap<String, Vec<NodeId>>,
) -> Vec<AkNodeId> {
    let mut ancestors: Option<Vec<NodeId>> = None;
    raw.split(|c: char| c == ',' || c.is_whitespace())
        .filter(|tok| !tok.is_empty())
        .filter_map(|tok| {
            let candidates = lookup.get(tok)?;
            if candidates.is_empty() {
                return None;
            }
            if candidates.len() == 1 {
                return Some(scene_to_a11y_id(candidates[0]));
            }
            let chain = ancestors.get_or_insert_with(|| ancestor_chain(scene, from_node));
            let best = candidates
                .iter()
                .copied()
                .min_by_key(|&cand| scope_rank(scene, chain, cand))?;
            Some(scene_to_a11y_id(best))
        })
        .collect()
}

fn ancestor_chain(scene: &Scene, start: NodeId) -> Vec<NodeId> {
    let mut chain = Vec::new();
    let mut cur = Some(start);
    while let Some(id) = cur {
        chain.push(id);
        cur = scene.node(id).and_then(|n| n.parent);
    }
    chain
}

/// Rank candidate `cand` relative to `from_ancestors` (`[from, parent, ...]`).
/// Smaller `(lca_distance_from_node, cand_depth_below_lca)` wins.
fn scope_rank(scene: &Scene, from_ancestors: &[NodeId], cand: NodeId) -> (usize, usize) {
    let mut depth = 0usize;
    let mut cur = Some(cand);
    while let Some(id) = cur {
        if let Some(anc_dist) = from_ancestors.iter().position(|&a| a == id) {
            return (anc_dist, depth);
        }
        depth += 1;
        cur = scene.node(id).and_then(|n| n.parent);
    }
    (usize::MAX, depth)
}

fn translate_custom_action(node: NodeId, data: &ActionData) -> Option<SceneAction> {
    match data {
        ActionData::CustomAction(id) => match *id {
            CUSTOM_ACTION_SELECT => Some(SceneAction::Select { node }),
            CUSTOM_ACTION_ADD_TO_SELECTION => Some(SceneAction::AddToSelection { node }),
            CUSTOM_ACTION_REMOVE_FROM_SELECTION => Some(SceneAction::RemoveFromSelection { node }),
            CUSTOM_ACTION_REALIZE_ROW => Some(SceneAction::RealizeRow { node, row_index: 0 }),
            CUSTOM_ACTION_SCROLL_TO_PERCENT => Some(SceneAction::ScrollToPercent {
                node,
                horizontal: None,
                vertical: None,
            }),
            CUSTOM_ACTION_SCROLL_BY_AMOUNT => Some(SceneAction::ScrollByAmount {
                node,
                horizontal: ScrollAmount::NoAmount,
                vertical: ScrollAmount::NoAmount,
            }),
            _ => None,
        },
        ActionData::Value(raw) => {
            let (id_str, rest) = match raw.split_once(':') {
                Some((id, args)) => (id.trim(), Some(args)),
                None => (raw.trim(), None),
            };
            let id = id_str.parse::<i32>().ok()?;
            match id {
                CUSTOM_ACTION_SELECT => Some(SceneAction::Select { node }),
                CUSTOM_ACTION_ADD_TO_SELECTION => Some(SceneAction::AddToSelection { node }),
                CUSTOM_ACTION_REMOVE_FROM_SELECTION => {
                    Some(SceneAction::RemoveFromSelection { node })
                }
                CUSTOM_ACTION_REALIZE_ROW => {
                    let row_index = rest?.trim().parse::<usize>().ok()?;
                    Some(SceneAction::RealizeRow { node, row_index })
                }
                CUSTOM_ACTION_SCROLL_TO_PERCENT => {
                    let (h_s, v_s) = rest?.split_once(',')?;
                    let horizontal = parse_optional_percent(h_s)?;
                    let vertical = parse_optional_percent(v_s)?;
                    Some(SceneAction::ScrollToPercent {
                        node,
                        horizontal,
                        vertical,
                    })
                }
                CUSTOM_ACTION_SCROLL_BY_AMOUNT => {
                    let (h_s, v_s) = rest?.split_once(',')?;
                    let horizontal = ScrollAmount::from_wire(h_s)?;
                    let vertical = ScrollAmount::from_wire(v_s)?;
                    Some(SceneAction::ScrollByAmount {
                        node,
                        horizontal,
                        vertical,
                    })
                }
                CUSTOM_ACTION_FIND_ITEM => {
                    let mut parts = rest?.splitn(4, '\0');
                    let seq = parts.next()?.trim().parse::<u64>().ok()?;
                    let property = parts.next()?.to_owned();
                    let start_raw = parts.next()?.trim();
                    let start_after = if start_raw.is_empty() {
                        None
                    } else {
                        Some(start_raw.parse::<usize>().ok()?)
                    };
                    let value = parts.next()?.to_owned();
                    Some(SceneAction::FindItem {
                        node,
                        seq,
                        property,
                        start_after,
                        value,
                    })
                }
                _ => None,
            }
        }
        _ => None,
    }
}

/// Parse an optional scroll percentage token (`"none"` / `"-1"` -> `Some(None)`,
/// finite `0.0..=100.0` -> `Some(Some(p))`, malformed -> `None`).
fn parse_optional_percent(token: &str) -> Option<Option<f64>> {
    let trimmed = token.trim();
    if trimmed.eq_ignore_ascii_case("none") {
        return Some(None);
    }
    let val = trimmed.parse::<f64>().ok()?;
    if !val.is_finite() {
        return None;
    }
    if val < 0.0 {
        Some(None)
    } else {
        Some(Some(val.clamp(0.0, 100.0)))
    }
}

fn scroll_amount_delta(amount: ScrollAmount, view_extent: f32) -> f32 {
    let small = (view_extent * 0.1).max(40.0);
    let large = (view_extent * 0.9).max(small);
    match amount {
        ScrollAmount::LargeDecrement => -large,
        ScrollAmount::SmallDecrement => -small,
        ScrollAmount::NoAmount => 0.0,
        ScrollAmount::SmallIncrement => small,
        ScrollAmount::LargeIncrement => large,
    }
}

fn resolve_role(
    kind: NodeKind,
    explicit: Option<A11yRole>,
    input_mode: InputMode,
    multiline: bool,
) -> Role {
    match explicit {
        Some(A11yRole::Table) => Role::Table,
        Some(A11yRole::Grid) => Role::Grid,
        Some(A11yRole::TreeGrid) => Role::TreeGrid,
        Some(A11yRole::Header) => Role::Header,
        Some(A11yRole::Row) => Role::Row,
        Some(A11yRole::Cell) => Role::Cell,
        Some(A11yRole::ColumnHeader) => Role::ColumnHeader,
        Some(A11yRole::RowHeader) => Role::RowHeader,
        Some(A11yRole::RowGroup) => Role::RowGroup,
        Some(A11yRole::Tree) => Role::Tree,
        Some(A11yRole::TreeItem) => Role::TreeItem,
        Some(A11yRole::MenuBar) => Role::MenuBar,
        Some(A11yRole::Menu) => Role::Menu,
        Some(A11yRole::MenuItem) => Role::MenuItem,
        Some(A11yRole::Dialog) => Role::Dialog,
        Some(A11yRole::Tooltip) => Role::Tooltip,
        Some(A11yRole::Splitter) => Role::Splitter,
        Some(A11yRole::Status) => Role::Status,
        Some(A11yRole::Alert) => Role::Alert,
        Some(A11yRole::Navigation) => Role::Navigation,
        Some(A11yRole::Button) => Role::Button,
        Some(A11yRole::Link) => Role::Link,
        Some(A11yRole::CheckBox) => Role::CheckBox,
        Some(A11yRole::Switch) => Role::Switch,
        Some(A11yRole::Radio) => Role::RadioButton,
        Some(A11yRole::RadioGroup) => Role::RadioGroup,
        Some(A11yRole::Slider) => Role::Slider,
        Some(A11yRole::SpinButton) => Role::SpinButton,
        Some(A11yRole::TextInput) => text_input_role(input_mode, multiline),
        Some(A11yRole::MultilineTextInput) => text_input_role(input_mode, true),
        Some(A11yRole::Search) => {
            if kind == NodeKind::TextEdit {
                Role::SearchInput
            } else {
                Role::Search
            }
        }
        Some(A11yRole::Group) => Role::Group,
        Some(A11yRole::Region) => Role::Region,
        Some(A11yRole::Heading) => Role::Heading,
        Some(A11yRole::Progress) => Role::ProgressIndicator,
        Some(A11yRole::Disclosure) => Role::DisclosureTriangle,
        Some(A11yRole::Separator) => Role::Splitter,
        Some(A11yRole::Image) => Role::Image,
        Some(A11yRole::Label) => Role::Label,
        Some(A11yRole::TabList) => Role::TabList,
        Some(A11yRole::Tab) => Role::Tab,
        Some(A11yRole::TabPanel) => Role::TabPanel,
        Some(A11yRole::ComboBox) => Role::ComboBox,
        Some(A11yRole::ListBox) => Role::ListBox,
        Some(A11yRole::ListBoxOption) => Role::ListBoxOption,
        Some(A11yRole::Toolbar) => Role::Toolbar,
        Some(A11yRole::GraphicsDocument) => Role::GraphicsDocument,
        Some(A11yRole::GraphicsObject) => Role::GraphicsObject,
        Some(A11yRole::GraphicsSymbol) => Role::GraphicsSymbol,
        Some(A11yRole::Figure) => Role::Figure,
        Some(A11yRole::List) => Role::List,
        Some(A11yRole::ListItem) => Role::ListItem,
        Some(A11yRole::Generic) => Role::GenericContainer,
        None => match kind {
            NodeKind::Text => Role::Label,
            NodeKind::TextEdit => text_input_role(input_mode, multiline),
            NodeKind::Scroll => Role::ScrollView,
            NodeKind::Box | NodeKind::Shape => Role::GenericContainer,
            // A read-only canvas is a picture; an interactive one (focusable,
            // see `build_subtree`) is promoted to a graphics document.
            NodeKind::Canvas => Role::Image,
            NodeKind::Layer => Role::GraphicsObject,
            NodeKind::Image => Role::Image,
        },
    }
}

const fn text_input_role(input_mode: InputMode, multiline: bool) -> Role {
    match input_mode {
        InputMode::Password => Role::PasswordInput,
        InputMode::Plain if multiline => Role::MultilineTextInput,
        InputMode::Plain => Role::TextInput,
    }
}

fn format_numeric(n: f64) -> String {
    if n.fract() == 0.0 && n.is_finite() && n.abs() < (i64::MAX as f64) {
        format!("{}", n as i64)
    } else {
        format!("{n}")
    }
}

/// Collect `Role::ColumnHeader` labels keyed by `column_index` inside a grid/table subtree.
fn collect_column_headings(
    scene: &Scene,
    roots: &[NodeId],
    out: &HashMap<AkNodeId, Node>,
    headings: &mut HashMap<usize, String>,
) {
    let mut stack: Vec<NodeId> = roots.to_vec();
    while let Some(id) = stack.pop() {
        let Some(node) = scene.node(id) else {
            continue;
        };
        if !is_exposed(node) {
            continue;
        }
        let ak_id = scene_to_a11y_id(id);
        if let Some(ak) = out.get(&ak_id) {
            if ak.role() == Role::ColumnHeader {
                let col_idx = ak.column_index().unwrap_or(headings.len());
                if let Some(lbl) = ak.label() {
                    headings.insert(col_idx, lbl.to_owned());
                }
                continue;
            }
            if matches!(
                ak.role(),
                Role::Grid | Role::Table | Role::TreeGrid | Role::List | Role::Tree
            ) {
                continue;
            }
        }
        for &cid in node.children.iter().rev() {
            stack.push(cid);
        }
    }
}

/// Resolve the semantic `Role::Row` / `Role::ListItem` / `Role::TreeItem` node
/// for a direct body child of a collection scroll viewport (stepping through a
/// single `Role::GenericContainer` row wrapper such as `FluentCollections.list_view`).
fn find_row_node_for_item(scene: &Scene, item_id: NodeId, out: &HashMap<AkNodeId, Node>) -> NodeId {
    let ak_id = scene_to_a11y_id(item_id);
    if out.get(&ak_id).is_some_and(|ak| {
        matches!(
            ak.role(),
            Role::Row | Role::ListItem | Role::ListBoxOption | Role::TreeItem
        )
    }) {
        return item_id;
    }
    if let Some(node) = scene.node(item_id) {
        for &cid in &node.children {
            let child_ak = scene_to_a11y_id(cid);
            if out.get(&child_ak).is_some_and(|ak| {
                matches!(
                    ak.role(),
                    Role::Row | Role::ListItem | Role::ListBoxOption | Role::TreeItem
                )
            }) {
                return cid;
            }
        }
    }
    item_id
}

/// Propagate logical `row_index`, `row_count`, `col_count`, and canonical cell label
/// (`"<heading>, Row <row+1>"`) onto `Role::Cell` descendants of a virtualized row,
/// and collect cell values in column order for `VirtualRowEntry`.
#[allow(clippy::too_many_arguments)]
fn stamp_row_cells(
    scene: &Scene,
    row_id: NodeId,
    row_index: usize,
    total_rows: usize,
    total_cols: usize,
    col_headings: &HashMap<usize, String>,
    out: &mut HashMap<AkNodeId, Node>,
    cell_values: &mut Vec<String>,
) {
    let mut stack: Vec<NodeId> = scene
        .node(row_id)
        .map(|n| n.children.iter().copied().rev().collect())
        .unwrap_or_default();
    let mut cell_ord = 0usize;
    while let Some(id) = stack.pop() {
        let Some(node) = scene.node(id) else {
            continue;
        };
        if !is_exposed(node) {
            continue;
        }
        let ak_id = scene_to_a11y_id(id);
        let is_cell = out.get(&ak_id).is_some_and(|ak| ak.role() == Role::Cell);
        if is_cell {
            let col_idx = out
                .get(&ak_id)
                .and_then(Node::column_index)
                .unwrap_or(cell_ord);
            cell_ord = cell_ord.saturating_add(1);
            let value_text = out
                .get(&ak_id)
                .and_then(|ak| ak.value().map(str::to_owned))
                .unwrap_or_else(|| first_text_in_subtree(scene, id));
            if let Some(ak) = out.get_mut(&ak_id) {
                if ak.row_index().is_none() {
                    ak.set_row_index(row_index);
                }
                if ak.column_index().is_none() {
                    ak.set_column_index(col_idx);
                }
                if ak.row_count().is_none() {
                    ak.set_row_count(total_rows);
                }
                if ak.column_count().is_none() {
                    ak.set_column_count(total_cols);
                }
                if ak.label().is_none_or(str::is_empty) {
                    let heading = col_headings.get(&col_idx).map_or("", String::as_str);
                    let cell_label = if heading.is_empty() {
                        format!("Row {}, Column {}", row_index + 1, col_idx + 1)
                    } else {
                        format!("{heading}, Row {}", row_index + 1)
                    };
                    ak.set_label(cell_label);
                }
            }
            if cell_values.len() <= col_idx {
                cell_values.resize(col_idx + 1, String::new());
            }
            cell_values[col_idx] = value_text;
            continue;
        }
        for &cid in node.children.iter().rev() {
            stack.push(cid);
        }
    }
}

fn first_text_in_subtree(scene: &Scene, root: NodeId) -> String {
    let mut stack = vec![root];
    while let Some(id) = stack.pop() {
        let Some(node) = scene.node(id) else {
            continue;
        };
        if node.kind == NodeKind::Text && !node.text_content.is_empty() {
            return node.text_content.clone();
        }
        for &cid in node.children.iter().rev() {
            stack.push(cid);
        }
    }
    String::new()
}

#[cfg(test)]
mod v040_a11y_schema_tests {
    use accesskit::Role;
    use host_scene::{NodeId, NodeKind, Scene};

    use super::{A11yTree, scene_to_a11y_id};

    #[test]
    fn maps_all_six_new_roles_and_extended_a11y_properties() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        scene.create_node(root, NodeKind::Box);

        let role_cases = [
            (NodeId(10), "row-group", Role::RowGroup),
            (NodeId(11), "menu-bar", Role::MenuBar),
            (NodeId(12), "navigation", Role::Navigation),
            (NodeId(13), "tab-panel", Role::TabPanel),
            (NodeId(14), "alert", Role::Alert),
            (NodeId(15), "spin-button", Role::SpinButton),
        ];
        let mut children = Vec::new();
        for (id, role_word, _) in role_cases {
            scene.create_node(id, NodeKind::Box);
            scene.set_attr(id, "a11y-role", role_word);
            scene.set_attr(id, "a11y-id", &format!("n-{}", id.0));
            children.push(id);
        }

        // SpinButton with required, pos_in_set, set_size, active_descendant, controls
        let spin = NodeId(15);
        scene.set_attr(spin, "a11y-required", "true");
        scene.set_attr(spin, "a11y-pos-in-set", "2");
        scene.set_attr(spin, "a11y-set-size", "7");
        scene.set_attr(spin, "a11y-active-descendant", "n-13");
        scene.set_attr(spin, "a11y-controls", "n-13 n-14");
        scene.set_attr(NodeId(12), "a11y-landmark", "true");

        scene.set_children(root, &children);
        scene.set_root(Some(root));

        let mut tree = A11yTree::new();
        let update = tree.build_initial_update(&mut scene, "Test");
        let by_id: std::collections::HashMap<_, _> = update.nodes.into_iter().collect();

        for (id, _, expected_role) in role_cases {
            let node = by_id.get(&scene_to_a11y_id(id)).expect("node exposed");
            assert_eq!(node.role(), expected_role);
        }

        let spin_node = by_id.get(&scene_to_a11y_id(spin)).expect("spin node");
        assert!(spin_node.is_required());
        assert_eq!(spin_node.position_in_set(), Some(2));
        assert_eq!(spin_node.size_of_set(), Some(7));
        assert_eq!(
            spin_node.active_descendant(),
            Some(scene_to_a11y_id(NodeId(13)))
        );
        assert_eq!(
            spin_node.controls(),
            &[scene_to_a11y_id(NodeId(13)), scene_to_a11y_id(NodeId(14))]
        );
        assert!(scene.node(NodeId(12)).unwrap().a11y.landmark);
    }
}
