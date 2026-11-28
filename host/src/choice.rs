//! Native projection of stable choice keys onto control-local indexes.

use crate::Result;
use crate::view::{Control, wide};
use crate::wire::{Key, Kind, Tree};
use crate::work::Op;
use std::collections::{BTreeSet, HashMap};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::HFONT;
use windows_sys::Win32::UI::Controls::{
    BST_CHECKED, NM_CUSTOMDRAW, NMHDR, TCIF_TEXT, TCITEMW, TCM_DELETEALLITEMS, TCM_DELETEITEM,
    TCM_GETCURSEL, TCM_INSERTITEMW, TCM_SETCURSEL, TCM_SETITEMW, TCN_SELCHANGE,
};
use windows_sys::Win32::UI::Shell::{DefSubclassProc, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

#[derive(Clone, Debug, PartialEq, Eq)]
struct Choice {
    key: String,
    label: String,
}

#[derive(Default)]
pub(crate) struct Choices {
    items: Vec<Choice>,
    radios: Vec<HWND>,
    selected: Option<usize>,
    dropdown_open: bool,
    /// The subtree stamp `items` and `selected` were read from.
    stamp: Option<u64>,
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

impl Choices {
    pub(crate) fn sync(
        &mut self,
        hwnd: HWND,
        font: HFONT,
        kind: Control,
        tree: &Tree,
        owner: Key,
    ) -> Result<()> {
        // A tab strip's page content is synced as its own subtree.
        let skip = (kind == Control::Tabs).then_some("ui-tab-panel");
        let stamp = crate::list_view::stamp(tree, owner, &[], skip);
        if self.stamp == Some(stamp) {
            return Ok(());
        }
        self.stamp = None;
        let items = options(tree, owner, kind)?;
        let requested = tree.node(owner).attr("selected").unwrap_or("");
        let selected = items.iter().position(|item| item.key == requested);
        let mut top = None;
        let controlled_changed = self.items != items || self.selected != selected;
        match kind {
            Control::RadioGroup => {
                if selected.is_none() {
                    return Err("a radio group needs a selected key from its options".into());
                }
                self.sync_radios(hwnd, font, &items)?;
            }
            Control::Tabs => {
                required_tab_selection(&items, selected)?;
                if self.items != items {
                    self.sync_tabs(hwnd, &items)?;
                }
            }
            _ if self.items != items => top = self.sync_options(hwnd, kind, &items)?,
            _ => {}
        }
        self.items = items;
        self.selected = selected;
        if controlled_changed || !self.dropdown_open {
            self.restore(hwnd, kind);
        }
        if let Some(top) = top {
            send(hwnd, Messages::of(kind).set_top, top, 0);
        }
        self.stamp = Some(stamp);
        Ok(())
    }

    fn sync_options(
        &mut self,
        hwnd: HWND,
        kind: Control,
        items: &[Choice],
    ) -> Result<Option<usize>> {
        let messages = Messages::of(kind);
        let old_top = usize::try_from(send(hwnd, messages.get_top, 0, 0)).ok();
        let positions: HashMap<_, _> = items
            .iter()
            .enumerate()
            .map(|(index, item)| (item.key.as_str(), index))
            .collect();
        let anchor = old_top.and_then(|top| {
            self.items
                .get(top..)?
                .iter()
                .find_map(|old| positions.get(old.key.as_str()).copied())
        });
        // Option lists cannot relabel an item in place.
        for edit in edits(&self.items, items, false) {
            match edit {
                Edit::Delete(index) => {
                    if send(hwnd, messages.delete, index, 0) < 0 {
                        return Err("could not remove a native choice".into());
                    }
                }
                Edit::Insert(index) => {
                    let label = wide(&items[index].label);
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
        Ok(anchor)
    }

    fn sync_tabs(&self, hwnd: HWND, items: &[Choice]) -> Result<()> {
        for edit in edits(&self.items, items, true) {
            let (message, index) = match edit {
                Edit::Clear => {
                    if send(hwnd, TCM_DELETEALLITEMS, 0, 0) == 0 {
                        return Err("could not clear the native tabs".into());
                    }
                    continue;
                }
                Edit::Delete(index) => {
                    if send(hwnd, TCM_DELETEITEM, index, 0) == 0 {
                        return Err("could not remove a native tab".into());
                    }
                    continue;
                }
                Edit::Insert(index) => (TCM_INSERTITEMW, index),
                Edit::Relabel(index) => (TCM_SETITEMW, index),
            };
            let mut title = wide(&items[index].label);
            let native = TCITEMW {
                mask: TCIF_TEXT,
                pszText: title.as_mut_ptr(),
                ..TCITEMW::default()
            };
            // The tab strip copies the item text synchronously.
            let result = send(hwnd, message, index, &native as *const _ as LPARAM);
            if (message == TCM_INSERTITEMW && result < 0)
                || (message == TCM_SETITEMW && result == 0)
            {
                return Err("could not update a native tab".into());
            }
        }
        Ok(())
    }

    fn sync_radios(&mut self, group: HWND, font: HFONT, items: &[Choice]) -> Result<()> {
        if self.radios.is_empty() {
            // The group owns its radio children. Forward the command while
            // retaining the originating child HWND.
            // SAFETY: This is a live group on this UI thread.
            if unsafe { SetWindowSubclass(group, Some(forward_radio_command), 1, 0) } == 0 {
                return Err("could not attach the radio group adapter".into());
            }
            for (index, item) in items.iter().enumerate() {
                let style = BS_AUTORADIOBUTTON as u32 | if index == 0 { WS_GROUP } else { 0 };
                let radio = crate::view::child(group, font, 0, w!("BUTTON"), style)?;
                let label = wide(&item.label);
                // This child belongs to group and copies the label.
                crate::native::set_text(radio, &label);
                self.radios.push(radio);
            }
        } else if self.items != items {
            return Err("radio choices are static for the lifetime of their group".into());
        }
        Ok(())
    }

    pub(crate) fn count(&self) -> usize {
        self.items.len()
    }

    pub(crate) fn radios(&self) -> &[HWND] {
        &self.radios
    }

    pub(crate) fn contains_radio(&self, hwnd: HWND) -> bool {
        self.radios.contains(&hwnd)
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
            for (index, &radio) in self.radios.iter().enumerate() {
                let checked = self.selected == Some(index);
                // SAFETY: These live child controls share a parent and UI thread.
                unsafe {
                    crate::native::send_repaint(radio, BM_SETCHECK, usize::from(checked), 0);
                    let style = GetWindowLongPtrW(radio, GWL_STYLE);
                    let desired = if checked {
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
                send(hwnd, set_selected, selected, 0);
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
                self.items
                    .iter()
                    .position(|item| item.key == key)
                    .ok_or_else(|| format!("no option has key {key:?}"))?,
            )
        };
        if kind == Control::RadioGroup {
            return Ok((self.radios[selected.unwrap()], BN_CLICKED));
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
    let positions: HashMap<_, _> = new
        .iter()
        .enumerate()
        .map(|(index, item)| (item.key.as_str(), index))
        .collect();
    let kept = crate::list_view::increasing(old.iter().enumerate().filter_map(|(index, item)| {
        let &at = positions.get(item.key.as_str())?;
        (relabel || new[at].label == item.label).then_some((index, at))
    }));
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

fn options(tree: &Tree, owner: Key, kind: Control) -> Result<Vec<Choice>> {
    let mut items = Vec::new();
    let mut keys = BTreeSet::new();
    let mut pending: Vec<_> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child) = pending.pop() {
        let node = tree.node(child);
        match &node.kind {
            Kind::Element(tag) if tag == "ui-choice" => {
                crate::work::count(Op::ChoiceRead);
                let key = node
                    .attr("key")
                    .filter(|key| !key.is_empty())
                    .ok_or("choice key must not be empty")?;
                if !keys.insert(key) {
                    return Err(format!("duplicate choice key {key:?}"));
                }
                items.push(Choice {
                    key: key.into(),
                    label: node.attr("label").unwrap_or("").into(),
                });
            }
            Kind::Element(tag) if kind == Control::Tabs && tag == "ui-tab-panel" => {}
            Kind::Element(tag) if tag.is_empty() => pending.extend(node.children.iter().rev()),
            Kind::Element(tag) => return Err(format!("unexpected {tag:?} under a choice control")),
            _ => pending.extend(node.children.iter().rev()),
        }
    }
    Ok(items)
}

unsafe extern "system" fn forward_radio_command(
    group: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Comctl32 dispatches this callback for the installed group only.
    unsafe {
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

    /// xorshift64*, enough to vary the model test cases reproducibly.
    struct Random(u64);

    impl Random {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 >> 12;
            self.0 ^= self.0 << 25;
            self.0 ^= self.0 >> 27;
            self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }

        fn below(&mut self, n: usize) -> usize {
            (self.next() % n as u64) as usize
        }
    }

    const LABELS: [&str; 4] = ["Alpha", "Beta", "", "Été"];

    /// Distinct keys from a small pool in a random order. Keys found in
    /// `keep` mostly keep their label.
    fn options_from(random: &mut Random, keep: &[Choice]) -> Vec<Choice> {
        let pool = 1 + random.below(20);
        let mut keys: Vec<usize> = (0..pool).filter(|_| random.below(4) != 0).collect();
        match random.below(4) {
            0 => {
                for index in (1..keys.len()).rev() {
                    keys.swap(index, random.below(index + 1));
                }
            }
            1 => keys.reverse(),
            2 if !keys.is_empty() => {
                let key = keys.remove(random.below(keys.len()));
                keys.insert(random.below(keys.len() + 1), key);
            }
            _ => {}
        }
        keys.into_iter()
            .map(|key| {
                let old = keep.iter().find(|item| item.key == key.to_string());
                match old {
                    Some(old) if random.below(4) != 0 => old.clone(),
                    _ => choice(key, LABELS[random.below(LABELS.len())]),
                }
            })
            .collect()
    }

    // The model test for data-7: any old -> new option list reaches the
    // same native items as a rebuild (clear, then insert every option),
    // never with more messages than that rebuild or the sync it replaced.
    #[test]
    fn random_option_changes_match_a_rebuild_with_fewer_messages() {
        let mut random = Random(0xD1B5_4A32_D192_ED03);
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
