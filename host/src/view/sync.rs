//! Full and incremental wire-tree reconciliation, styling, and layout fingerprinting.

use super::layout_bridge::number;
use super::*;

#[derive(Clone, Copy, Eq, PartialEq)]
pub(super) enum StatusChange {
    None,
    /// Its texts or pane widths.
    Parts,
    /// It appeared or went, which changes the content's height.
    Presence,
}

#[derive(Clone, Copy)]
enum ParentTarget {
    Skip,
    Owned(Key),
    Open,
}

#[derive(Default)]
struct TargetCache {
    parents: HashMap<Key, ParentTarget>,
    path: Vec<Key>,
}

/// How far `Surface::sync_view` leaves the walk to go below a node.
pub(super) enum Below {
    /// Every child is synced as a node of the content.
    Children,
    /// The node reads its own subtree, such as a list's rows.
    Nothing,
}

impl Surface {
    /// Carry the palette into the frame, status bar and every control, then
    /// release brushes that no control uses any more.
    pub(super) fn restyle(&mut self, tree: &Tree) -> Result<()> {
        self.brushes.begin();
        let background = self.palette.background();
        let brush = self.brushes.get(background);
        // A switch between light and dark redraws the frame and every
        // child, so a control that recolours need not invalidate itself as
        // well (paint-9).
        let dark = self.palette.dark();
        let switched = self.framed.is_some_and(|framed| framed != dark);
        let repaint = std::mem::take(&mut self.repaint);
        let redrawn = native::covered(switched || repaint, || {
            let redrawn = theme::frame(self.window, &self.palette, brush, self.framed);
            self.overlays.set_dark(dark);
            self.style_status();
            self.style_node(tree, self.content, background, None)
                .map(|()| redrawn)
        })?;
        self.framed = Some(dark);
        self.brushes.sweep();
        self.propagate_scene_tokens();
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_backdrop_colorref(background);
            host.invalidate_backdrop_no_present();
        }
        if repaint && !redrawn {
            native::redraw(
                self.window,
                RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
            );
        }
        Ok(())
    }

    pub(super) fn style_status(&mut self) {
        if let Some(status) = &self.status {
            let palette = &self.palette;
            let background = palette.background();
            let brush = self.brushes.get(background);
            theme::ground::set_outer_bg(status.handle, background, false);
            theme::set_colors(
                status.handle,
                brush,
                background,
                palette.foreground_on(background),
                palette.dark(),
                false,
                palette.high_contrast(),
                palette.rtl(),
            );
        }
    }

    /// Style `key` and its subtree on `background`, adding each styled
    /// key to `styled` when given.
    fn style_node(
        &mut self,
        tree: &Tree,
        key: Key,
        mut background: u32,
        mut styled: Option<&mut HashSet<Key>>,
    ) -> Result<()> {
        work::count(Op::StyleVisit);
        let node = tree.node(key);
        let Kind::Element(tag) = &node.kind else {
            return Ok(());
        };
        if tag == "ui-dialog" || crate::scene::overlay::bridge::is_overlay_node(tree, key) {
            return Ok(());
        }
        if self.views.contains_key(&key) {
            background = self.style_view(tree, key, background)?;
            if let Some(styled) = styled.as_deref_mut() {
                styled.insert(key);
            }
            let kind = self.views[&key].kind;
            if kind.owns_subtree() {
                return Ok(());
            }
        }
        for &child in &node.children {
            self.style_node(tree, child, background, styled.as_deref_mut())?;
        }
        Ok(())
    }

    /// Restyle one view with the background its ancestors give it, as the
    /// full walk would. A panel whose background changed restyles its
    /// subtree, since its descendants inherit it.
    /// Adds the keys a panel's subtree restyle styled to `styled`.
    fn style_one(&mut self, tree: &Tree, key: Key, styled: &mut HashSet<Key>) -> Result<()> {
        let Some(view) = self.views.get(&key) else {
            return Ok(());
        };
        work::count(Op::StyleVisit);
        let before = view.surface_color;
        let background = self.inherited_background(tree, key);
        let below = self.style_view(tree, key, background)?;
        if self.views[&key].kind == Control::Panel && before != Some(below) {
            for &child in &tree.node(key).children {
                self.style_node(tree, child, below, Some(styled))?;
            }
        }
        Ok(())
    }

    /// The background the nearest non-transparent panel above `key`
    /// paints, or the window's.
    fn inherited_background(&self, tree: &Tree, key: Key) -> u32 {
        let mut at = key;
        while at != self.content {
            let Some(parent) = tree.parent(at) else { break };
            if let Some(view) = self.views.get(&parent)
                && view.kind == Control::Panel
            {
                let node = tree.node(parent);
                let (surface, border, radius) = panel_style(node);
                if surface != PanelSurface::Transparent {
                    let outer = self.inherited_background(tree, parent);
                    let fill = self
                        .palette
                        .panel(outer, surface, border, radius)
                        .background;
                    return self.cards.fill(parent).unwrap_or(fill);
                }
            }
            at = parent;
        }
        self.palette.background()
    }

    /// Style the view mounted for `key` on `background`, and return the
    /// background its children sit on.
    fn style_view(&mut self, tree: &Tree, key: Key, mut background: u32) -> Result<u32> {
        let node = tree.node(key);
        let outer_background = background;
        if let Some(view) = self.views.get_mut(&key) {
            let self_paints_shader = matches!(
                view.kind,
                Control::Panel | Control::Image | Control::FileDropTarget | Control::Scene
            );
            theme::ground::set_outer_bg(view.handle, outer_background, self_paints_shader);
            if !view.label.is_null() {
                theme::ground::set_outer_bg(view.label, outer_background, true);
            }
            if view.kind == Control::Panel {
                let (surface, border, radius) = panel_style(node);
                let panel = self.palette.panel(background, surface, border, radius);
                let panel = self.cards.style(
                    key,
                    view.handle,
                    node,
                    surface,
                    panel,
                    self.palette.high_contrast(),
                )?;
                background = panel.background;
                view.surface_color = Some(background);
                view.paint(panel)?;
            } else if view.kind == Control::SplitPane
                && let Some(split) = &view.split_pane
            {
                split.set_colors(self.palette.splitter(background));
            }
            if !view.label.is_null() {
                let label = self.palette.text(background, "primary", "start", false);
                if let Some(style) = &mut view.label_style {
                    style.update(label);
                } else {
                    view.label_style = Some(StyledWindow::new(view.label, label)?);
                }
            }
            if let Some(picture) = &mut view.picture {
                picture.set_background(background);
            }
            if let Some(shader) = &mut view.shader {
                shader.set_background(background);
            }
            let fill = background;
            let colors = (fill, self.palette.foreground_on(fill), self.palette.dark());
            let brush = self.brushes.get(fill);
            let chrome_brush = self.brushes.get(background);
            apply_colors(
                view,
                colors,
                brush,
                chrome_brush,
                background,
                self.palette.high_contrast(),
                self.palette.rtl(),
            );
            self.decorate(tree, key, fill, background);
        }
        Ok(background)
    }

    /// Record the custom-drawn parts a control paints with: accent
    /// selection, column headers, Fluent push buttons, Fluent tabs
    /// and drop targets, and slider and progress fills. Each falls back to
    /// native drawing when `None`.
    fn decorate(&self, tree: &Tree, key: Key, _fill: u32, background: u32) {
        let Some(view) = self.views.get(&key) else {
            return;
        };
        let node = tree.node(key);
        let palette = &self.palette;
        if view.kind == Control::FileDropTarget {
            let borderless = node.attr("drop-style") == Some("borderless");
            let show_label = !view.props.hide_label && !view.props.label.is_empty();
            let radius = number(node, "radius", 8).clamp(0, 64);
            let config = palette
                .drop_target(background)
                .map(|colors| theme::DropTargetConfig {
                    colors,
                    borderless,
                    show_label,
                    radius,
                    rtl: palette.rtl(),
                });
            theme::set_drop_target(view.handle, config);
        }
    }

    /// Bring the whole window up to date with the tree: visit every node,
    /// restyle every control and lay the window out again. This is the
    /// reference that `sync_changed` must match. It runs on a surface's
    /// first sync, when its content root changes, in the spec verify
    /// mode's fresh twins, in the differential tests, and for every batch
    /// under `ROC_WINDOWS_FULL_SYNC=1`.
    /// If `self.content` is (or wraps via `""` / `"ui-window-content"` /
    /// `"ui-dialog-content"`) a single pure-primitive `prim-*` root, return
    /// that primitive element's `Key` so the window mounts directly on top-level
    /// `Surface.scene_host` (`allow_dcomp = true`) with zero child HWNDs.
    fn primitive_scene_root(&self, tree: &Tree) -> Option<Key> {
        let mut cur = self.content;
        loop {
            if !tree.contains(cur) {
                return None;
            }
            let node = tree.node(cur);
            let Kind::Element(tag) = &node.kind else {
                return None;
            };
            if crate::scene::is_primitive_tag(tag) {
                return subtree_is_pure_primitive(tree, cur).then_some(cur);
            }
            if matches!(tag.as_str(), "" | "ui-window-content" | "ui-dialog-content") {
                let mut elems =
                    node.children.iter().copied().filter(|&c| {
                        tree.contains(c) && matches!(tree.node(c).kind, Kind::Element(_))
                    });
                let only = elems.next()?;
                if elems.next().is_some() {
                    return None;
                }
                cur = only;
                continue;
            }
            return None;
        }
    }

    fn sync_top_level_scene(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        scene_root: Key,
        appearance: Appearance,
        changes: Option<&Changes>,
    ) -> Result<bool> {
        self.content = wrapper.content;
        let root_changed = self.scene_root != Some(scene_root);
        self.scene_root = Some(scene_root);
        let (restyle, _font_relayout) = self.set_appearance(appearance)?;
        let backdrop_changed = self.backdrop != wrapper.backdrop;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        let status_change = self.sync_status(wrapper.status)?;

        if !self.views.is_empty() {
            let doomed: Vec<Key> = self.views.keys().copied().collect();
            self.hide_doomed(&doomed);
            self.prune(|_| false);
        }

        let background = self.palette.background();
        let dark = self.palette.dark();
        if restyle || self.framed.is_none() {
            self.brushes.begin();
            let brush = self.brushes.get(background);
            theme::frame(self.window, &self.palette, brush, self.framed);
            self.overlays.set_dark(dark);
            self.framed = Some(dark);
            self.brushes.sweep();
        }
        if status_change == StatusChange::Presence || restyle {
            self.style_status();
        }
        let bar_height = if status_change != StatusChange::None || !self.mounted {
            self.arrange_status_height()?
        } else {
            self.status_height_px
        };
        let inset_changed = bar_height != self.status_height_px;
        self.status_height_px = bar_height;

        if !self.mounted || restyle || backdrop_changed || status_change == StatusChange::Presence {
            self.sync_ground()?;
        }

        let fresh_host = self.scene_host.is_none();
        if fresh_host {
            // Single-surface scenes handle scrolling via `prim-scroll`; clear
            // any legacy top-level `WS_VSCROLL` range so no stray Win32
            // scrollbar paints over DirectComposition.
            let empty = SCROLLINFO {
                cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
                fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
                ..SCROLLINFO::default()
            };
            native::set_scroll_info(self.window, SB_VERT, &empty, false);
            let title = window_text(self.window);
            let handle = crate::scene::SceneHandle::new(self.window, true, title);
            {
                let mut host = handle.borrow_mut();
                host.bind_compositor_hwnd();
                host.set_assets_dir(self.assets.clone());
            }
            self.scene_host = Some(handle);
        }

        let full_walk = fresh_host || root_changed || changes.is_none();
        let mut top_font_loaded = false;
        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            host.set_dpi(self.dpi);
            host.set_backdrop_colorref(background);
            host.set_bottom_inset_px(bar_height);
            top_font_loaded = self
                .appearance
                .font
                .as_ref()
                .is_some_and(|f| host.ensure_font_asset(&f.asset));
            host.set_tokens(self.scene_tokens(top_font_loaded));
            if restyle || backdrop_changed {
                host.invalidate_backdrop_no_present();
            }
            let a11y_events = match changes {
                Some(changes) if !fresh_host && !root_changed => {
                    host.sync_wire_changes(tree, scene_root, changes)?
                }
                _ => {
                    let ev = host.sync_wire_tree(tree, scene_root)?;
                    if bar_height > 0 {
                        host.layout_to_client_with_inset();
                    }
                    ev
                }
            };
            if let Some(events) = a11y_events {
                self.pending_a11y.push(events);
            }
        }

        let had_drop_targets = !self.scene_drop_targets.is_empty();
        let (touched_images, touched_shaders) = if full_walk {
            self.rebuild_scene_registries(tree, scene_root);
            (
                self.scene_images.iter().copied().collect::<BTreeSet<_>>(),
                self.scene_shader_keys
                    .iter()
                    .copied()
                    .collect::<BTreeSet<_>>(),
            )
        } else {
            self.update_scene_registries_incremental(tree, scene_root, changes.unwrap())
        };
        let drop_targets_changed = had_drop_targets != !self.scene_drop_targets.is_empty();
        self.check_default_button()?;

        let mut dirty_images = touched_images;
        let mut dirty_shaders = touched_shaders;
        if restyle {
            dirty_shaders.extend(self.scene_shader_keys.iter().copied());
        }
        let pending_rasters = std::mem::take(&mut self.raster_changes);
        for key in pending_rasters {
            if !tree.contains(key) {
                continue;
            }
            for at in std::iter::once(key).chain(tree.parent(key)) {
                if self.scene_images.contains(&at) {
                    dirty_images.insert(at);
                }
                if self.scene_shader_keys.contains(&at) {
                    dirty_shaders.insert(at);
                }
            }
        }

        self.sync_scene_media(
            tree,
            &dirty_images,
            &dirty_shaders,
            full_walk || inset_changed || changes.is_some_and(|c| !c.structure.is_empty()),
        )?;

        if let Some(active_drop) = self.active_scene_drop.get() {
            if !self.scene_drop_targets.contains(&active_drop) {
                self.set_scene_drop_active(None);
            } else if let Some(host) = &self.scene_host {
                let (border, tint) = if dark {
                    ("#60CDFFFF", "#60CDFF1F")
                } else {
                    ("#0067C0FF", "#0067C014")
                };
                host.borrow_mut()
                    .set_drop_target_active(active_drop, true, border, tint);
            }
        }

        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            if fresh_host
                || root_changed
                || restyle
                || backdrop_changed
                || inset_changed
                || status_change == StatusChange::Presence
            {
                host.present_with_inset()?;
            } else {
                host.present_with_inset_if_dirty()?;
            }
        }

        let tokens = self.scene_tokens(top_font_loaded);
        self.overlays.set_tokens(tokens);
        self.sync_overlays(tree)?;
        self.mounted = true;
        Ok(fresh_host || root_changed || drop_targets_changed)
    }

    fn rebuild_scene_registries(&mut self, tree: &Tree, scene_root: Key) {
        self.default_buttons.clear();
        self.overlay_keys.clear();
        self.scene_drop_targets.clear();
        self.scene_images.clear();
        self.scene_shader_keys.clear();
        self.overlays.clear_attr_tooltips();
        collect_scene_registries(
            tree,
            scene_root,
            &mut self.default_buttons,
            &mut self.overlay_keys,
            &mut self.scene_drop_targets,
            &mut self.scene_images,
            &mut self.scene_shader_keys,
            &mut self.overlays,
        );
    }

    fn update_scene_registries_incremental(
        &mut self,
        tree: &Tree,
        scene_root: Key,
        changes: &Changes,
    ) -> (BTreeSet<Key>, BTreeSet<Key>) {
        let mut dirty_images = BTreeSet::new();
        let mut dirty_shaders = BTreeSet::new();
        if !changes.removed.is_empty() {
            for &key in &changes.removed {
                self.default_buttons.remove(&key);
                self.overlay_keys.remove(&key);
                self.scene_drop_targets.remove(&key);
                self.scene_images.remove(&key);
                self.scene_assets.remove(&key);
                self.scene_rasters.remove(&key);
                self.scene_shader_keys.remove(&key);
                self.scene_shaders.remove(&key);
                self.raster_inputs.remove(&key);
                self.overlays.remove_attr_tooltip(key);
            }
        }
        for &key in changes
            .changed
            .iter()
            .chain(changes.structure.iter())
            .chain(changes.moved.iter())
        {
            if !tree.contains(key) {
                continue;
            }
            let node = tree.node(key);
            let Kind::Element(tag) = &node.kind else {
                continue;
            };
            if tag == "ui-dialog" || !belongs_to_content(tree, key, scene_root) {
                continue;
            }
            if crate::scene::overlay::bridge::is_overlay_node(tree, key) {
                self.overlay_keys.insert(key);
                continue;
            }
            self.overlay_keys.remove(&key);
            if has_overlay_ancestor(tree, key, scene_root) {
                continue;
            }
            if node.attr("window-default").is_some_and(enabled_flag) {
                self.default_buttons.insert(key);
            } else {
                self.default_buttons.remove(&key);
            }
            if let Some(tip) = node.attr("tooltip") {
                self.overlays.set_attr_tooltip(key, tip);
            } else {
                self.overlays.remove_attr_tooltip(key);
            }
            if crate::scene::is_primitive_tag(tag)
                && node.attr("spec-kind") == Some("file-drop-target")
            {
                self.scene_drop_targets.insert(key);
            } else {
                self.scene_drop_targets.remove(&key);
            }
            if is_scene_shader_node(tag, node) {
                self.scene_shader_keys.insert(key);
                dirty_shaders.insert(key);
            } else {
                self.scene_shader_keys.remove(&key);
            }
            if is_scene_image_node(tag, node) {
                self.scene_images.insert(key);
                dirty_images.insert(key);
            } else {
                self.scene_images.remove(&key);
            }
            // A raster child (`ui-image-raster` / `ui-shader-raster`) changing
            // touches its parent image or shader-view.
            if let Some(parent) = tree.parent(key) {
                if self.scene_images.contains(&parent) {
                    dirty_images.insert(parent);
                }
                if self.scene_shader_keys.contains(&parent) {
                    dirty_shaders.insert(parent);
                }
            }
        }
        (dirty_images, dirty_shaders)
    }

    pub(super) fn apply_pending_scene_rasters(&mut self, tree: &Tree) -> Result<bool> {
        let mut dirty_images = BTreeSet::new();
        let mut dirty_shaders = BTreeSet::new();
        for key in std::mem::take(&mut self.raster_changes) {
            if !tree.contains(key) {
                continue;
            }
            for at in std::iter::once(key).chain(tree.parent(key)) {
                if self.scene_images.contains(&at) {
                    dirty_images.insert(at);
                }
                if self.scene_shader_keys.contains(&at) {
                    dirty_shaders.insert(at);
                }
            }
        }
        if dirty_images.is_empty() && dirty_shaders.is_empty() {
            return Ok(false);
        }
        self.sync_scene_media(tree, &dirty_images, &dirty_shaders, false)?;
        Ok(true)
    }

    pub(super) fn refresh_scene_shaders(&mut self, tree: &Tree, all: bool) -> Result<()> {
        if self.scene_shader_keys.is_empty() {
            return Ok(());
        }
        let dirty: BTreeSet<Key> = if all {
            self.scene_shader_keys.iter().copied().collect()
        } else {
            BTreeSet::new()
        };
        self.sync_scene_media(tree, &BTreeSet::new(), &dirty, all)
    }

    pub(super) fn sync_scene_media(
        &mut self,
        tree: &Tree,
        dirty_images: &BTreeSet<Key>,
        dirty_shaders: &BTreeSet<Key>,
        resync_structure: bool,
    ) -> Result<()> {
        // Drop stale shader/image state and detach removed synthetic backdrop nodes.
        let removed_shaders: Vec<Key> = self
            .scene_shaders
            .keys()
            .copied()
            .filter(|k| !self.scene_shader_keys.contains(k))
            .collect();
        if !removed_shaders.is_empty()
            && let Some(host) = &self.scene_host
        {
            let mut host = host.borrow_mut();
            for key in &removed_shaders {
                host.clear_node_image(host_scene::NodeId(*key as u64));
            }
        }
        for key in removed_shaders {
            self.scene_shaders.remove(&key);
        }
        self.scene_assets
            .retain(|k, _| self.scene_images.contains(k));
        self.scene_rasters
            .retain(|k, _| self.scene_images.contains(k));

        // 1. Sync `prim-image` (`spec-kind="image"` and `spec-kind="asset-image"`).
        for &key in dirty_images {
            if !tree.contains(key) || !self.scene_images.contains(&key) {
                continue;
            }
            let node = tree.node(key);
            let is_asset =
                node.attr("spec-kind") == Some("asset-image") || node.attr("asset").is_some();
            if is_asset && self.raster(key).is_none() {
                let name = node.attr("asset").unwrap_or("");
                let needs_decode = self
                    .scene_assets
                    .get(&key)
                    .is_none_or(|(cached_name, _)| cached_name != name);
                if needs_decode {
                    let decoded = if name.is_empty() {
                        None
                    } else {
                        decode_scene_asset(&self.assets, name).ok()
                    };
                    self.scene_assets
                        .insert(key, (name.to_owned(), decoded.clone()));
                    if let Some(host) = &self.scene_host {
                        let mut host = host.borrow_mut();
                        let id = host_scene::NodeId(key as u64);
                        if let Some(pixels) = decoded {
                            let rgba = crate::scene::surface_bridge::bgra_to_rgba(&pixels.bgra);
                            host.set_node_image_premul_rgba(id, pixels.width, pixels.height, rgba);
                        } else {
                            host.clear_node_image(id);
                        }
                    }
                }
            } else {
                let pixels = self.scene_image_raster(tree, key);
                let changed = match (self.scene_rasters.get(&key), &pixels) {
                    (None, Some(_)) => true,
                    (None, None) => false,
                    (Some(None), None) => false,
                    (Some(Some(old)), Some(next)) => !Arc::ptr_eq(old, next),
                    _ => true,
                };
                if changed {
                    self.scene_rasters.insert(key, pixels.clone());
                    if let Some(host) = &self.scene_host {
                        let mut host = host.borrow_mut();
                        let id = host_scene::NodeId(key as u64);
                        if let Some(pixels) = pixels {
                            let rgba = crate::scene::surface_bridge::bgra_to_rgba(&pixels.bgra);
                            host.set_node_image_premul_rgba(id, pixels.width, pixels.height, rgba);
                        } else {
                            host.clear_node_image(id);
                        }
                    }
                }
            }
        }

        // 2. Re-attach synthetic backdrop image children on `prim-box` shader
        //    cards after `sync_wire_tree` rebuilds their children lists, and
        //    schedule bakes for dirty or resized shader nodes.
        if self.scene_shader_keys.is_empty() {
            return Ok(());
        }
        let high_contrast = self.palette.high_contrast();
        let dark = self.palette.dark();
        let scale = self.dpi as f32 / 96.0;
        let keys_to_check: Vec<Key> = if resync_structure {
            self.scene_shader_keys.iter().copied().collect()
        } else {
            dirty_shaders.iter().copied().collect()
        };
        for key in keys_to_check {
            if !tree.contains(key) || !self.scene_shader_keys.contains(&key) {
                continue;
            }
            let node = tree.node(key);
            let is_box = matches!(&node.kind, Kind::Element(tag) if tag == "prim-box");
            if is_box && high_contrast {
                if self.scene_shaders.remove(&key).is_some()
                    && let Some(host) = &self.scene_host
                {
                    host.borrow_mut()
                        .clear_node_image(host_scene::NodeId(key as u64));
                }
                continue;
            }
            let inputs = if let Some(raw_backdrop) = node.attr("backdrop")
                && raw_backdrop.starts_with("shader")
            {
                let parsed = Backdrop::parse(raw_backdrop)?;
                if parsed.material != Material::Shader {
                    continue;
                }
                ShaderInputs::backdrop(
                    &self.assets,
                    &parsed.shader,
                    &parsed.parameters,
                    dark,
                    scale,
                )
            } else {
                ShaderInputs::read(&self.assets, tree, key, |child| self.raster(child))
            };
            let size = self.scene_host.as_ref().and_then(|h| {
                h.borrow_mut()
                    .node_pixel_size(host_scene::NodeId(key as u64))
            });
            let entry = match self.scene_shaders.entry(key) {
                std::collections::btree_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::btree_map::Entry::Vacant(e) => e.insert(SceneShader {
                    bake: shader::backdrop()?,
                    status: "pending",
                    last_frame: None,
                    last_inputs: None,
                    last_size: None,
                }),
            };
            if entry.last_inputs.as_ref() != Some(&inputs) {
                entry.bake.set_inputs(inputs.clone());
                entry.last_inputs = Some(inputs);
                entry.status = "pending";
            }
            if let Some((w, h)) = size
                && entry.last_size != Some((w, h))
            {
                entry.bake.set_size(w, h);
                entry.last_size = Some((w, h));
            }
            if is_box
                && resync_structure
                && let Some(host) = &self.scene_host
            {
                host.borrow_mut()
                    .ensure_box_shader_bg_attached(host_scene::NodeId(key as u64));
            }
        }
        Ok(())
    }

    fn scene_image_raster(&self, tree: &Tree, key: Key) -> Option<Arc<Pixels>> {
        if let Some(px) = self.raster(key) {
            return Some(px);
        }
        tree.node(key)
            .children
            .iter()
            .find_map(|&child| self.raster(child))
    }

    pub(crate) fn sync_guarded(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        scopes: &BTreeMap<Key, Key>,
        owner: Key,
        appearance: Appearance,
        native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<()> {
        self.content = wrapper.content;
        if let Some(scene_root) = self.primitive_scene_root(tree) {
            self.sync_top_level_scene(tree, wrapper, scene_root, appearance, None)?;
            return Ok(());
        }
        self.clear_scene_state();
        let owns = |key: &Key| scopes.get(key) == Some(&owner);
        let focus = self.snapshot_focus();
        self.set_appearance(appearance)?;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        self.sync_status(wrapper.status)?;
        let doomed: Vec<Key> = self
            .views
            .keys()
            .copied()
            .filter(|key| !owns(key))
            .collect();
        self.hide_doomed(&doomed);
        self.prune(owns);
        self.prints.clear();
        let held = native::RedrawHold::begin();
        {
            let _span = work::span(work::Span::SyncView);
            self.sync_node(tree, self.content, native_dirty)?;
        }
        {
            let _span = work::span(work::Span::Style);
            self.restyle(tree)?;
        }
        self.check_default_button()?;
        self.raster_changes.clear();
        self.mounted = true;
        {
            let _span = work::span(work::Span::Ground);
            self.prepare_ground(true);
        }
        self.arrange(tree)?;
        drop(held);
        {
            let _span = work::span(work::Span::Ground);
            self.sync_ground()?;
        }
        self.overlay_keys.clear();
        collect_overlay_keys(tree, self.content, &mut self.overlay_keys);
        self.sync_overlays(tree)?;
        if let Some(focus) = focus {
            let reveal = focus.was_in_view;
            self.restore_focus(focus);
            self.reveal_focus(tree, reveal)?;
        }
        Ok(())
    }

    /// Bring the window up to date with what `changes` records, doing work
    /// in proportion to the change rather than to the window (reconcile-4):
    ///
    /// - Only the changed and created nodes, and the parents whose children
    ///   changed, are synced. A change inside a node that reads its own
    ///   subtree, such as a list's rows, syncs that node.
    /// - Only a new palette restyles every control. Otherwise the synced
    ///   controls restyle, and a panel whose background changed restyles
    ///   its subtree (reconcile-5, paint-5).
    /// - The window is laid out again only when a synced node's layout
    ///   description changed, and then only the changed nodes and their
    ///   ancestors are measured again.
    /// - Focus is saved and restored only when a node's children changed or
    ///   the focused control or an ancestor of it changed (reconcile-6).
    ///
    /// `sync` is the reference: both give the same native state. Returns
    /// whether the window's set of views may have changed.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn sync_changed_guarded(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        scopes: &BTreeMap<Key, Key>,
        owner: Key,
        appearance: Appearance,
        changes: &Changes,
        native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<bool> {
        if !self.mounted || wrapper.content != self.content {
            self.sync_guarded(tree, wrapper, scopes, owner, appearance, native_dirty)?;
            return Ok(true);
        }
        if let Some(scene_root) = self.primitive_scene_root(tree) {
            return self.sync_top_level_scene(tree, wrapper, scene_root, appearance, Some(changes));
        }
        if self.scene_host.is_some() {
            self.sync_guarded(tree, wrapper, scopes, owner, appearance, native_dirty)?;
            return Ok(true);
        }
        let owns = |key: &Key| scopes.get(key) == Some(&owner);
        let structure = changes
            .structure
            .iter()
            .any(|&key| crate::surfaces::scope_of(tree, scopes, key) == Some(owner));
        // Save focus before any view goes, and only when it could move.
        let focus = if structure || self.focus_touched(tree, changes) {
            self.snapshot_focus()
        } else {
            None
        };
        let (restyle, font_relayout) = self.set_appearance(appearance)?;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        let status = self.sync_status(wrapper.status)?;
        let doomed: Vec<Key> = changes
            .removed
            .iter()
            .copied()
            .filter(|key| self.views.contains_key(key))
            .collect();
        self.hide_doomed(&doomed);
        if !changes.removed.is_empty() {
            for &key in &changes.removed {
                self.overlay_keys.remove(&key);
                self.overlays.remove_attr_tooltip(key);
            }
            if !self.default_buttons.is_empty() {
                for &key in &changes.removed {
                    self.default_buttons.remove(&key);
                }
            }
            if !doomed.is_empty() {
                if doomed.len() * 4 < self.views.len() {
                    self.prune_removed(&doomed);
                } else {
                    self.prune(owns);
                }
            }
            if !self.raster_inputs.is_empty() {
                for &key in &changes.removed {
                    self.raster_inputs.remove(&key);
                }
            }
            if changes.removed.len() * 4 < self.prints.len() {
                for &key in &changes.removed {
                    self.prints.remove(&key);
                    self.layout_memo.remove(key);
                    self.text_cache.remove(key);
                }
            } else {
                self.prints.retain(|&key, _| tree.contains(key));
                self.layout_memo.retain(|key| tree.contains(key));
                self.text_cache.retain(|key| tree.contains(key));
            }
        }

        let mut targets = BTreeSet::new();
        let mut target_cache = TargetCache::default();
        for key in changes.changed.iter().chain(changes.structure.iter()) {
            if scopes.get(key).is_some_and(|&id| id != owner) {
                continue;
            }
            if tree.contains(*key) {
                if crate::scene::overlay::bridge::is_overlay_node(tree, *key)
                    && belongs_to_content(tree, *key, self.content)
                {
                    self.overlay_keys.insert(*key);
                } else {
                    self.overlay_keys.remove(key);
                }
            }
            if let Some(target) = self.sync_target_cached(tree, *key, &mut target_cache)
                && owns(&target)
            {
                targets.insert(target);
            }
        }
        // A raster shows in its image, or is a shader's input.
        let mut pictures = BTreeSet::new();
        for key in std::mem::take(&mut self.raster_changes) {
            if !tree.contains(key) {
                continue;
            }
            for at in std::iter::once(key).chain(tree.parent(key)) {
                match self.views.get(&at).map(|view| view.kind) {
                    Some(Control::Image) => {
                        pictures.insert(at);
                    }
                    Some(Control::ShaderView) => {
                        let mut cache = TargetCache::default();
                        if let Some(target) = self.sync_target_cached(tree, at, &mut cache) {
                            targets.insert(target);
                        }
                    }
                    _ => {}
                }
            }
        }

        // New controls are created in tree order, as the full walk creates
        // them, since a control that layout never places keeps the
        // z-order it was created in.
        let mut targets: Vec<Key> = targets.into_iter().collect();
        if targets.len() > 1 && targets.iter().any(|key| !self.views.contains_key(key)) {
            sort_by_preorder(tree, &mut targets);
        }
        let epoch = native::font_epoch();
        let mut moved = Vec::new();
        let mut may_have_new_hwnds = status == StatusChange::Presence;
        let held = native::RedrawHold::begin();
        {
            let _span = work::span(work::Span::SyncView);
            for &target in &targets {
                let existed = self.views.contains_key(&target);
                self.sync_view(tree, target, native_dirty)?;
                let Some(view) = self.views.get(&target) else {
                    if self.remember_print(tree, target) {
                        moved.push(target);
                    }
                    continue;
                };
                if !existed {
                    may_have_new_hwnds = true;
                }
                if view.kind == Control::Image {
                    pictures.insert(target);
                }
                if self.remember_print(tree, target) {
                    moved.push(target);
                }
            }
        }
        // A packaged font resolved during the sync can reuse a handle.
        let relayout =
            font_relayout || status == StatusChange::Presence || native::font_epoch() != epoch;

        {
            let _span = work::span(work::Span::Style);
            if restyle {
                self.restyle(tree)?;
            } else {
                if status == StatusChange::Presence {
                    self.style_status();
                }
                // A panel whose background changed restyles its subtree, so
                // the targets inside it, such as a remounted panel's children,
                // need no second visit.
                let mut styled = HashSet::new();
                for &target in &targets {
                    if !styled.contains(&target) {
                        self.style_one(tree, target, &mut styled)?;
                    }
                }
            }
        }
        self.check_default_button()?;
        {
            let _span = work::span(work::Span::Ground);
            self.prepare_ground(may_have_new_hwnds);
        }

        if relayout || !moved.is_empty() {
            if relayout {
                self.layout_memo.clear();
            }
            for key in moved {
                self.invalidate_layout(tree, key);
            }
            let was_in_view = focus.is_none() && self.focus_in_view();
            // Arranging an image shows its raster at its new size.
            for key in self.place(tree)? {
                pictures.remove(&key);
            }
            if focus.is_none() {
                self.reveal_focus(tree, was_in_view)?;
            }
        } else if status == StatusChange::Parts {
            self.arrange_status()?;
        }
        drop(held);
        {
            let _span = work::span(work::Span::Ground);
            self.sync_ground()?;
        }
        for key in pictures {
            self.refresh_picture(tree, key)?;
        }
        self.sync_overlays(tree)?;
        if let Some(focus) = focus {
            let reveal = focus.was_in_view;
            self.restore_focus(focus);
            self.reveal_focus(tree, reveal)?;
        }
        Ok(structure)
    }

    fn set_appearance(&mut self, appearance: Appearance) -> Result<(bool, bool)> {
        if self.appearance == appearance {
            return Ok((false, false));
        }
        let font_changed = self.appearance.font != appearance.font;
        // Restyling repaints only the controls whose colors change; a
        // scheme switch repaints the whole frame in theme::frame.
        self.appearance = appearance;
        self.palette = Palette::new(&self.appearance, self.window);
        let mut relayout = false;
        if font_changed {
            let ui_fonts = self.appearance.font.as_ref().and_then(|requested| {
                AppFonts::resolve(
                    self.window,
                    &self.assets,
                    &self.fonts,
                    &self.font_registry,
                    requested,
                )
            });
            let font = ui_fonts
                .as_ref()
                .map_or_else(|| self.fonts.get(FontRole::Body), AppFonts::body);
            let effective_change =
                font != self.font || ui_fonts.is_some() || self.ui_fonts.is_some();
            if effective_change {
                for view in self.views.values_mut() {
                    view.font(font);
                }
                if let Some(status) = &self.status {
                    status.font(font);
                }
                self.font = font;
                self.ui_fonts = ui_fonts;
                self.layout_memo.clear();
                self.text_cache.clear();
                self.prints.clear();
                self.repaint = true;
                relayout = true;
            }
        }
        Ok((true, relayout))
    }

    fn sync_status(
        &mut self,
        declaration: Option<crate::window_chrome::StatusDeclaration<'_>>,
    ) -> Result<StatusChange> {
        let Some(declaration) = declaration else {
            return Ok(if self.status.take().is_some() {
                StatusChange::Presence
            } else {
                StatusChange::None
            });
        };
        let created = self.status.is_none();
        if created {
            self.status = Some(StatusBar::new(self.window, self.font)?);
        }
        let changed = self.status.as_mut().unwrap().update(declaration);
        Ok(if created {
            StatusChange::Presence
        } else if changed {
            StatusChange::Parts
        } else {
            StatusChange::None
        })
    }

    /// Show new status texts in place and return the reserved status bar height
    /// in physical pixels (`0` when no status bar is mounted).
    pub(super) fn arrange_status_height(&mut self) -> Result<u32> {
        if let Some(status) = &mut self.status {
            let mut client = RECT::default();
            // SAFETY: The client rectangle and app HWND are live.
            unsafe { GetClientRect(self.window, &mut client) };
            let height = status.arrange(
                client.right,
                client.bottom,
                self.dpi,
                self.preferences.text_scale,
            )?;
            return Ok(height.max(0) as u32);
        }
        Ok(0)
    }

    /// Show new status texts in place. The bar keeps its height, so the
    /// content keeps its layout.
    pub(super) fn arrange_status(&mut self) -> Result<()> {
        let _ = self.arrange_status_height()?;
        Ok(())
    }

    /// Hide the visible controls of `doomed` before `prune` destroys them.
    /// `DestroyWindow` hides a visible child with `ShowWindow(SW_HIDE)`,
    /// which sends `WM_SYNCPAINT` and erases its parent synchronously.
    /// Hiding them first with `native::hide` batches siblings per parent
    /// through `DeferWindowPos(..., SWP_NOREDRAW)` and leaves erasing to
    /// `WM_PAINT` after the sync, without ever sending `WM_SETREDRAW` to
    /// the top-level window (which clears `WS_VISIBLE`, drops the taskbar
    /// button, and flashes the frame).
    ///
    /// A window that is not shown needs none of this: destroying children
    /// of a hidden window does not erase on screen.
    fn hide_doomed(&self, doomed: &[Key]) {
        // SAFETY: The surface window is live on this thread.
        if doomed.is_empty() || unsafe { IsWindowVisible(self.window) } == 0 {
            return;
        }
        let mut hidden = Vec::new();
        for key in doomed {
            if let Some(view) = self.views.get(key) {
                view.hidden_parts(&mut hidden);
            }
        }
        native::hide(&hidden);
    }

    /// Drop the views of nodes this window no longer owns.
    fn prune(&mut self, owns: impl Fn(&Key) -> bool) {
        let _span = work::span(work::Span::Prune);
        self.raster_inputs.retain(|key, _| owns(key));
        self.default_buttons.retain(|key| owns(key));
        self.views.retain(|key, view| {
            if owns(key) {
                true
            } else {
                self.overlays.remove_attr_tooltip(*key);
                self.handles.remove(&(view.handle as usize));
                self.poll_views.remove(key);
                self.default_buttons.remove(key);
                false
            }
        });
    }

    /// Drop only the removed keys in O(R).
    fn prune_removed(&mut self, removed: &[Key]) {
        let _span = work::span(work::Span::Prune);
        for &key in removed {
            self.raster_inputs.remove(&key);
            if let Some(view) = self.views.remove(&key) {
                self.overlays.remove_attr_tooltip(key);
                self.handles.remove(&(view.handle as usize));
                self.poll_views.remove(&key);
                self.default_buttons.remove(&key);
            }
        }
    }

    fn check_default_button(&self) -> Result<()> {
        if self.default_buttons.len() > 1 {
            return Err("a window can have only one default button".into());
        }
        Ok(())
    }

    /// The node whose sync reads `key`, as the full walk from the content root
    /// would reach it: a text is read by its parent, and a node inside a list,
    /// tree, grid, scene, or shader by that control. `None` when the walk never
    /// reaches `key`, such as a window declaration or a dialog's content.
    fn sync_target_cached(&self, tree: &Tree, key: Key, cache: &mut TargetCache) -> Option<Key> {
        // Fast path: check cached parent state before walking to content root.
        if key != self.content
            && let Some(parent) = tree.parent(key)
            && let Some(&parent_state) = cache.parents.get(&parent)
        {
            return match parent_state {
                ParentTarget::Skip => None,
                ParentTarget::Owned(target) => {
                    if matches!(tree.node(key).kind, Kind::Element(_)) {
                        cache.parents.insert(key, parent_state);
                    }
                    Some(target)
                }
                ParentTarget::Open => {
                    let node = tree.node(key);
                    match &node.kind {
                        Kind::Element(tag)
                            if tag == "ui-dialog"
                                || crate::scene::overlay::bridge::is_overlay_node(tree, key) =>
                        {
                            cache.parents.insert(key, ParentTarget::Skip);
                            None
                        }
                        Kind::Element(tag) => {
                            if is_transparent_context_menu(tree, key) {
                                cache.parents.insert(key, ParentTarget::Open);
                            } else {
                                match Control::from_tag(tag).ok().flatten() {
                                    Some(kind) if kind.owns_subtree() => {
                                        cache.parents.insert(key, ParentTarget::Owned(key));
                                    }
                                    _ => {
                                        cache.parents.insert(key, ParentTarget::Open);
                                    }
                                }
                            }
                            Some(key)
                        }
                        _ => Some(parent),
                    }
                }
            };
        }
        cache.path.clear();
        cache.path.push(key);
        let mut at = key;
        while at != self.content {
            at = tree.parent(at)?;
            cache.path.push(at);
        }
        let len = cache.path.len();
        for index in (0..len).rev() {
            let at = cache.path[index];
            let node = tree.node(at);
            let Kind::Element(tag) = &node.kind else {
                // Text and comments sit only below elements.
                return cache.path.get(index + 1).copied();
            };
            if tag == "ui-dialog" || crate::scene::overlay::bridge::is_overlay_node(tree, at) {
                cache.parents.insert(at, ParentTarget::Skip);
                return None;
            }
            if is_transparent_context_menu(tree, at) {
                cache.parents.insert(at, ParentTarget::Open);
                if index == 0 {
                    return Some(at);
                }
                continue;
            }
            if index == 0 {
                match Control::from_tag(tag).ok().flatten() {
                    Some(kind) if kind.owns_subtree() => {
                        cache.parents.insert(at, ParentTarget::Owned(at));
                    }
                    _ => {
                        cache.parents.insert(at, ParentTarget::Open);
                    }
                }
                return Some(at);
            }
            match Control::from_tag(tag).ok().flatten() {
                Some(kind) if kind.owns_subtree() => {
                    cache.parents.insert(at, ParentTarget::Owned(at));
                    for &desc in &cache.path[..index] {
                        if matches!(tree.node(desc).kind, Kind::Element(_)) {
                            cache.parents.insert(desc, ParentTarget::Owned(at));
                        }
                    }
                    return Some(at);
                }
                _ => {
                    cache.parents.insert(at, ParentTarget::Open);
                }
            }
        }
        None
    }

    /// A fingerprint of everything layout reads about `key`: its item,
    /// whether it stretches in a row, and whether it shows.
    fn print(&self, tree: &Tree, key: Key) -> u64 {
        use std::hash::{Hash, Hasher};
        let nodes = self.nodes(tree);
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        nodes.item(key).hash(&mut hasher);
        nodes.flex(key).hash(&mut hasher);
        hasher.finish()
    }

    /// Record `key`'s layout fingerprint and say whether it changed.
    fn remember_print(&mut self, tree: &Tree, key: Key) -> bool {
        let print = self.print(tree, key);
        self.prints.insert(key, print) != Some(print)
    }

    /// Forget the measurements of `key` and its ancestors.
    pub(super) fn invalidate_layout(&mut self, tree: &Tree, key: Key) {
        self.layout_memo.invalidate(key);
        let mut child = key;
        while child != self.content
            && let Some(parent) = tree.parent(child)
        {
            self.layout_memo.invalidate_above(parent, child);
            child = parent;
        }
    }

    /// Show an image's current raster and fit at its arranged size.
    fn refresh_picture(&mut self, tree: &Tree, key: Key) -> Result<()> {
        let pixels = self.picture_pixels(tree, key);
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        if let (Some(picture), Some(size)) = (&mut view.picture, view.picture_size) {
            let contain = tree.node(key).attr("fit") == Some("contain");
            picture.update(pixels, contain, size)?;
            self.shown_images.insert(key);
        }
        Ok(())
    }
    /// The full walk: sync `key` and everything below it that the content
    /// shows, recording each node's layout fingerprint.
    fn sync_node(
        &mut self,
        tree: &Tree,
        key: Key,
        native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<()> {
        let below = self.sync_view(tree, key, native_dirty)?;
        if matches!(tree.node(key).kind, Kind::Element(_)) {
            self.remember_print(tree, key);
        }
        if matches!(below, Below::Children) {
            for &child in &tree.node(key).children {
                self.sync_node(tree, child, native_dirty)?;
            }
        }
        Ok(())
    }

    /// The native parent HWND for `key`: the nearest enclosing `Ui.scroll_view`,
    /// or the top-level surface window.
    pub(super) fn parent_hwnd(&self, tree: &Tree, key: Key) -> HWND {
        let mut at = key;
        while at != self.content {
            let Some(parent) = tree.parent(at) else { break };
            if let Some(view) = self.views.get(&parent)
                && view.kind == Control::ScrollView
            {
                return view.handle;
            }
            at = parent;
        }
        self.window
    }

    /// Bring one node's view up to date and report whether the walk should
    /// continue into its children.
    fn sync_view(
        &mut self,
        tree: &Tree,
        key: Key,
        _native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<Below> {
        work::count(Op::SyncVisit);
        let node = tree.node(key);
        if let Kind::Element(tag) = &node.kind {
            if tag == "ui-dialog" || crate::scene::overlay::bridge::is_overlay_node(tree, key) {
                return Ok(Below::Nothing);
            }
            if is_transparent_context_menu(tree, key) {
                return Ok(Below::Children);
            }
            if let Some(kind) = Control::from_tag(tag)? {
                let parent = self.parent_hwnd(tree, key);
                if let std::collections::btree_map::Entry::Vacant(slot) = self.views.entry(key) {
                    let view = View::new(parent, self.font, kind)?;
                    self.handles.insert(view.handle as usize, key);
                    if view.shader.is_some() {
                        self.poll_views.insert(key);
                    }
                    slot.insert(view);
                }
                let caption = match kind {
                    Control::Panel | Control::ScrollView | Control::SplitPane | Control::Scene => {
                        String::new()
                    }
                    Control::FileDropTarget | Control::Image | Control::ShaderView => {
                        node.attr("label").unwrap_or("").into()
                    }
                };
                let shader_inputs = (kind == Control::ShaderView).then(|| {
                    ShaderInputs::read(&self.assets, tree, key, |child| self.raster(child))
                });
                let view = self.views.get_mut(&key).unwrap();
                view.reparent(parent);
                if let Some(split) = &view.split_pane {
                    split.sync(
                        node.attr("orientation") == Some("vertical"),
                        number(node, "initial-primary", 260),
                        number(node, "min-primary", 140),
                        number(node, "min-secondary", 180),
                        self.dpi,
                    );
                }
                if kind == Control::Scene {
                    let typeface = Typeface::read(node);
                    if typeface != view.typeface {
                        view.packaged_font = typeface.as_ref().and_then(|requested| {
                            self.font_registry.borrow_mut().font(
                                view.handle,
                                &self.assets,
                                requested,
                                self.fonts.packaged_metrics(FontRole::Body),
                            )
                        });
                        view.typeface = typeface;
                    }
                }
                view.update(
                    parent,
                    self.font,
                    Props {
                        caption,
                        label: node.attr("label").unwrap_or("").into(),
                        hide_label: node.attr("label-visibility") == Some("accessible-only"),
                        enabled: node.attr("enabled").is_none_or(enabled_flag),
                    },
                )?;
                self.overlays
                    .set_attr_tooltip(key, node.attr("tooltip").unwrap_or(""));
                if matches!(kind, Control::Image | Control::ShaderView) {
                    let semantic = Semantics {
                        name: view.props.caption.clone(),
                        details: node.attr("graphic-details").unwrap_or("").into(),
                        role: Role::Graphic {
                            included: node.attr("graphic-kind") != Some("decorative")
                                && node.attr("graphic-present") != Some("false")
                                && !view.props.caption.trim().is_empty(),
                        },
                    };
                    if let Some(provider) = &view.semantics {
                        provider.update(semantic);
                    } else {
                        view.semantics = Some(ElementProvider::new(view.handle, semantic)?);
                        self.poll_views.insert(key);
                    }
                }
                let keys = node.listens("keydown") || node.listens("keyup");
                if !view.input_attached && (keys || node.attr("pointer-zone").is_some()) {
                    surface_input::attach(view.handle, keys)?;
                    view.input_attached = true;
                }
                if let (Some(shader), Some(inputs)) = (&mut view.shader, shader_inputs) {
                    shader.set_inputs(inputs);
                    return Ok(Below::Nothing);
                }
                if kind == Control::Scene {
                    if let Some(scene) = &view.scene {
                        let mut host = scene.borrow_mut();
                        host.set_dpi(self.dpi);
                        host.set_backdrop_colorref(self.palette.background());
                        host.set_assets_dir(self.assets.clone());
                        let font_loaded = self
                            .appearance
                            .font
                            .as_ref()
                            .is_some_and(|f| host.ensure_font_asset(&f.asset));
                        let mut facts = crate::scene::system_facts::SystemFacts::from_surface(
                            &self.palette,
                            self.preferences,
                            self.dpi,
                        );
                        if font_loaded && let Some(font) = &self.appearance.font {
                            facts.ui_font.clone_from(&font.family);
                        }
                        host.set_tokens(crate::scene::tokens::SceneTokens::from_system_facts(
                            &facts,
                        ));
                        if let Some(events) = host.sync_wire_tree(tree, key)? {
                            self.pending_a11y.push(events);
                        }
                        let _ = host.present();
                    }
                    self.default_buttons
                        .retain(|&k| k != key && !is_descendant_of(tree, k, key));
                    collect_window_defaults(tree, key, &mut self.default_buttons);
                    return Ok(Below::Nothing);
                }
                return Ok(Below::Children);
            }
            return Ok(Below::Children);
        }
        Ok(Below::Nothing)
    }
    /// Reconcile every `overlay-kind` wire subtree and active Fluent 2 tooltip
    /// belonging to this window onto live `RocSceneOverlay` popup surfaces.
    pub(crate) fn sync_overlays(&mut self, tree: &Tree) -> Result<()> {
        if self.overlay_keys.is_empty()
            && self.overlays.open_count() == 0
            && self.overlays.auto_tooltip_open().is_none()
        {
            return Ok(());
        }
        let keys: Vec<Key> = self
            .overlay_keys
            .iter()
            .copied()
            .filter(|&k| tree.contains(k))
            .collect();
        let scale = self.dpi as f32 / 96.0;
        let scene_host = &self.scene_host;
        let views = &self.views;
        self.overlays.sync_from_wire(
            tree,
            &keys,
            |key| resolve_overlay_anchor_rect(tree, key, scene_host, views),
            scale,
        )
    }

    pub(super) fn picture_pixels(&self, tree: &Tree, key: Key) -> Option<Arc<Pixels>> {
        let node = tree.node(key);
        match &node.kind {
            Kind::Element(tag) if tag == "ui-asset-image" => self.raster(key),
            Kind::Element(tag) if tag == "ui-image" => {
                node.children.iter().find_map(|&child| self.raster(child))
            }
            _ => None,
        }
    }
}

fn is_scene_image_node(tag: &str, node: &Node) -> bool {
    tag == "prim-image"
        && node.attr("spec-kind") != Some("shader-view")
        && (matches!(node.attr("spec-kind"), Some("image" | "asset-image"))
            || node.attr("asset").is_some()
            || node.listens(crate::wire::RASTER_BIND_EVENT)
            || !node.children.is_empty())
}

fn is_scene_shader_node(tag: &str, node: &Node) -> bool {
    if tag == "prim-box" {
        return node
            .attr("backdrop")
            .is_some_and(|raw| raw.starts_with("shader"));
    }
    if tag == "prim-image" {
        return node.attr("spec-kind") == Some("shader-view")
            || node.attr("shader").is_some_and(|s| !s.is_empty())
            || node
                .attr("backdrop")
                .is_some_and(|raw| raw.starts_with("shader"));
    }
    false
}

/// Single-pass collection of all top-level scene registries (default buttons,
/// overlays, drop targets, images, shader cards/views, and plain tooltips).
#[allow(clippy::too_many_arguments)]
fn collect_scene_registries(
    tree: &Tree,
    key: Key,
    default_buttons: &mut BTreeSet<Key>,
    overlay_keys: &mut BTreeSet<Key>,
    drop_targets: &mut BTreeSet<Key>,
    images: &mut BTreeSet<Key>,
    shaders: &mut BTreeSet<Key>,
    overlays: &mut OverlayBridge,
) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return;
    };
    if tag == "ui-dialog" {
        return;
    }
    if node.attr("window-default").is_some_and(enabled_flag) {
        default_buttons.insert(key);
    }
    if crate::scene::overlay::bridge::is_overlay_node(tree, key) {
        overlay_keys.insert(key);
        // Still collect nested overlay keys (e.g. menus inside dialogs).
        for &child in &node.children {
            collect_overlay_keys(tree, child, overlay_keys);
        }
        return;
    }
    if let Some(tip) = node.attr("tooltip").filter(|t| !t.is_empty()) {
        overlays.set_attr_tooltip(key, tip);
    }
    if crate::scene::is_primitive_tag(tag) {
        if node.attr("spec-kind") == Some("file-drop-target") {
            drop_targets.insert(key);
        }
        if is_scene_shader_node(tag, node) {
            shaders.insert(key);
        } else if is_scene_image_node(tag, node) {
            images.insert(key);
        }
    }
    for &child in &node.children {
        collect_scene_registries(
            tree,
            child,
            default_buttons,
            overlay_keys,
            drop_targets,
            images,
            shaders,
            overlays,
        );
    }
}

