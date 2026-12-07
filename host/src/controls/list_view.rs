//! The report projection keeps native indices private and uses Roc keys for identity.

use crate::Result;
use crate::layout::scale;
use crate::wire::{Key, Kind, Node, Tree};
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::rc::Rc;

pub(crate) const AUTO_CAP_DIP: i32 = 360;
pub(crate) const MIN_COLUMN_DIP: i32 = 48;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ColumnWidth {
    Auto,
    Fixed(u32),
    /// Flex column with positive relative weight (`Fill` => `Fill(1)`).
    Fill(u32),
}

impl ColumnWidth {
    pub(crate) fn parse(value: &str) -> Result<Self> {
        match value {
            "auto" => Ok(Self::Auto),
            "fill" => Ok(Self::Fill(1)),
            _ if value.starts_with("fill:") => {
                let weight = value[5..].parse::<u32>().ok().filter(|&w| w > 0).ok_or(
                    "report column width must be Auto, Fill, Weighted(>0), or a positive DIP value",
                )?;
                Ok(Self::Fill(weight))
            }
            _ => {
                let dip = value.parse::<u32>().ok().filter(|&dip| dip > 0).ok_or(
                    "report column width must be Auto, Fill, Weighted(>0), or a positive DIP value",
                )?;
                Ok(Self::Fixed(dip))
            }
        }
    }

    #[cfg(windows)]
    pub(crate) fn is_auto(self) -> bool {
        matches!(self, Self::Auto)
    }

    #[cfg(windows)]
    pub(crate) fn is_fill(self) -> bool {
        matches!(self, Self::Fill(_))
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum RowDensity {
    Compact,
    #[default]
    Standard,
    Comfortable,
}

impl RowDensity {
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("compact") => Self::Compact,
            Some("comfortable") => Self::Comfortable,
            _ => Self::Standard,
        }
    }

