import pf.Canvas
import pf.Engine
import pf.Ui

## The benchmark's configuration and the pure edits its commands make.
##
## A spec picks the scenario and its size by seeding local storage, which
## the app reads at boot:
##
## ```
## (setup (local-storage "bench-scenario" "list") (local-storage "bench-size" "1000"))
## ```
Bench := [].{
	Scenario : [Breadth, Depth, List, Grid, Tree, TreeTable, Combo, ComboTable, Churn, Rate, Appearance, LongText, PackagedFont, MixedScript, Images, Shader, Effects, Windows, CanvasFirstFrame, CanvasPan, CanvasRecolour, CanvasHoverSweep]

	Config : { scenario : Scenario, size : U64 }

	## Which rows the views keep and in which order.
	Query : { reverse : Bool, evens : Bool }

	scenario_key : Str
	scenario_key = "bench-scenario"

	size_key : Str
	size_key = "bench-size"

	## Each scenario's name in specs, in the order the README lists them.
	names : List((Str, Scenario))
	names = [
		("breadth", Breadth),
		("depth", Depth),
		("list", List),
		("grid", Grid),
		("tree", Tree),
		("tree-table", TreeTable),
		("combo", Combo),
		("combo-table", ComboTable),
		("churn", Churn),
		("rate", Rate),
		("appearance", Appearance),
		("long-text", LongText),
		("packaged-font", PackagedFont),
		("mixed-script", MixedScript),
		("images", Images),
		("shader", Shader),
		("effects", Effects),
		("windows", Windows),
		("canvas-first-frame", CanvasFirstFrame),
		("canvas-pan-120-frames", CanvasPan),
		("canvas-recolour", CanvasRecolour),
		("canvas-hover-sweep", CanvasHoverSweep),
	]

	## The largest size a spec may ask for. Depth stays under the host's
	## wire nesting limit, and a canvas's first frame goes up to 300,000
	## vertices.
	limit : Scenario -> U64
	limit = |scenario| match scenario {
		Depth => 96
		CanvasFirstFrame => 300_000
		_ => 200_000
	}

	## The canvas scenarios size their marks, not the table, so they mount
	## no rows.
	row_count : Config -> U64
	row_count = |config| match config.scenario {
		CanvasFirstFrame | CanvasPan | CanvasRecolour | CanvasHoverSweep => 0
		_ => config.size
	}

	parse : Try(Str, [Missing]), Try(Str, [Missing]) -> Config
	parse = |wanted_name, size| {
		scenario = match wanted_name {
			Ok(wanted) => names.find_first(|(known, _)| known == wanted).map_ok(|(_, value)| value) ?? Breadth
			Err(Missing) => Breadth
		}
		requested = match size {
			Ok(text) => U64.from_str(text.trim()) ?? 8
			Err(Missing) => 8
		}
		{ scenario, size: requested.max(1).min(limit(scenario)) }
	}

	from_boot : Engine.Boot -> Config
	from_boot = |boot| parse(Engine.boot_storage(boot, scenario_key), Engine.boot_storage(boot, size_key))

	name : Scenario -> Str
	name = |scenario| names.find_first(|(_, value)| value == scenario).map_ok(|(known, _)| known) ?? "breadth"

	## One row per item, keyed from zero, each with a revision count.
	items : U64 -> Engine.Table(U64, U64)

	## Built with from_list: a fold of Table.insert copies the table on every
	## insert, which made a 100,000-row mount take 40 s in Roc alone.
	items = |size| Engine.Table.from_list((0.U64).until(size).fold([], |rows, key| rows.append({ key, row: 0 }))) ?? Engine.Table.empty({})

	change_one : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_one = |table| table.update(0, |value| value + 1)

	## Every tenth row: a change whose size grows with the app.
	change_tenth : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_tenth = |table| table.update_all(|key, value| if (key % 10 == 0) value + 1 else value)

	change_all : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
	change_all = |table| table.update_all(|_, value| value + 1)

	keep : Query, U64 -> Bool
	keep = |query, key| !query.evens or key % 2 == 0

	## The placement of a row: reversing flips the order of every row.
	rank : Query, U64 -> U64
	rank = |query, key| if (query.reverse) U64.highest - key else key

	plan : Query -> Engine.QueryPlan(U64, U64, (U64, U64))
	plan = |query| Engine.sort_by({ keep: |key, _| keep(query, key), sort: |key, _| rank(query, key) })

	## The rows a whole-list control such as a combo box or tree shows.
	ordered : Engine.Table(U64, U64), Query -> List({ key : U64, row : U64 })
	ordered = |table, query| {
		kept = table.to_list().keep_if(|entry| keep(query, entry.key))
		kept.sort_with(
			|left, right| {
				a = rank(query, left.key)
				b = rank(query, right.key)
				if (a < b) Before else if (a > b) After else Same
			},
		)
	}

	## Every tenth row is a branch and the nine after it are its leaves.
	branch_of : U64 -> U64
	branch_of = |key| key - key % 10

	## Branches before their leaves, keeping the query's order within each.
	tree_order : List({ key : U64, row : U64 }) -> List({ key : U64, row : U64 })
	tree_order = |entries| {
		leaves = entries.fold(
			Dict.empty(),
			|groups, entry| if (entry.key % 10 == 0) groups else groups.insert(branch_of(entry.key), (groups.get(branch_of(entry.key)) ?? []).append(entry)),
		)
		entries.keep_if(|entry| entry.key % 10 == 0).fold([], |out, branch| out.append(branch).concat(leaves.get(branch.key) ?? []))
	}

	is_branch : U64 -> Bool
	is_branch = |key| key % 10 == 0

	parent : U64 -> [Root, ChildOf(Str)]
	parent = |key| if (is_branch(key)) Root else ChildOf(branch_of(key).to_str())

	tree_node : { key : U64, row : U64 } -> Ui.TreeNode
	tree_node = |entry| {
		key: entry.key.to_str(),
		label: label(entry.key, entry.row),
		parent: parent(entry.key),
	}

	branches : List({ key : U64, row : U64 }) -> Set(Str)
	branches = |entries| Set.from_list(entries.keep_if(|entry| entry.key % 10 == 0).map(|entry| entry.key.to_str()))

	label : U64, U64 -> Str
	label = |key, value| "Item ${key.to_str()}: ${value.to_str()}"

	## The revision of one row, or zero once it has been filtered out.
	revision : Engine.Table(U64, U64), U64 -> U64
	revision = |table, key| table.get(key) ?? 0

	## Words of ordinary prose, enough to wrap across many lines.
	words : U64 -> Str
	words = |count| {
		vocabulary = ["native", "windows", "wrap", "measure", "layout", "paragraph", "signal", "update"]
		picked = (0.U64).until(count).fold([], |out, index| out.append(vocabulary.get(index % vocabulary.len()) ?? "word"))
		Str.join_with(picked, " ")
	}

	## Latin, Greek, Cyrillic, Arabic, Hebrew, Devanagari, CJK and emoji in one
	## label, so the text layout falls back across fonts and directions.
	mixed : U64, U64 -> Str
	mixed = |key, value| "${key.to_str()} Ünïcødé Ελληνικά Кириллица العربية עברית हिन्दी 日本語 한국어 🙂 ${value.to_str()}"

	## A small solid raster whose colour follows the row's revision.
	pixels : U64 -> List(U8)
	pixels = |value| {
		shade = (value * 40 % 256).to_u8_wrap()
		(0.U64).until(16).fold([], |bytes, _| bytes.concat([shade, 128, 255 - shade, 255]))
	}

	## Vertices per polyline of `polylines`.
	run_length : U64
	run_length = 1000

	## `count` vertices as polylines of up to `run_length` vertices, one
	## per world row, with a jagged deterministic trace. `runs` holds each
	## polyline's end vertex offset.
	polylines : U64 -> { x : List(F32), y : List(F32), runs : List(U32) }
	polylines = |count| {
		xs = (0.U64).until(count).fold([], |out, index| out.append((index % run_length).to_f32()))
		ys = (0.U64).until(count).fold([], |out, index| out.append((index // run_length * 2).to_f32() + ((index * 7919) % 100).to_f32() / 100))
		ends = (1.U64).until(polyline_count(count) + 1).fold([], |out, run| out.append((run * run_length).min(count).to_u32_wrap()))
		{ x: xs, y: ys, runs: ends }
	}

	polyline_count : U64 -> U64
	polyline_count = |count| (count + run_length - 1) // run_length

	## The world rectangle `polylines(count)` fills: width, then height.
	polyline_extent : U64 -> (F32, F32)
	polyline_extent = |count| (run_length.to_f32(), (polyline_count(count) * 2).max(1).to_f32())

	## The side of the smallest square grid that holds `count` tiles.
	columns : U64 -> U64
	columns = |count| {
		var $side = 1.U64
		while $side * $side < count {
			$side = $side + 1
		}
		$side
	}

	## The top-left corner of tile `index` on a grid `side` tiles wide.
	tile_corner : U64, U64 -> (F32, F32)
	tile_corner = |side, index| ((index % side).to_f32(), (index // side).to_f32())

	## `count` square tiles on a grid, one unit apart and 0.8 units wide,
	## each closed so it fills and picks as a polygon.
	tiles : U64 -> List(Canvas.Geometry.Feature)
	tiles = |count| {
		side = columns(count)
		(0.U64).until(count).fold(
			[],
			|out, index| {
				(x, y) = tile_corner(side, index)
				out.append({ id: index.to_u32_wrap(), path: [MoveTo(x, y), LineTo(x + 0.8, y), LineTo(x + 0.8, y + 0.8), LineTo(x, y + 0.8), Close] })
			},
		)
	}

	## One categorical colour per tile, shifted by `phase` so every
	## recolour changes every tile.
	tile_colors : U64, U64 -> List(Canvas.MarkColor)
	tile_colors = |count, phase| {
		hues = Canvas.data_viz(Light)
		(0.U64).until(count).fold([], |out, index| out.append(Color(Canvas.data_viz_hue(hues, index + phase))))
	}
}

expect Bench.parse(Ok("list"), Ok("1000")) == { scenario: List, size: 1000 }
expect Bench.parse(Ok("depth"), Ok("1000")) == { scenario: Depth, size: 96 }
expect Bench.parse(Err(Missing), Ok("zero")) == { scenario: Breadth, size: 8 }
expect Bench.parse(Ok("unknown"), Ok("0")) == { scenario: Breadth, size: 1 }
expect Bench.names.all(|(known, scenario)| Bench.name(scenario) == known)
expect Bench.revision(Bench.change_one(Bench.items(3)), 0) == 1
expect Bench.revision(Bench.change_tenth(Bench.items(21)), 20) == 1
expect Bench.revision(Bench.change_tenth(Bench.items(21)), 5) == 0
expect Bench.revision(Bench.change_all(Bench.items(4)), 3) == 1
expect Bench.ordered(Bench.items(5), { reverse: Bool.True, evens: Bool.True }).map(|entry| entry.key) == [4, 2, 0]
expect Bench.tree_order(Bench.ordered(Bench.items(12), { reverse: Bool.True, evens: Bool.False })).map(|entry| entry.key) == [10, 11, 0, 9, 8, 7, 6, 5, 4, 3, 2, 1]
expect Bench.words(3) == "native windows wrap"
expect Bench.pixels(1).len() == 64
expect Bench.parse(Ok("canvas-first-frame"), Ok("300000")) == { scenario: CanvasFirstFrame, size: 300_000 }
expect Bench.row_count({ scenario: CanvasRecolour, size: 500 }) == 0
expect Bench.polylines(2500).runs == [1000, 2000, 2500]
expect Bench.polylines(2500).y.len() == 2500
expect Bench.polyline_extent(2500) == (1000, 6)
expect Bench.columns(10) == 4
expect Bench.tiles(10).len() == 10
expect Bench.tile_colors(3, 0) != Bench.tile_colors(3, 1)