/// Decode a packaged image asset (PNG, JPEG, BMP via `crate::raster::decode_asset`,
/// plus ICO and GIF via WIC) strictly under `root` through `asset_catalog`.
fn decode_scene_asset(root: &Path, name: &str) -> Result<Arc<Pixels>> {
    let resolved = crate::asset_catalog::resolve(name)?;
    let ext = Path::new(resolved)
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("");
    if ext.eq_ignore_ascii_case("ico") || ext.eq_ignore_ascii_case("gif") {
        return decode_wic_extra_asset(root, resolved, ext.eq_ignore_ascii_case("ico"));
    }
    crate::raster::decode_asset(root, name)
}

fn decode_wic_extra_asset(root: &Path, resolved_name: &str, is_ico: bool) -> Result<Arc<Pixels>> {
    use std::io::Read;
    use windows::Win32::Graphics::Imaging::*;
    use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};

    let file = crate::rooted::read_asset(root, resolved_name)?;
    let size = file.metadata().map_err(|e| e.to_string())?.len();
    if size > crate::raster::MAX_ENCODED_BYTES as u64 {
        return Err("encoded image exceeds 32 MiB".into());
    }
    let mut bytes = Vec::with_capacity(size as usize);
    file.take((crate::raster::MAX_ENCODED_BYTES + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    let _com = crate::win32::com::Apartment::mta().map_err(|e| e.to_string())?;
    // SAFETY: WIC uses this MTA apartment and `bytes` outlives the WIC stream.
    unsafe {
        let factory: IWICImagingFactory =
            CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER)
                .map_err(|e| e.to_string())?;
        let decoder_class = if is_ico {
            &CLSID_WICIcoDecoder
        } else {
            &CLSID_WICGifDecoder
        };
        let stream = factory.CreateStream().map_err(|e| e.to_string())?;
        stream
            .InitializeFromMemory(&bytes)
            .map_err(|e| e.to_string())?;
        let decoder: IWICBitmapDecoder =
            CoCreateInstance(decoder_class, None, CLSCTX_INPROC_SERVER)
                .map_err(|e| e.to_string())?;
        decoder
            .Initialize(&stream, WICDecodeMetadataCacheOnDemand)
            .map_err(|e| e.to_string())?;
        let frame = decoder.GetFrame(0).map_err(|e| e.to_string())?;
        let (mut width, mut height) = (0, 0);
        frame
            .GetSize(&mut width, &mut height)
            .map_err(|e| e.to_string())?;
        let byte_len = crate::raster::byte_count(width, height)
            .ok_or("image pixel dimensions exceed the supported bounds")?;
        let converter = factory.CreateFormatConverter().map_err(|e| e.to_string())?;
        converter
            .Initialize(
                &frame,
                &GUID_WICPixelFormat32bppPBGRA,
                WICBitmapDitherTypeNone,
                None::<&IWICPalette>,
                0.0,
                WICBitmapPaletteTypeCustom,
            )
            .map_err(|e| e.to_string())?;
        let mut bgra = vec![0u8; byte_len];
        converter
            .CopyPixels(std::ptr::null(), width * 4, &mut bgra)
            .map_err(|e| e.to_string())?;
        Ok(Arc::new(Pixels {
            width,
            height,
            bgra,
        }))
    }
}

