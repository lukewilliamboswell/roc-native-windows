use crate::Result;
use crate::wire::Key;
use std::collections::{HashMap, HashSet};

#[derive(Clone, Debug, PartialEq, Eq)]
struct Item {
    node: Key,
    key: Option<String>,
    title: String,
    enabled: bool,
    icon: String,
    tooltip: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Entry {
    id: u16,
    item: Item,
}

#[derive(Default)]
struct Commands {
    /// The last id handed out. The next search starts after it, so a
    /// retired id comes back only after every other free id has been used,
    /// and a late WM_COMMAND for it cannot reach a new button first.
    last: u16,
    mounted: Vec<Entry>,
    /// Each mounted command's index in `mounted`, by id.
    by_id: HashMap<u16, usize>,
}

/// The next free id after `last`, wrapping and skipping 0.
fn allocate(last: &mut u16, taken: &mut HashSet<u16>) -> Result<u16> {
    let mut id = *last;
    for _ in 0..u16::MAX {
        id = id.checked_add(1).unwrap_or(1);
        if taken.insert(id) {
            *last = id;
            return Ok(id);
        }
    }
    Err("a toolbar can hold at most 65535 commands".into())
}

impl Commands {
    fn project(&mut self, items: Vec<Item>) -> Result<Vec<Entry>> {
        let current: HashMap<_, _> = self
            .mounted
            .iter()
            .map(|entry| ((entry.item.node, entry.item.key.as_deref()), entry.id))
            .collect();
        // Ids of buttons still on the native toolbar stay taken until it
        // has deleted them.
        let mut taken: HashSet<u16> = self.by_id.keys().copied().collect();
        let mut entries = Vec::with_capacity(items.len());
        for item in items {
            let id = match current.get(&(item.node, item.key.as_deref())) {
                Some(&id) => id,
                None => allocate(&mut self.last, &mut taken)?,
            };
            entries.push(Entry { id, item });
        }
        Ok(entries)
    }

    fn mount(&mut self, entries: Vec<Entry>) {
        self.by_id = entries
            .iter()
            .enumerate()
            .map(|(index, entry)| (entry.id, index))
            .collect();
        self.mounted = entries;
    }

    fn entry(&self, id: u16) -> Option<&Entry> {
        self.mounted.get(*self.by_id.get(&id)?)
    }

    fn dispatch(&self, id: u16) -> Option<Key> {
        self.entry(id)
            .filter(|entry| entry.item.enabled && entry.item.key.is_some())
            .map(|entry| entry.item.node)
    }
}

#[cfg(windows)]
mod native {
    use super::{Commands, Entry, Item, Key, Result};
    use crate::controls::command_icon::{CommandIconSpec, Images, parse_command_icon};
    use crate::layout::scale;
    use crate::win32::{addr_of as address, wide};
    use crate::wire::enabled_flag;
    use crate::wire::{Kind, Tree};
    use std::collections::{BTreeMap, BTreeSet, HashSet};
    use std::path::Path;
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{HWND, RECT, SIZE};
    use windows_sys::Win32::Graphics::Gdi::HFONT;
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetClientRect, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOREDRAW, SWP_NOZORDER, SendMessageW,
    };

    #[derive(Default)]
    pub(crate) struct Toolbar {
        commands: Commands,
        icons: ToolbarIcons,
    }

    #[derive(Default)]
    struct ToolbarIcons {
        names: BTreeSet<String>,
        dpi: u32,
        font_key: usize,
        indices: BTreeMap<String, i32>,
        list: Option<Images>,
    }

