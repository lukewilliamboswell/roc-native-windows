//! Native projection of stable choice keys onto control-local indexes.

use super::collection::{self, Class, Delta, Items, Splice, common_ends};
use super::command_icon::{CommandIconSpec, Images, parse_command_icon};
use crate::Result;
use crate::view::Control;
use crate::win32::{escape_mnemonic, wide};
use crate::wire::{Key, Kind, Tree};
use crate::work::Op;
use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::Path;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::HFONT;
use windows_sys::Win32::UI::Controls::{
    BST_CHECKED, BST_UNCHECKED, NM_CUSTOMDRAW, NMHDR, TCIF_IMAGE, TCIF_TEXT, TCITEMW,
    TCM_DELETEALLITEMS, TCM_DELETEITEM, TCM_GETCURSEL, TCM_GETITEMW, TCM_INSERTITEMW,
    TCM_SETCURSEL, TCM_SETIMAGELIST, TCM_SETITEMW, TCM_SETPADDING, TCN_SELCHANGE,
};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetFocus, SetFocus};
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

#[derive(Clone, Debug, PartialEq, Eq)]
struct Choice {
    key: String,
    label: String,
    /// A radio's own availability; options and tabs are always enabled.
    enabled: bool,
    /// Optional pill badge text (tabs only).
    badge: String,
    /// Optional ICO asset path (tabs only).
    icon: String,
}

#[derive(Default)]
pub(crate) struct Choices {
    items: Vec<Choice>,
    radios: Vec<HWND>,
    /// Whether each radio is enabled natively: its own `enabled` and the
    /// group's.
    radio_enabled: Vec<bool>,
    selected: Option<usize>,
    dropdown_open: bool,
    /// Tab strip icon image list, last applied icon spec, per-tab image
    /// indices, and last applied `TCM_SETPADDING`.
    tab_icons: Option<Images>,
    tab_icon_state: Option<(Vec<String>, u32, usize)>,
    tab_icon_indices: Vec<i32>,
    tab_padding: Option<(i32, i32)>,
    /// Each tab's native item text as last applied (see `tab_item_text`).
    tab_texts: Vec<String>,
    /// Plain tab names (and badges as descriptions) for assistive
    /// technology, since the native item text carries badge filler.
    tab_names: Option<crate::accessibility::ItemNames>,
    /// The option elements in wire order, each element's index, and each
    /// option key's index, so a change reads only the options it touched.
    flat: Vec<Key>,
    at: HashMap<Key, usize>,
    positions: HashMap<String, usize>,
    /// Whether `items` are the tree's as of the last sync.
    current: bool,
}

struct Messages {
    insert: u32,
    delete: u32,
    clear: u32,
    get_selected: u32,
    set_selected: u32,
    get_top: u32,
    set_top: u32,
}

impl Messages {
    fn of(kind: Control) -> Self {
        match kind {
            Control::ComboBox => Self {
                insert: CB_INSERTSTRING,
                delete: CB_DELETESTRING,
                clear: CB_RESETCONTENT,
                get_selected: CB_GETCURSEL,
                set_selected: CB_SETCURSEL,
                get_top: CB_GETTOPINDEX,
                set_top: CB_SETTOPINDEX,
            },
            Control::ListBox => Self {
                insert: LB_INSERTSTRING,
                delete: LB_DELETESTRING,
                clear: LB_RESETCONTENT,
                get_selected: LB_GETCURSEL,
                set_selected: LB_SETCURSEL,
                get_top: LB_GETTOPINDEX,
                set_top: LB_SETTOPINDEX,
            },
            _ => unreachable!("only native option lists use index messages"),
        }
    }
}

/// An option change ready to apply: the options that replace a range of
/// the mounted ones, and options read again where they stand.
struct OptionUpdate {
    start: usize,
    removed: usize,
    /// The option elements and their options now at `start..`.
    flat: Vec<Key>,
    items: Vec<Choice>,
    /// Options outside the replaced range read again, by new index.
    rewritten: Vec<(usize, Choice)>,
}

impl OptionUpdate {
    /// The index a mounted option moves to, unless it was replaced.
    fn moved(&self, index: usize) -> Option<usize> {
        if index < self.start {
            Some(index)
        } else if index >= self.start + self.removed {
            Some(index - self.removed + self.items.len())
        } else {
            None
        }
    }

    /// The old index of an option outside the replaced range.
    fn old_index(&self, index: usize) -> usize {
        if index < self.start {
            index
        } else {
            index + self.removed - self.items.len()
        }
    }

    fn whole(&self, old_len: usize) -> bool {
        self.start == 0 && self.removed == old_len && self.rewritten.is_empty()
    }
}

/// Native handles and display metrics needed to sync a choice control.
pub(crate) struct ChoiceContext<'a> {
    pub(crate) hwnd: HWND,
    pub(crate) font: HFONT,
    pub(crate) icon_font: Option<HFONT>,
    pub(crate) kind: Control,
    pub(crate) assets: &'a Path,
    pub(crate) dpi: u32,
}

