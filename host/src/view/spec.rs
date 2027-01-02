//! Scenario-runner and test introspection helpers on Surface.

use super::*;

fn is_scene_node(tree: &Tree, key: Key) -> bool {
    tree.contains(key)
        && matches!(
            &tree.node(key).kind,
            Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
        )
}

fn collect_prim_texts(tree: &Tree, key: Key, out: &mut Vec<String>) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    if matches!(&node.kind, Kind::Element(tag) if tag == "prim-text") {
        let text = tree.caption(key);
        if !text.is_empty() {
            out.push(text);
        }
        return;
    }
    for &child in &node.children {
        collect_prim_texts(tree, child, out);
    }
}

fn collect_slider_thumbs(tree: &Tree, key: Key, out: &mut Vec<(Key, i32)>) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    if node.attr("a11y-role") == Some("slider") {
        let value = parse_scene_slider_value(node).unwrap_or(0);
        out.push((key, value));
    }
    for &child in &node.children {
        collect_slider_thumbs(tree, child, out);
    }
}

fn parse_scene_slider_value(node: &Node) -> Option<i32> {
    node.attr("a11y-value")
        .or_else(|| node.attr("a11y-value-now"))
        .and_then(|raw| raw.trim().parse::<f64>().ok())
        .filter(|v| v.is_finite())
        .map(|v| v.round() as i32)
}

/// Find the clickable node for a primitive control root (the root itself if it
/// listens to `"click"` or carries `"host-copy"`, otherwise the first enabled
/// descendant that listens to `"click"` or carries `"host-copy"`, such as an
/// expander header button).
pub(crate) fn spec_scene_click_target(tree: &Tree, key: Key) -> Option<Key> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    if node.listens("click")
        || node.attr("host-copy").is_some()
        || node.attr("host-copy-html").is_some()
    {
        return Some(key);
    }
    for &child in &node.children {
        if tree.contains(child)
            && tree.node(child).attr("a11y-disabled") != Some("true")
            && let Some(found) = spec_scene_click_target(tree, child)
        {
            return Some(found);
        }
    }
    None
}

/// Find the radio item node inside a `radio-group` matching
/// `spec-choice-key == wanted`, rejecting disabled items.
pub(crate) fn spec_radio_choice_target(tree: &Tree, key: Key, wanted: &str) -> Result<Key> {
    let mut stack = vec![key];
    while let Some(cur) = stack.pop() {
        if !tree.contains(cur) {
            continue;
        }
        let node = tree.node(cur);
        if node.attr("spec-choice-key") == Some(wanted) {
            if node.attr("a11y-disabled") == Some("true") {
                return Err(format!("the radio with key {wanted:?} is disabled"));
            }
            return Ok(cur);
        }
        for &child in node.children.iter().rev() {
            stack.push(child);
        }
    }
    Err(format!("no option has key {wanted:?}"))
}

/// Find the tab item node inside a `tabs` (`spec-kind="tabs"`) matching
/// `spec-choice-key == wanted`, preferring its `spec-kind="tabs-strip"` child
/// so nested controls inside the active tab page never collide.
pub(crate) fn spec_tabs_choice_target(tree: &Tree, key: Key, wanted: &str) -> Result<Key> {
    let strip_root = find_tabs_strip(tree, key).unwrap_or(key);
    let mut stack = vec![strip_root];
    while let Some(cur) = stack.pop() {
        if !tree.contains(cur) {
            continue;
        }
        let node = tree.node(cur);
        if cur != strip_root && matches!(node.attr("spec-kind"), Some("tabs" | "radio-group")) {
            continue;
        }
        if node.attr("spec-choice-key") == Some(wanted) {
            if node.attr("a11y-disabled") == Some("true") {
                return Err(format!("the tab with key {wanted:?} is disabled"));
            }
            return Ok(cur);
        }
        for &child in node.children.iter().rev() {
            stack.push(child);
        }
    }
    Err(format!("no option has key {wanted:?}"))
}

fn find_tabs_strip(tree: &Tree, root: Key) -> Option<Key> {
    let mut stack: Vec<Key> = tree.node(root).children.iter().rev().copied().collect();
    while let Some(cur) = stack.pop() {
        if !tree.contains(cur) {
            continue;
        }
        let node = tree.node(cur);
        if node.attr("spec-kind") == Some("tabs-strip") {
            return Some(cur);
        }
        if node.attr("spec-kind") == Some("tabs") {
            continue;
        }
        stack.extend(node.children.iter().rev().copied());
    }
    None
}

