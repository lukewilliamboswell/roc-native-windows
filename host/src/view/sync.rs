//! Single-surface wire-tree reconciliation, styling, scene media, and overlays.

use super::*;

#[derive(Clone, Copy, Eq, PartialEq)]
pub(super) enum StatusChange {
    None,
    /// Its texts or pane widths.
    Parts,
    /// It appeared or went, which changes the content's height.
    Presence,
}

impl Surface {
    /// Carry the palette into the frame, status bar, overlays, and scene host,
    /// then release unused brushes.
    pub(super) fn restyle(&mut self) {
        self.brushes.begin();
        let background = self.palette.background();
        let brush = self.brushes.get(background);
        let dark = self.palette.dark();
        let switched = self.framed.is_some_and(|framed| framed != dark);
        let repaint = std::mem::take(&mut self.repaint);
        let redrawn = native::covered(switched || repaint, || {
            let redrawn = theme::frame(self.window, &self.palette, brush, self.framed);
            self.overlays.set_dark(dark);
            self.style_status();
            redrawn
        });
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
    }

    pub(super) fn style_status(&mut self) {
        if let Some(status) = &self.status {
            let palette = &self.palette;
            let background = palette.background();
            let brush = self.brushes.get(background);
            theme::set_colors(
                status.handle,
                brush,
                background,
                palette.foreground_on(background),
                palette.dark(),
                palette.high_contrast(),
                palette.rtl(),
            );
        }
    }

    /// If `self.content` is (or wraps via `""` / `"ui-window-content"` /
    /// `"ui-dialog-content"`) a single pure-primitive `prim-*` root, return
    /// that primitive element's `Key` so the window mounts directly on top-level
    /// `Surface.scene_host` (`allow_dcomp = true`) with zero child HWNDs.
    fn primitive_scene_root(&self, tree: &Tree) -> Result<Option<Key>> {
        let mut cur = self.content;
        loop {
            if !tree.contains(cur) {
                return Ok(None);
            }
            let node = tree.node(cur);
            let Kind::Element(tag) = &node.kind else {
                return Ok(None);
            };
            if crate::scene::is_primitive_tag(tag) {
                validate_pure_primitive(tree, cur)?;
                return Ok(Some(cur));
            }
            if matches!(tag.as_str(), "" | "ui-window-content" | "ui-dialog-content") {
                let mut elems = node.children.iter().copied().filter(|&c| {
                    tree.contains(c)
                        && matches!(
                            &tree.node(c).kind,
                            Kind::Element(t) if t != "ui-dialog"
                        )
                });
                let Some(only) = elems.next() else {
                    return Ok(None);
                };
                if elems.next().is_some() {
                    return Err(
                        "window content must have a single primitive root element (e.g. prim-box or prim-scroll)"
                            .into(),
                    );
                }
                cur = only;
                continue;
            }
            if tag == "ui-window" {
                return Err("Ui.window must be the single outermost element".into());
            }
            return Err(format!("unsupported native control {tag}"));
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
        let fresh_host = self.scene_host.is_none();
        if !self.mounted || fresh_host {
            crate::observe::mark_current_sync_mount();
        }
        let root_changed = self.scene_root != Some(scene_root);
        self.scene_root = Some(scene_root);
        let restyle = self.set_appearance(appearance)?;
        let backdrop_changed = self.backdrop != wrapper.backdrop;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        let status_change = self.sync_status(wrapper.status)?;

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
            let _shader_bake = (self.backdrop.material == Material::Shader)
                .then(|| crate::work::span(crate::work::Span::ShaderBake));
            self.sync_ground()?;
        }

        if fresh_host {
            // Single-surface scenes handle scrolling via `prim-scroll`; clear
            // any top-level `WS_VSCROLL` range so no stray Win32 scrollbar
            // paints over DirectComposition.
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
                _ => host.sync_wire_tree(tree, scene_root)?,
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
            if crate::scene::a11y::is_placeholder(self.window)
                && let Some(events) = host.sync_a11y()
            {
                self.pending_a11y.push(events);
            }
        }

        let tokens = self.scene_tokens(top_font_loaded);
        self.overlays.set_tokens(tokens);
        self.sync_overlays(tree)?;
        self.mounted = true;
        Ok(fresh_host || root_changed || drop_targets_changed)
    }

