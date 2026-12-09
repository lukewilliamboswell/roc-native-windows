//! Top-level single-surface `SceneHost` bridge helpers:
//! - Incremental wire reconciliation (`sync_wire_changes`) avoiding O(N) walks
//!   on single-node `#text` / attribute edits.
//! - Status bar bottom inset layout/present and window shader backdrop
//!   invalidation.
//! - Node bitmap attachment for both `prim-image` (`image`/`asset-image`/
//!   `shader-view`) and `prim-box` shader backdrops (via a synthetic absolute
//!   `NodeKind::Image` child behind real content).
//! - Client-space drop-target hit-testing & `drop-active` highlight state.
//! - Focus, Tab/Shift+Tab, blur, and `SCENE_HOSTS` overlay lookup helpers.

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::rc::Rc;

use accesskit_windows::QueuedEvents;
use host_scene::{NodeId, NodeKind};
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};

use crate::Result;
use crate::wire::{Changes, Key as WireKey, Kind as WireKind, Tree as WireTree};

use super::choice::{ChoiceKind, ChoiceTarget};
use super::collections::{CollectionKind, CollectionTarget};
use super::split_pane::SplitTarget;
use super::{
    SCENE_HOSTS, SceneHost, SceneWireEvent, apply_text_shortcuts, client_area_animation,
    default_attr_value, find_theme_carrier_child, has_non_empty, is_semantic_attr, notify_root,
    overlay, resolve_attr_value, system_facts,
};

/// Synthetic `NodeId` tag bit (bit 59) for `prim-box` shader backdrop
/// `NodeKind::Image` children, distinct from text runs (bit 63), `choice.rs`
/// (bit 62), `collections.rs` (bit 61), and `split_pane.rs` (bit 60).
const SYNTH_SHADER_BG_TAG: u64 = 1 << 59;

const fn shader_bg_synth_id(owner: NodeId) -> NodeId {
    NodeId(SYNTH_SHADER_BG_TAG | (owner.0 & 0x00FF_FFFF_FFFF_FFFF))
}

/// Convert top-down premultiplied BGRA8 (`crate::raster::Pixels.bgra`) into
/// top-down premultiplied RGBA8 for `host_scene::Scene::set_image_premul_rgba`.
pub(crate) fn bgra_to_rgba(bgra: &[u8]) -> Vec<u8> {
    let mut rgba = bgra.to_vec();
    for px in rgba.as_chunks_mut::<4>().0 {
        px.swap(0, 2);
    }
    rgba
}

/// Find the live `(HWND, Rc<RefCell<SceneHost>>)` whose scene root is
/// `NodeId(root_key as u64)` (used to resolve open `OverlayBridge` dialog
/// surfaces without mutating `overlay_bridge.rs`).
pub(crate) fn find_host_for_root(root_key: WireKey) -> Option<(HWND, Rc<RefCell<SceneHost>>)> {
    let target = NodeId(root_key as u64);
    SCENE_HOSTS.with(|map| {
        for (&hwnd_usize, weak) in map.borrow().iter() {
            if let Some(rc) = weak.upgrade()
                && rc
                    .try_borrow()
                    .is_ok_and(|h| h.scene.root() == Some(target))
            {
                return Some((hwnd_usize as HWND, rc));
            }
        }
        None
    })
}

/// Find any live `SceneHost` on this UI thread currently containing `node`.
pub(crate) fn find_host_containing_node(node: NodeId) -> Option<Rc<RefCell<SceneHost>>> {
    SCENE_HOSTS.with(|map| {
        for weak in map.borrow().values() {
            if let Some(rc) = weak.upgrade()
                && rc.try_borrow().is_ok_and(|h| h.scene.node(node).is_some())
            {
                return Some(rc);
            }
        }
        None
    })
}

