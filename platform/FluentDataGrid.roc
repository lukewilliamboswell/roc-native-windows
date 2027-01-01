import engine.EngineHost
import AdvancedPrimitives
import Effect
import FluentControls
import FluentLayout
import FluentTokens
import Format
import Primitive
import Program
import Signals exposing [Attr, Elem, HandlerOf, Signal]
import SystemFacts
import Tea

## Render and edit a window of rows from a keyed or user-ordered table.
## The controller tracks selection, edits and the visual column order
## used for keyboard navigation, paste and CSV export.
##
## **When to use:** Display large, sortable, filterable, or editable tabular
## datasets inside Signals (`FluentDataGrid.signals_view`) or TEA
## (`FluentDataGrid.tea_view` / `FluentDataGrid.island`).
## **Where to start:** Hold a `FluentDataGrid.GridController` cell in your
## store for `FluentDataGrid.data_grid`, or pass `FluentDataGrid.TeaProps`
## to `FluentDataGrid.tea_view`.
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

	## A validated rectangular paste in mounted view order with a 1-based starting row.
	GridPaste := { first_row : U64, columns : List(Str), rows : List(List(Str)) }

	## Why a rectangular clipboard paste was refused before reaching the app.
	GridPasteError := [Unavailable, Malformed, TooLarge, OutsideGrid, SelectionMismatch, ReadOnlyCell]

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

	## How a column chooses its width (`Auto`, `FitContent`, `Fixed`, `Fill`, or `Weighted`).
	ColumnWidth : [Auto, FitContent, Fixed(U32), Fill, Weighted(U32)]

	## The column whose header shows a sort arrow, and its direction.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Column sticky pinning edge inside a horizontal-scrolling DataGrid.
	ColumnPin : [Unpinned, PinLeft, PinRight]

	## Direction for one term in a `MultiSort`.
	SortDirection : [Asc, Desc]

	## One column in a multi-column sort specification.
	SortTerm : { column : Str, direction : SortDirection }

	## Ordered list of active sort columns (primary sort first).
	MultiSort : List(SortTerm)

	## Gridline border display policy.
	GridLines : [NoGridLines, Horizontal, Vertical, Both]

	## Visual row density scale (`Compact` 28 DIP, `Standard` 32 DIP, `Comfortable` 40 DIP).
	Density : [Compact, Standard, Comfortable]

	## Semantic text/accent tone for report and grid cells.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Presentation style for text cells (plain, tinted pill, or 6-step heat tint).
	CellPresentation : [Plain, Pill, Heat1, Heat2, Heat3, Heat4, Heat5, Heat6]

	## Shared 4-tone validation feedback.
	Feedback : FluentControls.Feedback

	## Font choice for grid cells (`Default` body UI font, system `Monospace`, or
	## a packaged `.ttf`/`.otf` face from the app's assets directory).
	CellFont : [Default, Monospace, PackagedFont(FluentLayout.PackagedFontProps)]

	## Per-column font override (`Inherit` uses the grid's `cell_font`).
	ColumnFont : [Inherit, Default, Monospace, PackagedFont(FluentLayout.PackagedFontProps)]

	## A declared column summary used for pure header/CSV helpers.
	GridColumn := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : ColumnFont ?? Inherit,
		sortable : Bool ?? Bool.False,
	}

	## Resolved Fluent 2 DataGrid colors and font for one theme (Light, Dark, or High Contrast).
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

	## Initial configuration for `GridController.init`.
	GridControllerInit := {
		columns : List(Str) ?? [],
		widths : Dict(Str, F32) ?? Dict.empty(),
		pins : Dict(Str, ColumnPin) ?? Dict.empty(),
		sort : MultiSort ?? [],
		initial_window_count : U64 ?? 32,
		target : Str ?? "",
	}

	## Visual range selected via spec `select-cell-range` or Shift+click.
	SpecCellRange : { first_row : U64, first_col : U64, last_row : U64, last_col : U64 }

	## Opaque controller for a virtualized `Ui.data_grid`. Hold one in
	## an `Signals.cell(Ui.GridController.init({}))` inside your store so every row
	## template keeps its enclosing `Signals.ViewRow(ctx, k)` context directly.
	GridController :: {
		viewport : AdvancedPrimitives.VirtualViewport,
		column_order : List(Str),
		column_widths : Dict(Str, F32),
		column_pins : Dict(Str, ColumnPin),
		sort : MultiSort,
		filters : Dict(Str, Str),
		open_filter : [NoFilterPopover, FilterPopover(Str)],
		selection : GridSelection,
		spec_range : [NoSpecRange, SpecRange(SpecCellRange)],
		selected_rows : Set(Str),
		selected_cells : Set(GridCoord),
		announce_seq : U64,
		editor : EditorState,
		resize_drag : [NoResize, Resizing({ column : Str, start_x : F32, start_width : F32 })],
		find_result : Str,
		target : Str,
	}.{

		## Create a fresh `GridController`.
		init : GridControllerInit -> GridController
		init = |props| GridController.(
			{
				viewport: AdvancedPrimitives.VirtualViewport.init({ initial_count: props.initial_window_count }),
				column_order: props.columns,
				column_widths: props.widths,
				column_pins: props.pins,
				sort: props.sort,
				filters: Dict.empty(),
				open_filter: NoFilterPopover,
				selection: NoCell,
				spec_range: NoSpecRange,
				selected_rows: Set.empty(),
				selected_cells: Set.empty(),
				announce_seq: 0,
				editor: Closed,
				resize_drag: NoResize,
				find_result: "",
				target: props.target,
			},
		)

		## Current `{ start, count }` window passed to `Signals.table_view`
		## with `count: Counted("virtual-count")`.
		window : GridController -> Signals.Window
		window = |GridController.(s)| s.viewport.window()

		## Zero-based logical index of the first mounted row.
		window_start : GridController -> U64
		window_start = |GridController.(s)| s.viewport.window_start()

		## Most recently reported total row count from the virtual scroll viewport.
		total_rows : GridController -> U64
		total_rows = |GridController.(s)| s.viewport.total_rows()

		## Active multi-column sort specification (primary sort first).
		sort_spec : GridController -> MultiSort
		sort_spec = |GridController.(s)| s.sort

		## Primary sort column as a single-column `ColumnSort`.
		primary_sort : GridController -> ColumnSort
		primary_sort = |GridController.(s)| match s.sort.first() {
			Ok({ column, direction: Asc }) => Ascending(column)
			Ok({ column, direction: Desc }) => Descending(column)
			Err(_) => Unsorted
		}

		## Active per-column header filter strings (`col_key -> query`).
		filters : GridController -> Dict(Str, Str)
		filters = |GridController.(s)| s.filters

		## Active header filter string for one column (or `""`).
		filter_for : GridController, Str -> Str
		filter_for = |GridController.(s), col_key| s.filters.get(col_key) ?? ""

		## Which column currently has its header filter popover open, if any.
		open_filter_column : GridController -> [NoFilterPopover, FilterPopover(Str)]
		open_filter_column = |GridController.(s)| s.open_filter

		## Current user-reordered column key sequence.
		column_order : GridController -> List(Str)
		column_order = |GridController.(s)| s.column_order

		## Resolved DIP width for `col_key`, falling back to `default_width`.
		column_width : GridController, Str, F32 -> F32
		column_width = |GridController.(s), col_key, default_width|
			s.column_widths.get(col_key) ?? default_width

		## Resolved sticky pin for `col_key`, falling back to `default_pin`.
		column_pin : GridController, Str, ColumnPin -> ColumnPin
		column_pin = |GridController.(s), col_key, default_pin|
			s.column_pins.get(col_key) ?? default_pin

		## Update the virtual viewport window from a host `viewport-window` event.
		apply_viewport : GridController, AdvancedPrimitives.ViewportWindowEvent -> GridController
		apply_viewport = |GridController.(s), ev| GridController.({ ..s, viewport: s.viewport.apply_event(ev) })

		## Toggle sorting on `col_key`. When `extend` is `Bool.False`, replaces
		## the sort with `Asc -> Desc -> Unsorted`; when `Bool.True` (`Shift+Click`),
		## appends or cycles `col_key` inside the multi-column sort list.
		toggle_sort : GridController, Str, Bool -> GridController
		toggle_sort = |GridController.(s), col_key, extend| {
			next_sort =
				if !extend {
					match s.sort {
						[{ column, direction: Asc }] if column == col_key => [{ column: col_key, direction: Desc }]
						[{ column, direction: Desc }] if column == col_key => []
						_ => [{ column: col_key, direction: Asc }]
					}
				} else {
					existing = s.sort.find_first_index(|term| term.column == col_key)
					match existing {
						Err(_) => s.sort.append({ column: col_key, direction: Asc })
						Ok(idx) =>
							match s.sort.get(idx) {
								Ok({ direction: Asc, .. }) => s.sort.set(idx, { column: col_key, direction: Desc }) ?? s.sort
								Ok({ direction: Desc, .. }) => drop_at_index(s.sort, idx)
								Err(_) => s.sort
							}
					}
				}
			GridController.({ ..s, sort: next_sort })
		}

		## Set an explicit DIP width for `col_key`, clamped to `>= min_width`.
		resize_column : GridController, Str, F32, F32 -> GridController
		resize_column = |GridController.(s), col_key, width, min_width| {
			clamped = width.max(min_width.max(min_column_width))
			GridController.({ ..s, column_widths: s.column_widths.insert(col_key, clamped) })
		}

		## Clear a user-resized width override for `col_key`, reverting to its declared width.
		reset_column_width : GridController, Str -> GridController
		reset_column_width = |GridController.(s), col_key|
			GridController.({ ..s, column_widths: s.column_widths.remove(col_key) })

		## Reorder `source_key` relative to `target_key` using a drop placement.
		move_column : GridController, List(Str), Str, Str, AdvancedPrimitives.DropPlacement -> GridController
		move_column = |GridController.(s), declared_keys, source_key, target_key, placement| {
			base = effective_key_order(s.column_order, declared_keys)
			next_order = reorder_key_list(base, source_key, target_key, placement)
			if next_order == base {
				return GridController.(s)
			}
			remap = |coord| {
				key = base.get(coord.col) ?? crash "GridController.move_column: unknown column"
				col = next_order.find_first_index(|k| k == key) ?? crash "GridController.move_column: lost column"
				{ ..coord, col }
			}
			next_selection = match s.selection {
				NoCell => NoCell
				Range({ anchor, active }) => Range({ anchor: remap(anchor), active: remap(active) })
			}
			editor = match s.editor {
				Closed => Closed
				Open(ed) => Open({ ..ed, coord: remap(ed.coord) })
			}
			GridController.(
				{
					..s,
					column_order: next_order,
					selection: next_selection,
					editor,
					selected_cells: Set.from_list(s.selected_cells.to_list().map(remap)),
					spec_range: NoSpecRange,
				},
			)
		}

		## Set or override sticky pinning (`Unpinned`, `PinLeft`, `PinRight`) for `col_key`.
		set_pin : GridController, Str, ColumnPin -> GridController
		set_pin = |GridController.(s), col_key, pin|
			GridController.({ ..s, column_pins: s.column_pins.insert(col_key, pin) })

		## Update or clear a column's header filter text.
		set_filter : GridController, Str, Str -> GridController
		set_filter = |GridController.(s), col_key, text| {
			next_filters =
				if text.is_empty() {
					s.filters.remove(col_key)
				} else {
					s.filters.insert(col_key, text)
				}
			GridController.({ ..s, filters: next_filters })
		}

		## Toggle a column's header filter popover open/closed.
		toggle_filter_popover : GridController, Str -> GridController
		toggle_filter_popover = |GridController.(s), col_key| {
			next = match s.open_filter {
				FilterPopover(open_col) if open_col == col_key => NoFilterPopover
				_ => FilterPopover(col_key)
			}
			GridController.({ ..s, open_filter: next })
		}

		## Close any open header filter popover.
		close_filter_popover : GridController -> GridController
		close_filter_popover = |GridController.(s)| GridController.({ ..s, open_filter: NoFilterPopover })

		## Move keyboard focus cursor to `coord` without overwriting any
		## multi-cell UIA selection set. Preserves an open editor on `coord`.
		focus_active_cell : GridController, GridCoord -> GridController
		focus_active_cell = |GridController.(s), coord| {
			next_editor = match s.editor {
				Open(ed) if ed.coord == coord => Open(ed)
				_ => Closed
			}
			GridController.(
				{
					..s,
					selection: Range({ anchor: coord, active: coord }),
					spec_range: NoSpecRange,
					editor: next_editor,
				},
			)
		}

		## Activate one cell and close any open inline editor on a different cell.
		## Preserves an already-open editor when re-activating the same `coord`.
		set_active_cell : GridController, GridCoord -> GridController
		set_active_cell = |GridController.(s), coord| {
			next_editor = match s.editor {
				Open(ed) if ed.coord == coord => Open(ed)
				_ => Closed
			}
			GridController.(
				{
					..s,
					selection: Range({ anchor: coord, active: coord }),
					spec_range: NoSpecRange,
					selected_cells: Set.single(coord),
					editor: next_editor,
				},
			)
		}

		## Replace the cell-level UIA selection with `coord`.
		select_cell_only : GridController, GridCoord -> GridController
		select_cell_only = |GridController.(s), coord|
			GridController.(
				{
					..s,
					selection: Range({ anchor: coord, active: coord }),
					spec_range: NoSpecRange,
					selected_cells: Set.single(coord),
					editor: Closed,
				},
			)

		## Add `coord` to the cell-level UIA selection set.
		add_cell_selection : GridController, GridCoord -> GridController
		add_cell_selection = |GridController.(s), coord|
			GridController.(
				{
					..s,
					selected_cells: s.selected_cells.insert(coord),
				},
			)

		## Remove `coord` from the cell-level UIA selection set.
		remove_cell_selection : GridController, GridCoord -> GridController
		remove_cell_selection = |GridController.(s), coord|
			GridController.(
				{
					..s,
					selected_cells: s.selected_cells.remove(coord),
				},
			)

		## True if `(row_key, col)` is currently selected for cell-level UIA `SelectionItemPattern`.
		is_cell_selected : GridController, Str, U64 -> Bool
		is_cell_selected = |GridController.(s), row_key, col|
			s.selected_cells.contains({ row_key, col })

		## Bump the monotonic sequence used for cell validation UIA notifications.
		bump_announce : GridController -> GridController
		bump_announce = |GridController.(s)|
			GridController.({ ..s, announce_seq: s.announce_seq + 1 })

		## Monotonic sequence used for cell validation UIA notifications.
		announce_seq : GridController -> U64
		announce_seq = |GridController.(s)| s.announce_seq

		## Select a rectangular range between `anchor` and `active` and close any open editor.
		set_selection_range : GridController, GridCoord, GridCoord -> GridController
		set_selection_range = |GridController.(s), anchor, active|
			GridController.(
				{
					..s,
					selection: Range({ anchor, active }),
					spec_range: NoSpecRange,
					editor: Closed,
				},
			)

		## Record a visual rectangular selection (from `select-cell-range`).
		select_spec_range : GridController, U64, U64, U64, U64 -> GridController
		select_spec_range = |GridController.(s), r0, c0, r1, c1|
			GridController.(
				{
					..s,
					spec_range: SpecRange({
						first_row: r0.min(r1),
						first_col: c0.min(c1),
						last_row: r0.max(r1),
						last_col: c0.max(c1),
					}),
					editor: Closed,
				},
			)

		## Replace the row-level UIA selection with `row_key`.
		select_row : GridController, Str -> GridController
		select_row = |GridController.(s), row_key|
			GridController.({ ..s, selected_rows: Set.single(row_key) })

		## Add or remove `row_key` in the row-level UIA selection set.
		set_row_selected : GridController, Str, Bool -> GridController
		set_row_selected = |GridController.(s), row_key, chosen| {
			next = if (chosen) s.selected_rows.insert(row_key) else s.selected_rows.remove(row_key)
			GridController.({ ..s, selected_rows: next })
		}

		## Open the inline cell editor for `coord` starting from `original` text.
		open_editor : GridController, GridCoord, Str -> GridController
		open_editor = |GridController.(s), coord, original|
			GridController.(
				{
					..s,
					selection: Range({ anchor: coord, active: coord }),
					spec_range: NoSpecRange,
					editor: Open({ coord, draft: original, original }),
				},
			)

		## Update the open inline editor's draft text.
		set_draft : GridController, Str -> GridController
		set_draft = |GridController.(s), draft| match s.editor {
			Closed => GridController.(s)
			Open(open) => GridController.({ ..s, editor: Open({ ..open, draft }) })
		}

		## Close any open inline cell editor while keeping the active cell focused.
		close_edit : GridController -> GridController
		close_edit = |GridController.(s)| GridController.({ ..s, editor: Closed })

		## Begin a column resize pointer drag.
		begin_resize : GridController, Str, F64, F32 -> GridController
		begin_resize = |GridController.(s), column, start_x, start_width|
			GridController.({ ..s, resize_drag: Resizing({ column, start_x: start_x.to_f32_wrap(), start_width }) })

		## Update a live column resize drag with current pointer X.
		update_resize : GridController, F64, F32 -> GridController
		update_resize = |GridController.(s), current_x, min_width| match s.resize_drag {
			NoResize => GridController.(s)
			Resizing({ column, start_x, start_width }) => {
				next_w = (start_width + (current_x.to_f32_wrap() - start_x)).max(min_width.max(min_column_width))
				GridController.({ ..s, column_widths: s.column_widths.insert(column, next_w) })
			}
		}

		## Finish a column resize pointer drag.
		end_resize : GridController -> GridController
		end_resize = |GridController.(s)| GridController.({ ..s, resize_drag: NoResize })

		## Active cell coordinate, if any.
		active_cell : GridController -> [NoActive, Active(GridCoord)]
		active_cell = |GridController.(s)| match s.selection {
			NoCell => NoActive
			Range({ active, .. }) => Active(active)
		}

		## Current cell selection state.
		selection : GridController -> GridSelection
		selection = |GridController.(s)| s.selection

		## Current inline editor state.
		editor_state : GridController -> EditorState
		editor_state = |GridController.(s)| s.editor

		## Row keys selected for UIA `ISelectionItemProvider`.
		selected_rows : GridController -> Set(Str)
		selected_rows = |GridController.(s)| s.selected_rows

		## Save the encoded result of an off-screen row lookup for UI Automation.
		set_find_result : GridController, Str -> GridController
		set_find_result = |GridController.(s), res| GridController.({ ..s, find_result: res })

		## Read the last encoded row lookup result for UI Automation.
		find_result : GridController -> Str
		find_result = |GridController.(s)| s.find_result

		## Scroll target name for `Advanced.Primitives.scroll_to_index`.
		target : GridController -> Str
		target = |GridController.(s)| s.target

		## Equality predicate for `Signals.Signal` pruning.
		is_eq : GridController, GridController -> Bool
		is_eq = |GridController.(a), GridController.(b)|
			a.viewport == b.viewport
				and a.column_order == b.column_order
				and a.column_widths == b.column_widths
				and a.column_pins == b.column_pins
				and a.sort == b.sort
				and a.filters == b.filters
				and a.open_filter == b.open_filter
				and a.selection == b.selection
				and a.spec_range == b.spec_range
				and a.selected_rows == b.selected_rows
				and a.selected_cells == b.selected_cells
				and a.announce_seq == b.announce_seq
				and a.editor == b.editor
				and a.resize_drag == b.resize_drag
				and a.find_result == b.find_result
				and a.target == b.target
	}

	## Configuration for a fast text cell inside `GridColumnDef`.
	TextCellProps(ctx, k, v) := {
		value : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Signal(Signals.ViewRow(ctx, k), Str)),
		tone : [DefaultTone, Tone((Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Signal(Signals.ViewRow(ctx, k), SemanticTone)))] ?? DefaultTone,
		presentation : [DefaultPresentation, Presentation((Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Signal(Signals.ViewRow(ctx, k), CellPresentation)))] ?? DefaultPresentation,
		feedback : [NoFeedback, Feedback((Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Signal(Signals.ViewRow(ctx, k), Feedback)))] ?? NoFeedback,
	}

	## Cell renderer: either a fast flat `TextCell` or an arbitrary `CustomCell`
	## (`Elem(Signals.ViewRow(ctx, k))`, e.g. inline pills, `Charts.sparkline`, or
	## `Forms.number_box`).
	CellRenderer(ctx, k, v) : [
		TextCell(TextCellProps(ctx, k, v)),
		CustomCell((Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Elem(Signals.ViewRow(ctx, k)))),
	]

	## Inline text editor configuration for `ColumnEditor.TextEditor`.
	TextEditorProps(ctx, k, v) := {
		on_commit : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Str)),
		placeholder : Str ?? "",
	}

	## Inline numeric editor configuration for `ColumnEditor.NumberEditor`.
	NumberEditorProps(ctx, k, v) := {
		min : F64 ?? -1000000000.0,
		max : F64 ?? 1000000000.0,
		step : F64 ?? 1.0,
		on_commit : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Try(F64, [InvalidNumber(Str), OutOfRange(F64)]))),
	}

	## Inline choice editor configuration for `ColumnEditor.ChoiceEditor`.
	ChoiceEditorProps(ctx, k, v) := {
		options : List({ key : Str, label : Str }),
		on_commit : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Str)),
	}

	## Inline date editor configuration for `ColumnEditor.DateEditor`.
	DateEditorProps(ctx, k, v) := {
		on_commit : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Str)),
		placeholder : Str ?? "YYYY-MM-DD",
	}

	## Inline boolean toggle editor configuration for `ColumnEditor.ToggleEditor`.
	ToggleEditorProps(ctx, k, v) := {
		checked : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Signal(Signals.ViewRow(ctx, k), Bool)),
		on_toggle : (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Bool)),
	}

	## Typed inline editor mounted directly inside a cell when the user opens
	## editing via double-click, `F2`, `Enter`, or UIA `SetValue`.
	ColumnEditor(ctx, k, v) : [
		ReadOnly,
		TextEditor(TextEditorProps(ctx, k, v)),
		NumberEditor(NumberEditorProps(ctx, k, v)),
		ChoiceEditor(ChoiceEditorProps(ctx, k, v)),
		DateEditor(DateEditorProps(ctx, k, v)),
		ToggleEditor(ToggleEditorProps(ctx, k, v)),
		CustomEditor((Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v), HandlerOf(Signals.ViewRow(ctx, k), {}) -> Elem(Signals.ViewRow(ctx, k)))),
	]

	## Full declaration of one column in a virtualized `Ui.data_grid`.
	GridColumnDef(ctx, k, v) := {
		key : Str,

		## Header and accessible label. The column key stays stable as this changes.
		heading : Signal(ctx, Str),
		width : ColumnWidth ?? Fixed(140),
		min_width : F32 ?? 48.0,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : ColumnFont ?? Inherit,
		sortable : Bool ?? Bool.False,
		resizable : Bool ?? Bool.True,
		reorderable : Bool ?? Bool.False,
		filterable : Bool ?? Bool.False,
		pin : ColumnPin ?? Unpinned,
		cell : CellRenderer(ctx, k, v),
		editor : ColumnEditor(ctx, k, v) ?? ReadOnly,
		summary : [NoSummary, Summary(Signal(ctx, Str))] ?? NoSummary,
	}

	## Off-screen row lookup result returned to UIA `IItemContainerProvider::FindItemByProperty`.
	FindRowMatch : { row_index : U64, row_key : Str, name : Str }

	## Keyed table source backed by `Signals.table_view` (counted when virtualized).
	TableSourceProps(st, ctx, q, k, v, s) := {
		table : Signals.Cell(st, Signals.Table(k, v)),
		query : Signal(ctx, q),
		plan : (q -> Signals.QueryPlan(k, v, s)),
		row_key : (k -> Str),
		row_name : [FromFirstCell, RowName((k, v -> Str))] ?? FromFirstCell,
		window_override : [VirtualWindow, FixedWindow(Signal(ctx, Signals.Window))] ?? VirtualWindow,
		find_row : [NoFind, FindRow((q, Str, Str -> Try(FindRowMatch, [NotFound])))] ?? NoFind,
	}

	## User-ordered table source backed by `Signals.ordered_view_where` (counted when virtualized),
	## with optional row drag-and-drop reorder support.
	OrderedSourceProps(st, ctx, q, k, v) := {
		table : Signals.Cell(st, Signals.OrderedTable(k, v)),
		query : Signal(ctx, q),
		keep : (q -> (k, v -> Bool)),
		row_key : (k -> Str),
		row_name : [FromFirstCell, RowName((k, v -> Str))] ?? FromFirstCell,
		window_override : [VirtualWindow, FixedWindow(Signal(ctx, Signals.Window))] ?? VirtualWindow,
		on_row_reorder : [Ignore, Handle(HandlerOf(ctx, { source : Str, target : Str, placement : AdvancedPrimitives.DropPlacement }))] ?? Ignore,
		find_row : [NoFind, FindRow((q, Str, Str -> Try(FindRowMatch, [NotFound])))] ?? NoFind,
	}

	## Incremental data source for `Ui.data_grid`.
	GridSource(st, ctx, q, k, v, s) : [
		TableSource(TableSourceProps(st, ctx, q, k, v, s)),
		OrderedSource(OrderedSourceProps(st, ctx, q, k, v)),
	]

	## Props for `GridSelectionMode.CellRange`.
	CellRangeSelectionProps(ctx) := {
		on_paste : [Ignore, Handle(HandlerOf(ctx, Try(GridPaste, GridPasteError)))] ?? Ignore,
	}

	## Props for `GridSelectionMode.SingleRow`.
	SingleRowSelectionProps(ctx) := {
		selected : Signal(ctx, FluentControls.Selection),
		on_select : HandlerOf(ctx, FluentControls.Selection),
	}

	## Props for `GridSelectionMode.MultiRow` (O(1) checkbox selection via `Signals.keyed_table`).
	MultiRowSelectionProps(st, ctx, k) := {
		selected : Signals.Cell(st, Signals.Table(k, {})),
		on_toggle : HandlerOf(ctx, k),

		## Receives True to select the entire source and False when every source row is already selected.
		on_toggle_all : [Ignore, Handle(HandlerOf(ctx, Bool))] ?? Ignore,
	}

	## Selection mode for a pure-Roc `Ui.data_grid`.
	GridSelectionMode(st, ctx, k) : [
		NoSelection,
		SingleRow(SingleRowSelectionProps(ctx)),
		MultiRow(MultiRowSelectionProps(st, ctx, k)),
		CellRange(CellRangeSelectionProps(ctx)),
	]

	## Configure the data source, columns and interactions for `Ui.data_grid`.
	DataGridProps(st, ctx, q, k, v, s) := {
		## A stable, nonempty ID unique within this window. It scopes row and cell identities and drag operations.
		id : Str,
		label : Signal(ctx, Str),
		controller : Signals.Cell(st, GridController),
		source : GridSource(st, ctx, q, k, v, s),
		columns : List(GridColumnDef(ctx, k, v)),
		selection : GridSelectionMode(st, ctx, k) ?? NoSelection,
		enabled : [AlwaysEnabled, Enabled(Signal(ctx, Bool))] ?? AlwaysEnabled,
		height : FluentControls.ControlHeight ?? AutoRows,
		visible_rows : U32 ?? 8,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		grid_lines : GridLines ?? Horizontal,
		row_striping : Bool ?? Bool.False,
		resizable_columns : Bool ?? Bool.True,
		reorderable_columns : Bool ?? Bool.False,
		sort : [ControllerSort, ExternalSort(Signal(ctx, ColumnSort))] ?? ControllerSort,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		label_visibility : [Visible, Hidden] ?? Visible,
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

	## Row height in logical DIPs for a `Density`.
	row_height_dip : Density -> F32
	row_height_dip = |density| match density {
		Compact => 28.0
		Standard => 32.0
		Comfortable => 40.0
	}

	# --- CSV export routed through Format.csv_table ---

	## Export visible column headers and stringified rows as RFC 4180 CSV via
	## `Format.csv_table`, honoring the controller's active column order.
	export_csv : GridController, List({ key : Str, heading : Str }), List(List(Str)), Format.CsvProps -> Str
	export_csv = |controller, columns, rows, csv_props| {
		declared_keys = fresh_map(columns, |c| c.key)
		order = effective_key_order(controller.column_order(), declared_keys)
		indices = order.fold(
			[],
			|acc, key| match columns.find_first_index(|c| c.key == key) {
				Ok(idx) => acc.append(idx)
				Err(_) => acc
			},
		)
		headers = indices.fold(
			[],
			|acc, idx| match columns.get(idx) {
				Ok(col) => acc.append(col.heading)
				Err(_) => acc
			},
		)
		projected_rows = rows.map(
			|row| indices.fold(
				[],
				|acc, idx| acc.append(row.get(idx) ?? ""),
			),
		)
		Format.csv_table(headers, projected_rows, csv_props)
	}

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

	## Move the active cell (`navigate`).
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

	## Open the in-place editor (`openEditor`).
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

	## Commit the open editor (Enter): close it and emit the draft as an edit intent.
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

	## Cancel the open editor (Escape or focus departure).
	cancel_edit : GridState -> Try(GridState, [NoEditor])
	cancel_edit = |state| match state.editor {
		Closed => Err(NoEditor)
		Open(_) => Ok({ ..state, editor: Closed })
	}

	## Reconcile the state with the next mounted model.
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

	## Map a key-down event to a grid motion.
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

	## Advance the grid for one key-down event.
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

	## Parse clipboard text into a rectangular matrix.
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

	## Validate clipboard text against the grid and plan an atomic rectangular paste.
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

	## Apply an accepted paste plan to a model.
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

	## Format the selected rectangle as TSV (`\t` between cells, `\r\n` between rows).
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

	## Encode a selection for the `select` event.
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

	## Encode an edit for the `edit` event.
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

	## Encode a paste intent for the `paste` event.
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
	data_grid_tokens = |facts| from_fluent_tokens(FluentTokens.derive(facts))

	## Default Windows 11 Light DataGrid tokens.
	default_light_tokens : DataGridTokens
	default_light_tokens = data_grid_tokens(SystemFacts.default_light)

	## Default Windows 11 Dark DataGrid tokens.
	default_dark_tokens : DataGridTokens
	default_dark_tokens = data_grid_tokens(SystemFacts.default_dark)

	# --- Wire words ---

	## Encode a column width as a `list-width` word.
	column_width_word : ColumnWidth -> Str
	column_width_word = |width| match width {
		Auto => "auto"
		FitContent => "fit-content"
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

	## Encode declared columns for diagnostic / test assertions.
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

	## Alias for [FluentDataGrid.data_grid] matching the `*.signals_view` convention across widgets.
	signals_view : DataGridProps(st, ctx, q, k, v, s) -> Elem(ctx)
		where [
			ctx.store : () -> Signals.Reach(ctx, st),
			k.is_eq : k, k -> Bool,
			k.to_hash : k, Hasher -> Hasher,
			q.is_eq : q, q -> Bool,
			s.order_relative_to : s, s -> [Before, Same, After],
		]
	signals_view = data_grid

	## Mount the visible rows and six extra rows on each side. Use one controller
	## per grid and give it a stable ID unique within the window.
	data_grid : DataGridProps(st, ctx, q, k, v, s) -> Elem(ctx)
		where [
			ctx.store : () -> Signals.Reach(ctx, st),
			k.is_eq : k, k -> Bool,
			k.to_hash : k, Hasher -> Hasher,
			q.is_eq : q, q -> Bool,
			s.order_relative_to : s, s -> [Before, Same, After],
		]
	data_grid = |props| {
		ctrl_sig = props.controller.signal()
		row_h = row_height_dip(props.density)
		has_multi_checkbox = match props.selection {
			MultiRow(_) => Bool.True
			_ => Bool.False
		}
		declared_keys = fresh_map(props.columns, |col| col.key)
		if Set.from_list(declared_keys).len() != declared_keys.len() {
			crash "Ui.data_grid: column keys must be unique"
		}
		col_meta = fresh_map(
			props.columns,
			|col| {
				key: col.key,
				width: col.width,
				min_width: col.min_width,
				editable: is_column_editable(col.editor),
			},
		)
		total_cols = props.columns.len() + (if (has_multi_checkbox) 1 else 0)
		tracks_sig = ctrl_sig.map(|ctrl| compute_grid_tracks_str(ctrl, col_meta, has_multi_checkbox))
		sort_word_sig = match props.sort {
			ControllerSort => ctrl_sig.map(|ctrl| FluentDataGrid.sort_word(ctrl.primary_sort()))
			ExternalSort(sig) => sig.map(FluentDataGrid.sort_word)
		}
		grid_id = grid_namespace(props.id)
		dnd_channel = "grid-col-${grid_id}"
		multi_selectable = match props.selection {
			MultiRow(_) | CellRange(_) => Bool.True
			NoSelection | SingleRow(_) => Bool.False
		}

		# Build sticky header row inside virtual_scroll so horizontal scroll moves headers + body in lockstep.
		header_cells = build_header_cells(props, ctrl_sig, declared_keys, dnd_channel, has_multi_checkbox)
		header_row = Signals.element(
			"prim-box",
			[
				Signals.attr("layout-display", "grid"),
				Signals.attr_s("layout-grid-tracks", tracks_sig),
				Signals.attr("layout-h", header_height.to_str()),
				Signals.attr("layout-w", "100%"),
				Signals.attr("layout-sticky", "top"),
				Signals.attr("fill", "@grid.header.bg"),
				Signals.attr("border-color", "@grid.line"),
				Signals.attr("border-width", "0,0,1,0"),
				Signals.attr("a11y-role", "header"),
				Signals.attr("spec-kind", "grid-header-row"),
			],
			header_cells,
		)

		# Optional sticky bottom summary footer whenever any column declares a summary signal.
		has_summary = props.columns.any(
			|col| match col.summary {
				Summary(_) => Bool.True
				NoSummary => Bool.False
			},
		)
		footer_elems =
			if has_summary {
				[build_summary_row(props, ctrl_sig, tracks_sig, has_multi_checkbox)]
			} else {
				[]
			}

		# Incremental keyed selection reader for MultiRow checkbox column (O(1) per toggle!).
		multi_sel = match props.selection {
			MultiRow({ selected, .. }) =>
				HasMulti(Signals.keyed_table(selected, |held| held.is_ok()))
			_ => NoMulti
		}

		visible_row_keys_sig : Signal(ctx, List(Str))
		visible_row_keys_sig = match props.source {
			TableSource(src) =>
				{ tbl: src.table.signal(), q: src.query }.Signals.Signal.map(
					|{ tbl, q }| {
						plan = (src.plan)(q)
						var $kept = []
						for entry in tbl.to_list() {
							if (plan.keep)(entry.key, entry.row) {
								$kept = $kept.append({ rk: (src.row_key)(entry.key), sort: (plan.sort)(entry.key, entry.row) })
							}
						}
						sorted = $kept.sort_with(|a, b| a.sort.order_relative_to(b.sort))
						fresh_map(sorted, |item| item.rk)
					},
				)
			OrderedSource(src) =>
				{ tbl: src.table.signal(), q: src.query }.Signals.Signal.map(
					|{ tbl, q }| {
						keep = (src.keep)(q)
						tbl.fold(
							[],
							|acc, k, v| if (keep(k, v)) acc.append((src.row_key)(k)) else acc,
						)
					},
				)
		}

		# Build virtualized rows from either TableSource or OrderedSource.
		row_builder = |{ row_key_fn, row_name_opt, on_row_reorder_opt }|
			|key, row| build_grid_row(
				props,
				{
					key,
					row,
					row_key_fn,
					row_name_opt,
					on_row_reorder_opt,
					tracks_sig,
					visible_row_keys_sig,
					row_h,
					grid_id,
					has_multi_checkbox,
					multi_sel,
				},
			)

		rows_elem = match props.source {
			TableSource(src) =>
				match src.window_override {
					VirtualWindow =>
						Signals.table_view(
							src.table,
							{ query: src.query, plan: src.plan, window: ctrl_sig.map(|ctrl| ctrl.window()), count: Counted("virtual-count") },
							row_builder({ row_key_fn: src.row_key, row_name_opt: src.row_name, on_row_reorder_opt: Ignore }),
						)
					FixedWindow(sig) =>
						Signals.table_view(
							src.table,
							{ query: src.query, plan: src.plan, window: sig },
							row_builder({ row_key_fn: src.row_key, row_name_opt: src.row_name, on_row_reorder_opt: Ignore }),
						)
				}
			OrderedSource(src) =>
				match src.window_override {
					VirtualWindow =>
						Signals.ordered_view_where(
							src.table,
							{ query: src.query, keep: src.keep, window: ctrl_sig.map(|ctrl| ctrl.window()), count: Counted("virtual-count") },
							row_builder({ row_key_fn: src.row_key, row_name_opt: src.row_name, on_row_reorder_opt: src.on_row_reorder }),
						)
					FixedWindow(sig) =>
						Signals.ordered_view_where(
							src.table,
							{ query: src.query, keep: src.keep, window: sig },
							row_builder({ row_key_fn: src.row_key, row_name_opt: src.row_name, on_row_reorder_opt: src.on_row_reorder }),
						)
				}
		}

		scroll_height_layout = match props.height {
			Fill => Primitive.Layout.{ grow: 1.0, min_h: Px(0.0), w: Pct(100.0) }
			Fixed(px) => Primitive.Layout.{ h: Px(px.max(64).to_f32()), w: Pct(100.0) }
			AutoRows => {
				footer_h = if (has_summary) row_h else 0.0
				# Reserve border (2 DIP) + horizontal scrollbar gutter (12 DIP for `axis: Both, scrollbar: Gutter`)
				# so every visible row and the sticky bottom summary footer render completely unobscured.
				body_h = props.visible_rows.max(1).to_f32() * row_h + header_height + footer_h + 14.0
				Primitive.Layout.{ h: Px(body_h), w: Pct(100.0) }
			}
		}

		window_start_sig = match props.source {
			TableSource({ window_override: FixedWindow(_), .. }) => Signals.const(0.U64)
			OrderedSource({ window_override: FixedWindow(_), .. }) => Signals.const(0.U64)
			_ => ctrl_sig.map(|ctrl| ctrl.window_start())
		}

		on_window = Signals.handle(
			|res| match res {
				Ok(ev) => [props.controller.update(|ctrl| ctrl.apply_viewport(ev))]
				Err(_) => []
			},
		)

		viewport_elem = AdvancedPrimitives.virtual_scroll(
			{
				target: "",
				axis: Both,
				scrollbar: Gutter,
				row_height: Signals.const(row_h),
				window_start: window_start_sig,
				overscan: 6,
				total_count: FromCountedChild,
				layout: scroll_height_layout,
				paint: {
					fill: Token(GridBg),
					border: Token(GridBorder),
					border_width: Uniform(1.0),
					radius: 6.0,
					overflow: Clip,
				},
				on_window,
				extra_attrs: [
					Signals.attr("layout-grid-sync", "true"),
					Signals.attr_presence(
						"scroll-target",
						ctrl_sig.map(|ctrl| if (ctrl.target().is_empty()) Absent else Present(ctrl.target())),
					),
				],
			},
			[header_row, rows_elem].concat(footer_elems),
		)

		root_layout = match props.height {
			Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
			AutoRows | Fixed(_) => Primitive.Layout.{ dir: Column, w: Pct(100.0), min_w: Px(0.0) }
		}

		# Root event handlers: a11y-find (off-screen UIA FindItemByProperty), spec-select-range, grid-paste.
		find_handler = build_find_handler(props.controller, props.source, grid_id)
		spec_range_handler = Signals.on(
			"spec-select-range",
			Signals.handle_by(
				ctrl_sig,
				|current, payload| match decode_spec_range(payload, effective_key_order(current.column_order(), declared_keys)) {
					Ok(r) => [props.controller.update(|ctrl| ctrl.select_spec_range(r.first_row, r.first_col, r.last_row, r.last_col))]
					Err(_) => []
				},
			),
		)
		enabled_sig = grid_enabled_signal(props.enabled)
		paste_attrs = match props.selection {
			CellRange({ on_paste: Handle(handler) }) => [
				Signals.on(
					"grid-paste",
					handler.from_payload_by(
						{ ctrl: ctrl_sig, enabled: enabled_sig }.Signals.Signal,
						|{ ctrl, enabled }, payload| decode_and_validate_paste(ctrl, enabled, col_meta, payload),
					),
				),
			]
			_ => []
		}

		var $root_attrs = Primitive.static_layout_attrs(root_layout)
		$root_attrs = $root_attrs.concat([
			Signals.attr("spec-kind", "data-grid"),
			Signals.attr("density", grid_density_word(props.density)),
			Signals.attr_s("spec-label", props.label),
			Signals.attr_s("spec-sort", sort_word_sig),
			Signals.attr("label-visibility", if (props.label_visibility == Visible) "visible" else "hidden"),
			Signals.attr("a11y-role", "grid"),
			Signals.attr_presence("a11y-name", props.label.map(|name| if (name.is_empty()) Absent else Present(name))),
			Signals.attr("a11y-col-count", total_cols.to_str()),
			Signals.attr_presence("a11y-disabled", enabled_sig.map(|on| if (on) Absent else Present("true"))),
			Signals.attr_presence("a11y-find-result", ctrl_sig.map(|ctrl| if (ctrl.find_result().is_empty()) Absent else Present(ctrl.find_result()))),
			find_handler,
			spec_range_handler,
		])
		if multi_selectable {
			$root_attrs = $root_attrs.append(Signals.attr("a11y-multiselectable", "true"))
		}
		$root_attrs = $root_attrs.concat(paste_attrs).concat(props.extra_attrs)

		Signals.element("prim-box", $root_attrs, [viewport_elem])
	}

	## One cell value inside a [TeaRow].
	TeaCell := {
		text : Str,
		tone : SemanticTone ?? Primary,
		presentation : CellPresentation ?? Plain,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## One data row passed to [FluentDataGrid.tea_view] / [FluentDataGrid.island].
	TeaRow := {
		key : Str,
		cells : List(TeaCell),
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Declarative column definition for [FluentDataGrid.tea_view] / [FluentDataGrid.island].
	TeaColumn := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Fixed(140),
		min_width : F32 ?? 48.0,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : ColumnFont ?? Inherit,
		sortable : Bool ?? Bool.False,
		resizable : Bool ?? Bool.True,
		reorderable : Bool ?? Bool.False,
		editable : Bool ?? Bool.False,
		placeholder : Str ?? "",
		pin : ColumnPin ?? Unpinned,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Selection behavior for [FluentDataGrid.tea_view] / [FluentDataGrid.island].
	TeaSelectionMode : [NoSelection, SingleRow, MultiRow, CellRange]

	## Events emitted by [FluentDataGrid.tea_view] / [FluentDataGrid.island] back to TEA.
	TeaEvent : [
		RowSelected(FluentControls.Selection),
		RowToggled(Str),
		AllRowsToggled(Bool),
		CellCommitted({ row_key : Str, col_key : Str, value : Str }),
		ColumnPressed(Str),
		SortChanged(ColumnSort),
	]

	## `Wire.Sendable` props payload accepted by [FluentDataGrid.island].
	IslandProps : {
		id : Str,
		label : Str,
		columns : List(TeaColumn),
		rows : List(TeaRow),
		selection_mode : TeaSelectionMode,
		selected_row : FluentControls.Selection,
		selected_rows : List(Str),
		enabled : Bool,
		height : [AutoRows, Fixed(U32), Fill],
		visible_rows : U32,
		density : Density,
		cell_font : CellFont,
		grid_lines : GridLines,
		row_striping : Bool,
		resizable_columns : Bool,
		reorderable_columns : Bool,
		external_sort : [ControllerSort, ExternalSort(ColumnSort)],
		label_visibility : [Visible, Hidden],
		track_events : Bool,
	}

	## Configuration for embedding a virtualized DataGrid inside TEA via [FluentDataGrid.tea_view].
	TeaProps(msg) := {
		key : Str ?? "data-grid",
		id : Str,
		label : Str,
		columns : List(TeaColumn),
		rows : List(TeaRow),
		selection_mode : TeaSelectionMode ?? NoSelection,
		selected_row : FluentControls.Selection ?? NoSelection,
		selected_rows : Set(Str) ?? Set.empty(),
		enabled : Bool ?? Bool.True,
		height : FluentControls.ControlHeight ?? AutoRows,
		visible_rows : U32 ?? 8,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		grid_lines : GridLines ?? Horizontal,
		row_striping : Bool ?? Bool.False,
		resizable_columns : Bool ?? Bool.True,
		reorderable_columns : Bool ?? Bool.False,
		external_sort : [ControllerSort, ExternalSort(ColumnSort)] ?? ControllerSort,
		label_visibility : [Visible, Hidden] ?? Visible,
		on_event : [Ignore, Handle(TeaEvent -> msg)] ?? Ignore,
	}

	## Live Signals-inside-TEA island wrapping [GridController], `VirtualViewport`,
	## and `Signals.table_view` inside a typed `Tea.Island`.
	island : Tea.Island(IslandProps, TeaEvent)
	island = Tea.island_store({
		start: || grid_island_store.sending([
			grid_island_cells.emit.sent_by(
				Signals.on_post(
					|ev| [Effect.command(Tea.emit_to_tea(ev))],
					Signals.ignore({}),
				),
			),
		]),
		view: || {
			p_sig = grid_island_cells.props.signal()
			ctrl_sig = grid_island_cells.ctrl.signal()
			tracks_sig = { ctrl: ctrl_sig, p: p_sig }.Signals.Signal.map(
				|{ ctrl, p }| {
					has_multi = p.selection_mode == MultiRow
					col_meta = fresh_map(p.columns, |col| { key: col.key, width: col.width, min_width: col.min_width, editable: col.editable })
					compute_grid_tracks_str(ctrl, col_meta, has_multi)
				},
			)
			active_sort_sig = { ctrl: ctrl_sig, p: p_sig }.Signals.Signal.map(
				|{ ctrl, p }| match p.external_sort {
					ControllerSort => ctrl.primary_sort()
					ExternalSort(s) => s
				},
			)
			ordered_cols_sig = { ctrl: ctrl_sig, p: p_sig }.Signals.Signal.map(
				|{ ctrl, p }| {
					declared_keys = fresh_map(p.columns, |c| c.key)
					order = effective_key_order(ctrl.column_order(), declared_keys)
					var $out = []
					for (slot_idx, col_key) in order.map_with_index(|k, i| (i, k)) {
						match p.columns.find_first(|c| c.key == col_key) {
							Ok(col) => {
								$out = $out.append({ slot_idx, col, has_multi: p.selection_mode == MultiRow })
							}
							Err(_) => {}
						}
					}
					$out
				},
			)
			header_checkbox = Signals.when(
				p_sig.map(|p| p.selection_mode == MultiRow),
				|| {
					all_sel_sig = p_sig.map(|p| !p.rows.is_empty() and p.rows.all(|r| p.selected_rows.contains(r.key)))
					on_all = Signals.handle_by(
						{ track: p_sig.map(|p| p.track_events), all_sel: all_sel_sig }.Signals.Signal,
						|{ track, all_sel }, _|
							if track {
								[grid_island_cells.emit.post(AllRowsToggled(!all_sel))]
							} else {
								[]
							},
					)
					Signals.element(
						"prim-box",
						[
							Signals.attr("layout-grid-column", "1"),
							Signals.attr("layout-align", "center"),
							Signals.attr("layout-justify", "center"),
							Signals.attr("spec-kind", "grid-select-all"),
							Signals.attr("focusable", "true"),
							Signals.attr("a11y-role", "checkbox"),
							Signals.attr("a11y-name", "Select all rows"),
							Signals.on_click(on_all),
						],
						[Signals.text_s(all_sel_sig.map(|a| if (a) "\u(E73A)" else "\u(E739)"))],
					)
				},
				|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
			)
			header_cells = Signals.each(
				ordered_cols_sig.map(|cols| Signals.Rows.distinct(cols, |e| e.col.key)),
				|col_row| {
					entry = col_row.item()
					grid_col_idx = entry.map(|e| (if (e.has_multi) e.slot_idx + 2 else e.slot_idx + 1).to_str())
					col_click = Signals.handle_by(
						{ e: entry, p: p_sig.lift_row(), ctrl: ctrl_sig.lift_row() }.Signals.Signal,
						|{ e, p, ctrl }, _| {
							var $posts = []
							if e.col.sortable and p.external_sort == ControllerSort {
								next_ctrl = ctrl.toggle_sort(e.col.key, Bool.False)
								$posts = $posts.append(grid_island_cells.ctrl.set(next_ctrl))
								if p.track_events {
									$posts = $posts.append(grid_island_cells.emit.post(SortChanged(next_ctrl.primary_sort())))
								}
							}
							if p.track_events {
								$posts = $posts.append(grid_island_cells.emit.post(ColumnPressed(e.col.key)))
							}
							$posts
						},
					)
					Signals.element(
						"prim-box",
						[
							Signals.attr_s("layout-grid-column", grid_col_idx),
							Signals.attr("layout-dir", "row"),
							Signals.attr("layout-align", "center"),
							Signals.attr("layout-gap", "4"),
							Signals.attr("layout-pad", "0,8,0,8"),
							Signals.attr("spec-kind", "grid-header-cell"),
							Signals.attr("a11y-role", "column-header"),
							Signals.attr_s("a11y-name", entry.map(|e| e.col.heading)),
							Signals.attr("focusable", "true"),
							Signals.on_click(col_click),
						],
						[
							Signals.element(
								"prim-text",
								[
									Signals.attr("text-style", "caption-strong"),
									Signals.attr("color", "@grid.header.text"),
									Signals.attr("text-wrap", "ellipsis"),
									Signals.attr("layout-grow", "1"),
									Signals.attr("layout-min-w", "0"),
								],
								[Signals.text_s(entry.map(|e| e.col.heading))],
							),
						],
					)
				},
			)
			header_row = Signals.element(
				"prim-box",
				[
					Signals.attr_s("layout-grid-tracks", tracks_sig),
					Signals.attr("layout-sticky", "top"),
					Signals.attr("fill", "@grid.header.bg"),
					Signals.attr("border-color", "@grid.line"),
					Signals.attr("border-width", "0,0,1,0"),
					Signals.attr("a11y-role", "header"),
					Signals.attr("spec-kind", "grid-header-row"),
					Signals.attr_s("layout-h", p_sig.map(|_| header_height.to_str())),
				],
				[header_checkbox, header_cells],
			)
			multi_sel = Signals.keyed_table(grid_island_cells.selected, |held| held.is_ok())
			rows_elem = Signals.table_view(
				grid_island_cells.rows,
				{
					query: { sort: active_sort_sig, cols: p_sig.map(|p| p.columns) }.Signals.Signal,
					plan: |q| {
						keep: |_, _| Bool.True,
						sort: |k, v| island_sort_key(q.sort, q.cols, k, v),
					},
					window: ctrl_sig.map(|ctrl| ctrl.window()),
					count: Counted("virtual-count"),
				},
				|row_key_sig, row_state| {
					p_row = p_sig.lift_row()
					ctrl_row = ctrl_sig.lift_row()
					tracks_row = tracks_sig.lift_row()
					rk_click = Signals.handle_by(
						{ rk: row_key_sig, p: p_row }.Signals.Signal,
						|{ rk, p }, _|
							if !p.track_events {
								[]
							} else {
								match p.selection_mode {
									SingleRow => [grid_island_cells.emit.post(RowSelected(Selected(rk)))]
									MultiRow => [grid_island_cells.emit.post(RowToggled(rk))]
									_ => []
								}
							},
					)
					is_row_selected = { rk: row_key_sig, p: p_row, checked: multi_sel.select() }.Signals.Signal.map(
						|{ rk, p, checked }| match p.selection_mode {
							SingleRow => p.selected_row == Selected(rk)
							MultiRow => checked
							_ => Bool.False
						},
					)
					row_checkbox = Signals.when(
						p_row.map(|p| p.selection_mode == MultiRow),
						|| {
							chk_sig = multi_sel.select()
							chk_click = Signals.handle_by(
								{ rk: row_key_sig, p: p_row }.Signals.Signal,
								|{ rk, p }, _|
									if p.track_events {
										[grid_island_cells.emit.post(RowToggled(rk))]
									} else {
										[]
									},
							)
							Signals.element(
								"prim-box",
								[
									Signals.attr("layout-grid-column", "1"),
									Signals.attr("layout-align", "center"),
									Signals.attr("layout-justify", "center"),
									Signals.attr("spec-kind", "grid-checkbox"),
									Signals.attr("a11y-role", "checkbox"),
									Signals.attr_s("a11y-checked", chk_sig.map(|c| if (c) "true" else "false")),
									Signals.on_click(chk_click),
								],
								[Signals.text_s(chk_sig.map(|c| if (c) "\u(E73A)" else "\u(E739)"))],
							)
						},
						|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
					)
					row_cells = Signals.each(
						{ p: p_row, ctrl: ctrl_row, r: row_state.signal() }.Signals.Signal.map(
							|{ p, ctrl, r }| {
								declared_keys = fresh_map(p.columns, |c| c.key)
								order = effective_key_order(ctrl.column_order(), declared_keys)
								var $items = []
								for (slot_idx, col_key) in order.map_with_index(|k, i| (i, k)) {
									match p.columns.find_first_index(|c| c.key == col_key) {
										Ok(decl_idx) => match p.columns.get(decl_idx) {
											Ok(col) => {
												cell_val = r.row.cells.get(decl_idx) ?? TeaCell.{ text: "" }
												$items = $items.append({
													slot_idx,
													col,
													cell: cell_val,
													has_multi: p.selection_mode == MultiRow,
												})
											}
											Err(_) => {}
										}
										Err(_) => {}
									}
								}
								Signals.Rows.distinct($items, |it| it.col.key)
							},
						),
						|cell_row| {
							it = cell_row.item()
							col_pos = it.map(|e| (if (e.has_multi) e.slot_idx + 2 else e.slot_idx + 1).to_str())
							editor_sig = { rk: row_key_sig.lift_row(), e: it, ctrl: ctrl_row.lift_row() }.Signals.Signal.map(
								|{ rk, e, ctrl }| match ctrl.editor_state() {
									Open(open) if open.coord.row_key == rk and open.coord.col == e.slot_idx => OpenEdit(open.draft)
									_ => ClosedEdit
								},
							)
							cell_dblclick = Signals.handle_by(
								{ rk: row_key_sig.lift_row(), e: it }.Signals.Signal,
								|{ rk, e }, _|
									if e.col.editable {
										[grid_island_cells.ctrl.update(|c| c.open_editor({ row_key: rk, col: e.slot_idx }, e.cell.text))]
									} else {
										[]
									},
							)
							Signals.element(
								"prim-box",
								[
									Signals.attr_s("layout-grid-column", col_pos),
									Signals.attr("layout-dir", "row"),
									Signals.attr("layout-align", "center"),
									Signals.attr("layout-pad", "0,8,0,8"),
									Signals.attr("spec-kind", "grid-cell"),
									Signals.attr("a11y-role", "gridcell"),
									Signals.on("double-click", cell_dblclick),
								],
								[
									Signals.when(
										editor_sig.map(|ed| ed != ClosedEdit),
										|| {
											draft_sig = editor_sig.map(
												|ed| match ed {
													OpenEdit(d) => d
													ClosedEdit => ""
												},
											)
											on_draft = Signals.handle(|next| [grid_island_cells.ctrl.update(|c| c.set_draft(next))])
											on_commit = Signals.handle_by(
												{ rk: row_key_sig.lift_row(), e: it, ed: editor_sig, p: p_row.lift_row() }.Signals.Signal,
												|{ rk, e, ed, p }, _| {
													val = match ed {
														OpenEdit(d) => d
														ClosedEdit => e.cell.text
													}
													var $posts = [grid_island_cells.ctrl.update(|c| c.close_edit())]
													if p.track_events {
														$posts = $posts.append(grid_island_cells.emit.post(CellCommitted({ row_key: rk, col_key: e.col.key, value: val })))
													}
													$posts
												},
											)
											Signals.element(
												"prim-text-edit",
												[
													Signals.attr("spec-kind", "grid-editor"),
													Signals.attr_s("value", draft_sig),
													Signals.attr("placeholder", ""),
													Signals.attr("layout-w", "100%"),
													Signals.attr("layout-min-w", "0"),
													Signals.attr("layout-h", "26"),
													Signals.attr("layout-pad", "2,6"),
													Signals.attr("color", "@text.primary"),
													Signals.attr("caret-color", "@field.caret"),
													Signals.attr("selection-color", "@field.selection"),
													Signals.attr("fill", "@control.input-active"),
													Signals.attr("border-color", "@accent.default"),
													Signals.attr("border-width", "1"),
													Signals.attr("radius", "4"),
													Signals.attr("a11y-role", "text-input"),
													Signals.attr_s("a11y-name", it.map(|e| e.col.heading)),
													Signals.attr("focusable", "true"),
													Signals.on("input", on_draft),
													Signals.on("grid-commit", on_commit),
													Signals.on("grid-cancel", Signals.handle(|_| [grid_island_cells.ctrl.update(|c| c.close_edit())])),
												],
												[],
											)
										},
										|| Signals.element(
											"prim-text",
											[
												Signals.attr("text-style", "body"),
												Signals.attr("color", "@text.primary"),
												Signals.attr("text-wrap", "ellipsis"),
												Signals.attr("layout-grow", "1"),
											],
											[Signals.text_s(it.map(|e| e.cell.text))],
										),
									),
								],
							)
						},
					)
					Signals.element(
						"prim-box",
						[
							Signals.attr_s("layout-grid-tracks", tracks_row),
							Signals.attr_s("layout-h", p_row.map(|p| row_height_dip(p.density).to_str())),
							Signals.attr_s("fill", is_row_selected.map(|s| if (s) "@grid.cell.selected" else "@grid.row.bg")),
							Signals.attr("border-color", "@grid.line"),
							Signals.attr("border-width", "0,0,1,0"),
							Signals.attr("a11y-role", "row"),
							Signals.attr("spec-kind", "grid-row"),
							Signals.on_click(rk_click),
						],
						[row_checkbox, row_cells],
					)
				},
			)
			scroll_h_attr = Signals.attr_s(
				"layout-h",
				p_sig.map(
					|p| {
						row_h = row_height_dip(p.density)
						match p.height {
							Fill => "100%"
							Fixed(px) => px.max(64).to_str()
							AutoRows => (p.visible_rows.max(1).to_f32() * row_h + header_height + 14.0).to_str()
						}
					},
				),
			)
			on_window = Signals.handle(
				|res| match res {
					Ok(ev) => [grid_island_cells.ctrl.update(|ctrl| ctrl.apply_viewport(ev))]
					Err(_) => []
				},
			)
			viewport_elem = AdvancedPrimitives.virtual_scroll(
				{
					target: "",
					axis: Both,
					scrollbar: Gutter,
					row_height: p_sig.map(|p| row_height_dip(p.density)),
					window_start: ctrl_sig.map(|ctrl| ctrl.window_start()),
					overscan: 6,
					total_count: FromCountedChild,
					layout: Primitive.Layout.{ w: Pct(100.0) },
					paint: {
						fill: Token(GridBg),
						border: Token(GridBorder),
						border_width: Uniform(1.0),
						radius: 6.0,
						overflow: Clip,
					},
					on_window,
					extra_attrs: [
						Signals.attr("layout-grid-sync", "true"),
						scroll_h_attr,
					],
				},
				[header_row, rows_elem],
			)
			Signals.element(
				"prim-box",
				[
					Signals.attr("spec-kind", "data-grid"),
					Signals.attr_s("density", p_sig.map(|p| grid_density_word(p.density))),
					Signals.attr_s("spec-label", p_sig.map(|p| p.label)),
					Signals.attr_s("spec-sort", active_sort_sig.map(FluentDataGrid.sort_word)),
					Signals.attr_s("label-visibility", p_sig.map(|p| if (p.label_visibility == Visible) "visible" else "hidden")),
					Signals.attr("a11y-role", "grid"),
					Signals.attr_presence("a11y-name", p_sig.map(|p| if (p.label.is_empty()) Absent else Present(p.label))),
					Signals.attr_s("a11y-col-count", p_sig.map(|p| (p.columns.len() + (if (p.selection_mode == MultiRow) 1 else 0)).to_str())),
					Signals.attr_presence("a11y-disabled", p_sig.map(|p| if (p.enabled) Absent else Present("true"))),
				],
				[viewport_elem],
			)
		},
		on_props: Signals.handle(
			|p| {
				rows_tbl = match Signals.Table.from_list(p.rows.map_with_index(|r, idx| { key: r.key, row: { idx, row: r } })) {
					Ok(t) => t
					Err(_) => Signals.Table.empty({})
				}
				sel_tbl = match Signals.Table.from_list(p.selected_rows.map(|k| { key: k, row: {} })) {
					Ok(t) => t
					Err(_) => Signals.Table.empty({})
				}
				[
					grid_island_cells.props.set(p),
					grid_island_cells.rows.set(rows_tbl),
					grid_island_cells.selected.set(sel_tbl),
				]
			},
		),
	})

	## Embed a live virtualized DataGrid inside a TEA `view`.
	tea_view : TeaProps(msg) -> Tea.View(msg)
	tea_view = |props| {
		h : [AutoRows, Fixed(U32), Fill]
		h = match props.height {
			AutoRows => AutoRows
			Fixed(px) => Fixed(px)
			Fill => Fill
		}
		(track_events, on_emit) = match props.on_event {
			Ignore => (Bool.False, |_| crash "unreachable: FluentDataGrid.tea_view event emitted while Ignore")
			Handle(to_msg) => (Bool.True, to_msg)
		}
		Tea.island({
			key: props.key,
			props: {
				id: props.id,
				label: props.label,
				columns: props.columns,
				rows: props.rows,
				selection_mode: props.selection_mode,
				selected_row: props.selected_row,
				selected_rows: props.selected_rows.to_list(),
				enabled: props.enabled,
				height: h,
				visible_rows: props.visible_rows,
				density: props.density,
				cell_font: props.cell_font,
				grid_lines: props.grid_lines,
				row_striping: props.row_striping,
				resizable_columns: props.resizable_columns,
				reorderable_columns: props.reorderable_columns,
				external_sort: props.external_sort,
				label_visibility: props.label_visibility,
				track_events,
			},
			mount: island,
			on_emit,
		})
	}
}

GridIslandTag := [GridTeaIsland]

default_grid_island_props : FluentDataGrid.IslandProps
default_grid_island_props = {
	id: "grid",
	label: "Data grid",
	columns: [],
	rows: [],
	selection_mode: NoSelection,
	selected_row: NoSelection,
	selected_rows: [],
	enabled: Bool.True,
	height: AutoRows,
	visible_rows: 8,
	density: Standard,
	cell_font: Default,
	grid_lines: Horizontal,
	row_striping: Bool.False,
	resizable_columns: Bool.True,
	reorderable_columns: Bool.False,
	external_sort: ControllerSort,
	label_visibility: Visible,
	track_events: Bool.False,
}

grid_island_store = Signals.store(
	GridIslandTag.GridTeaIsland,
	{
		props: Signals.cell(default_grid_island_props),
		ctrl: Signals.cell(FluentDataGrid.GridController.init({ target: "grid-island" })),
		rows: Signals.table(Signals.Table.empty({})),
		selected: Signals.table(Signals.Table.empty({})),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

grid_island_cells : {
	props : Signals.Cell(_, FluentDataGrid.IslandProps),
	ctrl : Signals.Cell(_, FluentDataGrid.GridController),
	rows : Signals.Cell(_, Signals.Table(Str, { idx : U64, row : FluentDataGrid.TeaRow })),
	selected : Signals.Cell(_, Signals.Table(Str, {})),
	emit : Signals.OutboxCell(_, FluentDataGrid.TeaEvent),
}
grid_island_cells = grid_island_store.cells()

compare_utf8_order : Str, Str -> [Before, Same, After]
compare_utf8_order = |a, b| {
	la = a.to_utf8()
	lb = b.to_utf8()
	min_len = la.len().min(lb.len())
	var $i = 0.U64
	while $i < min_len {
		ba = la.get($i) ?? 0
		bb = lb.get($i) ?? 0
		if ba < bb {
			return Before
		}
		if ba > bb {
			return After
		}
		$i = $i + 1
	}
	if la.len() < lb.len() {
		Before
	} else if la.len() > lb.len() {
		After
	} else {
		Same
	}
}

GridSortKey :: { desc : Bool, text : Str, idx : U64 }.{
	order_relative_to : GridSortKey, GridSortKey -> [Before, Same, After]
	order_relative_to = |GridSortKey.(a), GridSortKey.(b)| {
		cmp = compare_utf8_order(a.text, b.text)
		oriented = if a.desc {
			match cmp {
				Before => After
				Same => Same
				After => Before
			}
		} else {
			cmp
		}
		match oriented {
			Same => a.idx.order_relative_to(b.idx)
			other => other
		}
	}
}

island_sort_key : FluentDataGrid.ColumnSort, List(FluentDataGrid.TeaColumn), Str, { idx : U64, row : FluentDataGrid.TeaRow } -> GridSortKey
island_sort_key = |sort, cols, _key, entry| match sort {
	Unsorted => GridSortKey.{ desc: Bool.False, text: "", idx: entry.idx }
	Ascending(col_key) => {
		col_idx = cols.find_first_index(|c| c.key == col_key) ?? 0
		text = (entry.row.cells.get(col_idx) ?? FluentDataGrid.TeaCell.{ text: "" }).text
		GridSortKey.{ desc: Bool.False, text, idx: entry.idx }
	}
	Descending(col_key) => {
		col_idx = cols.find_first_index(|c| c.key == col_key) ?? 0
		text = (entry.row.cells.get(col_idx) ?? FluentDataGrid.TeaCell.{ text: "" }).text
		GridSortKey.{ desc: Bool.True, text, idx: entry.idx }
	}
}

# --- Private pure-Roc DataGrid builder helpers ---

# A byte length keeps ("a:b", "c") and ("a", "b:c") distinct.
grid_namespace : Str -> Str
grid_namespace = |id| {
	if id.is_empty() or id.contains("\u(0000)") {
		crash "Ui.data_grid: id must be nonempty and contain no NUL"
	}
	channel_key = id.replace_each("%", "%25").replace_each(",", "%2C")
	# The host trims drag channels and limits them to 64 bytes including
	# the "grid-col-" or "grid-row-" prefix. Use FNV-1a for longer IDs.
	scoped = "${channel_key.count_utf8_bytes().to_str()}:${channel_key}"
	if scoped.count_utf8_bytes() <= 55 and scoped == scoped.trim() {
		scoped
	} else {
		hash = id.to_utf8().fold(14695981039346656037.U64, |h, byte| h.bitwise_xor(byte.to_u64()).times_wrap(1099511628211))
		"h${hash.to_str()}"
	}
}

ColMeta : {
	key : Str,
	width : FluentDataGrid.ColumnWidth,
	min_width : F32,
	editable : Bool,
}

fresh_map : List(a), (a -> b) -> List(b)
fresh_map = |items, transform| {
	var $out = List.with_capacity(items.len())
	for item in items {
		$out = $out.append(transform(item))
	}
	$out
}

drop_at_index : List(a), U64 -> List(a)
drop_at_index = |items, drop_idx| {
	var $out = List.with_capacity(items.len())
	var $idx = 0.U64
	for item in items {
		if $idx != drop_idx {
			$out = $out.append(item)
		}
		$idx = $idx + 1
	}
	$out
}

effective_key_order : List(Str), List(Str) -> List(Str)
effective_key_order = |stored, declared| {
	var $out = List.with_capacity(declared.len())
	for key in stored {
		if declared.contains(key) and !$out.contains(key) {
			$out = $out.append(key)
		}
	}
	for key in declared {
		if !$out.contains(key) {
			$out = $out.append(key)
		}
	}
	$out
}

reorder_key_list : List(Str), Str, Str, AdvancedPrimitives.DropPlacement -> List(Str)
reorder_key_list = |keys, source, target, placement| {
	if source == target or !keys.contains(source) or !keys.contains(target) {
		return keys
	}
	without = keys.keep_if(|k| k != source)
	var $out = List.with_capacity(keys.len())
	for k in without {
		if k == target {
			match placement {
				Before => {
					$out = $out.append(source)
					$out = $out.append(k)
				}
				After | Inside => {
					$out = $out.append(k)
					$out = $out.append(source)
				}
			}
		} else {
			$out = $out.append(k)
		}
	}
	$out
}

default_width_for_column : FluentDataGrid.ColumnWidth -> F32
default_width_for_column = |w| match w {
	Auto => FluentDataGrid.default_column_width
	FitContent => FluentDataGrid.default_column_width
	Fixed(dip) => dip.to_f32().max(FluentDataGrid.min_column_width)
	Fill => 160.0
	Weighted(weight) => (weight.max(1).to_f32() * 120.0).max(FluentDataGrid.min_column_width)
}

column_track : FluentDataGrid.GridController, ColMeta -> Primitive.GridTrack
column_track = |ctrl, col| {
	override_w = ctrl.column_width(col.key, -1.0)
	if override_w > 0.0 {
		Px(override_w.max(col.min_width))
	} else {
		match col.width {
			Auto => MinMax(MinPx(col.min_width.max(80.0)), MaxFr(1.0))
			FitContent => MinMax(MinPx(col.min_width), MaxContent)
			Fixed(dip) => Px(dip.to_f32().max(col.min_width))
			Fill => MinMax(MinPx(col.min_width.max(80.0)), MaxFr(1.0))
			Weighted(w) => MinMax(MinPx(col.min_width.max(80.0)), MaxFr(w.max(1).to_f32()))
		}
	}
}

compute_grid_tracks_str : FluentDataGrid.GridController, List(ColMeta), Bool -> Str
compute_grid_tracks_str = |ctrl, cols, has_multi_checkbox| {
	var $tracks = List.with_capacity(cols.len() + 1)
	if has_multi_checkbox {
		$tracks = $tracks.append(Px(36.0))
	}
	for col in ordered_meta(ctrl, cols) {
		$tracks = $tracks.append(column_track(ctrl, col))
	}
	Primitive.encode_grid_tracks($tracks)
}

ordered_meta : FluentDataGrid.GridController, List(ColMeta) -> List(ColMeta)
ordered_meta = |ctrl, cols| {
	declared = fresh_map(cols, |c| c.key)
	effective_key_order(ctrl.column_order(), declared).map(
		|key| cols.find_first(|col| col.key == key) ?? crash "ordered_meta: unknown column",
	)
}

# Keep the slot index visual for keyboard navigation, accessibility and paste.
# A moved definition remounts only the cells whose column changed.
column_slots : Signal(ctx, FluentDataGrid.GridController), List(FluentDataGrid.GridColumnDef(outer, k, v)), (FluentDataGrid.GridColumnDef(outer, k, v), U64 -> Elem(ctx)) -> List(Elem(ctx))
column_slots = |controller, columns, render| {
	declared = fresh_map(columns, |c| c.key)
	declared.map_with_index(
		|default_key, slot| {
			active = controller.map(
				|ctrl| {
					order = ctrl.column_order()
					if order.is_empty() {
						default_key
					} else {
						effective_key_order(order, declared).get(slot) ?? crash "Ui.data_grid: duplicate column key"
					}
				},
			)
			Signals.switch(
				active,
				declared,
				|key| {
					col = columns.find_first(|c| c.key == key) ?? crash "Ui.data_grid: unknown column"
					render(col, slot)
				},
			)
		},
	)
}

# The host stacks pins using the measured widths of the final tracks.
sticky_attrs_for_column : Signal(ctx, FluentDataGrid.GridController), Str, FluentDataGrid.ColumnPin -> List(Attr(ctx))
sticky_attrs_for_column = |ctrl_sig, key, pin| [
	Signals.attr_presence(
		"layout-sticky",
		ctrl_sig.map(
			|ctrl| match ctrl.column_pin(key, pin) {
				Unpinned => Absent
				PinLeft => Present("left")
				PinRight => Present("right")
			},
		),
	),
]

is_column_editable : FluentDataGrid.ColumnEditor(ctx, k, v) -> Bool
is_column_editable = |editor| match editor {
	ReadOnly => Bool.False
	_ => Bool.True
}

build_header_cells : FluentDataGrid.DataGridProps(st, ctx, q, k, v, s), Signal(ctx, FluentDataGrid.GridController), List(Str), Str, Bool -> List(Elem(ctx))
	where [ctx.store : () -> Signals.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
build_header_cells = |props, ctrl_sig, declared_keys, dnd_channel, has_multi_checkbox| {
	var $cells = List.with_capacity(props.columns.len() + 1)
	if has_multi_checkbox {
		(select_all_click, select_all_glyph) = match props.selection {
			MultiRow({ selected, on_toggle_all: Handle(handler), .. }) => {
				# The callback acts on the source, including rows outside the window.
				# The size check avoids walking the table on a partial selection.
				chosen = selected.signal()
				all_checked = match props.source {
					TableSource(src) => src.table.signal().map2(
						chosen,
						|table, picked|
							table.len() > 0 and picked.len() >= table.len() and table.fold(Bool.True, |ok, key, _| ok and picked.contains(key)),
					)
					OrderedSource(src) => src.table.signal().map2(
						chosen,
						|table, picked|
							table.len() > 0 and picked.len() >= table.len() and table.fold(Bool.True, |ok, key, _| ok and picked.contains(key)),
					)
				}
				(
					[
						Signals.on_click(handler.from_payload_by(all_checked, |all, _| !all)),
						Signals.attr_s("a11y-name", all_checked.map(|all| if (all) "Clear selection" else "Select all")),
						Signals.attr_s("a11y-checked", all_checked.map(|all| if (all) "true" else "false")),
					],
					Signals.text_s(all_checked.map(|all| if (all) "\u(E73A)" else "\u(E739)")),
				)
			}
			_ => ([], Signals.text(""))
		}
		$cells = $cells.append(
			Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-justify", "center"),
					Signals.attr("layout-sticky", "left"),
					Signals.attr("layout-inset", "0,auto,0,0"),
					Signals.attr("fill", "@grid.header.bg"),
					Signals.attr("a11y-role", "column-header"),
					Signals.attr("a11y-col-index", "0"),
				].concat(select_all_click),
				[
					Signals.element(
						"prim-text",
						[
							Signals.attr("font-family", "Segoe Fluent Icons"),
							Signals.attr("font-size", "12"),
							Signals.attr("color", "@grid.header.text"),
						],
						[select_all_glyph],
					),
				],
			),
		)
	}
	col_offset = if (has_multi_checkbox) 1.U64 else 0.U64
	ordered_cells = column_slots(
		ctrl_sig,
		props.columns,
		|col, col_idx| {
			a11y_col_idx = col_idx + col_offset
			col_key = col.key
			sortable = col.sortable or match props.on_column_press {
				Handle(_) => Bool.True
				Ignore => Bool.False
			}
			sort_info_sig = match props.sort {
				ControllerSort => ctrl_sig.map(|ctrl| sort_indicator_for(ctrl.sort_spec(), col_key))
				ExternalSort(sig) => sig.map(
					|s| match s {
						Ascending(k) if k == col_key => { a11y: "ascending", glyph: "\u(E70E)", rank: "" }
						Descending(k) if k == col_key => { a11y: "descending", glyph: "\u(E70D)", rank: "" }
						_ => { a11y: "none", glyph: "", rank: "" }
					},
				)
			}
			click_attrs =
				if sortable {
					toggle_h = Signals.handle(|click| [props.controller.update(|ctrl| ctrl.toggle_sort(col_key, click.shift))])
					combined = match props.on_column_press {
						Ignore => toggle_h
						Handle(ext) => toggle_h.also(ext.from_payload_by(Signals.const({}), |_, _| col_key))
					}
					[
						Signals.on_click(combined),
						Signals.attr("cursor", "pointer"),
						Signals.attr("hover-fill", "@grid.header.hover"),
						Signals.attr("pressed-fill", "@grid.header.pressed"),
					]
				} else {
					[]
				}
			dnd_attrs =
				if col.reorderable or props.reorderable_columns {
					AdvancedPrimitives.drag_source_attrs({
						key: Signals.const(col_key),
						channel: dnd_channel,
					}).concat(
						AdvancedPrimitives.drop_zone_attrs({
							key: Signals.const(col_key),
							accepts: [dnd_channel],
							modes: BeforeAfter,
							axis: HorizontalSplit,
							on_drop: Signals.handle(
								|res| match res {
									Ok(ev) => [
										props.controller.update(
											|ctrl| ctrl.move_column(declared_keys, ev.source_key, ev.target_key, ev.placement),
										),
									]
									Err(_) => []
								},
							),
						}),
					)
				} else {
					[]
				}
			is_end_align = col.align == End
			header_label = Signals.element(
				"prim-text",
				[
					Signals.attr("text-style", "caption-strong"),
					Signals.attr("color", "@grid.header.text"),
					Signals.attr("text-align", align_word(col.align)),
					Signals.attr("text-numerals", numerals_word(col.numerals)),
					Signals.attr("text-wrap", "ellipsis"),
					Signals.attr("layout-shrink", "1"),
					Signals.attr("layout-min-w", "0"),
				],
				[Signals.text_s(col.heading)],
			)
			sort_badge_margin = if (is_end_align) "0,4,0,0" else "0,0,0,4"
			sort_badge = Signals.when(
				sort_info_sig.map(|info| !info.glyph.is_empty()),
				|| Signals.element(
					"prim-text",
					[
						Signals.attr("font-family", "Segoe Fluent Icons"),
						Signals.attr("font-size", "10"),
						Signals.attr("color", "@grid.header.text"),
						Signals.attr("layout-margin", sort_badge_margin),
						Signals.attr("layout-shrink", "0"),
						Signals.attr("a11y-hidden", "true"),
					],
					[Signals.text_s(sort_info_sig.map(|info| if (info.rank.is_empty()) info.glyph else "${info.glyph}${info.rank}"))],
				),
				|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
			)
			header_title_group = Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-justify", align_word(col.align)),
					Signals.attr("layout-grow", "1"),
					Signals.attr("layout-min-w", "0"),
				],
				if (is_end_align) [sort_badge, header_label] else [header_label, sort_badge],
			)
			filter_elems =
				if col.filterable {
					open_sig = ctrl_sig.map(
						|ctrl| match ctrl.open_filter_column() {
							FilterPopover(open_k) => open_k == col_key
							NoFilterPopover => Bool.False
						},
					)
					filter_val_sig = ctrl_sig.map(|ctrl| ctrl.filter_for(col_key))
					[
						Signals.element(
							"prim-box",
							[
								Signals.attr("layout-w", "22"),
								Signals.attr("layout-h", "22"),
								Signals.attr("layout-align", "center"),
								Signals.attr("layout-justify", "center"),
								Signals.attr("radius", "4"),
								Signals.attr("hover-fill", "@grid.header.hover"),
								Signals.attr("cursor", "pointer"),
								Signals.attr("a11y-role", "button"),
								Signals.attr_s("a11y-name", col.heading.map(|label| "Filter ${label}")),
								Signals.on_click(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.toggle_filter_popover(col_key))])),
							],
							[
								Signals.element(
									"prim-text",
									[
										Signals.attr("font-family", "Segoe Fluent Icons"),
										Signals.attr("font-size", "11"),
										Signals.attr("color", "@grid.header.text"),
									],
									[Signals.text("\u(E71C)")],
								),
							],
						),
						Signals.popover_element({
							label: "Filter ${col.key}",
							open: open_sig,
							on_toggle: Signals.handle(|is_open| if (is_open) [] else [props.controller.update(|ctrl| ctrl.close_filter_popover())]),
							dismiss: Auto,
							attrs: [
								Signals.attr("layout-dir", "column"),
								Signals.attr("layout-pad", "8"),
								Signals.attr("layout-gap", "6"),
								Signals.attr("layout-w", "200"),
								Signals.attr("fill", "@card.elevated"),
								Signals.attr("border-color", "@stroke.surface.flyout"),
								Signals.attr("border-width", "1"),
								Signals.attr("radius", "6"),
							],
							children: [
								Signals.element(
									"prim-text-edit",
									[
										Signals.attr_s("value", filter_val_sig),
										Signals.attr_s("placeholder", col.heading.map(|label| "Filter ${label}…")),
										Signals.attr("layout-h", "28"),
										Signals.attr("layout-w", "100%"),
										Signals.attr("layout-min-w", "0"),
										Signals.attr("layout-pad", "2,6"),
										Signals.attr("color", "@text.primary"),
										Signals.attr("caret-color", "@field.caret"),
										Signals.attr("selection-color", "@field.selection"),
										Signals.attr("a11y-role", "text-input"),
										Signals.attr_s("a11y-name", col.heading.map(|label| "Filter ${label}")),
										Signals.on("input", Signals.handle(|text| [props.controller.update(|ctrl| ctrl.set_filter(col_key, text))])),
									],
									[],
								),
							],
						}),
					]
				} else {
					[]
				}
			resize_elems =
				if col.resizable and props.resizable_columns {
					def_w = default_width_for_column(col.width)
					min_w = col.min_width
					[
						Signals.element(
							"prim-box",
							[
								Signals.attr("spec-kind", "grid-resize-handle"),
								Signals.attr("layout-w", "8"),
								Signals.attr("layout-h", "100%"),
								Signals.attr("cursor", "ew-resize"),
								Signals.attr("capture-pointer", "on-press"),
								Signals.attr("a11y-hidden", "true"),
								Signals.on(
									"pointer-down",
									Signals.handle(
										|payload| match Primitive.decode_pointer(payload) {
											Ok(ev) => [
												props.controller.update(
													|ctrl| ctrl.begin_resize(col_key, ev.x_dip, ctrl.column_width(col_key, def_w)),
												),
											]
											Err(_) => []
										},
									),
								),
								Signals.on(
									"pointer-move",
									Signals.handle(
										|payload| match Primitive.decode_pointer(payload) {
											Ok(ev) => [props.controller.update(|ctrl| ctrl.update_resize(ev.x_dip, min_w))]
											Err(_) => []
										},
									),
								),
								Signals.on("pointer-up", Signals.handle(|_| [props.controller.update(|ctrl| ctrl.end_resize())])),
								Signals.on("double-click", Signals.handle(|_| [props.controller.update(|ctrl| ctrl.reset_column_width(col_key))])),
							],
							[],
						),
					]
				} else {
					[]
				}
			sticky_a = sticky_attrs_for_column(ctrl_sig, col.key, col.pin)
			border_r = match props.grid_lines {
				Vertical | Both => "0,1,0,0"
				NoGridLines | Horizontal => "0"
			}
			header_pad = if (col.resizable and props.resizable_columns) "0,4,0,8" else "0,8"
			header_cell = Signals.element(
				"prim-box",
				[
					Signals.attr("spec-kind", "collection-column-header"),
					Signals.attr("spec-col-key", col_key),
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-pad", header_pad),
					Signals.attr("layout-gap", "4"),
					Signals.attr("layout-h", "100%"),
					Signals.attr("layout-min-w", "0"),
					Signals.attr("clip", "true"),
					Signals.attr("fill", "@grid.header.bg"),
					Signals.attr("border-color", "@grid.line"),
					Signals.attr("border-width", border_r),
					Signals.attr("a11y-role", "column-header"),
					Signals.attr_s("a11y-name", col.heading),
					Signals.attr("a11y-col-index", a11y_col_idx.to_str()),
					Signals.attr_s("a11y-sort", sort_info_sig.map(|i| i.a11y)),
				]
					.concat(sticky_a)
					.concat(click_attrs)
					.concat(dnd_attrs),
				[header_title_group].concat(filter_elems).concat(resize_elems),
			)
			header_cell
		},
	)
	$cells.concat(ordered_cells)
}