impl Choices {
    /// Project the options under `owner`, reading only the options `delta`
    /// names when the last sync left them current (data-7).
    pub(crate) fn sync(
        &mut self,
        ctx: ChoiceContext<'_>,
        tree: &Tree,
        owner: Key,
        delta: Option<&Delta>,
    ) -> Result<()> {
        let ChoiceContext {
            hwnd,
            font,
            icon_font,
            kind,
            assets,
            dpi,
        } = ctx;
        let current = std::mem::take(&mut self.current);
        let update = match delta.filter(|_| current) {
            Some(delta) => self.read_changes(tree, owner, kind, delta)?,
            None => {
                let (flat, items) = options(tree, owner, kind)?;
                OptionUpdate {
                    start: 0,
                    removed: self.items.len(),
                    flat,
                    items,
                    rewritten: Vec::new(),
                }
            }
        };
        self.check_keys(&update)?;
        // Radios are relabelled and enabled in place, never inserted.
        let edits = if kind == Control::RadioGroup {
            Vec::new()
        } else {
            self.plan(kind, &update)
        };
        let whole = update.whole(self.items.len());
        let old_top = match kind {
            Control::ComboBox | Control::ListBox if !edits.is_empty() => {
                usize::try_from(send(hwnd, Messages::of(kind).get_top, 0, 0)).ok()
            }
            _ => None,
        };
        let (start, removed, inserted) = (update.start, update.removed, update.items.len());
        // Radios keep their keys, so compare each radio with its old self.
        let radios_before =
            (kind == Control::RadioGroup && !self.radios.is_empty()).then(|| self.items.clone());
        let old = self.splice(update);
        let requested = tree.node(owner).attr("selected").unwrap_or("");
        let selected = self.positions.get(requested).copied();
        let changed = !edits.is_empty();
        let controlled_changed = changed || self.selected != selected;
        let mut top = None;
        match kind {
            Control::RadioGroup => {
                if selected.is_none() {
                    return Err("a radio group needs a selected key from its options".into());
                }
                let group_enabled = tree
                    .node(owner)
                    .attr("enabled")
                    .is_none_or(crate::wire::enabled_flag);
                self.sync_radios(hwnd, font, radios_before, group_enabled)?;
            }
            Control::Tabs => {
                required_tab_selection(&self.items, selected)?;
                self.sync_tabs(hwnd, &edits, assets, dpi, font, icon_font)?;
            }
            _ if changed => {
                self.sync_options(hwnd, kind, &edits)?;
                // The first old option from the top that is still listed.
                top = old_top.and_then(|top| {
                    if whole || (start..start + removed).contains(&top) {
                        let skip = top - start;
                        old.iter()
                            .skip(skip)
                            .find_map(|item| self.positions.get(&item.key).copied())
                            .or_else(|| {
                                (!whole && start + inserted < self.items.len())
                                    .then_some(start + inserted)
                            })
                    } else if top < start {
                        Some(top)
                    } else {
                        Some(top - removed + inserted)
                    }
                });
            }
            _ => {}
        }
        self.selected = selected;
        if controlled_changed || !self.dropdown_open {
            self.restore(hwnd, kind);
        }
        if let Some(top) = top {
            send(hwnd, Messages::of(kind).set_top, top, 0);
        }
        self.current = true;
        Ok(())
    }

    /// Read the options a change touched: options whose attributes
    /// changed, and, when a child list changed, the options between those
    /// that kept their place at either end.
    fn read_changes(
        &self,
        tree: &Tree,
        owner: Key,
        kind: Control,
        delta: &Delta,
    ) -> Result<OptionUpdate> {
        let dirty: BTreeSet<usize> = delta
            .changed
            .iter()
            .filter_map(|key| self.at.get(key).copied())
            .collect();
        let mut update = OptionUpdate {
            start: self.items.len(),
            removed: 0,
            flat: Vec::new(),
            items: Vec::new(),
            rewritten: Vec::new(),
        };
        if !delta.structure.is_empty() {
            let items = Items {
                owner,
                old: |index| self.flat[index],
                len: self.flat.len(),
                at: |key| self.at.get(&key).copied(),
                head: None,
                classify: |key| classify(tree, key, kind),
            };
            let Splice {
                start,
                removed,
                keys,
            } = match collection::splice(tree, &items, delta)? {
                Some(splice) => splice,
                None => {
                    let flat = flatten(tree, owner, kind)?;
                    let old = &self.flat;
                    let (prefix, suffix) = common_ends(old.len(), |at| old[at], &flat);
                    Splice {
                        start: prefix,
                        removed: old.len() - prefix - suffix,
                        keys: flat[prefix..flat.len() - suffix].to_vec(),
                    }
                }
            };
            update.start = start;
            update.removed = removed;
            // An option that kept its element and its attributes is
            // still what it was.
            update.items = keys
                .iter()
                .map(|&key| match self.at.get(&key) {
                    Some(&index) if !dirty.contains(&index) => Ok(self.items[index].clone()),
                    _ => read_choice(tree, key),
                })
                .collect::<Result<_>>()?;
            update.flat = keys;
        }
        for index in dirty {
            if let Some(at) = update.moved(index) {
                let item = read_choice(tree, self.flat[index])?;
                update.rewritten.push((at, item));
            }
        }
        Ok(update)
    }

    /// Refuse an update that would hold two options with one key.
    fn check_keys(&self, update: &OptionUpdate) -> Result<()> {
        let old = &self.items[update.start..update.start + update.removed];
        let mut leaving: HashSet<&str> = old.iter().map(|item| item.key.as_str()).collect();
        for (index, _) in &update.rewritten {
            leaving.insert(&self.items[update.old_index(*index)].key);
        }
        let mut arriving = HashSet::new();
        let new = update
            .items
            .iter()
            .chain(update.rewritten.iter().map(|(_, item)| item));
        for item in new {
            let key = item.key.as_str();
            if !arriving.insert(key) || (self.positions.contains_key(key) && !leaving.contains(key))
            {
                return Err(format!("duplicate choice key {key:?}"));
            }
        }
        Ok(())
    }

    /// The native edits for an update, at live indices. Only the replaced
    /// range is diffed, and an option read again in place is relabelled
    /// (tabs) or replaced. Clearing and inserting everything wins when it
    /// sends fewer messages.
    fn plan(&self, kind: Control, update: &OptionUpdate) -> Vec<Edit> {
        let relabel = kind == Control::Tabs;
        let old = &self.items[update.start..update.start + update.removed];
        if update.whole(self.items.len()) {
            return edits(old, &update.items, relabel);
        }
        let mut plan: Vec<Edit> = edits_within(old, &update.items, relabel)
            .into_iter()
            .map(|edit| match edit {
                Edit::Clear => Edit::Clear,
                Edit::Delete(index) => Edit::Delete(update.start + index),
                Edit::Insert(index) => Edit::Insert(update.start + index),
                Edit::Relabel(index) => Edit::Relabel(update.start + index),
            })
            .collect();
        for (index, item) in &update.rewritten {
            let before = &self.items[update.old_index(*index)];
            if before.key == item.key && before.label == item.label {
                continue;
            }
            if relabel && before.key == item.key {
                plan.push(Edit::Relabel(*index));
            } else {
                plan.extend([Edit::Delete(*index), Edit::Insert(*index)]);
            }
        }
        let new_len = self.items.len() - update.removed + update.items.len();
        let rebuild = usize::from(!self.items.is_empty()) + new_len;
        if plan.len() > rebuild {
            let clear = (!self.items.is_empty()).then_some(Edit::Clear);
            return clear
                .into_iter()
                .chain((0..new_len).map(Edit::Insert))
                .collect();
        }
        plan
    }

