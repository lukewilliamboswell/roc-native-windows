//! Focus snapshot/restore/reveal, tab order, and IME edit-subclassing.

use super::*;

/// Target invoked when `Enter` activates a default or focused button.
pub(crate) enum DefaultButtonTarget {
    Native(HWND),
    Scene(Key),
}

impl Surface {
    pub(crate) fn editor_composing(&self, focus: HWND) -> bool {
        if self
            .scene_host
            .as_ref()
            .and_then(|h| h.inner().try_borrow().ok())
            .is_some_and(|h| h.is_ime_composing())
        {
            return true;
        }
        if let Some(host) = crate::scene::lookup_host(focus)
            && host.try_borrow().is_ok_and(|h| h.is_ime_composing())
        {
            return true;
        }
        false
    }

    pub(crate) fn default_button_target(
        &self,
        tree: &Tree,
        focus: HWND,
        message: Option<&MSG>,
    ) -> Option<DefaultButtonTarget> {
        let &default_key = self.default_buttons.iter().next()?;
        if !focus.is_null() && (self.editor_composing(focus) || crate::modal::has_open_popup(focus))
        {
            return None;
        }
        let focused_key = self.key(focus);
        let focused = focused_key.and_then(|key| self.views.get(&key));
        if focus == self.window && self.scene_host.is_some() {
            if self
                .scene_host
                .as_ref()
                .and_then(|h| h.inner().try_borrow().ok())
                .is_some_and(|h| h.focused_consumes_enter(tree))
            {
                return None;
            }
        } else if let Some(view) = focused {
            if view.kind == Control::Scene {
                if view
                    .scene
                    .as_ref()
                    .and_then(|s| s.inner().try_borrow().ok())
                    .is_some_and(|h| h.focused_consumes_enter(tree))
                {
                    return None;
                }
                if let Some(fkey) = focused_key
                    && tree.contains(fkey)
                    && matches!(
                        tree.node(fkey).attr("spec-kind"),
                        Some(
                            "text-area"
                                | "search-box"
                                | "button"
                                | "file-button"
                                | "folder-button"
                                | "link"
                                | "expander"
                        )
                    )
                {
                    return None;
                }
            } else if !focus.is_null() {
                let parameter = message.map_or(0, |msg| std::ptr::from_ref(msg) as isize);
                // SAFETY: The message pointer, when present, is live for this SendMessage call.
                let flags = unsafe { SendMessageW(focus, WM_GETDLGCODE, 13, parameter) } as u32;
                if flags & DLGC_WANTALLKEYS != 0 {
                    return None;
                }
            }
        } else if !focus.is_null() {
            let parameter = message.map_or(0, |msg| std::ptr::from_ref(msg) as isize);
            // SAFETY: The message pointer, when present, is live for this SendMessage call.
            let flags = unsafe { SendMessageW(focus, WM_GETDLGCODE, 13, parameter) } as u32;
            if flags & DLGC_WANTALLKEYS != 0 {
                return None;
            }
        }

        if tree.contains(default_key)
            && matches!(
                &tree.node(default_key).kind,
                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
            )
        {
            if self.spec_disabled(tree, default_key).unwrap_or(true) {
                return None;
            }
            if let Some(view) = self.views.get(&default_key) {
                // SAFETY: The default scene button view is owned by this thread.
                if unsafe { IsWindowEnabled(view.handle) } == 0 {
                    return None;
                }
            }
            return Some(DefaultButtonTarget::Scene(default_key));
        }
        let default = self.views.get(&default_key)?;
        // SAFETY: The target is a mounted control owned by this thread.
        (unsafe { IsWindowEnabled(default.handle) } != 0)
            .then_some(DefaultButtonTarget::Native(default.handle))
    }

