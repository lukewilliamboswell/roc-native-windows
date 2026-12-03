//! Native Win32 popup menus for `Ui.menu_button` and `Ui.context_menu`.
//!
//! Menus are always tracked outside `APP.borrow_mut()` via a posted `MENU_EVENTS`
//! message. `PopupMenu` wraps `HMENU` with an RAII `Drop` guard so handles never
//! leak, and chosen items are re-validated against the live wire tree before
//! delivering their `select` listener.

use crate::wire::{Key, Kind, Tree, enabled_flag};

/// One item read from a `ui-menu-button` or `ui-context-menu` subtree.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct MenuEntry {
    /// 1-based command identifier for `TrackPopupMenuEx` (`0` for separators).
    pub(crate) id: u32,
    pub(crate) node: Key,
    pub(crate) key: String,
    pub(crate) label: String,
    pub(crate) shortcut: String,
    pub(crate) enabled: bool,
    pub(crate) checked: bool,
    pub(crate) separator: bool,
}

/// Read `"ui-menu-item"` and `"ui-menu-separator"` children from `container`.
pub(crate) fn read_menu_items(tree: &Tree, container: Key) -> Vec<MenuEntry> {
    if !tree.contains(container) {
        return Vec::new();
    }
    let mut items = Vec::new();
    let mut next_id: u32 = 1;
    for &child in &tree.node(container).children {
        let node = tree.node(child);
        let Kind::Element(tag) = &node.kind else {
            continue;
        };
        match tag.as_str() {
            "ui-menu-separator" => {
                items.push(MenuEntry {
                    id: 0,
                    node: child,
                    key: String::new(),
                    label: String::new(),
                    shortcut: String::new(),
                    enabled: false,
                    checked: false,
                    separator: true,
                });
            }
            "ui-menu-item" => {
                let id = next_id;
                next_id = next_id.saturating_add(1);
                items.push(MenuEntry {
                    id,
                    node: child,
                    key: node.attr("menu-key").unwrap_or("").to_owned(),
                    label: node.attr("label").unwrap_or("").to_owned(),
                    shortcut: node.attr("shortcut").unwrap_or("").to_owned(),
                    enabled: node.attr("enabled").is_none_or(enabled_flag),
                    checked: node.attr("checked").is_some_and(enabled_flag),
                    separator: false,
                });
            }
            _ => {}
        }
    }
    items
}

/// Format a menu caption with escaped ampersands and an optional right-aligned shortcut hint.
pub(crate) fn format_menu_label(label: &str, shortcut: &str) -> String {
    let escaped = if label.contains('&') {
        label.replace('&', "&&")
    } else {
        label.to_owned()
    };
    if shortcut.is_empty() {
        escaped
    } else {
        format!("{escaped}\t{shortcut}")
    }
}

/// Find the nearest `"ui-context-menu"` ancestor of `start` that contains menu items.
pub(crate) fn find_context_menu(tree: &Tree, start: Key) -> Option<Key> {
    let mut at = Some(start);
    while let Some(key) = at {
        if !tree.contains(key) {
            return None;
        }
        let node = tree.node(key);
        if matches!(&node.kind, Kind::Element(tag) if tag == "ui-context-menu")
            && !read_menu_items(tree, key).is_empty()
        {
            return Some(key);
        }
        at = tree.parent(key);
    }
    None
}

/// Re-validate a chosen menu command ID against the live tree after
/// `TrackPopupMenuEx` returns. Returns the wire `Key` of the `"ui-menu-item"`
/// only if it is still mounted under `source_key`, matches its key, and is enabled.
pub(crate) fn validate_choice(
    tree: &Tree,
    source_key: Key,
    items: &[MenuEntry],
    chosen_id: u32,
) -> Option<Key> {
    if chosen_id == 0 || !tree.contains(source_key) {
        return None;
    }
    let entry = items
        .iter()
        .find(|item| !item.separator && item.id == chosen_id)?;
    if !entry.enabled || !tree.contains(entry.node) || tree.parent(entry.node) != Some(source_key) {
        return None;
    }
    let node = tree.node(entry.node);
    if !matches!(&node.kind, Kind::Element(tag) if tag == "ui-menu-item") {
        return None;
    }
    if node.attr("menu-key").unwrap_or("") != entry.key {
        return None;
    }
    if !node.attr("enabled").is_none_or(enabled_flag) {
        return None;
    }
    Some(entry.node)
}

