//! UI Automation projection of the grid's controlled selection, values and mounts.

#![allow(non_upper_case_globals)] // UI Automation identifiers follow the Windows SDK spelling.

use crate::accessibility::abi::{FragmentAbi, FragmentRootAbi, HwndOverrideAbi, SimpleAbi};
use crate::accessibility::{Mount, boolean, integer, string, text_changed, unavailable};
use crate::wire::Key;
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::ptr::null_mut;
use std::sync::{Arc, Mutex};
use windows::Win32::Foundation::{E_INVALIDARG, E_NOINTERFACE, HWND};
use windows::Win32::System::Com::SAFEARRAY;
#[cfg(test)]
use windows::Win32::System::Ole::SafeArrayDestroy;
use windows::Win32::System::Variant::{VARENUM, VARIANT, VT_I4, VT_UNKNOWN};
use windows::Win32::UI::Accessibility::*;
use windows::core::{
    BOOL, BSTR, ComObjectInterface, Error, HRESULT, IUnknown, Interface, PCWSTR, implement,
};
use windows_sys::Win32::Foundation::HWND as RawHwnd;

const MAX_ACTIONS: usize = 64;
const MAX_DRAFT: usize = 4096;

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Cell {
    /// The mount key of the cell's row, so a row moving moves its cells.
    pub(crate) row_key: Key,
    pub(crate) column: usize,
    pub(crate) value: String,
    pub(crate) feedback: String,
    pub(crate) read_only: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Row {
    pub(crate) key: Key,
    pub(crate) cells: Arc<[Key]>,
}

/// The cells of a table: a shared base and the cells changed since it was
/// built, so a new table version copies only what changed (data-3).
#[derive(Clone, Default)]
pub(crate) struct Cells {
    base: Arc<BTreeMap<Key, Cell>>,
    /// Cells added or changed since `base`, and `None` for a removed one.
    overlay: BTreeMap<Key, Option<Cell>>,
}

impl Cells {
    pub(crate) fn get(&self, key: &Key) -> Option<&Cell> {
        match self.overlay.get(key) {
            Some(cell) => cell.as_ref(),
            None => self.base.get(key),
        }
    }

    pub(crate) fn contains_key(&self, key: &Key) -> bool {
        self.get(key).is_some()
    }

    /// Every cell in key order.
    pub(crate) fn iter(&self) -> impl Iterator<Item = (Key, &Cell)> + '_ {
        let mut base = self.base.iter().peekable();
        let mut overlay = self.overlay.iter().peekable();
        std::iter::from_fn(move || {
            loop {
                let (key, cell) = match (base.peek(), overlay.peek()) {
                    (None, None) => return None,
                    (Some(_), None) => base.next().map(|(key, cell)| (key, Some(cell)))?,
                    (Some((before, _)), Some((after, _))) if before < after => {
                        base.next().map(|(key, cell)| (key, Some(cell)))?
                    }
                    (Some((before, _)), Some((after, _))) if before == after => {
                        base.next();
                        overlay.next().map(|(key, cell)| (key, cell.as_ref()))?
                    }
                    _ => overlay.next().map(|(key, cell)| (key, cell.as_ref()))?,
                };
                if let Some(cell) = cell {
                    return Some((*key, cell));
                }
            }
        })
    }

    /// The keys whose cell can differ between two versions of a table:
    /// those changed since the shared base, or None when the bases differ.
    fn changed_between<'a>(&'a self, other: &'a Self) -> Option<BTreeSet<Key>> {
        Arc::ptr_eq(&self.base, &other.base).then(|| {
            self.overlay
                .keys()
                .chain(other.overlay.keys())
                .copied()
                .collect()
        })
    }
}

impl std::ops::Index<&Key> for Cells {
    type Output = Cell;

    fn index(&self, key: &Key) -> &Cell {
        self.get(key).expect("a live grid cell")
    }
}

/// The rows, cells, values and feedback of the grid. The grid patches it
/// with only the rows and cells a sync changed, and snapshots share it, so
/// an arrange or a scroll copies nothing and `announce` compares only the
/// cells changed since the last announced version.
#[derive(Clone, Default)]
pub(crate) struct Table {
    pub(crate) headers: Arc<Vec<String>>,
    pub(crate) rows: Arc<Vec<Row>>,
    pub(crate) cells: Cells,
    /// Each row's index, by its mount key.
    row_index: Arc<HashMap<Key, usize>>,
}

impl Table {
    /// A table built from every cell. The caller counts the cells copied.
    pub(crate) fn new(headers: Vec<String>, rows: Vec<Row>, cells: BTreeMap<Key, Cell>) -> Self {
        Self {
            headers: Arc::new(headers),
            row_index: Arc::new(index_rows(&rows)),
            rows: Arc::new(rows),
            cells: Cells {
                base: Arc::new(cells),
                overlay: BTreeMap::new(),
            },
        }
    }

    /// A new version with `rows` in place of the rows, if given, and each
    /// cell of `cells` added, replaced or (for `None`) removed. It shares
    /// the cell base, copying only the cells changed since the base was
    /// built, and folds them into a new base once they outnumber about the
    /// square root of the cells or would be half of them, so each change
    /// copies O(âˆšcells) amortized and never more than a rebuild.
    pub(crate) fn patch(
        &self,
        rows: Option<Vec<Row>>,
        cells: impl IntoIterator<Item = (Key, Option<Cell>)>,
    ) -> Self {
        let cells: Vec<_> = cells.into_iter().collect();
        let mut next = self.clone();
        if let Some(rows) = rows {
            next.row_index = Arc::new(index_rows(&rows));
            next.rows = Arc::new(rows);
        }
        let base = next.cells.base.len();
        let overlay = next.cells.overlay.len();
        if overlay > 32 + base.isqrt() || 2 * (overlay + cells.len()) >= base {
            // Fold every change into a new base, copying each live cell
            // once: no more than building the table again. Folding once
            // the changes outnumber about âˆšcells keeps a run of small
            // edits at O(âˆšcells) copies each, amortized, and a large
            // change folds at once.
            let mut merged = (*next.cells.base).clone();
            let overlay = std::mem::take(&mut next.cells.overlay);
            for (key, cell) in overlay.into_iter().chain(cells) {
                match cell {
                    Some(cell) => merged.insert(key, cell),
                    None => merged.remove(&key),
                };
            }
            crate::work::add(crate::work::Op::UiaSnapshot, merged.len() as u64);
            next.cells.base = Arc::new(merged);
            return next;
        }
        crate::work::add(
            crate::work::Op::UiaSnapshot,
            (next.cells.overlay.len() + cells.len()) as u64,
        );
        for (key, cell) in cells {
            if cell.is_none() && !next.cells.base.contains_key(&key) {
                next.cells.overlay.remove(&key);
            } else {
                next.cells.overlay.insert(key, cell);
            }
        }
        next
    }

    fn row_position(&self, key: Key) -> Option<usize> {
        lookup(true);
        self.row_index.get(&key).copied()
    }

    /// The row index of a live cell: its row's position, by mount key.
    pub(crate) fn row_of(&self, cell: &Cell) -> usize {
        self.row_index[&cell.row_key]
    }

    /// The cells of the row mounted at `key`, to share with a new version.
    pub(crate) fn row_cells(&self, key: Key) -> Option<&Arc<[Key]>> {
        let &index = self.row_index.get(&key)?;
        Some(&self.rows[index].cells)
    }
}

fn index_rows(rows: &[Row]) -> HashMap<Key, usize> {
    rows.iter()
        .enumerate()
        .map(|(index, row)| (row.key, index))
        .collect()
}

/// Where the grid's cells and headers are, in a form cheap to read on
/// every arrange and scroll. Cell rectangles follow from it on demand:
/// report rows share one height and columns share one horizontal span.
#[derive(Clone, Default, PartialEq, Eq)]
pub(crate) struct Geometry {
    /// The screen position of the list's client origin, and the screen
    /// x direction: -1 in a mirrored window.
    pub(crate) origin: (i32, i32, i32),
    /// The client area's left, right and bottom.
    pub(crate) client: (i32, i32, i32),
    /// The header's height. Rows that start above it are hidden.
    pub(crate) header: i32,
    /// The top visible row, its client top, and the row height.
    pub(crate) first: usize,
    pub(crate) top: i32,
    pub(crate) height: i32,
    /// Each column's client left and right.
    pub(crate) columns: Vec<(i32, i32)>,
    /// Each header item's screen left, top, right and bottom.
    pub(crate) headers: Vec<(i32, i32, i32, i32)>,
}

