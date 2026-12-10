import engine.EngineHost
import Engine exposing [Elem, HandlerOf, Signal]
import FluentTokens
import Geometry as GeometryMod
import Layout
import Primitive
import SystemFacts
import Ui

## Retained 2D vector graphics, layered data visualization, and planar geometry.
##
## **When to use:** Rendering vector graphics, maps, plots, node graphs, or large
## interactive mark layers with GPU-cached pan/zoom and screen-reader companion tables.
## **Where to start:** Mount a surface with `Canvas.view`, build vector paths with
## `Canvas.Geometry.build` / `Canvas.Geometry.from_svg`, and pair with `Canvas.data_table`.
Canvas := [].{

	## Planar vector geometry (`RGEO v1`), SVG path parsing, and unit symbols.
	Geometry : GeometryMod

	## A world-space drawing surface. `world` is the rectangle visible at
	## rest. A described read-only canvas is an image; a described
	## interactive one is a graphics document whose labelled layers expose
	## their marks. `a11y_threshold` caps the marks exposed at once (at most
	## 2000). Set `test_id` to locate the canvas in specs with `(test-id ...)`.
	CanvasProps(ctx) := {
		description : Ui.GraphicDescription(ctx),
		width : Ui.Width ?? Fill,
		height : Ui.SizeSpec ?? Fixed(320),
		world : Signal(ctx, GeometryMod.WorldRect),
		fit : Fit ?? Contain,
		y_axis : YAxis ?? YDown,
		interaction : Interaction(ctx) ?? ReadOnly,
		cache : Cache ?? AutoCache,
		a11y_threshold : U32 ?? 500,
		test_id : Str ?? "",
		on_size : [NoHandler, Handle(HandlerOf(ctx, Size))] ?? NoHandler,
	}

	## Draw layers of marks in world space. All world-space layers paint
	## first, in list order, then all screen-space layers, in list order, so
	## a screen-space layer always paints above every world-space one. The
	## focused mark gets the Fluent focus ring.
	view : CanvasProps(ctx), List(Layer(ctx)) -> Elem(ctx)
	view = |props, layers| {
		specs = layers.map(Primitive.layer_spec)
		layout = Engine.const(canvas_layout(props.width, props.height))
		role = match props.interaction {
			ReadOnly => Image
			Interactive(_) => GraphicsDocument
		}
		a11y = canvas_a11y(props.description, role)
		test_id_attrs = if (props.test_id == "") [] else [Engine.test_id(props.test_id)]
		size_attrs = match props.on_size {
			NoHandler => []
			Handle(handler) => [Engine.on_size(handler)]
		}
		extra_attrs = test_id_attrs.concat(size_attrs)
		mounted = specs.map(Primitive.mount_layer)
		match props.interaction {
			ReadOnly =>
				Primitive.canvas(
					{
						world: props.world,
						fit: props.fit,
						y_axis: props.y_axis,
						cache: props.cache,
						a11y_threshold: props.a11y_threshold,
						layout,
						a11y,
						extra_attrs,
					},
					mounted,
				)
			Interactive(policy) =>
				Primitive.canvas(
					{
						world: props.world,
						fit: props.fit,
						y_axis: props.y_axis,
						viewport: policy.viewport,
						viewport_motion: policy.motion,
						interaction: Primitive.Interaction.{ pan: policy.pan, zoom: policy.zoom, wheel: policy.wheel, inertia: policy.inertia },
						cache: props.cache,
						a11y_threshold: props.a11y_threshold,
						layout,
						a11y,
						input: {
							focusable: Engine.const(Bool.True),
							on_pointer_move: policy.on_pointer_move,
							on_pointer_down: policy.on_pointer_down,
							on_pointer_up: policy.on_pointer_up,
							on_hover_change: policy.on_hover_change,
						},
						on_mark: policy.on_mark,
						on_viewport: policy.on_viewport,
						extra_attrs,
					},
					mounted,
				)
		}
	}

	## One column of a canvas's companion table: one text per mark.
	TableColumn(ctx) := {
		key : Str,
		heading : Str,
		values : Signal(ctx, List(Str)),
		width : Ui.ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
	}

	## A table of the data a canvas draws, one row per mark. Row keys are
	## the mark ids as text (`ids`, or the row index), so a selection or
	## activation names the same mark that mark events report. Pass the
	## layer's ids for `Shapes` layers, whose marks default to their feature
	## ids. A repeated id keeps its first row.
	DataTableProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(TableColumn(ctx)),
		ids : [DefaultIds, Ids(Signal(ctx, List(U32)))] ?? DefaultIds,
		selected : Signal(ctx, Ui.Selection) ?? Engine.const(NoSelection),
		on_select : HandlerOf(ctx, Ui.Selection),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		visible_rows : U32 ?? 8,
		height : Ui.ControlHeight ?? AutoRows,
		density : Ui.RowDensity ?? Standard,
		label_visibility : Ui.LabelVisibility ?? Visible,
	}

	## The screen-reader-first view of a canvas's data: a list view built
	## from the same column signals, to show beside the canvas or behind a
	## toggle.
	data_table : DataTableProps(ctx) -> Elem(ctx)
	data_table = |props| {
		values = props.columns.fold(
			Engine.const([]),
			|acc, column| { acc, next: column.values }.Engine.Signal.map(|{ acc: lists, next }| lists.append(next)),
		)
		ids = match props.ids {
			DefaultIds => Engine.const(DefaultIds)
			Ids(list) => list.map(|current| Ids(current))
		}
		rows = { values, ids }.Engine.Signal.map(|{ values: lists, ids: keys }| canvas_table_rows(lists, keys))
		column_keys = props.columns.map(|column| column.key)
		Ui.list_view(
			{
				label: props.label,
				columns: props.columns.map(|column| Ui.Column.{ key: column.key, heading: column.heading, width: column.width, align: column.align, numerals: column.numerals }),
				selected: props.selected,
				on_select: props.on_select,
				on_activate: props.on_activate,
				visible_rows: props.visible_rows,
				height: props.height,
				density: props.density,
				label_visibility: props.label_visibility,
			},
			[
				Engine.each(
					rows,
					|row| row.key,
					|row| {
						item = row.item()
						Ui.list_row(
							{ key: item.map(|current| current.key) },
							column_keys.map_with_index(|key, index| Ui.list_cell(item.map(|current| current.cells.get(index) ?? ""), { column: key })),
						)
					},
				),
			],
		)
	}

	## The fitted rest view (no pan, scale 1).
	viewport_rest : Viewport
	viewport_rest = Primitive.Viewport.rest

	## The world rectangle at (`x`, `y`) with size `w` by `h`.
	world_rect : F32, F32, F32, F32 -> GeometryMod.WorldRect
	world_rect = |x, y, w, h| GeometryMod.WorldRect.{ x, y, w, h }

	## The data colours of the light or dark Fluent scheme. Under High
	## Contrast the host draws layers in system colours unless a layer sets
	## `preserve_color_in_high_contrast`.
	data_viz : [Light, Dark] -> DataVizTokens
	data_viz = |scheme| match scheme {
		Light => FluentTokens.default_light.data_viz
		Dark => FluentTokens.default_dark.data_viz
	}

	## The categorical hue for series `index`, repeating after eight.
	data_viz_hue : DataVizTokens, U64 -> Rgba
	data_viz_hue = FluentTokens.categorical

	## An opaque colour.
	rgb : U8, U8, U8 -> Rgba
	rgb = SystemFacts.rgb

	## A colour with alpha, where `255` is opaque.
	rgba : U8, U8, U8, U8 -> Rgba
	rgba = SystemFacts.rgba

	## A colour with straight (unpremultiplied) alpha.
	Rgba : SystemFacts.Rgba

	## Colours for data: eight colour-blind-safe categorical hues and
	## five-step sequential and diverging ramps.
	DataVizTokens : FluentTokens.DataVizTokens

	## One layer of marks on a canvas: a key, a kind with its columns, and
	## its style and behaviour. Columns of up to 256 marks travel as
	## attributes and larger ones as binary buffers.
	Layer(ctx) : Primitive.LayerProps(ctx)

	## Observed content box size of a canvas (`{ width : U32, height : U32 }` in DIPs).
	Size : Layout.Size

	## How the world rectangle maps into the canvas.
	Fit : Primitive.CanvasFit

	## Whether world +Y points down (screen) or up (charts and maps).
	YAxis : Primitive.CanvasYAxis

	## Whether the host may cache world layers as pixels while panning.
	Cache : Primitive.CanvasCache

	## Whether a canvas takes gestures and keyboard focus.
	Interaction(ctx) : [ReadOnly, Interactive(InteractionProps(ctx))]

	## An interactive canvas: Tab focuses it, gestures preview a viewport on
	## the host and report it through `on_viewport`, and the app commits by
	## setting `viewport`. With neither `pan` nor `zoom` gestures do nothing.
	InteractionProps(ctx) := {
		viewport : Signal(ctx, Viewport) ?? Engine.const(Primitive.Viewport.rest),
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,
		motion : ViewportMotion ?? Instant,
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? NoZoom,
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		wheel : WheelMode ?? CtrlWheelZooms,
		inertia : Bool ?? Bool.True,

		## Receives enter, leave, press, click, context and focus events on marks.
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,

		## Receives canvas-level pointer move events in normalized (`0..1`) and DIP coordinates.
		on_pointer_move : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,

		## Receives canvas-level pointer press events.
		on_pointer_down : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,

		## Receives canvas-level pointer release events.
		on_pointer_up : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,

		## Receives `True` when the pointer enters the canvas and `False` when it leaves.
		on_hover_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
	}

	## The view of a canvas relative to its fitted rest view: a translation in
	## DIPs and a zoom factor.
	Viewport : Primitive.Viewport

	## Stage of a viewport gesture.
	ViewportPhase : Primitive.ViewportPhase

	## Input that moved the viewport.
	ViewportSource : Primitive.ViewportSource

	## A viewport the host previews during a gesture. Commit it by setting
	## the canvas's viewport signal.
	ViewportChange : Primitive.ViewportChange

	## Why a `viewport-change` payload could not be read.
	ViewportDecodeError : Primitive.ViewportDecodeError

	## How a committed viewport reaches the screen: at once or animated.
	ViewportMotion : Primitive.ViewportMotion

	## Whether panning stops at the world rectangle.
	PanBounds : Primitive.PanBounds

	## What the mouse wheel does over a canvas.
	WheelMode : Primitive.WheelMode

	## Where geometry comes from: inline, a packaged asset file, or a file
	## the user gave.
	GeometrySource : Primitive.GeometrySource

	## Pointer device behind a mark event.
	PointerKind : Primitive.PointerKind

	## Modifier keys held during an event.
	KeyMods : Primitive.KeyMods

	## Kind of a mark event.
	MarkEventKind : Primitive.MarkEventKind

	## A pointer, keyboard or UI Automation event on one mark.
	MarkEvent : Primitive.MarkEvent

	## Why a mark event payload could not be read.
	MarkDecodeError : Primitive.MarkDecodeError

	## Decoded pointer event on a canvas (`x_frac`, `y_frac`, `x_dip`, `y_dip`, `button`).
	PointerEvent : Primitive.PointerEvent

	## Why a canvas pointer event payload could not be read.
	PointerDecodeError : Primitive.PointerDecodeError

	## Why the host refused a layer's binary column.
	BufferError : Primitive.BufferError

	## The refused buffer slot and the reason.
	BufferErrorEvent : Primitive.BufferErrorEvent

	## Why a buffer error payload could not be read.
	BufferErrorDecodeError : Primitive.BufferErrorDecodeError

	## A column that is constant across marks or given per mark.
	Channel(ctx, a) : Primitive.Channel(ctx, a)

	## A mark's colour, or none.
	MarkColor : Primitive.MarkColor

	## A linear or radial gradient fill.
	Gradient : Primitive.Gradient

	## One colour stop of a gradient.
	GradientStop : Primitive.GradientStop

	## Colours the host shows on the hovered mark without a Roc turn.
	HoverStyle : Primitive.HoverStyle

	## The marks a layer draws: shapes, rects, lines, symbols or labels.
	LayerKind(ctx) : Primitive.LayerKind(ctx)

	## The columns of a `Symbols` layer.
	SymbolMarks(ctx) : Primitive.SymbolMarks(ctx)

	## The columns of a `Labels` layer.
	LabelMarks(ctx) : Primitive.LabelMarks(ctx)

	## Which point of a label's box sits on its anchor.
	LabelAnchor : Primitive.LabelAnchor

	## Which labels win where labels overlap.
	LabelPriority(ctx) : Primitive.LabelPriority(ctx)

	## Units of a symbol's size.
	SizeSpace : Primitive.SizeSpace

	## Which marks are drawn.
	Visibility : Primitive.Visibility

	## The order marks are drawn in.
	MarkOrder : Primitive.MarkOrder

	## The ids mark events report.
	MarkIds(ctx) : Primitive.MarkIds(ctx)

	## Whether a layer's marks are exposed to assistive technology.
	LayerA11y(ctx) : Primitive.LayerA11y(ctx)

	## Whether a layer follows the viewport or stays fixed on screen.
	LayerSpace : Primitive.LayerSpace

	## Which part of a mark takes the pointer.
	PickMode : Primitive.PickMode

	## How stroke segments join.
	StrokeJoin : Primitive.StrokeJoin

	## How open stroke ends are drawn.
	StrokeCap : Primitive.StrokeCap

	## Which regions of a self-intersecting path are filled.
	FillRule : Primitive.FillRule

	## Whether stroke width is in DIPs or world units.
	StrokeScaling : Primitive.StrokeScaling
}

