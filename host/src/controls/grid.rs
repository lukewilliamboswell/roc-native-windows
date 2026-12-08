use super::collection::Delta;
use super::list_view::{ListView, RowDensity};
use crate::Result;
use crate::accessibility::grid::{
    self as automation, Action, Geometry, Operation, Projection, Snapshot, Table,
};
use crate::accessibility::{Mount, NativeName};
use crate::clipboard::read::ClipboardText;
use crate::view::position;
use crate::win32::{addr_of as address, child, set_text, window_text};
use crate::wire::{Key, Listener, Tree};
use std::cell::Cell as Slot;
use std::collections::{BTreeMap, VecDeque};
use std::ptr::null_mut;
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::{
    DrawFocusRect, GetDC, GetTextMetricsW, HFONT, MapWindowPoints, ReleaseDC, SelectObject,
    TEXTMETRICW,
};
use windows_sys::Win32::System::SystemServices::{SS_LEFT, SS_NOPREFIX};
use windows_sys::Win32::UI::Controls::*;
use windows_sys::Win32::UI::Input::Ime::{
    GCS_COMPSTR, ImmGetCompositionStringW, ImmGetContext, ImmReleaseContext,
};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

const TEXT_LIMIT: usize = 4096;

#[derive(Clone, PartialEq, Eq)]
struct Cell {
    key: Key,
    listener: (u32, Listener),
    value: String,
}

#[derive(PartialEq, Eq)]
struct Metadata {
    /// The cell's row element and column. The row's index follows from
    /// the report, so a row moving does not touch its cells.
    row: Key,
    column: usize,
    commit: Option<(u32, Listener)>,
    feedback: String,
}

pub(crate) struct Intent {
    pub(crate) grid: Key,
    source: IntentSource,
    text: String,
}

enum IntentSource {
    Edit(Cell),
    Paste {
        listener: (u32, Listener),
        revision: u64,
    },
}

struct Editing {
    handle: HWND,
    cell: Cell,
    generation: u64,
    name: Option<NativeName>,
    automation: Option<Mount>,
}

impl Editing {
    fn automation(&self, focus: HWND) -> automation::Editor {
        automation::Editor {
            cell: self.cell.key,
            hwnd: self.handle as usize,
            generation: self.generation,
            focused: self.handle == focus,
        }
    }
}

impl Drop for Editing {
    fn drop(&mut self) {
        drop(self.automation.take());
        drop(self.name.take());
        // SAFETY: The grid owns this live EDIT HWND on the UI thread.
        unsafe { DestroyWindow(self.handle) };
    }
}

#[derive(Default)]
struct Grid {
    report: ListView,
    cells: BTreeMap<Key, Metadata>,
    active: Option<Key>,
    selection: Option<(Key, Key)>,
    paste: Option<(u32, Listener)>,
    revision: u64,
    editing: Option<Editing>,
    edit_generation: u64,
    status: HWND,
    /// The text last written to `status`, so arrange never reads it back.
    status_written: String,
    enabled: bool,
    automation: Option<Projection>,
    automation_name: String,
    /// The automation table of the mounted rows, patched by each sync with
    /// only the rows and cells it changed, and the last geometry.
    table: Option<Arc<Table>>,
    geometry: Option<Arc<Geometry>>,
}

impl Grid {
    fn editable(&self, key: Key) -> Option<Cell> {
        if !self.enabled {
            return None;
        }
        let meta = self.cells.get(&key)?;
        let (row, column) = self.place(meta);
        Some(Cell {
            key,
            listener: meta.commit?,
            value: self.text(row, column).into(),
        })
    }

    fn range(&self) -> Option<automation::Range> {
        let (anchor, end) = self.selection?;
        let (row, column) = self.place(&self.cells[&end]);
        let (anchor_row, anchor_column) = self.place(&self.cells[&anchor]);
        Some((
            row.min(anchor_row),
            column.min(anchor_column),
            row.max(anchor_row),
            column.max(anchor_column),
        ))
    }

    /// The client rectangle the focus rectangle covers for the current range.
    fn range_rect(&self, hwnd: HWND) -> Option<RECT> {
        let (top, left, bottom, right) = self.range()?;
        range_rect(hwnd, top, left, bottom, right)
    }

    /// Repaint where the focus rectangle was and where it is now. A scroll
    /// moves the painted pixels with the rows, so `before` is the old
    /// range's rectangle measured after any scroll.
    fn repaint_range(&self, hwnd: HWND, before: Option<RECT>) {
        let after = self.range_rect(hwnd);
        let edges = |rect: RECT| (rect.left, rect.top, rect.right, rect.bottom);
        if before.is_some() && before.map(edges) == after.map(edges) {
            return;
        }
        for rect in [before, after].into_iter().flatten() {
            let rect = RECT {
                left: rect.left - 1,
                top: rect.top - 1,
                right: rect.right + 1,
                bottom: rect.bottom + 1,
            };
            crate::native::invalidate_rect(hwnd, &rect, false);
        }
    }

    fn move_to(&mut self, hwnd: HWND, row: usize, column: usize) -> Result<()> {
        let record = self
            .report
            .projection()
            .rows
            .get(row)
            .ok_or("grid row is not mounted")?;
        self.revision = self.revision.wrapping_add(1);
        self.active = Some(*record.mounted.get(column).ok_or("unknown grid column")?);
        self.report.select(hwnd, Some(&record.key))?;
        reveal_cell(hwnd, row, column);
        Ok(())
    }

    /// The row and column of a mounted cell.
    fn place(&self, meta: &Metadata) -> (usize, usize) {
        let row = self.report.row_index(meta.row).expect("a mounted grid row");
        (row, meta.column)
    }

    fn interaction_enabled(&self, hwnd: HWND) -> bool {
        // SAFETY: These checks run on the UI thread with the mounted grid HWND.
        self.enabled
            && unsafe {
                IsWindowVisible(hwnd) != 0
                    && IsWindowEnabled(hwnd) != 0
                    && IsWindowEnabled(GetAncestor(hwnd, GA_ROOT)) != 0
            }
    }
}