impl Geometry {
    /// The screen rectangle of a fully visible cell, or an empty one.
    pub(crate) fn cell(&self, row: usize, column: usize) -> UiaRect {
        let Some(&(left, right)) = self.columns.get(column) else {
            return UiaRect::default();
        };
        let (client_left, client_right, client_bottom) = self.client;
        let offset = (row as i64 - self.first as i64) * i64::from(self.height);
        let top = i64::from(self.top) + offset;
        let bottom = top + i64::from(self.height);
        let (left, right) = (left.max(client_left), right.min(client_right));
        if self.height <= 0
            || top < i64::from(self.header)
            || bottom > i64::from(client_bottom)
            || right <= left
        {
            return UiaRect::default();
        }
        let (x, y, direction) = self.origin;
        let (mut left, mut right) = (x + direction * left, x + direction * right);
        if left > right {
            std::mem::swap(&mut left, &mut right);
        }
        screen_rect((left, y + top as i32, right, y + bottom as i32))
    }

    pub(crate) fn header(&self, index: usize) -> UiaRect {
        self.headers
            .get(index)
            .copied()
            .map_or_else(UiaRect::default, screen_rect)
    }

    /// The row and column under a screen point, if a visible cell is
    /// there: arithmetic on the row height and a binary search of the
    /// column spans, then an exact check against the cell rectangle.
    fn hit(&self, rows: usize, x: f64, y: f64) -> Option<(usize, usize)> {
        if self.height <= 0 || self.columns.is_empty() {
            return None;
        }
        let (origin_x, origin_y, direction) = self.origin;
        let from_top = y - f64::from(origin_y) - f64::from(self.top);
        let row = self.first as f64 + (from_top / f64::from(self.height)).floor();
        if !(0.0..rows as f64).contains(&row) {
            return None;
        }
        let row = row as usize;
        let client_x = (x - f64::from(origin_x)) * f64::from(direction);
        let after = self
            .columns
            .partition_point(|&(left, _)| f64::from(left) <= client_x);
        // A mirrored window can put the point on either side of an edge.
        [after.wrapping_sub(1), after, after.wrapping_sub(2)]
            .into_iter()
            .filter(|&column| column < self.columns.len())
            .find(|&column| lookup(contains(self.cell(row, column), x, y)))
            .map(|column| (row, column))
    }
}

fn screen_rect((left, top, right, bottom): (i32, i32, i32, i32)) -> UiaRect {
    UiaRect {
        left: f64::from(left),
        top: f64::from(top),
        width: f64::from((right - left).max(0)),
        height: f64::from((bottom - top).max(0)),
    }
}

fn contains(rect: UiaRect, x: f64, y: f64) -> bool {
    x >= rect.left && x < rect.left + rect.width && y >= rect.top && y < rect.top + rect.height
}

#[derive(Clone, Default)]
pub(crate) struct Snapshot {
    pub(crate) name: String,
    pub(crate) table: Arc<Table>,
    pub(crate) geometry: Arc<Geometry>,
    pub(crate) bounds: UiaRect,
    pub(crate) active: Option<Key>,
    pub(crate) range: Option<Range>,
    pub(crate) focused: bool,
    pub(crate) enabled: bool,
    pub(crate) editor: Option<Editor>,
    pub(crate) scroll: [ScrollAxis; 2],
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Editor {
    pub(crate) cell: Key,
    pub(crate) hwnd: usize,
    pub(crate) generation: u64,
    pub(crate) focused: bool,
}

impl Editor {
    fn item(self) -> Item {
        Item::Editor {
            cell: self.cell,
            generation: self.generation,
        }
    }
}

#[derive(Clone, Copy, Default)]
pub(crate) struct ScrollAxis {
    pub(crate) position: i32,
    pub(crate) length: i32,
    pub(crate) page: i32,
}

impl ScrollAxis {
    fn travel(self) -> i32 {
        (self.length - self.page).max(0)
    }

    fn percent(self) -> f64 {
        if self.travel() == 0 {
            UIA_ScrollPatternNoScroll
        } else {
            100.0 * f64::from(self.position) / f64::from(self.travel())
        }
    }

    fn view_size(self) -> f64 {
        if self.travel() == 0 {
            100.0
        } else {
            100.0 * f64::from(self.page) / f64::from(self.length)
        }
    }
}

impl Snapshot {
    fn contains(&self, node: Item) -> bool {
        match node {
            Item::Grid => true,
            Item::Header(index) => self.table.headers.get(index).is_some(),
            Item::Row(key) => self.table.row_position(key).is_some(),
            Item::Cell(key) => self.table.cells.contains_key(&key),
            Item::Editor { .. } => self.editor.is_some_and(|editor| editor.item() == node),
            Item::Feedback(key) => self
                .table
                .cells
                .get(&key)
                .is_some_and(|cell| !cell.feedback.is_empty()),
        }
    }

    fn focus(&self) -> Option<Item> {
        if !self.enabled {
            return None;
        }
        if let Some(editor) = self.editor.filter(|editor| editor.focused) {
            return Some(editor.item());
        }
        self.focused
            .then(|| self.active.map_or(Item::Grid, Item::Cell))
    }

    fn selected(&self, cell: &Cell) -> bool {
        self.range
            .is_some_and(|range| contains_cell(range, self.table.row_of(cell), cell.column))
    }

    fn selected_cells(&self) -> Vec<Key> {
        let Some((top, left, bottom, right)) = self.range else {
            return Vec::new();
        };
        if self.table.rows.is_empty() {
            return Vec::new();
        }
        let row_end = bottom.min(self.table.rows.len() - 1);
        if top > row_end {
            return Vec::new();
        }
        let mut cells = Vec::new();
        for row in &self.table.rows[top..=row_end] {
            if row.cells.is_empty() {
                continue;
            }
            let col_end = right.min(row.cells.len() - 1);
            if left <= col_end {
                cells.extend_from_slice(&row.cells[left..=col_end]);
            }
        }
        cells
    }

    fn grid_child(&self, index: usize) -> Option<Item> {
        if index < self.table.headers.len() {
            Some(Item::Header(index))
        } else {
            self.table
                .rows
                .get(index - self.table.headers.len())
                .map(|row| Item::Row(row.key))
        }
    }

    fn grid_child_index(&self, node: Item) -> Option<usize> {
        match node {
            Item::Header(index) => Some(index),
            Item::Row(key) => self
                .table
                .row_position(key)
                .map(|index| self.table.headers.len() + index),
            _ => None,
        }
    }

    fn row(&self, key: Key) -> &Row {
        &self.table.rows[self.table.row_position(key).unwrap()]
    }

    fn rectangle(&self, node: Item) -> UiaRect {
        match node {
            Item::Grid => self.bounds,
            Item::Header(index) => self.geometry.header(index),
            Item::Row(key) => self
                .row(key)
                .cells
                .iter()
                .map(|key| self.cell_bounds(key))
                .filter(|bounds| bounds.width > 0.0 && bounds.height > 0.0)
                .reduce(|left, right| {
                    let x = left.left.min(right.left);
                    let y = left.top.min(right.top);
                    UiaRect {
                        left: x,
                        top: y,
                        width: (left.left + left.width).max(right.left + right.width) - x,
                        height: (left.top + left.height).max(right.top + right.height) - y,
                    }
                })
                .unwrap_or_default(),
            Item::Cell(key) => self.cell_bounds(&key),
            Item::Feedback(_) => UiaRect::default(),
            Item::Editor { cell, .. } => self.cell_bounds(&cell),
        }
    }

    fn cell_bounds(&self, key: &Key) -> UiaRect {
        let cell = &self.table.cells[key];
        self.geometry.cell(self.table.row_of(cell), cell.column)
    }

    /// The item under a screen point: a visible cell (or its editor), a
    /// header, or the grid itself.
    fn hit(&self, x: f64, y: f64) -> Item {
        if let Some((row, column)) = self.geometry.hit(self.table.rows.len(), x, y) {
            let key = self.table.rows[row].cells[column];
            return self.editor_item(key).unwrap_or(Item::Cell(key));
        }
        (0..self.geometry.headers.len())
            .find(|&index| lookup(contains(self.geometry.header(index), x, y)))
            .map_or(Item::Grid, Item::Header)
    }