/// Collect all `overlay-kind` wire nodes under `key` (excluding `ui-dialog`
/// subtrees, which own their own top-level `Surface`).
fn collect_overlay_keys(tree: &Tree, key: Key, out: &mut BTreeSet<Key>) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return;
    };
    if tag == "ui-dialog" {
        return;
    }
    if crate::scene::overlay::bridge::is_overlay_node(tree, key) {
        out.insert(key);
    }
    for &child in &node.children {
        collect_overlay_keys(tree, child, out);
    }
}

/// True when `key` sits inside `content` without crossing a `ui-dialog` boundary.
fn belongs_to_content(tree: &Tree, mut key: Key, content: Key) -> bool {
    loop {
        if key == content {
            return true;
        }
        let Some(parent) = tree.parent(key) else {
            return false;
        };
        if matches!(&tree.node(parent).kind, Kind::Element(tag) if tag == "ui-dialog") {
            return false;
        }
        key = parent;
    }
}

/// True when `key` is a `spec-kind="context-menu"` wrapper that should stay
/// transparent in legacy `Surface` mode so it can wrap either legacy `ui-*` or
/// `prim-*` children seamlessly while its menu overlay runs in `OverlayBridge`.
pub(super) fn is_transparent_context_menu(tree: &Tree, key: Key) -> bool {
    if !tree.contains(key) {
        return false;
    }
    let node = tree.node(key);
    if node.attr("spec-kind") != Some("context-menu") {
        return false;
    }
    (!node.listens("pointer-down") && !node.listens("key-down"))
        || !subtree_is_pure_primitive(tree, key)
}

