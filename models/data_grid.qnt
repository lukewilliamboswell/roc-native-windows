// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows native DataGrid control,
 * its mounted row/cell projection, rectangular selection, in-place cell editor
 * lifecycle, rectangular clipboard paste validation, and UI Automation (UIA)
 * snapshot synchronization.
 *
 * Grounded in:
 * - `host/src/controls/grid.rs` (`Grid`, `Metadata`, `Editing`, `Intent`,
 *   `sync`, `begin`, `commit`, `cancel`, `navigate`, `select_range`, `paste`,
 *   `resolve`, `patch_table`, `publish_automation`)
 * - `host/src/accessibility/grid.rs` (`Snapshot`, `Table`, `Row`, `Cell`,
 *   `Editor`, `Projection`)
 * - `host/src/window/mod.rs` (`grid_keyboard`, `grid_notify`, `drain_grid`,
 *   `deliver_grid`, `automation_actions`)
 * - `platform/Ui.roc` (`grid_paste_from_payload`, `GridPasteError`, `Feedback`)
 */
module data_grid {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Bounded set of stable row mount identities (`wire::Key`).
  pure val ROW_KEYS: Set[int] = Set(1, 2, 3)

  /// Maximum mounted rows in this bounded model (mirrors 1024-row host cap).
  pure val MAX_ROWS: int = 3

  /// Fixed column indices (`0..NUM_COLS - 1`).
  pure val NUM_COLS: int = 3
  pure val COLS: Set[int] = Set(0, 1, 2)

  /// Valid committed cell values accepted by Roc validation.
  pure val VALID_VALUES: Set[str] = Set("a", "b", "c")

  /// Draft text values a user may type into the live EDIT HWND.
  /// `"bad"` models input that Roc validation rejects with `Feedback::Invalid`.
  pure val DRAFT_VALUES: Set[str] = Set("a", "b", "c", "bad")

  /// Bounded paste clipboard dimensions (allows testing single-cell, multi-cell
  /// match, mismatch, and out-of-bounds rectangles).
  pure val PASTE_SIZES: Set[int] = Set(1, 2, 3)

  /// Stable cell mount identity `(rowKey, col)` (each mounted cell carries its
  /// row's mount key and column index in `Grid.cells: BTreeMap<Key, Metadata>`).
  type CellKey = {
    rowKey: int,
    col: int,
  }

  /// Per-cell validation feedback (`Ui.Feedback`: `Clear | Invalid(Str)`).
  type Feedback =
    | Clear
    | Invalid

  /// Committed state of one mounted grid cell (`ListView` text + `Metadata`).
  type CellState = {
    value: str,
    editable: bool,
    feedback: Feedback,
  }

  /// Active cell and Shift+Arrow rectangular selection endpoints
  /// (`Grid.active: Option<Key>`, `Grid.selection: Option<(Key, Key)>`).
  type Selection =
    | NoSelection
    | Range({ anchor: CellKey, active: CellKey })

  /// Normalized visual bounding rectangle `(top, left, bottom, right)`
  /// (`accessibility::grid::Range`).
  type Rect = {
    top: int,
    left: int,
    bottom: int,
    right: int,
  }

  /// In-place EDIT HWND lifecycle (`Grid.editing: Option<Editing>`).
  /// Tracks the cell's stable `(rowKey, col)` identity, its current visual row
  /// index `editorRow` in `rowOrder`, the live draft text, and the baseline
  /// committed value captured when editing began (`Editing.cell.value`).
  type EditorState =
    | EditorClosed
    | EditorOpen({
        rowKey: int,
        col: int,
        editorRow: int,
        draft: str,
        baseline: str,
      })

  /// Queued rectangular paste intent (`IntentSource::Paste` in `App.grid_intents`).
  type PasteRequest = {
    top: int,
    left: int,
    selHeight: int,
    selWidth: int,
    clipHeight: int,
    clipWidth: int,
    clipValue: str,
    revision: int,
  }

  /// Pending paste intent slot awaiting `drain_grid` -> `Grid::resolve`.
  type PendingPaste =
    | NoPendingPaste
    | QueuedPaste(PasteRequest)

  /// Result of the most recent paste resolution (`Ui.GridPasteError` or accept).
  type PasteOutcome =
    | PasteNone
    | PasteAccepted({ top: int, left: int, height: int, width: int })
    | PasteRejected(str)

  /// Arrow key navigation directions (`VK_LEFT`, `VK_RIGHT`, `VK_UP`, `VK_DOWN`).
  type NavDir =
    | DirLeft
    | DirRight
    | DirUp
    | DirDown

  /// UIA cell record (`accessibility::grid::Cell`).
  type UiaCell = {
    rowKey: int,
    col: int,
    value: str,
    feedback: Feedback,
    readOnly: bool,
  }

  /// UIA editor projection (`accessibility::grid::Editor` presence & target).
  type UiaEditor =
    | UiaNoEditor
    | UiaEditorOn(CellKey)

  // =========================================================================
  // 2. State Variables (grounded in `Grid` & `accessibility::grid::Snapshot`)
  // =========================================================================

  /// Mounted row mount keys in visual order (`Grid.report.projection().rows`).
  var rowOrder: List[int]

  /// Mounted cells indexed by stable `CellKey` (`Grid.cells` + `ListView` text).
  var cells: CellKey -> CellState

  /// Grid enabled state (`Grid.enabled: bool`).
  var gridEnabled: bool

  /// Whether a `grid-paste` listener is mounted (`Grid.paste.is_some()`).
  var pasteEnabled: bool

  /// Active cell and selection range (`Grid.active` + `Grid.selection`).
  var selection: Selection

  /// In-place cell editor (`Grid.editing: Option<Editing>`).
  var editor: EditorState

  /// Monotonic state revision for paste intent staleness (`Grid.revision: u64`).
  var revision: int

  /// Pending paste intent queued in `App.grid_intents` awaiting `deliver_grid`.
  var pendingPaste: PendingPaste

  /// Outcome of the most recent paste attempt.
  var lastPasteOutcome: PasteOutcome

  // --- UI Automation Table & Snapshot (`Grid.table`, `Projection.state`) ---

  /// Whether the UIA snapshot has been published for the current grid state.
  var uiaSynced: bool

  /// Published UIA row order (`Table.rows`).
  var uiaRowOrder: List[int]

  /// Published UIA cell map (`Table.cells`, incrementally patched on sync).
  var uiaCells: CellKey -> UiaCell

  /// Published UIA enabled flag (`Snapshot.enabled`).
  var uiaEnabled: bool

  /// Published UIA selection (`Snapshot.active` / `Snapshot.range`).
  var uiaSelection: Selection

  /// Published UIA editor projection (`Snapshot.editor`).
  var uiaEditor: UiaEditor

  // --- Ghost / Specification Observers for Invariants ----------------------

  /// Set true if a row reorder/insert/delete ever breaks open editor tracking.
  var editorIdentityBroken: bool

  /// Set true if a rejected paste ever mutates any cell.
  var pasteMutatedOnReject: bool

  /// Set true if a paste ever resolves while an editor is open or corrupts it.
  var pasteCorruptedEditor: bool