    impl ToolbarIcons {
        fn sync(
            &mut self,
            hwnd: HWND,
            entries: &[Entry],
            assets: &Path,
            dpi: u32,
            icon_font: Option<HFONT>,
        ) -> bool {
            let font_key = icon_font.map_or(0, |font| font as usize);
            let mut glyph_map = BTreeMap::new();
            for entry in entries {
                if entry.item.key.is_some()
                    && let CommandIconSpec::Glyph(ch) = parse_command_icon(&entry.item.icon)
                    && icon_font.is_some()
                {
                    glyph_map.insert(entry.id, ch);
                }
            }
            crate::theme::set_toolbar_glyphs(hwnd, glyph_map, icon_font);

            let names = entries
                .iter()
                .map(|entry| &entry.item.icon)
                .filter(|name| !name.is_empty())
                .cloned()
                .collect::<BTreeSet<_>>();
            if names == self.names
                && (names.is_empty() || (dpi == self.dpi && font_key == self.font_key))
            {
                return false;
            }
            let mut indices = BTreeMap::new();
            let list = (!names.is_empty())
                .then(|| Images::new(dpi, names.len() as i32))
                .flatten()
                .filter(|list| {
                    let mut blank_slot = None;
                    for name in &names {
                        match parse_command_icon(name) {
                            CommandIconSpec::None => {}
                            CommandIconSpec::Asset(path) => {
                                if let Some(index) = list.add(assets, path, dpi) {
                                    indices.insert(name.clone(), index);
                                }
                            }
                            CommandIconSpec::Glyph(_) if icon_font.is_some() => {
                                let slot = blank_slot.or_else(|| {
                                    let slot = list.add_blank();
                                    blank_slot = slot;
                                    slot
                                });
                                if let Some(index) = slot {
                                    indices.insert(name.clone(), index);
                                }
                            }
                            CommandIconSpec::Glyph(_) => {}
                        }
                    }
                    !indices.is_empty()
                });
            if let Some(list) = &list {
                let edge = scale(dpi, 16).max(1) as isize;
                send(hwnd, TB_SETBITMAPSIZE, 0, edge | (edge << 16));
                send(hwnd, TB_SETIMAGELIST, 0, list.handle());
            } else {
                send(hwnd, TB_SETIMAGELIST, 0, 0);
            }
            self.names = names;
            self.dpi = dpi;
            self.font_key = font_key;
            self.indices = indices;
            self.list = list;
            true
        }

        fn index(&self, name: &str) -> i32 {
            self.indices.get(name).copied().unwrap_or(I_IMAGENONE)
        }
    }

    impl Toolbar {
        pub(crate) fn initialize(hwnd: HWND) {
            send(hwnd, TB_BUTTONSTRUCTSIZE, size_of::<TBBUTTON>(), 0);
            send(
                hwnd,
                TB_SETEXTENDEDSTYLE,
                0,
                TBSTYLE_EX_MIXEDBUTTONS as isize,
            );
            send(hwnd, TB_SETMAXTEXTROWS, 1, 0);
        }

        pub(crate) fn sync(
            &mut self,
            hwnd: HWND,
            tree: &Tree,
            key: Key,
            assets: &Path,
            dpi: u32,
            icon_font: Option<HFONT>,
        ) -> Result<()> {
            let desired = self.commands.project(read(tree, key)?)?;
            let images_changed = self.icons.sync(hwnd, &desired, assets, dpi, icon_font);
            if !images_changed && desired == self.commands.mounted {
                return Ok(());
            }
            let mut live: Vec<_> = self.commands.mounted.iter().map(|entry| entry.id).collect();
            let hot = self
                .commands
                .mounted
                .get(send(hwnd, TB_GETHOTITEM, 0, 0) as usize)
                .map(|entry| entry.id);
            let mut changed = images_changed;
            let kept: HashSet<u16> = desired.iter().map(|entry| entry.id).collect();
            for index in (0..live.len()).rev() {
                if !kept.contains(&live[index]) {
                    checked(
                        send(hwnd, TB_DELETEBUTTON, index, 0),
                        "delete a toolbar item",
                    )?;
                    live.remove(index);
                    changed = true;
                }
            }
            for (index, entry) in desired.iter().enumerate() {
                if let Some(old_position) = live.iter().position(|&id| id == entry.id) {
                    if old_position != index {
                        checked(
                            send(hwnd, TB_MOVEBUTTON, old_position, index as isize),
                            "move a toolbar item",
                        )?;
                        live.remove(old_position);
                        live.insert(index, entry.id);
                        changed = true;
                    }
                    let old = self.commands.entry(entry.id).unwrap();
                    if old.item.title != entry.item.title {
                        title(hwnd, entry.id, &entry.item.title)?;
                        changed = true;
                    }
                    if entry.item.key.is_some()
                        && (images_changed || old.item.icon != entry.item.icon)
                    {
                        let image = self.icons.index(&entry.item.icon);
                        checked(
                            send(hwnd, TB_CHANGEBITMAP, usize::from(entry.id), image as isize),
                            "update a toolbar icon",
                        )?;
                        changed = true;
                    }
                    if old.item.enabled != entry.item.enabled {
                        checked(
                            send(
                                hwnd,
                                TB_ENABLEBUTTON,
                                usize::from(entry.id),
                                isize::from(entry.item.enabled),
                            ),
                            "set toolbar command availability",
                        )?;
                    }
                } else {
                    insert(hwnd, index, entry, self.icons.index(&entry.item.icon))?;
                    live.insert(index, entry.id);
                    changed = true;
                }
            }
            if changed {
                send(hwnd, TB_AUTOSIZE, 0, 0);
                if let Some(hot_id) = hot
                    && let Some(index) = live.iter().position(|&id| id == hot_id)
                {
                    send(hwnd, TB_SETHOTITEM, index, 0);
                }
            }
            self.commands.mount(desired);
            Ok(())
        }

