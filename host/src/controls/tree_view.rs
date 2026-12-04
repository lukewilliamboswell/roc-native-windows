//! Project controlled tree state into the Win32 common control.

use super::collection::{self, Class, Delta, Items, Splice, common_ends};
use super::command_icon::{CommandIconSpec, Images, parse_command_icon};
use crate::Result;
use crate::controls::tree_model::{MAX_NODES, TreeItem, TreeModel};
use crate::win32::wide;
use crate::wire::{Key, Kind, Tree};
use crate::work::Op;
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::path::Path;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::HFONT;
use windows_sys::Win32::UI::Controls::*;

pub(crate) enum TreeIntent {
    Select(String),
    Expand { key: String, expanded: bool },
}

impl TreeIntent {
    pub(crate) fn event(self) -> (&'static str, String) {
        match self {
            Self::Select(key) => ("change", key),
            Self::Expand { key, expanded } => ("expand", format!("{}{key}", u8::from(expanded))),
        }
    }
}

#[derive(Default)]
pub(crate) struct TreeProjection {
    model: TreeModel,
    handles: BTreeMap<String, HTREEITEM>,
    keys: BTreeMap<HTREEITEM, String>,
    selected: String,
    collapsing: bool,
    pending: VecDeque<TreeIntent>,
    /// The tree node elements in wire order, the items read from them, and
    /// each element's index, so a change reads only the nodes it touched.
    flat: Vec<Key>,
    items: Vec<TreeItem>,
    at: HashMap<Key, usize>,
    /// Whether the model is the tree's as of the last sync.
    current: bool,
    /// The image list behind node icons, while any node has one.
    icons: Option<TreeIcons>,
    /// The DPI and icon font the icons were drawn for.
    icon_stamp: (u32, usize),
    /// How many nodes name an icon.
    with_icon: usize,
}

/// What a tree needs to draw node icons.
#[derive(Clone, Copy)]
pub(crate) struct IconContext<'a> {
    pub(crate) assets: &'a Path,
    pub(crate) dpi: u32,
    pub(crate) icon_font: Option<HFONT>,
}

/// A tree's image list. Slot 0 is blank, so a node without an icon draws
/// nothing yet keeps its label aligned with its siblings'. Each distinct
/// icon takes one more slot: an `.ico` asset its image, and a glyph a
/// blank slot the Fluent painter fills from the tree's glyph map.
struct TreeIcons {
    list: Images,
    slots: HashMap<String, i32>,
    glyphs: BTreeMap<i32, char>,
    /// Whether `glyphs` changed since the painter last saw it.
    glyphs_changed: bool,
}

/// Distinct icons a tree's image list holds before it starts over.
const MAX_ICON_SLOTS: usize = 256;

/// What a change below a tree view did to its items.
enum TreeChange {
    /// Labels or expansion changed in place: (index, item) pairs.
    Values(Vec<(usize, TreeItem)>),
    /// Items came, went, moved or changed key or parent.
    Items(Vec<Key>, Vec<TreeItem>),
}

impl TreeProjection {
    /// Project the tree view under `owner`, reading only the nodes `delta`
    /// names when the last sync left the model current (data-8).
    pub(crate) fn sync(
        &mut self,
        hwnd: HWND,
        tree: &Tree,
        owner: Key,
        delta: Option<&Delta>,
        icons: IconContext,
    ) -> Result<()> {
        self.refresh_icons(hwnd, icons);
        let current = std::mem::take(&mut self.current);
        let change = match delta.filter(|_| current) {
            Some(delta) => self.read_changes(tree, owner, delta)?,
            None => {
                let flat = flatten(tree, owner)?;
                let items = flat
                    .iter()
                    .map(|&key| read_item(tree, key))
                    .collect::<Result<_>>()?;
                TreeChange::Items(flat, items)
            }
        };
        let selected = tree.node(owner).attr("selected").unwrap_or("");
        match change {
            TreeChange::Values(values) => self.update_values(hwnd, values, selected, icons)?,
            TreeChange::Items(flat, items) => {
                self.restructure(hwnd, flat, items, selected, icons)?;
            }
        }
        self.settle_icons(hwnd, icons);
        self.current = true;
        Ok(())
    }

