import Look

## Wire values for list, grid, wrap, scroll and split builders and their event handlers.
ListWords :: [].{

	## One column as it travels on the wire. Widths are normalized.
	Column : {
		key : Str,
		heading : Str,
		width : [Points(U32), Fill],
		min_width : U32,
		max_width : [Unbounded, AtMost(U32)],
		align : [Leading, Center, Trailing],
		resize : [Resizable, Locked],
		sort : [Unsortable, Sortable],
	}

	## A headerless list or the declared columns of a table.
	Columns : [OneColumn, Columns(List(Column))]

	ColumnProblem : [EmptyColumns, InvalidColumnKey(Str), DuplicateColumnKey(Str)]

	## Encode a static column declaration, clamping its widths.
	columns_word : Columns -> Try(Str, ColumnProblem)
	columns_word = |columns| match columns {
		OneColumn => Ok("one")
		Columns(items) => {
			if items.is_empty() {
				return Err(EmptyColumns)
			}
			var $seen = Dict.with_capacity(items.len())
			var $lines = List.with_capacity(items.len() + 1).append("many")
			for item in items {
				if !valid_column_key(item.key) {
					return Err(InvalidColumnKey(item.key))
				}
				if $seen.contains(item.key) {
					return Err(DuplicateColumnKey(item.key))
				}
				$seen = $seen.insert(item.key, {})
				$lines = $lines.append(column_line(item))
			}
			Ok(Str.join_with($lines, "\n"))
		}
	}

	## Decode a headerless list or its nonempty declaration in source order.
	parse_columns : Str -> Try(Columns, [BadColumns, EmptyColumns, InvalidColumnKey(Str), DuplicateColumnKey(Str)])
	parse_columns = |word| {
		if word == "one" {
			return Ok(OneColumn)
		}
		if word == "many" {
			return Err(EmptyColumns)
		}
		if !word.starts_with("many\n") {
			return Err(BadColumns)
		}
		lines = word.drop_prefix("many\n").split_on("\n")
		var $seen = Dict.with_capacity(lines.len())
		var $columns = List.with_capacity(lines.len())
		for line in lines {
			item = parse_column_line(line)?
			if !valid_column_key(item.key) {
				return Err(InvalidColumnKey(item.key))
			}
			if $seen.contains(item.key) {
				return Err(DuplicateColumnKey(item.key))
			}
			$seen = $seen.insert(item.key, {})
			$columns = $columns.append(item)
		}
		Ok(Columns($columns))
	}

	column_order_word : [Fixed, Reorderable] -> Str
	column_order_word = |order| match order {
		Fixed => "fixed"
		Reorderable => "reorderable"
	}

	remember_word : [Forget, Remember(Str)] -> Try(Str, [EmptyRememberName])
	remember_word = |remember| match remember {
		Forget => Ok("forget")
		Remember("") => Err(EmptyRememberName)
		Remember(name) => Ok("remember:${name}")
	}

	style_word : [Automatic, Inset, FullWidth, Plain, SourceList] -> Str
	style_word = |style| match style {
		Automatic => "automatic"
		Inset => "inset"
		FullWidth => "full-width"
		Plain => "plain"
		SourceList => "source-list"
	}

	stripes_word : [Plain, Striped] -> Str
	stripes_word = |stripes| match stripes {
		Plain => "plain"
		Striped => "striped"
	}

	## The lines under the rows, then those between the columns.
	grid_word : [NoLine, Solid, Dashed], [NoLine, Solid] -> Str
	grid_word = |rows, columns| {
		across = match rows {
			NoLine => "none"
			Solid => "solid"
			Dashed => "dashed"
		}
		down = match columns {
			NoLine => "none"
			Solid => "solid"
		}
		"${across} ${down}"
	}

	selection_shape_word : [Automatic, Square, Pill, Rounded(U32)] -> Str
	selection_shape_word = |shape| match shape {
		Automatic => "automatic"
		Square => "square"
		Pill => "pill"
		Rounded(radius) => "rounded:${radius.to_str()}"
	}

	area_border_word : [Bezel, NoBorder] -> Str
	area_border_word = |border| match border {
		Bezel => "bezel"
		NoBorder => "none"
	}

	## The column and direction the list header displays.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Encode the app's current order for AppKit.
	sort_word : ColumnSort -> Str
	sort_word = |sort| match sort {
		Unsorted => "none"
		Ascending(key) if (valid_sort_key(key)) => "ascending:${key}"
		Descending(key) if (valid_sort_key(key)) => "descending:${key}"
		_ => crash "Ui.list: a sort key must be nonempty and contain no newline"
	}

	## Decode a header request without splitting or trimming the column key.
	parse_sort_event : Str -> Try(ColumnSort, [BadSortEvent(Str)])
	parse_sort_event = |word| {
		if word.starts_with("ascending ") {
			key = word.drop_prefix("ascending ")
			if (valid_sort_key(key)) return Ok(Ascending(key))
		} else if word.starts_with("descending ") {
			key = word.drop_prefix("descending ")
			if (valid_sort_key(key)) return Ok(Descending(key))
		}
		Err(BadSortEvent(word))
	}

	## Whether a label can be edited in place.
	EditingMode : [Editable, Locked]

	editing_mode_word : EditingMode -> Str
	editing_mode_word = |mode| match mode {
		Editable => "editable"
		Locked => "locked"
	}

	parse_editing_mode : Str -> Try(EditingMode, [BadEditingMode(Str)])
	parse_editing_mode = |word| match word {
		"editable" => Ok(Editable)
		"locked" => Ok(Locked)
		_ => Err(BadEditingMode(word))
	}

	## The app owns the visible rows and expansion state of an outline.
	Disclosure : [Leaf, Collapsed, Expanded]
	DiscloseRequest : [Expand, Collapse]

	disclosure_word : Disclosure -> Str
	disclosure_word = |state| match state {
		Leaf => "leaf"
		Collapsed => "collapsed"
		Expanded => "expanded"
	}

	parse_disclosure : Str -> Try(Disclosure, [BadDisclosure(Str)])
	parse_disclosure = |word| match word {
		"leaf" => Ok(Leaf)
		"collapsed" => Ok(Collapsed)
		"expanded" => Ok(Expanded)
		_ => Err(BadDisclosure(word))
	}

	disclose_word : DiscloseRequest -> Str
	disclose_word = |request| match request {
		Expand => "expand"
		Collapse => "collapse"
	}

	parse_disclose : Str -> Try(DiscloseRequest, [BadDiscloseEvent(Str)])
	parse_disclose = |word| match word {
		"expand" => Ok(Expand)
		"collapse" => Ok(Collapse)
		_ => Err(BadDiscloseEvent(word))
	}

	## Whether a row is an ordinary item or a section heading.
	RowKind : [Item, SectionHeader]

	row_kind_word : RowKind -> Str
	row_kind_word = |kind| match kind {
		Item => "item"
		SectionHeader => "section"
	}

	parse_row_kind : Str -> Try(RowKind, [BadRowKind(Str)])
	parse_row_kind = |word| match word {
		"item" => Ok(Item)
		"section" => Ok(SectionHeader)
		_ => Err(BadRowKind(word))
	}

	## How section headings scroll in a list.
	SectionHeaders : [Auto, Floating, Scrolling]

	section_headers_word : SectionHeaders -> Str
	section_headers_word = |policy| match policy {
		Auto => "auto"
		Floating => "floating"
		Scrolling => "scrolling"
	}

	parse_section_headers : Str -> Try(SectionHeaders, [BadSectionHeaders(Str)])
	parse_section_headers = |word| match word {
		"auto" => Ok(Auto)
		"floating" => Ok(Floating)
		"scrolling" => Ok(Scrolling)
		_ => Err(BadSectionHeaders(word))
	}

	## Encode what the user did on a list, as the native table sends it: the
	## gesture's number, the order of the rows that it saw, and the gesture. A
	## place counts from 0.
	gesture_word : Look.AskedGesture -> Str
	gesture_word = |{ number, order, gesture }| {
		text = match gesture {
			Only(place) => "only ${place.to_str()}"
			Toggle(place) => "toggle ${place.to_str()}"
			ToggleAlone(place) => "toggle-alone ${place.to_str()}"
			ToggleFocus => "toggle"
			Extend(place) => "extend ${place.to_str()}"
			Drag({ from, to }) => "drag ${from.to_str()} ${to.to_str()}"
			Everything => "everything"
			Nothing => "nothing"
			Step({ by, extend }) => "${if (extend) "extend-step" else "step"} ${by.to_str()}"
			Activate(Focus) => "activate"
			Activate(At(place)) => "activate ${place.to_str()}"
			Show => "show"
			Menu(place) => "menu ${place.to_str()}"
			Lift(place) => "lift ${place.to_str()}"
			Drop(At(place)) => "drop ${place.to_str()}"
			Drop(End) => "drop"
		}
		"${number.to_str()} ${order.to_str()} ${text}"
	}

	## Read a gesture, only in the form that `gesture_word` writes.
	parse_gesture : Str -> Try(Look.AskedGesture, [BadGesture(Str)])
	parse_gesture = |word| {
		count = |text| U64.from_str(text).map_err(|_| BadGesture(word))
		steps = |text| I64.from_str(text).map_err(|_| BadGesture(word))
		found = match word.split_on(" ") {
			[number, order, .. as rest] => {
				gesture = match rest {
					["only", place] => Only(count(place)?)
					["toggle", place] => Toggle(count(place)?)
					["toggle"] => ToggleFocus
					["toggle-alone", place] => ToggleAlone(count(place)?)
					["extend", place] => Extend(count(place)?)
					["drag", from, to] => Drag({ from: count(from)?, to: count(to)? })
					["everything"] => Everything
					["nothing"] => Nothing
					["step", by] => Step({ by: steps(by)?, extend: Bool.False })
					["extend-step", by] => Step({ by: steps(by)?, extend: Bool.True })
					["activate"] => Activate(Focus)
					["activate", place] => Activate(At(count(place)?))
					["show"] => Show
					["menu", place] => Menu(count(place)?)
					["lift", place] => Lift(count(place)?)
					["drop", place] => Drop(At(count(place)?))
					["drop"] => Drop(End)
					_ => return Err(BadGesture(word))
				}
				{ number: count(number)?, order: count(order)?, gesture }
			}
			_ => return Err(BadGesture(word))
		}
		if (ListWords.gesture_word(found) == word) Ok(found) else Err(BadGesture(word))
	}

	## Read a gesture of a paged list. When the rows have changed places, the list
	## adds the number of the row that the user saw, if it held that row.
	parse_page_gesture : Str -> Try({ asked : Look.AskedGesture, row : [Row(U64), NoRow] }, [BadGesture(Str)])
	parse_page_gesture = |word| match word.split_on(" ") {
		[number, "1", verb, place, row] => {
			asked = ListWords.parse_gesture("${number} 1 ${verb} ${place}") ? |_| BadGesture(word)
			found = U64.from_str(row) ? |_| BadGesture(word)
			if (found.to_str() == row) Ok({ asked, row: Row(found) }) else Err(BadGesture(word))
		}
		_ => Ok({ asked: ListWords.parse_gesture(word)?, row: NoRow })
	}

	## Encode selection for the native table.
	selected_word : [Selected, Unselected] -> Str
	selected_word = |selected| match selected {
		Selected => "true"
		Unselected => "false"
	}

	## Read only the two selection values used by the native table.
	parse_selected_word : Str -> Try([Selected, Unselected], [BadSelectionWord(Str)])
	parse_selected_word = |word| match word {
		"true" => Ok(Selected)
		"false" => Ok(Unselected)
		_ => Err(BadSelectionWord(word))
	}

	TileSize : { width : U32, height : U32 }

	## Encode the two positive dimensions in points.
	tile_size_word : TileSize -> Try(Str, [ZeroTileDimension])
	tile_size_word = |{ width, height }| {
		if width == 0 or height == 0 {
			return Err(ZeroTileDimension)
		}
		Ok("${width.to_str()} ${height.to_str()}")
	}

	parse_tile_size : Str -> Try(TileSize, [BadTileSize(Str)])
	parse_tile_size = |word| {
		if word.count_utf8_bytes() > 21 {
			return Err(BadTileSize(word))
		}
		match word.split_on(" ") {
			[w, h] if decimal(w) and decimal(h) =>
				match (U32.from_str(w), U32.from_str(h)) {
					(Ok(width), Ok(height)) if width > 0 and height > 0 => Ok({ width, height })
					_ => Err(BadTileSize(word))
				}
			_ => Err(BadTileSize(word))
		}
	}

	## Initial window for a table list before its viewport is measured.
	opening_window : U64 -> Look.Window
	opening_window = |count| {
		if count == 0 {
			crash "Ui.table_list: initial_rows must be positive"
		}
		{ start: 0, count }
	}

	## Encode a window request as two unsigned decimal numbers.
	window_word : Look.Window -> Str
	window_word = |{ start, count }| "${start.to_str()} ${count.to_str()}"

	## Read exactly two unsigned decimal numbers with a positive count.
	window_of : Str -> Try(Look.Window, [BadWindow])
	window_of = |word| {
		if word.count_utf8_bytes() > 41 {
			return Err(BadWindow)
		}
		match Str.split_on(word, " ") {
			[start, count] if decimal(start) and decimal(count) =>
				match (U64.from_str(start), U64.from_str(count)) {
					(Ok(s), Ok(c)) if c > 0 => Ok({ start: s, count: c })
					_ => Err(BadWindow)
				}
			_ => Err(BadWindow)
		}
	}

	## Encode the directions a scroll area moves.
	scroll_axis_word : [Vertical, Horizontal, Both] -> Str
	scroll_axis_word = |axis| match axis {
		Vertical => "vertical"
		Horizontal => "horizontal"
		Both => "both"
	}

	## Refuse an unknown scroll axis and retain the word for the diagnostic.
	parse_scroll_axis : Str -> Try([Vertical, Horizontal, Both], [BadScrollAxis(Str)])
	parse_scroll_axis = |word| match word {
		"vertical" => Ok(Vertical)
		"horizontal" => Ok(Horizontal)
		"both" => Ok(Both)
		_ => Err(BadScrollAxis(word))
	}

	## A split arranges its panes across the window or from top to bottom.
	split_axis_word : [SideBySide, Stacked] -> Str
	split_axis_word = |axis| match axis {
		SideBySide => "side-by-side"
		Stacked => "stacked"
	}

	## Encode the native divider style.
	split_divider_word : [Thin, Thick, PaneSplitter] -> Str
	split_divider_word = |divider| match divider {
		Thin => "thin"
		Thick => "thick"
		PaneSplitter => "pane-splitter"
	}

	## The same word travels in the collapsed attribute and the collapse event.
	split_collapse_word : [Expanded, FirstCollapsed, SecondCollapsed] -> Str
	split_collapse_word = |collapsed| match collapsed {
		Expanded => "expanded"
		FirstCollapsed => "first"
		SecondCollapsed => "second"
	}

	## Refuse an unknown word and retain it for the diagnostic.
	parse_split_collapse : Str -> Try([Expanded, FirstCollapsed, SecondCollapsed], [BadSplitCollapse(Str)])
	parse_split_collapse = |word| match word {
		"expanded" => Ok(Expanded)
		"first" => Ok(FirstCollapsed)
		"second" => Ok(SecondCollapsed)
		_ => Err(BadSplitCollapse(word))
	}

	## Whether a sidebar or an inspector is shown.
	pane_state_word : [Shown, Collapsed] -> Str
	pane_state_word = |state| match state {
		Shown => "shown"
		Collapsed => "collapsed"
	}

	## The limits of a pane's width in points, or none where AppKit's own hold.
	pane_widths : [Standard, Between({ min : U32, max : U32 })] -> Try([Unset, Limits({ min : Str, max : Str })], [MinAboveMax])
	pane_widths = |width| match width {
		Standard => Ok(Unset)
		Between({ min, max }) => if (min > max) Err(MinAboveMax) else Ok(Limits({ min: min.to_str(), max: max.to_str() }))
	}

	## Encode a cell's placement within its column.
	column_placement_word : [Leading, Center, Trailing, Fill] -> Str
	column_placement_word = |placement| match placement {
		Leading => "leading"
		Center => "center"
		Trailing => "trailing"
		Fill => "fill"
	}

	## Encode a nonempty list of placements, in column order.
	columns_placement_word : List([Leading, Center, Trailing, Fill]) -> Try(Str, [EmptyFormGridColumns])
	columns_placement_word = |columns|
		if (columns.is_empty()) Err(EmptyFormGridColumns) else Ok(Str.join_with(columns.map(column_placement_word), " "))

	## Decode the nonempty list of placements, rejecting unknown words.
	parse_columns_placement : Str -> Try(List([Leading, Center, Trailing, Fill]), [EmptyFormGridColumns, BadColumnPlacement(Str)])
	parse_columns_placement = |word| {
		if word.is_empty() {
			return Err(EmptyFormGridColumns)
		}
		var $columns = []
		for part in Str.split_on(word, " ") {
			placement = match part {
				"leading" => Leading
				"center" => Center
				"trailing" => Trailing
				"fill" => Fill
				_ => return Err(BadColumnPlacement(part))
			}
			$columns = $columns.append(placement)
		}
		Ok($columns)
	}

	## Encode how text baselines in each row line up.
	baseline_word : [FirstBaseline, LastBaseline, Unaligned] -> Str
	baseline_word = |baseline| match baseline {
		FirstBaseline => "first-baseline"
		LastBaseline => "last-baseline"
		Unaligned => "unaligned"
	}

	## Decode the row's baseline alignment.
	parse_baseline : Str -> Try([FirstBaseline, LastBaseline, Unaligned], [BadGridBaseline(Str)])
	parse_baseline = |word| match word {
		"first-baseline" => Ok(FirstBaseline)
		"last-baseline" => Ok(LastBaseline)
		"unaligned" => Ok(Unaligned)
		_ => Err(BadGridBaseline(word))
	}

	## Encode how a wrapped line uses its spare width.
	wrap_align_word : [Leading, Center, Trailing] -> Str
	wrap_align_word = |align| match align {
		Leading => "leading"
		Center => "center"
		Trailing => "trailing"
	}

	## Encode where a wrapped line places its lower children.
	line_align_word : [Top, Center, Bottom, FirstBaseline] -> Str
	line_align_word = |align| match align {
		Top => "top"
		Center => "center"
		Bottom => "bottom"
		FirstBaseline => "first-baseline"
	}

	## Decode a wrapped line alignment.
	parse_wrap_align : Str -> Try([Leading, Center, Trailing], [BadWrapAlign(Str)])
	parse_wrap_align = |word| match word {
		"leading" => Ok(Leading)
		"center" => Ok(Center)
		"trailing" => Ok(Trailing)
		_ => Err(BadWrapAlign(word))
	}

	## Encode a positive column count or minimum width in points.
	grid_columns_word : [FixedColumns(U32), AutoFill({ min_width : U32 })] -> Try(Str, [ZeroColumnCount, ZeroMinWidth])
	grid_columns_word = |columns| match columns {
		FixedColumns(0) => Err(ZeroColumnCount)
		FixedColumns(count) => Ok("fixed:${count.to_str()}")
		AutoFill({ min_width: 0 }) => Err(ZeroMinWidth)
		AutoFill({ min_width }) => Ok("auto-fill:${min_width.to_str()}")
	}

	## Decode either column strategy, rejecting zero and malformed counts.
	parse_grid_columns : Str -> Try([FixedColumns(U32), AutoFill({ min_width : U32 })], [BadGridColumns(Str)])
	parse_grid_columns = |word| match word.split_on(":") {
		[kind, number] if decimal(number) =>
			match (kind, U32.from_str(number)) {
				("fixed", Ok(count)) if count > 0 => Ok(FixedColumns(count))
				("auto-fill", Ok(width)) if width > 0 => Ok(AutoFill({ min_width: width }))
				_ => Err(BadGridColumns(word))
			}
		_ => Err(BadGridColumns(word))
	}

}