    fn navigation(&self, from: Item, direction: NavigateDirection) -> Option<Item> {
        match (from, direction) {
            (Item::Grid, NavigateDirection_FirstChild) => self.grid_child(0),
            (Item::Grid, NavigateDirection_LastChild) => {
                self.grid_child((self.table.headers.len() + self.table.rows.len()).checked_sub(1)?)
            }
            (Item::Grid, _) => None,
            (Item::Editor { cell, .. }, NavigateDirection_Parent)
            | (Item::Feedback(cell), NavigateDirection_Parent) => Some(Item::Cell(cell)),
            (Item::Editor { cell, .. }, NavigateDirection_NextSibling) => self.feedback(cell),
            (Item::Feedback(cell), NavigateDirection_PreviousSibling) => self.editor_item(cell),
            (Item::Editor { .. } | Item::Feedback(_), _) => None,
            (Item::Cell(key), NavigateDirection_Parent) => {
                Some(Item::Row(self.table.cells[&key].row_key))
            }
            (_, NavigateDirection_Parent) => Some(Item::Grid),
            (Item::Row(key), NavigateDirection_FirstChild) => {
                self.row(key).cells.first().copied().map(Item::Cell)
            }
            (Item::Row(key), NavigateDirection_LastChild) => {
                self.row(key).cells.last().copied().map(Item::Cell)
            }
            (Item::Cell(key), NavigateDirection_FirstChild) => {
                self.editor_item(key).or_else(|| self.feedback(key))
            }
            (Item::Cell(key), NavigateDirection_LastChild) => {
                self.feedback(key).or_else(|| self.editor_item(key))
            }
            (Item::Cell(key), NavigateDirection_NextSibling) => {
                let cell = &self.table.cells[&key];
                self.table.rows[self.table.row_of(cell)]
                    .cells
                    .get(cell.column + 1)
                    .copied()
                    .map(Item::Cell)
            }
            (Item::Cell(key), NavigateDirection_PreviousSibling) => {
                let cell = &self.table.cells[&key];
                self.table.rows[self.table.row_of(cell)]
                    .cells
                    .get(cell.column.checked_sub(1)?)
                    .copied()
                    .map(Item::Cell)
            }
            (_, NavigateDirection_NextSibling) => self.grid_child(self.grid_child_index(from)? + 1),
            (_, NavigateDirection_PreviousSibling) => {
                self.grid_child(self.grid_child_index(from)?.checked_sub(1)?)
            }
            _ => None,
        }
    }

    fn editor_item(&self, cell: Key) -> Option<Item> {
        self.editor
            .filter(|editor| editor.cell == cell)
            .map(Editor::item)
    }

    fn feedback(&self, cell: Key) -> Option<Item> {
        self.contains(Item::Feedback(cell))
            .then_some(Item::Feedback(cell))
    }
}

/// Count one key comparison or index probe made to find a row or cell.
fn lookup(found: bool) -> bool {
    crate::work::count(crate::work::Op::UiaLookup);
    found
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Item {
    Grid,
    Header(usize),
    Row(Key),
    Cell(Key),
    Editor { cell: Key, generation: u64 },
    Feedback(Key),
}

pub(crate) enum Operation {
    SetValue(String),
    Select,
    ChangeSelection(SelectionChange),
    Reveal,
    Focus(Option<u64>),
    FocusEditor(u64),
    Scroll([i32; 2]),
}

pub(crate) type Range = (usize, usize, usize, usize);

#[derive(Clone, Copy)]
pub(crate) enum SelectionChange {
    Add,
    Remove,
}

impl SelectionChange {
    // The grid stores a nonempty rectangle. A single added or removed item
    // may only extend or shrink a contiguous row or column.
    pub(crate) fn updated(
        self,
        range: Option<Range>,
        row: usize,
        column: usize,
    ) -> windows::core::Result<Option<Range>> {
        let Some((top, left, bottom, right)) = range else {
            return Ok(match self {
                Self::Add => Some((row, column, row, column)),
                Self::Remove => None,
            });
        };
        let selected = contains_cell((top, left, bottom, right), row, column);
        let result = match self {
            Self::Add if selected => None,
            Self::Remove if !selected => None,
            Self::Add if top == bottom && row == top && column.checked_add(1) == Some(left) => {
                Some((top, column, bottom, right))
            }
            Self::Add if top == bottom && row == top && right.checked_add(1) == Some(column) => {
                Some((top, left, bottom, column))
            }
            Self::Add if left == right && column == left && row.checked_add(1) == Some(top) => {
                Some((row, left, bottom, right))
            }
            Self::Add if left == right && column == left && bottom.checked_add(1) == Some(row) => {
                Some((top, left, row, right))
            }
            Self::Remove if top == bottom && left < right && column == left => {
                Some((top, left + 1, bottom, right))
            }
            Self::Remove if top == bottom && left < right && column == right => {
                Some((top, left, bottom, right - 1))
            }
            Self::Remove if left == right && top < bottom && row == top => {
                Some((top + 1, left, bottom, right))
            }
            Self::Remove if left == right && top < bottom && row == bottom => {
                Some((top, left, bottom - 1, right))
            }
            _ => return Err(unsupported()),
        };
        Ok(result)
    }
}

fn contains_cell((top, left, bottom, right): Range, row: usize, column: usize) -> bool {
    (top..=bottom).contains(&row) && (left..=right).contains(&column)
}

pub(crate) struct Action {
    pub(crate) cell: Key,
    pub(crate) operation: Operation,
}

#[derive(Default)]
struct State {
    snapshot: Option<Arc<Snapshot>>,
    actions: VecDeque<Action>,
}

impl State {
    fn snapshot(&self, item: Item) -> windows::core::Result<&Snapshot> {
        self.snapshot
            .as_deref()
            .filter(|s| s.contains(item))
            .ok_or_else(unavailable)
    }

    fn action(&mut self, item: Item, operation: Operation) -> windows::core::Result<()> {
        let snapshot = self.snapshot(item)?;
        let key = match item {
            Item::Grid if matches!(operation, Operation::Focus(_) | Operation::Scroll(_)) => {
                snapshot.active.ok_or_else(unsupported)?
            }
            Item::Cell(key) | Item::Editor { cell: key, .. } => key,
            _ => return Err(unsupported()),
        };
        let cell = snapshot.table.cells.get(&key).ok_or_else(unavailable)?;
        if !snapshot.enabled {
            return Err(Error::from_hresult(HRESULT(UIA_E_ELEMENTNOTENABLED as i32)));
        }
        if matches!(operation, Operation::SetValue(_))
            && (cell.read_only || snapshot.editor.is_some())
        {
            return Err(unsupported());
        }
        if let Operation::ChangeSelection(change) = operation
            && change
                .updated(snapshot.range, snapshot.table.row_of(cell), cell.column)?
                .is_none()
        {
            return Ok(());
        }
        if self.actions.len() >= MAX_ACTIONS {
            return Err(Error::from_hresult(HRESULT(UIA_E_TIMEOUT as i32)));
        }
        crate::win32::wake_pump();
        self.actions.push_back(Action {
            cell: key,
            operation,
        });
        Ok(())
    }
}

pub(crate) struct Projection {
    mount: Mount,
    state: Arc<Mutex<State>>,
    reported: Option<Arc<Snapshot>>,
    hwnd: usize,
}

impl Projection {
    pub(crate) fn new(hwnd: RawHwnd) -> crate::Result<Self> {
        let state = Arc::new(Mutex::new(State::default()));
        let provider = Provider::element(hwnd as usize, state.clone(), Item::Grid);
        Ok(Self {
            mount: Mount::new(hwnd, provider)?,
            state,
            reported: None,
            hwnd: hwnd as usize,
        })
    }

    pub(crate) fn update(&self, snapshot: Snapshot) {
        self.state.lock().unwrap().snapshot = Some(Arc::new(snapshot));
    }

    pub(crate) fn set_interaction(&self, enabled: bool, focused: bool, editor_focus: bool) {
        let mut state = self.state.lock().unwrap();
        if !enabled {
            state.actions.clear();
        }
        if let Some(snapshot) = &mut state.snapshot
            && (snapshot.enabled != enabled
                || snapshot.focused != focused
                || snapshot
                    .editor
                    .is_some_and(|editor| editor.focused != editor_focus))
        {
            let snapshot = Arc::make_mut(snapshot);
            snapshot.enabled = enabled;
            snapshot.focused = focused;
            if let Some(editor) = &mut snapshot.editor {
                editor.focused = editor_focus;
            }
        }
    }

    pub(crate) fn mount_editor(&self, hwnd: RawHwnd, editor: Editor) -> crate::Result<Mount> {
        Mount::new(
            hwnd,
            Provider::element(self.hwnd, self.state.clone(), editor.item()),
        )
    }

    pub(crate) fn retire_editor(&self) {
        if let Some(snapshot) = &mut self.state.lock().unwrap().snapshot {
            Arc::make_mut(snapshot).editor = None;
        }
    }

    pub(crate) fn drain(&self) -> VecDeque<Action> {
        std::mem::take(&mut self.state.lock().unwrap().actions)
    }

    #[cfg(test)]
    pub(crate) fn queue_action_for_test(&self, action: Action) {
        self.state.lock().unwrap().actions.push_back(action);
    }

    pub(crate) fn announce(&mut self) {
        let current = self.state.lock().unwrap().snapshot.clone();
        if let (Some(current), Some(last)) = (&current, &self.reported)
            && Arc::ptr_eq(current, last)
        {
            return;
        }
        let prior = std::mem::replace(&mut self.reported, current);
        if !self.mount.events_allowed() {
            return;
        }
        let (Some(prior), Some(current)) = (prior, &self.reported) else {
            return;
        };
        for event in events(&prior, current) {
            crate::work::count(crate::work::Op::UiaEvent);
            match event {
                Event::Structure => {
                    // SAFETY: The retained fragment provider is live and null
                    // runtime ID names its root.
                    unsafe {
                        let _ = UiaRaiseStructureChangedEvent(
                            self.mount.provider(),
                            StructureChangeType_ChildrenInvalidated,
                            null_mut(),
                            0,
                        );
                    }
                }
                Event::Focus(item) => {
                    let provider = Provider::element(self.hwnd, self.state.clone(), item);
                    // SAFETY: The focused item was read from the committed projection.
                    unsafe {
                        let _ =
                            UiaRaiseAutomationEvent(&provider, UIA_AutomationFocusChangedEventId);
                    }
                }
                Event::Selection => {
                    // SAFETY: The selection changed in this provider's committed projection.
                    unsafe {
                        let _ = UiaRaiseAutomationEvent(
                            self.mount.provider(),
                            UIA_Selection_InvalidatedEventId,
                        );
                    }
                }
                Event::Text {
                    item,
                    property,
                    old,
                    new,
                } => {
                    let provider = Provider::element(self.hwnd, self.state.clone(), item);
                    text_changed(&provider, property, old, new);
                }
            }
        }
    }
}

/// One UI Automation event the grid raises after a change.
#[derive(Debug, PartialEq)]
enum Event<'a> {
    Structure,
    Focus(Item),
    Selection,
    Text {
        item: Item,
        property: UIA_PROPERTY_ID,
        old: &'a str,
        new: &'a str,
    },
}

/// The events that announce the change from `prior` to `current`. Cells
/// are compared only when the grid changed its table, so a scroll, a
/// resize or a selection move compares none, and only the cells changed
/// since the two versions' shared base, so one edit compares a few.
fn events<'a>(prior: &'a Snapshot, current: &'a Snapshot) -> Vec<Event<'a>> {
    let mut events = Vec::new();
    let (before, after) = (&prior.table, &current.table);
    let table_changed = !Arc::ptr_eq(before, after);
    if (table_changed
        && ((!Arc::ptr_eq(&before.rows, &after.rows) && before.rows != after.rows)
            || before.headers.len() != after.headers.len()))
        || prior.editor.map(Editor::item) != current.editor.map(Editor::item)
    {
        events.push(Event::Structure);
    }
    // Windows raises focus for the native EDIT. The grid supplies its own
    // event when focus returns to an internal cell.
    if let Some(item) = current.focus()
        && Some(item) != prior.focus()
        && !matches!(item, Item::Editor { .. })
    {
        events.push(Event::Focus(item));
    }
    if prior.range != current.range {
        events.push(Event::Selection);
    }
    if !table_changed {
        return events;
    }
    let changed: Box<dyn Iterator<Item = (Key, &Cell)>> =
        match after.cells.changed_between(&before.cells) {
            Some(keys) => Box::new(
                keys.into_iter()
                    .filter_map(|key| Some((key, after.cells.get(&key)?))),
            ),
            None => Box::new(after.cells.iter()),
        };
    for (key, cell) in changed {
        lookup(true);
        let Some(old) = before.cells.get(&key) else {
            continue;
        };
        if old.value != cell.value {
            events.push(Event::Text {
                item: Item::Cell(key),
                property: UIA_ValueValuePropertyId,
                old: &old.value,
                new: &cell.value,
            });
            if cell.column == 0 {
                events.push(Event::Text {
                    item: Item::Row(cell.row_key),
                    property: UIA_NamePropertyId,
                    old: &old.value,
                    new: &cell.value,
                });
            }
        }
        if old.feedback != cell.feedback {
            events.push(Event::Text {
                item: Item::Cell(key),
                property: UIA_HelpTextPropertyId,
                old: &old.feedback,
                new: &cell.feedback,
            });
        }
    }
    events
}

impl Drop for Projection {
    fn drop(&mut self) {
        *self.state.lock().unwrap() = State::default();
    }
}

#[implement(
    SimpleAbi,
    FragmentAbi,
    FragmentRootAbi,
    HwndOverrideAbi,
    IGridProvider,
    IGridItemProvider,
    ITableProvider,
    ITableItemProvider,
    ISelectionProvider,
    ISelectionItemProvider,
    IScrollItemProvider,
    IValueProvider,
    IScrollProvider
)]
struct Provider {
    hwnd: usize,
    state: Arc<Mutex<State>>,
    item: Item,
}