#[cfg(windows)]
pub(crate) mod native {
    use super::*;
    use crate::Result;
    use crate::win32::{last_error, wide};
    use std::ptr::null;
    use windows_sys::Win32::Foundation::{HWND, POINT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        AppendMenuW, CreatePopupMenu, DestroyMenu, HMENU, MF_CHECKED, MF_GRAYED, MF_SEPARATOR,
        MF_STRING, PostMessageW, SetForegroundWindow, TPM_LEFTALIGN, TPM_LEFTBUTTON, TPM_NONOTIFY,
        TPM_RETURNCMD, TPM_RIGHTALIGN, TPM_TOPALIGN, TrackPopupMenuEx, WM_NULL,
    };

    /// Queued popup menu execution payload (run outside `APP.borrow_mut()`).
    pub(crate) struct PendingMenu {
        pub(crate) owner_surface: Key,
        pub(crate) owner_hwnd: HWND,
        pub(crate) source_key: Key,
        pub(crate) anchor: POINT,
        pub(crate) align_right: bool,
        pub(crate) items: Vec<MenuEntry>,
    }

    /// RAII guard for a Win32 `HMENU`. Guarantees `DestroyMenu` on drop.
    pub(crate) struct PopupMenu(HMENU);

    impl PopupMenu {
        pub(crate) fn build(items: &[MenuEntry]) -> Result<Self> {
            // SAFETY: CreatePopupMenu allocates a new HMENU owned by this guard.
            let menu = unsafe { CreatePopupMenu() };
            if menu.is_null() {
                return Err(last_error("create native popup menu"));
            }
            let guard = Self(menu);
            for item in items {
                if item.separator {
                    // SAFETY: `guard.0` is a live HMENU owned by this thread.
                    unsafe {
                        AppendMenuW(guard.0, MF_SEPARATOR, 0, null());
                    }
                } else {
                    let text = wide(&format_menu_label(&item.label, &item.shortcut));
                    let mut flags = MF_STRING;
                    if !item.enabled {
                        flags |= MF_GRAYED;
                    }
                    if item.checked {
                        flags |= MF_CHECKED;
                    }
                    // SAFETY: `guard.0` is live and `text` is NUL-terminated for this call.
                    unsafe {
                        AppendMenuW(guard.0, flags, item.id as usize, text.as_ptr());
                    }
                }
            }
            Ok(guard)
        }

        #[cfg(test)]
        pub(crate) fn handle(&self) -> HMENU {
            self.0
        }

        /// Display the menu modally and return the chosen 1-based command ID (or `0` if cancelled).
        pub(crate) fn track(&self, owner: HWND, anchor: POINT, align_right: bool) -> u32 {
            let align = if align_right {
                TPM_RIGHTALIGN
            } else {
                TPM_LEFTALIGN
            };
            let flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_LEFTBUTTON | TPM_TOPALIGN | align;
            // SAFETY: `owner` and `self.0` are live handles on this UI thread.
            unsafe {
                SetForegroundWindow(owner);
                let chosen = TrackPopupMenuEx(self.0, flags, anchor.x, anchor.y, owner, null());
                // Standard Win32 cleanup so subsequent popup menus dismiss reliably.
                PostMessageW(owner, WM_NULL, 0, 0);
                chosen.max(0) as u32
            }
        }
    }

    impl Drop for PopupMenu {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: `self.0` was created by CreatePopupMenu and is owned exclusively here.
                unsafe {
                    DestroyMenu(self.0);
                }
            }
        }
    }
}