    /// Apply an update to the options and their indices, and return the
    /// options its range replaced.
    fn splice(&mut self, update: OptionUpdate) -> Vec<Choice> {
        let OptionUpdate {
            start,
            removed,
            flat,
            items,
            rewritten,
        } = update;
        let inserted = items.len();
        let old: Vec<Choice> = self.items.splice(start..start + removed, items).collect();
        for key in self.flat.splice(start..start + removed, flat) {
            self.at.remove(&key);
        }
        for item in &old {
            self.positions.remove(&item.key);
        }
        let mut renamed = Vec::new();
        for (index, item) in rewritten {
            let before = std::mem::replace(&mut self.items[index], item);
            self.positions.remove(&before.key);
            renamed.push(index);
        }
        let shifted = if inserted == removed {
            start..start + inserted
        } else {
            start..self.items.len()
        };
        for index in shifted.chain(renamed) {
            self.at.insert(self.flat[index], index);
            self.positions.insert(self.items[index].key.clone(), index);
        }
        old
    }
}

impl Choices {
    fn sync_options(&mut self, hwnd: HWND, kind: Control, edits: &[Edit]) -> Result<()> {
        let messages = Messages::of(kind);
        let bulk = edits.len() > 8;
        struct RedrawGuard(HWND, bool);
        impl Drop for RedrawGuard {
            fn drop(&mut self) {
                if self.1 {
                    crate::native::set_redraw(self.0, true);
                    crate::native::invalidate(self.0, false);
                }
            }
        }
        // Suppress per-item repaints during bulk inserts/deletes. Inside a
        // sync, a visible control is held by `hold_redraw`, and a newly created
        // hidden control uses `hold_redraw_hidden` (so `WM_SETREDRAW(0)` avoids
        // per-item recalculation during hundreds of inserts, while
        // `WM_SETREDRAW(1)` waits until after `arrange` shows it).
        let held =
            bulk && (crate::native::hold_redraw_hidden(hwnd) || crate::native::hold_redraw(hwnd));
        let local_redraw = bulk && !held && crate::native::shown(hwnd);
        let _redraw = RedrawGuard(hwnd, local_redraw);
        if bulk {
            if local_redraw {
                crate::native::set_redraw(hwnd, false);
            }
            let inserts: usize = edits
                .iter()
                .filter(|edit| matches!(edit, Edit::Insert(_)))
                .count();
            if inserts > 8 {
                let init_msg = if kind == Control::ComboBox {
                    CB_INITSTORAGE
                } else {
                    LB_INITSTORAGE
                };
                let bytes: usize = edits
                    .iter()
                    .filter_map(|edit| match *edit {
                        Edit::Insert(index) => Some((self.items[index].label.len() + 1) * 2),
                        _ => None,
                    })
                    .sum();
                // SAFETY: Pre-allocate item storage for bulk inserts.
                unsafe { SendMessageW(hwnd, init_msg, inserts, bytes as isize) };
            }
        }
        // Option lists cannot relabel an item in place.
        for &edit in edits {
            match edit {
                Edit::Delete(index) => {
                    if send(hwnd, messages.delete, index, 0) < 0 {
                        return Err("could not remove a native choice".into());
                    }
                }
                Edit::Insert(index) => {
                    let label = wide(&self.items[index].label);
                    // The option list copies this UTF-16 string synchronously.
                    if send(hwnd, messages.insert, index, label.as_ptr() as isize) < 0 {
                        return Err("could not add a native choice".into());
                    }
                }
                Edit::Clear => {
                    send(hwnd, messages.clear, 0, 0);
                }
                Edit::Relabel(_) => unreachable!("option lists replace relabelled items"),
            }
        }
        Ok(())
    }

    fn sync_tab_icons(
        &mut self,
        hwnd: HWND,
        assets: &Path,
        dpi: u32,
        icon_font: Option<HFONT>,
    ) -> bool {
        let font_key = icon_font.map_or(0, |font| font as usize);
        let names: Vec<String> = self.items.iter().map(|item| item.icon.clone()).collect();
        if self
            .tab_icon_state
            .as_ref()
            .is_some_and(|(current, scale, font)| {
                *current == names && *scale == dpi && *font == font_key
            })
        {
            return false;
        }
        self.tab_icon_state = Some((names.clone(), dpi, font_key));
        let any_requested = names.iter().any(|name| !name.is_empty());
        let mut indices = vec![-1; self.items.len()];
        let mut glyphs = vec![None; self.items.len()];
        let next = if any_requested {
            Images::new(dpi, self.items.len().max(1) as i32).and_then(|list| {
                let mut loaded = false;
                let mut blank_slot = None;
                for (index, name) in names.iter().enumerate() {
                    match parse_command_icon(name) {
                        CommandIconSpec::None => {}
                        CommandIconSpec::Asset(path) => {
                            if let Some(image) = list.add(assets, path, dpi) {
                                indices[index] = image;
                                loaded = true;
                            }
                        }
                        CommandIconSpec::Glyph(ch) if icon_font.is_some() => {
                            glyphs[index] = Some(ch);
                            let slot = blank_slot.or_else(|| {
                                let slot = list.add_blank();
                                blank_slot = slot;
                                slot
                            });
                            if let Some(image) = slot {
                                indices[index] = image;
                                loaded = true;
                            }
                        }
                        CommandIconSpec::Glyph(_) => {}
                    }
                }
                loaded.then_some(list)
            })
        } else {
            None
        };
        crate::theme::set_tab_glyphs(hwnd, glyphs, icon_font);
        let changed =
            self.tab_icons.is_some() || next.is_some() || self.tab_icon_indices != indices;
        self.tab_icon_indices = indices;
        if self.tab_icons.is_some() || next.is_some() {
            let himl = next.as_ref().map_or(0, Images::handle);
            send(hwnd, TCM_SETIMAGELIST, 0, himl as LPARAM);
            self.tab_icons = next;
        }
        changed
    }