impl Provider {
    fn element(hwnd: usize, state: Arc<Mutex<State>>, item: Item) -> IRawElementProviderSimple {
        let provider: SimpleAbi = if matches!(item, Item::Editor { .. }) {
            EditorProvider { hwnd, state, item }.into()
        } else {
            Self { hwnd, state, item }.into()
        };
        provider.into_provider()
    }
}

impl Provider_Impl {
    fn with<T>(
        &self,
        read: impl FnOnce(&Snapshot) -> windows::core::Result<T>,
    ) -> windows::core::Result<T> {
        let state = self.state.lock().unwrap();
        read(state.snapshot(self.item)?)
    }

    fn other(&self, item: Item) -> IRawElementProviderSimple {
        Provider::element(self.hwnd, self.state.clone(), item)
    }

    fn cell(&self) -> windows::core::Result<Key> {
        match self.item {
            Item::Cell(key) => Ok(key),
            _ => Err(unsupported()),
        }
    }

    fn grid(&self) -> windows::core::Result<()> {
        match self.item {
            Item::Grid => Ok(()),
            _ => Err(unsupported()),
        }
    }

    fn action(&self, operation: Operation) -> windows::core::Result<()> {
        self.state.lock().unwrap().action(self.item, operation)
    }
}

fn unsupported() -> Error {
    Error::from_hresult(HRESULT(UIA_E_INVALIDOPERATION as i32))
}

fn absent() -> Error {
    Error::from_hresult(E_NOINTERFACE)
}

impl IRawElementProviderSimple_Impl for Provider_Impl {
    fn ProviderOptions(&self) -> windows::core::Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider)
    }

    fn GetPatternProvider(&self, id: UIA_PATTERN_ID) -> windows::core::Result<IUnknown> {
        self.with(|s| {
            let available = match self.item {
                Item::Grid => {
                    matches!(
                        id,
                        UIA_GridPatternId | UIA_TablePatternId | UIA_SelectionPatternId
                    ) || (id == UIA_ScrollPatternId
                        && s.scroll.iter().any(|axis| axis.travel() > 0))
                }
                Item::Cell(_) => matches!(
                    id,
                    UIA_GridItemPatternId
                        | UIA_TableItemPatternId
                        | UIA_ValuePatternId
                        | UIA_SelectionItemPatternId
                        | UIA_ScrollItemPatternId
                ),
                _ => false,
            };
            if available {
                Ok(ComObjectInterface::<IUnknown>::as_interface_ref(self).to_owned())
            } else {
                Err(absent())
            }
        })
    }

    fn GetPropertyValue(&self, id: UIA_PROPERTY_ID) -> windows::core::Result<VARIANT> {
        self.with(|s| {
            let cell = match self.item {
                Item::Cell(key) => s.table.cells.get(&key),
                _ => None,
            };
            Ok(match id {
                UIA_ControlTypePropertyId => integer(
                    match self.item {
                        Item::Grid => UIA_DataGridControlTypeId,
                        Item::Header(_) => UIA_HeaderItemControlTypeId,
                        Item::Row(_) | Item::Cell(_) => UIA_DataItemControlTypeId,
                        Item::Feedback(_) => UIA_TextControlTypeId,
                        Item::Editor { .. } => unreachable!("editor has its own provider"),
                    }
                    .0,
                ),
                UIA_NamePropertyId => string(match self.item {
                    Item::Grid => &s.name,
                    Item::Header(index) => &s.table.headers[index],
                    Item::Row(key) => &s.table.cells[&s.row(key).cells[0]].value,
                    Item::Cell(key) => &s.table.headers[s.table.cells[&key].column],
                    Item::Feedback(key) => &s.table.cells[&key].feedback,
                    Item::Editor { .. } => unreachable!("editor has its own provider"),
                }),
                UIA_IsControlElementPropertyId | UIA_IsContentElementPropertyId => boolean(true),
                UIA_IsEnabledPropertyId => boolean(s.enabled),
                UIA_IsOffscreenPropertyId => boolean(s.rectangle(self.item).width == 0.0),
                UIA_IsKeyboardFocusablePropertyId => {
                    boolean(s.enabled && matches!(self.item, Item::Grid | Item::Cell(_)))
                }
                UIA_HasKeyboardFocusPropertyId => boolean(s.focus() == Some(self.item)),
                UIA_HelpTextPropertyId if cell.is_some() => string(&cell.unwrap().feedback),
                UIA_DescribedByPropertyId if let Item::Cell(key) = self.item => {
                    description(s, self.hwnd, &self.state, key)?
                }
                _ => VARIANT::default(),
            })
        })
    }

    fn HostRawElementProvider(&self) -> windows::core::Result<IRawElementProviderSimple> {
        self.with(|_| Ok(()))?;
        if self.item != Item::Grid {
            return Err(absent());
        }
        // SAFETY: This is the fragment root's HWND. UIA will reject it if retired.
        unsafe { UiaHostProviderFromHwnd(HWND(self.hwnd as _)) }
    }
}