/// True when `key` has an `overlay-kind` ancestor strictly below `content`.
fn has_overlay_ancestor(tree: &Tree, mut key: Key, content: Key) -> bool {
    while key != content {
        let Some(parent) = tree.parent(key) else {
            return false;
        };
        if crate::scene::overlay::bridge::is_overlay_node(tree, parent) {
            return true;
        }
        key = parent;
    }
    false
}

/// True when every non-overlay element under `key` is a `prim-*` node, empty
/// fragment, separate-surface `ui-dialog`, or data-only child projected by
/// `SceneHost` / `RasterBridge` / `ShaderInputs` (zero legacy Win32 child HWNDs).
fn subtree_is_pure_primitive(tree: &Tree, key: Key) -> bool {
    if !tree.contains(key) {
        return true;
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return true;
    };
    if tag == "ui-dialog" {
        return true;
    }
    let is_scene_data_tag = matches!(
        tag.as_str(),
        "" | "ui-choice"
            | "ui-list-column"
            | "ui-list-group"
            | "ui-list-row"
            | "ui-list-cell"
            | "ui-tree-item"
            | "ui-tree-node"
            | "ui-grid-column"
            | "ui-grid-row"
            | "ui-grid-cell"
            | "ui-image-raster"
            | "ui-shader-raster"
    );
    if !is_scene_data_tag && !crate::scene::is_primitive_tag(tag) {
        return false;
    }
    for &child in &node.children {
        if crate::scene::overlay::bridge::is_overlay_node(tree, child) {
            continue;
        }
        if !subtree_is_pure_primitive(tree, child) {
            return false;
        }
    }
    true
}