    fn sync_tab_padding(&mut self, hwnd: HWND, dpi: u32) {
        let cx = crate::layout::scale(dpi, 14);
        let cy = crate::layout::scale(dpi, 8);
        if self.tab_padding != Some((cx, cy)) {
            self.tab_padding = Some((cx, cy));
            let packed = ((cy as u32 & 0xffff) << 16) | (cx as u32 & 0xffff);
            send(hwnd, TCM_SETPADDING, 0, packed as LPARAM);
            // The strip applies new padding only when it next measures its
            // items, which re-setting an item's text does (neither the
            // padding message nor `WM_SETFONT` with the same font does).
            if let Some(text) = self.tab_texts.first() {
                let mut title = wide(text);
                Self::set_tab_text(hwnd, 0, &mut title);
            }
        }
    }

    /// Each tab's native item text: its label, plus filler that makes room
    /// for its badge in the font the strip measures and paints with.
    fn tab_texts(&self, hwnd: HWND, dpi: u32, fallback: HFONT) -> Vec<String> {
        let current = send(hwnd, WM_GETFONT, 0, 0) as HFONT;
        let font = if current.is_null() { fallback } else { current };
        let badges: Vec<&str> = self.items.iter().map(|item| item.badge.as_str()).collect();
        let fillers = crate::theme::tab_badge_fillers(hwnd, font, dpi, &badges);
        self.items
            .iter()
            .zip(fillers)
            .map(|(item, filler)| crate::theme::tab_item_text(&item.label, filler))
            .collect()
    }

    fn set_tab_text(hwnd: HWND, index: usize, title: &mut [u16]) -> bool {
        let native = TCITEMW {
            mask: TCIF_TEXT,
            pszText: title.as_mut_ptr(),
            ..TCITEMW::default()
        };
        // The strip copies the item text synchronously.
        send(hwnd, TCM_SETITEMW, index, &native as *const _ as LPARAM) != 0
    }

    /// Re-set the text of every tab whose wanted native text differs from
    /// what the strip holds, which also re-measures the strip.
    fn refresh_tab_texts(&mut self, hwnd: HWND, wanted: Vec<String>) -> Result<()> {
        for (index, text) in wanted.iter().enumerate() {
            if self.tab_texts.get(index) != Some(text)
                && !Self::set_tab_text(hwnd, index, &mut wide(text))
            {
                return Err("could not update a native tab".into());
            }
        }
        self.tab_texts = wanted;
        Ok(())
    }

    /// Re-scale tab icons, padding and badge room after a DPI or font change.
    pub(crate) fn sync_tab_metrics(
        &mut self,
        hwnd: HWND,
        assets: &Path,
        dpi: u32,
        icon_font: Option<HFONT>,
    ) {
        let icons_changed = self.sync_tab_icons(hwnd, assets, dpi, icon_font);
        if icons_changed && self.tab_icons.is_some() {
            for index in 0..self.items.len() {
                let native = TCITEMW {
                    mask: TCIF_IMAGE,
                    iImage: self.tab_icon_indices.get(index).copied().unwrap_or(-1),
                    ..TCITEMW::default()
                };
                send(hwnd, TCM_SETITEMW, index, &native as *const _ as LPARAM);
            }
        }
        self.sync_tab_padding(hwnd, dpi);
        let wanted = self.tab_texts(hwnd, dpi, std::ptr::null_mut());
        // A failed retitle leaves the strip as it was until the next sync.
        let _ = self.refresh_tab_texts(hwnd, wanted);
    }

    fn sync_tabs(
        &mut self,
        hwnd: HWND,
        edits: &[Edit],
        assets: &Path,
        dpi: u32,
        font: HFONT,
        icon_font: Option<HFONT>,
    ) -> Result<()> {
        let icons_changed = self.sync_tab_icons(hwnd, assets, dpi, icon_font);
        let mut touched = HashSet::new();
        let has_icons = self.tab_icons.is_some();
        let wanted = self.tab_texts(hwnd, dpi, font);
        // Installing the same subclass again only refreshes it.
        // SAFETY: The strip is live on this UI thread.
        unsafe { SetWindowSubclass(hwnd, Some(plain_tab_text), 0x7478, 0) };
        for &edit in edits {
            let (message, index) = match edit {
                Edit::Clear => {
                    if send(hwnd, TCM_DELETEALLITEMS, 0, 0) == 0 {
                        return Err("could not clear the native tabs".into());
                    }
                    self.tab_texts.clear();
                    continue;
                }
                Edit::Delete(index) => {
                    if send(hwnd, TCM_DELETEITEM, index, 0) == 0 {
                        return Err("could not remove a native tab".into());
                    }
                    self.tab_texts.remove(index);
                    continue;
                }
                Edit::Insert(index) => (TCM_INSERTITEMW, index),
                Edit::Relabel(index) => (TCM_SETITEMW, index),
            };
            let mut title = wide(&wanted[index]);
            let native = TCITEMW {
                mask: TCIF_TEXT | if has_icons { TCIF_IMAGE } else { 0 },
                pszText: title.as_mut_ptr(),
                iImage: self.tab_icon_indices.get(index).copied().unwrap_or(-1),
                ..TCITEMW::default()
            };
            // The tab strip copies the item text synchronously.
            let result = send(hwnd, message, index, &native as *const _ as LPARAM);
            if (message == TCM_INSERTITEMW && result < 0)
                || (message == TCM_SETITEMW && result == 0)
            {
                return Err("could not update a native tab".into());
            }
            if message == TCM_INSERTITEMW {
                self.tab_texts.insert(index, wanted[index].clone());
            } else {
                self.tab_texts[index].clone_from(&wanted[index]);
            }
            touched.insert(index);
        }
        if icons_changed && has_icons {
            for index in 0..self.items.len() {
                if touched.contains(&index) {
                    continue;
                }
                let native = TCITEMW {
                    mask: TCIF_IMAGE,
                    iImage: self.tab_icon_indices.get(index).copied().unwrap_or(-1),
                    ..TCITEMW::default()
                };
                send(hwnd, TCM_SETITEMW, index, &native as *const _ as LPARAM);
            }
        }
        self.sync_tab_padding(hwnd, dpi);
        // A badge or font change alters the filler of tabs no edit touched.
        self.refresh_tab_texts(hwnd, wanted)?;
        let names = self
            .items
            .iter()
            .map(|item| (item.label.clone(), item.badge.clone()))
            .collect();
        crate::accessibility::ItemNames::annotate(hwnd, names, &mut self.tab_names);
        let badges: Vec<String> = self.items.iter().map(|item| item.badge.clone()).collect();
        crate::theme::set_tab_badges(hwnd, badges);
        Ok(())
    }