fn reveal_cell(hwnd: HWND, row: usize, column: usize) {
    // SAFETY: The live report is owned by this grid on the UI thread.
    unsafe {
        send(hwnd, LVM_ENSUREVISIBLE, row, 0);
        if let Some(rect) = subitem_rect(hwnd, row, column) {
            let mut client = RECT::default();
            GetClientRect(hwnd, &mut client);
            let scroll = if rect.left < 0 {
                rect.left
            } else {
                (rect.right - client.right).clamp(0, rect.left)
            };
            if scroll != 0 {
                send(hwnd, LVM_SCROLL, scroll as usize, 0);
            }
        }
    }
}

fn rect_to_uia(rect: RECT) -> windows::Win32::UI::Accessibility::UiaRect {
    windows::Win32::UI::Accessibility::UiaRect {
        left: f64::from(rect.left),
        top: f64::from(rect.top),
        width: f64::from((rect.right - rect.left).max(0)),
        height: f64::from((rect.bottom - rect.top).max(0)),
    }
}

fn scroll_axis(hwnd: HWND, axis: i32) -> automation::ScrollAxis {
    let mut info = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: SIF_PAGE | SIF_POS | SIF_RANGE,
        ..SCROLLINFO::default()
    };
    // SAFETY: The report lives on our UI thread and supplies the scrollbar state.
    if unsafe { GetScrollInfo(hwnd, axis, &mut info) } == 0 {
        return automation::ScrollAxis::default();
    }
    let length = (info.nMax - info.nMin + 1).max(0);
    let page = (info.nPage as i32).clamp(0, length);
    automation::ScrollAxis {
        position: (info.nPos - info.nMin).clamp(0, length - page),
        length,
        page,
    }
}

impl Grid {
    pub(crate) fn text(&self, row: usize, column: usize) -> &str {
        &self.report.projection().rows[row].cells[column]
    }
}

pub(crate) trait MountedGrid {
    fn report(&self) -> &ListView;
    fn report_mut(&mut self) -> &mut ListView;
    #[allow(clippy::too_many_arguments)] // The subtree, its native list, the surface font and state.
    fn sync(
        &mut self,
        tree: &Tree,
        key: Key,
        hwnd: HWND,
        font: HFONT,
        dpi: u32,
        enabled: bool,
        delta: Option<&Delta>,
    ) -> Result<()>;
    fn resolve(&self, intent: Intent) -> Option<(u32, Listener, String)>;
    fn accepts_paste(&self) -> bool;
    fn paste(&self, key: Key, clipboard: ClipboardText) -> Option<Intent>;
    fn paste_native(&self, key: Key, owner: HWND) -> Option<Intent>;
    fn editing(&self, hwnd: HWND) -> bool;
    fn cancel(&mut self, hwnd: HWND, refocus: bool);
    fn font(&self, font: HFONT);
    fn activate(&mut self, hwnd: HWND, row: usize, column: usize) -> Result<()>;
    fn select_range(
        &mut self,
        hwnd: HWND,
        start: (usize, usize),
        end: (usize, usize),
    ) -> Result<()>;
    fn mount_automation(&mut self, hwnd: HWND, name: &str) -> Result<()>;
    fn take_automation(&mut self) -> VecDeque<Action>;
    #[cfg(test)]
    fn queue_automation_for_test(&self, action: Action);
    fn automation_action(&mut self, key: Key, hwnd: HWND, action: Action)
    -> Result<Option<Intent>>;
    fn publish_automation(&mut self, hwnd: HWND);
    fn refresh_automation_interaction(&self, hwnd: HWND);
    fn navigate(&mut self, hwnd: HWND, key: u16, extend: bool) -> Result<()>;
    fn click(&mut self, hwnd: HWND, point: POINT) -> Result<bool>;
    fn begin(&mut self, hwnd: HWND, window: HWND, font: HFONT) -> Result<()>;
    fn composition(&self) -> bool;
    fn commit(&mut self, key: Key, hwnd: HWND) -> Option<Intent>;
    fn fill(&self, text: &str) -> Result<()>;
    fn location(&self, row: usize, column: &str) -> Result<(usize, usize)>;
    fn native_text(&self, hwnd: HWND, row: usize, column: usize) -> String;
    fn error(&self, row: usize, column: usize) -> &str;
    fn active(&self, row: usize, column: usize) -> bool;
    fn status_text(&self) -> String;
    /// The status line, once arrange has created it.
    fn status(&self) -> Option<HWND>;
    fn arrange(
        &mut self,
        hwnd: HWND,
        window: HWND,
        font: HFONT,
        status_height: i32,
    ) -> Result<HWND>;
    fn position_editor(&mut self, hwnd: HWND, window: HWND);
    /// The in-place editor while a cell is being edited.
    fn editor(&self) -> Option<HWND>;
    fn draw(&self, hwnd: HWND, details: &NMCUSTOMDRAW) -> isize;
    /// Check that the patched automation table holds exactly what a table
    /// built from every mounted cell would.
    #[cfg(test)]
    fn check_automation(&self) -> std::result::Result<(), String>;
}

type GridFactory = fn() -> Box<dyn MountedGrid>;