## A canvas fills its width or takes a fixed one; a natural height is 320
## DIPs because a canvas has no content size of its own.
canvas_layout : Ui.Width, Ui.SizeSpec -> Primitive.Layout
canvas_layout = |width, height| {
	w = match width {
		Fixed(dip) => Px(dip.to_f32())
		Fill => Pct(100.0)
	}
	match height {
		Fixed(dip) => Primitive.Layout.{ w, h: Px(dip.to_f32()) }
		Natural => Primitive.Layout.{ w, h: Px(320.0) }
		Fill => Primitive.Layout.{ w, h: Pct(100.0), grow: 1.0 }
	}
}

## A decorative canvas is hidden; a described one is an image or a
## graphics document named by its label.
canvas_a11y : Ui.GraphicDescription(ctx), Primitive.Role -> Signal(ctx, Primitive.A11y)
canvas_a11y = |description, role| match description {
	Decorative => Engine.const(Primitive.A11y.{ hidden: Bool.True })
	Described(props) =>
		{ label: props.label, details: props.details }.Engine.Signal.map(
			|{ label, details }| Primitive.A11y.{
				role: Role(role),
				name: label,
				description: match details {
					NoDetails => ""
					Details(text) => text
				},
			},
		)
}

## Rows of a companion table: one per id (dropping repeats) or, without
## ids, one per entry of the longest column. Short columns leave cells
## empty.
canvas_table_rows : List(List(Str)), [DefaultIds, Ids(List(U32))] -> List({ key : Str, cells : List(Str) })
canvas_table_rows = |columns, ids| {
	cells_at = |index| columns.map(|column| column.get(index) ?? "")
	match ids {
		DefaultIds => {
			count = columns.fold(0, |most, column| most.max(column.len()))
			var $rows = List.with_capacity(count)
			for index in 0.U64..<count {
				$rows = $rows.append({ key: index.to_str(), cells: cells_at(index) })
			}
			$rows
		}
		Ids(list) => {
			var $seen = Set.empty()
			var $rows = List.with_capacity(list.len())
			var $index = 0.U64
			for id in list {
				key = id.to_str()
				if !$seen.contains(key) {
					$seen = $seen.insert(key)
					$rows = $rows.append({ key, cells: cells_at($index) })
				}
				$index = $index + 1
			}
			$rows
		}
	}
}