    /// Create the radios once, then relabel, enable or disable only the
    /// radios whose label or availability changed. Their keys and order
    /// are fixed for the lifetime of the group.
    fn sync_radios(
        &mut self,
        group: HWND,
        font: HFONT,
        before: Option<Vec<Choice>>,
        group_enabled: bool,
    ) -> Result<()> {
        let Some(before) = before else {
            // The group owns its radio children. Forward the command while
            // retaining the originating child HWND.
            // SAFETY: This is a live group on this UI thread.
            if unsafe { SetWindowSubclass(group, Some(forward_radio_command), 1, 0) } == 0 {
                return Err("could not attach the radio group adapter".into());
            }
            for (index, item) in self.items.iter().enumerate() {
                let style = BS_AUTORADIOBUTTON as u32 | if index == 0 { WS_GROUP } else { 0 };
                let radio = crate::win32::child(group, font, 0, w!("BUTTON"), style)?;
                let label = wide(&escape_mnemonic(&item.label));
                // This child belongs to group and copies the label.
                crate::native::set_text(radio, &label);
                // A new radio starts enabled.
                let enabled = group_enabled && item.enabled;
                if !enabled {
                    crate::native::enable(radio, false);
                }
                self.radios.push(radio);
                self.radio_enabled.push(enabled);
            }
            return Ok(());
        };
        if before.len() != self.items.len()
            || before
                .iter()
                .zip(&self.items)
                .any(|(old, new)| old.key != new.key)
        {
            return Err("radio keys are static for the lifetime of their group".into());
        }
        // SAFETY: Read this thread's focus window.
        let focus = unsafe { GetFocus() };
        let mut stranded = false;
        for (index, (old, new)) in before.iter().zip(&self.items).enumerate() {
            let radio = self.radios[index];
            if old.label != new.label {
                // This child belongs to group and copies the label.
                crate::native::set_text(radio, &wide(&escape_mnemonic(&new.label)));
            }
            let enabled = group_enabled && new.enabled;
            if self.radio_enabled[index] != enabled {
                stranded |= !enabled && radio == focus;
                crate::native::enable(radio, enabled);
                self.radio_enabled[index] = enabled;
            }
        }
        if stranded {
            // A disabled window keeps focus but takes no keys. Move it to the
            // checked radio while that one is enabled, else to the group's
            // parent. Never to an unchecked auto radio, which would check
            // itself on focus and change the selection.
            let checked = self
                .selected
                .filter(|&index| self.radio_enabled.get(index) == Some(&true))
                .map(|index| self.radios[index]);
            // SAFETY: The group and its radios are live on this UI thread.
            unsafe { SetFocus(checked.unwrap_or_else(|| GetParent(group))) };
        }
        Ok(())
    }

    pub(crate) fn count(&self) -> usize {
        self.items.len()
    }

    pub(crate) fn radios(&self) -> &[HWND] {
        &self.radios
    }

    pub(crate) fn font(&self, font: HFONT) {
        for &radio in &self.radios {
            // SAFETY: Each radio is a live child of its group.
            crate::native::set_font(radio, font, false);
        }
    }

    pub(crate) fn arrange(&self, width: i32, row_height: i32, inset: i32) {
        let mut after = HWND_TOP;
        for (index, &radio) in self.radios.iter().enumerate() {
            crate::view::position(
                radio,
                after,
                inset,
                (index as i32 + 1) * row_height,
                (width - 2 * inset).max(1),
                row_height,
            );
            after = radio;
        }
    }

    pub(crate) fn restore(&self, hwnd: HWND, kind: Control) {
        if kind == Control::RadioGroup {
            // Tab reaches the checked radio, or the first enabled one while
            // the checked radio is disabled.
            let enabled = |index: &usize| self.radio_enabled.get(*index) == Some(&true);
            let stop = self
                .selected
                .filter(enabled)
                .or_else(|| (0..self.radios.len()).find(enabled));
            for (index, &radio) in self.radios.iter().enumerate() {
                let checked = self.selected == Some(index);
                // SAFETY: These live child controls share a parent and UI thread.
                unsafe {
                    let state = if checked { BST_CHECKED } else { BST_UNCHECKED };
                    if SendMessageW(radio, BM_GETCHECK, 0, 0) != state as isize {
                        crate::native::send_repaint(radio, BM_SETCHECK, usize::from(checked), 0);
                    }
                    let style = GetWindowLongPtrW(radio, GWL_STYLE);
                    let desired = if stop == Some(index) {
                        style | WS_TABSTOP as isize
                    } else {
                        style & !(WS_TABSTOP as isize)
                    };
                    if style != desired {
                        SetWindowLongPtrW(radio, GWL_STYLE, desired);
                    }
                }
            }
        } else {
            let (get_selected, set_selected) = selection_messages(kind);
            let selected = self.selected.unwrap_or(usize::MAX);
            if send(hwnd, get_selected, 0, 0) as usize != selected {
                // A tab control repaints itself inside TCM_SETCURSEL, a
                // paint inside the sync. Held by the sync, it is left
                // invalid (see `native::defer_paints`) and paints once,
                // from WM_PAINT, after the sync.
                if kind == Control::Tabs {
                    crate::native::hold_redraw(hwnd);
                    send(hwnd, set_selected, selected, 0);
                } else if kind == Control::ComboBox {
                    // `ComboBox` calls `UpdateWindow` inside `CB_SETCURSEL`.
                    crate::native::defer_paints_during(hwnd, || {
                        send(hwnd, set_selected, selected, 0);
                    });
                } else {
                    send(hwnd, set_selected, selected, 0);
                }
            }
        }
    }

