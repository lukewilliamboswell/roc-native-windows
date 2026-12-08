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
    Owned(Key, Option<Key>),
    Open(Option<Key>),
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
    /// Only a tab strip's page is, owned by the strip.
    Page(Key),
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
            self.tooltips.set_theme(dark, self.dpi);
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
        if tag == "ui-dialog" {
            return Ok(());
        }
        if self.views.contains_key(&key) {
            background = self.style_view(tree, key, background)?;
            if let Some(styled) = styled.as_deref_mut() {
                styled.insert(key);
            }
            let kind = self.views[&key].kind;
            if kind == Control::Tabs {
                if let Some(page) = layout_bridge::tab_panel(tree, node) {
                    self.style_node(tree, page, background, styled.as_deref_mut())?;
                }
                return Ok(());
            }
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
        if matches!(self.views[&key].kind, Control::Panel | Control::Expander)
            && before != Some(below)
        {
            for &child in &tree.node(key).children {
                self.style_node(tree, child, below, Some(styled))?;
            }
        }
        Ok(())
    }

    /// The background the nearest non-transparent panel or expander above `key`
    /// paints, or the window's.
    fn inherited_background(&self, tree: &Tree, key: Key) -> u32 {
        let mut at = key;
        while at != self.content {
            let Some(parent) = tree.parent(at) else { break };
            if let Some(view) = self.views.get(&parent) {
                if view.kind == Control::Panel {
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
                } else if view.kind == Control::Expander {
                    let outer = self.inherited_background(tree, parent);
                    return self.palette.expander(outer).fill;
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
                    | Control::Divider
                    | Control::Text
                    | Control::Icon
                    | Control::Image
                    | Control::InfoBar
                    | Control::Button
                    | Control::MenuButton
                    | Control::FileButton
                    | Control::FolderButton
                    | Control::ToggleSwitch
                    | Control::Checkbox
                    | Control::AggregateCheckbox
                    | Control::RadioGroup
                    | Control::Link
                    | Control::Tabs
                    | Control::Toolbar
                    | Control::Slider
                    | Control::RangeSlider
                    | Control::ProgressBar
                    | Control::Badge
                    | Control::Expander
                    | Control::FileDropTarget
            );
            theme::ground::set_outer_bg(view.handle, outer_background, self_paints_shader);
            if !view.label.is_null() {
                theme::ground::set_outer_bg(view.label, outer_background, true);
            }
            if let Some(editor) = &view.civil_edit {
                if let Some(chooser) = editor.chooser {
                    theme::ground::set_outer_bg(chooser, outer_background, true);
                }
                if !editor.note.is_null() {
                    theme::ground::set_outer_bg(editor.note, outer_background, true);
                }
            }
            if let Some(status) = view.grid.as_ref().and_then(|grid| grid.status()) {
                theme::ground::set_outer_bg(status, outer_background, false);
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
            } else if view.kind == Control::Divider {
                view.paint(self.palette.divider(background))?;
            } else if view.kind == Control::SplitPane {
                if let Some(split) = &view.split_pane {
                    split.set_colors(self.palette.splitter(background));
                }
            } else if view.kind == Control::RangeSlider {
                if let Some(rs) = &view.range_slider {
                    rs.set_colors(self.palette.range_slider(background));
                }
            } else if view.kind == Control::Text {
                view.paint(self.palette.text_styled(
                    background,
                    node.attr("text-tone").unwrap_or(""),
                    node.attr("text-align").unwrap_or(""),
                    view.props.ellipsize,
                    view.props.tabular,
                ))?;
            } else if view.kind == Control::Icon {
                let glyph = parse_glyph_hex(node.attr("glyph").unwrap_or(""));
                let tone = CellTone::parse(node.attr("tone"));
                view.paint(self.palette.icon(background, tone, glyph))?;
            } else if view.kind == Control::Badge {
                let tone = CellTone::parse(node.attr("badge-tone"));
                let pill = self.palette.pill(tone, background);
                theme::set_badge(
                    view.handle,
                    Some(theme::BadgeConfig {
                        outer_bg: background,
                        fill: pill.fill,
                        text: pill.text,
                        high_contrast: self.palette.high_contrast(),
                        rtl: self.palette.rtl(),
                        square: self.palette.square_corners(),
                    }),
                );
            } else if let Some(bar) = &mut view.info_bar {
                let severity = InfoBarSeverity::parse(node.attr("severity"));
                let colors = self.palette.info_bar(severity, background);
                let fill_brush = self.brushes.get(colors.fill);
                if let Some(btn) = bar.action {
                    theme::ground::set_outer_bg(btn, colors.fill, false);
                }
                if let Some(btn) = bar.dismiss {
                    theme::ground::set_outer_bg(btn, colors.fill, false);
                }
                bar.style(&self.palette, colors, fill_brush);
            } else if let Some(expander) = &mut view.expander {
                let colors = self.palette.expander(background);
                let caption_font = self
                    .ui_fonts
                    .as_ref()
                    .and_then(|app| app.get(FontRole::Caption))
                    .map_or_else(|| self.fonts.get(FontRole::Caption), PackagedFont::handle);
                theme::ground::set_outer_bg(expander.body_bg, outer_background, true);
                expander.style(view.handle, colors, self.fonts.body_strong(), caption_font);
                background = colors.fill;
                view.surface_color = Some(background);
            }
            if let Some(report) = &mut view.list_view {
                report.set_rtl(view.handle, self.palette.rtl());
            }
            if let Some(grid) = &mut view.grid {
                grid.report_mut().set_rtl(view.handle, self.palette.rtl());
            }
            if !view.label.is_null() {
                let label = self.palette.text(background, "primary", "start", false);
                if let Some(style) = &mut view.label_style {
                    style.update(label);
                } else {
                    view.label_style = Some(StyledWindow::new(view.label, label)?);
                }
            }
            if let Some(editor) = &mut view.civil_edit {
                editor.style(self.palette.text(background, "primary", "start", false))?;
            }
            if let Some(picture) = &mut view.picture {
                picture.set_background(background);
            }
            if let Some(shader) = &mut view.shader {
                shader.set_background(background);
            }
            let fill = if view.kind.is_field() {
                self.palette.field_on(background)
            } else {
                background
            };
            let colors = (fill, self.palette.foreground_on(fill), self.palette.dark());
            let brush = self.brushes.get(fill);
            let chrome_brush = self.brushes.get(background);
            if let Some(search) = &mut view.search_box {
                let search_colors = self.palette.search_box(background);
                theme::ground::set_outer_bg(view.handle, search_colors.fill, false);
                theme::ground::set_outer_bg(search.frame, outer_background, true);
                theme::ground::set_outer_bg(search.clear, search_colors.fill, false);
                search.style(&self.palette, search_colors, brush);
            }
            apply_colors(
                view,
                colors,
                brush,
                chrome_brush,
                background,
                self.palette.high_contrast(),
                self.palette.rtl(),
            );
            if view.kind == Control::ToggleSwitch {
                theme::set_switch(view.handle, &self.palette, background);
            }
            self.decorate(tree, key, fill, background);
        }
        Ok(background)
    }

    /// Record the custom-drawn parts a control paints with: accent
    /// selection, column headers, Fluent push buttons, Fluent tabs
    /// and drop targets, and slider and progress fills. Each falls back to
    /// native drawing when `None`.
    fn decorate(&self, tree: &Tree, key: Key, fill: u32, background: u32) {
        let Some(view) = self.views.get(&key) else {
            return;
        };
        let node = tree.node(key);
        let palette = &self.palette;
        match view.kind {
            Control::ListView | Control::DataGrid => {
                theme::set_list_colors(view.handle, Some(palette.list(fill)));
                // SAFETY: The report view is live on this thread.
                let header = unsafe { SendMessageW(view.handle, LVM_GETHEADER, 0, 0) } as HWND;
                theme::set_header(
                    header,
                    (!palette.high_contrast()).then(|| palette.header(fill)),
                    palette.rtl(),
                );
            }
            Control::Checkbox | Control::AggregateCheckbox => {
                theme::set_check(view.handle, palette.check(background), palette.rtl());
            }
            Control::RadioGroup => {
                let check = palette.check(background);
                theme::set_check(view.handle, check, palette.rtl());
                for &radio in view.choices.radios() {
                    theme::set_check(radio, check, palette.rtl());
                }
            }
            Control::Edit | Control::TextArea | Control::DatePicker | Control::TimePicker => {
                theme::set_field_colors(view.handle, palette.field_colors(background, fill));
                let invalid = !view.props.feedback.is_empty()
                    || view.civil_edit.as_ref().is_some_and(CivilEdit::invalid);
                theme::set_field_invalid(view.handle, invalid);
                if let Some(chooser) = view.civil_edit.as_ref().and_then(|editor| editor.chooser) {
                    let button = palette.button(background, ButtonEmphasis::Standard, false);
                    let disabled = palette.disabled_button(background);
                    theme::set_button(chooser, button, disabled, palette.rtl());
                }
            }
            Control::TreeView => {
                theme::set_selection(view.handle, palette.selection(fill));
                theme::set_field_colors(view.handle, palette.field_colors(background, fill));
                // Remove Win95 dotted connector lines outside High Contrast; keep them in HC.
                // SAFETY: The TreeView handle is live on this UI thread.
                unsafe {
                    let style = GetWindowLongPtrW(view.handle, GWL_STYLE) as u32;
                    let lines = TVS_HASLINES | TVS_LINESATROOT;
                    let desired = if palette.high_contrast() {
                        style | lines
                    } else {
                        style & !lines
                    };
                    if desired != style {
                        SetWindowLongPtrW(view.handle, GWL_STYLE, desired as isize);
                    }
                }
            }
            Control::ListBox | Control::ComboBox => {
                theme::set_selection(view.handle, palette.selection(fill));
                theme::set_field_colors(view.handle, palette.field_colors(background, fill));
            }
            Control::Button | Control::MenuButton | Control::FileButton | Control::FolderButton => {
                let button =
                    palette.button(background, view.props.emphasis, view.props.window_default);
                let disabled = palette.disabled_button(background);
                theme::set_button(view.handle, button, disabled, palette.rtl());
            }
            Control::Link => {
                theme::set_link(view.handle, Some(palette.link(background)));
            }
            Control::Slider => {
                let range = if self.cards.contains_fill(background) {
                    palette.shader_range(background, CellTone::Accent)
                } else {
                    palette.range(background)
                };
                theme::set_range(view.handle, range);
            }
            Control::ProgressBar => {
                let tone = CellTone::parse(node.attr("tone").or(Some("accent")));
                let range = if self.cards.contains_fill(background) {
                    palette.shader_range(background, tone)
                } else {
                    palette.progress_range(background, tone)
                };
                theme::set_range(view.handle, range);
            }
            Control::Tabs => {
                let segmented = node.attr("tab-style") == Some("segmented");
                let config = palette
                    .tabs(background)
                    .map(|colors| theme::TabStyleConfig {
                        colors,
                        segmented,
                        rtl: palette.rtl(),
                    });
                theme::set_tab_style(view.handle, config);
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
            if let Some(events) = host.sync_wire_tree(tree, self.content) {
                self.pending_a11y.push(events);
            }
            host.present()?;
        }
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
            self.sync_node(tree, self.content, None, native_dirty)?;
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

        let mut targets = BTreeMap::new();
        // What changed below each mounted collection, so it reads only the
        // rows those nodes belong to (data-1).
        let mut deltas: BTreeMap<Key, Delta> = BTreeMap::new();
        let mut target_cache = TargetCache::default();
        let parents = changes.structure.iter().map(|key| (key, true));
        for (key, restructured) in changes
            .changed
            .iter()
            .map(|key| (key, false))
            .chain(parents)
        {
            if scopes.get(key).is_some_and(|&id| id != owner) {
                continue;
            }
            if let Some((target, tab_owner)) =
                self.sync_target_cached(tree, *key, &mut target_cache)
                && owns(&target)
            {
                targets.insert(target, tab_owner);
                if self.views.get(&target).is_some_and(View::is_collection) {
                    let delta = deltas.entry(target).or_default();
                    if restructured {
                        delta.structure.push(*key);
                    } else {
                        delta.changed.push(*key);
                    }
                }
            }
        }
        // A collection whose children changed places what moved, came and
        // went by those nodes alone, instead of flattening every item.
        for key in &changes.moved {
            if scopes.get(key).is_some_and(|&id| id != owner) {
                continue;
            }
            if let Some((target, _)) = self.sync_target_cached(tree, *key, &mut target_cache)
                && owns(&target)
                && let Some(delta) = deltas.get_mut(&target)
            {
                delta.moved.push(*key);
            }
        }
        let removed: std::rc::Rc<[Key]> = changes.removed.as_slice().into();
        for delta in deltas.values_mut() {
            if !delta.structure.is_empty() {
                delta.removed = removed.clone();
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
                        if let Some((target, tab_owner)) =
                            self.sync_target_cached(tree, at, &mut cache)
                        {
                            targets.insert(target, tab_owner);
                        }
                    }
                    _ => {}
                }
            }
        }

        // New controls are created in tree order, as the full walk creates
        // them, since a control that layout never places keeps the
        // z-order it was created in.
        let mut targets: Vec<(Key, Option<Key>)> = targets.into_iter().collect();
        if targets.len() > 1 && targets.iter().any(|(key, _)| !self.views.contains_key(key)) {
            sort_by_preorder(tree, &mut targets);
        }
        let epoch = native::font_epoch();
        let mut moved = Vec::new();
        let mut default_button = false;
        let mut may_have_new_hwnds = status == StatusChange::Presence;
        // A collection that suspends its painting for a bulk edit stays
        // suspended until it is placed, and repaints once.
        let held = native::RedrawHold::begin();
        {
            let _span = work::span(work::Span::SyncView);
            for &(target, tab_owner) in &targets {
                let existed = self.views.contains_key(&target);
                let (_, collection) =
                    self.sync_view(tree, target, tab_owner, deltas.get(&target), native_dirty)?;
                let Some(view) = self.views.get(&target) else {
                    if self.remember_print(tree, target) {
                        moved.push(target);
                    }
                    continue;
                };
                if !existed
                    || matches!(
                        view.kind,
                        Control::RadioGroup
                            | Control::InfoBar
                            | Control::Expander
                            | Control::SearchBox
                            | Control::DatePicker
                            | Control::TimePicker
                    )
                {
                    may_have_new_hwnds = true;
                }
                default_button |= view.props.window_default;
                if view.kind == Control::Image {
                    pictures.insert(target);
                }
                // A collection is measured from its native control (row and
                // header heights, tab pages, toolbar rows) and places its radio
                // buttons, so one that read its rows again lays out again.
                if self.remember_print(tree, target) || collection {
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
                for &(target, _) in &targets {
                    if !styled.contains(&target) {
                        self.style_one(tree, target, &mut styled)?;
                    }
                }
            }
        }
        if default_button {
            self.check_default_button()?;
        }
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
            let caption_font = ui_fonts
                .as_ref()
                .and_then(|app| app.get(FontRole::Caption))
                .map_or_else(|| self.fonts.get(FontRole::Caption), PackagedFont::handle);
            let strong_font = self.fonts.body_strong();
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
                    } else if view.kind == Control::Icon {
                        let icon_font = self.fonts.icon(view.props.icon_size).unwrap_or(null_mut());
                        view.set_text_font(icon_font);
                    } else if view.kind == Control::Badge {
                        view.set_text_font(caption_font);
                    } else {
                        view.font(font);
                    }
                    if let Some(bar) = &mut view.info_bar {
                        bar.set_fonts(font, strong_font);
                    }
                    if let Some(grid) = &view.grid {
                        grid.font(font);
                    }
                }
                if let Some(status) = &self.status {
                    status.font(font);
                }
                self.font = font;
                self.ui_fonts = ui_fonts;
                for view in self.views.values_mut() {
                    if let Some(report) = &mut view.list_view {
                        report.measure(view.handle, font, self.dpi)?;
                    }
                    if let Some(grid) = &mut view.grid {
                        grid.report_mut().measure(view.handle, font, self.dpi)?;
                    }
                    if view.kind == Control::Tabs {
                        view.choices.sync_tab_metrics(
                            view.handle,
                            &self.assets,
                            self.dpi,
                            self.fonts.icon(16),
                        );
                    }
                }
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
        self.views.retain(|key, view| {
            if owns(key) {
                true
            } else {
                self.tooltips.remove(view.handle);
                self.handles.remove(&(view.handle as usize));
                if let Some(button) = view.civil_edit.as_ref().and_then(|editor| editor.chooser) {
                    self.handles.remove(&(button as usize));
                }
                if let Some(bar) = &view.info_bar {
                    for btn in [bar.action, bar.dismiss].into_iter().flatten() {
                        self.handles.remove(&(btn as usize));
                    }
                }
                if let Some(search) = &view.search_box {
                    self.handles.remove(&(search.clear as usize));
                }
                for &radio in view.choices.radios() {
                    self.radio_handles.remove(&(radio as usize));
                }
                self.poll_views.remove(key);
                self.grid_views.remove(key);
                self.combo_views.remove(key);
                self.default_buttons.remove(key);
                self.expander_views.remove(key);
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
                self.tooltips.remove(view.handle);
                self.handles.remove(&(view.handle as usize));
                if let Some(button) = view.civil_edit.as_ref().and_then(|editor| editor.chooser) {
                    self.handles.remove(&(button as usize));
                }
                if let Some(bar) = &view.info_bar {
                    for btn in [bar.action, bar.dismiss].into_iter().flatten() {
                        self.handles.remove(&(btn as usize));
                    }
                }
                if let Some(search) = &view.search_box {
                    self.handles.remove(&(search.clear as usize));
                }
                for &radio in view.choices.radios() {
                    self.radio_handles.remove(&(radio as usize));
                }
                self.poll_views.remove(&key);
                self.grid_views.remove(&key);
                self.combo_views.remove(&key);
                self.default_buttons.remove(&key);
                self.expander_views.remove(&key);
            }
        }
    }

    fn check_default_button(&self) -> Result<()> {
        if self.default_buttons.len() > 1 {
            return Err("a window can have only one default button".into());
        }
        Ok(())
    }

    /// The node whose sync reads `key`, and its tab owner, as the full walk
    /// from the content root would reach it: a text is read by its parent,
    /// and a node inside a list, tree, option list, toolbar, grid or shader
    /// by that control. `None` when the walk never reaches `key`, such as a
    /// window declaration or a dialog's content. O(depth), memoized across a
    /// batch so thousands of cells inside one collection resolve in O(1).
    fn sync_target_cached(
        &self,
        tree: &Tree,
        key: Key,
        cache: &mut TargetCache,
    ) -> Option<(Key, Option<Key>)> {
        // Fast path: check cached parent state before walking to content root.
        if key != self.content
            && let Some(parent) = tree.parent(key)
            && let Some(&parent_state) = cache.parents.get(&parent)
        {
            return match parent_state {
                ParentTarget::Skip => None,
                ParentTarget::Owned(target, tab_owner) => {
                    if matches!(tree.node(key).kind, Kind::Element(_)) {
                        cache.parents.insert(key, parent_state);
                    }
                    Some((target, tab_owner))
                }
                ParentTarget::Open(tab_owner) => {
                    let node = tree.node(key);
                    match &node.kind {
                        Kind::Element(tag) if tag == "ui-dialog" => {
                            cache.parents.insert(key, ParentTarget::Skip);
                            None
                        }
                        Kind::Element(tag) => {
                            match Control::from_tag(tag).ok().flatten() {
                                Some(Control::Tabs) => {
                                    // Tabs routes its tab_panel child differently from its choices,
                                    // so leave it out of `cache.parents` and fall back when queried.
                                }
                                Some(kind) if kind.owns_subtree() => {
                                    cache
                                        .parents
                                        .insert(key, ParentTarget::Owned(key, tab_owner));
                                }
                                _ => {
                                    cache.parents.insert(key, ParentTarget::Open(tab_owner));
                                }
                            }
                            Some((key, tab_owner))
                        }
                        _ => Some((parent, tab_owner)),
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
        let mut tab_owner = None;
        let mut parent_owner = None;
        let len = cache.path.len();
        for index in (0..len).rev() {
            let at = cache.path[index];
            let node = tree.node(at);
            let Kind::Element(tag) = &node.kind else {
                // Text and comments sit only below elements.
                return cache
                    .path
                    .get(index + 1)
                    .map(|&parent| (parent, parent_owner));
            };
            if tag == "ui-dialog" {
                cache.parents.insert(at, ParentTarget::Skip);
                return None;
            }
            if index == 0 {
                match Control::from_tag(tag).ok().flatten() {
                    Some(Control::Tabs) => {}
                    Some(kind) if kind.owns_subtree() => {
                        cache.parents.insert(at, ParentTarget::Owned(at, tab_owner));
                    }
                    _ => {
                        cache.parents.insert(at, ParentTarget::Open(tab_owner));
                    }
                }
                return Some((at, tab_owner));
            }
            let next = cache.path[index - 1];
            parent_owner = tab_owner;
            match Control::from_tag(tag).ok().flatten() {
                Some(Control::Tabs) if tab_panel(tree, node) == Some(next) => {
                    tab_owner = Some(at);
                }
                Some(kind) if kind.owns_subtree() => {
                    if kind != Control::Tabs {
                        cache.parents.insert(at, ParentTarget::Owned(at, tab_owner));
                    }
                    for &desc in &cache.path[..index] {
                        if matches!(tree.node(desc).kind, Kind::Element(_)) {
                            cache
                                .parents
                                .insert(desc, ParentTarget::Owned(at, tab_owner));
                        }
                    }
                    return Some((at, tab_owner));
                }
                _ => {
                    cache.parents.insert(at, ParentTarget::Open(tab_owner));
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
        if let Some(view) = self.views.get(&key) {
            view.progress.visible().hash(&mut hasher);
        }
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
        tab_owner: Option<Key>,
        native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<()> {
        let (below, _) = self.sync_view(tree, key, tab_owner, None, native_dirty)?;
        if matches!(tree.node(key).kind, Kind::Element(_)) {
            self.remember_print(tree, key);
        }
        match below {
            Below::Children => {
                for &child in &tree.node(key).children {
                    self.sync_node(tree, child, tab_owner, native_dirty)?;
                }
            }
            Below::Page(panel) => self.sync_node(tree, panel, Some(key), native_dirty)?,
            Below::Nothing => {}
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

    /// Bring one node's view up to date, and say how far the walk goes
    /// below it and whether a collection read its rows again. A collection
    /// whose subtree, font, DPI and enabled state are unchanged since it
    /// last read them skips its rows (data-1). Given `delta`, what changed
    /// below it since its last sync, it reads only the rows that holds.
    fn sync_view(
        &mut self,
        tree: &Tree,
        key: Key,
        tab_owner: Option<Key>,
        delta: Option<&Delta>,
        native_dirty: &BTreeMap<Key, u64>,
    ) -> Result<(Below, bool)> {
        work::count(Op::SyncVisit);
        let node = tree.node(key);
        if let Kind::Element(tag) = &node.kind {
            if tag == "ui-dialog" {
                return Ok((Below::Nothing, false));
            }
            if let Some(kind) = Control::from_tag(tag)? {
                let parent = self.parent_hwnd(tree, key);
                let mut created = false;
                if let std::collections::btree_map::Entry::Vacant(slot) = self.views.entry(key) {
                    let caption_font = self
                        .ui_fonts
                        .as_ref()
                        .and_then(|app| app.get(FontRole::Caption))
                        .map_or_else(|| self.fonts.get(FontRole::Caption), PackagedFont::handle);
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
                        Control::Icon => {
                            let icon_size = number(node, "size", 16).clamp(8, 256) as u16;
                            Some(self.fonts.icon(icon_size).unwrap_or(null_mut()))
                        }
                        _ => None,
                    };
                    let mut view = View::new(
                        parent,
                        self.font,
                        self.fonts.body_strong(),
                        caption_font,
                        kind,
                        initial_text_font,
                    )?;
                    if kind == Control::Text
                        && initial_text_font.is_some_and(|font| !font.is_null())
                    {
                        view.font_role = FontRole::read(node.attr("text-style").unwrap_or(""));
                    }
                    self.handles.insert(view.handle as usize, key);
                    if let Some(button) = view.civil_edit.as_ref().and_then(|editor| editor.chooser)
                    {
                        self.handles.insert(button as usize, key);
                    }
                    if let Some(search) = &view.search_box {
                        self.handles.insert(search.clear as usize, key);
                    }
                    if view.civil_edit.is_some() || view.shader.is_some() {
                        self.poll_views.insert(key);
                    }
                    if view.grid.is_some() {
                        self.grid_views.insert(key);
                    }
                    if kind == Control::ComboBox {
                        self.combo_views.insert(key);
                    }
                    if kind == Control::Expander {
                        self.expander_views.insert(key);
                    }
                    slot.insert(view);
                    created = true;
                }
                let caption = match kind {
                    Control::Panel
                    | Control::Divider
                    | Control::ScrollView
                    | Control::SplitPane
                    | Control::Scene => String::new(),
                    Control::Checkbox
                    | Control::ToggleSwitch
                    | Control::AggregateCheckbox
                    | Control::Expander
                    | Control::InfoBar => node.attr("title").unwrap_or("").into(),
                    Control::MenuButton => node
                        .attr("title")
                        .map(str::to_owned)
                        .unwrap_or_else(|| tree.caption(key)),
                    Control::Edit | Control::SearchBox => node.attr("value").unwrap_or("").into(),
                    Control::RadioGroup
                    | Control::Tabs
                    | Control::TreeView
                    | Control::FileDropTarget => node.attr("label").unwrap_or("").into(),
                    Control::TextArea => canonical_lines(node.attr("value").unwrap_or("")),
                    Control::Image | Control::Icon | Control::ShaderView | Control::Toolbar => {
                        node.attr("label").unwrap_or("").into()
                    }
                    _ => tree.caption(key),
                };
                let shader_inputs = (kind == Control::ShaderView).then(|| {
                    ShaderInputs::read(&self.assets, tree, key, |child| self.raster(child))
                });
                let view = self.views.get_mut(&key).unwrap();
                view.reparent(parent);
                view.tab_owner = tab_owner;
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
                let icon_size = number(node, "size", 16).clamp(8, 256) as u16;
                if kind == Control::Icon && (created || icon_size != view.props.icon_size) {
                    let icon_font = self.fonts.icon(icon_size).unwrap_or(null_mut());
                    view.set_text_font(icon_font);
                }
                let is_dirty = !created && native_dirty.contains_key(&key);
                view.update(
                    parent,
                    self.font,
                    Props {
                        caption,
                        civil: kind
                            .civil()
                            .map(|mode| CivilValue::parse(mode, node.attr("value").unwrap_or("")))
                            .transpose()?,
                        label: node.attr("label").unwrap_or("").into(),
                        hide_label: node.attr("label-visibility") == Some("accessible-only"),
                        placeholder: node.attr("placeholder").unwrap_or("").into(),
                        enabled: node.attr("enabled").is_none_or(enabled_flag),
                        check_state: if kind == Control::AggregateCheckbox {
                            match node.attr("check-state") {
                                Some("true") => BST_CHECKED,
                                Some("mixed") => BST_INDETERMINATE,
                                _ => BST_UNCHECKED,
                            }
                        } else {
                            u32::from(node.attr("checked").is_some_and(enabled_flag))
                        },
                        window_default: node.attr("window-default").is_some_and(enabled_flag),
                        emphasis: ButtonEmphasis::parse(node.attr("emphasis")),
                        command_icon: node.attr("command-icon").unwrap_or("").into(),
                        editable: node.attr("editable").is_some_and(enabled_flag),
                        password: kind == Control::Edit
                            && node.attr("input-mode") == Some("password"),
                        feedback: node.attr("feedback").unwrap_or("").into(),
                        ellipsize: node.attr("ellipsize-end").is_some_and(enabled_flag),
                        tabular: node.attr("text-numerals") == Some("tabular"),
                        icon_size,
                    },
                    is_dirty,
                )?;
                if view.props.window_default {
                    self.default_buttons.insert(key);
                } else {
                    self.default_buttons.remove(&key);
                }
                self.tooltips
                    .set(view.handle, node.attr("tooltip").unwrap_or(""));
                if let Some(bar) = &mut view.info_bar {
                    let (added, removed) = bar.sync_content(
                        parent,
                        self.font,
                        crate::controls::info_bar::InfoBarContent {
                            title: node.attr("title").unwrap_or(""),
                            message: node.attr("message").unwrap_or(""),
                            has_action: node.attr("has-action").is_some_and(enabled_flag),
                            action_label: node.attr("action-label").unwrap_or(""),
                            dismissible: node.attr("dismissible").is_some_and(enabled_flag),
                        },
                    )?;
                    for hwnd in removed {
                        self.handles.remove(&(hwnd as usize));
                    }
                    for hwnd in added {
                        self.handles.insert(hwnd as usize, key);
                    }
                    let semantic = Semantics {
                        name: bar.announcement(),
                        details: String::new(),
                        role: Role::Status { polite: true },
                    };
                    if let Some(provider) = &view.semantics {
                        provider.update(semantic);
                    } else {
                        view.semantics = Some(ElementProvider::new(view.handle, semantic)?);
                        self.poll_views.insert(key);
                    }
                }
                if let Some(expander) = &mut view.expander {
                    if !is_dirty {
                        expander.expanded = node.attr("expanded").is_some_and(enabled_flag);
                    }
                    let subtitle = node.attr("subtitle").unwrap_or("");
                    if expander.subtitle != subtitle {
                        expander.subtitle.clear();
                        expander.subtitle.push_str(subtitle);
                    }
                }
                if matches!(kind, Control::Image | Control::Icon | Control::ShaderView)
                    || tag == "ui-status-text"
                {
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
                if kind == Control::Slider && !is_dirty {
                    view.slider.sync(view.handle, node)?;
                }
                if let Some(rs) = &view.range_slider
                    && !is_dirty
                {
                    rs.sync(node, self.dpi)?;
                }
                if let (Some(shader), Some(inputs)) = (&mut view.shader, shader_inputs) {
                    shader.set_inputs(inputs);
                    return Ok((Below::Nothing, false));
                }
                if kind == Control::ProgressBar {
                    let requested = Progress::parse(node.attr("progress").unwrap_or("idle"))?;
                    view.progress
                        .update(view.handle, requested, self.preferences.animations);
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
                if let Some(grid) = &mut view.grid {
                    grid.mount_automation(view.handle, &view.props.label)?;
                }
                if kind == Control::Scene {
                    if let Some(scene) = &view.scene {
                        let mut host = scene.borrow_mut();
                        host.set_dpi(self.dpi);
                        host.set_backdrop_colorref(self.palette.background());
                        if let Some(events) = host.sync_wire_tree(tree, key) {
                            self.pending_a11y.push(events);
                        }
                        let _ = host.present();
                    }
                    return Ok((Below::Nothing, false));
                }
                if kind == Control::MenuButton {
                    return Ok((Below::Nothing, false));
                }
                if !kind.is_collection() {
                    return Ok((Below::Children, false));
                }
                let below = if kind == Control::Tabs {
                    Below::Page(tab_panel(tree, node).ok_or("tab strip is missing its page")?)
                } else {
                    Below::Nothing
                };
                if is_dirty && kind != Control::Toolbar {
                    view.collection_synced = None;
                    return Ok((below, false));
                }
                let stamp = (
                    node.subtree_revision(),
                    self.font as usize,
                    self.dpi,
                    view.props.enabled,
                );
                if view.collection_synced == Some(stamp) {
                    return Ok((below, false));
                }
                // A delta holds every change since the last sync, so it
                // serves only a collection that synced before.
                let delta = delta.filter(|_| view.collection_synced.is_some());
                view.collection_synced = None;
                if kind == Control::TreeView {
                    view.tree.sync(
                        view.handle,
                        tree,
                        key,
                        delta,
                        crate::controls::tree_view::IconContext {
                            assets: &self.assets,
                            dpi: self.dpi,
                            icon_font: self.fonts.icon(16),
                        },
                    )?;
                } else if kind.is_choice() {
                    if kind == Control::RadioGroup {
                        for &radio in view.choices.radios() {
                            self.radio_handles.remove(&(radio as usize));
                        }
                    }
                    let result = view.choices.sync(
                        crate::controls::choice::ChoiceContext {
                            hwnd: view.handle,
                            font: self.font,
                            icon_font: self.fonts.icon(16),
                            kind,
                            assets: &self.assets,
                            dpi: self.dpi,
                        },
                        tree,
                        key,
                        delta,
                    );
                    if kind == Control::RadioGroup {
                        for &radio in view.choices.radios() {
                            self.radio_handles.insert(radio as usize, key);
                        }
                    }
                    result?;
                } else if let Some(toolbar) = &mut view.toolbar {
                    toolbar.sync(
                        view.handle,
                        tree,
                        key,
                        &self.assets,
                        self.dpi,
                        self.fonts.icon(16),
                    )?;
                } else if let Some(grid) = &mut view.grid {
                    grid.sync(
                        tree,
                        key,
                        view.handle,
                        self.font,
                        self.dpi,
                        view.props.enabled,
                        delta,
                    )?;
                    grid.report_mut()
                        .sync_sort(view.handle, node.attr("sort").unwrap_or(""))?;
                } else if let Some(report) = &mut view.list_view {
                    report.sync_tree(view.handle, self.font, self.dpi, tree, key, delta)?;
                    report.sync_sort(view.handle, node.attr("sort").unwrap_or(""))?;
                }
                view.collection_synced = Some(stamp);
                return Ok((below, true));
            }
            return Ok((Below::Children, false));
        }
        Ok((Below::Nothing, false))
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
    let field = view.kind.is_field();
    let chooser = view.civil_edit.as_ref().and_then(|editor| editor.chooser);
    view.chrome = (chrome, background);
    theme::set_colors(
        view.handle,
        brush,
        fill,
        text,
        dark,
        field,
        high_contrast,
        rtl,
    );
    if let Some(chooser) = chooser {
        theme::set_colors(
            chooser,
            chrome,
            background,
            text,
            dark,
            false,
            high_contrast,
            rtl,
        );
    }
    // The grid's status line answers WM_CTLCOLORSTATIC from the window
    // chrome. Restyle it here too: an appearance change may not arrange,
    // and the next sweep deletes the brush it held.
    if let Some(status) = view.grid.as_ref().and_then(|grid| grid.status())
        && !chrome.is_null()
    {
        theme::set_colors(
            status,
            chrome,
            background,
            text,
            dark,
            false,
            high_contrast,
            rtl,
        );
    }
    let mut combo = COMBOBOXINFO {
        cbSize: std::mem::size_of::<COMBOBOXINFO>() as u32,
        ..COMBOBOXINFO::default()
    };
    // SAFETY: The combo box is live and the info struct is writable.
    let combo = (view.kind == Control::ComboBox
        && unsafe { GetComboBoxInfo(view.handle, &mut combo) } != 0)
        .then_some(combo);
    if let Some(combo) = &combo {
        for inner in [combo.hwndItem, combo.hwndList] {
            if !inner.is_null() {
                theme::set_colors(inner, brush, fill, text, dark, true, high_contrast, rtl);
            }
        }
    }
    if view.colors == Some(colors) {
        return;
    }
    let themed = view.colors.map(|(_, _, dark)| dark);
    view.colors = Some(colors);
    // Light is the native default, so a light first style changes no theme.
    if themed.unwrap_or(false) != dark {
        theme::control(view.handle, view.kind.theme(), dark);
        for &radio in view.choices.radios() {
            theme::control(radio, ControlTheme::Explorer, dark);
        }
        if let Some(chooser) = chooser {
            theme::control(chooser, ControlTheme::Explorer, dark);
        }
        if let Some(combo) = &combo {
            theme::control(combo.hwndList, ControlTheme::Explorer, dark);
        }
        if matches!(view.kind, Control::ListView | Control::DataGrid) {
            // SAFETY: The report view is live on this thread.
            theme::header(
                unsafe { SendMessageW(view.handle, LVM_GETHEADER, 0, 0) } as HWND,
                dark,
            );
        }
        if view.kind == Control::Toolbar {
            // SAFETY: The toolbar is live on this thread.
            let tip = unsafe { SendMessageW(view.handle, TB_GETTOOLTIPS, 0, 0) } as HWND;
            if !tip.is_null() {
                theme::control(tip, ControlTheme::Explorer, dark);
            }
        }
    }
    // SAFETY: The list or tree is live; colors are plain COLORREF values.
    unsafe {
        match view.kind {
            Control::ListView | Control::DataGrid => {
                native::send_repaint(view.handle, LVM_SETBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, LVM_SETTEXTBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, LVM_SETTEXTCOLOR, 0, text as isize);
            }
            Control::TreeView => {
                native::send_repaint(view.handle, TVM_SETBKCOLOR, 0, fill as isize);
                native::send_repaint(view.handle, TVM_SETTEXTCOLOR, 0, text as isize);
            }
            _ => {}
        }
        if view.kind == Control::Slider {
            // Trackbars keep the background brush they last asked for until
            // their enabled state is reapplied.
            native::send_repaint(
                view.handle,
                WM_ENABLE,
                usize::from(IsWindowEnabled(view.handle) != 0),
                0,
            );
        }
        native::invalidate(view.handle, true);
        for &radio in view.choices.radios() {
            native::invalidate(radio, true);
        }
    }
}
