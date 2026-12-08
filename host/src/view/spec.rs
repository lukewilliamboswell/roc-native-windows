//! Scenario-runner and test introspection helpers on Surface.

use super::*;

impl Surface {
    pub(crate) fn spec_choice(&self, key: Key, selected: &str) -> Result<(HWND, u32)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_choice())
            .ok_or("select requires a choice control")?;
        view.choices.propose(view.handle, view.kind, selected)
    }

    pub(crate) fn spec_selection(&self, key: Key) -> Result<&str> {
        let view = self
            .views
            .get(&key)
            .ok_or("locator is not a native control")?;
        if view.kind == Control::TreeView {
            return Ok(view.tree.selected(view.handle));
        }
        if !view.kind.is_choice() {
            return Err("expect-selection requires a choice control".into());
        }
        Ok(view.choices.selected_key(view.handle, view.kind))
    }

    pub(crate) fn spec_drop_point(&self, tree: &Tree, target: Option<Key>) -> Result<POINT> {
        // SAFETY: The rectangles are writable and their HWNDs are live views.
        let candidates = unsafe {
            let mut client = RECT::default();
            GetClientRect(self.window, &mut client);
            let bounds = if let Some(key) = target {
                let view = self
                    .views
                    .get(&key)
                    .filter(|view| view.kind == Control::FileDropTarget)
                    .ok_or("drop-files requires a file drop target")?;
                let mut frame = RECT::default();
                GetWindowRect(view.handle, &mut frame);
                MapWindowPoints(null_mut(), self.window, (&mut frame as *mut RECT).cast(), 2);
                RECT {
                    left: frame.left.max(client.left),
                    top: frame.top.max(client.top),
                    right: frame.right.min(client.right),
                    bottom: frame.bottom.min(client.bottom),
                }
            } else {
                client
            };
            if bounds.right <= bounds.left || bounds.bottom <= bounds.top {
                return Err("drop area is outside the viewport".into());
            }
            [
                POINT {
                    x: bounds.left,
                    y: bounds.top,
                },
                POINT {
                    x: bounds.right - 1,
                    y: bounds.top,
                },
                POINT {
                    x: bounds.left,
                    y: bounds.bottom - 1,
                },
                POINT {
                    x: bounds.right - 1,
                    y: bounds.bottom - 1,
                },
                POINT {
                    x: (bounds.left + bounds.right) / 2,
                    y: (bounds.top + bounds.bottom) / 2,
                },
            ]
        };
        candidates
            .into_iter()
            .find(|&point| self.drop_target(tree, point) == target)
            .ok_or_else(|| "no exposed point for the requested drop area".into())
    }

    pub(crate) fn spec_tree_select(&self, key: Key, selected: &str) -> Result<Option<TreeIntent>> {
        let view = self.spec_tree(key)?;
        view.tree.propose_selection(view.handle, selected)
    }

    pub(crate) fn spec_tree_expand(
        &self,
        key: Key,
        item: &str,
        expanded: bool,
    ) -> Result<Option<TreeIntent>> {
        let view = self.spec_tree(key)?;
        view.tree.propose_expansion(view.handle, item, expanded)
    }

    pub(crate) fn spec_tree_expanded(&self, key: Key, item: &str) -> Result<bool> {
        let view = self.spec_tree(key)?;
        view.tree.expanded(view.handle, item)
    }

    fn spec_tree(&self, key: Key) -> Result<&View> {
        self.views
            .get(&key)
            .filter(|view| view.kind == Control::TreeView)
            .ok_or_else(|| "operation requires a tree view".into())
    }

    pub(crate) fn spec_handle(&self, key: Key) -> Option<HWND> {
        self.views.get(&key).map(|view| view.handle)
    }

    /// The colours a view was last styled with, for snapshots: its fill,
    /// text and scheme, the background it sits on, and what it and its
    /// label paint.
    pub(crate) fn spec_style(&self, key: Key) -> Option<String> {
        let view = self.views.get(&key)?;
        Some(format!(
            "colors {:?} on {:?} paint {:?} label {:?}",
            view.colors,
            view.chrome.1,
            view.styled.as_ref().map(StyledWindow::paint),
            view.label_style.as_ref().map(StyledWindow::paint),
        ))
    }

    /// The placements of the last arrange.
    #[cfg(test)]
    pub(crate) fn placements(&self) -> &[Placement] {
        &self.placements
    }

    /// Scroll the content to `position`, as dragging the thumb there does,
    /// and return where it settled and the page height.
    #[cfg(test)]
    pub(crate) fn scroll_for_tests(&mut self, position: i32) -> Result<(i32, i32)> {
        self.scroll_to(position)?;
        Ok((self.scroll_position, self.page_height))
    }

    /// Whether the control `key` carries `label` for a `kind` selector. An
    /// info bar is found by `(text ...)` with its title, its message, or
    /// both as announced, as a status bar's text is.
    pub(crate) fn spec_label_matches(&self, key: Key, kind: &str, label: &str) -> bool {
        if kind == "text"
            && let Some(bar) = self.views.get(&key).and_then(|view| view.info_bar.as_ref())
        {
            return bar.shows(label);
        }
        self.spec_label(key, kind).as_deref() == Some(label)
    }

    pub(crate) fn spec_label(&self, key: Key, kind: &str) -> Option<String> {
        if kind == "toolbar-button" {
            let (handle, id) = self.toolbar_command(key)?;
            return self.toolbar(handle)?.text(handle, id);
        }
        let view = self.views.get(&key)?;
        if matches!(
            kind,
            "text-field"
                | "text-area"
                | "date-picker"
                | "time-picker"
                | "date-field"
                | "time-field"
        ) {
            return Some(view.props.label.clone());
        }
        if view.kind.separate_label() {
            return Some(view.props.label.clone());
        }
        if matches!(kind, "image" | "list-view" | "progress-bar") {
            return Some(view.props.label.clone());
        }
        if view.kind.is_button_class() {
            return Some(view.props.caption.clone());
        }
        Some(window_text(view.handle))
    }

    pub(crate) fn spec_slider(&self, key: Key, proposal: Option<i32>) -> Result<(HWND, i32)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::Slider)
            .ok_or("locator needs a native slider")?;
        if let Some(value) = proposal {
            if self.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            Slider::propose(view.handle, value);
        }
        Ok((view.handle, Slider::actual(view.handle)))
    }

    pub(crate) fn spec_range_slider(
        &self,
        key: Key,
        proposal: Option<(i32, i32)>,
    ) -> Result<(HWND, (i32, i32))> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::RangeSlider)
            .ok_or("locator needs a native range slider")?;
        if let Some((low, high)) = proposal {
            if self.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            RangeSlider::propose(view.handle, low, high);
        }
        Ok((view.handle, RangeSlider::actual(view.handle)))
    }

    pub(crate) fn spec_progress(&self, key: Key, wire: &str) -> Result<()> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind == Control::ProgressBar)
            .ok_or("expect-progress requires a native progress bar")?;
        view.progress
            .expect(view.handle, view.label, Progress::parse(wire)?)
    }

    pub(crate) fn spec_text(&self, key: Key) -> Result<String> {
        if let Some((handle, id)) = self.toolbar_command(key) {
            return self
                .toolbar(handle)
                .and_then(|toolbar| toolbar.text(handle, id))
                .ok_or("toolbar button has no caption".into());
        }
        let view = self
            .views
            .get(&key)
            .ok_or("locator is not a native control")?;
        if view.kind.is_button_class() {
            return Ok(view.props.caption.clone());
        }
        if let Some(bar) = &view.info_bar {
            return Ok(bar.announcement());
        }
        Ok(view.read_edit())
    }

    pub(crate) fn spec_disabled(&self, key: Key) -> Result<bool> {
        if let Some((handle, id)) = self.toolbar_command(key) {
            return Ok(self
                .toolbar(handle)
                .is_none_or(|toolbar| toolbar.dispatch(handle, id).is_none()));
        }
        let handle = self
            .spec_handle(key)
            .ok_or("locator is not a native control")?;
        // SAFETY: The HWND is a live control on the UI thread.
        Ok(unsafe { IsWindowEnabled(handle) } == 0)
    }

    pub(crate) fn spec_input(&self, key: Key, text: &str) -> Result<HWND> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_edit())
            .ok_or("fill requires a text, date, or time field")?;
        if view.kind == Control::TextArea && !view.props.editable {
            return Err("cannot fill a read-only text area".into());
        }
        if view.kind == Control::TextArea {
            view.write_edit(&canonical_lines(text));
        } else {
            view.write_edit(text);
        }
        Ok(view.handle)
    }

    pub(crate) fn spec_toggle(&self, key: Key) -> Result<HWND> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.is_checkbox())
            .ok_or("toggle requires a checkbox")?;
        if matches!(view.kind, Control::Checkbox | Control::ToggleSwitch) {
            let checked = self.check_state(key) == "true";
            // SAFETY: Simulate the native auto-checkbox style before BN_CLICKED.
            crate::native::send_repaint(view.handle, BM_SETCHECK, usize::from(!checked), 0);
        }
        Ok(view.handle)
    }

    pub(crate) fn spec_civil(
        &self,
        key: Key,
        mode: CivilKind,
        replacement: Option<&str>,
    ) -> Result<(HWND, CivilValue)> {
        let view = self
            .views
            .get(&key)
            .filter(|view| view.kind.civil() == Some(mode))
            .ok_or("locator needs a civil field of the requested type")?;
        if let Some(text) = replacement {
            if self.spec_disabled(key)? {
                return Err("control is disabled".into());
            }
            CivilValue::parse(mode, text)?;
            view.write_edit(text);
        }
        Ok((view.handle, view.civil_edit.as_ref().unwrap().value()))
    }

    pub(crate) fn spec_civil_invalid(&self, key: Key) -> Result<bool> {
        let editor = self
            .views
            .get(&key)
            .and_then(|view| view.civil_edit.as_ref())
            .ok_or("expect-invalid requires a date or time field")?;
        Ok(editor.invalid())
    }
}
