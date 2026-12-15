## A bounded VT screen. A read boundary may land inside a UTF-8 scalar,
## escape sequence or control string. Keep the parser with the screen.
VtGrid :: {
	size : Size,
	lines : List(List(Cell)),
	cursor : Cursor,
	saved : Cursor,
	visibility : [Visible, Hidden],
	ink : Ink,
	parser : Parser,
}.{
	Size : { columns : U64, rows : U64 }
	Cursor : { x : U64, y : U64 }
	Color : [Theme, Indexed(U8), Rgb(U8, U8, U8)]
	Ink : { fg : Color, bg : Color, intensity : [Normal, Bold], polarity : [Regular, Inverse] }
	Cell : { text : Str, ink : Ink }

	## Keep at least one row and column. Cap a screen at 320 by 120 cells.
	new : Size -> VtGrid
	new = |requested| {
		size = bounded(requested)
		VtGrid.{
			size,
			lines: List.repeat([], size.rows),
			cursor: origin,
			saved: origin,
			visibility: Visible,
			ink: normal,
			parser: Text,
		}
	}

	## Resize clips the bottom and right edges. ConPTY sends reflowed content.
	resize : VtGrid, Size -> VtGrid
	resize = |grid, requested| {
		size = bounded(requested)
		kept = grid.lines.take_first(size.rows).map(|line| line.take_first(size.columns))
		{
			..grid,
			size,
			lines: kept.concat(List.repeat([], size.rows - kept.len())),
			cursor: clamp(grid.cursor, size),
			saved: clamp(grid.saved, size),
		}
	}

	dimensions : VtGrid -> Size
	dimensions = |grid| grid.size

	feed : VtGrid, List(U8) -> VtGrid
	feed = |grid, bytes| bytes.fold(grid, step)

	cursor : VtGrid -> [Hidden, At(Cursor)]
	cursor = |grid| match grid.visibility {
		Hidden => Hidden
		Visible => At(clamp(grid.cursor, grid.size))
	}

	lines : VtGrid -> List(List(Cell))
	lines = |grid| grid.lines

	copy : VtGrid -> Str
	copy = |grid| Str.join_with(grid.lines.map(|line| Str.join_with(line.map(|cell| cell.text), "").trim_end()), "\n").trim_end()

	is_eq : _
}

Parser : [
	Text,
	Utf8({ bytes : List(U8), remaining : U8 }),
	Escape,
	CharacterSet,
	StringControl,
	StringEscape,
	Csi(List(U8)),
	IgnoreCsi,
]

origin : VtGrid.Cursor
origin = { x: 0, y: 0 }

normal : VtGrid.Ink
normal = { fg: Theme, bg: Theme, intensity: Normal, polarity: Regular }

blank : VtGrid.Cell
blank = { text: " ", ink: normal }

bounded : VtGrid.Size -> VtGrid.Size
bounded = |size| { columns: size.columns.max(1).min(320), rows: size.rows.max(1).min(120) }

clamp : VtGrid.Cursor, VtGrid.Size -> VtGrid.Cursor
clamp = |cursor, size| { x: cursor.x.min(size.columns - 1), y: cursor.y.min(size.rows - 1) }

step : VtGrid, U8 -> VtGrid
step = |grid, byte| match grid.parser {
	Text => plain(grid, byte)
	Utf8({ bytes, remaining }) => {
		if byte < 128 or byte >= 192 {
			return plain(put({ ..grid, parser: Text }, "\u(FFFD)"), byte)
		}
		next = bytes.append(byte)
		if remaining == 1 {
			put({ ..grid, parser: Text }, Str.from_utf8(next) ?? "\u(FFFD)")
		} else {
			{ ..grid, parser: Utf8({ bytes: next, remaining: remaining - 1 }) }
		}
	}
	Escape => match byte {
		'[' => { ..grid, parser: Csi([]) }
		']' | 'P' | '_' | '^' => { ..grid, parser: StringControl }
		'(' | ')' => { ..grid, parser: CharacterSet }
		'7' => { ..grid, parser: Text, saved: grid.cursor }
		'8' => { ..grid, parser: Text, cursor: grid.saved }
		'c' => VtGrid.new(grid.size)
		'D' => down({ ..grid, parser: Text })
		'E' => down({ ..grid, parser: Text, cursor: { x: 0, y: grid.cursor.y } })
		_ => { ..grid, parser: Text }
	}
	CharacterSet => { ..grid, parser: Text }
	StringControl => match byte {
		7 => { ..grid, parser: Text }
		27 => { ..grid, parser: StringEscape }
		_ => grid
	}
	StringEscape => if (byte == '\\') { ..grid, parser: Text } else { ..grid, parser: StringControl }
	Csi(bytes) => if byte >= 64 and byte <= 126 {
		command({ ..grid, parser: Text }, { bytes, final: byte })
	} else if bytes.len() >= 96 {
		{ ..grid, parser: IgnoreCsi }
	} else {
		{ ..grid, parser: Csi(bytes.append(byte)) }
	}
	IgnoreCsi => if (byte >= 64 and byte <= 126) { ..grid, parser: Text } else grid
}