impl SceneHost {
    /// Bind the owning HWND onto the internal `Compositor` so offscreen
    /// `capture_bgra` calls can resolve baked window shader backdrops even
    /// before the first `present()`.
    pub(crate) fn bind_compositor_hwnd(&mut self) {
        self.compositor.set_hwnd(self.hwnd);
    }

    /// Reserve `inset_px` physical pixels at the bottom of the client area for
    /// a native `StatusBar` so DirectComposition and layout never overlap it.
    pub(crate) fn set_bottom_inset_px(&mut self, inset_px: u32) {
        self.compositor.set_bottom_inset_px(inset_px);
    }

    /// Currently reserved bottom inset in physical pixels.
    #[cfg(test)]
    pub(crate) fn bottom_inset_px(&self) -> u32 {
        self.compositor.bottom_inset_px()
    }

    /// Force a full upload on the next present because the window backdrop
    /// (such as a baked shader) changed.
    pub(crate) fn invalidate_backdrop_no_present(&mut self) {
        self.compositor.invalidate_backdrop();
    }

    /// Force a full upload after the window shader backdrop finishes baking
    /// and present immediately.
    pub(crate) fn invalidate_backdrop_and_present(&mut self) -> Result<()> {
        self.compositor.invalidate_backdrop();
        self.present_with_inset()
    }

    /// Measure natural scene height in DIPs for a given width (used to size
    /// modal `ui-dialog` surfaces before positioning and showing them).
    pub(crate) fn measure_height_dip(&mut self, width_dip: f32) -> f32 {
        let scale = self.scale();
        self.layout_scene_with_splits(width_dip.max(1.0), 2000.0, scale);
        self.scene
            .root()
            .and_then(|id| self.scene.node(id))
            .map_or(0.0, |node| {
                let own = node.abs_rect.height() as f32;
                if node.kind == NodeKind::Scroll {
                    node.content_h.max(own)
                } else {
                    own
                }
            })
    }

    /// Lay out the scene to match the HWND's client rect minus any reserved
    /// bottom status-bar inset.
    pub(crate) fn layout_to_client_with_inset(&mut self) -> (u32, u32) {
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w > 0 && eff_h > 0 {
            let scale = self.scale();
            self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
        }
        (w, eff_h)
    }

    /// Render and present the scene respecting any reserved bottom inset.
    pub(crate) fn present_with_inset(&mut self) -> Result<()> {
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w == 0 || eff_h == 0 {
            return Ok(());
        }
        let scale = self.scale();
        self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
        self.compositor
            .present(self.hwnd, &mut self.scene, w, h, scale)?;
        self.collect_scene_events();
        if !self.pending_wire_events.is_empty() {
            notify_root(self.hwnd);
        }
        self.sync_animation_timer();
        Ok(())
    }

    /// Present respecting any bottom inset only when `scene.damage().is_dirty()`.
    pub(crate) fn present_with_inset_if_dirty(&mut self) -> Result<()> {
        if self.scene.damage().is_dirty() {
            self.present_with_inset()?;
        }
        Ok(())
    }

    /// Incremental wire reconciliation for a top-level `SceneHost`.
    ///
    /// When `changes` contains only `#text` or plain-attribute updates on
    /// already-synced non-widget nodes (no structure changes, removals, or
    /// moves), updates only those nodes in O(K) instead of walking the whole
    /// wire tree. Falls back to `sync_wire_tree` for structural/widget updates.
    pub(crate) fn sync_wire_changes(
        &mut self,
        tree: &WireTree,
        root_key: WireKey,
        changes: &Changes,
    ) -> Result<Option<QueuedEvents>> {
        if changes.removed.is_empty()
            && changes.structure.is_empty()
            && changes.moved.is_empty()
            && !changes.changed.is_empty()
            && self.scene.root() == Some(NodeId(root_key as u64))
            && self.can_fast_sync_changes(tree, root_key, changes)
        {
            return self.apply_fast_sync_changes(tree, changes);
        }
        let events = self.sync_wire_tree(tree, root_key)?;
        if self.compositor.bottom_inset_px() > 0 {
            self.layout_to_client_with_inset();
        }
        Ok(events)
    }