sort_indicator_for : FluentDataGrid.MultiSort, Str -> { a11y : Str, glyph : Str, rank : Str }
sort_indicator_for = |sort, col_key| match sort.find_first_index(|t| t.column == col_key) {
	Err(_) => { a11y: "none", glyph: "", rank: "" }
	Ok(idx) => {
		rank = if (sort.len() > 1) (idx + 1).to_str() else ""
		match sort.get(idx) {
			Ok({ direction: Asc, .. }) => { a11y: "ascending", glyph: "\u(E70E)", rank }
			Ok({ direction: Desc, .. }) => { a11y: "descending", glyph: "\u(E70D)", rank }
			Err(_) => { a11y: "none", glyph: "", rank: "" }
		}
	}
}

build_summary_row : FluentDataGrid.DataGridProps(st, ctx, q, k, v, s), Signal(ctx, FluentDataGrid.GridController), Signal(ctx, Str), Bool -> Elem(ctx)
build_summary_row = |props, ctrl_sig, tracks_sig, has_multi_checkbox| {
	var $cells = List.with_capacity(props.columns.len() + 1)
	if has_multi_checkbox {
		$cells = $cells.append(Signals.element("prim-box", [Signals.attr("fill", "@grid.header.bg")], []))
	}
	ordered_cells = column_slots(
		ctrl_sig,
		props.columns,
		|col, _| {
			sticky_a = sticky_attrs_for_column(ctrl_sig, col.key, col.pin)
			text_elem = match col.summary {
				NoSummary => []
				Summary(sig) => [
					Signals.element(
						"prim-text",
						grid_summary_font_attrs(resolve_grid_cell_font(col.font, props.cell_font)).concat([
							Signals.attr("color", "@text.primary"),
							Signals.attr("text-align", align_word(col.align)),
							Signals.attr("text-numerals", numerals_word(col.numerals)),
							Signals.attr("text-wrap", "ellipsis"),
							Signals.attr("layout-grow", "1"),
						]),
						[Signals.text_s(sig)],
					),
				]
			}
			Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-pad", "0,8"),
					Signals.attr("fill", "@grid.header.bg"),
				].concat(sticky_a),
				text_elem,
			)
		},
	)
	Signals.element(
		"prim-box",
		[
			Signals.attr("layout-display", "grid"),
			Signals.attr_s("layout-grid-tracks", tracks_sig),
			Signals.attr("layout-h", FluentDataGrid.row_height_dip(props.density).to_str()),
			Signals.attr("layout-w", "100%"),
			Signals.attr("layout-sticky", "bottom"),
			Signals.attr("fill", "@grid.header.bg"),
			Signals.attr("border-color", "@grid.line"),
			Signals.attr("border-width", "1,0,0,0"),
			Signals.attr("spec-kind", "grid-summary-row"),
			Signals.attr("a11y-role", "group"),
			Signals.attr("a11y-name", "Summary"),
		],
		$cells.concat(ordered_cells),
	)
}