    fn sync_empty_surface(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        appearance: Appearance,
    ) -> Result<bool> {
        self.content = wrapper.content;
        if !self.mounted {
            crate::observe::mark_current_sync_mount();
        }
        let had_scene = self.scene_host.is_some();
        self.clear_scene_state();
        self.default_buttons.clear();
        self.overlay_keys.clear();
        self.overlays.clear_attr_tooltips();
        let restyle = self.set_appearance(appearance)?;
        let backdrop_changed = self.backdrop != wrapper.backdrop;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        let status_change = self.sync_status(wrapper.status)?;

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
        if status_change != StatusChange::None || !self.mounted {
            self.status_height_px = self.arrange_status_height()?;
        }
        if !self.mounted || restyle || backdrop_changed || status_change == StatusChange::Presence {
            let _shader_bake = (self.backdrop.material == Material::Shader)
                .then(|| crate::work::span(crate::work::Span::ShaderBake));
            self.sync_ground()?;
        }
        self.raster_changes.clear();
        self.sync_overlays(tree)?;
        self.mounted = true;
        Ok(had_scene)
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
        if keys_to_check.is_empty() {
            return Ok(());
        }
        let _shader_bake = crate::work::span(crate::work::Span::ShaderBake);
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
        _scopes: &BTreeMap<Key, Key>,
        _owner: Key,
        appearance: Appearance,
        _native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<()> {
        self.content = wrapper.content;
        if let Some(scene_root) = self.primitive_scene_root(tree)? {
            self.sync_top_level_scene(tree, wrapper, scene_root, appearance, None)?;
        } else {
            self.sync_empty_surface(tree, wrapper, appearance)?;
        }
        Ok(())
    }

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
        if let Some(scene_root) = self.primitive_scene_root(tree)? {
            return self.sync_top_level_scene(tree, wrapper, scene_root, appearance, Some(changes));
        }
        self.sync_empty_surface(tree, wrapper, appearance)
    }