#[cfg(windows)]
pub(crate) use native::{PendingMenu, PopupMenu};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;

    #[test]
    fn menu_label_formats_shortcuts_and_escapes_ampersands() {
        assert_eq!(format_menu_label("Save", ""), "Save");
        assert_eq!(format_menu_label("Save & Close", ""), "Save && Close");
        assert_eq!(
            format_menu_label("Save & Close", "Ctrl+S"),
            "Save && Close\tCtrl+S"
        );
    }

    #[test]
    fn menu_reads_items_and_validates_against_mid_menu_mutations() {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch
            .element(1, 0, 0, "ui-menu-button")
            .attr(1, "title", Some("File"))
            .element(2, 1, 0, "ui-menu-item")
            .attr(2, "menu-key", Some("save"))
            .attr(2, "label", Some("Save"))
            .attr(2, "shortcut", Some("Ctrl+S"))
            .attr(2, "enabled", Some("true"))
            .attr(2, "checked", Some("true"))
            .element(3, 1, 0, "ui-menu-separator")
            .element(4, 1, 0, "ui-menu-item")
            .attr(4, "menu-key", Some("delete"))
            .attr(4, "label", Some("Delete"))
            .attr(4, "enabled", Some("false"));
        batch.apply(&mut tree).unwrap();

        let source = tree.key(1).unwrap();
        let save_key = tree.key(2).unwrap();
        let items = read_menu_items(&tree, source);
        assert_eq!(items.len(), 3);
        assert_eq!(items[0].id, 1);
        assert_eq!(items[0].key, "save");
        assert!(items[0].enabled);
        assert!(items[0].checked);
        assert!(items[1].separator);
        assert_eq!(items[2].id, 2);
        assert!(!items[2].enabled);

        // Valid enabled item passes; disabled or cancelled returns None.
        assert_eq!(validate_choice(&tree, source, &items, 0), None);
        assert_eq!(validate_choice(&tree, source, &items, 1), Some(save_key));
        assert_eq!(validate_choice(&tree, source, &items, 2), None);

        // Disabling the item mid-menu blocks dispatch.
        let mut disable = Commands::new();
        disable.attr(2, "enabled", Some("false"));
        disable.apply(&mut tree).unwrap();
        assert_eq!(validate_choice(&tree, source, &items, 1), None);

        // Re-enabling and then removing the item mid-menu blocks dispatch.
        let mut enable = Commands::new();
        enable.attr(2, "enabled", Some("true"));
        enable.apply(&mut tree).unwrap();
        assert_eq!(validate_choice(&tree, source, &items, 1), Some(save_key));

        let mut remove = Commands::new();
        remove.remove(2);
        remove.apply(&mut tree).unwrap();
        assert_eq!(validate_choice(&tree, source, &items, 1), None);
    }

    #[test]
    fn context_menu_resolves_nearest_ancestor_wrapper() {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch
            .element(1, 0, 0, "ui-context-menu")
            .element(2, 1, 0, "ui-panel")
            .element(3, 2, 0, "ui-text")
            .element(4, 1, 0, "ui-menu-item")
            .attr(4, "menu-key", Some("copy"))
            .attr(4, "label", Some("Copy"));
        batch.apply(&mut tree).unwrap();

        let ctx_key = tree.key(1).unwrap();
        let text_key = tree.key(3).unwrap();
        assert_eq!(find_context_menu(&tree, text_key), Some(ctx_key));
    }

    #[cfg(windows)]
    #[test]
    fn popup_menu_builds_native_hmenu_with_flags_and_destroys_on_drop() {
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            GetMenuItemCount, GetMenuState, IsMenu, MF_BYPOSITION, MF_CHECKED, MF_GRAYED,
            MF_SEPARATOR,
        };

        let items = vec![
            MenuEntry {
                id: 1,
                node: 10,
                key: "a".into(),
                label: "Save & Exit".into(),
                shortcut: "Ctrl+S".into(),
                enabled: true,
                checked: true,
                separator: false,
            },
            MenuEntry {
                id: 0,
                node: 11,
                key: String::new(),
                label: String::new(),
                shortcut: String::new(),
                enabled: false,
                checked: false,
                separator: true,
            },
            MenuEntry {
                id: 2,
                node: 12,
                key: "b".into(),
                label: "Disabled".into(),
                shortcut: String::new(),
                enabled: false,
                checked: false,
                separator: false,
            },
        ];
        let popup = PopupMenu::build(&items).unwrap();
        let handle = popup.handle();
        // SAFETY: `handle` is a live HMENU created by PopupMenu::build.
        unsafe {
            assert_ne!(IsMenu(handle), 0);
            assert_eq!(GetMenuItemCount(handle), 3);
            let first = GetMenuState(handle, 0, MF_BYPOSITION);
            assert_ne!(first & MF_CHECKED, 0);
            assert_eq!(first & MF_GRAYED, 0);
            let sep = GetMenuState(handle, 1, MF_BYPOSITION);
            assert_ne!(sep & MF_SEPARATOR, 0);
            let third = GetMenuState(handle, 2, MF_BYPOSITION);
            assert_ne!(third & MF_GRAYED, 0);
        }
        drop(popup);
        // SAFETY: IsMenu safely validates destroyed HMENU handles.
        assert_eq!(unsafe { IsMenu(handle) }, 0);
    }
}
