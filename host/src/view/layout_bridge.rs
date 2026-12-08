//! Layout adapter (Nodes, Hdc), scrolling, arrange, and >32,767px coordinate parking.

use super::*;

impl Surface {
    pub(crate) fn dialog_size(&self, tree: &Tree) -> (i32, i32) {
        // SAFETY: The surface owns the live HWND and font on its UI thread.
        let dc = unsafe { GetDC(self.window) };
        let width = scale(self.dpi, 480);
        if dc.is_null() {
            return (width, scale(self.dpi, 320));
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        let nodes = self.nodes(tree);
        let mut measure = Hdc {
            dc,
            selected: self.font,
            views: &self.views,
        };
        let (_, height) =
            Layout::new(&nodes, &mut measure, self.dpi).measure_root(self.content, width);
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        (width, height.max(scale(self.dpi, 96)))
    }
    /// Refresh a data grid after navigation or a click: its status line,
    /// editor and automation. Only a status line that wraps to a new
    /// height changes the layout, so only then lay out the window again.
    pub(crate) fn refresh_grid(&mut self, tree: &Tree, key: Key) -> Result<()> {
        let Some((view, Some((width, height)))) = self
            .views
            .get(&key)
            .filter(|view| view.grid.is_some())
            .map(|view| (view, view.grid_placed))
        else {
            return self.arrange(tree);
        };
        let status = view.grid.as_ref().unwrap().status_text();
        // SAFETY: The window owns the device context until ReleaseDC below.
        let dc = unsafe { GetDC(self.window) };
        if dc.is_null() {
            return self.arrange(tree);
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        self.text_cache.begin(native::font_epoch());
        let mut measure = Cached {
            inner: Hdc {
                dc,
                selected: self.font,
                views: &self.views,
            },
            cache: &mut self.text_cache,
        };
        let wrapped = crate::layout::grid_status_height(
            &mut measure,
            TextId::new(key, crate::layout::Slot::Status),
            Font(self.font as usize),
            &status,
            width,
            self.dpi,
        );
        // SAFETY: Restore the DC's font and return it.
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        // The status text changed outside a sync, so the next sync must
        // not compare against the fingerprint it had before.
        self.prints.remove(&key);
        if wrapped != height {
            return self.relayout_node(tree, key);
        }
        let view = self.views.get_mut(&key).unwrap();
        let parent = view.parent;
        let grid = view.grid.as_mut().unwrap();
        let status = grid.arrange(view.handle, parent, self.font, height)?;
        if let (Some((_, text, dark)), false) = (view.colors, view.chrome.0.is_null()) {
            theme::set_colors(
                status,
                view.chrome.0,
                view.chrome.1,
                text,
                dark,
                false,
                self.palette.high_contrast(),
                self.palette.rtl(),
            );
        }
        Ok(())
    }

    pub(crate) fn scroll(&mut self, tree: &Tree, request: u16, wheel: Option<i16>) -> Result<()> {
        let scroll = self.scroll_info(SIF_ALL);
        let position = if let Some(wheel) = wheel {
            self.wheel_delta += i32::from(wheel);
            let lines = self.wheel_delta / 120;
            self.wheel_delta %= 120;
            self.scroll_position - lines * scale(self.dpi, 48)
        } else {
            let page = scroll.nPage as i32;
            let line = scale(self.dpi, 18);
            match i32::from(request) {
                SB_LINEUP => self.scroll_position - line,
                SB_LINEDOWN => self.scroll_position + line,
                SB_PAGEUP => self.scroll_position - page,
                SB_PAGEDOWN => self.scroll_position + page,
                SB_THUMBTRACK | SB_THUMBPOSITION => scroll.nTrackPos,
                SB_TOP => 0,
                SB_BOTTOM => scroll.nMax,
                _ => return Ok(()),
            }
        };
        let _ = tree;
        self.scroll_to(position)
    }

    /// Scroll the content to `position` without laying it out again. The
    /// layout and every control's place within it are unchanged, so one
    /// `ScrollWindowEx` shifts the pixels and moves every child window,
    /// and only the strip it uncovers repaints. The status bar is a child
    /// too, so it moves back.
    pub(super) fn scroll_to(&mut self, position: i32) -> Result<()> {
        let position = position.clamp(0, self.scroll_extent);
        let delta = self.scroll_position - position;
        if delta == 0 {
            return Ok(());
        }
        self.scroll_position = position;
        let info = SCROLLINFO {
            cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
            fMask: SIF_POS,
            nPos: position,
            ..SCROLLINFO::default()
        };
        native::set_scroll_info(self.window, SB_VERT, &info, true);
        self.scroll_children(delta)
    }

    /// Move every child window by `delta` with one `ScrollWindowEx`, as a
    /// change of the scroll position does, and put back what does not
    /// scroll with the content: far controls, the status bar, and the
    /// places remembered for combo boxes and grids.
    fn scroll_children(&mut self, delta: i32) -> Result<()> {
        let mut client = RECT::default();
        // SAFETY: The client rectangle and app HWND are live.
        unsafe { GetClientRect(self.window, &mut client) };
        let page = RECT {
            bottom: self.page_height.min(client.bottom),
            ..client
        };
        native::scroll_children(self.window, 0, delta, &page);
        let moved = settle_far(self.window, delta, self.page_height);
        for &key in &self.combo_views {
            if let Some(placed) = self
                .views
                .get_mut(&key)
                .and_then(|view| view.combo_position.as_mut())
            {
                placed.2 += delta;
            }
        }
        if !self.grid_views.is_empty() {
            let moved: HashSet<usize> = moved.into_iter().map(|hwnd| hwnd as usize).collect();
            for &key in &self.grid_views {
                if let Some(view) = self.views.get_mut(&key)
                    && let Some(grid) = &mut view.grid
                {
                    let parent = view.parent;
                    // A far grid's status line followed the grid's clamped
                    // place, so it follows the grid again once that moves.
                    if moved.contains(&(view.handle as usize))
                        && let Some((_, status_height)) = view.grid_placed
                    {
                        grid.arrange(view.handle, parent, self.font, status_height)?;
                    }
                    grid.position_editor(view.handle, parent);
                    grid.publish_automation(view.handle);
                }
            }
        }
        if let Some(status) = &mut self.status {
            status.arrange(
                client.right,
                client.bottom,
                self.dpi,
                self.preferences.text_scale,
            )?;
            // The round trip leaves the bar's lowest rows stale.
            native::invalidate(status.handle, true);
        }
        Ok(())
    }

    pub(super) fn scroll_info(&self, mask: u32) -> SCROLLINFO {
        scroll_info(self.window, mask)
    }

    pub(super) fn nodes<'a>(&'a self, tree: &'a Tree) -> Nodes<'a> {
        Nodes {
            tree,
            views: &self.views,
            font: self.font,
            dpi: self.dpi,
        }
    }

    /// Lay out after a single local control change (such as a civil draft note
    /// or a grid status line wrapping) without discarding the rest of `layout_memo`.
    pub(crate) fn relayout_node(&mut self, tree: &Tree, key: Key) -> Result<()> {
        if !self.layout_memo.is_empty() {
            self.invalidate_layout(tree, key);
        }
        self.place(tree)?;
        Ok(())
    }

    /// Lay the window out again from scratch, as a resize, a DPI or font
    /// change, or a change made outside a sync needs.
    pub(crate) fn arrange(&mut self, tree: &Tree) -> Result<()> {
        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            host.set_dpi(self.dpi);
            host.layout_to_client();
            let _ = host.present();
            if let Some(events) = host.sync_a11y() {
                self.pending_a11y.push(events);
            }
            drop(host);
            self.arrange_status()?;
            self.feed_bake();
            return Ok(());
        }
        self.layout_memo.clear();
        self.place(tree)?;
        self.feed_bake();
        Ok(())
    }

    /// Lay the window out, reusing the measurements and placements of
    /// nodes whose layout did not change, and arrange only the controls
    /// whose placement changed. Returns the keys it arranged.
    pub(super) fn place(&mut self, tree: &Tree) -> Result<Vec<Key>> {
        let _span = work::span(work::Span::Arrange);
        work::count(Op::Arrange);
        // Controls held during the place paint once it ends, unless a
        // sync around it holds them longer.
        let _hold = native::RedrawHold::begin();
        // SAFETY: The window owns the device context until ReleaseDC below.
        let dc = unsafe { GetDC(self.window) };
        if dc.is_null() {
            return Ok(Vec::new());
        }
        // SAFETY: Re-select the original font before returning the DC.
        let previous = unsafe { SelectObject(dc, self.font) };
        let epoch = native::font_epoch();
        if epoch != self.memo_epoch {
            self.layout_memo.clear();
            self.memo_epoch = epoch;
        }
        self.text_cache.begin(epoch);
        // A layout from scratch reads every text, so it can drop the rest.
        let fresh = self.layout_memo.is_empty();
        let arranged_at = self.scroll_position;
        let memo = std::mem::take(&mut self.layout_memo);
        let nodes = Nodes {
            tree,
            views: &self.views,
            font: self.font,
            dpi: self.dpi,
        };
        let mut measure = Cached {
            inner: Hdc {
                dc,
                selected: self.font,
                views: &self.views,
            },
            cache: &mut self.text_cache,
        };
        let mut layout = Layout::resume(&nodes, &mut measure, self.dpi, memo);
        let window = self.window;
        let (status, scroll_position) = (&mut self.status, &mut self.scroll_position);
        let (scroll_extent, page_height) = (&mut self.scroll_extent, &mut self.page_height);
        let (dpi, text_scale, content) = (self.dpi, self.preferences.text_scale, self.content);
        // The scrollbar shows only while content overflows. Showing or
        // hiding it changes the client width, so lay out again at the new
        // width; the layout keeps its measurements between widths.
        // Narrower content is never shorter, so this settles.
        // Returns the last width's changes, and whether an earlier width was
        // laid out too.
        let mut place = || -> Result<(Vec<Change>, bool)> {
            let mut changes = Vec::new();
            for attempt in 0..3 {
                if attempt > 0 {
                    changes.clear();
                }
                let mut client = RECT::default();
                // SAFETY: The client rectangle and app HWND are live.
                unsafe { GetClientRect(window, &mut client) };
                let reserved = match status {
                    Some(status) => status.arrange(client.right, client.bottom, dpi, text_scale)?,
                    None => 0,
                };
                let content_height = client.bottom - reserved;
                let height = layout
                    .place_changes_in(
                        content,
                        client.right.max(1),
                        Some(content_height.max(1)),
                        &mut changes,
                    )
                    .1;

                let height = height.max(1);
                *scroll_extent = (height - content_height).max(0);
                *page_height = content_height;
                *scroll_position = (*scroll_position).clamp(0, *scroll_extent);
                let scroll = SCROLLINFO {
                    cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
                    fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
                    nMin: 0,
                    nMax: height - 1,
                    nPage: content_height.max(0) as u32,
                    nPos: *scroll_position,
                    ..SCROLLINFO::default()
                };
                let current = scroll_info(window, SIF_RANGE | SIF_PAGE | SIF_POS);
                let mut after = client;
                if (current.nMin, current.nMax, current.nPage, current.nPos)
                    != (scroll.nMin, scroll.nMax, scroll.nPage, scroll.nPos)
                {
                    native::set_scroll_info(window, SB_VERT, &scroll, true);
                    // SAFETY: The window owns its standard scrollbar.
                    unsafe { GetClientRect(window, &mut after) };
                }
                if after.right == client.right && after.bottom == client.bottom {
                    return Ok((changes, attempt > 0));
                }
            }
            Ok((changes, true))
        };
        let placed = place();
        let memo = layout.into_memo();
        // A scrollbar that came or went laid the window out at two widths,
        // so every placement is a change. A scroll position the content no
        // longer reaches moves the controls on screen. One scroll of the
        // children moves them all, after which only the changed placements
        // move one by one; without it, each control whose content place did
        // not change moves instead. Take whichever moves fewer.
        let placed = placed.map(|(changes, resized)| {
            let scrolled = self.scroll_position != arranged_at;
            if !resized && (!scrolled || changes.len() * 2 <= self.views.len()) {
                return (changes, fresh);
            }
            let mut after = None;
            let all = memo
                .placements(&nodes, content)
                .into_iter()
                .map(|placement| Change {
                    placement,
                    after: after.replace(placement.key),
                })
                .collect();
            (all, true)
        });
        #[cfg(test)]
        {
            self.placements = memo.placements(&nodes, content);
        }
        self.layout_memo = memo;
        // SAFETY: Restore the DC's font and return it.
        unsafe {
            SelectObject(dc, previous);
            ReleaseDC(self.window, dc);
        }
        if fresh {
            self.text_cache.sweep();
        }
        // `everything` when the changes list every placement.
        let (changes, everything) = placed?;
        if !everything && self.scroll_position != arranged_at {
            self.scroll_children(arranged_at - self.scroll_position)?;
        }
        let gone = self.layout_memo.take_gone();
        let mut arranged = Vec::with_capacity(changes.len());
        let mut arranged_lists = Vec::new();
        let mut arranged_expanders = Vec::new();
        let mut hidden = Vec::new();
        let mut batch = WindowPosBatch::with_capacity(changes.len());
        for Change {
            placement: item,
            after,
        } in changes
        {
            let parent = self.parent_hwnd(tree, item.key);
            batch.set_parent(parent);
            // Each control goes right after the last window of the control
            // before it in tab order among siblings of the same parent.
            let mut after = match after
                .and_then(|key| self.views.get(&key))
                .filter(|view| view.parent == parent)
            {
                Some(view) if !view.tail.is_null() => view.tail,
                Some(view) => view.handle,
                None if parent == self.window => self
                    .status
                    .as_ref()
                    .map_or(HWND_TOP, |status| status.handle),
                None => HWND_TOP,
            };
            let (scroll_x, scroll_y) = if parent == self.window {
                (0, self.scroll_position)
            } else {
                scroll_view::offset_of(parent)
            };
            arranged.push(item.key);
            let pixels = self.picture_pixels(tree, item.key);
            let node = tree.node(item.key);
            let view = self.views.get_mut(&item.key).unwrap();
            view.reparent(parent);
            let x = item.x - scroll_x;
            let y = item.y - scroll_y;
            let visible = view.kind != Control::ProgressBar || view.progress.visible();
            let mut label_height = 0;
            if item.label_height > 0 {
                label_height = item.label_height;
                if view.label_text != *view.label_title() {
                    let title = view.label_title().into_owned();
                    set_text(view.label, &title);
                    view.label_text = title;
                }
                batch.position_visible(
                    view.label,
                    after,
                    [x, y, item.width, label_height],
                    visible || view.progress.steady(),
                );
                after = view.label;
            }
            if !view.label.is_null() && label_height == 0 {
                hidden.push(view.label);
            }
            let control_y = y + label_height;
            let chooser = view.civil_edit.as_ref().and_then(|editor| editor.chooser);
            let control_height = item.height
                - label_height
                - item.chooser_height
                - if view.grid.is_some() || view.civil_edit.is_some() {
                    item.detail_height
                } else {
                    0
                };
            let edit_width = if chooser.is_some() && item.chooser_height == 0 {
                item.width - item.chooser_width - scale(self.dpi, 6)
            } else {
                item.width
            };
            if let Some(picture) = &mut view.picture {
                let contain = node.attr("fit") == Some("contain");
                picture.update(pixels, contain, (item.width, control_height))?;
                view.picture_size = Some((item.width, control_height));
                self.shown_images.insert(item.key);
            }
            if let Some(shader) = &mut view.shader {
                shader.set_size(item.width, control_height);
            }
            if view.kind == Control::ComboBox {
                let dropdown_height = control_height + scale(self.dpi, 200);
                let placement = (after, x, control_y, item.width, dropdown_height);
                // Repositioning an already laid-out combo can close its
                // dropdown, so only restore its place in the order when
                // another control moved around it.
                if view.combo_position == Some(placement) {
                    batch.order_after(view.handle, after);
                } else {
                    // `ComboBox` calls `UpdateWindow` synchronously inside
                    // `WM_SIZE` when shown or resized; defer until `WM_PAINT`.
                    native::defer_paint_in_hold(view.handle);
                    batch.position(
                        view.handle,
                        after,
                        x,
                        control_y,
                        item.width,
                        dropdown_height,
                    );
                    view.combo_position = Some(placement);
                }
            } else if let Some(bar) = &mut view.info_bar {
                let dip = |value| scale(self.dpi, value);
                let rtl = self.palette.rtl();
                let pad_x = dip(12);
                let gap = dip(8);
                let dismiss_sz = dip(28);
                let action_h = dip(28).min((control_height - dip(12)).max(dip(20)));
                bar.set_trailing_reserve(item.detail_height);
                let mut trail_edge = if rtl {
                    item.x + pad_x
                } else {
                    item.x + item.width - pad_x
                };
                if let Some(dismiss_btn) = bar.dismiss {
                    let dx = if rtl {
                        trail_edge
                    } else {
                        trail_edge - dismiss_sz
                    };
                    let dy = control_y + (control_height - dismiss_sz) / 2;
                    batch.position_visible(
                        dismiss_btn,
                        after,
                        [dx, dy, dismiss_sz, dismiss_sz],
                        visible,
                    );
                    after = dismiss_btn;
                    if rtl {
                        trail_edge += dismiss_sz + gap;
                    } else {
                        trail_edge -= dismiss_sz + gap;
                    }
                }
                if let Some(action_btn) = bar.action {
                    let aw = item.chooser_width.max(dip(64));
                    let ax = if rtl { trail_edge } else { trail_edge - aw };
                    let ay = control_y + (control_height - action_h) / 2;
                    batch.position_visible(action_btn, after, [ax, ay, aw, action_h], visible);
                    after = action_btn;
                }
                batch.position_visible(
                    view.handle,
                    after,
                    [item.x, control_y, item.width, control_height],
                    visible,
                );
            } else if let Some(search) = &view.search_box {
                let dip = |value| scale(self.dpi, value);
                let rtl = self.palette.rtl();
                let lead_inset = dip(28);
                let clear_sz = dip(22).min((control_height - dip(6)).max(dip(16)));
                let clear_pad = dip(4);
                let trail_inset = clear_sz + clear_pad * 2;
                let edit_h = (control_height - dip(10)).max(dip(16)).min(control_height);
                let edit_y = control_y + (control_height - edit_h) / 2;
                let edit_w = (item.width - lead_inset - trail_inset).max(1);
                let edit_x = if rtl {
                    item.x + trail_inset
                } else {
                    item.x + lead_inset
                };
                let clear_x = if rtl {
                    item.x + clear_pad
                } else {
                    item.x + item.width - clear_pad - clear_sz
                };
                let clear_y = control_y + (control_height - clear_sz) / 2;
                batch.position_visible(
                    view.handle,
                    after,
                    [edit_x, edit_y, edit_w, edit_h],
                    visible,
                );
                after = view.handle;
                batch.position_visible(
                    search.clear,
                    after,
                    [clear_x, clear_y, clear_sz, clear_sz],
                    visible && search.clear_visible(),
                );
                after = search.clear;
                batch.position_visible(
                    search.frame,
                    after,
                    [item.x, control_y, item.width, control_height],
                    visible,
                );
            } else {
                // A grid's in-place editor paints over the grid, so it sits
                // just above it in the sibling order and in the chain.
                if let Some(editor) = view.grid.as_ref().and_then(|grid| grid.editor()) {
                    batch.order_after(editor, after);
                    after = editor;
                }
                // A list view resized while painting scrolls and repaints
                // its rows inside the move, and one shown by the move fits
                // its scroll bars and paints its frame inside it; held, it
                // paints once after. Its columns are fitted to the client
                // width it will have, not the one it shows while held.
                if visible && (view.list_view.is_some() || view.grid.is_some()) {
                    if !native::shown(view.handle) {
                        native::hold_redraw_to_show(view.handle);
                    } else if size_in_parent(view.handle) != (edit_width, control_height) {
                        native::hold_redraw(view.handle);
                    }
                }
                batch.position_visible(
                    view.handle,
                    after,
                    [x, control_y, edit_width, control_height],
                    visible,
                );
                if view.expander.is_some() {
                    arranged_expanders.push((
                        item.key,
                        item.x,
                        control_y + control_height,
                        item.width,
                        item.detail_height,
                    ));
                }
            }
            if let Some(sv) = &view.scroll_view {
                batch.flush();
                let axis = ScrollAxis::parse(node.attr("axis"));
                sv.configure(
                    item.width,
                    control_height,
                    item.content_width,
                    item.content_height,
                    axis,
                    self.dpi,
                );
            }
            if let Some(sp) = &view.split_pane {
                let vertical = node.attr("orientation") == Some("vertical");
                let extent = if vertical {
                    item.content_height
                } else {
                    item.content_width
                };
                sp.set_extent(extent, self.dpi);
            }
            if view.kind == Control::RadioGroup {
                view.choices
                    .arrange(item.width, item.detail_height, scale(self.dpi, 12));
            }
            if let Some(editor) = &view.civil_edit {
                if let Some(annotation) = &mut view.native_name {
                    annotation.help(editor.help());
                }
                let mut after = view.handle;
                if let Some(button) = chooser {
                    let gap = scale(self.dpi, 6);
                    let (bx, by, width) = if item.chooser_height == 0 {
                        (x + edit_width + gap, control_y, item.chooser_width)
                    } else {
                        (x, control_y + control_height + gap, item.chooser_width)
                    };
                    batch.position(button, after, bx, by, width, control_height);
                    after = button;
                }
                batch.position(
                    editor.note,
                    after,
                    x,
                    control_y + control_height + item.chooser_height,
                    item.width,
                    item.detail_height,
                );
            }
            if view.list_view.is_some() {
                arranged_lists.push(item.key);
            }
            view.tail = if let Some(grid) = &mut view.grid {
                // `grid.arrange` queries the grid's committed window rect to
                // position its status bar directly below it.
                batch.flush();
                {
                    let _span = work::span(work::Span::ColumnWidth);
                    grid.report_mut().layout_columns(view.handle, self.dpi)?;
                }
                view.grid_placed = Some((item.width, item.detail_height));
                let status = grid.arrange(view.handle, parent, self.font, item.detail_height)?;
                if let (Some((_, text, dark)), false) = (view.colors, view.chrome.0.is_null()) {
                    theme::set_colors(
                        status,
                        view.chrome.0,
                        view.chrome.1,
                        text,
                        dark,
                        false,
                        self.palette.high_contrast(),
                        self.palette.rtl(),
                    );
                }
                status
            } else if let Some(editor) = &view.civil_edit {
                editor.note
            } else if let Some(search) = &view.search_box {
                search.frame
            } else {
                view.handle
            };
        }
        batch.flush();
        for (key, x, body_y, width, body_h) in arranged_expanders {
            let Some(view) = self.views.get(&key) else {
                continue;
            };
            let Some(expander) = &view.expander else {
                continue;
            };
            if body_h <= 0 {
                expander.hidden_parts(&mut hidden);
                continue;
            }
            let child = tree
                .node(key)
                .children
                .iter()
                .copied()
                .find(|&c| matches!(tree.node(c).kind, Kind::Element(_)));
            let last_key = child.and_then(|c| self.layout_memo.last_placement(c));
            let after_hwnd = last_key
                .and_then(|k| self.views.get(&k))
                .map(|v| if !v.tail.is_null() { v.tail } else { v.handle })
                .unwrap_or(view.handle);
            batch.set_parent(view.parent);
            batch.position(expander.body_bg, after_hwnd, x, body_y, width, body_h);
        }
        batch.flush();
        for key in arranged_lists {
            if let Some(view) = self.views.get_mut(&key)
                && let Some(report) = &mut view.list_view
            {
                let _span = work::span(work::Span::ColumnWidth);
                report.layout_columns(view.handle, self.dpi)?;
            }
        }
        // A control layout does not place, such as a panel's second child,
        // shows nothing: hide it rather than leave it where it last was.
        if everything {
            let placed: HashSet<Key> = arranged.iter().copied().collect();
            for (key, view) in &self.views {
                if !placed.contains(key) {
                    view.hidden_parts(&mut hidden);
                }
            }
        } else {
            for key in gone {
                self.hidden_subtree(tree, key, &mut hidden);
            }
        }
        native::hide(&hidden);
        if !arranged.is_empty() {
            let moved: Vec<HWND> = arranged
                .iter()
                .filter_map(|key| self.views.get(key))
                .map(|view| view.handle)
                .collect();
            theme::ground::moved(self.window, &moved);
            self.cards.placed(&arranged);
        }
        Ok(arranged)
    }

    /// Collect the windows of `key` and everything below it to hide.
    fn hidden_subtree(&self, tree: &Tree, key: Key, hidden: &mut Vec<HWND>) {
        if !tree.contains(key) {
            return;
        }
        if let Some(view) = self.views.get(&key) {
            view.hidden_parts(hidden);
        }
        for &child in &tree.node(key).children {
            self.hidden_subtree(tree, child, hidden);
        }
    }
}

pub(super) fn tab_panel(tree: &Tree, node: &Node) -> Option<Key> {
    node.children.iter().copied().find(
        |&child| matches!(&tree.node(child).kind, Kind::Element(tag) if tag == "ui-tab-panel"),
    )
}

pub(super) fn number(node: &Node, key: &str, fallback: i32) -> i32 {
    node.attr(key)
        .and_then(|text| text.parse().ok())
        .unwrap_or(fallback)
        .clamp(0, 4096)
}

/// The wire tree and its mounted views, described for `crate::layout`.
pub(super) struct Nodes<'a> {
    tree: &'a Tree,
    views: &'a BTreeMap<Key, View>,
    font: HFONT,
    dpi: u32,
}