    pub(crate) fn changed(
        &mut self,
        hwnd: HWND,
        kind: Control,
        origin: HWND,
        code: u32,
    ) -> Option<String> {
        let selected = match (kind, code) {
            (Control::ComboBox, CBN_DROPDOWN) => {
                self.dropdown_open = true;
                return None;
            }
            (Control::ComboBox, CBN_CLOSEUP | CBN_SELENDCANCEL) => {
                self.dropdown_open = false;
                self.restore(hwnd, kind);
                return None;
            }
            (Control::ComboBox, CBN_SELCHANGE) if !self.dropdown_open => self.current(hwnd, kind),
            (Control::ComboBox, CBN_SELENDOK) if self.dropdown_open => self.current(hwnd, kind),
            (Control::ListBox, LBN_SELCHANGE) => self.current(hwnd, kind),
            (Control::Tabs, TCN_SELCHANGE) if origin == hwnd => Some(self.current(hwnd, kind)?),
            (Control::RadioGroup, BN_CLICKED) => {
                self.radios.iter().position(|&radio| radio == origin)
            }
            _ => return None,
        };
        if selected == self.selected {
            return None;
        }
        Some(self.key(selected).to_owned())
    }

    pub(crate) fn selected_key(&self, hwnd: HWND, kind: Control) -> &str {
        self.key(self.current(hwnd, kind))
    }

    fn key(&self, index: Option<usize>) -> &str {
        index
            .and_then(|index| self.items.get(index))
            .map_or("", |item| item.key.as_str())
    }

    fn current(&self, hwnd: HWND, kind: Control) -> Option<usize> {
        if kind == Control::RadioGroup {
            return self.radios.iter().position(|&radio| {
                // SAFETY: The radio belongs to this group.
                unsafe { SendMessageW(radio, BM_GETCHECK, 0, 0) == BST_CHECKED as isize }
            });
        }
        let index = send(hwnd, selection_messages(kind).0, 0, 0);
        usize::try_from(index)
            .ok()
            .filter(|&index| index < self.items.len())
    }

    pub(crate) fn propose(&self, hwnd: HWND, kind: Control, key: &str) -> Result<(HWND, u32)> {
        let selected = if key.is_empty() && matches!(kind, Control::ComboBox | Control::ListBox) {
            None
        } else {
            Some(
                self.positions
                    .get(key)
                    .copied()
                    .ok_or_else(|| format!("no option has key {key:?}"))?,
            )
        };
        if kind == Control::RadioGroup {
            let index = selected.unwrap();
            if !self.radio_enabled[index] {
                return Err(format!("the radio with key {key:?} is disabled"));
            }
            return Ok((self.radios[index], BN_CLICKED));
        }
        // -1 removes the list's selection.
        send(
            hwnd,
            selection_messages(kind).1,
            selected.unwrap_or(usize::MAX),
            0,
        );
        let code = match kind {
            Control::ComboBox => CBN_SELCHANGE,
            Control::ListBox => LBN_SELCHANGE,
            Control::Tabs => TCN_SELCHANGE,
            _ => unreachable!("only index controls propose a native index"),
        };
        Ok((hwnd, code))
    }
}

/// Send a message to an option list or tab strip, counting item edits
/// apart from queries.
fn send(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let op = match message {
        CB_INSERTSTRING | LB_INSERTSTRING | TCM_INSERTITEMW => Op::ChoiceInsert,
        CB_DELETESTRING | LB_DELETESTRING | CB_RESETCONTENT | LB_RESETCONTENT | TCM_DELETEITEM
        | TCM_DELETEALLITEMS => Op::ChoiceDelete,
        TCM_SETITEMW => Op::ChoiceSet,
        _ => Op::ChoiceMessage,
    };
    crate::native::send(op, hwnd, message, wparam, lparam)
}

fn selection_messages(kind: Control) -> (u32, u32) {
    if kind == Control::Tabs {
        return (TCM_GETCURSEL, TCM_SETCURSEL);
    }
    let messages = Messages::of(kind);
    (messages.get_selected, messages.set_selected)
}

fn required_tab_selection(items: &[Choice], selected: Option<usize>) -> Result<()> {
    if items.is_empty() {
        return Err("a tab strip needs at least one tab".into());
    }
    if selected.is_none() {
        return Err("a tab strip needs a selected key from its tabs".into());
    }
    Ok(())
}

/// One native change to an option list or tab strip, at the live index.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Edit {
    /// Remove every item.
    Clear,
    Delete(usize),
    /// Insert the new item at this index.
    Insert(usize),
    /// Give the item at this index the new item's label (tabs only).
    Relabel(usize),
}

/// The fewest native edits, one message each, that turn `old` into `new`.
/// Items that kept their key (and, unless `relabel`, their label) and
/// their relative order stay; everything else is deleted from the end and
/// inserted in order. Clearing and inserting everything wins when fewer.
fn edits(old: &[Choice], new: &[Choice], relabel: bool) -> Vec<Edit> {
    let edits = edits_within(old, new, relabel);
    let rebuild = usize::from(!old.is_empty()) + new.len();
    if edits.len() > rebuild {
        let clear = (!old.is_empty()).then_some(Edit::Clear);
        return clear
            .into_iter()
            .chain((0..new.len()).map(Edit::Insert))
            .collect();
    }
    edits
}

/// The edits that keep a longest ordered run of items and replace the
/// rest, without clearing, so they also serve a range of a longer list.
fn edits_within(old: &[Choice], new: &[Choice], relabel: bool) -> Vec<Edit> {
    let positions: HashMap<_, _> = new
        .iter()
        .enumerate()
        .map(|(index, item)| (item.key.as_str(), index))
        .collect();
    let kept = crate::controls::list_view::increasing(old.iter().enumerate().filter_map(
        |(index, item)| {
            let &at = positions.get(item.key.as_str())?;
            (relabel || new[at].label == item.label).then_some((index, at))
        },
    ));
    let mut source = vec![None; new.len()];
    let mut stays = vec![false; old.len()];
    for &(before, after) in &kept {
        source[after] = Some(before);
        stays[before] = true;
    }
    let mut edits: Vec<_> = (0..old.len())
        .rev()
        .filter(|&index| !stays[index])
        .map(Edit::Delete)
        .collect();
    for (index, item) in new.iter().enumerate() {
        match source[index] {
            Some(before) if old[before].label != item.label => edits.push(Edit::Relabel(index)),
            Some(_) => {}
            None => edits.push(Edit::Insert(index)),
        }
    }
    edits
}