    fn set_appearance(&mut self, appearance: Appearance) -> Result<bool> {
        if self.appearance == appearance {
            return Ok(false);
        }
        let font_changed = self.appearance.font != appearance.font;
        self.appearance = appearance;
        self.palette = Palette::new(&self.appearance, self.window);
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
                if let Some(status) = &self.status {
                    status.font(font);
                }
                self.font = font;
                self.ui_fonts = ui_fonts;
                self.repaint = true;
            }
        }
        Ok(true)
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

    fn check_default_button(&self) -> Result<()> {
        if self.default_buttons.len() > 1 {
            return Err("a window can have only one default button".into());
        }
        Ok(())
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
        let owner_hwnd = self.window;
        self.overlays.sync_from_wire(
            tree,
            &keys,
            |key| resolve_overlay_anchor_rect(tree, key, scene_host, owner_hwnd),
            scale,
        )
    }

    /// Drain queued imperative UIA announcements (`a11y-announce`) from this
    /// surface's `SceneHost` and any open overlay surfaces.
    pub(crate) fn take_pending_announcements(
        &mut self,
    ) -> Vec<(
        Option<windows::Win32::UI::Accessibility::IRawElementProviderSimple>,
        host_scene::A11yAnnouncement,
    )> {
        let mut out = Vec::new();
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            out.extend(host.take_pending_announcements());
        }
        out.extend(self.overlays.take_pending_announcements());
        out
    }

    /// Whether this surface currently has an open modal overlay.
    pub(crate) fn has_modal_overlay(&self, tree: &Tree) -> bool {
        self.overlays.open_count() > 0
            && self.overlay_keys.iter().any(|&key| {
                tree.contains(key)
                    && crate::scene::overlay::bridge::parse_overlay_spec(tree, key)
                        .is_some_and(|spec| spec.open && spec.modal)
            })
    }

    /// Whether the currently focused node in this surface's `SceneHost` (or
    /// the scene host owning `focus`) is an editable text input (`prim-text-edit`).
    pub(crate) fn focused_is_text_edit(&self, tree: &Tree, focus: HWND) -> bool {
        let key_is_text_edit = |host: &crate::scene::SceneHost, key: Key| -> bool {
            host.text_edit_value(host_scene::NodeId(key as u64))
                .is_some()
                || (tree.contains(key)
                    && matches!(
                        &tree.node(key).kind,
                        Kind::Element(tag) if tag == "prim-text-edit"
                    ))
        };
        if !focus.is_null()
            && focus != self.window
            && let Some(host) = crate::scene::lookup_host(focus)
            && let Ok(h) = host.try_borrow()
        {
            return h
                .focused_wire_key()
                .is_some_and(|key| key_is_text_edit(&h, key));
        }
        if let Some(host) = &self.scene_host
            && let Ok(h) = host.inner().try_borrow()
            && let Some(key) = h.focused_wire_key()
        {
            return key_is_text_edit(&h, key);
        }
        self.focus_key(focus)
            .or_else(|| self.focus_key(self.window))
            .filter(|&key| tree.contains(key))
            .is_some_and(
                |key| matches!(&tree.node(key).kind, Kind::Element(tag) if tag == "prim-text-edit"),
            )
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
    let _com = crate::win32::com::Apartment::ensure_any().map_err(|e| e.to_string())?;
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

/// Validate that every non-overlay element under `key` is a `prim-*` node,
/// empty fragment, separate-surface `ui-dialog`, or data-only child projected
/// by `SceneHost` / `RasterBridge` / `ShaderInputs` (zero legacy child HWNDs).
fn validate_pure_primitive(tree: &Tree, key: Key) -> Result<()> {
    if !tree.contains(key) {
        return Ok(());
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return Ok(());
    };
    if tag == "ui-dialog" {
        return Ok(());
    }
    if tag == "ui-window" {
        return Err("Ui.window must be the single outermost element".into());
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
        return Err(format!("unsupported native control {tag}"));
    }
    for &child in &node.children {
        if crate::scene::overlay::bridge::is_overlay_node(tree, child) {
            continue;
        }
        validate_pure_primitive(tree, child)?;
    }
    Ok(())
}

/// Parse `"x,y,w,h"` DIP anchor rect allowing `w == 0 || h == 0` point anchors.
fn parse_anchor_rect_dip(raw: &str) -> Option<[f32; 4]> {
    let mut parts = raw.split(',');
    let x = parts.next()?.trim().parse::<f32>().ok()?;
    let y = parts.next()?.trim().parse::<f32>().ok()?;
    let w = parts.next()?.trim().parse::<f32>().ok()?;
    let h = parts.next()?.trim().parse::<f32>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    if !x.is_finite() || !y.is_finite() || !w.is_finite() || !h.is_finite() || w < 0.0 || h < 0.0 {
        return None;
    }
    Some([x, y, w, h])
}

/// Resolve the anchor screen `RECT` for an overlay or plain tooltip `key`.
fn resolve_overlay_anchor_rect(
    tree: &Tree,
    key: Key,
    scene_host: &Option<crate::scene::SceneHandle>,
    owner_hwnd: HWND,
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
        cur
    } else {
        Some(key)
    };
    let host = scene_host.as_ref()?;
    let h = host.inner().try_borrow().ok()?;
    if let Some([x, y, w, height]) = node
        .attr("overlay-anchor-rect")
        .and_then(parse_anchor_rect_dip)
    {
        let scale = h.scale().max(0.25);
        let (origin_x, origin_y) =
            if node.attr("overlay-anchor-space").map(str::trim) == Some("window") {
                if owner_hwnd.is_null() {
                    return None;
                }
                let mut origin = POINT { x: 0, y: 0 };
                // SAFETY: `ClientToScreen` converts the live owner client origin to screen pixels.
                if unsafe { ClientToScreen(owner_hwnd, &mut origin) } == 0 {
                    return None;
                }
                (origin.x, origin.y)
            } else {
                let base = h.node_screen_rect(host_scene::NodeId(anchor_key? as u64))?;
                (base.left, base.top)
            };
        return Some(RECT {
            left: origin_x + (x * scale).round() as i32,
            top: origin_y + (y * scale).round() as i32,
            right: origin_x + ((x + w) * scale).round() as i32,
            bottom: origin_y + ((y + height) * scale).round() as i32,
        });
    }
    h.node_screen_rect(host_scene::NodeId(anchor_key? as u64))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_anchor_rect_dip_allows_point_anchors_and_rejects_invalid() {
        assert_eq!(
            parse_anchor_rect_dip("120,48,0,0"),
            Some([120.0, 48.0, 0.0, 0.0])
        );
        assert_eq!(
            parse_anchor_rect_dip(" 10.5 , 20.25 , 80 , 32 "),
            Some([10.5, 20.25, 80.0, 32.0])
        );
        assert_eq!(parse_anchor_rect_dip("10,20,-1,32"), None);
        assert_eq!(parse_anchor_rect_dip("10,20,80,-5"), None);
        assert_eq!(parse_anchor_rect_dip("10,20,80"), None);
        assert_eq!(parse_anchor_rect_dip("10,20,80,32,0"), None);
        assert_eq!(parse_anchor_rect_dip("NaN,20,80,32"), None);
        assert_eq!(parse_anchor_rect_dip("inf,20,80,32"), None);
    }

    #[test]
    fn resolve_overlay_anchor_rect_scales_parent_and_window_point_anchors() {
        use crate::scene::SceneHandle;
        use crate::wire_builder::Commands;
        use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
        use windows_sys::core::w;

        // SAFETY: Built-in `STATIC` class requires no registration; destroyed at test end.
        let owner = unsafe {
            CreateWindowExW(
                0,
                w!("STATIC"),
                w!("Anchor Rect Test"),
                WS_POPUP,
                100,
                100,
                400,
                300,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                GetModuleHandleW(std::ptr::null()),
                std::ptr::null(),
            )
        };
        assert!(!owner.is_null(), "create test window");
        let mut tree = Tree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("400"))
            .attr(1, "layout-h", Some("300"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "layout-margin", Some("20,0,0,30"))
            .attr(2, "layout-w", Some("200"))
            .attr(2, "layout-h", Some("150"))
            .element(3, 2, 0, "prim-box")
            .attr(3, "overlay-kind", Some("tooltip"))
            .attr(3, "overlay-open", Some("true"))
            .attr(3, "overlay-placement", Some("top"))
            .attr(3, "overlay-anchor-rect", Some("40,50,0,0"))
            .attr(3, "overlay-anchor-space", Some("parent"))
            .element(4, 2, 0, "prim-box")
            .attr(4, "overlay-kind", Some("flyout"))
            .attr(4, "overlay-open", Some("true"))
            .attr(4, "overlay-placement", Some("bottom-end"))
            .attr(4, "overlay-anchor-rect", Some("10,20,60,30"))
            .attr(4, "overlay-anchor-space", Some("window"));
        c.apply(&mut tree).expect("apply tree");

        let root_key = tree.key(1).unwrap();
        let parent_key = tree.key(2).unwrap();
        let tip_key = tree.key(3).unwrap();
        let fly_key = tree.key(4).unwrap();

        let handle = SceneHandle::new(owner, false, "Anchor Rect Test");
        {
            let mut h = handle.borrow_mut();
            h.set_dpi(144); // 1.5x scale
            let _ = h.sync_wire_tree(&tree, root_key).expect("sync scene");
            h.layout_to_client();
        }
        let parent_rect = handle
            .inner()
            .borrow()
            .node_screen_rect(host_scene::NodeId(parent_key as u64))
            .expect("parent screen rect");
        let mut client_origin = POINT { x: 0, y: 0 };
        // SAFETY: `owner` is a live window on this UI thread.
        unsafe {
            ClientToScreen(owner, &mut client_origin);
        }

        let scene_opt = Some(handle);
        let tip_anchor = resolve_overlay_anchor_rect(&tree, tip_key, &scene_opt, owner)
            .expect("parent-space point anchor");
        // 40 * 1.5 = 60, 50 * 1.5 = 75, point anchor w=0, h=0
        assert_eq!(tip_anchor.left, parent_rect.left + 60);
        assert_eq!(tip_anchor.top, parent_rect.top + 75);
        assert_eq!(tip_anchor.right, tip_anchor.left);
        assert_eq!(tip_anchor.bottom, tip_anchor.top);

        let fly_anchor = resolve_overlay_anchor_rect(&tree, fly_key, &scene_opt, owner)
            .expect("window-space box anchor");
        // 10 * 1.5 = 15, 20 * 1.5 = 30, (10+60)*1.5 = 105, (20+30)*1.5 = 75
        assert_eq!(fly_anchor.left, client_origin.x + 15);
        assert_eq!(fly_anchor.top, client_origin.y + 30);
        assert_eq!(fly_anchor.right, client_origin.x + 105);
        assert_eq!(fly_anchor.bottom, client_origin.y + 75);

        drop(scene_opt);
        // SAFETY: Destroying our own test window.
        unsafe {
            DestroyWindow(owner);
        }
    }
}