        pub(crate) fn dispatch(&self, hwnd: HWND, id: u16) -> Option<Key> {
            (send(hwnd, TB_ISBUTTONENABLED, usize::from(id), 0) != 0)
                .then(|| self.commands.dispatch(id))
                .flatten()
        }

        pub(crate) fn id(&self, node: Key) -> Option<u16> {
            self.commands
                .mounted
                .iter()
                .find(|entry| entry.item.node == node && entry.item.key.is_some())
                .map(|entry| entry.id)
        }

        pub(crate) fn tooltip(&self, id: u16) -> Option<&str> {
            self.commands
                .entry(id)
                .map(|entry| entry.item.tooltip.as_str())
                .filter(|tip| !tip.is_empty())
        }

        pub(crate) fn text(&self, hwnd: HWND, id: u16) -> Option<String> {
            let length = send(hwnd, TB_GETBUTTONTEXTW, usize::from(id), 0);
            let length = usize::try_from(length).ok()?;
            let mut buf = vec![0u16; length + 1];
            let written = send(
                hwnd,
                TB_GETBUTTONTEXTW,
                usize::from(id),
                buf.as_mut_ptr() as isize,
            );
            let written = usize::try_from(written).ok()?.min(length);
            Some(String::from_utf16_lossy(&buf[..written]))
        }

        pub(crate) fn height(&self, hwnd: HWND, width: i32, dpi: u32) -> i32 {
            let mut client = RECT::default();
            // SAFETY: The toolbar lives on this thread and RECT is writable.
            unsafe {
                GetClientRect(hwnd, &mut client);
                if client.right != width {
                    crate::native::set_window_pos(
                        hwnd,
                        null_mut(),
                        0,
                        0,
                        width,
                        client.bottom.max(1),
                        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOREDRAW,
                    );
                    send(hwnd, TB_AUTOSIZE, 0, 0);
                }
            }
            let mut size = SIZE::default();
            send(hwnd, TB_GETMAXSIZE, 0, address(&mut size));
            size.cy.max(scale(dpi, 27))
        }
    }

    fn read(tree: &Tree, root: Key) -> Result<Vec<Item>> {
        let mut commands = BTreeSet::new();
        let mut items = Vec::new();
        for &key in &tree.node(root).children {
            let child = tree.node(key);
            let Kind::Element(tag) = &child.kind else {
                continue;
            };
            let item = match tag.as_str() {
                "ui-toolbar-separator" => Item {
                    node: key,
                    key: None,
                    title: String::new(),
                    enabled: false,
                    icon: String::new(),
                    tooltip: String::new(),
                },
                "ui-toolbar-button" => {
                    let logical = child.attr("command-key").unwrap_or("");
                    let title = tree.caption(key);
                    if logical.is_empty() || logical.contains('\0') || !commands.insert(logical) {
                        return Err(format!(
                            "toolbar keys must be nonempty, unique and contain no NUL: {logical:?}"
                        ));
                    }
                    if title.is_empty() || title.contains('\0') {
                        return Err(format!(
                            "toolbar command {logical:?} needs a nonempty title without NUL"
                        ));
                    }
                    Item {
                        node: key,
                        key: Some(logical.to_owned()),
                        title,
                        enabled: child.attr("enabled").is_none_or(enabled_flag),
                        icon: child.attr("command-icon").unwrap_or("").into(),
                        tooltip: child.attr("tooltip").unwrap_or("").into(),
                    }
                }
                _ => return Err(format!("{tag} is not a toolbar item")),
            };
            items.push(item);
        }
        Ok(items)
    }