    fn can_fast_sync_changes(&self, tree: &WireTree, root_key: WireKey, changes: &Changes) -> bool {
        for &key in &changes.changed {
            if !tree.contains(key) {
                return false;
            }
            let node = tree.node(key);
            match &node.kind {
                WireKind::Text => {
                    let Some(parent) = tree.parent(key) else {
                        return false;
                    };
                    let parent_id = NodeId(parent as u64);
                    if self.synced_nodes.get(&parent_id) != Some(&NodeKind::Text) {
                        return false;
                    }
                    if self.choices.contains_key(&parent_id)
                        || self.collections.contains_key(&parent_id)
                        || self.split_panes.contains_key(&parent_id)
                    {
                        return false;
                    }
                }
                WireKind::Element(tag) => {
                    if key != root_key && overlay::bridge::is_overlay_node(tree, key) {
                        return false;
                    }
                    let id = NodeId(key as u64);
                    let Some(&synced_kind) = self.synced_nodes.get(&id) else {
                        // A changed node outside this scene (e.g. inside an overlay or
                        // wrapper) requires checking whether it affects a projected widget.
                        if self.is_inside_projected_or_carrier(tree, key, root_key) {
                            return false;
                        }
                        continue;
                    };
                    if NodeKind::from_tag(tag) != Some(synced_kind) {
                        return false;
                    }
                    let spec_kind = node.attr("spec-kind");
                    if self.choices.contains_key(&id)
                        || self.collections.contains_key(&id)
                        || self.split_panes.contains_key(&id)
                        || ChoiceKind::from_spec_kind(spec_kind).is_some()
                        || CollectionKind::from_spec_kind(spec_kind).is_some()
                        || matches!(
                            spec_kind,
                            Some(
                                "split-pane" | "context-menu" | "panel-theme" | "scroll-view-theme"
                            )
                        )
                    {
                        return false;
                    }
                    if (spec_kind == Some("panel")
                        && find_theme_carrier_child(tree, key, "panel-theme").is_some())
                        || (spec_kind == Some("scroll-view")
                            && find_theme_carrier_child(tree, key, "scroll-view-theme").is_some())
                    {
                        return false;
                    }
                }
                WireKind::Comment => {}
            }
        }
        true
    }

    fn is_inside_projected_or_carrier(
        &self,
        tree: &WireTree,
        key: WireKey,
        root_key: WireKey,
    ) -> bool {
        let mut cur = Some(key);
        while let Some(k) = cur {
            if !tree.contains(k) {
                return false;
            }
            let node = tree.node(k);
            if matches!(
                node.attr("spec-kind"),
                Some("panel-theme" | "scroll-view-theme")
            ) {
                return true;
            }
            let id = NodeId(k as u64);
            if self.choices.contains_key(&id)
                || self.collections.contains_key(&id)
                || self.split_panes.contains_key(&id)
            {
                return true;
            }
            if k == root_key {
                break;
            }
            cur = tree.parent(k);
        }
        false
    }