MultiRowSel(ctx, k) : [NoMulti, HasMulti(Signals.Selection(ctx, k, Bool))]

grid_enabled_signal : [AlwaysEnabled, Enabled(Signal(ctx, Bool))] -> Signal(ctx, Bool)
grid_enabled_signal = |opt| match opt {
	AlwaysEnabled => Signals.const(Bool.True)
	Enabled(sig) => sig
}

GridRowInput(ctx, k, v) : {
	key : Signal(Signals.ViewRow(ctx, k), k),
	row : Signals.State(Signals.ViewRow(ctx, k), v),
	row_key_fn : (k -> Str),
	row_name_opt : [FromFirstCell, RowName((k, v -> Str))],
	on_row_reorder_opt : [Ignore, Handle(HandlerOf(ctx, { source : Str, target : Str, placement : AdvancedPrimitives.DropPlacement }))],
	tracks_sig : Signal(ctx, Str),
	visible_row_keys_sig : Signal(ctx, List(Str)),
	row_h : F32,
	grid_id : Str,
	has_multi_checkbox : Bool,
	multi_sel : MultiRowSel(ctx, k),
}

build_grid_row : FluentDataGrid.DataGridProps(st, ctx, q, k, v, s), GridRowInput(ctx, k, v) -> Elem(Signals.ViewRow(ctx, k))
	where [ctx.store : () -> Signals.Reach(ctx, st)]