/// The option elements under `owner` and their options, in order. Each
/// node visited counts as a `collection-scan`, and each option read as a
/// `choice-read`.
fn options(tree: &Tree, owner: Key, kind: Control) -> Result<(Vec<Key>, Vec<Choice>)> {
    let flat = flatten(tree, owner, kind)?;
    let mut keys = BTreeSet::new();
    let mut items = Vec::with_capacity(flat.len());
    for &key in &flat {
        let item = read_choice(tree, key)?;
        if !keys.insert(item.key.clone()) {
            return Err(format!("duplicate choice key {:?}", item.key));
        }
        items.push(item);
    }
    Ok((flat, items))
}

/// The option elements under `owner`, in order, past the containers
/// around them and, in a tab strip, its page.
fn flatten(tree: &Tree, owner: Key, kind: Control) -> Result<Vec<Key>> {
    let mut keys = Vec::new();
    let mut pending: Vec<_> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child) = pending.pop() {
        crate::work::count(Op::CollectionScan);
        match classify(tree, child, kind)? {
            Class::Item => keys.push(child),
            Class::Container => pending.extend(tree.node(child).children.iter().rev()),
            Class::Skip => {}
        }
    }
    Ok(keys)
}

/// What a node under a choice control is: an option, a container that
/// may hold options, or a tab strip's page.
fn classify(tree: &Tree, key: Key, kind: Control) -> Result<Class> {
    match &tree.node(key).kind {
        Kind::Element(tag) if tag == "ui-choice" => Ok(Class::Item),
        Kind::Element(tag) if kind == Control::Tabs && tag == "ui-tab-panel" => Ok(Class::Skip),
        Kind::Element(tag) if tag.is_empty() => Ok(Class::Container),
        Kind::Element(tag) => Err(format!("unexpected {tag:?} under a choice control")),
        _ => Ok(Class::Container),
    }
}

/// Read one option element.
fn read_choice(tree: &Tree, key: Key) -> Result<Choice> {
    crate::work::count(Op::ChoiceRead);
    let node = tree.node(key);
    let key = node
        .attr("key")
        .filter(|key| !key.is_empty())
        .ok_or("choice key must not be empty")?;
    Ok(Choice {
        key: key.into(),
        label: node.attr("label").unwrap_or("").into(),
        enabled: node.attr("enabled").is_none_or(crate::wire::enabled_flag),
        badge: node.attr("badge").unwrap_or("").into(),
        icon: node.attr("command-icon").unwrap_or("").into(),
    })
}

/// Hand every reader of a tab's text (UI Automation and MSAA proxies,
/// snapshots) the label alone. The strip measures its items internally
/// from the full text, badge filler included, without asking for it.
unsafe extern "system" fn plain_tab_text(
    tab: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Comctl32 dispatches this callback for the installed strip only;
    // a reader's TCITEMW and its text buffer stay valid for the call.
    unsafe {
        if message == WM_NCDESTROY {
            RemoveWindowSubclass(tab, Some(plain_tab_text), id);
            return DefSubclassProc(tab, message, wparam, lparam);
        }
        let result = DefSubclassProc(tab, message, wparam, lparam);
        if message == TCM_GETITEMW && result != 0 && lparam != 0 {
            let item = &*(lparam as *const TCITEMW);
            if item.mask & TCIF_TEXT != 0 && !item.pszText.is_null() && item.cchTextMax > 0 {
                let text = std::slice::from_raw_parts_mut(item.pszText, item.cchTextMax as usize);
                let len = text
                    .iter()
                    .position(|&unit| unit == 0)
                    .unwrap_or(text.len());
                let label = crate::theme::tab_item_label(&text[..len]).len();
                if label < len {
                    text[label] = 0;
                }
            }
        }
        result
    }
}

unsafe extern "system" fn forward_radio_command(
    group: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Comctl32 dispatches this callback for the installed group only.
    unsafe {
        if message == WM_NCDESTROY {
            RemoveWindowSubclass(group, Some(forward_radio_command), id);
            return DefSubclassProc(group, message, wparam, lparam);
        }
        if message == WM_COMMAND && lparam != 0 {
            return SendMessageW(GetParent(group), message, wparam, lparam);
        }
        if let Some(result) = crate::theme::ctl_color(message, wparam, lparam) {
            return result;
        }
        if message == WM_NOTIFY
            && lparam != 0
            && (*(lparam as *const NMHDR)).code == NM_CUSTOMDRAW
            && let Some(result) = crate::theme::custom_draw(lparam)
        {
            return result;
        }
        DefSubclassProc(group, message, wparam, lparam)
    }
}

#[cfg(test)]
mod tests {
    use super::{
        Choice, Choices, Control, Edit, TCN_SELCHANGE, edits, options, required_tab_selection,
    };
    use crate::wire::{ROOT, Reader, Tree, put_str};
    use std::collections::BTreeSet;
    use std::ffi::c_void;
    use std::ptr::{dangling_mut, null_mut};

    #[test]
    fn tab_selection_requires_options_and_one_of_their_keys() {
        assert_eq!(
            required_tab_selection(&[], None).unwrap_err(),
            "a tab strip needs at least one tab"
        );
        let items = [Choice {
            key: "preview".into(),
            label: "Preview".into(),
            enabled: true,
            badge: String::new(),
            icon: String::new(),
        }];
        assert_eq!(
            required_tab_selection(&items, None).unwrap_err(),
            "a tab strip needs a selected key from its tabs"
        );
        assert!(required_tab_selection(&items, Some(0)).is_ok());
    }