decimal : Str -> Bool
decimal = |word| !word.is_empty() and word.to_utf8().all(|byte| byte >= '0' and byte <= '9')

valid_column_key : Str -> Bool
valid_column_key = |key| {
	if key.is_empty() {
		return Bool.False
	}
	var $after_c2 = Bool.False
	for byte in key.to_utf8() {
		if byte < 32 or byte == 127 or ($after_c2 and byte >= 128 and byte <= 159) {
			return Bool.False
		}
		$after_c2 = byte == 194
	}
	Bool.True
}

valid_sort_key : Str -> Bool
valid_sort_key = |key| !key.is_empty() and !key.contains("\n")

column_line : ListWords.Column -> Str
column_line = |item| {
	min_width = U32.max(item.min_width, 1)
	limit = match item.max_width {
		Unbounded => U32.highest
		AtMost(maximum) => U32.max(min_width, maximum)
	}
	max_width = if (item.max_width == Unbounded) "unbounded" else limit.to_str()
	width = match item.width {
		Points(points) => U32.min(U32.max(points, min_width), limit).to_str()
		Fill => "fill"
	}
	align = ListWords.wrap_align_word(item.align)
	resize = match item.resize {
		Resizable => "resizable"
		Locked => "locked"
	}
	sort = match item.sort {
		Unsortable => "unsortable"
		Sortable => "sortable"
	}
	heading = item.heading.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n").replace_each("\r", "\\r")
	"${item.key}\t${width}\t${min_width.to_str()}\t${max_width}\t${align}\t${resize}\t${sort}\t${heading}"
}