build_grid_row = |props, input| {
	{
		key,
		row,
		row_key_fn,
		row_name_opt,
		on_row_reorder_opt,
		tracks_sig,
		visible_row_keys_sig,
		row_h,
		grid_id,
		has_multi_checkbox,
		multi_sel,
	} = input
	row_key_sig = key.map(row_key_fn)
	ctrl_row_sig = props.controller.signal().lift_row()
	enabled_row_sig = grid_enabled_signal(props.enabled).lift_row()
	tracks_row_sig = tracks_sig.lift_row()
	visible_row_keys_row_sig = visible_row_keys_sig.lift_row()
	col_offset = if (has_multi_checkbox) 1.U64 else 0.U64

	# Row accessible name: explicit RowName callback, or first TextCell's value, or row_key.
	row_name_sig = match row_name_opt {
		RowName(name_fn) => { key, val: row.signal() }.Signals.Signal.map(|{ key: k_val, val }| name_fn(k_val, val))
		FromFirstCell =>
			match props.columns.first() {
				Ok(first_col) =>
					match first_col.cell {
						TextCell(tc) => (tc.value)(key, row)
						CustomCell(_) => row_key_sig
					}
				Err(_) => row_key_sig
			}
	}

	row_selected_sig = match props.selection {
		SingleRow({ selected, .. }) =>
			{ rk: row_key_sig, sel: selected.lift_row() }.Signals.Signal.map(
				|{ rk, sel }| match sel {
					Selected(s) => s == rk
					NoSelection => Bool.False
				},
			)
		MultiRow(_) =>
			match multi_sel {
				HasMulti(sel) => sel.select()
				NoMulti => Signals.const(Bool.False)
			}
		NoSelection | CellRange(_) =>
			{ rk: row_key_sig, ctrl: ctrl_row_sig }.Signals.Signal.map(
				|{ rk, ctrl }|
					ctrl.selected_rows().contains(rk)
						or match ctrl.active_cell() {
							Active(coord) => coord.row_key == rk
							NoActive => Bool.False
						},
			)
	}

	var $cells = List.with_capacity(props.columns.len() + 1)
	if has_multi_checkbox {
		check_click = match props.selection {
			MultiRow({ on_toggle, .. }) => [
				Signals.on_click(
					on_toggle.lift_row().from_payload_by(key, |k_val, _| k_val),
				),
			]
			_ => []
		}
		$cells = $cells.append(
			Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-justify", "center"),
					Signals.attr("layout-sticky", "left"),
					Signals.attr("layout-inset", "0,auto,0,0"),
					Signals.attr("fill", "@grid.row.bg"),
					Signals.attr("cursor", "pointer"),
					Signals.attr("a11y-role", "cell"),
					Signals.attr("a11y-col-index", "0"),
				].concat(check_click),
				[
					Signals.element(
						"prim-text",
						[
							Signals.attr("font-family", "Segoe Fluent Icons"),
							Signals.attr("font-size", "13"),
							Signals.attr_s("color", row_selected_sig.map(|on| if (on) "@accent.default" else "@text.secondary")),
						],
						[Signals.text_s(row_selected_sig.map(|on| if (on) "\u(E73A)" else "\u(E739)"))],
					),
				],
			),
		)
	}

	ordered_cells = column_slots(
		ctrl_row_sig,
		props.columns,
		|col, col_idx| build_grid_cell(
			props,
			{
				col,
				col_idx,
				a11y_col_idx: col_idx + col_offset,
				key,
				row,
				row_key_sig,
				ctrl_sig: ctrl_row_sig,
				enabled_sig: enabled_row_sig,
				visible_row_keys_sig: visible_row_keys_row_sig,
				grid_id,
			},
		),
	)

	row_border_w = match props.grid_lines {
		Horizontal | Both => "0,0,1,0"
		NoGridLines | Vertical => "0"
	}

	row_a11y_action = Signals.on(
		"a11y-action",
		Signals.handle_by(
			row_key_sig,
			|rk, payload| match payload {
				"select" => [props.controller.update(|ctrl| ctrl.select_row(rk))]
				"add-to-selection" => [props.controller.update(|ctrl| ctrl.set_row_selected(rk, Bool.True))]
				"remove-from-selection" => [props.controller.update(|ctrl| ctrl.set_row_selected(rk, Bool.False))]
				_ => []
			},
		),
	)

	row_dnd_attrs = match on_row_reorder_opt {
		Ignore => []
		Handle(reorder_handler) =>
			AdvancedPrimitives.drag_source_attrs({
				key: row_key_sig,
				channel: "grid-row-${grid_id}",
			}).concat(
				AdvancedPrimitives.drop_zone_attrs({
					key: row_key_sig,
					accepts: ["grid-row-${grid_id}"],
					modes: BeforeAfter,
					axis: VerticalSplit,
					on_drop: reorder_handler.lift_row().from_payload_by(
						Signals.const({}),
						|_, res| match res {
							Ok(ev) => { source: ev.source_key, target: ev.target_key, placement: ev.placement }
							Err(_) => { source: "", target: "", placement: After }
						},
					),
				}),
			)
	}

	is_cell_range = match props.selection {
		CellRange(_) => Bool.True
		_ => Bool.False
	}

	row_selection_a11y_attrs =
		if is_cell_range {
			[]
		} else {
			[
				Signals.attr_s("a11y-selected", row_selected_sig.map(|on| if (on) "true" else "false")),
				Signals.attr("a11y-actions", "select,add-to-selection,remove-from-selection"),
				row_a11y_action,
			]
		}

	Signals.element(
		"prim-box",
		[
			Signals.attr("spec-kind", "grid-row"),
			Signals.attr_s("spec-row-key", row_key_sig),
			Signals.attr("layout-display", "grid"),
			Signals.attr_s("layout-grid-tracks", tracks_row_sig),
			Signals.attr("layout-h", row_h.to_str()),
			Signals.attr("layout-w", "100%"),
			Signals.attr_s("fill", row_selected_sig.map(|on| if (on) "@grid.row.selected" else "@grid.row.bg")),
			Signals.attr("hover-fill", "@grid.row.hover"),
			Signals.attr("border-color", "@grid.line"),
			Signals.attr("border-width", row_border_w),
			Signals.attr("a11y-role", "row"),
			Signals.attr_s("a11y-name", row_name_sig),
			Signals.attr_s("a11y-stable-key", row_key_sig.map(|rk| "vrow:${grid_id}:${rk}")),
		]
			.concat(row_selection_a11y_attrs)
			.concat(row_dnd_attrs),
		$cells.concat(ordered_cells),
	)
}