    #[test]
    fn tab_metadata_rejects_duplicate_keys() {
        let mut tree = Tree::new();
        for id in [1_u32, 2] {
            let mut element = Vec::from(id.to_le_bytes());
            element.extend_from_slice(&[0; 8]);
            wire_name(&mut element, "ui-choice");
            element.push(0);
            assert!(tree.command(8, &mut Reader::new(&element)).unwrap());

            let mut key = Vec::from(id.to_le_bytes());
            wire_name(&mut key, "key");
            key.push(1);
            put_str(&mut key, "preview");
            assert!(tree.command(9, &mut Reader::new(&key)).unwrap());
        }
        assert_eq!(
            options(&tree, ROOT, Control::Tabs).err().unwrap(),
            "duplicate choice key \"preview\""
        );
    }

    #[test]
    fn stale_tab_notification_cannot_change_a_different_strip() {
        let mut choices = Choices::default();
        assert_eq!(
            choices.changed(
                null_mut(),
                Control::Tabs,
                dangling_mut::<c_void>(),
                TCN_SELCHANGE
            ),
            None
        );
    }

    fn wire_name(bytes: &mut Vec<u8>, name: &str) {
        bytes.push(0);
        put_str(bytes, "");
        put_str(bytes, name);
    }

    fn choice(key: usize, label: &str) -> Choice {
        Choice {
            key: key.to_string(),
            label: label.into(),
            enabled: true,
            badge: String::new(),
            icon: String::new(),
        }
    }

    /// Apply edits to a model of the native list, checking each index.
    fn apply(old: &[Choice], new: &[Choice], edits: &[Edit]) -> Vec<Choice> {
        let mut native = old.to_vec();
        for &edit in edits {
            match edit {
                Edit::Clear => native.clear(),
                Edit::Delete(index) => {
                    assert!(index < native.len());
                    native.remove(index);
                }
                Edit::Insert(index) => {
                    assert!(index <= native.len());
                    native.insert(index, new[index].clone());
                }
                Edit::Relabel(index) => {
                    assert_eq!(native[index].key, new[index].key);
                    native[index].label = new[index].label.clone();
                }
            }
        }
        native
    }

    /// The messages the option list sync sent before data-7.
    fn previous_messages(old: &[Choice], new: &[Choice]) -> usize {
        let mut items = old.to_vec();
        let mut messages = 0;
        let retained: BTreeSet<_> = new.iter().map(|item| item.key.as_str()).collect();
        for index in (0..items.len()).rev() {
            if !retained.contains(items[index].key.as_str()) {
                items.remove(index);
                messages += 1;
            }
        }
        for (index, item) in new.iter().enumerate() {
            if items.get(index) == Some(item) {
                continue;
            }
            if let Some(relative) = items[index..].iter().position(|old| old.key == item.key) {
                items.remove(index + relative);
                messages += 1;
            }
            items.insert(index, item.clone());
            messages += 1;
        }
        messages
    }

    #[test]
    fn moves_and_renames_edit_only_what_changed() {
        let old: Vec<_> = (0..100)
            .map(|key| choice(key, &format!("Option {key}")))
            .collect();
        let mut rotated = old.clone();
        rotated.rotate_left(1);
        assert_eq!(
            edits(&old, &rotated, false),
            [Edit::Delete(0), Edit::Insert(99)]
        );
        assert_eq!(previous_messages(&old, &rotated), 198);
        let mut renamed = old.clone();
        renamed[40].label = "Renamed".into();
        assert_eq!(
            edits(&old, &renamed, false),
            [Edit::Delete(40), Edit::Insert(40)]
        );
        assert_eq!(edits(&old, &renamed, true), [Edit::Relabel(40)]);
        let replaced: Vec<_> = (100..200).map(|key| choice(key, "New")).collect();
        assert_eq!(edits(&old, &replaced, false)[0], Edit::Clear);
        assert!(edits(&old, &old, true).is_empty());
    }

    use crate::oracle::rng::Rng;

    const LABELS: [&str; 4] = ["Alpha", "Beta", "", "Été"];

    /// Distinct keys from a small pool in a random order. Keys found in
    /// `keep` mostly keep their label.
    fn options_from(random: &mut Rng, keep: &[Choice]) -> Vec<Choice> {
        let pool = 1 + random.index(20);
        let mut keys: Vec<usize> = (0..pool).filter(|_| random.index(4) != 0).collect();
        match random.index(4) {
            0 => random.shuffle(&mut keys),
            1 => keys.reverse(),
            2 if !keys.is_empty() => {
                let key = keys.remove(random.index(keys.len()));
                keys.insert(random.index(keys.len() + 1), key);
            }
            _ => {}
        }
        keys.into_iter()
            .map(|key| {
                let old = keep.iter().find(|item| item.key == key.to_string());
                match old {
                    Some(old) if random.index(4) != 0 => old.clone(),
                    _ => choice(key, LABELS[random.index(LABELS.len())]),
                }
            })
            .collect()
    }

    // The model test for data-7: any old -> new option list reaches the
    // same native items as a rebuild (clear, then insert every option),
    // never with more messages than that rebuild or the sync it replaced.
    #[test]
    fn random_option_changes_match_a_rebuild_with_fewer_messages() {
        let mut random = Rng::seeded(0xD1B5_4A32_D192_ED03);
        let (mut cleared, mut relabelled, mut cheaper) = (0, 0, 0);
        for _ in 0..20_000 {
            let old = options_from(&mut random, &[]);
            let new = options_from(&mut random, &old);
            for relabel in [false, true] {
                let plan = edits(&old, &new, relabel);
                assert_eq!(apply(&old, &new, &plan), new, "{plan:?}");
                let rebuild = usize::from(!old.is_empty()) + new.len();
                assert!(plan.len() <= rebuild, "{plan:?}");
                // The old option list sync, and the old tab strip rebuild.
                let before = if relabel {
                    if old == new { 0 } else { rebuild }
                } else {
                    previous_messages(&old, &new)
                };
                assert!(plan.len() <= before, "{plan:?}");
                cheaper += usize::from(plan.len() < before);
                cleared += usize::from(plan.first() == Some(&Edit::Clear));
                relabelled += usize::from(plan.iter().any(|edit| matches!(edit, Edit::Relabel(_))));
            }
        }
        eprintln!("{cleared} cleared, {relabelled} relabelled tabs, {cheaper} cheaper than before");
        assert!(cleared > 1000 && relabelled > 1000 && cheaper > 5000);
    }
}