    /// Redraw every node icon for a new DPI or icon font, keeping each
    /// node's native item.
    pub(crate) fn refresh_icons(&mut self, hwnd: HWND, context: IconContext) {
        let stamp = (
            context.dpi,
            context.icon_font.map_or(0, |font| font as usize),
        );
        if std::mem::replace(&mut self.icon_stamp, stamp) == stamp {
            return;
        }
        let Some(old) = self.icons.take() else {
            return;
        };
        for key in &self.model.order {
            let icon = &self.model.nodes[key].item.icon;
            if !icon.is_empty() {
                let image = Self::image(&mut self.icons, hwnd, context, icon);
                set_image(hwnd, self.handles[key], image);
            }
        }
        match &mut self.icons {
            // The painter takes the new list's glyph slots, even if none.
            Some(icons) => icons.glyphs_changed = true,
            None => {
                send(hwnd, TVM_SETIMAGELIST, TVSIL_NORMAL as usize, 0);
                crate::theme::set_tree_glyphs(hwnd, BTreeMap::new(), None);
            }
        }
        drop(old);
        self.settle_icons(hwnd, context);
    }

    /// The image list slot that shows `icon`, adding it on first use.
    fn image(icons: &mut Option<TreeIcons>, hwnd: HWND, context: IconContext, icon: &str) -> i32 {
        if icon.is_empty() {
            return 0;
        }
        if icons.is_none() {
            let Some(list) = Images::new(context.dpi, 4) else {
                return 0;
            };
            if list.add_blank() != Some(0) {
                return 0;
            }
            // The tree draws from this list until it is replaced or detached.
            send(hwnd, TVM_SETIMAGELIST, TVSIL_NORMAL as usize, list.handle());
            *icons = Some(TreeIcons {
                list,
                slots: HashMap::new(),
                glyphs: BTreeMap::new(),
                glyphs_changed: false,
            });
        }
        let icons = icons.as_mut().expect("an image list");
        if let Some(&slot) = icons.slots.get(icon) {
            return slot;
        }
        let slot = match parse_command_icon(icon) {
            CommandIconSpec::None => None,
            CommandIconSpec::Asset(path) => icons.list.add(context.assets, path, context.dpi),
            CommandIconSpec::Glyph(glyph) => context
                .icon_font
                .and_then(|_| icons.list.add_blank())
                .inspect(|&slot| {
                    icons.glyphs.insert(slot, glyph);
                    icons.glyphs_changed = true;
                }),
        }
        .unwrap_or(0);
        icons.slots.insert(icon.into(), slot);
        slot
    }

    /// Detach the image list once no node has an icon, start it over when
    /// it has collected too many, and hand new glyphs to the painter.
    fn settle_icons(&mut self, hwnd: HWND, context: IconContext) {
        let Some(icons) = &mut self.icons else {
            return;
        };
        if self.with_icon == 0 {
            send(hwnd, TVM_SETIMAGELIST, TVSIL_NORMAL as usize, 0);
            self.icons = None;
            crate::theme::set_tree_glyphs(hwnd, BTreeMap::new(), None);
            return;
        }
        if icons.slots.len() > MAX_ICON_SLOTS {
            self.icon_stamp = (0, 0);
            self.refresh_icons(hwnd, context);
            return;
        }
        if std::mem::take(&mut icons.glyphs_changed) {
            crate::theme::set_tree_glyphs(hwnd, icons.glyphs.clone(), context.icon_font);
        }
    }