GridCellInput(ctx, k, v) : {
	col : FluentDataGrid.GridColumnDef(ctx, k, v),
	col_idx : U64,
	a11y_col_idx : U64,
	key : Signal(Signals.ViewRow(ctx, k), k),
	row : Signals.State(Signals.ViewRow(ctx, k), v),
	row_key_sig : Signal(Signals.ViewRow(ctx, k), Str),
	ctrl_sig : Signal(Signals.ViewRow(ctx, k), FluentDataGrid.GridController),
	enabled_sig : Signal(Signals.ViewRow(ctx, k), Bool),
	visible_row_keys_sig : Signal(Signals.ViewRow(ctx, k), List(Str)),
	grid_id : Str,
}

build_grid_cell : FluentDataGrid.DataGridProps(st, ctx, q, k, v, s), GridCellInput(ctx, k, v) -> Elem(Signals.ViewRow(ctx, k))
	where [ctx.store : () -> Signals.Reach(ctx, st)]
build_grid_cell = |props, input| {
	{
		col,
		col_idx,
		a11y_col_idx,
		key,
		row,
		row_key_sig,
		ctrl_sig,
		enabled_sig,
		visible_row_keys_sig,
		grid_id,
	} = input
	editable = is_column_editable(col.editor)
	total_data_cols = props.columns.len()

	is_active_sig = { rk: row_key_sig, ctrl: ctrl_sig }.Signals.Signal.map(
		|{ rk, ctrl }| match ctrl.active_cell() {
			Active(coord) => coord.row_key == rk and coord.col == col_idx
			NoActive => Bool.False
		},
	)
	is_editing_sig = { rk: row_key_sig, ctrl: ctrl_sig, enabled: enabled_sig }.Signals.Signal.map(
		|{ rk, ctrl, enabled }|
			if !enabled or !editable {
				Bool.False
			} else {
				match ctrl.editor_state() {
					Open({ coord, .. }) => coord.row_key == rk and coord.col == col_idx
					Closed => Bool.False
				}
			},
	)
	draft_sig = ctrl_sig.map(
		|ctrl| match ctrl.editor_state() {
			Open({ draft, .. }) => draft
			Closed => ""
		},
	)

	# Value & feedback signals (populated for TextCell, omitted for CustomCell / defaults
	# so each row template stays well below roc-signals' 255 dynamic hole limit).
	(is_text_cell, has_tone, has_pres, has_feedback, value_sig, tone_sig, pres_sig, feedback_sig) = match col.cell {
		TextCell(tc) => {
			v_sig = (tc.value)(key, row)
			(dyn_tone, t_sig) = match tc.tone {
				DefaultTone => (Bool.False, Signals.const(Primary))
				Tone(fn) => (Bool.True, fn(key, row))
			}
			(dyn_pres, p_sig) = match tc.presentation {
				DefaultPresentation => (Bool.False, Signals.const(Plain))
				Presentation(fn) => (Bool.True, fn(key, row))
			}
			(dyn_fb, f_sig) = match tc.feedback {
				NoFeedback => (Bool.False, Signals.const(Clear))
				Feedback(fn) => (Bool.True, fn(key, row))
			}
			(Bool.True, dyn_tone, dyn_pres, dyn_fb, v_sig, t_sig, p_sig, f_sig)
		}
		CustomCell(_) => (Bool.False, Bool.False, Bool.False, Bool.False, Signals.const(""), Signals.const(Primary), Signals.const(Plain), Signals.const(Clear))
	}

	feedback_text_sig = feedback_sig.map(feedback_message)
	is_invalid_sig = feedback_sig.map(
		|fb| match fb {
			Invalid(_) => Bool.True
			_ => Bool.False
		},
	)

	# Commit helper for string drafts (TextEditor / NumberEditor / ChoiceEditor / DateEditor).
	commit_str_handler = |draft_s| match col.editor {
		TextEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(draft_s, |d, _| d)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit().bump_announce())]))
		NumberEditor({ min, max, on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(draft_s, |d, _| parse_bounded_f64(d, min, max))
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit().bump_announce())]))
		ChoiceEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(draft_s, |d, _| d)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit().bump_announce())]))
		DateEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(draft_s, |d, _| d)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit().bump_announce())]))
		_ => Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit())])
	}

	# Direct UIA SetValue handler (`set-value:<raw>`).
	set_value_handler = match col.editor {
		TextEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(Signals.const({}), |_, raw| raw)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.bump_announce())]))
		NumberEditor({ min, max, on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(Signals.const({}), |_, raw| parse_bounded_f64(raw, min, max))
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.bump_announce())]))
		ChoiceEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(Signals.const({}), |_, raw| raw)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.bump_announce())]))
		DateEditor({ on_commit, .. }) =>
			on_commit(key, row)
				.from_payload_by(Signals.const({}), |_, raw| raw)
				.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.bump_announce())]))
		_ => Signals.does([])
	}

	cell_click_handler = {
		base_click = Signals.handle_by(
			{ rk: row_key_sig, enabled: enabled_sig }.Signals.Signal,
			|{ rk, enabled }, _|
				if (enabled) [props.controller.update(|ctrl| ctrl.set_active_cell({ row_key: rk, col: col_idx }))] else [],
		)
		match props.selection {
			SingleRow({ on_select, .. }) =>
				base_click.also(on_select.lift_row().from_payload_by(row_key_sig, |rk, _| Selected(rk)))
			_ => base_click
		}
	}

	cell_dblclick_handler =
		if editable {
			Signals.handle_by(
				{ rk: row_key_sig, val: value_sig, enabled: enabled_sig }.Signals.Signal,
				|{ rk, val, enabled }, _|
					if (enabled) [props.controller.update(|ctrl| ctrl.open_editor({ row_key: rk, col: col_idx }, val))] else [],
			)
		} else {
			Signals.handle_by(
				{ rk: row_key_sig, enabled: enabled_sig }.Signals.Signal,
				|{ rk, enabled }, _|
					if (enabled) [props.controller.update(|ctrl| ctrl.set_active_cell({ row_key: rk, col: col_idx }))] else [],
			)
		}

	cell_focus_handler = Signals.handle_by(
		{ rk: row_key_sig, enabled: enabled_sig }.Signals.Signal,
		|{ rk, enabled }, _|
			if (enabled) [props.controller.update(|ctrl| ctrl.focus_active_cell({ row_key: rk, col: col_idx }))] else [],
	)

	cell_key_handler = Signals.handle_by(
		{ rk: row_key_sig, val: value_sig, enabled: enabled_sig, ctrl: ctrl_sig, row_keys: visible_row_keys_sig }.Signals.Signal,
		|{ rk, val, enabled, ctrl, row_keys }, payload| {
			if !enabled {
				return []
			}
			ev = match Primitive.decode_key(payload) {
				Ok(k) => k
				Err(_) => return []
			}
			is_open = match ctrl.editor_state() {
				Open(_) => Bool.True
				Closed => Bool.False
			}
			match ev.key {
				"Escape" =>
					[props.controller.update(|c| c.close_edit())]
				_ if is_open => []
				"F2" | "Enter" if editable and no_command_mods(ev.mods) =>
					[props.controller.update(|c| c.open_editor({ row_key: rk, col: col_idx }, val))]
				"ArrowLeft" if !ev.mods.ctrl and !ev.mods.alt and col_idx > 0 =>
					[props.controller.update(|c| c.set_active_cell({ row_key: rk, col: col_idx - 1 }))]
				"ArrowRight" if !ev.mods.ctrl and !ev.mods.alt and col_idx + 1 < total_data_cols =>
					[props.controller.update(|c| c.set_active_cell({ row_key: rk, col: col_idx + 1 }))]
				"ArrowUp" if !ev.mods.ctrl and !ev.mods.alt =>
					match step_row_key(row_keys, rk, PrevRow) {
						Ok(next_rk) => [props.controller.update(|c| c.set_active_cell({ row_key: next_rk, col: col_idx }))]
						Err(_) => []
					}
				"ArrowDown" if !ev.mods.ctrl and !ev.mods.alt =>
					match step_row_key(row_keys, rk, NextRow) {
						Ok(next_rk) => [props.controller.update(|c| c.set_active_cell({ row_key: next_rk, col: col_idx }))]
						Err(_) => []
					}
				_ => []
			}
		},
	)

	is_cell_range = match props.selection {
		CellRange(_) => Bool.True
		_ => Bool.False
	}

	cell_action_handler = Signals.on(
		"a11y-action",
		Signals.handle_by(
			row_key_sig,
			|rk, payload| match payload {
				"select" | "click" => [props.controller.update(|ctrl| ctrl.select_cell_only({ row_key: rk, col: col_idx }))]
				"add-to-selection" => [props.controller.update(|ctrl| ctrl.add_cell_selection({ row_key: rk, col: col_idx }))]
				"remove-from-selection" => [props.controller.update(|ctrl| ctrl.remove_cell_selection({ row_key: rk, col: col_idx }))]
				_ => []
			},
		),
	)

	cell_a11y_attrs =
		if editable {
			[Signals.on("a11y-set-value", set_value_handler), cell_action_handler]
		} else {
			[cell_action_handler]
		}

	# Display vs inline editor content inside cell.
	# Avoid local 0-arg polymorphic `= || ...` bindings here: Roc 0.1.0's Boxy
	# backend emits a use-before-init decref on the hidden type-dict argument
	# of let-bound 0-arg polymorphic closures.
	cell_content =
		if editable {
			Signals.when(
				is_editing_sig,
				|| match col.editor {
					ReadOnly => render_cell_display(col, props.cell_font, key, row, value_sig, has_tone, tone_sig, has_pres, pres_sig)
					TextEditor({ placeholder, .. }) => render_inline_text_editor(col.heading.lift_row(), placeholder, draft_sig, props.controller, commit_str_handler(draft_sig))
					NumberEditor(_) => render_inline_text_editor(col.heading.lift_row(), "", draft_sig, props.controller, commit_str_handler(draft_sig))
					DateEditor({ placeholder, .. }) => render_inline_text_editor(col.heading.lift_row(), placeholder, draft_sig, props.controller, commit_str_handler(draft_sig))
					ChoiceEditor({ options, on_commit }) => render_inline_choice_editor(col.heading, options, value_sig, key, row, props.controller, on_commit)
					ToggleEditor({ checked, on_toggle }) => {
						chk_sig = checked(key, row)
						Signals.element(
							"prim-box",
							[
								Signals.attr("spec-kind", "grid-editor"),
								Signals.attr("layout-dir", "row"),
								Signals.attr("layout-align", "center"),
								Signals.attr("layout-gap", "6"),
								Signals.attr("cursor", "pointer"),
								Signals.attr("a11y-role", "checkbox"),
								Signals.attr_s("a11y-name", col.heading.lift_row()),
								Signals.attr_s("a11y-checked", chk_sig.map(|on| if (on) "true" else "false")),
								Signals.on_click(
									on_toggle(key, row)
										.from_payload_by(chk_sig, |on, _| !on)
										.also(Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit())])),
								),
							],
							[
								Signals.element(
									"prim-text",
									[
										Signals.attr("font-family", "Segoe Fluent Icons"),
										Signals.attr("font-size", "14"),
										Signals.attr_s("color", chk_sig.map(|on| if (on) "@accent.default" else "@text.secondary")),
									],
									[Signals.text_s(chk_sig.map(|on| if (on) "\u(E73A)" else "\u(E739)"))],
								),
							],
						)
					}
					CustomEditor(render) => render(key, row, Signals.handle(|_| [props.controller.update(|ctrl| ctrl.close_edit())]))
				},
				|| render_cell_display(col, props.cell_font, key, row, value_sig, has_tone, tone_sig, has_pres, pres_sig),
			)
		} else {
			render_cell_display(col, props.cell_font, key, row, value_sig, has_tone, tone_sig, has_pres, pres_sig)
		}

	sticky_a = sticky_attrs_for_column(ctrl_sig, col.key, col.pin)
	rest_border_w = match props.grid_lines {
		Vertical | Both => "0,1,0,0"
		NoGridLines | Horizontal => "0"
	}
	(border_color_sig, border_width_sig, cell_fill_sig) =
		if has_feedback {
			(
				{ active: is_active_sig, invalid: is_invalid_sig }.Signals.Signal.map(
					|{ active, invalid }|
						if invalid {
							"@text.critical"
						} else if active {
							"@grid.cell.focus"
						} else {
							"@grid.line"
						},
				),
				{ active: is_active_sig, invalid: is_invalid_sig }.Signals.Signal.map(
					|{ active, invalid }| if (active or invalid) "2" else rest_border_w,
				),
				{ active: is_active_sig, invalid: is_invalid_sig }.Signals.Signal.map(
					|{ active, invalid }|
						if invalid {
							"@badge.critical.fill"
						} else if active {
							"@grid.cell.selected"
						} else {
							"#00000000"
						},
				),
			)
		} else {
			(
				is_active_sig.map(|active| if (active) "@grid.cell.focus" else "@grid.line"),
				is_active_sig.map(|active| if (active) "2" else rest_border_w),
				is_active_sig.map(|active| if (active) "@grid.cell.selected" else "#00000000"),
			)
		}

	var $cell_attrs = [
		Signals.attr("spec-kind", "grid-cell"),
		Signals.attr("spec-col-key", col.key),
		Signals.attr_s("spec-cell-active", is_active_sig.map(|on| if (on) "true" else "false")),
		Signals.attr("spec-cell-editable", if (editable) "true" else "false"),
		Signals.attr("layout-dir", "row"),
		Signals.attr("layout-align", "center"),
		Signals.attr("layout-pad", "0,8"),
		Signals.attr("layout-h", "100%"),
		Signals.attr("layout-min-w", "0"),
		Signals.attr("clip", "true"),
		Signals.attr("focusable", "true"),
		Signals.attr_s("fill", cell_fill_sig),
		Signals.attr_s("border-color", border_color_sig),
		Signals.attr_s("border-width", border_width_sig),
		Signals.attr("a11y-role", "cell"),
		Signals.attr("a11y-col-index", a11y_col_idx.to_str()),
		Signals.attr_s("a11y-stable-key", row_key_sig.map(|rk| "vcell:${grid_id}:${rk}:${a11y_col_idx.to_str()}")),
		Signals.attr(
			"a11y-actions",
			if is_cell_range {
				if (editable) "focus,select,add-to-selection,remove-from-selection,click,set-value" else "focus,select,add-to-selection,remove-from-selection,click"
			} else {
				if (editable) "focus,select,click,set-value" else "focus,select,click"
			},
		),
		Signals.on_click(cell_click_handler),
		Signals.on("focus", cell_focus_handler),
		Signals.on("key-down", cell_key_handler),
	]
	if is_cell_range {
		cell_selected_sig = { rk: row_key_sig, ctrl: ctrl_sig }.Signals.Signal.map(
			|{ rk, ctrl }| ctrl.is_cell_selected(rk, col_idx),
		)
		$cell_attrs = $cell_attrs.append(
			Signals.attr_s("a11y-selected", cell_selected_sig.map(|on| if (on) "true" else "false")),
		)
	}
	if is_text_cell {
		$cell_attrs = $cell_attrs.concat([
			Signals.attr_s("spec-cell-text", value_sig),
			Signals.attr_s("a11y-value-text", value_sig),
		])
	}
	if has_feedback {
		announce_sig = { fb: feedback_sig, seq: ctrl_sig.map(|c| c.announce_seq()) }.Signals.Signal.map(
			|{ fb, seq }| match fb {
				Invalid(msg) if !msg.is_empty() =>
					Present("${seq.max(1).to_str()}|assertive|action-aborted|grid-validation|${msg}")
				Warning(msg) if !msg.is_empty() =>
					Present("${seq.max(1).to_str()}|polite|other|grid-validation|${msg}")
				_ => Absent
			},
		)
		$cell_attrs = $cell_attrs.concat([
			Signals.attr_s("spec-cell-feedback", feedback_text_sig),
			Signals.attr_presence("a11y-invalid", is_invalid_sig.map(|bad| if (bad) Present("true") else Absent)),
			Signals.attr_presence("a11y-description", feedback_text_sig.map(|msg| if (msg.is_empty()) Absent else Present(msg))),
			Signals.attr_presence("a11y-announce", announce_sig),
		])
	}
	if editable {
		$cell_attrs = $cell_attrs.append(Signals.on("double-click", cell_dblclick_handler))
	} else {
		$cell_attrs = $cell_attrs.append(Signals.attr("a11y-read-only", "true"))
	}
	$cell_attrs = $cell_attrs.concat(cell_a11y_attrs).concat(sticky_a)

	Signals.element("prim-box", $cell_attrs, [cell_content])
}