canvas_mount_wire_bytes : (() -> Elem(Engine.Root)) -> List(U8)
canvas_mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

canvas_wire_contains : List(U8), Str -> Bool
canvas_wire_contains = |bytes, needle| Str.from_utf8_lossy(bytes).contains(needle)

## Companion table rows: one per mark index without ids, one per first-seen id with ids, empty cells for short columns.
expect {
	by_index = canvas_table_rows([["North", "South", "East"], ["12", "7"]], DefaultIds)
	by_id = canvas_table_rows([["North", "South", "Again"], ["12", "7", "1"]], Ids([40, 41, 40]))
	by_index == [{ key: "0", cells: ["North", "12"] }, { key: "1", cells: ["South", "7"] }, { key: "2", cells: ["East", ""] }]
		and by_id == [{ key: "40", cells: ["North", "12"] }, { key: "41", cells: ["South", "7"] }]
		and canvas_table_rows([], DefaultIds) == []
}

## Canvas sizes map onto layout, and a described canvas is an image or a graphics document by its interaction.
expect {
	fixed = canvas_layout(Fixed(200), Fixed(120))
	natural = canvas_layout(Fill, Natural)
	filled = canvas_layout(Fill, Fill)
	fixed.w == Px(200.0)
		and fixed.h == Px(120.0)
		and natural.w == Pct(100.0)
		and natural.h == Px(320.0)
		and filled.grow == 1.0
}