/// Find the descendant `prim-text-edit` inside a primitive subtree
/// (e.g. `search-box`, `text-field`, `text-area`).
pub(crate) fn spec_scene_text_edit(tree: &Tree, key: Key) -> Option<Key> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    if matches!(&node.kind, Kind::Element(tag) if tag == "prim-text-edit") {
        return Some(key);
    }
    for &child in &node.children {
        if let Some(found) = spec_scene_text_edit(tree, child) {
            return Some(found);
        }
    }
    None
}

/// Find the key-down listener target inside a primitive subtree.
pub(crate) fn spec_scene_key_target(tree: &Tree, key: Key) -> Option<Key> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    if node.listens("key-down") {
        return Some(key);
    }
    for &child in &node.children {
        if tree.contains(child)
            && tree.node(child).attr("a11y-disabled") != Some("true")
            && let Some(found) = spec_scene_key_target(tree, child)
        {
            return Some(found);
        }
    }
    None
}

impl Surface {
    pub(crate) fn spec_selection(&self, tree: &Tree, key: Key) -> Result<String> {
        if tree.contains(key) {
            match tree.node(key).attr("spec-kind") {
                Some("radio-group" | "tabs" | "list-box" | "combo-box") => {
                    return Ok(tree
                        .node(key)
                        .attr("spec-selected")
                        .unwrap_or("")
                        .to_owned());
                }
                Some("tree-view" | "tree-grid") => {
                    let scene = self
                        .scene_host_rc_for_key(key)
                        .ok_or("tree-view is not mounted in a scene")?;
                    let host = scene.try_borrow().map_err(|_| "the scene is busy")?;
                    return host
                        .collection_tree_selected(host_scene::NodeId(key as u64))
                        .map(str::to_owned);
                }
                _ => {}
            }
        }
        Err("expect-selection requires a choice control".into())
    }