    fn apply_fast_sync_changes(
        &mut self,
        tree: &WireTree,
        changes: &Changes,
    ) -> Result<Option<QueuedEvents>> {
        self.measure_cache = None;
        let now_ms = self.now_ms();
        self.scene.set_now_ms(now_ms);
        self.scene.set_reduced_motion(!client_area_animation());
        self.scene.set_forced_colors(
            system_facts::ContrastPalette::read_live().map(|p| p.forced_colors()),
        );

        let mut updated_texts: HashSet<WireKey> = HashSet::new();
        for &key in &changes.changed {
            if !tree.contains(key) {
                continue;
            }
            let node = tree.node(key);
            match &node.kind {
                WireKind::Text => {
                    if let Some(parent) = tree.parent(key)
                        && updated_texts.insert(parent)
                    {
                        let parent_id = NodeId(parent as u64);
                        let text = tree.caption(parent);
                        self.ensure_fonts_for_text(&text);
                        self.scene.set_text(parent_id, &text);
                    }
                }
                WireKind::Element(_) => {
                    let id = NodeId(key as u64);
                    let Some(&kind) = self.synced_nodes.get(&id) else {
                        continue;
                    };
                    self.scene.set_observes_size(id, node.listens("size"));
                    let prev_attrs = self.synced_attrs.remove(&id).unwrap_or_default();
                    let mut effective_attrs = node.attrs.clone();
                    if kind == NodeKind::Canvas
                        && !has_non_empty(&effective_attrs, "canvas-focus-ring")
                    {
                        effective_attrs.insert(
                            "canvas-focus-ring".to_owned(),
                            "@stroke.focus.outer;@stroke.focus.inner".to_owned(),
                        );
                    }
                    let mut next_attrs = BTreeMap::new();
                    let mut shortcuts_dirty = false;
                    let mut has_semantic = false;
                    for (k, v) in &effective_attrs {
                        if is_semantic_attr(k, v) {
                            has_semantic = true;
                        }
                        if k == "font-asset" && !v.is_empty() && prev_attrs.get(k) != Some(v) {
                            self.ensure_font_asset(v);
                        }
                        if matches!(
                            k.as_str(),
                            "value"
                                | "edit-value"
                                | "placeholder"
                                | "edit-placeholder"
                                | "a11y-name"
                                | "a11y-value-text"
                        ) {
                            self.ensure_fonts_for_text(v);
                        }
                        if k == "text-style" || k == "text-tone" {
                            if prev_attrs.get(k) != Some(v) {
                                shortcuts_dirty = true;
                            }
                            next_attrs.insert(k.clone(), v.clone());
                            continue;
                        }
                        let controlled_drift = kind == NodeKind::TextEdit
                            && matches!(k.as_str(), "value" | "edit-value")
                            && !self
                                .pending_wire_events
                                .iter()
                                .any(|ev| ev.node == key && ev.event == "input")
                            && self
                                .scene
                                .node(id)
                                .and_then(|n| n.text_edit.as_ref())
                                .is_some_and(|e| e.committed_text() != *v);
                        if prev_attrs.get(k) != Some(v) || controlled_drift {
                            let resolved = resolve_attr_value(&self.tokens, k, v);
                            self.scene.set_attr(id, k, &resolved);
                            if matches!(
                                k.as_str(),
                                "font-family"
                                    | "font-size"
                                    | "font-weight"
                                    | "text-line-height"
                                    | "color"
                            ) && v.is_empty()
                            {
                                shortcuts_dirty = true;
                            }
                        }
                        next_attrs.insert(k.clone(), v.clone());
                    }
                    for old_k in prev_attrs.keys() {
                        if !next_attrs.contains_key(old_k) {
                            if old_k == "text-style" {
                                for &field in &[
                                    "font-family",
                                    "font-size",
                                    "font-weight",
                                    "text-line-height",
                                ] {
                                    if !has_non_empty(&next_attrs, field) {
                                        self.scene.set_attr(id, field, default_attr_value(field));
                                    }
                                }
                                continue;
                            }
                            if old_k == "text-tone" {
                                if !has_non_empty(&next_attrs, "color") {
                                    self.scene
                                        .set_attr(id, "color", default_attr_value("color"));
                                }
                                continue;
                            }
                            self.scene.set_attr(id, old_k, default_attr_value(old_k));
                            if matches!(
                                old_k.as_str(),
                                "font-family"
                                    | "font-size"
                                    | "font-weight"
                                    | "text-line-height"
                                    | "color"
                            ) {
                                shortcuts_dirty = true;
                            }
                        }
                    }
                    if shortcuts_dirty {
                        apply_text_shortcuts(&mut self.scene, &self.tokens, id, &next_attrs);
                    }
                    if has_semantic {
                        self.tokenized_nodes.insert(id);
                    } else {
                        self.tokenized_nodes.remove(&id);
                    }
                    self.synced_attrs.insert(id, next_attrs);
                    if kind == NodeKind::Text && updated_texts.insert(key) {
                        let text = tree.caption(key);
                        self.ensure_fonts_for_text(&text);
                        self.scene.set_text(id, &text);
                    }
                }
                WireKind::Comment => {}
            }
        }

        self.scene.sync_completed();
        self.collect_scene_events();
        self.sync_animation_timer();
        self.layout_to_client_with_inset();
        Ok(self.a11y.sync(&mut self.scene, &self.title))
    }