    /// Read the nodes a change touched: items whose attributes changed and,
    /// when a child list changed, the items between those that kept their
    /// place at either end.
    fn read_changes(&self, tree: &Tree, owner: Key, delta: &Delta) -> Result<TreeChange> {
        let mut dirty = BTreeSet::new();
        for key in &delta.changed {
            if let Some(&index) = self.at.get(key) {
                dirty.insert(index);
            }
        }
        if delta.structure.is_empty() {
            let mut values = Vec::with_capacity(dirty.len());
            let mut moved = false;
            for index in dirty {
                let item = read_item(tree, self.flat[index])?;
                let old = &self.items[index];
                moved |= item.key != old.key || item.parent != old.parent;
                values.push((index, item));
            }
            if !moved {
                return Ok(TreeChange::Values(values));
            }
            let mut items = self.items.clone();
            for (index, item) in values {
                items[index] = item;
            }
            return Ok(TreeChange::Items(self.flat.clone(), items));
        }
        let old = &self.flat;
        let items = Items {
            owner,
            old: |index| old[index],
            len: old.len(),
            at: |key| self.at.get(&key).copied(),
            head: None,
            classify: |key| classify(tree, key),
        };
        let Splice {
            start,
            removed,
            keys,
        } = match collection::splice(tree, &items, delta)? {
            Some(splice) => splice,
            None => {
                let flat = flatten(tree, owner)?;
                let (prefix, suffix) = common_ends(old.len(), |at| old[at], &flat);
                Splice {
                    start: prefix,
                    removed: old.len() - prefix - suffix,
                    keys: flat[prefix..flat.len() - suffix].to_vec(),
                }
            }
        };
        let len = old.len() - removed + keys.len();
        if len > MAX_NODES {
            return Err(format!("a tree can have at most {MAX_NODES} nodes"));
        }
        let mut flat = Vec::with_capacity(len);
        let mut items = Vec::with_capacity(len);
        for index in 0..start {
            items.push(self.item_at(tree, &dirty, index)?);
        }
        // A node that kept its element and its attributes is still what
        // it was.
        for &key in &keys {
            items.push(match self.at.get(&key) {
                Some(&index) => self.item_at(tree, &dirty, index)?,
                None => read_item(tree, key)?,
            });
        }
        for index in start + removed..old.len() {
            items.push(self.item_at(tree, &dirty, index)?);
        }
        flat.extend_from_slice(&old[..start]);
        flat.extend(keys);
        flat.extend_from_slice(&old[start + removed..]);
        Ok(TreeChange::Items(flat, items))
    }

    /// The item of the mounted node at `index`, read again if it changed.
    fn item_at(&self, tree: &Tree, dirty: &BTreeSet<usize>, index: usize) -> Result<TreeItem> {
        if dirty.contains(&index) {
            read_item(tree, self.flat[index])
        } else {
            Ok(self.items[index].clone())
        }
    }

    /// Relabel items and restore the expansion of the branches whose
    /// `expanded` changed, touching nothing else.
    fn update_values(
        &mut self,
        hwnd: HWND,
        values: Vec<(usize, TreeItem)>,
        selected: &str,
        icons: IconContext,
    ) -> Result<()> {
        crate::native::defer_paints_during(hwnd, || {
            let mut changed = Vec::new();
            for (index, item) in values {
                item.check()?;
                self.items[index] = item.clone();
                let key = item.key.clone();
                let old = self.model.update(item);
                let node = &self.model.nodes[&key].item;
                self.with_icon = self.with_icon + usize::from(!node.icon.is_empty())
                    - usize::from(!old.icon.is_empty());
                let image = (old.icon != node.icon)
                    .then(|| Self::image(&mut self.icons, hwnd, icons, &node.icon));
                if old.label != node.label || image.is_some() {
                    let mut title = wide(&node.label);
                    let mut native = text_item(self.handles[&key], &mut title);
                    with_image(&mut native, image);
                    // The tree copies this temporary UTF-16 string synchronously.
                    if send(hwnd, TVM_SETITEMW, 0, &mut native as *mut _ as LPARAM) == 0 {
                        return Err("could not update a native tree item".into());
                    }
                }
                if old.expanded != node.expanded && self.model.is_branch(&key) {
                    changed.push(key);
                }
            }
            self.selected = selected.into();
            // Ancestors before descendants, as the full restore walks them.
            changed.sort_by_cached_key(|key| self.model.depth(key));
            self.restore_branches(hwnd, &changed)
        })
    }