    pub(crate) fn spec_drop_point(&self, tree: &Tree, target: Option<Key>) -> Result<POINT> {
        // SAFETY: The client rect is writable and `self.window` is a live HWND.
        let candidates = unsafe {
            let mut client = RECT::default();
            GetClientRect(self.window, &mut client);
            let bounds = if let Some(key) = target {
                let host = self
                    .scene_host
                    .as_ref()
                    .ok_or("drop-files requires a mounted scene surface")?;
                if !tree.contains(key)
                    || tree.node(key).attr("spec-kind") != Some("file-drop-target")
                {
                    return Err("drop-files requires a file drop target".into());
                }
                let host = host.inner().try_borrow().map_err(|_| "the scene is busy")?;
                let frame = host
                    .node_client_rect(host_scene::NodeId(key as u64))
                    .ok_or("drop area is outside the viewport")?;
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

    /// Native HWND representing a mounted pointer/key-enabled surface node
    /// (`self.window` when `key` is mounted inside a top-level `SceneHost`).
    pub(crate) fn surface_input_handle(&self, key: Key) -> Option<HWND> {
        let host = self.scene_host.as_ref()?;
        let id = host_scene::NodeId(key as u64);
        host.inner()
            .borrow()
            .contains_node(id)
            .then_some(self.window)
    }

    /// Whether `key` is currently mounted and enabled to receive surface
    /// pointer or navigation-key input.
    pub(crate) fn surface_input_eligible(&self, tree: &Tree, key: Key) -> bool {
        let Some(host) = self.scene_host.as_ref() else {
            return false;
        };
        if !tree.contains(key)
            || tree.node(key).attr("a11y-disabled") == Some("true")
            || tree.node(key).attr("enabled") == Some("false")
        {
            return false;
        }
        let id = host_scene::NodeId(key as u64);
        if !host.inner().borrow().contains_node(id) {
            return false;
        }
        // SAFETY: Query enabled state of this thread's live window HWND.
        unsafe { IsWindowEnabled(self.window) != 0 }
    }

    /// Whether the control `key` carries `label` for a `kind` selector.
    pub(crate) fn spec_label_matches(
        &self,
        tree: &Tree,
        key: Key,
        kind: &str,
        label: &str,
    ) -> bool {
        if tree.contains(key) && tree.node(key).attr("spec-kind") == Some("tabs") {
            let node = tree.node(key);
            return node
                .attr("spec-label")
                .or_else(|| node.attr("a11y-name"))
                .is_some_and(|name| name == label);
        }
        if is_scene_node(tree, key) {
            let node = tree.node(key);
            if let Some(name) = node
                .attr("a11y-name")
                .filter(|n| !n.is_empty())
                .or_else(|| node.attr("label").filter(|n| !n.is_empty()))
            {
                if name == label || name.strip_suffix(" (busy)") == Some(label) {
                    return true;
                }
                if !matches!(
                    node.attr("spec-kind"),
                    Some(
                        "info-bar"
                            | "link"
                            | "expander"
                            | "badge"
                            | "button"
                            | "file-button"
                            | "folder-button"
                            | "save-file-button"
                            | "text"
                            | "status-text"
                            | "file-drop-target"
                    ) | None
                ) {
                    return false;
                }
            }
            if matches!(
                node.attr("spec-kind"),
                Some(
                    "text-field"
                        | "text-area"
                        | "code-area"
                        | "search-box"
                        | "date-picker"
                        | "time-picker"
                )
            ) && let Some(edit_key) = spec_scene_text_edit(tree, key)
                && let Some(edit_name) = tree
                    .node(edit_key)
                    .attr("a11y-name")
                    .filter(|n| !n.is_empty())
                && edit_name == label
            {
                return true;
            }
            let mut texts = Vec::new();
            collect_prim_texts(tree, key, &mut texts);
            return texts.iter().any(|text| text == label);
        }
        self.spec_label(tree, key, kind).as_deref() == Some(label)
    }

    pub(crate) fn spec_label(&self, tree: &Tree, key: Key, kind: &str) -> Option<String> {
        if tree.contains(key) && tree.node(key).attr("spec-kind") == Some("tabs") {
            let node = tree.node(key);
            return node
                .attr("spec-label")
                .or_else(|| node.attr("a11y-name"))
                .filter(|n| !n.is_empty())
                .map(str::to_owned);
        }
        if is_scene_node(tree, key) {
            let node = tree.node(key);
            if let Some(name) = node
                .attr("a11y-name")
                .filter(|n| !n.is_empty())
                .or_else(|| node.attr("label").filter(|n| !n.is_empty()))
            {
                let label = if matches!(kind, "progress-bar" | "progress-ring") {
                    name.strip_suffix(" (busy)").unwrap_or(name)
                } else {
                    name
                };
                return Some(label.to_owned());
            }
            let mut texts = Vec::new();
            collect_prim_texts(tree, key, &mut texts);
            return (!texts.is_empty()).then(|| texts.join(" "));
        }
        None
    }

    /// Inspect a `slider`, returning its `(target_key, value)`.
    pub(crate) fn spec_slider(&self, tree: &Tree, key: Key) -> Result<(Key, i32)> {
        if !is_scene_node(tree, key) || tree.node(key).attr("spec-kind") != Some("slider") {
            return Err("locator needs a slider".into());
        }
        let node = tree.node(key);
        if let Some(value) = parse_scene_slider_value(node) {
            return Ok((key, value));
        }
        let mut thumbs = Vec::new();
        collect_slider_thumbs(tree, key, &mut thumbs);
        if let Some(&(thumb_key, value)) = thumbs.first() {
            return Ok((thumb_key, value));
        }
        Err("slider has no numeric value".into())
    }

    /// Inspect a `checkbox` or `toggle-switch`, returning its `a11y-checked`
    /// wire state (`"true"`, `"false"`, or `"mixed"`).
    pub(crate) fn spec_checked<'a>(&self, tree: &'a Tree, key: Key) -> Result<&'a str> {
        if !is_scene_node(tree, key)
            || !matches!(
                tree.node(key).attr("spec-kind"),
                Some("checkbox" | "toggle-switch")
            )
        {
            return Err("expect-checked requires a checkbox".into());
        }
        tree.node(key)
            .attr("a11y-checked")
            .ok_or_else(|| "checkbox has no checked state".into())
    }

    fn scene_host_rc_for_key(
        &self,
        key: Key,
    ) -> Option<std::rc::Rc<RefCell<crate::scene::SceneHost>>> {
        let target = host_scene::NodeId(key as u64);
        if let Some(host) = &self.scene_host
            && host
                .inner()
                .try_borrow()
                .is_ok_and(|h| h.contains_node(target))
        {
            return Some(host.inner().clone());
        }
        crate::scene::surface_bridge::find_host_containing_node(target)
            .or_else(|| self.scene_host.as_ref().map(|h| h.inner().clone()))
    }

    /// Update a live `prim-text-edit` inside a mounted top-level `SceneHost`
    /// or open `OverlayBridge` dialog when the spec runner fills a `search-box`,
    /// `text-field`, or `text-area`.
    pub(crate) fn set_scene_text_edit(&self, _tree: &Tree, key: Key, edit_key: Key, text: &str) {
        if let Some(scene) = self.scene_host_rc_for_key(key)
            && let Ok(mut host) = scene.try_borrow_mut()
        {
            let _ = host.set_text_edit_value(host_scene::NodeId(edit_key as u64), text);
        }
    }

    fn read_scene_text_edit(&self, tree: &Tree, root_key: Key, edit_key: Key) -> String {
        let target = host_scene::NodeId(edit_key as u64);
        if let Some(scene) = self.scene_host_rc_for_key(root_key)
            && let Ok(host) = scene.try_borrow()
            && let Some(text) = host.text_edit_value(target)
        {
            return text;
        }
        let edit_node = tree.node(edit_key);
        edit_node
            .attr("value")
            .or_else(|| edit_node.attr("edit-value"))
            .unwrap_or("")
            .to_owned()
    }

    /// Inspect a `range-slider`, returning its `(low_key, high_key)` thumb keys
    /// and their current `(low, high)` values.
    pub(crate) fn spec_range_slider(
        &self,
        tree: &Tree,
        key: Key,
    ) -> Result<((Key, Key), (i32, i32))> {
        if !is_scene_node(tree, key) || tree.node(key).attr("spec-kind") != Some("range-slider") {
            return Err("locator needs a range slider".into());
        }
        let mut thumbs = Vec::new();
        collect_slider_thumbs(tree, key, &mut thumbs);
        if thumbs.len() != 2 {
            return Err(format!(
                "range slider expected 2 slider thumbs, found {}",
                thumbs.len()
            ));
        }
        Ok(((thumbs[0].0, thumbs[1].0), (thumbs[0].1, thumbs[1].1)))
    }

    pub(crate) fn spec_progress(&self, tree: &Tree, key: Key, wire: &str) -> Result<()> {
        if !is_scene_node(tree, key)
            || !matches!(
                tree.node(key).attr("spec-kind"),
                Some("progress-bar" | "progress-ring")
            )
        {
            return Err("expect-progress requires a progress bar or ring".into());
        }
        let node = tree.node(key);
        let expected = Progress::parse(wire)?;
        let actual = Progress::parse(node.attr("spec-progress").unwrap_or("idle"))?;
        if actual != expected {
            return Err(format!(
                "expected progress {expected:?}, observed {actual:?}"
            ));
        }
        if expected == Progress::Indeterminate && !self.preferences.animations {
            let role_ok = matches!(node.attr("a11y-role"), Some("label" | "progress"));
            let name_ok = node.attr("a11y-name").is_some_and(|n| !n.is_empty());
            if !role_ok || !name_ok {
                return Err(
                    "expected visible busy text instead of an animated progress indicator".into(),
                );
            }
        }
        Ok(())
    }

    pub(crate) fn spec_text(&self, tree: &Tree, key: Key) -> Result<String> {
        if !is_scene_node(tree, key) {
            return Err("locator is not a primitive control".into());
        }
        let node = tree.node(key);
        if matches!(
            node.attr("spec-kind"),
            Some(
                "search-box"
                    | "text-field"
                    | "text-area"
                    | "code-area"
                    | "date-picker"
                    | "time-picker"
            )
        ) && let Some(edit_key) = spec_scene_text_edit(tree, key)
        {
            return Ok(self.read_scene_text_edit(tree, key, edit_key));
        }
        if matches!(&node.kind, Kind::Element(tag) if tag == "prim-text-edit") {
            return Ok(self.read_scene_text_edit(tree, key, key));
        }
        if let Some(name) = node.attr("a11y-name").filter(|n| !n.is_empty()) {
            return Ok(name.to_owned());
        }
        let mut texts = Vec::new();
        collect_prim_texts(tree, key, &mut texts);
        Ok(texts.join(" "))
    }

    pub(crate) fn spec_disabled(&self, tree: &Tree, key: Key) -> Result<bool> {
        if tree.contains(key) && tree.node(key).attr("spec-kind") == Some("tabs") {
            let node = tree.node(key);
            return Ok(
                node.attr("a11y-disabled") == Some("true") || node.attr("enabled") == Some("false")
            );
        }
        if !is_scene_node(tree, key) {
            return Err("locator is not a primitive control".into());
        }
        let node = tree.node(key);
        if node.attr("a11y-disabled") == Some("true")
            || node.attr("enabled") == Some("false")
            || node.attr("edit-enabled") == Some("false")
        {
            return Ok(true);
        }
        if matches!(
            node.attr("spec-kind"),
            Some(
                "text-field"
                    | "text-area"
                    | "code-area"
                    | "search-box"
                    | "date-picker"
                    | "time-picker"
            )
        ) && let Some(edit_key) = spec_scene_text_edit(tree, key)
        {
            let edit = tree.node(edit_key);
            if edit.attr("a11y-disabled") == Some("true")
                || edit.attr("enabled") == Some("false")
                || edit.attr("edit-enabled") == Some("false")
            {
                return Ok(true);
            }
        }
        Ok(false)
    }

    pub(crate) fn spec_civil_invalid(&self, tree: &Tree, key: Key) -> Result<bool> {
        if !is_scene_node(tree, key)
            || !matches!(
                tree.node(key).attr("spec-kind"),
                Some("date-picker" | "time-picker")
            )
        {
            return Err("expect-invalid requires a date or time field".into());
        }
        Ok(tree.node(key).attr("spec-invalid") == Some("true"))
    }
}