/// Resolve the anchor screen `RECT` for an overlay or plain tooltip `key`.
fn resolve_overlay_anchor_rect(
    tree: &Tree,
    key: Key,
    scene_host: &Option<crate::scene::SceneHandle>,
    views: &BTreeMap<Key, View>,
) -> Option<RECT> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    if matches!(
        node.attr("overlay-placement").map(str::trim),
        Some("cursor" | "center")
    ) {
        return None;
    }
    let anchor_key = if crate::scene::overlay::bridge::is_overlay_node(tree, key) {
        let mut cur = tree.parent(key);
        while let Some(p) = cur {
            if !tree.contains(p) {
                return None;
            }
            if matches!(&tree.node(p).kind, Kind::Element(tag) if !tag.is_empty()) {
                break;
            }
            cur = tree.parent(p);
        }
        cur?
    } else {
        key
    };

    if let Some(host) = scene_host
        && let Ok(h) = host.inner().try_borrow()
        && let Some(rect) = h.node_screen_rect(host_scene::NodeId(anchor_key as u64))
    {
        return Some(rect);
    }

    let mut cur = Some(anchor_key);
    while let Some(k) = cur {
        if let Some(view) = views.get(&k) {
            if view.kind == Control::Scene {
                if let Some(scene) = &view.scene
                    && let Ok(h) = scene.inner().try_borrow()
                    && let Some(rect) = h.node_screen_rect(host_scene::NodeId(anchor_key as u64))
                {
                    return Some(rect);
                }
                let mut rect = RECT::default();
                // SAFETY: `view.handle` is live on this UI thread.
                if unsafe { GetWindowRect(view.handle, &mut rect) } != 0 {
                    return Some(rect);
                }
            } else if k == anchor_key {
                let mut rect = RECT::default();
                // SAFETY: `view.handle` is live on this UI thread.
                if unsafe { GetWindowRect(view.handle, &mut rect) } != 0 {
                    return Some(rect);
                }
            }
            break;
        }
        cur = tree.parent(k);
    }
    None
}