    fn restructure(
        &mut self,
        hwnd: HWND,
        flat: Vec<Key>,
        items: Vec<TreeItem>,
        selected: &str,
        icons: IconContext,
    ) -> Result<()> {
        let model = TreeModel::read(items.clone())?;
        self.with_icon = items.iter().filter(|item| !item.icon.is_empty()).count();
        self.at = flat
            .iter()
            .enumerate()
            .map(|(index, &key)| (key, index))
            .collect();
        self.flat = flat;
        self.items = items;
        let retained = model.retained_from(&self.model);
        let structure_changed =
            retained.len() != self.model.nodes.len() || retained.len() != model.nodes.len();
        let first = structure_changed
            .then(|| self.keys.get(&get_item(hwnd, TVGN_FIRSTVISIBLE)).cloned())
            .flatten();
        let bulk_redraw =
            (self.model.nodes.len() - retained.len()) + (model.nodes.len() - retained.len()) > 8;
        struct RedrawGuard(HWND, bool);
        impl Drop for RedrawGuard {
            fn drop(&mut self) {
                if self.1 {
                    crate::native::set_redraw(self.0, true);
                    crate::native::invalidate(self.0, false);
                }
            }
        }
        // Inside a sync, `hold_redraw` keeps a visible tree suspended until
        // arrange finishes and skips a hidden new tree so `WM_SETREDRAW(true)`
        // never shows it before arrange places it.
        let held = bulk_redraw && crate::native::hold_redraw(hwnd);
        let local_redraw = bulk_redraw && !held && crate::native::shown(hwnd);
        let _redraw = RedrawGuard(hwnd, local_redraw);
        if local_redraw {
            crate::native::set_redraw(hwnd, false);
        }

        let changed = crate::native::defer_paints_during(hwnd, || -> Result<BTreeSet<String>> {
            for key in &self.model.order {
                let parent = self.model.nodes[key].item.parent.as_deref();
                if !retained.contains(key.as_str())
                    && parent.is_none_or(|parent| retained.contains(parent))
                {
                    // The item is a live subtree root in the owning native control.
                    if send(hwnd, TVM_DELETEITEM, 0, self.handles[key]) == 0 {
                        return Err("could not remove a native tree item".into());
                    }
                }
            }
            self.handles
                .retain(|key, _| retained.contains(key.as_str()));
            self.keys.retain(|_, key| retained.contains(key.as_str()));

            for key in &model.order {
                let node = &model.nodes[key].item;
                if let Some(&item) = self.handles.get(key) {
                    let old = &self.model.nodes[key].item;
                    let image = (old.icon != node.icon)
                        .then(|| Self::image(&mut self.icons, hwnd, icons, &node.icon));
                    if old.label != node.label || image.is_some() {
                        let mut title = wide(&node.label);
                        let mut native = text_item(item, &mut title);
                        with_image(&mut native, image);
                        // The tree copies this temporary UTF-16 string synchronously.
                        if send(hwnd, TVM_SETITEMW, 0, &mut native as *mut _ as LPARAM) == 0 {
                            return Err("could not update a native tree item".into());
                        }
                    }
                    continue;
                }
                let parent = node
                    .parent
                    .as_ref()
                    .map_or(TVI_ROOT, |parent| self.handles[parent]);
                let after = model
                    .predecessor(key)
                    .map_or(TVI_FIRST, |sibling| self.handles[sibling]);
                let mut title = wide(&node.label);
                let mut item = text_item(0, &mut title);
                // Every item names its slot, so one inserted before the image
                // list existed draws the blank slot rather than the first icon.
                with_image(
                    &mut item,
                    Some(Self::image(&mut self.icons, hwnd, icons, &node.icon)),
                );
                let mut native = TVINSERTSTRUCTW {
                    hParent: parent,
                    hInsertAfter: after,
                    Anonymous: TVINSERTSTRUCTW_0 { item },
                };
                // The parent and predecessor are live, and text is copied synchronously.
                let item = send(hwnd, TVM_INSERTITEMW, 0, &mut native as *mut _ as LPARAM);
                if item == 0 {
                    return Err("could not insert a native tree item".into());
                }
                self.handles.insert(key.clone(), item);
                self.keys.insert(item, key.clone());
            }

            // Only branches that are new, newly branches, or whose expansion
            // changed can differ from the native tree. A rejected native
            // expansion is restored by `restore`, after its event.
            Ok(model
                .order
                .iter()
                .filter(|key| {
                    model.is_branch(key)
                        && (!retained.contains(key.as_str())
                            || !self.model.is_branch(key)
                            || self.model.nodes[*key].item.expanded
                                != model.nodes[*key].item.expanded)
                })
                .cloned()
                .collect())
        })?;
        drop(retained);
        self.model = model;
        self.selected = selected.into();
        crate::native::defer_paints_during(hwnd, || -> Result<()> {
            self.restore_where(hwnd, |key| changed.contains(key))?;
            if let Some(key) = first.filter(|key| self.visible(key)) {
                // This key names a live visible item in this tree.
                send(
                    hwnd,
                    TVM_SELECTITEM,
                    TVGN_FIRSTVISIBLE as usize,
                    self.handles[&key],
                );
            }
            Ok(())
        })?;
        Ok(())
    }