    pub(crate) fn input_eligible(&self, handle: HWND) -> bool {
        self.focus_eligible(handle)
    }
    /// The focused control and its key, cheaply.
    pub(super) fn focused(&self) -> Option<(HWND, Key)> {
        if !self.active() {
            return None;
        }
        // SAFETY: Read this thread's focus window.
        let handle = unsafe { GetFocus() };
        Some((handle, self.focus_key(handle)?))
    }

    /// Whether `changes` touch the focused control or an ancestor of it,
    /// which can hide or disable it.
    pub(super) fn focus_touched(&self, tree: &Tree, changes: &Changes) -> bool {
        let Some((_, key)) = self.focused() else {
            return false;
        };
        std::iter::successors(Some(key), |&key| tree.parent(key))
            .any(|key| changes.changed.contains(&key))
    }

    /// Whether the focused control is in view, as `reveal_focus` keeps it.
    pub(super) fn focus_in_view(&self) -> bool {
        self.focused().is_some_and(|(handle, _)| {
            self.focus_bounds(handle).is_some_and(|bounds| {
                bounds.top >= 0 && bounds.top < self.scroll_info(SIF_PAGE).nPage as i32
            })
        })
    }

    pub(super) fn active(&self) -> bool {
        // SAFETY: Activation and input focus are local to this UI thread.
        unsafe { GetActiveWindow() == self.window && IsWindowEnabled(self.window) != 0 }
    }

    pub(super) fn tab_order(&self) -> Vec<HWND> {
        // SAFETY: The native dialog order descends into WS_EX_CONTROLPARENT composites.
        unsafe {
            let first = GetNextDlgTabItem(self.window, null_mut(), 0);
            let mut order = Vec::new();
            let mut seen = HashSet::new();
            let mut next = first;
            while !next.is_null() && seen.insert(next as usize) {
                order.push(next);
                next = GetNextDlgTabItem(self.window, next, 0);
            }
            order
        }
    }

    pub(super) fn focus_key(&self, mut handle: HWND) -> Option<Key> {
        if handle == self.window
            && let Some(host) = &self.scene_host
            && let Ok(h) = host.inner().try_borrow()
            && let Some(key) = h.focused_wire_key()
        {
            return Some(key);
        }
        while !handle.is_null() && handle != self.window {
            if let Some(&key) = self.handles.get(&(handle as usize)) {
                return Some(key);
            }
            // SAFETY: Walk live child ownership on the UI thread.
            handle = unsafe { GetAncestor(handle, GA_PARENT) };
        }
        None
    }

    pub(super) fn focus_eligible(&self, mut handle: HWND) -> bool {
        // SAFETY: Descendants, including internal editor HWNDs, must be visible
        // and enabled through their entire native parent chain.
        unsafe {
            while !handle.is_null() && handle != self.window {
                // A control whose painting a sync holds is still shown.
                if IsWindowEnabled(handle) == 0 || !crate::native::shown(handle) {
                    return false;
                }
                handle = GetAncestor(handle, GA_PARENT);
            }
        }
        handle == self.window
    }

    pub(super) fn snapshot_focus(&self) -> Option<FocusSnapshot> {
        if !self.active() {
            return None;
        }
        // SAFETY: Read this thread's active child, including composite descendants.
        let handle = unsafe { GetFocus() };
        let key = self.focus_key(handle)?;
        let order: Vec<_> = self
            .tab_order()
            .into_iter()
            .filter_map(|handle| self.focus_key(handle))
            .collect();
        let mut nearby = Vec::new();
        if let Some(index) = order.iter().position(|&item| item == key) {
            for distance in 1..order.len() {
                nearby.extend(order.get(index + distance));
                nearby.extend(
                    index
                        .checked_sub(distance)
                        .and_then(|before| order.get(before)),
                );
            }
        }
        let was_in_view = self.focus_bounds(handle).is_some_and(|bounds| {
            bounds.top >= 0 && bounds.top < self.scroll_info(SIF_PAGE).nPage as i32
        });
        Some(FocusSnapshot {
            handle,
            was_in_view,
            key,
            nearby,
        })
    }

