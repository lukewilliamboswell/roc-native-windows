import Engine exposing [Elem, HandlerOf, Signal]
import Ui
import Canvas
import ChartCore
import FluentTokens
import Geometry

## Shared geometry, diagnostics and linked interaction for charts and diagrams.
Viz := [].{
	Point := { x : F32, y : F32 }.{
		is_eq : _
	}
	Rect := { x : F32, y : F32, w : F32, h : F32 }.{
		is_eq : _
	}
	TextProps := { x : F32, y : F32, text : Str, anchor : Canvas.LabelAnchor ?? Center, size : F32 ?? 12.0 }.{
		is_eq : _
	}
	Shape : [Box(Rect), Dot({ x : F32, y : F32, r : F32 }), Line(List(Point)), Polygon(List(Point)), Text(TextProps)]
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
	}
	Row := { key : Str, label : Str, cells : List(Str) }.{
		is_eq : _
	}
	Issue := { key : Str ?? "", code : Str, message : Str, severity : [Warning, Error] ?? Warning }.{
		is_eq : _
	}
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
	}
	Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]
	Props(ctx) := {
		plan : Signal(ctx, Plan),
		height : Ui.SizeSpec ?? Fixed(360),
		width : Ui.Width ?? Fill,
		selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Extract the business key without exposing an array index.
	key : Pick -> Str
	key = |pick| match pick {
		Cleared => ""
		Entity(k) => k
		Part(p) => p.key
		Group(g) => g.key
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

	Metric := { text : Str, size : F32 }.{
		is_eq : _
	}

	## One request per distinct label and size. Every plan uses Segoe UI.
	requests : Plan -> List(Metric)
	requests = |plan| {
		var $keys = Set.empty()
		var $metrics = []
		for m in plan.marks {
			match m.shape {
				Text(t) => {
					k = (t.text, t.size.to_bits())
					if !$keys.contains(k) {
						$metrics = $metrics.append(Metric.{ text: t.text, size: t.size })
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
		var $widths = Dict.empty()
		var $i = 0.U64
		for req in Viz.requests(plan) {
			w = match measured.get($i) {
				Ok(v) if v.is_finite() and v >= 0 => v
				_ => Viz.measure(req.text, req.size)
			}
			$widths = $widths.insert((req.text, req.size.to_bits()), w)
			$i = $i + 1
		}
		var $issues = plan.issues
		var $bands = Dict.empty()
		for mark in plan.marks {
			match mark.shape {
				Text(t) => {
					w = $widths.get((t.text, t.size.to_bits())) ?? 0.0
					h = t.size * 1.25
					rect = label_rect(t, w, h)
					if rect.x < 0 or rect.y < 0 or rect.x + w > plan.width or rect.y + h > plan.height {
						$issues = $issues.append(Issue.{ key: mark.key, code: "label-bounds", message: "Reserve a wider label margin or move the label into the table." })
					}
					var $band = ((rect.y / 32.0).round_to_i64_try() ?? 0).max(-1000000).min(1000000)
					end = (((rect.y + h) / 32.0).round_to_i64_try() ?? 0).min($band + 256)
					var $collision = Bool.False
					while $band <= end {
						prev = $bands.get($band) ?? []
						if !$collision and prev.any(|r| overlaps(rect, r)) {
							$issues = $issues.append(Issue.{ key: mark.key, code: "label-overlap", message: "Use a leader or reserve a separate text column." })
							$collision = Bool.True
						}
						$bands = $bands.insert($band, prev.append(rect))
						$band = $band + 1
					}
				}
				_ => {}
			}
		}
		{ ..plan, issues: $issues }
	}

	## Project a plan to a retained canvas. A controlled selection can be shared
	## with a table or another view that uses the same business keys.
	view : Props(ctx) -> Elem(ctx)
	view = |props| match props.selection {
		Controlled(c) => mount(props.plan, c.value, c.on_change, props.width, props.height, props.reference, props.test_id)
		Local => Engine.state(Cleared, |selected| mount(props.plan.lift(), selected.signal(), selected.set_value(|_, v| v), props.width, props.height, props.reference, props.test_id))
	}

	## Deterministic vector export using the default light palette.
	svg : Plan -> Str
	svg = |plan| ChartCore.emit_svg(Viz.scene(plan, FluentTokens.default_light.data_viz), {})

	## Resolve tokens for a chosen output palette. Preparation and the live
	## renderer do not build a VectorScene.
	scene : Plan, Canvas.DataVizTokens -> ChartCore.VectorScene
	scene = |plan, palette| {
		var $items = []
		for kind in paint_order {
			for m in plan.marks {
				if layer_key(m) == kind {
					$items = $items.append(vector_item(m, palette))
				}
			}
		}
		ChartCore.VectorScene.{
			width: plan.width,
			height: plan.height,
			title: plan.title,
			description: plan.description,
			background: SolidBg(palette.paper),
			items: $items,
		}
	}
}

# The retained and vector adapters use the same stacking order.
paint_order : List(Str)
paint_order = ["polygons", "lines", "boxes", "overlay-lines", "dots", "center", "left", "right", "top", "bottom", "tl", "tr", "bl", "br"]

layer_key : Viz.Mark -> Str
layer_key = |m| match m.shape {
	Polygon(_) => "polygons"
	Line(_) => if (m.foreground) "overlay-lines" else "lines"
	Box(_) => "boxes"
	Dot(_) => "dots"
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

color : Str, Canvas.DataVizTokens -> Canvas.Rgba
color = |token, palette| {
	(name, alpha) = match token.split_first("*") {
		Ok({ before, after }) => (before, (F32.from_str(after) ?? 1.0).max(0).min(1))
		Err(_) => (token, 1.0)
	}
	c = base_color(name, palette)
	{ ..c, a: (c.a.to_f32() * alpha).round_to_i64_try().map_ok(|v| v.to_u8_wrap()) ?? c.a }
}

base_color : Str, Canvas.DataVizTokens -> Canvas.Rgba
base_color = |token, palette| match token {
	"@map.land" => FluentTokens.default_light.map.land
	"@map.water" => FluentTokens.default_light.map.water
	"@map.land.stroke" => FluentTokens.default_light.map.land_stroke
	"@map.separator" => FluentTokens.default_light.map.separator
	"@map.selection" => FluentTokens.default_light.map.selection
	"@map.label" => FluentTokens.default_light.map.label
	"@map.label.halo" => FluentTokens.default_light.map.label_halo
	"@map.scalebar.bg" => FluentTokens.default_light.map.scalebar_bg
	"@map.scalebar.ink" => FluentTokens.default_light.map.scalebar_ink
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

vector_item : Viz.Mark, Canvas.DataVizTokens -> ChartCore.VectorItem
vector_item = |m, palette| {
	ink = color(m.token, palette)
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

Index : { entries : List(Entry), picks : Dict(U32, Viz.Pick) }

hash_key : Str -> U32
hash_key = |s| s.to_utf8().fold(5381.U32, |h, b| (h.to_u64() * 33 + b.to_u64()).to_u32_wrap())

index_plan : Viz.Plan -> Index
index_plan = |plan| {
	var $seen = Set.empty()
	var $picks = Dict.empty()
	var $entries = List.with_capacity(plan.marks.len())
	for m in plan.marks {
		var $id = if (m.key.is_empty()) $entries.len().to_u32_wrap() else hash_key(Str.inspect((plan.revision, m.key, m.series, m.part, m.query)))
		while $seen.contains($id) {
			$id = ($id.to_u64() + 1 + $entries.len()).to_u32_wrap()
		}
		$seen = $seen.insert($id)
		if !m.key.is_empty() {
			pick = if !m.query.is_empty() {
				Group({ key: m.key, query: m.query, revision: plan.revision })
			} else if m.part.is_empty() and m.series.is_empty() {
				Entity(m.key)
			} else {
				Part({ key: m.key, series: m.series, part: m.part })
			}
			$picks = $picks.insert($id, pick)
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

mount : Signal(ctx, Viz.Plan), Signal(ctx, Viz.Pick), HandlerOf(ctx, Viz.Pick), Ui.Width, Ui.SizeSpec, Str, Str -> Elem(ctx)
mount = |plan, selected, change, width, height, reference, test_id| {
	index = plan.map(index_plan)
	selected_key = selected.map(Viz.key)
	current = { picks: index.map(|idx| idx.picks), selected }.Signal
	activate = change.from_payload_by(
		current,
		|s, event| match event {
			Ok(ev) if ev.kind == Click => s.picks.get(ev.id) ?? s.selected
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

layer : Str, Signal(ctx, List(Entry)), Signal(ctx, Str) -> Canvas.Layer(ctx)
layer = |key, entries, selected| {
	glyphs = entries.map(|es| es.map(glyph))
	x = glyphs.map(|gs| gs.map(|g| g.x))
	y = glyphs.map(|gs| gs.map(|g| g.y))
	sizes = glyphs.map(|gs| gs.map(|g| g.w))
	colors = entries.map(|es| es.map(|e| Token(e.mark.token)))
	labels = entries.map(|es| es.map(|e| if (e.mark.label.is_empty()) e.mark.key else e.mark.label))
	ids = Ids(entries.map(|es| es.map(|e| e.id)))
	a11y = Labelled({ name: key, role_description: "Data", labels })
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
			key,
			ids,
			a11y,
			kind: Shapes(entries.map(paths)),
			stroke: PerMark(colors),
			stroke_width: PerMark(widths),
			pick: PickStroke,
			join: Round,
			dash_palette: [[], [5.0, 3.0], [2.0, 2.0]],
			dash_index: PerMark(entries.map(|es| es.map(|e| if (e.mark.dash.is_empty()) 0 else if ((e.mark.dash.first() ?? 5.0) < 4.0) 2 else 1))),
		}
		"boxes" | "dots" | "polygons" => {
			kind = match key {
				"boxes" => Rects({ x, y: PerMark(y), w: PerMark(sizes), h: PerMark(glyphs.map(|gs| gs.map(|g| g.h))) })
				"dots" => Symbols({ symbol: Engine.const(InlineGeometry(Geometry.unit_circle)), x, y, size: PerMark(sizes), size_space: World })
				_ => Shapes(entries.map(paths))
			}
			Canvas.Layer.{ key, kind, ids, a11y, fill: PerMark(colors), stroke: Same(Engine.const(Token("@viz.title"))), stroke_width: PerMark(widths), pick: PickFill }
		}
		_ => Canvas.Layer.{
			key,
			kind: Labels({ x, y, text: glyphs.map(|gs| gs.map(|g| g.text)), font_size: PerMark(sizes), anchor: label_anchor(key), collide: NoCollide, numerals: Tabular }),
			fill: PerMark(colors),
		}
	}
}

## Reordering never redirects a pick, and an old generation is ignored.
expect {
	mark = Viz.Mark.{ key: "freight", shape: Box({ x: 0, y: 0, w: 10, h: 10 }) }
	p = Viz.Plan.{ width: 200, height: 100, title: "Q1", marks: [mark, { ..mark, key: "sales" }] }
	a = index_plan(p)
	b = index_plan({ ..p, marks: [{ ..mark, key: "sales" }, mark] })
	c = index_plan({ ..p, revision: 1 })
	match a.entries.first() {
		Ok(e) => b.picks.get(e.id) == Ok(Entity("freight")) and !c.picks.contains(e.id)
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