render_inline_text_editor : Signal(ctx, Str), Str, Signal(ctx, Str), Signals.Cell(st, FluentDataGrid.GridController), HandlerOf(ctx, {}) -> Elem(ctx)
	where [ctx.store : () -> Signals.Reach(ctx, st)]
render_inline_text_editor = |heading, placeholder, draft_sig, controller, on_commit|
	Signals.element(
		"prim-text-edit",
		[
			Signals.attr("spec-kind", "grid-editor"),
			Signals.attr_s("value", draft_sig),
			Signals.attr("placeholder", placeholder),
			Signals.attr("layout-w", "100%"),
			Signals.attr("layout-min-w", "0"),
			Signals.attr("layout-h", "26"),
			Signals.attr("layout-pad", "2,6"),
			Signals.attr("color", "@text.primary"),
			Signals.attr("caret-color", "@field.caret"),
			Signals.attr("selection-color", "@field.selection"),
			Signals.attr("fill", "@control.input-active"),
			Signals.attr("border-color", "@accent.default"),
			Signals.attr("border-width", "1"),
			Signals.attr("radius", "4"),
			Signals.attr("a11y-role", "text-input"),
			Signals.attr_s("a11y-name", heading),
			Signals.attr("focusable", "true"),
			Signals.on("input", Signals.handle(|text| [controller.update(|ctrl| ctrl.set_draft(text))])),
			Signals.on("grid-commit", on_commit.from_payload_by(Signals.const({}), |_, _| {})),
			Signals.on("grid-cancel", Signals.handle(|_| [controller.update(|ctrl| ctrl.close_edit())])),
		],
		[],
	)