impl Source for Nodes<'_> {
    fn item(&self, key: Key) -> Item<'_> {
        let node = self.tree.node(key);
        let Kind::Element(tag) = &node.kind else {
            return Item::Skip;
        };
        if tag == "ui-dialog" || tag == "ui-menu-item" || tag == "ui-menu-separator" {
            return Item::Skip;
        }
        if tag == "ui-spacer" {
            return Item::Spacer;
        }
        if tag == "ui-flex" {
            return Item::Flex {
                weight: number(node, "weight", 1).max(1) as u32,
                child: node.children.first().copied(),
            };
        }
        if tag == "ui-wrap" {
            return Item::Wrap {
                padding: Edges::parse(node.attr("padding"), 0),
                spacing_x: number(node, "spacing-x", 8),
                spacing_y: number(node, "spacing-y", 8),
                children: node.children.as_slice(),
            };
        }
        if tag == "ui-grid" {
            return Item::Grid {
                columns: GridColumns::parse(node.attr("columns")),
                column_gap: number(node, "column-gap", 12),
                row_gap: number(node, "row-gap", 12),
                padding: Edges::parse(node.attr("padding"), 0),
                children: node.children.as_slice(),
            };
        }
        let surface = Font(self.font as usize);
        let Some(view) = self.views.get(&key) else {
            let default_spacing = if matches!(tag.as_str(), "ui-tab-panel" | "ui-context-menu") {
                0
            } else {
                8
            };
            return Item::Stack {
                row: tag == "ui-hstack",
                padding: Edges::parse(node.attr("padding"), 0),
                spacing: number(node, "spacing", default_spacing),
                stack_below: number(node, "stack-below", 0),
                align: Align::parse(node.attr("align")),
                justify: Justify::parse(node.attr("justify")),
                children: node.children.as_slice(),
            };
        };
        let label = || {
            if view.props.hide_label {
                return None;
            }
            let title = view.label_title();
            (!view.label.is_null() && !title.is_empty()).then_some(title)
        };
        match view.kind {
            Control::Panel => {
                let fallback_width = if node.attr("fill").is_some_and(enabled_flag) {
                    SizeSpec::Fill
                } else {
                    SizeSpec::Natural
                };
                return Item::Panel {
                    padding: Edges::parse(node.attr("padding"), 12),
                    width: SizeSpec::parse(node.attr("width"), fallback_width),
                    min_width: number(node, "min-width", 0),
                    max_width: number(node, "max-width", 0),
                    height: SizeSpec::parse(node.attr("height"), SizeSpec::Natural),
                    min_height: number(node, "min-height", 0),
                    child: node.children.first().copied(),
                };
            }
            Control::ScrollView => {
                return Item::ScrollView {
                    axis: ScrollAxis::parse(node.attr("axis")),
                    width: SizeSpec::parse(node.attr("width"), SizeSpec::Fill),
                    height: SizeSpec::parse(node.attr("height"), SizeSpec::Fill),
                    padding: Edges::parse(node.attr("padding"), 0),
                    child: node.children.first().copied(),
                };
            }
            Control::SplitPane => {
                let primary_dip = view.split_pane.as_ref().map_or_else(
                    || number(node, "initial-primary", 260),
                    SplitPane::primary_dip,
                );
                return Item::SplitPane {
                    vertical: node.attr("orientation") == Some("vertical"),
                    primary_dip,
                    min_primary: number(node, "min-primary", 140),
                    min_secondary: number(node, "min-secondary", 180),
                    height: SizeSpec::parse(node.attr("height"), SizeSpec::Fill),
                    primary: node.children.first().copied(),
                    secondary: node.children.get(1).copied(),
                };
            }
            Control::FileDropTarget => {
                return Item::DropTarget {
                    font: surface,
                    borderless: node.attr("drop-style") == Some("borderless"),
                    show_label: !view.props.hide_label && !view.props.label.is_empty(),
                    children: node.children.as_slice(),
                };
            }
            Control::Tabs => {
                if let Some(panel) = tab_panel(self.tree, node) {
                    return Item::Tabs {
                        font: surface,
                        label: label(),
                        panel,
                    };
                }
            }
            Control::Expander => {
                let expanded = view
                    .expander
                    .as_ref()
                    .is_some_and(|expander| expander.expanded);
                let has_subtitle = view
                    .expander
                    .as_ref()
                    .is_some_and(|expander| !expander.subtitle.is_empty());
                let child = node
                    .children
                    .iter()
                    .copied()
                    .find(|&c| matches!(self.tree.node(c).kind, Kind::Element(_)));
                return Item::Expander {
                    font: surface,
                    has_subtitle,
                    expanded,
                    child,
                };
            }
            _ => {}
        }
        let natural = match view.kind {
            Control::Text => Natural::Text {
                ellipsize: view.props.ellipsize,
            },
            Control::Divider => Natural::Divider {
                vertical: node.attr("orientation") == Some("vertical"),
            },
            Control::Button | Control::FileButton | Control::FolderButton => Natural::Button {
                icon: view.button_icon.width(self.dpi),
            },
            Control::MenuButton => Natural::MenuButton,
            Control::Badge => Natural::Badge,
            Control::Link => Natural::Link,
            Control::InfoBar => Natural::InfoBar,
            Control::Checkbox | Control::AggregateCheckbox => Natural::Checkbox,
            Control::ToggleSwitch => Natural::Toggle,
            Control::Edit
            | Control::SearchBox
            | Control::DatePicker
            | Control::TimePicker
            | Control::ComboBox => Natural::Field,
            Control::Slider => Natural::Slider,
            Control::RangeSlider => Natural::RangeSlider {
                has_bins: view
                    .range_slider
                    .as_ref()
                    .is_some_and(RangeSlider::has_bins),
            },
            Control::ProgressBar => Natural::Progress {
                steady: view.progress.steady(),
                height: number(node, "height", 16),
            },
            Control::ListBox => Natural::ListBox {
                rows: number(node, "visible-rows", 6),
                height: HeightSpec::parse(node.attr("height")),
            },
            Control::RadioGroup => Natural::Radio {
                choices: view.choices.count() as i32,
            },
            Control::TextArea => Natural::TextArea {
                rows: number(node, "rows", 5),
                height: HeightSpec::parse(node.attr("height")),
            },
            Control::Toolbar => Natural::Toolbar,
            Control::ListView | Control::DataGrid => Natural::Report {
                rows: number(node, "visible-rows", 8),
                height: HeightSpec::parse(node.attr("height")),
            },
            Control::TreeView => Natural::Tree {
                rows: number(node, "visible-rows", 8),
                height: HeightSpec::parse(node.attr("height")),
            },
            Control::Icon => {
                let size = number(node, "size", 16).clamp(8, 256);
                Natural::Fixed {
                    width: Some(size),
                    height: size,
                }
            }
            Control::Image => Natural::Fixed {
                width: Some(number(node, "width", 128)),
                height: number(node, "height", 96),
            },
            Control::ShaderView => Natural::Fixed {
                width: if node.attr("width") == Some("fill") {
                    None
                } else {
                    Some(number(node, "width", 128))
                },
                height: number(node, "height", 96),
            },
            Control::Scene => {
                let (w, h) = view
                    .scene
                    .as_ref()
                    .and_then(|s| s.inner().try_borrow_mut().ok())
                    .map_or((128.0, 36.0), |mut host| {
                        host.measure_preferred_dip(480.0, 480.0)
                    });
                Natural::Fixed {
                    width: if node.attr("layout-w").is_some_and(|v| v == "100%") {
                        None
                    } else {
                        Some(w.ceil().max(1.0) as i32)
                    },
                    height: h.ceil().max(1.0) as i32,
                }
            }
            Control::Tabs
            | Control::Panel
            | Control::ScrollView
            | Control::SplitPane
            | Control::FileDropTarget
            | Control::Expander => Natural::Container,
        };
        let detail = match (view.kind, &view.grid) {
            (Control::RadioGroup, _) => Detail::Radio,
            (Control::DataGrid, Some(grid)) => Detail::Grid(grid.status_text()),
            (Control::InfoBar, _) => Detail::InfoBar {
                message: node.attr("message").unwrap_or("").to_owned(),
                has_action: node.attr("has-action").is_some_and(enabled_flag),
                action_label: node.attr("action-label").unwrap_or("").to_owned(),
                dismissible: node.attr("dismissible").is_some_and(enabled_flag),
            },
            _ => Detail::None,
        };
        Item::Leaf(Leaf {
            // A text or badge paints and measures in its own resolved font.
            font: if matches!(view.kind, Control::Text | Control::Badge) {
                Font(view.label_font as usize)
            } else {
                surface
            },
            natural,
            caption: &view.props.caption,
            label: label(),
            detail,
            civil: view.civil_edit.as_ref().map(|editor| Civil {
                help: editor.help(),
                chooser: editor.chooser.is_some(),
            }),
        })
    }

    fn flex(&self, key: Key) -> bool {
        let node = self.tree.node(key);
        if matches!(&node.kind, Kind::Element(tag) if tag == "ui-context-menu") {
            return node
                .children
                .iter()
                .copied()
                .find(|&c| {
                    matches!(
                        &self.tree.node(c).kind,
                        Kind::Element(tag) if tag != "ui-menu-item" && tag != "ui-menu-separator"
                    )
                })
                .is_some_and(|c| self.flex(c));
        }
        matches!(&node.kind, Kind::Element(tag) if tag == "ui-spacer")
            || node.attr("fill").is_some_and(enabled_flag)
            || self
                .views
                .get(&key)
                .is_some_and(|view| view.kind.is_edit() || view.kind.civil().is_some())
    }
}