    #[cfg(test)]
    pub(crate) fn canvas_focus_ring_debug(&self, id: NodeId) -> Option<String> {
        self.scene
            .node(id)
            .map(|n| format!("{:?}", n.canvas_props.focus_ring))
    }

    /// Physical pixel size `(width, height)` of a laid-out scene node, or
    /// `None` if the node is absent or empty.
    pub(crate) fn node_pixel_size(&self, id: NodeId) -> Option<(i32, i32)> {
        let rect = self.scene.node(id)?.abs_rect;
        let scale = f64::from(self.scale());
        let w = (rect.width() * scale).round() as i32;
        let h = (rect.height() * scale).round() as i32;
        (w > 0 && h > 0).then_some((w, h))
    }

    /// Client-space physical pixel `RECT` of a laid-out scene node, mapped
    /// through its world affine transform.
    pub(crate) fn node_client_rect(&self, id: NodeId) -> Option<RECT> {
        let node = self.scene.node(id)?;
        let rect = node.abs_rect;
        if rect.width() <= 0.0 || rect.height() <= 0.0 {
            return None;
        }
        let affine = node.world_affine();
        let tl = affine * rect.origin();
        let mut br_local = rect.origin();
        br_local.x = rect.x1;
        br_local.y = rect.y1;
        let br = affine * br_local;
        let scale = f64::from(self.scale());
        Some(RECT {
            left: (tl.x * scale).round() as i32,
            top: (tl.y * scale).round() as i32,
            right: (br.x * scale).round() as i32,
            bottom: (br.y * scale).round() as i32,
        })
    }

    /// Attach a premultiplied RGBA8 bitmap to either a `prim-image` node
    /// directly OR a `prim-box` shader card (via an absolute synthetic
    /// `NodeKind::Image` child inserted behind its real children). Does not
    /// present immediately so callers can batch multiple uploads into one frame.
    pub(crate) fn set_node_image_premul_rgba(
        &mut self,
        id: NodeId,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        let Some(kind) = self.scene.node(id).map(|n| n.kind) else {
            return false;
        };
        match kind {
            NodeKind::Image => self.scene.set_image_premul_rgba(id, width, height, pixels),
            NodeKind::Box => {
                let bg_id = self.ensure_box_shader_bg_node(id);
                self.scene
                    .set_image_premul_rgba(bg_id, width, height, pixels)
            }
            _ => false,
        }
    }

    /// If `id` is a `prim-box` with an already-created synthetic shader
    /// backdrop image child, re-attach it as child 0 (after `sync_wire_tree`
    /// overwrites `id`'s children list) and synchronize its corner radius.
    pub(crate) fn ensure_box_shader_bg_attached(&mut self, id: NodeId) {
        let bg_id = shader_bg_synth_id(id);
        if self.scene.node(bg_id).is_none() {
            return;
        }
        let Some(node) = self.scene.node(id) else {
            self.scene.remove_node(bg_id);
            return;
        };
        if node.kind != NodeKind::Box {
            self.scene.remove_node(bg_id);
            return;
        }
        let radius = node.effective_radius();
        let existing_children = node.children.clone();
        self.scene.set_attr(bg_id, "radius", &format!("{radius}"));
        if existing_children.first().copied() != Some(bg_id) {
            let mut next = Vec::with_capacity(existing_children.len() + 1);
            next.push(bg_id);
            next.extend(existing_children.into_iter().filter(|&c| c != bg_id));
            self.scene.set_children(id, &next);
        }
    }