    pub(crate) fn row_dip(self) -> i32 {
        match self {
            Self::Compact => 24,
            Self::Standard => 34,
            Self::Comfortable => 42,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum CellTone {
    #[default]
    Primary,
    Secondary,
    Accent,
    Positive,
    Warning,
    Critical,
}

impl CellTone {
    #[cfg(windows)]
    pub(crate) const ALL: [Self; 6] = [
        Self::Primary,
        Self::Secondary,
        Self::Accent,
        Self::Positive,
        Self::Warning,
        Self::Critical,
    ];

    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("secondary") => Self::Secondary,
            Some("accent") => Self::Accent,
            Some("positive") => Self::Positive,
            Some("warning") => Self::Warning,
            Some("critical") => Self::Critical,
            _ => Self::Primary,
        }
    }

    #[cfg(windows)]
    pub(crate) fn index(self) -> usize {
        self as usize
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum CellPresentation {
    #[default]
    Plain,
    Pill,
    Heat(u8),
}

impl CellPresentation {
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("pill") => Self::Pill,
            Some("heat-1") => Self::Heat(0),
            Some("heat-2") => Self::Heat(1),
            Some("heat-3") => Self::Heat(2),
            Some("heat-4") => Self::Heat(3),
            Some("heat-5") => Self::Heat(4),
            Some("heat-6") => Self::Heat(5),
            _ => Self::Plain,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct CellStyle {
    pub(crate) tone: CellTone,
    pub(crate) presentation: CellPresentation,
}

impl CellStyle {
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn is_pill(self) -> bool {
        self.presentation == CellPresentation::Pill
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn heat_level(self) -> Option<usize> {
        match self.presentation {
            CellPresentation::Heat(level) => Some(usize::from(level)),
            _ => None,
        }
    }
}

#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) type TableStyles = Rc<RefCell<Vec<Vec<CellStyle>>>>;

/// Compute pixel widths for every column, distributing remaining client width
/// proportionally across any `Fill`/`Weighted` columns so the total fills
/// `client_width` with zero trailing empty header stub.
pub(crate) fn compute_column_widths(
    specs: &[ColumnWidth],
    auto_widths: &[i32],
    client_width: Option<i32>,
    dpi: u32,
) -> Vec<i32> {
    let min_px = scale(dpi, MIN_COLUMN_DIP).max(1);
    let cap_px = scale(dpi, AUTO_CAP_DIP).max(min_px);
    let mut widths = vec![0i32; specs.len()];
    let mut flex = Vec::new();
    let mut non_flex_sum: i64 = 0;

    for (index, &spec) in specs.iter().enumerate() {
        match spec {
            ColumnWidth::Fixed(dip) => {
                let px = scale(dpi, dip.min(32767) as i32);
                widths[index] = px;
                non_flex_sum += i64::from(px);
            }
            ColumnWidth::Auto => {
                let px = auto_widths
                    .get(index)
                    .copied()
                    .unwrap_or(0)
                    .clamp(min_px, cap_px);
                widths[index] = px;
                non_flex_sum += i64::from(px);
            }
            ColumnWidth::Fill(weight) => {
                flex.push((index, u64::from(weight.max(1))));
            }
        }
    }

    if flex.is_empty() {
        return widths;
    }

    let Some(client) = client_width.filter(|&w| w > 0) else {
        for (index, _) in flex {
            widths[index] = min_px;
        }
        return widths;
    };

    let remaining = (i64::from(client) - non_flex_sum).max(0);
    let min_i64 = i64::from(min_px);
    if remaining <= (flex.len() as i64) * min_i64 {
        for (index, _) in flex {
            widths[index] = min_px;
        }
        return widths;
    }

    let mut active = flex;
    let mut pool = remaining;
    loop {
        let total_weight: u64 = active.iter().map(|&(_, weight)| weight).sum();
        let mut pinned = false;
        let mut next_active = Vec::with_capacity(active.len());
        for (index, weight) in active {
            let share = (i128::from(pool) * i128::from(weight) / i128::from(total_weight)) as i64;
            if share < min_i64 {
                widths[index] = min_px;
                pool -= min_i64;
                pinned = true;
            } else {
                next_active.push((index, weight));
            }
        }
        if !pinned || next_active.is_empty() {
            let total_weight: u64 = next_active.iter().map(|&(_, weight)| weight).sum();
            let last_pos = next_active.len().saturating_sub(1);
            let mut assigned: i64 = 0;
            for (pos, (index, weight)) in next_active.into_iter().enumerate() {
                let share = if pos == last_pos {
                    pool - assigned
                } else {
                    (i128::from(pool) * i128::from(weight) / i128::from(total_weight)) as i64
                };
                widths[index] = share.clamp(min_i64, i64::from(i32::MAX)) as i32;
                assigned += share;
            }
            break;
        }
        active = next_active;
    }

    widths
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum ColumnAlign {
    #[default]
    Start,
    Center,
    End,
}

impl ColumnAlign {
    pub(crate) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("center") => Self::Center,
            Some("end") => Self::End,
            _ => Self::Start,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Column {
    pub(crate) key: String,
    pub(crate) heading: String,
    pub(crate) width: ColumnWidth,
    pub(crate) align: ColumnAlign,
    pub(crate) tabular: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Row {
    pub(crate) key: String,
    pub(crate) mount: Key,
    pub(crate) cells: Vec<String>,
    pub(crate) styles: Vec<CellStyle>,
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
                    let width = ColumnWidth::parse(node.attr("list-width").unwrap_or("auto"))?;
                    let align = ColumnAlign::parse(node.attr("list-align"));
                    let tabular = node.attr("list-numerals") == Some("tabular");
                    columns.push(Column {
                        key: key_value.into(),
                        heading: caption(tree, key)?,
                        width,
                        align,
                        tabular,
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
    for (expected, (cell, tag)) in elements(tree, key).enumerate() {
        if tag != cell_tag {
            return Err(format!("report row {key_value:?} contains {tag}"));
        }
        let cell_node = tree.node(cell);
        let column = item_key(cell_node)?;
        let index = if columns
            .get(expected)
            .is_some_and(|col| col.key.as_str() == column)
        {
            expected
        } else {
            *by_key.get(column).ok_or_else(|| {
                format!("report row {key_value:?} names unknown column {column:?}")
            })?
        };
        let style = CellStyle {
            tone: CellTone::parse(cell_node.attr("cell-tone")),
            presentation: CellPresentation::parse(cell_node.attr("cell-presentation")),
        };
        if cells[index]
            .replace((caption(tree, cell)?, style, cell))
            .is_some()
        {
            return Err(format!(
                "report row {key_value:?} repeats column {column:?}"
            ));
        }
    }
    let mut text_cells = Vec::with_capacity(columns.len());
    let mut styles = Vec::with_capacity(columns.len());
    let mut mounted = Vec::with_capacity(columns.len());
    for (value, column) in cells.into_iter().zip(columns) {
        let (text, style, cell) = value.ok_or_else(|| {
            format!(
                "report row {key_value:?} is missing column {:?}",
                column.key
            )
        })?;
        text_cells.push(text);
        styles.push(style);
        mounted.push(cell);
    }
    Ok(Row {
        key: key_value,
        mount: key,
        cells: text_cells,
        styles,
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
    let children = &tree.node(key).children;
    if children.len() == 1
        && let Some(&first) = children.first()
    {
        let child = tree.node(first);
        if matches!(child.kind, Kind::Text) {
            if child.text.contains('\0') {
                return Err("report text contains a NUL".into());
            }
            return Ok(child.text.clone());
        }
    }
    let mut text = String::new();
    for &child_key in children {
        let child = tree.node(child_key);
        match child.kind {
            Kind::Element(_) => return Err("report headings and cells hold text only".into()),
            Kind::Text => {
                if child.text.contains('\0') {
                    return Err("report text contains a NUL".into());
                }
                text.push_str(&child.text);
            }
            Kind::Comment => {}
        }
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

pub(crate) use super::collection::increasing;

#[cfg(windows)]
mod native {
    use super::super::collection::{self, Class, Delta, Items, child_of, common_ends};
    use super::{
        Change, Column, ColumnAlign, Key, Kind, Report, Result, Row, RowDensity, TableStyles, Tree,
        check_size, compute_column_widths, plan_update, read_row, tags,
    };
    use crate::layout::scale;
    use crate::win32::{addr_of, text_width, wide};
    use crate::work::Op;
    use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
    use windows_sys::Win32::Graphics::Gdi::{GetDC, HDC, HFONT, HGDIOBJ, ReleaseDC, SelectObject};
    use windows_sys::Win32::UI::Controls::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetClientRect, GetWindowRect, SendMessageW};

    pub(crate) const HEADER_DIP: i32 = 32;

    #[cfg(test)]
    thread_local! {
        static LIVE_IMAGELISTS: std::cell::Cell<isize> = const { std::cell::Cell::new(0) };
    }

    #[cfg(test)]
    pub(crate) fn live_imagelist_count() -> isize {
        LIVE_IMAGELISTS.with(std::cell::Cell::get)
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
        /// Client width last used for flex column distribution.
        last_client_width: Option<i32>,
        measured: Measured,
        /// Text widths by string, so repeated cell values are measured once.
        text_widths: TextWidths,
        /// Each mounted row's index by its element.
        rows_at: HashMap<Key, usize>,
        /// Each mounted row's index by its key, for O(1) duplicate and selection lookups.
        keys: HashMap<String, usize>,
        /// Whether `items` is the projection of the tree as of the last
        /// sync, so the next sync can read only what changed since.
        current: bool,
        /// The header item that shows a sort arrow, and whether it points
        /// up (ascending).
        sort: Option<(usize, bool)>,
        /// Active row density.
        density: RowDensity,
        /// Last `(density, dpi)` applied to the row-height image list.
        density_applied: Option<(RowDensity, u32)>,
        /// Owned 1px-wide image list controlling `LVS_REPORT` row height.
        row_height_imagelist: Option<HIMAGELIST>,
        /// The height of a row as the list view lays them out, read once a
        /// row exists and again after a font, DPI or density change.
        row_height: Option<i32>,
        /// Per-row, per-column cell styles shared with custom draw.
        styles: TableStyles,
        /// HWND where `styles` is currently registered.
        styles_hwnd: Option<HWND>,
        /// Last RTL setting applied to column and header alignment flags.
        rtl: bool,
    }

    impl Drop for ListView {
        fn drop(&mut self) {
            if let Some(hwnd) = self.styles_hwnd.take() {
                crate::theme::set_list_styles(hwnd, None);
                crate::theme::set_list_tabular(hwnd, Vec::new());
            }
            if let Some(himl) = self.row_height_imagelist.take() {
                // SAFETY: `ListView` owns this image list (`LVS_SHAREIMAGELISTS` keeps
                // ComCtl32 from destroying it on `WM_DESTROY`).
                unsafe { ImageList_Destroy(himl) };
                #[cfg(test)]
                LIVE_IMAGELISTS.with(|count| count.set(count.get() - 1));
            }
        }
    }

    /// Text widths kept in step with the mounted rows, so a change measures
    /// only the cells it writes.
    #[derive(Default)]
    struct Measured {
        /// The font and DPI the widths were measured with.
        font: Option<(usize, u32)>,
        /// Each auto column's heading width; 0 for fixed and fill columns.
        headings: Vec<i32>,
        /// Each row's auto column cell widths, in native order; 0 for fixed
        /// and fill columns.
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

    /// The most strings one generation of `TextWidths` holds. Two
    /// generations are kept, so at most twice this many are remembered.
    const TEXT_WIDTHS_LIMIT: usize = 4096;

    /// Widths in two generations. When the recent one fills it becomes the
    /// older one, and a width found in the older one moves back to the
    /// recent one, so values still in use survive while a long stream of
    /// unique values is forgotten. Clearing everything instead made a list
    /// with more than the limit's distinct values measure even repeated
    /// values again after every clear.
    #[derive(Default)]
    struct Generations {
        recent: HashMap<String, i32>,
        older: HashMap<String, i32>,
    }

    impl Generations {
        fn get(&mut self, text: &str) -> Option<i32> {
            if let Some(&width) = self.recent.get(text) {
                return Some(width);
            }
            let width = self.older.remove(text)?;
            self.insert(text, width);
            Some(width)
        }

        fn insert(&mut self, text: &str, width: i32) {
            if self.recent.len() >= TEXT_WIDTHS_LIMIT {
                self.older = std::mem::take(&mut self.recent);
            }
            self.recent.insert(text.to_owned(), width);
        }

        fn clear(&mut self) {
            self.recent.clear();
            self.older.clear();
        }

        #[cfg(test)]
        fn len(&self) -> usize {
            self.recent.len() + self.older.len()
        }
    }

    /// A width used now and then survives a stream of unique values far
    /// longer than one generation, and the cache never holds more than two
    /// generations.
    #[test]
    fn widths_in_use_survive_a_stream_of_unique_values() {
        let mut widths = Generations::default();
        widths.insert("Pending", 7);
        for n in 0..TEXT_WIDTHS_LIMIT * 5 {
            widths.insert(&format!("unique {n}"), 1);
            if n % (TEXT_WIDTHS_LIMIT / 2) == 0 {
                assert_eq!(widths.get("Pending"), Some(7), "after {n} unique values");
            }
            assert!(widths.len() <= TEXT_WIDTHS_LIMIT * 2);
        }
        assert_eq!(widths.get("Pending"), Some(7));
        assert_eq!(widths.get("unique 0"), None);
        widths.clear();
        assert_eq!(widths.len(), 0);
    }

    /// Measured text widths by string for one font and DPI, so a value
    /// repeated across cells (a status, a date) is measured once. Widths
    /// are the bare text; a pill's padding is added on top.
    #[derive(Default)]
    struct TextWidths {
        font: Option<(usize, u32)>,
        plain: Generations,
        tabular: Generations,
    }

    impl TextWidths {
        /// Forget every width unless they were measured with `font` at `dpi`.
        fn use_font(&mut self, font: HFONT, dpi: u32) {
            let key = Some((font as usize, dpi));
            if self.font != key {
                self.font = key;
                self.plain.clear();
                self.tabular.clear();
            }
        }

        fn get(&mut self, text: &str, tabular: bool) -> Option<i32> {
            if tabular {
                self.tabular.get(text)
            } else {
                self.plain.get(text)
            }
        }

        fn remember(&mut self, text: &str, tabular: bool, width: i32) {
            let widths = if tabular {
                &mut self.tabular
            } else {
                &mut self.plain
            };
            widths.insert(text, width);
        }
    }

    /// The list's DC with its font selected, acquired on the first
    /// measurement and released on drop.
    struct Measure<'a> {
        hwnd: HWND,
        font: HFONT,
        dc: HDC,
        original: HGDIOBJ,
        known: &'a mut TextWidths,
    }

    impl<'a> Measure<'a> {
        fn new(hwnd: HWND, font: HFONT, dpi: u32, known: &'a mut TextWidths) -> Self {
            known.use_font(font, dpi);
            Self {
                hwnd,
                font,
                dc: null_mut(),
                original: null_mut(),
                known,
            }
        }

        fn width(&mut self, text: &str, tabular: bool) -> Result<i32> {
            if let Some(width) = self.known.get(text, tabular) {
                return Ok(width);
            }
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
            let width = if tabular {
                crate::style::native::tabular_text_width(self.dc, text)
            } else {
                text_width(self.dc, text)
            };
            self.known.remember(text, tabular, width);
            Ok(width)
        }

        fn cell_width(&mut self, text: &str, pill: bool, tabular: bool, dpi: u32) -> Result<i32> {
            let width = self.width(text, tabular)?;
            Ok(if pill {
                width.saturating_add(scale(dpi, 16))
            } else {
                width
            })
        }

        /// Each auto column's cell width in `row`, and 0 for fixed and fill columns.
        fn row(&mut self, columns: &[Column], row: &Row, dpi: u32) -> Result<Vec<i32>> {
            columns
                .iter()
                .enumerate()
                .map(|(index, column)| {
                    if !column.width.is_auto() {
                        return Ok(0);
                    }
                    let pill = row.styles.get(index).is_some_and(|style| style.is_pill());
                    self.cell_width(&row.cells[index], pill, column.tabular, dpi)
                })
                .collect()
        }
    }

    impl Drop for Measure<'_> {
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
            let header = send(hwnd, LVM_GETHEADER, 0, 0) as HWND;
            if !header.is_null() {
                crate::theme::attach_header(header);
            }
        }

        /// Apply the configured row density via an owned 1px-wide small image list.
        pub(crate) fn sync_density(&mut self, hwnd: HWND, dpi: u32, density: RowDensity) -> bool {
            self.density = density;
            if self.density_applied == Some((density, dpi)) {
                return false;
            }
            self.row_height = None;
            let row_px = scale(dpi, density.row_dip()).max(1);
            // SAFETY: Create a private 1px-wide image list whose height controls LVS_REPORT row height.
            let next = unsafe { ImageList_Create(1, row_px, ILC_COLOR32, 1, 0) };
            if next == 0 {
                return false;
            }
            #[cfg(test)]
            LIVE_IMAGELISTS.with(|count| count.set(count.get() + 1));
            send(hwnd, LVM_SETIMAGELIST, LVSIL_SMALL as usize, next);
            if let Some(old) = self.row_height_imagelist.replace(next) {
                // SAFETY: `old` is detached from `hwnd` and owned by `ListView`.
                unsafe { ImageList_Destroy(old) };
                #[cfg(test)]
                LIVE_IMAGELISTS.with(|count| count.set(count.get() - 1));
            }
            self.density_applied = Some((density, dpi));
            true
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
            let density = RowDensity::parse(tree.node(key).attr("row-density"));
            self.sync_density(hwnd, dpi, density);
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
            let mut last_top: Option<Key> = None;
            for (key, structure) in keys {
                if key == root {
                    restructured |= structure;
                    continue;
                }
                let Some(top) = child_of(tree, root, key) else {
                    return Ok(None);
                };
                if last_top == Some(top) {
                    continue;
                }
                last_top = Some(top);
                if self.items.column_mounts.contains(&top) {
                    return Ok(None);
                }
                dirty.insert(top);
            }
            let old = &self.items.rows;
            let mounts = &self.items.column_mounts;
            let columns_moved = || {
                delta
                    .moved
                    .iter()
                    .chain(delta.removed.iter())
                    .any(|key| mounts.contains(key))
            };
            let items = Items {
                owner: root,
                old: |index: usize| old[index].mount,
                len: old.len(),
                at: |key| self.rows_at.get(&key).copied(),
                head: mounts.last().copied(),
                classify: |key| {
                    Ok(match tree.node(key).kind {
                        Kind::Element(_) => Class::Item,
                        _ => Class::Skip,
                    })
                },
            };
            let spliced = if restructured && !columns_moved() {
                collection::splice(tree, &items, delta)?
            } else {
                None
            };
            let (start, removed, keys) = if let Some(splice) = spliced {
                (splice.start, splice.removed, splice.keys)
            } else if restructured {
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
                // A row that kept its element and its cells is still what
                // it was.
                if let Some(&index) = self.rows_at.get(&key)
                    && !dirty.contains(&key)
                {
                    rows.push(old[index].clone());
                    continue;
                }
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
                if !arriving.insert(key) || (self.keys.contains_key(key) && !leaving.contains(key))
                {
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
                        mask: LVCF_TEXT | LVCF_FMT,
                        fmt: lv_align_fmt(column.align, self.rtl),
                        pszText: heading.as_mut_ptr(),
                        ..LVCOLUMNW::default()
                    };
                    if send(hwnd, LVM_INSERTCOLUMNW, index, addr_of(&mut native)) < 0 {
                        return Err("could not insert a report column".into());
                    }
                }
                apply_column_alignments(hwnd, desired, self.rtl);
                crate::theme::set_list_tabular(
                    hwnd,
                    desired.iter().map(|column| column.tabular).collect(),
                );
                self.items.rows.clear();
                self.rows_at.clear();
                self.keys.clear();
                self.widths.clear();
                self.last_client_width = None;
                self.measured = Measured::default();
                self.styles.borrow_mut().clear();
                // New header items show no arrow.
                self.sort = None;
                (start, removed) = (0, 0);
            }
            if self.styles_hwnd != Some(hwnd) {
                if let Some(previous) = self.styles_hwnd.replace(hwnd) {
                    crate::theme::set_list_styles(previous, None);
                    crate::theme::set_list_tabular(previous, Vec::new());
                }
                crate::theme::set_list_styles(hwnd, Some(self.styles.clone()));
                if !replaced_columns {
                    crate::theme::set_list_tabular(
                        hwnd,
                        self.items
                            .columns
                            .iter()
                            .map(|column| column.tabular)
                            .collect(),
                    );
                }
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
            {
                let mut published = self.styles.borrow_mut();
                published.splice(
                    start..start + removed,
                    self.items.rows[start..start + inserted]
                        .iter()
                        .map(|row| row.styles.clone()),
                );
                for (index, _) in &rewritten {
                    published[*index] = self.items.rows[*index].styles.clone();
                }
            }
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

            // Track rows whose cell styles changed even if their text did not,
            // so custom draw repaints updated tones/pills immediately.
            let has_clear = plan.iter().any(|change| matches!(change, Change::Clear));
            let mut style_invalidations: Vec<usize> = Vec::new();
            let mut pill_remeasure: Vec<(usize, usize)> = Vec::new();
            let style_candidates = rewritten.len()
                + if inserted == removed {
                    old_mid.len()
                } else {
                    0
                };
            let touched_rows: Option<HashSet<usize>> =
                (!has_clear && style_candidates > 16 && plan.len() > 16).then(|| {
                    plan.iter()
                        .filter_map(|change| match *change {
                            Change::Insert(row) | Change::Cell { row, .. } => Some(row),
                            Change::Clear | Change::Delete(_) => None,
                        })
                        .collect()
                });
            let plan_touched_row = |target: usize| {
                if has_clear {
                    return true;
                }
                if let Some(touched) = &touched_rows {
                    return touched.contains(&target);
                }
                plan.iter().any(|change| match *change {
                    Change::Clear => true,
                    Change::Insert(row) | Change::Cell { row, .. } => row == target,
                    Change::Delete(_) => false,
                })
            };
            for (index, old) in &rewritten {
                let current = &self.items.rows[*index];
                if old.styles != current.styles {
                    if !plan_touched_row(*index) {
                        style_invalidations.push(*index);
                    }
                    for (column, (before, after)) in
                        old.styles.iter().zip(&current.styles).enumerate()
                    {
                        if before.is_pill() != after.is_pill()
                            && self.items.columns[column].width.is_auto()
                            && old.cells[column] == current.cells[column]
                        {
                            pill_remeasure.push((*index, column));
                        }
                    }
                }
            }
            if inserted == removed {
                for (offset, old) in old_mid.iter().enumerate() {
                    let index = start + offset;
                    let current = &self.items.rows[index];
                    if old.styles != current.styles && !plan_touched_row(index) {
                        style_invalidations.push(index);
                    }
                }
            }

            // Keep the measured widths in step with each native change, so
            // only written cells are measured again.
            let incremental = self.measured.font == Some((font as usize, dpi));
            let mut measure = Measure::new(hwnd, font, dpi, &mut self.text_widths);
            let desired = &self.items;
            let structural_edits = plan
                .iter()
                .filter(|change| matches!(change, Change::Delete(_) | Change::Insert(_)))
                .count();
            // Any change of more than a few rows or cells repaints once at
            // the end rather than once per native message: each
            // LVM_SETITEMTEXTW invalidates its row as much as an insert does.
            let bulk_redraw = plan.len() > 8 || (has_clear && desired.rows.len() > 8);
            let bulk_measure = incremental && structural_edits > 8 && !has_clear;
            if bulk_measure {
                let old_mid_widths: Vec<Vec<i32>> = self
                    .measured
                    .rows
                    .splice(start..start + removed, std::iter::empty())
                    .collect();
                let mut reusable: HashMap<&str, (&Row, Vec<i32>)> =
                    HashMap::with_capacity(old_mid.len());
                for (row, widths) in old_mid.iter().zip(old_mid_widths) {
                    for (column, &width) in widths.iter().enumerate() {
                        self.measured.forget(column, width);
                    }
                    reusable.insert(row.key.as_str(), (row, widths));
                }
                let mut new_mid_widths = Vec::with_capacity(inserted);
                for row in &desired.rows[start..start + inserted] {
                    let widths = match reusable.remove(row.key.as_str()) {
                        Some((old, widths))
                            if old.cells == row.cells
                                && old
                                    .styles
                                    .iter()
                                    .zip(&row.styles)
                                    .all(|(a, b)| a.is_pill() == b.is_pill()) =>
                        {
                            widths
                        }
                        _ => measure.row(&desired.columns, row, dpi)?,
                    };
                    self.measured.count(&widths);
                    new_mid_widths.push(widths);
                }
                self.measured.rows.splice(start..start, new_mid_widths);
            }
            struct RedrawGuard(HWND, bool);
            impl Drop for RedrawGuard {
                fn drop(&mut self) {
                    if self.1 {
                        crate::native::set_redraw(self.0, true);
                        crate::native::invalidate(self.0, false);
                    }
                }
            }
            // Suppress per-row repaints during the bulk change. Inside a
            // sync the list stays held until arrange has placed it, so it
            // repaints once, after its move; outside one it resumes here.
            let held = bulk_redraw && crate::native::hold_redraw(hwnd);
            let _redraw = RedrawGuard(hwnd, bulk_redraw && !held);
            if bulk_redraw {
                if !held {
                    crate::native::set_redraw(hwnd, false);
                }
                if !has_clear && desired.rows.len() > old_len {
                    preallocate_items(hwnd, desired.rows.len());
                }
            }
            let mut wide_buf = Vec::new();
            for change in &plan {
                match *change {
                    Change::Clear => {
                        native_ok(send(hwnd, LVM_DELETEALLITEMS, 0, 0), "clear the report")?;
                        if desired.rows.len() > 8 {
                            preallocate_items(hwnd, desired.rows.len());
                        }
                        self.measured.rows.clear();
                        for counts in &mut self.measured.columns {
                            counts.clear();
                        }
                    }
                    Change::Delete(index) => {
                        native_ok(send(hwnd, LVM_DELETEITEM, index, 0), "delete a report row")?;
                        if incremental && !bulk_measure {
                            let widths = self.measured.rows.remove(index);
                            for (column, width) in widths.into_iter().enumerate() {
                                self.measured.forget(column, width);
                            }
                        }
                    }
                    Change::Insert(index) => {
                        let row = &desired.rows[index];
                        insert(hwnd, index, row, &mut wide_buf)?;
                        if incremental && !bulk_measure {
                            let widths = measure.row(&desired.columns, row, dpi)?;
                            self.measured.count(&widths);
                            self.measured.rows.insert(index, widths);
                        }
                    }
                    Change::Cell { row, column } => {
                        let text = &desired.rows[row].cells[column];
                        set_cell(hwnd, row, column, text, &mut wide_buf)?;
                        if incremental
                            && (!bulk_measure || !(start..start + inserted).contains(&row))
                            && desired.columns[column].width.is_auto()
                        {
                            let pill = desired.rows[row]
                                .styles
                                .get(column)
                                .is_some_and(|style| style.is_pill());
                            let width = measure.cell_width(
                                text,
                                pill,
                                desired.columns[column].tabular,
                                dpi,
                            )?;
                            let old =
                                std::mem::replace(&mut self.measured.rows[row][column], width);
                            self.measured.forget(column, old);
                            *self.measured.columns[column].entry(width).or_default() += 1;
                        }
                    }
                }
            }
            if incremental {
                for &(row, column) in &pill_remeasure {
                    let text = &desired.rows[row].cells[column];
                    let pill = desired.rows[row]
                        .styles
                        .get(column)
                        .is_some_and(|style| style.is_pill());
                    let width =
                        measure.cell_width(text, pill, desired.columns[column].tabular, dpi)?;
                    let old = std::mem::replace(&mut self.measured.rows[row][column], width);
                    self.measured.forget(column, old);
                    *self.measured.columns[column].entry(width).or_default() += 1;
                }
            }
            drop(measure);
            drop(_redraw);

            if !bulk_redraw {
                for row in &style_invalidations {
                    let mut rect = RECT {
                        left: LVIR_BOUNDS as i32,
                        ..RECT::default()
                    };
                    if send(hwnd, LVM_GETITEMRECT, *row, addr_of(&mut rect)) != 0 {
                        crate::native::invalidate_rect(hwnd, &rect, false);
                    }
                }
            }

            let rows = &self.items.rows;
            let keys = &self.keys;
            let find = |key: &str, hint: Option<usize>| {
                hint.filter(|&at| rows.get(at).is_some_and(|row| row.key == key))
                    .or_else(|| keys.get(key).copied())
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
            if replaced_columns || !plan.is_empty() || !pill_remeasure.is_empty() {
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
                scroll_to(hwnd, anchor, dpi, self.density);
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
                self.keys.insert(row.key.clone(), index);
            }
            for (index, _) in rewritten {
                self.keys.insert(rows[*index].key.clone(), *index);
            }
            if inserted != old_mid.len() {
                for (index, row) in rows.iter().enumerate().skip(start + inserted) {
                    self.rows_at.insert(row.mount, index);
                    self.keys.insert(row.key.clone(), index);
                }
            }
        }

        /// The index of the mounted row element `mount`.
        pub(crate) fn row_index(&self, mount: Key) -> Option<usize> {
            self.rows_at.get(&mount).copied()
        }
        /// Update RTL column and header alignment flags when the reading direction changes.
        pub(crate) fn set_rtl(&mut self, hwnd: HWND, rtl: bool) {
            if self.rtl == rtl {
                return;
            }
            self.rtl = rtl;
            if !self.items.columns.is_empty() {
                apply_column_alignments(hwnd, &self.items.columns, rtl);
                crate::native::invalidate(hwnd, false);
            }
        }

        /// Measure every heading and cell again, as after a font or DPI change.
        pub(crate) fn measure(&mut self, hwnd: HWND, font: HFONT, dpi: u32) -> Result<()> {
            self.sync_density(hwnd, dpi, self.density);
            self.row_height = None;
            let columns = &self.items.columns;
            // A font or DPI change can hand back a recycled font handle, so
            // a full measurement never trusts widths from before it.
            self.text_widths = TextWidths::default();
            let mut measure = Measure::new(hwnd, font, dpi, &mut self.text_widths);
            let mut measured = Measured {
                font: Some((font as usize, dpi)),
                headings: columns
                    .iter()
                    .map(|column| {
                        if column.width.is_auto() {
                            measure.width(&column.heading, false)
                        } else {
                            Ok(0)
                        }
                    })
                    .collect::<Result<_>>()?,
                rows: Vec::with_capacity(self.items.rows.len()),
                columns: vec![BTreeMap::new(); columns.len()],
            };
            for row in &self.items.rows {
                let widths = measure.row(columns, row, dpi)?;
                measured.count(&widths);
                measured.rows.push(widths);
            }
            drop(measure);
            self.measured = measured;
            self.last_client_width = None;
            self.apply_widths(hwnd, dpi)
        }

        fn has_flex_columns(&self) -> bool {
            self.items
                .columns
                .iter()
                .any(|column| column.width.is_fill())
        }

        /// Redistribute `Fill`/`Weighted` columns whenever the table's client
        /// width changes (called from `apply_widths` and `Surface::place`).
        pub(crate) fn layout_columns(&mut self, hwnd: HWND, dpi: u32) -> Result<()> {
            if !self.has_flex_columns() {
                return Ok(());
            }
            let client_width = self.fitted_client_width(hwnd, dpi);
            if client_width <= 0 {
                return Ok(());
            }
            if self.last_client_width == Some(client_width)
                && self.widths.len() == self.items.columns.len()
            {
                return Ok(());
            }
            self.apply_widths_for(hwnd, dpi, Some(client_width))
        }

        fn apply_widths(&mut self, hwnd: HWND, dpi: u32) -> Result<()> {
            let client_width = if self.has_flex_columns() {
                let width = self.fitted_client_width(hwnd, dpi);
                (width > 0).then_some(width)
            } else {
                None
            };
            self.apply_widths_for(hwnd, dpi, client_width)
        }

        /// The client width the list view has once its vertical scroll bar
        /// matches its rows: its width less its borders, and less a scroll
        /// bar when its rows overflow the height below its header.
        ///
        /// Its own client rectangle can be stale. A list view hidden or
        /// with its painting held does not fit its scroll bars to a new
        /// size or row count until it shows or resumes, so one held through
        /// the arrange that places it would have its columns fitted to the
        /// width of the scroll bars it had before, and keep them once its
        /// scroll bars change. A horizontal scroll bar is not counted:
        /// flexible columns fill the width, so it shows only when fixed
        /// columns alone are wider than the list.
        fn fitted_client_width(&mut self, hwnd: HWND, dpi: u32) -> i32 {
            use windows_sys::Win32::UI::HiDpi::GetSystemMetricsForDpi;
            use windows_sys::Win32::UI::WindowsAndMessaging::{
                GWL_STYLE, GetWindowLongPtrW, SM_CXVSCROLL, SM_CYHSCROLL, WS_HSCROLL, WS_VSCROLL,
            };
            let metric = |index| {
                // SAFETY: Plain DPI system metric query.
                let value = unsafe { GetSystemMetricsForDpi(index, dpi.max(96)) };
                if value > 0 {
                    value
                } else {
                    scale(dpi, 17).max(1)
                }
            };
            let mut client = RECT::default();
            // SAFETY: The list view is live on this thread and `client` is
            // writable.
            let style = unsafe {
                GetClientRect(hwnd, &mut client);
                GetWindowLongPtrW(hwnd, GWL_STYLE) as u32
            };
            let vertical = metric(SM_CXVSCROLL);
            let horizontal = metric(SM_CYHSCROLL);
            // The scroll bars the list has now are part of its client
            // rectangle's shortfall; the rest is its borders.
            let shown = |bar, size| if style & bar != 0 { size } else { 0 };
            let width = client.right - client.left + shown(WS_VSCROLL, vertical);
            let height = client.bottom - client.top + shown(WS_HSCROLL, horizontal);
            let rows = self.items.rows.len();
            if rows == 0 {
                return width;
            }
            let row_height = match self.row_height {
                Some(height) => height,
                None => {
                    let read = item_height(hwnd);
                    self.row_height = read;
                    read.unwrap_or_else(|| scale(dpi, self.density.row_dip()))
                }
            };
            let body = height - header_height(hwnd);
            if (rows as i64) * i64::from(row_height.max(1)) > i64::from(body) {
                width - vertical
            } else {
                width
            }
        }

        fn apply_widths_for(
            &mut self,
            hwnd: HWND,
            dpi: u32,
            client_width: Option<i32>,
        ) -> Result<()> {
            let specs: Vec<_> = self
                .items
                .columns
                .iter()
                .map(|column| column.width)
                .collect();
            let auto_widths: Vec<_> = self
                .items
                .columns
                .iter()
                .enumerate()
                .map(|(index, column)| {
                    if column.width.is_auto() {
                        self.measured.widest(index).saturating_add(scale(dpi, 28))
                    } else {
                        0
                    }
                })
                .collect();
            let widths = compute_column_widths(&specs, &auto_widths, client_width, dpi);
            let changed = widths
                .iter()
                .enumerate()
                .filter(|&(index, width)| self.widths.get(index) != Some(width))
                .count();
            // A shown list view scrolls and synchronously repaints the
            // rows right of a column inside each LVM_SETCOLUMNWIDTH, a full
            // paint of its visible rows per column. Hold its painting,
            // until the sync or place around this ends if one is open, so
            // the new widths paint once, from WM_PAINT. With no hold open,
            // suspend it here when more than one column paints.
            let held = changed > 0 && crate::native::hold_redraw(hwnd);
            let suspended = !held && changed > 1 && crate::native::shown(hwnd);
            if suspended {
                crate::native::set_redraw(hwnd, false);
            }
            let result = widths.iter().enumerate().try_for_each(|(index, &width)| {
                if self.widths.get(index) == Some(&width) {
                    return Ok(());
                }
                native_ok(
                    send(hwnd, LVM_SETCOLUMNWIDTH, index, width as isize),
                    "set a report column width",
                )
            });
            if suspended {
                crate::native::set_redraw(hwnd, true);
                crate::native::invalidate(hwnd, false);
            }
            result?;
            self.widths = widths;
            self.last_client_width = client_width;
            Ok(())
        }

        pub(crate) fn height(&self, hwnd: HWND, rows: i32, dpi: u32) -> i32 {
            let row_px = scale(dpi, self.density.row_dip());
            let height = item_height(hwnd).unwrap_or(row_px).max(row_px);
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
                .or_else(|| self.keys.get(key).copied())
        }
    }

    fn preallocate_items(hwnd: HWND, count: usize) {
        // SAFETY: Pre-allocate ListView item array without invalidating or scrolling.
        unsafe {
            SendMessageW(
                hwnd,
                LVM_SETITEMCOUNT,
                count,
                (LVSICF_NOINVALIDATEALL | LVSICF_NOSCROLL) as isize,
            );
        }
    }

    fn encode_wide(buf: &mut Vec<u16>, text: &str) {
        buf.clear();
        buf.extend(
            text.encode_utf16()
                .map(|word| if word == 0 { 0xfffd } else { word }),
        );
        buf.push(0);
    }

    fn insert(hwnd: HWND, index: usize, row: &Row, buf: &mut Vec<u16>) -> Result<()> {
        encode_wide(buf, &row.cells[0]);
        let mut item = LVITEMW {
            mask: LVIF_TEXT,
            iItem: index as i32,
            pszText: buf.as_mut_ptr(),
            ..LVITEMW::default()
        };
        if send(hwnd, LVM_INSERTITEMW, 0, addr_of(&mut item)) != index as isize {
            return Err("could not insert a report row at the requested index".into());
        }
        // A new item's subitems start empty.
        for (column, text) in row.cells.iter().enumerate().skip(1) {
            if !text.is_empty() {
                set_cell(hwnd, index, column, text, buf)?;
            }
        }
        Ok(())
    }

    fn set_cell(
        hwnd: HWND,
        row: usize,
        column: usize,
        text: &str,
        buf: &mut Vec<u16>,
    ) -> Result<()> {
        encode_wide(buf, text);
        let mut item = LVITEMW {
            iSubItem: column as i32,
            pszText: buf.as_mut_ptr(),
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

    fn scroll_to(hwnd: HWND, anchor: usize, dpi: u32, density: RowDensity) {
        let top = send(hwnd, LVM_GETTOPINDEX, 0, 0) as i32;
        let height = item_height(hwnd).unwrap_or_else(|| scale(dpi, density.row_dip()));
        let shift = (anchor as i32 - top).saturating_mul(height);
        if shift != 0 {
            send(hwnd, LVM_SCROLL, 0, shift as isize);
        }
    }

    /// The height of a list view's shown header, read from the header
    /// window itself, which is not a list view message.
    fn header_height(hwnd: HWND) -> i32 {
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            FindWindowExW, GWL_STYLE, GetWindowLongPtrW, WS_VISIBLE,
        };
        let mut rect = RECT::default();
        // SAFETY: The list view is live on this thread; its header, if any,
        // is its child, and the rectangle is writable.
        unsafe {
            let header = FindWindowExW(hwnd, null_mut(), WC_HEADERW, std::ptr::null());
            if header.is_null()
                || GetWindowLongPtrW(header, GWL_STYLE) as u32 & WS_VISIBLE == 0
                || GetWindowRect(header, &mut rect) == 0
            {
                return 0;
            }
        }
        rect.bottom - rect.top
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

    fn lv_align_fmt(align: ColumnAlign, rtl: bool) -> i32 {
        match (align, rtl) {
            (ColumnAlign::Center, _) => LVCFMT_CENTER,
            (ColumnAlign::End, false) | (ColumnAlign::Start, true) => LVCFMT_RIGHT,
            (ColumnAlign::Start, false) | (ColumnAlign::End, true) => LVCFMT_LEFT,
        }
    }

    fn hd_align_fmt(align: ColumnAlign, rtl: bool) -> i32 {
        match (align, rtl) {
            (ColumnAlign::Center, _) => HDF_CENTER,
            (ColumnAlign::End, false) | (ColumnAlign::Start, true) => HDF_RIGHT,
            (ColumnAlign::Start, false) | (ColumnAlign::End, true) => HDF_LEFT,
        }
    }

    fn apply_column_alignments(hwnd: HWND, columns: &[Column], rtl: bool) {
        let header = send(hwnd, LVM_GETHEADER, 0, 0) as HWND;
        for (index, column) in columns.iter().enumerate() {
            let mut lv = LVCOLUMNW {
                mask: LVCF_FMT,
                ..LVCOLUMNW::default()
            };
            if send(hwnd, LVM_GETCOLUMNW, index, addr_of(&mut lv)) != 0 {
                let desired = (lv.fmt & !LVCFMT_JUSTIFYMASK) | lv_align_fmt(column.align, rtl);
                if lv.fmt != desired {
                    lv.fmt = desired;
                    send(hwnd, LVM_SETCOLUMNW, index, addr_of(&mut lv));
                }
            }
            if !header.is_null() {
                let mut hd = HDITEMW {
                    mask: HDI_FORMAT,
                    ..HDITEMW::default()
                };
                if send(header, HDM_GETITEMW, index, addr_of(&mut hd)) != 0 {
                    let desired = (hd.fmt & !HDF_JUSTIFYMASK) | hd_align_fmt(column.align, rtl);
                    if hd.fmt != desired {
                        hd.fmt = desired;
                        send(header, HDM_SETITEMW, index, addr_of(&mut hd));
                    }
                }
            }
        }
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
pub(crate) use native::ListView;
#[cfg(all(windows, test))]
pub(crate) use native::live_imagelist_count;

#[cfg(test)]
mod tests {
    use super::*;

    fn row(key: &str, cells: &[&str]) -> Row {
        Row {
            key: key.into(),
            mount: 0,
            cells: cells.iter().map(|cell| (*cell).into()).collect(),
            styles: vec![CellStyle::default(); cells.len()],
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

    use crate::oracle::rng::Rng;

    const TEXTS: [&str; 5] = ["", "a", "b", "longer text", "Été 東京"];

    /// A random list of distinct keys from a small pool, so old and new
    /// share many rows; `keep` reuses an old row's cells for most of them.
    fn rows(random: &mut Rng, columns: usize, keep: &[Row]) -> Vec<Row> {
        let pool = 1 + random.index(24);
        let mut keys: Vec<usize> = (0..pool).filter(|_| random.index(4) != 0).collect();
        match random.index(4) {
            0 => random.shuffle(&mut keys),
            1 => keys.reverse(),
            2 if keys.len() > 1 => {
                let at = random.index(keys.len());
                let key = keys.remove(at);
                keys.insert(random.index(keys.len() + 1), key);
            }
            _ => {}
        }
        keys.into_iter()
            .map(|key| {
                let key = key.to_string();
                if let Some(old) = keep.iter().find(|row| row.key == key)
                    && random.index(3) != 0
                {
                    let mut row = old.clone();
                    if random.index(3) == 0 {
                        row.cells[random.index(columns)] = TEXTS[random.index(TEXTS.len())].into();
                    }
                    return row;
                }
                Row {
                    key,
                    mount: 0,
                    cells: (0..columns)
                        .map(|_| TEXTS[random.index(TEXTS.len())].into())
                        .collect(),
                    styles: vec![CellStyle::default(); columns],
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
        let mut random = Rng::seeded(0x9E37_79B9_7F4A_7C15);
        let (mut permutations, mut structural, mut cheaper, mut saved) = (0, 0, 0, 0);
        for _ in 0..20_000 {
            let columns = 1 + random.index(4);
            let old = rows(&mut random, columns, &[]);
            let permuted = random.index(3) == 0;
            let new = if permuted {
                let mut new = old.clone();
                random.shuffle(&mut new);
                if let Some(row) = new.first_mut()
                    && random.index(2) == 0
                {
                    row.cells[random.index(columns)] = "edited".into();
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
        let mut random = Rng::seeded(0x6A09_E667_F3BC_C908);
        let mut ranged = 0;
        for _ in 0..20_000 {
            let columns = 1 + random.index(4);
            let old = rows(&mut random, columns, &[]);
            let start = random.index(old.len() + 1);
            let removed = random.index(old.len() - start + 1);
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
                if random.index(4) == 0 {
                    rewritten.push((index, new[index].clone()));
                    let column = random.index(columns);
                    new[index].cells[column] = TEXTS[random.index(TEXTS.len())].into();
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

    #[test]
    fn column_width_parsing_accepts_auto_fixed_fill_weighted_and_rejects_invalid() {
        assert_eq!(ColumnWidth::parse("auto").unwrap(), ColumnWidth::Auto);
        assert_eq!(ColumnWidth::parse("120").unwrap(), ColumnWidth::Fixed(120));
        assert_eq!(ColumnWidth::parse("fill").unwrap(), ColumnWidth::Fill(1));
        assert_eq!(ColumnWidth::parse("fill:1").unwrap(), ColumnWidth::Fill(1));
        assert_eq!(ColumnWidth::parse("fill:3").unwrap(), ColumnWidth::Fill(3));
        for bad in [
            "", "0", "-10", "fill:", "fill:0", "fill:-1", "fill:abc", "wide",
        ] {
            assert!(ColumnWidth::parse(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn flex_columns_distribute_exact_client_width_with_zero_trailing_stub() {
        // Equal Fill columns split an odd client width cleanly, remainder to last column.
        let equal = compute_column_widths(
            &[
                ColumnWidth::Fill(1),
                ColumnWidth::Fill(1),
                ColumnWidth::Fill(1),
            ],
            &[0, 0, 0],
            Some(500),
            96,
        );
        assert_eq!(equal, vec![166, 166, 168]);
        assert_eq!(equal.iter().sum::<i32>(), 500);

        // Mixed Fixed + Auto + Weighted columns fill exact client width.
        let mixed = compute_column_widths(
            &[
                ColumnWidth::Fixed(100),
                ColumnWidth::Auto,
                ColumnWidth::Fill(1),
                ColumnWidth::Fill(2),
            ],
            &[0, 90, 0, 0],
            Some(640),
            96,
        );
        assert_eq!(mixed, vec![100, 90, 150, 300]);
        assert_eq!(mixed.iter().sum::<i32>(), 640);

        // Low-weight flex column respects MIN_COLUMN_DIP floor while total still sums exactly.
        let floored = compute_column_widths(
            &[ColumnWidth::Fill(1), ColumnWidth::Fill(100)],
            &[0, 0],
            Some(500),
            96,
        );
        assert_eq!(floored, vec![48, 452]);
        assert_eq!(floored.iter().sum::<i32>(), 500);

        // Narrow viewport clamps each flex column to >= scaled MIN_COLUMN_DIP (144 DPI => 72px).
        let narrow = compute_column_widths(
            &[ColumnWidth::Fill(1), ColumnWidth::Fill(2)],
            &[0, 0],
            Some(100),
            144,
        );
        assert_eq!(narrow, vec![72, 72]);

        // Unarranged (no client width yet) falls back cleanly to MIN_COLUMN_DIP.
        let unarranged = compute_column_widths(
            &[ColumnWidth::Fixed(80), ColumnWidth::Fill(2)],
            &[0, 0],
            None,
            96,
        );
        assert_eq!(unarranged, vec![80, 48]);
    }

    #[test]
    fn row_density_and_cell_tone_parsing_defaults_and_maps_all_variants() {
        assert_eq!(RowDensity::parse(None), RowDensity::Standard);
        assert_eq!(RowDensity::parse(Some("compact")).row_dip(), 24);
        assert_eq!(RowDensity::parse(Some("standard")).row_dip(), 34);
        assert_eq!(RowDensity::parse(Some("comfortable")).row_dip(), 42);
        assert_eq!(RowDensity::parse(Some("unknown")).row_dip(), 34);

        assert_eq!(CellTone::parse(None), CellTone::Primary);
        assert_eq!(CellTone::parse(Some("secondary")), CellTone::Secondary);
        assert_eq!(CellTone::parse(Some("accent")), CellTone::Accent);
        assert_eq!(CellTone::parse(Some("positive")), CellTone::Positive);
        assert_eq!(CellTone::parse(Some("warning")), CellTone::Warning);
        assert_eq!(CellTone::parse(Some("critical")), CellTone::Critical);
        assert_eq!(CellTone::parse(Some("other")), CellTone::Primary);

        assert_eq!(CellPresentation::parse(None), CellPresentation::Plain);
        assert_eq!(
            CellPresentation::parse(Some("plain")),
            CellPresentation::Plain
        );
        assert_eq!(
            CellPresentation::parse(Some("pill")),
            CellPresentation::Pill
        );
        for (index, word) in ["heat-1", "heat-2", "heat-3", "heat-4", "heat-5", "heat-6"]
            .into_iter()
            .enumerate()
        {
            let parsed = CellPresentation::parse(Some(word));
            assert_eq!(parsed, CellPresentation::Heat(index as u8), "{word}");
            let style = CellStyle {
                tone: CellTone::Primary,
                presentation: parsed,
            };
            assert!(!style.is_pill());
            assert_eq!(style.heat_level(), Some(index));
        }
        assert_eq!(
            CellPresentation::parse(Some("heat-7")),
            CellPresentation::Plain
        );
        assert_eq!(
            CellPresentation::parse(Some("unknown")),
            CellPresentation::Plain
        );
    }

    #[test]
    fn report_reads_heat_presentations_on_list_cells() {
        use crate::wire_builder::Commands;
        let mut tree = Tree::new();
        Commands::new()
            .element(1, 0, 0, "ui-list-view")
            .element(2, 1, 0, "ui-list-column")
            .attr(2, "list-key", Some("m"))
            .text(3, 2, 0, "Month")
            .element(4, 1, 0, "ui-list-column")
            .attr(4, "list-key", Some("v"))
            .text(5, 4, 0, "Value")
            .element(10, 1, 0, "ui-list-row")
            .attr(10, "list-key", Some("r1"))
            .element(11, 10, 0, "ui-list-cell")
            .attr(11, "list-key", Some("m"))
            .attr(11, "cell-presentation", Some("heat-1"))
            .text(12, 11, 0, "Jan")
            .element(13, 10, 0, "ui-list-cell")
            .attr(13, "list-key", Some("v"))
            .attr(13, "cell-presentation", Some("heat-6"))
            .text(14, 13, 0, "92%")
            .apply(&mut tree)
            .unwrap();
        let report = Report::read(&tree, tree.key(1).unwrap()).unwrap();
        assert_eq!(report.rows.len(), 1);
        assert_eq!(report.rows[0].styles[0].heat_level(), Some(0));
        assert_eq!(report.rows[0].styles[1].heat_level(), Some(5));
    }

    #[cfg(windows)]
    #[test]
    fn column_alignment_and_tabular_flags_apply_to_list_and_header_in_ltr_and_rtl() {
        use crate::test_host::{CONTENT, TestHost};
        use windows_sys::Win32::Foundation::{HWND, LPARAM};
        use windows_sys::Win32::UI::Controls::*;
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;

        assert_eq!(ColumnAlign::parse(None), ColumnAlign::Start);
        assert_eq!(ColumnAlign::parse(Some("start")), ColumnAlign::Start);
        assert_eq!(ColumnAlign::parse(Some("center")), ColumnAlign::Center);
        assert_eq!(ColumnAlign::parse(Some("end")), ColumnAlign::End);

        let mut host = TestHost::mount("light;0,120,215;system;system", |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-list-view")
                .attr(10, "label", Some("Invoices"))
                .element(11, 10, 0, "ui-list-column")
                .attr(11, "list-key", Some("name"))
                .attr(11, "list-width", Some("fill"))
                .attr(11, "list-align", Some("start"))
                .text(12, 11, 0, "Item")
                .element(13, 10, 0, "ui-list-column")
                .attr(13, "list-key", Some("status"))
                .attr(13, "list-width", Some("100"))
                .attr(13, "list-align", Some("center"))
                .text(14, 13, 0, "Status")
                .element(15, 10, 0, "ui-list-column")
                .attr(15, "list-key", Some("amount"))
                .attr(15, "list-width", Some("120"))
                .attr(15, "list-align", Some("end"))
                .attr(15, "list-numerals", Some("tabular"))
                .text(16, 15, 0, "Amount")
                .element(20, 10, 0, "ui-list-row")
                .attr(20, "list-key", Some("r1"))
                .element(21, 20, 0, "ui-list-cell")
                .attr(21, "list-key", Some("name"))
                .text(22, 21, 0, "License")
                .element(23, 20, 0, "ui-list-cell")
                .attr(23, "list-key", Some("status"))
                .text(24, 23, 0, "Paid")
                .element(25, 20, 0, "ui-list-cell")
                .attr(25, "list-key", Some("amount"))
                .text(26, 25, 0, "$1,234.50");
        });
        let list_key = host.tree.key(10).unwrap();
        let (hwnd, report) = host.surface().report(list_key).unwrap();
        let cols = &report.projection().columns;
        assert_eq!(cols[0].align, ColumnAlign::Start);
        assert!(!cols[0].tabular);
        assert_eq!(cols[1].align, ColumnAlign::Center);
        assert_eq!(cols[2].align, ColumnAlign::End);
        assert!(cols[2].tabular);

        // Verify native LVCOLUMNW and HDITEMW justification flags.
        // SAFETY: Live ListView and its Header on this thread.
        unsafe {
            let header = SendMessageW(hwnd, LVM_GETHEADER, 0, 0) as HWND;
            let expected_lv = [LVCFMT_LEFT, LVCFMT_CENTER, LVCFMT_RIGHT];
            let expected_hd = [HDF_LEFT, HDF_CENTER, HDF_RIGHT];
            for col in 0..3 {
                let mut lv = LVCOLUMNW {
                    mask: LVCF_FMT,
                    ..LVCOLUMNW::default()
                };
                assert_ne!(
                    SendMessageW(
                        hwnd,
                        LVM_GETCOLUMNW,
                        col,
                        (&mut lv as *mut LVCOLUMNW) as LPARAM
                    ),
                    0
                );
                assert_eq!(lv.fmt & LVCFMT_JUSTIFYMASK, expected_lv[col]);

                let mut hd = HDITEMW {
                    mask: HDI_FORMAT,
                    ..HDITEMW::default()
                };
                assert_ne!(
                    SendMessageW(
                        header,
                        HDM_GETITEMW,
                        col,
                        (&mut hd as *mut HDITEMW) as LPARAM
                    ),
                    0
                );
                assert_eq!(hd.fmt & HDF_JUSTIFYMASK, expected_hd[col]);
            }
        }

        // Switching to RTL mirrors Start/End while keeping Center centered.
        let (hwnd_rtl, _) = host.surface().report(list_key).unwrap();
        let mut standalone = ListView::default();
        let update = standalone.read(&host.tree, list_key, false, None).unwrap();
        let font = host.surface().grid_coordinates().1;
        standalone.apply(hwnd_rtl, font, 96, update, None).unwrap();
        standalone.set_rtl(hwnd_rtl, true);
        // SAFETY: Live ListView and its Header on this thread.
        unsafe {
            let header = SendMessageW(hwnd_rtl, LVM_GETHEADER, 0, 0) as HWND;
            let expected_lv_rtl = [LVCFMT_RIGHT, LVCFMT_CENTER, LVCFMT_LEFT];
            let expected_hd_rtl = [HDF_RIGHT, HDF_CENTER, HDF_LEFT];
            for col in 0..3 {
                let mut lv = LVCOLUMNW {
                    mask: LVCF_FMT,
                    ..LVCOLUMNW::default()
                };
                SendMessageW(
                    hwnd_rtl,
                    LVM_GETCOLUMNW,
                    col,
                    (&mut lv as *mut LVCOLUMNW) as LPARAM,
                );
                assert_eq!(lv.fmt & LVCFMT_JUSTIFYMASK, expected_lv_rtl[col]);
                let mut hd = HDITEMW {
                    mask: HDI_FORMAT,
                    ..HDITEMW::default()
                };
                SendMessageW(
                    header,
                    HDM_GETITEMW,
                    col,
                    (&mut hd as *mut HDITEMW) as LPARAM,
                );
                assert_eq!(hd.fmt & HDF_JUSTIFYMASK, expected_hd_rtl[col]);
            }
        }
        let _ = &mut host;
    }
}