/// Text metrics from a DC, and control metrics from the mounted controls.
pub(super) struct Hdc<'a> {
    pub(super) dc: HDC,
    /// The font now selected into `dc`.
    pub(super) selected: HFONT,
    pub(super) views: &'a BTreeMap<Key, View>,
}

impl Hdc<'_> {
    fn select(&mut self, font: Font) {
        let font = font.0 as HFONT;
        if font != self.selected {
            // SAFETY: The DC is live for the layout, and arrange restores
            // its original font before releasing it.
            unsafe { SelectObject(self.dc, font) };
            self.selected = font;
        }
    }
}

impl Measure for Hdc<'_> {
    fn text_width(&mut self, id: TextId, font: Font, text: &str) -> i32 {
        self.select(font);
        if id.slot == crate::layout::Slot::Caption
            && self
                .views
                .get(&id.key)
                .is_some_and(|view| view.props.tabular)
        {
            crate::style::native::tabular_text_width(self.dc, text)
        } else {
            text_width(self.dc, text)
        }
    }

    fn wrap_height(&mut self, _: TextId, font: Font, text: &str, width: i32) -> i32 {
        self.select(font);
        wrap_height(self.dc, text, width)
    }

    fn line_height(&mut self, font: Font) -> i32 {
        self.select(font);
        line_height(self.dc)
    }

    fn tab_page(&mut self, key: Key, width: i32, height: i32) -> (i32, i32, i32) {
        let mut page = RECT {
            right: width,
            bottom: height,
            ..RECT::default()
        };
        // SAFETY: The tab is live and the native message fills this rectangle.
        unsafe {
            SendMessageW(
                self.views[&key].handle,
                TCM_ADJUSTRECT,
                0,
                &mut page as *mut _ as LPARAM,
            );
        }
        (page.left, page.top, page.right)
    }

    fn list_row_height(&mut self, key: Key) -> Option<i32> {
        // SAFETY: The HWND is a live fixed-height native list box.
        let height = unsafe { SendMessageW(self.views[&key].handle, LB_GETITEMHEIGHT, 0, 0) };
        i32::try_from(height).ok().filter(|&height| height > 0)
    }

    fn tree_row_height(&mut self, key: Key) -> i32 {
        // SAFETY: This measures a live native tree using the current UI font.
        unsafe { SendMessageW(self.views[&key].handle, TVM_GETITEMHEIGHT, 0, 0) as i32 }
    }

    fn toolbar_height(&mut self, key: Key, width: i32, dpi: u32) -> i32 {
        let view = &self.views[&key];
        view.toolbar
            .as_ref()
            .unwrap()
            .height(view.handle, width, dpi)
    }

    fn report_height(&mut self, key: Key, rows: i32, dpi: u32) -> i32 {
        let view = &self.views[&key];
        view.list_view
            .as_ref()
            .or_else(|| view.grid.as_ref().map(|grid| grid.report()))
            .unwrap()
            .height(view.handle, rows, dpi)
    }

    fn scrollbar_width(&mut self, dpi: u32) -> i32 {
        // SAFETY: Plain Win32 DPI system metric query.
        let w = unsafe {
            windows_sys::Win32::UI::HiDpi::GetSystemMetricsForDpi(SM_CXVSCROLL, dpi.max(96))
        };
        if w > 0 { w } else { scale(dpi, 17).max(1) }
    }

    fn scrollbar_height(&mut self, dpi: u32) -> i32 {
        // SAFETY: Plain Win32 DPI system metric query.
        let h = unsafe {
            windows_sys::Win32::UI::HiDpi::GetSystemMetricsForDpi(SM_CYHSCROLL, dpi.max(96))
        };
        if h > 0 { h } else { scale(dpi, 17).max(1) }
    }
}