    fn ensure_box_shader_bg_node(&mut self, owner: NodeId) -> NodeId {
        let bg_id = shader_bg_synth_id(owner);
        if self.scene.node(bg_id).is_none() {
            self.scene.create_node(bg_id, NodeKind::Image);
            self.scene.set_attr(bg_id, "layout-pos", "absolute");
            self.scene.set_attr(bg_id, "layout-inset", "0");
            self.scene.set_attr(bg_id, "layout-w", "100%");
            self.scene.set_attr(bg_id, "layout-h", "100%");
            self.scene.set_attr(bg_id, "image-fit", "fill");
            self.scene.set_attr(bg_id, "pick", "none");
        }
        self.ensure_box_shader_bg_attached(owner);
        bg_id
    }

    /// Remove any retained bitmap attached to `id` (or its synthetic shader
    /// backdrop child if `id` is a `prim-box`).
    pub(crate) fn clear_node_image(&mut self, id: NodeId) {
        let bg_id = shader_bg_synth_id(id);
        if let Some(node) = self.scene.node(id) {
            if node.kind == NodeKind::Image {
                self.scene.clear_image(id);
            } else if node.children.contains(&bg_id) {
                let remaining: Vec<NodeId> = node
                    .children
                    .iter()
                    .copied()
                    .filter(|&c| c != bg_id)
                    .collect();
                self.scene.set_children(id, &remaining);
            }
        }
        if self.scene.node(bg_id).is_some() {
            self.scene.remove_node(bg_id);
        }
    }

    /// Return the natural bitmap dimensions `(w, h)` for a `prim-image` node
    /// or a `prim-box` shader backdrop's synthetic image child.
    #[cfg(test)]
    pub(crate) fn node_image_natural_size(&self, id: NodeId) -> Option<(u32, u32)> {
        self.scene
            .image_natural_size(id)
            .or_else(|| self.scene.image_natural_size(shader_bg_synth_id(id)))
    }

    /// Hit-test `client_pt` (physical pixels in client coordinates) against
    /// scene nodes in `candidates` (typically `spec-kind="file-drop-target"`),
    /// preferring the deepest/topmost matching node.
    pub(crate) fn hit_test_drop_target(
        &self,
        client_pt: POINT,
        candidates: &BTreeSet<WireKey>,
    ) -> Option<WireKey> {
        if candidates.is_empty() {
            return None;
        }
        let scale = f64::from(self.scale());
        let x_dip = f64::from(client_pt.x) / scale;
        let y_dip = f64::from(client_pt.y) / scale;

        // Primary path: walk up from `Scene::hit_test` (respects z-order,
        // clipping, scroll offsets, transforms, and rounded bounds).
        if let Some(hit) = self.scene.hit_test(x_dip as f32, y_dip as f32) {
            let mut cur = Some(self.resolve_owner_node(hit));
            while let Some(id) = cur {
                let key = id.0 as WireKey;
                if candidates.contains(&key) {
                    return Some(key);
                }
                cur = self.scene.node(id).and_then(|n| n.parent);
            }
        }

        // Geometric fallback for transparent / non-pickable drop zones: check
        // each candidate's world-transformed bounds and clipping ancestors,
        // selecting the deepest matching node.
        let mut best: Option<(usize, WireKey)> = None;
        for &key in candidates {
            let id = NodeId(key as u64);
            let Some(node) = self.scene.node(id) else {
                continue;
            };
            if node.abs_rect.width() <= 0.0 || node.abs_rect.height() <= 0.0 {
                continue;
            }
            let mut pt = node.abs_rect.origin();
            pt.x = x_dip;
            pt.y = y_dip;
            let local = node.world_affine().inverse() * pt;
            if !node.abs_rect.contains(local) {
                continue;
            }
            // Verify all clipping ancestors contain `pt`.
            let mut clipped = false;
            let mut depth = 0usize;
            let mut anc = node.parent;
            while let Some(parent_id) = anc {
                depth += 1;
                let Some(parent) = self.scene.node(parent_id) else {
                    break;
                };
                if parent.paint_props.clip || parent.kind == NodeKind::Scroll {
                    let anc_local = parent.world_affine().inverse() * pt;
                    if !parent.abs_rect.contains(anc_local) {
                        clipped = true;
                        break;
                    }
                }
                anc = parent.parent;
            }
            if !clipped && best.is_none_or(|(best_depth, _)| depth >= best_depth) {
                best = Some((depth, key));
            }
        }
        best.map(|(_, key)| key)
    }