    /// Make every branch's native expansion and the caret match the model.
    pub(crate) fn restore(&self, hwnd: HWND) -> Result<()> {
        self.restore_where(hwnd, |_| true)
    }

    /// Reconcile the caret and at most one touched branch after a user
    /// selection or expand event, avoiding an O(B) scan of every branch.
    pub(crate) fn restore_branch(&self, hwnd: HWND, branch: Option<&str>) -> Result<()> {
        match branch.filter(|key| self.model.is_branch(key)) {
            Some(key) => self.restore_branches(hwnd, &[key]),
            None => self.restore_branches(hwnd, &[] as &[&str]),
        }
    }

    /// Make the native expansion of the branches `check` names, and the
    /// caret, match the model.
    fn restore_where(&self, hwnd: HWND, check: impl Fn(&str) -> bool) -> Result<()> {
        let branches: Vec<&str> = self
            .model
            .order
            .iter()
            .map(String::as_str)
            .filter(|key| self.model.is_branch(key) && check(key))
            .collect();
        self.restore_branches(hwnd, &branches)
    }

    /// Make the native expansion of `branches`, given ancestors first, and
    /// the caret match the model.
    fn restore_branches(&self, hwnd: HWND, branches: &[impl AsRef<str>]) -> Result<()> {
        let branches = || branches.iter().map(AsRef::as_ref);
        for key in branches() {
            if self.model.nodes[key].item.expanded {
                let item = self.handles[key];
                if !is_expanded(hwnd, item) {
                    expand(hwnd, item, true, key)?;
                }
            }
        }

        // Move the caret out of a subtree before collapsing it. Win32 can
        // reveal a selected descendant while moving its native caret.
        let caret = self
            .model
            .visible_ancestor(&self.selected)
            .map_or(0, |key| self.handles[key]);
        if get_item(hwnd, TVGN_CARET) != caret {
            // Zero clears selection, otherwise caret is a visible live item.
            send(hwnd, TVM_SELECTITEM, TVGN_CARET as usize, caret);
        }
        for key in branches().rev() {
            if !self.model.nodes[key].item.expanded {
                let item = self.handles[key];
                if is_expanded(hwnd, item) {
                    expand(hwnd, item, false, key)?;
                }
            }
        }
        Ok(())
    }

    pub(crate) fn capture(&mut self, code: u32, item: HTREEITEM, action: u32) -> bool {
        match code {
            TVN_ITEMEXPANDINGW if action == TVE_COLLAPSE && self.keys.contains_key(&item) => {
                self.collapsing = true;
                return false;
            }
            TVN_ITEMEXPANDEDW => {
                let Some(key) = self.keys.get(&item).filter(|key| self.model.is_branch(key)) else {
                    return false;
                };
                let expanded = action == TVE_EXPAND;
                self.pending.push_back(TreeIntent::Expand {
                    key: key.clone(),
                    expanded,
                });
            }
            TVN_SELCHANGEDW if !self.collapsing => {
                let key = if item == 0 {
                    String::new()
                } else if let Some(key) = self.keys.get(&item) {
                    key.clone()
                } else {
                    return false;
                };
                self.pending.push_back(TreeIntent::Select(key));
            }
            _ => return false,
        }
        true
    }