fn scroll_info(window: HWND, mask: u32) -> SCROLLINFO {
    let mut scroll = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: mask,
        ..SCROLLINFO::default()
    };
    // SAFETY: scroll is writable and its size accurately describes it.
    unsafe { GetScrollInfo(window, SB_VERT, &mut scroll) };
    scroll
}

struct WindowPosBatch {
    parent: HWND,
    moves: Vec<native::WindowPosMove>,
    far_updates: Vec<(HWND, i32, i32)>,
    reordered: HashSet<usize>,
}

impl WindowPosBatch {
    fn with_capacity(capacity: usize) -> Self {
        Self {
            parent: null_mut(),
            moves: Vec::with_capacity(capacity),
            far_updates: Vec::with_capacity(capacity),
            reordered: HashSet::new(),
        }
    }

    fn set_parent(&mut self, parent: HWND) {
        if self.parent != parent {
            self.flush();
            self.parent = parent;
        }
    }

    fn position(&mut self, hwnd: HWND, after: HWND, x: i32, y: i32, width: i32, height: i32) {
        self.position_visible(hwnd, after, [x, y, width, height], true);
    }

    fn position_visible(&mut self, hwnd: HWND, after: HWND, rect: [i32; 4], visible: bool) {
        let [x, y, width, height] = rect;
        let visibility = if visible {
            SWP_SHOWWINDOW
        } else {
            SWP_HIDEWINDOW
        };
        if !visible {
            native::release_redraw(hwnd);
        }
        let after_moved = !after.is_null() && self.reordered.contains(&(after as usize));
        let z_ok = !after_moved && ordered(hwnd, after);
        if z_ok && native::shown(hwnd) == visible {
            // SAFETY: The target and its preceding sibling, if any, are live HWNDs.
            let bounds = unsafe { client_rect_in_parent(hwnd) };
            let top = match far(hwnd) {
                Some(far) if (far.x, far.y) == (x, y) => far.top,
                _ => y,
            };
            if (
                bounds.left,
                bounds.top,
                bounds.right - bounds.left,
                bounds.bottom - bounds.top,
            ) == (x, top, width, height)
            {
                return;
            }
        }
        // Moves leave erasing and painting to WM_PAINT: without
        // SWP_DEFERERASE each one sends WM_SYNCPAINT, which erases the
        // uncovered parent and paints frames inside the sync.
        let mut flags = SWP_NOACTIVATE | SWP_DEFERERASE | visibility;
        if z_ok {
            flags |= SWP_NOZORDER;
        } else {
            self.reordered.insert(hwnd as usize);
        }
        self.moves.push(native::WindowPosMove {
            hwnd,
            after,
            x,
            y,
            width,
            height,
            flags,
        });
        self.far_updates.push((hwnd, x, y));
    }