    /// Toggle active drag-over visual highlight (`drop-active`) on a scene
    /// `file-drop-target` node, restoring its wire paint attributes when cleared.
    pub(crate) fn set_drop_target_active(
        &mut self,
        key: WireKey,
        active: bool,
        accent_border: &str,
        accent_tint: &str,
    ) {
        let id = NodeId(key as u64);
        if self.scene.node(id).is_none() {
            return;
        }
        self.scene
            .set_attr(id, "drop-active", if active { "true" } else { "false" });
        if active {
            self.scene.set_attr(id, "border-color", accent_border);
            self.scene.set_attr(id, "border-width", "2");
            let has_wire_fill = self
                .synced_attrs
                .get(&id)
                .and_then(|attrs| attrs.get("fill"))
                .is_some_and(|v| !v.is_empty() && v != "none" && v != "transparent");
            if !has_wire_fill {
                self.scene.set_attr(id, "fill", accent_tint);
            }
        } else {
            let prev = self.synced_attrs.get(&id);
            for attr in ["border-color", "border-width", "fill"] {
                let val = prev
                    .and_then(|attrs| attrs.get(attr))
                    .map(String::as_str)
                    .unwrap_or_else(|| default_attr_value(attr));
                let resolved = resolve_attr_value(&self.tokens, attr, val);
                self.scene.set_attr(id, attr, &resolved);
            }
        }
        let _ = self.present_with_inset_if_dirty();
    }

    /// Clear keyboard focus inside this scene (for `Engine.ref` blur).
    pub(crate) fn clear_focus(&mut self) -> Option<QueuedEvents> {
        self.scene.set_focus(None);
        self.collect_scene_events();
        let _ = self.present_with_inset_if_dirty();
        self.a11y.sync(&mut self.scene, &self.title)
    }

    /// Map a scene node (including synthetic choice/collection/split-pane nodes)
    /// back to its owning wire `NodeId`.
    fn resolve_owner_node(&self, id: NodeId) -> NodeId {
        if let Some(target) = self.resolve_choice_target(id) {
            return match target {
                ChoiceTarget::ComboHeader { owner }
                | ChoiceTarget::ListScroll { owner }
                | ChoiceTarget::ListRow { owner, .. } => owner,
            };
        }
        if let Some(target) = self.resolve_collection_target(id) {
            return match target {
                CollectionTarget::ListScroll { owner }
                | CollectionTarget::ListHeader { owner, .. }
                | CollectionTarget::ListRow { owner, .. }
                | CollectionTarget::TreeScroll { owner }
                | CollectionTarget::TreeRow { owner, .. }
                | CollectionTarget::TreeChevron { owner, .. }
                | CollectionTarget::GridScroll { owner }
                | CollectionTarget::GridHeader { owner, .. }
                | CollectionTarget::GridCell { owner, .. }
                | CollectionTarget::GridEditor { owner } => owner,
            };
        }
        if let Some(target) = self.resolve_split_target(id) {
            return match target {
                SplitTarget::Bar { owner } => owner,
            };
        }
        id
    }