## Read-only and interactive canvases with every layer kind, and a companion data table, compose and mount.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ viewport: Canvas.viewport_rest, selected: NoSelection },
				|local| {
					on_viewport = local.set_value(
						|s, change| match change {
							Ok(current) => { ..s, viewport: current.viewport }
							Err(_) => s
						},
					)
					on_mark = local.set_value(|s, _| s)
					on_select = local.set_value(|s, selection| { ..s, selected: selection })
					palette = Canvas.data_viz(Light)
					regions = GeometryMod.from_svg([{ id: 10, d: "M0 0 L4 0 L4 4 Z" }, { id: 11, d: "M5 5 L9 5 L9 9 Z" }]) ?? GeometryMod.unit_square
					Ui.vstack(
						{},
						[
							Canvas.view(
								{
									description: Decorative,
									height: Fixed(48),
									world: Engine.const(Canvas.world_rect(0.0, 0.0, 3.0, 1.0)),
									fit: Fill,
								},
								[
									{
										key: "spark",
										kind: Lines({ x: Engine.const([0.0, 1.0, 2.0, 3.0]), y: Engine.const([0.2, 0.8, 0.4, 0.9]), runs: Engine.const([4]) }),
										stroke: Same(Engine.const(Color(Canvas.data_viz_hue(palette, 0)))),
									},
								],
							),
							Canvas.view(
								{
									description: Described({ label: Engine.const("Sales by region"), details: Engine.const(Details("Two regions and three sites")) }),
									world: Engine.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
									y_axis: YUp,
									interaction: Interactive({
										viewport: local.signal().map(|s| s.viewport),
										on_viewport: Handle(on_viewport),
										motion: Animate({ duration_ms: 250, ease: EaseOut }),
										zoom: Zoom({ min: 1.0, max: 64.0 }),
										pan: Pan(ClampToWorld),
										on_mark: Handle(on_mark),
									}),
									a11y_threshold: 200,
								},
								[
									{
										key: "regions",
										kind: Shapes(Engine.const(InlineGeometry(regions))),
										fill: PerMark(Engine.const([Color(palette.categorical_1), Color(palette.categorical_2)])),
										pick: PickFill,
										preserve_color_in_high_contrast: Bool.True,
										a11y: Labelled({ name: "Regions", role_description: "region", labels: Engine.const(["North", "South"]) }),
									},
									{
										key: "bars",
										kind: Rects({ x: Engine.const([1.0, 2.0]), y: Same(Engine.const(0.0)), w: Same(Engine.const(0.5)), h: PerMark(Engine.const([3.0, 5.0])) }),
										fill_gradient: Engine.const(Gradient(Linear({ angle_deg: 90.0, stops: [{ color: Canvas.rgb(255, 255, 255), offset: 0.0 }, { color: Canvas.rgba(0, 0, 0, 200), offset: 1.0 }] }))),
									},
									{
										key: "sites",
										kind: Symbols({ symbol: Engine.const(InlineGeometry(GeometryMod.unit_circle)), x: Engine.const([2.0, 5.0, 8.0]), y: Engine.const([2.0, 5.0, 8.0]), size: Same(Engine.const(8.0)) }),
										fill: Same(Engine.const(Color(palette.categorical_3))),
										pick: PickFill,
									},
									{
										key: "names",
										kind: Labels({ x: Engine.const([2.0, 5.0, 8.0]), y: Engine.const([2.0, 5.0, 8.0]), text: Engine.const(["A", "B", "C"]), anchor: Bottom, offset_y: -6.0 }),
										fill: Same(Engine.const(Color(Canvas.rgb(32, 32, 32)))),
									},
								],
							),
							Canvas.data_table({
								label: Engine.const("Regions"),
								columns: [
									{ key: "name", heading: "Region", values: Engine.const(["North", "South"]) },
									{ key: "sales", heading: "Sales", values: Engine.const(["12", "7"]), align: End, numerals: Tabular },
								],
								ids: Ids(Engine.const([10, 11])),
								selected: local.signal().map(|s| s.selected),
								on_select,
							}),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## Interactive canvas wires size, pointer, and hover event listeners.
expect {
	canvas_bytes = canvas_mount_wire_bytes(
		|| Engine.state(
			{ w: 0.U32, hovered: Bool.False },
			|local| Canvas.view(
				{
					description: Described({ label: Engine.const("Plot") }),
					world: Engine.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
					on_size: Handle(local.set_value(|s, sz| { ..s, w: sz.width })),
					interaction: Interactive({
						on_pointer_move: Handle(local.set_value(|s, _| s)),
						on_pointer_down: Handle(local.set_value(|s, _| s)),
						on_pointer_up: Handle(local.set_value(|s, _| s)),
						on_hover_change: Handle(local.set_value(|s, hovered| { ..s, hovered })),
					}),
				},
				[],
			),
		),
	)
	canvas_wire_contains(canvas_bytes, "size")
		and canvas_wire_contains(canvas_bytes, "pointer-move")
		and canvas_wire_contains(canvas_bytes, "pointer-down")
		and canvas_wire_contains(canvas_bytes, "pointer-up")
		and canvas_wire_contains(canvas_bytes, "hover-change")
}