    fn order_after(&mut self, hwnd: HWND, after: HWND) {
        let after_moved = !after.is_null() && self.reordered.contains(&(after as usize));
        if after_moved || !ordered(hwnd, after) {
            self.reordered.insert(hwnd as usize);
            self.moves.push(native::WindowPosMove {
                hwnd,
                after,
                x: 0,
                y: 0,
                width: 0,
                height: 0,
                flags: SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_DEFERERASE,
            });
        }
    }

    fn flush(&mut self) {
        if self.moves.is_empty() {
            return;
        }
        native::apply_window_pos_batch(&self.moves);
        for &(hwnd, x, y) in &self.far_updates {
            track_far(hwnd, x, y);
        }
        self.moves.clear();
        self.far_updates.clear();
        self.reordered.clear();
    }
}

pub(crate) fn position(hwnd: HWND, after: HWND, x: i32, y: i32, width: i32, height: i32) {
    position_visible(hwnd, after, x, y, width, height, true);
}

pub(super) fn position_visible(
    hwnd: HWND,
    after: HWND,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    visible: bool,
) {
    let visibility = if visible {
        SWP_SHOWWINDOW
    } else {
        SWP_HIDEWINDOW
    };
    if !visible {
        native::release_redraw(hwnd);
    }
    if ordered(hwnd, after) && native::shown(hwnd) == visible {
        // SAFETY: The target and its preceding sibling, if any, are live HWNDs.
        // A control that keeps its place, order and visibility is left
        // alone so nothing repaints. A far control is where its last move
        // left it while it still wants the same place.
        let bounds = unsafe { client_rect_in_parent(hwnd) };
        let top = match far(hwnd) {
            Some(far) if (far.x, far.y) == (x, y) => far.top,
            _ => y,
        };
        if (
            bounds.left,
            bounds.top,
            bounds.right - bounds.left,
            bounds.bottom - bounds.top,
        ) == (x, top, width, height)
        {
            return;
        }
    }
    native::set_window_pos(
        hwnd,
        after,
        x,
        y,
        width,
        height,
        SWP_NOACTIVATE | SWP_DEFERERASE | visibility,
    );
    track_far(hwnd, x, y);
}

