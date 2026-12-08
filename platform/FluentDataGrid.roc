import Engine exposing [Attr, Elem, HandlerOf, Signal]
import FluentControls
import FluentTokens
import Primitive
import SystemFacts

## Pure-Roc Fluent 2 DataGrid (`docs/design/fluent/data-grid.md`): a pure
## cell-selection and in-place editor state machine mirroring the invariants of
## `models/data_grid.qnt`, a rectangular TSV clipboard codec, Fluent 2 `dg-*`
## token serialization, and the `prim-box` composition with a pure-Roc column
## header bar. Decoupled from `Ui` to avoid circular imports.
FluentDataGrid := [].{

	## Stable cell identity: the mounted row's key and the zero-based column index.
	## A coordinate follows its row across reorders, inserts and removals.
	GridCoord : { row_key : Str, col : U64 }

	## The active cell and the Shift+Arrow rectangular selection anchor.
	GridSelection : [NoCell, Range({ anchor : GridCoord, active : GridCoord })]

	## In-place cell editor lifecycle. `original` is the committed value captured
	## when editing began; the editor stays open only while the cell still holds it.
	EditorState : [Closed, Open({ coord : GridCoord, draft : Str, original : Str })]

	## The selection and editor that the grid's state machine advances.
	GridState : { selection : GridSelection, editor : EditorState }

	## One mounted cell's committed text and whether it accepts typed edits.
	GridCell : { value : Str, editable : Bool }

	## One mounted row in visual order, with one cell per declared column.
	GridRow : { key : Str, cells : List(GridCell) }

	## The mounted grid the state machine reads: rows in visual order, the
	## declared column count, the enabled flag and the PageUp/PageDown stride.
	GridModel : { rows : List(GridRow), columns : U64, enabled : Bool, page_rows : U64 }

	## A committed edit intent: the target cell and the editor's entire draft.
	GridEdit : { coord : GridCoord, draft : Str }

	## One cell write planned by a validated rectangular paste.
	CellWrite : { coord : GridCoord, value : Str }

	## An atomic rectangular paste: zero-based visual origin, size and every write.
	PastePlan : { top : U64, left : U64, height : U64, width : U64, writes : List(CellWrite) }

	## A paste intent delivered by the host: the selection it targets and the raw clipboard text.
	GridPasteRequest : { selection : GridSelection, text : Str }

	## The result of one keyboard step: the next state and an edit to deliver, if any.
	GridStep : { state : GridState, commit : [NoCommit, Commit(GridEdit)] }

	## Keyboard motions. `NextCell`/`PrevCell` are Tab/Shift+Tab (wrapping across
	## rows); `RowStart`/`RowEnd` are Home/End; `GridStart`/`GridEnd` are
	## Ctrl+Home/Ctrl+End.
	GridMove : [Up, Down, Left, Right, NextCell, PrevCell, RowStart, RowEnd, GridStart, GridEnd, PageUp, PageDown]

	## A motion and whether Shift extends the selection from its anchor.
	GridNav : { move : GridMove, extend : Bool }

	## What begins an in-place edit: F2 or Enter on the active cell, a
	## double-click on a cell, or a printable character that replaces the text.
	BeginTrigger : [F2, Enter, DoubleClick(GridCoord), TypedText(Str)]

	## Why a navigation step was refused.
	NavError : [GridDisabled, EditorOpen, EmptyGrid]

	## Why a selection change was refused.
	SelectError : [GridDisabled, OutOfBounds]

	## Why an edit could not begin.
	EditError : [GridDisabled, EditorOpen, NoActiveCell, OutOfBounds, ReadOnlyTarget]

	## Why an open editor could not commit.
	CommitError : [NoEditor, GridDisabled, OutOfBounds, ReadOnlyTarget, StaleOriginal]

	## Why a keyboard event produced no step.
	KeyError : [Ignored, NavFailed(NavError), BeginFailed(EditError), CommitFailed(CommitError), CancelFailed([NoEditor])]

	## Why clipboard text is not a rectangular TSV matrix.
	TsvError : [EmptyClipboard, NotRectangular]

	## Why a rectangular paste was rejected. Rejection is atomic: no cell changes.
	PasteError : [
		EmptyClipboard,
		NotRectangular,
		GridDisabled,
		EditorOpen,
		NoActiveCell,
		SelectionMismatch,
		OutOfBounds,
		ReadOnlyTarget,
	]

	## A host event payload field that failed to decode.
	GridEventField : [AnchorRow, AnchorCol, ActiveRow, ActiveCol, Row, Col]

	## Decoding error for `edit`, `paste` and `select` event payloads.
	GridEventError : [WrongFieldCount(U64), EmptyRowKey(GridEventField), InvalidColumn(GridEventField, Str)]

	## How a column chooses its width (`list-width` words, as `Ui.ColumnWidth`).
	ColumnWidth : [Auto, Fixed(U32), Fill, Weighted(U32)]

	## The column whose header shows a sort arrow, and its direction.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## A declared grid column. Keys are unique and nonempty; `sortable` headers
	## take the hover fill and deliver `on_sort` when clicked.
	GridColumn := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		sortable : Bool ?? Bool.False,
	}

	## Resolved Fluent 2 DataGrid colors and font for one theme (`data-grid.md` §2, §4).
	DataGridTokens : {
		bg : FluentTokens.Rgba,
		border : FluentTokens.Rgba,
		header_bg : FluentTokens.Rgba,
		header_text : FluentTokens.Rgba,
		header_hover : FluentTokens.Rgba,
		header_hover_text : FluentTokens.Rgba,
		header_pressed : FluentTokens.Rgba,
		gridline : FluentTokens.Rgba,
		row_bg : FluentTokens.Rgba,
		row_alt_bg : FluentTokens.Rgba,
		row_hover : FluentTokens.Rgba,
		cell_selected_bg : FluentTokens.Rgba,
		cell_selected_text : FluentTokens.Rgba,
		cell_focus_border : FluentTokens.Rgba,
		editor_bg : FluentTokens.Rgba,
		editor_border : FluentTokens.Rgba,
		editor_accent : FluentTokens.Rgba,
		invalid_border : FluentTokens.Rgba,
		invalid_bg : FluentTokens.Rgba,
		invalid_text : FluentTokens.Rgba,
		text : FluentTokens.Rgba,
		disabled_text : FluentTokens.Rgba,
		high_contrast : Bool,
		font_family : Str,
	}

	## Props for `FluentDataGrid.data_grid` and `FluentDataGrid.hosted_data_grid`.
	DataGridProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(GridColumn),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		height : FluentControls.ControlHeight ?? AutoRows,
		visible_rows : U32 ?? 8,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		on_edit : [Ignore, Handle(HandlerOf(ctx, Try(GridEdit, GridEventError)))] ?? Ignore,
		on_paste : [Ignore, Handle(HandlerOf(ctx, Try(GridPasteRequest, GridEventError)))] ?? Ignore,
		on_select : [Ignore, Handle(HandlerOf(ctx, Try(GridSelection, GridEventError)))] ?? Ignore,
		on_sort : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Column header bar height in DIPs.
	header_height : F32
	header_height = 36.0

	## Default column width in DIPs (`c_widthDefault`).
	default_column_width : F32
	default_column_width = 120.0

	## Minimum column width in DIPs (`MinWidth`).
	min_column_width : F32
	min_column_width = 20.0

	# --- Pure state machine (`models/data_grid.qnt`) ---

	## The grid state a freshly mounted grid starts in: the first cell active,
	## or no cell when no rows are mounted (`init`).
	initial_state : GridModel -> GridState
	initial_state = |model| reconcile_rows(model, { selection: NoCell, editor: Closed })

	## Zero-based visual index of a mounted row key (`rowIndexOf`).
	row_index : GridModel, Str -> Try(U64, [MissingRow])
	row_index = |model, key| match model.rows.find_first_index(|row| row.key == key) {
		Ok(index) => Ok(index)
		Err(_) => Err(MissingRow)
	}

	## The mounted cell at a coordinate.
	cell_at : GridModel, GridCoord -> Try(GridCell, [MissingCell])
	cell_at = |model, coord| {
		if coord.col >= model.columns {
			return Err(MissingCell)
		}
		row = model.rows.find_first(|candidate| candidate.key == coord.row_key) ? |_| MissingCell
		cell = row.cells.get(coord.col) ? |_| MissingCell
		Ok(cell)
	}

	## Normalized `(top, left, bottom, right)` visual rectangle of a live selection (`rectOf`).
	selection_rect : GridModel, GridSelection -> Try({ top : U64, left : U64, bottom : U64, right : U64 }, [NoActiveCell])
	selection_rect = |model, selection| match selection {
		NoCell => Err(NoActiveCell)
		Range({ anchor, active }) => {
			anchor_row = row_index(model, anchor.row_key) ? |_| NoActiveCell
			active_row = row_index(model, active.row_key) ? |_| NoActiveCell
			if anchor.col >= model.columns or active.col >= model.columns {
				return Err(NoActiveCell)
			}
			Ok({
				top: anchor_row.min(active_row),
				left: anchor.col.min(active.col),
				bottom: anchor_row.max(active_row),
				right: anchor.col.max(active.col),
			})
		}
	}

	## Move the active cell (`navigate`). Arrows clamp at the edges; Tab and
	## Shift+Tab wrap across rows; Home/End reach the row's first/last cell;
	## Ctrl+Home/Ctrl+End the grid's first/last cell; PageUp/PageDown move by
	## `page_rows`. Shift extends from the anchor; Tab always collapses. With no
	## live active cell, any motion lands on the first cell. Refused while the
	## grid is disabled or an editor is open.
	move_active_cell : GridModel, GridState, GridNav -> Try(GridState, NavError)
	move_active_cell = |model, state, nav| {
		if !model.enabled {
			return Err(GridDisabled)
		}
		match state.editor {
			Open(_) => return Err(EditorOpen)
			Closed => {}
		}
		first = first_coord(model)?
		live = live_endpoints(model, state.selection)
		next = match live {
			Err(_) => first
			Ok({ active_row, active, .. }) => step_coord(model, active_row, active.col, nav.move)
		}
		wraps = match nav.move {
			NextCell | PrevCell => Bool.True
			_ => Bool.False
		}
		anchor = match live {
			Ok({ anchor: current_anchor, .. }) if nav.extend and !wraps => current_anchor
			_ => next
		}
		Ok({ ..state, selection: Range({ anchor, active: next }) })
	}

	## Click or activate one cell (`clickCell`): it becomes anchor and active,
	## and any open editor is cancelled because focus leaves it.
	select_cell : GridModel, GridCoord -> Try(GridState, SelectError)
	select_cell = |model, coord| select_range(model, coord, coord)

	## Select a rectangle from `anchor` to `active`; any open editor is cancelled.
	select_range : GridModel, GridCoord, GridCoord -> Try(GridState, SelectError)
	select_range = |model, anchor, active| {
		if !model.enabled {
			return Err(GridDisabled)
		}
		_ = cell_at(model, anchor) ? |_| OutOfBounds
		_ = cell_at(model, active) ? |_| OutOfBounds
		Ok({ selection: Range({ anchor, active }), editor: Closed })
	}

	## Open the in-place editor (`openEditor`). F2, Enter and double-click start
	## from the committed value; a typed character replaces it. Refused while the
	## grid is disabled, an editor is already open, or the cell is read-only.
	begin_edit : GridModel, GridState, BeginTrigger -> Try(GridState, EditError)
	begin_edit = |model, state, trigger| {
		if !model.enabled {
			return Err(GridDisabled)
		}
		match state.editor {
			Open(_) => return Err(EditorOpen)
			Closed => {}
		}
		target = match trigger {
			DoubleClick(coord) => coord
			_ =>
				match state.selection {
					Range({ active, .. }) => active
					NoCell => return Err(NoActiveCell)
				}
		}
		cell = cell_at(model, target) ? |_| OutOfBounds
		if !cell.editable {
			return Err(ReadOnlyTarget)
		}
		draft = match trigger {
			TypedText(text) => text
			_ => cell.value
		}
		selection = match trigger {
			DoubleClick(coord) => Range({ anchor: coord, active: coord })
			_ => state.selection
		}
		Ok({ selection, editor: Open({ coord: target, draft, original: cell.value }) })
	}

	## Replace the open editor's draft (`typeDraft`). Committed values do not change.
	update_draft : GridState, Str -> Try(GridState, [NoEditor])
	update_draft = |state, draft| match state.editor {
		Closed => Err(NoEditor)
		Open(editor) => Ok({ ..state, editor: Open({ ..editor, draft }) })
	}

	## Commit the open editor (Enter): close it and emit the draft as an edit
	## intent. The app validates the draft, then either stores it or reports
	## `Invalid` feedback; either way the committed text arrives through the
	## next `reconcile_rows`. Refused when the grid is disabled, the cell is gone
	## or read-only, or its committed value no longer matches `original`.
	commit_edit : GridModel, GridState -> Try({ state : GridState, edit : GridEdit }, CommitError)
	commit_edit = |model, state| match state.editor {
		Closed => Err(NoEditor)
		Open({ coord, draft, original }) => {
			if !model.enabled {
				return Err(GridDisabled)
			}
			cell = cell_at(model, coord) ? |_| OutOfBounds
			if !cell.editable {
				return Err(ReadOnlyTarget)
			}
			if cell.value != original {
				return Err(StaleOriginal)
			}
			Ok({ state: { ..state, editor: Closed }, edit: { coord, draft } })
		}
	}

	## Cancel the open editor (Escape or focus departure): the draft is discarded
	## and the cell keeps its committed, original value.
	cancel_edit : GridState -> Try(GridState, [NoEditor])
	cancel_edit = |state| match state.editor {
		Closed => Err(NoEditor)
		Open(_) => Ok({ ..state, editor: Closed })
	}

	## Reconcile the state with the next mounted model (`reconcileSelection`,
	## `reconcileEditor`). Selection endpoints follow their row keys; a vanished
	## endpoint collapses the selection onto the live active cell or the first
	## cell; no rows clears it. The editor follows its row key across reorders
	## with its draft intact, and closes when its row or column disappears, the
	## cell turns read-only, its committed value changes, or the grid is disabled.
	reconcile_rows : GridModel, GridState -> GridState
	reconcile_rows = |model, state| {
		selection = match first_coord(model) {
			Err(_) => NoCell
			Ok(first) =>
				match state.selection {
					NoCell => Range({ anchor: first, active: first })
					Range({ anchor, active }) => {
						anchor_live = cell_at(model, anchor).is_ok()
						active_live = cell_at(model, active).is_ok()
						if anchor_live and active_live {
							Range({ anchor, active })
						} else if active_live {
							Range({ anchor: active, active })
						} else {
							Range({ anchor: first, active: first })
						}
					}
				}
		}
		editor = match state.editor {
			Closed => Closed
			Open(open) =>
				match cell_at(model, open.coord) {
					Ok(cell) if model.enabled and cell.editable and cell.value == open.original => Open(open)
					_ => Closed
				}
		}
		{ selection, editor }
	}

	## Map a key-down event to a grid motion. Shift extends arrows, Home/End and
	## PageUp/PageDown; Ctrl+Home/Ctrl+End reach the grid's corners.
	nav_from_key : Primitive.KeyEvent -> Try(GridNav, [Ignored])
	nav_from_key = |event| {
		extend = event.mods.shift
		if event.mods.alt or event.mods.meta {
			return Err(Ignored)
		}
		ctrl = event.mods.ctrl
		move = match event.key {
			"ArrowUp" if !ctrl => Up
			"ArrowDown" if !ctrl => Down
			"ArrowLeft" if !ctrl => Left
			"ArrowRight" if !ctrl => Right
			"Tab" if !ctrl => if (extend) PrevCell else NextCell
			"Home" => if (ctrl) GridStart else RowStart
			"End" => if (ctrl) GridEnd else RowEnd
			"PageUp" if !ctrl => PageUp
			"PageDown" if !ctrl => PageDown
			_ => return Err(Ignored)
		}
		Ok({ move, extend })
	}

	## Advance the grid for one key-down event. With the editor open, Enter
	## commits, Escape cancels, and Tab/Shift+Tab commit then move to the
	## next/previous editable cell; other keys belong to the text editor. With
	## the editor closed, F2 and Enter begin editing, a printable character
	## begins editing with that text, and navigation keys move the active cell.
	handle_key : GridModel, GridState, Primitive.KeyEvent -> Try(GridStep, KeyError)
	handle_key = |model, state, event| match state.editor {
		Open(_) =>
			match event.key {
				"Enter" if no_command_mods(event.mods) => {
					committed = commit_edit(model, state) ? |err| CommitFailed(err)
					Ok({ state: committed.state, commit: Commit(committed.edit) })
				}
				"Escape" => {
					cancelled = cancel_edit(state) ? |err| CancelFailed(err)
					Ok({ state: cancelled, commit: NoCommit })
				}
				"Tab" if no_command_mods(event.mods) => {
					committed = commit_edit(model, state) ? |err| CommitFailed(err)
					move = if (event.mods.shift) PrevCell else NextCell
					Ok({ state: next_editable(model, committed.state, move), commit: Commit(committed.edit) })
				}
				_ => Err(Ignored)
			}
		Closed =>
			match event.key {
				"F2" if no_command_mods(event.mods) => begin_step(model, state, F2)
				"Enter" if no_command_mods(event.mods) => begin_step(model, state, Enter)
				key if no_command_mods(event.mods) and is_printable(key) => begin_step(model, state, TypedText(key))
				_ => {
					nav = nav_from_key(event) ? |_| Ignored
					moved = move_active_cell(model, state, nav) ? |err| NavFailed(err)
					Ok({ state: moved, commit: NoCommit })
				}
			}
	}

	# --- Rectangular TSV clipboard codec ---

	## Parse clipboard text into a rectangular matrix. Accepts `\t` cell and
	## `\n`, `\r\n` or `\r` row separators with an optional trailing separator.
	parse_tsv_matrix : Str -> Try(List(List(Str)), TsvError)
	parse_tsv_matrix = |text| {
		body = text.replace_each("\r\n", "\n").replace_each("\r", "\n").drop_suffix("\n")
		if body.is_empty() {
			return Err(EmptyClipboard)
		}
		rows = body.split_on("\n").map(|line| line.split_on("\t"))
		width = match rows.first() {
			Ok(row) => row.len()
			Err(_) => 0
		}
		if rows.any(|row| row.len() != width) {
			return Err(NotRectangular)
		}
		Ok(rows)
	}

	## Validate clipboard text against the grid and plan an atomic rectangular
	## paste at the selection (`resolvePaste`). A single-cell selection takes the
	## clipboard's size; a larger selection must match it exactly. The plan is
	## refused as a whole if the grid is disabled, an editor is open, the text is
	## not a nonempty rectangle, it overruns the mounted rows or columns, or any
	## target cell is read-only.
	plan_rectangular_paste : GridModel, GridState, Str -> Try(PastePlan, PasteError)
	plan_rectangular_paste = |model, state, text| {
		if !model.enabled {
			return Err(GridDisabled)
		}
		match state.editor {
			Open(_) => return Err(EditorOpen)
			Closed => {}
		}
		rect = selection_rect(model, state.selection) ? |_| NoActiveCell
		matrix = parse_tsv_matrix(text) ? |err| match err {
			EmptyClipboard => EmptyClipboard
			NotRectangular => NotRectangular
		}
		height = matrix.len()
		width = match matrix.first() {
			Ok(row) => row.len()
			Err(_) => 0
		}
		selected_height = rect.bottom - rect.top + 1
		selected_width = rect.right - rect.left + 1
		if (selected_height > 1 or selected_width > 1) and (height != selected_height or width != selected_width) {
			return Err(SelectionMismatch)
		}
		if rect.top + height > model.rows.len() or rect.left + width > model.columns {
			return Err(OutOfBounds)
		}
		var $writes = List.with_capacity(height * width)
		for r in (0.U64).until(height) {
			row = model.rows.get(rect.top + r) ? |_| OutOfBounds
			values = matrix.get(r) ? |_| NotRectangular
			for c in (0.U64).until(width) {
				cell = row.cells.get(rect.left + c) ? |_| OutOfBounds
				if !cell.editable {
					return Err(ReadOnlyTarget)
				}
				value = values.get(c) ? |_| NotRectangular
				$writes = $writes.append({ coord: { row_key: row.key, col: rect.left + c }, value })
			}
		}
		Ok({ top: rect.top, left: rect.left, height, width, writes: $writes })
	}

	## Apply an accepted paste plan to a model, as the app's store would.
	apply_paste : GridModel, PastePlan -> GridModel
	apply_paste = |model, plan| {
		rows = model.rows.map(
			|row| {
				patched = plan.writes.fold(
					row.cells,
					|acc, write|
						if write.coord.row_key == row.key {
							match acc.get(write.coord.col) {
								Ok(cell) => acc.set(write.coord.col, { ..cell, value: write.value }) ?? acc
								Err(_) => acc
							}
						} else {
							acc
						},
				)
				{ ..row, cells: patched }
			},
		)
		{ ..model, rows }
	}

	## Format the selected rectangle as TSV (`\t` between cells, `\r\n` between
	## rows). Tabs and line breaks inside a value become spaces so the text
	## parses back into the same rectangle.
	format_tsv_selection : GridModel, GridSelection -> Try(Str, [NoActiveCell])
	format_tsv_selection = |model, selection| {
		rect = selection_rect(model, selection)?
		lines = model.rows.sublist({ start: rect.top, len: rect.bottom - rect.top + 1 }).map(
			|row| Str.join_with(
				row.cells.sublist({ start: rect.left, len: rect.right - rect.left + 1 }).map(|cell| tsv_safe(cell.value)),
				"\t",
			),
		)
		Ok(Str.join_with(lines, "\r\n"))
	}

	# --- Host event payload codec ---

	## Encode a selection for the `select` event: `""` or
	## `anchor_row NUL anchor_col NUL active_row NUL active_col`.
	encode_selection : GridSelection -> Str
	encode_selection = |selection| match selection {
		NoCell => ""
		Range({ anchor, active }) => Str.join_with([anchor.row_key, anchor.col.to_str(), active.row_key, active.col.to_str()], "\u(0000)")
	}

	## Decode a `select` event payload.
	decode_selection : Str -> Try(GridSelection, GridEventError)
	decode_selection = |payload| match payload.split_on("\u(0000)") {
		[""] => Ok(NoCell)
		[anchor_row, anchor_col, active_row, active_col] => {
			anchor = decode_coord(anchor_row, AnchorRow, anchor_col, AnchorCol)?
			active = decode_coord(active_row, ActiveRow, active_col, ActiveCol)?
			Ok(Range({ anchor, active }))
		}
		fields => Err(WrongFieldCount(fields.len()))
	}

	## Encode an edit for the `edit` event: `row NUL col NUL draft`.
	encode_edit : GridEdit -> Str
	encode_edit = |edit| Str.join_with([edit.coord.row_key, edit.coord.col.to_str(), edit.draft], "\u(0000)")

	## Decode an `edit` event payload.
	decode_edit : Str -> Try(GridEdit, GridEventError)
	decode_edit = |payload| match payload.split_on("\u(0000)") {
		[row, col, draft] => {
			coord = decode_coord(row, Row, col, Col)?
			Ok({ coord, draft })
		}
		fields => Err(WrongFieldCount(fields.len()))
	}

	## Encode a paste intent for the `paste` event: the four selection fields
	## (empty when no cell is active) then the clipboard text, NUL-separated.
	encode_paste_request : GridPasteRequest -> Str
	encode_paste_request = |request| {
		fields = match request.selection {
			NoCell => ["", "", "", ""]
			Range({ anchor, active }) => [anchor.row_key, anchor.col.to_str(), active.row_key, active.col.to_str()]
		}
		Str.join_with(fields.append(request.text), "\u(0000)")
	}

	## Decode a `paste` event payload.
	decode_paste_request : Str -> Try(GridPasteRequest, GridEventError)
	decode_paste_request = |payload| match payload.split_on("\u(0000)") {
		["", "", "", "", text] => Ok({ selection: NoCell, text })
		[anchor_row, anchor_col, active_row, active_col, text] => {
			anchor = decode_coord(anchor_row, AnchorRow, anchor_col, AnchorCol)?
			active = decode_coord(active_row, ActiveRow, active_col, ActiveCol)?
			Ok({ selection: Range({ anchor, active }), text })
		}
		fields => Err(WrongFieldCount(fields.len()))
	}

	# --- Fluent 2 tokens ---

	## Resolve DataGrid tokens for Light, Dark, or the active High Contrast palette.
	data_grid_tokens : SystemFacts -> DataGridTokens
	data_grid_tokens = |facts| {
		font_family = FluentTokens.derive(facts).typography.body.font_family
		match facts.high_contrast {
			HighContrast(palette) => high_contrast_tokens(palette, font_family)
			Off => standard_tokens(facts.scheme == Dark, facts.accent, font_family)
		}
	}

	## Default Windows 11 Light DataGrid tokens.
	default_light_tokens : DataGridTokens
	default_light_tokens = data_grid_tokens(SystemFacts.default_light)

	## Default Windows 11 Dark DataGrid tokens.
	default_dark_tokens : DataGridTokens
	default_dark_tokens = data_grid_tokens(SystemFacts.default_dark)

	## Serialize DataGrid tokens as `dg-*` wire attributes (`#RRGGBBAA` colors).
	data_grid_theme_attrs : Signal(ctx, DataGridTokens) -> List(Attr(ctx))
	data_grid_theme_attrs = |tokens| [
		color_attr("dg-bg", tokens, |t| t.bg),
		color_attr("dg-border", tokens, |t| t.border),
		color_attr("dg-header-bg", tokens, |t| t.header_bg),
		color_attr("dg-header-text", tokens, |t| t.header_text),
		color_attr("dg-header-hover", tokens, |t| t.header_hover),
		color_attr("dg-header-hover-text", tokens, |t| t.header_hover_text),
		color_attr("dg-header-pressed", tokens, |t| t.header_pressed),
		color_attr("dg-gridline", tokens, |t| t.gridline),
		color_attr("dg-row-bg", tokens, |t| t.row_bg),
		color_attr("dg-row-alt-bg", tokens, |t| t.row_alt_bg),
		color_attr("dg-row-hover", tokens, |t| t.row_hover),
		color_attr("dg-cell-selected-bg", tokens, |t| t.cell_selected_bg),
		color_attr("dg-cell-selected-text", tokens, |t| t.cell_selected_text),
		color_attr("dg-cell-focus-border", tokens, |t| t.cell_focus_border),
		color_attr("dg-editor-bg", tokens, |t| t.editor_bg),
		color_attr("dg-editor-border", tokens, |t| t.editor_border),
		color_attr("dg-editor-accent", tokens, |t| t.editor_accent),
		color_attr("dg-invalid-border", tokens, |t| t.invalid_border),
		color_attr("dg-invalid-bg", tokens, |t| t.invalid_bg),
		color_attr("dg-invalid-text", tokens, |t| t.invalid_text),
		color_attr("dg-text", tokens, |t| t.text),
		color_attr("dg-disabled-text", tokens, |t| t.disabled_text),
		Engine.attr_s("dg-hc", tokens.map(|t| if (t.high_contrast) "true" else "false")),
		Engine.attr_s("dg-font-family", tokens.map(|t| t.font_family)),
	]

	# --- Wire words ---

	## Encode a column width as a `list-width` word.
	column_width_word : ColumnWidth -> Str
	column_width_word = |width| match width {
		Auto => "auto"
		Fixed(dip) => dip.to_str()
		Fill => "fill"
		Weighted(weight) => "fill:${weight.max(1).to_str()}"
	}

	## Encode a sort as `""`, `+key` or `-key`.
	sort_word : ColumnSort -> Str
	sort_word = |sort| match sort {
		Unsorted => ""
		Ascending(key) => "+${key}"
		Descending(key) => "-${key}"
	}

	## Encode declared columns for `dg-columns`: one record per column separated
	## by U+001E, fields `key`, width word, align word and `sortable`/`fixed`
	## separated by U+001F.
	encode_columns : List(GridColumn) -> Str
	encode_columns = |columns| Str.join_with(
		columns.map(
			|column| Str.join_with(
				[
					column.key,
					column_width_word(column.width),
					align_word(column.align),
					if (column.sortable) "sortable" else "fixed",
				],
				"\u(001F)",
			),
		),
		"\u(001E)",
	)

	# --- Composition ---

	## Pure-Roc Fluent 2 DataGrid (`data-grid.md`) with resolved tokens. `rows`
	## is the mounted row view (for example an `Engine.table_view`) placed after
	## the column header bar.
	data_grid : DataGridProps(ctx), Elem(ctx), Signal(ctx, DataGridTokens) -> Elem(ctx)
	data_grid = |props, rows, tokens| {
		header_bar = header_bar_view(props.columns, props.sort, props.enabled, props.on_sort, tokens, [])
		grid_root(props, [header_bar, rows], tokens)
	}

	## Self-hosted Fluent 2 DataGrid for `Ui.data_grid`. Keeps `rows : Elem(ctx)`
	## directly under the `prim-box` while a zero-sized `spec-kind="grid-theme"`
	## child carries live `roc-system-facts` `dg-*` tokens; the root holds
	## default-light fallbacks. The header bar subscribes to the facts itself.
	hosted_data_grid : DataGridProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_data_grid = |props, rows| {
		theme_carrier = FluentControls.with_system_facts(
			|facts, facts_attr| Primitive.box(
				{
					layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }),
					extra_attrs: [Engine.attr("spec-kind", "grid-theme"), facts_attr]
						.concat(data_grid_theme_attrs(facts.map(data_grid_tokens))),
				},
				[],
			),
		)
		header_bar = FluentControls.with_system_facts(
			|facts, facts_attr| header_bar_view(
				props.columns,
				props.sort.lift(),
				props.enabled.lift(),
				lift_sort_handler(props.on_sort),
				facts.map(data_grid_tokens),
				[facts_attr],
			),
		)
		grid_root(props, [theme_carrier, header_bar, rows], Engine.const(default_light_tokens))
	}
}