plain : VtGrid, U8 -> VtGrid
plain = |grid, byte| {
	{ x, y } = grid.cursor
	match byte {
		27 => { ..grid, parser: Escape }
		'\r' => { ..grid, cursor: { x: 0, y } }
		'\n' | 11 | 12 => down({ ..grid, cursor: clamp(grid.cursor, grid.size) })
		8 => { ..grid, cursor: { x: x - x.min(1), y } }
		9 => { ..grid, cursor: { x: (x // 8 * 8 + 8).min(grid.size.columns - 1), y } }
		_ if byte < 32 or byte == 127 => grid
		_ if byte < 128 => put(grid, Str.from_utf8_lossy([byte]))
		_ if byte < 194 or byte > 244 => put(grid, "\u(FFFD)")
		_ => { ..grid, parser: Utf8({ bytes: [byte], remaining: if (byte < 224) 1 else if (byte < 240) 2 else 3 }) }
	}
}

down : VtGrid -> VtGrid
down = |grid| {
	{ x, y } = grid.cursor
	if y + 1 < grid.size.rows {
		{ ..grid, cursor: { x, y: y + 1 } }
	} else {
		{ ..grid, lines: grid.lines.drop_first(1).append([]) }
	}
}

put : VtGrid, Str -> VtGrid
put = |before, text| {
	grid = if before.cursor.x >= before.size.columns {
		down({ ..before, cursor: { x: 0, y: before.cursor.y } })
	} else before
	{ x, y } = grid.cursor
	cell = { text, ink: grid.ink }
	line = grid.lines.get(y) ?? crash "cursor outside grid"
	changed = if x < line.len() {
		line.set(x, cell) ?? crash "cursor outside line"
	} else {
		line.concat(List.repeat(blank, x - line.len())).append(cell)
	}
	{ ..grid, lines: grid.lines.set(y, changed) ?? crash "cursor outside grid", cursor: { x: x + 1, y } }
}

command : VtGrid, { bytes : List(U8), final : U8 } -> VtGrid
command = |grid, { bytes, final }| {
	if bytes.first() == Ok('?') {
		return match (bytes, final) {
			(['?', '2', '5'], 'l') => { ..grid, visibility: Hidden }
			(['?', '2', '5'], 'h') => { ..grid, visibility: Visible }
			_ => grid
		}
	}
	params = Str.from_utf8_lossy(bytes).split_on(";").map(|s| U32.from_str(s).map_ok(U32.to_u64) ?? 0)
	first = params.first() ?? 0
	count = first.max(1)
	{ x, y } = clamp(grid.cursor, grid.size)
	right = grid.size.columns - 1
	bottom = grid.size.rows - 1
	match final {
		'A' => { ..grid, cursor: { x, y: y - y.min(count) } }
		'B' => { ..grid, cursor: { x, y: (y + count).min(bottom) } }
		'C' => { ..grid, cursor: { x: (x + count).min(right), y } }
		'D' => { ..grid, cursor: { x: x - x.min(count), y } }
		'G' | '`' => { ..grid, cursor: { x: (count - 1).min(right), y } }
		'd' => { ..grid, cursor: { x, y: (count - 1).min(bottom) } }
		'H' | 'f' => { ..grid, cursor: { x: ((params.get(1) ?? 1).max(1) - 1).min(right), y: (count - 1).min(bottom) } }
		'm' => { ..grid, ink: colors(grid.ink, params) }
		's' => { ..grid, saved: grid.cursor }
		'u' => { ..grid, cursor: grid.saved }
		'K' | 'J' | 'X' => {
			line = grid.lines.get(y) ?? []
			changed = if final == 'X' {
				line.take_first(x).concat(List.repeat(blank, count.min(grid.size.columns - x))).concat(line.drop_first(x + count))
			} else match first {
				0 => line.take_first(x)
				1 => List.repeat(blank, x + 1).concat(line.drop_first(x + 1))
				2 | 3 => []
				_ => line
			}
			lines = grid.lines.set(y, changed) ?? crash "cursor outside grid"
			if final == 'J' {
				match first {
					0 => { ..grid, lines: lines.take_first(y + 1).concat(List.repeat([], bottom - y)) }
					1 => { ..grid, lines: List.repeat([], y).concat(lines.drop_first(y)) }
					2 | 3 => { ..grid, lines: List.repeat([], grid.size.rows) }
					_ => grid
				}
			} else { ..grid, lines }
		}
		_ => grid
	}
}

colors : VtGrid.Ink, List(U64) -> VtGrid.Ink
colors = |ink, params| match params {
	[] => ink
	[38, 5, index, .. as rest] => colors({ ..ink, fg: Indexed(index.min(255).to_u8_wrap()) }, rest)
	[48, 5, index, .. as rest] => colors({ ..ink, bg: Indexed(index.min(255).to_u8_wrap()) }, rest)
	[38, 2, r, g, b, .. as rest] => colors({ ..ink, fg: Rgb(r.to_u8_wrap(), g.to_u8_wrap(), b.to_u8_wrap()) }, rest)
	[48, 2, r, g, b, .. as rest] => colors({ ..ink, bg: Rgb(r.to_u8_wrap(), g.to_u8_wrap(), b.to_u8_wrap()) }, rest)
	[value, .. as rest] => colors(
		match value {
			0 => normal
			1 => { ..ink, intensity: Bold }
			22 => { ..ink, intensity: Normal }
			7 => { ..ink, polarity: Inverse }
			27 => { ..ink, polarity: Regular }
			39 => { ..ink, fg: Theme }
			49 => { ..ink, bg: Theme }
			_ if value >= 30 and value <= 37 => { ..ink, fg: Indexed((value - 30).to_u8_wrap()) }
			_ if value >= 90 and value <= 97 => { ..ink, fg: Indexed((value - 82).to_u8_wrap()) }
			_ if value >= 40 and value <= 47 => { ..ink, bg: Indexed((value - 40).to_u8_wrap()) }
			_ if value >= 100 and value <= 107 => { ..ink, bg: Indexed((value - 92).to_u8_wrap()) }
			_ => ink
		},
		rest,
	)
}

## An incomplete UTF-8 sequence and ANSI color can span reads.
expect {
	grid = VtGrid.new({ columns: 5, rows: 2 }).feed([27, '[', '3']).feed(['2', 'm', 0xC3]).feed([0xA9])
	first = grid.lines().first()?.first()?
	first == { text: "\u(E9)", ink: { ..normal, fg: Indexed(2) } }
}

## A long line wraps on the next printable character, then scrolls.
expect VtGrid.new({ columns: 3, rows: 2 }).feed("abcdefg".to_utf8()).copy() == "def\ng"

## Cursor positioning and erase to end preserve the preceding cells.
expect VtGrid.new({ columns: 6, rows: 2 }).feed("abcde".to_utf8()).feed([27, '[', '1', ';', '3', 'H', 27, '[', 'K', 'x']).copy() == "abx"

## Unterminated strings, bad bytes and large coordinates stay bounded.
expect VtGrid.new({ columns: 3, rows: 1 }).feed([27, '[', '9', '9', 'G', 255, 27, ']', 'a']).copy() == "  \u(FFFD)"

## Resizing hides clipped cells and clamps the cursor.
expect VtGrid.new({ columns: 3, rows: 2 }).feed("abcd".to_utf8()).resize({ columns: 2, rows: 1 }).cursor() == At({ x: 1, y: 0 })