/// The tops `SetWindowPos` can give a child. It clamps any other top into
/// this range, so in content taller than about 32,000 pixels every control
/// beyond it would sit at the clamp, and the next scroll would carry them
/// all to the same wrong place. `ScrollWindowEx` moves children by any
/// amount, so a scrolled control can be beyond it.
const NATIVE_TOPS: std::ops::RangeInclusive<i32> = -32_768..=32_767;

/// How near the visible page a far control may drift, as scrolling carries
/// it, before it is parked again at the clamp.
const FAR_MARGIN: i32 = 16_384;

/// A child window whose layout wants a top outside `NATIVE_TOPS`.
#[derive(Clone, Copy, Debug)]
struct Far {
    parent: usize,
    /// Its wanted left and top, in the parent's client area.
    x: i32,
    y: i32,
    /// Where its top really is.
    top: i32,
}

thread_local! {
    /// Far windows, by handle. Every far window is off the page: a scroll
    /// that brings one's wanted top within reach moves it there.
    static FAR: RefCell<HashMap<usize, Far>> = RefCell::new(HashMap::new());
}

fn far(hwnd: HWND) -> Option<Far> {
    FAR.with(|far| far.borrow().get(&(hwnd as usize)).copied())
}

pub(crate) fn forget_far(hwnd: HWND) {
    FAR.with(|far| far.borrow_mut().remove(&(hwnd as usize)));
}