# --- Private helpers ---

first_coord : GridModel -> Try(GridCoord, [EmptyGrid])
first_coord = |model|
	if model.columns == 0 {
		Err(EmptyGrid)
	} else {
		match model.rows.first() {
			Ok(row) => Ok({ row_key: row.key, col: 0 })
			Err(_) => Err(EmptyGrid)
		}
	}

coord_at : GridModel, U64, U64 -> GridCoord
coord_at = |model, row, col| match model.rows.get(row) {
	Ok(found) => { row_key: found.key, col }
	Err(_) => { row_key: "", col }
}

live_endpoints : GridModel, FluentDataGrid.GridSelection -> Try({ anchor : GridCoord, active : GridCoord, active_row : U64 }, [NoActiveCell])
live_endpoints = |model, selection| match selection {
	NoCell => Err(NoActiveCell)
	Range({ anchor, active }) => {
		active_row = FluentDataGrid.row_index(model, active.row_key) ? |_| NoActiveCell
		if active.col >= model.columns {
			return Err(NoActiveCell)
		}
		live_anchor = if (FluentDataGrid.cell_at(model, anchor).is_ok()) anchor else active
		Ok({ anchor: live_anchor, active, active_row })
	}
}

saturating_sub : U64, U64 -> U64
saturating_sub = |a, b| if (a > b) a - b else 0