impl IRawElementProviderFragment_Impl for Provider_Impl {
    fn Navigate(
        &self,
        direction: NavigateDirection,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        self.with(|s| {
            self.other(s.navigation(self.item, direction).ok_or_else(absent)?)
                .cast()
        })
    }

    fn GetRuntimeId(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.with(|_| {
            let (kind, key) = match self.item {
                Item::Grid => return Ok(null_mut()),
                Item::Editor { .. } => unreachable!("editor has its own provider"),
                Item::Header(index) => (1, index),
                Item::Cell(key) => (2, key),
                Item::Feedback(key) => (3, key),
                Item::Row(key) => (4, key),
            };
            let key = key as u64;
            let parts = [
                UiaAppendRuntimeId as i32,
                kind,
                key as i32,
                (key >> 32) as i32,
            ];
            array(VT_I4, parts.len(), |at| {
                std::ptr::from_ref(&parts[at]).cast()
            })
        })
    }

    fn BoundingRectangle(&self) -> windows::core::Result<UiaRect> {
        self.with(|s| Ok(s.rectangle(self.item)))
    }
    fn GetEmbeddedFragmentRoots(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.with(|_| Ok(null_mut()))
    }
    fn SetFocus(&self) -> windows::core::Result<()> {
        let mut state = self.state.lock().unwrap();
        let editor = state
            .snapshot(self.item)?
            .editor
            .map(|editor| editor.generation);
        state.action(self.item, Operation::Focus(editor))
    }
    fn FragmentRoot(&self) -> windows::core::Result<IRawElementProviderFragmentRoot> {
        self.with(|_| self.other(Item::Grid).cast())
    }
}

impl IRawElementProviderFragmentRoot_Impl for Provider_Impl {
    fn ElementProviderFromPoint(
        &self,
        x: f64,
        y: f64,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        self.with(|s| self.other(s.hit(x, y)).cast())
    }

    fn GetFocus(&self) -> windows::core::Result<IRawElementProviderFragment> {
        self.with(|s| self.other(s.focus().ok_or_else(absent)?).cast())
    }
}

// Keep the native EDIT's patterns, but attach its host to the cell fragment.
#[implement(SimpleAbi, FragmentAbi)]
struct EditorProvider {
    hwnd: usize,
    state: Arc<Mutex<State>>,
    item: Item,
}

impl EditorProvider_Impl {
    fn with<T>(
        &self,
        read: impl FnOnce(&Snapshot, Editor) -> windows::core::Result<T>,
    ) -> windows::core::Result<T> {
        let state = self.state.lock().unwrap();
        let snapshot = state.snapshot(self.item)?;
        read(snapshot, snapshot.editor.ok_or_else(unavailable)?)
    }

    fn other(&self, item: Item) -> IRawElementProviderSimple {
        Provider::element(self.hwnd, self.state.clone(), item)
    }
}

impl IRawElementProviderSimple_Impl for EditorProvider_Impl {
    fn ProviderOptions(&self) -> windows::core::Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider | ProviderOptions_OverrideProvider)
    }

    fn GetPatternProvider(&self, _: UIA_PATTERN_ID) -> windows::core::Result<IUnknown> {
        self.with(|_, _| Err(absent()))
    }

    fn GetPropertyValue(&self, id: UIA_PROPERTY_ID) -> windows::core::Result<VARIANT> {
        self.with(|s, editor| {
            let cell = &s.table.cells[&editor.cell];
            Ok(match id {
                UIA_NamePropertyId => string(&s.table.headers[cell.column]),
                UIA_HelpTextPropertyId => string(&cell.feedback),
                UIA_DescribedByPropertyId => description(s, self.hwnd, &self.state, editor.cell)?,
                _ => VARIANT::default(),
            })
        })
    }

    fn HostRawElementProvider(&self) -> windows::core::Result<IRawElementProviderSimple> {
        let hwnd = self.with(|_, editor| Ok(editor.hwnd))?;
        // SAFETY: This HWND is the currently mounted editable child.
        unsafe { UiaHostProviderFromHwnd(HWND(hwnd as _)) }
    }
}

impl IRawElementProviderFragment_Impl for EditorProvider_Impl {
    fn Navigate(
        &self,
        direction: NavigateDirection,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        self.with(|s, _| {
            self.other(s.navigation(self.item, direction).ok_or_else(absent)?)
                .cast()
        })
    }

    fn GetRuntimeId(&self) -> windows::core::Result<*mut SAFEARRAY> {
        // UIA uses the native EDIT HWND's runtime identity.
        self.with(|_, _| Ok(null_mut()))
    }

    fn BoundingRectangle(&self) -> windows::core::Result<UiaRect> {
        self.with(|s, _| Ok(s.rectangle(self.item)))
    }

    fn GetEmbeddedFragmentRoots(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.with(|_, _| Ok(null_mut()))
    }

    fn SetFocus(&self) -> windows::core::Result<()> {
        let Item::Editor { generation, .. } = self.item else {
            return Err(unsupported());
        };
        self.state
            .lock()
            .unwrap()
            .action(self.item, Operation::FocusEditor(generation))
    }

    fn FragmentRoot(&self) -> windows::core::Result<IRawElementProviderFragmentRoot> {
        self.with(|_, _| self.other(Item::Grid).cast())
    }
}

fn description(
    snapshot: &Snapshot,
    hwnd: usize,
    state: &Arc<Mutex<State>>,
    key: Key,
) -> windows::core::Result<VARIANT> {
    let item = Item::Feedback(key);
    if snapshot.contains(item) {
        let provider = Provider::element(hwnd, state.clone(), item).cast()?;
        Ok(provider_list(array_for([provider])?))
    } else {
        Ok(VARIANT::default())
    }
}

impl IRawElementProviderHwndOverride_Impl for Provider_Impl {
    fn GetOverrideProviderForHwnd(
        &self,
        hwnd: HWND,
    ) -> windows::core::Result<IRawElementProviderSimple> {
        self.with(|s| {
            let editor = s
                .editor
                .filter(|editor| editor.hwnd == hwnd.0 as usize)
                .ok_or_else(absent)?;
            Ok(self.other(editor.item()))
        })
    }
}

impl IGridProvider_Impl for Provider_Impl {
    fn GetItem(&self, row: i32, column: i32) -> windows::core::Result<IRawElementProviderSimple> {
        self.grid()?;
        self.with(|s| {
            let col = usize::try_from(column)
                .ok()
                .filter(|&i| i < s.table.headers.len())
                .ok_or_else(|| Error::from_hresult(E_INVALIDARG))?;
            let key = usize::try_from(row)
                .ok()
                .and_then(|index| s.table.rows.get(index))
                .and_then(|row| row.cells.get(col))
                .ok_or_else(|| Error::from_hresult(E_INVALIDARG))?;
            Ok(self.other(Item::Cell(*key)))
        })
    }
    fn RowCount(&self) -> windows::core::Result<i32> {
        self.grid()?;
        self.with(|s| Ok(s.table.rows.len() as i32))
    }
    fn ColumnCount(&self) -> windows::core::Result<i32> {
        self.grid()?;
        self.with(|s| Ok(s.table.headers.len() as i32))
    }
}