render_inline_choice_editor :
	Signal(ctx, Str), List({ key : Str, label : Str }), Signal(Signals.ViewRow(ctx, k), Str), Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v), Signals.Cell(st, FluentDataGrid.GridController), (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> HandlerOf(Signals.ViewRow(ctx, k), Str)) -> Elem(Signals.ViewRow(ctx, k))
		where [ctx.store : () -> Signals.Reach(ctx, st)]
render_inline_choice_editor = |heading, options, current_sig, key, row, controller, on_commit| {
	buttons = fresh_map(
		options,
		|opt| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-pad", "2,6"),
				Signals.attr("radius", "4"),
				Signals.attr("cursor", "pointer"),
				Signals.attr_s("fill", current_sig.map(|cur| if (cur == opt.key or cur == opt.label) "@accent.default" else "@subtle.secondary")),
				Signals.attr("a11y-role", "button"),
				Signals.attr_s("a11y-name", heading.lift_row().map(|label| "${label}: ${opt.label}")),
				Signals.on_click(
					on_commit(key, row)
						.from_payload_by(Signals.const({}), |_, _| opt.key)
						.also(Signals.handle(|_| [controller.update(|ctrl| ctrl.close_edit())])),
				),
			],
			[
				Signals.element(
					"prim-text",
					[
						Signals.attr("text-style", "caption"),
						Signals.attr_s("color", current_sig.map(|cur| if (cur == opt.key or cur == opt.label) "@text.on-accent" else "@text.primary")),
					],
					[Signals.text(opt.label)],
				),
			],
		),
	)
	Signals.element(
		"prim-box",
		[
			Signals.attr("spec-kind", "grid-editor"),
			Signals.attr("layout-dir", "row"),
			Signals.attr("layout-align", "center"),
			Signals.attr("layout-gap", "4"),
		],
		buttons,
	)
}

render_cell_display : FluentDataGrid.GridColumnDef(ctx, k, v), FluentDataGrid.CellFont, Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v), Signal(Signals.ViewRow(ctx, k), Str), Bool, Signal(Signals.ViewRow(ctx, k), FluentDataGrid.SemanticTone), Bool, Signal(Signals.ViewRow(ctx, k), FluentDataGrid.CellPresentation) -> Elem(Signals.ViewRow(ctx, k))
render_cell_display = |col, table_font, key, row, value_sig, has_tone, tone_sig, has_pres, pres_sig| match col.cell {
	CustomCell(render) => render(key, row)
	TextCell(_) => render_text_cell(value_sig, has_tone, tone_sig, has_pres, pres_sig, col.align, col.numerals, resolve_grid_cell_font(col.font, table_font))
}

resolve_grid_cell_font : FluentDataGrid.ColumnFont, FluentDataGrid.CellFont -> FluentDataGrid.CellFont
resolve_grid_cell_font = |col_font, table_font| match col_font {
	Inherit => table_font
	Default => Default
	Monospace => Monospace
	PackagedFont(pf) => PackagedFont(pf)
}

grid_density_word : [Compact, Standard, Comfortable] -> Str
grid_density_word = |density| match density {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
}

grid_font_attrs : FluentDataGrid.CellFont -> List(Attr(ctx))
grid_font_attrs = |font| match font {
	Default => [Signals.attr("text-style", "body")]
	Monospace => [Signals.attr("text-style", "monospace")]
	PackagedFont(pf) => {
		var $attrs = [Signals.attr("text-style", "body")]
		if !pf.asset.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-asset", pf.asset))
		}
		if !pf.family.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-family", pf.family))
		}
		if pf.size_scale_pct != 100 {
			$attrs = $attrs.append(Signals.attr("font-size-scale", FluentLayout.format_size_scale_pct(pf.size_scale_pct)))
		}
		match pf.face {
			Regular => $attrs
			Bold => $attrs.append(Signals.attr("font-weight", "700"))
			Italic => $attrs.append(Signals.attr("text-italic", "true"))
			BoldItalic => $attrs.append(Signals.attr("font-weight", "700")).append(Signals.attr("text-italic", "true"))
		}
	}
}

grid_summary_font_attrs : FluentDataGrid.CellFont -> List(Attr(ctx))
grid_summary_font_attrs = |font| match font {
	Default => [Signals.attr("text-style", "body-strong")]
	Monospace => [Signals.attr("text-style", "monospace")]
	PackagedFont(pf) => {
		var $attrs = [Signals.attr("text-style", "body-strong")]
		if !pf.asset.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-asset", pf.asset))
		}
		if !pf.family.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-family", pf.family))
		}
		if pf.size_scale_pct != 100 {
			$attrs = $attrs.append(Signals.attr("font-size-scale", FluentLayout.format_size_scale_pct(pf.size_scale_pct)))
		}
		match pf.face {
			Regular => $attrs
			Bold => $attrs.append(Signals.attr("font-weight", "700"))
			Italic => $attrs.append(Signals.attr("text-italic", "true"))
			BoldItalic => $attrs.append(Signals.attr("font-weight", "700")).append(Signals.attr("text-italic", "true"))
		}
	}
}

render_text_cell : Signal(ctx, Str), Bool, Signal(ctx, FluentDataGrid.SemanticTone), Bool, Signal(ctx, FluentDataGrid.CellPresentation), [Start, Center, End], [Proportional, Tabular], FluentDataGrid.CellFont -> Elem(ctx)
render_text_cell = |value_sig, has_tone, tone_sig, has_pres, pres_sig, align, numerals, font| {
	justify = match align {
		Start => "start"
		Center => "center"
		End => "end"
	}
	color_attr =
		if has_tone {
			Signals.attr_s("color", tone_sig.map(tone_token))
		} else {
			Signals.attr("color", "@text.primary")
		}
	text_elem = Signals.element(
		"prim-text",
		grid_font_attrs(font).concat([
			color_attr,
			Signals.attr("text-align", align_word(align)),
			Signals.attr("text-numerals", numerals_word(numerals)),
			Signals.attr("text-wrap", "ellipsis"),
			Signals.attr("layout-min-w", "0"),
		]),
		[Signals.text_s(value_sig)],
	)
	inner =
		if has_pres {
			pill_bg_sig = { tone: tone_sig, pres: pres_sig }.Signals.Signal.map(|{ tone, pres }| presentation_fill_token(tone, pres))
			pad_sig = pres_sig.map(|p| if (p == Plain) "0" else "2,8")
			rad_sig = pres_sig.map(|p| if (p == Plain) "0" else "10")
			Signals.element(
				"prim-box",
				[
					Signals.attr_s("fill", pill_bg_sig),
					Signals.attr_s("layout-pad", pad_sig),
					Signals.attr_s("radius", rad_sig),
					Signals.attr("layout-min-w", "0"),
				],
				[text_elem],
			)
		} else {
			text_elem
		}
	Signals.element(
		"prim-box",
		[
			Signals.attr("layout-dir", "row"),
			Signals.attr("layout-align", "center"),
			Signals.attr("layout-justify", justify),
			Signals.attr("layout-grow", "1"),
			Signals.attr("layout-min-w", "0"),
		],
		[inner],
	)
}

tone_token : FluentDataGrid.SemanticTone -> Str
tone_token = |tone| match tone {
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Accent => "@text.accent"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

presentation_fill_token : FluentDataGrid.SemanticTone, FluentDataGrid.CellPresentation -> Str
presentation_fill_token = |tone, pres| match pres {
	Plain => "#00000000"
	Pill =>
		match tone {
			Positive => "@badge.success.fill"
			Warning => "@badge.warning.fill"
			Critical => "@badge.critical.fill"
			Accent => "@subtle.secondary"
			Primary | Secondary => "@subtle.secondary"
		}
	Heat1 => "#0078D414"
	Heat2 => "#0078D426"
	Heat3 => "#0078D43D"
	Heat4 => "#0078D459"
	Heat5 => "#0078D475"
	Heat6 => "#0078D494"
}

feedback_message : FluentDataGrid.Feedback -> Str
feedback_message = |fb| match fb {
	Clear => ""
	Info(msg) => msg
	Success(msg) => msg
	Warning(msg) => msg
	Invalid(msg) => msg
}

parse_bounded_f64 : Str, F64, F64 -> Try(F64, [InvalidNumber(Str), OutOfRange(F64)])
parse_bounded_f64 = |raw, min, max| {
	trimmed = raw.trim()
	parsed = F64.from_str(trimmed) ? |_| InvalidNumber(trimmed)
	if parsed < min or parsed > max {
		Err(OutOfRange(parsed))
	} else {
		Ok(parsed)
	}
}

build_find_handler : Signals.Cell(st, FluentDataGrid.GridController), FluentDataGrid.GridSource(st, ctx, q, k, v, s), Str -> Attr(ctx)
	where [ctx.store : () -> Signals.Reach(ctx, st)]
build_find_handler = |controller, source, grid_id| {
	query_and_finder = match source {
		TableSource({ query, find_row, .. }) => (query, find_row)
		OrderedSource({ query, find_row, .. }) => (query, find_row)
	}
	(query_sig, find_opt) = query_and_finder
	Signals.on(
		"a11y-find",
		Signals.handle_by(
			query_sig,
			|q, payload| {
				parts = payload.split_on("\u(0000)")
				seq = parts.get(0) ?? "0"
				prop = parts.get(1) ?? ""
				val = parts.get(3) ?? ""
				result_str = match find_opt {
					NoFind => "${seq}\u(0000)none"
					FindRow(finder) =>
						match finder(q, prop, val) {
							Ok(m) => "${seq}\u(0000)${m.row_index.to_str()}\u(0000)vrow:${grid_id}:${m.row_key}\u(0000)${m.name}"
							Err(_) => "${seq}\u(0000)none"
						}
				}
				[controller.update(|ctrl| ctrl.set_find_result(result_str))]
			},
		),
	)
}

decode_spec_range : Str, List(Str) -> Try(FluentDataGrid.SpecCellRange, [InvalidRange])
decode_spec_range = |payload, col_keys| match payload.split_on("\u(0000)") {
	[r0_s, c0_key, r1_s, c1_key] => {
		r0 = U64.from_str(r0_s) ? |_| InvalidRange
		r1 = U64.from_str(r1_s) ? |_| InvalidRange
		c0 = col_keys.find_first_index(|k| k == c0_key) ? |_| InvalidRange
		c1 = col_keys.find_first_index(|k| k == c1_key) ? |_| InvalidRange
		Ok({ first_row: r0.min(r1), first_col: c0.min(c1), last_row: r0.max(r1), last_col: c0.max(c1) })
	}
	_ => Err(InvalidRange)
}

decode_and_validate_paste :
	FluentDataGrid.GridController, Bool, List(ColMeta), Str -> Try(FluentDataGrid.GridPaste, FluentDataGrid.GridPasteError)
decode_and_validate_paste = |ctrl, enabled, cols, payload| {
	if !enabled {
		return Err(Unavailable)
	}
	if payload == "oversized" {
		return Err(TooLarge)
	}
	if payload == "unavailable" {
		return Err(Unavailable)
	}
	if !payload.starts_with("text\u(0000)") {
		return Err(Malformed)
	}
	rest = payload.drop_prefix("text\u(0000)")
	parts = rest.split_on("\u(0000)")
	total_rows_s = parts.get(0) ?? "0"
	active_row_s = parts.get(1) ?? ""
	raw_tsv = Str.join_with(parts.drop_first(2), "\u(0000)")
	total_rows = U64.from_str(total_rows_s) ?? 0
	matrix = FluentDataGrid.parse_tsv_matrix(raw_tsv) ? |_| Malformed
	height = matrix.len()
	width = match matrix.first() {
		Ok(r) => r.len()
		Err(_) => 0
	}
	if height == 0 or width == 0 {
		return Err(Malformed)
	}
	# Determine target selection rectangle.
	rect = match ctrl {
		GridController.(s) =>
			match s.spec_range {
				SpecRange(r) => Ok(r)
				NoSpecRange =>
					match ctrl.active_cell() {
						Active(coord) => {
							row_i = U64.from_str(active_row_s) ? |_| OutsideGrid
							Ok({ first_row: row_i, first_col: coord.col, last_row: row_i, last_col: coord.col })
						}
						NoActive => Err(OutsideGrid)
					}
			}
	}
	target = rect?
	sel_h = target.last_row - target.first_row + 1
	sel_w = target.last_col - target.first_col + 1
	if (sel_h > 1 or sel_w > 1) and (height != sel_h or width != sel_w) {
		return Err(SelectionMismatch)
	}
	if target.first_row + height > total_rows or target.first_col + width > cols.len() {
		return Err(OutsideGrid)
	}
	ordered = ordered_meta(ctrl, cols)
	var $target_cols = List.with_capacity(width)
	for c in (0.U64).until(width) {
		col = ordered.get(target.first_col + c) ? |_| OutsideGrid
		if !col.editable {
			return Err(ReadOnlyCell)
		}
		$target_cols = $target_cols.append(col.key)
	}
	Ok({ first_row: target.first_row + 1, columns: $target_cols, rows: matrix })
}

# --- Pure state machine private helpers ---

first_coord : FluentDataGrid.GridModel -> Try(FluentDataGrid.GridCoord, [EmptyGrid])
first_coord = |model|
	if model.columns == 0 {
		Err(EmptyGrid)
	} else {
		match model.rows.first() {
			Ok(row) => Ok({ row_key: row.key, col: 0 })
			Err(_) => Err(EmptyGrid)
		}
	}

coord_at : FluentDataGrid.GridModel, U64, U64 -> FluentDataGrid.GridCoord
coord_at = |model, row, col| match model.rows.get(row) {
	Ok(found) => { row_key: found.key, col }
	Err(_) => { row_key: "", col }
}

live_endpoints : FluentDataGrid.GridModel, FluentDataGrid.GridSelection -> Try({ anchor : FluentDataGrid.GridCoord, active : FluentDataGrid.GridCoord, active_row : U64 }, [NoActiveCell])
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

step_coord : FluentDataGrid.GridModel, U64, U64, FluentDataGrid.GridMove -> FluentDataGrid.GridCoord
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

next_editable : FluentDataGrid.GridModel, FluentDataGrid.GridState, FluentDataGrid.GridMove -> FluentDataGrid.GridState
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

begin_step : FluentDataGrid.GridModel, FluentDataGrid.GridState, FluentDataGrid.BeginTrigger -> Try(FluentDataGrid.GridStep, FluentDataGrid.KeyError)
begin_step = |model, state, trigger| {
	opened = FluentDataGrid.begin_edit(model, state, trigger) ? |err| BeginFailed(err)
	Ok({ state: opened, commit: NoCommit })
}

step_row_key : List(Str), Str, [PrevRow, NextRow] -> Try(Str, [Boundary])
step_row_key = |keys, current_key, dir| {
	idx = keys.find_first_index(|k| k == current_key) ? |_| Boundary
	match dir {
		PrevRow =>
			if idx > 0 {
				keys.get(idx - 1).map_err(|_| Boundary)
			} else {
				Err(Boundary)
			}
		NextRow =>
			if idx + 1 < keys.len() {
				keys.get(idx + 1).map_err(|_| Boundary)
			} else {
				Err(Boundary)
			}
	}
}

no_command_mods : Primitive.KeyMods -> Bool
no_command_mods = |mods| !mods.ctrl and !mods.alt and !mods.meta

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

decode_coord : Str, FluentDataGrid.GridEventField, Str, FluentDataGrid.GridEventField -> Try(FluentDataGrid.GridCoord, FluentDataGrid.GridEventError)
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

numerals_word : [Proportional, Tabular] -> Str
numerals_word = |numerals| match numerals {
	Proportional => "proportional"
	Tabular => "tabular"
}

from_fluent_tokens : FluentTokens.Tokens -> FluentDataGrid.DataGridTokens
from_fluent_tokens = |t| {
	dg = t.data_grid
	{
		bg: dg.bg,
		border: dg.border,
		header_bg: dg.header_bg,
		header_text: dg.header_text,
		header_hover: dg.header_hover,
		header_hover_text: dg.header_hover_text,
		header_pressed: dg.header_pressed,
		gridline: dg.gridline,
		row_bg: dg.row_bg,
		row_alt_bg: dg.row_alt_bg,
		row_hover: dg.row_hover,
		cell_selected_bg: dg.cell_selected_bg,
		cell_selected_text: dg.cell_selected_text,
		cell_focus_border: dg.cell_focus_border,
		editor_bg: dg.editor_bg,
		editor_border: dg.editor_border,
		editor_accent: dg.editor_accent,
		invalid_border: dg.invalid_border,
		invalid_bg: dg.invalid_bg,
		invalid_text: dg.invalid_text,
		text: dg.text,
		disabled_text: dg.disabled_text,
		high_contrast: t.high_contrast,
		font_family: t.typography.body.font_family,
	}
}

# --- Pure expect tests ---

fixture : List(Str) -> FluentDataGrid.GridModel
fixture = |keys| {
	rows = keys.map(
		|key| {
			key,
			cells: [
				{ value: "a", editable: Bool.False },
				{ value: "a", editable: Bool.True },
				{ value: "a", editable: Bool.True },
			],
		},
	)
	{ rows, columns: 3, enabled: Bool.True, page_rows: 2 }
}

store_value : FluentDataGrid.GridModel, FluentDataGrid.GridCoord, Str -> FluentDataGrid.GridModel
store_value = |model, coord, value| {
	rows = model.rows.map(
		|row|
			if row.key == coord.row_key {
				cells = match row.cells.get(coord.col) {
					Ok(cell) => row.cells.set(coord.col, { ..cell, value }) ?? row.cells
					Err(_) => row.cells
				}
				{ ..row, cells }
			} else {
				row
			},
	)
	{ ..model, rows }
}

set_editable : FluentDataGrid.GridModel, FluentDataGrid.GridCoord, Bool -> FluentDataGrid.GridModel
set_editable = |model, coord, editable| {
	rows = model.rows.map(
		|row|
			if row.key == coord.row_key {
				cells = match row.cells.get(coord.col) {
					Ok(cell) => row.cells.set(coord.col, { ..cell, editable }) ?? row.cells
					Err(_) => row.cells
				}
				{ ..row, cells }
			} else {
				row
			},
	)
	{ ..model, rows }
}

value_at : FluentDataGrid.GridModel, Str, U64 -> Str
value_at = |model, key, col| match FluentDataGrid.cell_at(model, { row_key: key, col }) {
	Ok(cell) => cell.value
	Err(_) => ""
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

## A fresh grid activates its first cell; an empty grid has no active cell.
expect {
	model = fixture(["r1", "r2"])
	FluentDataGrid.initial_state(model) == { selection: single("r1", 0), editor: Closed }
		and FluentDataGrid.initial_state(fixture([])) == { selection: NoCell, editor: Closed }
		and FluentDataGrid.initial_state({ ..model, columns: 0 }).selection == NoCell
}

## `editCommitAcceptTest`: navigate right, open, type, commit.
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

## `editValidationRejectAndCancelTest`: rejected drafts leave committed text; Escape discards.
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
		and FluentDataGrid.cancel_edit(after_reject) == Err(NoEditor)
		and FluentDataGrid.update_draft(after_reject, "x") == Err(NoEditor)
		and FluentDataGrid.commit_edit(model, after_reject) == Err(NoEditor)
}

## `rowReorderPreservesEditorIdentityTest`: reversing rows keeps the editor keyed by row key.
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

## `rectangularPasteValidAndRejectTest`: atomic 2x2 paste, mismatch, read-only, overrun.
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
		and FluentDataGrid.plan_rectangular_paste(pasted, ranged, "c\tc") == Err(SelectionMismatch)
		and FluentDataGrid.plan_rectangular_paste(pasted, ranged, "c\tc\nc\tc").is_ok()
		and FluentDataGrid.plan_rectangular_paste(pasted, on_read_only, "c\tc") == Err(ReadOnlyTarget)
		and FluentDataGrid.plan_rectangular_paste(pasted, on_last, "c\tc\nc\tc") == Err(OutOfBounds)
}