/// Collect all primitive nodes under `key` marked `window-default="true"`.
fn collect_window_defaults(tree: &Tree, key: Key, out: &mut BTreeSet<Key>) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return;
    };
    if tag == "ui-dialog" {
        return;
    }
    if node.attr("window-default").is_some_and(enabled_flag) {
        out.insert(key);
    }
    for &child in &node.children {
        collect_window_defaults(tree, child, out);
    }
}

fn is_descendant_of(tree: &Tree, mut key: Key, ancestor: Key) -> bool {
    while let Some(parent) = tree.parent(key) {
        if parent == ancestor {
            return true;
        }
        key = parent;
    }
    false
}

/// Decode a `ui-panel`'s surface, border and corner radius in DIPs, keeping
/// backward compatibility with legacy `accent-tint` and `outline` flags.
fn panel_style(node: &Node) -> (PanelSurface, PanelBorder, u16) {
    let surface = PanelSurface::parse(
        node.attr("surface"),
        node.attr("accent-tint").is_some_and(enabled_flag),
    );
    let border = PanelBorder::parse(
        node.attr("border"),
        node.attr("outline").is_some_and(enabled_flag),
    );
    let radius = node
        .attr("radius")
        .and_then(|text| text.parse::<i32>().ok())
        .unwrap_or(0)
        .clamp(0, 256) as u16;
    (surface, border, radius)
}

/// Record a control's `WM_CTLCOLOR*` colors and, when they change, switch
/// its native theme class and list colors to match.
pub(super) fn apply_colors(
    view: &mut View,
    colors: (u32, u32, bool),
    brush: HBRUSH,
    chrome: HBRUSH,
    background: u32,
    high_contrast: bool,
    rtl: bool,
) {
    let (fill, text, dark) = colors;
    view.chrome = (chrome, background);
    theme::set_colors(
        view.handle,
        brush,
        fill,
        text,
        dark,
        false,
        high_contrast,
        rtl,
    );
    if view.colors == Some(colors) {
        return;
    }
    let themed = view.colors.map(|(_, _, dark)| dark);
    view.colors = Some(colors);
    // Light is the native default, so a light first style changes no theme.
    if themed.unwrap_or(false) != dark {
        theme::control(view.handle, view.kind.theme(), dark);
    }
    native::invalidate(view.handle, true);
}
