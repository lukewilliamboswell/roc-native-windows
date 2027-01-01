import Canvas
import ChartCore
import Effect
import FluentTokens
import Geometry
import Look
import MarkIds
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]
import SystemFacts
import Tea
import TeaUi

## Shared geometry, diagnostics and linked interaction for charts and diagrams.
##
## **When to use:** Keep selection, an accessible table and an exported chart in sync.
## **Where to start:** Mount a plan with `Viz.view`. Use its rows for the table
## and call `Viz.svg` on that same plan when the user requests an export.
Viz := [].{

	## Position in the plan’s coordinate system, measured from the top left.
	Point := { x : F32, y : F32 }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## The top-left corner and extent of a box in plan coordinates.
	Rect := { x : F32, y : F32, w : F32, h : F32 }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Anchor the label at `(x, y)`. The default centres text at size 12.
	TextProps := { x : F32, y : F32, text : Str, anchor : Canvas.LabelAnchor ?? Center, size : F32 ?? 12.0 }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Use the same geometry for drawing on screen and exporting to SVG.
	Shape : [Box(Rect), Dot({ x : F32, y : F32, r : F32 }), Line(List(Point)), Polygon(List(Point)), Text(TextProps)]

	## Give a selectable shape the key of its data row. Use `series` and `part` to distinguish marks within that row.
	Mark := {
		shape : Shape,
		key : Str ?? "",
		label : Str ?? "",
		series : Str ?? "",
		part : Str ?? "",
		query : Str ?? "",
		token : Str ?? "@viz.1",
		stroke : F32 ?? 1.5,
		foreground : Bool ?? Bool.False,
		dash : List(F32) ?? [],
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## An accessible alternative to a plotted item. List cell text in the same order as the plan’s columns.
	Row := { key : Str, label : Str, cells : List(Str) }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Review these diagnostics before exporting. A key identifies the affected item when one is available.
	Issue := { key : Str ?? "", code : Str, message : Str, severity : [Warning, Error] ?? Warning }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Share a single revision of the geometry, labels and ordered data between the view, table and SVG export.
	Plan := {
		width : F32,
		height : F32,
		title : Str,
		description : Str ?? "",
		revision : U64 ?? 0,
		marks : List(Mark),
		columns : List(Str) ?? [],
		rows : List(Row) ?? [],
		issues : List(Issue) ?? [],
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Select a whole entity, a part of it or a group defined by a query at a particular revision.
	Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]

	## Keep selection local to the view or supply a `Controlled` selection shared with another view.
	Props(ctx) := {
		plan : Signal(ctx, Plan),
		height : Look.SizeSpec ?? Fixed(360),
		width : Look.Width ?? Fill,
		selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Options for [Viz.tea_view]. Keep selection local inside the island or
	## supply a `Controlled` selection backed by TEA `model` and `msg`.
	TeaProps(msg) := {
		key : Str ?? "viz",
		height : Look.SizeSpec ?? Fixed(360),
		width : Look.Width ?? Fill,
		selection : [Local, Controlled({ value : Pick, on_change : Pick -> msg })] ?? Local,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## `Wire.Sendable` props payload accepted by [Viz.island].
	IslandProps : {
		plan : Plan,
		height : Look.SizeSpec,
		width : [Fixed(U32), Fill],
		controlled : Bool,
		selected : Pick,
		reference : Str,
		test_id : Str,
	}

	## Attach to all marks of a key or just one part. Supplying another key
	## in to spans the combined bounds. Positions follow the data on replan.
	Note := {
		key : Str,
		part : Str ?? "",
		to : Str ?? "",
		text : Str ?? "",
		style : [Label, Outline, Bracket, Brace, Band, Benchmark, Event, Numbered(U32)] ?? Label,
		placement : [Above, Below, Before, After] ?? Above,
		token : Str ?? "@viz.title",
	}

	## Add guided notes to the plan used for display and export. Missing anchors
	## produce warnings without emitting their text. Call layout after annotate
	## to check the final labels against measured widths.
	annotate : Plan, List(Note) -> Plan
	annotate = |plan, notes| {
		if notes.is_empty() {
			return plan
		}
		var $targets = Set.empty()
		for note in notes {
			$targets = $targets.insert((note.key, note.part))
			if !note.to.is_empty() {
				$targets = $targets.insert((note.to, note.part))
			}
		}
		var $anchors = Dict.empty()
		for mark in plan.marks {
			parts = if (mark.key.is_empty()) [] else if (mark.part.is_empty()) [""] else ["", mark.part]
			for part in parts {
				target = (mark.key, part)
				if $targets.contains(target) {
					match mark_bounds(mark) {
						Ok(box) => {
							bounds = union_rect($anchors.get(target) ?? box, box)
							$anchors = $anchors.insert(target, bounds)
						}
						Err(_) => {}
					}
				}
			}
		}
		var $marks = plan.marks
		var $issues = plan.issues
		for note in notes {
			last = if (note.to.is_empty()) note.key else note.to
			match ($anchors.get((note.key, note.part)), $anchors.get((last, note.part))) {
				(Ok(a), Ok(b)) => {
					result = draw_note(note, union_rect(a, b), plan.width, plan.height)
					$marks = $marks.concat(result.marks)
					if result.tight {
						$issues = $issues.append(Issue.{ key: note.key, code: "annotation-fit", message: "Reserve more space or shorten the note." })
					}
				}
				(start, _) => {
					missing = if (start.is_ok()) last else note.key
					$issues = $issues.append(Issue.{ key: missing, code: "stale-annotation", message: "Choose an anchor visible in this revision." })
				}
			}
		}
		{ ..plan, marks: $marks, issues: $issues }
	}

	## Extract the business key without exposing an array index.
	key : Pick -> Str
	key = |pick| match pick {
		Cleared => ""
		Entity(k) => k
		Part(p) => p.key
		Group(g) => g.key
	}

	## A filtered selection remains valid. A removed key or expired group loses its selection.
	SelectionState : [Empty, Visible, Filtered, Removed, Expired]

	## Pass all known keys and the visible subset after a refresh. Keep the returned `value` so filtered rows can reappear and stale groups clear once.
	reconcile : Pick, { revision : U64, known : Set(Str), visible : Set(Str) } -> { state : SelectionState, value : Pick }
	reconcile = |pick, data| {
		k = Viz.key(pick)
		match pick {
			Cleared => { state: Empty, value: Cleared }
			Group(g) if g.revision != data.revision => { state: Expired, value: Cleared }
			_ if !data.known.contains(k) => { state: Removed, value: Cleared }
			_ if !data.visible.contains(k) => { state: Filtered, value: pick }
			_ => { state: Visible, value: pick }
		}
	}

	## Width estimate in DIPs for headless layout. Supply measured widths to
	## layout_with when exact font metrics are available.
	measure : Str, F32 -> F32
	measure = |text, size| text.to_utf8().fold(0.0.F32, |total, b| total + advance(b) * size)

	## Shorten a label only at UTF-8 boundaries. Preserve the full name in rows.
	fit_label : Str, F32, F32 -> Str
	fit_label = |text, width, size| {
		if width <= 0 or size <= 0 {
			return ""
		}
		if Viz.measure(text, size) <= width {
			return text
		}
		tail = Viz.measure("…", size)
		if tail > width {
			return ""
		}
		bytes = text.to_utf8()
		var $used = tail
		var $i = 0.U64
		for b in bytes {
			$used = $used + advance(b) * size
			if $used > width {
				break
			}
			$i = $i + 1
		}
		Str.concat(Str.from_utf8(bytes.take_first($i)) ?? "", "…")
	}

	## Measure this label at the requested text size. Return widths in the same order as the requests.
	Metric : { text : Str, size : F32 }

	## One request per distinct label and size. Pass this batch to System.measure_labels! in a worker.
	requests : Plan -> List(Metric)
	requests = |plan| {
		var $keys = Set.empty()
		var $metrics = []
		for m in plan.marks {
			match m.shape {
				Text(t) => {
					k = (t.text, t.size.to_bits())
					if !$keys.contains(k) {
						$metrics = $metrics.append({ text: t.text, size: t.size })
						$keys = $keys.insert(k)
					}
				}
				_ => {}
			}
		}
		$metrics
	}

	## Validate layout using deterministic estimates.
	layout : Plan -> Plan
	layout = |plan| Viz.layout_with(plan, [])

	## Widths follow requests order. Missing metrics use estimates. Diagnostics
	## keep the business key and never contain the actual label.
	layout_with : Plan, List(F32) -> Plan
	layout_with = |plan, measured| {
		{ widths, index } = label_metrics(plan, measured)
		var $issues = plan.issues
		var $taken = index
		for mark in plan.marks {
			match mark.shape {
				Text(t) => {
					w = widths.get((t.text, t.size.to_bits())) ?? 0.0
					h = t.size * 1.25
					rect = label_rect(t, w, h)
					if rect.x < 0 or rect.y < 0 or rect.x + w > plan.width or rect.y + h > plan.height {
						$issues = $issues.append(Issue.{ key: mark.key, code: "label-bounds", message: "Reserve a wider label margin or move the label into the table." })
					}
					if $taken.has_overlap(rect) {
						$issues = $issues.append(Issue.{ key: mark.key, code: "label-overlap", message: "Use a leader or reserve a separate text column." })
					}
					$taken = $taken.insert(rect)
				}
				_ => {}
			}
		}
		{ ..plan, issues: $issues }
	}

	## Required and unkeyed labels take priority, followed by the focused item.
	## Missing widths use estimates.
	Reflow := {
		required : Set(Str) ?? Set.empty(),
		focus : Pick ?? Cleared,
		widths : List(F32) ?? [],
	}

	## Fit labels on a fresh plan for each page size. Only labels with an accessible row alternative may be omitted.
	reflow : Plan, Reflow -> Plan
	reflow = |plan, options| {
		{ widths, index } = label_metrics(plan, options.widths)
		chosen = Viz.key(options.focus)
		rows = Set.from_list(plan.rows.map(|r| r.key))
		var $taken = index
		var $issues = plan.issues
		var $marks = plan.marks.keep_if(
			|m| match m.shape {
				Text(_) => Bool.False
				_ => Bool.True
			},
		)
		var $labels = List.with_capacity(plan.marks.len() - $marks.len())
		for pass in [Required, Focused, Ordinary] {
			for mark in plan.marks {
				match mark.shape {
					Text(t) => {
						priority = if mark.key.is_empty() or options.required.contains(mark.key) or !rows.contains(mark.key) {
							Required
						} else if mark.key == chosen {
							Focused
						} else {
							Ordinary
						}
						if priority == pass {
							w = widths.get((t.text, t.size.to_bits())) ?? 0.0
							h = t.size * 1.25
							slot = $taken.available({ t, w, h, width: plan.width, height: plan.height })
							if priority == Required or slot.is_ok() {
								$taken = $taken.insert(label_rect(slot ?? t, w, h))
							}
							match slot {
								Ok(placed) => {
									area = label_rect(placed, w, h)
									if placed != t {
										$marks = $marks.append(Mark.{ shape: Line([{ x: t.x, y: t.y }, { x: t.x.max(area.x).min(area.x + w), y: t.y.max(area.y).min(area.y + h) }]), token: mark.token, stroke: 1 })
									}
									$labels = $labels.append({ ..mark, shape: Text(placed) })
								}
								Err(_) if priority == Required => {
									$labels = $labels.append(mark)
									$issues = $issues.append(Issue.{ severity: Error, key: mark.key, code: "required-label", message: "Increase the page size or reserve a column for the required label." })
								}
								Err(_) => {
									$issues = $issues.append(Issue.{ key: mark.key, code: "label-in-table", message: "Read the full value in the accompanying table." })
								}
							}
						}
					}
					_ => {}
				}
			}
		}
		{ ..plan, marks: $marks.concat($labels), issues: $issues }
	}

	## Alias for [Viz.view] matching the `*.signals_view` convention across visualization modules.
	signals_view : Props(ctx) -> Elem(ctx)
	signals_view = view

	## Project a plan to a retained canvas. A controlled selection can be shared
	## with a table or another view that uses the same business keys.
	view : Props(ctx) -> Elem(ctx)
	view = |props| match props.selection {
		Controlled(c) => mount(props.plan, c.value, c.on_change, props.width, props.height, props.reference, props.test_id)
		Local => Signals.state(Cleared, |selected| mount(props.plan.lift(), selected.signal(), selected.set_value(|_, v| v), props.width, props.height, props.reference, props.test_id))
	}

	## Live Signals-inside-TEA island mounting a [Viz.Plan] canvas.
	island : Tea.Island(IslandProps, Pick)
	island = Tea.island_store({
		start: || viz_island_store.sending([
			viz_island_cells.emit.sent_by(
				Signals.on_post(
					|ev| [Effect.command(Tea.emit_to_tea(ev))],
					Signals.ignore({}),
				),
			),
		]),
		view: || {
			p_sig = viz_island_cells.props.signal()
			Signals.when(
				p_sig.map(|p| p.controlled),
				|| mount_island(
					p_sig,
					p_sig.map(|p| p.selected),
					Signals.handle_by(
						p_sig.map(|p| p.controlled),
						|is_ctrl, pick| if (is_ctrl) [viz_island_cells.emit.post(pick)] else [],
					),
				),
				|| Signals.state(
					Cleared,
					|local| mount_island(
						p_sig.lift(),
						local.signal(),
						local.set_value(|_, v| v),
					),
				),
			)
		},
		on_props: Signals.handle(|p| [viz_island_cells.props.set(p)]),
	})

	## Render a pure [Viz.Plan] inside a TEA `view` using a live [Viz.island].
	tea_view : Plan, TeaProps(msg) -> TeaUi.View(msg)
	tea_view = |plan, props| {
		w : [Fixed(U32), Fill]
		w = match props.width {
			Fixed(n) => Fixed(n)
			Fill => Fill
		}
		(controlled, selected, on_emit) = match props.selection {
			Local => (Bool.False, Cleared, |_| crash "unreachable: Viz.tea_view emitted while Local")
			Controlled(c) => (Bool.True, c.value, c.on_change)
		}
		Tea.island({
			key: props.key,
			props: {
				plan,
				height: props.height,
				width: w,
				controlled,
				selected,
				reference: props.reference,
				test_id: props.test_id,
			},
			mount: island,
			on_emit,
		})
	}

	## Deterministic vector export using the default light palette.
	svg : Plan -> Str
	svg = |plan| ChartCore.emit_svg(Viz.scene(plan, FluentTokens.default_light.data_viz), {})

	## Use the app's light, dark or high-contrast colors for marks and map features.
	## Frame coordinates stay in DIPs. Set output_scale explicitly when writing SVG.
	scene_for : Plan, SystemFacts -> ChartCore.VectorScene
	scene_for = |plan, facts| {
		theme = FluentTokens.derive(facts)
		render(plan, theme.data_viz, theme.map)
	}

	## Use custom chart colors with the default map theme. Use scene_for
	## when geographic features also need to follow system colors.
	scene : Plan, Canvas.DataVizTokens -> ChartCore.VectorScene
	scene = |plan, palette| render(plan, palette, FluentTokens.default_light.map)
}

render : Viz.Plan, Canvas.DataVizTokens, FluentTokens.MapTokens -> ChartCore.VectorScene
render = |plan, palette, geo| {
	var $items = []
	for kind in paint_order {
		for m in plan.marks {
			if layer_key(m) == kind {
				$items = $items.append(vector_item(m, palette, geo))
			}
		}
	}
	ChartCore.VectorScene.{
		width: plan.width,
		height: plan.height,
		title: plan.title,
		description: plan.description,
		columns: plan.columns,
		metadata: plan.rows.map(|r| { key: r.key, label: r.label, cells: r.cells }),
		background: SolidBg(palette.paper),
		items: $items,
	}
}

# The retained and vector adapters use the same stacking order.
paint_order : List(Str)
paint_order = ["guide-polygons", "polygons", "guide-lines", "lines", "guide-boxes", "boxes", "guide-overlay-lines", "overlay-lines", "guide-dots", "dots", "center", "left", "right", "top", "bottom", "tl", "tr", "bl", "br"]

layer_key : Viz.Mark -> Str
layer_key = |m| match m.shape {
	Polygon(_) => if (m.key.is_empty()) "guide-polygons" else "polygons"
	Line(_) if m.foreground => if (m.key.is_empty()) "guide-overlay-lines" else "overlay-lines"
	Line(_) => if (m.key.is_empty()) "guide-lines" else "lines"
	Box(_) => if (m.key.is_empty()) "guide-boxes" else "boxes"
	Dot(_) => if (m.key.is_empty()) "guide-dots" else "dots"
	Text(t) => match t.anchor {
		Center => "center"
		Left => "left"
		Right => "right"
		Top => "top"
		Bottom => "bottom"
		TopLeft => "tl"
		TopRight => "tr"
		BottomLeft => "bl"
		BottomRight => "br"
	}
}

color : Str, Canvas.DataVizTokens, FluentTokens.MapTokens -> Canvas.Rgba
color = |token, palette, geo| {
	(name, alpha) = match token.split_first("*") {
		Ok({ before, after }) => (before, (F32.from_str(after) ?? 1.0).max(0).min(1))
		Err(_) => (token, 1.0)
	}
	c = base_color(name, palette, geo)
	{ ..c, a: (c.a.to_f32() * alpha).round_to_i64_try().map_ok(|v| v.to_u8_wrap()) ?? c.a }
}

base_color : Str, Canvas.DataVizTokens, FluentTokens.MapTokens -> Canvas.Rgba
base_color = |token, palette, geo| match token {
	"@map.land" => geo.land
	"@map.water" => geo.water
	"@map.land.stroke" => geo.land_stroke
	"@map.separator" => geo.separator
	"@map.selection" => geo.selection
	"@map.label" => geo.label
	"@map.label.halo" => geo.label_halo
	"@map.scalebar.bg" => geo.scalebar_bg
	"@map.scalebar.ink" => geo.scalebar_ink
	"@viz.paper" => palette.paper
	"@viz.gridline" => palette.gridline
	"@viz.axis" => palette.axis
	"@viz.label" => palette.label
	"@viz.title" => palette.title
	"@viz.crosshair" => palette.crosshair
	"@viz.positive" => palette.positive
	"@viz.negative" => palette.negative
	"@viz.brush.fill" => palette.brush_fill
	"@viz.brush.stroke" => palette.brush_stroke
	_ => {
		i = U64.from_str(token.split_on(".").last() ?? "1") ?? 1
		idx = i.max(1) - 1
		if token.starts_with("@viz.div.") {
			palette.diverging.get(idx) ?? palette.label
		}
		else if token.starts_with("@viz.seq.") {
			palette.sequential.get(idx) ?? palette.label
		}
		else {
			FluentTokens.categorical(palette, idx)
		}
	}
}

polygon : List(Viz.Point) -> List(Geometry.PathEl)
polygon = |points| points.map_with_index(|p, i| if (i == 0) MoveTo(p.x, p.y) else LineTo(p.x, p.y)).append(Close)

vector_item : Viz.Mark, Canvas.DataVizTokens, FluentTokens.MapTokens -> ChartCore.VectorItem
vector_item = |m, palette, geo| {
	ink = color(m.token, palette, geo)
	paint = ChartCore.VectorPaint.{ fill: SolidFill(ink) }
	match m.shape {
		Box(b) => VRect({ x: b.x, y: b.y, w: b.w, h: b.h, paint })
		Dot(d) => VCircle({ cx: d.x, cy: d.y, r: d.r, paint })
		Line(points) => VPolyline({ points: points.map(|p| { x: p.x, y: p.y }), paint: { stroke: SolidStroke({ color: ink, width: m.stroke, dash: m.dash }) } })
		Polygon(points) => VPath({ elements: polygon(points), paint })
		Text(t) => VText({ x: t.x, y: t.y, text: t.text, font_family: "Segoe UI", font_size: t.size, color: ink, anchor: t.anchor })
	}
}

# Keep a separate coordinate lookup for each revision. A 32-bit id is the
# size of the Canvas wire format. Resolve collisions within a plan before
# installing the columns, never by searching for a matching label.
Entry : { id : U32, mark : Viz.Mark }

Hit : { layer : Str, pick : Viz.Pick }

Index : { entries : List(Entry), picks : Dict(U32, Hit) }

hash_key : Str -> U32
hash_key = |s| s.to_utf8().fold(5381.U32, |h, b| (h.to_u64() * 33 + b.to_u64()).to_u32_wrap())

index_plan : Viz.Plan -> Index
index_plan = |plan| {
	keyed = plan.marks.keep_if(|m| !m.key.is_empty())
	identity = |m| (layer_key(m), m.key, m.series, m.part, m.query)
	ids = MarkIds.assign(
		keyed,
		{
			bucket: |m| hash_key(Str.inspect((plan.revision, identity(m)))),
			same: |a, b| identity(a) == identity(b),
			identity: |m| Str.inspect(identity(m)),
		},
	)
	var $picks = Dict.empty()
	var $entries = List.with_capacity(plan.marks.len())
	for m in plan.marks {
		var $id = $entries.len().to_u32_wrap()
		if !m.key.is_empty() {
			$id = ids.get($picks.len()) ?? crash "one ID per keyed mark"
			pick = if !m.query.is_empty() {
				Group({ key: m.key, query: m.query, revision: plan.revision })
			} else if m.part.is_empty() and m.series.is_empty() {
				Entity(m.key)
			} else {
				Part({ key: m.key, series: m.series, part: m.part })
			}
			$picks = $picks.insert($id, { layer: layer_key(m), pick })
		}
		$entries = $entries.append({ id: $id, mark: m })
	}
	{ entries: $entries, picks: $picks }
}

advance : U8 -> F32
advance = |byte| {
	if byte >= 128 and byte < 192 {
		return 0.0
	}
	if byte >= 192 {
		return 1.05
	}
	match byte {
		'i' | 'j' | 'l' | '!' | ',' | '.' | ' ' | ':' | '|' => 0.35
		'M' | 'W' | 'w' | 'm' | '@' | '%' => 0.98
		_ => if (byte >= 'A' and byte <= 'Z') 0.74 else 0.61
	}
}

# Label tiles are at least as large as any label in this plan. A rectangle
# touches at most four tiles. Store chains of indices in one append-only list
# so adding labels to a crowded tile never copies its previous entries.
Tile : (I64, I64)

Link : [Empty, At(U64)]

LabelIndex := {
	tile_width : F32,
	tile_height : F32,
	heads : List(Link),
	entries : List({ rect : Viz.Rect, next : Link }),
}.{
	tiles : LabelIndex, Viz.Rect -> List(Tile)
	tiles = |index, rect| {
		x = tile_coord(rect.x / index.tile_width)
		right = tile_coord((rect.x + rect.w) / index.tile_width)
		y = tile_coord(rect.y / index.tile_height)
		bottom = tile_coord((rect.y + rect.h) / index.tile_height)
		if x == right {
			if (y == bottom) [(x, y)] else [(x, y), (x, bottom)]
		} else if y == bottom {
			[(x, y), (right, y)]
		} else {
			[(x, y), (right, y), (x, bottom), (right, bottom)]
		}
	}

	has_overlap : LabelIndex, Viz.Rect -> Bool
	has_overlap = |index, rect| {
		for key in index.tiles(rect) {
			var $link = index.heads.get(bucket(key, index.heads.len())) ?? crash "has_overlap: bucket index within table"
			while $link != Empty {
				match $link {
					At(i) => {
						entry = index.entries.get(i) ?? crash "has_overlap: invalid label index"
						if overlaps(rect, entry.rect) {
							return Bool.True
						}
						$link = entry.next
					}
					Empty => break
				}
			}
		}
		Bool.False
	}

	available : LabelIndex, { t : Viz.TextProps, w : F32, h : F32, width : F32, height : F32 } -> Try(Viz.TextProps, [NoRoom])
	available = |index, { t, w, h, width, height }| {
		# Try the original point, then either side of the anchor.
		candidates = [t, { ..t, y: t.y - h - 4 }, { ..t, y: t.y + h + 4 }, { ..t, x: t.x + w / 2 + 6, anchor: Center }, { ..t, x: t.x - w / 2 - 6, anchor: Center }]
		candidates.find_first(
			|candidate| {
				rect = label_rect(candidate, w, h)
				rect.x >= 0 and rect.y >= 0 and rect.x + w <= width and rect.y + h <= height and !index.has_overlap(rect)
			},
		).map_err(|_| NoRoom)
	}

	insert : LabelIndex, Viz.Rect -> LabelIndex
	insert = |index, rect| {
		keys = index.tiles(rect)
		var $heads = index.heads
		var $entries = index.entries
		for key in keys {
			i = bucket(key, $heads.len())
			next = $heads.get(i) ?? crash "insert: bucket index within table"
			$heads = $heads.set(i, At($entries.len())) ?? crash "insert: bucket index within table"
			$entries = $entries.append({ rect, next })
		}
		LabelIndex.{ tile_width: index.tile_width, tile_height: index.tile_height, heads: $heads, entries: $entries }
	}
}

# Collisions only add candidate rectangles. The final test always uses
# the unrounded coordinates. Keep both products inside I64 for any tile.
bucket : Tile, U64 -> U64
bucket = |(x, y), count| (x * 73856093 + y * 19349663).to_u64_wrap() % count

tile_coord : F32 -> I64
tile_coord = |v| v.max(-1.0e8).min(1.0e8).round_to_i64_try() ?? 0

label_metrics : Viz.Plan, List(F32) -> { widths : Dict((Str, U32), F32), index : LabelIndex }
label_metrics = |plan, measured| {
	requests = Viz.requests(plan)
	var $widths = Dict.with_capacity(requests.len())
	var $w = 1.F32
	var $h = 1.F32
	var $i = 0.U64
	for req in requests {
		w = match measured.get($i) {
			Ok(v) if v.is_finite() and v >= 0 => v
			_ => Viz.measure(req.text, req.size)
		}
		$widths = $widths.insert((req.text, req.size.to_bits()), w)
		$w = $w.max(w)
		$h = $h.max(req.size * 1.25)
		$i = $i + 1
	}
	# Reserve space for labels only. A large point cloud can have very few.
	count = plan.marks.fold(
		0.U64,
		|n, mark| match mark.shape {
			Text(_) => n + 1
			_ => n
		},
	)
	index = LabelIndex.{
		tile_width: $w * 1.5,
		tile_height: $h * 1.5,
		heads: List.repeat(Empty, 2 * count + 1),
		entries: List.with_capacity(4 * count),
	}
	{ widths: $widths, index }
}

label_rect : Viz.TextProps, F32, F32 -> Viz.Rect
label_rect = |t, w, h| {
	x = match t.anchor {
		Left | TopLeft | BottomLeft => t.x
		Right | TopRight | BottomRight => t.x - w
		_ => t.x - w / 2.0
	}
	y = match t.anchor {
		Top | TopLeft | TopRight => t.y
		Bottom | BottomLeft | BottomRight => t.y - h
		_ => t.y - h / 2.0
	}
	Viz.Rect.{ x, y, w, h }
}

overlaps : Viz.Rect, Viz.Rect -> Bool
overlaps = |a, b| a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

union_rect : Viz.Rect, Viz.Rect -> Viz.Rect
union_rect = |a, b| {
	x = a.x.min(b.x)
	y = a.y.min(b.y)
	Viz.Rect.{ x, y, w: (a.x + a.w).max(b.x + b.w) - x, h: (a.y + a.h).max(b.y + b.h) - y }
}

mark_bounds : Viz.Mark -> Try(Viz.Rect, [Empty])
mark_bounds = |mark| match mark.shape {
	Box(b) => Ok(b)
	Dot(d) => Ok(Viz.Rect.{ x: d.x - d.r, y: d.y - d.r, w: d.r * 2, h: d.r * 2 })
	Text(t) => Ok(label_rect(t, Viz.measure(t.text, t.size), t.size * 1.25))
	Line(points) | Polygon(points) => {
		first = points.first() ? |_| Empty
		Ok(points.fold(Viz.Rect.{ x: first.x, y: first.y, w: 0, h: 0 }, |box, p| union_rect(box, Viz.Rect.{ x: p.x, y: p.y, w: 0, h: 0 })))
	}
}

draw_note : Viz.Note, Viz.Rect, F32, F32 -> { marks : List(Viz.Mark), tight : Bool }
draw_note = |note, bounds, width, height| {
	left = (bounds.x - 3).max(1).min(width - 1)
	top = (bounds.y - 3).max(1).min(height - 1)
	right = (bounds.x + bounds.w + 3).min(width - 1).max(left)
	bottom = (bounds.y + bounds.h + 3).min(height - 1).max(top)
	x = (left + right) / 2
	y = (top + bottom) / 2
	caption = match note.style {
		Numbered(n) => "${n.to_str()}. ${note.text}"
		_ => note.text
	}
	label = Viz.fit_label(caption, width - 4, 12)
	half = Viz.measure(label, 12) / 2
	base = Viz.Mark.{ key: note.key, part: note.part, label: caption, token: note.token, stroke: 1.5, foreground: Bool.True, shape: Line([]) }
	var $marks = []
	match note.style {
		Outline => {
			$marks = $marks.append({ ..base, shape: Line([{ x: left, y: top }, { x: right, y: top }, { x: right, y: bottom }, { x: left, y: bottom }, { x: left, y: top }]) })
		}
		Band => {
			$marks = $marks.append({ ..base, shape: Polygon([{ x: left, y: top }, { x: right, y: top }, { x: right, y: bottom }, { x: left, y: bottom }]), token: "${note.token}*0.12" })
		}
		Benchmark => {
			$marks = $marks.append({ ..base, shape: Line([{ x: 0, y }, { x: width, y }]), dash: [5, 3] })
		}
		Event => {
			$marks = $marks.append({ ..base, shape: Line([{ x, y: 0 }, { x, y: height }]), dash: [3, 3] })
		}
		Bracket | Brace => {
			vertical = note.placement == Before or note.placement == After
			low = if (vertical) top else left
			high = if (vertical) bottom else right
			mid = (low + high) / 2
			edge = match note.placement {
				Above => top
				Below => bottom
				Before => left
				After => right
			}
			dir = if (note.placement == Above or note.placement == Before) -1.F32 else 1.F32
			point = |v, step| {
				offset = (edge + dir * step).min((if (vertical) width else height) - 1).max(1)
				if (vertical) Viz.Point.{ x: offset, y: v } else Viz.Point.{ x: v, y: offset }
			}
			r = ((high - low) / 4).min(4)
			points = if note.style == Brace {
				[point(low, 0), point(low + r, 4), point(mid - r, 4), point(mid, 8), point(mid + r, 4), point(high - r, 4), point(high, 0)]
			} else {
				[point(low, 0), point(low, 5), point(high, 5), point(high, 0)]
			}
			$marks = $marks.append({ ..base, shape: Line(points) })
		}
		Label | Numbered(_) => {}
	}
	gap = if (note.style == Bracket or note.style == Brace) 11.F32 else 4.F32
	center = match note.placement {
		Above => Viz.Point.{ x, y: top - gap - 8 }
		Below => Viz.Point.{ x, y: bottom + gap + 8 }
		Before => Viz.Point.{ x: left - gap - half, y }
		After => Viz.Point.{ x: right + gap + half, y }
	}
	tx = center.x.max(half + 2).min(width - half - 2)
	ty = center.y.max(8).min(height - 8)
	if !label.is_empty() and height >= 16 {
		$marks = $marks.append({ ..base, shape: Text({ x: tx, y: ty, text: label }) })
	}
	tight = !caption.is_empty() and (label != caption or ty != center.y or tx != center.x)
	{ marks: $marks, tight }
}

resolve_hit : Dict(U32, Hit), Str, U32 -> Try(Viz.Pick, [UnknownMark])
resolve_hit = |picks, layer_name, id| {
	hit = picks.get(id) ? |_| UnknownMark
	if (hit.layer == layer_name) Ok(hit.pick) else Err(UnknownMark)
}

mount : Signal(ctx, Viz.Plan), Signal(ctx, Viz.Pick), HandlerOf(ctx, Viz.Pick), Look.Width, Look.SizeSpec, Str, Str -> Elem(ctx)
mount = |plan, selected, change, width, height, reference, test_id| {
	index = plan.map(index_plan)
	selected_key = selected.map(Viz.key)
	current = { picks: index.map(|idx| idx.picks), selected }.Signal
	activate = change.from_payload_by(
		current,
		|s, event| match event {
			Ok(ev) if ev.kind == Click => resolve_hit(s.picks, ev.layer, ev.id) ?? s.selected
			_ => s.selected
		},
	)
	layers = paint_order.map(
		|kind| {
			entries = index.map(|idx| idx.entries.keep_if(|e| layer_key(e.mark) == kind))
			layer(kind, entries, selected_key)
		},
	)
	Canvas.view(
		{
			world: plan.map(|p| Canvas.world_rect(0.0, 0.0, p.width.max(1.0), p.height.max(1.0))),
			description: Described({ label: plan.map(|p| p.title), details: plan.map(|p| if (p.description.is_empty()) NoDetails else Details(p.description)) }),
			interaction: Interactive({ on_mark: Activate(activate) }),
			width,
			height,
			reference,
			test_id,
		},
		layers,
	)
}

Glyph : { x : F32, y : F32, w : F32, h : F32, text : Str }

glyph : Entry -> Glyph
glyph = |e| match e.mark.shape {
	Box(b) => { x: b.x, y: b.y, w: b.w, h: b.h, text: "" }
	Dot(d) => { x: d.x, y: d.y, w: d.r * 2.0, h: 0.0, text: "" }
	Text(t) => { x: t.x, y: t.y, w: t.size, h: 0.0, text: t.text }
	_ => { x: 0.0, y: 0.0, w: 0.0, h: 0.0, text: "" }
}

paths : List(Entry) -> Canvas.GeometrySource
paths = |entries| {
	if entries.is_empty() {
		return NoGeometry
	}
	features = entries.map(
		|e| {
			path = match e.mark.shape {
				Polygon(ps) => polygon(ps)
				Line(ps) => ps.map_with_index(|p, i| if (i == 0) MoveTo(p.x, p.y) else LineTo(p.x, p.y))
				_ => []
			}
			{ id: e.id, path }
		},
	)
	match Geometry.build(features) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
}

label_anchor : Str -> Canvas.LabelAnchor
label_anchor = |kind| match kind {
	"left" => Left
	"right" => Right
	"top" => Top
	"bottom" => Bottom
	"tl" => TopLeft
	"tr" => TopRight
	"bl" => BottomLeft
	"br" => BottomRight
	_ => Center
}

layer_title : Str -> Str
layer_title = |key| match key {
	"lines" | "overlay-lines" => "Connections"
	"polygons" => "Regions"
	"boxes" => "Items"
	_ => "Points"
}

accessible_label : Viz.Mark -> Str
accessible_label = |mark| {
	name = if (mark.label.is_empty()) mark.key else mark.label
	qualifiers = [mark.series, mark.part].keep_if(|s| !s.is_empty())
	if (qualifiers.is_empty()) name else Str.join_with([name].concat(qualifiers), ", ")
}

# Guides retain their geometry and paint order in both adapters. Keep them
# out of pointer hit testing and the keyboard and accessibility trees.
layer : Str, Signal(ctx, List(Entry)), Signal(ctx, Str) -> Canvas.Layer(ctx)
layer = |layer_name, entries, selected| {
	key = match layer_name.split_first("guide-") {
		Ok({ after, .. }) => after
		Err(_) => layer_name
	}
	guide = key != layer_name
	glyphs = entries.map(|es| es.map(glyph))
	x = glyphs.map(|gs| gs.map(|g| g.x))
	y = glyphs.map(|gs| gs.map(|g| g.y))
	sizes = glyphs.map(|gs| gs.map(|g| g.w))
	colors = entries.map(|es| es.map(|e| Token(e.mark.token)))
	labels = entries.map(|es| es.map(|e| accessible_label(e.mark)))
	ids = Ids(entries.map(|es| es.map(|e| e.id)))
	a11y = if (guide) Unlabelled else Labelled({ name: layer_title(key), role_description: "Data item", labels })
	widths = { entries, selected }.Signal.map(
		|s| s.entries.map(
			|e| {
				active = !s.selected.is_empty() and e.mark.key == s.selected
				if key == "lines" or key == "overlay-lines" {
					e.mark.stroke + (if (active) 2.0 else 0.0)
				} else if active {
					2.5
				} else {
					0.0
				}
			},
		),
	)
	match key {
		"lines" | "overlay-lines" => Canvas.Layer.{
			key: layer_name,
			ids,
			a11y,
			kind: Shapes(entries.map(paths)),
			stroke: PerMark(colors),
			stroke_width: PerMark(widths),
			pick: if (guide) NotPickable else PickStroke,
			join: Round,
			dash_palette: [[], [5.0, 3.0], [2.0, 2.0]],
			dash_index: PerMark(entries.map(|es| es.map(|e| if (e.mark.dash.is_empty()) 0 else if ((e.mark.dash.first() ?? 5.0) < 4.0) 2 else 1))),
		}
		"boxes" | "dots" | "polygons" => {
			kind = match key {
				"boxes" => Rects({ x, y: PerMark(y), w: PerMark(sizes), h: PerMark(glyphs.map(|gs| gs.map(|g| g.h))) })
				"dots" => Symbols({ symbol: Signals.const(InlineGeometry(Geometry.unit_circle)), x, y, size: PerMark(sizes), size_space: World })
				_ => Shapes(entries.map(paths))
			}
			Canvas.Layer.{ key: layer_name, kind, ids, a11y, fill: PerMark(colors), stroke: Same(Signals.const(Token("@viz.title"))), stroke_width: PerMark(widths), pick: if (guide) NotPickable else PickFill }
		}
		_ => Canvas.Layer.{
			key,
			kind: Labels({ x, y, text: glyphs.map(|gs| gs.map(|g| g.text)), font_size: PerMark(sizes), anchor: label_anchor(key), collide: NoCollide, numerals: Tabular }),
			fill: PerMark(colors),
		}
	}
}

## Guides neither consume business IDs nor become keyboard targets.
expect {
	guide = Viz.Mark.{ shape: Line([{ x: 0, y: 0 }, { x: 10, y: 10 }]) }
	line = { ..guide, key: "q1", label: "Q1 revenue", series: "Forecast", part: "gap" }
	plan = Viz.Plan.{ width: 80, height: 80, title: "Sales", marks: [guide, line, line, line] }
	idx = index_plan(plan)
	layer_key(guide) == "guide-lines" and layer_key(line) == "lines"
		and accessible_label(line) == "Q1 revenue, Forecast, gap"
		and idx.picks.len() == 3
		and idx.entries.drop_first(1).all(|e| idx.picks.contains(e.id))
}

## Reordering never redirects a pick, and an old generation is ignored.
expect {
	mark = Viz.Mark.{ key: "freight", shape: Box({ x: 0, y: 0, w: 10, h: 10 }) }
	p = Viz.Plan.{ width: 200, height: 100, title: "Q1", marks: [mark, { ..mark, key: "sales" }] }
	a = index_plan(p)
	b = index_plan({ ..p, marks: [{ ..mark, key: "sales" }, mark] })
	c = index_plan({ ..p, revision: 1 })
	match a.entries.first() {
		Ok(e) => resolve_hit(b.picks, "boxes", e.id) == Ok(Entity("freight")) and !c.picks.contains(e.id)
		_ => Bool.False
	}
}

## Text metrics can be supplied once for repeated labels. Keep semantic labels intact.
expect {
	m = Viz.Mark.{ key: "rent", shape: Text({ x: 20, y: 20, text: "Rent" }) }
	p = Viz.Plan.{ title: "Income & expenses", width: 120, height: 80, marks: [m, m] }
	fitted = Viz.layout_with(p, [28.0])
	Viz.requests(p).len() == 1 and fitted.issues.map(|issue| issue.code) == ["label-overlap"] and Viz.svg(p).contains("Income &amp; expenses") and Viz.fit_label("東京駅", 27, 12) == "東…"
}

## Keyed notes follow geometry through reorder and never reveal stale text.
expect {
	a = Viz.Mark.{ key: "q1", shape: Dot({ x: 25, y: 40, r: 2 }) }
	b = Viz.Mark.{ key: "q2", shape: Box({ x: 100, y: 35, w: 10, h: 10 }) }
	p = Viz.Plan.{ width: 160, height: 90, title: "Change", revision: 2, marks: [b, a] }
	notes = [Viz.Note.{ key: "q1", to: "q2", style: Bracket, text: "Plan" }, Viz.Note.{ key: "q2", style: Outline }, Viz.Note.{ key: "q1", to: "q3", text: "private" }]
	result = Viz.annotate(p, notes)
	svg = Viz.svg(result)
	result.revision == 2 and result.marks.len() == 5 and result.issues.map(|issue| (issue.code, issue.key)) == [("stale-annotation", "q3")]
		and result.marks.drop_first(2) == Viz.annotate({ ..p, marks: [a, b] }, notes).marks.drop_first(2)
		and svg.contains("Plan") and !svg.contains("private")
}

expect {
	m = Viz.Mark.{ key: "a", part: "end", shape: Line([{ x: 20, y: 24 }, { x: 50, y: 35 }]) }
	p = Viz.Plan.{ width: 120, height: 80, title: "Window", marks: [m] }
	options = Viz.Note.{ key: "a", part: "end", placement: After }
	result = Viz.annotate(p, [{ ..options, style: Brace }, { ..options, style: Event }, { ..options, style: Benchmark }, { ..options, style: Band }, { ..options, style: Numbered(1), text: "Peak" }, { ..options, part: "start", text: "invalid" }])
	result.issues.map(|issue| issue.code) == ["stale-annotation"] and result.marks.len() == 6 and Viz.svg(result).contains("1. Peak")
}

## Filtering is reversible, but a removed row and a stale group clear once.
expect {
	input = { revision: 2.U64, known: Set.from_list(["a"]), visible: Set.empty() }
	pick = Part({ key: "a", series: "Forecast", part: "end" })
	g = Group({ key: "a", query: "above", revision: 1 })
	removed = Viz.reconcile(Entity("b"), input)
	Viz.reconcile(pick, input) == { state: Filtered, value: pick } and removed.state == Removed and Viz.reconcile(removed.value, input).state == Empty and Viz.reconcile(g, input).state == Expired
}

## A mandatory translated total wins over an optional label in a tight layout.
expect {
	m = Viz.Mark.{ key: "note", shape: Text({ x: 30, y: 10, text: "فرع" }) }
	p = Viz.Plan.{ width: 60, height: 20, title: "Overview", marks: [m, { ..m, key: "total", shape: Text({ x: 30, y: 10, text: "合計" }) }], rows: [{ key: "note", label: "فرع", cells: [] }] }
	fit = Viz.reflow(p, { widths: [52, 50] })
	fit.marks.map(|v| v.key) == ["total"] and fit.rows == p.rows and fit.issues.map(|i| i.code) == ["label-in-table"] and Viz.reflow(p, { widths: [52, 80] }).issues.any(|i| i.severity == Error)
}

## Two business keys with identical hashes remain distinct after a reorder.
expect {
	a = Viz.Mark.{ key: "Aa", shape: Dot({ x: 5, y: 5, r: 3 }) }
	b = { ..a, key: "B@" }
	plan = Viz.Plan.{ width: 80, height: 80, title: "Identity", marks: [a, b] }
	first = index_plan(plan)
	second = index_plan({ ..plan, marks: [b, a] })
	id = first.entries.first().map_ok(|entry| entry.id) ?? 0
	hash_key(a.key) == hash_key(b.key) and resolve_hit(second.picks, "dots", id) == Ok(Entity("Aa")) and resolve_hit(first.picks, "boxes", id) == Err(UnknownMark)
}

## Forced colors change the map palette. A twofold output scale keeps all logical coordinates.
expect {
	ink = SystemFacts.rgb(20, 30, 40)
	paper = SystemFacts.rgb(249, 250, 251)
	hc = SystemFacts.ContrastPalette.{ window: paper, window_text: ink, highlight: ink, highlight_text: paper, button: paper, button_text: ink, hotlight: ink, gray_text: ink }
	facts = { ..SystemFacts.default_light, high_contrast: HighContrast(hc), dpi_scale: 2 }
	plan = Viz.Plan.{ title: "District", width: 240, height: 160, marks: [{ shape: Box({ x: 24, y: 10, w: 40, h: 20 }), token: "@map.land" }] }
	light = Viz.scene_for(plan, SystemFacts.default_light)
	dark = Viz.scene_for(plan, SystemFacts.default_dark)
	high = Viz.scene_for(plan, facts)
	one = ChartCore.emit_svg(high, {})
	two = ChartCore.emit_svg(high, { output_scale: 2 })
	ChartCore.emit_svg(light, {}) != ChartCore.emit_svg(dark, {}) and one != Viz.svg(plan)
		and two.contains("width=\"480\" height=\"320\" viewBox=\"0 0 240 160\"") and two.contains("x=\"24\" y=\"10\"")
}

VizIslandTag := [VizTeaIsland]

default_viz_island_props : Viz.IslandProps
default_viz_island_props = {
	plan: Viz.Plan.{ width: 240.0, height: 160.0, title: "", marks: [] },
	height: Fixed(360),
	width: Fill,
	controlled: Bool.False,
	selected: Cleared,
	reference: "",
	test_id: "",
}

viz_island_store = Signals.store(
	VizIslandTag.VizTeaIsland,
	{
		props: Signals.cell(default_viz_island_props),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

viz_island_cells : {
	props : Signals.Cell(_, Viz.IslandProps),
	emit : Signals.OutboxCell(_, Viz.Pick),
}
viz_island_cells = viz_island_store.cells()

mount_island : Signal(ctx, Viz.IslandProps), Signal(ctx, Viz.Pick), HandlerOf(ctx, Viz.Pick) -> Elem(ctx)
mount_island = |p_sig, selected, change| {
	plan = p_sig.map(|p| p.plan)
	index = plan.map(index_plan)
	selected_key = selected.map(Viz.key)
	current = { picks: index.map(|idx| idx.picks), selected }.Signals.Signal
	activate = change.from_payload_by(
		current,
		|s, event| match event {
			Ok(ev) if ev.kind == Click => resolve_hit(s.picks, ev.layer, ev.id) ?? s.selected
			_ => s.selected
		},
	)
	layers = paint_order.map(
		|kind| {
			entries = index.map(|idx| idx.entries.keep_if(|e| layer_key(e.mark) == kind))
			layer(kind, entries, selected_key)
		},
	)
	layout = p_sig.map(
		|p| {
			w : Primitive.Dim
			w = match p.width {
				Fixed(dip) => Px(dip.to_f32())
				Fill => Pct(100.0)
			}
			match p.height {
				Fixed(dip) => Primitive.Layout.{ w, h: Px(dip.to_f32()) }
				Natural => Primitive.Layout.{ w, h: Px(320.0) }
				Fill => Primitive.Layout.{ w, h: Pct(100.0), grow: 1.0 }
			}
		},
	)
	a11y = plan.map(
		|p| Primitive.A11y.{
			role: Role(GraphicsDocument),
			name: p.title,
			description: p.description,
		},
	)
	Primitive.canvas(
		{
			world: plan.map(|p| Canvas.world_rect(0.0, 0.0, p.width.max(1.0), p.height.max(1.0))),
			layout,
			a11y,
			input: { focusable: Signals.const(Bool.True) },
			on_mark: Activate(activate),
			extra_attrs: [
				Signals.attr_presence("ref", p_sig.map(|p| if (p.reference.is_empty()) Absent else Present(p.reference))),
				Signals.attr_presence("canvas-ref", p_sig.map(|p| if (p.reference.is_empty()) Absent else Present(p.reference))),
				Signals.attr_presence("test-id", p_sig.map(|p| if (p.test_id.is_empty()) Absent else Present(p.test_id))),
			],
		},
		layers.map(|l| Primitive.mount_layer(Primitive.layer_spec(l))),
	)
}

## Viz.tea_view mounts a pure Viz.Plan inside a TEA program via Viz.island.
expect {
	plan = Viz.Plan.{ width: 200.0, height: 120.0, title: "KPI", marks: [{ key: "a", shape: Box({ x: 10.0, y: 10.0, w: 40.0, h: 60.0 }) }] }
	init_pick : Viz.Pick
	init_pick = Cleared
	prog = Tea.program({
		init: || (init_pick, Tea.none()),
		update: |_, next| (next, Tea.none()),
		view: |picked| TeaUi.window(
			{},
			Viz.tea_view(plan, { selection: Controlled({ value: picked, on_change: |p| p }) }),
		),
	})
	Program.mounts(prog) > 0
}