    pub(super) fn restore_focus(&self, focus: FocusSnapshot) {
        if !self.active() {
            return;
        }
        let handle = if self.focus_key(focus.handle) == Some(focus.key)
            && self.focus_eligible(focus.handle)
        {
            focus.handle
        } else {
            let order = self.tab_order();
            let mut by_key = HashMap::with_capacity(order.len());
            for &item in &order {
                if let Some(key) = self.focus_key(item) {
                    by_key.entry(key).or_insert(item);
                }
            }
            focus
                .nearby
                .into_iter()
                .find_map(|key| by_key.get(&key).copied())
                .or_else(|| order.first().copied())
                .unwrap_or(self.window)
        };
        // SAFETY: The chosen replacement is live in the settled layout.
        unsafe {
            if GetFocus() != handle {
                SetFocus(handle);
            }
        }
    }

    pub(crate) fn reveal_focus(&mut self, tree: &Tree, force: bool) -> Result<()> {
        if self.scene_host.is_some() {
            return Ok(());
        }
        if !self.active() {
            self.last_focus = null_mut();
            return Ok(());
        }
        // SAFETY: Only query focus and geometry on the active surface's UI thread.
        let handle = unsafe { GetFocus() };
        if !force && handle == self.last_focus {
            return Ok(());
        }
        self.last_focus = handle;
        let Some(bounds) = self.focus_bounds(handle) else {
            return Ok(());
        };
        let available = self.scroll_info(SIF_PAGE).nPage as i32;
        let shift = if bounds.top < 0 || bounds.bottom - bounds.top > available {
            bounds.top
        } else {
            (bounds.bottom - available).max(0)
        };
        if shift != 0 {
            self.scroll_to(self.scroll_position + shift)?;
        }
        let _ = tree;
        Ok(())
    }

    pub(super) fn focus_bounds(&self, handle: HWND) -> Option<RECT> {
        self.focus_key(handle)
            .filter(|_| self.focus_eligible(handle))?;
        let mut bounds = RECT::default();
        // SAFETY: The focus is a live descendant of this surface.
        unsafe {
            if GetWindowRect(handle, &mut bounds) == 0 {
                return None;
            }
            MapWindowPoints(
                null_mut(),
                self.window,
                (&mut bounds as *mut RECT).cast(),
                2,
            );
        }
        // A far control reports the clamp, not where its layout puts it.
        if let Some((_, top)) = far_origin(handle) {
            bounds.bottom += top - bounds.top;
            bounds.top = top;
        }
        Some(bounds)
    }
}

pub(super) struct FocusSnapshot {
    handle: HWND,
    pub(super) was_in_view: bool,
    key: Key,
    nearby: Vec<Key>,
}

/// Sort `targets` into tree preorder in O(sum of touched parents' children + K * depth * log K)
/// by indexing each touched parent's children once instead of scanning child lists per target.
pub(super) fn sort_by_preorder(tree: &Tree, targets: &mut [Key]) {
    if targets.len() <= 1 {
        return;
    }
    let mut positions: HashMap<Key, HashMap<Key, usize>> = HashMap::new();
    for &key in targets.iter() {
        let mut at = key;
        while let Some(parent) = tree.parent(at) {
            positions.entry(parent).or_insert_with(|| {
                tree.node(parent)
                    .children
                    .iter()
                    .enumerate()
                    .map(|(index, &child)| (child, index))
                    .collect()
            });
            at = parent;
        }
    }
    targets.sort_by_cached_key(|&key| {
        let mut path = Vec::new();
        let mut at = key;
        while let Some(parent) = tree.parent(at) {
            let index = positions
                .get(&parent)
                .and_then(|children| children.get(&at).copied())
                .unwrap_or(usize::MAX);
            path.push(index);
            at = parent;
        }
        path.reverse();
        path
    });
}

pub(crate) fn canonical_lines(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n")
}