## Keyboard navigation and editor lifecycle keys.
expect {
	model = fixture(["r1", "r2", "r3"])
	start = |coord| { selection: Range({ anchor: coord, active: coord }), editor: Closed }
	step = |state, event| match FluentDataGrid.handle_key(model, state, event) {
		Ok(r) => r.state.selection
		Err(_) => NoCell
	}
	step(start(at("r1", 2)), key_event("Tab")) == single("r2", 0)
		and step(start(at("r2", 0)), shift_key("Tab")) == single("r1", 2)
		and step(start(at("r1", 1)), shift_key("ArrowDown")) == Range({ anchor: at("r1", 1), active: at("r2", 1) })
		and step(start(at("r2", 1)), ctrl_key("Home")) == single("r1", 0)
		and step(start(at("r2", 1)), ctrl_key("End")) == single("r3", 2)
		and FluentDataGrid.handle_key(model, start(at("r1", 0)), key_event("F2")) == Err(BeginFailed(ReadOnlyTarget))
}

## Opaque `GridController` manages multi-sort, resize, DnD reorder, pinning, filters, and `Format.csv_table` export.
expect {
	c0 = FluentDataGrid.GridController.init({ columns: ["item", "expected", "counted"], target: "stock-grid" })
	c1 = c0.toggle_sort("counted", Bool.False)
	c2 = c1.toggle_sort("item", Bool.True)
	c3 = c2.resize_column("item", 220.0, 48.0)
	c4 = c3.move_column(["item", "expected", "counted"], "counted", "item", Before)
	c5 = c4.set_pin("item", PinLeft).set_filter("item", "Lab")
	csv = FluentDataGrid.export_csv(
		c4,
		[{ key: "item", heading: "Product" }, { key: "expected", heading: "Expected" }, { key: "counted", heading: "Counted" }],
		[["Labels", "5", "4"], ["Tape, Roll", "3", "3"]],
		{ line_ending: Lf },
	)
	c1.primary_sort() == Ascending("counted")
		and c2.sort_spec() == [{ column: "counted", direction: Asc }, { column: "item", direction: Asc }]
		and c3.column_width("item", 120.0) == 220.0
		and c4.column_order() == ["counted", "item", "expected"]
		and c5.column_pin("item", Unpinned) == PinLeft
		and c5.filter_for("item") == "Lab"
		and c0.target() == "stock-grid"
		and csv == "Counted,Product,Expected\n4,Labels,5\n3,\"Tape, Roll\",3"
}

## A keyed table mounts text and custom cells, an editor, sticky headings and a summary.
expect {
	init_rows = match Signals.Table.from_list([
		{ key: 1.U64, row: { name: "Labels", counted: 4.U64 } },
		{ key: 2.U64, row: { name: "Tape", counted: 3.U64 } },
	]) {
		Ok(t) => t
		Err(_) => Signals.Table.empty({})
	}
	store = Signals.store(
		TestGridStore,
		{
			rows: Signals.table(init_rows),
			grid: Signals.cell(FluentDataGrid.GridController.init({ target: "test-grid" })),
			picked: Signals.table(Signals.Table.empty({})),
		}.Signals.Cells,
	)
	cells = store.cells()
	bytes = Program.mounts(
		Signals.program_store(
			{},
			|_| store,
			|_| FluentDataGrid.data_grid(
				FluentDataGrid.DataGridProps.{
					id: "stock",
					label: Signals.const("Stock counts"),
					controller: cells.grid,
					source: TableSource(
						FluentDataGrid.TableSourceProps.{
							table: cells.rows,
							query: Signals.const({}),
							plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k },
							row_key: |k| k.to_str(),
						},
					),
					columns: [
						FluentDataGrid.GridColumnDef.{
							key: "item",
							heading: "Product",
							width: Fill,
							sortable: Bool.True,
							filterable: Bool.True,
							pin: PinLeft,
							cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.name) }),
							summary: Summary(Signals.const("Total")),
						},
						FluentDataGrid.GridColumnDef.{
							key: "counted",
							heading: "Counted",
							width: Fixed(96),
							align: End,
							numerals: Tabular,
							cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.counted.to_str()) }),
							editor: TextEditor(
								FluentDataGrid.TextEditorProps.{
									on_commit: |_, r| r.set_value(|it, draft| { ..it, counted: U64.from_str(draft) ?? it.counted }),
								},
							),
							summary: Summary(Signals.const("7")),
						},
						FluentDataGrid.GridColumnDef.{
							key: "badge",
							heading: "Badge",
							width: Fixed(80),
							cell: CustomCell(|_, r| Signals.element("prim-text", [], [Signals.text_s(r.signal().map(|it| it.name))])),
						},
					],
					selection: MultiRow(
						FluentDataGrid.MultiRowSelectionProps.{
							selected: cells.picked,
							on_toggle: Signals.handle(|k| [cells.picked.update(|t| if (t.contains(k)) t.remove(k) else t.put(k, {}))]),
						},
					),
					reorderable_columns: Bool.True,
				},
			),
		),
	)
	bytes > 0
}

## Refocusing an active cell keeps its draft. Moving to another cell closes the editor.
expect {
	c0 = FluentDataGrid.GridController.init({ columns: ["item", "counted"], target: "edit-grid" })
	coord_a = { row_key: "1", col: 1 }
	coord_b = { row_key: "2", col: 1 }
	c_open = c0.open_editor(coord_a, "42").set_draft("420")
	c_same = c_open.set_active_cell(coord_a)
	c_other = c_open.set_active_cell(coord_b)

	rows = ["r1", "r2", "r3"]
	up_from_top = step_row_key(rows, "r1", PrevRow)
	up_from_mid = step_row_key(rows, "r2", PrevRow)
	down_from_mid = step_row_key(rows, "r2", NextRow)
	down_from_bot = step_row_key(rows, "r3", NextRow)

	init_rows = match Signals.Table.from_list([
		{ key: 1.U64, row: { name: "Labels", counted: 4.U64 } },
		{ key: 2.U64, row: { name: "Tape", counted: 3.U64 } },
	]) {
		Ok(t) => t
		Err(_) => Signals.Table.empty({})
	}
	open_ctrl = FluentDataGrid.GridController.init({ target: "edit-grid" }).open_editor({ row_key: "1", col: 1 }, "4")
	store = Signals.store(
		TestEditGridStore,
		{
			rows: Signals.table(init_rows),
			grid: Signals.cell(open_ctrl),
		}.Signals.Cells,
	)
	cells = store.cells()
	(_, wire, _) = (
		Program.driver(
			Signals.program_store(
				{},
				|_| store,
				|_| FluentDataGrid.data_grid(
					FluentDataGrid.DataGridProps.{
						id: "stock",
						label: Signals.const("Editable counts"),
						controller: cells.grid,
						source: TableSource(
							FluentDataGrid.TableSourceProps.{
								table: cells.rows,
								query: Signals.const({}),
								plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k },
								row_key: |k| k.to_str(),
							},
						),
						columns: [
							FluentDataGrid.GridColumnDef.{
								key: "item",
								heading: Signals.const("Product"),
								width: Fill,
								filterable: Bool.True,
								cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.name) }),
							},
							FluentDataGrid.GridColumnDef.{
								key: "counted",
								heading: Signals.const("Counted"),
								width: Fixed(96),
								cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.counted.to_str()) }),
								editor: TextEditor(
									FluentDataGrid.TextEditorProps.{
										on_commit: |_, r| r.set_value(|it, draft| { ..it, counted: U64.from_str(draft) ?? it.counted }),
									},
								),
							},
						],
					},
				),
			),
		).init
	)([], [])
	text = Str.from_utf8_lossy(wire)

	c_same.editor_state() == Open({ coord: coord_a, draft: "420", original: "42" })
		and c_other.editor_state() == Closed
		and up_from_top == Err(Boundary)
		and up_from_mid == Ok("r1")
		and down_from_mid == Ok("r3")
		and down_from_bot == Err(Boundary)
		and text.contains("value")
		and text.contains("@field.caret")
		and text.contains("@field.selection")
		and text.contains("2,6")
		and text.contains("clip")
		and !text.contains("overflow")
}

## Grid columns with `font: Monospace` emit `text-style="monospace"` on text cells and summary cells while leaving default columns on `"body"`.
expect {
	init_rows = match Signals.Table.from_list([
		{ key: 1.U64, row: { name: "Widget", counted: 42.U64 } },
	]) {
		Ok(t) => t
		Err(_) => Signals.Table.empty({})
	}
	ctrl = FluentDataGrid.GridController.init({ columns: ["item", "counted"] })
	store = Signals.store(
		TestEditGridStore,
		{
			rows: Signals.table(init_rows),
			grid: Signals.cell(ctrl),
		}.Signals.Cells,
	)
	cells = store.cells()
	(_, wire, _) = (
		Program.driver(
			Signals.program_store(
				{},
				|_| store,
				|_| FluentDataGrid.data_grid(
					FluentDataGrid.DataGridProps.{
						id: "stock",
						label: Signals.const("Monospace counts"),
						controller: cells.grid,
						source: TableSource(
							FluentDataGrid.TableSourceProps.{
								table: cells.rows,
								query: Signals.const({}),
								plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k },
								row_key: |k| k.to_str(),
							},
						),
						columns: [
							FluentDataGrid.GridColumnDef.{
								key: "item",
								heading: Signals.const("Product"),
								width: Fill,
								cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.name) }),
							},
							FluentDataGrid.GridColumnDef.{
								key: "counted",
								heading: Signals.const("Counted"),
								width: Fixed(96),
								align: End,
								numerals: Tabular,
								font: Monospace,
								cell: TextCell(FluentDataGrid.TextCellProps.{ value: |_, r| r.signal().map(|it| it.counted.to_str()) }),
								summary: Summary(Signals.const("42")),
							},
						],
					},
				),
			),
		).init
	)([], [])
	text = Str.from_utf8_lossy(wire)

	resolve_grid_cell_font(Inherit, Monospace) == Monospace
		and resolve_grid_cell_font(Default, Monospace) == Default
		and text.contains("monospace")
		and text.contains("body")
}

# Locate the real LISTEN commands emitted by the header. Node numbers change
# as columns remount, so the test never hardcodes a node or handler number.
grid_test_listeners : List(U8), Str -> List({ node : U32, handler : U32 })
grid_test_listeners = |wire, event| {
	name = event.to_utf8()
	var $listeners = []
	for pos in (0.U64).until(wire.len()) {
		if wire.get(pos) == Ok(11) and pos + 13 + name.len() <= wire.len() and U32.from_le_bytes(wire, pos + 9) == Ok(name.len().to_u32_wrap()) and wire.sublist({ start: pos + 13, len: name.len() }) == name {
			node = U32.from_le_bytes(wire, pos + 1) ?? crash "grid_test_listeners: missing node"
			handler = U32.from_le_bytes(wire, pos + 5) ?? crash "grid_test_listeners: missing handler"
			$listeners = $listeners.append({ node, handler })
		}
	}
	$listeners
}

## Header clicks toggle the full source, Shift extends sort, and a drop moves the same cells in every row.
expect {
	rows = Signals.Table.from_list([{ key: 1.U64, row: { name: "Paper", counted: "Seven" } }])?
	store = Signals.store(
		HeaderTest,
		{
			other: Signals.cell(FluentDataGrid.GridController.init({})),
			rows: Signals.table(rows),
			grid: Signals.cell(FluentDataGrid.GridController.init({})),
			picked: Signals.table(Signals.Table.empty({})),
		}.Signals.Cells,
	)
	cells = store.cells()
	driver = Program.driver(
		Signals.program_store(
			{},
			|_| store,
			|_| {
				grid = |id, controller| FluentDataGrid.data_grid({
					id,
					label: Signals.const(id),
					controller,
					reorderable_columns: Bool.True,
					resizable_columns: Bool.False,
					source: TableSource({
						table: cells.rows,
						query: Signals.const({}),
						plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k },
						row_key: U64.to_str,
					}),
					columns: [
						{
							key: "item",
							heading: Signals.const("Product"),
							width: FitContent,
							sortable: Bool.True,
							cell: TextCell({ value: |_, row| row.signal().map(|it| it.name) }),
							summary: Summary(Signals.const("Products total")),
						},
						{
							key: "qty",
							heading: Signals.const("Quantity"),
							width: Fixed(96),
							sortable: Bool.True,
							cell: TextCell({ value: |_, row| row.signal().map(|it| it.counted.to_str()) }),
							summary: Summary(Signals.const("Quantity total")),
						},
					],
					selection: MultiRow({
						selected: cells.picked,
						on_toggle: Signals.does([]),
						on_toggle_all: Handle(Signals.handle(|checked| [cells.picked.update(|t| if (checked) t.put(1, {}) else t.remove(1))])),
					}),
				})
				sorted_keys = cells.grid.signal().map(|ctrl| Str.join_with(ctrl.sort_spec().map(|term| term.column), ","))
				csv = cells.grid.signal().map(
					|ctrl| FluentDataGrid.export_csv(
						ctrl,
						[{ key: "item", heading: "A" }, { key: "qty", heading: "B" }],
						[["AA", "BB"]],
						{ line_ending: Lf },
					),
				)
				Signals.element(
					"prim-box",
					[],
					[
						grid("counts", cells.grid),
						grid("other", cells.other),
						Signals.text_s(sorted_keys),
						Signals.text_s(csv),
					],
				)
			},
		),
	)
	(s0, mount, _) = (driver.init)([], [])
	clicks = grid_test_listeners(mount, "click")
	toggle = clicks.get(0)?
	first = clicks.get(1)?
	second = clicks.get(2)?
	drop = grid_test_listeners(mount, "drop").first()?
	(s1, checked, _) = (driver.event)(s0, [], [], toggle.node, toggle.handler, [0, 0])
	(s2, cleared, _) = (driver.event)(s1, [], [], toggle.node, toggle.handler, [0, 0])
	(s3, _, _) = (driver.event)(s2, [], [], first.node, first.handler, [0, 0])
	(s4, sorted, _) = (driver.event)(s3, [], [], second.node, second.handler, [4, 0])
	(_, moved, _) = (driver.event)(s4, [], [], drop.node, drop.handler, "qty\u(0000)item\u(0000)grid-col-6:counts\u(0000)before".to_utf8())
	initial = Str.from_utf8_lossy(mount)
	update = Str.from_utf8_lossy(moved)
	initial.contains("layout-grid-sync")
		and initial.contains("vcell:6:counts:1:1")
		and initial.contains("grid-col-6:counts")
		and initial.contains("vcell:5:other:1:1")
		and initial.contains("grid-col-5:other")
		and Str.from_utf8_lossy(checked).contains("Clear selection")
		and Str.from_utf8_lossy(cleared).contains("Select all")
		and Str.from_utf8_lossy(sorted).contains("item,qty")
		and update.contains("B,A\nBB,AA")
		and update.contains("Paper")
		and update.contains("Products total")
		and (update.split_on("Product").first()?).contains("Quantity")
		and (update.split_on("Paper").first()?).contains("Seven")
		and (update.split_on("Products total").first()?).contains("Quantity total")
}

## Reordering an edited column retains the draft and maps selections and paste to the same keys.
expect {
	keys = ["item", "expected", "counted"]
	coord = { row_key: "1", col: 2 }
	ctrl = FluentDataGrid.GridController.init({ columns: keys })
		.select_cell_only(coord)
		.open_editor(coord, "7")
		.set_draft("8")
		.move_column(keys, "counted", "item", Before)
	cols = keys.map(|key| { key, width: Fixed(100), min_width: 40.0, editable: key == "counted" })
	paste = decode_and_validate_paste(ctrl.close_edit(), Bool.True, cols, "text\u(0000)1\u(0000)0\u(0000)9")?
	ctrl.active_cell() == Active({ row_key: "1", col: 0 })
		and ctrl.editor_state() == Open({ coord: { row_key: "1", col: 0 }, draft: "8", original: "7" })
		and ctrl.is_cell_selected("1", 0)
		and paste.columns == ["counted"]
}

## Grid namespaces fit the drag channel, distinguish separator positions and preserve long IDs.
expect {
	long_id = Str.repeat("orders ", 10)
	a = grid_namespace(long_id)
	b = grid_namespace("${long_id}2")
	a != b and a.count_utf8_bytes() <= 55 and !grid_namespace("a,b").contains(",")
		and "${grid_namespace("a")}:b:c" != "${grid_namespace("a:b")}:c"
}

## FluentDataGrid.tea_view embeds a live Signals DataGrid island inside a TEA view and mounts cleanly.
expect {
	prog = Tea.program({
		init: || ({ selected: NoSelection, last_edit: "" }, Tea.none()),
		update: |m, msg| match msg {
			GridEv(RowSelected(sel)) => ({ ..m, selected: sel }, Tea.none())
			GridEv(CellCommitted({ value, .. })) => ({ ..m, last_edit: value }, Tea.none())
			GridEv(_) => (m, Tea.none())
		},
		view: |m| FluentDataGrid.tea_view({
			id: "tea-stock",
			label: "Inventory",
			columns: [
				FluentDataGrid.TeaColumn.{ key: "item", heading: "Item", sortable: Bool.True },
				FluentDataGrid.TeaColumn.{ key: "qty", heading: "Qty", editable: Bool.True, align: End },
			],
			rows: [
				FluentDataGrid.TeaRow.{ key: "r1", cells: [FluentDataGrid.TeaCell.{ text: "Bolts" }, FluentDataGrid.TeaCell.{ text: "42" }] },
				FluentDataGrid.TeaRow.{ key: "r2", cells: [FluentDataGrid.TeaCell.{ text: "Nuts" }, FluentDataGrid.TeaCell.{ text: "19" }] },
			],
			selection_mode: SingleRow,
			selected_row: m.selected,
			on_event: Handle(|ev| GridEv(ev)),
		}),
	})
	Program.mounts(prog) > 0
}