/// Where a far window's layout wants its left and top in its parent's
/// client area, which the window itself cannot report.
pub(crate) fn far_origin(hwnd: HWND) -> Option<(i32, i32)> {
    far(hwnd).map(|far| (far.x, far.y))
}

/// Record whether `hwnd`, just moved to `(x, y)`, is far.
fn track_far(hwnd: HWND, x: i32, y: i32) {
    if NATIVE_TOPS.contains(&y) {
        forget_far(hwnd);
        return;
    }
    // SAFETY: The window was just positioned and is live.
    let (parent, top) = unsafe { (GetParent(hwnd), client_rect_in_parent(hwnd).top) };
    FAR.with(|far| {
        far.borrow_mut().insert(
            hwnd as usize,
            Far {
                parent: parent as usize,
                x,
                y,
                top,
            },
        )
    });
}

/// A child window's rectangle in its parent's client area.
///
/// # Safety
/// `hwnd` must be a live window on this thread.
unsafe fn client_rect_in_parent(hwnd: HWND) -> RECT {
    let mut bounds = RECT::default();
    // SAFETY: The caller guarantees the window; a RECT is two POINTs.
    unsafe {
        GetWindowRect(hwnd, &mut bounds);
        MapWindowPoints(
            null_mut(),
            GetParent(hwnd),
            (&mut bounds as *mut RECT).cast(),
            2,
        );
    }
    bounds
}

