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
                Control::Panel
                    | Control::Text
                    | Control::Image
                    | Control::FileButton
                    | Control::FolderButton
                    | Control::FileDropTarget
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
            } else if view.kind == Control::SplitPane {
                if let Some(split) = &view.split_pane {
                    split.set_colors(self.palette.splitter(background));
                }
            } else if view.kind == Control::Text {
                view.paint(self.palette.text_styled(
                    background,
                    node.attr("text-tone").unwrap_or(""),
                    node.attr("text-align").unwrap_or(""),
                    view.props.ellipsize,
                    view.props.tabular,
                ))?;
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
        match view.kind {
            Control::FileButton | Control::FolderButton => {
                let button = palette.button(background, view.props.emphasis, false);
                let disabled = palette.disabled_button(background);
                theme::set_button(view.handle, button, disabled, palette.rtl());
            }
            Control::FileDropTarget => {
                let borderless = node.attr("drop-style") == Some("borderless");
                let show_label = !view.props.hide_label && !view.props.label.is_empty();
                let radius = number(node, "radius", 8).clamp(0, 64);
                let config =
                    palette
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
            _ => {}
        }
    }

    /// Bring the whole window up to date with the tree: visit every node,
    /// restyle every control and lay the window out again. This is the
    /// reference that `sync_changed` must match. It runs on a surface's
    /// first sync, when its content root changes, in the spec verify
    /// mode's fresh twins, in the differential tests, and for every batch
    /// under `ROC_WINDOWS_FULL_SYNC=1`.
    fn content_is_primitive(&self, tree: &Tree) -> bool {
        tree.contains(self.content)
            && matches!(
                &tree.node(self.content).kind,
                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
            )
            && (tree.node(self.content).attr("spec-kind") != Some("context-menu")
                || subtree_is_pure_primitive(tree, self.content))
    }

    fn sync_top_level_scene(
        &mut self,
        tree: &Tree,
        wrapper: WindowDeclaration<'_>,
        appearance: Appearance,
    ) -> Result<()> {
        self.content = wrapper.content;
        self.set_appearance(appearance)?;
        self.backdrop = wrapper.backdrop;
        self.taskbar_progress = wrapper.taskbar_progress;
        self.sync_status(wrapper.status)?;
        if !self.views.is_empty() {
            let doomed: Vec<Key> = self.views.keys().copied().collect();
            self.hide_doomed(&doomed);
            self.prune(|_| false);
        }
        self.brushes.begin();
        let background = self.palette.background();
        let brush = self.brushes.get(background);
        let dark = self.palette.dark();
        theme::frame(self.window, &self.palette, brush, self.framed);
        self.framed = Some(dark);
        self.brushes.sweep();
        self.sync_ground()?;

        if self.scene_host.is_none() {
            let title = window_text(self.window);
            self.scene_host = Some(crate::scene::SceneHandle::new(self.window, true, title));
        }
        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            host.set_dpi(self.dpi);
            host.set_backdrop_colorref(background);
            if let Some(events) = host.sync_wire_tree(tree, self.content)? {
                self.pending_a11y.push(events);
            }
            host.present()?;
        }
        self.default_buttons.clear();
        collect_window_defaults(tree, self.content, &mut self.default_buttons);
        self.check_default_button()?;
        self.overlay_keys.clear();
        collect_overlay_keys(tree, self.content, &mut self.overlay_keys);
        self.sync_overlays(tree)?;
        self.mounted = true;
        Ok(())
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
        if self.content_is_primitive(tree) {
            return self.sync_top_level_scene(tree, wrapper, appearance);
        }
        self.scene_host = None;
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
        if self.content_is_primitive(tree) {
            self.sync_top_level_scene(tree, wrapper, appearance)?;
            return Ok(false);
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
                    if view.kind == Control::Text {
                        let caption = view.props.caption.clone();
                        view.rebuild_text_font(
                            &self.fonts,
                            ui_fonts.as_ref(),
                            &self.font_registry,
                            &self.assets,
                            &caption,
                        );
                    } else {
                        view.font(font);
                    }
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

    /// Show new status texts in place. The bar keeps its height, so the
    /// content keeps its layout.
    pub(super) fn arrange_status(&mut self) -> Result<()> {
        if let Some(status) = &mut self.status {
            let mut client = RECT::default();
            // SAFETY: The client rectangle and app HWND are live.
            unsafe { GetClientRect(self.window, &mut client) };
            status.arrange(
                client.right,
                client.bottom,
                self.dpi,
                self.preferences.text_scale,
            )?;
        }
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
                let mut created = false;
                if let std::collections::btree_map::Entry::Vacant(slot) = self.views.entry(key) {
                    let initial_text_font = match kind {
                        Control::Text => {
                            let role = FontRole::read(node.attr("text-style").unwrap_or(""));
                            let typeface = Typeface::read(node);
                            if typeface.is_none() && self.ui_fonts.is_none() {
                                Some(self.fonts.get(role))
                            } else {
                                // `rebuild_text_font` immediately selects the packaged font below;
                                // skip sending a throwaway `WM_SETFONT(Body)` during `CreateWindowExW`.
                                Some(null_mut())
                            }
                        }
                        _ => None,
                    };
                    let mut view = View::new(parent, self.font, kind, initial_text_font)?;
                    if kind == Control::Text
                        && initial_text_font.is_some_and(|font| !font.is_null())
                    {
                        view.font_role = FontRole::read(node.attr("text-style").unwrap_or(""));
                    }
                    self.handles.insert(view.handle as usize, key);
                    if view.shader.is_some() {
                        self.poll_views.insert(key);
                    }
                    slot.insert(view);
                    created = true;
                }
                let caption = match kind {
                    Control::Panel | Control::ScrollView | Control::SplitPane | Control::Scene => {
                        String::new()
                    }
                    Control::FileDropTarget | Control::Image | Control::ShaderView => {
                        node.attr("label").unwrap_or("").into()
                    }
                    _ => tree.caption(key),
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
                if kind == Control::Text {
                    let role = FontRole::read(node.attr("text-style").unwrap_or(""));
                    let typeface = Typeface::read(node);
                    if (created && self.ui_fonts.is_some())
                        || role != view.font_role
                        || typeface != view.typeface
                    {
                        view.font_role = role;
                        view.typeface = typeface;
                        view.rebuild_text_font(
                            &self.fonts,
                            self.ui_fonts.as_ref(),
                            &self.font_registry,
                            &self.assets,
                            &caption,
                        );
                    } else if caption != view.props.caption && view.packaged_font.is_some() {
                        let font = view.resolve_text_font(
                            &self.fonts,
                            view.packaged_font.as_ref(),
                            &caption,
                        );
                        view.set_text_font(font);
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
                        emphasis: ButtonEmphasis::parse(node.attr("emphasis")),
                        command_icon: node.attr("command-icon").unwrap_or("").into(),
                        ellipsize: node.attr("ellipsize-end").is_some_and(enabled_flag),
                        tabular: node.attr("text-numerals") == Some("tabular"),
                    },
                )?;
                self.overlays
                    .set_attr_tooltip(key, node.attr("tooltip").unwrap_or(""));
                if matches!(kind, Control::Image | Control::ShaderView) || tag == "ui-status-text" {
                    let role = if tag == "ui-status-text" {
                        Role::Status {
                            polite: node.attr("announcement") == Some("polite"),
                        }
                    } else {
                        Role::Graphic {
                            included: node.attr("graphic-kind") != Some("decorative")
                                && node.attr("graphic-present") != Some("false")
                                && !view.props.caption.trim().is_empty(),
                        }
                    };
                    let semantic = Semantics {
                        name: view.props.caption.clone(),
                        details: node.attr("graphic-details").unwrap_or("").into(),
                        role,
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
                if kind.is_push_button() {
                    view.button_icon.sync(
                        view.handle,
                        &self.assets,
                        &view.props.command_icon,
                        self.dpi,
                        self.fonts.icon(16),
                    );
                }
                if kind == Control::Scene {
                    if let Some(scene) = &view.scene {
                        let mut host = scene.borrow_mut();
                        host.set_dpi(self.dpi);
                        host.set_backdrop_colorref(self.palette.background());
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

/// True when every non-overlay element under `key` is a `prim-*` (or empty fragment) node.
fn subtree_is_pure_primitive(tree: &Tree, key: Key) -> bool {
    if !tree.contains(key) {
        return true;
    }
    let node = tree.node(key);
    let Kind::Element(tag) = &node.kind else {
        return true;
    };
    if !tag.is_empty() && !crate::scene::is_primitive_tag(tag) {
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