parse_column_line : Str -> Try(ListWords.Column, [BadColumns])
parse_column_line = |line| match line.split_on("\t") {
	[key, wide, lower, upper, alignment, resizing, sorting, escaped] => {
		width = if (wide == "fill") Fill else Points(column_width(wide)?)
		min_width = column_width(lower)?
		max_width = if (upper == "unbounded") Unbounded else AtMost(column_width(upper)?)
		limit = match max_width {
			Unbounded => U32.highest
			AtMost(cap) => cap
		}
		within = match width {
			Points(points) => min_width <= points and points <= limit
			Fill => min_width <= limit
		}
		if min_width == 0 or !within {
			return Err(BadColumns)
		}
		align = ListWords.parse_wrap_align(alignment) ? |_| BadColumns
		resize = match resizing {
			"resizable" => Resizable
			"locked" => Locked
			_ => return Err(BadColumns)
		}
		sort = match sorting {
			"unsortable" => Unsortable
			"sortable" => Sortable
			_ => return Err(BadColumns)
		}
		heading = unescape_heading(escaped)?
		Ok({ key, heading, width, min_width, max_width, align, resize, sort })
	}
	_ => Err(BadColumns)
}

column_width : Str -> Try(U32, [BadColumns])
column_width = |word| if (decimal(word)) U32.from_str(word).map_err(|_| BadColumns) else Err(BadColumns)