impl IGridItemProvider_Impl for Provider_Impl {
    fn Row(&self) -> windows::core::Result<i32> {
        self.with(|s| Ok(s.table.row_of(&s.table.cells[&self.cell()?]) as i32))
    }
    fn Column(&self) -> windows::core::Result<i32> {
        self.with(|s| Ok(s.table.cells[&self.cell()?].column as i32))
    }
    fn RowSpan(&self) -> windows::core::Result<i32> {
        self.with(|_| Ok(1))
    }
    fn ColumnSpan(&self) -> windows::core::Result<i32> {
        self.with(|_| Ok(1))
    }
    fn ContainingGrid(&self) -> windows::core::Result<IRawElementProviderSimple> {
        self.with(|_| Ok(self.other(Item::Grid)))
    }
}

impl ITableProvider_Impl for Provider_Impl {
    fn GetRowHeaders(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.grid()?;
        self.with(|_| Ok(null_mut()))
    }
    fn GetColumnHeaders(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.grid()?;
        self.with(|s| {
            array_for((0..s.table.headers.len()).map(|at| self.other(Item::Header(at)).into()))
        })
    }
    fn RowOrColumnMajor(&self) -> windows::core::Result<RowOrColumnMajor> {
        self.grid()?;
        self.with(|_| Ok(RowOrColumnMajor_RowMajor))
    }
}

impl ITableItemProvider_Impl for Provider_Impl {
    fn GetRowHeaderItems(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.with(|_| Ok(null_mut()))
    }
    fn GetColumnHeaderItems(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.with(|s| {
            array_for([self
                .other(Item::Header(s.table.cells[&self.cell()?].column))
                .into()])
        })
    }
}

impl ISelectionProvider_Impl for Provider_Impl {
    fn GetSelection(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.grid()?;
        self.with(|s| {
            array_for(
                s.selected_cells()
                    .into_iter()
                    .map(|key| self.other(Item::Cell(key)).into()),
            )
        })
    }
    fn CanSelectMultiple(&self) -> windows::core::Result<BOOL> {
        self.grid()?;
        self.with(|_| Ok(true.into()))
    }
    fn IsSelectionRequired(&self) -> windows::core::Result<BOOL> {
        self.grid()?;
        self.with(|s| Ok((!s.table.rows.is_empty()).into()))
    }
}

impl ISelectionItemProvider_Impl for Provider_Impl {
    fn Select(&self) -> windows::core::Result<()> {
        self.action(Operation::Select)
    }
    fn AddToSelection(&self) -> windows::core::Result<()> {
        self.action(Operation::ChangeSelection(SelectionChange::Add))
    }
    fn RemoveFromSelection(&self) -> windows::core::Result<()> {
        self.action(Operation::ChangeSelection(SelectionChange::Remove))
    }
    fn IsSelected(&self) -> windows::core::Result<BOOL> {
        self.with(|s| Ok(s.selected(&s.table.cells[&self.cell()?]).into()))
    }
    fn SelectionContainer(&self) -> windows::core::Result<IRawElementProviderSimple> {
        self.with(|_| Ok(self.other(Item::Grid)))
    }
}

impl IScrollItemProvider_Impl for Provider_Impl {
    fn ScrollIntoView(&self) -> windows::core::Result<()> {
        self.action(Operation::Reveal)
    }
}

impl IScrollProvider_Impl for Provider_Impl {
    fn Scroll(
        &self,
        horizontal: ScrollAmount,
        vertical: ScrollAmount,
    ) -> windows::core::Result<()> {
        self.grid()?;
        let target = self.with(|s| {
            let mut target = [0; 2];
            for (index, amount) in [horizontal, vertical].into_iter().enumerate() {
                let axis = s.scroll[index];
                let delta = match amount {
                    ScrollAmount_NoAmount => 0,
                    ScrollAmount_SmallDecrement => -1,
                    ScrollAmount_SmallIncrement => 1,
                    ScrollAmount_LargeDecrement => -axis.page,
                    ScrollAmount_LargeIncrement => axis.page,
                    _ => return Err(Error::from_hresult(E_INVALIDARG)),
                };
                if delta != 0 && axis.travel() == 0 {
                    return Err(unsupported());
                }
                target[index] = (axis.position + delta).clamp(0, axis.travel());
            }
            Ok(target)
        })?;
        self.action(Operation::Scroll(target))
    }

    fn SetScrollPercent(&self, horizontal: f64, vertical: f64) -> windows::core::Result<()> {
        self.grid()?;
        let target = self.with(|s| {
            let mut target = [0; 2];
            for (index, percent) in [horizontal, vertical].into_iter().enumerate() {
                let axis = s.scroll[index];
                target[index] = if percent == UIA_ScrollPatternNoScroll {
                    axis.position
                } else if (0.0..=100.0).contains(&percent) {
                    if axis.travel() == 0 {
                        return Err(unsupported());
                    }
                    (percent * f64::from(axis.travel()) / 100.0).round() as i32
                } else {
                    return Err(Error::from_hresult(E_INVALIDARG));
                };
            }
            Ok(target)
        })?;
        self.action(Operation::Scroll(target))
    }

    fn HorizontalScrollPercent(&self) -> windows::core::Result<f64> {
        self.grid()?;
        self.with(|s| Ok(s.scroll[0].percent()))
    }
    fn VerticalScrollPercent(&self) -> windows::core::Result<f64> {
        self.grid()?;
        self.with(|s| Ok(s.scroll[1].percent()))
    }
    fn HorizontalViewSize(&self) -> windows::core::Result<f64> {
        self.grid()?;
        self.with(|s| Ok(s.scroll[0].view_size()))
    }
    fn VerticalViewSize(&self) -> windows::core::Result<f64> {
        self.grid()?;
        self.with(|s| Ok(s.scroll[1].view_size()))
    }
    fn HorizontallyScrollable(&self) -> windows::core::Result<BOOL> {
        self.grid()?;
        self.with(|s| Ok((s.scroll[0].travel() > 0).into()))
    }
    fn VerticallyScrollable(&self) -> windows::core::Result<BOOL> {
        self.grid()?;
        self.with(|s| Ok((s.scroll[1].travel() > 0).into()))
    }
}

impl IValueProvider_Impl for Provider_Impl {
    fn SetValue(&self, value: &PCWSTR) -> windows::core::Result<()> {
        if value.is_null() {
            return Err(Error::from_hresult(E_INVALIDARG));
        }
        // SAFETY: COM supplies a terminated UTF-16 string. Scan only the allowed draft length.
        let units = unsafe {
            let len = (0..=MAX_DRAFT)
                .find(|&at| *value.0.add(at) == 0)
                .ok_or_else(|| Error::from_hresult(E_INVALIDARG))?;
            std::slice::from_raw_parts(value.0, len)
        };
        self.action(Operation::SetValue(String::from_utf16_lossy(units)))
    }
    fn Value(&self) -> windows::core::Result<BSTR> {
        self.with(|s| Ok(BSTR::from(s.table.cells[&self.cell()?].value.as_str())))
    }
    fn IsReadOnly(&self) -> windows::core::Result<BOOL> {
        self.with(|s| Ok((!s.enabled || s.table.cells[&self.cell()?].read_only).into()))
    }
}

fn array_for(values: impl IntoIterator<Item = IUnknown>) -> windows::core::Result<*mut SAFEARRAY> {
    crate::win32::com::safe_array_unknown(values)
}

fn array(
    ty: VARENUM,
    len: usize,
    value: impl Fn(usize) -> *const std::ffi::c_void,
) -> windows::core::Result<*mut SAFEARRAY> {
    crate::win32::com::safe_array(ty, len, value)
}