step_coord : GridModel, U64, U64, GridMove -> GridCoord
step_coord = |model, row, col, move| {
	last_row = saturating_sub(model.rows.len(), 1)
	last_col = saturating_sub(model.columns, 1)
	page = model.page_rows.max(1)
	(next_row, next_col) = match move {
		Up => (saturating_sub(row, 1), col)
		Down => ((row + 1).min(last_row), col)
		Left => (row, saturating_sub(col, 1))
		Right => (row, (col + 1).min(last_col))
		NextCell =>
			if col < last_col {
				(row, col + 1)
			} else if row < last_row {
				(row + 1, 0)
			} else {
				(row, col)
			}
		PrevCell =>
			if col > 0 {
				(row, col - 1)
			} else if row > 0 {
				(row - 1, last_col)
			} else {
				(row, col)
			}
		RowStart => (row, 0)
		RowEnd => (row, last_col)
		GridStart => (0, 0)
		GridEnd => (last_row, last_col)
		PageUp => (saturating_sub(row, page), col)
		PageDown => ((row + page).min(last_row), col)
	}
	coord_at(model, next_row, next_col)
}

## After a Tab commit, move to the next/previous editable cell in reading order,
## staying put when none remains in that direction.
next_editable : GridModel, GridState, GridMove -> GridState
next_editable = |model, state, move| {
	var $current = state
	var $steps = 0.U64
	limit = model.rows.len() * model.columns
	while $steps < limit {
		moved = match FluentDataGrid.move_active_cell(model, $current, { move, extend: Bool.False }) {
			Ok(next) => next
			Err(_) => return state
		}
		if moved.selection == $current.selection {
			return state
		}
		match moved.selection {
			Range({ active, .. }) =>
				match FluentDataGrid.cell_at(model, active) {
					Ok(cell) if cell.editable => return moved
					_ => {}
				}
			NoCell => return state
		}
		$current = moved
		$steps = $steps + 1
	}
	state
}