    /// Return the owning wire key of the currently focused node in this scene.
    pub(crate) fn focused_wire_key(&self) -> Option<WireKey> {
        let focused = self.scene.focused()?;
        let owner = self.resolve_owner_node(focused);
        Some(owner.0 as WireKey)
    }

    /// Return whether `target` (or any descendant / projected widget child of
    /// `target`) currently holds keyboard focus in this scene.
    pub(crate) fn node_has_focus(&self, target: NodeId) -> bool {
        let Some(focused) = self.scene.focused() else {
            return false;
        };
        let resolved = self.resolve_owner_node(focused);
        let mut cur = Some(resolved);
        while let Some(id) = cur {
            if id == target {
                return true;
            }
            cur = self.scene.node(id).and_then(|n| n.parent);
        }
        false
    }

    /// Advance or reverse Tab focus inside this scene for spec `(tab)` / `(shift-tab)`.
    pub(crate) fn spec_tab(&mut self, shift: bool) -> (Vec<SceneWireEvent>, Option<QueuedEvents>) {
        if shift {
            let _ = self.scene.focus_prev();
        } else {
            let _ = self.scene.focus_next();
        }
        self.collect_scene_events();
        let _ = self.present_with_inset_if_dirty();
        let a11y = self.a11y.sync(&mut self.scene, &self.title);
        (self.drain_wire_events(), a11y)
    }

    /// Focus `target` (or its projected control / first focusable descendant)
    /// for spec `(focus ...)`.
    pub(crate) fn spec_focus_node(
        &mut self,
        target: NodeId,
    ) -> Result<(Vec<SceneWireEvent>, Option<QueuedEvents>)> {
        let effective = self
            .choices
            .get(&target)
            .map(|w| w.control_node_id())
            .or_else(|| {
                self.collections
                    .get(&target)
                    .map(super::CollectionWidget::focus_node_id)
            })
            .or_else(|| self.split_panes.get(&target).map(|w| w.bar_node_id()))
            .or_else(|| self.first_focusable_in(target))
            .ok_or("control is not focusable")?;
        if !self.scene.set_focus(Some(effective)) {
            return Err("control is not focusable".into());
        }
        self.collect_scene_events();
        let _ = self.present_with_inset_if_dirty();
        let a11y = self.a11y.sync(&mut self.scene, &self.title);
        Ok((self.drain_wire_events(), a11y))
    }

    fn first_focusable_in(&self, root: NodeId) -> Option<NodeId> {
        let mut stack = vec![root];
        while let Some(id) = stack.pop() {
            let Some(node) = self.scene.node(id) else {
                continue;
            };
            if node.is_focus_eligible() {
                return Some(id);
            }
            for &child in node.children.iter().rev() {
                stack.push(child);
            }
        }
        None
    }

    /// Hit-test a screen point against this scene and return the owning wire key
    /// (used for `WM_CONTEXTMENU` fallback in single-surface mode).
    pub(crate) fn hit_test_screen_wire_key(&self, screen_pt: POINT) -> Option<WireKey> {
        let (x_dip, y_dip) = self.screen_to_dip(screen_pt);
        let hit = self.scene.hit_test(x_dip as f32, y_dip as f32)?;
        let owner = self.resolve_owner_node(hit);
        Some(owner.0 as WireKey)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bgra_to_rgba_swaps_red_and_blue_preserving_premul_alpha() {
        let bgra = [0x10u8, 0x20, 0x80, 0xC0, 0x00, 0x40, 0xFF, 0xFF];
        assert_eq!(
            bgra_to_rgba(&bgra),
            vec![0x80, 0x20, 0x10, 0xC0, 0xFF, 0x40, 0x00, 0xFF]
        );
    }
}