    pub(crate) fn take_intent(&mut self) -> Option<TreeIntent> {
        let intent = self.pending.pop_front()?;
        match &intent {
            TreeIntent::Expand { key, expanded } => {
                if !expanded {
                    self.collapsing = false;
                }
                self.model.is_branch(key).then_some(intent)
            }
            TreeIntent::Select(key) => (key.is_empty() || self.visible(key)).then_some(intent),
        }
    }

    pub(crate) fn selected(&self, hwnd: HWND) -> &str {
        if !self.visible(&self.selected) {
            return "";
        }
        self.keys
            .get(&get_item(hwnd, TVGN_CARET))
            .map_or("", String::as_str)
    }

    pub(crate) fn propose_selection(&self, hwnd: HWND, key: &str) -> Result<Option<TreeIntent>> {
        if !key.is_empty() && !self.visible(key) {
            return Err(format!("no visible tree item has key {key:?}"));
        }
        let item = self.handles.get(key).copied().unwrap_or(0);
        if get_item(hwnd, TVGN_CARET) == item {
            return Ok(None);
        }
        // This is a live visible item, or zero to clear selection.
        send(hwnd, TVM_SELECTITEM, TVGN_CARET as usize, item);
        Ok(Some(TreeIntent::Select(key.into())))
    }

    pub(crate) fn expanded(&self, hwnd: HWND, key: &str) -> Result<bool> {
        if !self.model.is_branch(key) {
            return Err(format!("no tree branch has key {key:?}"));
        }
        let expanded = is_expanded(hwnd, self.handles[key]);
        let requested = self.model.nodes[key].item.expanded;
        if expanded != requested {
            return Err(format!(
                "native tree branch {key:?} reports expanded={expanded} after projecting expanded={requested}"
            ));
        }
        Ok(expanded)
    }

    pub(crate) fn propose_expansion(
        &self,
        hwnd: HWND,
        key: &str,
        expanded: bool,
    ) -> Result<Option<TreeIntent>> {
        if !self.visible(key) {
            return Err(format!("no visible tree branch has key {key:?}"));
        }
        if self.expanded(hwnd, key)? == expanded {
            return Ok(None);
        }
        Ok(Some(TreeIntent::Expand {
            key: key.into(),
            expanded,
        }))
    }

    fn visible(&self, key: &str) -> bool {
        self.model.visible_ancestor(key) == Some(key)
    }
}

/// The tree node elements under `owner`, in order. Each node visited,
/// with the containers around them, counts as a `collection-scan`.
fn flatten(tree: &Tree, owner: Key) -> Result<Vec<Key>> {
    let mut keys = Vec::new();
    let mut pending: Vec<_> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(key) = pending.pop() {
        crate::work::count(Op::CollectionScan);
        match classify(tree, key)? {
            Class::Item => {
                if keys.len() == MAX_NODES {
                    return Err(format!("a tree can have at most {MAX_NODES} nodes"));
                }
                keys.push(key);
            }
            Class::Container => pending.extend(tree.node(key).children.iter().rev().copied()),
            Class::Skip => {}
        }
    }
    Ok(keys)
}

/// What a node under a tree view is: a tree node, or a container that
/// may hold tree nodes.
fn classify(tree: &Tree, key: Key) -> Result<Class> {
    match &tree.node(key).kind {
        Kind::Element(tag) if tag == "ui-tree-node" => Ok(Class::Item),
        Kind::Element(tag) if !tag.is_empty() => {
            Err(format!("unexpected {tag:?} under a tree view"))
        }
        _ => Ok(Class::Container),
    }
}

/// Read one tree node element's item.
fn read_item(tree: &Tree, key: Key) -> Result<TreeItem> {
    crate::work::count(Op::TreeRead);
    let node = tree.node(key);
    let parent = match node.attr("parent") {
        None | Some("") => None,
        Some(value) => Some(
            value
                .strip_prefix('1')
                .ok_or("invalid tree parent encoding")?
                .into(),
        ),
    };
    Ok(TreeItem {
        key: node.attr("key").unwrap_or("").into(),
        label: node.attr("label").unwrap_or("").into(),
        parent,
        expanded: node.attr("expanded") == Some("true"),
        icon: node.attr("command-icon").unwrap_or("").into(),
    })
}