fn provider_list(value: *mut SAFEARRAY) -> VARIANT {
    crate::accessibility::variant(
        VARENUM(VT_UNKNOWN.0 | windows::Win32::System::Variant::VT_ARRAY.0),
        windows::Win32::System::Variant::VARIANT_0_0_0 { parray: value },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::work::{Op, measure};

    fn cell(row_key: Key, column: usize, value: &str) -> Cell {
        Cell {
            row_key,
            column,
            value: value.into(),
            feedback: String::new(),
            read_only: true,
        }
    }

    #[test]
    fn row_fragment_identity_follows_the_mount_when_rows_move() {
        let rows = vec![
            Row {
                key: 10,
                cells: vec![11].into(),
            },
            Row {
                key: 20,
                cells: vec![21].into(),
            },
        ];
        let mut snapshot = Snapshot {
            table: Arc::new(Table::new(
                vec!["Name".into()],
                rows.clone(),
                BTreeMap::from([(11, cell(10, 0, "")), (21, cell(20, 0, ""))]),
            )),
            ..Snapshot::default()
        };
        assert_eq!(
            snapshot.navigation(Item::Header(0), NavigateDirection_NextSibling),
            Some(Item::Row(10))
        );
        assert_eq!(
            snapshot.navigation(Item::Row(10), NavigateDirection_FirstChild),
            Some(Item::Cell(11))
        );
        assert_eq!(
            snapshot.navigation(Item::Cell(11), NavigateDirection_NextSibling),
            None
        );
        snapshot.table = Arc::new(Table::new(
            vec!["Name".into()],
            vec![rows[1].clone(), rows[0].clone()],
            BTreeMap::from([(11, cell(10, 0, "")), (21, cell(20, 0, ""))]),
        ));
        assert_eq!(
            snapshot.navigation(Item::Header(0), NavigateDirection_NextSibling),
            Some(Item::Row(20))
        );
        assert_eq!(
            snapshot.navigation(Item::Cell(11), NavigateDirection_Parent),
            Some(Item::Row(10))
        );
        snapshot.table = Arc::new(Table::new(
            vec!["Name".into()],
            vec![rows[1].clone()],
            BTreeMap::from([(21, cell(20, 0, ""))]),
        ));
        assert!(!snapshot.contains(Item::Row(10)));
        assert!(!snapshot.contains(Item::Cell(11)));
    }

    /// A grid of `rows` x `columns` with every row on screen, keyed so row
    /// r is `1000 * (r + 1)` and its cells follow it.
    fn grid(rows: usize, columns: usize) -> Snapshot {
        let mut cells = BTreeMap::new();
        let rows = (0..rows)
            .map(|row| {
                let key = 1000 * (row + 1);
                let keys = (0..columns).map(|column| key + column + 1).collect();
                for column in 0..columns {
                    cells.insert(
                        key + column + 1,
                        cell(key, column, &format!("{row}:{column}")),
                    );
                }
                Row { key, cells: keys }
            })
            .collect::<Vec<_>>();
        let height = 24;
        let geometry = Geometry {
            origin: (100, 200, 1),
            client: (0, 80 * columns as i32, 26 + height * rows.len() as i32),
            header: 26,
            first: 0,
            top: 26,
            height,
            columns: (0..columns as i32).map(|c| (80 * c, 80 * c + 80)).collect(),
            headers: (0..columns as i32)
                .map(|c| (100 + 80 * c, 200, 180 + 80 * c, 226))
                .collect(),
        };
        Snapshot {
            table: Arc::new(Table::new(
                (0..columns).map(|c| format!("Column {c}")).collect(),
                rows,
                cells,
            )),
            geometry: Arc::new(geometry),
            enabled: true,
            ..Snapshot::default()
        }
    }

    /// The item under a point by scanning every cell, then every header, as
    /// the provider did before data-5. Returns the item and the probes.
    fn linear_hit(s: &Snapshot, x: f64, y: f64) -> (Item, u64) {
        let mut probes = 0;
        for (key, cell) in s.table.cells.iter() {
            probes += 1;
            if contains(s.geometry.cell(s.table.row_of(cell), cell.column), x, y) {
                return (s.editor_item(key).unwrap_or(Item::Cell(key)), probes);
            }
        }
        for index in 0..s.table.headers.len() {
            probes += 1;
            if contains(s.geometry.header(index), x, y) {
                return (Item::Header(index), probes);
            }
        }
        (Item::Grid, probes)
    }

    /// Row comparisons the linear lookups made for one row query: its
    /// position (`contains`, `row` and `grid_child_index` each scanned).
    fn linear_row_cost(s: &Snapshot, key: Key) -> u64 {
        3 * (s.table.rows.iter().position(|row| row.key == key).unwrap() as u64 + 1)
    }

    // data-5: walking every row with NextSibling, reading each row's
    // bounds, was quadratic, and hit-testing scanned every cell. Measured
    // by the linear reference: 1024 rows cost 1,574,400 row comparisons
    // and the last cell's hit 4096 probes. Budget: a few lookups per row,
    // and a constant number per hit, with the same answers.
    #[test]
    fn row_walks_and_hit_tests_are_indexed_and_match_a_linear_scan() {
        for rows in [64, 256, 1024] {
            let s = grid(rows, 4);
            let mut linear = 0;
            let ((), work) = measure(|| {
                let mut item = Item::Header(3);
                let mut visited = 0;
                while let Some(next) = s.navigation(item, NavigateDirection_NextSibling) {
                    assert!(s.contains(next));
                    if let Item::Row(key) = next {
                        linear += linear_row_cost(&s, key);
                        assert!(s.rectangle(next).width > 0.0);
                    }
                    item = next;
                    visited += 1;
                }
                assert_eq!(visited, rows);
            });
            let lookups = work.get(Op::UiaLookup);
            assert!(
                lookups <= 4 * rows as u64,
                "{rows} rows: {lookups} lookups (linear scan: {linear})"
            );
            if rows == 1024 {
                assert_eq!(linear, 1_574_400);
            }

            let mut rng = crate::oracle::rng::Rng::seeded(0x2545_F491_4F6C_DD1D);
            for _ in 0..2000 {
                let x = 90.0 + rng.below(360) as f64 + 0.5;
                let y = 190.0 + rng.below(40 + 24 * rows as u64) as f64;
                let (expected, _) = linear_hit(&s, x, y);
                let (item, work) = measure(|| s.hit(x, y));
                assert_eq!(item, expected, "hit at ({x}, {y})");
                assert!(work.get(Op::UiaLookup) <= 3 + 4, "{work}");
            }
            let last = s.geometry.cell(rows - 1, 3);
            let (x, y) = (last.left + 1.0, last.top + 1.0);
            let (_, probes) = linear_hit(&s, x, y);
            let (_, work) = measure(|| s.hit(x, y));
            assert!(work.get(Op::UiaLookup) <= 3, "{work}");
            if rows == 1024 {
                assert_eq!(probes, 4096);
            }
        }
    }

    // data-3: a snapshot with a new geometry or selection but the same
    // table compares no cells and raises only what changed; one edited
    // cell raises one value event (two in the first column, which names
    // the row).
    #[test]
    fn announcements_follow_the_table_and_are_not_repeated() {
        let prior = grid(200, 4);
        let mut scrolled = prior.clone();
        scrolled.geometry = Arc::new(Geometry {
            first: 3,
            ..(*prior.geometry).clone()
        });
        let (raised, work) = measure(|| events(&prior, &scrolled).len());
        assert_eq!(raised, 0);
        assert_eq!(work.get(Op::UiaLookup), 0);

        let mut selected = prior.clone();
        selected.range = Some((1, 1, 1, 1));
        assert_eq!(events(&prior, &selected), [Event::Selection]);

        let edit = |row: usize, column: usize, value: &str| {
            let key = prior.table.rows[row].cells[column];
            let cell = Cell {
                value: value.into(),
                ..prior.table.cells[&key].clone()
            };
            let table = prior.table.patch(None, [(key, Some(cell))]);
            Snapshot {
                table: Arc::new(table),
                ..prior.clone()
            }
        };
        let changed = edit(7, 2, "new");
        assert_eq!(
            events(&prior, &changed),
            [Event::Text {
                item: Item::Cell(prior.table.rows[7].cells[2]),
                property: UIA_ValueValuePropertyId,
                old: "7:2",
                new: "new",
            }]
        );
        assert_eq!(events(&prior, &edit(7, 0, "named")).len(), 2);
        let rebuilt = Snapshot {
            table: Arc::new((*prior.table).clone()),
            ..prior.clone()
        };
        assert!(events(&prior, &rebuilt).is_empty());
    }

    /// The table a grid would build from scratch for these cells.
    fn rebuilt(table: &Table) -> Table {
        let cells = table
            .cells
            .iter()
            .map(|(key, cell)| (key, cell.clone()))
            .collect();
        Table::new((*table.headers).clone(), (*table.rows).clone(), cells)
    }

    // data-3: a grid patches its automation table with only the cells a
    // sync changed. After random edits, removals and row moves, a patched
    // table holds what a rebuilt one does, an edit copies O(âˆšcells) cells
    // amortized, and announcing the change between two versions raises
    // exactly the events a full comparison would.
    #[test]
    fn patched_tables_match_a_rebuild_and_announce_the_same_events() {
        let mut random = 0x3C6E_F372_FE94_F82Bu64;
        let mut below = |n: usize| {
            random ^= random << 13;
            random ^= random >> 7;
            random ^= random << 17;
            (random % n as u64) as usize
        };
        let (rows, columns) = (64, 4);
        let mut current = grid(rows, columns);
        let (mut copied, mut edits) = (0, 0);
        for step in 0..3000 {
            let prior = current.clone();
            let table = &prior.table;
            let mut changes = Vec::new();
            let mut moved = None;
            for _ in 0..1 + below(3) {
                let row = &table.rows[below(rows)];
                let key = row.cells[below(columns)];
                let cell = &table.cells[&key];
                changes.push((
                    key,
                    Some(Cell {
                        value: format!("{step}"),
                        feedback: ["", "Invalid"][below(2)].into(),
                        read_only: below(2) == 0,
                        ..cell.clone()
                    }),
                ));
            }
            if below(10) == 0 {
                let mut order = (*table.rows).clone();
                let row = order.remove(below(rows));
                order.insert(below(rows), row);
                moved = Some(order);
            }
            edits += changes.len();
            let (patched, work) = measure(|| table.patch(moved, changes));
            copied += work.get(Op::UiaSnapshot);
            current = Snapshot {
                table: Arc::new(patched),
                ..prior.clone()
            };
            let fresh = rebuilt(&current.table);
            assert!(current.table.rows == fresh.rows, "step {step}");
            let cells = |table: &Table| -> Vec<(Key, Cell)> {
                table.cells.iter().map(|(k, c)| (k, c.clone())).collect()
            };
            assert_eq!(cells(&current.table), cells(&fresh), "step {step}");
            for (index, row) in current.table.rows.iter().enumerate() {
                for key in row.cells.iter() {
                    assert_eq!(current.table.row_of(&current.table.cells[key]), index);
                }
            }
            // Announcing from the shared base compares only the changed
            // cells, and finds what comparing every cell finds.
            let full = Snapshot {
                table: Arc::new(fresh),
                ..current.clone()
            };
            let rebuilt_prior = Snapshot {
                table: Arc::new(rebuilt(&prior.table)),
                ..prior.clone()
            };
            assert_eq!(
                events(&prior, &current),
                events(&rebuilt_prior, &full),
                "step {step}"
            );
        }
        let cells = (rows * columns) as f64;
        assert!(
            (copied as f64) < edits as f64 * 3.0 * cells.sqrt(),
            "{copied} cells copied for {edits} edits"
        );
    }

    #[test]
    fn selection_item_changes_preserve_unrelated_cells() {
        use SelectionChange::{Add, Remove};

        let row = Some((1, 2, 1, 4));
        assert_eq!(Add.updated(row, 1, 3).unwrap(), None);
        assert_eq!(Add.updated(row, 1, 1).unwrap(), Some((1, 1, 1, 4)));
        assert_eq!(Add.updated(row, 1, 5).unwrap(), Some((1, 2, 1, 5)));
        assert_eq!(Remove.updated(row, 1, 1).unwrap(), None);
        assert_eq!(Remove.updated(row, 1, 2).unwrap(), Some((1, 3, 1, 4)));
        assert_eq!(Remove.updated(row, 1, 4).unwrap(), Some((1, 2, 1, 3)));
        assert!(Add.updated(row, 1, 6).is_err());
        assert!(Remove.updated(row, 1, 3).is_err());

        let column = Some((1, 0, 2, 0));
        assert_eq!(Add.updated(column, 0, 0).unwrap(), Some((0, 0, 2, 0)));
        assert_eq!(Remove.updated(column, 2, 0).unwrap(), Some((1, 0, 1, 0)));
        assert!(Remove.updated(Some((1, 0, 1, 0)), 1, 0).is_err());

        let square = Some((0, 0, 1, 1));
        assert!(Add.updated(square, 2, 0).is_err());
        assert!(Remove.updated(square, 0, 0).is_err());
    }

    #[test]
    fn automation_targets_are_scoped_to_enabled_live_cells() {
        let snapshot = Snapshot {
            enabled: true,
            table: Arc::new(Table::new(
                vec!["Name".into(), "Count".into()],
                vec![Row {
                    key: 21,
                    cells: vec![10, 11].into(),
                }],
                BTreeMap::from([
                    (10, cell(21, 0, "Paper")),
                    (
                        11,
                        Cell {
                            read_only: false,
                            ..cell(21, 1, "4")
                        },
                    ),
                ]),
            )),
            ..Snapshot::default()
        };
        let state = Arc::new(Mutex::new(State {
            snapshot: Some(Arc::new(snapshot)),
            ..State::default()
        }));
        let root = Provider::element(0, state.clone(), Item::Grid);
        let grid = root.cast::<IGridProvider>().unwrap();
        // SAFETY: These in-process provider calls use only the test snapshot, never an HWND.
        unsafe {
            let name = grid
                .GetItem(0, 0)
                .unwrap()
                .cast::<IValueProvider>()
                .unwrap();
            let value = grid
                .GetItem(0, 1)
                .unwrap()
                .cast::<IValueProvider>()
                .unwrap();
            assert!(name.SetValue(windows::core::w!("Different")).is_err());
            assert_eq!(value.Value().unwrap().to_string(), "4");
            value.SetValue(windows::core::w!("7")).unwrap();
            assert_eq!(value.Value().unwrap().to_string(), "4");
            let action = state.lock().unwrap().actions.pop_front().unwrap();
            assert_eq!(action.cell, 11);
            assert!(matches!(action.operation, Operation::SetValue(draft) if draft == "7"));

            let before = Editor {
                cell: 11,
                hwnd: 1,
                generation: 1,
                focused: true,
            };
            {
                let mut state = state.lock().unwrap();
                let snapshot = Arc::make_mut(state.snapshot.as_mut().unwrap());
                snapshot.active = Some(11);
                snapshot.focused = true;
                snapshot.editor = Some(before);
                let invalid = Cell {
                    feedback: "Invalid count".into(),
                    ..snapshot.table.cells[&11].clone()
                };
                snapshot.table = Arc::new(snapshot.table.patch(None, [(11, Some(invalid))]));
                assert_eq!(snapshot.focus(), Some(before.item()));
                assert_eq!(
                    snapshot.navigation(Item::Cell(11), NavigateDirection_FirstChild),
                    Some(before.item())
                );
                assert_eq!(
                    snapshot.navigation(before.item(), NavigateDirection_Parent),
                    Some(Item::Cell(11))
                );
            }
            let fragment_root = root.cast::<IRawElementProviderFragmentRoot>().unwrap();
            let edit = fragment_root.GetFocus().unwrap();
            assert!(edit.GetRuntimeId().unwrap().is_null());
            let parent = edit.Navigate(NavigateDirection_Parent).unwrap();
            let id = parent.GetRuntimeId().unwrap();
            assert!(!id.is_null());
            SafeArrayDestroy(id).unwrap();
            assert!(value.SetValue(windows::core::w!("While editing")).is_err());
            edit.SetFocus().unwrap();
            let action = state.lock().unwrap().actions.pop_front().unwrap();
            assert!(matches!(action.operation, Operation::FocusEditor(1)));
            {
                let mut state = state.lock().unwrap();
                let snapshot = Arc::make_mut(state.snapshot.as_mut().unwrap());
                snapshot.editor = Some(Editor {
                    generation: 2,
                    ..before
                });
                assert!(!snapshot.contains(before.item()));
                snapshot.enabled = false;
                assert_eq!(snapshot.focus(), None);
            }
            assert_eq!(
                edit.SetFocus().unwrap_err().code().0,
                UIA_E_ELEMENTNOTAVAILABLE as i32
            );
            assert_eq!(
                value.SetValue(windows::core::w!("9")).unwrap_err().code().0,
                UIA_E_ELEMENTNOTENABLED as i32
            );
            state.lock().unwrap().snapshot = None;
            assert_eq!(
                value.Value().unwrap_err().code().0,
                UIA_E_ELEMENTNOTAVAILABLE as i32
            );
        }
        assert!(state.lock().unwrap().actions.is_empty());
    }

    #[test]
    fn selected_cells_slices_only_the_selected_range() {
        let mut s = grid(1024, 64);
        s.range = Some((500, 30, 501, 32));
        let (selected, work) = measure(|| s.selected_cells());
        assert_eq!(selected.len(), 6);
        assert_eq!(work.get(Op::UiaLookup), 0);
        let expected: Vec<Key> = s
            .table
            .rows
            .iter()
            .flat_map(|row| row.cells.iter())
            .filter(|key| s.selected(&s.table.cells[key]))
            .copied()
            .collect();
        assert_eq!(selected, expected);
    }
}