unescape_heading : Str -> Try(Str, [BadColumns])
unescape_heading = |word| {
	bytes = word.to_utf8()
	var $plain = List.with_capacity(bytes.len())
	var $escaped = Bool.False
	for byte in bytes {
		if $escaped {
			unescaped = match byte {
				'\\' => '\\'
				't' => 9
				'n' => 10
				'r' => 13
				_ => return Err(BadColumns)
			}
			$plain = $plain.append(unescaped)
			$escaped = Bool.False
		} else if byte == '\\' {
			$escaped = Bool.True
		} else if byte == 13 {
			return Err(BadColumns)
		} else {
			$plain = $plain.append(byte)
		}
	}
	if $escaped {
		return Err(BadColumns)
	}
	Ok(Str.from_utf8_lossy($plain))
}

expect ListWords.window_of("40 120") == Ok({ start: 40, count: 120 })
expect ListWords.window_of(ListWords.window_word({ start: 18446744073709551615, count: 18446744073709551615 })) == Ok({ start: 18446744073709551615, count: 18446744073709551615 })
expect ["", "40", "40 0", "-1 10", "40 12 0", " 40 12", "+40 12", "40 1_2", "40 １２", "18446744073709551616 1"].all(|word| ListWords.window_of(word) == Err(BadWindow))