thread_local! {
    static FACTORY: Slot<Option<GridFactory>> = const { Slot::new(None) };
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_grid() -> u8 {
    crate::grants::register(host_policy::grants::Feature::Grid, install)
}

fn install() {
    FACTORY.set(Some(|| Box::new(Grid::default())));
}

/// Enable data grids on this thread, as `Win.Features.grid` does.
#[cfg(test)]
pub(crate) fn enable_for_tests() {
    install();
}

pub(crate) fn mount() -> Result<Box<dyn MountedGrid>> {
    let factory = FACTORY
        .get()
        .ok_or("data grids require Win.Features.grid!")?;
    Ok(factory())
}

impl MountedGrid for Grid {
    fn report(&self) -> &ListView {
        &self.report
    }

    fn report_mut(&mut self) -> &mut ListView {
        &mut self.report
    }

    fn sync(
        &mut self,
        tree: &Tree,
        key: Key,
        hwnd: HWND,
        font: HFONT,
        dpi: u32,
        enabled: bool,
        delta: Option<&Delta>,
    ) -> Result<()> {
        let density = RowDensity::parse(tree.node(key).attr("row-density"));
        self.report.sync_density(hwnd, dpi, density);
        let update = self.report.read(tree, key, true, delta)?;
        let paste = tree.mounted_event(key, "grid-paste");
        let old = &self.report.projection().rows;
        let full = update.columns.is_some();
        // The rows read again, and the rows they replace.
        let replaced = &old[update.start..update.start + update.removed];
        let rewritten_old = update.rewritten.iter().map(|(index, row)| {
            let at = if *index < update.start {
                *index
            } else {
                *index + update.removed - update.rows.len()
            };
            (&old[at], row)
        });
        let rows_moved = replaced.len() != update.rows.len()
            || replaced
                .iter()
                .zip(&update.rows)
                .chain(rewritten_old.clone())
                .any(|(before, after)| {
                    before.mount != after.mount || before.mounted != after.mounted
                });
        let gone: Vec<Key> = replaced
            .iter()
            .chain(rewritten_old.map(|(before, _)| before))
            .flat_map(|row| row.mounted.iter().copied())
            .collect();
        let mut fresh = Vec::new();
        let read = update
            .rows
            .iter()
            .chain(update.rewritten.iter().map(|(_, row)| row));
        for row in read {
            for (column, &cell) in row.mounted.iter().enumerate() {
                let feedback = tree.node(cell).attr("feedback").unwrap_or("");
                if feedback.contains('\0') {
                    return Err("grid feedback contains a NUL".into());
                }
                fresh.push((
                    cell,
                    Metadata {
                        row: row.mount,
                        column,
                        commit: tree.mounted_event(cell, "grid-commit"),
                        feedback: feedback.into(),
                    },
                ));
            }
        }
        // The first row once the update applies, for a default active cell.
        let first = update
            .rewritten
            .iter()
            .find(|(index, _)| *index == 0)
            .map(|(_, row)| row)
            .or_else(|| match update.start {
                0 => update.rows.first().or_else(|| old.get(update.removed)),
                _ => old.first(),
            })
            .and_then(|row| row.mounted.first().copied());

        let painted = self.range_rect(hwnd);
        let mut left: BTreeMap<Key, Metadata> = gone
            .iter()
            .filter_map(|cell| Some((*cell, self.cells.remove(cell)?)))
            .collect();
        let mut meta_changed = false;
        let mut read_cells = Vec::with_capacity(fresh.len());
        for (cell, meta) in fresh {
            meta_changed |= left.remove(&cell).as_ref() != Some(&meta);
            self.cells.insert(cell, meta);
            read_cells.push(cell);
        }
        meta_changed |= !left.is_empty();
        self.active = self
            .active
            .filter(|key| self.cells.contains_key(key))
            .or(first);
        self.selection = self
            .selection
            .filter(|(anchor, end)| self.cells.contains_key(anchor) && self.cells.contains_key(end))
            .or_else(|| self.active.map(|active| (active, active)));
        // A grid row's key is its element's key.
        let selected = self
            .active
            .and_then(|key| self.cells.get(&key))
            .map(|meta| meta.row.to_string());
        let native_changed = self
            .report
            .apply(hwnd, font, dpi, update, selected.as_deref())?;
        let restructured = native_changed || meta_changed || rows_moved;
        if restructured || self.paste != paste || self.enabled != enabled {
            self.revision = self.revision.wrapping_add(1);
        }
        self.paste = paste;
        // A full read may have changed the headers, so the table is built
        // again; otherwise only the rows and cells read are patched in.
        if full {
            if restructured {
                self.table = None;
            }
        } else if let Some(table) = &self.table
            && let Some(patched) =
                self.patch_table(table, rows_moved, &read_cells, left.into_keys())
        {
            self.table = Some(patched);
        }
        if restructured {
            self.repaint_range(hwnd, painted);
        }
        self.enabled = enabled;
        if let Some(editing) = &self.editing
            && self.editable(editing.cell.key).as_ref() != Some(&editing.cell)
        {
            self.cancel(hwnd, true);
        }
        Ok(())
    }

    fn resolve(&self, intent: Intent) -> Option<(u32, Listener, String)> {
        let (node, listener) = match intent.source {
            IntentSource::Edit(cell) if self.editable(cell.key).as_ref() == Some(&cell) => {
                cell.listener
            }
            IntentSource::Paste { listener, revision }
                if self.accepts_paste()
                    && revision == self.revision
                    && self.paste == Some(listener) =>
            {
                listener
            }
            _ => return None,
        };
        Some((node, listener, intent.text))
    }

    fn accepts_paste(&self) -> bool {
        self.enabled && self.paste.is_some() && self.active.is_some() && self.editing.is_none()
    }

    fn paste(&self, key: Key, clipboard: ClipboardText) -> Option<Intent> {
        let listener = self.paste.filter(|_| self.accepts_paste())?;
        let (top, left, bottom, right) = self.range()?;
        let report = self.report.projection();
        let height = (report.rows.len() - top).min(64);
        let width = (report.columns.len() - left).min(32);
        let text = match clipboard {
            ClipboardText::Oversized => "oversized".into(),
            ClipboardText::Unavailable => "unavailable".into(),
            ClipboardText::Text(raw) => {
                let mut parts = vec![
                    (top + 1).to_string(),
                    (bottom - top + 1).to_string(),
                    (right - left + 1).to_string(),
                    height.to_string(),
                    width.to_string(),
                ];
                parts.extend(
                    report.columns[left..left + width]
                        .iter()
                        .map(|column| column.key.clone()),
                );
                let mask = report.rows[top..top + height]
                    .iter()
                    .flat_map(|row| row.mounted[left..left + width].iter())
                    .map(|cell| {
                        if self.cells[cell].commit.is_some() {
                            '1'
                        } else {
                            '0'
                        }
                    })
                    .collect();
                parts.push(mask);
                parts.push(raw);
                parts.join("\0")
            }
        };
        Some(Intent {
            grid: key,
            source: IntentSource::Paste {
                listener,
                revision: self.revision,
            },
            text,
        })
    }

    fn paste_native(&self, key: Key, owner: HWND) -> Option<Intent> {
        self.paste(key, crate::clipboard::read::read(owner))
    }

    fn editing(&self, hwnd: HWND) -> bool {
        self.editing
            .as_ref()
            .is_some_and(|editing| editing.handle == hwnd)
    }

    fn cancel(&mut self, hwnd: HWND, refocus: bool) {
        let Some(editing) = self.editing.take() else {
            return;
        };
        if let Some(automation) = &self.automation {
            automation.retire_editor();
        }
        drop(editing);
        if refocus && self.interaction_enabled(hwnd) {
            // SAFETY: The report is on the UI thread and outlives the editor.
            unsafe { SetFocus(hwnd) };
        }
        self.refresh_automation_interaction(hwnd);
    }

    fn font(&self, font: HFONT) {
        if let Some(editing) = &self.editing {
            crate::native::set_font(editing.handle, font, true);
        }
        if !self.status.is_null() {
            crate::native::set_font(self.status, font, true);
        }
    }

    fn activate(&mut self, hwnd: HWND, row: usize, column: usize) -> Result<()> {
        self.select_range(hwnd, (row, column), (row, column))
    }

    fn select_range(
        &mut self,
        hwnd: HWND,
        start: (usize, usize),
        end: (usize, usize),
    ) -> Result<()> {
        let anchor = *self
            .report
            .projection()
            .rows
            .get(start.0)
            .ok_or("grid row is not mounted")?
            .mounted
            .get(start.1)
            .ok_or("unknown grid column")?;
        self.move_to(hwnd, end.0, end.1)?;
        // Measure the old range after any scroll the move made.
        let before = self.range_rect(hwnd);
        self.selection = self.active.map(|end| (anchor, end));
        self.repaint_range(hwnd, before);
        Ok(())
    }

    fn mount_automation(&mut self, hwnd: HWND, name: &str) -> Result<()> {
        if self.automation.is_none() {
            self.automation = Some(Projection::new(hwnd)?);
        }
        if self.automation_name != name {
            self.automation_name = name.to_owned();
        }
        Ok(())
    }

    fn take_automation(&mut self) -> VecDeque<Action> {
        self.automation
            .as_mut()
            .map_or_else(Default::default, |automation| {
                automation.announce();
                automation.drain()
            })
    }

    #[cfg(test)]
    fn queue_automation_for_test(&self, action: Action) {
        if let Some(automation) = &self.automation {
            automation.queue_action_for_test(action);
        }
    }

    fn automation_action(
        &mut self,
        key: Key,
        hwnd: HWND,
        action: Action,
    ) -> Result<Option<Intent>> {
        let Some(cell) = self
            .cells
            .get(&action.cell)
            .filter(|_| self.interaction_enabled(hwnd))
        else {
            return Ok(None);
        };
        let (row, column) = self.place(cell);
        match action.operation {
            Operation::SetValue(text) => {
                return Ok(self
                    .editable(action.cell)
                    .filter(|_| self.editing.is_none())
                    .map(|cell| Intent {
                        grid: key,
                        source: IntentSource::Edit(cell),
                        text,
                    }));
            }
            Operation::Select => self.activate(hwnd, row, column)?,
            Operation::ChangeSelection(change) => {
                if let Ok(Some((top, left, bottom, right))) =
                    change.updated(self.range(), row, column)
                {
                    self.select_range(hwnd, (top, left), (bottom, right))?;
                }
            }
            Operation::Reveal => reveal_cell(hwnd, row, column),
            Operation::Focus(editor) => {
                // A focus request queued before F2 must not dismiss the new editor.
                if self.editing.as_ref().map(|edit| edit.generation) != editor {
                    return Ok(None);
                }
                if self.editing.is_some() {
                    self.cancel(hwnd, false);
                }
                // UIA can focus an item before requesting a selection change.
                self.move_to(hwnd, row, column)?;
                // SAFETY: The grid is live, enabled, and on this UI thread.
                unsafe { SetFocus(hwnd) };
            }
            Operation::FocusEditor(generation) => {
                if let Some(editing) = self
                    .editing
                    .as_ref()
                    .filter(|edit| edit.generation == generation && edit.cell.key == action.cell)
                {
                    // SAFETY: This EDIT still belongs to the enabled grid.
                    unsafe { SetFocus(editing.handle) };
                }
            }
            Operation::Scroll([x, y]) => {
                let horizontal = scroll_axis(hwnd, SB_HORZ);
                let vertical = scroll_axis(hwnd, SB_VERT);
                let row_height =
                    subitem_rect(hwnd, 0, 0).map_or(1, |rect| (rect.bottom - rect.top).max(1));
                // Report-mode horizontal scrolling uses device pixels and
                // vertical scrolling uses row heights.
                send(
                    hwnd,
                    LVM_SCROLL,
                    (x - horizontal.position) as usize,
                    ((y - vertical.position) * row_height) as isize,
                );
            }
        }
        Ok(None)
    }

    fn publish_automation(&mut self, hwnd: HWND) {
        if self.automation.is_none() {
            return;
        }
        // The table changes only with the grid's rows, cells, values and
        // feedback, and each sync patches it with only what changed.
        // Geometry is a handful of queries per column.
        let table = match &self.table {
            Some(table) => table.clone(),
            None => {
                let table = Arc::new(self.automation_table());
                self.table = Some(table.clone());
                table
            }
        };
        let columns = self.report.projection().columns.len();
        let rows = self.report.projection().rows.len();
        let geometry = geometry(hwnd, columns, rows);
        let geometry = match &self.geometry {
            Some(last) if **last == geometry => last.clone(),
            _ => {
                let geometry = Arc::new(geometry);
                self.geometry = Some(geometry.clone());
                geometry
            }
        };
        // SAFETY: GetFocus reads this UI thread's focus.
        let focus = unsafe { GetFocus() };
        let snapshot = Snapshot {
            name: self.automation_name.clone(),
            table,
            geometry,
            bounds: rect_to_uia(win_rect(hwnd)),
            active: self.active,
            range: self.range(),
            focused: focus == hwnd,
            enabled: self.interaction_enabled(hwnd),
            editor: self
                .editing
                .as_ref()
                .map(|editing| editing.automation(focus)),
            scroll: [scroll_axis(hwnd, SB_HORZ), scroll_axis(hwnd, SB_VERT)],
        };
        if let Some(automation) = &self.automation {
            automation.update(snapshot);
        }
    }

    fn refresh_automation_interaction(&self, hwnd: HWND) {
        if let Some(automation) = &self.automation {
            // SAFETY: GetFocus refers to the UI thread that owns the live grid.
            let focus = unsafe { GetFocus() };
            automation.set_interaction(
                self.interaction_enabled(hwnd),
                focus == hwnd,
                self.editing(focus),
            );
        }
    }

    fn navigate(&mut self, hwnd: HWND, key: u16, extend: bool) -> Result<()> {
        let report = self.report.projection();
        let Some(meta) = self.active.and_then(|id| self.cells.get(&id)) else {
            return Ok(());
        };
        let position = self.place(meta);
        let (row, column) = position;
        let (row, column) = match key {
            VK_LEFT => (row, column.saturating_sub(1)),
            VK_RIGHT => (row, (column + 1).min(report.columns.len() - 1)),
            VK_UP => (row.saturating_sub(1), column),
            VK_DOWN => ((row + 1).min(report.rows.len() - 1), column),
            _ => return Ok(()),
        };
        let start = if extend {
            self.selection
                .map_or(position, |(anchor, _)| self.place(&self.cells[&anchor]))
        } else {
            (row, column)
        };
        self.select_range(hwnd, start, (row, column))
    }

    fn click(&mut self, hwnd: HWND, point: POINT) -> Result<bool> {
        let mut hit = LVHITTESTINFO {
            pt: point,
            ..LVHITTESTINFO::default()
        };
        // The report reads the point and writes the provided hit record.
        let index = send(hwnd, LVM_SUBITEMHITTEST, 0, address(&mut hit));
        if index < 0 || hit.iSubItem < 0 {
            return Ok(false);
        }
        self.activate(hwnd, index as usize, hit.iSubItem as usize)?;
        Ok(true)
    }

    fn begin(&mut self, hwnd: HWND, window: HWND, font: HFONT) -> Result<()> {
        if self.editing.is_some() {
            return Ok(());
        }
        let Some(cell) = self.active.and_then(|key| self.editable(key)) else {
            return Ok(());
        };
        let handle = child(
            window,
            font,
            WS_EX_CLIENTEDGE,
            w!("EDIT"),
            ES_AUTOHSCROLL as u32,
        )?;
        set_text(handle, &cell.value);
        // SAFETY: The EDIT lives on the UI thread and receives only scalar payloads.
        unsafe {
            SendMessageW(handle, EM_LIMITTEXT, TEXT_LIMIT, 0);
            SendMessageW(handle, EM_SETSEL, 0, -1);
        }
        let column = self.cells[&cell.key].column;
        let mut name = None;
        NativeName::annotate(
            handle,
            &self.report.projection().columns[column].heading,
            &mut name,
        );
        if let Some(annotation) = &mut name {
            annotation.help(&self.cells[&cell.key].feedback);
        }
        self.edit_generation = self.edit_generation.wrapping_add(1);
        let mut editing = Editing {
            handle,
            cell,
            generation: self.edit_generation,
            name,
            automation: None,
        };
        if let Some(automation) = &self.automation {
            editing.automation =
                Some(automation.mount_editor(handle, editing.automation(null_mut()))?);
        }
        self.editing = Some(editing);
        self.position_editor(hwnd, window);
        self.publish_automation(hwnd);
        if self.editing.is_some() {
            // SAFETY: The transient editor is live and arranged.
            unsafe { SetFocus(handle) };
            self.refresh_automation_interaction(hwnd);
        }
        Ok(())
    }

    fn composition(&self) -> bool {
        let Some(editing) = &self.editing else {
            return false;
        };
        // SAFETY: The EDIT owns the IME context, which is released before return.
        unsafe {
            let context = ImmGetContext(editing.handle);
            if context.is_null() {
                return false;
            }
            let composing = ImmGetCompositionStringW(context, GCS_COMPSTR, null_mut(), 0) > 0;
            ImmReleaseContext(editing.handle, context);
            composing
        }
    }

    fn commit(&mut self, key: Key, hwnd: HWND) -> Option<Intent> {
        let editing = self.editing.as_ref()?;
        let intent = Intent {
            grid: key,
            source: IntentSource::Edit(editing.cell.clone()),
            text: window_text(editing.handle),
        };
        self.cancel(hwnd, true);
        Some(intent)
    }

    fn fill(&self, text: &str) -> Result<()> {
        let editing = self.editing.as_ref().ok_or("no grid editor is open")?;
        if text.contains('\0') || text.encode_utf16().count() > TEXT_LIMIT {
            return Err("grid drafts allow at most 4096 UTF-16 units and no NUL".into());
        }
        set_text(editing.handle, text);
        Ok(())
    }

    fn location(&self, row: usize, column: &str) -> Result<(usize, usize)> {
        let report = self.report.projection();
        if row >= report.rows.len() {
            return Err(format!("grid row {} is not mounted", row + 1));
        }
        let column = report
            .columns
            .iter()
            .position(|item| item.key == column)
            .ok_or_else(|| format!("unknown grid column {column:?}"))?;
        Ok((row, column))
    }

    fn native_text(&self, hwnd: HWND, row: usize, column: usize) -> String {
        let size = self
            .text(row, column)
            .encode_utf16()
            .count()
            .saturating_add(2);
        let mut utf16 = vec![0; size];
        let mut item = LVITEMW {
            iSubItem: column as i32,
            pszText: utf16.as_mut_ptr(),
            cchTextMax: size as i32,
            ..LVITEMW::default()
        };
        // The report writes within the buffer described by this LVITEMW.
        let used = send(hwnd, LVM_GETITEMTEXTW, row, address(&mut item)) as usize;
        String::from_utf16_lossy(&utf16[..used.min(utf16.len())])
    }

    fn error(&self, row: usize, column: usize) -> &str {
        let key = self.report.projection().rows[row].mounted[column];
        &self.cells[&key].feedback
    }

    fn active(&self, row: usize, column: usize) -> bool {
        self.active == Some(self.report.projection().rows[row].mounted[column])
    }

    fn status(&self) -> Option<HWND> {
        (!self.status.is_null()).then_some(self.status)
    }

    fn status_text(&self) -> String {
        let mut status = if let Some(meta) = self.active.and_then(|key| self.cells.get(&key)) {
            let (row, column) = self.place(meta);
            let heading = &self.report.projection().columns[column].heading;
            if meta.feedback.is_empty() {
                format!("Row {} Â· {heading}", row + 1)
            } else {
                format!("Row {} Â· {heading}: {}", row + 1, meta.feedback)
            }
        } else {
            "No rows".into()
        };
        if let Some((top, left, bottom, right)) = self.range()
            && (top != bottom || left != right)
        {
            status.push_str(&format!(
                " Â· {} Ã— {} cells selected",
                bottom - top + 1,
                right - left + 1
            ));
        }
        status
    }

    fn arrange(
        &mut self,
        hwnd: HWND,
        window: HWND,
        font: HFONT,
        status_height: i32,
    ) -> Result<HWND> {
        if self.status.is_null() {
            self.status = child(window, font, 0, w!("STATIC"), SS_LEFT | SS_NOPREFIX)?;
        }
        let mut rect = win_rect(hwnd);
        // SAFETY: A RECT contains two adjacent POINT values.
        unsafe { MapWindowPoints(null_mut(), window, (&mut rect as *mut RECT).cast(), 2) };
        let status = self.status_text();
        if self.status_written != status {
            set_text(self.status, &status);
            self.status_written = status;
        }
        // The status line follows the grid in the sibling (and tab) order
        // so the surface's arrange chain stays intact while editing too.
        position(
            self.status,
            hwnd,
            rect.left,
            rect.bottom,
            rect.right - rect.left,
            status_height,
        );
        self.position_editor(hwnd, window);
        self.publish_automation(hwnd);
        Ok(self.status)
    }

    fn position_editor(&mut self, hwnd: HWND, window: HWND) {
        let Some(editing) = &self.editing else {
            return;
        };
        let rect = self.cells.get(&editing.cell.key).and_then(|meta| {
            let (row, column) = self.place(meta);
            visible_rect(hwnd, row, column)
        });
        let Some(mut rect) = rect else {
            self.cancel(hwnd, true);
            return;
        };
        // SAFETY: Both windows are on this thread, and the RECT contains two POINTs.
        unsafe { MapWindowPoints(hwnd, window, (&mut rect as *mut RECT).cast(), 2) };
        // Keep the editor directly above the grid, where arrange expects it.
        // SAFETY: The grid and editor are live siblings on this thread.
        let above = match unsafe { GetWindow(hwnd, GW_HWNDPREV) } {
            previous if previous == editing.handle => unsafe { GetWindow(previous, GW_HWNDPREV) },
            previous => previous,
        };
        let row_height = (rect.bottom - rect.top).max(1);
        let editor_height = editor_height(editing.handle, row_height);
        let top = rect.top + (row_height - editor_height) / 2;
        position(
            editing.handle,
            if above.is_null() { HWND_TOP } else { above },
            rect.left,
            top,
            rect.right - rect.left,
            editor_height,
        );
    }

    fn editor(&self) -> Option<HWND> {
        self.editing.as_ref().map(|editing| editing.handle)
    }

    fn draw(&self, hwnd: HWND, details: &NMCUSTOMDRAW) -> isize {
        match details.dwDrawStage {
            CDDS_PREPAINT => CDRF_NOTIFYPOSTPAINT as isize,
            CDDS_POSTPAINT => {
                if let Some((top, left, bottom, right)) = self.range()
                    && let Some(mut rect) = range_rect(hwnd, top, left, bottom, right)
                {
                    rect.left += 1;
                    rect.right -= 1;
                    // SAFETY: The WM_NOTIFY payload provides a live paint DC.
                    unsafe { DrawFocusRect(details.hdc, &rect) };
                }
                CDRF_DODEFAULT as isize
            }
            _ => CDRF_DODEFAULT as isize,
        }
    }

    #[cfg(test)]
    fn check_automation(&self) -> std::result::Result<(), String> {
        let Some(table) = &self.table else {
            return Ok(());
        };
        let fresh = self.automation_table();
        if table.headers != fresh.headers {
            return Err("the patched table's headers differ".into());
        }
        if table.rows != fresh.rows {
            return Err(format!(
                "patched rows {:?}, fresh rows {:?}",
                table.rows, fresh.rows
            ));
        }
        let cells = |table: &Table| -> Vec<(Key, automation::Cell)> {
            table
                .cells
                .iter()
                .map(|(key, cell)| (key, cell.clone()))
                .collect()
        };
        let (patched, fresh) = (cells(table), cells(&fresh));
        if patched != fresh {
            return Err(format!("patched cells {patched:?}, fresh cells {fresh:?}"));
        }
        for (row, data) in table.rows.iter().enumerate() {
            for &cell in data.cells.iter() {
                if table.row_of(&table.cells[&cell]) != row {
                    return Err(format!("cell {cell} is not in row {row}"));
                }
            }
        }
        Ok(())
    }
}

impl Drop for Grid {
    fn drop(&mut self) {
        self.editing.take();
        if !self.status.is_null() {
            // SAFETY: The status label belongs to the grid on this thread.
            unsafe { DestroyWindow(self.status) };
        }
    }
}

impl Grid {
    fn automation_table(&self) -> Table {
        let report = self.report.projection();
        let headers = report
            .columns
            .iter()
            .map(|column| column.heading.clone())
            .collect();
        let mut rows = Vec::with_capacity(report.rows.len());
        let mut cells = BTreeMap::new();
        for rendered in &report.rows {
            rows.push(automation::Row {
                key: rendered.mount,
                cells: rendered.mounted.as_slice().into(),
            });
            for &key in &rendered.mounted {
                crate::work::count(crate::work::Op::UiaSnapshot);
                cells.insert(key, self.automation_cell(key));
            }
        }
        Table::new(headers, rows, cells)
    }

    /// The automation cell of a mounted cell.
    fn automation_cell(&self, key: Key) -> automation::Cell {
        let meta = &self.cells[&key];
        let (row, column) = self.place(meta);
        automation::Cell {
            row_key: meta.row,
            column,
            value: self.text(row, column).into(),
            feedback: meta.feedback.clone(),
            read_only: meta.commit.is_none(),
        }
    }

    /// The automation table with the cells a sync read again, the cells
    /// that left and, when rows moved, the new row order. Only cells whose
    /// value, feedback or editability changed are copied (data-3). None
    /// when nothing the table holds changed.
    fn patch_table(
        &self,
        table: &Table,
        rows_moved: bool,
        read: &[Key],
        left: impl Iterator<Item = Key>,
    ) -> Option<Arc<Table>> {
        let rows = rows_moved.then(|| {
            self.report
                .projection()
                .rows
                .iter()
                .map(|row| automation::Row {
                    key: row.mount,
                    cells: table
                        .row_cells(row.mount)
                        .filter(|cells| cells[..] == row.mounted[..])
                        .cloned()
                        .unwrap_or_else(|| row.mounted.as_slice().into()),
                })
                .collect()
        });
        let mut edits: Vec<_> = left.map(|key| (key, None)).collect();
        for &key in read {
            let cell = self.automation_cell(key);
            if table.cells.get(&key) != Some(&cell) {
                edits.push((key, Some(cell)));
            }
        }
        (rows.is_some() || !edits.is_empty()).then(|| Arc::new(table.patch(rows, edits)))
    }
}

/// Read where the grid's columns, rows and headers are: two queries per
/// column and a few for the whole list.
fn geometry(hwnd: HWND, columns: usize, rows: usize) -> Geometry {
    let header = send(hwnd, LVM_GETHEADER, 0, 0) as HWND;
    let headers = (0..columns)
        .map(|column| {
            let mut rect = RECT::default();
            if send(header, HDM_GETITEMRECT, column, address(&mut rect)) != 0 {
                // SAFETY: The header and RECT are live; two points map a RECT.
                unsafe { MapWindowPoints(header, null_mut(), (&mut rect as *mut RECT).cast(), 2) };
            }
            (rect.left, rect.top, rect.right, rect.bottom)
        })
        .collect();
    let first = send(hwnd, LVM_GETTOPINDEX, 0, 0).max(0) as usize;
    let mut client = RECT::default();
    // SAFETY: The report is a live HWND and the RECT is writable.
    unsafe { GetClientRect(hwnd, &mut client) };
    let header_rect = win_rect(header);
    // Map one point at a time: two points would be read as a RECT and
    // reordered in a mirrored window.
    let mut origin = [POINT::default(), POINT { x: 1, y: 0 }];
    for point in &mut origin {
        // SAFETY: The POINT is writable and both windows are on this thread.
        unsafe { MapWindowPoints(hwnd, null_mut(), point, 1) };
    }
    let spans: Vec<RECT> = if first < rows {
        (0..columns)
            .map_while(|column| subitem_rect(hwnd, first, column))
            .collect()
    } else {
        Vec::new()
    };
    let (top, height) = spans
        .first()
        .map_or((0, 0), |rect| (rect.top, rect.bottom - rect.top));
    Geometry {
        origin: (origin[0].x, origin[0].y, origin[1].x - origin[0].x),
        client: (client.left, client.right, client.bottom),
        header: header_rect.bottom - header_rect.top,
        first,
        top,
        height,
        columns: spans.iter().map(|rect| (rect.left, rect.right)).collect(),
        headers,
    }
}

/// Compare each cell's rectangle derived from `geometry` with the one the
/// grid used to query per cell (data-3's eager snapshot), and return how
/// many cells were on screen.
#[cfg(test)]
pub(crate) fn derived_bounds_match_queried(
    hwnd: HWND,
    rows: usize,
    columns: usize,
) -> std::result::Result<usize, String> {
    let derived = geometry(hwnd, columns, rows);
    let first = send(hwnd, LVM_GETTOPINDEX, 0, 0).max(0) as usize;
    let count = send(hwnd, LVM_GETCOUNTPERPAGE, 0, 0).max(0) as usize;
    let limit = first.saturating_add(count).saturating_add(1);
    let edges = |r: windows::Win32::UI::Accessibility::UiaRect| (r.left, r.top, r.width, r.height);
    let mut visible = 0;
    for row in 0..rows {
        for column in 0..columns {
            let mut queried = windows::Win32::UI::Accessibility::UiaRect::default();
            if (first..limit).contains(&row)
                && let Some(mut rect) = visible_rect(hwnd, row, column)
            {
                // SAFETY: Map the live cell's client RECT to screen coordinates.
                unsafe { MapWindowPoints(hwnd, null_mut(), (&mut rect as *mut RECT).cast(), 2) };
                queried = rect_to_uia(rect);
                visible += 1;
            }
            let cell = derived.cell(row, column);
            if edges(cell) != edges(queried) {
                return Err(format!(
                    "cell ({row}, {column}) with top row {first}: derived {:?}, queried {:?}",
                    edges(cell),
                    edges(queried)
                ));
            }
        }
    }
    Ok(visible)
}

fn editor_height(editor: HWND, row_height: i32) -> i32 {
    // SAFETY: The in-place EDIT is live on this thread; the DC and font are restored.
    unsafe {
        let dc = GetDC(editor);
        if dc.is_null() {
            return row_height;
        }
        let font = SendMessageW(editor, WM_GETFONT, 0, 0) as HFONT;
        let previous = if !font.is_null() {
            SelectObject(dc, font)
        } else {
            null_mut()
        };
        let mut metrics = TEXTMETRICW::default();
        let ok = GetTextMetricsW(dc, &mut metrics) != 0;
        if !font.is_null() {
            SelectObject(dc, previous);
        }
        ReleaseDC(editor, dc);
        if ok && metrics.tmHeight > 0 {
            (metrics.tmHeight + 8).min(row_height).max(1)
        } else {
            row_height
        }
    }
}

fn win_rect(hwnd: HWND) -> RECT {
    let mut rect = RECT::default();
    // SAFETY: The RECT is writable and the HWND is owned by this thread.
    unsafe { GetWindowRect(hwnd, &mut rect) };
    rect
}

fn subitem_rect(hwnd: HWND, row: usize, column: usize) -> Option<RECT> {
    let mut rect = RECT {
        top: column as i32,
        left: LVIR_BOUNDS as i32,
        ..RECT::default()
    };
    // The report takes a row index and writable RECT with input members.
    if send(hwnd, LVM_GETSUBITEMRECT, row, address(&mut rect)) == 0 {
        return None;
    }
    if column == 0 {
        rect.right = rect.left + send(hwnd, LVM_GETCOLUMNWIDTH, 0, 0) as i32;
    }
    Some(rect)
}

fn visible_rect(hwnd: HWND, row: usize, column: usize) -> Option<RECT> {
    let mut rect = subitem_rect(hwnd, row, column)?;
    let mut client = RECT::default();
    // SAFETY: The report is a live HWND and the RECT is writable.
    let header = unsafe {
        GetClientRect(hwnd, &mut client);
        send(hwnd, LVM_GETHEADER, 0, 0) as HWND
    };
    let header = win_rect(header);
    rect.left = rect.left.max(client.left);
    rect.right = rect.right.min(client.right);
    (rect.top >= header.bottom - header.top
        && rect.bottom <= client.bottom
        && rect.right > rect.left)
        .then_some(rect)
}

fn range_rect(hwnd: HWND, top: usize, left: usize, bottom: usize, right: usize) -> Option<RECT> {
    let first = subitem_rect(hwnd, top, left)?;
    let last = subitem_rect(hwnd, bottom, right)?;
    let mut client = RECT::default();
    // SAFETY: The report HWND is live and provides a writable client RECT.
    let header = unsafe {
        GetClientRect(hwnd, &mut client);
        send(hwnd, LVM_GETHEADER, 0, 0) as HWND
    };
    let header = win_rect(header);
    let rect = RECT {
        left: first.left.max(client.left),
        top: first.top.max(header.bottom - header.top),
        right: last.right.min(client.right),
        bottom: last.bottom.min(client.bottom),
    };
    (rect.right > rect.left && rect.bottom > rect.top).then_some(rect)
}

/// Send a list view or header message for the grid, counted as list work.
fn send(hwnd: HWND, message: u32, wparam: usize, lparam: isize) -> isize {
    crate::native::send(crate::work::Op::ListMessage, hwnd, message, wparam, lparam)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::surfaces::OwnedWindow;
    use std::ptr::null;

    #[test]
    fn native_owner_must_be_enabled_for_grid_automation() {
        // SAFETY: Both native windows belong to this test thread. The owner
        // stays offscreen and does not activate the test process.
        unsafe {
            let owner = OwnedWindow(CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!("Grid automation test"),
                WS_POPUP,
                -400,
                -400,
                100,
                100,
                null_mut(),
                null_mut(),
                null_mut(),
                null(),
            ));
            assert!(!owner.0.is_null());
            let handle = child(owner.0, null_mut(), 0, w!("STATIC"), WS_VISIBLE).unwrap();
            let mut grid = Grid::default();
            grid.enabled = true;
            assert!(!grid.interaction_enabled(handle));
            ShowWindow(owner.0, SW_SHOWNOACTIVATE);
            assert!(grid.interaction_enabled(handle));
            EnableWindow(owner.0, 0);
            assert_ne!(IsWindowEnabled(handle), 0);
            assert!(!grid.interaction_enabled(handle));
            EnableWindow(owner.0, 1);
            assert!(grid.interaction_enabled(handle));
        }
    }

    #[test]
    fn queued_paste_is_rejected_while_editor_is_open() {
        // SAFETY: Both native windows stay offscreen and belong to this test thread.
        let owner = OwnedWindow(unsafe {
            CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!("Grid paste guard test"),
                WS_POPUP,
                -400,
                -400,
                100,
                100,
                null_mut(),
                null_mut(),
                null_mut(),
                null(),
            )
        });
        assert!(!owner.0.is_null());
        let edit = child(owner.0, null_mut(), 0, w!("EDIT"), 0).unwrap();
        let paste_listener = (
            1,
            Listener {
                handler: 7,
                kind: 1,
                policies: 0,
            },
        );
        let commit_listener = (
            2,
            Listener {
                handler: 8,
                kind: 1,
                policies: 0,
            },
        );
        let mut grid = Grid::default();
        grid.enabled = true;
        grid.active = Some(11);
        grid.paste = Some(paste_listener);
        grid.revision = 3;
        let make_intent = || Intent {
            grid: 1,
            source: IntentSource::Paste {
                listener: paste_listener,
                revision: 3,
            },
            text: "payload".into(),
        };
        assert!(grid.resolve(make_intent()).is_some());

        grid.editing = Some(Editing {
            handle: edit,
            cell: Cell {
                key: 11,
                listener: commit_listener,
                value: "before".into(),
            },
            generation: 1,
            name: None,
            automation: None,
        });
        assert!(
            grid.resolve(make_intent()).is_none(),
            "a queued paste intent must not resolve while an in-place editor is open"
        );
    }

    #[test]
    fn select_range_rejects_out_of_bounds_anchor() {
        let mut grid = Grid::default();
        let err = grid
            .select_range(null_mut(), (0, 0), (0, 0))
            .expect_err("selecting on an empty grid must return an error, not panic");
        assert!(err.contains("not mounted"), "unexpected error: {err}");
    }
}