  /// Set true if an accepted paste targets an out-of-bounds or read-only cell.
  var pasteInvalidTarget: bool

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  pure def minInt(a: int, b: int): int = if (a <= b) a else b
  pure def maxInt(a: int, b: int): int = if (a >= b) a else b

  /// Set of mounted row keys in `order`.
  pure def rowSet(order: List[int]): Set[int] =
    order.indices().map(i => order[i])

  /// Visual index of `key` in `order`, or `-1` if unmounted (`ListView::row_index`).
  pure def rowIndexOf(order: List[int], key: int): int =
    order.indices().fold(-1, (acc, i) => if (order[i] == key) i else acc)

  /// All cell keys belonging to `rows`.
  pure def cellKeysForRows(rows: Set[int]): Set[CellKey] =
    rows.map(r => COLS.map(c => { rowKey: r, col: c })).flatten()

  /// All cell keys belonging to one row.
  pure def rowCellKeys(r: int): Set[CellKey] =
    COLS.map(c => { rowKey: r, col: c })

  /// Swap positions `i` and `j` in `order`.
  pure def swapAt(order: List[int], i: int, j: int): List[int] =
    order.replaceAt(i, order[j]).replaceAt(j, order[i])

  /// Insert `key` at position `idx` in `order`.
  pure def insertAt(order: List[int], idx: int, key: int): List[int] =
    order.slice(0, idx).append(key).concat(order.slice(idx, order.length()))

  /// Remove the element at position `idx` from `order`.
  pure def removeAt(order: List[int], idx: int): List[int] =
    order.slice(0, idx).concat(order.slice(idx + 1, order.length()))

  /// Convert a `CellState` to its UIA projection (`Grid::automation_cell`).
  pure def toUiaCell(k: CellKey, c: CellState): UiaCell = {
    rowKey: k.rowKey,
    col: k.col,
    value: c.value,
    feedback: c.feedback,
    readOnly: not(c.editable),
  }

  /// Convert an `EditorState` to its UIA projection (`Editing::automation`).
  pure def toUiaEditor(ed: EditorState): UiaEditor =
    match ed {
      | EditorClosed => UiaNoEditor
      | EditorOpen(e) => UiaEditorOn({ rowKey: e.rowKey, col: e.col })
    }

  /// Normalized bounding rectangle of a live `Range` (`Grid::range`).
  pure def rectOf(order: List[int], anchor: CellKey, active: CellKey): Rect = {
    val ar = rowIndexOf(order, anchor.rowKey)
    val er = rowIndexOf(order, active.rowKey)
    {
      top: minInt(ar, er),
      left: minInt(anchor.col, active.col),
      bottom: maxInt(ar, er),
      right: maxInt(anchor.col, active.col),
    }
  }

  /// Reconcile `selection` after a row list / cell set change (`Grid::sync:433-440`).
  pure def reconcileSelection(
    curSel: Selection,
    nextOrder: List[int],
    liveKeys: Set[CellKey]
  ): Selection =
    if (nextOrder.length() == 0) {
      NoSelection
    } else {
      val firstCell: CellKey = { rowKey: nextOrder[0], col: 0 }
      match curSel {
        | NoSelection => Range({ anchor: firstCell, active: firstCell })
        | Range(sel) =>
          val nextActive =
            if (sel.active.in(liveKeys)) sel.active else firstCell
          if (sel.anchor.in(liveKeys) and sel.active.in(liveKeys)) {
            Range({ anchor: sel.anchor, active: sel.active })
          } else {
            Range({ anchor: nextActive, active: nextActive })
          }
      }
    }

  /// Reconcile an open editor against updated grid state (`Grid::sync:470-474`).
  /// Keeps the editor open (updating `editorRow` to the row's new index) iff
  /// the grid is enabled, the cell is still mounted and editable, and its
  /// committed value still matches `baseline`.
  pure def reconcileEditor(
    curEd: EditorState,
    nextEnabled: bool,
    nextOrder: List[int],
    nextCells: CellKey -> CellState
  ): EditorState =
    match curEd {
      | EditorClosed => EditorClosed
      | EditorOpen(ed) =>
        val key: CellKey = { rowKey: ed.rowKey, col: ed.col }
        val newRow = rowIndexOf(nextOrder, ed.rowKey)
        if (nextEnabled and newRow >= 0 and key.in(nextCells.keys())) {
          val cell = nextCells.get(key)
          if (cell.editable and cell.value == ed.baseline) {
            EditorOpen({
              rowKey: ed.rowKey,
              col: ed.col,
              editorRow: newRow,
              draft: ed.draft,
              baseline: ed.baseline,
            })
          } else {
            EditorClosed
          }
        } else {
          EditorClosed
        }
    }

  /// Check whether a row-order change (reorder, mount, or removal of `removedKey`,
  /// using `-1` when no row was removed) broke an open editor's row-identity tracking.
  pure def editorTrackingBroken(
    before: EditorState,
    after: EditorState,
    nextOrder: List[int],
    removedKey: int
  ): bool =
    match before {
      | EditorClosed => false
      | EditorOpen(b) =>
        match after {
          | EditorClosed => b.rowKey != removedKey
          | EditorOpen(a) => or {
              b.rowKey == removedKey,
              b.rowKey != a.rowKey,
              b.col != a.col,
              b.draft != a.draft,
              b.baseline != a.baseline,
              a.editorRow != rowIndexOf(nextOrder, b.rowKey),
            }
        }
    }

  /// Mirrors `Grid::accepts_paste` (`host/src/controls/grid.rs:493-495`).
  val acceptsPaste: bool = and {
    gridEnabled,
    pasteEnabled,
    selection != NoSelection,
    editor == EditorClosed,
  }

  /// Set of cell keys covered by rectangle `[top..top+h-1] x [left..left+w-1]`.
  pure def pasteTargetKeys(
    order: List[int],
    top: int,
    left: int,
    height: int,
    width: int
  ): Set[CellKey] = {
    val rowIdxs = order.indices().filter(r => r >= top and r < top + height)
    val colIdxs = COLS.filter(c => c >= left and c < left + width)
    rowIdxs.map(r => colIdxs.map(c => { rowKey: order[r], col: c })).flatten()
  }

  /// Build initial cell map for a list of row keys: column 0 is read-only,
  /// columns 1 and 2 are editable, all with value `"a"` and `Clear` feedback.
  pure def makeInitialCells(order: List[int]): CellKey -> CellState =
    cellKeysForRows(rowSet(order)).mapBy(k => {
      value: "a",
      editable: k.col != 0,
      feedback: Clear,
    })

  /// Build initial UIA cell map from committed cells (`Grid::automation_table`).
  pure def makeUiaCells(cs: CellKey -> CellState): CellKey -> UiaCell =
    cs.keys().mapBy(k => toUiaCell(k, cs.get(k)))

  /// Patch one cell in `uiaCells` (`Grid::patch_table`).
  pure def patchUiaOne(
    cur: CellKey -> UiaCell,
    k: CellKey,
    c: CellState
  ): CellKey -> UiaCell =
    cur.put(k, toUiaCell(k, c))

  /// Remove a set of cell keys from a map.
  pure def removeCellKeys(
    cs: CellKey -> CellState,
    dropKeys: Set[CellKey]
  ): CellKey -> CellState =
    cs.keys().exclude(dropKeys).mapBy(k => cs.get(k))