    fn insert(hwnd: HWND, index: usize, entry: &Entry, image: i32) -> Result<()> {
        let separator = entry.item.key.is_none();
        let text = wide(&entry.item.title);
        let mut button = TBBUTTON {
            iBitmap: if separator { 0 } else { image },
            idCommand: i32::from(entry.id),
            fsState: if entry.item.enabled {
                TBSTATE_ENABLED as u8
            } else {
                0
            },
            fsStyle: if separator {
                BTNS_SEP as u8
            } else {
                (BTNS_BUTTON | BTNS_AUTOSIZE | BTNS_SHOWTEXT | BTNS_NOPREFIX) as u8
            },
            iString: if separator {
                -1
            } else {
                text.as_ptr() as isize
            },
            ..TBBUTTON::default()
        };
        checked(
            send(hwnd, TB_INSERTBUTTONW, index, address(&mut button)),
            "insert a toolbar item",
        )
    }

    fn title(hwnd: HWND, id: u16, value: &str) -> Result<()> {
        let mut text = wide(value);
        let mut info = TBBUTTONINFOW {
            cbSize: size_of::<TBBUTTONINFOW>() as u32,
            dwMask: TBIF_TEXT,
            pszText: text.as_mut_ptr(),
            ..TBBUTTONINFOW::default()
        };
        checked(
            send(hwnd, TB_SETBUTTONINFOW, usize::from(id), address(&mut info)),
            "update a toolbar title",
        )
    }

    fn checked(value: isize, step: &str) -> Result<()> {
        if value == 0 {
            Err(format!("could not {step}"))
        } else {
            Ok(())
        }
    }

    fn send(hwnd: HWND, message: u32, wparam: usize, lparam: isize) -> isize {
        // SAFETY: The caller owns the control and keeps any payload live during this send.
        unsafe { SendMessageW(hwnd, message, wparam, lparam) }
    }
}

#[cfg(windows)]
pub(crate) use native::Toolbar;

#[cfg(test)]
mod tests {
    use super::*;

    fn command(node: Key, title: &str, enabled: bool) -> Item {
        Item {
            node,
            key: Some("mark".into()),
            title: title.into(),
            enabled,
            icon: String::new(),
            tooltip: String::new(),
        }
    }

    #[test]
    fn only_current_enabled_toolbar_ids_dispatch() {
        let mut state = Commands::default();
        let entries = state.project(vec![command(1, "Mark read", true)]).unwrap();
        state.mount(entries);
        let first = state.mounted[0].id;
        assert_eq!(state.dispatch(first), Some(1));

        let entries = state
            .project(vec![command(1, "Mark unread", false)])
            .unwrap();
        state.mount(entries);
        assert_eq!(state.mounted[0].id, first);
        assert_eq!(state.dispatch(first), None);

        let entries = state.project(vec![command(2, "Mark read", true)]).unwrap();
        state.mount(entries);
        assert_ne!(state.mounted[0].id, first);
        assert_eq!(state.dispatch(first), None);
        assert_eq!(state.dispatch(state.mounted[0].id), Some(2));
    }

    // data-9: every remount took a new id and none came back, so the
    // 65,536th remount failed with "toolbar command IDs exhausted".
    // Budget: 100,000 remounts beside four fixed buttons never fail, live
    // ids stay unique and nonzero, and a retired id is not handed out again
    // for at least 60,000 remounts.
    #[test]
    fn remounting_buttons_reuses_ids_without_exhausting_them() {
        let mut state = Commands::default();
        let fixed: Vec<_> = (0..4)
            .map(|node| Item {
                key: Some(format!("fixed {node}")),
                ..command(node, "Fixed", true)
            })
            .collect();
        let mut retired: HashMap<u16, usize> = HashMap::new();
        let mut previous = None;
        for generation in 0..100_000 {
            let mut items = fixed.clone();
            items.insert(2, command(10 + generation, "Remounted", true));
            let entries = state.project(items).unwrap();
            let ids: HashSet<u16> = entries.iter().map(|entry| entry.id).collect();
            assert_eq!(ids.len(), entries.len());
            assert!(!ids.contains(&0));
            let fresh = entries[2].id;
            if let Some(retired_at) = retired.get(&fresh) {
                assert!(
                    generation - retired_at >= 60_000,
                    "id {fresh} came back after {} remounts",
                    generation - retired_at
                );
            }
            if let Some(old) = previous.replace(fresh) {
                retired.insert(old, generation);
            }
            state.mount(entries);
            assert_eq!(state.dispatch(fresh), Some(10 + generation));
        }
        // A toolbar fails only when it really holds 65,535 commands.
        let mut full = Commands::default();
        let many = |n: usize| (0..n).map(|node| command(node, "Many", true)).collect();
        let entries = full.project(many(65_535)).unwrap();
        full.mount(entries);
        assert!(full.project(many(65_536)).is_err());
    }
}