begin_step : GridModel, GridState, FluentDataGrid.BeginTrigger -> Try(FluentDataGrid.GridStep, FluentDataGrid.KeyError)
begin_step = |model, state, trigger| {
	opened = FluentDataGrid.begin_edit(model, state, trigger) ? |err| BeginFailed(err)
	Ok({ state: opened, commit: NoCommit })
}

no_command_mods : Primitive.KeyMods -> Bool
no_command_mods = |mods| !mods.ctrl and !mods.alt and !mods.meta

## True when `key` is exactly one Unicode scalar at or above U+0020 other than
## DEL: a typed character, not a named key such as `F2` or `Escape`.
is_printable : Str -> Bool
is_printable = |key| {
	bytes = key.to_utf8()
	lead = bytes.first() ?? 0
	expected =
		if lead < 0x20 or lead == 0x7F {
			0
		} else if lead < 0x80 {
			1
		} else if lead >= 0xC2 and lead < 0xE0 {
			2
		} else if lead >= 0xE0 and lead < 0xF0 {
			3
		} else if lead >= 0xF0 and lead < 0xF5 {
			4
		} else {
			0
		}
	expected > 0 and bytes.len() == expected
}

tsv_safe : Str -> Str
tsv_safe = |value| value.replace_each("\r\n", " ").replace_each("\r", " ").replace_each("\n", " ").replace_each("\t", " ")

decode_coord : Str, FluentDataGrid.GridEventField, Str, FluentDataGrid.GridEventField -> Try(GridCoord, FluentDataGrid.GridEventError)
decode_coord = |row_key, row_field, col_text, col_field| {
	if row_key.is_empty() {
		return Err(EmptyRowKey(row_field))
	}
	col = U64.from_str(col_text) ? |_| InvalidColumn(col_field, col_text)
	Ok({ row_key, col })
}

align_word : [Start, Center, End] -> Str
align_word = |align| match align {
	Start => "start"
	Center => "center"
	End => "end"
}

color_attr : Engine.AttrName, Signal(ctx, DataGridTokens), (DataGridTokens -> FluentTokens.Rgba) -> Attr(ctx)
color_attr = |name, tokens, pick| Engine.attr_s(name, tokens.map(|t| FluentTokens.format_rgba(pick(t))))