/// Send a tree message, counting queries apart from edits. Callers pass
/// live items of the tree on its own thread, and any payload outlives the
/// synchronous call.
fn send(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let op = match message {
        TVM_GETITEMSTATE | TVM_GETNEXTITEM | TVM_GETITEMW | TVM_GETCOUNT => Op::TreeQuery,
        _ => Op::TreeEdit,
    };
    crate::native::send(op, hwnd, message, wparam, lparam)
}

fn text_item(handle: HTREEITEM, utf16: &mut [u16]) -> TVITEMW {
    TVITEMW {
        mask: TVIF_TEXT,
        hItem: handle,
        pszText: utf16.as_mut_ptr(),
        ..TVITEMW::default()
    }
}

/// Also set the item's image, for both its normal and selected states.
fn with_image(item: &mut TVITEMW, image: Option<i32>) {
    if let Some(image) = image {
        item.mask |= TVIF_IMAGE | TVIF_SELECTEDIMAGE;
        item.iImage = image;
        item.iSelectedImage = image;
    }
}

fn set_image(hwnd: HWND, handle: HTREEITEM, image: i32) {
    let mut native = TVITEMW {
        hItem: handle,
        ..TVITEMW::default()
    };
    with_image(&mut native, Some(image));
    // The item belongs to the live tree, and the call copies the struct.
    send(hwnd, TVM_SETITEMW, 0, &mut native as *mut _ as LPARAM);
}

fn get_item(hwnd: HWND, relation: u32) -> HTREEITEM {
    send(hwnd, TVM_GETNEXTITEM, relation as usize, 0)
}

fn is_expanded(hwnd: HWND, item: HTREEITEM) -> bool {
    // The item belongs to the live system tree control.
    let state = send(
        hwnd,
        TVM_GETITEMSTATE,
        item as usize,
        TVIS_EXPANDED as LPARAM,
    );
    state as u32 & TVIS_EXPANDED != 0
}

fn expand(hwnd: HWND, item: HTREEITEM, expanded: bool, key: &str) -> Result<()> {
    let action = if expanded { TVE_EXPAND } else { TVE_COLLAPSE };
    // The item belongs to the live system tree control.
    let result = send(hwnd, TVM_EXPAND, action as usize, item);
    if is_expanded(hwnd, item) != expanded {
        return Err(format!(
            "native tree item {key:?} did not reach expanded={expanded} (TVM_EXPAND returned {result})"
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn collapse_absorbs_its_caret_notification_and_rejects_removed_handles() {
        let mut tree = TreeProjection {
            model: TreeModel::read(vec![
                TreeItem {
                    key: "parent".into(),
                    label: "Parent".into(),
                    parent: None,
                    expanded: true,
                    icon: String::new(),
                },
                TreeItem {
                    key: "leaf".into(),
                    label: "Ã‰tÃ©".into(),
                    parent: Some("parent".into()),
                    expanded: false,
                    icon: String::new(),
                },
            ])
            .unwrap(),
            keys: BTreeMap::from([(1, "parent".into()), (2, "leaf".into())]),
            ..Default::default()
        };
        assert!(!tree.capture(TVN_ITEMEXPANDINGW, 1, TVE_COLLAPSE));
        assert!(!tree.capture(TVN_SELCHANGEDW, 1, TVC_UNKNOWN));
        assert!(tree.capture(TVN_ITEMEXPANDEDW, 1, TVE_COLLAPSE));
        assert!(!tree.capture(TVN_SELCHANGEDW, 1, TVC_UNKNOWN));
        assert_eq!(
            tree.take_intent().unwrap().event(),
            ("expand", "0parent".into())
        );
        assert!(tree.take_intent().is_none());
        assert!(!tree.capture(TVN_SELCHANGEDW, 3, TVC_BYKEYBOARD));
        assert!(tree.capture(TVN_SELCHANGEDW, 2, TVC_BYKEYBOARD));
        assert_eq!(
            tree.take_intent().unwrap().event(),
            ("change", "leaf".into())
        );
    }
}
