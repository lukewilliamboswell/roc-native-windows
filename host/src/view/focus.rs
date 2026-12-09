//! Focus, IME composition checks, and default-button targeting for single-surface windows.

use super::*;

/// Target invoked when `Enter` activates a default button.
pub(crate) enum DefaultButtonTarget {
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
        _message: Option<&MSG>,
    ) -> Option<DefaultButtonTarget> {
        let &default_key = self.default_buttons.iter().next()?;
        if !focus.is_null() && (self.editor_composing(focus) || crate::modal::has_open_popup(focus))
        {
            return None;
        }
        if focus == self.window
            && self
                .scene_host
                .as_ref()
                .and_then(|h| h.inner().try_borrow().ok())
                .is_some_and(|h| h.focused_consumes_enter(tree))
        {
            return None;
        }
        if tree.contains(default_key)
            && matches!(
                &tree.node(default_key).kind,
                Kind::Element(tag) if crate::scene::is_primitive_tag(tag)
            )
            && !self.spec_disabled(tree, default_key).unwrap_or(true)
        {
            return Some(DefaultButtonTarget::Scene(default_key));
        }
        None
    }

    pub(super) fn active(&self) -> bool {
        // SAFETY: Activation and input focus are local to this UI thread.
        unsafe { GetActiveWindow() == self.window && IsWindowEnabled(self.window) != 0 }
    }

    pub(crate) fn focus_key(&self, handle: HWND) -> Option<Key> {
        if handle == self.window
            && let Some(host) = &self.scene_host
            && let Ok(h) = host.inner().try_borrow()
            && let Some(key) = h.focused_wire_key()
        {
            return Some(key);
        }
        None
    }
}

pub(crate) fn canonical_lines(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n")
}