## Every event value agrees with the corresponding split attribute.
expect [Expanded, FirstCollapsed, SecondCollapsed].all(|value| ListWords.parse_split_collapse(ListWords.split_collapse_word(value)) == Ok(value))

## An unknown value must never silently expand a pane.
expect ListWords.parse_split_collapse("left") == Err(BadSplitCollapse("left"))

## A row that left the page is known by its number.
expect ListWords.parse_page_gesture("3 1 only 9 120") == Ok({ asked: { number: 3, order: 1, gesture: Only(9) }, row: Row(120) })
expect ListWords.parse_page_gesture("3 0 step -1") == Ok({ asked: { number: 3, order: 0, gesture: Step({ by: -1, extend: Bool.False }) }, row: NoRow })
expect ["3 0 only 9 120", "3 1 only 9 +1", "3 1 only 9 1 2"].all(|word| ListWords.parse_page_gesture(word) == Err(BadGesture(word)))

expect ListWords.pane_widths(Standard) == Ok(Unset)
	and ListWords.pane_widths(Between({ min: 180, max: 180 })) == Ok(Limits({ min: "180", max: "180" }))
	and ListWords.pane_widths(Between({ min: 181, max: 180 })) == Err(MinAboveMax)

expect [Automatic, Square, Pill, Rounded(6)].map(ListWords.selection_shape_word) == ["automatic", "square", "pill", "rounded:6"]

## Each pair of lines has a word of its own.
expect [(NoLine, NoLine), (Solid, NoLine), (Dashed, NoLine), (NoLine, Solid), (Solid, Solid), (Dashed, Solid)].map(|(rows, columns)| ListWords.grid_word(rows, columns)) == ["none none", "solid none", "dashed none", "none solid", "solid solid", "dashed solid"]
