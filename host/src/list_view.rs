//! The report projection keeps native indices private and uses Roc keys for identity.

use crate::Result;
use crate::wire::{Key, Kind, Node, Tree};
use std::collections::{BTreeMap, BTreeSet, HashMap};

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Column {
    pub(crate) key: String,
    pub(crate) heading: String,
    /// A fixed width in DIPs. None measures the heading and mounted cells.
    pub(crate) fixed_width: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Row {
    pub(crate) key: String,
    pub(crate) mount: Key,
    pub(crate) cells: Vec<String>,
    pub(crate) mounted: Vec<Key>,
}

#[derive(Default, Debug, PartialEq, Eq)]
pub(crate) struct Report {
    pub(crate) columns: Vec<Column>,
    /// The column elements, in order, so a change can tell that the
    /// columns kept their place.
    pub(crate) column_mounts: Vec<Key>,
    pub(crate) rows: Vec<Row>,
}

/// The row and cell tags of a list view or a data grid.
fn tags(grid: bool) -> (&'static str, &'static str) {
    if grid {
        ("ui-grid-row", "ui-grid-cell")
    } else {
        ("ui-list-row", "ui-list-cell")
    }
}

impl Report {
    #[cfg(test)]
    pub(crate) fn read(tree: &Tree, root: Key) -> Result<Self> {
        Self::read_projection(tree, root, false)
    }

    pub(crate) fn read_projection(tree: &Tree, root: Key, grid: bool) -> Result<Self> {
        let (row_tag, _) = tags(grid);
        let mut columns = Vec::new();
        let mut column_mounts = Vec::new();
        let mut by_key = BTreeMap::new();
        let mut keys = BTreeSet::new();
        let mut rows = Vec::new();
        for (key, tag) in elements(tree, root) {
            let node = tree.node(key);
            match tag {
                "ui-list-column" if rows.is_empty() => {
                    let key_value = item_key(node)?;
                    if by_key.insert(key_value, columns.len()).is_some() {
                        return Err(format!("duplicate report column {key_value:?}"));
                    }
                    let fixed_width = match node.attr("list-width").unwrap_or("auto") {
                        "auto" => None,
                        value => {
                            Some(value.parse::<u32>().ok().filter(|&value| value > 0).ok_or(
                                "report column width must be Auto or a positive DIP value",
                            )?)
                        }
                    };
                    columns.push(Column {
                        key: key_value.into(),
                        heading: caption(tree, key)?,
                        fixed_width,
                    });
                    column_mounts.push(key);
                }
                tag if tag == row_tag && !columns.is_empty() => {
                    if !grid {
                        let key_value = item_key(node)?;
                        if !keys.insert(key_value) {
                            return Err(format!("duplicate report row {key_value:?}"));
                        }
                    }
                    rows.push(read_row(tree, key, grid, &columns, &by_key)?);
                }
                _ => return Err(format!("unexpected {tag} in the report")),
            }
        }
        if columns.is_empty() {
            return Err("a report requires at least one column".into());
        }
        check_size(grid, rows.len(), columns.len())?;
        Ok(Self {
            columns,
            column_mounts,
            rows,
        })
    }
}

fn check_size(grid: bool, rows: usize, columns: usize) -> Result<()> {
    if grid && (rows > 1024 || columns > 64) {
        return Err(
            "the mounted data grid allows at most 1024 rows and 64 columns; use a table window"
                .into(),
        );
    }
    if rows > i32::MAX as usize || columns > i32::MAX as usize {
        return Err("the report exceeds Win32 index limits".into());
    }
    Ok(())
}

/// Read one row element and its cells, in column order.
fn read_row(
    tree: &Tree,
    key: Key,
    grid: bool,
    columns: &[Column],
    by_key: &BTreeMap<&str, usize>,
) -> Result<Row> {
    let (_, cell_tag) = tags(grid);
    let key_value: String = if grid {
        key.to_string()
    } else {
        item_key(tree.node(key))?.into()
    };
    let mut cells = vec![None; columns.len()];
    for (cell, tag) in elements(tree, key) {
        if tag != cell_tag {
            return Err(format!("report row {key_value:?} contains {tag}"));
        }
        let column = item_key(tree.node(cell))?;
        let &index = by_key
            .get(column)
            .ok_or_else(|| format!("report row {key_value:?} names unknown column {column:?}"))?;
        if cells[index].replace((caption(tree, cell)?, cell)).is_some() {
            return Err(format!(
                "report row {key_value:?} repeats column {column:?}"
            ));
        }
    }
    let cells = cells
        .into_iter()
        .zip(columns)
        .map(|(value, column)| {
            value.ok_or_else(|| {
                format!(
                    "report row {key_value:?} is missing column {:?}",
                    column.key
                )
            })
        })
        .collect::<Result<Vec<_>>>()?;
    let (cells, mounted) = cells.into_iter().unzip();
    Ok(Row {
        key: key_value,
        mount: key,
        cells,
        mounted,
    })
}

fn elements(tree: &Tree, parent: Key) -> impl Iterator<Item = (Key, &str)> {
    tree.node(parent)
        .children
        .iter()
        .filter_map(|&key| match &tree.node(key).kind {
            Kind::Element(tag) => Some((key, tag.as_str())),
            _ => None,
        })
}

fn item_key(node: &Node) -> Result<&str> {
    node.attr("list-key")
        .filter(|key| !key.is_empty() && !key.contains('\0'))
        .ok_or_else(|| {
            "report row, column and cell keys must be nonempty and contain no NUL".into()
        })
}

fn caption(tree: &Tree, key: Key) -> Result<String> {
    #[cfg(windows)]
    crate::work::count(crate::work::Op::ListRead);
    if elements(tree, key).next().is_some() {
        return Err("report headings and cells hold text only".into());
    }
    let text = tree.caption(key);
    if text.contains('\0') {
        return Err("report text contains a NUL".into());
    }
    Ok(text)
}

#[derive(Debug, PartialEq, Eq)]
enum Change {
    /// Remove every row.
    Clear,
    Delete(usize),
    Insert(usize),
    Cell {
        row: usize,
        column: usize,
    },
}

/// Native messages to insert a row: the item, then each nonempty subitem.
fn insert_cost(row: &Row) -> usize {
    1 + row
        .cells
        .iter()
        .skip(1)
        .filter(|cell| !cell.is_empty())
        .count()
}

/// Native messages to turn `old` into `new` in place.
fn edit_cost(old: &Row, new: &Row) -> usize {
    old.cells
        .iter()
        .zip(&new.cells)
        .filter(|(before, after)| before != after)
        .count()
}

/// Pair an old row with a new one only when rewriting its cells costs less
/// than deleting it and inserting the new row.
fn worth_pairing(old: &Row, new: &Row) -> bool {
    edit_cost(old, new) < 1 + insert_cost(new)
}

/// The indices in the plan address the live list at the time of each change.
///
/// Native rows hold only text, and sync restores selection, focus and the
/// top row by key, so a row's native identity does not matter. The plan
/// pairs old rows with new rows in order on both sides and rewrites the
/// changed cells of each pair in place. It tries two pairings and keeps the
/// one that sends fewer native messages:
///
/// - by key: a longest run of rows that kept their order, with the rows
///   between two kept rows paired by position, so a delete next to an
///   insert becomes a rewrite;
/// - by position: row i with row i, so any permutation costs at most one
///   text per cell and no insert or delete.
///
/// When neither beats clearing the list and inserting every row, it does
/// that.
fn changes(old: &[Row], new: &[Row]) -> Vec<Change> {
    let plan = changes_within(old, new);
    let rebuild = usize::from(!old.is_empty()) + new.iter().map(insert_cost).sum::<usize>();
    if rebuild < plan_cost(new, &plan) {
        return rebuild_plan(old.len(), new);
    }
    plan
}

/// Clear the list, if it holds rows, and insert every new row.
fn rebuild_plan(old_len: usize, new: &[Row]) -> Vec<Change> {
    let clear = (old_len > 0).then_some(Change::Clear);
    clear
        .into_iter()
        .chain((0..new.len()).map(Change::Insert))
        .collect()
}

/// Native messages a plan sends, given the rows its inserts read.
fn plan_cost(new: &[Row], plan: &[Change]) -> usize {
    plan.iter()
        .map(|change| match *change {
            Change::Insert(index) => insert_cost(&new[index]),
            _ => 1,
        })
        .sum()
}

/// The cheaper of the keyed and positional plans from `old` to `new`,
/// without clearing, so it also serves a range within a longer list.
fn changes_within(old: &[Row], new: &[Row]) -> Vec<Change> {
    if old == new {
        return Vec::new();
    }
    let keyed = keyed_pairs(old, new);
    let positional: Vec<_> = (0..old.len().min(new.len()))
        .filter(|&index| worth_pairing(&old[index], &new[index]))
        .map(|index| (index, index))
        .collect();
    let (keyed_cost, positional_cost) = (cost(old, new, &keyed), cost(old, new, &positional));
    let pairs = if positional_cost < keyed_cost {
        positional
    } else {
        keyed
    };
    plan(old, new, &pairs)
}

/// Native messages for the plan that `pairs` describes.
fn cost(old: &[Row], new: &[Row], pairs: &[(usize, usize)]) -> usize {
    let mut paired = vec![false; new.len()];
    let mut total = old.len() - pairs.len();
    for &(before, after) in pairs {
        paired[after] = true;
        total += edit_cost(&old[before], &new[after]);
    }
    total
        + new
            .iter()
            .zip(paired)
            .filter(|(_, paired)| !paired)
            .map(|(row, _)| insert_cost(row))
            .sum::<usize>()
}

/// Delete unpaired old rows from the end, then walk the new rows in order.
/// A paired row is already at its index, so rewrite its changed cells; an
/// unpaired row is inserted there.
fn plan(old: &[Row], new: &[Row], pairs: &[(usize, usize)]) -> Vec<Change> {
    let mut source = vec![None; new.len()];
    let mut kept = vec![false; old.len()];
    for &(before, after) in pairs {
        source[after] = Some(before);
        kept[before] = true;
    }
    let mut plan: Vec<_> = (0..old.len())
        .rev()
        .filter(|&index| !kept[index])
        .map(Change::Delete)
        .collect();
    for (index, row) in new.iter().enumerate() {
        let Some(before) = source[index] else {
            plan.push(Change::Insert(index));
            continue;
        };
        for (column, (before, after)) in old[before].cells.iter().zip(&row.cells).enumerate() {
            if before != after {
                plan.push(Change::Cell { row: index, column });
            }
        }
    }
    plan
}

/// The plan for a change that replaced `old_mid`, the rows from `start`
/// of a list of `old_len` rows, with the rows of `new` from `start`, and
/// read the rows of `rewritten` again where they stand: each new index
/// with its old row. `new` is the whole list after the change. Only the
/// replaced range is diffed, so a change to one row plans one row, and the
/// plan still never sends more than clearing the list and inserting every
/// row (data-1).
fn plan_update(
    old_len: usize,
    start: usize,
    old_mid: &[Row],
    rewritten: &[(usize, Row)],
    new: &[Row],
) -> Vec<Change> {
    let inserted = new.len() + old_mid.len() - old_len;
    if start == 0 && old_mid.len() == old_len && rewritten.is_empty() {
        return changes(old_mid, new);
    }
    let mut plan: Vec<Change> = changes_within(old_mid, &new[start..start + inserted])
        .into_iter()
        .map(|change| match change {
            Change::Clear => Change::Clear,
            Change::Delete(index) => Change::Delete(start + index),
            Change::Insert(index) => Change::Insert(start + index),
            Change::Cell { row, column } => Change::Cell {
                row: start + row,
                column,
            },
        })
        .collect();
    for (index, old) in rewritten {
        let row = &new[*index];
        for (column, (before, after)) in old.cells.iter().zip(&row.cells).enumerate() {
            if before != after {
                plan.push(Change::Cell {
                    row: *index,
                    column,
                });
            }
        }
    }
    // A rebuild sends at least one message per row, so only a plan that
    // sends more can lose to it.
    let cost = plan_cost(new, &plan);
    if cost > new.len() {
        let rebuild = usize::from(old_len > 0) + new.iter().map(insert_cost).sum::<usize>();
        if rebuild < cost {
            return rebuild_plan(old_len, new);
        }
    }
    plan
}

/// Rows that kept their relative order stay paired by key, and the rows
/// between two kept rows are paired by position where that is cheaper.
fn keyed_pairs(old: &[Row], new: &[Row]) -> Vec<(usize, usize)> {
    let positions: HashMap<_, _> = new
        .iter()
        .enumerate()
        .map(|(index, row)| (row.key.as_str(), index))
        .collect();
    let kept = increasing(
        old.iter()
            .enumerate()
            .filter_map(|(index, row)| Some((index, *positions.get(row.key.as_str())?))),
    );
    let mut pairs = Vec::with_capacity(new.len().min(old.len()));
    let (mut old_start, mut new_start) = (0, 0);
    for &(old_end, new_end) in kept.iter().chain([&(old.len(), new.len())]) {
        pairs.extend(
            (old_start..old_end)
                .zip(new_start..new_end)
                .filter(|&(before, after)| worth_pairing(&old[before], &new[after])),
        );
        if old_end < old.len() && worth_pairing(&old[old_end], &new[new_end]) {
            pairs.push((old_end, new_end));
        }
        (old_start, new_start) = (old_end + 1, new_end + 1);
    }
    pairs
}

/// A longest subsequence of `(old, new)` index pairs, given in increasing
/// old order, whose new indices also increase: the items that can stay put
/// while everything else moves around them.
pub(crate) fn increasing(pairs: impl Iterator<Item = (usize, usize)>) -> Vec<(usize, usize)> {
    let pairs: Vec<_> = pairs.collect();
    let mut tails: Vec<usize> = Vec::new();
    let mut predecessors = vec![None; pairs.len()];
    for (at, &(_, new)) in pairs.iter().enumerate() {
        let length = tails.partition_point(|&tail| pairs[tail].1 < new);
        predecessors[at] = length.checked_sub(1).map(|prior| tails[prior]);
        if let Some(tail) = tails.get_mut(length) {
            *tail = at;
        } else {
            tails.push(at);
        }
    }
    let mut kept = Vec::with_capacity(tails.len());
    let mut current = tails.last().copied();
    while let Some(at) = current {
        kept.push(pairs[at]);
        current = predecessors[at];
    }
    kept.reverse();
    kept
}

#[cfg(windows)]
mod native {
    use super::{
        Change, Column, Key, Kind, Report, Result, Row, Tree, check_size, plan_update, read_row,
        tags,
    };
    use crate::view::{scale, text_width, wide};
    use crate::work::Op;
    use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
    use windows_sys::Win32::Graphics::Gdi::{GetDC, HDC, HFONT, HGDIOBJ, ReleaseDC, SelectObject};
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;

    pub(crate) const ROW_DIP: i32 = 24;
    pub(crate) const HEADER_DIP: i32 = 26;
    pub(crate) const AUTO_CAP_DIP: i32 = 360;
    const MIN_COLUMN_DIP: i32 = 48;

    /// The nodes in one collection's subtree that changed since it last
    /// synced, as `Tree::changes` names them. `Surface::sync_changed`
    /// groups each batch's changes by the collection that reads them, so a
    /// collection reads again only the rows those nodes belong to.
    #[derive(Debug, Default)]
    pub(crate) struct Delta {
        /// Nodes created, or whose text, attributes or listeners changed.
        pub(crate) changed: Vec<Key>,
        /// Nodes whose children changed.
        pub(crate) structure: Vec<Key>,
    }

    /// The child of `root` whose subtree holds `key`: None for `root`
    /// itself or a node outside it. O(depth).
    pub(crate) fn child_of(tree: &Tree, root: Key, mut key: Key) -> Option<Key> {
        loop {
            let parent = tree.parent(key)?;
            if parent == root {
                return Some(key);
            }
            key = parent;
        }
    }

    /// How many leading and trailing items `old` and `new` share by key,
    /// without overlapping. A structural change replaced the items between.
    /// Each comparison counts as a `collection-scan`.
    pub(crate) fn common_ends(
        old_len: usize,
        old: impl Fn(usize) -> Key,
        new: &[Key],
    ) -> (usize, usize) {
        let limit = old_len.min(new.len());
        let mut prefix = 0;
        while prefix < limit && old(prefix) == new[prefix] {
            prefix += 1;
        }
        let mut suffix = 0;
        while suffix < limit - prefix && old(old_len - 1 - suffix) == new[new.len() - 1 - suffix] {
            suffix += 1;
        }
        crate::work::add(Op::CollectionScan, (prefix + suffix + 1) as u64);
        (prefix, suffix)
    }

    /// A report change ready to apply: the rows that replace a range of the
    /// mounted rows, and rows read again where they stand.
    pub(crate) struct Update {
        /// The columns, read again with every row by a full read.
        pub(crate) columns: Option<(Vec<Column>, Vec<Key>)>,
        /// The first replaced row and how many rows were replaced.
        pub(crate) start: usize,
        pub(crate) removed: usize,
        /// The rows now at `start..`.
        pub(crate) rows: Vec<Row>,
        /// Rows outside the replaced range read again, by new index.
        pub(crate) rewritten: Vec<(usize, Row)>,
    }

    impl Update {
        /// The index a mounted row moves to, unless it was replaced.
        pub(crate) fn moved(&self, index: usize) -> Option<usize> {
            if index < self.start {
                Some(index)
            } else if index >= self.start + self.removed {
                Some(index - self.removed + self.rows.len())
            } else {
                None
            }
        }
    }

    #[derive(Default)]
    pub(crate) struct ListView {
        items: Report,
        controlled: Option<String>,
        /// Where the controlled row was, as a hint for finding it again.
        controlled_at: Option<usize>,
        widths: Vec<i32>,
        measured: Measured,
        /// Each mounted row's index by its element.
        rows_at: HashMap<Key, usize>,
        /// The mounted row keys, so a change refuses a duplicate.
        keys: HashSet<String>,
        /// Whether `items` is the projection of the tree as of the last
        /// sync, so the next sync can read only what changed since.
        current: bool,
        /// The header item that shows a sort arrow, and whether it points
        /// up (ascending).
        sort: Option<(usize, bool)>,
    }

    /// Text widths kept in step with the mounted rows, so a change measures
    /// only the cells it writes.
    #[derive(Default)]
    struct Measured {
        /// The font and DPI the widths were measured with.
        font: Option<(usize, u32)>,
        /// Each auto column's heading width; 0 for fixed columns.
        headings: Vec<i32>,
        /// Each row's auto column cell widths, in native order; 0 for fixed
        /// columns.
        rows: Vec<Vec<i32>>,
        /// For each column, how many cells have each width.
        columns: Vec<BTreeMap<i32, usize>>,
    }

    impl Measured {
        fn count(&mut self, widths: &[i32]) {
            for (column, &width) in widths.iter().enumerate() {
                *self.columns[column].entry(width).or_default() += 1;
            }
        }

        fn forget(&mut self, column: usize, width: i32) {
            let counts = &mut self.columns[column];
            if let Some(count) = counts.get_mut(&width) {
                *count -= 1;
                if *count == 0 {
                    counts.remove(&width);
                }
            }
        }

        fn widest(&self, column: usize) -> i32 {
            let cells = self.columns[column]
                .last_key_value()
                .map_or(0, |(&width, _)| width);
            self.headings[column].max(cells)
        }
    }

    /// The list's DC with its font selected, acquired on the first
    /// measurement and released on drop.
    struct Measure {
        hwnd: HWND,
        font: HFONT,
        dc: HDC,
        original: HGDIOBJ,
    }

    impl Measure {
        fn new(hwnd: HWND, font: HFONT) -> Self {
            Self {
                hwnd,
                font,
                dc: null_mut(),
                original: null_mut(),
            }
        }

        fn width(&mut self, text: &str) -> Result<i32> {
            if self.dc.is_null() {
                // SAFETY: This window lives on the calling thread. The font
                // outlives the measurement and drop restores the original.
                unsafe {
                    self.dc = GetDC(self.hwnd);
                    if self.dc.is_null() {
                        return Err("could not measure report column text".into());
                    }
                    self.original = SelectObject(self.dc, self.font);
                }
            }
            Ok(text_width(self.dc, text))
        }

        /// Each auto column's cell width in `row`, and 0 for fixed columns.
        fn row(&mut self, columns: &[Column], row: &Row) -> Result<Vec<i32>> {
            columns
                .iter()
                .zip(&row.cells)
                .map(|(column, text)| match column.fixed_width {
                    Some(_) => Ok(0),
                    None => self.width(text),
                })
                .collect()
        }
    }

    impl Drop for Measure {
        fn drop(&mut self) {
            if !self.dc.is_null() {
                // SAFETY: The DC was acquired from this window on this thread.
                unsafe {
                    SelectObject(self.dc, self.original);
                    ReleaseDC(self.hwnd, self.dc);
                }
            }
        }
    }

    impl ListView {
        pub(crate) fn initialize(hwnd: HWND) {
            let styles = LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER;
            send(
                hwnd,
                LVM_SETEXTENDEDLISTVIEWSTYLE,
                styles as usize,
                styles as isize,
            );
        }

        /// Read the report under `key` and project it, reading only the
        /// rows `delta` names when the last sync left the projection
        /// current.
        pub(crate) fn sync_tree(
            &mut self,
            hwnd: HWND,
            font: HFONT,
            dpi: u32,
            tree: &Tree,
            key: Key,
            delta: Option<&Delta>,
        ) -> Result<()> {
            let update = self.read(tree, key, false, delta)?;
            self.apply(hwnd, font, dpi, update, tree.node(key).attr("selected"))?;
            Ok(())
        }

        /// What changed in the report under `root`: only the rows `delta`
        /// touches, or everything when there is no delta, the projection
        /// is not current, or the columns changed.
        pub(crate) fn read(
            &mut self,
            tree: &Tree,
            root: Key,
            grid: bool,
            delta: Option<&Delta>,
        ) -> Result<Update> {
            // Not current again until the update applies.
            let current = std::mem::take(&mut self.current);
            if current
                && let Some(delta) = delta
                && let Some(update) = self.read_changes(tree, root, grid, delta)?
            {
                return Ok(update);
            }
            let report = Report::read_projection(tree, root, grid)?;
            Ok(Update {
                columns: Some((report.columns, report.column_mounts)),
                start: 0,
                removed: self.items.rows.len(),
                rows: report.rows,
                rewritten: Vec::new(),
            })
        }

        /// Read the rows `delta` touches: rows whose cells changed, read
        /// where they stand, and, when the report's children changed, the
        /// range between the rows that kept their place at either end.
        /// None asks for a full read: a column changed, or the report holds
        /// something a full read must report.
        fn read_changes(
            &self,
            tree: &Tree,
            root: Key,
            grid: bool,
            delta: &Delta,
        ) -> Result<Option<Update>> {
            let (row_tag, _) = tags(grid);
            let mut dirty = BTreeSet::new();
            let mut restructured = false;
            let keys = delta
                .structure
                .iter()
                .map(|&key| (key, true))
                .chain(delta.changed.iter().map(|&key| (key, false)));
            for (key, structure) in keys {
                if key == root {
                    restructured |= structure;
                    continue;
                }
                let Some(top) = child_of(tree, root, key) else {
                    return Ok(None);
                };
                if self.items.column_mounts.contains(&top) {
                    return Ok(None);
                }
                dirty.insert(top);
            }
            let old = &self.items.rows;
            let (start, removed, keys) = if restructured {
                let children = &tree.node(root).children;
                crate::work::add(Op::CollectionScan, children.len() as u64);
                let elements: Vec<Key> = children
                    .iter()
                    .copied()
                    .filter(|&key| matches!(tree.node(key).kind, Kind::Element(_)))
                    .collect();
                let columns = self.items.column_mounts.len();
                if elements.get(..columns) != Some(&self.items.column_mounts[..]) {
                    return Ok(None);
                }
                let new = &elements[columns..];
                let (prefix, suffix) = common_ends(old.len(), |index| old[index].mount, new);
                (
                    prefix,
                    old.len() - prefix - suffix,
                    new[prefix..new.len() - suffix].to_vec(),
                )
            } else {
                (old.len(), 0, Vec::new())
            };
            let by_key: BTreeMap<&str, usize> = self
                .items
                .columns
                .iter()
                .enumerate()
                .map(|(index, column)| (column.key.as_str(), index))
                .collect();
            let columns = &self.items.columns;
            let mut rows = Vec::with_capacity(keys.len());
            for key in keys {
                if !matches!(&tree.node(key).kind, Kind::Element(tag) if tag == row_tag) {
                    return Ok(None);
                }
                rows.push(read_row(tree, key, grid, columns, &by_key)?);
            }
            let mut update = Update {
                columns: None,
                start,
                removed,
                rows,
                rewritten: Vec::new(),
            };
            // A row that is not mounted is new, so it is in the range, or
            // is not an element and reads nothing.
            for top in dirty {
                if let Some(index) = self.rows_at.get(&top).and_then(|&at| update.moved(at)) {
                    let row = read_row(tree, top, grid, columns, &by_key)?;
                    update.rewritten.push((index, row));
                }
            }
            check_size(
                grid,
                old.len() - removed + update.rows.len(),
                self.items.columns.len(),
            )?;
            if !grid {
                self.check_keys(&update)?;
            }
            Ok(Some(update))
        }

        /// Refuse an update that would mount two rows with one key.
        fn check_keys(&self, update: &Update) -> Result<()> {
            let old = &self.items.rows;
            let mut leaving: HashSet<&str> = old[update.start..update.start + update.removed]
                .iter()
                .map(|row| row.key.as_str())
                .collect();
            for (index, _) in &update.rewritten {
                let at = if *index < update.start {
                    *index
                } else {
                    *index + update.removed - update.rows.len()
                };
                leaving.insert(&old[at].key);
            }
            let mut arriving = HashSet::new();
            let new = update
                .rows
                .iter()
                .chain(update.rewritten.iter().map(|(_, row)| row));
            for row in new {
                let key = row.key.as_str();
                if !arriving.insert(key) || (self.keys.contains(key) && !leaving.contains(key)) {
                    return Err(format!("duplicate report row {key:?}"));
                }
            }
            Ok(())
        }

        /// Apply an update to the native list and the projection, and say
        /// whether any native row or column changed.
        pub(crate) fn apply(
            &mut self,
            hwnd: HWND,
            font: HFONT,
            dpi: u32,
            update: Update,
            selection: Option<&str>,
        ) -> Result<bool> {
            let Update {
                columns,
                mut start,
                mut removed,
                rows,
                rewritten,
            } = update;
            let replaced_columns = columns
                .as_ref()
                .is_some_and(|(columns, _)| *columns != self.items.columns);
            let top_index = send(hwnd, LVM_GETTOPINDEX, 0, 0) as i32;
            let focused_index = next(hwnd, LVNI_FOCUSED);
            let top = self.row_at(top_index).map(str::to_owned);
            let focused = self.row_at(focused_index).map(str::to_owned);
            let controlled_at = self.controlled_at;

            if let Some((desired, _)) = columns.as_ref().filter(|_| replaced_columns) {
                send(hwnd, LVM_DELETEALLITEMS, 0, 0);
                for index in (0..self.items.columns.len()).rev() {
                    native_ok(
                        send(hwnd, LVM_DELETECOLUMN, index, 0),
                        "delete a report column",
                    )?;
                }
                for (index, column) in desired.iter().enumerate() {
                    let mut heading = wide(&column.heading);
                    let mut native = LVCOLUMNW {
                        mask: LVCF_TEXT,
                        pszText: heading.as_mut_ptr(),
                        ..LVCOLUMNW::default()
                    };
                    if send(hwnd, LVM_INSERTCOLUMNW, index, addr_of(&mut native)) < 0 {
                        return Err("could not insert a report column".into());
                    }
                }
                self.items.rows.clear();
                self.rows_at.clear();
                self.keys.clear();
                self.widths.clear();
                self.measured = Measured::default();
                // New header items show no arrow.
                self.sort = None;
                (start, removed) = (0, 0);
            }
            if let Some((columns, mounts)) = columns {
                self.items.columns = columns;
                self.items.column_mounts = mounts;
            }

            // Splice the new rows in, then plan from the rows they replaced,
            // so the plan's inserts and rewrites read the final text.
            let old_len = self.items.rows.len();
            let inserted = rows.len();
            let old_mid: Vec<Row> = self
                .items
                .rows
                .splice(start..start + removed, rows)
                .collect();
            let rewritten: Vec<(usize, Row)> = rewritten
                .into_iter()
                .map(|(index, row)| (index, std::mem::replace(&mut self.items.rows[index], row)))
                .collect();
            let plan = plan_update(old_len, start, &old_mid, &rewritten, &self.items.rows);
            self.index_rows(start, inserted, &old_mid, &rewritten);
            let moved = |index: i32| -> Option<usize> {
                let index = usize::try_from(index).ok()?;
                if index < start {
                    Some(index)
                } else if index >= start + removed {
                    Some(index - removed + inserted)
                } else {
                    None
                }
            };

            // Keep the measured widths in step with each native change, so
            // only written cells are measured again.
            let incremental = self.measured.font == Some((font as usize, dpi));
            let mut measure = Measure::new(hwnd, font);
            let desired = &self.items;
            for change in &plan {
                match *change {
                    Change::Clear => {
                        native_ok(send(hwnd, LVM_DELETEALLITEMS, 0, 0), "clear the report")?;
                        self.measured.rows.clear();
                        for counts in &mut self.measured.columns {
                            counts.clear();
                        }
                    }
                    Change::Delete(index) => {
                        native_ok(send(hwnd, LVM_DELETEITEM, index, 0), "delete a report row")?;
                        if incremental {
                            let widths = self.measured.rows.remove(index);
                            for (column, width) in widths.into_iter().enumerate() {
                                self.measured.forget(column, width);
                            }
                        }
                    }
                    Change::Insert(index) => {
                        let row = &desired.rows[index];
                        insert(hwnd, index, row)?;
                        if incremental {
                            let widths = measure.row(&desired.columns, row)?;
                            self.measured.count(&widths);
                            self.measured.rows.insert(index, widths);
                        }
                    }
                    Change::Cell { row, column } => {
                        let text = &desired.rows[row].cells[column];
                        set_cell(hwnd, row, column, text)?;
                        if incremental && desired.columns[column].fixed_width.is_none() {
                            let width = measure.width(text)?;
                            let old =
                                std::mem::replace(&mut self.measured.rows[row][column], width);
                            self.measured.forget(column, old);
                            *self.measured.columns[column].entry(width).or_default() += 1;
                        }
                    }
                }
            }
            drop(measure);

            let rows = &self.items.rows;
            let find = |key: &str, hint: Option<usize>| {
                hint.filter(|&at| rows.get(at).is_some_and(|row| row.key == key))
                    .or_else(|| rows.iter().position(|row| row.key == key))
            };
            let anchor = top.as_deref().and_then(|key| find(key, moved(top_index)));
            let focused = focused
                .as_deref()
                .and_then(|key| find(key, moved(focused_index)));
            let hint = controlled_at
                .filter(|_| self.controlled.as_deref() == selection)
                .and_then(|at| moved(at as i32));
            let selected_at = selection.and_then(|key| find(key, hint));
            let selected = selection.filter(|_| selected_at.is_some());
            let scroll_to_selection = selected.is_some() && self.controlled.as_deref() != selected;
            self.controlled = selected.map(str::to_owned);
            self.controlled_at = selected_at;
            self.restore(hwnd)?;
            if let Some(index) = focused
                && !scroll_to_selection
                && next(hwnd, LVNI_FOCUSED) != index as i32
            {
                state(hwnd, index, LVIS_FOCUSED, LVIS_FOCUSED)?;
            }
            if replaced_columns || !plan.is_empty() {
                if incremental {
                    self.apply_widths(hwnd, dpi)?;
                } else {
                    self.measure(hwnd, font, dpi)?;
                }
            }
            if scroll_to_selection {
                if let Some(index) = self.controlled_at {
                    send(hwnd, LVM_ENSUREVISIBLE, index, 0);
                }
            } else if let Some(anchor) = anchor
                && (replaced_columns
                    || anchor as i32 != top_index
                    || plan.iter().any(|op| !matches!(op, Change::Cell { .. })))
            {
                scroll_to(hwnd, anchor, dpi);
            }
            self.current = true;
            Ok(replaced_columns || !plan.is_empty())
        }

        /// Keep the row index and key set in step with a splice of
        /// `inserted` rows at `start` in place of `old_mid`, and with the
        /// rows rewritten in place (given with their old rows).
        fn index_rows(
            &mut self,
            start: usize,
            inserted: usize,
            old_mid: &[Row],
            rewritten: &[(usize, Row)],
        ) {
            for row in old_mid {
                self.rows_at.remove(&row.mount);
                self.keys.remove(&row.key);
            }
            for (_, row) in rewritten {
                self.keys.remove(&row.key);
            }
            let rows = &self.items.rows;
            for (index, row) in rows.iter().enumerate().skip(start).take(inserted) {
                self.rows_at.insert(row.mount, index);
                self.keys.insert(row.key.clone());
            }
            for (index, _) in rewritten {
                self.keys.insert(rows[*index].key.clone());
            }
            if inserted != old_mid.len() {
                for (index, row) in rows.iter().enumerate().skip(start + inserted) {
                    self.rows_at.insert(row.mount, index);
                }
            }
        }

        /// The index of the mounted row element `mount`.
        pub(crate) fn row_index(&self, mount: Key) -> Option<usize> {
            self.rows_at.get(&mount).copied()
        }
        /// Measure every heading and cell again, as after a font change.
        pub(crate) fn measure(&mut self, hwnd: HWND, font: HFONT, dpi: u32) -> Result<()> {
            let columns = &self.items.columns;
            let mut measure = Measure::new(hwnd, font);
            let mut measured = Measured {
                font: Some((font as usize, dpi)),
                headings: columns
                    .iter()
                    .map(|column| match column.fixed_width {
                        Some(_) => Ok(0),
                        None => measure.width(&column.heading),
                    })
                    .collect::<Result<_>>()?,
                rows: Vec::with_capacity(self.items.rows.len()),
                columns: vec![BTreeMap::new(); columns.len()],
            };
            for row in &self.items.rows {
                let widths = measure.row(columns, row)?;
                measured.count(&widths);
                measured.rows.push(widths);
            }
            drop(measure);
            self.measured = measured;
            self.apply_widths(hwnd, dpi)
        }

        fn apply_widths(&mut self, hwnd: HWND, dpi: u32) -> Result<()> {
            let widths = self
                .items
                .columns
                .iter()
                .enumerate()
                .map(|(index, column)| {
                    if let Some(dip) = column.fixed_width {
                        return scale(dpi, dip.min(32767) as i32);
                    }
                    self.measured
                        .widest(index)
                        .saturating_add(scale(dpi, 24))
                        .clamp(scale(dpi, MIN_COLUMN_DIP), scale(dpi, AUTO_CAP_DIP))
                })
                .collect::<Vec<_>>();
            for (index, &width) in widths.iter().enumerate() {
                if self.widths.get(index) != Some(&width) {
                    native_ok(
                        send(hwnd, LVM_SETCOLUMNWIDTH, index, width as isize),
                        "set a report column width",
                    )?;
                }
            }
            self.widths = widths;
            Ok(())
        }

        pub(crate) fn height(&self, hwnd: HWND, rows: i32, dpi: u32) -> i32 {
            let height = item_height(hwnd).unwrap_or_else(|| scale(dpi, ROW_DIP));
            let header = send(hwnd, LVM_GETHEADER, 0, 0) as HWND;
            let mut rect = RECT::default();
            // SAFETY: Win32 owns the optional header. The RECT is writable.
            let header_height =
                if !header.is_null() && unsafe { GetWindowRect(header, &mut rect) } != 0 {
                    (rect.bottom - rect.top).max(scale(dpi, HEADER_DIP))
                } else {
                    scale(dpi, HEADER_DIP)
                };
            header_height + rows.clamp(1, 64) * height + scale(dpi, 22)
        }

        pub(crate) fn row_at(&self, index: i32) -> Option<&str> {
            self.items
                .rows
                .get(usize::try_from(index).ok()?)
                .map(|row| row.key.as_str())
        }

        pub(crate) fn column_at(&self, index: i32) -> Option<&str> {
            self.items
                .columns
                .get(usize::try_from(index).ok()?)
                .map(|column| column.key.as_str())
        }

        pub(crate) fn projection(&self) -> &Report {
            &self.items
        }

        /// Show the sort arrow `sort` asks for (empty, or `+` or `-` before
        /// a column key) on the header, touching only the header items
        /// whose arrow changes.
        pub(crate) fn sync_sort(&mut self, hwnd: HWND, sort: &str) -> Result<()> {
            let wanted = match sort.split_at_checked(1) {
                None => None,
                Some((sign @ ("+" | "-"), key)) => {
                    let index = self
                        .items
                        .columns
                        .iter()
                        .position(|column| column.key == key)
                        .ok_or_else(|| format!("the sort names unknown column {key:?}"))?;
                    Some((index, sign == "+"))
                }
                Some(_) => return Err("invalid report sort encoding".into()),
            };
            if wanted == self.sort {
                return Ok(());
            }
            let header = send(hwnd, LVM_GETHEADER, 0, 0) as HWND;
            if header.is_null() {
                return Err("the report has no header".into());
            }
            if let Some((index, _)) = self.sort
                && wanted.is_none_or(|(next, _)| next != index)
            {
                sort_arrow(header, index, None)?;
            }
            if let Some((index, up)) = wanted {
                sort_arrow(header, index, Some(up))?;
            }
            self.sort = wanted;
            Ok(())
        }

        /// The header item with a sort arrow, and whether it points up.
        pub(crate) fn sort(&self) -> Option<(&str, bool)> {
            self.sort
                .map(|(index, up)| (self.items.columns[index].key.as_str(), up))
        }

        pub(crate) fn has_row(&self, key: &str) -> bool {
            self.index(key).is_some()
        }

        pub(crate) fn has_column(&self, key: &str) -> bool {
            self.items.columns.iter().any(|column| column.key == key)
        }

        pub(crate) fn hit_row(&self, hwnd: HWND, point: POINT) -> Option<&str> {
            let mut hit = LVHITTESTINFO {
                pt: point,
                ..LVHITTESTINFO::default()
            };
            self.row_at(send(hwnd, LVM_SUBITEMHITTEST, 0, addr_of(&mut hit)) as i32)
        }

        pub(crate) fn focused_or_selected(&self, hwnd: HWND) -> Option<&str> {
            self.row_at(next(hwnd, LVNI_FOCUSED))
                .or_else(|| self.selection(hwnd))
        }

        pub(crate) fn selection(&self, hwnd: HWND) -> Option<&str> {
            self.row_at(next(hwnd, LVNI_SELECTED))
        }

        pub(crate) fn selection_changed(&self, hwnd: HWND) -> bool {
            self.selection(hwnd) != self.controlled.as_deref()
        }

        pub(crate) fn row_keys(&self, hwnd: HWND) -> Result<Vec<&str>> {
            let count = send(hwnd, LVM_GETITEMCOUNT, 0, 0) as usize;
            if count != self.items.rows.len() {
                return Err("native report count differs from mounted keys".into());
            }
            Ok(self.items.rows.iter().map(|row| row.key.as_str()).collect())
        }

        pub(crate) fn restore(&self, hwnd: HWND) -> Result<()> {
            self.select(hwnd, self.controlled.as_deref())
        }

        pub(crate) fn select(&self, hwnd: HWND, key: Option<&str>) -> Result<()> {
            if self.selection(hwnd) == key {
                return Ok(());
            }
            if let Some(key) = key {
                let at = self
                    .index(key)
                    .ok_or_else(|| format!("unknown report row {key:?}"))?;
                state(
                    hwnd,
                    at,
                    LVIS_SELECTED | LVIS_FOCUSED,
                    LVIS_SELECTED | LVIS_FOCUSED,
                )
            } else {
                state(hwnd, usize::MAX, LVIS_SELECTED, 0)
            }
        }

        fn index(&self, key: &str) -> Option<usize> {
            self.controlled_at
                .filter(|&at| self.items.rows.get(at).is_some_and(|row| row.key == key))
                .or_else(|| self.items.rows.iter().position(|row| row.key == key))
        }
    }

    fn insert(hwnd: HWND, index: usize, row: &Row) -> Result<()> {
        let mut title = wide(&row.cells[0]);
        let mut item = LVITEMW {
            mask: LVIF_TEXT,
            iItem: index as i32,
            pszText: title.as_mut_ptr(),
            ..LVITEMW::default()
        };
        if send(hwnd, LVM_INSERTITEMW, 0, addr_of(&mut item)) != index as isize {
            return Err("could not insert a report row at the requested index".into());
        }
        // A new item's subitems start empty.
        for (column, text) in row.cells.iter().enumerate().skip(1) {
            if !text.is_empty() {
                set_cell(hwnd, index, column, text)?;
            }
        }
        Ok(())
    }

    fn set_cell(hwnd: HWND, row: usize, column: usize, text: &str) -> Result<()> {
        let mut value = wide(text);
        let mut item = LVITEMW {
            iSubItem: column as i32,
            pszText: value.as_mut_ptr(),
            ..LVITEMW::default()
        };
        native_ok(
            send(hwnd, LVM_SETITEMTEXTW, row, addr_of(&mut item)),
            "update report cell text",
        )
    }

    fn state(hwnd: HWND, index: usize, mask: u32, value: u32) -> Result<()> {
        let mut item = LVITEMW {
            state: value,
            stateMask: mask,
            ..LVITEMW::default()
        };
        native_ok(
            send(hwnd, LVM_SETITEMSTATE, index, addr_of(&mut item)),
            "restore report item state",
        )
    }

    fn next(hwnd: HWND, kind: u32) -> i32 {
        send(hwnd, LVM_GETNEXTITEM, usize::MAX, kind as isize) as i32
    }

    fn scroll_to(hwnd: HWND, anchor: usize, dpi: u32) {
        let top = send(hwnd, LVM_GETTOPINDEX, 0, 0) as i32;
        let height = item_height(hwnd).unwrap_or_else(|| scale(dpi, ROW_DIP));
        let shift = (anchor as i32 - top).saturating_mul(height);
        if shift != 0 {
            send(hwnd, LVM_SCROLL, 0, shift as isize);
        }
    }

    fn item_height(hwnd: HWND) -> Option<i32> {
        let mut rect = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        (send(hwnd, LVM_GETITEMRECT, 0, addr_of(&mut rect)) != 0)
            .then_some(rect.bottom - rect.top)
            .filter(|&height| height > 0)
    }

    fn addr_of<T>(value: &mut T) -> isize {
        std::ptr::from_mut(value) as isize
    }

    fn send(hwnd: HWND, message: u32, w_param: usize, l_param: isize) -> isize {
        let op = match message {
            LVM_INSERTITEMW => Op::ListInsert,
            LVM_DELETEITEM | LVM_DELETEALLITEMS => Op::ListDelete,
            LVM_SETITEMTEXTW => Op::ListSetText,
            _ => Op::ListMessage,
        };
        // Callers use the window on its owning thread. Any pointed-to
        // message data remains live until the synchronous message returns.
        crate::native::send(op, hwnd, message, w_param, l_param)
    }

    /// Give one header item an up or down sort arrow, or none.
    fn sort_arrow(header: HWND, index: usize, up: Option<bool>) -> Result<()> {
        let mut item = HDITEMW {
            mask: HDI_FORMAT,
            ..HDITEMW::default()
        };
        native_ok(
            send(header, HDM_GETITEMW, index, addr_of(&mut item)),
            "read a report heading",
        )?;
        item.fmt &= !(HDF_SORTUP | HDF_SORTDOWN);
        item.fmt |= match up {
            Some(true) => HDF_SORTUP,
            Some(false) => HDF_SORTDOWN,
            None => 0,
        };
        native_ok(
            send(header, HDM_SETITEMW, index, addr_of(&mut item)),
            "set a report sort arrow",
        )
    }

    fn native_ok(value: isize, operation: &str) -> Result<()> {
        if value == 0 {
            Err(format!("could not {operation}"))
        } else {
            Ok(())
        }
    }
}

#[cfg(windows)]
pub(crate) use native::{Delta, ListView, common_ends};

#[cfg(test)]
mod tests {
    use super::*;

    fn row(key: &str, cells: &[&str]) -> Row {
        Row {
            key: key.into(),
            mount: 0,
            cells: cells.iter().map(|cell| (*cell).into()).collect(),
            mounted: Vec::new(),
        }
    }

    /// Apply a plan to a model of the native list, checking each index is
    /// live, and return the native messages it sends.
    fn apply(old: &[Row], new: &[Row], plan: &[Change]) -> (Vec<Vec<String>>, usize) {
        let mut native: Vec<_> = old.iter().map(|row| row.cells.clone()).collect();
        let mut messages = 0;
        for change in plan {
            match *change {
                Change::Clear => {
                    native.clear();
                    messages += 1;
                }
                Change::Delete(index) => {
                    assert!(index < native.len(), "delete {index} of {}", native.len());
                    native.remove(index);
                    messages += 1;
                }
                Change::Insert(index) => {
                    assert!(index <= native.len(), "insert {index} of {}", native.len());
                    native.insert(index, new[index].cells.clone());
                    messages += insert_cost(&new[index]);
                }
                Change::Cell { row, column } => {
                    assert!(row < native.len(), "cell row {row} of {}", native.len());
                    native[row][column] = new[row].cells[column].clone();
                    messages += 1;
                }
            }
        }
        (native, messages)
    }

    /// Rebuilding from scratch: clear the list, insert every new row.
    fn rebuild(old: &[Row], new: &[Row]) -> usize {
        usize::from(!old.is_empty()) + new.iter().map(insert_cost).sum::<usize>()
    }

    /// The plan before data-6: keep a longest ordered run by key, delete
    /// and insert everything else.
    fn by_key_only(old: &[Row], new: &[Row]) -> usize {
        let positions: HashMap<_, _> = new
            .iter()
            .enumerate()
            .map(|(index, row)| (row.key.as_str(), index))
            .collect();
        let kept = increasing(
            old.iter()
                .enumerate()
                .filter_map(|(index, row)| Some((index, *positions.get(row.key.as_str())?))),
        );
        cost(old, new, &kept)
    }

    fn cells(rows: &[Row]) -> Vec<Vec<String>> {
        rows.iter().map(|row| row.cells.clone()).collect()
    }

    #[test]
    fn report_changes_preserve_unrelated_cells_and_use_live_indices() {
        let old = [
            row("gone", &["x", "y"]),
            row("a", &["A", "1"]),
            row("b", &["B", "2"]),
            row("c", &["C", "3"]),
        ];
        let new = [
            row("b", &["B", "2"]),
            row("a", &["A", "9"]),
            row("c", &["C", "3"]),
            row("new", &["N", "4"]),
        ];
        let plan = changes(&old, &new);
        let (native, messages) = apply(&old, &new, &plan);
        assert_eq!(native, cells(&new));
        assert!(messages <= by_key_only(&old, &new), "{plan:?}");
        assert!(changes(&new, &new).is_empty());
        let updated = [
            row("a", &["A", "9"]),
            row("b", &["B", "2"]),
            row("c", &["C", "3"]),
            row("gone", &["x", "y"]),
        ];
        assert_eq!(
            changes(&old, &updated),
            [
                Change::Delete(0),
                Change::Cell { row: 0, column: 1 },
                Change::Insert(3),
            ]
        );
    }

    #[test]
    fn permutations_rewrite_cells_without_inserting_or_deleting() {
        let old: Vec<_> = (0..50)
            .map(|index| row(&index.to_string(), &[&format!("name {index}"), "x"]))
            .collect();
        let mut new = old.clone();
        new.reverse();
        let plan = changes(&old, &new);
        assert!(
            plan.iter()
                .all(|change| matches!(change, Change::Cell { .. }))
        );
        assert_eq!(apply(&old, &new, &plan).0, cells(&new));
        // A remount with the same keys and text changes nothing.
        let remounted: Vec<_> = old
            .iter()
            .map(|row| Row {
                mount: 9,
                ..row.clone()
            })
            .collect();
        assert!(changes(&old, &remounted).is_empty());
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

        fn shuffle<T>(&mut self, items: &mut [T]) {
            for index in (1..items.len()).rev() {
                items.swap(index, self.below(index + 1));
            }
        }
    }

    const TEXTS: [&str; 5] = ["", "a", "b", "longer text", "Été 東京"];

    /// A random list of distinct keys from a small pool, so old and new
    /// share many rows; `keep` reuses an old row's cells for most of them.
    fn rows(random: &mut Random, columns: usize, keep: &[Row]) -> Vec<Row> {
        let pool = 1 + random.below(24);
        let mut keys: Vec<usize> = (0..pool).filter(|_| random.below(4) != 0).collect();
        match random.below(4) {
            0 => random.shuffle(&mut keys),
            1 => keys.reverse(),
            2 if keys.len() > 1 => {
                let at = random.below(keys.len());
                let key = keys.remove(at);
                keys.insert(random.below(keys.len() + 1), key);
            }
            _ => {}
        }
        keys.into_iter()
            .map(|key| {
                let key = key.to_string();
                if let Some(old) = keep.iter().find(|row| row.key == key)
                    && random.below(3) != 0
                {
                    let mut row = old.clone();
                    if random.below(3) == 0 {
                        row.cells[random.below(columns)] = TEXTS[random.below(TEXTS.len())].into();
                    }
                    return row;
                }
                Row {
                    key,
                    mount: 0,
                    cells: (0..columns)
                        .map(|_| TEXTS[random.below(TEXTS.len())].into())
                        .collect(),
                    mounted: Vec::new(),
                }
            })
            .collect()
    }

    // The model test for data-6: any old -> new report reaches the same
    // native rows as a rebuild, with live indices, and never sends more
    // messages than a rebuild or than the keyed plan it replaced. A third
    // of the cases permute the old rows (sorting), and those must not
    // insert or delete at all.
    #[test]
    fn random_report_changes_match_a_rebuild_with_fewer_messages() {
        let mut random = Random(0x9E37_79B9_7F4A_7C15);
        let (mut permutations, mut structural, mut cheaper, mut saved) = (0, 0, 0, 0);
        for _ in 0..20_000 {
            let columns = 1 + random.below(4);
            let old = rows(&mut random, columns, &[]);
            let permuted = random.below(3) == 0;
            let new = if permuted {
                let mut new = old.clone();
                random.shuffle(&mut new);
                if let Some(row) = new.first_mut()
                    && random.below(2) == 0
                {
                    row.cells[random.below(columns)] = "edited".into();
                }
                new
            } else {
                rows(&mut random, columns, &old)
            };
            let plan = changes(&old, &new);
            let (native, messages) = apply(&old, &new, &plan);
            assert_eq!(native, cells(&new), "{old:?} -> {new:?}: {plan:?}");
            let before = by_key_only(&old, &new);
            assert!(
                messages <= rebuild(&old, &new),
                "{old:?} -> {new:?}: {plan:?}"
            );
            assert!(messages <= before, "{old:?} -> {new:?}: {plan:?}");
            if permuted {
                permutations += 1;
                assert!(
                    plan.iter()
                        .all(|change| matches!(change, Change::Cell { .. }))
                        || messages <= old.len() * columns,
                    "{old:?} -> {new:?}: {plan:?}"
                );
            } else {
                structural += 1;
            }
            if messages < before {
                cheaper += 1;
                saved += before - messages;
            }
        }
        eprintln!(
            "{permutations} permutations, {structural} structural changes; \
             {cheaper} plans cheaper than the keyed plan, saving {saved} messages"
        );
        assert!(permutations > 5000 && structural > 10_000 && cheaper > 2000);
    }

    // The model test for data-1's incremental plans: replacing a random
    // range of a random report and rewriting rows outside it, as a sync
    // that read only those rows plans it, reaches the new rows with live
    // indices, never sends more than a rebuild, and plans only the range
    // and the rewritten rows.
    #[test]
    fn range_plans_match_a_rebuild_and_touch_only_the_range() {
        let mut random = Random(0x6A09_E667_F3BC_C908);
        let mut ranged = 0;
        for _ in 0..20_000 {
            let columns = 1 + random.below(4);
            let old = rows(&mut random, columns, &[]);
            let start = random.below(old.len() + 1);
            let removed = random.below(old.len() - start + 1);
            // New rows for the range, with keys no other row uses.
            let mut middle = rows(&mut random, columns, &old[start..start + removed]);
            for row in &mut middle {
                if old[..start]
                    .iter()
                    .chain(&old[start + removed..])
                    .any(|other| other.key == row.key)
                {
                    row.key.insert(0, 'm');
                }
            }
            let mut new: Vec<Row> = old[..start]
                .iter()
                .chain(&middle)
                .chain(&old[start + removed..])
                .cloned()
                .collect();
            let inserted = middle.len();
            let mut rewritten = Vec::new();
            for index in (0..new.len()).filter(|&index| !(start..start + inserted).contains(&index))
            {
                if random.below(4) == 0 {
                    rewritten.push((index, new[index].clone()));
                    let column = random.below(columns);
                    new[index].cells[column] = TEXTS[random.below(TEXTS.len())].into();
                }
            }
            let whole = start == 0 && removed == old.len() && rewritten.is_empty();
            let plan = plan_update(
                old.len(),
                start,
                &old[start..start + removed],
                &rewritten,
                &new,
            );
            let (native, messages) = apply(&old, &new, &plan);
            assert_eq!(native, cells(&new), "{old:?} -> {new:?}: {plan:?}");
            assert!(
                messages <= rebuild(&old, &new),
                "{old:?} -> {new:?}: {plan:?}"
            );
            if !whole && !plan.contains(&Change::Clear) {
                ranged += 1;
                for change in &plan {
                    let row = match *change {
                        Change::Delete(index) => {
                            assert!((start..start + removed).contains(&index), "{plan:?}");
                            continue;
                        }
                        Change::Insert(row) | Change::Cell { row, .. } => row,
                        Change::Clear => unreachable!(),
                    };
                    assert!(
                        (start..start + inserted).contains(&row)
                            || rewritten.iter().any(|(index, _)| *index == row),
                        "{plan:?} touches row {row} outside {start}..{}",
                        start + inserted
                    );
                }
            }
        }
        assert!(ranged > 10_000, "{ranged}");
    }
}