  /// Remove a set of cell keys from `uiaCells`.
  pure def removeUiaKeys(
    cs: CellKey -> UiaCell,
    dropKeys: Set[CellKey]
  ): CellKey -> UiaCell =
    cs.keys().exclude(dropKeys).mapBy(k => cs.get(k))

  /// Patch multiple cells in `cells` with a new committed value & `Clear` feedback.
  pure def applyPasteToCells(
    cs: CellKey -> CellState,
    targets: Set[CellKey],
    newVal: str
  ): CellKey -> CellState =
    cs.keys().mapBy(k =>
      if (k.in(targets)) {
        { value: newVal, editable: cs.get(k).editable, feedback: Clear }
      } else {
        cs.get(k)
      }
    )

  /// Patch multiple cells in `uiaCells` from updated `cells`.
  pure def patchUiaMany(
    cur: CellKey -> UiaCell,
    nextCells: CellKey -> CellState,
    targets: Set[CellKey]
  ): CellKey -> UiaCell =
    cur.keys().mapBy(k =>
      if (k.in(targets)) toUiaCell(k, nextCells.get(k)) else cur.get(k)
    )

  /// Compute next `(row, col)` for an arrow key press (`Grid::navigate`).
  pure def stepCoords(row: int, col: int, numRows: int, dir: NavDir): (int, int) =
    match dir {
      | DirLeft => (row, maxInt(0, col - 1))
      | DirRight => (row, minInt(NUM_COLS - 1, col + 1))
      | DirUp => (maxInt(0, row - 1), col)
      | DirDown => (minInt(numRows - 1, row + 1), col)
    }

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Initial mounted grid: 2 rows (`[1, 2]`), 3 columns (col 0 read-only,
  /// cols 1..2 editable), enabled with paste handler, active cell `(1, 0)`,
  /// editor closed, UIA snapshot synchronized.
  action init: bool = {
    val initOrder = List(1, 2)
    val initCells = makeInitialCells(initOrder)
    val firstCell: CellKey = { rowKey: 1, col: 0 }
    val initSel = Range({ anchor: firstCell, active: firstCell })
    all {
      rowOrder' = initOrder,
      cells' = initCells,
      gridEnabled' = true,
      pasteEnabled' = true,
      selection' = initSel,
      editor' = EditorClosed,
      revision' = 0,
      pendingPaste' = NoPendingPaste,
      lastPasteOutcome' = PasteNone,
      uiaSynced' = true,
      uiaRowOrder' = initOrder,
      uiaCells' = makeUiaCells(initCells),
      uiaEnabled' = true,
      uiaSelection' = initSel,
      uiaEditor' = UiaNoEditor,
      editorIdentityBroken' = false,
      pasteMutatedOnReject' = false,
      pasteCorruptedEditor' = false,
      pasteInvalidTarget' = false,
    }
  }

  /// Helper holding every state variable unchanged (for disabled `match` arms
  /// so Quint's effect checker unifies update effects across branches).
  action noChange: bool = all {
    rowOrder' = rowOrder,
    cells' = cells,
    gridEnabled' = gridEnabled,
    pasteEnabled' = pasteEnabled,
    selection' = selection,
    editor' = editor,
    revision' = revision,
    pendingPaste' = pendingPaste,
    lastPasteOutcome' = lastPasteOutcome,
    uiaSynced' = uiaSynced,
    uiaRowOrder' = uiaRowOrder,
    uiaCells' = uiaCells,
    uiaEnabled' = uiaEnabled,
    uiaSelection' = uiaSelection,
    uiaEditor' = uiaEditor,
    editorIdentityBroken' = editorIdentityBroken,
    pasteMutatedOnReject' = pasteMutatedOnReject,
    pasteCorruptedEditor' = pasteCorruptedEditor,
    pasteInvalidTarget' = pasteInvalidTarget,
  }

  // --- 4a. Navigation & Selection (`Grid::navigate`, `Grid::click`, `activate`)

  /// Arrow or Shift+Arrow navigation (`grid_keyboard` -> `Grid::navigate` ->
  /// `refresh_grid` -> `publish_automation`). Only active when editor is closed.
  action navigate(dir: NavDir, extend: bool): bool = all {
    gridEnabled,
    editor == EditorClosed,
    rowOrder.length() > 0,
    match selection {
      | NoSelection => all { false, noChange }
      | Range(sel) =>
        val curRow = rowIndexOf(rowOrder, sel.active.rowKey)
        val nextPos = stepCoords(curRow, sel.active.col, rowOrder.length(), dir)
        val nextCell: CellKey = { rowKey: rowOrder[nextPos._1], col: nextPos._2 }
        val nextAnchor = if (extend) sel.anchor else nextCell
        val nextSel = Range({ anchor: nextAnchor, active: nextCell })
        all {
          selection' = nextSel,
          revision' = revision + 1,
          uiaSynced' = true,
          uiaSelection' = nextSel,
          rowOrder' = rowOrder,
          cells' = cells,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          editor' = editor,
          pendingPaste' = pendingPaste,
          lastPasteOutcome' = lastPasteOutcome,
          uiaRowOrder' = uiaRowOrder,
          uiaCells' = uiaCells,
          uiaEnabled' = uiaEnabled,
          uiaEditor' = uiaEditor,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    },
  }

  /// Click or activate a specific visual cell `(rowIdx, col)` (`Grid::click` /
  /// `Grid::activate`). If an editor was open, clicking the grid departs focus
  /// and cancels the editor (`EN_KILLFOCUS` -> `drain_grid` -> `cancel`).
  action clickCell(rowIdx: int, col: int): bool = all {
    gridEnabled,
    rowIdx >= 0,
    rowIdx < rowOrder.length(),
    col.in(COLS),
    val target: CellKey = { rowKey: rowOrder[rowIdx], col: col }
    val nextSel = Range({ anchor: target, active: target })
    all {
      selection' = nextSel,
      editor' = EditorClosed,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaSelection' = nextSel,
      uiaEditor' = UiaNoEditor,
      rowOrder' = rowOrder,
      cells' = cells,
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaRowOrder' = uiaRowOrder,
      uiaCells' = uiaCells,
      uiaEnabled' = uiaEnabled,
      editorIdentityBroken' = editorIdentityBroken,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  // --- 4b. In-Place Cell Editor Lifecycle (`begin`, `fill`, `commit`, `cancel`)

  /// Open the in-place EDIT HWND on the active cell via Enter, F2, or double-click
  /// (`Grid::begin`). Requires enabled grid, closed editor, and an editable cell.
  action openEditor: bool = all {
    gridEnabled,
    editor == EditorClosed,
    match selection {
      | NoSelection => all { false, noChange }
      | Range(sel) =>
        val key = sel.active
        val cell = cells.get(key)
        val rowIdx = rowIndexOf(rowOrder, key.rowKey)
        val nextEd = EditorOpen({
          rowKey: key.rowKey,
          col: key.col,
          editorRow: rowIdx,
          draft: cell.value,
          baseline: cell.value,
        })
        all {
          cell.editable,
          editor' = nextEd,
          uiaSynced' = true,
          uiaEditor' = toUiaEditor(nextEd),
          rowOrder' = rowOrder,
          cells' = cells,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          selection' = selection,
          revision' = revision,
          pendingPaste' = pendingPaste,
          lastPasteOutcome' = lastPasteOutcome,
          uiaRowOrder' = uiaRowOrder,
          uiaCells' = uiaCells,
          uiaEnabled' = uiaEnabled,
          uiaSelection' = uiaSelection,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    },
  }

  /// Type or edit draft text inside the open EDIT HWND (`Grid::fill` / WM_CHAR).
  /// Committed grid cell values and the UIA table remain unchanged until commit.
  action typeDraft(text: str): bool = all {
    text.in(DRAFT_VALUES),
    match editor {
      | EditorClosed => all { false, noChange }
      | EditorOpen(ed) =>
        all {
          editor' = EditorOpen({
            rowKey: ed.rowKey,
            col: ed.col,
            editorRow: ed.editorRow,
            draft: text,
            baseline: ed.baseline,
          }),
          rowOrder' = rowOrder,
          cells' = cells,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          selection' = selection,
          revision' = revision,
          pendingPaste' = pendingPaste,
          lastPasteOutcome' = lastPasteOutcome,
          uiaSynced' = uiaSynced,
          uiaRowOrder' = uiaRowOrder,
          uiaCells' = uiaCells,
          uiaEnabled' = uiaEnabled,
          uiaSelection' = uiaSelection,
          uiaEditor' = uiaEditor,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    },
  }

  /// Commit the open editor with a valid draft (`VK_RETURN` -> `Grid::commit`
  /// -> `Grid::resolve` -> Roc accepts -> `Grid::sync` -> `publish_automation`).
  /// Closes editor, updates committed cell value, clears feedback, patches UIA.
  action commitEditorAccept: bool =
    match editor {
      | EditorClosed => all { false, noChange }
      | EditorOpen(ed) =>
        val key: CellKey = { rowKey: ed.rowKey, col: ed.col }
        val cell = cells.get(key)
        val nextCell: CellState = {
          value: ed.draft,
          editable: cell.editable,
          feedback: Clear,
        }
        val nextCells = cells.put(key, nextCell)
        all {
          gridEnabled,
          cell.editable,
          cell.value == ed.baseline,
          ed.draft.in(VALID_VALUES),
          editor' = EditorClosed,
          cells' = nextCells,
          revision' = revision + 1,
          uiaSynced' = true,
          uiaCells' = patchUiaOne(uiaCells, key, nextCell),
          uiaEditor' = UiaNoEditor,
          rowOrder' = rowOrder,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          selection' = selection,
          pendingPaste' = pendingPaste,
          lastPasteOutcome' = lastPasteOutcome,
          uiaRowOrder' = uiaRowOrder,
          uiaEnabled' = uiaEnabled,
          uiaSelection' = uiaSelection,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    }

  /// Commit the open editor with an invalid draft (`VK_RETURN` -> `Grid::commit`
  /// -> Roc rejects validation with `Feedback::Invalid` -> `Grid::sync` ->
  /// `publish_automation`). Closes editor, preserves committed value, records
  /// `Invalid` feedback, and patches UIA.
  action commitEditorReject: bool =
    match editor {
      | EditorClosed => all { false, noChange }
      | EditorOpen(ed) =>
        val key: CellKey = { rowKey: ed.rowKey, col: ed.col }
        val cell = cells.get(key)
        val nextCell: CellState = {
          value: cell.value,
          editable: cell.editable,
          feedback: Invalid,
        }
        val nextCells = cells.put(key, nextCell)
        all {
          gridEnabled,
          cell.editable,
          cell.value == ed.baseline,
          not(ed.draft.in(VALID_VALUES)),
          editor' = EditorClosed,
          cells' = nextCells,
          revision' = revision + 1,
          uiaSynced' = true,
          uiaCells' = patchUiaOne(uiaCells, key, nextCell),
          uiaEditor' = UiaNoEditor,
          rowOrder' = rowOrder,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          selection' = selection,
          pendingPaste' = pendingPaste,
          lastPasteOutcome' = lastPasteOutcome,
          uiaRowOrder' = uiaRowOrder,
          uiaEnabled' = uiaEnabled,
          uiaSelection' = uiaSelection,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    }

  /// Cancel the open editor via Escape, Tab, or focus departure (`Grid::cancel`).
  /// Discards draft, preserves committed cells & feedback, retires UIA editor.
  action cancelEditor: bool = all {
    editor != EditorClosed,
    editor' = EditorClosed,
    uiaSynced' = true,
    uiaEditor' = UiaNoEditor,
    rowOrder' = rowOrder,
    cells' = cells,
    gridEnabled' = gridEnabled,
    pasteEnabled' = pasteEnabled,
    selection' = selection,
    revision' = revision,
    pendingPaste' = pendingPaste,
    lastPasteOutcome' = lastPasteOutcome,
    uiaRowOrder' = uiaRowOrder,
    uiaCells' = uiaCells,
    uiaEnabled' = uiaEnabled,
    uiaSelection' = uiaSelection,
    editorIdentityBroken' = editorIdentityBroken,
    pasteMutatedOnReject' = pasteMutatedOnReject,
    pasteCorruptedEditor' = pasteCorruptedEditor,
    pasteInvalidTarget' = pasteInvalidTarget,
  }

  // --- 4c. Tree Sync Mutations (`Grid::sync` + `patch_table` + `arrange`) --

  /// Roc reorders mounted rows (e.g., sort toggle swaps rows `i` and `j`).
  /// Active/selection cell keys follow their row identities; an open editor
  /// follows its `rowKey` to its new visual row index without losing its draft.
  action syncSwapRows(i: int, j: int): bool = all {
    i >= 0,
    j > i,
    j < rowOrder.length(),
    val nextOrder = swapAt(rowOrder, i, j)
    val nextEd = reconcileEditor(editor, gridEnabled, nextOrder, cells)
    val broken = editorTrackingBroken(editor, nextEd, nextOrder, -1)
    all {
      rowOrder' = nextOrder,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaRowOrder' = nextOrder,
      uiaEditor' = toUiaEditor(nextEd),
      editorIdentityBroken' = (editorIdentityBroken or broken),
      cells' = cells,
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      selection' = selection,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaCells' = uiaCells,
      uiaEnabled' = uiaEnabled,
      uiaSelection' = uiaSelection,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc mounts a new row `newKey` at position `insertIdx` (`0..rowOrder.length()`).
  /// Shifts any open editor's `editorRow` if inserted above it; sets default
  /// selection when transitioning from empty to non-empty.
  action syncMountRow(newKey: int, insertIdx: int): bool = all {
    newKey.in(ROW_KEYS),
    not(newKey.in(rowSet(rowOrder))),
    rowOrder.length() < MAX_ROWS,
    insertIdx >= 0,
    insertIdx <= rowOrder.length(),
    val nextOrder = insertAt(rowOrder, insertIdx, newKey)
    val newCells = rowCellKeys(newKey).mapBy(k => {
      value: "a",
      editable: k.col != 0,
      feedback: Clear,
    })
    val nextCells = cells.keys().union(newCells.keys()).mapBy(k =>
      if (k.in(newCells.keys())) newCells.get(k) else cells.get(k)
    )
    val nextUiaCells = uiaCells.keys().union(newCells.keys()).mapBy(k =>
      if (k.in(newCells.keys())) toUiaCell(k, newCells.get(k)) else uiaCells.get(k)
    )
    val nextSel = reconcileSelection(selection, nextOrder, nextCells.keys())
    val nextEd = reconcileEditor(editor, gridEnabled, nextOrder, nextCells)
    val broken = editorTrackingBroken(editor, nextEd, nextOrder, -1)
    all {
      rowOrder' = nextOrder,
      cells' = nextCells,
      selection' = nextSel,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaRowOrder' = nextOrder,
      uiaCells' = nextUiaCells,
      uiaSelection' = nextSel,
      uiaEditor' = toUiaEditor(nextEd),
      editorIdentityBroken' = (editorIdentityBroken or broken),
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaEnabled' = uiaEnabled,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc unmounts row `targetKey`. Closes an open editor if its row was removed
  /// (otherwise shifts `editorRow` to the row's updated index); reconciles
  /// selection (clearing it to `NoSelection` if no rows remain).
  action syncRemoveRow(targetKey: int): bool = all {
    targetKey.in(rowSet(rowOrder)),
    val idx = rowIndexOf(rowOrder, targetKey)
    val nextOrder = removeAt(rowOrder, idx)
    val dropKeys = rowCellKeys(targetKey)
    val nextCells = removeCellKeys(cells, dropKeys)
    val nextSel = reconcileSelection(selection, nextOrder, nextCells.keys())
    val nextEd = reconcileEditor(editor, gridEnabled, nextOrder, nextCells)
    val broken = editorTrackingBroken(editor, nextEd, nextOrder, targetKey)
    all {
      rowOrder' = nextOrder,
      cells' = nextCells,
      selection' = nextSel,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaRowOrder' = nextOrder,
      uiaCells' = removeUiaKeys(uiaCells, dropKeys),
      uiaSelection' = nextSel,
      uiaEditor' = toUiaEditor(nextEd),
      editorIdentityBroken' = (editorIdentityBroken or broken),
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaEnabled' = uiaEnabled,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc externally mutates a mounted cell's committed value (`Grid::sync`).
  /// Closes the open editor iff it targets this cell (`value != baseline`).
  action syncCellValueChanged(target: CellKey, newVal: str): bool = all {
    target.in(cells.keys()),
    newVal.in(VALID_VALUES),
    cells.get(target).value != newVal,
    val oldCell = cells.get(target)
    val nextCell: CellState = {
      value: newVal,
      editable: oldCell.editable,
      feedback: oldCell.feedback,
    }
    val nextCells = cells.put(target, nextCell)
    val nextEd = reconcileEditor(editor, gridEnabled, rowOrder, nextCells)
    all {
      cells' = nextCells,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaCells' = patchUiaOne(uiaCells, target, nextCell),
      uiaEditor' = toUiaEditor(nextEd),
      rowOrder' = rowOrder,
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      selection' = selection,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaRowOrder' = uiaRowOrder,
      uiaEnabled' = uiaEnabled,
      uiaSelection' = uiaSelection,
      editorIdentityBroken' = editorIdentityBroken,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc flips a mounted cell's editability (`ReadOnly` <-> `TextEditor`).
  /// Closes the open editor iff it targets this cell and editability turns off.
  action syncCellEditabilityChanged(target: CellKey, nextEditable: bool): bool = all {
    target.in(cells.keys()),
    cells.get(target).editable != nextEditable,
    val oldCell = cells.get(target)
    val nextCell: CellState = {
      value: oldCell.value,
      editable: nextEditable,
      feedback: oldCell.feedback,
    }
    val nextCells = cells.put(target, nextCell)
    val nextEd = reconcileEditor(editor, gridEnabled, rowOrder, nextCells)
    all {
      cells' = nextCells,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaCells' = patchUiaOne(uiaCells, target, nextCell),
      uiaEditor' = toUiaEditor(nextEd),
      rowOrder' = rowOrder,
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      selection' = selection,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaRowOrder' = uiaRowOrder,
      uiaEnabled' = uiaEnabled,
      uiaSelection' = uiaSelection,
      editorIdentityBroken' = editorIdentityBroken,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc updates a mounted cell's validation feedback (`Clear` <-> `Invalid`).
  action syncCellFeedbackChanged(target: CellKey, nextFeedback: Feedback): bool = all {
    target.in(cells.keys()),
    cells.get(target).feedback != nextFeedback,
    val oldCell = cells.get(target)
    val nextCell: CellState = {
      value: oldCell.value,
      editable: oldCell.editable,
      feedback: nextFeedback,
    }
    val nextCells = cells.put(target, nextCell)
    all {
      cells' = nextCells,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaCells' = patchUiaOne(uiaCells, target, nextCell),
      rowOrder' = rowOrder,
      gridEnabled' = gridEnabled,
      pasteEnabled' = pasteEnabled,
      selection' = selection,
      editor' = editor,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaRowOrder' = uiaRowOrder,
      uiaEnabled' = uiaEnabled,
      uiaSelection' = uiaSelection,
      uiaEditor' = uiaEditor,
      editorIdentityBroken' = editorIdentityBroken,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc toggles `grid.enabled` (`Grid::sync:450,469-474`).
  /// Disabling the grid immediately closes any open editor and updates UIA.
  action syncSetEnabled(nextEnabled: bool): bool = all {
    gridEnabled != nextEnabled,
    val nextEd = reconcileEditor(editor, nextEnabled, rowOrder, cells)
    all {
      gridEnabled' = nextEnabled,
      editor' = nextEd,
      revision' = revision + 1,
      uiaSynced' = true,
      uiaEnabled' = nextEnabled,
      uiaEditor' = toUiaEditor(nextEd),
      rowOrder' = rowOrder,
      cells' = cells,
      pasteEnabled' = pasteEnabled,
      selection' = selection,
      pendingPaste' = pendingPaste,
      lastPasteOutcome' = lastPasteOutcome,
      uiaRowOrder' = uiaRowOrder,
      uiaCells' = uiaCells,
      uiaSelection' = uiaSelection,
      editorIdentityBroken' = editorIdentityBroken,
      pasteMutatedOnReject' = pasteMutatedOnReject,
      pasteCorruptedEditor' = pasteCorruptedEditor,
      pasteInvalidTarget' = pasteInvalidTarget,
    },
  }

  /// Roc toggles `on_paste` (`Ignore` <-> `Handle`, `Grid::sync:450-453`).
  action syncSetPasteEnabled(nextPasteEnabled: bool): bool = all {
    pasteEnabled != nextPasteEnabled,
    pasteEnabled' = nextPasteEnabled,
    revision' = revision + 1,
    rowOrder' = rowOrder,
    cells' = cells,
    gridEnabled' = gridEnabled,
    selection' = selection,
    editor' = editor,
    pendingPaste' = pendingPaste,
    lastPasteOutcome' = lastPasteOutcome,
    uiaSynced' = uiaSynced,
    uiaRowOrder' = uiaRowOrder,
    uiaCells' = uiaCells,
    uiaEnabled' = uiaEnabled,
    uiaSelection' = uiaSelection,
    uiaEditor' = uiaEditor,
    editorIdentityBroken' = editorIdentityBroken,
    pasteMutatedOnReject' = pasteMutatedOnReject,
    pasteCorruptedEditor' = pasteCorruptedEditor,
    pasteInvalidTarget' = pasteInvalidTarget,
  }

  // --- 4d. Rectangular Clipboard Paste (`Grid::paste`, `Grid::resolve`,
  //         `Ui.grid_paste_from_payload`) -----------------------------------

  /// User presses Ctrl+V (`grid_keyboard` -> `Grid::paste_native` -> `grid_intents`).
  /// Captures the selection bounding rectangle and current `revision`.
  action queuePaste(clipH: int, clipW: int, clipVal: str): bool = all {
    acceptsPaste,
    pendingPaste == NoPendingPaste,
    clipH.in(PASTE_SIZES),
    clipW.in(PASTE_SIZES),
    clipVal.in(VALID_VALUES),
    match selection {
      | NoSelection => all { false, noChange }
      | Range(sel) =>
        val rect = rectOf(rowOrder, sel.anchor, sel.active)
        val req: PasteRequest = {
          top: rect.top,
          left: rect.left,
          selHeight: rect.bottom - rect.top + 1,
          selWidth: rect.right - rect.left + 1,
          clipHeight: clipH,
          clipWidth: clipW,
          clipValue: clipVal,
          revision: revision,
        }
        all {
          pendingPaste' = QueuedPaste(req),
          rowOrder' = rowOrder,
          cells' = cells,
          gridEnabled' = gridEnabled,
          pasteEnabled' = pasteEnabled,
          selection' = selection,
          editor' = editor,
          revision' = revision,
          lastPasteOutcome' = lastPasteOutcome,
          uiaSynced' = uiaSynced,
          uiaRowOrder' = uiaRowOrder,
          uiaCells' = uiaCells,
          uiaEnabled' = uiaEnabled,
          uiaSelection' = uiaSelection,
          uiaEditor' = uiaEditor,
          editorIdentityBroken' = editorIdentityBroken,
          pasteMutatedOnReject' = pasteMutatedOnReject,
          pasteCorruptedEditor' = pasteCorruptedEditor,
          pasteInvalidTarget' = pasteInvalidTarget,
        }
    },
  }

  /// `drain_grid` -> `deliver_grid` -> `Grid::resolve` + `grid_paste_from_payload`.
  /// Atomic accept (all target cells in-bounds & editable, matching selection
  /// shape, live revision, grid accepting paste) or atomic reject (zero cells
  /// mutated and editor untouched).
  action resolvePaste: bool =
    match pendingPaste {
      | NoPendingPaste => all { false, noChange }
      | QueuedPaste(req) =>
        val staleOrBlocked = not(acceptsPaste) or req.revision != revision
        val shapeMismatch =
          (req.selHeight > 1 or req.selWidth > 1) and
          (req.clipHeight != req.selHeight or req.clipWidth != req.selWidth)
        val outOfBounds =
          req.top < 0 or
          req.left < 0 or
          req.top + req.clipHeight > rowOrder.length() or
          req.left + req.clipWidth > NUM_COLS
        val targets =
          if (outOfBounds) Set()
          else pasteTargetKeys(rowOrder, req.top, req.left, req.clipHeight, req.clipWidth)
        val hasReadOnly =
          not(outOfBounds) and targets.exists(k => not(cells.get(k).editable))
        if (staleOrBlocked or shapeMismatch or outOfBounds or hasReadOnly) {
          val reason =
            if (staleOrBlocked) "StaleOrBlocked"
            else if (shapeMismatch) "SelectionMismatch"
            else if (outOfBounds) "OutsideGrid"
            else "ReadOnlyCell"
          all {
            pendingPaste' = NoPendingPaste,
            lastPasteOutcome' = PasteRejected(reason),
            rowOrder' = rowOrder,
            cells' = cells,
            gridEnabled' = gridEnabled,
            pasteEnabled' = pasteEnabled,
            selection' = selection,
            editor' = editor,
            revision' = revision,
            uiaSynced' = uiaSynced,
            uiaRowOrder' = uiaRowOrder,
            uiaCells' = uiaCells,
            uiaEnabled' = uiaEnabled,
            uiaSelection' = uiaSelection,
            uiaEditor' = uiaEditor,
            editorIdentityBroken' = editorIdentityBroken,
            pasteMutatedOnReject' = pasteMutatedOnReject,
            pasteCorruptedEditor' = pasteCorruptedEditor,
            pasteInvalidTarget' = pasteInvalidTarget,
          }
        } else {
          val nextCells = applyPasteToCells(cells, targets, req.clipValue)
          val badTarget = or {
            outOfBounds,
            targets.size() != req.clipHeight * req.clipWidth,
            targets.exists(k => not(k.in(cells.keys())) or not(cells.get(k).editable)),
          }
          val badEditor = editor != EditorClosed
          all {
            pendingPaste' = NoPendingPaste,
            cells' = nextCells,
            revision' = revision + 1,
            lastPasteOutcome' = PasteAccepted({
              top: req.top,
              left: req.left,
              height: req.clipHeight,
              width: req.clipWidth,
            }),
            uiaSynced' = true,
            uiaCells' = patchUiaMany(uiaCells, nextCells, targets),
            pasteInvalidTarget' = (pasteInvalidTarget or badTarget),
            pasteCorruptedEditor' = (pasteCorruptedEditor or badEditor),
            rowOrder' = rowOrder,
            gridEnabled' = gridEnabled,
            pasteEnabled' = pasteEnabled,
            selection' = selection,
            editor' = editor,
            uiaRowOrder' = uiaRowOrder,
            uiaEnabled' = uiaEnabled,
            uiaSelection' = uiaSelection,
            uiaEditor' = uiaEditor,
            editorIdentityBroken' = editorIdentityBroken,
            pasteMutatedOnReject' = pasteMutatedOnReject,
          }
        }
    }

  // --- 4e. Subsystem-Grouped Step Relation ---------------------------------

  action navigationStep: bool = any {
    {
      nondet dir = Set(DirLeft, DirRight, DirUp, DirDown).oneOf()
      nondet ext = Set(false, true).oneOf()
      navigate(dir, ext)
    },
    {
      nondet r = Set(0, 1, 2).oneOf()
      nondet c = COLS.oneOf()
      clickCell(r, c)
    },
  }

  action editorStep: bool = any {
    openEditor,
    { nondet text = DRAFT_VALUES.oneOf(); typeDraft(text) },
    commitEditorAccept,
    commitEditorReject,
    cancelEditor,
  }

  action syncStep: bool = any {
    {
      nondet i = Set(0, 1).oneOf()
      nondet j = Set(1, 2).oneOf()
      syncSwapRows(i, j)
    },
    {
      nondet k = ROW_KEYS.oneOf()
      nondet idx = Set(0, 1, 2).oneOf()
      syncMountRow(k, idx)
    },
    {
      nondet k = ROW_KEYS.oneOf()
      syncRemoveRow(k)
    },
    {
      nondet r = ROW_KEYS.oneOf()
      nondet c = COLS.oneOf()
      nondet v = VALID_VALUES.oneOf()
      syncCellValueChanged({ rowKey: r, col: c }, v)
    },
    {
      nondet r = ROW_KEYS.oneOf()
      nondet c = COLS.oneOf()
      nondet ed = Set(false, true).oneOf()
      syncCellEditabilityChanged({ rowKey: r, col: c }, ed)
    },
    {
      nondet r = ROW_KEYS.oneOf()
      nondet c = COLS.oneOf()
      nondet fb = Set(Clear, Invalid).oneOf()
      syncCellFeedbackChanged({ rowKey: r, col: c }, fb)
    },
    { nondet en = Set(false, true).oneOf(); syncSetEnabled(en) },
    { nondet pe = Set(false, true).oneOf(); syncSetPasteEnabled(pe) },
  }

  action pasteStep: bool = any {
    {
      nondet h = PASTE_SIZES.oneOf()
      nondet w = PASTE_SIZES.oneOf()
      nondet v = VALID_VALUES.oneOf()
      queuePaste(h, w, v)
    },
    resolvePaste,
  }

  /// Nondeterministic step relation grouped evenly across grid subsystems.
  action step: bool = any {
    navigationStep,
    editorStep,
    syncStep,
    pasteStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Structural well-formedness and domain bounds.
  val invTypeOk: bool = and {
    rowOrder.length() >= 0,
    rowOrder.length() <= MAX_ROWS,
    rowSet(rowOrder).subseteq(ROW_KEYS),
    rowSet(rowOrder).size() == rowOrder.length(),
    cells.keys() == cellKeysForRows(rowSet(rowOrder)),
    cells.keys().forall(k => cells.get(k).value.in(VALID_VALUES)),
    revision >= 0,
    match editor {
      | EditorClosed => true
      | EditorOpen(ed) => and {
          ed.rowKey.in(ROW_KEYS),
          ed.col.in(COLS),
          ed.draft.in(DRAFT_VALUES),
          ed.baseline.in(VALID_VALUES),
        }
    },
    match pendingPaste {
      | NoPendingPaste => true
      | QueuedPaste(req) => and {
          req.clipHeight.in(PASTE_SIZES),
          req.clipWidth.in(PASTE_SIZES),
          req.clipValue.in(VALID_VALUES),
          req.revision >= 0,
        }
    },
  }

  /// Selection bounds: when rows > 0, active and anchor cells are mounted and
  /// strictly within row and column bounds; when rows == 0, selection is cleared.
  val invSelectionInBounds: bool =
    if (rowOrder.length() == 0) {
      selection == NoSelection
    } else {
      match selection {
        | NoSelection => false
        | Range(sel) =>
          val ar = rowIndexOf(rowOrder, sel.anchor.rowKey)
          val er = rowIndexOf(rowOrder, sel.active.rowKey)
          and {
            sel.anchor.in(cells.keys()),
            sel.active.in(cells.keys()),
            ar >= 0,
            ar < rowOrder.length(),
            er >= 0,
            er < rowOrder.length(),
            sel.anchor.col.in(COLS),
            sel.active.col.in(COLS),
          }
      }
    }

  /// Editor soundness: whenever an in-place editor is open, the grid is enabled,
  /// the editor's `rowKey` is mounted at `editorRow`, the cell is editable, and
  /// its committed value still matches the editor's baseline.
  val invEditorOnLiveEditableCell: bool =
    match editor {
      | EditorClosed => true
      | EditorOpen(ed) =>
        val key: CellKey = { rowKey: ed.rowKey, col: ed.col }
        and {
          gridEnabled,
          ed.editorRow >= 0,
          ed.editorRow < rowOrder.length(),
          rowOrder[ed.editorRow] == ed.rowKey,
          ed.col.in(COLS),
          key.in(cells.keys()),
          cells.get(key).editable,
          cells.get(key).value == ed.baseline,
        }
    }

  /// Editor row-identity tracking: reordering, inserting, or deleting unrelated
  /// rows updates `editorRow` to the exact new index of `rowKey` without losing
  /// the live draft.
  val invEditorFollowsRowIdentity: bool = and {
    not(editorIdentityBroken),
    match editor {
      | EditorClosed => true
      | EditorOpen(ed) => and {
          ed.rowKey.in(rowSet(rowOrder)),
          ed.editorRow == rowIndexOf(rowOrder, ed.rowKey),
        }
    },
  }

  /// Rectangular paste atomicity and guard discipline: a rejected paste never
  /// mutates any cell or corrupts an open editor; an accepted paste only targets
  /// editable cells within bounds when no editor is open.
  val invPasteAtomic: bool = and {
    not(pasteMutatedOnReject),
    not(pasteCorruptedEditor),
    not(pasteInvalidTarget),
  }

  /// UIA snapshot consistency: after sync/publish, the incrementally patched
  /// UIA table's row order, cell keys, committed values, read-only flags,
  /// feedback, enabled state, selection, and editor match the mounted grid
  /// (mirrors `Grid::check_automation`).
  val invUiaSnapshotMatchesGrid: bool =
    uiaSynced implies and {
      uiaRowOrder == rowOrder,
      uiaCells.keys() == cells.keys(),
      cells.keys().forall(k =>
        val g = cells.get(k)
        val u = uiaCells.get(k)
        and {
          u.rowKey == k.rowKey,
          u.col == k.col,
          u.value == g.value,
          u.feedback == g.feedback,
          u.readOnly == not(g.editable),
        }
      ),
      uiaEnabled == gridEnabled,
      uiaSelection == selection,
      uiaEditor == toUiaEditor(editor),
    }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invSelectionInBounds,
    invEditorOnLiveEditableCell,
    invEditorFollowsRowIdentity,
    invPasteAtomic,
    invUiaSnapshotMatchesGrid,
  }

  // =========================================================================
  // 6. Deterministic Witness `run` Tests (`quint test models/data_grid.qnt`)
  // =========================================================================

  /// Navigate to an editable cell, open the in-place editor, type a valid draft,
  /// and commit: value updates, feedback clears, editor closes, UIA matches.
  run editCommitAcceptTest =
    init
      .then(navigate(DirRight, false))
      .expect(selection == Range({ anchor: { rowKey: 1, col: 1 }, active: { rowKey: 1, col: 1 } }) and allInvariants)
      .then(openEditor)
      .expect(editor == EditorOpen({ rowKey: 1, col: 1, editorRow: 0, draft: "a", baseline: "a" }) and allInvariants)
      .then(typeDraft("b"))
      .expect(cells.get({ rowKey: 1, col: 1 }).value == "a" and allInvariants)
      .then(commitEditorAccept)
      .expect(and {
        editor == EditorClosed,
        cells.get({ rowKey: 1, col: 1 }).value == "b",
        cells.get({ rowKey: 1, col: 1 }).feedback == Clear,
        uiaCells.get({ rowKey: 1, col: 1 }).value == "b",
        allInvariants,
      })

  /// Committing an invalid draft keeps the committed value unchanged and sets
  /// `Invalid` feedback in both grid and UIA; reopening and pressing Escape
  /// discards the draft while preserving committed value and feedback.
  run editValidationRejectAndCancelTest =
    init
      .then(clickCell(0, 1))
      .then(openEditor)
      .then(typeDraft("bad"))
      .then(commitEditorReject)
      .expect(and {
        editor == EditorClosed,
        cells.get({ rowKey: 1, col: 1 }).value == "a",
        cells.get({ rowKey: 1, col: 1 }).feedback == Invalid,
        uiaCells.get({ rowKey: 1, col: 1 }).feedback == Invalid,
        allInvariants,
      })
      .then(openEditor)
      .then(typeDraft("c"))
      .then(cancelEditor)
      .expect(and {
        editor == EditorClosed,
        cells.get({ rowKey: 1, col: 1 }).value == "a",
        cells.get({ rowKey: 1, col: 1 }).feedback == Invalid,
        allInvariants,
      })

  /// Reordering and inserting rows while an editor is open preserves the cell's
  /// stable `rowKey` and live draft while moving `editorRow` to the new index.
  run rowReorderPreservesEditorIdentityTest =
    init
      .then(syncMountRow(3, 2))
      .expect(rowOrder == List(1, 2, 3) and allInvariants)
      .then(clickCell(0, 1))
      .then(openEditor)
      .then(typeDraft("c"))
      .expect(editor == EditorOpen({ rowKey: 1, col: 1, editorRow: 0, draft: "c", baseline: "a" }) and allInvariants)
      .then(syncSwapRows(0, 2))
      .expect(and {
        rowOrder == List(3, 2, 1),
        editor == EditorOpen({ rowKey: 1, col: 1, editorRow: 2, draft: "c", baseline: "a" }),
        uiaRowOrder == List(3, 2, 1),
        allInvariants,
      })
      .then(commitEditorAccept)
      .expect(and {
        editor == EditorClosed,
        cells.get({ rowKey: 1, col: 1 }).value == "c",
        uiaCells.get({ rowKey: 1, col: 1 }).value == "c",
        allInvariants,
      })

  /// Removing the edited row, changing its committed value externally, or
  /// flipping its editability to read-only immediately closes the open editor.
  run syncMutationsCloseOpenEditorTest =
    init
      // 1. Row removal closes editor on that row.
      .then(clickCell(1, 1))
      .then(openEditor)
      .then(typeDraft("b"))
      .then(syncRemoveRow(2))
      .expect(and {
        editor == EditorClosed,
        rowOrder == List(1),
        allInvariants,
      })
      // 2. External committed value change closes editor on that cell.
      .then(clickCell(0, 1))
      .then(openEditor)
      .then(typeDraft("c"))
      .then(syncCellValueChanged({ rowKey: 1, col: 1 }, "b"))
      .expect(and {
        editor == EditorClosed,
        cells.get({ rowKey: 1, col: 1 }).value == "b",
        allInvariants,
      })
      // 3. Flipping cell editability to read-only closes editor on that cell.
      .then(openEditor)
      .then(syncCellEditabilityChanged({ rowKey: 1, col: 1 }, false))
      .expect(and {
        editor == EditorClosed,
        not(cells.get({ rowKey: 1, col: 1 }).editable),
        uiaCells.get({ rowKey: 1, col: 1 }).readOnly,
        allInvariants,
      })

  /// Rectangular Ctrl+V paste: valid 2x2 paste on editable cells commits
  /// atomically, while read-only cells, selection-shape mismatch, and
  /// out-of-bounds rectangles reject atomically with zero cell mutations.
  run rectangularPasteValidAndRejectTest =
    init
      // Single-cell selection at (0, 1) -> 2x2 paste into editable cols 1..2 succeeds.
      .then(clickCell(0, 1))
      .then(queuePaste(2, 2, "b"))
      .then(resolvePaste)
      .expect(and {
        lastPasteOutcome == PasteAccepted({ top: 0, left: 1, height: 2, width: 2 }),
        cells.get({ rowKey: 1, col: 1 }).value == "b",
        cells.get({ rowKey: 1, col: 2 }).value == "b",
        cells.get({ rowKey: 2, col: 1 }).value == "b",
        cells.get({ rowKey: 2, col: 2 }).value == "b",
        cells.get({ rowKey: 1, col: 0 }).value == "a",
        allInvariants,
      })
      // Multi-cell 2x2 selection + 1x2 clipboard -> SelectionMismatch, no mutation.
      .then(navigate(DirDown, true))
      .then(navigate(DirRight, true))
      .then(queuePaste(1, 2, "c"))
      .then(resolvePaste)
      .expect(and {
        lastPasteOutcome == PasteRejected("SelectionMismatch"),
        cells.get({ rowKey: 1, col: 1 }).value == "b",
        allInvariants,
      })
      // Single-cell selection on read-only col 0 -> ReadOnlyCell, no mutation.
      .then(clickCell(0, 0))
      .then(queuePaste(1, 2, "c"))
      .then(resolvePaste)
      .expect(and {
        lastPasteOutcome == PasteRejected("ReadOnlyCell"),
        cells.get({ rowKey: 1, col: 0 }).value == "a",
        cells.get({ rowKey: 1, col: 1 }).value == "b",
        allInvariants,
      })
      // Single-cell selection at (1, 2) + 2x2 clipboard -> OutsideGrid, no mutation.
      .then(clickCell(1, 2))
      .then(queuePaste(2, 2, "c"))
      .then(resolvePaste)
      .expect(and {
        lastPasteOutcome == PasteRejected("OutsideGrid"),
        cells.get({ rowKey: 2, col: 2 }).value == "b",
        allInvariants,
      })

  /// Opening an in-place editor while a paste intent is queued blocks the
  /// queued paste during resolution so it cannot mutate cells or corrupt editing.
  run queuedPasteBlockedByOpenEditorTest =
    init
      .then(clickCell(0, 1))
      .then(queuePaste(1, 2, "c"))
      .then(openEditor)
      .then(typeDraft("b"))
      .then(resolvePaste)
      .expect(and {
        lastPasteOutcome == PasteRejected("StaleOrBlocked"),
        editor == EditorOpen({ rowKey: 1, col: 1, editorRow: 0, draft: "b", baseline: "a" }),
        cells.get({ rowKey: 1, col: 1 }).value == "a",
        cells.get({ rowKey: 1, col: 2 }).value == "a",
        allInvariants,
      })

  /// Disabling the grid immediately closes any open editor and updates UIA;
  /// removing all rows clears selection cleanly in both grid and UIA.
  run disableGridAndClearRowsTest =
    init
      .then(clickCell(0, 1))
      .then(navigate(DirDown, true))
      .then(openEditor)
      .then(typeDraft("c"))
      .then(syncSetEnabled(false))
      .expect(and {
        not(gridEnabled),
        not(uiaEnabled),
        editor == EditorClosed,
        uiaEditor == UiaNoEditor,
        allInvariants,
      })
      .then(syncRemoveRow(1))
      .then(syncRemoveRow(2))
      .expect(and {
        rowOrder == List(),
        selection == NoSelection,
        uiaRowOrder == List(),
        uiaSelection == NoSelection,
        uiaCells.keys() == Set(),
        allInvariants,
      })
}