hex : U32 -> FluentTokens.Rgba
hex = |value| FluentTokens.rgba(
	(value // 0x1000000).to_u8_wrap(),
	((value // 0x10000) % 0x100).to_u8_wrap(),
	((value // 0x100) % 0x100).to_u8_wrap(),
	(value % 0x100).to_u8_wrap(),
)

## Light/Dark tokens from `tokens.json` (`subtle.*`, `stroke.divider.default`,
## `text.*`, `control.inputActive`, `stroke.control.default`, `system.critical*`)
## with `accent.default` read from the live accent palette (Dark1 / Light2).
standard_tokens : Bool, FluentTokens.Rgba, Str -> DataGridTokens
standard_tokens = |dark, accent, font_family| {
	palette = FluentTokens.derive_accent_palette(accent)
	if dark {
		{
			bg: hex(0xFFFFFF00),
			border: hex(0xFFFFFF15),
			header_bg: hex(0xFFFFFF00),
			header_text: hex(0xFFFFFFC5),
			header_hover: hex(0xFFFFFF0F),
			header_hover_text: hex(0xFFFFFFC5),
			header_pressed: hex(0xFFFFFF0A),
			gridline: hex(0xFFFFFF15),
			row_bg: hex(0xFFFFFF00),
			row_alt_bg: hex(0xFFFFFF0A),
			row_hover: hex(0xFFFFFF0F),
			cell_selected_bg: hex(0xFFFFFF0F),
			cell_selected_text: hex(0xFFFFFFFF),
			cell_focus_border: palette.light2,
			editor_bg: hex(0x1E1E1EB3),
			editor_border: hex(0xFFFFFF12),
			editor_accent: palette.light2,
			invalid_border: hex(0xFF99A4FF),
			invalid_bg: hex(0x442726FF),
			invalid_text: hex(0xFF99A4FF),
			text: hex(0xFFFFFFFF),
			disabled_text: hex(0xFFFFFF5D),
			high_contrast: Bool.False,
			font_family,
		}
	} else {
		{
			bg: hex(0xFFFFFF00),
			border: hex(0x0000000F),
			header_bg: hex(0xFFFFFF00),
			header_text: hex(0x0000009E),
			header_hover: hex(0x00000009),
			header_hover_text: hex(0x0000009E),
			header_pressed: hex(0x00000006),
			gridline: hex(0x0000000F),
			row_bg: hex(0xFFFFFF00),
			row_alt_bg: hex(0x00000006),
			row_hover: hex(0x00000009),
			cell_selected_bg: hex(0x00000009),
			cell_selected_text: hex(0x000000E4),
			cell_focus_border: palette.dark1,
			editor_bg: hex(0xFFFFFFFF),
			editor_border: hex(0x0000000F),
			editor_accent: palette.dark1,
			invalid_border: hex(0xC42B1CFF),
			invalid_bg: hex(0xFDE7E9FF),
			invalid_text: hex(0xC42B1CFF),
			text: hex(0x000000E4),
			disabled_text: hex(0x0000005C),
			high_contrast: Bool.False,
			font_family,
		}
	}
}

## High Contrast tokens (`data-grid.md` §4): rows and headers `window` /
## `windowText`; hover, pressed and selected `highlight` / `highlightText`;
## gridlines and outer border `grayText`; disabled text `grayText`. The editor
## follows the focused TextBox (`button` fill, `highlight` border) and
## validation errors map `system.critical` to `windowText`.
high_contrast_tokens : SystemFacts.ContrastPalette, Str -> DataGridTokens
high_contrast_tokens = |hc, font_family| {
	bg: hc.window,
	border: hc.gray_text,
	header_bg: hc.window,
	header_text: hc.window_text,
	header_hover: hc.highlight,
	header_hover_text: hc.highlight_text,
	header_pressed: hc.highlight,
	gridline: hc.gray_text,
	row_bg: hc.window,
	row_alt_bg: hc.window,
	row_hover: hc.highlight,
	cell_selected_bg: hc.highlight,
	cell_selected_text: hc.highlight_text,
	cell_focus_border: hc.highlight_text,
	editor_bg: hc.button,
	editor_border: hc.highlight,
	editor_accent: hc.highlight,
	invalid_border: hc.window_text,
	invalid_bg: hc.window,
	invalid_text: hc.window_text,
	text: hc.window_text,
	disabled_text: hc.gray_text,
	high_contrast: Bool.True,
	font_family,
}

lift_sort_handler : [Ignore, Handle(HandlerOf(ctx, Str))] -> [Ignore, Handle(HandlerOf(Engine.In(ctx, s), Str))]
lift_sort_handler = |handler| match handler {
	Ignore => Ignore
	Handle(on_sort) => Handle(on_sort.lift())
}

grid_root : FluentDataGrid.DataGridProps(ctx), List(Elem(ctx)), Signal(ctx, DataGridTokens) -> Elem(ctx)
grid_root = |props, children, tokens| {
	a11y = { label: props.label, enabled: props.enabled }.Engine.Signal.map(
		|{ label: name, enabled }| Primitive.A11y.{ name, disabled: !enabled },
	)
	edit = match props.on_edit {
		Ignore => []
		Handle(handler) => [Engine.on("edit", handler.from_payload_by(Engine.const({}), |_, payload| FluentDataGrid.decode_edit(payload)))]
	}
	paste = match props.on_paste {
		Ignore => []
		Handle(handler) => [Engine.on("paste", handler.from_payload_by(Engine.const({}), |_, payload| FluentDataGrid.decode_paste_request(payload)))]
	}
	select = match props.on_select {
		Ignore => []
		Handle(handler) => [Engine.on("select", handler.from_payload_by(Engine.const({}), |_, payload| FluentDataGrid.decode_selection(payload)))]
	}
	sort = match props.on_sort {
		Ignore => []
		Handle(handler) => [Engine.on("sort", handler.from_payload_by(Engine.const({}), |_, payload| payload))]
	}
	Primitive.box(
		{
			layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
			a11y,
			extra_attrs: [
				Engine.attr("spec-kind", "data-grid"),
				Engine.attr("a11y-role", "table"),
				Engine.attr("dg-columns", FluentDataGrid.encode_columns(props.columns)),
				Engine.attr("height", FluentControls.control_height_word(props.height)),
				Engine.attr("visible-rows", props.visible_rows.to_str()),
				Engine.attr_s("dg-sort", props.sort.map(FluentDataGrid.sort_word)),
			]
				.concat(edit)
				.concat(paste)
				.concat(select)
				.concat(sort)
				.concat(FluentDataGrid.data_grid_theme_attrs(tokens))
				.concat(props.extra_attrs),
		},
		children,
	)
}

header_bar_view : List(FluentDataGrid.GridColumn), Signal(ctx, FluentDataGrid.ColumnSort), Signal(ctx, Bool), [Ignore, Handle(HandlerOf(ctx, Str))], Signal(ctx, DataGridTokens), List(Attr(ctx)) -> Elem(ctx)
header_bar_view = |columns, sort, enabled, on_sort, tokens, attrs| {
	last = saturating_sub(columns.len(), 1)
	cells = columns.fold_with_index(
		List.with_capacity(columns.len()),
		|built, column, index| built.append(header_cell_view(column, index == last, sort, enabled, on_sort, tokens)),
	)
	Primitive.box(
		{
			layout: Engine.const(Primitive.Layout.{ dir: Row, h: Px(FluentDataGrid.header_height), w: Pct(100.0), shrink: 0.0 }),
			paint: tokens.map(
				|t| Primitive.Paint.{
					fill: Color(t.header_bg),
					border_color: Color(t.gridline),
					border_width: PerEdge(Primitive.Edges.{ bottom: 1.0 }),
				},
			),
			extra_attrs: [Engine.attr("spec-kind", "grid-header")].concat(attrs),
		},
		cells,
	)
}

header_width_layout : FluentDataGrid.ColumnWidth -> Primitive.Layout
header_width_layout = |width| match width {
	Auto => Primitive.Layout.{ dir: Row, align: Center, w: Px(FluentDataGrid.default_column_width), min_w: Px(FluentDataGrid.min_column_width), shrink: 0.0 }
	Fixed(dip) => Primitive.Layout.{ dir: Row, align: Center, w: Px(dip.to_f32().max(FluentDataGrid.min_column_width)), shrink: 0.0 }
	Fill => Primitive.Layout.{ dir: Row, align: Center, grow: 1.0, min_w: Px(FluentDataGrid.min_column_width) }
	Weighted(weight) => Primitive.Layout.{ dir: Row, align: Center, grow: weight.max(1).to_f32(), min_w: Px(FluentDataGrid.min_column_width) }
}

header_cell_view : FluentDataGrid.GridColumn, Bool, Signal(ctx, FluentDataGrid.ColumnSort), Signal(ctx, Bool), [Ignore, Handle(HandlerOf(ctx, Str))], Signal(ctx, DataGridTokens) -> Elem(ctx)
header_cell_view = |column, is_last, sort, enabled, on_sort, tokens| Engine.state(
	{ hovered: Bool.False, pressed: Bool.False },
	|local| {
		sort_l = sort.lift()
		enabled_l = enabled.lift()
		tokens_l = tokens.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, event| match event {
				Ok(pointer) if pointer.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		click = match on_sort {
			Handle(handler) if column.sortable => OnClickRaw(handler.lift().from_payload_by(Engine.const({}), |_, _| column.key))
			_ => NoHandler
		}
		direction = sort_l.map(
			|current| match current {
				Ascending(key) if key == column.key => "\u(E74A)"
				Descending(key) if key == column.key => "\u(E74B)"
				_ => ""
			},
		)
		visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal
		interactive = |s, on| on and column.sortable and (s.hovered or s.pressed)
		paint = visual.map(
			|{ local: s, enabled: on, tokens: t }| Primitive.Paint.{
				fill: Color(
					if interactive(s, on) {
						if (s.pressed) t.header_pressed else t.header_hover
					} else {
						t.header_bg
					},
				),
				border_color: Color(t.gridline),
				border_width: PerEdge(Primitive.Edges.{ right: if (is_last) 0.0 else 1.0 }),
				cursor: if (column.sortable and on) Pointer else Default,
			},
		)
		text_color = |s, on, t|
			if !on {
				t.disabled_text
			} else if interactive(s, on) {
				t.header_hover_text
			} else {
				t.header_text
			}
		label_style = visual.map(
			|{ local: s, enabled: on, tokens: t }| Primitive.TextPaint.{
				font_family: t.font_family,
				font_size: 14.0,
				font_weight: 400,
				color: text_color(s, on, t),
				align: match column.align {
					Start => Start
					Center => Center
					End => End
				},
				wrap: Ellipsis,
			},
		)
		glyph_style = visual.map(
			|{ enabled: on, tokens: t, .. }| Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 12.0,
				font_weight: 400,
				color: if (on) t.text else t.disabled_text,
				align: Center,
				wrap: NoWrap,
			},
		)
		a11y = { sort: sort_l, enabled: enabled_l }.Engine.Signal.map(
			|{ sort: current, enabled: on }| Primitive.A11y.{
				name: column.heading,
				description: sort_description(current, column.key),
				disabled: !on,
			},
		)
		Primitive.box(
			{
				layout: Engine.const({
					..header_width_layout(column.width),
					gap: 4.0,
					pad: Primitive.Edges.{ top: 5.0, right: 12.0, bottom: 7.0, left: 12.0 },
				}),
				paint,
				a11y,
				input: {
					on_click: click,
					on_hover_change: if (column.sortable) Handle(on_hover) else NoHandler,
					on_pointer_down: if (column.sortable) Handle(on_down) else NoHandler,
					on_pointer_up: if (column.sortable) Handle(on_up) else NoHandler,
				},
				extra_attrs: [
					Engine.attr("spec-kind", "grid-column-header"),
					Engine.attr("a11y-role", "column-header"),
					Engine.attr("list-key", column.key),
				],
			},
			[
				Primitive.text(
					Engine.const(column.heading),
					{ layout: Engine.const(Primitive.Layout.{ grow: 1.0, shrink: 1.0 }), style: label_style },
				),
				Primitive.box(
					{ layout: Engine.const(Primitive.Layout.{ w: Px(16.0), h: Px(16.0), align: Center, justify: Center, shrink: 0.0 }) },
					[Primitive.text(direction, { style: glyph_style })],
				),
			],
		)
	},
)

sort_description : FluentDataGrid.ColumnSort, Str -> Str
sort_description = |sort, key| match sort {
	Ascending(sorted) if sorted == key => "Sorted ascending"
	Descending(sorted) if sorted == key => "Sorted descending"
	_ => ""
}

# --- Tests (`models/data_grid.qnt` witnesses) ---

## Three columns: column 0 read-only, columns 1 and 2 editable, every value "a" (`makeInitialCells`).
fixture : List(Str) -> FluentDataGrid.GridModel
fixture = |keys| {
	rows: keys.map(
		|key| {
			key,
			cells: [
				{ value: "a", editable: Bool.False },
				{ value: "a", editable: Bool.True },
				{ value: "a", editable: Bool.True },
			],
		},
	),
	columns: 3,
	enabled: Bool.True,
	page_rows: 2,
}

## Store a committed value, as the app does after validating an edit.
store_value : FluentDataGrid.GridModel, FluentDataGrid.GridCoord, Str -> FluentDataGrid.GridModel
store_value = |model, coord, value| FluentDataGrid.apply_paste(model, { top: 0, left: 0, height: 1, width: 1, writes: [{ coord, value }] })

## Flip one cell's editability.
set_editable : FluentDataGrid.GridModel, FluentDataGrid.GridCoord, Bool -> FluentDataGrid.GridModel
set_editable = |model, coord, editable| {
	..model,
	rows: model.rows.map(
		|row|
			if row.key == coord.row_key {
				{ ..row, cells: row.cells.set(coord.col, { value: (row.cells.get(coord.col) ?? { value: "", editable }).value, editable }) ?? row.cells }
			} else {
				row
			},
	),
}

value_at : FluentDataGrid.GridModel, Str, U64 -> Str
value_at = |model, row_key, col| match FluentDataGrid.cell_at(model, { row_key, col }) {
	Ok(cell) => cell.value
	Err(_) => "<missing>"
}

at : Str, U64 -> FluentDataGrid.GridCoord
at = |row_key, col| { row_key, col }

single : Str, U64 -> FluentDataGrid.GridSelection
single = |row_key, col| Range({ anchor: { row_key, col }, active: { row_key, col } })

key_event : Str -> Primitive.KeyEvent
key_event = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{} }

shift_key : Str -> Primitive.KeyEvent
shift_key = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{ shift: Bool.True } }

ctrl_key : Str -> Primitive.KeyEvent
ctrl_key = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{ ctrl: Bool.True } }

## A fresh grid activates its first cell; an empty grid has no active cell (`init`, `invSelectionInBounds`).
expect {
	model = fixture(["r1", "r2"])
	FluentDataGrid.initial_state(model) == { selection: single("r1", 0), editor: Closed }
		and FluentDataGrid.initial_state(fixture([])) == { selection: NoCell, editor: Closed }
		and FluentDataGrid.initial_state({ ..model, columns: 0 }).selection == NoCell
}

## `editCommitAcceptTest`: navigate right, open, type, commit; the edit carries the draft and the stored value closes the loop.
expect {
	model = fixture(["r1", "r2"])
	s0 = FluentDataGrid.initial_state(model)
	s1 = FluentDataGrid.move_active_cell(model, s0, { move: Right, extend: Bool.False }) ?? s0
	s2 = FluentDataGrid.begin_edit(model, s1, F2) ?? s1
	s3 = FluentDataGrid.update_draft(s2, "b") ?? s2
	committed = FluentDataGrid.commit_edit(model, s3)
	stored = store_value(model, at("r1", 1), "b")
	after = match committed {
		Ok(r) => FluentDataGrid.reconcile_rows(stored, r.state)
		Err(_) => s3
	}
	s1.selection == single("r1", 1)
		and s2.editor == Open({ coord: at("r1", 1), draft: "a", original: "a" })
		and value_at(model, "r1", 1) == "a"
		and committed.map_ok(|r| r.edit) == Ok({ coord: at("r1", 1), draft: "b" })
		and after == { selection: single("r1", 1), editor: Closed }
		and value_at(stored, "r1", 1) == "b"
}

## `editValidationRejectAndCancelTest`: a rejected draft leaves the committed value; Escape discards a later draft.
expect {
	model = fixture(["r1", "r2"])
	validate = |draft| ["a", "b", "c"].contains(draft)
	s0 = FluentDataGrid.select_cell(model, at("r1", 1)) ?? FluentDataGrid.initial_state(model)
	s1 = FluentDataGrid.begin_edit(model, s0, F2) ?? s0
	s2 = FluentDataGrid.update_draft(s1, "bad") ?? s1
	rejected = match FluentDataGrid.commit_edit(model, s2) {
		Ok(r) => if (validate(r.edit.draft)) { model: store_value(model, r.edit.coord, r.edit.draft), state: r.state } else { model, state: r.state }
		Err(_) => { model, state: s2 }
	}
	after_reject = FluentDataGrid.reconcile_rows(rejected.model, rejected.state)
	s3 = FluentDataGrid.begin_edit(rejected.model, after_reject, F2) ?? after_reject
	s4 = FluentDataGrid.update_draft(s3, "c") ?? s3
	cancelled = FluentDataGrid.cancel_edit(s4)
	after_reject.editor == Closed
		and value_at(rejected.model, "r1", 1) == "a"
		and cancelled == Ok({ selection: single("r1", 1), editor: Closed })
		and value_at(rejected.model, "r1", 1) == "a"
		and FluentDataGrid.cancel_edit(after_reject) == Err(NoEditor)
		and FluentDataGrid.update_draft(after_reject, "x") == Err(NoEditor)
		and FluentDataGrid.commit_edit(model, after_reject) == Err(NoEditor)
}

## `rowReorderPreservesEditorIdentityTest`: mounting and reversing rows keeps the editor on its row key with its draft.
expect {
	two = fixture(["r1", "r2"])
	three = fixture(["r1", "r2", "r3"])
	reversed = fixture(["r3", "r2", "r1"])
	s0 = FluentDataGrid.reconcile_rows(three, FluentDataGrid.initial_state(two))
	s1 = FluentDataGrid.select_cell(three, at("r1", 1)) ?? s0
	s2 = FluentDataGrid.begin_edit(three, s1, F2) ?? s1
	s3 = FluentDataGrid.update_draft(s2, "c") ?? s2
	s4 = FluentDataGrid.reconcile_rows(reversed, s3)
	open = Open({ coord: at("r1", 1), draft: "c", original: "a" })
	s3.editor == open
		and s4.editor == open
		and s4.selection == single("r1", 1)
		and FluentDataGrid.row_index(reversed, "r1") == Ok(2)
		and FluentDataGrid.commit_edit(reversed, s4).map_ok(|r| r.edit) == Ok({ coord: at("r1", 1), draft: "c" })
}

## `syncMutationsCloseOpenEditorTest`: removing the row, changing its committed value, or making it read-only closes the editor.
expect {
	model = fixture(["r1", "r2"])
	on_r2 = FluentDataGrid.select_cell(model, at("r2", 1)) ?? FluentDataGrid.initial_state(model)
	editing_r2 = FluentDataGrid.update_draft(FluentDataGrid.begin_edit(model, on_r2, F2) ?? on_r2, "b") ?? on_r2
	removed = FluentDataGrid.reconcile_rows(fixture(["r1"]), editing_r2)
	on_r1 = FluentDataGrid.select_cell(model, at("r1", 1)) ?? FluentDataGrid.initial_state(model)
	editing_r1 = FluentDataGrid.update_draft(FluentDataGrid.begin_edit(model, on_r1, F2) ?? on_r1, "c") ?? on_r1
	changed_model = store_value(model, at("r1", 1), "b")
	changed = FluentDataGrid.reconcile_rows(changed_model, editing_r1)
	reopened = FluentDataGrid.begin_edit(changed_model, changed, F2) ?? changed
	read_only = FluentDataGrid.reconcile_rows(set_editable(changed_model, at("r1", 1), Bool.False), reopened)
	unrelated = FluentDataGrid.reconcile_rows(store_value(model, at("r2", 2), "c"), editing_r1)
	removed == { selection: single("r1", 0), editor: Closed }
		and changed.editor == Closed
		and reopened.editor == Open({ coord: at("r1", 1), draft: "b", original: "b" })
		and read_only.editor == Closed
		and unrelated.editor == editing_r1.editor
		and FluentDataGrid.commit_edit(changed_model, editing_r1) == Err(StaleOriginal)
		and FluentDataGrid.commit_edit(set_editable(model, at("r1", 1), Bool.False), editing_r1) == Err(ReadOnlyTarget)
		and FluentDataGrid.commit_edit(fixture(["r2"]), editing_r1) == Err(OutOfBounds)
}

## `disableGridAndClearRowsTest`: disabling closes the editor and refuses edits; removing every row clears the selection.
expect {
	model = fixture(["r1", "r2"])
	s0 = FluentDataGrid.select_cell(model, at("r1", 1)) ?? FluentDataGrid.initial_state(model)
	s1 = FluentDataGrid.move_active_cell(model, s0, { move: Down, extend: Bool.True }) ?? s0
	s2 = FluentDataGrid.update_draft(FluentDataGrid.begin_edit(model, s1, F2) ?? s1, "c") ?? s1
	disabled = { ..model, enabled: Bool.False }
	s3 = FluentDataGrid.reconcile_rows(disabled, s2)
	s4 = FluentDataGrid.reconcile_rows({ ..disabled, rows: [] }, s3)
	s2.editor == Open({ coord: at("r2", 1), draft: "c", original: "a" })
		and s3 == { selection: Range({ anchor: at("r1", 1), active: at("r2", 1) }), editor: Closed }
		and FluentDataGrid.begin_edit(disabled, s3, F2) == Err(GridDisabled)
		and FluentDataGrid.move_active_cell(disabled, s3, { move: Up, extend: Bool.False }) == Err(GridDisabled)
		and FluentDataGrid.select_cell(disabled, at("r1", 2)) == Err(GridDisabled)
		and s4 == { selection: NoCell, editor: Closed }
		and FluentDataGrid.move_active_cell({ ..model, rows: [] }, s4, { move: Down, extend: Bool.False }) == Err(EmptyGrid)
}

## Selection endpoints follow row keys; a vanished anchor collapses onto the live active cell.
expect {
	model = fixture(["r1", "r2", "r3"])
	ranged = { selection: Range({ anchor: at("r1", 1), active: at("r3", 2) }), editor: Closed }
	reordered = FluentDataGrid.reconcile_rows(fixture(["r3", "r1", "r2"]), ranged)
	anchor_gone = FluentDataGrid.reconcile_rows(fixture(["r2", "r3"]), ranged)
	both_gone = FluentDataGrid.reconcile_rows(fixture(["r2"]), ranged)
	narrowed = FluentDataGrid.reconcile_rows({ ..model, columns: 2 }, ranged)
	reordered == ranged
		and anchor_gone.selection == single("r3", 2)
		and both_gone.selection == single("r2", 0)
		and narrowed.selection == single("r1", 0)
}

## `rectangularPasteValidAndRejectTest`: a 2x2 paste from one active cell commits atomically; mismatch, read-only and overrun reject with no writes.
expect {
	model = fixture(["r1", "r2"])
	s0 = FluentDataGrid.select_cell(model, at("r1", 1)) ?? FluentDataGrid.initial_state(model)
	planned = FluentDataGrid.plan_rectangular_paste(model, s0, "b\tb\r\nb\tb\r\n")
	pasted = match planned {
		Ok(plan) => FluentDataGrid.apply_paste(model, plan)
		Err(_) => model
	}
	ranged = FluentDataGrid.select_range(pasted, at("r1", 1), at("r2", 2)) ?? s0
	on_read_only = FluentDataGrid.select_cell(pasted, at("r1", 0)) ?? s0
	on_last = FluentDataGrid.select_cell(pasted, at("r2", 2)) ?? s0
	planned.map_ok(|plan| { top: plan.top, left: plan.left, height: plan.height, width: plan.width, count: plan.writes.len() }) == Ok({ top: 0, left: 1, height: 2, width: 2, count: 4 })
		and [value_at(pasted, "r1", 1), value_at(pasted, "r1", 2), value_at(pasted, "r2", 1), value_at(pasted, "r2", 2)] == ["b", "b", "b", "b"]
		and value_at(pasted, "r1", 0) == "a"
		and FluentDataGrid.plan_rectangular_paste(pasted, ranged, "c\tc") == Err(SelectionMismatch)
		and FluentDataGrid.plan_rectangular_paste(pasted, ranged, "c\tc\nc\tc").is_ok()
		and FluentDataGrid.plan_rectangular_paste(pasted, on_read_only, "c\tc") == Err(ReadOnlyTarget)
		and FluentDataGrid.plan_rectangular_paste(pasted, on_last, "c\tc\nc\tc") == Err(OutOfBounds)
		and FluentDataGrid.plan_rectangular_paste(pasted, on_last, "c\nc") == Err(OutOfBounds)
}

## `queuedPasteBlockedByOpenEditorTest` and guards: an open editor, a disabled grid, no active cell or a malformed clipboard reject the paste.
expect {
	model = fixture(["r1", "r2"])
	s0 = FluentDataGrid.select_cell(model, at("r1", 1)) ?? FluentDataGrid.initial_state(model)
	editing = FluentDataGrid.update_draft(FluentDataGrid.begin_edit(model, s0, F2) ?? s0, "b") ?? s0
	FluentDataGrid.plan_rectangular_paste(model, editing, "c\tc") == Err(EditorOpen)
		and editing.editor == Open({ coord: at("r1", 1), draft: "b", original: "a" })
		and FluentDataGrid.plan_rectangular_paste({ ..model, enabled: Bool.False }, s0, "c") == Err(GridDisabled)
		and FluentDataGrid.plan_rectangular_paste(model, { selection: NoCell, editor: Closed }, "c") == Err(NoActiveCell)
		and FluentDataGrid.plan_rectangular_paste(model, { selection: single("gone", 1), editor: Closed }, "c") == Err(NoActiveCell)
		and FluentDataGrid.plan_rectangular_paste(model, s0, "") == Err(EmptyClipboard)
		and FluentDataGrid.plan_rectangular_paste(model, s0, "\r\n") == Err(EmptyClipboard)
		and FluentDataGrid.plan_rectangular_paste(model, s0, "c\tc\nc") == Err(NotRectangular)
}

## The TSV codec accepts `\t` with `\n`, `\r\n` or `\r` rows and round-trips a selected rectangle.
expect {
	model = store_value(store_value(fixture(["r1", "r2"]), at("r1", 2), "x\ty"), at("r2", 1), "line\r\nbreak")
	selection = Range({ anchor: at("r2", 2), active: at("r1", 1) })
	tsv = FluentDataGrid.format_tsv_selection(model, selection)
	FluentDataGrid.parse_tsv_matrix("a\tb\r\nc\td\r\n") == Ok([["a", "b"], ["c", "d"]])
		and FluentDataGrid.parse_tsv_matrix("a\rb") == Ok([["a"], ["b"]])
		and FluentDataGrid.parse_tsv_matrix("x") == Ok([["x"]])
		and FluentDataGrid.parse_tsv_matrix("\t") == Ok([["", ""]])
		and FluentDataGrid.parse_tsv_matrix("") == Err(EmptyClipboard)
		and FluentDataGrid.parse_tsv_matrix("a\tb\nc") == Err(NotRectangular)
		and tsv == Ok("a\tx y\r\nline break\ta")
		and tsv.map_ok(|text| FluentDataGrid.parse_tsv_matrix(text)) == Ok(Ok([["a", "x y"], ["line break", "a"]]))
		and FluentDataGrid.format_tsv_selection(model, NoCell) == Err(NoActiveCell)
}

## Keyboard navigation: arrows clamp, Tab/Shift+Tab wrap across rows, Shift+Arrow extends, Home/End and Ctrl+Home/Ctrl+End, PageUp/PageDown.
expect {
	model = fixture(["r1", "r2", "r3"])
	start = |coord| { selection: Range({ anchor: coord, active: coord }), editor: Closed }
	step = |state, event| match FluentDataGrid.handle_key(model, state, event) {
		Ok(r) => r.state.selection
		Err(_) => NoCell
	}
	step(start(at("r1", 2)), key_event("Tab")) == single("r2", 0)
		and step(start(at("r2", 0)), shift_key("Tab")) == single("r1", 2)
		and step(start(at("r3", 2)), key_event("Tab")) == single("r3", 2)
		and step(start(at("r1", 0)), shift_key("Tab")) == single("r1", 0)
		and step(start(at("r1", 0)), key_event("ArrowUp")) == single("r1", 0)
		and step(start(at("r1", 0)), key_event("ArrowLeft")) == single("r1", 0)
		and step(start(at("r3", 2)), key_event("ArrowRight")) == single("r3", 2)
		and step(start(at("r1", 1)), shift_key("ArrowDown")) == Range({ anchor: at("r1", 1), active: at("r2", 1) })
		and step({ selection: Range({ anchor: at("r1", 1), active: at("r2", 1) }), editor: Closed }, shift_key("ArrowRight")) == Range({ anchor: at("r1", 1), active: at("r2", 2) })
		and step({ selection: Range({ anchor: at("r1", 1), active: at("r2", 1) }), editor: Closed }, key_event("ArrowRight")) == single("r2", 2)
		and step({ selection: Range({ anchor: at("r1", 1), active: at("r2", 1) }), editor: Closed }, shift_key("Tab")) == single("r2", 0)
		and step(start(at("r2", 1)), key_event("Home")) == single("r2", 0)
		and step(start(at("r2", 1)), key_event("End")) == single("r2", 2)
		and step(start(at("r2", 1)), ctrl_key("Home")) == single("r1", 0)
		and step(start(at("r2", 1)), ctrl_key("End")) == single("r3", 2)
		and step(start(at("r1", 1)), key_event("PageDown")) == single("r3", 1)
		and step(start(at("r3", 1)), key_event("PageUp")) == single("r1", 1)
		and step({ selection: single("gone", 1), editor: Closed }, key_event("ArrowDown")) == single("r1", 0)
		and FluentDataGrid.handle_key(model, start(at("r1", 1)), ctrl_key("ArrowDown")) == Err(Ignored)
		and FluentDataGrid.nav_from_key(key_event("Delete")) == Err(Ignored)
}

## Editor keys: F2/Enter/typing begin, Enter commits, Escape cancels, Tab commits and moves to the next editable cell.
expect {
	model = fixture(["r1", "r2"])
	on = |coord| { selection: Range({ anchor: coord, active: coord }), editor: Closed }
	editing = { selection: single("r1", 2), editor: Open({ coord: at("r1", 2), draft: "z", original: "a" }) }
	FluentDataGrid.handle_key(model, on(at("r1", 1)), key_event("F2")) == Ok({ state: { selection: single("r1", 1), editor: Open({ coord: at("r1", 1), draft: "a", original: "a" }) }, commit: NoCommit })
		and FluentDataGrid.handle_key(model, on(at("r1", 1)), key_event("Enter")).map_ok(|r| r.state.editor) == Ok(Open({ coord: at("r1", 1), draft: "a", original: "a" }))
		and FluentDataGrid.handle_key(model, on(at("r1", 1)), key_event("x")).map_ok(|r| r.state.editor) == Ok(Open({ coord: at("r1", 1), draft: "x", original: "a" }))
		and FluentDataGrid.handle_key(model, on(at("r1", 1)), key_event("\u(00E9)")).map_ok(|r| r.state.editor) == Ok(Open({ coord: at("r1", 1), draft: "\u(00E9)", original: "a" }))
		and FluentDataGrid.handle_key(model, on(at("r1", 0)), key_event("F2")) == Err(BeginFailed(ReadOnlyTarget))
		and FluentDataGrid.handle_key(model, on(at("r1", 1)), ctrl_key("c")) == Err(Ignored)
		and FluentDataGrid.handle_key(model, editing, key_event("Enter")) == Ok({ state: { selection: single("r1", 2), editor: Closed }, commit: Commit({ coord: at("r1", 2), draft: "z" }) })
		and FluentDataGrid.handle_key(model, editing, key_event("Escape")) == Ok({ state: { selection: single("r1", 2), editor: Closed }, commit: NoCommit })
		and FluentDataGrid.handle_key(model, editing, key_event("Tab")) == Ok({ state: { selection: single("r2", 1), editor: Closed }, commit: Commit({ coord: at("r1", 2), draft: "z" }) })
		and FluentDataGrid.handle_key(model, editing, shift_key("Tab")).map_ok(|r| r.state.selection) == Ok(single("r1", 1))
		and FluentDataGrid.handle_key(model, editing, key_event("ArrowLeft")) == Err(Ignored)
		and FluentDataGrid.move_active_cell(model, editing, { move: Down, extend: Bool.False }) == Err(EditorOpen)
		and FluentDataGrid.begin_edit(model, editing, F2) == Err(EditorOpen)
		and FluentDataGrid.begin_edit(model, on(at("r1", 0)), DoubleClick(at("r2", 2))) == Ok({ selection: single("r2", 2), editor: Open({ coord: at("r2", 2), draft: "a", original: "a" }) })
		and FluentDataGrid.begin_edit(model, { selection: NoCell, editor: Closed }, F2) == Err(NoActiveCell)
		and FluentDataGrid.begin_edit(model, on(at("r1", 1)), DoubleClick(at("r9", 1))) == Err(OutOfBounds)
		and FluentDataGrid.select_cell(model, at("r2", 1)) == Ok({ selection: single("r2", 1), editor: Closed })
		and FluentDataGrid.select_cell(model, at("r9", 1)) == Err(OutOfBounds)
		and FluentDataGrid.select_range(model, at("r1", 1), at("r2", 3)) == Err(OutOfBounds)
}

## Event payloads round-trip and malformed payloads decode to structured errors.
expect {
	selection = Range({ anchor: at("r1", 0), active: at("r2", 2) })
	edit = { coord: at("r2", 1), draft: "12\tx" }
	request = { selection, text: "1\t2\r\n3\t4" }
	FluentDataGrid.decode_selection(FluentDataGrid.encode_selection(selection)) == Ok(selection)
		and FluentDataGrid.decode_selection(FluentDataGrid.encode_selection(NoCell)) == Ok(NoCell)
		and FluentDataGrid.decode_edit(FluentDataGrid.encode_edit(edit)) == Ok(edit)
		and FluentDataGrid.decode_paste_request(FluentDataGrid.encode_paste_request(request)) == Ok(request)
		and FluentDataGrid.decode_paste_request(FluentDataGrid.encode_paste_request({ selection: NoCell, text: "" })) == Ok({ selection: NoCell, text: "" })
		and FluentDataGrid.decode_selection("r1\u(0000)0") == Err(WrongFieldCount(2))
		and FluentDataGrid.decode_selection("r1\u(0000)x\u(0000)r2\u(0000)0") == Err(InvalidColumn(AnchorCol, "x"))
		and FluentDataGrid.decode_edit("\u(0000)1\u(0000)v") == Err(EmptyRowKey(Row))
		and FluentDataGrid.decode_edit("r1\u(0000)-1\u(0000)v") == Err(InvalidColumn(Col, "-1"))
}

## Column and sort wire words.
expect {
	columns : List(FluentDataGrid.GridColumn)
	columns = [
		{ key: "item", heading: "Item" },
		{ key: "count", heading: "Counted", width: Fixed(96), align: End, sortable: Bool.True },
		{ key: "note", heading: "Note", width: Weighted(0) },
	]
	FluentDataGrid.encode_columns(columns) == "item\u(001F)auto\u(001F)start\u(001F)fixed\u(001E)count\u(001F)96\u(001F)end\u(001F)sortable\u(001E)note\u(001F)fill:1\u(001F)start\u(001F)fixed"
		and [Unsorted, Ascending("count"), Descending("count")].map(FluentDataGrid.sort_word) == ["", "+count", "-count"]
		and is_printable("F2") == Bool.False
		and is_printable("\u(1F600)")
}

## Light and Dark tokens match `tokens.json` (`subtle.*`, `stroke.divider.default`, `text.*`, `accent.default`, `system.critical`).
expect {
	light = FluentDataGrid.default_light_tokens
	dark = FluentDataGrid.default_dark_tokens
	fmt = FluentTokens.format_rgba
	light_words = [light.bg, light.border, light.header_text, light.header_hover, light.header_pressed, light.gridline, light.row_alt_bg, light.row_hover, light.cell_selected_bg, light.cell_focus_border, light.editor_bg, light.editor_border, light.editor_accent, light.invalid_border, light.invalid_bg, light.text, light.disabled_text].map(fmt)
	dark_words = [dark.border, dark.header_text, dark.header_hover, dark.row_alt_bg, dark.cell_focus_border, dark.editor_bg, dark.editor_border, dark.invalid_border, dark.invalid_bg, dark.text, dark.disabled_text].map(fmt)
	light_words == ["#FFFFFF00", "#0000000F", "#0000009E", "#00000009", "#00000006", "#0000000F", "#00000006", "#00000009", "#00000009", "#005FB8FF", "#FFFFFFFF", "#0000000F", "#005FB8FF", "#C42B1CFF", "#FDE7E9FF", "#000000E4", "#0000005C"]
		and dark_words == ["#FFFFFF15", "#FFFFFFC5", "#FFFFFF0F", "#FFFFFF0A", "#60CDFFFF", "#1E1E1EB3", "#FFFFFF12", "#FF99A4FF", "#442726FF", "#FFFFFFFF", "#FFFFFF5D"]
		and !light.high_contrast
		and !dark.high_contrast
		and light.font_family == "Segoe UI Variable Text"
}

## A custom accent drives the selection outline and editor accent (Dark1 in Light, Light2 in Dark).
expect {
	accent = SystemFacts.rgb(0x10, 0x7C, 0x10)
	palette = FluentTokens.derive_accent_palette(accent)
	light = FluentDataGrid.data_grid_tokens({ ..SystemFacts.default_light, accent })
	dark = FluentDataGrid.data_grid_tokens({ ..SystemFacts.default_dark, accent })
	light.cell_focus_border == palette.dark1
		and light.editor_accent == palette.dark1
		and dark.cell_focus_border == palette.light2
		and dark.editor_accent == palette.light2
}

## Aquatic High Contrast maps every DataGrid token onto its system color slot (`data-grid.md` §4).
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	t = FluentDataGrid.data_grid_tokens({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })
	t.high_contrast
		and t.bg == aquatic.window
		and t.border == aquatic.gray_text
		and t.gridline == aquatic.gray_text
		and t.header_bg == aquatic.window
		and t.header_text == aquatic.window_text
		and t.header_hover == aquatic.highlight
		and t.header_hover_text == aquatic.highlight_text
		and t.row_bg == aquatic.window
		and t.row_alt_bg == aquatic.window
		and t.row_hover == aquatic.highlight
		and t.cell_selected_bg == aquatic.highlight
		and t.cell_selected_text == aquatic.highlight_text
		and t.cell_focus_border == aquatic.highlight_text
		and t.editor_bg == aquatic.button
		and t.editor_border == aquatic.highlight
		and t.editor_accent == aquatic.highlight
		and t.invalid_border == aquatic.window_text
		and t.invalid_text == aquatic.window_text
		and t.text == aquatic.window_text
		and t.disabled_text == aquatic.gray_text
}

## Both DataGrid compositions mount cleanly with every handler, sortable headers and live theme carriers.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ sort: Ascending("count"), edits: 0.U64, status: "" },
				|local| {
					columns : List(FluentDataGrid.GridColumn)
					columns = [
						{ key: "item", heading: "Item", width: Fill },
						{ key: "count", heading: "Counted", width: Fixed(96), align: End, sortable: Bool.True },
					]
					on_edit = local.set_value(|s, _| { ..s, edits: s.edits + 1 })
					on_paste = local.set_value(
						|s, request| match request {
							Ok(r) => { ..s, status: r.text }
							Err(_) => s
						},
					)
					on_select = local.set_value(|s, _| s)
					on_sort = local.set_value(
						|s, key| match s.sort {
							Ascending(current) if current == key => { ..s, sort: Descending(key) }
							_ => { ..s, sort: Ascending(key) }
						},
					)
					rows = Primitive.box({}, [Primitive.text(Engine.const("row"), {})])
					Primitive.box(
						{},
						[
							FluentDataGrid.hosted_data_grid(
								{
									label: Engine.const("Stock counts"),
									columns,
									sort: local.signal().map(|s| s.sort),
									on_edit: Handle(on_edit),
									on_paste: Handle(on_paste),
									on_select: Handle(on_select),
									on_sort: Handle(on_sort),
									visible_rows: 6,
								},
								rows,
							),
							FluentDataGrid.data_grid(
								{
									label: Engine.const("Preview"),
									columns,
									enabled: Engine.const(Bool.False),
									height: Fixed(240),
								},
								Primitive.box({}, []),
								Engine.const(FluentDataGrid.default_dark_tokens),
							),
						],
					)
				},
			),
		),
	)
	bytes > 0
}