/// The width and height of a live child window.
fn size_in_parent(hwnd: HWND) -> (i32, i32) {
    let mut bounds = RECT::default();
    // SAFETY: A live window on this thread.
    unsafe { GetWindowRect(hwnd, &mut bounds) };
    (bounds.right - bounds.left, bounds.bottom - bounds.top)
}

/// Follow a scroll of `window`'s children by `delta`: every far child moved
/// with it. Move each one whose wanted top is now within reach there, and
/// park again each one the scroll carried near the page. Returns the
/// windows moved.
pub(super) fn settle_far(window: HWND, delta: i32, page: i32) -> Vec<HWND> {
    let near = -FAR_MARGIN..=page.saturating_add(FAR_MARGIN);
    let due: Vec<(usize, Far)> = FAR.with(|far| {
        let mut far = far.borrow_mut();
        far.iter_mut()
            .filter(|(_, far)| far.parent == window as usize)
            .filter_map(|(&hwnd, far)| {
                far.y = far.y.saturating_add(delta);
                far.top = far.top.saturating_add(delta);
                (NATIVE_TOPS.contains(&far.y) || near.contains(&far.top)).then_some((hwnd, *far))
            })
            .collect()
    });
    let mut moved = Vec::with_capacity(due.len());
    let mut moves = Vec::with_capacity(due.len());
    let mut tracked = Vec::with_capacity(due.len());
    for (hwnd, far) in due {
        let hwnd = hwnd as HWND;
        // SAFETY: Validate the handle before moving it; a destroyed window
        // fails both checks.
        let live = unsafe { IsWindow(hwnd) != 0 && GetParent(hwnd) == window };
        if !live {
            forget_far(hwnd);
            continue;
        }
        moves.push(native::WindowPosMove {
            hwnd,
            after: null_mut(),
            x: far.x,
            y: far.y,
            width: 0,
            height: 0,
            flags: SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_DEFERERASE,
        });
        tracked.push((hwnd, far.x, far.y));
        moved.push(hwnd);
    }
    native::apply_window_pos_batch(&moves);
    for (hwnd, x, y) in tracked {
        track_far(hwnd, x, y);
    }
    moved
}

/// Whether `hwnd` sits directly below `after` among its siblings.
/// Arrange places each control below the one before it, so checking each
/// against its predecessor keeps the whole order equal to a fresh mount's.
fn ordered(hwnd: HWND, after: HWND) -> bool {
    // SAFETY: Both are live sibling HWNDs on this thread.
    let previous = unsafe { GetWindow(hwnd, GW_HWNDPREV) };
    if after == HWND_TOP {
        previous.is_null()
    } else {
        previous == after
    }
}

pub(super) fn line_height(dc: HDC) -> i32 {
    work::count(Op::MeasureText);
    let mut metrics = TEXTMETRICW::default();
    // SAFETY: The DC contains the control font and metrics is writable.
    unsafe { GetTextMetricsW(dc, &mut metrics) };
    metrics.tmHeight.max(1)
}

pub(super) fn wrap_height(dc: HDC, text: &str, width: i32) -> i32 {
    let text = wide(text);
    let mut rect = RECT {
        right: width,
        ..RECT::default()
    };
    // SAFETY: The text is terminated and the flags do not modify it.
    unsafe {
        native::draw_text(
            dc,
            text.as_ptr(),
            -1,
            &mut rect,
            DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX,
        )
    };
    rect.bottom
}
